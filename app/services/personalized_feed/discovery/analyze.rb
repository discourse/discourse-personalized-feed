# frozen_string_literal: true

module PersonalizedFeed
  module Discovery
    class Analyze
      def self.call
        new.call
      end

      def call
        candidates = candidate_rows
        selected = select_candidates(candidates)
        analyzed_at = Time.current

        InterestProposal.transaction do
          selected.each { |candidate| persist(candidate, analyzed_at) }
        end

        selected.length
      end

      private

      def candidate_rows
        DB.query(
          <<~SQL,
            WITH eligible_topics AS (
              SELECT topics.id,
                     topics.category_id,
                     topics.user_id,
                     topics.bumped_at,
                     (GREATEST(topics.views, 1) + topics.posts_count * 3 + topics.like_count * 3)::float AS activity
              FROM topics
              WHERE topics.id IN (#{TopicScope.eligible_ids.to_sql})
                AND topics.bumped_at >= :since
            ), sources AS (
              SELECT 0 AS source_type,
                     categories.id::text AS source_key,
                     categories.name,
                     eligible_topics.id AS topic_id,
                     eligible_topics.user_id,
                     eligible_topics.bumped_at,
                     eligible_topics.activity
              FROM eligible_topics
              JOIN categories ON categories.id = eligible_topics.category_id

              UNION ALL

              SELECT 1 AS source_type,
                     tags.id::text AS source_key,
                     tags.name,
                     eligible_topics.id AS topic_id,
                     eligible_topics.user_id,
                     eligible_topics.bumped_at,
                     eligible_topics.activity
              FROM eligible_topics
              JOIN topic_tags ON topic_tags.topic_id = eligible_topics.id
              JOIN tags ON tags.id = topic_tags.tag_id
            )
            SELECT source_type,
                   source_key,
                   name,
                   COUNT(DISTINCT topic_id)::integer AS topic_count,
                   COUNT(DISTINCT user_id)::integer AS user_count,
                   SUM(activity)::float AS activity_score,
                   SUM(activity) FILTER (WHERE bumped_at < :midpoint)::float AS earlier_score,
                   SUM(activity) FILTER (WHERE bumped_at >= :midpoint)::float AS recent_score,
                   ARRAY_AGG(topic_id ORDER BY activity DESC) AS topic_ids,
                   ARRAY_AGG(activity ORDER BY activity DESC) AS topic_scores
            FROM sources
            GROUP BY source_type, source_key, name
            HAVING COUNT(DISTINCT topic_id) >= :minimum_topics
               AND COUNT(DISTINCT user_id) >= :minimum_users
            ORDER BY activity_score DESC
          SQL
          since: lookback_days.days.ago,
          midpoint: (lookback_days / 2.0).days.ago,
          minimum_topics: SiteSetting.personalized_feed_discovery_min_topics,
          minimum_users: SiteSetting.personalized_feed_discovery_min_users,
        )
      end

      def select_candidates(candidates)
        excluded_sources =
          InterestProposal.where.not(status: :pending).pluck(:source_type, :source_key).to_set
        total_activity = candidates.sum { |candidate| candidate.activity_score.to_f }
        claimed_topic_ids = Set.new

        candidates
          .filter_map do |candidate|
            source_key = [candidate.source_type, candidate.source_key]
            next if excluded_sources.include?(source_key)

            topic_ids = candidate.topic_ids.map(&:to_i)
            unique_ratio = (topic_ids - claimed_topic_ids.to_a).length.to_f / topic_ids.length
            next if unique_ratio < 0.25

            claimed_topic_ids.merge(topic_ids)
            coverage =
              total_activity.positive? ? candidate.activity_score.to_f / total_activity : 0.0
            earlier = candidate.earlier_score.to_f
            recent = candidate.recent_score.to_f
            stability =
              if earlier.positive? && recent.positive?
                [earlier, recent].min / [earlier, recent].max
              else
                0.0
              end
            candidate.to_h.symbolize_keys.merge(coverage:, stability:)
          end
          .first(SiteSetting.personalized_feed_discovery_proposal_limit)
      end

      def persist(candidate, analyzed_at)
        proposal =
          InterestProposal.find_or_initialize_by(
            source_type: candidate[:source_type],
            source_key: candidate[:source_key],
          )
        return if proposal.persisted? && !proposal.pending?

        proposal.update!(
          name: candidate[:name],
          slug: Slug.for(candidate[:name], "interest"),
          query: candidate[:name],
          status: :pending,
          topic_count: candidate[:topic_count],
          user_count: candidate[:user_count],
          activity_score: candidate[:activity_score],
          coverage: candidate[:coverage],
          stability: candidate[:stability],
          analyzed_at:,
        )
        proposal.proposal_topics.delete_all
        rows =
          candidate[:topic_ids]
            .first(5)
            .each_with_index
            .map do |topic_id, index|
              {
                interest_proposal_id: proposal.id,
                topic_id:,
                rank: index + 1,
                score: candidate[:topic_scores][index].to_f,
                created_at: analyzed_at,
                updated_at: analyzed_at,
              }
            end
        InterestProposalTopic.insert_all!(rows)
      end

      def lookback_days
        SiteSetting.personalized_feed_discovery_lookback_days
      end
    end
  end
end
