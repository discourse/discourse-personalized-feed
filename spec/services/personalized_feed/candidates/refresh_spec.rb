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

    context "with a semantic interest" do
      it "caches public keyword matches and replaces stale candidates" do
        Fabricate(
          :personalized_feed_topic_candidate,
          interest:,
          topic: unrelated_topic,
          score: 0.1,
          refreshed_at: 1.day.ago,
        )

        expect { result }.to change {
          PersonalizedFeed::TopicCandidate.where(interest:).pluck(:topic_id)
        }.from([unrelated_topic.id]).to([matching_topic.id])
      end

      it "does not cache topics from read-restricted categories" do
        restricted_category = Fabricate(:private_category, group: Fabricate(:group))
        restricted_topic =
          Fabricate(:topic_with_op, category: restricted_category, title: "Custom widgets secrets")

        result

        expect(
          PersonalizedFeed::TopicCandidate.where(interest:).pluck(:topic_id),
        ).to contain_exactly(matching_topic.id)
        expect(PersonalizedFeed::TopicCandidate.exists?(interest:, topic: restricted_topic)).to eq(
          false,
        )
      end
    end

    context "with a staff interest" do
      fab!(:staff_topic) { Fabricate(:topic_with_op, category:, user: Fabricate(:admin)) }
      let(:interest) { Fabricate(:personalized_feed_interest, kind: :staff, role_key: "staff") }

      it "caches topics created by staff" do
        expect(result).to eq(1)
        expect(PersonalizedFeed::TopicCandidate.where(interest:).pluck(:topic_id)).to eq(
          [staff_topic.id],
        )
      end
    end

    context "with a group interest" do
      fab!(:star_group) { Fabricate(:group, name: "star") }
      fab!(:star_user, :user)
      fab!(:membership) { Fabricate(:group_user, group: star_group, user: star_user) }
      fab!(:star_topic) { Fabricate(:topic_with_op, category:, user: star_user) }
      let(:interest) do
        Fabricate(:personalized_feed_interest, kind: :group, role_key: star_group.name)
      end

      it "caches topics created by members of the configured group" do
        expect(result).to eq(1)
        expect(PersonalizedFeed::TopicCandidate.where(interest:).pluck(:topic_id)).to eq(
          [star_topic.id],
        )
      end
    end
  end
end
