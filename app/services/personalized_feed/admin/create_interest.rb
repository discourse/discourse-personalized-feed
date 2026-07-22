# frozen_string_literal: true

module PersonalizedFeed
  module Admin
    class CreateInterest
      include Service::Base

      params do
        attribute :name, :string
        attribute :query, :string
        validates :name, :query, presence: true, length: { maximum: 100 }
      end

      policy :admin
      step :enforce_catalog_limit
      step :create_interest

      private

      def admin(guardian:)
        guardian.is_admin?
      end

      def enforce_catalog_limit
        if Interest.active.count >= SiteSetting.personalized_feed_max_interests
          fail!(reason: :catalog_limit)
        end
      end

      def create_interest(params:, guardian:)
        context[:interest] = Interest.create!(
          name: params.name.strip,
          slug: unique_slug(params.name),
          query: params.query.strip,
          status: :active,
          created_by_id: guardian.user.id,
          approved_at: Time.current,
        )
      end

      def unique_slug(name)
        base = Slug.for(name, "interest")
        slug = base
        suffix = 2
        while Interest.exists?(slug:)
          slug = "#{base}-#{suffix}"
          suffix += 1
        end
        slug
      end
    end
  end
end
