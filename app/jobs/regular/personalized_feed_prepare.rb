# frozen_string_literal: true
module Jobs
  class PersonalizedFeedPrepare < ::Jobs::Base
    sidekiq_options queue: "low"
    def execute(args)
      user = User.find_by(id: args[:user_id])
      PersonalizedFeed::Feed::Prepare.call(user) if user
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
