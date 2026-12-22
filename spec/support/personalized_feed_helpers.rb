# frozen_string_literal: true
module PersonalizedFeedSpecHelpers
  def semantic_provider
    @semantic_provider ||=
      begin
        provider = PersonalizedFeed::Semantic::Neighbors.new
        PersonalizedFeed::Semantic::Neighbors.stubs(:new).returns(provider)
        provider
      end
  end

  def store_inventory(user_id, inventory)
    state = PersonalizedFeed::UserState.for_update(user_id)
    prepared_at = Time.at(inventory[:prepared_at] || Time.current.to_i)
    candidates =
      inventory[:candidates].map do |candidate|
        next candidate unless candidate.is_a?(Hash) && candidate.key?(:seed_id)
        signal = { kind: "semantic", seed_id: candidate[:seed_id], strength: candidate[:score] }
        candidate.except(:seed_id).merge(signals: [signal])
      end
    state.update!(
      candidates:,
      model: inventory[:model] || PersonalizedFeed::Feed::Retrieval.model_key,
      prepared_at: prepared_at,
      inventory_expires_at: prepared_at + PersonalizedFeed::UserState::INVENTORY_TTL,
      preparation_needed: false,
    )
  end
end

RSpec.configure { |config| config.include PersonalizedFeedSpecHelpers }
