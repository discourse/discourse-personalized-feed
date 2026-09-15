# frozen_string_literal: true
module PersonalizedFeed
  class Engagement < ActiveRecord::Base
    self.table_name = "personalized_feed_engagements"
    belongs_to :user
    belongs_to :topic
  end
end
