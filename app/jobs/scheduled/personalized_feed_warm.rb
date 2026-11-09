# frozen_string_literal: true

module Jobs
  class PersonalizedFeedWarm < ::Jobs::Scheduled
    every 1.minute

    def execute(_args)
      PersonalizedFeed::Feed::Scheduler.dispatch
    end
  end
end
