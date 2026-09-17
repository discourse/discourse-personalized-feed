# frozen_string_literal: true

class CreatePersonalizedFeedTables < ActiveRecord::Migration[8.0]
  def change
    create_table :personalized_feed_interests do |t|
      t.string :name, null: false
      t.string :slug, null: false
      t.string :query, null: false, default: ""
      t.integer :status, null: false, default: 0
      t.integer :created_by_id
      t.datetime :approved_at
      t.timestamps
    end

    add_index :personalized_feed_interests, :slug, unique: true

    create_table :personalized_feed_interest_terms do |t|
      t.bigint :interest_id, null: false
      t.string :query, null: false
      t.integer :source, null: false, default: 0
      t.timestamps
    end

    add_index(
      :personalized_feed_interest_terms,
      %i[interest_id query],
      unique: true,
      name: "idx_pf_interest_terms_unique",
    )

    create_table :personalized_feed_interest_proposals do |t|
      t.string :name, null: false
      t.string :slug, null: false
      t.string :query, null: false
      t.integer :source_type, null: false
      t.string :source_key, null: false
      t.integer :status, null: false, default: 0
      t.integer :topic_count, null: false, default: 0
      t.integer :user_count, null: false, default: 0
      t.float :activity_score, null: false, default: 0.0
      t.float :coverage, null: false, default: 0.0
      t.float :stability, null: false, default: 0.0
      t.datetime :analyzed_at, null: false
      t.integer :reviewed_by_id
      t.datetime :reviewed_at
      t.bigint :interest_id
      t.timestamps
    end

    add_index(
      :personalized_feed_interest_proposals,
      %i[source_type source_key],
      unique: true,
      name: "idx_pf_interest_proposals_source",
    )
    add_index :personalized_feed_interest_proposals, %i[status activity_score]

    create_table :personalized_feed_interest_proposal_topics do |t|
      t.bigint :interest_proposal_id, null: false
      t.integer :topic_id, null: false
      t.integer :rank, null: false
      t.float :score, null: false, default: 0.0
      t.timestamps
    end

    add_index(
      :personalized_feed_interest_proposal_topics,
      %i[interest_proposal_id topic_id],
      unique: true,
      name: "idx_pf_proposal_topics_unique",
    )

    create_table :personalized_feed_editorial_sources do |t|
      t.string :name, null: false
      t.integer :kind, null: false
      t.integer :group_id
      t.integer :weight, null: false, default: 40
      t.boolean :enabled, null: false, default: true
      t.timestamps
    end

    add_index(
      :personalized_feed_editorial_sources,
      %i[kind group_id],
      unique: true,
      nulls_not_distinct: true,
    )

    create_table :personalized_feed_editorial_source_topic_candidates do |t|
      t.bigint :editorial_source_id, null: false
      t.integer :topic_id, null: false
      t.float :hot_score, null: false, default: 0.0
      t.float :score, null: false, default: 0.0
      t.datetime :refreshed_at, null: false
      t.timestamps
    end

    add_index(
      :personalized_feed_editorial_source_topic_candidates,
      %i[editorial_source_id topic_id],
      unique: true,
      name: "idx_pf_editorial_candidates_unique",
    )
    add_index(
      :personalized_feed_editorial_source_topic_candidates,
      %i[editorial_source_id score],
      order: {
        score: :desc,
      },
      name: "idx_pf_editorial_candidates_rank",
    )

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
  end
end
