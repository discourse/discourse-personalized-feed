# frozen_string_literal: true

RSpec.describe Jobs::PersonalizedFeedRefreshCandidates do
  describe "#execute" do
    fab!(:interest) do
      Fabricate(:personalized_feed_interest, name: "Audio production", query: "audio production")
    end
    fab!(:category)
    fab!(:matching_topic) do
      Fabricate(:topic_with_op, category:, title: "Audio production techniques")
    end
    fab!(:cached_topic) { Fabricate(:topic_with_op, category:) }
    context "when personalized feeds are disabled" do
      fab!(:candidate) do
        Fabricate(
          :personalized_feed_topic_candidate,
          interest:,
          topic: cached_topic,
          refreshed_at: 1.day.ago,
        )
      end

      before { SiteSetting.personalized_feed_enabled = false }

      it "leaves the cache unchanged" do
        expect { described_class.new.execute({}) }.not_to change {
          PersonalizedFeed::TopicCandidate.where(interest:).pluck(:topic_id)
        }
      end
    end

    context "with a stale cache" do
      fab!(:candidate) do
        Fabricate(
          :personalized_feed_topic_candidate,
          interest:,
          topic: cached_topic,
          refreshed_at: 1.day.ago,
        )
      end

      before { SiteSetting.personalized_feed_enabled = true }

      it "refreshes the served candidates while retaining stale rows for inference" do
        expect { described_class.new.execute({}) }.to change {
          PersonalizedFeed::TopicCandidate.active.where(interest:).pluck(:topic_id)
        }.from([cached_topic.id]).to([matching_topic.id])

        expect(
          PersonalizedFeed::TopicCandidate.find_by(interest:, topic: cached_topic),
        ).to have_attributes(active: false)
      end
    end

    context "with a fresh cache" do
      fab!(:candidate) do
        Fabricate(
          :personalized_feed_topic_candidate,
          interest:,
          topic: cached_topic,
          refreshed_at: 1.minute.ago,
        )
      end

      before { SiteSetting.personalized_feed_enabled = true }

      it "keeps its existing candidates" do
        expect { described_class.new.execute({}) }.not_to change {
          PersonalizedFeed::TopicCandidate.where(interest:).pluck(:topic_id)
        }
      end
    end
  end
end
