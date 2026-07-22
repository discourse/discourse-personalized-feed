# frozen_string_literal: true

module PersonalizedFeed
  class InterestTerm < ActiveRecord::Base
    self.table_name = "personalized_feed_interest_terms"

    enum :source, { manual: 0, proposal: 1 }

    belongs_to :interest

    validates :query, :source, presence: true
    validates :query, uniqueness: { scope: :interest_id }
  end
end
