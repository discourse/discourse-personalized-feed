# frozen_string_literal: true

module PersonalizedFeed
  module EditorialSources
    class Refresh
      def self.call(editorial_source)
        new(editorial_source).call
      end

      def initialize(editorial_source)
        @editorial_source = editorial_source
      end

      def call
        topics = TopicScope.eligible.joins(:user)
        topics =
          if @editorial_source.kind_staff?
            topics.where("users.admin OR users.moderator")
          else
            topics.joins(
              "JOIN group_users pf_group_users ON pf_group_users.user_id = topics.user_id",
            ).where("pf_group_users.group_id = ?", @editorial_source.group_id)
          end

        topic_ids =
          topics
            .joins("LEFT JOIN topic_hot_scores pf_hot ON pf_hot.topic_id = topics.id")
            .order(Arel.sql("COALESCE(pf_hot.score, 0) DESC, topics.bumped_at DESC"))
            .limit(SiteSetting.personalized_feed_candidate_limit)
            .pluck(:id)
        hot_scores = TopicHotScore.where(topic_id: topic_ids).pluck(:topic_id, :score).to_h
        maximum = hot_scores.values.max.to_f
        maximum = 1.0 unless maximum.positive?
        now = Time.current
        rows =
          topic_ids.map do |topic_id|
            hot_score = hot_scores.fetch(topic_id, 0.0).to_f / maximum
            {
              editorial_source_id: @editorial_source.id,
              topic_id:,
              hot_score: hot_score.clamp(0.0, 1.0),
              score: (0.75 + (0.25 * hot_score)).clamp(0.0, 1.0),
              refreshed_at: now,
              created_at: now,
              updated_at: now,
            }
          end

        EditorialSource.transaction do
          @editorial_source.topic_candidates.delete_all
          EditorialSourceTopicCandidate.insert_all!(rows) if rows.present?
        end

        rows.length
      end
    end
  end
end
