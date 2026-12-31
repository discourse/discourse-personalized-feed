# frozen_string_literal: true
RSpec.describe PersonalizedFeed::Feed::Build do
  fab!(:user) { Fabricate(:user, refresh_auto_groups: true) }
  fab!(:seed, :topic_with_op)
  fab!(:related, :topic_with_op)
  fab!(:other_seed, :topic_with_op)
  before do
    freeze_time
    PersonalizedFeed::Semantic::Neighbors.stubs(:model_key).returns("test-model")
    SiteSetting.personalized_feed_enabled = true
    SiteSetting.personalized_feed_allowed_groups = Group::AUTO_GROUPS[:trust_level_0].to_s
    PersonalizedFeed::State.enable_processing(user)
  end

  it "prepares semantic neighbors in a job and never retrieves vectors in a feed request" do
    PersonalizedFeed::Activity::Seeds.stubs(:call).returns([{ topic_id: seed.id, weight: 1.0 }])
    semantic_provider.expects(:call).with(seed).once.returns([related.id])
    semantic_provider.stubs(:call).with(seed, mode: :archive).returns([])
    PersonalizedFeed::Feed::Prepare.call(user)
    rows = described_class.call(user)
    expect(rows.first[:topic_id]).to eq(related.id)
    expect(rows.first[:source]).to eq("personalized")
  end

  it "discounts exhausted topics and recovers when new replies arrive" do
    store_inventory(
      user.id,
      {
        candidates: [{ topic_id: related.id, score: 1.0, seed_id: seed.id }],
        model: PersonalizedFeed::Feed::Retrieval.model_key,
      },
    )
    before_score = described_class.call(user).find { |r| r[:topic_id] == related.id }[:score]
    TopicUser.create!(user:, topic: related, last_read_post_number: related.highest_post_number)
    read_score = described_class.call(user).find { |r| r[:topic_id] == related.id }[:score]
    expect(read_score).to be < before_score
    related.update!(highest_post_number: related.highest_post_number + 1)
    continuing = described_class.call(user).find { |row| row[:topic_id] == related.id }
    expect(continuing[:score]).to be_between(read_score, before_score).exclusive
    expect(continuing[:read_state]).to eq(:continuing)
  end

  it "decays relevance by last-post age while allowing stronger month-old matches to win" do
    month_old = Fabricate(:topic_with_op, last_posted_at: 25.days.ago)
    dormant = Fabricate(:topic_with_op, last_posted_at: 300.days.ago, bumped_at: Time.current)
    store_inventory(
      user.id,
      {
        candidates: [
          { topic_id: related.id, score: 0.5, seed_id: seed.id },
          { topic_id: month_old.id, score: 1.0, seed_id: seed.id },
          { topic_id: dormant.id, score: 1.0, seed_id: seed.id },
        ],
      },
    )

    scores = described_class.call(user).to_h { |row| [row[:topic_id], row[:score]] }
    expect(scores[month_old.id]).to be > scores[related.id]
    expect(scores[dormant.id]).to be < scores[related.id]
    dormant.update!(last_posted_at: Time.current)
    revived = described_class.call(user).find { |row| row[:topic_id] == dormant.id }
    expect(revived[:score]).to be > scores[related.id]
  end

  it "does not penalize served-but-unseen topics" do
    store_inventory(
      user.id,
      { candidates: [{ topic_id: related.id, score: 1.0, seed_id: seed.id }] },
    )
    base = described_class.call(user).find { |r| r[:topic_id] == related.id }[:score]
    snapshot = PersonalizedFeed::Feed::Snapshot.fetch(user)
    PersonalizedFeed::Feed::Snapshot.issue(user.id, snapshot, [related.id])
    expect(described_class.call(user).find { |r| r[:topic_id] == related.id }[:score]).to eq(base)
    PersonalizedFeed::Feed::Snapshot.events(
      user.id,
      [{ topic_id: related.id, snapshot: snapshot[:token], kind: "exposed" }],
    )
    expect(described_class.call(user).find { |r| r[:topic_id] == related.id }[:score]).to be < base
  end

  it "does not publish an in-flight preparation after invalidation" do
    PersonalizedFeed::Activity::Seeds.stubs(:call).returns([{ topic_id: seed.id, weight: 1.0 }])
    old_revision = PersonalizedFeed::State.version(user.id)
    semantic_provider
      .stubs(:call)
      .with do
        PersonalizedFeed::State.invalidate(user.id)
        true
      end
      .returns([related.id])
    PersonalizedFeed::Feed::Prepare.call(user)
    expect(PersonalizedFeed::State.version(user.id)).not_to eq(old_revision)
    expect(PersonalizedFeed::Feed::Prepare.inventory(user)).to be_nil
    expect(described_class.call(user).none? { |r| r[:source] == "personalized" }).to eq(true)
  end

  it "discards an in-flight preparation when the embedding model changes" do
    PersonalizedFeed::Feedback.create!(user:, topic: seed, affinity: 1)
    semantic_provider
      .stubs(:call)
      .with do
        PersonalizedFeed::Semantic::Neighbors.stubs(:model_key).returns("updated-model")
        true
      end
      .returns([related.id])

    PersonalizedFeed::Feed::Prepare.call(user)

    state = PersonalizedFeed::UserState.find_by(user:)
    expect(state.prepared_at).to be_nil
    expect(state.candidates).to be_empty
    expect(PersonalizedFeed::Feed::Prepare.inventory(user)).to be_nil
  end

  it "serves a retained pool immediately and refreshes only after an hour" do
    store_inventory(
      user.id,
      {
        candidates: [{ topic_id: related.id, score: 1.0, seed_id: seed.id }],
        model: PersonalizedFeed::Feed::Retrieval.model_key,
        prepared_at: Time.current.to_i,
      },
    )
    expect { described_class.call(user) }.not_to change { Jobs::PersonalizedFeedPrepare.jobs.size }
    freeze_time(61.minutes.from_now)

    rows = nil
    expect { rows = described_class.call(user) }.to change {
      Jobs::PersonalizedFeedPrepare.jobs.size
    }.by(1)
    expect(rows.find { |row| row[:topic_id] == related.id }[:source]).to eq("personalized")
    expect { described_class.call(user) }.not_to change { Jobs::PersonalizedFeedPrepare.jobs.size }
  end

  it "removes excluded positive and negative seed influence from an eight-day-old pool" do
    negative = Fabricate(:topic_with_op)
    PersonalizedFeed::Feedback.create!(user:, topic: negative, affinity: -1)
    store_inventory(
      user.id,
      {
        candidates: [
          {
            topic_id: related.id,
            score: 1.0,
            seed_id: seed.id,
            penalty: 0.7,
            penalty_seed_id: negative.id,
            penalty_kind: "semantic",
          },
        ],
        model: PersonalizedFeed::Feed::Retrieval.model_key,
        prepared_at: 8.days.ago.to_i,
      },
    )
    original = described_class.call(user).find { |row| row[:topic_id] == related.id }
    PersonalizedFeed::Feedback.find_by!(user:, topic: negative).update!(excluded_seed: true)
    without_penalty = described_class.call(user).find { |row| row[:topic_id] == related.id }
    expect(without_penalty[:score]).to be > original[:score]
    PersonalizedFeed::Feedback.create!(user:, topic: seed, dismissed: true)
    expect(described_class.call(user)).to be_empty
  end

  it "drops unrecognized or missing signal types before scoring and explaining rows" do
    signals = [nil, "unknown"].map { |kind| { seed_id: seed.id, kind:, strength: 1.0 } }
    store_inventory(user.id, candidates: [{ topic_id: related.id, score: 2.0, signals: }])

    expect(described_class.call(user)).to be_empty
  end

  it "never adds penalty-only candidates to the pool" do
    negative = Fabricate(:topic_with_op)
    PersonalizedFeed::Feedback.create!(user:, topic: negative, affinity: -1)
    store_inventory(
      user.id,
      {
        candidates: [
          {
            topic_id: related.id,
            score: 0.0,
            penalty: 0.7,
            penalty_seed_id: negative.id,
            penalty_kind: "semantic",
          },
        ],
        model: PersonalizedFeed::Feed::Retrieval.model_key,
        prepared_at: Time.current.to_i,
      },
    )

    rows = nil
    stub_const(described_class, :FRESH_LIMIT, 1) { rows = described_class.call(user) }

    expect(rows.map { |row| row[:topic_id] }).not_to include(related.id)
  end

  it "still penalizes a candidate that qualifies through the fresh pool" do
    negative = Fabricate(:topic_with_op)
    PersonalizedFeed::Feedback.create!(user:, topic: negative, affinity: -1)
    matches = Fabricate.times(10, :topic_with_op, last_posted_at: 1.day.ago)
    related.update!(last_posted_at: 1.minute.from_now)
    personal_candidates =
      matches.map { |topic| { topic_id: topic.id, score: 1.0, seed_id: seed.id } }
    inventory = {
      candidates:
        personal_candidates +
          [
            {
              topic_id: related.id,
              score: 0.0,
              penalty: 0.7,
              penalty_seed_id: negative.id,
              penalty_kind: "semantic",
            },
          ],
      model: PersonalizedFeed::Feed::Retrieval.model_key,
      prepared_at: Time.current.to_i,
    }
    store_inventory(user.id, inventory)
    stub_const(described_class, :FRESH_LIMIT, 1) do
      penalized = described_class.call(user).find { |row| row[:topic_id] == related.id }
      expect(penalized[:source]).to eq("fresh")
      store_inventory(user.id, inventory.merge(candidates: personal_candidates))
      unpenalized = described_class.call(user).find { |row| row[:topic_id] == related.id }

      expect(penalized[:score]).to be < unpenalized[:score]
    end
  end

  it "keeps serving an older pool after refresh fails without extending its expiry" do
    store_inventory(
      user.id,
      {
        candidates: [{ topic_id: related.id, score: 1.0, seed_id: seed.id }],
        prepared_at: 8.days.ago.to_i,
      },
    )
    state = PersonalizedFeed::UserState.find_by(user:)
    expires_at = state.inventory_expires_at
    TopicUser.create!(user:, topic: seed, total_msecs_viewed: 30_000, last_visited_at: Time.current)
    semantic_provider.stubs(:call).raises(StandardError, "retrieval failed")

    expect { PersonalizedFeed::Feed::Prepare.call(user) }.to raise_error(
      StandardError,
      "retrieval failed",
    )

    rows = described_class.call(user)
    expect(rows.find { |row| row[:topic_id] == related.id }[:source]).to eq("personalized")
    expect(state.reload.inventory_expires_at).to eq_time(expires_at)
  end

  it "keeps the displayed snapshot stable until the next visit after preparation" do
    inventory = {
      candidates: [{ topic_id: related.id, score: 1.0, seed_id: seed.id }],
      model: PersonalizedFeed::Feed::Retrieval.model_key,
      prepared_at: Time.current.to_i,
    }
    store_inventory(user.id, inventory)
    snapshot = PersonalizedFeed::Feed::Snapshot.fetch(user)
    store_inventory(user.id, inventory.merge(candidates: []))

    expect(PersonalizedFeed::Feed::Snapshot.fetch(user, snapshot[:token])[:rows]).to eq(
      snapshot[:rows],
    )
    next_visit = PersonalizedFeed::Feed::Snapshot.fetch(user)
    expect(next_visit[:rows]).to be_empty
  end

  it "fills an unprepared, empty, or sparse feed with popular topics after personal matches" do
    TopicHotScore.create!(topic: related, score: 1000)
    popular = { topic_id: related.id, source: "popular" }
    expect(described_class.call(user)).to eq([popular])

    store_inventory(user.id, { candidates: [] })
    expect(described_class.call(user)).to eq([popular])

    store_inventory(
      user.id,
      { candidates: [{ topic_id: seed.id, score: 0.1, seed_id: other_seed.id }] },
    )
    expect(described_class.call(user).map { |row| row.slice(:topic_id, :source) }).to eq(
      [{ topic_id: seed.id, source: "personalized" }, popular],
    )
  end

  it "adds no popular fill when personal matches fill a page" do
    TopicHotScore.create!(topic: Fabricate(:topic_with_op), score: 1000)
    store_inventory(
      user.id,
      {
        candidates:
          [seed, related].map do |topic|
            { topic_id: topic.id, score: 1.0, seed_id: other_seed.id }
          end,
      },
    )

    rows = nil
    stub_const(TopicQuery, :DEFAULT_PER_PAGE_COUNT, 2) { rows = described_class.call(user) }

    expect(rows.map { |row| row[:topic_id] }).to contain_exactly(seed.id, related.id)
  end

  it "does not repeat a personal match in the popular fill" do
    TopicHotScore.create!(topic: related, score: 1000)
    store_inventory(
      user.id,
      { candidates: [{ topic_id: related.id, score: 1.0, seed_id: other_seed.id }] },
    )

    expect(described_class.call(user).map { |row| row.slice(:topic_id, :source) }).to eq(
      [{ topic_id: related.id, source: "personalized" }],
    )
  end

  it "paces recent exploration between personal matches and never leads or ends with it" do
    matches = Fabricate.times(20, :topic_with_op)
    store_inventory(
      user.id,
      {
        candidates:
          matches.map { |topic| { topic_id: topic.id, score: 1.0, seed_id: other_seed.id } },
      },
    )

    rows = described_class.call(user)

    expect(
      rows.select { |row| row[:source] == "personalized" }.map { |row| row[:topic_id] },
    ).to match_array(matches.map(&:id))
    positions = rows.each_index.select { |index| rows[index][:source] == "fresh" }
    expect(positions.first).to be_between(1, 9)
    expect(positions.each_cons(2).map { |left, right| right - left }).to all(be_between(4, 10))
    expect(rows.first[:source]).to eq("personalized")
    expect(rows.last[:source]).to eq("personalized")
  end

  it "prepares a pool without recommendations again after five minutes instead of an hour" do
    store_inventory(
      user.id,
      { candidates: [{ topic_id: related.id, score: 0.0 }], prepared_at: Time.current.to_i },
    )
    expect { described_class.call(user) }.not_to change { Jobs::PersonalizedFeedPrepare.jobs.size }

    freeze_time(5.minutes.from_now)

    expect { described_class.call(user) }.to change { Jobs::PersonalizedFeedPrepare.jobs.size }.by(
      1,
    )
  end

  it "retries feedback preparation after the floor while the pool is still warm" do
    PersonalizedFeed::Feed::Prepare.call(user)
    PersonalizedFeed::Feed::Snapshot.invalidate(user.id)
    expect { described_class.call(user) }.not_to change { Jobs::PersonalizedFeedPrepare.jobs.size }

    freeze_time(5.minutes.from_now)

    expect { described_class.call(user) }.to change { Jobs::PersonalizedFeedPrepare.jobs.size }.by(
      1,
    )
  end
end
