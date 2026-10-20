# frozen_string_literal: true

class CreatePersonalizedFeedUserStates < ActiveRecord::Migration[8.0]
  def change
    create_table :personalized_feed_user_states do |table|
      table.integer :user_id, null: false
      table.string :generation, null: false
      table.string :preparation_token, null: false, default: ""
      table.boolean :preparation_needed, null: false, default: true
      table.jsonb :profile, null: false, default: []
      table.jsonb :candidates, null: false, default: []
      table.string :model, null: false, default: ""
      table.datetime :prepared_at
      table.datetime :inventory_expires_at
      table.datetime :profile_expires_at, null: false
      table.boolean :bootstrapped, null: false, default: false
      table.datetime :action_scanned_at
      table.string :consumed_batch_token, null: false, default: ""
      table.timestamps
    end

    add_index :personalized_feed_user_states, :user_id, unique: true
    add_index :personalized_feed_user_states, :inventory_expires_at
    add_index :personalized_feed_user_states, :profile_expires_at
    add_check_constraint :personalized_feed_user_states,
                         "jsonb_typeof(profile) = 'array' AND jsonb_array_length(profile) <= 48",
                         name: "pf_profile_bound"
    add_check_constraint :personalized_feed_user_states,
                         "jsonb_typeof(candidates) = 'array' AND jsonb_array_length(candidates) <= 300",
                         name: "pf_candidates_bound"
  end
end
