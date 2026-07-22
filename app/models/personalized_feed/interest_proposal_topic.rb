# frozen_string_literal: true

module PersonalizedFeed
  class InterestProposalTopic < ActiveRecord::Base
    self.table_name = "personalized_feed_interest_proposal_topics"

    belongs_to :interest_proposal
    belongs_to :topic

    validates :topic_id, uniqueness: { scope: :interest_proposal_id }
  end
end
