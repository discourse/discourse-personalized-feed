# frozen_string_literal: true

module PersonalizedFeed
  module Feed
    class Source
      METHODS = %w[semantic collaborative].freeze
      PREFERENCE_FIELD = "personalized_feed_method"

      def self.choice_allowed?(user)
        PersonalizedFeed.enabled_for?(user) &&
          user.in_any_groups?(SiteSetting.personalized_feed_method_choice_groups_map)
      end

      def self.kind(user)
        if choice_allowed?(user)
          preference = UserCustomField.find_by(user_id: user.id, name: PREFERENCE_FIELD)&.value
          return preference if METHODS.include?(preference)
        end
        SiteSetting.personalized_feed_default_method
      end

      def self.select(user, method)
        raise Discourse::InvalidAccess unless choice_allowed?(user)
        raise Discourse::InvalidParameters.new(:method) if METHODS.exclude?(method)
        User.transaction do
          User.lock.find(user.id)
          preference =
            UserCustomField.find_or_initialize_by(user_id: user.id, name: PREFERENCE_FIELD)
          preference.update!(value: method)
        end
        State.enable_processing(user)
        Scheduler.request(user)
        notify(user)
      end

      def self.notify(user)
        MessageBus.publish("/personalized-feed/#{user.id}", {}, user_ids: [user.id])
      end

      def self.for(user)
        kind(user) == "collaborative" ? Collaborative::Neighbors : Semantic::Neighbors
      end

      def self.key(user)
        self.for(user).model_key
      end
    end
  end
end
