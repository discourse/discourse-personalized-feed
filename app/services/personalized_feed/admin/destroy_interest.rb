# frozen_string_literal: true

module PersonalizedFeed
  module Admin
    class DestroyInterest
      include Service::Base

      params do
        attribute :interest_id, :integer
        validates :interest_id, presence: true
      end

      policy :admin
      model :interest
      step :destroy_interest

      private

      def admin(guardian:)
        guardian.is_admin?
      end

      def fetch_interest(params:)
        Interest.find_by(id: params.interest_id)
      end

      def destroy_interest(interest:)
        interest.destroy!
      end
    end
  end
end
