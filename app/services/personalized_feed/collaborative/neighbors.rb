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
        "collaborative:v2"
      end

      def self.call(topic, mode: :recent)
        return [] unless topic && TopicScope.eligible.where(id: topic.id).exists?

        ids = cached_ids(topic, mode:)
        eligible_ids = TopicScope.eligible.where(id: ids).pluck(:id).to_set
        ids.select { |id| eligible_ids.include?(id) }
      end

      # The feed evaluates all seeds and candidates in bulk. Never serve
      # these shared cache entries directly, as permissions can change.
      def self.cached_ids(topic, mode: :recent)
        budgets = mode == :recent ? TopicActivity.budgets : [LIMIT]
        key =
          "pf:neighbors:#{model_key}:#{TopicActivity.cache_key}:#{mode}:#{budgets.join("-")}:#{topic.id}"
        TopicActivity
          .cached_neighbors(key) { { ids: related_topic_ids(topic.id, mode, budgets) } }
          .fetch(:ids)
      end

      def self.related_topic_ids(seed_id, mode, budgets)
        # Probe the primary key for just the distinct topics in these
        # histories. Joining against the full public catalog can scan it
        # once per seed. Keep all ages in the liker breadth denominator.
        visible_topics =
          TopicScope
            .eligible
            .where("topics.id = ANY(ARRAY(SELECT DISTINCT topic_id FROM histories))")
            .select("topics.id, topics.like_count, #{TopicActivity::SQL} AS activity")
        activity_filter =
          case mode
          when :recent
            "AND activity >= :year_cutoff"
          when :archive
            "AND activity < :year_cutoff"
          end
        band =
          if mode == :recent
            "CASE WHEN activity >= :recent_cutoff THEN 0 WHEN activity >= :middle_cutoff THEN 1 ELSE 2 END"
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
          ), visible_topics AS MATERIALIZED (
            #{visible_topics.to_sql}
          ), interests AS (
            SELECT DISTINCT histories.user_id, histories.topic_id FROM histories
          ), weighted_interests AS (
            SELECT topic_id, like_count, activity,
              1.0 / SQRT(COUNT(*) OVER (PARTITION BY user_id)) AS weight
            FROM interests
            JOIN visible_topics ON visible_topics.id = interests.topic_id
          ), scores AS (
            SELECT topic_id,
              SUM(weight) / SQRT(GREATEST(like_count, COUNT(*))) *
                COUNT(*) / (COUNT(*) + #{SUPPORT_PRIOR}.0) AS score,
              #{band} AS band
            FROM weighted_interests
            WHERE topic_id != :seed_id #{activity_filter}
            GROUP BY topic_id, like_count, activity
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
          year_cutoff: 365.days.ago,
        )
      end
      private_class_method :related_topic_ids
    end
  end
end
