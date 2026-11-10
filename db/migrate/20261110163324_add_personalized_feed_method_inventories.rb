# frozen_string_literal: true

class AddPersonalizedFeedMethodInventories < ActiveRecord::Migration[8.0]
  def change
    add_column :personalized_feed_user_states,
               :alternate_inventory,
               :jsonb,
               default: {
               },
               null: false
    up_only do
      execute <<~SQL
        INSERT INTO site_settings (name, data_type, value, created_at, updated_at)
        SELECT 'personalized_feed_method_choice_groups', data_type, value, NOW(), NOW()
        FROM site_settings
        WHERE name = 'personalized_feed_collaborative_groups' AND value <> ''
        ON CONFLICT (name) DO NOTHING
      SQL
      execute <<~SQL
        INSERT INTO user_custom_fields (user_id, name, value, created_at, updated_at)
        SELECT DISTINCT group_users.user_id, 'personalized_feed_method', 'collaborative', NOW(), NOW()
        FROM group_users
        JOIN site_settings ON site_settings.name = 'personalized_feed_collaborative_groups'
          AND group_users.group_id::text = ANY(string_to_array(site_settings.value, '|'))
        WHERE NOT EXISTS (
          SELECT 1 FROM user_custom_fields
          WHERE user_custom_fields.user_id = group_users.user_id
            AND name = 'personalized_feed_method'
        )
      SQL
    end
  end
end
