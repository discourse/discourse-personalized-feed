# frozen_string_literal: true

PersonalizedFeed::Engine.routes.draw do
  get "/personalized" => "page#index"
  get "/personalized-feed" => "feed#index"
  put "/personalized-feed/interests/:interest_id" => "preferences#update"
end

Discourse::Application.routes.draw { mount ::PersonalizedFeed::Engine, at: "" }
