# frozen_string_literal: true

return unless defined?(::DiscourseAi::Embeddings)

RSpec.describe "Unified personalized recommendations" do
  fab!(:reader) { Fabricate(:user, refresh_auto_groups: true) }
  fab!(:seed, :topic_with_op)
  fab!(:semantic_only, :topic_with_op)
  fab!(:combined, :topic_with_op)
  fab!(:likes_only, :topic_with_op)
  fab!(:definition) { Fabricate(:embedding_definition, dimensions: 3) }

  before do
    freeze_time
    SiteSetting.personalized_feed_enabled = true
    SiteSetting.personalized_feed_allowed_groups = Group::AUTO_GROUPS[:trust_level_0].to_s
    SiteSetting.discourse_ai_enabled = true
    SiteSetting.ai_embeddings_selected_model = definition.id
    SiteSetting.ai_embeddings_enabled = true
    schema = DiscourseAi::Embeddings::Schema.for(Topic)
    [seed, semantic_only].each { |topic| schema.store(topic, [1.0, 0, 0], "test-#{topic.id}") }
    schema.store(combined, [0.8, 0.6, 0], "test-combined")
    likers = Fabricate.times(2, :user)
    [seed, combined, likes_only].each do |topic|
      likers.each { |liker| Fabricate(:post_action, user: liker, post: topic.first_post) }
    end
    PersonalizedFeed::State.enable_processing(reader)
    TopicUser.create!(
      user: reader,
      topic: seed,
      total_msecs_viewed: 45_000,
      last_visited_at: Time.current,
    )
  end

  it "puts a corroborated discussion first in one pool of vector and shared-like matches" do
    PersonalizedFeed::Feed::Prepare.call(reader)

    candidates = PersonalizedFeed::Feed::Prepare.inventory(reader)[:candidates]
    expect(candidates.pluck(:topic_id)).to contain_exactly(
      semantic_only.id,
      combined.id,
      likes_only.id,
    )
    expect(candidates.first[:topic_id]).to eq(combined.id)
    expect(candidates.first[:signals].pluck(:kind)).to contain_exactly("semantic", "collaborative")

    page = TopicQuery.new(reader).list_personalized.topics
    expect(page.pluck(:id)).to contain_exactly(semantic_only.id, combined.id, likes_only.id)
    expect(page.first.id).to eq(combined.id)
    expect(page.first.personalized_reasons.first).to include(seed_title: seed.title)
    PersonalizedFeed::Feed::Snapshot.events(
      reader.id,
      [{ topic_id: combined.id, snapshot: page.first.personalized_snapshot, kind: "opened" }],
    )
    PersonalizedFeed::Activity::RecordReading.call(
      user_id: reader.id,
      topic_id: combined.id,
      msecs: 30_000,
    )
    expect(PersonalizedFeed::Feed::Metrics.summary).to include(
      combined_topics_reads: 1,
      semantic_topics_reads: 0,
      collaborative_topics_reads: 0,
      semantic_topics_served: 1,
      combined_topics_served: 1,
      collaborative_topics_served: 1,
      personalized_first_page: 3,
      seeds: 1,
      embedding_seeds: 1,
      embedded_seeds: 1,
      semantic_matched_seeds: 1,
      collaborative_matched_seeds: 1,
    )
  end

  it "keeps the shared-like path when an embedding is missing and reports actual coverage" do
    other = Fabricate(:topic_with_op)
    PersonalizedFeed::Feedback.create!(user: reader, topic: other, affinity: 1)
    PersonalizedFeed::Feed::Prepare.call(reader)
    expect(PersonalizedFeed::Feed::Metrics.summary).to include(
      seeds: 2,
      embedding_seeds: 2,
      embedded_seeds: 1,
      semantic_matched_seeds: 1,
      collaborative_matched_seeds: 1,
    )
  end

  it "keeps similarities aligned with activity and participant overlap across missing vectors" do
    other = Fabricate(:topic_with_op)
    schema = DiscourseAi::Embeddings::Schema.for(Topic)
    # The two vertical vectors cancel, leaving a center of [0.5, 0, 0].
    schema.store(combined, [0, 1, 0], "vertical")
    schema.store(other, [0, -1, 0], "opposite")
    participants = Fabricate.times(2, :user)
    [combined, likes_only, seed, semantic_only, other].each_with_index do |topic, index|
      posted_at = (index + 1).minutes.ago
      authors = [seed, semantic_only].include?(topic) ? participants : [Fabricate(:user)]
      authors.each { |author| Fabricate(:post, topic:, user: author, created_at: posted_at) }
      topic.update!(last_posted_at: posted_at)
    end

    window = PersonalizedFeed::Feed::TopicWindow
    window.request
    job = Jobs::PersonalizedFeedMomentum.jobs.last
    Jobs::PersonalizedFeedMomentum.new.execute(job["args"].first.symbolize_keys)

    data = window.current(PersonalizedFeed::Feed::Retrieval.model_key)
    packed = Discourse.redis.hget(data.fetch(:matrix), seed.id)
    pairs = PersonalizedFeed::Feed::Momentum.unpack(packed)
    expect(data[:activity].keys.zip(pairs).to_h).to include(
      combined.id => [0.0, 0.0],
      likes_only.id => [nil, 0.0],
      seed.id => [nil, 0.0],
      semantic_only.id => [0.5, a_value > 0],
      other.id => [0.0, 0.0],
    )
  end

  it "includes a newly embedded discussion between preparations and rejects stale model revisions" do
    window = PersonalizedFeed::Feed::TopicWindow
    store_inventory(reader.id, candidates: [])
    PersonalizedFeed::Feedback.create!(user: reader, topic: seed, affinity: 1)
    other = Fabricate(:topic_with_op)
    schema = DiscourseAi::Embeddings::Schema.for(Topic)
    schema.store(other, [0, 0, 1], "unrelated")
    [seed, semantic_only, combined, other].each do |topic|
      Fabricate(:post, topic:, created_at: 5.minutes.ago)
    end
    window.request
    job = Jobs::PersonalizedFeedMomentum.jobs.last
    Jobs::PersonalizedFeedMomentum.new.execute(job["args"].first.symbolize_keys)
    expect(window.summary).to include(active: 4, sparse: false, errors: [])
    page = TopicQuery.new(reader).list_personalized.topics
    expect(page.first.id).to eq(semantic_only.id)
    expect(page.first.personalized_reasons).to eq([{ kind: "semantic", seed_title: seed.title }])
    expect(page.map(&:id)).not_to include(seed.id, other.id)

    definition.update!(version: definition.version + 1)
    expect(window.summary).to be_nil
    store_inventory(reader.id, candidates: [])
    Discourse.redis.del(window::QUEUED)
    window.request
    job = Jobs::PersonalizedFeedMomentum.jobs.last
    Jobs::PersonalizedFeedMomentum.new.execute(job["args"].first.symbolize_keys)
    expect(window.summary).to include(active: 4, errors: [])
    expect(TopicQuery.new(reader).list_personalized.topics).to be_empty
  end
end
