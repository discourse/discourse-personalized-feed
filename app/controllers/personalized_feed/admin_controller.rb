# frozen_string_literal: true

module PersonalizedFeed
  class AdminController < ::Admin::AdminController
    requires_plugin PLUGIN_NAME

    def page
      render html: "", layout: "application"
    end

    def index
      render json: dashboard_json
    end

    def analyze
      run_service(Admin::AnalyzeInterests, params: {})
    end

    def create_interest
      run_service(Admin::CreateInterest, params: interest_params)
    end

    def update_interest
      run_service(
        Admin::UpdateInterest,
        params: interest_params.merge(interest_id: params[:interest_id]),
      )
    end

    def destroy_interest
      run_service(
        Admin::DestroyInterest,
        params: {
          interest_id: params[:interest_id],
        },
        no_content: true,
      )
    end

    def review_proposal
      run_service(
        Admin::ReviewProposal,
        params: {
          proposal_id: params[:proposal_id],
          action_name: params[:action_name],
          name: params[:name],
          query: params[:query],
          interest_id: params[:interest_id],
        },
      )
    end

    def upsert_editorial_source
      run_service(
        Admin::UpsertEditorialSource,
        params: {
          editorial_source_id: params[:editorial_source_id],
          name: params[:name],
          kind: params[:kind],
          group_id: params[:group_id],
          weight: params[:weight],
          enabled: params[:enabled],
        },
      )
    end

    def destroy_editorial_source
      run_service(
        Admin::DestroyEditorialSource,
        params: {
          editorial_source_id: params[:editorial_source_id],
        },
        no_content: true,
      )
    end

    private

    def interest_params
      { name: params[:name], query: params[:query], status: params[:status] }
    end

    def run_service(service, params:, no_content: false)
      service.call(service_params.deep_merge(params:)) do
        on_success { no_content ? head(:no_content) : render(json: dashboard_json) }
        on_failed_contract do |contract|
          render json: failed_json.merge(errors: contract.errors.full_messages),
                 status: :bad_request
        end
        on_model_not_found { raise Discourse::NotFound }
        on_failed_policy { raise Discourse::InvalidAccess }
        on_failure { render json: failed_json, status: :unprocessable_entity }
      end
    end

    def dashboard_json
      {
        interests:
          Interest
            .includes(:terms, :topic_candidates)
            .order(:name)
            .map do |interest|
              {
                id: interest.id,
                name: interest.name,
                slug: interest.slug,
                query: interest.query,
                status: interest.status,
                terms: interest.terms.sort_by(&:query).map(&:query),
                candidate_count: interest.topic_candidates.size,
              }
            end,
        proposals:
          InterestProposal
            .pending
            .includes(proposal_topics: :topic)
            .order(activity_score: :desc)
            .map do |proposal|
              {
                id: proposal.id,
                name: proposal.name,
                query: proposal.query,
                source_type: proposal.source_type,
                topic_count: proposal.topic_count,
                user_count: proposal.user_count,
                coverage: proposal.coverage.round(4),
                stability: proposal.stability.round(4),
                topics:
                  proposal
                    .proposal_topics
                    .sort_by(&:rank)
                    .filter_map do |evidence|
                      next if !evidence.topic
                      {
                        id: evidence.topic.id,
                        title: evidence.topic.title,
                        slug: evidence.topic.slug,
                      }
                    end,
              }
            end,
        editorial_sources:
          EditorialSource
            .includes(:group, :topic_candidates)
            .order(:name)
            .map do |source|
              {
                id: source.id,
                name: source.name,
                kind: source.kind,
                group_id: source.group_id,
                group_name: source.group&.name,
                weight: source.weight,
                enabled: source.enabled,
                candidate_count: source.topic_candidates.size,
              }
            end,
        limits: {
          active_count: Interest.active.count,
          max_interests: SiteSetting.personalized_feed_max_interests,
          proposal_limit: SiteSetting.personalized_feed_discovery_proposal_limit,
        },
        metrics: Impressions::Metrics.call,
      }
    end
  end
end
