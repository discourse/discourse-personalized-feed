# frozen_string_literal: true

module PersonalizedFeed
  module Admin
    class AnalyzeInterests
      include Service::Base

      policy :admin
      step :analyze

      private

      def admin(guardian:)
        guardian.is_admin?
      end

      def analyze
        context[:proposal_count] = Discovery::Analyze.call
      end
    end
  end
end
