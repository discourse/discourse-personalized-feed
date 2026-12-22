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
        -- Count eligible activity even if the warm queue is full. Redis
        -- retains a cardinality estimate, never a list of the audience.
        if redis.call('pfadd', KEYS[3], ARGV[1]) == 1 then redis.call('expire', KEYS[3], ARGV[6]) end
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
        if redis.call('hget', KEYS[1], 'revision') ~= ARGV[9] then return 0 end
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
      FINISH = DiscourseRedis::EvalHelper.new <<~LUA
        if redis.call('hget', KEYS[1], 'revision') == ARGV[1] and
           redis.call('hget', KEYS[1], 'queue_token') == ARGV[2] then
          redis.call('hdel', KEYS[1], 'queued_until', 'queue_token')
        end
      LUA
      FAILED = DiscourseRedis::EvalHelper.new <<~LUA
        if redis.call('hget', KEYS[1], 'revision') ~= ARGV[1] then return 0 end
        if redis.call('hget', KEYS[1], 'queue_token') ~= ARGV[2] then return 0 end
        if redis.call('hexists', KEYS[1], 'preparation_error') == 1 then return 0 end
        redis.call('hset', KEYS[1], 'preparation_error', ARGV[3])
        redis.call('hdel', KEYS[1], 'queued_until', 'queue_token')
        return 1
      LUA

      def self.forget(user_id)
        Discourse.redis.zrem(WARM_PENDING, user_id)
        Discourse.redis.zrem(WARM_RECENT, user_id)
      end

      def self.request(user, warm: false, explicit_retry: false)
        return unless eligible?(user)
        if warm
          State.execute(
            OFFER,
            [WARM_PENDING, WARM_RECENT, Metrics.eligible_key],
            [
              user.id,
              Time.current.to_i,
              WARM_TTL.to_i,
              WARM_LIMIT,
              WARM_RECENT_LIMIT,
              Metrics::TTL.to_i,
            ],
          ) == 1
        else
          Discourse.redis.zrem(WARM_PENDING, user.id)
          enqueue(user, explicit_retry:)
        end
      end

      # A reader can change several choices before another preparation is due.
      # Recheck the latest revision once at the floor, even if the reader stays
      # on a populated list and doesn't make another request.
      def self.after_feedback(user)
        return unless eligible?(user) && State.processing_enabled?(user.id)
        prepared_at =
          UserState.where(user_id: user.id, model: Retrieval.model_key).pick(:prepared_at)
        return request(user) if !prepared_at || prepared_at <= Prepare::INTERVAL.ago

        delay =
          (prepared_at + Prepare::INTERVAL - Time.current).ceil.clamp(1, Prepare::INTERVAL.to_i)
        key = State.transient_key(user.id, "feedback_refresh")
        return unless Discourse.redis.set(key, "1", nx: true, ex: delay)
        Jobs.enqueue_in(delay, :personalized_feed_after_feedback, user_id: user.id)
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
            next unless Prepare.refresh_needed?(Prepare.inventory(user))
            State.enable_processing(user)
            queued = enqueue(user, warm: true, warm_token: token)
            break if queued
          end
        ensure
          release_warm(token) unless queued
        end
      end

      def self.current?(args)
        revision, token =
          Discourse.redis.hmget(State.key(args[:user_id]), "revision", "queue_token")
        token.present? && revision == args[:revision] && token == args[:queue_token]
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

      # Only the job owning this request can release it. A finished token
      # cannot be replayed or clear a newer demand job after a promotion.
      def self.finish(args)
        State.execute(
          FINISH,
          [State.key(args[:user_id])],
          [args[:revision], args[:queue_token].to_s],
        )
      end

      def self.failed(args)
        result =
          State.execute(
            FAILED,
            [State.key(args[:user_id])],
            [
              args[:revision],
              args[:queue_token],
              { revision: args[:revision], model: args[:model], at: Time.current.to_i }.to_json,
            ],
          )
        return unless result == 1

        Snapshot.resolve(args[:user_id], args[:revision], args[:model], "failed")
        Metrics.record(args[:user_id], failed_preparations: 1)
        true
      end

      def self.release_warm(token)
        State.execute(Prepare::RELEASE, [WARM_LEASE], [token]) if token
      end

      def self.eligible?(user)
        PersonalizedFeed.enabled_for?(user)
      end
      private_class_method :eligible?

      def self.enqueue(user, warm: false, warm_token: nil, explicit_retry: false)
        revision = State.version(user.id)
        return unless revision
        saved = UserState.select(:generation, :prepared_at, :model).find_by(user_id: user.id)
        model = Retrieval.model_key
        if saved&.model == model && saved.prepared_at && saved.prepared_at > Prepare::INTERVAL.ago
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
                   revision,
                 ],
               ) == 1
          return
        end
        Jobs.enqueue(
          :personalized_feed_prepare,
          user_id: user.id,
          revision:,
          generation: saved&.generation,
          model:,
          warm:,
          warm_token:,
          queue_token: token,
          enqueued_at: Time.current.to_f,
          retry_attempt: 0,
          queue: warm ? "low" : "default",
        )
        true
      end
      private_class_method :enqueue
    end
  end
end
