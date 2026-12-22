# frozen_string_literal: true

module PersonalizedFeed
  module Feed
    class Retrieval
      NEGATIVE_LIMIT = 6

      def self.model_key
        "unified:v1:#{Collaborative::Neighbors.model_key}:#{Semantic::Neighbors.model_key}"
      end

      def initialize(user, scope:)
        @user = user
        @scope = scope
        @fusion = Fusion.new
        @errors = {}
        @providers = { "collaborative" => Collaborative::Neighbors.method(:cached_ids) }
        @providers["semantic"] = Semantic::Neighbors.new unless Semantic::Neighbors.model_key ==
          Semantic::Neighbors::UNAVAILABLE
      end

      def call(seeds)
        negatives =
          Feedback
            .where(user_id: @user.id, affinity: -1, excluded_seed: false, dismissed: false)
            .order(updated_at: :desc, topic_id: :desc)
            .limit(NEGATIVE_LIMIT)
            .pluck(:topic_id)
        ids = seeds.map { |seed| seed[:topic_id] } + negatives
        topics = ids.empty? ? {} : @scope.where(topics: { id: ids }).index_by(&:id)
        @seeds = seeds.select { |seed| topics.key?(seed[:topic_id]) }
        @counts = { seeded_preparations: @seeds.any? ? 1 : 0, seeds: @seeds.size }
        @counts[:embedding_seeds] = @seeds.size if @providers.key?("semantic")

        @seeds.each do |seed|
          return nil unless yield
          retrieve(topics[seed[:topic_id]], seed, :recent)
        end

        return nil unless yield
        with_signal("local") do
          RelatedTopics.call(@user, @seeds, topics, @fusion, scope: @scope, negatives:)
        end

        if @seeds.any? && needs_archive?
          @counts[:archive_preparations] = 1
          @seeds.each do |seed|
            return nil unless yield
            retrieve(topics[seed[:topic_id]], seed, :archive)
          end
        end

        negatives.each do |id|
          next unless topics.key?(id)
          return nil unless yield
          @providers.each do |kind, provider|
            with_signal(kind) do
              @fusion.penalize(kind, id, [id] + provider.call(topics[id], mode: :all))
            end
          end
        end

        candidates = eligible_candidates
        matched = candidates.any? { |candidate| candidate[:score].positive? }
        # Never replace usable inventory with an empty result caused by retrieval failure.
        if @errors.any? && !matched
          Metrics.record(
            @user.id,
            @counts.slice(:semantic_errors, :collaborative_errors, :local_errors),
          )
          raise @errors.values.first
        end
        @counts[:matched_preparations] = 1 if matched
        @counts[:partial_preparations] = 1 if @errors.any?
        { candidates:, counts: @counts }
      end

      private

      def retrieve(topic, seed, mode)
        @providers.each do |kind, provider|
          with_signal(kind) do
            ids =
              if mode == :recent
                provider.call(topic) do |embedded|
                  @counts[:embedded_seeds] = @counts.fetch(:embedded_seeds, 0) + 1 if embedded
                end
              else
                provider.call(topic, mode:)
              end
            @fusion.add(kind, seed, ids)
            if mode == :recent && ids.present?
              key = :"#{kind}_matched_seeds"
              @counts[key] = @counts.fetch(key, 0) + 1
            end
          end
        end
      end

      # Stop querying a failing provider for the rest of this preparation.
      def with_signal(kind)
        return if @errors.key?(kind)
        yield
      rescue StandardError => error
        @errors[kind] = error
        @counts[:"#{kind}_errors"] = 1
        Discourse.warn_exception(error, message: "Personalized feed: #{kind} retrieval failed")
      end

      def needs_archive?
        return true if @fusion.ids.empty?
        limit = TopicQuery::DEFAULT_PER_PAGE_COUNT
        TopicActivity
          .in_band(@scope.where(topics: { id: @fusion.ids }), 0, 365)
          .reorder(nil)
          .distinct
          .limit(limit)
          .pluck("topics.id")
          .length < limit
      end

      def eligible_candidates
        candidates = @fusion.candidates
        return [] if candidates.empty?
        activity =
          @scope
            .where(topics: { id: candidates.pluck(:topic_id) })
            .reorder(nil)
            .pluck("topics.id", Arel.sql(TopicActivity::SQL))
            .to_h
        candidates
          .select { |candidate| activity.key?(candidate[:topic_id]) }
          .sort_by do |candidate|
            age = TopicActivity.age_days(activity.fetch(candidate[:topic_id]), nil)
            [
              candidate[:score].positive? ? 0 : 1,
              age > 365 ? 1 : 0,
              -candidate[:score] * TopicActivity.multiplier(age) * (1 - candidate[:penalty].to_f),
              -candidate[:topic_id],
            ]
          end
          .first(Build::LIMIT)
      end
    end
  end
end
