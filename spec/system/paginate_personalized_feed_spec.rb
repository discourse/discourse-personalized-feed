# frozen_string_literal: true

RSpec.describe "Paginate the personalized feed" do
  fab!(:reader) { Fabricate(:user, refresh_auto_groups: true) }
  fab!(:category)
  fab!(:seed, :topic_with_op)
  fab!(:discussions) { Fabricate.times(34, :topic_with_op, category:) }

  let(:feed) { PageObjects::Pages::PersonalizedTopicFeed.new }
  let(:topics) { PageObjects::Components::TopicList.new }
  let(:metrics) { PersonalizedFeed::Feed::Metrics }

  before do
    SiteSetting.personalized_feed_enabled = true
    SiteSetting.personalized_feed_allowed_groups = Group::AUTO_GROUPS[:trust_level_0].to_s
    store_inventory(
      reader.id,
      candidates: discussions.map { |topic| { topic_id: topic.id, score: 1.0, seed_id: seed.id } },
    )
    sign_in(reader)
  end

  it "keeps the delivered order and omits a newly muted topic while scrolling" do
    feed.visit
    expect(feed).to have_recommendations(count: 30)
    expect(topics).to have_no_topic(discussions.first)

    TopicUser.change(
      reader.id,
      discussions.first.id,
      notification_level: TopicUser.notification_levels[:muted],
    )
    feed.scroll_to_last_recommendation
    expect(feed).to have_recommendations(count: 33)
    expect(topics).to have_topic(discussions.second)
    expect(topics).to have_no_topic(discussions.first)
    expect(metrics.summary).to include(
      visits: 1,
      personalized_served: 33,
      personalized_first_page: 30,
      positions_11_plus_served: 20,
    )
  end

  it "keeps the first page usable after eviction and lets the reader request a new list" do
    feed.visit
    expect(feed).to have_recommendations(count: 30)
    Discourse.redis.del(PersonalizedFeed::State.transient_key(reader.id, "rankings"))
    feed.scroll_to_last_recommendation
    expect(feed).to have_expired_page
    expect(feed).to have_recommendations(count: 30)
    expect(metrics.summary[:visits]).to eq(1)

    feed.refresh_list
    expect(feed).to have_no_expired_page
    expect(metrics.summary[:visits]).to eq(2)
    feed.scroll_to_last_recommendation
    expect(feed).to have_recommendations(count: 34)
    expect(topics).to have_topic(discussions.first)
  end
end
