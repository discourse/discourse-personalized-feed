# frozen_string_literal: true
module PersonalizedFeed
  module TopicQueryExtension
    def list_personalized(snapshot: nil, cursor: 0)
      fresh_visit = snapshot.blank?
      snapshot = Feed::Snapshot.fetch(@user, snapshot)
      rows = snapshot[:rows]
      remaining = rows.drop(cursor)
      candidate_ids = fresh_visit && cursor.zero? ? snapshot[:personalized_candidate_ids] : []
      hidden = Feedback.where(user_id: @user.id, dismissed: true).select(:topic_id)
      # Filter BEFORE selecting a page. Keep the cursor in the immutable ranking
      # so permission/mute changes cannot cause earlier rows to be repeated.
      scope =
        PersonalizedFeed::TopicScope
          .eligible(
            default_results(
              page: 0,
              per_page: per_page_setting,
              limit: false,
              topic_ids: (remaining.map { |r| r[:topic_id] } + candidate_ids).uniq,
            ),
          )
          .where.not(id: hidden)
      scope = remove_muted(scope, @user, @options)
      eligible_ids = scope.reorder(nil).pluck("topics.id").to_set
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
      list.more_topics_url =
        "/personalized.json?snapshot=#{snapshot[:token]}&cursor=#{scanned}" if scanned < rows.length
      Feed::Snapshot.issue(@user.id, snapshot[:token], page.map(&:id))
      if fresh_visit && cursor.zero?
        Feed::Metrics.record(
          @user.id,
          measured_visits: 1,
          eligible_personalized_visits:
            candidate_ids.any? { |topic_id| eligible_ids.include?(topic_id) } ? 1 : 0,
          personalized_first_page_topics:
            selected.count { |row| row[:source] == "semantic" && topics.key?(row[:topic_id]) },
          first_page_topics: page.length,
        )
      end
      list
    end
  end
end
