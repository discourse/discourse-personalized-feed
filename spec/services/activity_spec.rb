# frozen_string_literal: true
RSpec.describe PersonalizedFeed::Activity::RecordReading do
  fab!(:user) { Fabricate(:user, refresh_auto_groups: true, created_at: 2.days.ago) }
  fab!(:topic, :topic_with_op)
  before do
    SiteSetting.personalized_feed_enabled = true
    SiteSetting.personalized_feed_allowed_groups = Group::AUTO_GROUPS[:trust_level_0].to_s
  end

  def buffer
    PersonalizedFeed::State.read(user.id, "pending", {})
  end

  it "does not collect or schedule work for people who have never used the feed" do
    job_count = Jobs::PersonalizedFeedPrepare.jobs.size
    described_class.call(user_id: user.id, topic_id: topic.id, msecs: 30_000)
    expect(buffer).to be_empty
    expect(Jobs::PersonalizedFeedPrepare.jobs.size).to eq(job_count)
    expect(Discourse.redis.exists?(PersonalizedFeed::State.key(user.id))).to eq(false)
  end

  it "coalesces readings with no SQL or background enqueue" do
    PersonalizedFeed::State.enable_processing(user)
    job_count = Jobs::PersonalizedFeedPrepare.jobs.size
    topic_id = topic.id
    statements = []
    callback = ->(*args) { statements << args.last[:sql] }
    ActiveSupport::Notifications.subscribed(callback, /\Asql\.(active_record|mini_sql)\z/) do
      20.times { described_class.call(user_id: user.id, topic_id: topic_id, msecs: 30_000) }
    end
    expect(statements).to be_empty
    expect(Jobs::PersonalizedFeedPrepare.jobs.size).to eq(job_count)
    expect(buffer[topic.id.to_s.to_sym][:msecs]).to eq(300_000)
  end

  it "bounds the pending buffer and expires activity collection without feed visits" do
    PersonalizedFeed::State.enable_processing(user)
    100.times { |i| described_class.call(user_id: user.id, topic_id: i + 1, msecs: 1000) }
    expect(buffer.size).to eq(PersonalizedFeed::State::PENDING_LIMIT)
    old = buffer
    freeze_time(2.days.from_now) do
      described_class.call(user_id: user.id, topic_id: 999, msecs: 10_000)
      expect(buffer).to eq(old)
    end
  end

  it "honors an existing processing window and renews it with the new field" do
    freeze_time
    Discourse.redis.hset(
      PersonalizedFeed::State.key(user.id),
      "enabled",
      "1",
      "active_until",
      1.hour.from_now.to_i,
    )
    expect(PersonalizedFeed::State.processing_enabled?(user.id)).to eq(true)
    described_class.call(user_id: user.id, topic_id: topic.id, msecs: 1000)
    expect(buffer[topic.id.to_s.to_sym][:msecs]).to eq(1000)

    freeze_time(1.hour.from_now)
    expect(PersonalizedFeed::State.processing_enabled?(user.id)).to eq(false)
    described_class.call(user_id: user.id, topic_id: topic.id, msecs: 1000)
    expect(buffer[topic.id.to_s.to_sym][:msecs]).to eq(1000)

    PersonalizedFeed::State.enable_processing(user)
    expect(PersonalizedFeed::State.processing_enabled?(user.id)).to eq(true)
    described_class.call(user_id: user.id, topic_id: topic.id, msecs: 1000)
    expect(buffer[topic.id.to_s.to_sym][:msecs]).to eq(2000)
  end

  it "uses core reading without replacing it and filters private/excluded buffered IDs before profiling" do
    PersonalizedFeed::State.enable_processing(user)
    PostTiming.process_timings(user, topic.id, 30_000, [[1, 30_000]])
    expect(TopicUser.find_by(user:, topic:).last_read_post_number).to eq(1)
    expect(buffer[topic.id.to_s.to_sym][:msecs]).to eq(30_000)
    private_topic =
      Fabricate(:topic_with_op, category: Fabricate(:private_category, group: Fabricate(:group)))
    described_class.call(user_id: user.id, topic_id: private_topic.id, msecs: 30_000)
    expect(
      PersonalizedFeed::Activity::Seeds
        .call(user, profile: PersonalizedFeed::Activity::Seeds.profile(user)[:rows])
        .map { |s| s[:topic_id] },
    ).to eq([topic.id])
    PersonalizedFeed::Feedback.create!(user:, topic:, excluded_seed: true)
    expect(
      PersonalizedFeed::Activity::Seeds.call(
        user,
        profile: PersonalizedFeed::Activity::Seeds.profile(user)[:rows],
      ),
    ).to be_empty
  end

  it "counts only the first timing for a valid post in a batch" do
    PersonalizedFeed::State.enable_processing(user)
    PostTiming.process_timings(user, topic.id, 60_000, [[1, 8000], [1, 54_000], [900, 60_000]])
    expect(buffer[topic.id.to_s.to_sym][:msecs]).to eq(8000)
  end

  it "limits reading credit to the age of a new account" do
    freeze_time
    user.update_column(:created_at, 5.seconds.ago)
    PersonalizedFeed::State.enable_processing(user)
    PostTiming.process_timings(user, topic.id, 60_000, [[1, 60_000]])
    expect(buffer[topic.id.to_s.to_sym][:msecs]).to eq(5000)
  end

  it "rescues eligibility failures after core reading is saved" do
    PersonalizedFeed.stubs(:enabled_for?).raises(StandardError, "eligibility failed")
    Discourse.expects(:warn_exception).with(
      instance_of(StandardError),
      message: "Personalized feed: reading capture failed",
    )

    expect { PostTiming.process_timings(user, topic.id, 30_000, [[1, 30_000]]) }.not_to raise_error
    expect(TopicUser.find_by(user:, topic:).last_read_post_number).to eq(1)
  end

  it "does not swallow core reading failures" do
    UserStat.stubs(:update_time_read!).raises(StandardError, "core reading failed")
    PersonalizedFeed::Activity::RecordReading.expects(:call).never

    expect { PostTiming.process_timings(user, topic.id, 30_000, [[1, 30_000]]) }.to raise_error(
      StandardError,
      "core reading failed",
    )
  end

  it "does not resurrect a buffer after deletion or master disable" do
    Discourse.redis.del(PersonalizedFeed::State.key(user.id))
    described_class.call(user_id: user.id, topic_id: topic.id, msecs: 30_000)
    expect(buffer).to be_empty
    PersonalizedFeed::State.enable_processing(user)
    SiteSetting.personalized_feed_enabled = false
    described_class.call(user_id: user.id, topic_id: topic.id, msecs: 30_000)
    expect(buffer).to be_empty
  end
end
