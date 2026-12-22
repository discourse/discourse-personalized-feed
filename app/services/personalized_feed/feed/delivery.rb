# frozen_string_literal: true

module PersonalizedFeed
  module Feed
    class Delivery
      AGE_COUNTERS =
        TopicActivity::AGE_COUNTERS
          .zip(%i[recent_first_page mid_age_first_page older_first_page archive_first_page])
          .to_h
          .freeze

      # Keep just the aggregate labels needed to credit subsequent reads.
      # A position is the server-delivered slot after filtering, on page one only.
      def self.groups_for(row, position: nil)
        groups = [row.fetch(:source)]
        if position
          groups << Metrics::POSITION_GROUPS.find { |range, _| range.cover?(position) }.last
          groups << case row[:quiet]
          when true
            "quiet_topics"
          when false
            "active_topics"
          else
            "unmeasured_topics"
          end
        end
        return groups unless row[:source] == "personalized"

        if row[:read_state] == "unseen"
          groups << (row[:outside_recent] ? "other_discovery" : "recent_discovery")
        end
        if position
          kinds = row.fetch(:signals).pluck(:kind).uniq
          groups << "#{kinds.size > 1 ? "combined" : kinds.first}_topics"
        end
        groups
      end

      def self.record(user_id, snapshot, eligible_ids, rows, topics, activity, elapsed)
        status = snapshot.fetch(:status)
        counts = Hash.new(0)
        counts[:visits] = counts[:measured_visits] = counts[:freshness_measured_visits] = 1
        counts[:"#{status[:preparation_status]}_visits"] = 1
        counts[:empty_first_pages] = 1 if rows.empty?
        if rows.present? && rows.all? { |row| Popular::SOURCES.include?(row[:source]) }
          counts[:fill_only_visits] = 1
        end
        if status[:prepared_at] && status[:prepared_at] <= Prepare::REFRESH_AFTER.ago.to_i
          counts[:stale_visits] = 1
        end
        if snapshot[:personalized_candidate_ids].any? { |id| eligible_ids.include?(id) }
          counts[:eligible_personalized_visits] = 1
        end
        counts[:first_page_topics] = rows.size
        counts[:momentum_visits] = 1 if rows.any? { |row| !row[:quiet].nil? }
        categories = Set.new
        rows.each_with_index do |row, index|
          id = row[:topic_id]
          age = TopicActivity.counter(activity.fetch(id))
          counts[age] += 1
          counts[AGE_COUNTERS.fetch(age)] += 1
          counts[:"#{row[:source]}_first_page"] += 1
          next unless row[:source] == "personalized"
          counts[:personalized_first_page_topics] += 1
          if index < 5
            counts[:"#{row[:read_state]}_first_five"] += 1
            categories << topics.fetch(id).category_id
          end
        end
        counts[:first_five_categories] = categories.size
        Metrics.record(user_id, counts.merge(Metrics.duration(:build, elapsed)), rows)
      end
    end
  end
end
