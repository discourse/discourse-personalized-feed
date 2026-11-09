# frozen_string_literal: true
module PersonalizedFeed
  module Feed
    class Metrics
      TTL = 30.days
      RETENTION = 90.days
      METHODS = %w[semantic collaborative].freeze
      METHOD_COUNTERS = %i[
        visits
        eligible_visits
        empty_visits
        first_page_topics
        personalized_topics
        exposed
        opened
        preparations
      ].freeze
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
          ] +
            METHODS.flat_map do |method|
              METHOD_COUNTERS.map { |counter| "#{method}_#{counter}".to_sym }
            end
        ).freeze

      RECORD = DiscourseRedis::EvalHelper.new <<~LUA
        if redis.call('exists', KEYS[1]) == 0 then
          redis.call('hset', KEYS[1], '__generation', ARGV[1])
        else
          redis.call('hsetnx', KEYS[1], '__generation', 'legacy')
        end
        for index = 5, #ARGV, 2 do
          redis.call('hincrby', KEYS[1], ARGV[index], ARGV[index + 1])
        end
        redis.call('expire', KEYS[1], ARGV[2])
        if ARGV[3] == '1' then
          redis.call('pfadd', KEYS[2], ARGV[4])
          redis.call('expire', KEYS[2], ARGV[2])
        end
      LUA

      def self.method_counts(method, counts)
        return {} if METHODS.exclude?(method)
        counts
          .slice(*METHOD_COUNTERS)
          .to_h { |counter, value| ["#{method}_#{counter}".to_sym, value] }
      end

      def self.record(user_id, counts)
        counts = counts.slice(*COUNTERS).transform_values(&:to_i).select { |_, count| count > 0 }
        return if counts.empty?

        day = Time.current.utc.to_date.iso8601
        RECORD.eval(
          Discourse.redis,
          ["pf:v4:metrics:#{day}", "pf:v4:visitors:#{day}"].map do |key|
            Discourse.redis.namespace_key(key)
          end,
          [
            SecureRandom.hex(16),
            TTL.to_i,
            counts[:sessions] ? "1" : "0",
            user_id.to_s,
            *counts.flatten,
          ],
        )
      end

      def self.summary
        days = (0...7).map { |index| Time.current.utc.to_date - index }
        persisted = DailyMetric.where(day: days).index_by(&:day)
        snapshots =
          Discourse.redis.pipelined do |redis|
            days.each { |day| redis.hgetall("pf:v4:metrics:#{day.iso8601}") }
          end
        totals = COUNTERS.index_with(0)
        days
          .zip(snapshots)
          .each do |day, snapshot|
            row = persisted[day]
            delta = unflushed_counts(row, snapshot)
            COUNTERS.each { |name| totals[name] += (row&.public_send(name) || 0) + delta[name] }
          end
        totals[:users] = Discourse.redis.pfcount(
          *days.map { |day| Discourse.redis.namespace_key("pf:v4:visitors:#{day.iso8601}") },
        )
        totals[:by_method] = METHODS.to_h do |method|
          [
            method,
            METHOD_COUNTERS.to_h do |counter|
              [counter, totals.fetch("#{method}_#{counter}".to_sym)]
            end,
          ]
        end
        totals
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
          # Read after locking: a delayed flush must never replay an older Redis generation.
          snapshot = Discourse.redis.hgetall(key)
          next if snapshot.empty?

          delta = unflushed_counts(row, snapshot)
          checkpoint =
            COUNTERS.to_h do |name|
              previous = same_generation?(row, snapshot) ? row.redis_checkpoint[name.to_s].to_i : 0
              [name.to_s, [snapshot[name.to_s].to_i, previous].max]
            end
          row.update!(
            **COUNTERS.to_h { |name| [name, row.public_send(name) + delta[name]] },
            redis_generation: snapshot.fetch("__generation", "legacy"),
            redis_checkpoint: checkpoint,
            last_flushed_at: Time.current,
          )
        end
      end

      def self.unflushed_counts(row, snapshot)
        COUNTERS.to_h do |name|
          previous = same_generation?(row, snapshot) ? row.redis_checkpoint[name.to_s].to_i : 0
          [name, [snapshot[name.to_s].to_i - previous, 0].max]
        end
      end
      private_class_method :unflushed_counts

      def self.same_generation?(row, snapshot)
        row && row.redis_generation == snapshot.fetch("__generation", "legacy")
      end
      private_class_method :same_generation?
    end
  end
end
