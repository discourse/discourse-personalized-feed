# frozen_string_literal: true

module PersonalizedFeed
  module Feed
    class Build
      DEFAULT_LIMIT = 30
      MORE_ADJUSTMENT = 25
      LESS_ADJUSTMENT = 25

      def self.call(user, limit: DEFAULT_LIMIT)
        new(user, limit:).call
      end

      def initialize(user, limit:)
        @user = user
        @limit = limit.clamp(1, 100)
      end

      def call
        interest_views = build_interest_views
        weighted_interests =
          interest_views.select { |view| view.effective_weight.positive? }.index_by(&:id)
        candidate_rows =
          TopicCandidate.where(interest_id: weighted_interests.keys).order(score: :desc).to_a

        candidate_topic_ids = candidate_rows.map(&:topic_id).uniq
        editorial_rows =
          EditorialSourceTopicCandidate
            .joins(:editorial_source)
            .where(personalized_feed_editorial_sources: { enabled: true })
            .includes(:editorial_source)
            .order(score: :desc)
            .to_a
        hot_topic_ids =
          TopicHotScore
            .where(topic_id: TopicScope.eligible_ids)
            .order(score: :desc)
            .limit([@limit * 3, 100].min)
            .pluck(:topic_id)
        topic_ids = (candidate_topic_ids + editorial_rows.map(&:topic_id) + hot_topic_ids).uniq
        hot_scores = TopicHotScore.where(topic_id: topic_ids).pluck(:topic_id, :score).to_h
        maximum_hot_score = hot_scores.values.max.to_f
        maximum_hot_score = 1.0 unless maximum_hot_score.positive?
        normalized_hot_scores =
          hot_scores.transform_values { |score| score.to_f / maximum_hot_score }
        contributions = candidate_contributions(candidate_rows, weighted_interests)
        append_editorial_contributions(contributions, editorial_rows)
        rankings = rank_topics(topic_ids, hot_topic_ids, normalized_hot_scores, contributions)
        ranked_ids =
          rankings
            .keys
            .sort_by { |topic_id| ranking_sort(rankings.fetch(topic_id)) }
            .first(@limit * 3)
        topics = visible_topics(ranked_ids).index_by(&:id)

        items =
          ranked_ids
            .filter_map do |topic_id|
              topic = topics[topic_id]
              next if !topic

              ranking = rankings.fetch(topic_id)
              FeedItem.new(topic:, score: ranking[:score].round(4), reasons: ranking[:reasons])
            end
            .first(@limit)

        FeedResult.new(items:, interests: interest_views)
      end

      private

      def build_interest_views
        interests = Interest.available.order(:name).to_a
        inferred =
          UserInterest.where(user_id: @user.id, interest_id: interests.map(&:id)).index_by(
            &:interest_id
          )
        overrides =
          UserInterestOverride.where(user_id: @user.id, interest_id: interests.map(&:id)).index_by(
            &:interest_id
          )

        interests.map do |interest|
          inferred_weight = inferred[interest.id]&.inferred_weight.to_i
          preference = overrides[interest.id]&.mode || "automatic"

          InterestView.new(
            id: interest.id,
            name: interest.name,
            slug: interest.slug,
            kind: "semantic",
            inferred_weight:,
            effective_weight: effective_weight(inferred_weight, preference),
            preference:,
          )
        end
      end

      def effective_weight(inferred_weight, preference)
        case preference
        when "more"
          inferred_weight + MORE_ADJUSTMENT
        when "less"
          inferred_weight - LESS_ADJUSTMENT
        when "preferred"
          100
        when "muted"
          0
        else
          inferred_weight
        end.clamp(0, 100)
      end

      def candidate_contributions(candidate_rows, weighted_interests)
        candidate_rows.each_with_object(
          Hash.new { |hash, topic_id| hash[topic_id] = [] },
        ) do |candidate, result|
          interest = weighted_interests.fetch(candidate.interest_id)
          contribution = interest.effective_weight / 100.0 * candidate.score
          next if contribution.zero?

          result[candidate.topic_id] << RecommendationReason.new(
            kind: "interest",
            interest_id: interest.id,
            interest_name: interest.name,
            contribution: contribution.round(4),
          )
        end
      end

      def append_editorial_contributions(contributions, editorial_rows)
        editorial_rows.each do |candidate|
          source = candidate.editorial_source
          contribution = source.weight / 100.0 * candidate.score
          next if contribution.zero?

          contributions[candidate.topic_id] << RecommendationReason.new(
            kind: "editorial",
            interest_name: source.name,
            contribution: contribution.round(4),
          )
        end
      end

      def rank_topics(topic_ids, hot_topic_ids, normalized_hot_scores, contributions)
        hot_blend = SiteSetting.personalized_feed_hot_blend_percent / 100.0
        hot_topic_set = hot_topic_ids.to_set

        topic_ids.to_h do |topic_id|
          interest_reasons =
            contributions.fetch(topic_id, []).sort_by { |reason| -reason.contribution }.first(3)
          personalized_score = interest_reasons.map(&:contribution).max.to_f
          hot_score = normalized_hot_scores.fetch(topic_id, 0.0)
          score = (hot_blend * hot_score) + ((1.0 - hot_blend) * personalized_score)
          reasons = interest_reasons
          if hot_topic_set.include?(topic_id)
            reasons =
              reasons + [RecommendationReason.new(kind: "hot", contribution: hot_score.round(4))]
          end

          [topic_id, { score:, hot_score:, reasons: }]
        end
      end

      def ranking_sort(ranking)
        [-ranking[:score], -ranking[:hot_score]]
      end

      def visible_topics(topic_ids)
        return [] if topic_ids.empty?

        topics =
          TopicQuery
            .new(@user, topic_ids:, per_page: [topic_ids.length, 100].min)
            .list_latest
            .topics

        eligible_ids = TopicScope.eligible.where(id: topics.map(&:id)).pluck(:id).to_set
        topics.select { |topic| eligible_ids.include?(topic.id) && @user.guardian.can_see?(topic) }
      end
    end
  end
end
