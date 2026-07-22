# frozen_string_literal: true

module PersonalizedFeed
  class EditorialSourceTopicCandidate < ActiveRecord::Base
    self.table_name = "personalized_feed_editorial_source_topic_candidates"

    belongs_to :editorial_source
    belongs_to :topic

    validates :score, :hot_score, numericality: { in: 0.0..1.0 }
    validates :topic_id, uniqueness: { scope: :editorial_source_id }
  end
end
