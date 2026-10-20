# frozen_string_literal: true

RSpec.describe Jobs::PersonalizedFeedFlushMetrics do
  describe "#execute" do
    it "saves retained daily counters and prunes SQL history while the plugin is disabled" do
      freeze_time(Time.utc(2026, 10, 19, 12))
      now = Time.current
      today = now.utc.to_date
      PersonalizedFeed::DailyMetric.create!(day: today - 90, sessions: 5)
      PersonalizedFeed::DailyMetric.create!(day: today - 89, sessions: 2)
      freeze_time(1.day.ago)
      PersonalizedFeed::Feed::Metrics.record(1, sessions: 1)
      freeze_time(now)
      PersonalizedFeed::Feed::Metrics.record(2, sessions: 3)
      SiteSetting.personalized_feed_enabled = false

      described_class.new.execute({})

      expect(PersonalizedFeed::DailyMetric.order(:day).pluck(:day, :sessions)).to eq(
        [[today - 89, 2], [today - 1, 1], [today, 3]],
      )
      expect(PersonalizedFeed::DailyMetric.find_by!(day: today).last_flushed_at).to eq_time(now)
    end
  end
end
