# frozen_string_literal: true

module PersonalizedFeed
  class TopicScope
    def self.eligible(scope = Topic.all)
      scope =
        scope
          .joins(:category)
          .where(archetype: Archetype.default, visible: true, deleted_at: nil)
          .where(categories: { read_restricted: false })
          .where.not(id: Category.where.not(topic_id: nil).select(:topic_id))

      excluded_category_ids =
        SiteSetting.personalized_feed_excluded_categories.split("|").compact_blank.map(&:to_i)
      scope = scope.where.not(category_id: excluded_category_ids) if excluded_category_ids.present?

      excluded_tag_names = SiteSetting.personalized_feed_excluded_tags.split("|").compact_blank
      if excluded_tag_names.present?
        scope =
          scope.where.not(
            id: TopicTag.joins(:tag).where(tags: { name: excluded_tag_names }).select(:topic_id),
          )
      end

      scope
    end

    def self.eligible_ids
      eligible.select(:id)
    end
  end
end
