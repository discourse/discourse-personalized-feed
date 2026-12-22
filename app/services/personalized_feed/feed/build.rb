# frozen_string_literal: true

module PersonalizedFeed
  module Feed
    class Build
      VERSION = 8
      LIMIT = 300
      FRESH_LIMIT = 50
      RECENT_COMPARISON = 10

      def self.call(user, scope: nil)
        model = Retrieval.model_key
        inventory = Prepare.inventory(user, model:)
        Prepare.enqueue(user) if Prepare.refresh_needed?(inventory)
        TopicWindow.request if PersonalizedFeed.enabled_for?(user)
        scope ||= TopicQuery.new(user).personalized_eligible_topics
        candidates, evidence, momentum = pool(user, inventory, scope:)
        ids = positive_ids(candidates)
        rows = ids.present? ? ranked(user, candidates, ids, scope:, momentum:) : []
        eligible = rows.filter_map { |row| row[:topic_id] if row[:source] == "personalized" }
        yield eligible, inventory, model, evidence if block_given?
        ranked = Ranker.call(rows, limit: LIMIT, momentum:)
        return ranked if eligible.size >= TopicQuery::DEFAULT_PER_PAGE_COUNT
        (ranked + Popular.call(user, except: ranked.pluck(:topic_id), scope:, candidates:)).first(
          LIMIT,
        )
      end

      def self.pool(user, inventory, scope:)
        prepared = inventory&.dig(:candidates) || []
        momentum = TopicWindow.for_reader(user, inventory, scope:)
        extra = momentum&.evidence || []
        evidence = Evidence.new(user, prepared + extra, scope:)
        candidates = evidence.candidates(prepared)
        momentum&.combine!(candidates) { |row| evidence.valid_signals(row) }
        [candidates, evidence, momentum]
      end
      private_class_method :pool

      def self.ready?(user, inventory, scope:)
        candidates, = pool(user, inventory, scope:)
        ids = positive_ids(candidates)
        ids.present? && scope.where(topics: { id: ids }).exists?
      end

      def self.positive_ids(candidates)
        candidates.filter_map { |id, candidate| id if candidate[:signals].present? }
      end
      private_class_method :positive_ids

      def self.ranked(user, candidates, ids, scope:, momentum:)
        active =
          TopicScope
            .eligible
            .order(Arel.sql("#{TopicActivity::SQL} DESC, topics.id DESC"))
            .limit(FRESH_LIMIT)
            .pluck("topics.id", Arel.sql(TopicActivity::SQL))
        latest = active.first(RECENT_COMPARISON).map(&:first).to_set
        recent = active.take_while { |_, at| at >= 30.days.ago }
        activity_ranks = Ranker.activity_ranks(recent)
        fresh = activity_ranks.keys
        fresh |= momentum.topics if momentum
        # A discussion already used as evidence isn't a new discovery.
        seeds = candidates.values.flat_map { |candidate| candidate[:signals].pluck(:seed_id) }
        fresh -= seeds
        fresh -= momentum.seed_ids.to_a if momentum
        # Plugin joins can produce several rows for one discussion.
        topics =
          scope
            .where(topics: { id: (ids + fresh).uniq })
            .reorder(nil)
            .distinct
            .pluck(
              "topics.id",
              "topics.category_id",
              "topics.user_id",
              Arel.sql(TopicActivity::SQL),
              "topics.highest_post_number",
              "tu.last_read_post_number",
              "tu.last_visited_at",
            )
        exposures = State.read(user.id, "exposures", {})
        negative =
          Feedback
            .where(user_id: user.id, topic_id: topics.map(&:first), affinity: -1)
            .pluck(:topic_id)
            .to_set
        topics.filter_map do |topic_id, category_id, author_id, at, highest, last_read, last_visited|
          row =
            Ranker.row(
              topic_id,
              candidate: candidates[topic_id],
              activity_rank: activity_ranks[topic_id],
              age: TopicActivity.age_days(at, nil),
              read_state: Ranker.read_state(last_read, last_visited, highest),
              exposures: Ranker.repeats(exposures, topic_id),
              negative: negative.include?(topic_id),
              momentum:,
            )
          row&.merge(category_id:, author_id:, outside_recent: latest.exclude?(topic_id))
        end
      end
      private_class_method :ranked
    end
  end
end
