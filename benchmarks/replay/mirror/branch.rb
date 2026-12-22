# frozen_string_literal: true

# One JSON line per import horizon. No labels or database connection enter the ranker.
require_relative "../rank"
require_relative "../../../app/services/personalized_feed/feed/momentum"

module PersonalizedFeed
  class MirrorReplay < Replay
    def initialize
      super(sensitivity: false)
    end

    def lists(pool, neighbors, examples, hot, window = nil, control = "branch")
      @pool =
        pool.to_h do |topic_id, seconds, author_id|
          [
            topic_id,
            { topic_id:, age: seconds / 86_400.0, author_id:, category_id: 1, read_state: :unseen },
          ]
        end
      recent =
        pool.first(50).filter_map { |id, seconds, _| [id, -seconds] if seconds <= 30 * 86_400 }
      @activity_ranks = Feed::Ranker.activity_ranks(recent)
      activity, pairs = unpack_window(*window) if window
      examples.map do |seeds, seen|
        known = seen.to_set
        @fresh = @activity_ranks.keys.reject { |id| known.include?(id) }
        candidates = fuse(seeds, neighbors, known, Feed::Fusion::RANK_CONSTANT)
        if !window || control == "branch"
          baseline = fill(rank(:mirror, candidates), hot, known)
          next baseline unless window
        end
        interests = seeds.map { |weight, topic_id| { topic_id:, weight: } }
        momentum = Feed::Momentum.new(activity, interests, pairs)
        rows = served_rows(candidates, known, momentum)
        current = fill(Feed::Ranker.call(rows, limit: K, momentum:).pluck(:topic_id), hot, known)
        next current unless control
        if control == "no_slot"
          # Only the tenth-slot rule consumes the quiet label after scoring.
          rows.each { |row| row.delete(:quiet) }
          baseline = fill(Feed::Ranker.call(rows, limit: K, momentum:).pluck(:topic_id), hot, known)
        end
        [baseline, current]
      end
    end

    def record(_variant, order, _fresh)
      order
    end

    private

    def fill(order, hot, known)
      return order if order.size == K
      extras = hot.reject { |id| known.include?(id) || order.include?(id) }
      order + extras.first(K - order.size)
    end

    def unpack_window(rows, pairs)
      activity =
        rows.to_h do |id, quiet, features|
          score = Feed::Momentum.activity(**features.symbolize_keys)
          [id, { score:, quiet: }]
        end
      [activity, pairs.to_h { |id, encoded| [id, Feed::Momentum.unpack(encoded.unpack1("m0"))] }]
    end

    def served_rows(candidates, known, momentum)
      prepared =
        candidates
          .sort_by do |row|
            id = row[:topic_id]
            [-row[:score] * TopicActivity.multiplier(@pool[id][:age]), -id]
          end
          .first(300)
          .index_by { |row| row[:topic_id] }
      momentum.combine!(prepared) { |row| row[:signals] }
      ids = prepared.keys | @fresh | momentum.topics
      ids.filter_map do |id|
        next if known.include?(id)
        topic = @pool.fetch(id)
        row =
          Feed::Ranker.row(
            id,
            candidate: prepared[id],
            activity_rank: @activity_ranks[id],
            age: topic[:age],
            read_state: :unseen,
            momentum:,
          )
        row.merge(author_id: topic[:author_id], category_id: 1)
      end
    end
  end
end

if $PROGRAM_NAME == __FILE__
  replay = PersonalizedFeed::MirrorReplay.new
  STDOUT.sync = true
  STDIN.each_line { |line| puts JSON.generate(replay.lists(*JSON.parse(line))) }
end
