# frozen_string_literal: true
RSpec.describe PersonalizedFeed::Feed::Prepare do
  fab!(:user) { Fabricate(:user, refresh_auto_groups: true) }
  fab!(:topic, :topic_with_op)

  before do
    freeze_time
    SiteSetting.personalized_feed_enabled = true
    SiteSetting.personalized_feed_allowed_groups = Group::AUTO_GROUPS[:trust_level_0].to_s
    PersonalizedFeed::Semantic::Neighbors.stubs(:model_key).returns("test-model")
    PersonalizedFeed::Semantic::Neighbors.stubs(:call).returns([])
    PersonalizedFeed::State.enable_processing(user)
  end

  it "retains prepared evidence after all disposable user state is lost" do
    PersonalizedFeed::Activity::RecordReading.call(
      user_id: user.id,
      topic_id: topic.id,
      msecs: 30_000,
    )
    described_class.call(user)
    saved = PersonalizedFeed::UserState.find_by(user:)
    inventory = described_class.inventory(user)

    PersonalizedFeed::State.clear(user.id)
    PersonalizedFeed::State.enable_processing(user)

    expect(described_class.inventory(user)).to eq(inventory)
    expect(PersonalizedFeed::UserState.find_by(user:).profile).to eq(saved.profile)
    expect { PersonalizedFeed::Feed::Snapshot.fetch(user) }.not_to change {
      saved.reload.updated_at
    }
  end

  it "applies a captured reading batch once when acknowledgment fails after database commit" do
    PersonalizedFeed::Activity::RecordReading.call(
      user_id: user.id,
      topic_id: topic.id,
      msecs: 30_000,
    )
    PersonalizedFeed::State::ACKNOWLEDGE.stubs(:eval).raises(
      StandardError,
      "Redis acknowledgment failed",
    )

    expect { described_class.call(user) }.to raise_error(
      StandardError,
      "Redis acknowledgment failed",
    )

    saved = PersonalizedFeed::UserState.find_by(user:)
    first_score = saved.profile.first.fetch("score")
    first_token = saved.consumed_batch_token
    expect(PersonalizedFeed::State.read(user.id, "batch")[:token]).to eq(first_token)
    PersonalizedFeed::State::ACKNOWLEDGE.unstub(:eval)
    freeze_time(5.minutes.from_now)
    PersonalizedFeed::Activity::RecordReading.call(
      user_id: user.id,
      topic_id: topic.id,
      msecs: 30_000,
    )

    described_class.call(user)

    saved.reload
    expected = first_score * 0.5**(5.minutes.to_f / 14.days.to_f) + Math.log(2)
    expect(saved.profile.first.fetch("score")).to be_within(0.00001).of(expected)
    expect(saved.consumed_batch_token).not_to eq(first_token)
    expect(PersonalizedFeed::State.read(user.id, "batch")).to be_nil
  end

  it "retries an uncommitted batch without losing reading arriving during retrieval" do
    PersonalizedFeed::Activity::RecordReading.call(
      user_id: user.id,
      topic_id: topic.id,
      msecs: 30_000,
    )
    PersonalizedFeed::Semantic::Neighbors.stubs(:call).raises(StandardError, "retrieval failed")
    expect { described_class.call(user) }.to raise_error(StandardError, "retrieval failed")
    token = PersonalizedFeed::State.read(user.id, "batch")[:token]
    PersonalizedFeed::Activity::RecordReading.call(
      user_id: user.id,
      topic_id: topic.id,
      msecs: 20_000,
    )
    PersonalizedFeed::Semantic::Neighbors.stubs(:call).returns([])

    described_class.call(user)

    saved = PersonalizedFeed::UserState.find_by(user:)
    expect(saved.consumed_batch_token).to eq(token)
    expect(saved.profile.first.fetch("score")).to be_within(0.00001).of(Math.log(2))
    expect(
      PersonalizedFeed::State.read(user.id, "pending").dig(topic.id.to_s.to_sym, :msecs),
    ).to eq(20_000)
  end

  it "leaves a replacement batch intact when an older worker acknowledges an evicted batch" do
    PersonalizedFeed::Activity::RecordReading.call(
      user_id: user.id,
      topic_id: topic.id,
      msecs: 30_000,
    )
    first = PersonalizedFeed::State.capture(user.id, PersonalizedFeed::State.version(user.id))
    Discourse.redis.del(PersonalizedFeed::State.transient_key(user.id, "batch"))
    PersonalizedFeed::Activity::RecordReading.call(
      user_id: user.id,
      topic_id: topic.id,
      msecs: 20_000,
    )
    replacement = PersonalizedFeed::State.capture(user.id, PersonalizedFeed::State.version(user.id))

    PersonalizedFeed::State.acknowledge(user.id, first[:token])

    expect(replacement[:token]).not_to eq(first[:token])
    expect(PersonalizedFeed::State.read(user.id, "batch")).to eq(replacement)
  end

  it "keeps explicit boosts and exclusions separate from inferred evidence" do
    PersonalizedFeed::Activity::RecordReading.call(
      user_id: user.id,
      topic_id: topic.id,
      msecs: 30_000,
    )
    feedback = PersonalizedFeed::Feedback.create!(user:, topic:, affinity: 1)
    described_class.call(user)
    profile = PersonalizedFeed::UserState.find_by(user:).profile
    inferred = profile.first.fetch("score") / 4.0
    expect(PersonalizedFeed::Activity::Seeds.call(user)).to eq(
      [{ topic_id: topic.id, weight: 1.0 }],
    )

    feedback.update!(affinity: 0, excluded_seed: true)
    expect(PersonalizedFeed::Activity::Seeds.call(user)).to be_empty
    feedback.update!(excluded_seed: false)

    expect(PersonalizedFeed::Activity::Seeds.call(user)).to eq(
      [{ topic_id: topic.id, weight: inferred }],
    )
    expect(PersonalizedFeed::UserState.find_by(user:).profile).to eq(profile)
  end
end

RSpec.describe Jobs::PersonalizedFeedCleanup do
  fab!(:user)

  it "clears expired inventory independently and eventually deletes fully expired state" do
    freeze_time
    state =
      PersonalizedFeed::UserState.create!(
        user:,
        generation: SecureRandom.hex(16),
        profile: [{ topic_id: 1, score: 1, at: Time.current.to_i }],
        candidates: [{ topic_id: 2, score: 1, seed_id: 1 }],
        inventory_expires_at: 1.minute.ago,
        profile_expires_at: 1.day.from_now,
      )

    described_class.new.execute({})

    expect(state.reload.candidates).to be_empty
    expect(state.profile).to be_present
    state.update!(profile_expires_at: 1.minute.ago, updated_at: 3.minutes.ago)
    described_class.new.execute({})
    expect(PersonalizedFeed::UserState.exists?(state.id)).to eq(false)
  end
end
