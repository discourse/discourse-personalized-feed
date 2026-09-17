# frozen_string_literal: true
class AddInstrumentationAndDurableCandidates < ActiveRecord::Migration[8.0]
  def change
    add_column :personalized_feed_topic_candidates, :active, :boolean, null: false, default: true

    add_index(
      :personalized_feed_topic_candidates,
      %i[interest_id score],
      order: {
        score: :desc,
      },
      where: "active",
      name: "idx_pf_candidates_active_rank",
    )

    create_table :personalized_feed_impressions do |t|
      t.integer :user_id, null: false
      t.integer :topic_id, null: false
      t.integer :position, null: false, default: 0
      t.datetime :clicked_at
      t.datetime :created_at, null: false
    end

    add_index(
      :personalized_feed_impressions,
      %i[user_id topic_id created_at],
      name: "idx_pf_impressions_click_lookup",
    )
    add_index :personalized_feed_impressions, :created_at
  end
end
