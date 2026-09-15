# frozen_string_literal: true
module PersonalizedFeed
  module Feed
    class Snapshot
      TTL = 30.minutes
      def self.version(user_id)
        Discourse.redis.get("pf:version:#{user_id}") || "0"
      end

      def self.invalidate(user_id)
        Discourse.cache.delete(Prepare.key(user_id))
        Discourse.redis.incr("pf:version:#{user_id}")
      end

      def self.key(user_id, token)
        "pf:snapshot:#{user_id}:#{version(user_id)}:#{token}"
      end

      def self.fetch(user, token = nil)
        if token.present?
          raise Discourse::InvalidParameters.new(:snapshot) unless token.match?(/\A[0-9a-f]{32}\z/)
          snapshot = Discourse.cache.read(key(user.id, token))
          # Never silently mix a new ranking into page two of an expired feed.
          raise Discourse::NotFound if !snapshot
          return snapshot
        end
        token = SecureRandom.hex(16)
        snapshot = { token:, rows: Build.call(user), version: Build::VERSION }
        Discourse.cache.write(key(user.id, token), snapshot, expires_in: TTL)
        Session.create!(
          user_id: user.id,
          token:,
          ranking_version: Build::VERSION,
          created_at: Time.current,
        )
        snapshot
      end
    end
  end
end
