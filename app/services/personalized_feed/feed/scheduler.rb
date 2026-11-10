# frozen_string_literal: true

module PersonalizedFeed
  module Feed
    class Scheduler
      WARM_PENDING = "pf:v5:warm-pending"
      WARM_RECENT = "pf:v5:warm-recent"
      WARM_LEASE = "pf:v5:warm-lease"
      WARM_LIMIT = 500
      WARM_RECENT_LIMIT = 2_000
      WARM_TTL = 1.hour
      DISPATCH_LIMIT = 10
      QUEUE_TTL = 15.minutes
      RETRY_DELAYS = [15.seconds, 30.seconds, 1.minute].freeze
      # An explicit retry may supersede a queued preparation that has had this
      # long to run; a job lost to a worker restart would otherwise block
      # retries until the queue TTL expires.
      RETRY_GRACE = 30.seconds

      OFFER = DiscourseRedis::EvalHelper.new <<~LUA
        local now = tonumber(ARGV[2])
        local cutoff = now - tonumber(ARGV[3])
        redis.call('zremrangebyscore', KEYS[1], '-inf', cutoff)
        redis.call('zremrangebyscore', KEYS[2], '-inf', cutoff)
        if redis.call('zscore', KEYS[2], ARGV[1]) then return 0 end
        if redis.call('zcard', KEYS[1]) >= tonumber(ARGV[4]) then return 0 end
        redis.call('zadd', KEYS[1], now, ARGV[1])
        redis.call('zadd', KEYS[2], now, ARGV[1])
        local excess = redis.call('zcard', KEYS[2]) - tonumber(ARGV[5])
        if excess > 0 then redis.call('zremrangebyrank', KEYS[2], 0, excess - 1) end
        redis.call('expire', KEYS[1], ARGV[3])
        redis.call('expire', KEYS[2], ARGV[3])
        return 1
      LUA
      POP = DiscourseRedis::EvalHelper.new <<~LUA
        redis.call('zremrangebyscore', KEYS[1], '-inf', ARGV[1])
        local users = redis.call('zrange', KEYS[1], 0, 0)
        if #users == 0 then return nil end
        redis.call('zrem', KEYS[1], users[1])
        return users[1]
      LUA
      REQUEST = DiscourseRedis::EvalHelper.new <<~LUA
        if redis.call('hget', KEYS[1], 'enabled') ~= '1' then return 0 end
        local now = tonumber(ARGV[1])
        if tonumber(redis.call('hget', KEYS[1], 'processing_enabled_until') or redis.call('hget', KEYS[1], 'active_until') or '0') <= now then return 0 end
        local same_model = redis.call('hget', KEYS[1], 'requested_model') == ARGV[4]
        local queued = tonumber(redis.call('hget', KEYS[1], 'queued_until') or '0') > now
        local promotion = queued and ARGV[6] == 'demand' and redis.call('hget', KEYS[1], 'queue_kind') == 'warm'
        local requested_at = tonumber(redis.call('hget', KEYS[1], 'requested_at') or '0')
        local explicit_retry = ARGV[7] == '1' and (not queued or requested_at + tonumber(ARGV[8]) <= now)
        if same_model and not promotion and not explicit_retry then
          if queued then return 0 end
          if requested_at + tonumber(ARGV[2]) > now then return 0 end
        end
        redis.call('hset', KEYS[1], 'queued_until', now + tonumber(ARGV[3]),
          'requested_at', now, 'requested_model', ARGV[4], 'queue_token', ARGV[5], 'queue_kind', ARGV[6])
        redis.call('hdel', KEYS[1], 'preparation_error')
        return 1
      LUA
      RETRY = DiscourseRedis::EvalHelper.new <<~LUA
        if redis.call('hget', KEYS[1], 'revision') ~= ARGV[1] then return 0 end
        if redis.call('hget', KEYS[1], 'queue_token') ~= ARGV[2] then return 0 end
        if redis.call('hget', KEYS[1], 'enabled') ~= '1' then return 0 end
        redis.call('hset', KEYS[1], 'queued_until', ARGV[3])
        return 1
      LUA
      FAILED = DiscourseRedis::EvalHelper.new <<~LUA
        if redis.call('hget', KEYS[1], 'revision') ~= ARGV[1] then return 0 end
        if redis.call('hget', KEYS[1], 'queue_token') ~= ARGV[2] then return 0 end
        redis.call('hset', KEYS[1], 'preparation_error', ARGV[3])
        redis.call('hdel', KEYS[1], 'queued_until')
        return 1
      LUA

      def self.request(user, warm: false, explicit_retry: false)
        return unless eligible?(user)
        if warm
          State.execute(
            OFFER,
            [WARM_PENDING, WARM_RECENT],
            [user.id, Time.current.to_i, WARM_TTL.to_i, WARM_LIMIT, WARM_RECENT_LIMIT],
          ) == 1
        else
          Discourse.redis.zrem(WARM_PENDING, user.id)
          enqueue(user, explicit_retry:)
        end
      end

      def self.dispatch
        return unless SiteSetting.personalized_feed_enabled
        token = SecureRandom.hex(16)
        return unless Discourse.redis.set(WARM_LEASE, token, nx: true, ex: QUEUE_TTL.to_i)
        queued = false
        begin
          DISPATCH_LIMIT.times do
            user_id = State.execute(POP, [WARM_PENDING], [WARM_TTL.ago.to_i])
            break unless user_id
            user = User.find_by(id: user_id)
            next unless eligible?(user)
            next if Source.key(user) == "unavailable"
            next unless Prepare.refresh_needed?(user.id, Prepare.inventory(user))
            State.enable_processing(user)
            queued = enqueue(user, warm: true, warm_token: token)
            break if queued
          end
        ensure
          release_warm(token) unless queued
        end
      end

      def self.current?(args)
        State.version(args[:user_id]) == args[:revision] &&
          Discourse.redis.hget(State.key(args[:user_id]), "queue_token") == args[:queue_token]
      end

      def self.retry(args)
        attempt = args[:retry_attempt].to_i
        delay = RETRY_DELAYS[attempt]
        return unless delay
        unless State.execute(
                 RETRY,
                 [State.key(args[:user_id])],
                 [args[:revision], args[:queue_token], QUEUE_TTL.from_now.to_i],
               ) == 1
          return
        end
        Jobs.enqueue_in(
          delay,
          :personalized_feed_prepare,
          **args.symbolize_keys.merge(
            retry_attempt: attempt + 1,
            queue: args[:warm] ? "low" : "default",
          ),
        )
        true
      end

      # Releases the queue after a job that could not reach preparation, so an
      # early return cannot strand `queued_until` until the queue TTL expires.
      def self.finish(args)
        State.execute(
          Prepare::FINISH_QUEUE,
          [State.key(args[:user_id])],
          [args[:revision], args[:queue_token].to_s],
        )
      end

      def self.failed(args)
        State.execute(
          FAILED,
          [State.key(args[:user_id])],
          [
            args[:revision],
            args[:queue_token],
            { revision: args[:revision], method: args[:model], at: Time.current.to_i }.to_json,
          ],
        )
      end

      def self.release_warm(token)
        State.execute(Prepare::RELEASE, [WARM_LEASE], [token]) if token
      end

      def self.eligible?(user)
        PersonalizedFeed.enabled_for?(user)
      end
      private_class_method :eligible?

      def self.enqueue(user, warm: false, warm_token: nil, explicit_retry: false)
        saved = UserState.find_by(user_id: user.id)
        model = Source.key(user)
        return if model == "unavailable"
        if saved&.model == model && saved&.prepared_at &&
             saved.prepared_at + Prepare::INTERVAL > Time.current
          return
        end
        token = SecureRandom.hex(16)
        unless State.execute(
                 REQUEST,
                 [State.key(user.id)],
                 [
                   Time.current.to_i,
                   Prepare::INTERVAL.to_i,
                   QUEUE_TTL.to_i,
                   model,
                   token,
                   warm ? "warm" : "demand",
                   explicit_retry ? "1" : "0",
                   RETRY_GRACE.to_i,
                 ],
               ) == 1
          return
        end
        Jobs.enqueue(
          :personalized_feed_prepare,
          user_id: user.id,
          revision: State.version(user.id),
          generation: saved&.generation,
          model:,
          warm:,
          warm_token:,
          queue_token: token,
          retry_attempt: 0,
          queue: warm ? "low" : "default",
        )
        true
      end
      private_class_method :enqueue
    end
  end
end
