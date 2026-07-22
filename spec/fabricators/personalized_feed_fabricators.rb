# frozen_string_literal: true

Fabricator(:personalized_feed_interest, class_name: "PersonalizedFeed::Interest") do
  name { sequence(:name) { |number| "Interest #{number}" } }
  slug { sequence(:slug) { |number| "interest-#{number}" } }
  kind :semantic
  query { |attributes| attributes[:name] }
end

Fabricator(:personalized_feed_topic_candidate, class_name: "PersonalizedFeed::TopicCandidate") do
  interest(fabricator: :personalized_feed_interest)
  topic
  semantic_score 0.8
  hot_score 0.2
  score 0.65
  refreshed_at { Time.current }
end

Fabricator(:personalized_feed_user_interest, class_name: "PersonalizedFeed::UserInterest") do
  user
  interest(fabricator: :personalized_feed_interest)
  inferred_weight 50
  inferred_at { Time.current }
end

Fabricator(
  :personalized_feed_user_interest_override,
  class_name: "PersonalizedFeed::UserInterestOverride",
) do
  user
  interest(fabricator: :personalized_feed_interest)
  mode :more
end

Fabricator(:personalized_feed_topic_hot_score, class_name: "TopicHotScore") do
  topic
  score 1.0
end
