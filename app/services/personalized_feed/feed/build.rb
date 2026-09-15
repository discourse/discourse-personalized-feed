# frozen_string_literal: true
module PersonalizedFeed
  module Feed
    class Build
      VERSION = 2
      LIMIT = 300
      def self.call(user)
        inventory =
          PersonalizedFeed.opted_out?(user) ? nil : Discourse.cache.read(Prepare.key(user.id))
        if !PersonalizedFeed.opted_out?(user) &&
             (!inventory || inventory[:prepared_at] < 5.minutes.ago)
          Prepare.enqueue(user.id)
        end
        semantic = (inventory&.dig(:candidates) || []).index_by { |c| c[:topic_id] }
        valid_seeds =
          TopicScope
            .eligible
            .where(id: semantic.values.filter_map { |c| c[:seed_id] })
            .pluck(:id)
            .to_set
        semantic.delete_if do |_, candidate|
          candidate[:seed_id] && !valid_seeds.include?(candidate[:seed_id])
        end
        hot =
          TopicHotScore
            .where(topic_id: TopicScope.eligible_ids)
            .order(score: :desc)
            .limit(100)
            .pluck(:topic_id, :score)
            .to_h
        fresh = TopicScope.eligible.order(bumped_at: :desc).limit(50).pluck(:id)
        hidden = Feedback.where(user_id: user.id, dismissed: true).select(:topic_id)
        topics =
          TopicScope
            .eligible
            .where(id: (semantic.keys + hot.keys + fresh).uniq)
            .where.not(id: hidden)
            .to_a
        reading = TopicUser.where(user_id: user.id, topic_id: topics.map(&:id)).index_by(&:topic_id)
        exposures =
          Event
            .where(user_id: user.id, topic_id: topics.map(&:id), opened_at: nil)
            .where("exposed_at >= ?", 7.days.ago)
            .group(:topic_id)
            .count
        max_hot = [hot.values.max.to_f, 1.0].max
        rows =
          topics.map do |topic|
            candidate = semantic[topic.id]
            age = [(Time.current - (topic.bumped_at || topic.created_at)) / 1.day, 0].max
            score =
              0.65 * candidate&.dig(:score).to_f + 0.25 * hot.fetch(topic.id, 0).to_f / max_hot +
                0.1 / (1 + age / 7.0)
            read = reading[topic.id]
            score *= 0.15 if read && read.last_read_post_number.to_i >= topic.highest_post_number
            score *= 0.8**[exposures.fetch(topic.id, 0), 5].min
            score *= (1.0 - candidate&.dig(:penalty).to_f)
            source =
              (
                if candidate && candidate[:score].positive?
                  "semantic"
                else
                  (hot.key?(topic.id) ? "hot" : "fresh")
                end
              )
            {
              topic_id: topic.id,
              category_id: topic.category_id,
              score:,
              source:,
              seed_id: candidate&.dig(:seed_id),
            }
          end
        rows.sort_by! { |row| [-row[:score], -row[:topic_id]] }
        # Greedy category soft-diversity and an exploration slot every tenth item.
        # Exhaustion relaxes diversity rather than returning an empty list.
        result = []
        while rows.present? && result.length < LIMIT
          recent_categories = result.last(4).map { |r| r[:category_id] }
          index =
            if result.length % 10 == 9
              rows.index { |r| r[:source] != "semantic" }
            else
              rows.index { |r| recent_categories.count(r[:category_id]) < 2 }
            end
          result << rows.delete_at(index || 0)
        end
        result
      end
    end
  end
end
