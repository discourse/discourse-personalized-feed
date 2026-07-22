# frozen_string_literal: true

module PersonalizedFeed
  FeedItem =
    Struct.new(:topic, :score, :reasons, keyword_init: true) { include ActiveModel::Serialization }
end
