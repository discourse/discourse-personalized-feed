# frozen_string_literal: true

module PersonalizedFeed
  RecommendationReason =
    Struct.new(:kind, :interest_id, :interest_name, :contribution, keyword_init: true) do
      include ActiveModel::Serialization
    end
end
