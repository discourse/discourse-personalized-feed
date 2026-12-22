# frozen_string_literal: true
module PersonalizedFeed
  class InteractionsController < ::ApplicationController
    requires_plugin PLUGIN_NAME
    requires_login
    before_action :ensure_feed_access

    def events
      events = params.require(:events)
      if !events.is_a?(Array) || events.length > 50 ||
           events.any? { |e| !e.is_a?(ActionController::Parameters) }
        raise Discourse::InvalidParameters.new(:events)
      end
      RateLimiter.new(current_user, "personalized-feed-events", 60, 1.minute).performed!
      issued_events =
        events.select do |event|
          %w[exposed opened].include?(event[:kind]) && event[:snapshot].is_a?(String) &&
            event[:snapshot].match?(/\A[0-9a-f]{32}\z/) &&
            event[:topic_id].to_s.match?(/\A[1-9][0-9]*\z/)
        end
      Feed::Snapshot.events(current_user.id, issued_events)
      head :no_content
    end

    def feedback
      topic = TopicScope.eligible.find(params[:topic_id])
      guardian.ensure_can_see!(topic)
      mode = params.require(:mode)
      if %w[dismiss undo exclude_seed restore_seed more less automatic].exclude?(mode)
        raise Discourse::InvalidParameters.new(:mode)
      end
      RateLimiter.new(current_user, "personalized-feed-feedback", 30, 1.minute).performed!
      changed =
        User.transaction do
          User.lock.find(current_user.id)
          feedback = Feedback.find_or_initialize_by(user_id: current_user.id, topic_id: topic.id)
          case mode
          when "dismiss"
            feedback.dismissed = true
          when "undo"
            feedback.dismissed = false
          when "exclude_seed"
            feedback.excluded_seed = true
          when "restore_seed"
            feedback.excluded_seed = false
          when "more"
            feedback.affinity = 1
          when "less"
            feedback.affinity = -1
          when "automatic"
            feedback.affinity = 0
          end
          next false unless feedback.has_changes_to_save?
          if feedback.neutral?
            next false if feedback.new_record?
            feedback.destroy!
          else
            feedback.save!
          end
          Feed::Snapshot.invalidate(current_user.id, new_interest: mode == "more")
          true
        end
      if changed
        Feed::Metrics.record(current_user.id, "feedback_#{mode}": 1)
        Feed::Scheduler.after_feedback(current_user)
      end
      render json: success_json
    end

    private

    def ensure_feed_access
      raise Discourse::NotFound if !PersonalizedFeed.enabled_for?(current_user)
    end
  end
end
