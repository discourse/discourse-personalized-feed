# frozen_string_literal: true
class AddPersonalizedFeedActivityIndex < ActiveRecord::Migration[8.0]
  disable_ddl_transaction!

  def up
    remove_index :topics,
                 name: "idx_topics_personalized_feed_activity",
                 if_exists: true,
                 algorithm: :concurrently
    add_index :topics,
              "COALESCE(last_posted_at, created_at) DESC, id DESC",
              name: "idx_topics_personalized_feed_activity",
              where: "deleted_at IS NULL AND visible AND archetype = 'regular'",
              algorithm: :concurrently
  end

  def down
    remove_index :topics,
                 name: "idx_topics_personalized_feed_activity",
                 if_exists: true,
                 algorithm: :concurrently
  end
end
