# frozen_string_literal: true
module PersonalizedFeed
  module Feed
    class Build
      VERSION = 5
      LIMIT = 300
      HOT_LIMIT = 100
      FRESH_LIMIT = 50
      def self.call(user)
        inventory = PersonalizedFeed.opted_out?(user) ? nil : Prepare.inventory(user.id)
        if !PersonalizedFeed.opted_out?(user) && Prepare.refresh_needed?(user.id, inventory)
          Prepare.enqueue(user.id)
        end
        semantic = (inventory&.dig(:candidates) || []).index_by { |c| c[:topic_id] }
        excluded_seeds =
          Feedback.where(user_id: user.id).where("dismissed OR excluded_seed").select(:topic_id)
        valid_seeds =
          TopicScope
            .eligible
            .where(id: semantic.values.flat_map { |c| [c[:seed_id], c[:penalty_seed_id]].compact })
            .where.not(id: excluded_seeds)
            .pluck(:id)
            .to_set
        semantic.each_value do |candidate|
          if candidate[:seed_id] && !valid_seeds.include?(candidate[:seed_id])
            candidate[:score] = 0.0
            candidate[:seed_id] = nil
          end
          candidate[:penalty] = 0.0 if valid_seeds.exclude?(candidate[:penalty_seed_id])
        end
        semantic.delete_if do |_, candidate|
          candidate[:score].to_f <= 0 && candidate[:penalty].to_f <= 0
        end
        hot =
          TopicHotScore
            .where(topic_id: TopicScope.eligible_ids)
            .order(score: :desc)
            .limit(HOT_LIMIT)
            .pluck(:topic_id, :score)
            .to_h
        fresh =
          TopicScope
            .eligible
            .order(Arel.sql("#{TopicActivity::SQL} DESC, topics.id DESC"))
            .limit(FRESH_LIMIT)
            .pluck(:id)
        hidden = Feedback.where(user_id: user.id, dismissed: true).select(:topic_id)
        # Penalty-only candidates stay in `semantic` so their penalty applies when
        # a topic qualifies through hot or fresh, but they never add to the pool.
        recommended = semantic.filter_map { |id, candidate| id if candidate[:score].to_f.positive? }
        topics =
          TopicScope
            .eligible
            .where(id: (recommended + hot.keys + fresh).uniq)
            .where.not(id: hidden)
            .pluck(:id, :category_id, :last_posted_at, :created_at, :highest_post_number)
        reading =
          TopicUser
            .where(user_id: user.id, topic_id: topics.map(&:first))
            .pluck(:topic_id, :last_read_post_number)
            .to_h
        exposures = State.read(user.id, "exposures", {})
        max_hot = [hot.values.max.to_f, 1.0].max
        rows =
          topics.map do |topic_id, category_id, last_posted_at, created_at, highest_post_number|
            candidate = semantic[topic_id]
            age = TopicActivity.age_days(last_posted_at, created_at)
            score =
              0.65 * candidate&.dig(:score).to_f + 0.25 * hot.fetch(topic_id, 0).to_f / max_hot +
                0.1 / (1 + age / 7.0)
            score *= TopicActivity.multiplier(age)
            read = reading[topic_id]
            score *= 0.15 if read && read.to_i >= highest_post_number
            score *=
              0.8**
                [
                  (
                    if exposures.dig(topic_id.to_s.to_sym, :at).to_i >= 7.days.ago.to_i
                      exposures.dig(topic_id.to_s.to_sym, :count).to_i
                    else
                      0
                    end
                  ),
                  5,
                ].min
            score *= (1.0 - candidate&.dig(:penalty).to_f)
            source =
              (
                if candidate && candidate[:score].positive?
                  "semantic"
                else
                  (hot.key?(topic_id) ? "hot" : "fresh")
                end
              )
            {
              topic_id: topic_id,
              category_id: category_id,
              score:,
              source:,
              seed_id: candidate&.dig(:seed_id),
              archive: age > 365,
            }
          end
        yield rows.filter_map { |row| row[:topic_id] if row[:source] == "semantic" } if block_given?
        rows.sort_by! { |row| [row[:archive] ? 1 : 0, -row[:score], -row[:topic_id]] }
        # Greedy category soft-diversity and an exploration slot every tenth item.
        # Exhaustion relaxes diversity rather than returning an empty list.
        result = []
        while rows.present? && result.length < LIMIT
          archive = rows.first[:archive]
          recent_categories = result.last(4).map { |r| r[:category_id] }
          index =
            if result.length % 10 == 9
              rows.index { |r| r[:archive] == archive && r[:source] != "semantic" }
            else
              rows.index do |r|
                r[:archive] == archive && recent_categories.count(r[:category_id]) < 2
              end
            end
          result << rows.delete_at(index || 0)
        end
        result
      end
    end
  end
end
