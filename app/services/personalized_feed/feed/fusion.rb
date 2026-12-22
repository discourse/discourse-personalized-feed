# frozen_string_literal: true

module PersonalizedFeed
  module Feed
    # Ranks are comparable across providers. Vector distances and co-like scores aren't.
    class Fusion
      RANK_CONSTANT = 10.0
      WEIGHTS = {
        "semantic" => 1.0,
        "collaborative" => 1.0,
        "tag" => 0.55,
        "category" => 0.2,
      }.freeze
      SUPPORT_PER_SIGNAL = 2
      SECONDARY_WEIGHT = 0.25
      NEGATIVE_WEIGHT = 0.7

      def initialize(rank_constant: RANK_CONSTANT)
        @rank_constant = rank_constant.to_f
        @matches = {}
        @penalties = {}
      end

      def add(kind, seed, ids)
        ids.uniq.each_with_index do |id, rank|
          next if id == seed[:topic_id]
          strength = seed[:weight] * WEIGHTS.fetch(kind) * discount(rank)
          signals = @matches[id] ||= {}
          key = [kind, seed[:topic_id]]
          signals[key] = [signals[key].to_f, strength].max
        end
      end

      def penalize(kind, seed_id, ids)
        ids.uniq.each_with_index do |id, rank|
          strength = NEGATIVE_WEIGHT * WEIGHTS.fetch(kind) * discount(rank)
          next if @penalties.dig(id, :penalty).to_f >= strength
          @penalties[id] = { penalty: strength, penalty_seed_id: seed_id, penalty_kind: kind }
        end
      end

      def ids
        @matches.keys
      end

      def candidates
        (ids | @penalties.keys).map do |id|
          signals =
            @matches
              .fetch(id, {})
              .map { |(kind, seed_id), strength| { kind:, seed_id:, strength: strength.round(6) } }
          signals.sort_by! { |signal| [-signal[:strength], signal[:kind], -signal[:seed_id]] }
          # Keep provenance bounded even when all of a reader's interests overlap.
          kept = Hash.new(0)
          signals.select! { |signal| (kept[signal[:kind]] += 1) <= SUPPORT_PER_SIGNAL }
          { topic_id: id, score: self.class.score(signals), signals:, **@penalties.fetch(id, {}) }
        end
      end

      # A second supporting seed strengthens a signal without letting one popular
      # subject accumulate twelve full votes. Inputs are strongest first per kind.
      def self.score(signals)
        signals
          .group_by { |signal| signal[:kind] }
          .sum(0.0) do |_, group|
            group.first[:strength] + SECONDARY_WEIGHT * group.second&.dig(:strength).to_f
          end
      end

      private

      def discount(zero_based_rank)
        (@rank_constant + 1) / (@rank_constant + 1 + zero_based_rank)
      end
    end
  end
end
