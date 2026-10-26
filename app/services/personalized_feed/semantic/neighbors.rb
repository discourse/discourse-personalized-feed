# frozen_string_literal: true
module PersonalizedFeed
  module Semantic
    class Neighbors
      LIMIT = 60
      def self.available?
        defined?(DiscourseAi::Embeddings) && DiscourseAi::Embeddings.enabled? &&
          EmbeddingDefinition.exists?(id: SiteSetting.ai_embeddings_selected_model)
      end

      def self.model_key
        return "unavailable" if !available?
        vector = DiscourseAi::Embeddings::Vector.instance
        "#{vector.vdef.id}:#{vector.vdef.strategy_id}"
      end

      def self.call(topic, mode: :recent)
        return [] if !available?
        budgets = mode == :recent ? TopicActivity.budgets : [LIMIT]
        key =
          "pf:neighbors:v2:#{model_key}:#{TopicActivity.cache_key}:#{mode}:#{budgets.join("-")}:#{topic.id}:#{topic.updated_at.to_i}"
        Discourse
          .cache
          .fetch(key, expires_in: 1.hour) do
            schema = DiscourseAi::Embeddings::Schema.for(Topic)
            stored = TopicActivity.with_timeout { schema.find_by_target(topic) }
            next [] unless stored
            # Reuse the stored vector; the search API's name does not imply new inference.
            embedding = JSON.parse(stored.embeddings)
            bands =
              mode == :recent ? TopicActivity::BANDS : [mode == :archive ? [365, nil] : [0, nil]]
            rows =
              bands
                .zip(budgets)
                .flat_map do |(lower, upper), budget|
                  scope =
                    TopicActivity.in_band(TopicScope.eligible, lower, upper).where.not(id: topic.id)
                  TopicActivity.with_timeout do
                    schema.asymmetric_similarity_search(
                      embedding,
                      limit: budget,
                      offset: 0,
                    ) { |builder| builder.where("topic_id IN (#{scope.select(:id).to_sql})") }
                  end
                end
            # Distances share the same model and seed vector across every age band.
            rows
              .select { |row| row.distance.to_f.finite? }
              .sort_by { |row| [row.distance.to_f, -row.topic_id] }
              .map(&:topic_id)
              .uniq
              .first(LIMIT)
          end
      end
    end
  end
end
