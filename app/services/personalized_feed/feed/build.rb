# frozen_string_literal: true
module PersonalizedFeed
  module Feed
    class Build
      VERSION = 6
      LIMIT = 300
      FRESH_LIMIT = 50
      def self.call(user, &block)
        inventory = Prepare.inventory(user)
        Prepare.enqueue(user) if Prepare.refresh_needed?(user.id, inventory)
        rows = inventory ? ranked(user, inventory, &block) : []
        # A reader with a full page of their own recommendations gets no generic fill.
        personal = rows.count { |row| row[:source] != "fresh" }
        return rows if personal >= TopicQuery::DEFAULT_PER_PAGE_COUNT
        (rows + Popular.call(user, except: rows.map { |row| row[:topic_id] })).first(LIMIT)
      end

      def self.ranked(user, inventory)
        personalized = candidates(user, inventory)
        recommended =
          personalized.filter_map { |id, candidate| id if candidate[:score].to_f.positive? }
        eligible = TopicQuery.new(user).personalized_eligible_topics(recommended).pluck(:id)
        return [] if eligible.empty?
        method = Source.kind(user)
        fresh =
          TopicScope
            .eligible
            .order(Arel.sql("#{TopicActivity::SQL} DESC, topics.id DESC"))
            .limit(FRESH_LIMIT)
            .pluck(:id)
        hidden = Feedback.where(user_id: user.id, dismissed: true).select(:topic_id)
        topics =
          TopicScope
            .eligible
            .where(id: (eligible + fresh).uniq)
            .where.not(id: hidden)
            .pluck(:id, :category_id, :last_posted_at, :created_at, :highest_post_number)
        reading =
          TopicUser
            .where(user_id: user.id, topic_id: topics.map(&:first))
            .pluck(:topic_id, :last_read_post_number)
            .to_h
        exposures = State.read(user.id, "exposures", {})
        rows =
          topics.map do |topic_id, category_id, last_posted_at, created_at, highest_post_number|
            candidate = personalized[topic_id]
            age = TopicActivity.age_days(last_posted_at, created_at)
            score = 0.65 * candidate&.dig(:score).to_f + 0.1 / (1 + age / 7.0)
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
                  method
                else
                  "fresh"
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
        yield eligible if block_given?
        rows.sort_by! { |row| [row[:archive] ? 1 : 0, -row[:score], -row[:topic_id]] }
        # Exploration only accompanies personal recommendations; Popular fills a thin feed.
        exploration, rows = rows.partition { |row| row[:source] == "fresh" }
        result = []
        while rows.present? && result.length < LIMIT
          archive = rows.first[:archive]
          recent_categories = result.last(4).map { |row| row[:category_id] }
          if result.length % 10 == 9
            index = exploration.index { |row| row[:archive] == archive }
            if index
              result << exploration.delete_at(index)
              next
            end
          end
          index =
            rows.index do |row|
              row[:archive] == archive && recent_categories.count(row[:category_id]) < 2
            end
          result << rows.delete_at(index || 0)
        end
        result
      end
      private_class_method :ranked

      def self.candidates(user, inventory)
        candidates =
          (inventory&.dig(:candidates) || []).index_by { |candidate| candidate[:topic_id] }
        excluded =
          Feedback.where(user_id: user.id).where("dismissed OR excluded_seed").select(:topic_id)
        seeds =
          TopicScope
            .eligible
            .where(
              id:
                candidates.values.flat_map do |candidate|
                  [candidate[:seed_id], candidate[:penalty_seed_id]].compact
                end,
            )
            .where.not(id: excluded)
            .pluck(:id)
            .to_set
        candidates.each_value do |candidate|
          if candidate[:seed_id] && !seeds.include?(candidate[:seed_id])
            candidate[:score] = 0.0
            candidate[:seed_id] = nil
          end
          candidate[:penalty] = 0.0 if seeds.exclude?(candidate[:penalty_seed_id])
        end
        candidates
      end
    end
  end
end
