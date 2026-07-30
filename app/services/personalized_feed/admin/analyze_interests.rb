# frozen_string_literal: true

module PersonalizedFeed
  module Admin
    class AnalyzeInterests
      include Service::Base

      policy :admin

      # Discovery aggregates the full lookback window of topic activity, so it runs in
      # the background instead of inside the admin's web request.
      step :enqueue_analysis

      private

      def admin(guardian:)
        guardian.is_admin?
      end

      def enqueue_analysis
        Jobs.enqueue(:personalized_feed_analyze)
      end
    end
  end
end
