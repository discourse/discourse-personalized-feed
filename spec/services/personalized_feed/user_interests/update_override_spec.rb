# frozen_string_literal: true

RSpec.describe PersonalizedFeed::UserInterests::UpdateOverride do
  describe described_class::Contract, type: :model do
    it { is_expected.to validate_presence_of(:interest_id) }
    it { is_expected.to validate_presence_of(:mode) }

    it { is_expected.to allow_values("automatic", "more", "less", "preferred", "muted").for(:mode) }

    it { is_expected.not_to allow_value("unknown").for(:mode) }
  end

  describe ".call" do
    subject(:result) { described_class.call(params:, **dependencies) }

    fab!(:user)
    fab!(:interest, :personalized_feed_interest)
    let(:params) { { interest_id:, mode: } }
    let(:dependencies) { { guardian: } }
    let(:guardian) { user.guardian }
    let(:interest_id) { interest.id }
    let(:mode) { "more" }

    context "when the contract is invalid" do
      let(:mode) { "unknown" }

      it { is_expected.to fail_a_contract }
    end

    context "when the user is anonymous" do
      let(:guardian) { Guardian.new }

      it { is_expected.to fail_a_policy(:authenticated) }
    end

    context "when the interest is unavailable" do
      fab!(:interest) { Fabricate(:personalized_feed_interest, status: :paused) }

      it { is_expected.to fail_to_find_a_model(:interest) }
    end

    context "with an explicit preference" do
      it { is_expected.to run_successfully }

      it "persists the preference for the current user" do
        expect { result }.to change {
          PersonalizedFeed::UserInterestOverride.find_by(user:, interest:)&.mode
        }.from(nil).to("more")
      end

      it "updates an existing preference without creating another record" do
        Fabricate(:personalized_feed_user_interest_override, user:, interest:, mode: :less)

        expect { result }.to change {
          PersonalizedFeed::UserInterestOverride.find_by(user:, interest:).mode
        }
          .from("less")
          .to("more")
          .and(not_change { PersonalizedFeed::UserInterestOverride.where(user:, interest:).count })
      end
    end

    context "with automatic preference" do
      let(:mode) { "automatic" }

      it { is_expected.to run_successfully }

      it "clears only the current user's explicit preference" do
        other_override = Fabricate(:personalized_feed_user_interest_override, interest:)
        Fabricate(:personalized_feed_user_interest_override, user:, interest:, mode: :muted)

        expect { result }.to change {
          PersonalizedFeed::UserInterestOverride.exists?(user:, interest:)
        }
          .from(true)
          .to(false)
          .and(not_change { PersonalizedFeed::UserInterestOverride.exists?(id: other_override.id) })
      end
    end
  end
end
