# frozen_string_literal: true

module PersonalizedFeed
  class InterestViewSerializer < ApplicationSerializer
    attributes :id, :name, :slug, :kind, :inferred_weight, :effective_weight, :preference
  end
end
