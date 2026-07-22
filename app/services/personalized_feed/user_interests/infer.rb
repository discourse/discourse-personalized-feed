# frozen_string_literal: true

module PersonalizedFeed
  module UserInterests
    class Infer
      VIEW_POINTS = 1.0
      LIKE_POINTS = 3.0
      REPLY_POINTS = 4.0

      def self.call(user)
        new(user).call
      end

      def initialize(user)
        @user = user
      end

      def call
        interests = Interest.available.to_a
        activity_scores = scores_from_discourse_activity
        maximum_score = activity_scores.values.max.to_f
        inferred_at = Time.current

        weights =
          interests.to_h do |interest|
            weight =
              (
                if maximum_score.positive?
                  (activity_scores.fetch(interest.id, 0.0) / maximum_score * 100).round
                else
                  0
                end
              )
            [interest.id, weight.clamp(0, 100)]
          end

        apply_staff_default(weights, interests)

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
        DB
          .query(
            <<~SQL,
              WITH activity AS (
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
              SELECT candidates.interest_id, SUM(activity.points * candidates.score) AS score
              FROM activity
              JOIN personalized_feed_topic_candidates candidates
                ON candidates.topic_id = activity.topic_id
              GROUP BY candidates.interest_id
            SQL
            user_id: @user.id,
            activity_since: SiteSetting.personalized_feed_activity_lookback_days.days.ago,
            view_points: VIEW_POINTS,
            like_action: UserAction::LIKE,
            like_points: LIKE_POINTS,
            reply_action: UserAction::REPLY,
            reply_points: REPLY_POINTS,
            action_types: [UserAction::LIKE, UserAction::REPLY],
          )
          .to_h { |row| [row.interest_id, row.score.to_f] }
      end

      def apply_staff_default(weights, interests)
        staff_interest = interests.find(&:kind_staff?)
        return if !staff_interest

        weights[staff_interest.id] = [
          weights.fetch(staff_interest.id, 0),
          SiteSetting.personalized_feed_staff_default_weight,
        ].max
      end
    end
  end
end
