# frozen_string_literal: true

RSpec.describe PersonalizedFeed::Feed::Fusion do
  describe "#candidates" do
    it "rewards agreement, decays rank, and does not count one provider twice" do
      seed = { topic_id: 10, weight: 0.8 }
      fusion = described_class.new
      fusion.add("semantic", seed, [1, 2, 3, 2])
      fusion.add("semantic", seed, [1, 2, 3])
      fusion.add("collaborative", seed, [4, 2])

      candidates = fusion.candidates.index_by { |candidate| candidate[:topic_id] }

      expect(candidates.keys).to contain_exactly(1, 2, 3, 4)
      expect(candidates[1][:score]).to eq(0.8)
      expect(candidates[4][:score]).to eq(candidates[1][:score])
      expect(candidates[3][:score]).to be < candidates[1][:score]
      expect(candidates[2][:score]).to be_within(0.00001).of(2 * 0.8 * 11 / 12)
      expect(candidates[2][:signals].pluck(:kind)).to contain_exactly("collaborative", "semantic")
    end

    it "caps redundant support per kind and keeps a separate reversible penalty" do
      fusion = described_class.new
      12.times { |index| fusion.add("semantic", { topic_id: index + 1, weight: 1.0 }, [20]) }
      fusion.penalize("collaborative", 13, [20, 21])

      match, penalty = fusion.candidates
      expect(match).to include(topic_id: 20, score: 1.25, penalty_seed_id: 13, penalty: 0.7)
      expect(match[:signals].pluck(:seed_id)).to eq([12, 11])
      expect(penalty).to include(topic_id: 21, score: 0.0)
      expect(fusion.ids).to eq([20])
    end
  end
end
