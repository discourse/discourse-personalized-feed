# frozen_string_literal: true
module PersonalizedFeed
  class Feedback < ActiveRecord::Base
    self.table_name = "personalized_feed_feedback"
    belongs_to :user
    belongs_to :topic
  end
end
