# frozen_string_literal: true
module Jobs
  class PersonalizedFeedCleanup < ::Jobs::Scheduled
    every 1.day
    sidekiq_options queue: "low"
    def execute(args)
      # Retention continues even when recommendation serving is disabled.
      PersonalizedFeed::Session.where("created_at < ?", 30.days.ago).delete_all
      PersonalizedFeed::Event.where("created_at < ?", 30.days.ago).delete_all
      PersonalizedFeed::Engagement.where("day < ?", 30.days.ago.to_date).delete_all
    end
  end
end
