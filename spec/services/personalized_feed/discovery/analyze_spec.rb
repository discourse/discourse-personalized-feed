# frozen_string_literal: true

RSpec.describe PersonalizedFeed::Discovery::Analyze do
  describe ".call" do
    before do
      SiteSetting.personalized_feed_discovery_min_topics = 2
      SiteSetting.personalized_feed_discovery_min_users = 2
      SiteSetting.personalized_feed_discovery_proposal_limit = 5
    end

    it "creates a bounded proposal set with representative topic evidence" do
      6.times do |index|
        category = Fabricate(:category, name: "Subject #{index}")
        2.times do |topic_index|
          Fabricate(
            :topic_with_op,
            category:,
            user: Fabricate(:user),
            title: "Subject #{index} discussion #{topic_index}",
          )
        end
      end

      expect(described_class.call).to eq(5)
      expect(PersonalizedFeed::InterestProposal.pending.count).to eq(5)
      expect(
        PersonalizedFeed::InterestProposal.pending.map do |proposal|
          proposal.proposal_topics.count
        end,
      ).to all(eq(2))
    end

    it "does not re-propose a source after an administrator rejects it" do
      category = Fabricate(:category, name: "Sensitive subject")
      2.times do |topic_index|
        Fabricate(
          :topic_with_op,
          category:,
          user: Fabricate(:user),
          title: "Sensitive discussion #{topic_index}",
        )
      end
      rejected =
        Fabricate(
          :personalized_feed_interest_proposal,
          name: category.name,
          source_type: :category,
          source_key: category.id.to_s,
          status: :rejected,
        )

      expect { described_class.call }.not_to change { rejected.reload.attributes }
      expect(
        PersonalizedFeed::InterestProposal.where(
          source_type: :category,
          source_key: category.id.to_s,
        ).count,
      ).to eq(1)
    end
  end
end
