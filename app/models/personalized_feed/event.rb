# frozen_string_literal: true
module PersonalizedFeed
  class Event < ActiveRecord::Base
    self.table_name = "personalized_feed_events"
    belongs_to :user
    belongs_to :topic
  end
end
