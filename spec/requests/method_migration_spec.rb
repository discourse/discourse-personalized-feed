# frozen_string_literal: true

require_relative "../../db/migrate/20261110163324_add_personalized_feed_method_inventories"

RSpec.describe AddPersonalizedFeedMethodInventories do
  fab!(:user)
  fab!(:group)

  it "preserves existing collaborative users and choice groups when upgrading" do
    group.add(user)
    DB.exec(<<~SQL, group_id: group.id.to_s)
      INSERT INTO site_settings (name, data_type, value, created_at, updated_at)
      VALUES ('personalized_feed_collaborative_groups', 20, :group_id, NOW(), NOW())
    SQL
    migration = described_class.new
    migration.suppress_messages do
      migration.migrate(:down)
      migration.migrate(:up)
    end

    expect(
      DB.query_single(
        "SELECT value FROM site_settings WHERE name = 'personalized_feed_method_choice_groups'",
      ),
    ).to eq([group.id.to_s])
    expect(
      UserCustomField.find_by(user_id: user.id, name: "personalized_feed_method")&.value,
    ).to eq("collaborative")
  end
end
