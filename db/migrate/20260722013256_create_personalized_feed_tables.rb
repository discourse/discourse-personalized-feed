# frozen_string_literal: true

class CreatePersonalizedFeedTables < ActiveRecord::Migration[8.0]
  def change
    create_table :personalized_feed_interests do |t|
      t.string :name, null: false
      t.string :slug, null: false
      t.integer :kind, null: false, default: 0
      t.string :query, null: false, default: ""
      t.string :role_key, null: false, default: ""
      t.boolean :enabled, null: false, default: true
      t.timestamps
    end

    add_index :personalized_feed_interests, :slug, unique: true

    create_table :personalized_feed_user_interests do |t|
      t.integer :user_id, null: false
      t.bigint :interest_id, null: false
      t.integer :inferred_weight, null: false, default: 0
      t.datetime :inferred_at
      t.timestamps
    end

    add_index(
      :personalized_feed_user_interests,
      %i[user_id interest_id],
      unique: true,
      name: "idx_pf_user_interests_unique",
    )
    add_index :personalized_feed_user_interests, %i[user_id inferred_at]

    create_table :personalized_feed_user_interest_overrides do |t|
      t.integer :user_id, null: false
      t.bigint :interest_id, null: false
      t.integer :mode, null: false
      t.timestamps
    end

    add_index(
      :personalized_feed_user_interest_overrides,
      %i[user_id interest_id],
      unique: true,
      name: "idx_pf_user_overrides_unique",
    )

    create_table :personalized_feed_topic_candidates do |t|
      t.bigint :interest_id, null: false
      t.integer :topic_id, null: false
      t.float :semantic_score, null: false, default: 0.0
      t.float :hot_score, null: false, default: 0.0
      t.float :score, null: false, default: 0.0
      t.datetime :refreshed_at, null: false
      t.timestamps
    end

    add_index(
      :personalized_feed_topic_candidates,
      %i[interest_id topic_id],
      unique: true,
      name: "idx_pf_candidates_unique",
    )
    add_index(
      :personalized_feed_topic_candidates,
      %i[interest_id score],
      order: {
        score: :desc,
      },
      name: "idx_pf_candidates_rank",
    )
    add_index :personalized_feed_topic_candidates, %i[topic_id interest_id]

    up_only do
      next if !Migration::Helpers.existing_site?

      execute <<~SQL
        INSERT INTO personalized_feed_interests
          (name, slug, kind, query, role_key, enabled, created_at, updated_at)
        VALUES
          ('iPhone', 'iphone', 0, 'iPhone', '', TRUE, CURRENT_TIMESTAMP, CURRENT_TIMESTAMP),
          ('Staff', 'staff', 1, '', 'staff', TRUE, CURRENT_TIMESTAMP, CURRENT_TIMESTAMP),
          ('Star', 'star', 2, '', 'star', TRUE, CURRENT_TIMESTAMP, CURRENT_TIMESTAMP)
        ON CONFLICT (slug) DO NOTHING
      SQL
    end
  end
end
