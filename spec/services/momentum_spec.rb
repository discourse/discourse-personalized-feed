# frozen_string_literal: true

RSpec.describe PersonalizedFeed::Feed::Momentum do
  let(:activity) { (1..20).to_h { |id| [id, { score: 1.0, quiet: false }] } }
  let(:seeds) { [{ topic_id: 51, weight: 0.75 }, { topic_id: 52, weight: 0.25 }] }
  let(:pairs) { { 51 => Array.new(20) { [nil, 0.0] }, 52 => Array.new(20) { [nil, 0.0] } } }

  describe ".weight" do
    it "falls back on sparse sites and phases in the shared score with activity" do
      activity.each { |id, row| row[:quiet] = id > 3 }
      expect(described_class.weight(activity)).to eq(0.0)
      activity.each { |id, row| row[:quiet] = id > 10 }
      expect(described_class.weight(activity)).to eq(0.5)
      activity.each_value { |row| row[:quiet] = false }
      expect(described_class.weight(activity)).to eq(1.0)
    end
  end

  describe "#score" do
    it "combines weighted means and peaks in the same score and credits each supporting interest" do
      pairs[51][0] = [0.08, 0.0]
      pairs[52][0] = [-0.04, 0.008]
      ranking = described_class.new(activity, seeds, pairs)
      content = 8.05 * 0.05 + 4.75 * 0.08
      shared = 128.0 * 0.002 + 21.0 * 0.008

      expect(ranking.score(1, 2.0, 0.4)).to be_within(1e-6).of(Math.exp(content + shared) + 0.2)
      expect(ranking.evidence.sole[:signals]).to contain_exactly(
        include(kind: "semantic", seed_id: 51),
        include(kind: "participants", seed_id: 52),
      )
    end

    it "keeps missing vectors distinct from a real zero and suppresses unrelated content" do
      pairs[51][0] = [0.1, 0.0]
      pairs[51][1] = [0.1, 0.0]
      pairs[52][1] = [0.0, 0.0]
      pairs[51][2] = [-0.1, 0.0]
      ranking = described_class.new(activity, seeds, pairs)

      expect(ranking.score(1, 0, 0)).to be > ranking.score(2, 0, 0)
      expect(ranking.score(3, 0, 0)).to be < ranking.score(4, 0, 0)
      expect(ranking.evidence.pluck(:topic_id)).to eq([1, 2])
    end

    it "bounds extreme scores and retains prior relevance outside the activity sample" do
      activity[1][:score] = 1_000.0
      activity[2][:score] = -1_000.0
      ranking = described_class.new(activity, [], {})

      expect(ranking.score(1, 0, 0)).to eq(Math.exp(8.0))
      expect(ranking.score(2, 0, 0)).to eq(Math.exp(-12.0))
      expect(ranking.score(21, 2, 1)).to eq(0.5)
      expect(ranking.quiet?(21)).to be_nil
      expect(described_class.new({}, [], {}).score(1, 2, 1)).to eq(2)
    end
  end

  describe "#combine!" do
    it "merges evidence without double-counting an existing semantic match or recommending a seed" do
      pairs[51][0] = [0.15, 0.02]
      pairs[51][1] = [0.15, 0.02]
      ranking = described_class.new(activity, seeds + [{ topic_id: 2, weight: 1 }], pairs)
      candidates = {
        1 => {
          score: 0.4,
          signals: [{ kind: "semantic", seed_id: 51, strength: 0.4 }],
        },
      }
      ranking.combine!(candidates) { |row| row[:signals] }

      expect(candidates.keys).to eq([1])
      expect(candidates[1]).to include(score: 0.4, strongest: 0.4)
      expect(candidates[1][:signals].pluck(:kind)).to eq(%w[participants semantic])
    end
  end
end
