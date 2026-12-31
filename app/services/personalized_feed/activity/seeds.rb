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
          .pluck(:target_topic_id, :action_type, :created_at)
          .each do |id, type, at|
            next unless id
            weight = type == UserAction::LIKE ? 2.0 : 0.5
            scores[id] += weight * (0.5**((cutoff - at) / 14.days.to_f))
          end
        eligible =
          TopicScope
            .without_ignored_authors(TopicScope.eligible, user)
            .where(id: scores.keys)
            .pluck(:id)
            .to_set
        rows =
          scores
            .select { |id, score| eligible.include?(id) && score >= 0.05 }
            .sort_by { |id, score| [-score, -id] }
            .first(State::PROFILE_LIMIT)
            .map { |id, score| { topic_id: id, score: [score, 4.0].min, at: now } }
        { rows:, action_scanned_at: cutoff }
      end

      def self.call(user, profile: nil, scope: nil)
        rows = profile || UserState.find_by(user_id: user.id)&.profile_rows || []
        scores = rows.to_h { |row| [row[:topic_id], row[:score]] }
        explicit =
          Feedback
            .where(user_id: user.id, affinity: 1, dismissed: false, excluded_seed: false)
            .order(updated_at: :desc, topic_id: :desc)
            .limit(100)
            .pluck(:topic_id)
        explicit.each { |id| scores[id] = 4.0 }
        return [] if scores.empty?
        excluded =
          Feedback.where(user_id: user.id).where("excluded_seed OR affinity < 0").select(:topic_id)
        scope ||= TopicQuery.new(user).personalized_eligible_topics
        categories =
          scope
            .where(topics: { id: scores.keys })
            .where.not(topics: { id: excluded })
            .reorder(nil)
            .pluck("topics.id", "topics.category_id")
            .to_h
        # Prioritize recent explicit choices. Leave room for smaller interests
        # when several equally strong inferred seeds come from one category.
        selected = explicit.select { |id| categories.key?(id) }.first(LIMIT)
        counts = selected.map { |id| categories[id] }.tally
        remaining = categories.keys - selected
        while selected.size < LIMIT && remaining.present?
          id =
            remaining.max_by do |candidate|
              [scores[candidate] / Math.sqrt(1 + counts[categories[candidate]].to_i), candidate]
            end
          remaining.delete(id)
          selected << id
          counts[categories[id]] = counts[categories[id]].to_i + 1
        end
        selected.map { |topic_id| { topic_id:, weight: [scores[topic_id] / 4.0, 1.0].min } }
      end
    end
  end
end
