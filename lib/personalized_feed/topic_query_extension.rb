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
      # A feed is never a muted-topic view. Query parameters used by other
      # topic lists must not turn off their normal mute filters here.
      PersonalizedFeed::TopicScope.without_ignored_authors(remove_muted(scope, @user, {}), @user)
    end

    def list_personalized(snapshot: nil, cursor: 0)
      started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
      fresh_visit = snapshot.blank?
      base = personalized_eligible_topics
      # A fresh ranking has already loaded the current seed permissions,
      # titles and tag visibility. Keep that check local to this request.
      evidence = nil
      snapshot = Feed::Snapshot.fetch(@user, snapshot, scope: base) { |current| evidence = current }
      rows = snapshot[:rows]
      evidence ||= Feed::Evidence.new(@user, rows, scope: base)
      rows.each do |row|
        row[:signals] = evidence.valid_signals(row) if row[:source] == "personalized"
      end
      remaining = rows.drop(cursor)
      candidate_ids = fresh_visit && cursor.zero? ? snapshot[:personalized_candidate_ids] : []
      # Filter BEFORE selecting a page. Keep the cursor in the immutable ranking
      # so permission/mute changes cannot cause earlier rows to be repeated.
      scope = base.where(topics: { id: (rows.map { |row| row[:topic_id] } + candidate_ids).uniq })
      eligible_activity = scope.reorder(nil).pluck("topics.id", Arel.sql(TopicActivity::SQL)).to_h
      rows.each do |row|
        if row[:source] == "personalized" && row[:signals].empty?
          eligible_activity.delete(row[:topic_id])
        end
      end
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
          topic.personalized_reasons = [evidence.reason(row)]
          topic.personalized_snapshot = snapshot[:token]
          topic
        end
      list = create_list(:personalized, { unordered: true }, page)
      if rows.drop(scanned).any? { |row| eligible_ids.include?(row[:topic_id]) }
        list.more_topics_url = "/personalized.json?snapshot=#{snapshot[:token]}&cursor=#{scanned}"
      end
      first_page = fresh_visit && cursor.zero?
      Feed::Snapshot.issue(@user.id, snapshot, page.map(&:id), first_page:)
      if first_page
        delivered = selected.select { |row| topics.key?(row[:topic_id]) }
        list.personalized_feed_status = snapshot[:status]
        if snapshot[:status][:preparation_status] == "ready" &&
             delivered.none? { |row| row[:source] == "personalized" }
          snapshot[:status][:preparation_status] = "no_matches"
        end
        Feed::Delivery.record(
          @user.id,
          snapshot,
          eligible_ids,
          delivered,
          topics,
          eligible_activity,
          Process.clock_gettime(Process::CLOCK_MONOTONIC) - started,
        )
      end
      list
    end
  end
end
