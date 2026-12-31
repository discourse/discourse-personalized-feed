# frozen_string_literal: true

module PersonalizedFeed
  module Feed
    # A bounded path to new discussions that don't have likes or embeddings yet.
    class RelatedTopics
      POOL_LIMIT = 300
      TAG_LIMIT = 15
      CATEGORY_LIMIT = 5

      def self.visible_tags(user, ids)
        return {} unless SiteSetting.tagging_enabled && ids.present?
        visible = DiscourseTagging.filter_visible(Tag.all, user.guardian).select(:id)
        TopicTag
          .where(topic_id: ids, tag_id: visible)
          .pluck(:topic_id, :tag_id)
          .each_with_object({}) { |(id, tag_id), tags| (tags[id] ||= Set.new) << tag_id }
      end

      # Use the activity index before applying reader-specific joins, which
      # can produce multiple rows per topic and force a sort of the whole site.
      def self.recent_ids
        TopicActivity
          .in_band(TopicScope.eligible, 0, 30)
          .order(Arel.sql("#{TopicActivity::SQL} DESC, topics.id DESC"))
          .limit(POOL_LIMIT)
          .pluck(:id)
      end

      def self.call(user, seeds, topics, fusion, scope:, negatives: [])
        return if topics.empty?
        seed_tags = visible_tags(user, topics.keys)
        uncategorized = SiteSetting.uncategorized_category_id
        if seed_tags.empty? && topics.values.all? { |topic| topic.category_id == uncategorized }
          return
        end

        pool =
          TopicActivity.with_timeout do
            ids = recent_ids
            next [] if ids.empty?
            scope
              .where(topics: { id: ids })
              .reorder(Arel.sql("#{TopicActivity::SQL} DESC, topics.id DESC"))
              .distinct
              .pluck("topics.id", "topics.category_id", Arel.sql(TopicActivity::SQL))
          end
        tags = visible_tags(user, pool.map(&:first)) if seed_tags.present?
        weights = seeds.index_by { |seed| seed[:topic_id] }
        topics.each_value do |topic|
          seed = weights[topic.id]
          next unless seed || negatives.include?(topic.id)
          if seed_tags.key?(topic.id)
            matches =
              pool.filter_map do |id, _|
                id if id != topic.id && tags[id]&.intersect?(seed_tags[topic.id])
              end
            add(fusion, "tag", seed, topic.id, matches.first(TAG_LIMIT))
          end
          next if topic.category_id == uncategorized
          matches =
            pool.filter_map { |id, category| id if id != topic.id && category == topic.category_id }
          add(fusion, "category", seed, topic.id, matches.first(CATEGORY_LIMIT))
        end
      end

      def self.add(fusion, kind, seed, id, matches)
        seed ? fusion.add(kind, seed, matches) : fusion.penalize(kind, id, matches)
      end
      private_class_method :add
    end
  end
end
