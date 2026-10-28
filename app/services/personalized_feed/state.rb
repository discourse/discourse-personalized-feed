# frozen_string_literal: true
module PersonalizedFeed
  # Disposable buffers and delivery state; prepared evidence lives in UserState.
  class State
    TTL = 30.days
    ACTIVE_FOR = 1.day
    PROFILE_LIMIT = 48
    PENDING_LIMIT = 64
    EXPOSURE_LIMIT = 200
    SNAPSHOT_LIMIT = 3
    TRANSIENT_TTLS = { "snapshots" => 30.minutes, "exposures" => 7.days }.freeze

    def self.transient_key(user_id, field)
      "#{key(user_id)}:#{field}"
    end

    def self.clear(user_id)
      Discourse.redis.del(
        key(user_id),
        *(%w[pending batch] + TRANSIENT_TTLS.keys).map { |field| transient_key(user_id, field) },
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

    # Serialize first activation with opt-out. Reading callbacks never take this
    # database lock, and cannot create or reactivate state themselves.

    ACTIVATE = DiscourseRedis::EvalHelper.new <<~LUA
      redis.call('hsetnx', KEYS[1], 'revision', ARGV[1])
      redis.call('hset', KEYS[1], 'enabled', ARGV[2], 'active_until', ARGV[3])
      redis.call('expire', KEYS[1], ARGV[4])
    LUA
    # Opt-out ('0') also clears exposure history, honoring the promise that
    # collected activity is wiped; other invalidations keep repetition dampening.
    INVALIDATE = DiscourseRedis::EvalHelper.new <<~LUA
      redis.call('hset', KEYS[1], 'revision', ARGV[1])
      redis.call('hdel', KEYS[1], 'queued_until')
      redis.call('del', KEYS[2])
      if ARGV[2] ~= '' then
        redis.call('del', KEYS[3], KEYS[4])
        redis.call('hset', KEYS[1], 'enabled', ARGV[2])
      end
      if ARGV[2] == '0' then redis.call('del', KEYS[5]) end
      redis.call('expire', KEYS[1], ARGV[3])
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

    def self.activate(user)
      User.transaction do
        fresh = User.lock.find(user.id)
        raise Discourse::NotFound unless PersonalizedFeed.enabled_for?(fresh)
        execute(
          ACTIVATE,
          [key(user.id)],
          [
            SecureRandom.hex(16),
            PersonalizedFeed.opted_out?(fresh) ? "0" : "1",
            (Time.current + ACTIVE_FOR).to_i,
            TTL.to_i,
          ],
        )
      end
    end

    def self.invalidate(user_id, opted_out: nil, retain_inventory: false)
      User.transaction do
        return unless User.lock.find_by(id: user_id)
        durable = UserState.for_update(user_id)
        durable.generation = SecureRandom.hex(16)
        durable.preparation_token = ""
        durable.preparation_needed = true
        unless retain_inventory && opted_out.nil?
          durable.candidates = []
          durable.inventory_expires_at = nil
          durable.model = ""
        end
        if opted_out == true
          durable.profile = []
          durable.bootstrapped = false
          durable.action_scanned_at = nil
          durable.consumed_batch_token = ""
        end
        durable.save!
        enabled = opted_out.nil? ? "" : (opted_out ? "0" : "1")
        execute(
          INVALIDATE,
          [
            key(user_id),
            *%w[snapshots pending batch exposures].map { |field| transient_key(user_id, field) },
          ],
          [SecureRandom.hex(16), enabled, TTL.to_i],
        )
        clear_legacy(user_id) if opted_out == true
      end
    end

    def self.active?(user_id)
      Discourse.redis.hget(key(user_id), "active_until").to_i > Time.current.to_i
    end
  end
end
