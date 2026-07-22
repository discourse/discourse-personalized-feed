# frozen_string_literal: true

module PersonalizedFeed
  class UserInterest < ActiveRecord::Base
    self.table_name = "personalized_feed_user_interests"

    belongs_to :user
    belongs_to :interest

    validates :inferred_weight, inclusion: { in: 0..100 }
    validates :interest_id, uniqueness: { scope: :user_id }
  end
end

# == Schema Information
#
# Table name: personalized_feed_user_interests
#
#  id              :bigint           not null, primary key
#  inferred_at     :datetime
#  inferred_weight :integer          default(0), not null
#  created_at      :datetime         not null
#  updated_at      :datetime         not null
#  interest_id     :bigint           not null
#  user_id         :integer          not null
#
# Indexes
#
#  idx_on_user_id_inferred_at_0e83fa79b9  (user_id,inferred_at)
#  idx_pf_user_interests_unique           (user_id,interest_id) UNIQUE
#
