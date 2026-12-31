# frozen_string_literal: true

module PersonalizedFeed
  module Feed
    # Request-time fill for a feed with too few personal recommendations.
    class Popular
      LIMIT = 100
      POOL = 200
      SOURCES = %w[followed popular].freeze
      FOLLOWED_LEVELS = %i[tracking watching watching_first_post].freeze

      def self.call(
        user,
        except: [],
        scope: TopicQuery.new(user).personalized_eligible_topics,
        candidates: {}
      )
        pool = TopicActivity.with_timeout { eligible_pool(user, scope, except) }
        return [] if pool.empty?

        negative =
          Feedback
            .where(user_id: user.id, topic_id: pool.map(&:first), affinity: -1)
            .pluck(:topic_id)
            .to_set
        exposures = State.read(user.id, "exposures", {})
        pool
          .each_with_index
          .map do |(id, read, followed), rank|
            # Give another topic a chance after a view with no open. A direct
            # "less" also moves the topic behind other equally read discussions.
            repeats = Ranker.repeats(exposures, id)
            adjusted = rank + 10 * repeats + LIMIT * candidates.dig(id, :penalty).to_f
            order = [read ? 1 : 0, negative.include?(id) ? 1 : 0, followed ? 0 : 1, adjusted, rank]
            { topic_id: id, source: followed ? "followed" : "popular", order: }
          end
          .sort_by { |row| row[:order] }
          .first(LIMIT)
          .map { |row| row.slice(:topic_id, :source) }
      rescue ActiveRecord::QueryCanceled
        Metrics.record(user.id, fill_timeouts: 1)
        []
      end

      def self.eligible_pool(user, scope, except)
        # Stop after a bounded prefix of the indexed hot scores. Only then
        # apply per-reader mutes and any custom joins from other plugins.
        hot =
          TopicScope
            .eligible
            .joins("JOIN topic_hot_scores ON topic_hot_scores.topic_id = topics.id")
            .where.not(id: except)
            .order("topic_hot_scores.score DESC, topic_hot_scores.topic_id DESC")
            .limit(POOL * 2)
            .pluck("topics.id")
        levels = NotificationLevels.all.values_at(*FOLLOWED_LEVELS)
        categories =
          CategoryUser
            .where(user_id: user.id, notification_level: levels)
            .pluck(:category_id)
            .to_set
        tags = followed_tags(user, levels)
        recent = categories.any? || tags.any? ? RelatedTopics.recent_ids - except : []
        ids = hot | recent
        return [] if ids.empty?
        topics =
          scope
            .where(topics: { id: ids })
            .reorder(nil)
            .pluck(
              "topics.id",
              "topics.category_id",
              Arel.sql("COALESCE(tu.last_read_post_number, 0) >= topics.highest_post_number"),
            )
            .index_by(&:first)
        tagged =
          TopicTag
            .where(topic_id: topics.keys, tag_id: tags)
            .distinct
            .pluck(:topic_id)
            .to_set if tags.any?
        hot_ids = hot.to_set
        hot_count = 0
        ids.filter_map do |id|
          next unless topics.key?(id)
          _, category, read = topics[id]
          followed = categories.include?(category) || tagged&.include?(id)
          if !followed
            next if hot_ids.exclude?(id) || hot_count >= POOL
            hot_count += 1
          end
          [id, read, followed]
        end
      end
      private_class_method :eligible_pool

      def self.followed_tags(user, levels)
        return [] unless SiteSetting.tagging_enabled
        ids = TagUser.where(user_id: user.id, notification_level: levels).select(:tag_id)
        # A level can be set by name alone. Hidden tags must not change rank.
        DiscourseTagging.filter_visible(Tag.where(id: ids), user.guardian).pluck(:id)
      end
      private_class_method :followed_tags
    end
  end
end
