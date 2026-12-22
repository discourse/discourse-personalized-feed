# frozen_string_literal: true

module PersonalizedFeed
  module Feed
    # One site-wide activity estimate and up to twelve private interests per visitor.
    # The replay uses the same score, affinity pooling and placement rules as the feed.
    class Momentum
      POOL = 128
      BACKGROUND = 2_000
      FULL_WEIGHT = 20
      MIN_ACTIVE = 4
      REFERENCE_POSITION = 10
      SIMILARITY_THRESHOLD = 0.025
      SCALE = 10_000
      MISSING = -32_768

      def self.unpack(values)
        values
          .unpack("s<*")
          .each_slice(2)
          .map do |cosine, common|
            [cosine == MISSING ? nil : cosine.fdiv(SCALE), common.fdiv(SCALE)]
          end
      end

      # Rounded starting values from the offline conditional choice fit. These are
      # jointly fitted terms. For a given number of people, repeated posts alone
      # are weaker evidence that more people will join.
      def self.activity(
        since_post:,
        age:,
        people_15m:,
        people_4h:,
        replies_1h:,
        new_15m:,
        new_1h:,
        new_4h:,
        breadth:
      )
        -0.38 * Math.log(1 + since_post / 600.0) - 0.17 * Math.log(1 + age / 3600.0) +
          0.18 * Math.log(1 + people_15m) + 1.55 * Math.log(1 + people_4h) -
          0.80 * Math.log(1 + replies_1h) + 0.25 * Math.log(0.25 + new_15m) +
          0.63 * Math.log(0.25 + new_1h) - 0.58 * Math.log(0.25 + new_4h) -
          0.67 * Math.log(1 + breadth)
      end

      def self.weight(activity)
        busy = activity.count { |_, item| !item[:quiet] }
        busy < MIN_ACTIVE ? 0.0 : [busy.to_f / FULL_WEIGHT, 1.0].min
      end

      def initialize(activity, seeds, pairs)
        @activity = activity
        @seed_ids = seeds.pluck(:topic_id).to_set
        @weight = self.class.weight(activity)
        # An ordinary top-ten discussion should remain comparable to a strong
        # match outside the active window as traffic changes over the day.
        @reference = activity.values.pluck(:score).max(REFERENCE_POSITION).last
        @interests =
          seeds.filter_map do |seed|
            id = seed[:topic_id]
            [id, seed[:weight], pairs[id]] if pairs[id] && seed[:weight].positive?
          end
      end

      attr_reader :weight, :seed_ids

      def topics
        @activity.keys
      end

      def quiet?(id)
        @activity.dig(id, :quiet)
      end

      def matches
        @matches ||= @activity.keys.each_with_index.to_h { |id, index| [id, affinity(id, index)] }
      end

      def evidence
        @evidence ||=
          matches.filter_map do |id, match|
            next if @seed_ids.include?(id) || match[:signals].empty?
            { topic_id: id, signals: match[:signals] }
          end
      end

      def combine!(candidates)
        evidence.each do |row|
          signals = yield row
          next if signals.empty?
          candidate = candidates[row[:topic_id]] ||= { score: 0.0, signals: [], penalty: 0.0 }
          # Keep the calibrated affinity separate from reciprocal ranks. The
          # two can support the same explanation without scoring it twice.
          candidate[:strongest] = candidate[:signals].first&.dig(:strength).to_f
          candidate[:signals] = (candidate[:signals] + signals)
            .sort_by { |signal| -signal[:strength] }
            .uniq { |signal| [signal[:kind], signal[:seed_id]] }
        end
      end

      def score(id, prior, relevance)
        return prior if @weight.zero?
        pace = @activity[id]
        odds =
          if pace
            delta = pace[:score] - @reference + matches[id][:affinity]
            Math.exp(delta.clamp(-12.0, 8.0))
          else
            0.0
          end
        (1.0 - @weight) * prior + @weight * (odds + 0.5 * relevance)
      end

      private

      def affinity(id, index)
        total = similarity = overlap = vector_weight = 0.0
        peak = strongest = 0.0
        similar_id = shared_id = nil
        @interests.each do |seed_id, weight, pairs|
          next if seed_id == id
          cosine, shared = pairs[index]
          if cosine
            vector_weight += weight
            similarity += cosine * weight
            if cosine > peak
              peak = cosine
              similar_id = seed_id
            end
          end
          total += weight
          overlap += shared * weight
          if shared > strongest
            strongest = shared
            shared_id = seed_id
          end
        end

        content = 8.05 * (vector_weight.positive? ? similarity / vector_weight : 0) + 4.75 * peak
        shared = 128.0 * (total.positive? ? overlap / total : 0) + 21.0 * strongest
        signals = []
        if peak >= SIMILARITY_THRESHOLD && content.positive?
          signals << { kind: "semantic", seed_id: similar_id, strength: content }
        end
        signals << { kind: "participants", seed_id: shared_id, strength: shared } if shared_id
        { affinity: (content + shared).clamp(-2.5, 3.0), signals: }
      end
    end
  end
end
