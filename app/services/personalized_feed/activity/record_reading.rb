# frozen_string_literal: true
module PersonalizedFeed
  module Activity
    class RecordReading
      # Core timings already reject invalid topics and clamp batches. Never let one
      # callback or a repeatedly open tab provide unlimited interest evidence.
      def self.call(user_id:, topic_id:, msecs:)
        msecs = msecs.to_i.clamp(0, 60_000)
        return if msecs.zero?
        User.transaction do
          user = User.lock.find_by(id: user_id)
          return if !PersonalizedFeed.enabled_for?(user) || PersonalizedFeed.opted_out?(user)
          return if !TopicScope.eligible.exists?(id: topic_id)
          return if Feedback.where(user_id:, topic_id:).where("dismissed OR excluded_seed").exists?
          DB.exec(<<~SQL, user_id:, topic_id:, msecs:, day: Date.current)
            INSERT INTO personalized_feed_engagements (user_id, topic_id, day, reading_msecs)
            VALUES (:user_id, :topic_id, :day, :msecs)
            ON CONFLICT (user_id, topic_id, day) DO UPDATE
            SET reading_msecs = LEAST(personalized_feed_engagements.reading_msecs + EXCLUDED.reading_msecs, 300000)
          SQL
        end
        Feed::Prepare.enqueue(user_id)
      end
    end
  end
end
