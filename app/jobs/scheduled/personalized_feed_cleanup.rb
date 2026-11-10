# frozen_string_literal: true
module Jobs
  class PersonalizedFeedCleanup < ::Jobs::Scheduled
    every 1.hour

    def execute(_args)
      PersonalizedFeed::UserState
        .where.not(alternate_inventory: {})
        .find_each do |state|
          User.transaction do
            user = User.lock.find_by(id: state.user_id)
            unless PersonalizedFeed::Feed::Source.choice_allowed?(user)
              state.update!(alternate_inventory: {})
            end
          end
        end
      now = Time.current
      PersonalizedFeed::UserState
        .where("profile_expires_at <= ? OR inventory_expires_at <= ?", now, now)
        .in_batches(of: 200) do |batch|
          batch
            .pluck(:user_id)
            .each do |user_id|
              User.transaction do
                User.lock.find_by(id: user_id)
                state = PersonalizedFeed::UserState.find_by(user_id: user_id)
                next unless state
                inventory_expired = !state.inventory_expires_at || state.inventory_expires_at <= now
                if state.profile_expires_at <= now && inventory_expired &&
                     state.updated_at < 2.minutes.ago
                  state.destroy!
                elsif state.inventory_expires_at && state.inventory_expires_at <= now
                  state.update!(
                    candidates: [],
                    model: "",
                    inventory_expires_at: nil,
                    alternate_inventory: {
                    },
                  )
                elsif state.profile_expires_at <= now && state.profile.present?
                  state.update!(profile: [], bootstrapped: false, action_scanned_at: nil)
                end
              end
            end
        end
    end
  end
end
