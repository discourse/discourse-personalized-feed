# frozen_string_literal: true

module Jobs
  class PersonalizedFeedMomentum < ::Jobs::Base
    sidekiq_options retry: false

    def execute(args)
      PersonalizedFeed::Feed::TopicWindow.new.refresh(args[:token])
    end
  end
end
