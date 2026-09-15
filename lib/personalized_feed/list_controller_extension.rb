# frozen_string_literal: true
module PersonalizedFeed
  module ListControllerExtension
    def personalized
      return latest if request.path == "/" && !PersonalizedFeed.enabled_for?(current_user)
      ensure_logged_in
      raise Discourse::NotFound if !PersonalizedFeed.enabled_for?(current_user)
      cursor = params[:cursor].to_i
      raise Discourse::InvalidParameters.new(:cursor) if cursor < 0 || cursor > Feed::Build::LIMIT
      list =
        TopicQuery.new(current_user, build_topic_list_options).list_personalized(
          snapshot: params[:snapshot],
          cursor:,
        )
      respond_with_list(list)
    end
  end
end
