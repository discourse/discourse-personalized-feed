# frozen_string_literal: true

# The browser can take over a minute to flush post timings. Keep this
# real-clock probe out of the standard plugin suite.
RSpec.describe PersonalizedFeed::Activity::RecordReading do
  fab!(:reader) { Fabricate(:user, refresh_auto_groups: true, created_at: 1.day.ago) }
  fab!(:category)
  fab!(:seed) { Fabricate(:topic_with_op, category:) }
  fab!(:topic) { Fabricate(:topic_with_op, category:, title: "How to record vocals at home") }

  it "tracks an actual first view, open and sustained read through the core timing client" do
    SiteSetting.personalized_feed_enabled = true
    SiteSetting.personalized_feed_allowed_groups = Group::AUTO_GROUPS[:trust_level_0].to_s
    SiteSetting.ai_embeddings_enabled = false if SiteSetting.respond_to?(:ai_embeddings_enabled=)
    PersonalizedFeed::State.enable_processing(reader)
    PersonalizedFeed::Feedback.create!(user: reader, topic: seed, affinity: 1)
    PersonalizedFeed::Feed::Prepare.call(reader)
    sign_in(reader)

    PageObjects::Pages::PersonalizedTopicFeed.new.visit
    list = PageObjects::Components::TopicList.new
    expect(list).to have_topic(topic)
    metrics = PersonalizedFeed::Feed::Metrics
    try_until_success(
      timeout: 10,
      frequency: 0.1,
      reason: "The row must be seen and the batch submitted",
    ) { expect(metrics.summary).to include(personalized_exposed: 1, personalized_opened: 0) }
    list.visit_topic_with_title(topic.title)
    expect(PageObjects::Pages::Topic.new).to have_post_number(1)
    try_until_success(reason: "The browser submits the open while navigating") do
      expect(metrics.summary).to include(personalized_opened: 1, discovery_reads: 0)
    end
    try_until_success(
      timeout: 90,
      frequency: 0.3,
      reason: "Core periodically sends on-screen post time",
    ) do
      expect(PostTiming.where(user: reader, topic:).sum(:msecs)).to be >= 30_000
      expect(metrics.summary).to include(
        personalized_reads: 1,
        category_topics_reads: 1,
        positions_1_5_reads: 1,
        discovery_reads: 1,
      )
    end
  end
end
