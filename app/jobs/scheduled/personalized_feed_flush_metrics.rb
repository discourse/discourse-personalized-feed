# frozen_string_literal: true

module Jobs
  class PersonalizedFeedFlushMetrics < ::Jobs::Scheduled
    every 15.minutes

    def execute(_args)
      PersonalizedFeed::Feed::Metrics.flush!
    end
  end
end
