# frozen_string_literal: true

RSpec.describe PersonalizedFeed::Feed::Ranker do
  def match_row(id, score, seed: id, category: id, author: id, archive: false)
    {
      topic_id: id,
      score:,
      seed_id: seed,
      category_id: category,
      author_id: author,
      source: "personalized",
      archive:,
    }
  end

  describe ".activity_ranks" do
    it "does not break a near tie by topic ID or a wall-clock minute boundary" do
      expect(
        described_class.activity_ranks([[20, 180], [19, 161], [18, 142], [17, 120], [16, 40]]),
      ).to eq(20 => 0, 19 => 0, 18 => 0, 17 => 1, 16 => 4)
    end
  end

  describe ".score" do
    it "balances current conversation, multiple weak matches and a single strong interest" do
      scores = ->(relevance, strongest, rank, age) do
        described_class.score(
          relevance:,
          strongest:,
          activity_rank: rank,
          age:,
          read_state: :unseen,
          exposures: 0,
          penalty: 0,
        )
      end
      active = scores.call(0.45, 0.45, 0, 0)
      expect(active).to be > scores.call(0.45, 0.45, 15, 0)
      expect(active).to be > scores.call(1.0, 0.4, nil, 14)
      expect(active).to be < scores.call(1.0, 1.0, nil, 14)
      expect(scores.call(1.0, 1.0, 0, 0)).to be > active
    end
  end

  describe ".call" do
    it "spreads near ties across interests and authors without burying a much stronger match" do
      rows = [
        match_row(5, 0.29),
        match_row(4, 0.3, author: 1),
        match_row(3, 0.33, seed: 1),
        match_row(2, 0.9, author: 1, seed: 1),
        match_row(1, 1.0),
      ]
      result = described_class.call(rows, limit: 3)
      expect(result.pluck(:topic_id)).to eq([1, 2, 5])
    end

    it "rewards recent activity without crowding out strong personal matches" do
      rows = (1..12).map { |id| match_row(id, 0.25) }
      fresh = (20..28).map { |id| match_row(id, 0.6).merge(source: "fresh", read_state: :unseen) }
      result = described_class.call(rows + fresh, limit: 10)
      expect(result.pluck(:source)).to eq(
        %w[
          personalized
          fresh
          personalized
          personalized
          personalized
          fresh
          personalized
          personalized
          personalized
          fresh
        ],
      )

      rows.each { |row| row[:score] = 1.0 }
      result = described_class.call(rows + fresh, limit: 10)
      expect(result.pluck(:source)).to eq(["personalized"] * 9 + ["fresh"])
    end

    it "keeps age bands ordered and does not displace recommendations with read exploration" do
      recent = (1..10).map { |id| match_row(id, 1.0, category: 1) }
      rows =
        recent +
          [
            match_row(11, 0.001, category: 1),
            match_row(12, 1.0, archive: true),
            match_row(13, 0.2).merge(source: "fresh", read_state: :caught_up),
          ]
      result = described_class.call(rows, limit: 20)
      expect(result.pluck(:topic_id)).to eq((1..10).to_a.reverse + [11, 12])
    end
  end
end
