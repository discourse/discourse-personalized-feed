# frozen_string_literal: true

module PersonalizedFeed
  module UserInterests
    class Summary
      MORE_ADJUSTMENT = 25
      LESS_ADJUSTMENT = 25

      def self.call(user)
        new(user).call
      end

      def initialize(user)
        @user = user
      end

      def call
        interests = Interest.available.order(:name).to_a
        inferred =
          UserInterest.where(user_id: @user.id, interest_id: interests.map(&:id)).index_by(
            &:interest_id
          )
        overrides =
          UserInterestOverride.where(user_id: @user.id, interest_id: interests.map(&:id)).index_by(
            &:interest_id
          )

        interests.map do |interest|
          inferred_weight = inferred[interest.id]&.inferred_weight.to_i
          preference = overrides[interest.id]&.mode || "automatic"

          InterestView.new(
            id: interest.id,
            name: interest.name,
            slug: interest.slug,
            kind: "semantic",
            inferred_weight:,
            effective_weight: effective_weight(inferred_weight, preference),
            preference:,
          )
        end
      end

      private

      def effective_weight(inferred_weight, preference)
        case preference
        when "more"
          inferred_weight + MORE_ADJUSTMENT
        when "less"
          inferred_weight - LESS_ADJUSTMENT
        when "preferred"
          100
        when "muted"
          0
        else
          inferred_weight
        end.clamp(0, 100)
      end
    end
  end
end
