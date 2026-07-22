# frozen_string_literal: true

module PersonalizedFeed
  module Admin
    class ReviewProposal
      include Service::Base

      ACTIONS = %w[approve reject merge]

      params do
        attribute :proposal_id, :integer
        attribute :action_name, :string
        attribute :name, :string
        attribute :query, :string
        attribute :interest_id, :integer
        validates :proposal_id, :action_name, presence: true
        validates :action_name, inclusion: { in: ACTIONS }
        validates :name, :query, length: { maximum: 100 }
      end

      policy :admin
      model :proposal
      step :validate_target
      transaction { step :review }

      private

      def admin(guardian:)
        guardian.is_admin?
      end

      def fetch_proposal(params:)
        InterestProposal.pending.find_by(id: params.proposal_id)
      end

      def validate_target(params:)
        if params.action_name == "merge" && !Interest.active.exists?(id: params.interest_id)
          fail!(reason: :invalid_target)
        end
        if params.action_name == "approve" &&
             Interest.active.count >= SiteSetting.personalized_feed_max_interests
          fail!(reason: :catalog_limit)
        end
      end

      def review(params:, guardian:, proposal:)
        now = Time.current
        interest =
          case params.action_name
          when "approve"
            Interest.create!(
              name: params.name.presence || proposal.name,
              slug: unique_slug(params.name.presence || proposal.name),
              query: params.query.presence || proposal.query,
              status: :active,
              created_by_id: guardian.user.id,
              approved_at: now,
            )
          when "merge"
            Interest
              .find(params.interest_id)
              .tap do |target|
                target
                  .terms
                  .find_or_create_by!(query: proposal.query) { |term| term.source = :proposal }
              end
          end

        if interest
          seed_candidates(interest, proposal, now)
          proposal.interest = interest
        end
        proposal.status = {
          "approve" => :approved,
          "reject" => :rejected,
          "merge" => :merged,
        }.fetch(params.action_name)
        proposal.reviewed_by_id = guardian.user.id
        proposal.reviewed_at = now
        proposal.save!
        context[:interest] = interest
      end

      def seed_candidates(interest, proposal, now)
        rows =
          proposal.proposal_topics.map do |candidate|
            {
              interest_id: interest.id,
              topic_id: candidate.topic_id,
              semantic_score: 1.0,
              hot_score: 0.0,
              score: 0.75,
              refreshed_at: now,
              created_at: now,
              updated_at: now,
            }
          end
        TopicCandidate.upsert_all(rows, unique_by: "idx_pf_candidates_unique") if rows.present?
      end

      def unique_slug(name)
        base = Slug.for(name, "interest")
        slug = base
        suffix = 2
        while Interest.exists?(slug:)
          slug = "#{base}-#{suffix}"
          suffix += 1
        end
        slug
      end
    end
  end
end
