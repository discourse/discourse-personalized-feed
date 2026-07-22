# frozen_string_literal: true

module PersonalizedFeed
  module Candidates
    class Refresh
      SEMANTIC_WEIGHT = 0.75
      HOT_WEIGHT = 0.25

      def self.call(interest)
        new(interest).call
      end

      def initialize(interest)
        @interest = interest
      end

      def call
        candidates = semantic_interest? ? semantic_candidates : role_candidates
        hot_scores =
          TopicHotScore.where(topic_id: candidates.map(&:first)).pluck(:topic_id, :score).to_h
        maximum_hot_score = hot_scores.values.max.to_f
        maximum_hot_score = 1.0 unless maximum_hot_score.positive?
        now = Time.current

        rows =
          candidates.map do |topic_id, semantic_score|
            hot_score = hot_scores.fetch(topic_id, 0.0).to_f / maximum_hot_score
            score = (SEMANTIC_WEIGHT * semantic_score) + (HOT_WEIGHT * hot_score)

            {
              interest_id: @interest.id,
              topic_id:,
              semantic_score: semantic_score.clamp(0.0, 1.0),
              hot_score: hot_score.clamp(0.0, 1.0),
              score: score.clamp(0.0, 1.0),
              refreshed_at: now,
              created_at: now,
              updated_at: now,
            }
          end

        Interest.transaction do
          @interest.topic_candidates.delete_all
          TopicCandidate.insert_all!(rows) if rows.present?
        end

        rows.length
      end

      private

      def semantic_interest?
        @interest.kind_semantic?
      end

      def semantic_candidates
        return embedding_candidates if embeddings_available?

        keyword_candidates
      rescue StandardError => error
        Discourse.warn_exception(
          error,
          message: "Personalized feed: embedding candidate refresh failed for #{@interest.slug}",
        )
        keyword_candidates
      end

      def embeddings_available?
        defined?(DiscourseAi::Embeddings) && DiscourseAi::Embeddings.enabled?
      end

      def embedding_candidates
        vector = DiscourseAi::Embeddings::Vector.instance
        schema = DiscourseAi::Embeddings::Schema.for(Topic)
        query_vector = vector.vector_from(@interest.search_text, true)

        schema
          .asymmetric_similarity_search(
            query_vector,
            limit: candidate_limit,
            offset: 0,
          ) do |builder|
            builder.join("topics pf_topics ON pf_topics.id = topic_id")
            builder.join("categories pf_categories ON pf_categories.id = pf_topics.category_id")
            builder.where(public_topic_sql, archetype: Archetype.default)
          end
          .map { |result| [result.topic_id, similarity(result.distance, vector.vdef.pg_function)] }
      end

      def keyword_candidates
        pattern = "%#{ActiveRecord::Base.sanitize_sql_like(@interest.search_text)}%"

        public_topics
          .left_joins(:tags)
          .where("topics.title ILIKE :pattern OR tags.name ILIKE :pattern", pattern:)
          .joins("LEFT JOIN topic_hot_scores pf_hot ON pf_hot.topic_id = topics.id")
          .group("topics.id")
          .order(Arel.sql("MAX(COALESCE(pf_hot.score, 0)) DESC, MAX(topics.bumped_at) DESC"))
          .limit(candidate_limit)
          .pluck("topics.id")
          .map { |topic_id| [topic_id, 1.0] }
      end

      def role_candidates
        topics = public_topics

        topics =
          if @interest.kind_staff?
            topics.joins(:user).where("users.admin OR users.moderator")
          else
            topics
              .joins("JOIN group_users pf_group_users ON pf_group_users.user_id = topics.user_id")
              .joins("JOIN groups pf_groups ON pf_groups.id = pf_group_users.group_id")
              .where("pf_groups.name = ?", @interest.role_key)
          end

        topics
          .joins("LEFT JOIN topic_hot_scores pf_hot ON pf_hot.topic_id = topics.id")
          .order(Arel.sql("COALESCE(pf_hot.score, 0) DESC, topics.bumped_at DESC"))
          .limit(candidate_limit)
          .pluck(:id)
          .map { |topic_id| [topic_id, 1.0] }
      end

      def public_topics
        Topic
          .joins(:category)
          .where(archetype: Archetype.default, visible: true, deleted_at: nil)
          .where(categories: { read_restricted: false })
          .where.not(id: Category.where.not(topic_id: nil).select(:topic_id))
      end

      def public_topic_sql
        <<~SQL
          pf_topics.archetype = :archetype
          AND pf_topics.visible
          AND pf_topics.deleted_at IS NULL
          AND NOT pf_categories.read_restricted
          AND NOT EXISTS (
            SELECT 1 FROM categories pf_definition_categories
            WHERE pf_definition_categories.topic_id = pf_topics.id
          )
        SQL
      end

      def similarity(distance, pg_function)
        adjusted_distance = pg_function == "<#>" ? (distance.to_f + 1).abs : distance.to_f
        1.0 / (adjusted_distance + 1.0)
      end

      def candidate_limit
        SiteSetting.personalized_feed_candidate_limit
      end
    end
  end
end
