# frozen_string_literal: true

RSpec.describe Jobs::PersonalizedFeedInferUserInterests do
  describe "#execute" do
    fab!(:interest, :personalized_feed_interest)
    fab!(:active_user) { Fabricate(:user, last_seen_at: 1.hour.ago, refresh_auto_groups: true) }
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
      before do
        SiteSetting.personalized_feed_enabled = true
        SiteSetting.personalized_feed_allowed_groups = Group::AUTO_GROUPS[:trust_level_0].to_s
      end

      it "refreshes active users without processing inactive users" do
        described_class.new.execute({})

        expect(PersonalizedFeed::UserInterest.exists?(user: active_user, interest:)).to eq(true)
        expect(PersonalizedFeed::UserInterest.exists?(user: inactive_user, interest:)).to eq(false)
      end

      it "skips users outside the allowed groups" do
        SiteSetting.personalized_feed_allowed_groups = Group::AUTO_GROUPS[:staff].to_s

        described_class.new.execute({})

        expect(PersonalizedFeed::UserInterest.exists?(user: active_user)).to eq(false)
      end

      it "skips users who opted out of personalization" do
        active_user.custom_fields[PersonalizedFeed::OPTED_OUT_FIELD] = true
        active_user.save_custom_fields

        described_class.new.execute({})

        expect(PersonalizedFeed::UserInterest.exists?(user: active_user)).to eq(false)
      end
    end
  end
end
