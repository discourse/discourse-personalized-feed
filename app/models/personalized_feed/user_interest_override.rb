# frozen_string_literal: true

module PersonalizedFeed
  class UserInterestOverride < ActiveRecord::Base
    self.table_name = "personalized_feed_user_interest_overrides"

    enum :mode, { more: 0, less: 1, preferred: 2, muted: 3 }

    belongs_to :user
    belongs_to :interest

    validates :mode, presence: true
    validates :interest_id, uniqueness: { scope: :user_id }
  end
end

# == Schema Information
#
# Table name: personalized_feed_user_interest_overrides
#
#  id          :bigint           not null, primary key
#  mode        :integer          not null
#  created_at  :datetime         not null
#  updated_at  :datetime         not null
#  interest_id :bigint           not null
#  user_id     :integer          not null
#
# Indexes
#
#  idx_pf_user_overrides_unique  (user_id,interest_id) UNIQUE
#
