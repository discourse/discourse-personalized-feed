# frozen_string_literal: true
module PersonalizedFeed
  module Activity
    class Seeds
      LIMIT = 12
      WINDOW = 30.days

      def self.call(user)
        return [] if PersonalizedFeed.opted_out?(user)
        scores = Hash.new(0.0)
        since = WINDOW.ago
        Engagement
          .where(user_id: user.id)
          .where("day >= ?", since.to_date)
          .group(:topic_id)
          .sum(Arel.sql("reading_msecs * POWER(0.5, (CURRENT_DATE - day) / 14.0)"))
          .each { |id, msecs| scores[id] += Math.log(1 + [msecs / 1000.0, 900].min / 30.0) }
        # A modest historical bootstrap, not a claim that cumulative time was
        # all spent recently. Live reading is captured as dated increments above.
        TopicUser
          .where(user_id: user.id)
          .where("last_visited_at >= ? AND total_msecs_viewed >= 10000", since)
          .order(last_visited_at: :desc)
          .limit(100)
          .pluck(:topic_id, :total_msecs_viewed, :last_visited_at)
          .each do |id, msecs, visited|
            age = (Time.current - visited) / 1.day
            scores[id] = [scores[id], [msecs / 60_000.0, 1.0].min * (0.5**(age / 14.0))].max
          end
        UserAction
          .where(user_id: user.id, action_type: [UserAction::LIKE, UserAction::REPLY])
          .where("created_at >= ?", since)
          .order(created_at: :desc)
          .limit(300)
          .pluck(:target_topic_id, :action_type)
          .each { |id, type| scores[id] += type == UserAction::LIKE ? 2.0 : 0.5 if id }
        Feedback
          .where(user_id: user.id, affinity: 1)
          .order(updated_at: :desc)
          .limit(100)
          .pluck(:topic_id)
          .each { |id| scores[id] += 4.0 }
        # Hidden topics also cease to seed recommendations. Excluding evidence
        # does not necessarily hide the topic itself.
        excluded =
          Feedback.where(user_id: user.id).where("dismissed OR excluded_seed").pluck(:topic_id)
        eligible = TopicScope.eligible.where(id: scores.keys - excluded).pluck(:id).to_set
        scores
          .select { |id, _| eligible.include?(id) }
          .sort_by { |id, score| [-score, -id] }
          .first(LIMIT)
          .map { |id, score| { topic_id: id, weight: [score / 4.0, 1.0].min } }
      end
    end
  end
end
