# frozen_string_literal: true
module PersonalizedFeed
  module PostTimingExtension
    def process_timings(user, topic_id, topic_time, timings, opts = {})
      result = super
      begin
        if timings.present? && PersonalizedFeed.enabled_for?(user)
          Activity::RecordReading.call(user_id: user.id, topic_id:, msecs: topic_time)
        end
      rescue StandardError => error
        # Recommendation telemetry must never break core read tracking.
        Discourse.warn_exception(error, message: "Personalized feed: reading capture failed")
      end
      result
    end
  end
end
