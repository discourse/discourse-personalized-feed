# frozen_string_literal: true

RSpec.describe PersonalizedFeed::Admin do
  fab!(:admin)
  fab!(:user)

  describe PersonalizedFeed::Admin::CreateInterest do
    subject(:result) { described_class.call(params:, guardian:) }

    let(:params) { { name: "Mobile photography", query: "phone camera" } }
    let(:guardian) { admin.guardian }

    it "creates an approved semantic interest for an administrator" do
      expect { result }.to change { PersonalizedFeed::Interest.count }.by(1)

      expect(result).to run_successfully
      expect(PersonalizedFeed::Interest.last).to have_attributes(
        name: "Mobile photography",
        query: "phone camera",
        status: "active",
        created_by_id: admin.id,
      )
    end

    it "rejects a non-administrator" do
      guardian = user.guardian

      expect { described_class.call(params:, guardian:) }.not_to change {
        PersonalizedFeed::Interest.count
      }
      expect(described_class.call(params:, guardian:)).to fail_a_policy(:admin)
    end
  end

  describe PersonalizedFeed::Admin::ReviewProposal do
    subject(:result) { described_class.call(params:, guardian: admin.guardian) }

    fab!(:proposal, :personalized_feed_interest_proposal)
    fab!(:evidence_topic, :topic_with_op)
    fab!(:proposal_topic) do
      Fabricate(
        :personalized_feed_interest_proposal_topic,
        interest_proposal: proposal,
        topic: evidence_topic,
      )
    end
    let(:params) { { proposal_id: proposal.id, action_name: "approve" } }

    it "approves a proposal into an interest with its evidence as initial candidates" do
      expect { result }.to change { PersonalizedFeed::Interest.count }.by(1).and(
        change { PersonalizedFeed::TopicCandidate.count }.by(1),
      )

      expect(result).to run_successfully
      expect(proposal.reload).to be_approved
      expect(proposal.interest).to have_attributes(name: proposal.name, query: proposal.query)
      expect(
        PersonalizedFeed::TopicCandidate.exists?(
          interest: proposal.interest,
          topic: evidence_topic,
        ),
      ).to eq(true)
    end

    it "merges a proposal as a durable search term without creating another interest" do
      target = Fabricate(:personalized_feed_interest)
      params = { proposal_id: proposal.id, action_name: "merge", interest_id: target.id }

      expect { described_class.call(params:, guardian: admin.guardian) }.not_to change {
        PersonalizedFeed::Interest.count
      }

      expect(proposal.reload).to be_merged
      expect(target.terms.find_by(query: proposal.query)).to be_proposal
      expect(
        PersonalizedFeed::TopicCandidate.exists?(interest: target, topic: evidence_topic),
      ).to eq(true)
    end

    it "persists a rejection without creating an interest" do
      params = { proposal_id: proposal.id, action_name: "reject" }

      expect { described_class.call(params:, guardian: admin.guardian) }.not_to change {
        PersonalizedFeed::Interest.count
      }

      expect(proposal.reload).to have_attributes(status: "rejected", reviewed_by_id: admin.id)
    end
  end

  describe PersonalizedFeed::Admin::UpsertEditorialSource do
    it "creates staff and group sources outside the semantic interest catalog" do
      group = Fabricate(:group)

      expect {
        described_class.call(
          params: {
            name: "Staff picks",
            kind: "staff",
            weight: 50,
            enabled: true,
          },
          guardian: admin.guardian,
        )
        described_class.call(
          params: {
            name: "Experts",
            kind: "group",
            group_id: group.id,
            weight: 60,
            enabled: true,
          },
          guardian: admin.guardian,
        )
      }.to change { PersonalizedFeed::EditorialSource.count }.by(2).and(
        not_change { PersonalizedFeed::Interest.count },
      )

      expect(PersonalizedFeed::EditorialSource.order(:kind)).to contain_exactly(
        have_attributes(name: "Staff picks", kind: "staff", group_id: nil),
        have_attributes(name: "Experts", kind: "group", group_id: group.id),
      )
    end
  end
end
