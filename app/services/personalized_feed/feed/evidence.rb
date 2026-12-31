# frozen_string_literal: true

module PersonalizedFeed
  module Feed
    # Pools live for two weeks and a page can be opened well after ranking.
    # Resolve seed permissions and tag visibility again at both boundaries.
    class Evidence
      def initialize(user, rows, scope:)
        seed_ids =
          rows
            .flat_map { |row| [row[:penalty_seed_id], *row[:signals]&.pluck(:seed_id)] }
            .compact
            .uniq
        @seeds = {}
        return if seed_ids.empty?

        feedback = Feedback.where(user_id: user.id, topic_id: seed_ids)
        @negative = feedback.where(affinity: -1).pluck(:topic_id).to_set
        @seeds =
          scope
            .where(topics: { id: seed_ids })
            .where.not(topics: { id: feedback.where(excluded_seed: true).select(:topic_id) })
            .reorder(nil)
            .pluck("topics.id", "topics.category_id", "topics.title")
            .index_by(&:first)

        category_ids = related_ids(rows, "category")
        @categories =
          Topic.where(id: category_ids).pluck(:id, :category_id).to_h if category_ids.any?
        tag_ids = related_ids(rows, "tag")
        @tags = RelatedTopics.visible_tags(user, tag_ids + @seeds.keys) if tag_ids.any?
      end

      def candidates(rows)
        rows.to_h do |row|
          id = row[:topic_id]
          signals = valid_signals(row)
          penalty_id = row[:penalty_seed_id]
          penalty = 0.0
          if @seeds.key?(penalty_id) && @negative.include?(penalty_id) &&
               related?(id, penalty_id, row[:penalty_kind])
            penalty = row[:penalty]
          end
          [id, { score: Fusion.score(signals), signals:, penalty: }]
        end
      end

      def valid_signals(row)
        Array(row[:signals]).select do |signal|
          seed_id = signal[:seed_id]
          next false unless @seeds.key?(seed_id) && !@negative.include?(seed_id)
          related?(row[:topic_id], seed_id, signal[:kind])
        end
      end

      def reason(row)
        signal = row[:signals]&.first
        return { kind: row[:source] } unless signal
        { kind: signal[:kind], seed_title: @seeds.fetch(signal[:seed_id]).last }
      end

      private

      def related?(topic_id, seed_id, kind)
        case kind
        when "category"
          @categories[topic_id] == @seeds[seed_id][1] &&
            @categories[topic_id] != SiteSetting.uncategorized_category_id
        when "tag"
          @tags[seed_id] && @tags[topic_id]&.intersect?(@tags[seed_id])
        when "semantic", "collaborative", "participants"
          true
        end
      end

      def related_ids(rows, kind)
        rows.filter_map do |row|
          if row[:penalty_kind] == kind || row[:signals]&.any? { |signal| signal[:kind] == kind }
            row[:topic_id]
          end
        end
      end
    end
  end
end
