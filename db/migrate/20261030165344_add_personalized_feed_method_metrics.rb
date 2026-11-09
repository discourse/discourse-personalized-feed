# frozen_string_literal: true

class AddPersonalizedFeedMethodMetrics < ActiveRecord::Migration[8.0]
  def change
    %w[semantic collaborative].each do |method|
      %w[
        visits
        eligible_visits
        empty_visits
        first_page_topics
        personalized_topics
        exposed
        opened
        preparations
      ].each do |counter|
        add_column :personalized_feed_daily_metrics,
                   "#{method}_#{counter}",
                   :bigint,
                   null: false,
                   default: 0
      end
    end
  end
end
