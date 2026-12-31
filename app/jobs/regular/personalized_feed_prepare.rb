# frozen_string_literal: true
module Jobs
  class PersonalizedFeedPrepare < ::Jobs::Base
    sidekiq_options queue: "default", retry: false
    def execute(args)
      retried = false
      return unless PersonalizedFeed::Feed::Scheduler.current?(args)
      user = User.find_by(id: args[:user_id])
      if user && (!args[:model] || args[:model] == PersonalizedFeed::Feed::Retrieval.model_key)
        if args[:enqueued_at] && args[:retry_attempt].to_i.zero?
          wait = Time.current.to_f - args[:enqueued_at].to_f
          PersonalizedFeed::Feed::Metrics.record(
            user.id,
            PersonalizedFeed::Feed::Metrics.duration(:queue, wait),
          )
        end
        result =
          PersonalizedFeed::Feed::Prepare.call(
            user,
            revision: args[:revision],
            generation: args[:generation],
            warm: args[:warm],
          )
        if result == :busy
          retried = PersonalizedFeed::Feed::Scheduler.retry(args)
          if retried
            PersonalizedFeed::Feed::Metrics.record(user.id, capacity_retries: 1)
          elsif PersonalizedFeed::Feed::Scheduler.failed(args)
            PersonalizedFeed::Feed::Metrics.record(user.id, capacity_failures: 1)
            PersonalizedFeed::State.notify(user)
          end
        end
      end
      PersonalizedFeed::Feed::Scheduler.finish(args) unless retried
    rescue StandardError => error
      if PersonalizedFeed::Feed::Scheduler.failed(args)
        PersonalizedFeed::State.notify(user) if user
        Discourse.cache.write(
          "pf:health",
          { last_error: error.class.name, failed_at: Time.current },
          expires_in: 1.day,
        )
      end
      raise
    ensure
      PersonalizedFeed::Feed::Scheduler.release_warm(args[:warm_token]) unless retried
    end
  end
end
