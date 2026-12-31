# frozen_string_literal: true
module PersonalizedFeed
  module PostTimingExtension
    def process_timings(user, topic_id, topic_time, timings, opts = {})
      result = super
      begin
        if timings.present? && PersonalizedFeed.enabled_for?(user) &&
             State.processing_enabled?(user.id)
          Activity::RecordReading.call(
            user_id: user.id,
            topic_id:,
            msecs: personalized_feed_read_time(user, topic_id, topic_time, timings),
          )
        end
      rescue StandardError => error
        # Recommendation telemetry must never break core read tracking.
        Discourse.warn_exception(error, message: "Personalized feed: reading capture failed")
      end
      result
    end

    private

    # Core can normalize into a separate collection, leaving the submitted timings intact.
    # Match its post range and count only the first timing for each post number.
    def personalized_feed_read_time(user, topic_id, topic_time, timings)
      column = user.whisperer? ? :highest_staff_post_number : :highest_post_number
      highest = Topic.where(id: topic_id).pick(column).to_i
      seen = Set.new
      observed =
        timings.sum do |post_number, millis|
          number = post_number.to_i
          next 0 unless number.between?(1, highest) && seen.add?(number)
          [millis.to_i, 0].max
        end
      account_age_ms = ((Time.current - user.created_at) * 1000).to_i
      [observed, topic_time.to_i, account_age_ms, PostTiming::MAX_READ_TIME_PER_BATCH.to_i].min
    end
  end
end
