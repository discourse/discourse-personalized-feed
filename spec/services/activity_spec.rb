# frozen_string_literal: true
RSpec.describe PersonalizedFeed::Activity::RecordReading do
  fab!(:user) { Fabricate(:user, refresh_auto_groups: true) }
  fab!(:topic, :topic_with_op)
  before do
    SiteSetting.personalized_feed_enabled = true
    SiteSetting.personalized_feed_allowed_groups = Group::AUTO_GROUPS[:trust_level_0].to_s
  end

  it "captures dated reading with batch and daily caps" do
    10.times { described_class.call(user_id: user.id, topic_id: topic.id, msecs: 100_000) }
    expect(PersonalizedFeed::Engagement.find_by(user:, topic:).reading_msecs).to eq(300_000)
  end

  it "ignores private topics, excluded evidence, and opted-out users" do
    private_topic =
      Fabricate(:topic_with_op, category: Fabricate(:private_category, group: Fabricate(:group)))
    described_class.call(user_id: user.id, topic_id: private_topic.id, msecs: 30_000)
    PersonalizedFeed::Feedback.create!(user:, topic:, excluded_seed: true)
    described_class.call(user_id: user.id, topic_id: topic.id, msecs: 30_000)
    expect(PersonalizedFeed::Engagement.count).to eq(0)
    PersonalizedFeed::Feedback.delete_all
    user.custom_fields[PersonalizedFeed::OPTED_OUT_FIELD] = true
    user.save_custom_fields
    described_class.call(user_id: user.id, topic_id: topic.id, msecs: 30_000)
    expect(PersonalizedFeed::Engagement.count).to eq(0)
  end

  it "uses the core reading path without replacing read tracking" do
    PostTiming.process_timings(user, topic.id, 30_000, [[1, 30_000]])
    expect(TopicUser.find_by(user:, topic:).last_read_post_number).to eq(1)
    expect(PersonalizedFeed::Engagement.find_by(user:, topic:).reading_msecs).to eq(30_000)
  end

  it "selects unnamed seeds from reading without any catalog" do
    described_class.call(user_id: user.id, topic_id: topic.id, msecs: 60_000)
    seeds = PersonalizedFeed::Activity::Seeds.call(user)
    expect(seeds.map { |seed| seed[:topic_id] }).to eq([topic.id])
    PersonalizedFeed::Feedback.create!(user:, topic:, excluded_seed: true)
    expect(PersonalizedFeed::Activity::Seeds.call(user)).to be_empty
  end
end
