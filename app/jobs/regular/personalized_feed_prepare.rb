# frozen_string_literal: true
module Jobs
  class PersonalizedFeedPrepare < ::Jobs::Base
    sidekiq_options queue: "default", retry: false
    def execute(args)
      retried = false
      return unless PersonalizedFeed::Feed::Scheduler.current?(args)
      user = User.find_by(id: args[:user_id])
      if user && (!args[:model] || args[:model] == PersonalizedFeed::Feed::Source.key(user))
        result =
          PersonalizedFeed::Feed::Prepare.call(
            user,
            revision: args[:revision],
            generation: args[:generation],
            warm: args[:warm],
            queue_token: args[:queue_token],
          )
        if result == :busy
          retried = PersonalizedFeed::Feed::Scheduler.retry(args)
          unless retried
            PersonalizedFeed::Feed::Scheduler.failed(args)
            PersonalizedFeed::Feed::Source.notify(user)
          end
        end
      end
      PersonalizedFeed::Feed::Scheduler.finish(args) unless retried
    rescue StandardError => error
      PersonalizedFeed::Feed::Scheduler.failed(args)
      PersonalizedFeed::Feed::Source.notify(user) if user
      Discourse.cache.write(
        "pf:health",
        { last_error: error.class.name, failed_at: Time.current },
        expires_in: 1.day,
      )
      raise
    ensure
      PersonalizedFeed::Feed::Scheduler.release_warm(args[:warm_token]) unless retried
    end
  end
end
