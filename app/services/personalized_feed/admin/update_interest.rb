# frozen_string_literal: true

module PersonalizedFeed
  module Admin
    class UpdateInterest
      include Service::Base

      params do
        attribute :interest_id, :integer
        attribute :name, :string
        attribute :query, :string
        attribute :status, :string
        validates :interest_id, :name, :query, :status, presence: true
        validates :name, :query, length: { maximum: 100 }
        validates :status, inclusion: { in: Interest.statuses.keys }
      end

      policy :admin
      model :interest
      step :update_interest

      private

      def admin(guardian:)
        guardian.is_admin?
      end

      def fetch_interest(params:)
        Interest.find_by(id: params.interest_id)
      end

      def update_interest(params:, interest:)
        interest.update!(name: params.name.strip, query: params.query.strip, status: params.status)
      end
    end
  end
end
