# frozen_string_literal: true

RSpec.describe "personalized topic list" do
  fab!(:user) { Fabricate(:user, refresh_auto_groups: true) }
  fab!(:interest) do
    Fabricate(:personalized_feed_interest, name: "Mobile devices", slug: "mobile-devices")
  end
  fab!(:personalized_topic) { Fabricate(:topic_with_op, title: "A practical iPhone guide") }
  fab!(:candidate) do
    Fabricate(:personalized_feed_topic_candidate, interest:, topic: personalized_topic, score: 0.9)
  end
  fab!(:user_interest) do
    Fabricate(:personalized_feed_user_interest, user:, interest:, inferred_weight: 80)
  end
  fab!(:hot_topic, :topic_with_op)
  fab!(:hot_score) { Fabricate(:personalized_feed_topic_hot_score, topic: hot_topic, score: 10.0) }

  before do
    SiteSetting.personalized_feed_enabled = true
    SiteSetting.personalized_feed_allowed_groups = Group::AUTO_GROUPS[:trust_level_0].to_s
  end

  describe "GET /personalized" do
    it "requires authentication" do
      get "/personalized.json"

      expect(response.status).to eq(403)
    end

    it "is not found when the plugin is disabled" do
      SiteSetting.personalized_feed_enabled = false
      sign_in(user)

      get "/personalized.json"

      expect(response.status).to eq(404)
    end

    it "is not found for a user outside the allowed groups" do
      SiteSetting.personalized_feed_allowed_groups = Group::AUTO_GROUPS[:staff].to_s
      sign_in(user)

      get "/personalized.json"

      expect(response.status).to eq(404)
    end

    it "records an impression for every served topic" do
      sign_in(user)

      get "/personalized.json"

      expect(
        PersonalizedFeed::Impression.where(user:).pluck(:topic_id, :position),
      ).to contain_exactly([personalized_topic.id, 0], [hot_topic.id, 1])
    end

    it "serves the non-personalized blend to a user who opted out" do
      user.custom_fields[PersonalizedFeed::OPTED_OUT_FIELD] = true
      user.save_custom_fields
      sign_in(user)

      get "/personalized.json"

      topic_ids = response.parsed_body.dig("topic_list", "topics").map { |topic| topic["id"] }
      expect(topic_ids).to eq([hot_topic.id])
    end

    it "returns a standard topic list ranked by feed score with reasons" do
      sign_in(user)

      get "/personalized.json"

      expect(response.status).to eq(200)
      topics = response.parsed_body.dig("topic_list", "topics")
      expect(topics.map { |topic| topic["id"] }).to eq([personalized_topic.id, hot_topic.id])
      expect(topics.first["personalized_reasons"]).to contain_exactly(
        a_hash_including(
          "kind" => "interest",
          "interest_id" => interest.id,
          "interest_name" => interest.name,
        ),
      )
      expect(topics.last["personalized_reasons"]).to contain_exactly(
        a_hash_including("kind" => "hot"),
      )
    end

    it "renders the application shell for full page loads" do
      sign_in(user)

      get "/personalized"

      expect(response.status).to eq(200)
      expect(response.media_type).to eq("text/html")
    end

    it "returns an empty page beyond the ranked results" do
      sign_in(user)

      get "/personalized.json", params: { page: 1 }

      expect(response.status).to eq(200)
      expect(response.parsed_body.dig("topic_list", "topics")).to be_empty
    end

    it "omits candidates from muted interests while keeping hot discovery" do
      Fabricate(:personalized_feed_user_interest_override, user:, interest:, mode: :muted)
      sign_in(user)

      get "/personalized.json"

      topic_ids = response.parsed_body.dig("topic_list", "topics").map { |topic| topic["id"] }
      expect(topic_ids).to eq([hot_topic.id])
    end

    it "excludes topics the user cannot see" do
      restricted_category = Fabricate(:private_category, group: Fabricate(:group))
      restricted_topic = Fabricate(:topic_with_op, category: restricted_category)
      Fabricate(:personalized_feed_topic_candidate, interest:, topic: restricted_topic, score: 1.0)
      sign_in(user)

      get "/personalized.json"

      topic_ids = response.parsed_body.dig("topic_list", "topics").map { |topic| topic["id"] }
      expect(topic_ids).to eq([personalized_topic.id, hot_topic.id])
    end

    it "excludes administrator-excluded categories from every feed input" do
      excluded_category = Fabricate(:category)
      excluded_topic = Fabricate(:topic_with_op, category: excluded_category)
      Fabricate(:personalized_feed_topic_candidate, interest:, topic: excluded_topic, score: 1.0)
      Fabricate(:personalized_feed_topic_hot_score, topic: excluded_topic, score: 100.0)
      SiteSetting.personalized_feed_excluded_categories = excluded_category.id.to_s
      sign_in(user)

      get "/personalized.json"

      topic_ids = response.parsed_body.dig("topic_list", "topics").map { |topic| topic["id"] }
      expect(topic_ids).to eq([personalized_topic.id, hot_topic.id])
    end
  end
end
