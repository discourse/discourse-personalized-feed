# frozen_string_literal: true

module PersonalizedFeed::Probe
  # Core emits sql.mini_sql before executing the statement. Time the actual
  # database call when tracing this disposable benchmark process.
  module TimedStatements
    def run(sql, params)
      ActiveSupport::Notifications.instrument("sql.pf_probe", sql: sql, name: "MiniSql") { super }
    end
  end
  DB.singleton_class.prepend(TimedStatements) if ENV["PF_TRACE"]

  def probe(label, setup: nil, samples: ENV.fetch("PF_SAMPLES", "50").to_i.clamp(5, 500))
    observations =
      Array.new(samples) do |index|
        setup&.call(index)
        queries = []
        instances = Hash.new(0)
        sql_times = Hash.new { |h, k| h[k] = [] }
        sql_callback =
          lambda do |*args|
            payload = args.last
            unless payload[:cached] || %w[SCHEMA TRANSACTION].include?(payload[:name])
              queries << payload[:sql] unless args.first == "sql.pf_probe"
              if ENV["PF_TRACE"] && index.zero? && args.first != "sql.mini_sql"
                sql = payload[:sql].squish
                key =
                  case sql
                  when /WITH seed_actions/
                    "graph"
                  when /WITH candidates AS .*ai_topics_embeddings/
                    "vectors"
                  when /WITH vectors AS MATERIALIZED/
                    "activity_vectors"
                  when /WITH edges AS MATERIALIZED/
                    "activity_participants"
                  when /WITH replies AS MATERIALIZED/
                    "activity_pace"
                  when /topic_hot_scores/
                    "hot"
                  when /COUNT\(\*\) FILTER/
                    "distribution"
                  else
                    sql.split.first(2).join(" ").first(35)
                  end
                sql_times[key] << (args[2] - args[1]) * 1000
              end
            end
          end
        instantiation_callback =
          lambda do |*args|
            payload = args.last
            instances[payload[:class_name]] += payload[:record_count]
          end
        started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        ActiveSupport::Notifications.subscribed(
          sql_callback,
          /\Asql\.(active_record|mini_sql|pf_probe)\z/,
          monotonic: true,
        ) do
          ActiveSupport::Notifications.subscribed(
            instantiation_callback,
            "instantiation.active_record",
          ) { yield index }
        end
        ms = (Process.clock_gettime(Process::CLOCK_MONOTONIC) - started) * 1000
        if ENV["PF_TRACE"] && index.zero?
          sql_times
            .sort_by { |_, times| -times.sum }
            .first(10)
            .each do |name, times|
              puts "PF_SQL #{label} #{name} #{times.size} calls, #{times.sum.round(2)} ms total, #{times.max.round(2)} ms max"
            end
        end
        {
          ms: ms.round(3),
          sql: queries.length,
          writes: queries.count { |q| q.match?(/\A\s*(INSERT|UPDATE|DELETE)/i) },
          topic_objects: instances["Topic"],
        }
      end
    elapsed = observations.pluck(:ms).sort
    stats = {
      samples: samples,
      p50_ms: elapsed[(samples * 0.50).ceil - 1],
      p95_ms: elapsed[(samples * 0.95).ceil - 1],
      max_sql: observations.pluck(:sql).max,
      max_writes: observations.pluck(:writes).max,
      max_topic_objects: observations.pluck(:topic_objects).max,
    }
    puts "PF_PROBE #{label} #{stats.to_json}"
    stats
  end

  def report_storage(user)
    keys = [PersonalizedFeed::State.key(user.id)]
    %w[rankings snapshots exposures opens pending].each do |field|
      keys << PersonalizedFeed::State.transient_key(user.id, field)
    end
    allocator_bytes =
      keys.sum do |key|
        Discourse
          .redis
          .without_namespace
          .call("MEMORY", "USAGE", Discourse.redis.namespace_key(key))
          .to_i
      end
    postgres_bytes = DB.query_single(<<~SQL, id: user.id).first
      SELECT pg_column_size(profile) + pg_column_size(candidates)
      FROM personalized_feed_user_states WHERE user_id = :id
    SQL
    puts "PF_BYTES #{({ redis: allocator_bytes, postgres_jsonb: postgres_bytes }).to_json}"
  end
end
