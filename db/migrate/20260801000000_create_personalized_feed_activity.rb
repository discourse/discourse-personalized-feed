# frozen_string_literal: true
class CreatePersonalizedFeedActivity < ActiveRecord::Migration[8.0]
  def change
    create_table :personalized_feed_engagements do |t|
      t.integer :user_id, null: false
      t.integer :topic_id, null: false
      t.date :day, null: false
      t.integer :reading_msecs, null: false, default: 0
    end
    add_index :personalized_feed_engagements,
              %i[user_id topic_id day],
              unique: true,
              name: "idx_pf_engagement_unique"
    add_index :personalized_feed_engagements, :day

    create_table :personalized_feed_feedback do |t|
      t.integer :user_id, null: false
      t.integer :topic_id, null: false
      t.boolean :dismissed, null: false, default: false
      t.boolean :excluded_seed, null: false, default: false
      t.timestamps
    end
    add_index :personalized_feed_feedback,
              %i[user_id topic_id],
              unique: true,
              name: "idx_pf_feedback_unique"

    create_table :personalized_feed_events do |t|
      t.integer :user_id, null: false
      t.integer :topic_id, null: false
      t.string :snapshot_id, null: false
      t.integer :position, null: false
      t.string :source, null: false
      t.integer :ranking_version, null: false
      t.datetime :exposed_at
      t.datetime :opened_at
      t.datetime :created_at, null: false
    end
    add_index :personalized_feed_events,
              %i[user_id snapshot_id topic_id],
              unique: true,
              name: "idx_pf_events_unique"
    add_index :personalized_feed_events,
              %i[user_id topic_id created_at],
              name: "idx_pf_events_recent"
    add_index :personalized_feed_events, :created_at
  end
end
