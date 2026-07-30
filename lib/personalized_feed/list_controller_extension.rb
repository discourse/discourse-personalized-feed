# frozen_string_literal: true

module PersonalizedFeed
  module ListControllerExtension
    def personalized
      raise Discourse::NotFound if !SiteSetting.personalized_feed_enabled
      ensure_logged_in
      raise Discourse::NotFound if !PersonalizedFeed.enabled_for?(current_user)

      list_opts = build_topic_list_options
      list = TopicQuery.new(current_user, list_opts).list_personalized
      list.more_topics_url = construct_url_with(:next, list_opts)
      list.prev_topics_url = construct_url_with(:prev, list_opts)
      PersonalizedFeed::Impressions::Record.call(
        user: current_user,
        topics: list.topics,
        offset: [list_opts[:page].to_i, 0].max * list.per_page.to_i,
      )
      respond_with_list(list)
    end
  end
end
