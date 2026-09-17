# frozen_string_literal: true
module PersonalizedFeed
  module Feed
    class Metrics
      TTL = 30.days
      def self.record(user_id, counts)
        day = Date.current.iso8601
        Discourse.redis.pipelined do |redis|
          counts.each { |name, count| redis.hincrby("pf:v4:metrics:#{day}", name, count) }
          redis.expire("pf:v4:metrics:#{day}", TTL.to_i)
          if counts[:sessions]
            redis.pfadd(Discourse.redis.namespace_key("pf:v4:visitors:#{day}"), user_id.to_s)
            redis.expire("pf:v4:visitors:#{day}", TTL.to_i)
          end
        end
      end

      def self.summary
        days = (0...7).map { |i| (Date.current - i).iso8601 }
        totals = { sessions: 0, served: 0, exposed: 0, opened: 0 }
        days.each do |day|
          Discourse
            .redis
            .hgetall("pf:v4:metrics:#{day}")
            .each { |name, count| totals[name.to_sym] += count.to_i if totals.key?(name.to_sym) }
        end
        totals[:users] = Discourse.redis.pfcount(
          *days.map { |day| Discourse.redis.namespace_key("pf:v4:visitors:#{day}") },
        )
        totals
      end
    end
  end
end
