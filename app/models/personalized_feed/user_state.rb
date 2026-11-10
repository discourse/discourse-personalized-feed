# frozen_string_literal: true
module PersonalizedFeed
  class UserState < ActiveRecord::Base
    self.table_name = "personalized_feed_user_states"

    PROFILE_TTL = 30.days
    INVENTORY_TTL = 14.days
    belongs_to :user

    # Callers must hold the user's row lock through the subsequent save.
    def self.for_update(user_id)
      find_or_initialize_by(user_id: user_id).tap do |state|
        if state.new_record?
          state.generation = SecureRandom.hex(16)
          state.profile_expires_at = PROFILE_TTL.from_now
        end
      end
    end

    def profile_current?
      profile_expires_at > Time.current
    end

    def profile_rows
      profile_current? ? profile.map(&:deep_symbolize_keys) : []
    end

    def inventory_for(model, retain_alternate:)
      current = inventory
      return current if current && current[:model] == model
      return unless retain_alternate
      alternate = alternate_inventory.deep_symbolize_keys
      if alternate[:model] == model && alternate[:expires_at].to_i > Time.current.to_i
        alternate.slice(:candidates, :model, :prepared_at)
      end
    end

    def retain_inventory(user, next_model)
      self.alternate_inventory = {} unless Feed::Source.choice_allowed?(user)
      return unless Feed::Source.choice_allowed?(user)
      previous = inventory
      if previous && previous[:model] != next_model
        self.alternate_inventory = previous.merge(expires_at: inventory_expires_at.to_i)
      end
    end

    def inventory
      return unless inventory_expires_at && inventory_expires_at > Time.current
      { candidates: candidates.map(&:deep_symbolize_keys), model:, prepared_at: prepared_at.to_i }
    end
  end
end

# == Schema Information
#
# Table name: personalized_feed_user_states
#
#  id                   :bigint           not null, primary key
#  action_scanned_at    :datetime
#  alternate_inventory  :jsonb            not null
#  bootstrapped         :boolean          default(FALSE), not null
#  candidates           :jsonb            not null
#  consumed_batch_token :string           default(""), not null
#  generation           :string           not null
#  inventory_expires_at :datetime
#  model                :string           default(""), not null
#  preparation_needed   :boolean          default(TRUE), not null
#  preparation_token    :string           default(""), not null
#  prepared_at          :datetime
#  profile              :jsonb            not null
#  profile_expires_at   :datetime         not null
#  created_at           :datetime         not null
#  updated_at           :datetime         not null
#  user_id              :integer          not null
#
# Indexes
#
#  index_personalized_feed_user_states_on_inventory_expires_at  (inventory_expires_at)
#  index_personalized_feed_user_states_on_profile_expires_at    (profile_expires_at)
#  index_personalized_feed_user_states_on_user_id               (user_id) UNIQUE
#
