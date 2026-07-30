# frozen_string_literal: true

module PersonalizedFeed
  module UserInterests
    class Infer
      VIEW_POINTS = 1.0
      LIKE_POINTS = 3.0
      REPLY_POINTS = 4.0
      # Matched signal points needed before inferred weights apply at full strength.
      # Below this, weights shrink proportionally so a handful of topic views cannot
      # dominate a user's feed.
      FULL_CONFIDENCE_POINTS = 30.0

      ACTIVITY_CTE = <<~SQL
        activity AS (
          SELECT topic_id, :view_points::float AS points
          FROM topic_views
          WHERE user_id = :user_id AND viewed_at >= :activity_since

          UNION ALL

          SELECT
            target_topic_id AS topic_id,
            CASE action_type
              WHEN :like_action THEN :like_points::float
              WHEN :reply_action THEN :reply_points::float
            END AS points
          FROM user_actions
          WHERE user_id = :user_id
            AND created_at >= :activity_since
            AND target_topic_id IS NOT NULL
            AND action_type IN (:action_types)
        )
      SQL

      def self.call(user)
        new(user).call
      end

      def initialize(user)
        @user = user
      end

      def call
        return {} if PersonalizedFeed.opted_out?(@user)

        interests = Interest.available.to_a
        activity_scores = scores_from_discourse_activity
        maximum_score = activity_scores.values.max.to_f
        confidence = [matched_activity_points / FULL_CONFIDENCE_POINTS, 1.0].min
        inferred_at = Time.current

        weights =
          interests.to_h do |interest|
            weight =
              (
                if maximum_score.positive?
                  (activity_scores.fetch(interest.id, 0.0) / maximum_score * 100 * confidence).round
                else
                  0
                end
              )
            [interest.id, weight.clamp(0, 100)]
          end

        rows =
          interests.map do |interest|
            {
              user_id: @user.id,
              interest_id: interest.id,
              inferred_weight: weights.fetch(interest.id, 0),
              inferred_at:,
              created_at: inferred_at,
              updated_at: inferred_at,
            }
          end

        if rows.present?
          UserInterest.upsert_all(
            rows,
            unique_by: "idx_pf_user_interests_unique",
            update_only: %i[inferred_weight inferred_at],
          )
        end

        weights
      end

      private

      def scores_from_discourse_activity
        DB.query(<<~SQL, **activity_query_params).to_h { |row| [row.interest_id, row.score.to_f] }
              WITH #{ACTIVITY_CTE}
              SELECT candidates.interest_id, SUM(activity.points * candidates.score) AS score
              FROM activity
              JOIN personalized_feed_topic_candidates candidates
                ON candidates.topic_id = activity.topic_id
              GROUP BY candidates.interest_id
            SQL
      end

      def matched_activity_points
        DB.query_single(<<~SQL, **activity_query_params).first.to_f
            WITH #{ACTIVITY_CTE}
            SELECT COALESCE(SUM(activity.points), 0)
            FROM activity
            WHERE EXISTS (
              SELECT 1
              FROM personalized_feed_topic_candidates candidates
              WHERE candidates.topic_id = activity.topic_id
            )
          SQL
      end

      def activity_query_params
        {
          user_id: @user.id,
          activity_since: SiteSetting.personalized_feed_activity_lookback_days.days.ago,
          view_points: VIEW_POINTS,
          like_action: UserAction::LIKE,
          like_points: LIKE_POINTS,
          reply_action: UserAction::REPLY,
          reply_points: REPLY_POINTS,
          action_types: [UserAction::LIKE, UserAction::REPLY],
        }
      end
    end
  end
end
