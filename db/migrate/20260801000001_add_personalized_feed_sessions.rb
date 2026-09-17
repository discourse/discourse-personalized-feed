# frozen_string_literal: true
class AddPersonalizedFeedSessions < ActiveRecord::Migration[8.0]
  def change
    add_column :personalized_feed_feedback, :affinity, :integer, null: false, default: 0
    create_table :personalized_feed_sessions do |t|
      t.integer :user_id, null: false
      t.string :token, null: false
      t.integer :ranking_version, null: false
      t.datetime :created_at, null: false
    end
    add_index :personalized_feed_sessions, :token, unique: true
    add_index :personalized_feed_sessions, %i[user_id created_at]
    add_index :personalized_feed_sessions, :created_at
  end
end
