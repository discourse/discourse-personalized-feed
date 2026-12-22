# frozen_string_literal: true
module PersonalizedFeed
  module Semantic
    class Neighbors
      LIMIT = 60
      UNAVAILABLE = "unavailable"

      def self.definition
        unless defined?(DiscourseAi::Embeddings) && SiteSetting.discourse_ai_enabled &&
                 SiteSetting.ai_embeddings_enabled &&
                 SiteSetting.ai_embeddings_selected_model.present?
          return
        end
        EmbeddingDefinition.find_by(id: SiteSetting.ai_embeddings_selected_model)
      end

      def self.available?
        definition.present?
      end

      def self.model_key(model = definition)
        return UNAVAILABLE unless model
        [
          model.id,
          model.version,
          model.strategy_id,
          model.strategy_version,
          model.dimensions,
          model.pg_function,
        ].join(":")
      end

      # One provider instance per preparation. Capture the definition once so
      # all seeds and cache keys use the same model, even during reconfiguration.
      def initialize
        @definition = self.class.definition
      end

      def call(topic, mode: :recent)
        return [] unless @definition
        budgets = mode == :recent ? (@budgets ||= TopicActivity.budgets) : [LIMIT]
        key =
          "pf:neighbors:v4:#{self.class.model_key(@definition)}:#{TopicActivity.cache_key}:#{mode}:#{budgets.join("-")}:#{topic.id}:#{topic.updated_at.to_i}"
        result = TopicActivity.cached_neighbors(key) { find_neighbors(topic, mode, budgets) }
        yield result[:embedded] if block_given?
        result[:ids]
      end

      private

      def find_neighbors(topic, mode, budgets)
        @schema ||= DiscourseAi::Embeddings::Schema.for(Topic, vector_def: @definition)
        stored = @schema.find_by_target(topic)
        if !stored || stored.model_version != @definition.version ||
             stored.strategy_version != @definition.strategy_version
          return { embedded: false, ids: [] }
        end

        # Reuse stored vectors without running inference.
        embedding = JSON.parse(stored.embeddings)
        bands = mode == :recent ? TopicActivity::BANDS : [mode == :archive ? [365, nil] : [0, nil]]
        rows =
          bands
            .zip(budgets)
            .flat_map do |(lower, upper), budget|
              scope =
                TopicActivity.in_band(TopicScope.eligible, lower, upper).where.not(id: topic.id)
              @schema.asymmetric_similarity_search(embedding, limit: budget, offset: 0) do |builder|
                # A model can be upgraded in place, leaving vectors from both
                # revisions in the table until the backfill finishes.
                builder.where(
                  "model_version = :pf_model AND strategy_version = :pf_strategy",
                  pf_model: @definition.version,
                  pf_strategy: @definition.strategy_version,
                )
                # Evaluate visibility as each nearest neighbor is visited. Without
                # the OFFSET 0 boundary, broad date ranges can make PostgreSQL
                # fetch every embedding in the range and sort it for each seed.
                eligible =
                  scope.where("topics.id = #{@schema.table}.topic_id").select("1").offset(0)
                builder.where("EXISTS (#{eligible.to_sql})")
              end
            end

        ids =
          rows
            .select { |row| row.distance.to_f.finite? }
            .sort_by { |row| [row.distance.to_f, -row.topic_id] }
            .map(&:topic_id)
            .uniq
            .first(LIMIT)
        { embedded: true, ids: }
      end
    end
  end
end
