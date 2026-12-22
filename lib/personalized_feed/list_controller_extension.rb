# frozen_string_literal: true
module PersonalizedFeed
  module ListControllerExtension
    def personalized
      return latest if request.path == "/" && !PersonalizedFeed.enabled_for?(current_user)
      ensure_logged_in
      raise Discourse::NotFound if !PersonalizedFeed.enabled_for?(current_user)
      cursor = Integer(params.fetch(:cursor, 0).to_s, 10, exception: false)
      if !cursor || !cursor.between?(0, Feed::Build::LIMIT) ||
           (cursor.positive? && params[:snapshot].blank?)
        raise Discourse::InvalidParameters.new(:cursor)
      end
      if params[:snapshot].blank?
        RateLimiter.new(current_user, "personalized-feed-build", 60, 1.minute).performed!
      end
      list =
        TopicQuery.new(current_user, build_topic_list_options).list_personalized(
          snapshot: params[:snapshot],
          cursor:,
        )
      respond_with_list(list)
    end
  end
end
