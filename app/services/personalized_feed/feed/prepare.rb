# frozen_string_literal: true
module PersonalizedFeed
  module Feed
    class Prepare
      INTERVAL = 5.minutes
      REFRESH_AFTER = 1.hour
      LEASE = 120
      RELEASE = DiscourseRedis::EvalHelper.new <<~LUA
        if redis.call('get', KEYS[1]) == ARGV[1] then return redis.call('del', KEYS[1]) end
        return 0
      LUA
      PUBLISHED = DiscourseRedis::EvalHelper.new <<~LUA
        if redis.call('hget', KEYS[1], 'revision') == ARGV[1] then
          redis.call('hset', KEYS[1], 'prepared_at', ARGV[2])
          if redis.call('hget', KEYS[1], 'requested_model') == ARGV[3] then
            redis.call('hdel', KEYS[1], 'queued_until', 'queue_token', 'preparation_error')
          end
        end
      LUA

      def self.inventory(user, model: Retrieval.model_key)
        return unless PersonalizedFeed.enabled_for?(user)
        UserState.find_by(user_id: user.id)&.inventory_for(model)
      end

      def self.refresh_needed?(inventory)
        return true if !inventory
        # A pool with nothing to recommend retries at the floor, so a new reader's
        # first activity reaches the feed without waiting for the regular refresh.
        empty = inventory[:candidates].none? { |candidate| candidate[:score].to_f.positive? }
        inventory[:prepared_at].to_i <= (empty ? INTERVAL : REFRESH_AFTER).ago.to_i ||
          inventory[:preparation_needed]
      end

      def self.enqueue(user)
        Scheduler.request(user) if user
      end

      def self.call(
        user,
        revision: State.version(user.id),
        generation: UserState.find_by(user_id: user.id)&.generation,
        warm: false
      )
        return if !PersonalizedFeed.enabled_for?(user) || !State.processing_enabled?(user.id)
        return if !revision || State.version(user.id) != revision
        started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        model = Retrieval.model_key
        saved = UserState.find_by(user_id: user.id)
        return if saved&.generation != generation
        if saved&.prepared_at && saved.model == model && saved.prepared_at + INTERVAL > Time.current
          return
        end
        owner = SecureRandom.hex(16)
        lock_key = "pf:v5:prepare:#{user.id}"
        return :busy unless Discourse.redis.set(lock_key, owner, nx: true, ex: LEASE)
        slot = nil
        begin
          # Speculative preparation leaves one slot available for feed visits.
          slot =
            (warm ? [0] : [1, 0])
              .map { |i| "pf:v5:prepare-slot:#{i}" }
              .find { |key| Discourse.redis.set(key, owner, nx: true, ex: LEASE) }
          return :busy unless slot
          saved = claim(user.id, generation, revision, owner, lock_key, slot, model)
          return unless saved
          batch = State.capture(user.id, revision)
          return unless batch
          if saved.consumed_batch_token == batch[:token]
            State.acknowledge(user.id, batch[:token])
            batch = State.capture(user.id, revision)
            return unless batch
          end
          profile = Activity::Seeds.profile(user, state: saved, pending: batch[:data])
          # Reuse a relation, never its results. This resolves the reader's
          # mute settings once while still querying current topic access.
          scope = TopicQuery.new(user).personalized_eligible_topics
          seeds = Activity::Seeds.call(user, profile: profile[:rows], scope:)
          result =
            Retrieval
              .new(user, scope:)
              .call(seeds) do
                Discourse.redis.get(lock_key) == owner && Discourse.redis.get(slot) == owner
              end
          return unless result
          inventory = { candidates: result[:candidates], model: }
          if publish(
               user.id,
               saved.generation,
               revision,
               owner,
               lock_key,
               slot,
               profile,
               inventory,
               batch[:token],
             )
            State.acknowledge(user.id, batch[:token])
            State.execute(PUBLISHED, [State.key(user.id)], [revision, Time.current.to_i, model])
            outcome =
              if result[:counts][:matched_preparations]
                "ready"
              elsif seeds.empty?
                "no_history"
              elsif Build.ready?(user, inventory.merge(profile: profile[:rows]), scope:)
                # A live match can be ready even when the durable pool is empty.
                # Keep the background retrieval coverage counter independent.
                "ready"
              else
                "no_matches"
              end
            Snapshot.resolve(user.id, revision, model, outcome)
            State.notify(user)
            elapsed = Process.clock_gettime(Process::CLOCK_MONOTONIC) - started
            Metrics.record(
              user.id,
              :preparations => 1,
              **result[:counts],
              (warm ? :warm_preparations : :demand_preparations) => 1,
              **Metrics.duration(:prepare, elapsed),
            )
            Discourse.cache.write(
              "pf:health",
              { last_success: Time.current, last_error: nil },
              expires_in: 1.day,
            )
          end
        ensure
          State.execute(RELEASE, [lock_key], [owner])
          State.execute(RELEASE, [slot], [owner]) if slot
        end
      end

      def self.claim(user_id, generation, revision, owner, lock_key, slot, model)
        User.transaction do
          fresh = User.lock.find_by(id: user_id)
          return unless PersonalizedFeed.enabled_for?(fresh)
          saved = UserState.for_update(user_id)
          return if saved.new_record? ? generation.present? : saved.generation != generation
          unless State.version(user_id) == revision && Discourse.redis.get(lock_key) == owner &&
                   Discourse.redis.get(slot) == owner
            return
          end
          if saved.prepared_at && saved.model == model &&
               saved.prepared_at + INTERVAL > Time.current
            return
          end
          saved.preparation_token = owner
          saved.save!
          saved
        end
      end
      private_class_method :claim

      def self.publish(
        user_id,
        generation,
        revision,
        owner,
        lock_key,
        slot,
        profile,
        inventory,
        batch_token
      )
        User.transaction do
          fresh = User.lock.find_by(id: user_id)
          return unless PersonalizedFeed.enabled_for?(fresh)
          saved = UserState.find_by(user_id: user_id)
          return unless saved && saved.generation == generation && saved.preparation_token == owner
          unless State.version(user_id) == revision && Discourse.redis.get(lock_key) == owner &&
                   Discourse.redis.get(slot) == owner
            return
          end
          return unless Retrieval.model_key == inventory[:model]
          saved.update!(
            profile: profile[:rows],
            candidates: inventory[:candidates],
            model: inventory[:model],
            prepared_at: Time.current,
            inventory_expires_at: UserState::INVENTORY_TTL.from_now,
            profile_expires_at: UserState::PROFILE_TTL.from_now,
            bootstrapped: true,
            action_scanned_at: profile[:action_scanned_at],
            consumed_batch_token: batch_token,
            preparation_needed: false,
          )
          true
        end
      end
      private_class_method :publish
    end
  end
end
