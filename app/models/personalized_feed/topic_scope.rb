# frozen_string_literal: true
module PersonalizedFeed
  class TopicScope
    def self.eligible(scope = Topic.all)
      scope =
        scope
          .joins(:category)
          .where(archetype: Archetype.default, visible: true, deleted_at: nil)
          .where(categories: { read_restricted: false })
          .where.not(id: SharedDraft.select(:topic_id))
          .where.not(id: Category.where.not(topic_id: nil).select(:topic_id))
      categories = SiteSetting.personalized_feed_excluded_categories.split("|").map(&:to_i)
      tags = SiteSetting.personalized_feed_excluded_tags.split("|").compact_blank
      scope = scope.where.not(category_id: categories) if categories.present?
      scope =
        scope.where.not(
          id: TopicTag.joins(:tag).where(tags: { name: tags }).select(:topic_id),
        ) if tags.present?
      scope
    end

    # Match core's self and staff exceptions without another round trip.
    def self.without_ignored_authors(scope, user)
      ignored =
        IgnoredUser
          .where(user_id: user.id)
          .where("expiring_at > ?", Time.current)
          .where.not(ignored_user_id: user.id)
          .where(ignored_user_id: User.where(admin: false, moderator: false).select(:id))
          .select(:ignored_user_id)
      scope.where.not(topics: { user_id: ignored })
    end
  end
end
