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

      def self.call(topic)
        return [] if !available?
        key = "pf:neighbors:#{model_key}:#{topic.id}:#{topic.updated_at.to_i}"
        Discourse
          .cache
          .fetch(key, expires_in: 1.hour) do
            # Topic-to-topic (symmetric) search: no query embedding/API call.
            rows =
              ActiveRecord::Base.transaction(requires_new: true) do
                previous = DB.query_single("SHOW statement_timeout").first
                DB.exec("SET LOCAL statement_timeout = '2s'")
                results =
                  DiscourseAi::Embeddings::Schema
                    .for(Topic)
                    .symmetric_similarity_search(topic) do |builder|
                      builder.where("topic_id IN (#{TopicScope.eligible_ids.to_sql})")
                    end
                # On exceptions the savepoint rollback restores the previous timeout.
                DB.exec("SET LOCAL statement_timeout = ?", previous)
                results
              end
            # Core's search may return arbitrary results for a missing seed vector.
            # A genuine search includes its own seed; do not learn from missing vectors.
            if rows.none? { |row| row.topic_id == topic.id }
              []
            else
              rows.map(&:topic_id).reject { |id| id == topic.id }.first(LIMIT)
            end
          end
      end
    end
  end
end
