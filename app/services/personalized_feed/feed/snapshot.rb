# frozen_string_literal: true

require "zlib"

module PersonalizedFeed
  module Feed
    class Snapshot
      TTL = 30.minutes
      # Keep mutable attribution metadata small. Rankings are immutable and
      # need to be read only for page turns, never for a view or click.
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
        for _, token in ipairs(redis.call('hkeys', KEYS[3])) do
          if not snapshots[token] then redis.call('hdel', KEYS[3], token) end
        end
        local value = cjson.decode(ARGV[2])
        local result = 1
        -- A very fast worker can finish between reading inventory and STORE.
        -- Its RESOLVE did not yet have this waiting visit to mark complete.
        if value.pending and (redis.call('hget', KEYS[1], 'resolution_sequence') or '0') ~= ARGV[7] and
           redis.call('hget', KEYS[1], 'resolution_model') == value.model then
          value.pending = false
          result = redis.call('hget', KEYS[1], 'resolution_status')
        end
        value.sequence = redis.call('hincrby', KEYS[1], 'snapshot_sequence', 1)
        snapshots[value.token] = value
        redis.call('setex', KEYS[2], ARGV[4], cjson.encode(snapshots))
        redis.call('hset', KEYS[3], value.token, ARGV[6])
        redis.call('expire', KEYS[3], ARGV[4])
        return result
      LUA
      ISSUE = DiscourseRedis::EvalHelper.new <<~LUA
        local snapshots = cjson.decode(redis.call('get', KEYS[2]) or '{}')
        local snapshot = snapshots[ARGV[1]]
        if not snapshot or snapshot.created_at < tonumber(ARGV[3]) - tonumber(ARGV[4]) then return nil end
        if snapshot.revision ~= redis.call('hget', KEYS[1], 'revision') then return nil end
        local counts = {served = 0}
        for _, row in ipairs(cjson.decode(ARGV[2])) do
          local id = tostring(row.topic_id)
          if snapshot.issued[id] == nil then
            snapshot.issued[id] = {flags = 0, groups = row.groups}
            counts.served = counts.served + 1
            for _, group in ipairs(row.groups) do
              local key = group .. '_served'
              counts[key] = (counts[key] or 0) + 1
            end
          end
        end
        if counts.served > 0 then redis.call('set', KEYS[2], cjson.encode(snapshots), 'KEEPTTL') end
        return cjson.encode(counts)
      LUA
      EVENTS = DiscourseRedis::EvalHelper.new <<~LUA
        local revision = redis.call('hget', KEYS[1], 'revision')
        local snapshots = cjson.decode(redis.call('get', KEYS[2]) or '{}')
        local exposures = cjson.decode(redis.call('get', KEYS[3]) or '{}')
        local opens = cjson.decode(redis.call('get', KEYS[4]) or '{}')
        local now = tonumber(ARGV[2])
        local counts = {exposed = 0, opened = 0}
        for _, event in ipairs(cjson.decode(ARGV[1])) do
          local snapshot = snapshots[event.snapshot]
          local id = tostring(event.topic_id)
          if snapshot and snapshot.version == tonumber(ARGV[6]) and snapshot.revision == revision and snapshot.created_at >= now - tonumber(ARGV[3]) then
            local issued = snapshot.issued[id]
            local mask = event.kind == 'exposed' and 1 or 2
            if issued and bit.band(issued.flags, mask) == 0 then
              issued.flags = bit.bor(issued.flags, mask)
              counts[event.kind] = counts[event.kind] + 1
              for _, group in ipairs(issued.groups) do
                local key = group .. '_' .. event.kind
                counts[key] = (counts[key] or 0) + 1
              end
              local entry = exposures[id] or {count = 0, at = now}
              entry.at = now
              if mask == 2 then
                entry.count = 0
                opens[id] = {at = now, msecs = 0, groups = issued.groups}
              elseif bit.band(issued.flags, 2) == 0 then
                entry.count = math.min(entry.count + 1, 5)
              end
              exposures[id] = entry
            end
          end
        end
        if counts.exposed + counts.opened == 0 then return cjson.encode(counts) end
        local function trim(history, ttl, limit)
          local ordered = {}
          for id, entry in pairs(history) do
            if entry.at < now - ttl then history[id] = nil
            else table.insert(ordered, {id = id, at = entry.at}) end
          end
          table.sort(ordered, function(a, b) return a.at > b.at end)
          for i = limit + 1, #ordered do history[ordered[i].id] = nil end
        end
        trim(exposures, tonumber(ARGV[4]), tonumber(ARGV[5]))
        redis.call('set', KEYS[2], cjson.encode(snapshots), 'KEEPTTL')
        redis.call('setex', KEYS[3], ARGV[4], cjson.encode(exposures))
        if counts.opened > 0 then
          trim(opens, tonumber(ARGV[3]), tonumber(ARGV[7]))
          redis.call('setex', KEYS[4], ARGV[3], cjson.encode(opens))
        end
        return cjson.encode(counts)
      LUA
      RESOLVE = DiscourseRedis::EvalHelper.new <<~LUA
        if redis.call('hget', KEYS[1], 'revision') ~= ARGV[1] then return {} end
        local snapshots = cjson.decode(redis.call('get', KEYS[2]) or '{}')
        redis.call('hincrby', KEYS[1], 'resolution_sequence', 1)
        redis.call('hset', KEYS[1], 'resolution_model', ARGV[2], 'resolution_status', ARGV[5])
        local starts = {}
        for _, snapshot in pairs(snapshots) do
          if snapshot.revision == ARGV[1] and snapshot.model == ARGV[2] and snapshot.pending and
             snapshot.created_at >= tonumber(ARGV[3]) - tonumber(ARGV[4]) then
            snapshot.pending = false
            table.insert(starts, tostring(snapshot.created_at))
          end
        end
        if #starts > 0 then redis.call('set', KEYS[2], cjson.encode(snapshots), 'KEEPTTL') end
        return starts
      LUA

      def self.version(user_id)
        State.version(user_id)
      end

      def self.invalidate(user_id, new_interest: false)
        State.invalidate(user_id, retain_inventory: true, new_interest:)
      end

      def self.fetch(user, token = nil, scope: nil)
        if token.present?
          unless token.is_a?(String) && token.match?(/\A[0-9a-f]{32}\z/)
            raise Discourse::InvalidParameters.new(:snapshot)
          end
          snapshot = State.read(user.id, "snapshots", {})[token.to_sym]
          if !snapshot || snapshot[:created_at] < TTL.ago.to_i ||
               snapshot[:version] != Build::VERSION ||
               snapshot[:revision] != State.version(user.id) ||
               snapshot[:model] != Retrieval.model_key
            raise Discourse::NotFound
          end
          ranking = Discourse.redis.hget(State.transient_key(user.id, "rankings"), token)
          raise Discourse::NotFound if !ranking
          return snapshot.merge(rows: JSON.parse(Zlib.inflate(ranking), symbolize_names: true))
        end
        State.enable_processing(user)
        started_at = Time.current.to_f
        revision, resolution =
          Discourse.redis.hmget(State.key(user.id), "revision", "resolution_sequence")
        token = SecureRandom.hex(16)
        model = nil
        inventory = nil
        personalized_candidate_ids = []
        rows =
          Build.call(user, scope:) do |ids, pool, key, evidence|
            yield evidence if block_given?
            personalized_candidate_ids = ids
            inventory = pool
            model = key
          end
        model ||= Retrieval.model_key
        ready = rows.any? { |row| row[:source] == "personalized" }
        status = Status.for_list(user, inventory:, model:, ready:)
        snapshot = {
          token:,
          revision:,
          rows:
            rows.map do |row|
              item = row.slice(:topic_id, :source)
              item[:quiet] = row[:quiet] unless row[:quiet].nil?
              if row[:source] == "personalized"
                item[:signals] = row[:signals]
                item[:outside_recent] = true if row[:outside_recent]
                item[:read_state] = row[:read_state].to_s
              end
              item
            end,
          version: Build::VERSION,
          model:,
          pending: status[:preparation_status] == "pending",
          created_at: started_at,
          issued: {
          },
        }
        stored =
          State.execute(
            STORE,
            [
              State.key(user.id),
              State.transient_key(user.id, "snapshots"),
              State.transient_key(user.id, "rankings"),
            ],
            [
              revision,
              snapshot.except(:rows).to_json,
              Time.current.to_i,
              TTL.to_i,
              State::SNAPSHOT_LIMIT,
              Zlib.deflate(JSON.generate(snapshot[:rows]), Zlib::BEST_SPEED),
              resolution.to_i,
            ],
          )
        raise Discourse::NotFound if stored == 0
        if Metrics::OUTCOMES.include?(stored)
          snapshot[:pending] = false
          record_resolution(user.id, stored, [started_at], Time.current.to_f)
        end
        Metrics.record(user.id, sessions: 1)
        snapshot.merge(personalized_candidate_ids:, status:)
      end

      # Only issue identifiers present in both the server ranking and the
      # authorized page. No attribution data comes from the client.
      def self.issue(user_id, snapshot, topic_ids, first_page: false)
        ids = topic_ids.to_set
        rows = []
        snapshot[:rows].each do |row|
          next if ids.exclude?(row[:topic_id])
          position = first_page ? rows.length + 1 : nil
          rows << { topic_id: row[:topic_id], groups: Delivery.groups_for(row, position:) }
        end
        result =
          State.execute(
            ISSUE,
            [State.key(user_id), State.transient_key(user_id, "snapshots")],
            [snapshot[:token], rows.to_json, Time.current.to_i, TTL.to_i],
          )
        raise Discourse::NotFound if result.nil?
        Metrics.record(user_id, JSON.parse(result, symbolize_names: true))
      end

      def self.events(user_id, events)
        result =
          State.execute(
            EVENTS,
            [
              State.key(user_id),
              State.transient_key(user_id, "snapshots"),
              State.transient_key(user_id, "exposures"),
              State.transient_key(user_id, "opens"),
            ],
            [
              events.to_json,
              Time.current.to_i,
              TTL.to_i,
              7.days.to_i,
              State::EXPOSURE_LIMIT,
              Build::VERSION,
              State::OPEN_LIMIT,
            ],
          )
        counts = JSON.parse(result, symbolize_names: true)
        counts[:discovery_opens] = Metrics::DISCOVERY_GROUPS.sum do |group|
          counts[:"#{group}_opened"].to_i
        end
        Metrics.record(user_id, counts) if counts.values.any?(&:positive?)
      end

      def self.resolve(user_id, revision, model, status)
        return if Metrics::OUTCOMES.exclude?(status)
        now = Time.current.to_f
        starts =
          State.execute(
            RESOLVE,
            [State.key(user_id), State.transient_key(user_id, "snapshots")],
            [revision, model, now, TTL.to_i, status],
          )
        record_resolution(user_id, status, starts, now)
      end

      def self.record_resolution(user_id, status, starts, now)
        return if starts.empty?
        counts = { "pending_#{status}": starts.length }
        if status == "ready"
          starts.each do |started_at|
            counts.merge!(Metrics.duration(:wait, now - started_at.to_f)) do |_, count, added|
              count + added
            end
          end
        end
        Metrics.record(user_id, counts)
      end
      private_class_method :record_resolution
    end
  end
end
