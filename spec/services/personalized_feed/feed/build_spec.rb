# frozen_string_literal: true

RSpec.describe PersonalizedFeed::Feed::Build do
  describe ".call" do
    subject(:result) { described_class.call(user) }

    fab!(:user)
    fab!(:interest, :personalized_feed_interest)
    fab!(:hot_topic, :topic_with_op)
    fab!(:user_interest) do
      Fabricate(:personalized_feed_user_interest, user:, interest:, inferred_weight: 80)
    end
    fab!(:hot_score) do
      Fabricate(:personalized_feed_topic_hot_score, topic: hot_topic, score: 10.0)
    end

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
        expect(result.topic_ids).to eq([personalized_topic.id, hot_topic.id])
        expect(result.reasons[personalized_topic.id].map { |reason| reason[:kind] }).to eq(
          ["interest"],
        )
        expect(result.reasons[hot_topic.id].map { |reason| reason[:kind] }).to eq(["hot"])
      end

      it "applies the user's explicit preference on top of the inferred weight" do
        Fabricate(:personalized_feed_user_interest_override, user:, interest:, mode: :more)

        reason = result.reasons[personalized_topic.id].first

        expect(reason).to include(kind: "interest", interest_id: interest.id, contribution: 0.9)
      end

      it "keeps an interest's strongest candidates when loading is capped at the feed limit" do
        weaker_topic = Fabricate(:topic_with_op)
        Fabricate(:personalized_feed_topic_candidate, interest:, topic: weaker_topic, score: 0.2)

        capped = described_class.call(user, limit: 1)

        expect(capped.topic_ids).to eq([personalized_topic.id])
      end

      it "does not serve retained inactive candidates" do
        candidate.update!(active: false)

        expect(result.topic_ids).to eq([hot_topic.id])
      end

      it "serves the non-personalized blend to a user who opted out" do
        user.custom_fields[PersonalizedFeed::OPTED_OUT_FIELD] = true
        user.save_custom_fields

        expect(result.topic_ids).to eq([hot_topic.id])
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
        expect(result.topic_ids).to eq([hot_topic.id])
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
        expect(result.reasons[editorial_topic.id]).to contain_exactly(
          { kind: "editorial", interest_name: "Staff picks", contribution: 0.54 },
        )
      end
    end

    context "with globally excluded content" do
      fab!(:excluded_category, :category)
      fab!(:excluded_topic) { Fabricate(:topic_with_op, category: excluded_category) }
      fab!(:excluded_hot_score) do
        Fabricate(:personalized_feed_topic_hot_score, topic: excluded_topic, score: 100.0)
      end

      before { SiteSetting.personalized_feed_excluded_categories = excluded_category.id.to_s }

      it "removes exclusions from the hot pool" do
        expect(result.topic_ids).to eq([hot_topic.id])
      end
    end
  end
end
