# frozen_string_literal: true

RSpec.describe PersonalizedFeed::FeedController do
  fab!(:user)
  fab!(:interest) do
    Fabricate(:personalized_feed_interest, name: "Mobile devices", slug: "mobile-devices")
  end
  fab!(:topic) { Fabricate(:topic_with_op, title: "A practical iPhone guide") }
  fab!(:candidate) { Fabricate(:personalized_feed_topic_candidate, interest:, topic:, score: 0.9) }
  fab!(:user_interest) do
    Fabricate(:personalized_feed_user_interest, user:, interest:, inferred_weight: 80)
  end

  describe "#index" do
    context "when the user is anonymous" do
      it "requires authentication" do
        get "/personalized-feed.json"

        expect(response.status).to eq(403)
      end
    end

    context "when the user is signed in" do
      before { sign_in(user) }

      it "returns visible recommendations with explanations and interests" do
        get "/personalized-feed.json"

        expect(response.status).to eq(200)
        expect(response.parsed_body["feed_items"]).to contain_exactly(
          a_hash_including(
            "topic" => a_hash_including("id" => topic.id, "title" => topic.title),
            "reasons" => [
              a_hash_including(
                "kind" => "interest",
                "interest_id" => interest.id,
                "interest_name" => interest.name,
              ),
            ],
          ),
        )
        expect(response.parsed_body["interests"]).to include(
          a_hash_including(
            "id" => interest.id,
            "inferred_weight" => 80,
            "effective_weight" => 80,
            "preference" => "automatic",
          ),
        )
      end
    end
  end
end
