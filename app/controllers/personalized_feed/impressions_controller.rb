# frozen_string_literal: true

module PersonalizedFeed
  class ImpressionsController < ::ApplicationController
    requires_plugin PLUGIN_NAME
    requires_login
    before_action :ensure_can_use_personalized_feed

    def click
      Impressions::RecordClick.call(
        service_params.deep_merge(params: { topic_id: params[:topic_id] }),
      ) do
        on_success { head :no_content }
        on_failed_contract do |contract|
          render(
            json: failed_json.merge(errors: contract.errors.full_messages),
            status: :bad_request,
          )
        end
        on_failed_policy(:authenticated) { raise Discourse::InvalidAccess }
        on_failure { render json: failed_json, status: :unprocessable_entity }
      end
    end

    private

    def ensure_can_use_personalized_feed
      raise Discourse::NotFound if !PersonalizedFeed.enabled_for?(current_user)
    end
  end
end
