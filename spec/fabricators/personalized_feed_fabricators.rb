# frozen_string_literal: true

Fabricator(:personalized_feed_interest, class_name: "PersonalizedFeed::Interest") do
  name { sequence(:name) { |number| "Interest #{number}" } }
  slug { sequence(:slug) { |number| "interest-#{number}" } }
  query { |attributes| attributes[:name] }
  status :active
  approved_at { Time.current }
end

Fabricator(:personalized_feed_interest_term, class_name: "PersonalizedFeed::InterestTerm") do
  interest(fabricator: :personalized_feed_interest)
  query { sequence(:query) { |number| "Related phrase #{number}" } }
  source :manual
end

Fabricator(
  :personalized_feed_interest_proposal,
  class_name: "PersonalizedFeed::InterestProposal",
) do
  name { sequence(:name) { |number| "Proposal #{number}" } }
  slug { sequence(:slug) { |number| "proposal-#{number}" } }
  query { |attributes| attributes[:name] }
  source_type :tag
  source_key { sequence(:source_key) { |number| number.to_s } }
  status :pending
  topic_count 3
  user_count 3
  activity_score 10.0
  coverage 0.25
  stability 0.75
  analyzed_at { Time.current }
end

Fabricator(
  :personalized_feed_interest_proposal_topic,
  class_name: "PersonalizedFeed::InterestProposalTopic",
) do
  interest_proposal(fabricator: :personalized_feed_interest_proposal)
  topic
  rank 1
  score 10.0
end

Fabricator(:personalized_feed_editorial_source, class_name: "PersonalizedFeed::EditorialSource") do
  name { sequence(:name) { |number| "Editorial source #{number}" } }
  kind :staff
  weight 40
  enabled true
end

Fabricator(
  :personalized_feed_editorial_source_topic_candidate,
  class_name: "PersonalizedFeed::EditorialSourceTopicCandidate",
) do
  editorial_source(fabricator: :personalized_feed_editorial_source)
  topic
  hot_score 0.2
  score 0.8
  refreshed_at { Time.current }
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

Fabricator(:personalized_feed_impression, class_name: "PersonalizedFeed::Impression") do
  user
  topic
  position 0
  created_at { Time.current }
end

Fabricator(:personalized_feed_topic_hot_score, class_name: "TopicHotScore") do
  topic
  score 1.0
end
