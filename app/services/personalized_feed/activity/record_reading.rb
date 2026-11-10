# frozen_string_literal: true
module PersonalizedFeed
  module Activity
    class RecordReading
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
        return 1
      LUA

      def self.call(user_id:, topic_id:, msecs:)
        return if !SiteSetting.personalized_feed_enabled
        msecs = msecs.to_i.clamp(0, 60_000)
        return if msecs.zero?
        # One Redis operation; no SQL, no new job, no state created for nonusers.
        # Eligibility and explicit exclusions are applied when consuming the buffer.
        State.execute(
          BUFFER,
          [State.key(user_id), State.transient_key(user_id, "pending")],
          [Time.current.to_i, topic_id, msecs, State::PENDING_LIMIT],
        )
      end
    end
  end
end
