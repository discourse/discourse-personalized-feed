# frozen_string_literal: true

RSpec.describe Jobs::PersonalizedFeedCleanup do
  describe "#execute" do
    fab!(:user)
    fab!(:topic, :topic_with_op)
    fab!(:recent_impression) do
      Fabricate(:personalized_feed_impression, user:, topic:, created_at: 1.day.ago)
    end
    fab!(:expired_impression) do
      Fabricate(
        :personalized_feed_impression,
        user:,
        topic:,
        created_at: (SiteSetting.personalized_feed_impression_retention_days + 1).days.ago,
      )
    end

    before { SiteSetting.personalized_feed_enabled = true }

    it "prunes impressions past the retention window" do
      recent_id = recent_impression.id
      expired_id = expired_impression.id

      described_class.new.execute({})

      expect(PersonalizedFeed::Impression.exists?(recent_id)).to eq(true)
      expect(PersonalizedFeed::Impression.exists?(expired_id)).to eq(false)
    end
  end
end
