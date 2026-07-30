# frozen_string_literal: true

module PersonalizedFeed
  module UserInterests
    class UpdateOptOut
      include Service::Base

      params do
        attribute :disabled, :boolean

        validates :disabled, inclusion: { in: [true, false] }
      end

      policy :authenticated

      step :save_preference

      only_if :disabled? do
        step :discard_inferred_profile
      end

      private

      def authenticated(guardian:)
        guardian.authenticated?
      end

      def disabled?(params:)
        params.disabled
      end

      def save_preference(params:, guardian:)
        user = guardian.user

        if params.disabled
          user.custom_fields[PersonalizedFeed::OPTED_OUT_FIELD] = true
        else
          user.custom_fields.delete(PersonalizedFeed::OPTED_OUT_FIELD)
        end

        user.save_custom_fields
      end

      # Explicit overrides are the user's own choices, so they survive an opt-out and
      # apply again if the user opts back in. Only derived data is discarded.
      def discard_inferred_profile(guardian:)
        UserInterest.where(user_id: guardian.user.id).delete_all
      end
    end
  end
end
