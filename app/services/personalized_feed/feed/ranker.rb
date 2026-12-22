# frozen_string_literal: true

module PersonalizedFeed
  module Feed
    class Ranker
      LOOKAHEAD = 12
      RECENT_WINDOW = 4
      MIN_EXPLORATION_GAP = 4
      MAX_EXPLORATION_GAP = 10
      READ_WEIGHTS = { unseen: 1.0, continuing: 0.88, caught_up: 0.15 }.freeze

      def self.read_state(last_read, last_visited, highest_post_number)
        return :caught_up if last_read.to_i.positive? && last_read >= highest_post_number
        last_visited || last_read.to_i.positive? ? :continuing : :unseen
      end

      def self.repeats(history, topic_id)
        entry = history[topic_id.to_s.to_sym]
        entry && entry[:at] >= 7.days.ago.to_i ? entry[:count] : 0
      end

      # Count only activity at least a minute newer. A burst of nearly
      # simultaneous posts shouldn't overwhelm agreement between signals.
      def self.activity_ranks(recent)
        rank = 0
        recent.to_h do |id, at|
          rank += 1 while recent[rank][1] - at >= 60
          [id, rank]
        end
      end

      def self.score(
        relevance:,
        strongest:,
        activity_rank:,
        age:,
        read_state:,
        exposures:,
        penalty:
      )
        # Position among the most recently active discussions gives a usable
        # prior on both quiet and busy sites. A bump alone doesn't count.
        activity = activity_rank ? 4.0 / (4 + activity_rank) / (1 + age / 3.0) : 0.0
        freshness = 0.1 / (1 + age / 7.0)
        # Give a strong individual match room to outrank a recent weak one.
        # Many low-confidence matches cannot earn this bonus by accumulation.
        strong_match = (2 * strongest - 1).clamp(0.0, 1.0)
        (0.65 * relevance + strong_match + activity + freshness) * TopicActivity.multiplier(age) *
          READ_WEIGHTS.fetch(read_state) * (0.8**[exposures, 5].min) * (1.0 - penalty)
      end

      def self.call(rows, limit:)
        sorted = rows.sort_by { |row| [row[:archive] ? 1 : 0, -row[:score], -row[:topic_id]] }
        exploration, personal = sorted.partition { |row| row[:source] == "fresh" }
        exploration.reject! { |row| row[:archive] || row[:read_state] != :unseen }
        exploration.clear if personal.count { |row| !row[:archive] } < MIN_EXPLORATION_GAP
        result = []
        last_exploration = nil
        while personal.present? && result.size < limit
          archive = personal.first[:archive]
          recent = result.last(RECENT_WINDOW)
          candidates = personal.first(LOOKAHEAD).take_while { |row| row[:archive] == archive }
          index = candidates.each_index.max_by { |i| adjusted_score(candidates[i], recent) }
          # Always lead with a match. Promote timely exploration when it beats
          # the next match, leaving at least three personal rows in between.
          position = result.size + 1
          gap = position - last_exploration.to_i
          if !archive && exploration.any? && position > 1 &&
               (!last_exploration || gap >= MIN_EXPLORATION_GAP) &&
               (
                 gap >= MAX_EXPLORATION_GAP ||
                   adjusted_score(exploration.first, recent) >
                     adjusted_score(candidates[index], recent)
               )
            result << exploration.shift
            last_exploration = position
          else
            result << personal.delete_at(index)
          end
        end
        result
      end

      def self.adjusted_score(row, recent)
        # Soft costs preserve strong matches and allow a single-interest feed to fill.
        score = row[:score]
        score *= 0.7 if recent.any? { |other| other[:author_id] == row[:author_id] }
        score *= 0.75 if recent.any? { |other| other[:seed_id] == row[:seed_id] }
        score *= 0.65 if recent.count { |other| other[:category_id] == row[:category_id] } >= 2
        score
      end
      private_class_method :adjusted_score
    end
  end
end
