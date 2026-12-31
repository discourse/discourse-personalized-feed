# frozen_string_literal: true

class AddPersonalizedFeedDiagnostics < ActiveRecord::Migration[8.0]
  def change
    add_column :personalized_feed_daily_metrics, :diagnostics, :jsonb, default: {}, null: false
    # Older workers replace redis_checkpoint with the counters they know during a rolling upgrade.
    add_column :personalized_feed_daily_metrics,
               :diagnostics_checkpoint,
               :jsonb,
               default: {
               },
               null: false
  end
end
