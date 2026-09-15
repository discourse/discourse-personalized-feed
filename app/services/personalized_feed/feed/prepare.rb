# frozen_string_literal: true
module PersonalizedFeed
  module Feed
    class Prepare
      def self.key(user_id)
        "pf:inventory:#{user_id}:#{Snapshot.version(user_id)}:#{Semantic::Neighbors.model_key}"
      end

      def self.enqueue(user_id)
        unless Discourse.redis.set(
                 "pf:prepare:#{user_id}:#{Snapshot.version(user_id)}",
                 "1",
                 nx: true,
                 ex: 60,
               )
          return
        end
        Jobs.enqueue(:personalized_feed_prepare, user_id:)
      end

      def self.call(user)
        return if !PersonalizedFeed.enabled_for?(user) || PersonalizedFeed.opted_out?(user)
        key = self.key(user.id)
        seeds = Activity::Seeds.call(user)
        topics = TopicScope.eligible.where(id: seeds.map { |s| s[:topic_id] }).index_by(&:id)
        candidates = {}
        seeds.each do |seed|
          topic = topics[seed[:topic_id]]
          next unless topic
          Semantic::Neighbors
            .call(topic)
            .each_with_index do |id, rank|
              # Retrieval ranks are comparable across supported embedding distance
              # functions; do not pretend these are calibrated probabilities.
              score = seed[:weight] / Math.sqrt(rank + 1)
              if !candidates[id] || candidates[id][:score] < score
                candidates[id] = { topic_id: id, score:, seed_id: topic.id }
              end
            end
        end
        # Explicit negative preference is independent of inferred reading. Keep
        # the negative seed budget bounded and preserve hard dismissal separately.
        negative_ids =
          Feedback
            .where(user_id: user.id, affinity: -1, excluded_seed: false)
            .order(updated_at: :desc)
            .limit(6)
            .pluck(:topic_id)
        TopicScope
          .eligible
          .where(id: negative_ids)
          .each do |topic|
            ([topic.id] + Semantic::Neighbors.call(topic)).each_with_index do |id, rank|
              row = candidates[id] ||= { topic_id: id, score: 0.0, seed_id: nil }
              row[:penalty] = [row[:penalty].to_f, 0.7 / Math.sqrt(rank + 1)].max
            end
          end
        # Serialize against opt-out/feedback changes, so an in-flight job cannot
        # resurrect a profile after the user clears it.
        User.transaction do
          fresh_user = User.lock.find(user.id)
          if !PersonalizedFeed.enabled_for?(fresh_user) || PersonalizedFeed.opted_out?(fresh_user)
            return
          end
          return if key != self.key(user.id)
          Discourse.cache.write(
            "pf:health",
            { last_success: Time.current, last_error: nil },
            expires_in: 1.day,
          )
          Discourse.cache.write(
            key,
            {
              candidates: candidates.values.sort_by { |c| -c[:score] }.first(300),
              prepared_at: Time.current,
            },
            expires_in: 1.hour,
          )
        end
      end
    end
  end
end
