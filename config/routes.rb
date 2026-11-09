# frozen_string_literal: true
PersonalizedFeed::Engine.routes.draw do
  get "/personalized-feed/preferences" => "preferences#index"
  get "/personalized-feed/status" => "preferences#status"
  post "/personalized-feed/prepare" => "preferences#prepare"
  put "/personalized-feed/opt-out" => "preferences#update_opt_out"
  post "/personalized-feed/events" => "interactions#events"
  put "/personalized-feed/feedback/:topic_id" => "interactions#feedback"
  get "/admin/plugins/discourse-personalized-feed/personalized-feed" => "admin#page"
  get "/admin/personalized-feed" => "admin#index"
end
Discourse::Application.routes.draw do
  mount ::PersonalizedFeed::Engine, at: ""
  get "personalized" => "list#personalized", :as => :personalized
end
