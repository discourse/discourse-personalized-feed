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

    it "reports unavailable semantic retrieval" do
      SiteSetting.ai_embeddings_enabled = false
      get "/personalized-feed/preferences.json"
      expect(response.parsed_body["preparation_status"]).to eq("unavailable")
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
      SiteSetting.personalized_feed_default_method = "collaborative"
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
      SiteSetting.personalized_feed_default_method = "collaborative"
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
      SiteSetting.personalized_feed_default_method = "semantic"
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

  describe "#update" do
    before do
      sign_in(user)
      PersonalizedFeed::Semantic::Neighbors.stubs(:model_key).returns("test-model")
    end

    it "restricts method choice to authorized testers with feed access" do
      put "/personalized-feed/preferences.json", params: { method: "collaborative" }
      expect(response.status).to eq(403)
      SiteSetting.personalized_feed_method_choice_groups = collaborative_group.id.to_s
      collaborative_group.add(user)
      put "/personalized-feed/preferences.json", params: { method: "unknown" }
      expect(response.status).to eq(400)
      put "/personalized-feed/preferences.json", params: { method: "collaborative" }
      expect(response.status).to eq(200)
      expect(response.parsed_body).to include(
        "recommendation_method" => "collaborative",
        "can_choose_method" => true,
      )

      collaborative_group.remove(user)
      get "/personalized-feed/status.json"
      expect(response.parsed_body).to include(
        "recommendation_method" => "semantic",
        "can_choose_method" => false,
      )
      SiteSetting.personalized_feed_allowed_groups = Group::AUTO_GROUPS[:staff].to_s
      put "/personalized-feed/preferences.json", params: { method: "semantic" }
      expect(response.status).to eq(404)
    end

    it "reuses both prepared feeds and keeps issued interaction attribution across switches" do
      SiteSetting.personalized_feed_method_choice_groups = collaborative_group.id.to_s
      collaborative_group.add(user)
      PersonalizedFeed::Feedback.create!(user:, topic: seed, affinity: 1)
      PersonalizedFeed::Semantic::Neighbors.stubs(:call).returns([related.id])
      PersonalizedFeed::Collaborative::Neighbors.stubs(:call).returns([seed.id])
      post "/personalized-feed/prepare.json"
      Jobs::PersonalizedFeedPrepare.new.execute(
        Jobs::PersonalizedFeedPrepare.jobs.last["args"].first.symbolize_keys,
      )
      get "/personalized.json"
      snapshot = response.parsed_body.dig("topic_list", "topics", 0, "personalized_snapshot")

      put "/personalized-feed/preferences.json", params: { method: "collaborative" }
      messages =
        MessageBus.track_publish("/personalized-feed/#{user.id}") do
          Jobs::PersonalizedFeedPrepare.new.execute(
            Jobs::PersonalizedFeedPrepare.jobs.last["args"].first.symbolize_keys,
          )
        end
      expect(messages).to be_present
      expect(messages.last.user_ids).to eq([user.id])
      get "/personalized.json"
      expect(
        response.parsed_body.dig("topic_list", "topics").map { |topic| topic["id"] },
      ).to include(seed.id)

      expect do
        put "/personalized-feed/preferences.json", params: { method: "semantic" }
      end.not_to change { Jobs::PersonalizedFeedPrepare.jobs.size }
      expect(response.parsed_body["preparation_status"]).to eq("ready")
      get "/personalized.json"
      expect(
        response.parsed_body.dig("topic_list", "topics").map { |topic| topic["id"] },
      ).to include(related.id)
      post "/personalized-feed/events.json",
           params: {
             events: [{ topic_id: related.id, snapshot: snapshot, kind: "opened" }],
           }
      expect(response.status).to eq(204)
      PersonalizedFeed::Feed::Metrics.flush!
      expect(PersonalizedFeed::Feed::Metrics.summary[:by_method]["semantic"][:opened]).to eq(1)
    end
  end

  describe "#prepare" do
    it "requires login" do
      post "/personalized-feed/prepare.json"
      expect(response.status).to eq(403)
    end

    it "coalesces repeated preparation requests" do
      sign_in(user)
      PersonalizedFeed::Semantic::Neighbors.stubs(:model_key).returns("test-model")

      expect { post "/personalized-feed/prepare.json" }.to change {
        Jobs::PersonalizedFeedPrepare.jobs.size
      }.by(1)
      expect(response.status).to eq(204)
      expect { post "/personalized-feed/prepare.json" }.not_to change {
        Jobs::PersonalizedFeedPrepare.jobs.size
      }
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
        "can_choose_method" => false,
      )
    end
  end
end
