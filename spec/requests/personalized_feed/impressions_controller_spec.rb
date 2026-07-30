# frozen_string_literal: true

RSpec.describe PersonalizedFeed::ImpressionsController do
  fab!(:user) { Fabricate(:user, refresh_auto_groups: true) }
  fab!(:topic, :topic_with_op)

  before do
    SiteSetting.personalized_feed_enabled = true
    SiteSetting.personalized_feed_allowed_groups = Group::AUTO_GROUPS[:trust_level_0].to_s
  end

  describe "#click" do
    context "when the user is anonymous" do
      it "requires authentication" do
        post "/personalized-feed/impressions/click.json", params: { topic_id: topic.id }

        expect(response.status).to eq(403)
      end
    end

    context "when the user is signed in" do
      before { sign_in(user) }

      it "attributes the click to the most recent unclicked impression" do
        older = Fabricate(:personalized_feed_impression, user:, topic:, created_at: 2.hours.ago)
        newest = Fabricate(:personalized_feed_impression, user:, topic:, created_at: 5.minutes.ago)

        post "/personalized-feed/impressions/click.json", params: { topic_id: topic.id }

        expect(response.status).to eq(204)
        expect(newest.reload.clicked_at).to be_present
        expect(older.reload.clicked_at).to be_nil
      end

      it "succeeds without a matching recent impression" do
        Fabricate(:personalized_feed_impression, user:, topic:, created_at: 3.days.ago)

        post "/personalized-feed/impressions/click.json", params: { topic_id: topic.id }

        expect(response.status).to eq(204)
        expect(PersonalizedFeed::Impression.where.not(clicked_at: nil).count).to eq(0)
      end

      it "returns validation errors without a topic id" do
        post "/personalized-feed/impressions/click.json"

        expect(response.status).to eq(400)
        expect(response.parsed_body["errors"]).to be_present
      end

      it "is not found for a user outside the allowed groups" do
        SiteSetting.personalized_feed_allowed_groups = Group::AUTO_GROUPS[:staff].to_s

        post "/personalized-feed/impressions/click.json", params: { topic_id: topic.id }

        expect(response.status).to eq(404)
      end
    end
  end
end
