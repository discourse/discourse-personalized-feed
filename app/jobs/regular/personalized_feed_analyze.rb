# frozen_string_literal: true

module Jobs
  class PersonalizedFeedAnalyze < ::Jobs::Base
    sidekiq_options queue: "low"

    def execute(args)
      return if !SiteSetting.personalized_feed_enabled

      PersonalizedFeed::Discovery::Analyze.call
    end
  end
end
