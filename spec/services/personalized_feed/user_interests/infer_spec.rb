# frozen_string_literal: true

RSpec.describe PersonalizedFeed::UserInterests::Infer do
  describe ".call" do
    subject(:result) { described_class.call(user) }

    fab!(:user)
    fab!(:view_interest, :personalized_feed_interest)
    fab!(:reply_interest, :personalized_feed_interest)
    fab!(:viewed_topic, :topic_with_op)
    fab!(:replied_topic, :topic_with_op)
    fab!(:view_candidate) do
      Fabricate(
        :personalized_feed_topic_candidate,
        interest: view_interest,
        topic: viewed_topic,
        score: 1.0,
      )
    end
    fab!(:reply_candidate) do
      Fabricate(
        :personalized_feed_topic_candidate,
        interest: reply_interest,
        topic: replied_topic,
        score: 1.0,
      )
    end

    before do
      TopicViewItem.add(viewed_topic.id, "127.0.0.1", user.id, Time.current, true)
      Fabricate(
        :user_action,
        user:,
        acting_user: user,
        target_topic: replied_topic,
        action_type: UserAction::REPLY,
      )
    end

    context "with recent Discourse activity" do
      # 1 view point + 4 reply points = 5 matched points, so confidence is
      # 5 / FULL_CONFIDENCE_POINTS and the normalized 25/100 split scales down.
      it "normalizes view and reply signals, scaled by activity confidence" do
        confidence = 5.0 / described_class::FULL_CONFIDENCE_POINTS
        expected = {
          view_interest.id => (25 * confidence).round,
          reply_interest.id => (100 * confidence).round,
        }

        expect(result).to include(expected)
        expect(
          PersonalizedFeed::UserInterest
            .where(user:, interest: [view_interest, reply_interest])
            .pluck(:interest_id, :inferred_weight)
            .to_h,
        ).to eq(expected)
      end

      it "applies full weights once matched activity reaches the confidence threshold" do
        stub_const(described_class, :FULL_CONFIDENCE_POINTS, 5.0) do
          expect(result).to include(view_interest.id => 25, reply_interest.id => 100)
        end
      end

      it "counts activity on retained inactive candidates" do
        PersonalizedFeed::TopicCandidate.where(topic: viewed_topic).update_all(active: false)

        stub_const(described_class, :FULL_CONFIDENCE_POINTS, 5.0) do
          expect(result).to include(view_interest.id => 25)
        end
      end

      it "preserves explicit preferences while refreshing inferred weights" do
        override =
          Fabricate(
            :personalized_feed_user_interest_override,
            user:,
            interest: reply_interest,
            mode: :muted,
          )

        expect { result }.not_to change { override.reload.mode }
      end

      it "does not infer or persist weights for a user who opted out" do
        user.custom_fields[PersonalizedFeed::OPTED_OUT_FIELD] = true
        user.save_custom_fields

        expect(result).to eq({})
        expect(PersonalizedFeed::UserInterest.exists?(user:)).to eq(false)
      end
    end

    context "with activity outside the lookback window" do
      before do
        TopicViewItem.where(user_id: user.id).update_all(viewed_at: 2.years.ago)
        UserAction.where(user:).update_all(created_at: 2.years.ago)
      end

      it "does not use stale activity" do
        expect(result.values_at(view_interest.id, reply_interest.id)).to eq([0, 0])
      end
    end
  end
end
