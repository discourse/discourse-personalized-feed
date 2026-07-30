# frozen_string_literal: true

RSpec.describe PersonalizedFeed::AdminController do
  fab!(:admin)
  fab!(:user)

  before { SiteSetting.personalized_feed_enabled = true }

  describe "GET /admin/personalized-feed.json" do
    it "rejects a non-administrator" do
      sign_in(user)

      get "/admin/personalized-feed.json"

      expect(response.status).to eq(403)
    end

    it "returns the governed catalog to an administrator" do
      interest = Fabricate(:personalized_feed_interest, name: "Photography")
      proposal = Fabricate(:personalized_feed_interest_proposal, name: "Cameras")
      source = Fabricate(:personalized_feed_editorial_source, name: "Staff picks")
      sign_in(admin)

      get "/admin/personalized-feed.json"

      expect(response.status).to eq(200)
      expect(response.parsed_body).to include(
        "interests" => [a_hash_including("id" => interest.id, "name" => "Photography")],
        "proposals" => [a_hash_including("id" => proposal.id, "name" => "Cameras")],
        "editorial_sources" => [a_hash_including("id" => source.id, "name" => "Staff picks")],
      )
    end

    it "reports feed quality metrics from recorded impressions" do
      topic = Fabricate(:topic_with_op)
      Fabricate(:personalized_feed_impression, user:, topic:)
      Fabricate(:personalized_feed_impression, user:, topic:, clicked_at: Time.current)
      sign_in(admin)

      get "/admin/personalized-feed.json"

      expect(response.parsed_body["metrics"]).to include(
        "impressions" => 2,
        "clicks" => 1,
        "ctr" => 0.5,
        "distinct_users" => 1,
      )
      expect(response.parsed_body.dig("metrics", "daily").first).to include(
        "impressions" => 2,
        "clicks" => 1,
        "users" => 1,
      )
    end
  end

  describe "POST /admin/personalized-feed/analyze.json" do
    it "enqueues a background analysis instead of running it inline" do
      sign_in(admin)

      expect_enqueued_with(job: :personalized_feed_analyze) do
        post "/admin/personalized-feed/analyze.json"
      end
      expect(response.status).to eq(200)
    end
  end

  describe "catalog mutations" do
    before { sign_in(admin) }

    it "creates, pauses, and removes an interest" do
      post "/admin/personalized-feed/interests.json",
           params: {
             name: "Mobile photography",
             query: "phone camera",
           }

      expect(response.status).to eq(200)
      interest = PersonalizedFeed::Interest.find_by!(name: "Mobile photography")

      put "/admin/personalized-feed/interests/#{interest.id}.json",
          params: {
            name: interest.name,
            query: interest.query,
            status: "paused",
          }
      expect(response.status).to eq(200)
      expect(interest.reload).to be_paused

      delete "/admin/personalized-feed/interests/#{interest.id}.json"
      expect(response.status).to eq(204)
      expect(PersonalizedFeed::Interest.exists?(interest.id)).to eq(false)
    end

    it "approves a proposal and creates an editorial source" do
      proposal = Fabricate(:personalized_feed_interest_proposal)

      put "/admin/personalized-feed/proposals/#{proposal.id}.json",
          params: {
            action_name: "approve",
            name: "Approved subject",
            query: "subject",
          }
      expect(response.status).to eq(200)
      expect(proposal.reload).to be_approved

      post "/admin/personalized-feed/editorial-sources.json",
           params: {
             name: "Staff picks",
             kind: "staff",
             weight: 45,
             enabled: true,
           }
      expect(response.status).to eq(200)
      expect(PersonalizedFeed::EditorialSource.last).to have_attributes(
        name: "Staff picks",
        kind: "staff",
        weight: 45,
      )
    end
  end
end
