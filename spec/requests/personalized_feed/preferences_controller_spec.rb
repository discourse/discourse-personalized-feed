# frozen_string_literal: true

RSpec.describe PersonalizedFeed::PreferencesController do
  fab!(:user) { Fabricate(:user, refresh_auto_groups: true) }
  fab!(:interest, :personalized_feed_interest)

  before do
    SiteSetting.personalized_feed_enabled = true
    SiteSetting.personalized_feed_allowed_groups = Group::AUTO_GROUPS[:trust_level_0].to_s
  end

  describe "#index" do
    context "when the user is anonymous" do
      it "requires authentication" do
        get "/personalized-feed/interests.json"

        expect(response.status).to eq(403)
      end
    end

    context "when the user is signed in" do
      before { sign_in(user) }

      it "returns the user's interests with inferred and effective weights" do
        Fabricate(:personalized_feed_user_interest, user:, interest:, inferred_weight: 80)
        Fabricate(:personalized_feed_user_interest_override, user:, interest:, mode: :more)

        get "/personalized-feed/interests.json"

        expect(response.status).to eq(200)
        expect(response.parsed_body["personalization_disabled"]).to eq(false)
        expect(response.parsed_body["interests"]).to contain_exactly(
          a_hash_including(
            "id" => interest.id,
            "name" => interest.name,
            "inferred_weight" => 80,
            "effective_weight" => 100,
            "preference" => "more",
          ),
        )
      end

      it "is not found for a user outside the allowed groups" do
        SiteSetting.personalized_feed_allowed_groups = Group::AUTO_GROUPS[:staff].to_s

        get "/personalized-feed/interests.json"

        expect(response.status).to eq(404)
      end
    end
  end

  describe "#update_opt_out" do
    context "when the user is signed in" do
      before { sign_in(user) }

      it "disables personalization and discards the inferred profile" do
        Fabricate(:personalized_feed_user_interest, user:, interest:, inferred_weight: 80)
        override = Fabricate(:personalized_feed_user_interest_override, user:, interest:)

        put "/personalized-feed/opt-out.json", params: { disabled: true }

        expect(response.status).to eq(200)
        expect(PersonalizedFeed.opted_out?(user.reload)).to eq(true)
        expect(PersonalizedFeed::UserInterest.exists?(user:)).to eq(false)
        expect(PersonalizedFeed::UserInterestOverride.exists?(override.id)).to eq(true)
      end

      it "re-enables personalization" do
        user.custom_fields[PersonalizedFeed::OPTED_OUT_FIELD] = true
        user.save_custom_fields

        put "/personalized-feed/opt-out.json", params: { disabled: false }

        expect(response.status).to eq(200)
        expect(PersonalizedFeed.opted_out?(user.reload)).to eq(false)
      end
    end
  end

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
        interest.paused!

        put "/personalized-feed/interests/#{interest.id}.json", params: { mode: "more" }

        expect(response.status).to eq(404)
        expect(PersonalizedFeed::UserInterestOverride.exists?(user:, interest:)).to eq(false)
      end
    end
  end
end
