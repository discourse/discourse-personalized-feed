# frozen_string_literal: true

module PersonalizedFeed
  class PreferencesController < ::ApplicationController
    requires_plugin PLUGIN_NAME
    requires_login

    def index
      render json: {
               interests:
                 serialize_data(UserInterests::Summary.call(current_user), InterestViewSerializer),
             }
    end

    def update
      UserInterests::UpdateOverride.call(
        service_params.deep_merge(
          params: {
            interest_id: params[:interest_id],
            mode: params[:mode],
          },
        ),
      ) do
        on_success { render json: success_json.merge(mode: params[:mode]) }
        on_failed_contract do |contract|
          render(
            json: failed_json.merge(errors: contract.errors.full_messages),
            status: :bad_request,
          )
        end
        on_failed_policy(:authenticated) { raise Discourse::InvalidAccess }
        on_model_not_found(:interest) { raise Discourse::NotFound }
        on_failure { render json: failed_json, status: :unprocessable_entity }
      end
    end
  end
end
