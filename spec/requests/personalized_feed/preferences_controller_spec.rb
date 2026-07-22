# frozen_string_literal: true

RSpec.describe PersonalizedFeed::PreferencesController do
  fab!(:user)
  fab!(:interest, :personalized_feed_interest)

  describe "#update" do
    context "when the user is anonymous" do
      it "requires authentication" do
        put "/personalized-feed/interests/#{interest.id}.json", params: { mode: "more" }

        expect(response.status).to eq(403)
      end
    end

    context "when the user is signed in" do
      before { sign_in(user) }

      it "persists a valid preference and returns its mode" do
        put "/personalized-feed/interests/#{interest.id}.json", params: { mode: "preferred" }

        expect(response.status).to eq(200)
        expect(response.parsed_body).to include("success" => "OK", "mode" => "preferred")
        expect(PersonalizedFeed::UserInterestOverride.find_by(user:, interest:)).to be_preferred
      end

      it "returns validation errors for an invalid preference" do
        put "/personalized-feed/interests/#{interest.id}.json", params: { mode: "unknown" }

        expect(response.status).to eq(400)
        expect(response.parsed_body["errors"]).to be_present
      end

      it "does not expose an unavailable interest" do
        interest.update!(enabled: false)

        put "/personalized-feed/interests/#{interest.id}.json", params: { mode: "more" }

        expect(response.status).to eq(404)
        expect(PersonalizedFeed::UserInterestOverride.exists?(user:, interest:)).to eq(false)
      end
    end
  end
end
