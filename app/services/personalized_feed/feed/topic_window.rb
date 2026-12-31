# frozen_string_literal: true

module PersonalizedFeed
  module Feed
    # Short-lived public data, shared by the site. Keep profile ids out of
    # the job. Each request reads only the rows for its own eligible seeds.
    class TopicWindow
      WANTED = "pf:momentum:active"
      QUEUED = "pf:momentum:queued"
      REFRESH = 2.minutes
      TTL = 5.minutes

      def self.request
        return unless SiteSetting.personalized_feed_enabled
        Discourse.redis.setex(WANTED, 15.minutes.to_i, 1)
        enqueue
      end

      def self.enqueue
        return unless SiteSetting.personalized_feed_enabled && Discourse.redis.exists?(WANTED)
        token = SecureRandom.hex(12)
        return unless Discourse.redis.set(QUEUED, token, nx: true, ex: REFRESH.to_i)
        Jobs.enqueue(:personalized_feed_momentum, token:)
      end

      def self.cache_key(model)
        "pf:momentum:v1:#{TopicActivity.cache_key}:#{model}"
      end

      def self.current(model)
        data = Discourse.cache.read(cache_key(model))
        data if data && data[:measured_at] > TTL.ago.to_i
      end

      def self.summary
        model = Retrieval.model_key
        data = current(model)
        timeout = Discourse.cache.read("#{cache_key(model)}:timeout")
        return { timed_out: true } if !data && timeout
        return unless data
        data.slice(:measured_at, :duration_ms, :errors).merge(
          timed_out: timeout.present? && timeout > data[:measured_at],
          topics: data[:activity].size,
          minimum_active: Momentum::MIN_ACTIVE,
          sparse: Momentum.weight(data[:activity]).zero?,
          active: data[:activity].count { |_, row| !row[:quiet] },
        )
      end

      def self.for_reader(user, inventory, scope:)
        return unless inventory
        data = current(inventory[:model])
        return unless data && Momentum.weight(data[:activity]).positive?
        seeds = Activity::Seeds.call(user, profile: inventory[:profile], scope:)
        return if seeds.empty?
        rows = {}
        if data[:matrix]
          ids = seeds.pluck(:topic_id)
          packed = Discourse.redis.hmget(data[:matrix], *ids)
          ids
            .zip(packed)
            .each do |id, values|
              next unless values && values.bytesize == data[:activity].size * 4
              rows[id] = Momentum.unpack(values)
            end
        end
        Momentum.new(data[:activity], seeds, rows)
      end

      def refresh(token)
        return unless current_job?(token)
        started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
        model = Retrieval.model_key
        key = self.class.cache_key(model)
        @errors = []
        query = TopicActivity.with_timeout { DiscussionActivity.new }
        activity = TopicActivity.with_timeout { query.activity }
        data = { measured_at: query.now.to_i, activity:, errors: @errors }
        @matrix = {}
        if Momentum.weight(activity).positive?
          @columns = activity.keys.each_with_index.to_h
          collect(:overlap) { query.overlap }
          collect(:similarity) { query.similarities }
        end
        return unless current_job?(token) && key == self.class.cache_key(Retrieval.model_key)
        data[:matrix] = publish_matrix(query.background_ids) if @matrix.present?
        data[:duration_ms] = (
          (Process.clock_gettime(Process::CLOCK_MONOTONIC) - started) * 1000
        ).ceil
        Discourse.cache.write(key, data, expires_in: TTL)
      rescue ActiveRecord::QueryCanceled, PG::QueryCanceled => error
        # Keep the last good sample until its original expiry. A later visit
        # or scheduler tick will try again without a Sidekiq retry storm.
        if key && current_job?(token)
          Discourse.cache.write("#{key}:timeout", Time.current.to_i, expires_in: TTL)
        end
        Discourse.warn_exception(error, message: "Personalized feed: activity sampling timed out")
      end

      private

      def current_job?(token)
        token.present? && SiteSetting.personalized_feed_enabled &&
          Discourse.redis.get(QUEUED) == token && Discourse.redis.exists?(WANTED)
      end

      def collect(kind)
        rows = TopicActivity.with_timeout { yield }
        rows.each do |row|
          if kind == :similarity
            row.similarities.each_with_index do |value, column|
              store_score(row.seed_id, 2 * column, value) if value
            end
          else
            store_score(row.seed_id, 2 * @columns.fetch(row.topic_id) + 1, row.value)
          end
        end
      rescue ActiveRecord::StatementInvalid, PG::Error => error
        @errors << kind
        Discourse.warn_exception(error, message: "Personalized feed: #{kind} unavailable")
      end

      # Two signed shorts per pair. A measured zero still contributes to the
      # similarity mean, so only missing vectors keep the sentinel.
      def store_score(seed_id, index, value)
        value = value.to_f
        return unless value.finite?
        scores = @matrix[seed_id] ||= [Momentum::MISSING, 0] * @columns.size
        scores[index] = (value.clamp(-2.0, 2.0) * Momentum::SCALE).round
      end

      def publish_matrix(background_ids)
        # Readers may still hold the previous column order while a refresh
        # completes. Publish a separate generation before switching the pointer.
        key = "pf:momentum:pairs:#{SecureRandom.hex(12)}"
        # A sampled interest with no neighbors contributes zero overlap to
        # the mean. An interest outside the sample has no measurement at all.
        empty = ([Momentum::MISSING, 0] * @columns.size).pack("s<*")
        Discourse.redis.multi do |transaction|
          background_ids.each_slice(100) do |batch|
            transaction.hset(key, batch.to_h { |id| [id.to_s, @matrix[id]&.pack("s<*") || empty] })
          end
          transaction.expire(key, TTL.to_i)
        end
        key
      end
    end
  end
end
