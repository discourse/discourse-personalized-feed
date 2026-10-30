# frozen_string_literal: true

module PersonalizedFeed
  module Collaborative
    class Neighbors
      LIMIT = 60
      EVIDENCE_WINDOW = 180.days
      SEED_ACTION_LIMIT = 1000
      LIKER_LIMIT = 200
      HISTORY_LIMIT = 200
      MIN_SUPPORT = 2
      SUPPORT_PRIOR = 3

      def self.available?
        true
      end

      def self.model_key
        "collaborative:v1"
      end

      def self.call(topic, mode: :recent)
        return [] unless topic && TopicScope.eligible.where(id: topic.id).exists?

        budgets = mode == :recent ? TopicActivity.budgets : [LIMIT]
        key =
          "pf:neighbors:#{model_key}:#{TopicActivity.cache_key}:#{mode}:#{budgets.join("-")}:#{topic.id}"
        ids =
          Discourse
            .cache
            .fetch(key, expires_in: 1.hour) do
              TopicActivity.with_timeout { related_topic_ids(topic.id, mode, budgets) }
            end

        # Visibility and exclusions can change during the shared cache's lifetime.
        eligible_ids = TopicScope.eligible.where(id: ids).pluck(:id).to_set
        ids.select { |id| eligible_ids.include?(id) }
      end

      def self.related_topic_ids(seed_id, mode, budgets)
        activity_scope = TopicScope.eligible
        activity_scope = TopicActivity.in_band(activity_scope, 0, 365) if mode == :recent
        activity_scope = TopicActivity.in_band(activity_scope, 365, nil) if mode == :archive
        band =
          if mode == :recent
            <<~SQL
              CASE
                WHEN #{TopicActivity::SQL} >= :recent_cutoff THEN 0
                WHEN #{TopicActivity::SQL} >= :middle_cutoff THEN 1
                ELSE 2
              END
            SQL
          else
            "0"
          end
        budget_sql =
          budgets.each_with_index.map { |budget, index| "WHEN #{index} THEN #{budget}" }.join(" ")

        DB.query_single(
          <<~SQL,
          WITH seed_actions AS MATERIALIZED (
            SELECT post_actions.user_id, post_actions.created_at
            FROM post_actions
            JOIN posts ON posts.id = post_actions.post_id
            WHERE posts.topic_id = :seed_id
              AND posts.deleted_at IS NULL AND NOT posts.hidden
              AND posts.post_type = :regular
              AND post_actions.post_action_type_id = :like
              AND post_actions.deleted_at IS NULL
              AND post_actions.created_at >= :cutoff
              AND post_actions.user_id > 0
            ORDER BY post_actions.created_at DESC, post_actions.id DESC
            LIMIT #{SEED_ACTION_LIMIT}
          ), seed_likers AS MATERIALIZED (
            SELECT user_id
            FROM seed_actions
            GROUP BY user_id
            ORDER BY MAX(created_at) DESC, user_id DESC
            LIMIT #{LIKER_LIMIT}
          ), histories AS MATERIALIZED (
            SELECT seed_likers.user_id, history.topic_id
            FROM seed_likers
            CROSS JOIN LATERAL (
              SELECT posts.topic_id
              FROM post_actions
              JOIN posts ON posts.id = post_actions.post_id
              WHERE post_actions.user_id = seed_likers.user_id
                AND post_actions.post_action_type_id = :like
                AND post_actions.deleted_at IS NULL
                AND post_actions.created_at >= :cutoff
                AND posts.deleted_at IS NULL AND NOT posts.hidden
                AND posts.post_type = :regular
              ORDER BY post_actions.created_at DESC, post_actions.id DESC
              LIMIT #{HISTORY_LIMIT}
            ) history
          ), interests AS (
            SELECT DISTINCT histories.user_id, histories.topic_id
            FROM histories
            WHERE histories.topic_id IN (#{TopicScope.eligible_ids.to_sql})
          ), weighted_interests AS (
            SELECT topic_id, 1.0 / SQRT(COUNT(*) OVER (PARTITION BY user_id)) AS weight
            FROM interests
          ), scores AS (
            SELECT topics.id AS topic_id,
              SUM(weight) / SQRT(GREATEST(topics.like_count, COUNT(*))) *
                COUNT(*) / (COUNT(*) + #{SUPPORT_PRIOR}.0) AS score,
              #{band} AS band
            FROM weighted_interests
            JOIN topics ON topics.id = weighted_interests.topic_id
            WHERE topics.id != :seed_id
              AND topics.id IN (#{activity_scope.select(:id).to_sql})
            GROUP BY topics.id
            HAVING COUNT(*) >= #{MIN_SUPPORT}
          ), ranked AS (
            SELECT topic_id, score, band,
              ROW_NUMBER() OVER (PARTITION BY band ORDER BY score DESC, topic_id DESC) AS rank
            FROM scores
          )
          SELECT topic_id
          FROM ranked
          WHERE rank <= CASE band #{budget_sql} ELSE 0 END
          ORDER BY score DESC, topic_id DESC
          LIMIT #{LIMIT}
        SQL
          seed_id:,
          cutoff: EVIDENCE_WINDOW.ago,
          like: PostActionType.types[:like],
          regular: Post.types[:regular],
          recent_cutoff: 30.days.ago,
          middle_cutoff: 180.days.ago,
        )
      end
      private_class_method :related_topic_ids
    end
  end
end
