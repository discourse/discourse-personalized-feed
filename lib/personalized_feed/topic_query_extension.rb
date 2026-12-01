# frozen_string_literal: true
module PersonalizedFeed
  module TopicQueryExtension
    def personalized_eligible_topics(topic_ids = nil)
      hidden = Feedback.where(user_id: @user.id, dismissed: true).select(:topic_id)
      scope =
        PersonalizedFeed::TopicScope
          .eligible(
            default_results(
              page: 0,
              per_page: per_page_setting,
              limit: false,
              topic_ids: topic_ids,
            ),
          )
          .where.not(id: hidden)
      remove_muted(scope, @user, @options)
    end

    def list_personalized(snapshot: nil, cursor: 0)
      fresh_visit = snapshot.blank?
      snapshot = Feed::Snapshot.fetch(@user, snapshot)
      rows = snapshot[:rows]
      remaining = rows.drop(cursor)
      candidate_ids = fresh_visit && cursor.zero? ? snapshot[:personalized_candidate_ids] : []
      # Filter BEFORE selecting a page. Keep the cursor in the immutable ranking
      # so permission/mute changes cannot cause earlier rows to be repeated.
      scope = personalized_eligible_topics((rows.map { |row| row[:topic_id] } + candidate_ids).uniq)
      eligible_activity = scope.reorder(nil).pluck("topics.id", Arel.sql(TopicActivity::SQL)).to_h
      recent_ids = eligible_activity.filter_map { |id, at| id if at >= 365.days.ago }.to_set
      # Count the whole snapshot, so page two cannot unlock archive results merely
      # because the first page already consumed the recent topics. Popular fill is
      # not counted: it must never displace a reader's own archive matches.
      snapshot_recent_count =
        rows.count do |row|
          recent_ids.include?(row[:topic_id]) && Feed::Popular::SOURCES.exclude?(row[:source])
        end
      eligible_ids =
        if snapshot_recent_count >= per_page_setting
          recent_ids
        else
          eligible_activity.keys.to_set
        end
      selected = []
      scanned = cursor
      remaining.each do |row|
        scanned += 1
        next if eligible_ids.exclude?(row[:topic_id])
        selected << row
        break if selected.length >= per_page_setting
      end
      topics = scope.where(topics: { id: selected.map { |row| row[:topic_id] } }).index_by(&:id)
      page =
        selected.filter_map do |row|
          topic = topics[row[:topic_id]]
          next unless topic
          topic.personalized_reasons = [{ kind: row[:source] }]
          topic.personalized_snapshot = snapshot[:token]
          topic
        end
      list = create_list(:personalized, { unordered: true }, page)
      if rows.drop(scanned).any? { |row| eligible_ids.include?(row[:topic_id]) }
        list.more_topics_url = "/personalized.json?snapshot=#{snapshot[:token]}&cursor=#{scanned}"
      end
      Feed::Snapshot.issue(@user.id, snapshot[:token], page.map(&:id))
      if fresh_visit && cursor.zero?
        age_counts =
          page.map { |topic| TopicActivity.counter(eligible_activity.fetch(topic.id)) }.tally
        eligible_visits = candidate_ids.any? { |topic_id| eligible_ids.include?(topic_id) } ? 1 : 0
        personalized_topics =
          selected.count do |row|
            Feed::Metrics::METHODS.include?(row[:source]) && topics.key?(row[:topic_id])
          end
        Feed::Metrics.record(
          @user.id,
          measured_visits: 1,
          eligible_personalized_visits: eligible_visits,
          personalized_first_page_topics: personalized_topics,
          first_page_topics: page.length,
          freshness_measured_visits: 1,
          **age_counts,
          **Feed::Metrics.method_counts(
            snapshot[:method],
            visits: 1,
            eligible_visits: eligible_visits,
            empty_visits: page.empty? ? 1 : 0,
            first_page_topics: page.length,
            personalized_topics: personalized_topics,
          ),
        )
      end
      list
    end
  end
end
