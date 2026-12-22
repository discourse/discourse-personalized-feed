# frozen_string_literal: true
module PersonalizedFeed
  module Activity
    class RecordReading
      READ_THRESHOLD_MS = 30_000
      BUFFER = DiscourseRedis::EvalHelper.new <<~LUA
        if redis.call('hget', KEYS[1], 'enabled') ~= '1' then return 0 end
        if tonumber(redis.call('hget', KEYS[1], 'processing_enabled_until') or redis.call('hget', KEYS[1], 'active_until') or '0') <= tonumber(ARGV[1]) then return 0 end
        local pending = cjson.decode(redis.call('hget', KEYS[2], 'data') or '{}')
        local topic = ARGV[2]
        local entry = pending[topic] or {msecs = 0, at = 0}
        entry.msecs = math.min(entry.msecs + tonumber(ARGV[3]), 300000)
        entry.at = tonumber(ARGV[1])
        pending[topic] = entry
        local count = 0
        local oldest, oldest_time
        for id, value in pairs(pending) do
          count = count + 1
          if id ~= topic and (not oldest_time or value.at < oldest_time) then
            oldest, oldest_time = id, value.at
          end
        end
        if count > tonumber(ARGV[4]) and oldest then pending[oldest] = nil end
        redis.call('hset', KEYS[2], 'data', cjson.encode(pending))
        redis.call('expire', KEYS[2], 86400)
        local raw = redis.call('get', KEYS[3])
        if not raw then return 1 end
        local opens = cjson.decode(raw)
        local opened = opens[topic]
        if not opened or opened.at < tonumber(ARGV[1]) - tonumber(ARGV[5]) then return 1 end
        opened.msecs = opened.msecs + tonumber(ARGV[3])
        local reached = opened.msecs >= tonumber(ARGV[6])
        if reached then opens[topic] = nil end
        redis.call('set', KEYS[3], cjson.encode(opens), 'KEEPTTL')
        if reached then return opened.groups end
        return 1
      LUA

      def self.call(user_id:, topic_id:, msecs:)
        return if !SiteSetting.personalized_feed_enabled
        msecs = msecs.to_i.clamp(0, 60_000)
        return if msecs.zero?
        # Eligibility and explicit exclusions are applied when consuming the buffer.
        result =
          State.execute(
            BUFFER,
            [
              State.key(user_id),
              State.transient_key(user_id, "pending"),
              State.transient_key(user_id, "opens"),
            ],
            [
              Time.current.to_i,
              topic_id,
              msecs,
              State::PENDING_LIMIT,
              Feed::Snapshot::TTL.to_i,
              READ_THRESHOLD_MS,
            ],
          )
        if result.is_a?(Array)
          counts = result.to_h { |group| [:"#{group}_reads", 1] }
          counts[:discovery_reads] = 1 if result.intersect?(Feed::Metrics::DISCOVERY_GROUPS)
          Feed::Metrics.record(user_id, counts)
        end
      end
    end
  end
end
