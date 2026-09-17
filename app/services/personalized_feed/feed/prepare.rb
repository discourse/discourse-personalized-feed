# frozen_string_literal: true
module PersonalizedFeed
  module Feed
    class Prepare
      INTERVAL = 5.minutes
      LEASE = 120
      REQUEST = DiscourseRedis::EvalHelper.new <<~LUA
        if redis.call('hget', KEYS[1], 'enabled') ~= '1' then return 0 end
        local now = tonumber(ARGV[1])
        if tonumber(redis.call('hget', KEYS[1], 'active_until') or '0') <= now then return 0 end
        if tonumber(redis.call('hget', KEYS[1], 'prepared_at') or '0') + tonumber(ARGV[2]) > now then return 0 end
        if tonumber(redis.call('hget', KEYS[1], 'requested_at') or '0') + tonumber(ARGV[2]) > now then return 0 end
        if tonumber(redis.call('hget', KEYS[1], 'queued_until') or '0') > now then return 0 end
        redis.call('hset', KEYS[1], 'queued_until', now + 900, 'requested_at', now)
        return 1
      LUA
      RELEASE = DiscourseRedis::EvalHelper.new <<~LUA
        if redis.call('get', KEYS[1]) == ARGV[1] then return redis.call('del', KEYS[1]) end
        return 0
      LUA
      FINISH_QUEUE = DiscourseRedis::EvalHelper.new <<~LUA
        if redis.call('hget', KEYS[1], 'revision') == ARGV[1] then redis.call('hdel', KEYS[1], 'queued_until') end
      LUA
      PUBLISH = DiscourseRedis::EvalHelper.new <<~LUA
        if redis.call('hget', KEYS[1], 'revision') ~= ARGV[1] or redis.call('hget', KEYS[1], 'enabled') ~= '1' then return 0 end
        if redis.call('get', KEYS[2]) ~= ARGV[2] or redis.call('get', KEYS[3]) ~= ARGV[2] then return 0 end
        local pending = cjson.decode(redis.call('hget', KEYS[4], 'data') or '{}')
        local consumed = cjson.decode(ARGV[6])
        for id, entry in pairs(consumed) do
          if pending[id] then
            pending[id].msecs = math.max(0, pending[id].msecs - entry.msecs)
            if pending[id].msecs == 0 then pending[id] = nil end
          end
        end
        redis.call('hset', KEYS[1], 'profile', ARGV[3], 'prepared_at', ARGV[5], 'bootstrapped', 'true', 'action_scanned_at', ARGV[7])
        redis.call('setex', KEYS[5], 3600, ARGV[4])
        if redis.call('exists', KEYS[4]) == 1 then redis.call('hset', KEYS[4], 'data', cjson.encode(pending)) end
        return 1
      LUA

      def self.inventory(user_id)
        value = State.read(user_id, "inventory")
        value if value && value[:model] == Semantic::Neighbors.model_key
      end

      def self.enqueue(user_id)
        return unless SiteSetting.personalized_feed_enabled
        unless State.execute(REQUEST, [State.key(user_id)], [Time.current.to_i, INTERVAL.to_i]) == 1
          return
        end
        Jobs.enqueue(:personalized_feed_prepare, user_id:, revision: State.version(user_id))
      end

      def self.call(user, revision: State.version(user.id))
        if !PersonalizedFeed.enabled_for?(user) || PersonalizedFeed.opted_out?(user) ||
             !State.active?(user.id)
          return
        end
        return if !revision || State.version(user.id) != revision
        if Discourse.redis.hget(State.key(user.id), "prepared_at").to_i + INTERVAL >
             Time.current.to_i
          return
        end
        owner = SecureRandom.hex(16)
        lock_key = "pf:v4:prepare:#{user.id}"
        return unless Discourse.redis.set(lock_key, owner, nx: true, ex: LEASE)
        slot = nil
        begin
          # At most two preparations per instance at once. Contention falls back;
          # a later feed request retries, rather than piling up delayed jobs.
          slot =
            (0...2)
              .map { |i| "pf:v4:prepare-slot:#{i}" }
              .find { |key| Discourse.redis.set(key, owner, nx: true, ex: LEASE) }
          return unless slot
          profile = Activity::Seeds.profile(user)
          seeds = Activity::Seeds.call(user, profile: profile[:rows])
          topics = TopicScope.eligible.where(id: seeds.map { |s| s[:topic_id] }).index_by(&:id)
          candidates = {}
          seeds.each do |seed|
            unless Discourse.redis.get(lock_key) == owner && Discourse.redis.get(slot) == owner
              return nil
            end
            topic = topics[seed[:topic_id]]
            next unless topic
            Semantic::Neighbors
              .call(topic)
              .each_with_index do |id, rank|
                score = seed[:weight] / Math.sqrt(rank + 1)
                candidates[id] = { topic_id: id, score:, seed_id: topic.id } if !candidates[id] ||
                  candidates[id][:score] < score
              end
          end
          negatives =
            Feedback
              .where(user_id: user.id, affinity: -1, excluded_seed: false)
              .order(updated_at: :desc)
              .limit(6)
              .select(:topic_id)
          TopicScope
            .eligible
            .where(id: negatives)
            .each do |topic|
              unless Discourse.redis.get(lock_key) == owner && Discourse.redis.get(slot) == owner
                return nil
              end
              ([topic.id] + Semantic::Neighbors.call(topic)).each_with_index do |id, rank|
                row = candidates[id] ||= { topic_id: id, score: 0.0, seed_id: nil }
                row[:penalty] = [row[:penalty].to_f, 0.7 / Math.sqrt(rank + 1)].max
              end
            end
          fresh = User.find_by(id: user.id)
          return unless PersonalizedFeed.enabled_for?(fresh) && !PersonalizedFeed.opted_out?(fresh)
          inventory = {
            candidates: candidates.values.sort_by { |c| -c[:score] }.first(300),
            model: Semantic::Neighbors.model_key,
          }
          published =
            State.execute(
              PUBLISH,
              [
                State.key(user.id),
                lock_key,
                slot,
                State.transient_key(user.id, "pending"),
                State.transient_key(user.id, "inventory"),
              ],
              [
                revision,
                owner,
                profile[:rows].to_json,
                inventory.to_json,
                Time.current.to_i,
                profile[:pending].to_json,
                profile[:action_scanned_at].to_json,
              ],
            )
          if published == 1
            Discourse.cache.write(
              "pf:health",
              { last_success: Time.current, last_error: nil },
              expires_in: 1.day,
            )
          end
        ensure
          State.execute(RELEASE, [lock_key], [owner])
          State.execute(RELEASE, [slot], [owner]) if slot
          State.execute(FINISH_QUEUE, [State.key(user.id)], [revision])
        end
      end
    end
  end
end
