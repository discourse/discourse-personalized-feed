# frozen_string_literal: true

module PersonalizedFeed
  module Impressions
    class RecordClick
      include Service::Base

      # A click only attributes to a recent serve; older impressions stay unclicked so
      # CTR is not inflated by users returning to a topic through other routes.
      ATTRIBUTION_WINDOW = 24.hours

      params do
        attribute :topic_id, :integer

        validates :topic_id, presence: true
      end

      policy :authenticated
      step :attribute_click

      private

      def authenticated(guardian:)
        guardian.authenticated?
      end

      def attribute_click(params:, guardian:)
        impression =
          Impression
            .where(user_id: guardian.user.id, topic_id: params.topic_id, clicked_at: nil)
            .where("created_at >= ?", ATTRIBUTION_WINDOW.ago)
            .order(created_at: :desc)
            .first

        impression&.update!(clicked_at: Time.current)
      end
    end
  end
end
