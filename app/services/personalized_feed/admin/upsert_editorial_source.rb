# frozen_string_literal: true

module PersonalizedFeed
  module Admin
    class UpsertEditorialSource
      include Service::Base

      params do
        attribute :editorial_source_id, :integer
        attribute :name, :string
        attribute :kind, :string
        attribute :group_id, :integer
        attribute :weight, :integer
        attribute :enabled, :boolean
        validates :name, :kind, :weight, presence: true
        validates :name, length: { maximum: 100 }
        validates :kind, inclusion: { in: EditorialSource.kinds.keys }
        validates :weight, inclusion: { in: 0..100 }
      end

      policy :admin
      step :save_source

      private

      def admin(guardian:)
        guardian.is_admin?
      end

      def save_source(params:)
        source =
          if params.editorial_source_id
            EditorialSource.find(params.editorial_source_id)
          else
            EditorialSource.new
          end
        if params.kind == "group" && !Group.exists?(id: params.group_id)
          fail!(reason: :invalid_group)
        end

        source.update!(
          name: params.name.strip,
          kind: params.kind,
          group_id: params.kind == "group" ? params.group_id : nil,
          weight: params.weight,
          enabled: params.enabled.nil? ? true : params.enabled,
        )
        context[:editorial_source] = source
      end
    end
  end
end
