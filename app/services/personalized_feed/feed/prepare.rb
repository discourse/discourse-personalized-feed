# frozen_string_literal: true
module PersonalizedFeed
  module Feed
    class Prepare
      INTERVAL = 5.minutes
      REFRESH_AFTER = 1.hour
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
      PUBLISHED = DiscourseRedis::EvalHelper.new <<~LUA
        if redis.call('hget', KEYS[1], 'revision') == ARGV[1] then
          redis.call('hset', KEYS[1], 'prepared_at', ARGV[2])
        end
      LUA

      def self.inventory(user_id)
        value = UserState.find_by(user_id: user_id)&.inventory
        if value && value[:model] != "unavailable" && value[:model] == Semantic::Neighbors.model_key
          value
        end
      end

      def self.refresh_needed?(user_id, inventory)
        !inventory || inventory[:prepared_at].to_i <= REFRESH_AFTER.ago.to_i ||
          UserState.where(user_id: user_id, preparation_needed: true).exists?
      end

      def self.enqueue(user_id)
        return unless SiteSetting.personalized_feed_enabled
        saved = UserState.find_by(user_id: user_id)
        return if saved&.prepared_at && saved.prepared_at + INTERVAL > Time.current
        unless State.execute(REQUEST, [State.key(user_id)], [Time.current.to_i, INTERVAL.to_i]) == 1
          return
        end
        Jobs.enqueue(
          :personalized_feed_prepare,
          user_id:,
          revision: State.version(user_id),
          generation: saved&.generation,
        )
      end

      def self.call(
        user,
        revision: State.version(user.id),
        generation: UserState.find_by(user_id: user.id)&.generation
      )
        if !PersonalizedFeed.enabled_for?(user) || PersonalizedFeed.opted_out?(user) ||
             !State.active?(user.id)
          return
        end
        return if !revision || State.version(user.id) != revision
        saved = UserState.find_by(user_id: user.id)
        return if saved&.generation != generation
        return if saved&.prepared_at && saved.prepared_at + INTERVAL > Time.current
        owner = SecureRandom.hex(16)
        lock_key = "pf:v5:prepare:#{user.id}"
        return unless Discourse.redis.set(lock_key, owner, nx: true, ex: LEASE)
        slot = nil
        begin
          # At most two preparations per instance at once. Contention falls back;
          # a later feed request retries, rather than piling up delayed jobs.
          slot =
            (0...2)
              .map { |i| "pf:v5:prepare-slot:#{i}" }
              .find { |key| Discourse.redis.set(key, owner, nx: true, ex: LEASE) }
          return unless slot
          saved = claim(user.id, generation, revision, owner, lock_key, slot)
          return unless saved
          batch = State.capture(user.id, revision)
          return unless batch
          if saved.consumed_batch_token == batch[:token]
            State.acknowledge(user.id, batch[:token])
            batch = State.capture(user.id, revision)
            return unless batch
          end
          profile = Activity::Seeds.profile(user, state: saved, pending: batch[:data])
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
          positive_ids = candidates.filter_map { |id, candidate| id if candidate[:score].positive? }
          eligible = TopicQuery.new(user).personalized_eligible_topics(positive_ids)
          archive_needed =
            TopicActivity
              .in_band(eligible, 0, 365)
              .limit(TopicQuery::DEFAULT_PER_PAGE_COUNT)
              .count < TopicQuery::DEFAULT_PER_PAGE_COUNT
          if archive_needed
            seeds.each do |seed|
              unless Discourse.redis.get(lock_key) == owner && Discourse.redis.get(slot) == owner
                return nil
              end
              topic = topics[seed[:topic_id]]
              next unless topic
              Semantic::Neighbors
                .call(topic, mode: :archive)
                .each_with_index do |id, rank|
                  score = seed[:weight] / Math.sqrt(rank + 1)
                  candidates[id] = { topic_id: id, score:, seed_id: topic.id } if !candidates[id] ||
                    candidates[id][:score] < score
                end
            end
          end
          negatives =
            Feedback
              .where(user_id: user.id, affinity: -1, excluded_seed: false, dismissed: false)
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
              (
                [topic.id] + Semantic::Neighbors.call(topic, mode: :all)
              ).each_with_index do |id, rank|
                row = candidates[id] ||= { topic_id: id, score: 0.0, seed_id: nil }
                penalty = 0.7 / Math.sqrt(rank + 1)
                if penalty > row[:penalty].to_f
                  row[:penalty] = penalty
                  row[:penalty_seed_id] = topic.id
                end
              end
            end
          fresh = User.find_by(id: user.id)
          return unless PersonalizedFeed.enabled_for?(fresh) && !PersonalizedFeed.opted_out?(fresh)
          activity =
            TopicQuery
              .new(user)
              .personalized_eligible_topics(candidates.keys)
              .reorder(nil)
              .pluck("topics.id", Arel.sql(TopicActivity::SQL))
              .to_h
          inventory = {
            candidates:
              candidates
                .values
                .select { |candidate| activity.key?(candidate[:topic_id]) }
                .sort_by do |candidate|
                  age = TopicActivity.age_days(activity.fetch(candidate[:topic_id]), nil)
                  [
                    candidate[:score].positive? ? 0 : 1,
                    age > 365 ? 1 : 0,
                    -candidate[:score] * TopicActivity.multiplier(age),
                    -candidate[:topic_id],
                  ]
                end
                .first(300),
            model: Semantic::Neighbors.model_key,
            prepared_at: Time.current.to_i,
          }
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
            State.execute(PUBLISHED, [State.key(user.id)], [revision, Time.current.to_i])
            Metrics.record(
              user.id,
              preparations: 1,
              archive_preparations: archive_needed && seeds.present? ? 1 : 0,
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
          State.execute(FINISH_QUEUE, [State.key(user.id)], [revision])
        end
      end

      def self.claim(user_id, generation, revision, owner, lock_key, slot)
        User.transaction do
          fresh = User.lock.find_by(id: user_id)
          return unless PersonalizedFeed.enabled_for?(fresh) && !PersonalizedFeed.opted_out?(fresh)
          saved = UserState.for_update(user_id)
          return if saved.new_record? ? generation.present? : saved.generation != generation
          unless State.version(user_id) == revision && Discourse.redis.get(lock_key) == owner &&
                   Discourse.redis.get(slot) == owner
            return
          end
          return if saved.prepared_at && saved.prepared_at + INTERVAL > Time.current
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
          return unless PersonalizedFeed.enabled_for?(fresh) && !PersonalizedFeed.opted_out?(fresh)
          saved = UserState.find_by(user_id: user_id)
          return unless saved && saved.generation == generation && saved.preparation_token == owner
          unless State.version(user_id) == revision && Discourse.redis.get(lock_key) == owner &&
                   Discourse.redis.get(slot) == owner
            return
          end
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
