# frozen_string_literal: true

module PersonalizedFeed
  module ListControllerExtension
    def personalized
      raise Discourse::NotFound if !SiteSetting.personalized_feed_enabled
      ensure_logged_in

      list_opts = build_topic_list_options
      list = TopicQuery.new(current_user, list_opts).list_personalized
      list.more_topics_url = construct_url_with(:next, list_opts)
      list.prev_topics_url = construct_url_with(:prev, list_opts)
      respond_with_list(list)
    end
  end
end
