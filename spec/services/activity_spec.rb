# frozen_string_literal: true
RSpec.describe PersonalizedFeed::Activity::RecordReading do
  fab!(:user) { Fabricate(:user, refresh_auto_groups: true) }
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
    PersonalizedFeed::State.activate(user)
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
    PersonalizedFeed::State.activate(user)
    100.times { |i| described_class.call(user_id: user.id, topic_id: i + 1, msecs: 1000) }
    expect(buffer.size).to eq(PersonalizedFeed::State::PENDING_LIMIT)
    old = buffer
    freeze_time(2.days.from_now) do
      described_class.call(user_id: user.id, topic_id: 999, msecs: 10_000)
      expect(buffer).to eq(old)
    end
  end

  it "uses core reading without replacing it and filters private/excluded buffered IDs before profiling" do
    PersonalizedFeed::State.activate(user)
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

  it "does not resurrect a buffer after opt-out, deletion, or master disable" do
    PersonalizedFeed::State.activate(user)
    PersonalizedFeed::State.invalidate(user.id, opted_out: true)
    described_class.call(user_id: user.id, topic_id: topic.id, msecs: 30_000)
    expect(buffer).to be_empty
    Discourse.redis.del(PersonalizedFeed::State.key(user.id))
    described_class.call(user_id: user.id, topic_id: topic.id, msecs: 30_000)
    expect(buffer).to be_empty
    PersonalizedFeed::State.activate(user)
    SiteSetting.personalized_feed_enabled = false
    described_class.call(user_id: user.id, topic_id: topic.id, msecs: 30_000)
    expect(buffer).to be_empty
  end
end
