# frozen_string_literal: true
class RemovePersonalizedFeedLedgers < ActiveRecord::Migration[8.0]
  def up
    %w[engagements events sessions].each { |suffix| drop_table "personalized_feed_#{suffix}" }
  end

  def down
    raise ActiveRecord::IrreversibleMigration,
          "Prototype activity ledgers were replaced by bounded rebuildable state"
  end
end
