# frozen_string_literal: true

module PersonalizedFeed
  class RecommendationReasonSerializer < ApplicationSerializer
    attributes :kind, :interest_id, :interest_name, :contribution

    def include_interest_id?
      object.interest_id.present?
    end

    def include_interest_name?
      object.interest_name.present?
    end
  end
end
