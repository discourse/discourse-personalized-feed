# frozen_string_literal: true

RSpec.describe PersonalizedFeed do
  describe "user destruction" do
    fab!(:admin)
    fab!(:user)
    fab!(:interest, :personalized_feed_interest)
    fab!(:topic, :topic_with_op)

    before { SiteSetting.personalized_feed_enabled = true }

    it "removes the user's personalization data" do
      Fabricate(:personalized_feed_user_interest, user:, interest:)
      Fabricate(:personalized_feed_user_interest_override, user:, interest:)
      Fabricate(:personalized_feed_impression, user:, topic:)

      UserDestroyer.new(admin).destroy(user)

      expect(PersonalizedFeed::UserInterest.exists?(user_id: user.id)).to eq(false)
      expect(PersonalizedFeed::UserInterestOverride.exists?(user_id: user.id)).to eq(false)
      expect(PersonalizedFeed::Impression.exists?(user_id: user.id)).to eq(false)
    end
  end
end
