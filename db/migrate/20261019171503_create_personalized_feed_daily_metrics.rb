# frozen_string_literal: true

class CreatePersonalizedFeedDailyMetrics < ActiveRecord::Migration[8.0]
  def change
    create_table :personalized_feed_daily_metrics do |t|
      t.date :day, null: false
      t.bigint :sessions, null: false, default: 0
      t.bigint :served, null: false, default: 0
      t.bigint :exposed, null: false, default: 0
      t.bigint :opened, null: false, default: 0
      t.bigint :measured_visits, null: false, default: 0
      t.bigint :eligible_personalized_visits, null: false, default: 0
      t.bigint :personalized_first_page_topics, null: false, default: 0
      t.bigint :first_page_topics, null: false, default: 0
      t.string :redis_generation, null: false, default: ""
      t.jsonb :redis_checkpoint, null: false, default: {}
      t.datetime :last_flushed_at
      t.timestamps
    end

    add_index :personalized_feed_daily_metrics, :day, unique: true
  end
end
