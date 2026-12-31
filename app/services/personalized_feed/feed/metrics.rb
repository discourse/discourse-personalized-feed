# frozen_string_literal: true

module PersonalizedFeed
  module Feed
    class Metrics
      TTL = 30.days
      RETENTION = 90.days
      PERIODS = [7, 28].freeze
      # RECORD receives the counters hash, then these sketches in order,
      # then the expiring user hash and optional first-page topic sketches.
      # Keep the Lua key indices in sync.
      SKETCHES = {
        users: "visitors",
        returning_users: "returning",
        discovery_readers: "discoveries",
        eligible_users: "eligible",
      }.freeze
      TOPIC_SKETCHES = {
        distinct_first_page_topics: "first_page_topics",
        distinct_quiet_topics: "quiet_topics",
      }.freeze
      # Keep checkpointing pre-upgrade counters while old workers and Redis hashes drain.
      LEGACY_COUNTERS =
        %w[semantic collaborative]
          .flat_map do |method|
            %w[
              visits
              eligible_visits
              empty_visits
              first_page_topics
              personalized_topics
              exposed
              opened
              preparations
            ].map { |counter| :"#{method}_#{counter}" }
          end
          .freeze
      COUNTERS =
        (
          %i[
            sessions
            served
            exposed
            opened
            measured_visits
            eligible_personalized_visits
            personalized_first_page_topics
            first_page_topics
            freshness_measured_visits
            first_page_recent_topics
            first_page_mid_age_topics
            first_page_older_topics
            first_page_archive_topics
            preparations
            archive_preparations
          ] + LEGACY_COUNTERS
        ).freeze
      SOURCES = %w[personalized fresh followed popular].freeze
      DISCOVERY_GROUPS = %w[recent_discovery other_discovery].freeze
      POSITION_GROUPS = {
        (1..5) => "positions_1_5",
        (6..10) => "positions_6_10",
        (11..) => "positions_11_plus",
      }.freeze
      EVIDENCE_GROUPS = %w[
        combined_topics
        semantic_topics
        collaborative_topics
        participants_topics
        tag_topics
        category_topics
      ].freeze
      ACTIVITY_GROUPS = %w[quiet_topics active_topics unmeasured_topics].freeze
      STAGES = %w[served exposed opened reads].freeze
      OUTCOMES = %w[ready no_history no_matches failed].freeze
      BUCKETS = {
        build: [10, 25, 50, 100, 200, 500, 1000, 2000],
        queue: [100, 500, 1000, 2000, 5000, 10_000, 30_000, 60_000, 120_000],
        prepare: [50, 100, 250, 500, 1000, 2000, 5000, 10_000, 30_000, 60_000],
        wait: [500, 1000, 2000, 5000, 10_000, 30_000, 60_000, 120_000],
      }.freeze
      TIMING_COUNTERS =
        BUCKETS
          .flat_map { |name, bounds| (bounds + [:over]).map { |bound| :"#{name}_ms_#{bound}" } }
          .freeze
      DIAGNOSTICS =
        (
          %i[
            visits
            ready_visits
            pending_visits
            no_history_visits
            no_matches_visits
            failed_visits
            empty_first_pages
            fill_only_visits
            stale_visits
            momentum_visits
            unseen_first_five
            continuing_first_five
            caught_up_first_five
            first_five_categories
            recent_first_page
            mid_age_first_page
            older_first_page
            archive_first_page
            discovery_opens
            discovery_reads
            feedback_more
            feedback_less
            feedback_dismiss
            feedback_undo
            feedback_automatic
            feedback_exclude_seed
            feedback_restore_seed
            seeded_preparations
            matched_preparations
            partial_preparations
            failed_preparations
            warm_preparations
            demand_preparations
            capacity_retries
            capacity_failures
            seeds
            embedding_seeds
            embedded_seeds
            semantic_matched_seeds
            collaborative_matched_seeds
            semantic_errors
            collaborative_errors
            local_errors
            fill_timeouts
          ] +
            SOURCES.product(STAGES + ["first_page"]).map { |source, stage| :"#{source}_#{stage}" } +
            (DISCOVERY_GROUPS + POSITION_GROUPS.values + EVIDENCE_GROUPS + ACTIVITY_GROUPS)
              .product(STAGES)
              .map { |group, stage| :"#{group}_#{stage}" } +
            OUTCOMES.map { |status| :"pending_#{status}" } + TIMING_COUNTERS
        ).freeze
      ALL_COUNTERS = (COUNTERS + DIAGNOSTICS).freeze
      TREND_COUNTERS = %i[
        visits
        ready_visits
        fill_only_visits
        empty_first_pages
        discovery_reads
        personalized_opened
        personalized_reads
      ].freeze

      RECORD = DiscourseRedis::EvalHelper.new <<~LUA
        if redis.call('exists', KEYS[1]) == 0 then
          redis.call('hset', KEYS[1], '__generation', ARGV[1])
        else
          redis.call('hsetnx', KEYS[1], '__generation', 'legacy')
        end
        -- A first page supplies one array of topic IDs per optional sketch.
        -- Redis retains only the distinct-count registers, never the arrays.
        for index = 7, #KEYS do
          local topics = cjson.decode(ARGV[index])
          if #topics > 0 then
            redis.call('pfadd', KEYS[index], unpack(topics))
            redis.call('expire', KEYS[index], ARGV[2])
          end
        end
        for index = #KEYS + 1, #ARGV, 2 do
          redis.call('hincrby', KEYS[1], ARGV[index], ARGV[index + 1])
        end
        redis.call('expire', KEYS[1], ARGV[2])
        local function count_reader(key)
          redis.call('pfadd', key, ARGV[3])
          redis.call('expire', key, ARGV[2])
        end
        if ARGV[4] == '1' then
          count_reader(KEYS[2])
          count_reader(KEYS[5])
          local today = tonumber(ARGV[6])
          local previous = tonumber(redis.call('hget', KEYS[6], 'last_visit_day'))
          if previous and today > previous and today - previous <= 7 then
            count_reader(KEYS[3])
          end
          -- Only advance the day on an existing expiring user state.
          if redis.call('ttl', KEYS[6]) > 0 and (not previous or today > previous) then
            redis.call('hset', KEYS[6], 'last_visit_day', today)
          end
        end
        if ARGV[5] == '1' then count_reader(KEYS[4]) end
      LUA

      def self.duration(name, seconds)
        bound = BUCKETS.fetch(name).find { |limit| seconds * 1000 <= limit } || :over
        { "#{name}_ms_#{bound}": 1 }
      end

      def self.record(user_id, counts, first_page = nil)
        counts =
          counts.slice(*ALL_COUNTERS).transform_values(&:to_i).select { |_, count| count > 0 }
        return if counts.empty?
        day = Time.current.utc.to_date
        keys = [
          "pf:v4:metrics:#{day.iso8601}",
          *SKETCHES.values.map { |name| sketch_key(name, day) },
          State.key(user_id),
        ]
        topic_sets = []
        if first_page.present?
          keys.concat(TOPIC_SKETCHES.values.map { |name| sketch_key(name, day) })
          topic_sets << first_page.pluck(:topic_id).to_json
          topic_sets << first_page.filter_map { |row| row[:topic_id] if row[:quiet] }.to_json
        end
        State.execute(
          RECORD,
          keys,
          [
            SecureRandom.hex(16),
            TTL.to_i,
            user_id.to_s,
            counts[:visits] ? "1" : "0",
            counts[:discovery_reads] ? "1" : "0",
            day.jd,
            *topic_sets,
            *counts.flatten,
          ],
        )
      end

      def self.eligible_key
        sketch_key(SKETCHES.fetch(:eligible_users), Time.current.utc.to_date)
      end

      def self.sketch_key(name, day)
        "pf:v5:#{name}:#{day.iso8601}"
      end
      private_class_method :sketch_key

      def self.summary(period: 7)
        raise Discourse::InvalidParameters.new(:days) if PERIODS.exclude?(period)
        today = Time.current.utc.to_date
        days = ((today - period + 1)..today).to_a
        persisted = DailyMetric.where(day: days).index_by(&:day)
        snapshots =
          Discourse.redis.pipelined do |redis|
            days.each { |day| redis.hgetall("pf:v4:metrics:#{day.iso8601}") }
          end
        totals = ALL_COUNTERS.index_with(0)
        trend =
          days
            .zip(snapshots)
            .map do |day, snapshot|
              counts = totals_for(persisted[day], snapshot)
              counts.each { |name, count| totals[name] += count }
              counts.slice(*TREND_COUNTERS).merge(day: day.iso8601)
            end
        SKETCHES
          .merge(TOPIC_SKETCHES)
          .each do |counter, name|
            totals[counter] = Discourse.redis.pfcount(
              *days.map { |day| Discourse.redis.namespace_key(sketch_key(name, day)) },
            )
          end
        totals[:days] = period
        totals[:daily] = trend
        totals[:timings] = BUCKETS.to_h { |name, bounds| [name, timing(totals, name, bounds)] }
        totals.except(*LEGACY_COUNTERS, *TIMING_COUNTERS)
      end

      def self.flush!
        today = Time.current.utc.to_date
        (0..TTL.in_days.to_i).each { |index| flush_day!(today - index) }
        DailyMetric.where("day < ?", today - RETENTION.in_days.to_i + 1).delete_all
      end

      def self.flush_day!(day)
        key = "pf:v4:metrics:#{day.iso8601}"
        return unless Discourse.redis.exists?(key)
        DailyMetric.transaction do
          row = DailyMetric.find_by(day:) || DailyMetric.create_or_find_by!(day:)
          row.lock!
          # Read after locking so a delayed flush cannot replay an older Redis generation.
          snapshot = Discourse.redis.hgetall(key)
          next if snapshot.empty?

          counts = totals_for(row, snapshot)
          generation = snapshot.fetch("__generation", "legacy")
          checkpoint =
            ALL_COUNTERS.to_h do |name|
              [name.to_s, [snapshot[name.to_s].to_i, previous_count(row, generation, name)].max]
            end
          row.assign_attributes(
            **counts.slice(*COUNTERS),
            diagnostics:
              counts.slice(*DIAGNOSTICS).reject { |_, value| value.zero? }.stringify_keys,
            diagnostics_checkpoint:
              checkpoint
                .slice(*DIAGNOSTICS.map(&:to_s))
                .reject { |_, value| value.zero? }
                .merge("__generation" => generation),
            redis_generation: generation,
            redis_checkpoint: checkpoint.slice(*COUNTERS.map(&:to_s)),
          )
          # A day can stay in Redis for 30 days. Avoid rewriting every
          # historical row every 15 minutes after its counters have settled.
          if row.has_changes_to_save? || !row.last_flushed_at
            row.update!(last_flushed_at: Time.current)
          end
        end
      end

      def self.totals_for(row, snapshot)
        generation = snapshot.fetch("__generation", "legacy")
        ALL_COUNTERS.to_h do |name|
          saved =
            if !row
              0
            elsif COUNTERS.include?(name)
              row.public_send(name)
            else
              row.diagnostics[name.to_s].to_i
            end
          previous = previous_count(row, generation, name)
          [name, saved + [snapshot[name.to_s].to_i - previous, 0].max]
        end
      end
      private_class_method :totals_for

      def self.previous_count(row, generation, name)
        return 0 unless row
        if COUNTERS.include?(name)
          row.redis_generation == generation ? row.redis_checkpoint[name.to_s].to_i : 0
        else
          checkpoint = row.diagnostics_checkpoint
          checkpoint["__generation"] == generation ? checkpoint[name.to_s].to_i : 0
        end
      end
      private_class_method :previous_count

      def self.timing(totals, name, bounds)
        histogram =
          (bounds + [:over]).to_h { |bound| [bound, totals.fetch(:"#{name}_ms_#{bound}")] }
        samples = histogram.values.sum
        return { samples: 0 } if samples.zero?
        result = { samples:, max_bound_ms: bounds.last }
        [50, 95].each do |percentile|
          needed = (samples * percentile / 100.0).ceil
          result[:"p#{percentile}_ms"] = histogram.keys.find do |bound|
            (needed -= histogram[bound]) <= 0
          end
        end
        result
      end
      private_class_method :timing
    end
  end
end
