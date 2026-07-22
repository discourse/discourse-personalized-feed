# frozen_string_literal: true

module PersonalizedFeed
  module Admin
    class DestroyEditorialSource
      include Service::Base

      params do
        attribute :editorial_source_id, :integer
        validates :editorial_source_id, presence: true
      end

      policy :admin
      model :editorial_source
      step :destroy_source

      private

      def admin(guardian:)
        guardian.is_admin?
      end

      def fetch_editorial_source(params:)
        EditorialSource.find_by(id: params.editorial_source_id)
      end

      def destroy_source(editorial_source:)
        editorial_source.destroy!
      end
    end
  end
end
