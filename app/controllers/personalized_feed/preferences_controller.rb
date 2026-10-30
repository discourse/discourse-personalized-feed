# frozen_string_literal: true
module PersonalizedFeed
  class PreferencesController < ::ApplicationController
    requires_plugin PLUGIN_NAME
    requires_login
    before_action :ensure_feed_access

    def index
      excluded_ids = Feedback.where(user_id: current_user.id, excluded_seed: true).pluck(:topic_id)
      seeds = PersonalizedFeed.opted_out?(current_user) ? [] : Activity::Seeds.call(current_user)
      topics =
        TopicScope
          .eligible
          .where(id: seeds.map { |s| s[:topic_id] } + excluded_ids)
          .secured(guardian)
          .pluck(:id, :title)
      render json:
               Feed::Status.call(current_user).merge(
                 {
                   personalization_disabled: PersonalizedFeed.opted_out?(current_user),
                   seeds:
                     topics.map do |id, title|
                       { id:, title:, excluded: excluded_ids.include?(id) }
                     end,
                   embeddings_available: !!Semantic::Neighbors.available?,
                 },
               )
    end

    def status
      render json:
               Feed::Status.call(current_user).merge(
                 personalization_disabled: PersonalizedFeed.opted_out?(current_user),
               )
    end

    def prepare
      RateLimiter.new(current_user, "personalized-feed-prepare", 2, 1.minute).performed!
      State.activate(current_user)
      unless PersonalizedFeed.opted_out?(current_user)
        Feed::Scheduler.request(current_user, explicit_retry: true)
      end
      head :no_content
    end

    def update_opt_out
      disabled = params.require(:disabled)
      if [true, false, "true", "false"].exclude?(disabled)
        raise Discourse::InvalidParameters.new(:disabled)
      end
      disabled = disabled == true || disabled == "true"
      User.transaction do
        user = User.lock.find(current_user.id)
        user.custom_fields[PersonalizedFeed::OPTED_OUT_FIELD] = disabled
        user.save_custom_fields
        State.invalidate(user.id, opted_out: disabled)
      end
      Feed::Prepare.enqueue(current_user) unless disabled
      render json: success_json
    end

    private

    def ensure_feed_access
      raise Discourse::NotFound if !PersonalizedFeed.enabled_for?(current_user)
    end
  end
end
