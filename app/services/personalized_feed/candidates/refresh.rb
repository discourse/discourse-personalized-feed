# frozen_string_literal: true

module PersonalizedFeed
  module Candidates
    class Refresh
      SEMANTIC_WEIGHT = 0.75
      HOT_WEIGHT = 0.25
      # Comparable to a strong embedding similarity, so interests refreshed by keyword
      # fallback rank on the same scale as interests refreshed by embeddings.
      KEYWORD_MATCH_SCORE = 0.6

      def self.call(interest)
        new(interest).call
      end

      def initialize(interest)
        @interest = interest
      end

      def call
        candidates = semantic_candidates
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
              active: true,
              refreshed_at: now,
              created_at: now,
              updated_at: now,
            }
          end

        # Rows leaving the top of an interest are deactivated, not deleted, so user
        # activity keeps counting toward inference for the full lookback window even
        # after a topic falls out of the served candidate set.
        Interest.transaction do
          if rows.present?
            TopicCandidate.upsert_all(
              rows,
              unique_by: "idx_pf_candidates_unique",
              update_only: %i[semantic_score hot_score score active refreshed_at],
            )
          end
          @interest
            .topic_candidates
            .where(active: true)
            .where("refreshed_at < ?", now)
            .update_all(active: false)
          @interest
            .topic_candidates
            .where(active: false)
            .where("refreshed_at < ?", inference_retention_cutoff)
            .delete_all
        end

        rows.length
      end

      private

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
        eligible_ids = TopicScope.eligible_ids.to_sql

        @interest
          .search_texts
          .flat_map do |search_text|
            query_vector = cached_query_vector(vector, search_text)

            schema
              .asymmetric_similarity_search(
                query_vector,
                limit: candidate_limit,
                offset: 0,
              ) { |builder| builder.where("topic_id IN (#{eligible_ids})") }
              .map do |result|
                [result.topic_id, similarity(result.distance, vector.vdef.pg_function)]
              end
          end
          .group_by(&:first)
          .map { |topic_id, rows| [topic_id, rows.map(&:last).max] }
          .sort_by { |(_topic_id, score)| -score }
          .first(candidate_limit)
      end

      def keyword_candidates
        patterns =
          @interest.search_texts.map { |text| "%#{ActiveRecord::Base.sanitize_sql_like(text)}%" }

        TopicScope
          .eligible
          .left_joins(:tags)
          .where(
            "topics.title ILIKE ANY (ARRAY[:patterns]) OR tags.name ILIKE ANY (ARRAY[:patterns])",
            patterns:,
          )
          .joins("LEFT JOIN topic_hot_scores pf_hot ON pf_hot.topic_id = topics.id")
          .group("topics.id")
          .order(Arel.sql("MAX(COALESCE(pf_hot.score, 0)) DESC, MAX(topics.bumped_at) DESC"))
          .limit(candidate_limit)
          .pluck("topics.id")
          .map { |topic_id| [topic_id, KEYWORD_MATCH_SCORE] }
      end

      def similarity(distance, pg_function)
        adjusted_distance = pg_function == "<#>" ? (distance.to_f + 1).abs : distance.to_f
        1.0 / (adjusted_distance + 1.0)
      end

      # The interest catalog is small and stable, so query embeddings are cached to
      # avoid re-running remote inference on every scheduled refresh.
      def cached_query_vector(vector, search_text)
        cache_key =
          "personalized-feed-query-embedding:#{vector.vdef.id}:#{Digest::SHA1.hexdigest(search_text)}"
        Discourse
          .cache
          .fetch(cache_key, expires_in: 1.week) { vector.vector_from(search_text, true) }
      end

      def inference_retention_cutoff
        SiteSetting.personalized_feed_activity_lookback_days.days.ago
      end

      def candidate_limit
        SiteSetting.personalized_feed_candidate_limit
      end
    end
  end
end
