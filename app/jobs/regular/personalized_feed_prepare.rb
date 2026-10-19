# frozen_string_literal: true
module Jobs
  class PersonalizedFeedPrepare < ::Jobs::Base
    sidekiq_options queue: "low", retry: false
    def execute(args)
      user = User.find_by(id: args[:user_id])
      if user
        PersonalizedFeed::Feed::Prepare.call(
          user,
          revision: args[:revision],
          generation: args[:generation],
        )
      end
    rescue StandardError => error
      Discourse.cache.write(
        "pf:health",
        { last_error: error.class.name, failed_at: Time.current },
        expires_in: 1.day,
      )
      raise
    end
  end
end
