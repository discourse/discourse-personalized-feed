# frozen_string_literal: true
module PersonalizedFeed
  module Feed
    class Snapshot
      TTL = 30.minutes
      STORE = DiscourseRedis::EvalHelper.new <<~LUA
        if redis.call('hget', KEYS[1], 'revision') ~= ARGV[1] then return 0 end
        local snapshots = cjson.decode(redis.call('get', KEYS[2]) or '{}')
        local count = 0
        local oldest, oldest_seq
        for token, value in pairs(snapshots) do
          if value.created_at < tonumber(ARGV[3]) - tonumber(ARGV[4]) then
            snapshots[token] = nil
          else
            count = count + 1
            if not oldest_seq or value.sequence < oldest_seq then oldest, oldest_seq = token, value.sequence end
          end
        end
        if count >= tonumber(ARGV[5]) then snapshots[oldest] = nil end
        local value = cjson.decode(ARGV[2])
        value.sequence = redis.call('hincrby', KEYS[1], 'snapshot_sequence', 1)
        snapshots[value.token] = value
        redis.call('setex', KEYS[2], ARGV[4], cjson.encode(snapshots))
        return 1
      LUA
      ISSUE = DiscourseRedis::EvalHelper.new <<~LUA
        local snapshots = cjson.decode(redis.call('get', KEYS[2]) or '{}')
        local snapshot = snapshots[ARGV[1]]
        if not snapshot or snapshot.created_at < tonumber(ARGV[3]) - tonumber(ARGV[4]) then return -1 end
        if snapshot.revision ~= redis.call('hget', KEYS[1], 'revision') then return -1 end
        local added = 0
        for _, id in ipairs(cjson.decode(ARGV[2])) do
          id = tostring(id)
          if snapshot.issued[id] == nil then snapshot.issued[id] = 0; added = added + 1 end
        end
        if added > 0 then redis.call('setex', KEYS[2], ARGV[4], cjson.encode(snapshots)) end
        return added
      LUA
      EVENTS = DiscourseRedis::EvalHelper.new <<~LUA
        local revision = redis.call('hget', KEYS[1], 'revision')
        local snapshots = cjson.decode(redis.call('get', KEYS[2]) or '{}')
        local exposures = cjson.decode(redis.call('get', KEYS[3]) or '{}')
        local now = tonumber(ARGV[2])
        local counts = {exposed = 0, opened = 0}
        for _, event in ipairs(cjson.decode(ARGV[1])) do
          local snapshot = snapshots[event.snapshot]
          local id = tostring(event.topic_id)
          if snapshot and snapshot.revision == revision and snapshot.created_at >= now - tonumber(ARGV[3]) then
            local flags = snapshot.issued[id]
            local mask = event.kind == 'exposed' and 1 or 2
            if flags and bit.band(flags, mask) == 0 then
              snapshot.issued[id] = bit.bor(flags, mask)
              counts[event.kind] = counts[event.kind] + 1
              if snapshot.method == 'semantic' or snapshot.method == 'collaborative' then
                local counter = snapshot.method .. '_' .. event.kind
                counts[counter] = (counts[counter] or 0) + 1
              end
              local entry = exposures[id] or {count = 0, at = now}
              entry.at = now
              if mask == 2 then entry.count = 0
              elseif bit.band(flags, 2) == 0 then entry.count = math.min(entry.count + 1, 5) end
              exposures[id] = entry
            end
          end
        end
        if counts.exposed + counts.opened == 0 then return cjson.encode(counts) end
        local ordered = {}
        for id, entry in pairs(exposures) do
          if entry.at < now - tonumber(ARGV[4]) then exposures[id] = nil
          else table.insert(ordered, {id = id, at = entry.at}) end
        end
        table.sort(ordered, function(a, b) return a.at > b.at end)
        for i = tonumber(ARGV[5]) + 1, #ordered do exposures[ordered[i].id] = nil end
        redis.call('setex', KEYS[2], ARGV[3], cjson.encode(snapshots))
        redis.call('setex', KEYS[3], ARGV[4], cjson.encode(exposures))
        return cjson.encode(counts)
      LUA

      def self.version(user_id)
        State.version(user_id)
      end

      def self.invalidate(user_id)
        State.invalidate(user_id, retain_inventory: true)
      end

      def self.fetch(user, token = nil)
        if token.present?
          unless token.is_a?(String) && token.match?(/\A[0-9a-f]{32}\z/)
            raise Discourse::InvalidParameters.new(:snapshot)
          end
          snapshot = State.read(user.id, "snapshots", {})[token.to_sym]
          if !snapshot || snapshot[:created_at] < TTL.ago.to_i ||
               snapshot[:version] != Build::VERSION ||
               snapshot[:revision] != State.version(user.id) || snapshot[:model] != Source.key(user)
            raise Discourse::NotFound
          end
          return snapshot
        end
        State.activate(user)
        revision = State.version(user.id)
        token = SecureRandom.hex(16)
        personalized_candidate_ids = []
        rows = Build.call(user) { |ids| personalized_candidate_ids = ids }
        snapshot = {
          token:,
          revision:,
          rows: rows.map { |row| row.slice(:topic_id, :source) },
          personalized_candidate_ids:,
          version: Build::VERSION,
          model: Source.key(user),
          method: PersonalizedFeed.opted_out?(user) ? nil : Source.kind(user),
          created_at: Time.current.to_i,
          issued: {
          },
        }
        stored =
          State.execute(
            STORE,
            [State.key(user.id), State.transient_key(user.id, "snapshots")],
            [revision, snapshot.to_json, Time.current.to_i, TTL.to_i, State::SNAPSHOT_LIMIT],
          )
        raise Discourse::NotFound unless stored == 1
        Metrics.record(user.id, sessions: 1)
        snapshot
      end

      def self.issue(user_id, token, topic_ids)
        added =
          State.execute(
            ISSUE,
            [State.key(user_id), State.transient_key(user_id, "snapshots")],
            [token, topic_ids.to_json, Time.current.to_i, TTL.to_i],
          )
        raise Discourse::NotFound if added == -1
        Metrics.record(user_id, served: added) if added.positive?
      end

      def self.events(user_id, events)
        result =
          State.execute(
            EVENTS,
            [
              State.key(user_id),
              State.transient_key(user_id, "snapshots"),
              State.transient_key(user_id, "exposures"),
            ],
            [events.to_json, Time.current.to_i, TTL.to_i, 7.days.to_i, State::EXPOSURE_LIMIT],
          )
        counts = JSON.parse(result, symbolize_names: true)
        Metrics.record(user_id, counts) if counts.values.any?(&:positive?)
      end
    end
  end
end
