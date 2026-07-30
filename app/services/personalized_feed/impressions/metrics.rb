# frozen_string_literal: true

module PersonalizedFeed
  module Impressions
    class Metrics
      WINDOW_DAYS = 30

      def self.call
        new.call
      end

      def call
        daily = daily_rows
        impressions = daily.sum { |row| row[:impressions] }
        clicks = daily.sum { |row| row[:clicks] }

        {
          window_days: WINDOW_DAYS,
          impressions:,
          clicks:,
          ctr: impressions.positive? ? (clicks.to_f / impressions).round(4) : 0.0,
          distinct_users: distinct_users,
          daily:,
        }
      end

      private

      def window_start
        WINDOW_DAYS.days.ago
      end

      def distinct_users
        Impression.where("created_at >= ?", window_start).distinct.count(:user_id)
      end

      def daily_rows
        DB
          .query(<<~SQL, window_start:)
              SELECT DATE(created_at) AS day,
                     COUNT(*)::integer AS impressions,
                     COUNT(clicked_at)::integer AS clicks,
                     COUNT(DISTINCT user_id)::integer AS users
              FROM personalized_feed_impressions
              WHERE created_at >= :window_start
              GROUP BY DATE(created_at)
              ORDER BY day DESC
            SQL
          .map do |row|
            {
              day: row.day.to_s,
              impressions: row.impressions,
              clicks: row.clicks,
              users: row.users,
            }
          end
      end
    end
  end
end
