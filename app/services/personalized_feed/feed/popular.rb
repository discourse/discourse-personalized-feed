# frozen_string_literal: true

module PersonalizedFeed
  module Feed
    # Request-time fill for a feed with too few personal recommendations.
    # It reads core's existing hot scores; nothing is prepared or retained.
    class Popular
      LIMIT = 100
      POOL = 200
      SOURCES = %w[followed popular].freeze
      FOLLOWED_LEVELS = %i[tracking watching watching_first_post].freeze

      def self.call(user, except: [])
        pool =
          TopicActivity.with_timeout do
            TopicQuery
              .new(user)
              .personalized_eligible_topics
              .joins("JOIN topic_hot_scores ON topic_hot_scores.topic_id = topics.id")
              .where.not(topics: { id: except })
              .reorder("topic_hot_scores.score DESC, topic_hot_scores.topic_id DESC")
              .limit(POOL)
              .pluck(
                "topics.id",
                "topics.category_id",
                Arel.sql("COALESCE(tu.last_read_post_number, 0) >= topics.highest_post_number"),
              )
          end
        followed = followed_ids(user, pool)
        pool
          .each_with_index
          .map do |(topic_id, _, read), rank|
            source = followed.include?(topic_id) ? "followed" : "popular"
            { topic_id:, source:, order: [read ? 1 : 0, source == "followed" ? 0 : 1, rank] }
          end
          .sort_by { |row| row[:order] }
          .first(LIMIT)
          .map { |row| row.slice(:topic_id, :source) }
      rescue ActiveRecord::QueryCanceled
        []
      end

      def self.followed_ids(user, pool)
        return Set.new if pool.empty?
        levels = NotificationLevels.all.values_at(*FOLLOWED_LEVELS)
        category_ids =
          CategoryUser
            .where(user_id: user.id, notification_level: levels)
            .pluck(:category_id)
            .to_set
        ids =
          pool.filter_map do |topic_id, category_id, _|
            topic_id if category_ids.include?(category_id)
          end
        if SiteSetting.tagging_enabled
          followed_tags =
            TagUser.where(user_id: user.id, notification_level: levels).select(:tag_id)
          # A level can be set on a tag by name alone, so a tag hidden from the
          # reader must not surface through a row's reason or rank.
          tag_ids =
            DiscourseTagging.filter_visible(Tag.where(id: followed_tags), user.guardian).select(:id)
          ids.concat(
            TopicTag.where(topic_id: pool.map(&:first), tag_id: tag_ids).distinct.pluck(:topic_id),
          )
        end
        ids.to_set
      end
      private_class_method :followed_ids
    end
  end
end
