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
      it "normalizes view and reply signals into persisted weights" do
        expect(result).to include(view_interest.id => 25, reply_interest.id => 100)
        expect(
          PersonalizedFeed::UserInterest
            .where(user:, interest: [view_interest, reply_interest])
            .pluck(:interest_id, :inferred_weight)
            .to_h,
        ).to eq(view_interest.id => 25, reply_interest.id => 100)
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
