# frozen_string_literal: true

module Jobs
  class PersonalizedFeedInferUserInterests < ::Jobs::Scheduled
    every 1.hour
    sidekiq_options queue: "low"
    cluster_concurrency 1

    def execute(args)
      return if !SiteSetting.personalized_feed_enabled

      User
        .real
        .activated
        .not_suspended
        .where(staged: false)
        .where("last_seen_at >= ?", SiteSetting.personalized_feed_active_user_days.days.ago)
        .find_each(batch_size: 100) { |user| PersonalizedFeed::UserInterests::Infer.call(user) }
    end
  end
end
