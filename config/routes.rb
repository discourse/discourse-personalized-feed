# frozen_string_literal: true

PersonalizedFeed::Engine.routes.draw do
  get "/personalized-feed/interests" => "preferences#index"
  put "/personalized-feed/interests/:interest_id" => "preferences#update"
  put "/personalized-feed/opt-out" => "preferences#update_opt_out"
  post "/personalized-feed/impressions/click" => "impressions#click"

  get "/admin/plugins/discourse-personalized-feed/personalized-feed" => "admin#page"
  get "/admin/personalized-feed" => "admin#index"
  post "/admin/personalized-feed/analyze" => "admin#analyze"
  post "/admin/personalized-feed/interests" => "admin#create_interest"
  put "/admin/personalized-feed/interests/:interest_id" => "admin#update_interest"
  delete "/admin/personalized-feed/interests/:interest_id" => "admin#destroy_interest"
  put "/admin/personalized-feed/proposals/:proposal_id" => "admin#review_proposal"
  post "/admin/personalized-feed/editorial-sources" => "admin#upsert_editorial_source"
  put "/admin/personalized-feed/editorial-sources/:editorial_source_id" =>
        "admin#upsert_editorial_source"
  delete "/admin/personalized-feed/editorial-sources/:editorial_source_id" =>
           "admin#destroy_editorial_source"
end

Discourse::Application.routes.draw do
  mount ::PersonalizedFeed::Engine, at: ""
  get "personalized" => "list#personalized", :as => :personalized
end
