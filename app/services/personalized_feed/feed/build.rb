# frozen_string_literal: true

module PersonalizedFeed
  module Feed
    class Build
      VERSION = 7
      LIMIT = 300
      FRESH_LIMIT = 50
      RECENT_COMPARISON = 10

      def self.call(user, scope: nil)
        model = Retrieval.model_key
        inventory = Prepare.inventory(user, model:)
        Prepare.enqueue(user) if Prepare.refresh_needed?(inventory)
        scope ||= TopicQuery.new(user).personalized_eligible_topics
        prepared = inventory&.dig(:candidates) || []
        evidence = Evidence.new(user, prepared, scope:)
        candidates = evidence.candidates(prepared)
        ids = candidates.filter_map { |id, candidate| id if candidate[:score].positive? }
        rows = ids.present? ? ranked(user, candidates, ids, scope:) : []
        eligible = rows.filter_map { |row| row[:topic_id] if row[:source] == "personalized" }
        yield eligible, inventory, model, evidence if block_given?
        ranked = Ranker.call(rows, limit: LIMIT)
        return ranked if eligible.size >= TopicQuery::DEFAULT_PER_PAGE_COUNT
        (ranked + Popular.call(user, except: ranked.pluck(:topic_id), scope:, candidates:)).first(
          LIMIT,
        )
      end

      def self.ranked(user, candidates, ids, scope:)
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
        # A discussion already used as evidence isn't a new discovery.
        seeds = candidates.values.flat_map { |candidate| candidate[:signals].pluck(:seed_id) }
        fresh -= seeds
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
          candidate = candidates[topic_id]
          age = TopicActivity.age_days(at, nil)
          read_state = Ranker.read_state(last_read, last_visited, highest)
          repeats = Ranker.repeats(exposures, topic_id)
          next if !candidate&.dig(:score).to_f.positive? && negative.include?(topic_id)
          penalty =
            negative.include?(topic_id) ? Fusion::NEGATIVE_WEIGHT : candidate&.dig(:penalty).to_f
          relevance = candidate&.dig(:score).to_f
          signals = candidate&.dig(:signals) || []
          score =
            Ranker.score(
              relevance:,
              strongest: signals.first&.dig(:strength).to_f,
              activity_rank: activity_ranks[topic_id],
              age:,
              read_state:,
              exposures: repeats,
              penalty:,
            )
          {
            topic_id:,
            category_id:,
            author_id:,
            score:,
            read_state:,
            outside_recent: latest.exclude?(topic_id),
            source: relevance.positive? ? "personalized" : "fresh",
            seed_id: signals.first&.dig(:seed_id),
            signals: signals.map { |signal| signal.slice(:seed_id, :kind) },
            archive: age > 365,
          }
        end
      end
      private_class_method :ranked
    end
  end
end
