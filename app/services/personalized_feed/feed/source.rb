# frozen_string_literal: true

module PersonalizedFeed
  module Feed
    class Source
      def self.kind(user)
        if user.in_any_groups?(SiteSetting.personalized_feed_collaborative_groups_map)
          "collaborative"
        else
          "semantic"
        end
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
