# frozen_string_literal: true
module PersonalizedFeed
  # Disposable buffers and delivery state; prepared evidence lives in UserState.
  class State
    TTL = 30.days
    PROCESSING_WINDOW = 1.day
    PROFILE_LIMIT = 48
    PENDING_LIMIT = 64
    EXPOSURE_LIMIT = 200
    SNAPSHOT_LIMIT = 3
    OPEN_LIMIT = 32
    TRANSIENT_TTLS = {
      "snapshots" => 30.minutes,
      "exposures" => 7.days,
      "opens" => 30.minutes,
    }.freeze

    def self.transient_key(user_id, field)
      # Earlier workers expect integer event flags. Keep their active lists
      # separate while a rolling deployment has both payload formats in use.
      field = "snapshots_v2" if field == "snapshots"
      "#{key(user_id)}:#{field}"
    end

    def self.clear(user_id)
      Discourse.redis.del(
        key(user_id),
        "#{key(user_id)}:snapshots",
        *(
          %w[pending batch feedback_refresh first_interest rankings] + TRANSIENT_TTLS.keys
        ).map { |field| transient_key(user_id, field) },
      )
      clear_legacy(user_id)
    end

    def self.clear_legacy(user_id)
      legacy = "pf:v4:user:#{user_id}"
      Discourse.redis.del(
        legacy,
        *%w[pending inventory snapshots exposures].map { |field| "#{legacy}:#{field}" },
      )
    end
    private_class_method :clear_legacy

    def self.execute(script, keys, args)
      script.eval(Discourse.redis, keys.map { |key| Discourse.redis.namespace_key(key) }, args)
    end

    def self.key(user_id)
      "pf:v5:user:#{user_id}"
    end

    def self.read(user_id, field, default = nil)
      value =
        if TRANSIENT_TTLS.key?(field) || field == "batch"
          Discourse.redis.get(transient_key(user_id, field))
        elsif field == "pending"
          Discourse.redis.hget(transient_key(user_id, field), "data")
        else
          Discourse.redis.hget(key(user_id), field)
        end
      value ? JSON.parse(value, symbolize_names: true) : default
    end

    def self.write(user_id, field, value)
      if TRANSIENT_TTLS.key?(field)
        Discourse.redis.setex(
          transient_key(user_id, field),
          TRANSIENT_TTLS[field].to_i,
          value.to_json,
        )
      else
        Discourse.redis.hset(key(user_id), field, value.to_json)
      end
    end

    def self.version(user_id)
      Discourse.redis.hget(key(user_id), "revision")
    end

    ENABLE_PROCESSING = DiscourseRedis::EvalHelper.new <<~LUA
      redis.call('hsetnx', KEYS[1], 'revision', ARGV[1])
      redis.call('hset', KEYS[1], 'enabled', ARGV[2], 'processing_enabled_until', ARGV[3])
      redis.call('hdel', KEYS[1], 'active_until')
      redis.call('expire', KEYS[1], ARGV[4])
    LUA
    INVALIDATE = DiscourseRedis::EvalHelper.new <<~LUA
      redis.call('hset', KEYS[1], 'revision', ARGV[1])
      -- A superseded request must not throttle its replacement. Preserve
      -- the floor after successful preparation, even if its pool is cleared.
      if tonumber(ARGV[3]) <= tonumber(ARGV[4]) then
        redis.call('hdel', KEYS[1], 'requested_model', 'requested_at')
      end
      redis.call('hdel', KEYS[1], 'queued_until', 'queue_token', 'preparation_error')
      redis.call('del', KEYS[2], KEYS[3])
      redis.call('expire', KEYS[1], ARGV[2])
    LUA
    CAPTURE = DiscourseRedis::EvalHelper.new <<~LUA
      if redis.call('hget', KEYS[1], 'revision') ~= ARGV[1] then return nil end
      local batch = redis.call('get', KEYS[3])
      if batch then return batch end
      local data = cjson.decode(redis.call('hget', KEYS[2], 'data') or '{}')
      batch = cjson.encode({token = ARGV[2], data = data})
      redis.call('setex', KEYS[3], 86400, batch)
      redis.call('del', KEYS[2])
      return batch
    LUA
    ACKNOWLEDGE = DiscourseRedis::EvalHelper.new <<~LUA
      local batch = redis.call('get', KEYS[1])
      if batch and cjson.decode(batch).token == ARGV[1] then redis.call('del', KEYS[1]) end
    LUA

    def self.capture(user_id, revision)
      value =
        execute(
          CAPTURE,
          [key(user_id), transient_key(user_id, "pending"), transient_key(user_id, "batch")],
          [revision, SecureRandom.hex(16)],
        )
      JSON.parse(value, symbolize_names: true) if value
    end

    def self.acknowledge(user_id, token)
      execute(ACKNOWLEDGE, [transient_key(user_id, "batch")], [token])
    end

    def self.enable_processing(user)
      User.transaction do
        fresh = User.lock.find(user.id)
        raise Discourse::NotFound unless PersonalizedFeed.enabled_for?(fresh)
        execute(
          ENABLE_PROCESSING,
          [key(user.id)],
          [SecureRandom.hex(16), "1", (Time.current + PROCESSING_WINDOW).to_i, TTL.to_i],
        )
      end
    end

    def self.invalidate(user_id, retain_inventory: false, new_interest: false)
      User.transaction do
        return unless User.lock.find_by(id: user_id)
        durable = UserState.for_update(user_id)
        durable.generation = SecureRandom.hex(16)
        durable.preparation_token = ""
        durable.preparation_needed = true
        # Let a new reader start immediately if an empty first preparation
        # finished before they chose a topic. Don't reset the floor repeatedly
        # when there are still no matches after their first choice.
        if new_interest && durable.prepared_at &&
             durable.prepared_at > Feed::Prepare::INTERVAL.ago && durable.profile.empty? &&
             durable.candidates.empty? &&
             Discourse.redis.set(
               transient_key(user_id, "first_interest"),
               "1",
               nx: true,
               ex: Feed::Prepare::INTERVAL.to_i,
             )
          durable.prepared_at = nil
          retain_inventory = false
        end
        unless retain_inventory
          durable.candidates = []
          durable.inventory_expires_at = nil
          durable.model = ""
        end
        durable.save!
        execute(
          INVALIDATE,
          [key(user_id), transient_key(user_id, "snapshots"), transient_key(user_id, "rankings")],
          [
            SecureRandom.hex(16),
            TTL.to_i,
            durable.prepared_at.to_i,
            Feed::Prepare::INTERVAL.ago.to_i,
          ],
        )
      end
    end

    def self.notify(user)
      MessageBus.publish("/personalized-feed/#{user.id}", {}, user_ids: [user.id])
    end

    def self.processing_enabled?(user_id)
      # Existing Redis windows remain valid until processing is enabled with the new field.
      until_timestamp =
        Discourse.redis.hmget(key(user_id), "processing_enabled_until", "active_until")
      (until_timestamp[0] || until_timestamp[1]).to_i > Time.current.to_i
    end
  end
end
