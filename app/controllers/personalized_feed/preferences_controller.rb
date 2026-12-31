# frozen_string_literal: true
module PersonalizedFeed
  class PreferencesController < ::ApplicationController
    requires_plugin PLUGIN_NAME
    requires_login
    before_action :ensure_feed_access

    def index
      offset = Integer(params.fetch(:offset, 0).to_s, 10, exception: false)
      raise Discourse::InvalidParameters.new(:offset) unless offset && offset.between?(0, 2**31 - 1)
      render json: Feed::Preferences.call(current_user, offset:)
    end

    def interests
      # The endpoint already requires login. Honor the search permission where core exposes it.
      raise Discourse::InvalidAccess if guardian.respond_to?(:can_search?) && !guardian.can_search?
      term = params[:q]
      if !term.is_a?(String) || term.include?("\u0000") ||
           !term.strip.length.between?(SiteSetting.min_search_term_length, 100)
        raise Discourse::InvalidParameters.new(:q)
      end
      RateLimiter.new(current_user, "personalized-feed-interests", 30, 1.minute).performed!
      render json: { topics: Feed::Preferences.search(current_user, term.strip) }
    rescue ActiveRecord::QueryCanceled
      render json: failed_json, status: :service_unavailable
    end

    def status
      render json: Feed::Status.call(current_user)
    end

    def prepare
      RateLimiter.new(current_user, "personalized-feed-prepare", 2, 1.minute).performed!
      State.enable_processing(current_user)
      Feed::Scheduler.request(current_user, explicit_retry: true)
      head :no_content
    end

    private

    def ensure_feed_access
      raise Discourse::NotFound if !PersonalizedFeed.enabled_for?(current_user)
    end
  end
end
