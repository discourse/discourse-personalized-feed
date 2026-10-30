# frozen_string_literal: true

module PersonalizedFeed
  module Feed
    class Status
      def self.call(user)
        inventory = Prepare.inventory(user.id)
        status =
          if PersonalizedFeed.opted_out?(user)
            "disabled"
          elsif Source.key(user) == "unavailable"
            "unavailable"
          elsif inventory
            candidates = Build.candidates(user, inventory)
            positive_ids =
              candidates.filter_map { |id, candidate| id if candidate[:score].to_f.positive? }
            if TopicQuery.new(user).personalized_eligible_topics(positive_ids).exists?
              "ready"
            elsif Activity::Seeds.call(user).empty?
              "no_history"
            else
              "no_matches"
            end
          else
            failure = State.read(user.id, "preparation_error", {})
            if failure[:revision] == State.version(user.id) && failure[:method] == Source.key(user)
              "failed"
            else
              "pending"
            end
          end
        {
          recommendation_method: Source.kind(user),
          preparation_status: status,
          prepared_at: inventory&.dig(:prepared_at),
        }
      end
    end
  end
end
