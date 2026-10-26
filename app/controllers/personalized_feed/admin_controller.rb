# frozen_string_literal: true
module PersonalizedFeed
  class AdminController < ::Admin::AdminController
    requires_plugin PLUGIN_NAME
    def page
      render html: "", layout: "application"
    end

    def index
      render json:
               Feed::Metrics.summary.merge(
                 embeddings_available: !!Semantic::Neighbors.available?,
                 health: Discourse.cache.read("pf:health"),
                 ranking_version: Feed::Build::VERSION,
                 topic_activity: Discourse.cache.read(TopicActivity.cache_key),
               )
    end
  end
end
