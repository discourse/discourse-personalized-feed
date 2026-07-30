# frozen_string_literal: true

module PersonalizedFeed
  class Impression < ActiveRecord::Base
    self.table_name = "personalized_feed_impressions"

    belongs_to :user
    belongs_to :topic

    validates :user_id, :topic_id, presence: true
  end
end

# == Schema Information
#
# Table name: personalized_feed_impressions
#
#  id         :bigint           not null, primary key
#  clicked_at :datetime
#  created_at :datetime         not null
#  position   :integer          default(0), not null
#  topic_id   :integer          not null
#  user_id    :integer          not null
#
# Indexes
#
#  idx_pf_impressions_click_lookup                       (user_id,topic_id,created_at)
#  index_personalized_feed_impressions_on_created_at     (created_at)
#
