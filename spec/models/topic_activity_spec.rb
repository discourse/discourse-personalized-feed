# frozen_string_literal: true
RSpec.describe PersonalizedFeed::TopicActivity do
  before { freeze_time }

  describe ".distribution" do
    it "counts last-post activity for eligible public topics and refreshes its hourly cache" do
      [1, 45, 200, 1000].each do |days|
        Fabricate(:topic_with_op, last_posted_at: days.days.ago, bumped_at: Time.current)
      end
      Fabricate(:topic_with_op, category: Fabricate(:private_category, group: Fabricate(:group)))
      excluded = Fabricate(:topic_with_op, category: Fabricate(:category))
      SiteSetting.personalized_feed_excluded_categories = excluded.category_id.to_s
      tagged = Fabricate(:topic_with_op)
      tag = Fabricate(:tag)
      TopicTag.create!(topic: tagged, tag:)
      SiteSetting.personalized_feed_excluded_tags = tag.name

      expect(described_class.distribution).to include(
        counts: {
          7 => 1,
          30 => 1,
          90 => 2,
          180 => 2,
          365 => 3,
        },
        total: 4,
      )
      Fabricate(:topic_with_op)
      expect(described_class.distribution[:total]).to eq(4)
      freeze_time(61.minutes.from_now)
      Discourse.cache.delete(described_class.cache_key)
      expect(described_class.distribution[:total]).to eq(5)
      SiteSetting.personalized_feed_excluded_tags = ""
      expect(described_class.distribution[:total]).to eq(6)
    end
  end

  describe ".budgets" do
    it "preserves all age ranges on busy sites and reallocates scarce bands on quiet sites" do
      described_class.stubs(:distribution).returns(
        counts: {
          30 => 10_000,
          180 => 50_000,
          365 => 100_000,
        },
      )
      expect(described_class.budgets).to eq([30, 20, 10])

      described_class.stubs(:distribution).returns(counts: { 30 => 2, 180 => 102, 365 => 202 })
      expect(described_class.budgets).to eq([2, 48, 10])

      described_class.stubs(:distribution).returns(counts: { 30 => 0, 180 => 0, 365 => 0 })
      expect(described_class.budgets).to eq([1, 1, 1])
    end

    it "uses bounded default budgets when the population query times out" do
      described_class.stubs(:with_timeout).raises(ActiveRecord::QueryCanceled)
      expect(described_class.budgets).to eq([30, 20, 10])
      expect(Discourse.cache.read(described_class.cache_key)).to include(
        error: "timeout",
        counts: nil,
      )
    end
  end
end
