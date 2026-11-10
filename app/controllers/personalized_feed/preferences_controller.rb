# frozen_string_literal: true
module PersonalizedFeed
  class PreferencesController < ::ApplicationController
    requires_plugin PLUGIN_NAME
    requires_login
    before_action :ensure_feed_access

    def index
      excluded_ids = Feedback.where(user_id: current_user.id, excluded_seed: true).pluck(:topic_id)
      seeds = Activity::Seeds.call(current_user)
      topics =
        TopicScope
          .eligible
          .where(id: seeds.map { |s| s[:topic_id] } + excluded_ids)
          .secured(guardian)
          .pluck(:id, :title)
      render json:
               Feed::Status.call(current_user).merge(
                 {
                   seeds:
                     topics.map do |id, title|
                       { id:, title:, excluded: excluded_ids.include?(id) }
                     end,
                   embeddings_available: !!Semantic::Neighbors.available?,
                 },
               )
    end

    def update
      RateLimiter.new(current_user, "personalized-feed-method", 20, 1.minute).performed!
      Feed::Source.select(current_user, params.require(:method))
      render json: Feed::Status.call(current_user)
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
