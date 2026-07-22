# frozen_string_literal: true

module PersonalizedFeed
  module UserInterests
    class UpdateOverride
      include Service::Base

      MODES = %w[automatic more less preferred muted]

      params do
        attribute :interest_id, :integer
        attribute :mode, :string

        validates :interest_id, presence: true
        validates :mode, presence: true, inclusion: { in: MODES }
      end

      policy :authenticated
      model :interest

      only_if :automatic? do
        step :clear_preference
      end

      only_if :explicit_preference? do
        step :save_preference
      end

      private

      def authenticated(guardian:)
        guardian.authenticated?
      end

      def fetch_interest(params:)
        Interest.available.find_by(id: params.interest_id)
      end

      def automatic?(params:)
        params.mode == "automatic"
      end

      def explicit_preference?(params:)
        params.mode != "automatic"
      end

      def clear_preference(guardian:, interest:)
        UserInterestOverride.where(user: guardian.user, interest:).delete_all
      end

      def save_preference(params:, guardian:, interest:)
        now = Time.current
        UserInterestOverride.upsert_all(
          [
            {
              user_id: guardian.user.id,
              interest_id: interest.id,
              mode: UserInterestOverride.modes.fetch(params.mode),
              created_at: now,
              updated_at: now,
            },
          ],
          unique_by: "idx_pf_user_overrides_unique",
          update_only: %i[mode],
        )
      end
    end
  end
end
