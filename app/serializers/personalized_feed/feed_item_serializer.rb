# frozen_string_literal: true

module PersonalizedFeed
  class FeedItemSerializer < ApplicationSerializer
    attributes :score

    has_one :topic, serializer: TopicListItemSerializer, embed: :objects
    has_many :reasons, serializer: RecommendationReasonSerializer, embed: :objects
  end
end
