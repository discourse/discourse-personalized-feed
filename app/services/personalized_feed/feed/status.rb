# frozen_string_literal: true

module PersonalizedFeed
  module Feed
    class Status
      def self.call(user)
        model = Retrieval.model_key
        inventory = Prepare.inventory(user, model:)
        ready = false
        if inventory
          scope = TopicQuery.new(user).personalized_eligible_topics
          ready = Build.ready?(user, inventory, scope:)
        end
        for_list(user, inventory:, model:, ready:)
      end

      def self.for_list(user, inventory:, model:, ready:)
        status = ready ? "ready" : unavailable_reason(user, inventory, model)
        { preparation_status: status, prepared_at: inventory&.dig(:prepared_at) }
      end

      def self.unavailable_reason(user, inventory, model)
        failure = State.read(user.id, "preparation_error", {})
        return "failed" if failure[:model] == model && failure[:revision] == State.version(user.id)
        return "pending" unless inventory
        queued, requested =
          Discourse.redis.hmget(State.key(user.id), "queued_until", "requested_model")
        return "pending" if requested == model && queued.to_i > Time.current.to_i
        Activity::Seeds.call(user).empty? ? "no_history" : "no_matches"
      end
      private_class_method :unavailable_reason
    end
  end
end
