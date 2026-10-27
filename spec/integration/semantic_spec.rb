# frozen_string_literal: true
RSpec.describe PersonalizedFeed::Semantic::Neighbors do
  fab!(:seed, :topic_with_op)
  fab!(:related, :topic_with_op)
  fab!(:private_topic) do
    Fabricate(:topic_with_op, category: Fabricate(:private_category, group: Fabricate(:group)))
  end
  fab!(:definition) { Fabricate(:embedding_definition, dimensions: 3) }

  before do
    freeze_time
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

  %w[<=> <#>].each do |distance_function|
    it "compares stored-vector distances across age ranges using #{distance_function}" do
      definition.update!(pg_function: distance_function)
      seed.update!(last_posted_at: 4.years.ago)
      schema = DiscourseAi::Embeddings::Schema.for(Topic)
      schema.store(related, [0.5, Math.sqrt(0.75), 0], "weak")
      best = Fabricate(:topic_with_op, last_posted_at: 25.days.ago)
      middle = Fabricate(:topic_with_op, last_posted_at: 100.days.ago)
      older = Fabricate(:topic_with_op, last_posted_at: 250.days.ago)
      archive = Fabricate(:topic_with_op, last_posted_at: 4.years.ago)
      [[best, 1.0], [middle, 0.9], [older, 0.8], [archive, 1.0]].each do |topic, similarity|
        schema.store(topic, [similarity, Math.sqrt(1 - similarity**2), 0], "test-#{topic.id}")
      end
      35.times do
        topic = Fabricate(:topic_with_op)
        schema.store(topic, [0.6, 0.8, 0], "test-#{topic.id}")
      end

      result = described_class.call(seed)

      expect(result.first(3)).to eq([best.id, middle.id, older.id])
      expect(result).not_to include(archive.id, seed.id, private_topic.id)
      expect(described_class.call(seed, mode: :archive)).to eq([archive.id])
    end
  end

  it "honors changed exclusions even when a seed's neighbors were cached" do
    expect(described_class.call(seed)).to eq([related.id])
    excluded_category = Fabricate(:category)
    related.update!(category: excluded_category)
    SiteSetting.personalized_feed_excluded_categories = excluded_category.id.to_s
    expect(described_class.call(seed)).to eq([])
  end

  it "prepares archive backfill only when the reader's eligible recent matches are scarce" do
    user = Fabricate(:user, refresh_auto_groups: true)
    SiteSetting.personalized_feed_enabled = true
    SiteSetting.personalized_feed_allowed_groups = Group::AUTO_GROUPS[:trust_level_0].to_s
    PersonalizedFeed::State.activate(user)
    PersonalizedFeed::Feedback.create!(user:, topic: seed, affinity: 1)
    schema = DiscourseAi::Embeddings::Schema.for(Topic)
    recent = Array.new(35) { Fabricate(:topic_with_op) }
    archive = Fabricate(:topic_with_op, last_posted_at: 4.years.ago)
    (recent + [archive]).each { |topic| schema.store(topic, [1.0, 0, 0], "test-#{topic.id}") }

    PersonalizedFeed::Feed::Prepare.call(user)

    inventory = PersonalizedFeed::Feed::Prepare.inventory(user.id)
    expect(inventory[:candidates].map { |candidate| candidate[:topic_id] }).not_to include(
      archive.id,
    )
    expect(PersonalizedFeed::Feed::Metrics.summary).to include(
      preparations: 1,
      archive_preparations: 0,
    )

    (recent + [related]).each do |topic|
      TopicUser.change(user.id, topic.id, notification_level: TopicUser.notification_levels[:muted])
    end
    freeze_time(6.minutes.from_now)
    PersonalizedFeed::Feed::Prepare.call(user)

    expect(TopicQuery.new(user).list_personalized.topics.map(&:id)).to eq([seed.id, archive.id])
    expect(PersonalizedFeed::Feed::Metrics.summary).to include(
      preparations: 2,
      archive_preparations: 1,
      first_page_archive_topics: 1,
    )
  end
end
