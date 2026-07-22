# frozen_string_literal: true

module Jobs
  class PersonalizedFeedRefreshCandidates < ::Jobs::Scheduled
    every 5.minutes
    sidekiq_options queue: "low"
    cluster_concurrency 1

    def execute(args)
      return if !SiteSetting.personalized_feed_enabled

      PersonalizedFeed::Interest.available.find_each do |interest|
        refreshed_at = interest.topic_candidates.maximum(:refreshed_at)
        if refreshed_at && refreshed_at > SiteSetting.personalized_feed_cache_minutes.minutes.ago
          next
        end

        PersonalizedFeed::Candidates::Refresh.call(interest)
      end

      PersonalizedFeed::EditorialSource.available.find_each do |source|
        refreshed_at = source.topic_candidates.maximum(:refreshed_at)
        if refreshed_at && refreshed_at > SiteSetting.personalized_feed_cache_minutes.minutes.ago
          next
        end

        PersonalizedFeed::EditorialSources::Refresh.call(source)
      end
    end
  end
end
