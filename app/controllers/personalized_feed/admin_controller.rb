# frozen_string_literal: true
module PersonalizedFeed
  class AdminController < ::Admin::AdminController
    requires_plugin PLUGIN_NAME
    def page
      render html: "", layout: "application"
    end

    def index
      days = Integer(params.fetch(:days, 7).to_s, 10, exception: false)
      render json:
               Feed::Metrics.summary(period: days).merge(
                 embeddings_available: !!Semantic::Neighbors.available?,
                 health: Discourse.cache.read("pf:health"),
                 ranking_version: Feed::Build::VERSION,
                 topic_activity: Discourse.cache.read(TopicActivity.cache_key),
                 momentum: Feed::TopicWindow.summary,
               )
    end
  end
end
