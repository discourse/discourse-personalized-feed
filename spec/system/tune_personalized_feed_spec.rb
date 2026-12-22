# frozen_string_literal: true

RSpec.describe "Tune the personalized feed" do
  include ThemeScreenshotMarker

  fab!(:reader) { Fabricate(:user, refresh_auto_groups: true) }
  fab!(:recording) { Fabricate(:category, name: "Recording", color: "0088CC") }
  fab!(:mixing) { Fabricate(:category, name: "Mixing", color: "9EB83B") }
  fab!(:seed) do
    Fabricate(
      :topic_with_op,
      category: recording,
      title: "Choosing microphones for a small recording room",
    )
  end
  fab!(:topic) do
    Fabricate(
      :topic_with_op,
      category: recording,
      views: 213,
      title: "How do you keep cymbals out of a vocal mic?",
    )
  end
  fab!(:other) do
    Fabricate(
      :topic_with_op,
      category: recording,
      views: 582,
      title: "A guide to recording drums at home",
    )
  end
  let(:feed) { PageObjects::Pages::PersonalizedTopicFeed.new }
  let(:topics) { PageObjects::Components::TopicList.new }

  before do
    SiteSetting.personalized_feed_enabled = true
    SiteSetting.personalized_feed_allowed_groups = Group::AUTO_GROUPS[:trust_level_0].to_s
    store_inventory(
      reader.id,
      candidates: [
        { topic_id: topic.id, score: 1.0, seed_id: seed.id },
        { topic_id: other.id, score: 0.5, seed_id: seed.id },
      ],
    )
    PersonalizedFeed::UserState.find_by(user: reader).update!(
      profile: [{ topic_id: seed.id, score: 2.0, at: Time.current.to_i }],
      profile_expires_at: 1.day.from_now,
    )
    sign_in(reader)
  end

  it "lets a new reader start with one public discussion before they have reading history" do
    PersonalizedFeed::UserState.where(user: reader).delete_all
    SiteSetting.ai_embeddings_enabled = false if SiteSetting.respond_to?(:ai_embeddings_enabled=)
    tag = Fabricate(:tag)
    seed.tags << tag
    topic.tags << tag
    SearchIndexer.with_indexing { SearchIndexer.update_topics_index(seed.id, seed.title, "") }
    PersonalizedFeed::State.enable_processing(reader)
    PersonalizedFeed::Feed::Prepare.call(reader)
    feed.visit
    expect(feed).to have_start_button
    screenshot_marker(label: "personalized-feed-start")
    feed.start
    feed.search_interests("microphones")
    expect(feed).to have_match(seed)
    screenshot_marker(label: "personalized-feed-search")
    feed.add_interest(seed)
    expect(feed).to have_interest(seed.title)
    feed.close_preferences

    PersonalizedFeed::Feed::Prepare.call(reader)
    expect(topics).to have_topic(topic)
    feed.open_options(topic)
    expect(feed).to have_reason(seed.title)
  end

  if Plugin::Instance.method_defined?(:register_homepage) &&
       Plugin::Instance
         .instance_method(:register_homepage)
         .parameters
         .any? { |_, name| name == :available }
    context "when the site selects For you as its homepage" do
      before do
        SiteSetting.has_login_hint = false
        SiteSetting.top_menu = "latest|new|top"
        SiteSetting.default_homepage = "personalized"
      end

      it "shows a single visit to an eligible member" do
        visit "/"
        expect(feed).to have_tuning_controls
        expect(topics).to have_topic(topic)
        expect(PersonalizedFeed::Feed::Metrics.summary[:visits]).to eq(1)
      end

      it "loads the usual homepage without feed controls for other members" do
        SiteSetting.personalized_feed_allowed_groups = Group::AUTO_GROUPS[:staff].to_s
        visit "/"
        expect(topics).to have_topic(topic)
        expect(feed).to have_no_tuning_controls
        expect(PersonalizedFeed::Feed::Metrics.summary[:visits]).to eq(0)
      end
    end
  end

  it "counts an opened recommendation after navigating to its topic" do
    feed.visit
    expect(topics).to have_topic(topic)
    topics.visit_topic_with_title(topic.title)
    try_until_success(reason: "The browser submits the open when navigating away") do
      expect(PersonalizedFeed::Feed::Metrics.summary).to include(
        personalized_served: 2,
        personalized_opened: 1,
        discovery_opens: 1,
      )
    end
  end

  it "lets a reader inspect a recommendation and restore a hidden topic after reloading" do
    SiteSetting.tagging_enabled = true
    drums = Fabricate(:tag, name: "drums")
    [topic, other].each { |discussion| discussion.tags << drums }
    Fabricate.times(2, :post, topic:)
    Fabricate(:post, topic: other)
    titles = [
      "Getting a consistent snare sound in a live room",
      "The room mic sounds better in mono. What should I check?",
      "Finding space for an acoustic guitar in a busy chorus",
      "Matching vocal levels across different takes",
      "When do you commit to compression on the way in?",
      "Feedback on a first mix with a live rhythm section",
    ]
    candidates =
      titles.each_with_index.map do |title, index|
        category = index.even? ? recording : mixing
        discussion = Fabricate(:topic_with_op, title:, category:, views: 33 * (index + 1))
        Fabricate(:post, topic: discussion) if index.even?
        discussion.update!(bumped_at: (index + 1).hours.ago, last_posted_at: (index + 1).hours.ago)
        { topic_id: discussion.id, score: 0.45 - 0.05 * index, seed_id: seed.id }
      end
    inventory = PersonalizedFeed::UserState.find_by(user: reader)
    store_inventory(reader.id, candidates: inventory.candidates + candidates)

    feed.visit
    expect(topics).to have_topic(topic)
    expect(topics).to have_topic(other)
    expect(feed).to have_recommendations(count: 8)
    screenshot_marker(label: "personalized-feed-list")

    feed.open_options(topic)
    expect(feed).to have_reason(seed.title)
    screenshot_marker(label: "personalized-feed-reason")
    feed.hide_topic
    expect(topics).to have_no_topic(topic)

    page.refresh
    expect(topics).to have_topic(other)
    expect(topics).to have_no_topic(topic)
    feed.tune
    expect(feed).to have_interest(seed.title)
    screenshot_marker(label: "personalized-feed-interests")
    feed.choose_preferences
    expect(feed).to have_choice(topic.title)
    screenshot_marker(label: "personalized-feed-choices")
    feed.unhide(topic)
    expect(feed).to have_no_choices
    feed.close_preferences
    expect(topics).to have_topic(topic)
  end
end
