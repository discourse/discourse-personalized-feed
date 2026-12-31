# frozen_string_literal: true

require_relative "../../db/post_migrate/20261222151933_retire_personalized_feed_method_selection"

RSpec.describe RetirePersonalizedFeedMethodSelection do
  fab!(:user)
  fab!(:topic, :topic_with_op)

  describe "#up" do
    it "retires just method selection and preserves active inventory, feedback and historical totals" do
      user.custom_fields["personalized_feed_method"] = "semantic"
      user.custom_fields["other_field"] = "keep"
      user.save_custom_fields
      DB.exec(<<~SQL)
        INSERT INTO site_settings (name, data_type, value, created_at, updated_at)
        VALUES ('personalized_feed_default_method', 1, 'collaborative', NOW(), NOW())
      SQL
      DB.exec(<<~SQL)
        INSERT INTO site_setting_groups (name, group_ids, created_at, updated_at)
        VALUES ('personalized_feed_method_choice_groups', '3', NOW(), NOW()),
               ('unrelated_test_setting', '3', NOW(), NOW())
      SQL
      localized = ActiveRecord::Base.connection.table_exists?(:site_setting_localizations)
      DB.exec(<<~SQL) if localized
          INSERT INTO site_setting_localizations (setting_name, locale, value, created_at, updated_at)
          VALUES ('personalized_feed_collaborative_groups', 'en', '1', NOW(), NOW()),
                 ('unrelated_test_setting', 'en', '1', NOW(), NOW())
        SQL
      state = PersonalizedFeed::UserState.for_update(user.id)
      state.update!(
        model: "new",
        alternate_inventory: {
          model: "old",
        },
        profile: [{ topic_id: topic.id }],
      )
      feedback = PersonalizedFeed::Feedback.create!(user:, topic:, dismissed: true)
      daily = PersonalizedFeed::DailyMetric.create!(day: Date.current, collaborative_visits: 20)

      migration = described_class.new
      migration.suppress_messages { 2.times { migration.up } }

      expect(
        DB.query_single(
          "SELECT name FROM site_settings WHERE name = 'personalized_feed_default_method'",
        ),
      ).to be_empty
      expect(
        DB.query_single(
          "SELECT name FROM site_setting_groups WHERE name IN ('personalized_feed_method_choice_groups', 'unrelated_test_setting')",
        ),
      ).to eq(["unrelated_test_setting"])
      if localized
        expect(
          DB.query_single(
            "SELECT setting_name FROM site_setting_localizations WHERE setting_name IN ('personalized_feed_collaborative_groups', 'unrelated_test_setting')",
          ),
        ).to eq(["unrelated_test_setting"])
      end
      expect(UserCustomField.where(user_id: user.id, name: "personalized_feed_method")).not_to exist
      expect(UserCustomField.find_by!(user_id: user.id, name: "other_field").value).to eq("keep")
      expect(state.reload).to have_attributes(
        model: "new",
        alternate_inventory: {
        },
        profile: [{ "topic_id" => topic.id }],
      )
      expect(feedback.reload).to be_dismissed
      expect(daily.reload.collaborative_visits).to eq(20)
    end
  end
end
