# frozen_string_literal: true

RSpec.describe PersonalizedFeed::PreferencesController do
  fab!(:user) { Fabricate(:user, refresh_auto_groups: true) }
  fab!(:seed, :topic_with_op)
  fab!(:related, :topic_with_op)

  before do
    freeze_time
    SiteSetting.personalized_feed_enabled = true
    SiteSetting.personalized_feed_allowed_groups = Group::AUTO_GROUPS[:trust_level_0].to_s
    SiteSetting.ai_embeddings_enabled = false if SiteSetting.respond_to?(:ai_embeddings_enabled=)
  end

  describe "#index" do
    before { sign_in(user) }

    it "lists active evidence separately from reversible decisions and hides restricted titles" do
      PersonalizedFeed::Feedback.create!(user:, topic: seed, affinity: 1)
      PersonalizedFeed::Feedback.create!(user:, topic: related, affinity: -1, dismissed: true)
      private_topic =
        Fabricate(:topic_with_op, category: Fabricate(:private_category, group: Fabricate(:group)))
      PersonalizedFeed::Feedback.create!(user:, topic: private_topic, excluded_seed: true)

      get "/personalized-feed/preferences.json"

      expect(response.status).to eq(200)
      expect(response.parsed_body["seeds"]).to eq([{ "id" => seed.id, "title" => seed.title }])
      expect(response.parsed_body["choices"]).to contain_exactly(
        include("id" => related.id, "dismissed" => true, "affinity" => -1),
        include("id" => seed.id, "affinity" => 1),
      )
      expect(response.parsed_body).not_to have_key("recommendation_method")
      expect(PersonalizedFeed::UserState.where(user:)).not_to exist
    end

    it "pages choices in a stable order and validates offsets" do
      [seed, related].each do |topic|
        PersonalizedFeed::Feedback.create!(user:, topic:, dismissed: true)
      end
      stub_const(PersonalizedFeed::Feed::Preferences, :PER_PAGE, 1) do
        get "/personalized-feed/preferences.json"
        expect(response.parsed_body).to include("more_choices" => true)
        expect(response.parsed_body["choices"].pluck("id")).to eq([related.id])

        get "/personalized-feed/preferences.json", params: { offset: 1 }
        expect(response.parsed_body).to include("more_choices" => false)
        expect(response.parsed_body["choices"].pluck("id")).to eq([seed.id])

        get "/personalized-feed/preferences.json", params: { offset: -1 }
        expect(response.status).to eq(400)
      end
    end

    it "requires feed access on every route" do
      SiteSetting.personalized_feed_allowed_groups = Group::AUTO_GROUPS[:staff].to_s
      get "/personalized-feed/preferences.json"
      expect(response.status).to eq(404)
      get "/personalized-feed/status.json"
      expect(response.status).to eq(404)
      get "/personalized-feed/interests.json", params: { q: "guitar" }
      expect(response.status).to eq(404)
      get "/personalized.json"
      expect(response.status).to eq(404)
      post "/personalized-feed/prepare.json"
      expect(response.status).to eq(404)
    end
  end

  describe "#interests" do
    it "adds a title match as an explicit interest without reading or opening it" do
      sign_in(user)
      seed.update!(title: "Setting levels for guitar monitors")
      SearchIndexer.with_indexing do
        SearchIndexer.update_topics_index(seed.id, seed.title, "Other instruments")
        SearchIndexer.update_topics_index(related.id, related.title, "Guitar monitors")
      end

      get "/personalized-feed/interests.json", params: { q: "guitar mon" }
      expect(response.status).to eq(200)
      expect(response.parsed_body["topics"]).to eq([{ "id" => seed.id, "title" => seed.title }])
      expect(PersonalizedFeed::Feedback.where(user:)).not_to exist
      expect(PersonalizedFeed::UserState.where(user:)).not_to exist

      put "/personalized-feed/feedback/#{seed.id}.json", params: { mode: "more" }
      get "/personalized-feed/preferences.json"
      expect(response.parsed_body["seeds"].pluck("id")).to eq([seed.id])
      get "/personalized-feed/interests.json", params: { q: "guitar" }
      expect(response.parsed_body["topics"]).to be_empty
    end

    it "only offers eligible discussions without an existing choice" do
      sign_in(user)
      hidden = Fabricate(:topic_with_op, visible: false)
      private_topic =
        Fabricate(:topic_with_op, category: Fabricate(:private_category, group: Fabricate(:group)))
      excluded = Fabricate(:topic_with_op, category: Fabricate(:category))
      SiteSetting.personalized_feed_excluded_categories = excluded.category_id.to_s
      muted = Fabricate(:topic_with_op)
      TopicUser.change(user.id, muted.id, notification_level: TopicUser.notification_levels[:muted])
      PersonalizedFeed::Feedback.create!(user:, topic: seed, excluded_seed: true)
      PersonalizedFeed::Feedback.create!(user:, topic: related, affinity: -1)
      SearchIndexer.with_indexing do
        [seed, related, hidden, private_topic, muted, excluded].each do |topic|
          SearchIndexer.update_topics_index(topic.id, "Guitar #{topic.title}", "")
        end
      end
      get "/personalized-feed/interests.json", params: { q: "guitar" }
      expect(response.status).to eq(200)
      expect(response.parsed_body["topics"]).to be_empty
    end

    it "validates length and type without treating punctuation as search operators" do
      sign_in(user)
      SiteSetting.min_search_term_length = 3
      [" a ", "a" * 101, ["term"]].each do |q|
        get "/personalized-feed/interests.json", params: { q: }
        expect(response.status).to eq(400)
      end
      get "/personalized-feed/interests.json", params: { q: "drums & (guitar's)" }
      expect(response.status).to eq(200)
    end
  end

  describe "#prepare" do
    it "requires login" do
      post "/personalized-feed/prepare.json"
      expect(response.status).to eq(403)
    end

    it "coalesces repeated preparation and privately notifies the reader" do
      sign_in(user)
      expect { 2.times { post "/personalized-feed/prepare.json" } }.to change {
        Jobs::PersonalizedFeedPrepare.jobs.size
      }.by(1)
      expect(response.status).to eq(204)
      args = Jobs::PersonalizedFeedPrepare.jobs.last["args"].first.symbolize_keys
      messages =
        MessageBus.track_publish("/personalized-feed/#{user.id}") do
          Jobs::PersonalizedFeedPrepare.new.execute(args)
        end
      expect(messages.map(&:user_ids)).to eq([[user.id]])
    end

    it "offers a retry after a failed preparation without a usable match" do
      sign_in(user)
      PersonalizedFeed::Collaborative::Neighbors.stubs(:cached_ids).raises(
        StandardError,
        "retrieval failed",
      )
      PersonalizedFeed::Feedback.create!(user:, topic: seed, affinity: 1)
      post "/personalized-feed/prepare.json"
      args = Jobs::PersonalizedFeedPrepare.jobs.last["args"].first.symbolize_keys
      expect { Jobs::PersonalizedFeedPrepare.new.execute(args) }.to raise_error(
        StandardError,
        "retrieval failed",
      )
      get "/personalized-feed/status.json"
      expect(response.parsed_body["preparation_status"]).to eq("failed")
      expect { post "/personalized-feed/prepare.json" }.to change {
        Jobs::PersonalizedFeedPrepare.jobs.size
      }.by(1)
      get "/personalized-feed/status.json"
      expect(response.parsed_body["preparation_status"]).to eq("pending")
    end
  end

  describe "#status" do
    it "requires login" do
      get "/personalized-feed/status.json"
      expect(response.status).to eq(403)
    end

    it "reports preparation state without exposing evidence or requiring embeddings" do
      sign_in(user)
      get "/personalized-feed/status.json"
      expect(response.parsed_body).to eq("preparation_status" => "pending", "prepared_at" => nil)
      store_inventory(user.id, candidates: [{ topic_id: related.id, score: 1.0, seed_id: seed.id }])
      get "/personalized-feed/status.json"
      expect(response.parsed_body).to eq(
        "preparation_status" => "ready",
        "prepared_at" => Time.current.to_i,
      )
    end

    it "distinguishes missing history from history with no eligible matches" do
      sign_in(user)
      store_inventory(user.id, candidates: [])
      get "/personalized-feed/status.json"
      expect(response.parsed_body["preparation_status"]).to eq("no_history")
      PersonalizedFeed::Feedback.create!(user:, topic: seed, affinity: 1)
      get "/personalized-feed/status.json"
      expect(response.parsed_body["preparation_status"]).to eq("no_matches")
      store_inventory(user.id, candidates: [{ topic_id: related.id, score: 1.0, seed_id: seed.id }])
      TopicUser.change(
        user.id,
        related.id,
        notification_level: TopicUser.notification_levels[:muted],
      )
      get "/personalized-feed/status.json"
      expect(response.parsed_body["preparation_status"]).to eq("no_matches")
    end
  end
end
