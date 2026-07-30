# frozen_string_literal: true

module PersonalizedFeed
  class TopicCandidate < ActiveRecord::Base
    self.table_name = "personalized_feed_topic_candidates"

    belongs_to :interest
    belongs_to :topic

    validates :score, :semantic_score, :hot_score, numericality: { in: 0.0..1.0 }
    validates :topic_id, uniqueness: { scope: :interest_id }

    scope :active, -> { where(active: true) }
  end
end

# == Schema Information
#
# Table name: personalized_feed_topic_candidates
#
#  id             :bigint           not null, primary key
#  active         :boolean          default(TRUE), not null
#  hot_score      :float            default(0.0), not null
#  refreshed_at   :datetime         not null
#  score          :float            default(0.0), not null
#  semantic_score :float            default(0.0), not null
#  created_at     :datetime         not null
#  updated_at     :datetime         not null
#  interest_id    :bigint           not null
#  topic_id       :integer          not null
#
# Indexes
#
#  idx_on_topic_id_interest_id_7cfda57b04  (topic_id,interest_id)
#  idx_pf_candidates_active_rank           (interest_id,score DESC) WHERE active
#  idx_pf_candidates_rank                  (interest_id,score DESC)
#  idx_pf_candidates_unique                (interest_id,topic_id) UNIQUE
#
