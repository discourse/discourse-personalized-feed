# frozen_string_literal: true
module PersonalizedFeed
  class AdminController < ::Admin::AdminController
    requires_plugin PLUGIN_NAME
    def page
      render html: "", layout: "application"
    end

    def index
      events = Event.where("created_at >= ?", 7.days.ago)
      render json: {
               embeddings_available: !!Semantic::Neighbors.available?,
               sessions: Session.where("created_at >= ?", 7.days.ago).count,
               health: Discourse.cache.read("pf:health"),
               served: events.count,
               exposed: events.where.not(exposed_at: nil).count,
               opened: events.where.not(opened_at: nil).count,
               users: events.distinct.count(:user_id),
               ranking_version: Feed::Build::VERSION,
             }
    end
  end
end
