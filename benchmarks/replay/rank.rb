# frozen_string_literal: true

# Run in the Discourse bundle. This intentionally does not boot Rails, query a
# site or swap providers in production. Inputs are produced offline by build.py.
require "active_support/all"
require "json"
require_relative "../../app/models/personalized_feed/topic_activity"
require_relative "../../app/services/personalized_feed/feed/fusion"
require_relative "../../app/services/personalized_feed/feed/ranker"

module PersonalizedFeed
  class Replay
    K = 10
    # These diagnostic variants never affect the site's single ranking.
    EVIDENCE = %w[semantic collaborative tag].freeze
    DISCOUNTS = Array.new(K) { |i| 1.0 / Math.log2(i + 2) }.freeze

    def initialize(sensitivity: false)
      @sensitivity = sensitivity
      @observations = Hash.new { |h, variant| h[variant] = [] }
    end

    def day(pool, neighbors, examples)
      @pool =
        pool.to_h do |id, seconds, author|
          [
            id,
            {
              topic_id: id,
              age: seconds / 86_400.0,
              author_id: author,
              category_id: 1,
              read_state: :unseen,
            },
          ]
        end
      recent =
        pool.first(50).filter_map { |id, seconds, _| [id, -seconds] if seconds <= 30 * 86_400 }
      @activity_ranks = Feed::Ranker.activity_ranks(recent)
      examples.each do |reader, seeds, seen, labels|
        @reader = reader
        @labels = labels
        @older = labels.select { |id| @pool[id][:age] >= 7 }
        known = seen.to_set
        @latest = @pool.keys.reject { |id| known.include?(id) }
        @fresh = @pool.keys.first(50).reject { |id| known.include?(id) || @pool[id][:age] > 30 }
        record(:latest, @latest.first(K))
        if @sensitivity
          [3, 10, 60].each { |k| rank(:"rrf_#{k}", fuse(seeds, neighbors, known, k)) }
          next
        end

        candidates = fuse(seeds, neighbors, known, Feed::Fusion::RANK_CONSTANT)
        EVIDENCE.each { |kind| rank(kind.to_sym, with_evidence(candidates, [kind])) }
        EVIDENCE.each do |kind|
          rank(:"without_#{kind}", with_evidence(candidates, EVIDENCE - [kind]))
        end
        rank(:unified, candidates)
      end
    end

    def fuse(seeds, neighbors, known, k)
      all = Feed::Fusion.new(rank_constant: k)
      seeds.each do |weight, seed_id|
        seed = { topic_id: seed_id, weight: }
        neighbors.fetch(seed_id.to_s).each { |kind, ids| all.add(kind, seed, ids) }
      end
      # Restrict every variant to discovery. Filter *after* neighbor
      # retrieval so a known item cannot promote a lower-ranked neighbor.
      all.candidates.reject { |row| known.include?(row[:topic_id]) }
    end

    # Fusion retains its two best seeds independently within each signal.
    # Drop evidence *before* truncating the pool, then rescore surviving rows.
    def with_evidence(candidates, kinds)
      candidates.filter_map do |row|
        signals = row[:signals].select { |s| kinds.include?(s[:kind]) }
        row.merge(signals:, score: Feed::Fusion.score(signals)) if signals.present?
      end
    end

    def rank(variant, candidates)
      retained =
        candidates
          .sort_by do |row|
            id = row[:topic_id]
            [-row[:score] * TopicActivity.multiplier(@pool[id][:age]), -id]
          end
          .first(300)
      rows =
        retained.map do |row|
          topic = @pool.fetch(row[:topic_id])
          score =
            Feed::Ranker.score(
              relevance: row[:score],
              strongest: row[:signals].first[:strength],
              activity_rank: @activity_ranks[topic[:topic_id]],
              age: topic[:age],
              read_state: :unseen,
              exposures: 0,
              penalty: 0,
            )
          topic.merge(source: "personalized", score:, seed_id: row[:signals].first[:seed_id])
        end
      ids = rows.pluck(:topic_id).to_set
      @fresh.each do |id|
        next if ids.include?(id)
        topic = @pool.fetch(id)
        score =
          Feed::Ranker.score(
            relevance: 0,
            strongest: 0,
            activity_rank: @activity_ranks[id],
            age: topic[:age],
            read_state: :unseen,
            exposures: 0,
            penalty: 0,
          )
        rows << topic.merge(source: "fresh", score:)
      end
      ranked = Feed::Ranker.call(rows, limit: K)
      record(variant, ranked.pluck(:topic_id), ranked.count { |r| r[:source] == "fresh" })
    end

    def record(variant, order, fresh = 0)
      extra = order - @latest.first(K)
      hits = order & @labels
      dcg = order.each_index.sum { |i| @labels.include?(order[i]) ? DISCOUNTS[i] : 0.0 }
      @observations[variant] << {
        reader: @reader,
        full: order.size == K ? 1 : 0,
        fresh:,
        outside_latest: extra.size,
        extra_hits: (extra & @labels).size,
        displaced_hits: ((@latest.first(K) & @labels) - order).size,
        hit: hits.any? ? 1 : 0,
        recall: hits.size.to_f / @labels.size,
        ndcg: dcg / DISCOUNTS.first(@labels.size).sum,
        older_hits: (order & @older).size,
        older: @older.size,
      }
    end

    def report
      reference = @observations.fetch(:latest)
      @observations.each do |variant, observations|
        rows = observations.group_by { |o| o[:reader] }
        stats = { days: observations.length, readers: rows.length }
        %i[full hit recall ndcg fresh outside_latest].each do |metric|
          stats[metric] = (observations.sum { |o| o[metric] }.to_f / observations.size).round(4)
        end
        stats[:reader_ndcg] = (
          rows.values.sum { |r| r.pluck(:ndcg).sum / r.length } / rows.length
        ).round(4)
        stats[:extra_hits] = observations.pluck(:extra_hits).sum
        stats[:displaced_hits] = observations.pluck(:displaced_hits).sum
        stats[:older_hits] = observations.pluck(:older_hits).sum
        stats[:older] = observations.pluck(:older).sum
        stats[:ndcg_delta_vs_latest] = paired_interval(observations, reference)
        if variant.to_s.start_with?("without_")
          stats[:ndcg_delta_restoring_input] = paired_interval(
            @observations.fetch(:unified),
            observations,
          )
        end
        puts "#{variant} #{stats.to_json}"
      end
    end

    # Paired resampling of whole readers preserves correlated days within a reader.
    def paired_interval(observations, reference)
      delta =
        observations
          .zip(reference)
          .group_by { |o, _| o[:reader] }
          .values
          .map { |rows| [rows.sum { |o, r| o[:ndcg] - r[:ndcg] }, rows.length] }
      random = Random.new(8347)
      bootstrap =
        Array
          .new(1000) do
            sum = 0.0
            count = 0
            delta.size.times do
              change, n = delta.sample(random:)
              sum += change
              count += n
            end
            sum / count
          end
          .sort
      [bootstrap[24].round(4), bootstrap[974].round(4)]
    end
  end
end

if $PROGRAM_NAME == __FILE__
  replay = PersonalizedFeed::Replay.new(sensitivity: ARGV.delete("--sensitivity"))
  ARGF.each_line { |line| replay.day(*JSON.parse(line)) }
  replay.report
end
