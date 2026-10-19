# frozen_string_literal: true
module PersonalizedFeedSpecHelpers
  def store_inventory(user_id, inventory)
    state = PersonalizedFeed::UserState.for_update(user_id)
    prepared_at = Time.at(inventory[:prepared_at] || Time.current.to_i)
    state.update!(
      candidates: inventory[:candidates],
      model: inventory[:model] || "test-model",
      prepared_at: prepared_at,
      inventory_expires_at: prepared_at + PersonalizedFeed::UserState::INVENTORY_TTL,
      preparation_needed: false,
    )
  end
end

RSpec.configure { |config| config.include PersonalizedFeedSpecHelpers }
