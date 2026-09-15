# frozen_string_literal: true
class RetirePersonalizedFeedCatalog < ActiveRecord::Migration[8.0]
  # PR #9's prototype catalog is deliberately replaced, not migrated into fake
  # semantic interests. Keep prior migrations intact for existing dev databases.
  def up
    %w[
      interest_proposal_topics
      interest_proposals
      interest_terms
      editorial_source_topic_candidates
      editorial_sources
      user_interest_overrides
      user_interests
      topic_candidates
      interests
      impressions
    ].each { |suffix| drop_table "personalized_feed_#{suffix}" }
  end

  def down
    raise ActiveRecord::IrreversibleMigration, "The prototype interest catalog was retired"
  end
end
