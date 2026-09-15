# frozen_string_literal: true
module PersonalizedFeed
  class Session < ActiveRecord::Base
    self.table_name = "personalized_feed_sessions"
    belongs_to :user
  end
end
