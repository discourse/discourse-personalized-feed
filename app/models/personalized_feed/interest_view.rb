# frozen_string_literal: true

module PersonalizedFeed
  InterestView =
    Struct.new(
      :id,
      :name,
      :slug,
      :kind,
      :inferred_weight,
      :effective_weight,
      :preference,
      keyword_init: true,
    ) { include ActiveModel::Serialization }
end
