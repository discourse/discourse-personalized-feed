# frozen_string_literal: true

module PersonalizedFeed
  FeedResult = Struct.new(:items, :interests, keyword_init: true)
end
