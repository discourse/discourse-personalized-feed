# frozen_string_literal: true

RSpec.describe PersonalizedFeed::UserInterests::UpdateOptOut do
  describe described_class::Contract, type: :model do
    it "requires an explicit boolean" do
      expect(described_class.new(disabled: nil)).not_to be_valid
      expect(described_class.new(disabled: true)).to be_valid
      expect(described_class.new(disabled: false)).to be_valid
    end
  end

  describe ".call" do
    subject(:result) { described_class.call(params:, **dependencies) }

    fab!(:user)
    fab!(:interest, :personalized_feed_interest)

    let(:params) { { disabled: true } }
    let(:dependencies) { { guardian: user.guardian } }

    context "when the user is anonymous" do
      let(:dependencies) { { guardian: Guardian.new } }

      it { is_expected.to fail_a_policy(:authenticated) }
    end

    context "when disabling personalization" do
      fab!(:user_interest) do
        Fabricate(:personalized_feed_user_interest, user:, interest:, inferred_weight: 80)
      end
      fab!(:override) { Fabricate(:personalized_feed_user_interest_override, user:, interest:) }

      it { is_expected.to run_successfully }

      it "marks the user opted out and discards inferred weights, keeping explicit choices" do
        result

        expect(PersonalizedFeed.opted_out?(user.reload)).to eq(true)
        expect(PersonalizedFeed::UserInterest.exists?(user:)).to eq(false)
        expect(PersonalizedFeed::UserInterestOverride.exists?(override.id)).to eq(true)
      end
    end

    context "when re-enabling personalization" do
      let(:params) { { disabled: false } }

      before do
        user.custom_fields[PersonalizedFeed::OPTED_OUT_FIELD] = true
        user.save_custom_fields
      end

      it { is_expected.to run_successfully }

      it "clears the opt-out without recreating inferred weights" do
        result

        expect(PersonalizedFeed.opted_out?(user.reload)).to eq(false)
        expect(PersonalizedFeed::UserInterest.exists?(user:)).to eq(false)
      end
    end
  end
end
