# frozen_string_literal: true

require_relative "probe"

RSpec.describe PersonalizedFeed::Feed::Prepare do
  include PersonalizedFeed::Probe

  it "measures full-seed preparation with both public likes and stored vectors" do
    skip "Requires the bundled Discourse AI plugin" unless defined?(DiscourseAi::Embeddings)
    freeze_time
    SiteSetting.personalized_feed_enabled = true
    SiteSetting.personalized_feed_allowed_groups = Group::AUTO_GROUPS[:trust_level_0].to_s
    SiteSetting.tagging_enabled = true
    definition = Fabricate(:embedding_definition, dimensions: 384)
    SiteSetting.discourse_ai_enabled = true
    SiteSetting.ai_embeddings_selected_model = definition.id
    SiteSetting.ai_embeddings_enabled = true
    schema = DiscourseAi::Embeddings::Schema.for(Topic)
    categories = Fabricate.times(6, :category)
    tags = Fabricate.times(8, :tag)
    random = Random.new(722)
    topics =
      Array.new(360) do |i|
        age = [1, 3, 10, 20, 45, 90, 140, 215, 320][i % 9]
        topic = Fabricate(:topic_with_op, category: categories[i % categories.size])
        topic.update_columns(last_posted_at: age.days.ago, created_at: age.days.ago)
        TopicTag.create!(tag: tags[i % tags.size], topic:)
        schema.store(topic, Array.new(384) { random.rand - 0.5 }, "probe-#{topic.id}")
        topic
      end
    posts = Post.where(topic: topics).pluck(:topic_id, :id).to_h
    likers = Fabricate.times(200, :user)
    likes =
      likers.flat_map do |liker|
        topics
          .sample(40, random:)
          .map do |topic|
            {
              user_id: liker.id,
              post_id: posts.fetch(topic.id),
              post_action_type_id: PostActionType.types[:like],
              created_at: Time.current,
              updated_at: Time.current,
            }
          end
      end
    PostAction.insert_all!(likes)
    totals = likes.pluck(:post_id).tally
    topics.each { |topic| topic.update_column(:like_count, totals.fetch(posts[topic.id], 0)) }
    DB.exec("ANALYZE post_actions, posts, topics, topic_tags, ai_topics_embeddings")
    samples = ENV.fetch("PF_PREPARATIONS", "5").to_i.clamp(1, 50)
    readers = Fabricate.times(samples * 2, :user, refresh_auto_groups: true)
    readers.each do |reader|
      topics
        .first(PersonalizedFeed::Activity::Seeds::LIMIT)
        .each do |seed|
          TopicUser.create!(
            user: reader,
            topic: seed,
            last_visited_at: Time.current,
            total_msecs_viewed: 60_000,
          )
        end
      PersonalizedFeed::State.enable_processing(reader)
    end
    cold =
      probe("unified_cold", samples:, setup: ->(_) { Discourse.cache.clear }) do |i|
        described_class.call(readers[i])
      end
    warm = probe("unified_warm", samples:) { |i| described_class.call(readers[samples + i]) }
    inventory = described_class.inventory(readers.last)
    expect(inventory[:candidates].size).to be_between(30, PersonalizedFeed::Feed::Build::LIMIT)
    expect(
      inventory[:candidates].flat_map { |row| row[:signals].pluck(:kind) }.uniq,
    ).to contain_exactly("collaborative", "semantic", "tag", "category")
    expect(warm[:max_sql]).to be < cold[:max_sql]
    expect(PersonalizedFeed::Feed::Metrics.summary).to include(
      embedded_seeds: 12 * samples * 2,
      collaborative_matched_seeds: 12 * samples * 2,
      partial_preparations: 0,
    )
    puts "PF_UNIFIED #{({ candidates: inventory[:candidates].size, prepared_json_bytes: inventory[:candidates].to_json.bytesize }).to_json}"
  end
end
