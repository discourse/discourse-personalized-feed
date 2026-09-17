# frozen_string_literal: true
module PersonalizedFeed
  # Rebuildable, explicitly bounded state; durable choices remain in Feedback.
  # Separate hash fields let reading updates touch only the small pending buffer.
  class State
    TTL = 30.days
    ACTIVE_FOR = 1.day
    PROFILE_LIMIT = 48
    PENDING_LIMIT = 64
    EXPOSURE_LIMIT = 200
    SNAPSHOT_LIMIT = 3
    TRANSIENT_TTLS = {
      "snapshots" => 30.minutes,
      "inventory" => 1.hour,
      "exposures" => 7.days,
    }.freeze

    def self.transient_key(user_id, field)
      "#{key(user_id)}:#{field}"
    end

    def self.clear(user_id)
      Discourse.redis.del(
        key(user_id),
        *(["pending"] + TRANSIENT_TTLS.keys).map { |field| transient_key(user_id, field) },
      )
    end

    def self.execute(script, keys, args)
      script.eval(Discourse.redis, keys.map { |key| Discourse.redis.namespace_key(key) }, args)
    end

    def self.key(user_id)
      "pf:v4:user:#{user_id}"
    end

    def self.read(user_id, field, default = nil)
      value =
        if TRANSIENT_TTLS.key?(field)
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
    INVALIDATE = DiscourseRedis::EvalHelper.new <<~LUA
      redis.call('hset', KEYS[1], 'revision', ARGV[1])
      redis.call('hdel', KEYS[1], 'queued_until')
      redis.call('del', KEYS[2], KEYS[3])
      if ARGV[2] ~= '' then redis.call('del', KEYS[4]) end
      if ARGV[2] ~= '' then redis.call('hset', KEYS[1], 'enabled', ARGV[2]) end
      if ARGV[2] == '0' then redis.call('hdel', KEYS[1], 'profile', 'bootstrapped', 'action_scanned_at') end
      redis.call('expire', KEYS[1], ARGV[3])
    LUA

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

    def self.invalidate(user_id, opted_out: nil)
      enabled = opted_out.nil? ? "" : (opted_out ? "0" : "1")
      execute(
        INVALIDATE,
        [key(user_id), *%w[inventory snapshots pending].map { |f| transient_key(user_id, f) }],
        [SecureRandom.hex(16), enabled, TTL.to_i],
      )
    end

    def self.active?(user_id)
      Discourse.redis.hget(key(user_id), "active_until").to_i > Time.current.to_i
    end
  end
end
