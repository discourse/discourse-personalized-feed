# frozen_string_literal: true

module PersonalizedFeed
  class InterestProposal < ActiveRecord::Base
    self.table_name = "personalized_feed_interest_proposals"

    enum :source_type, { category: 0, tag: 1 }, prefix: true
    enum :status, { pending: 0, approved: 1, rejected: 2, merged: 3 }

    belongs_to :interest, optional: true
    has_many :proposal_topics,
             class_name: "PersonalizedFeed::InterestProposalTopic",
             dependent: :delete_all
    has_many :topics, through: :proposal_topics

    validates :name, :slug, :query, :source_type, :source_key, :status, presence: true
    validates :name, :query, length: { maximum: 100 }
    validates :source_key, uniqueness: { scope: :source_type }
  end
end
