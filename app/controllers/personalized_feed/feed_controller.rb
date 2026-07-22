# frozen_string_literal: true

module PersonalizedFeed
  class FeedController < ::ApplicationController
    requires_plugin PLUGIN_NAME
    requires_login

    def index
      result = Feed::Build.call(current_user)

      render json: {
               feed_items:
                 ActiveModel::ArraySerializer.new(
                   result.items,
                   each_serializer: FeedItemSerializer,
                   scope: guardian,
                 ).as_json,
               interests:
                 ActiveModel::ArraySerializer.new(
                   result.interests,
                   each_serializer: InterestViewSerializer,
                   scope: guardian,
                 ).as_json,
             }
    end
  end
end
