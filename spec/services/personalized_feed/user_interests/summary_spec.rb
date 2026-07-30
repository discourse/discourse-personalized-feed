# frozen_string_literal: true

RSpec.describe PersonalizedFeed::UserInterests::Summary do
  describe ".call" do
    fab!(:user)
    fab!(:interest, :personalized_feed_interest)
    fab!(:user_interest) do
      Fabricate(:personalized_feed_user_interest, user:, interest:, inferred_weight: 80)
    end

    it "uses the inferred weight when the preference is automatic" do
      view = described_class.call(user).find { |interest_view| interest_view.id == interest.id }

      expect(view).to have_attributes(
        inferred_weight: 80,
        effective_weight: 80,
        preference: "automatic",
      )
    end

    it "reports inferred and user-adjusted weights independently" do
      Fabricate(:personalized_feed_user_interest_override, user:, interest:, mode: :more)

      view = described_class.call(user).find { |interest_view| interest_view.id == interest.id }

      expect(view).to have_attributes(
        inferred_weight: 80,
        effective_weight: 100,
        preference: "more",
      )
    end

    it "excludes paused interests" do
      interest.paused!

      expect(described_class.call(user)).to be_empty
    end
  end
end
