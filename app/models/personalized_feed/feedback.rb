# frozen_string_literal: true
module PersonalizedFeed
  class Feedback < ActiveRecord::Base
    self.table_name = "personalized_feed_feedback"
    belongs_to :user
    belongs_to :topic

    def neutral?
      !dismissed && !excluded_seed && affinity.zero?
    end
  end
end

# == Schema Information
#
# Table name: personalized_feed_feedback
#
#  id            :bigint           not null, primary key
#  affinity      :integer          default(0), not null
#  dismissed     :boolean          default(FALSE), not null
#  excluded_seed :boolean          default(FALSE), not null
#  created_at    :datetime         not null
#  updated_at    :datetime         not null
#  topic_id      :integer          not null
#  user_id       :integer          not null
#
# Indexes
#
#  idx_pf_feedback_unique  (user_id,topic_id) UNIQUE
#
