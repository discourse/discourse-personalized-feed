# frozen_string_literal: true
module PersonalizedFeed
  module Activity
    class Seeds
      LIMIT = 12
      WINDOW = 30.days

      def self.profile(user)
        cutoff = Time.current
        now = cutoff.to_i
        scores = Hash.new(0.0)
        State
          .read(user.id, "profile", [])
          .each do |entry|
            scores[entry[:topic_id]] = entry[:score] * (0.5**((now - entry[:at]) / 14.days.to_f))
          end
        pending = State.read(user.id, "pending", {})
        pending.each do |id, entry|
          next if entry[:at] < WINDOW.ago.to_i
          scores[id.to_s.to_i] += Math.log(1 + entry[:msecs] / 30_000.0)
        end
        # Bootstrap from existing core data only once per rebuildable profile.
        # Later preparations use the bounded buffer, not historical table scans.
        unless State.read(user.id, "bootstrapped", false)
          TopicUser
            .where(user_id: user.id)
            .where("last_visited_at >= ? AND total_msecs_viewed >= 10000", WINDOW.ago)
            .order(last_visited_at: :desc)
            .limit(100)
            .pluck(:topic_id, :total_msecs_viewed, :last_visited_at)
            .each do |id, msecs, visited|
              scores[id] = [
                scores[id],
                [msecs / 60_000.0, 1.0].min * (0.5**((Time.current - visited) / 14.days.to_f)),
              ].max
            end
        end
        action_since = State.read(user.id, "action_scanned_at", WINDOW.ago.iso8601(6))
        UserAction
          .where(user_id: user.id, action_type: [UserAction::LIKE, UserAction::REPLY])
          .where("created_at >= ? AND created_at < ?", action_since, cutoff)
          .order(created_at: :desc)
          .limit(300)
          .pluck(:target_topic_id, :action_type)
          .each { |id, type| scores[id] += type == UserAction::LIKE ? 2.0 : 0.5 if id }
        # The persistent explicit controls are independent of inferred state.
        Feedback
          .where(user_id: user.id, affinity: 1)
          .order(updated_at: :desc)
          .limit(100)
          .pluck(:topic_id)
          .each { |id| scores[id] = 4.0 }
        excluded =
          Feedback.where(user_id: user.id).where("dismissed OR excluded_seed").select(:topic_id)
        eligible =
          TopicScope.eligible.where(id: scores.keys).where.not(id: excluded).pluck(:id).to_set
        rows =
          scores
            .select { |id, score| eligible.include?(id) && score >= 0.05 }
            .sort_by { |id, score| [-score, -id] }
            .first(State::PROFILE_LIMIT)
            .map { |id, score| { topic_id: id, score: [score, 4.0].min, at: now } }
        { rows:, pending:, action_scanned_at: cutoff.iso8601(6) }
      end

      def self.call(user, profile: nil)
        return [] if PersonalizedFeed.opted_out?(user)
        rows = profile || self.profile(user)[:rows]
        rows
          .first(LIMIT)
          .map { |row| { topic_id: row[:topic_id], weight: [row[:score] / 4.0, 1.0].min } }
      end
    end
  end
end
