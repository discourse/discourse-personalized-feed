# frozen_string_literal: true

RSpec.describe PersonalizedFeed::Candidates::Refresh do
  describe ".call" do
    subject(:result) { described_class.call(interest) }

    fab!(:category)
    fab!(:matching_topic) do
      Fabricate(:topic_with_op, category:, title: "A field guide to custom widgets")
    end
    fab!(:unrelated_topic) do
      Fabricate(:topic_with_op, category:, title: "Completely unrelated discussion")
    end
    let(:interest) do
      Fabricate(:personalized_feed_interest, name: "Custom widgets", query: "custom widgets")
    end

    it "caches eligible keyword matches and deactivates stale candidates" do
      Fabricate(
        :personalized_feed_topic_candidate,
        interest:,
        topic: unrelated_topic,
        score: 0.1,
        refreshed_at: 1.day.ago,
      )
      restricted_category = Fabricate(:private_category, group: Fabricate(:group))
      restricted_topic =
        Fabricate(:topic_with_op, category: restricted_category, title: "Custom widgets secrets")
      excluded_category = Fabricate(:category)
      excluded_topic =
        Fabricate(:topic_with_op, category: excluded_category, title: "Custom widgets excluded")
      SiteSetting.personalized_feed_excluded_categories = excluded_category.id.to_s

      expect { result }.to change {
        PersonalizedFeed::TopicCandidate.active.where(interest:).pluck(:topic_id)
      }.from([unrelated_topic.id]).to([matching_topic.id])
      expect(
        PersonalizedFeed::TopicCandidate.find_by(interest:, topic: unrelated_topic),
      ).to have_attributes(active: false)
      expect(
        PersonalizedFeed::TopicCandidate.exists?(
          interest:,
          topic: [restricted_topic, excluded_topic],
        ),
      ).to eq(false)
    end

    it "retains deactivated candidates through the activity lookback, then prunes them" do
      retained =
        Fabricate(
          :personalized_feed_topic_candidate,
          interest:,
          topic: unrelated_topic,
          active: false,
          refreshed_at: 1.day.ago,
        )
      expired_topic = Fabricate(:topic_with_op, category:, title: "An old off-topic thread")
      expired =
        Fabricate(
          :personalized_feed_topic_candidate,
          interest:,
          topic: expired_topic,
          active: false,
          refreshed_at: (SiteSetting.personalized_feed_activity_lookback_days + 1).days.ago,
        )

      result

      expect(PersonalizedFeed::TopicCandidate.exists?(retained.id)).to eq(true)
      expect(PersonalizedFeed::TopicCandidate.exists?(expired.id)).to eq(false)
    end

    it "reactivates a retained candidate that matches again" do
      Fabricate(
        :personalized_feed_topic_candidate,
        interest:,
        topic: matching_topic,
        active: false,
        refreshed_at: 1.day.ago,
      )

      result

      expect(
        PersonalizedFeed::TopicCandidate.find_by(interest:, topic: matching_topic),
      ).to have_attributes(active: true)
    end

    it "scores keyword matches below a perfect embedding match" do
      result

      candidate = PersonalizedFeed::TopicCandidate.find_by(interest:, topic: matching_topic)

      expect(candidate.semantic_score).to eq(described_class::KEYWORD_MATCH_SCORE)
      expect(candidate.semantic_score).to be < 1.0
    end
  end
end
