# frozen_string_literal: true

class RetirePersonalizedFeedMethodSelection < ActiveRecord::Migration[8.0]
  disable_ddl_transaction!

  RETIRED_SETTINGS = %w[
    personalized_feed_default_method
    personalized_feed_method_choice_groups
    personalized_feed_collaborative_groups
  ].freeze

  def up
    names = RETIRED_SETTINGS.map { |name| connection.quote(name) }.join(", ")
    execute "DELETE FROM site_settings WHERE name IN (#{names})"
    execute "DELETE FROM site_setting_groups WHERE name IN (#{names})"
    # Site setting localization was introduced after the minimum supported core.
    if table_exists?(:site_setting_localizations)
      execute "DELETE FROM site_setting_localizations WHERE setting_name IN (#{names})"
    end

    # Run after the last worker that could still write a second inventory has stopped.
    in_batches("user_custom_fields", "name = 'personalized_feed_method'") do |ids|
      DB.exec("DELETE FROM user_custom_fields WHERE id IN (:ids)", ids: ids)
    end
    in_batches("personalized_feed_user_states", "alternate_inventory <> '{}'::jsonb") do |ids|
      DB.exec(
        "UPDATE personalized_feed_user_states SET alternate_inventory = '{}' WHERE id IN (:ids)",
        ids: ids,
      )
    end
  end

  def down
    raise ActiveRecord::IrreversibleMigration
  end

  private

  def in_batches(table, condition)
    last_id = 0
    loop do
      ids = DB.query_single(<<~SQL, last_id: last_id)
        SELECT id FROM #{table}
        WHERE id > :last_id AND #{condition}
        ORDER BY id LIMIT 500
      SQL
      break if ids.empty?
      yield ids
      last_id = ids.last
    end
  end
end
