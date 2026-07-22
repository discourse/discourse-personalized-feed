# frozen_string_literal: true

RSpec.describe Jobs::PersonalizedFeedInferUserInterests do
  describe "#execute" do
    fab!(:interest, :personalized_feed_interest)
    fab!(:active_user) { Fabricate(:user, last_seen_at: 1.hour.ago) }
    fab!(:inactive_user) { Fabricate(:user, last_seen_at: 2.years.ago) }

    context "when personalized feeds are disabled" do
      before { SiteSetting.personalized_feed_enabled = false }

      it "does not infer interests" do
        expect { described_class.new.execute({}) }.not_to change {
          PersonalizedFeed::UserInterest.count
        }
      end
    end

    context "when personalized feeds are enabled" do
      before { SiteSetting.personalized_feed_enabled = true }

      it "refreshes active users without processing inactive users" do
        described_class.new.execute({})

        expect(PersonalizedFeed::UserInterest.exists?(user: active_user, interest:)).to eq(true)
        expect(PersonalizedFeed::UserInterest.exists?(user: inactive_user, interest:)).to eq(false)
      end
    end
  end
end
