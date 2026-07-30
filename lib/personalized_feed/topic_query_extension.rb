# frozen_string_literal: true

module PersonalizedFeed
  module TopicQueryExtension
    def list_personalized
      result = PersonalizedFeed::Feed::Build.call(@user)
      page = [@options[:page].to_i, 0].max
      page_ids = result.topic_ids.drop(page * per_page_setting).first(per_page_setting)
      return create_list(:personalized, { unordered: true }, Topic.none) if page_ids.empty?

      scope =
        default_results(page: 0, per_page: page_ids.length, topic_ids: page_ids).where(
          id: PersonalizedFeed::TopicScope.eligible_ids,
        )
      topics_by_id = remove_muted(scope, @user, @options).index_by(&:id)
      topics = page_ids.filter_map { |topic_id| topics_by_id[topic_id] }

      list = create_list(:personalized, { unordered: true }, topics)
      list.topics.each { |topic| topic.personalized_reasons = result.reasons[topic.id] }
      list
    end
  end
end
