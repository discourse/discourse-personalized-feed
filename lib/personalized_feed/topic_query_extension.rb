# frozen_string_literal: true
module PersonalizedFeed
  module TopicQueryExtension
    def list_personalized(snapshot: nil, cursor: 0)
      snapshot = Feed::Snapshot.fetch(@user, snapshot)
      rows = snapshot[:rows]
      remaining = rows.drop(cursor)
      hidden = Feedback.where(user_id: @user.id, dismissed: true).select(:topic_id)
      # Filter BEFORE selecting a page. Keep the cursor in the immutable ranking
      # so permission/mute changes cannot cause earlier rows to be repeated.
      scope =
        default_results(
          page: 0,
          per_page: per_page_setting,
          limit: false,
          topic_ids: remaining.map { |r| r[:topic_id] },
        ).where(id: TopicScope.eligible_ids).where.not(id: hidden)
      topics = remove_muted(scope, @user, @options).index_by(&:id)
      selected = []
      scanned = cursor
      remaining.each do |row|
        scanned += 1
        topic = topics[row[:topic_id]]
        next unless topic
        topic.personalized_reasons = [{ kind: row[:source] }]
        topic.personalized_snapshot = snapshot[:token]
        selected << topic
        break if selected.length >= per_page_setting
      end
      list = create_list(:personalized, { unordered: true }, selected)
      list.more_topics_url =
        "/personalized.json?snapshot=#{snapshot[:token]}&cursor=#{scanned}" if scanned < rows.length
      now = Time.current
      events =
        selected.map do |topic|
          position = rows.index { |row| row[:topic_id] == topic.id }
          {
            user_id: @user.id,
            topic_id: topic.id,
            snapshot_id: snapshot[:token],
            position:,
            source: rows[position][:source],
            ranking_version: snapshot[:version],
            created_at: now,
          }
        end
      Event.insert_all(events, unique_by: "idx_pf_events_unique") if events.present?
      list
    end
  end
end
