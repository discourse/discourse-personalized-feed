# frozen_string_literal: true

# One JSON line per import horizon. No labels or database connection enter the ranker.
require_relative "../rank"

module PersonalizedFeed
  class MirrorReplay < Replay
    def initialize
      super(sensitivity: false)
    end

    def lists(pool, neighbors, examples, hot)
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
      examples.map do |seeds, seen|
        known = seen.to_set
        @fresh = @activity_ranks.keys.reject { |id| known.include?(id) }
        candidates = fuse(seeds, neighbors, known, Feed::Fusion::RANK_CONSTANT)
        order = rank(:mirror, candidates)
        if order.size < K
          fill = hot.reject { |id| known.include?(id) || order.include?(id) }
          order.concat(fill.first(K - order.size))
        end
        order
      end
    end

    def record(_variant, order, _fresh)
      order
    end
  end
end

if $PROGRAM_NAME == __FILE__
  replay = PersonalizedFeed::MirrorReplay.new
  STDOUT.sync = true
  STDIN.each_line { |line| puts JSON.generate(replay.lists(*JSON.parse(line))) }
end
