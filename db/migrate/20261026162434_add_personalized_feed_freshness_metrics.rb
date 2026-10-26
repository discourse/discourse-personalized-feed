# frozen_string_literal: true
class AddPersonalizedFeedFreshnessMetrics < ActiveRecord::Migration[8.0]
  def change
    add_column :personalized_feed_daily_metrics,
               :freshness_measured_visits,
               :bigint,
               null: false,
               default: 0
    add_column :personalized_feed_daily_metrics,
               :first_page_recent_topics,
               :bigint,
               null: false,
               default: 0
    add_column :personalized_feed_daily_metrics,
               :first_page_mid_age_topics,
               :bigint,
               null: false,
               default: 0
    add_column :personalized_feed_daily_metrics,
               :first_page_older_topics,
               :bigint,
               null: false,
               default: 0
    add_column :personalized_feed_daily_metrics,
               :first_page_archive_topics,
               :bigint,
               null: false,
               default: 0
    add_column :personalized_feed_daily_metrics, :preparations, :bigint, null: false, default: 0
    add_column :personalized_feed_daily_metrics,
               :archive_preparations,
               :bigint,
               null: false,
               default: 0
  end
end
