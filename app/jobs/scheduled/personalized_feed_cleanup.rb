# frozen_string_literal: true

module Jobs
  class PersonalizedFeedCleanup < ::Jobs::Scheduled
    every 1.day
    sidekiq_options queue: "low"
    cluster_concurrency 1

    def execute(args)
      return if !SiteSetting.personalized_feed_enabled

      PersonalizedFeed::Impression.where(
        "created_at < ?",
        SiteSetting.personalized_feed_impression_retention_days.days.ago,
      ).delete_all
    end
  end
end
