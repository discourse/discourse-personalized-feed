# frozen_string_literal: true

RSpec.describe PersonalizedFeed::Feed::Build do
  describe ".call" do
    subject(:result) { described_class.call(user, limit:) }

    fab!(:user)
    fab!(:interest, :personalized_feed_interest)
    fab!(:hot_topic, :topic_with_op)
    fab!(:user_interest) do
      Fabricate(:personalized_feed_user_interest, user:, interest:, inferred_weight: 80)
    end
    fab!(:hot_score) do
      Fabricate(:personalized_feed_topic_hot_score, topic: hot_topic, score: 10.0)
    end
    let(:limit) { 30 }

    context "with personalized and hot candidates" do
      fab!(:personalized_topic, :topic_with_op)
      fab!(:candidate) do
        Fabricate(
          :personalized_feed_topic_candidate,
          interest:,
          topic: personalized_topic,
          score: 0.9,
        )
      end

      it "ranks a strong personalized candidate ahead of unrelated hot discovery" do
        expect(result.items.map { |item| item.topic.id }).to eq(
          [personalized_topic.id, hot_topic.id],
        )
        expect(result.items.first.reasons.map(&:kind)).to eq(["interest"])
        expect(result.items.second.reasons.map(&:kind)).to eq(["hot"])
      end

      it "reports inferred and user-adjusted weights transparently" do
        Fabricate(:personalized_feed_user_interest_override, user:, interest:, mode: :more)

        interest_view = result.interests.find { |view| view.id == interest.id }

        expect(interest_view).to have_attributes(
          inferred_weight: 80,
          effective_weight: 100,
          preference: "more",
        )
      end
    end

    context "when an interest is muted" do
      fab!(:personalized_topic, :topic_with_op)
      fab!(:candidate) do
        Fabricate(
          :personalized_feed_topic_candidate,
          interest:,
          topic: personalized_topic,
          score: 0.9,
        )
      end
      fab!(:override) do
        Fabricate(:personalized_feed_user_interest_override, user:, interest:, mode: :muted)
      end

      it "removes its candidate while preserving unrelated hot discovery" do
        expect(result.items.map { |item| item.topic.id }).to eq([hot_topic.id])
      end
    end

    context "when a candidate is not visible to the user" do
      fab!(:restricted_category) { Fabricate(:private_category, group: Fabricate(:group)) }
      fab!(:personalized_topic) { Fabricate(:topic_with_op, category: restricted_category) }
      fab!(:candidate) do
        Fabricate(
          :personalized_feed_topic_candidate,
          interest:,
          topic: personalized_topic,
          score: 0.9,
        )
      end

      it "does not return the restricted topic" do
        expect(user.guardian.can_see?(personalized_topic)).to eq(false)
        expect(result.items.map { |item| item.topic.id }).to eq([hot_topic.id])
      end
    end

    context "with an editorial source" do
      fab!(:editorial_topic, :topic_with_op)
      fab!(:editorial_source) do
        Fabricate(:personalized_feed_editorial_source, name: "Staff picks", weight: 60)
      end
      fab!(:editorial_candidate) do
        Fabricate(
          :personalized_feed_editorial_source_topic_candidate,
          editorial_source:,
          topic: editorial_topic,
          score: 0.9,
        )
      end

      it "explains editorial promotion separately from user interests" do
        item = result.items.find { |feed_item| feed_item.topic.id == editorial_topic.id }

        expect(item.reasons).to contain_exactly(
          have_attributes(
            kind: "editorial",
            interest_id: nil,
            interest_name: "Staff picks",
            contribution: 0.54,
          ),
        )
        expect(result.interests.map(&:name)).not_to include(editorial_source.name)
      end
    end

    context "with globally excluded content" do
      fab!(:excluded_category, :category)
      fab!(:excluded_topic) { Fabricate(:topic_with_op, category: excluded_category) }
      fab!(:excluded_candidate) do
        Fabricate(:personalized_feed_topic_candidate, interest:, topic: excluded_topic, score: 1.0)
      end
      fab!(:excluded_hot_score) do
        Fabricate(:personalized_feed_topic_hot_score, topic: excluded_topic, score: 100.0)
      end

      before { SiteSetting.personalized_feed_excluded_categories = excluded_category.id.to_s }

      it "removes exclusions from personalized candidates, editorial candidates, and Hot" do
        source = Fabricate(:personalized_feed_editorial_source)
        Fabricate(
          :personalized_feed_editorial_source_topic_candidate,
          editorial_source: source,
          topic: excluded_topic,
          score: 1.0,
        )

        expect(result.items.map { |item| item.topic.id }).to eq([hot_topic.id])
      end
    end
  end
end
