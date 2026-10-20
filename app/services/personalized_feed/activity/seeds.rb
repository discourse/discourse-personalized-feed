# frozen_string_literal: true
module PersonalizedFeed
  module Activity
    class Seeds
      LIMIT = 12
      WINDOW = 30.days

      def self.profile(
        user,
        state: UserState.find_by(user_id: user.id),
        pending: State.read(user.id, "pending", {})
      )
        cutoff = Time.current
        now = cutoff.to_i
        scores = Hash.new(0.0)
        (state&.profile_rows || []).each do |entry|
          scores[entry[:topic_id]] = entry[:score] * (0.5**((now - entry[:at]) / 14.days.to_f))
        end
        pending.each do |id, entry|
          next if entry[:at] < WINDOW.ago.to_i
          scores[id.to_s.to_i] += Math.log(1 + entry[:msecs] / 30_000.0)
        end
        # Bootstrap from existing core data only once per rebuildable profile.
        # Later preparations use the bounded buffer, not historical table scans.
        unless state&.profile_current? && state.bootstrapped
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
        action_since = state&.profile_current? && state.action_scanned_at || WINDOW.ago
        UserAction
          .where(user_id: user.id, action_type: [UserAction::LIKE, UserAction::REPLY])
          .where("created_at >= ? AND created_at < ?", action_since, cutoff)
          .order(created_at: :desc)
          .limit(300)
          .pluck(:target_topic_id, :action_type)
          .each { |id, type| scores[id] += type == UserAction::LIKE ? 2.0 : 0.5 if id }
        eligible = TopicScope.eligible.where(id: scores.keys).pluck(:id).to_set
        rows =
          scores
            .select { |id, score| eligible.include?(id) && score >= 0.05 }
            .sort_by { |id, score| [-score, -id] }
            .first(State::PROFILE_LIMIT)
            .map { |id, score| { topic_id: id, score: [score, 4.0].min, at: now } }
        { rows:, action_scanned_at: cutoff }
      end

      def self.call(user, profile: nil)
        return [] if PersonalizedFeed.opted_out?(user)
        rows = profile || UserState.find_by(user_id: user.id)&.profile_rows || []
        scores = rows.to_h { |row| [row[:topic_id], row[:score]] }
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
        scores
          .select { |id, _| eligible.include?(id) }
          .sort_by { |id, score| [-score, -id] }
          .first(LIMIT)
          .map { |id, score| { topic_id: id, weight: [score / 4.0, 1.0].min } }
      end
    end
  end
end
