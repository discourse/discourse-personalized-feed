# frozen_string_literal: true
RSpec.describe PersonalizedFeed::Semantic::Neighbors do
  fab!(:seed, :topic_with_op)
  fab!(:related, :topic_with_op)
  fab!(:private_topic) do
    Fabricate(:topic_with_op, category: Fabricate(:private_category, group: Fabricate(:group)))
  end
  fab!(:definition, :embedding_definition)

  before do
    SiteSetting.discourse_ai_enabled = true
    SiteSetting.ai_embeddings_selected_model = definition.id
    SiteSetting.ai_embeddings_enabled = true
    schema = DiscourseAi::Embeddings::Schema.for(Topic)
    vector = Array.new(definition.dimensions, 0.0)
    vector[0] = 1.0
    [seed, related, private_topic].each { |t| schema.store(t, vector, "test-#{t.id}") }
  end

  it "searches actual stored topic vectors, without remote inference or private candidates" do
    expect(described_class.call(seed)).to eq([related.id])
  end

  it "returns no semantic candidates if the seed has no embedding" do
    unembedded = Fabricate(:topic_with_op)
    expect(described_class.call(unembedded)).to eq([])
  end

  it "degrades to an empty semantic inventory when embeddings are disabled" do
    SiteSetting.ai_embeddings_enabled = false
    expect(described_class.call(seed)).to eq([])
  end
end
