# frozen_string_literal: true

RSpec.describe PersonalizedFeed::PreferencesController do
  fab!(:user) { Fabricate(:user, refresh_auto_groups: true) }
  fab!(:seed, :topic_with_op)
  fab!(:related, :topic_with_op)
  fab!(:collaborative_group, :group)

  before do
    freeze_time
    SiteSetting.personalized_feed_enabled = true
    SiteSetting.personalized_feed_allowed_groups = Group::AUTO_GROUPS[:trust_level_0].to_s
  end

  describe "#index" do
    before { sign_in(user) }

    it "defaults to semantic recommendations and reports preparation readiness" do
      PersonalizedFeed::Semantic::Neighbors.stubs(:model_key).returns("test-model")

      get "/personalized-feed/preferences.json"
      expect(response.parsed_body).to include(
        "recommendation_method" => "semantic",
        "preparation_status" => "pending",
      )
      expect(PersonalizedFeed::UserState.where(user:)).not_to exist

      store_inventory(user.id, { candidates: [{ topic_id: related.id, score: 1.0 }] })
      get "/personalized-feed/preferences.json"
      expect(response.parsed_body).to include(
        "recommendation_method" => "semantic",
        "preparation_status" => "ready",
        "prepared_at" => Time.current.to_i,
      )
    end

    it "distinguishes absent history from history with no eligible matches" do
      PersonalizedFeed::Semantic::Neighbors.stubs(:model_key).returns("test-model")
      store_inventory(user.id, { candidates: [] })

      get "/personalized-feed/preferences.json"
      expect(response.parsed_body["preparation_status"]).to eq("no_history")

      PersonalizedFeed::Feedback.create!(user:, topic: seed, affinity: 1)
      get "/personalized-feed/preferences.json"
      expect(response.parsed_body["preparation_status"]).to eq("no_matches")

      store_inventory(
        user.id,
        { candidates: [{ topic_id: related.id, score: 1.0, seed_id: seed.id }] },
      )
      TopicUser.change(
        user.id,
        related.id,
        notification_level: TopicUser.notification_levels[:muted],
      )
      get "/personalized-feed/preferences.json"
      expect(response.parsed_body["preparation_status"]).to eq("no_matches")
    end

    it "reports unavailable semantic retrieval and explicit opt-out separately" do
      SiteSetting.ai_embeddings_enabled = false
      get "/personalized-feed/preferences.json"
      expect(response.parsed_body["preparation_status"]).to eq("unavailable")

      put "/personalized-feed/opt-out.json", params: { disabled: true }
      get "/personalized-feed/preferences.json"
      expect(response.parsed_body).to include(
        "preparation_status" => "disabled",
        "personalization_disabled" => true,
      )
    end

    it "reports failed preparation instead of leaving the reader waiting indefinitely" do
      PersonalizedFeed::Semantic::Neighbors.stubs(:model_key).returns("test-model")
      PersonalizedFeed::Semantic::Neighbors.stubs(:call).raises(StandardError, "retrieval failed")
      PersonalizedFeed::Feedback.create!(user:, topic: seed, affinity: 1)
      post "/personalized-feed/prepare.json"
      job_args = Jobs::PersonalizedFeedPrepare.jobs.last["args"].first.symbolize_keys

      expect { Jobs::PersonalizedFeedPrepare.new.execute(job_args) }.to raise_error(
        StandardError,
        "retrieval failed",
      )

      get "/personalized-feed/preferences.json"
      expect(response.parsed_body["preparation_status"]).to eq("failed")

      expect { post "/personalized-feed/prepare.json" }.to change {
        Jobs::PersonalizedFeedPrepare.jobs.size
      }.by(1)
      get "/personalized-feed/preferences.json"
      expect(response.parsed_body["preparation_status"]).to eq("pending")
    end

    it "requires feed access even for members of a collaborative group" do
      collaborative_group.add(user)
      SiteSetting.personalized_feed_collaborative_groups = collaborative_group.id.to_s
      SiteSetting.personalized_feed_allowed_groups = Group::AUTO_GROUPS[:staff].to_s

      get "/personalized-feed/preferences.json"
      expect(response.status).to eq(404)
      get "/personalized-feed/status.json"
      expect(response.status).to eq(404)
      get "/personalized.json"
      expect(response.status).to eq(404)
      post "/personalized-feed/prepare.json"
      expect(response.status).to eq(404)
    end

    it "switches from a semantic pool to real co-like recommendations without embeddings" do
      PersonalizedFeed::Semantic::Neighbors.stubs(:model_key).returns("test-model")
      semantic_match = Fabricate(:topic_with_op)
      store_inventory(user.id, { candidates: [{ topic_id: semantic_match.id, score: 1.0 }] })
      get "/personalized.json"
      expect(response.parsed_body.dig("topic_list", "topics").map { |topic| topic["id"] }).to eq(
        [semantic_match.id],
      )
      previous_snapshot =
        response.parsed_body.dig("topic_list", "topics", 0, "personalized_snapshot")

      collaborative_group.add(user)
      SiteSetting.personalized_feed_collaborative_groups = collaborative_group.id.to_s
      SiteSetting.ai_embeddings_enabled = false
      TopicUser.create!(
        user:,
        topic: seed,
        total_msecs_viewed: 30_000,
        last_visited_at: Time.current,
      )
      likers = Fabricate.times(2, :user)
      [seed, related].each do |topic|
        likers.each { |liker| Fabricate(:post_action, user: liker, post: topic.first_post) }
      end

      get "/personalized.json", params: { snapshot: previous_snapshot }
      expect(response.status).to eq(404)
      get "/personalized.json"
      expect(response.parsed_body.dig("topic_list", "topics")).to be_empty
      get "/personalized-feed/preferences.json"
      expect(response.parsed_body).to include(
        "recommendation_method" => "collaborative",
        "preparation_status" => "pending",
        "embeddings_available" => false,
      )

      job_args = Jobs::PersonalizedFeedPrepare.jobs.last["args"].first.symbolize_keys
      Jobs::PersonalizedFeedPrepare.new.execute(job_args)

      get "/personalized.json"
      expect(response.parsed_body.dig("topic_list", "topics")).to contain_exactly(
        include("id" => related.id, "personalized_reasons" => [{ "kind" => "collaborative" }]),
      )
      get "/personalized-feed/preferences.json"
      expect(response.parsed_body).to include(
        "recommendation_method" => "collaborative",
        "preparation_status" => "ready",
      )

      get "/personalized.json"
      collaborative_snapshot =
        response.parsed_body.dig("topic_list", "topics", 0, "personalized_snapshot")
      collaborative_group.remove(user)
      PersonalizedFeed::Semantic::Neighbors.stubs(:call).returns([semantic_match.id])

      get "/personalized.json", params: { snapshot: collaborative_snapshot }
      expect(response.status).to eq(404)
      get "/personalized.json"
      expect(response.parsed_body.dig("topic_list", "topics")).to be_empty
      job_args = Jobs::PersonalizedFeedPrepare.jobs.last["args"].first.symbolize_keys
      Jobs::PersonalizedFeedPrepare.new.execute(job_args)

      get "/personalized.json"
      expect(response.parsed_body.dig("topic_list", "topics")).to contain_exactly(
        include("id" => semantic_match.id, "personalized_reasons" => [{ "kind" => "semantic" }]),
      )
    end
  end

  describe "#prepare" do
    it "requires login" do
      post "/personalized-feed/prepare.json"
      expect(response.status).to eq(403)
    end

    it "queues preparation once and respects opt-out" do
      sign_in(user)
      PersonalizedFeed::Semantic::Neighbors.stubs(:model_key).returns("test-model")

      expect { post "/personalized-feed/prepare.json" }.to change {
        Jobs::PersonalizedFeedPrepare.jobs.size
      }.by(1)
      expect(response.status).to eq(204)
      expect { post "/personalized-feed/prepare.json" }.not_to change {
        Jobs::PersonalizedFeedPrepare.jobs.size
      }

      put "/personalized-feed/opt-out.json", params: { disabled: true }
      expect { post "/personalized-feed/prepare.json" }.not_to change {
        Jobs::PersonalizedFeedPrepare.jobs.size
      }
      expect(response.status).to eq(204)
    end
  end

  describe "#status" do
    it "requires login" do
      get "/personalized-feed/status.json"
      expect(response.status).to eq(403)
    end

    it "reports preparation state without loading interest evidence" do
      sign_in(user)
      PersonalizedFeed::Semantic::Neighbors.stubs(:model_key).returns("test-model")

      get "/personalized-feed/status.json"

      expect(response.status).to eq(200)
      expect(response.parsed_body).to eq(
        "recommendation_method" => "semantic",
        "preparation_status" => "pending",
        "prepared_at" => nil,
        "personalization_disabled" => false,
      )
    end
  end
end
