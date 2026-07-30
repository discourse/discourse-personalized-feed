# frozen_string_literal: true

module PersonalizedFeed
  module Feed
    class Build
      MAX_RESULTS = 150
      HOT_POOL_LIMIT = 100

      Result = Struct.new(:topic_ids, :reasons, keyword_init: true)

      def self.call(user, limit: MAX_RESULTS)
        new(user, limit:).call
      end

      def initialize(user, limit:)
        @user = user
        @limit = limit.clamp(1, MAX_RESULTS)
      end

      def call
        weighted_interests =
          if PersonalizedFeed.opted_out?(@user)
            {}
          else
            UserInterests::Summary
              .call(@user)
              .select { |view| view.effective_weight.positive? }
              .index_by(&:id)
          end
        candidate_rows = top_candidates_per_interest(weighted_interests.keys)
        editorial_rows = top_candidates_per_editorial_source
        hot_topic_ids =
          TopicHotScore
            .where(topic_id: TopicScope.eligible_ids)
            .order(score: :desc)
            .limit(HOT_POOL_LIMIT)
            .pluck(:topic_id)

        topic_ids =
          (candidate_rows.map(&:topic_id) + editorial_rows.map(&:topic_id) + hot_topic_ids).uniq
        hot_scores = TopicHotScore.where(topic_id: topic_ids).pluck(:topic_id, :score).to_h
        maximum_hot_score = hot_scores.values.max.to_f
        maximum_hot_score = 1.0 unless maximum_hot_score.positive?
        normalized_hot_scores =
          hot_scores.transform_values { |score| score.to_f / maximum_hot_score }
        contributions = candidate_contributions(candidate_rows, weighted_interests)
        append_editorial_contributions(contributions, editorial_rows)
        rankings = rank_topics(topic_ids, hot_topic_ids, normalized_hot_scores, contributions)
        ranked_ids =
          rankings.keys.sort_by { |topic_id| ranking_sort(rankings.fetch(topic_id)) }.first(@limit)

        Result.new(
          topic_ids: ranked_ids,
          reasons: ranked_ids.to_h { |topic_id| [topic_id, rankings.fetch(topic_id)[:reasons]] },
        )
      end

      private

      # A topic can only enter the feed from an interest's strongest candidates, so request
      # cost stays bounded by the feed size instead of interest count times cache size.
      def top_candidates_per_interest(interest_ids)
        return [] if interest_ids.empty?

        ranked =
          TopicCandidate.select(
            "personalized_feed_topic_candidates.*,
               ROW_NUMBER() OVER (PARTITION BY interest_id ORDER BY score DESC) AS row_rank",
          ).where(interest_id: interest_ids, active: true)

        TopicCandidate
          .from(ranked, "personalized_feed_topic_candidates")
          .where("row_rank <= ?", @limit)
          .order(score: :desc)
          .to_a
      end

      def top_candidates_per_editorial_source
        ranked =
          EditorialSourceTopicCandidate.select(
            "personalized_feed_editorial_source_topic_candidates.*,
               ROW_NUMBER() OVER (PARTITION BY editorial_source_id ORDER BY score DESC) AS row_rank",
          ).where(editorial_source_id: EditorialSource.available.select(:id))

        EditorialSourceTopicCandidate
          .from(ranked, "personalized_feed_editorial_source_topic_candidates")
          .where("row_rank <= ?", @limit)
          .includes(:editorial_source)
          .order(score: :desc)
          .to_a
      end

      def candidate_contributions(candidate_rows, weighted_interests)
        candidate_rows.each_with_object(
          Hash.new { |hash, topic_id| hash[topic_id] = [] },
        ) do |candidate, result|
          interest = weighted_interests.fetch(candidate.interest_id)
          contribution = interest.effective_weight / 100.0 * candidate.score
          next if contribution.zero?

          result[candidate.topic_id] << {
            kind: "interest",
            interest_id: interest.id,
            interest_name: interest.name,
            contribution: contribution.round(4),
          }
        end
      end

      def append_editorial_contributions(contributions, editorial_rows)
        editorial_rows.each do |candidate|
          source = candidate.editorial_source
          contribution = source.weight / 100.0 * candidate.score
          next if contribution.zero?

          contributions[candidate.topic_id] << {
            kind: "editorial",
            interest_name: source.name,
            contribution: contribution.round(4),
          }
        end
      end

      def rank_topics(topic_ids, hot_topic_ids, normalized_hot_scores, contributions)
        hot_blend = SiteSetting.personalized_feed_hot_blend_percent / 100.0
        hot_topic_set = hot_topic_ids.to_set

        topic_ids.to_h do |topic_id|
          interest_reasons =
            contributions.fetch(topic_id, []).sort_by { |reason| -reason[:contribution] }.first(3)
          personalized_score = interest_reasons.map { |reason| reason[:contribution] }.max.to_f
          hot_score = normalized_hot_scores.fetch(topic_id, 0.0)
          score = (hot_blend * hot_score) + ((1.0 - hot_blend) * personalized_score)
          reasons = interest_reasons
          reasons += [{ kind: "hot", contribution: hot_score.round(4) }] if hot_topic_set.include?(
            topic_id,
          )

          [topic_id, { score:, hot_score:, reasons: }]
        end
      end

      def ranking_sort(ranking)
        [-ranking[:score], -ranking[:hot_score]]
      end
    end
  end
end
