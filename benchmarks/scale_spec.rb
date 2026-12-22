# frozen_string_literal: true

require_relative "probe"

# Deliberately opt in. Use a disposable migrated test database. Rollback
# removes rows, but these inserts still consume disk and advance sequences.
module PersonalizedFeed::GeneratedForum
  def build_forum(count, categories, tags)
    DB.exec(<<~SQL, count:, categories: categories.map(&:id), tags: tags.map(&:id))
      CREATE TEMP TABLE pf_fixture ON COMMIT DROP AS
      SELECT i,
             nextval('topics_id_seq')::integer AS topic_id,
             nextval('posts_id_seq')::integer AS post_id,
             (ARRAY[:categories])[1 + i % 10] AS category_id,
             (ARRAY[:tags])[1 + i % 23] AS tag_id,
             CURRENT_TIMESTAMP - (((i * 79) % 525600) * INTERVAL '1 minute') AS activity,
             100000 + i % 5000 AS author_id
      FROM generate_series(1, :count) i
    SQL
    DB.exec(<<~SQL)
      INSERT INTO users (id, username, username_lower, trust_level, created_at, updated_at)
      SELECT i, 'reader' || i, 'reader' || i, 1, CURRENT_TIMESTAMP, CURRENT_TIMESTAMP
      FROM generate_series(100000, 104999) i
    SQL
    DB.exec(<<~SQL)
      INSERT INTO topics (
        id, title, slug, user_id, last_post_user_id, category_id, posts_count, highest_post_number,
        highest_staff_post_number, created_at, updated_at, last_posted_at, bumped_at, like_count
      )
      SELECT topic_id, 'Discussion ' || i, 'discussion-' || i, author_id, author_id, category_id,
        1, 1, 1, activity, activity, activity, activity, CASE WHEN i = 1 THEN 300 ELSE 20 END
      FROM pf_fixture
    SQL
    DB.exec(<<~SQL)
      INSERT INTO posts (
        id, topic_id, user_id, post_number, raw, cooked, created_at, updated_at, last_version_at
      )
      SELECT post_id, topic_id, author_id, 1, 'Example', '<p>Example</p>', activity, activity, activity
      FROM pf_fixture
    SQL
    DB.exec(<<~SQL)
      INSERT INTO topic_tags (topic_id, tag_id, created_at, updated_at)
      SELECT topic_id, tag_id, activity, activity FROM pf_fixture
    SQL
    DB.exec(<<~SQL)
      INSERT INTO topic_hot_scores (topic_id, score, created_at, updated_at)
      SELECT topic_id, ((i * 71) % 10007) / 10007.0, activity, activity FROM pf_fixture
    SQL
    DB.exec(<<~SQL, like: PostActionType.types[:like])
      INSERT INTO post_actions (post_id, user_id, post_action_type_id, created_at, updated_at)
      SELECT post_id, 100000 + (i * 137 + i / 17 + n * 859) % 5000, :like,
             GREATEST(activity, CURRENT_TIMESTAMP - ((i + n) % 179) * INTERVAL '1 day'), CURRENT_TIMESTAMP
      FROM pf_fixture
      CROSS JOIN LATERAL generate_series(1, CASE WHEN i = 1 THEN 300 ELSE 20 END) n
    SQL
    DB.exec(
      "ANALYZE topics, posts, topic_tags, topic_hot_scores, post_actions, users, categories, shared_drafts, topic_users, category_users, tags",
    )
  end

  def store_vectors
    definition = Fabricate(:embedding_definition, dimensions: 384)
    SiteSetting.discourse_ai_enabled = true
    SiteSetting.ai_embeddings_selected_model = definition.id
    SiteSetting.ai_embeddings_enabled = true
    DB.exec("SELECT setseed(0.627)")
    DB.exec(
      <<~SQL,
      INSERT INTO ai_topics_embeddings (
        topic_id, model_id, model_version, strategy_id, strategy_version, digest,
        embeddings, created_at, updated_at
      )
      SELECT topic_id, :model, :version, :strategy, :strategy_version, 'fixture-' || i,
             ARRAY(SELECT (random() * 2 - 1)::real FROM generate_series(1,384) WHERE i > 0)::halfvec(384),
             activity, activity FROM pf_fixture
    SQL
      model: definition.id,
      version: definition.version,
      strategy: definition.strategy_id,
      strategy_version: definition.strategy_version,
    )
    DiscourseAi::Embeddings::Schema.prepare_search_indexes(definition)
    DB.exec("ANALYZE ai_topics_embeddings")
  end

  def report_plans(queries)
    {
      graph: /WITH seed_actions AS MATERIALIZED/,
      vectors_latest: [/WITH candidates AS .*ai_topics_embeddings/, 0],
      vectors_middle: [/WITH candidates AS .*ai_topics_embeddings/, 1],
      vectors_older: [/WITH candidates AS .*ai_topics_embeddings/, 2],
      graph_popular: [/WITH seed_actions AS MATERIALIZED/, 11],
      hot: /SELECT .*JOIN topic_hot_scores /,
      recent: /SELECT .*ORDER BY COALESCE\(topics.last_posted_at, topics.created_at\) DESC/,
    }.each do |name, pattern|
      regex, index = Array(pattern)
      query = queries.select { |sql| sql.squish.match?(regex) }[index || 0]
      next unless query && !query.match?(/\$\d+/)
      root = DB.query_single("EXPLAIN (ANALYZE, BUFFERS, FORMAT JSON) #{query}").first.first
      puts "PF_EXPLAIN_#{name} #{root.to_json}" if ENV["PF_EXPLAIN"] == "1"
      indexes = root.to_json.scan(/"Index Name":"([^"]+)"/).flatten.uniq
      puts "PF_PLAN #{name} #{root.slice("Planning Time", "Execution Time").merge(indexes:).to_json}"
    end
  end

  def measure_active_discussions(reader, replies)
    DB.exec(<<~SQL, limit: PersonalizedFeed::Feed::Momentum::BACKGROUND)
      CREATE TEMP TABLE pf_busy ON COMMIT DROP AS
      SELECT topic_id, i, activity,
             ROW_NUMBER() OVER (ORDER BY (i <= 12) DESC, activity DESC, i) AS position
      FROM pf_fixture ORDER BY position LIMIT :limit
    SQL
    DB.exec(<<~SQL, replies:, now: Time.current)
      INSERT INTO posts (
        topic_id, user_id, post_number, raw, cooked, created_at, updated_at, last_version_at
      )
      SELECT topic_id, 100000 + (i * 17 + n * 3) % 5000, n + 1, 'Reply', '<p>Reply</p>',
             GREATEST(activity, :now::timestamp - (position * 15 + 2 * (:replies - n)) * INTERVAL '1 second'),
             CURRENT_TIMESTAMP, CURRENT_TIMESTAMP
      FROM pf_busy CROSS JOIN generate_series(1, :replies) n
    SQL
    DB.exec(<<~SQL, replies:, now: Time.current)
      UPDATE topics SET
        posts_count = :replies + 1, highest_post_number = :replies + 1,
        highest_staff_post_number = :replies + 1,
        last_posted_at = GREATEST(activity, :now::timestamp - position * INTERVAL '15 seconds')
      FROM pf_busy WHERE topics.id = pf_busy.topic_id
    SQL
    DB.exec("ANALYZE posts, topics")
    window = PersonalizedFeed::Feed::TopicWindow
    expect(window.summary).to be_nil
    probe("scale_latest_replies") { TopicQuery.new(reader).list_latest }
    baseline = probe("scale_personal_replies") { TopicQuery.new(reader).list_personalized }
    expect(baseline[:max_writes]).to eq(0)
    expect(PersonalizedFeed::Feed::Metrics.summary[:momentum_visits]).to eq(0)
    refresh = ->(_index) do
      Discourse.redis.del(window::QUEUED)
      window.request
    end
    probe("shared_activity", samples: 5, setup: refresh) do
      job = Jobs::PersonalizedFeedMomentum.jobs.last
      Jobs::PersonalizedFeedMomentum.new.execute(job["args"].first.symbolize_keys)
    end
    expect(window.summary).to include(active: PersonalizedFeed::Feed::Momentum::POOL, errors: [])
    key = window.current(PersonalizedFeed::Feed::Retrieval.model_key).fetch(:matrix)
    bytes =
      Discourse.redis.without_namespace.call("MEMORY", "USAGE", Discourse.redis.namespace_key(key))
    puts "PF_ACTIVITY #{window.summary.merge(replies_per_topic: replies, matrix_bytes: bytes).to_json}"
    page = probe("scale_personal_activity") { TopicQuery.new(reader).list_personalized }
    expect(page[:max_writes]).to eq(0)
    expect(PersonalizedFeed::Feed::Metrics.summary[:momentum_visits]).to eq(page[:samples])
  end
end

RSpec.describe PersonalizedFeed::Feed::Prepare, ".call" do
  include PersonalizedFeed::GeneratedForum
  include PersonalizedFeed::Probe

  it "compares cold and cached jobs, list cost and indexed retrieval on generated data" do
    skip "Set PF_SCALE to the number of topics in an isolated test DB" unless ENV["PF_SCALE"]
    freeze_time
    SiteSetting.personalized_feed_enabled = true
    SiteSetting.personalized_feed_allowed_groups = Group::AUTO_GROUPS[:trust_level_0].to_s
    SiteSetting.tagging_enabled = true
    SiteSetting.ai_embeddings_enabled = false if SiteSetting.respond_to?(:ai_embeddings_enabled=)
    samples = Integer(ENV.fetch("PF_PREPARATIONS", "1")).clamp(1, 100)
    readers = Fabricate.times(2 * samples, :user, refresh_auto_groups: true)
    reader = readers.last
    newcomer = Fabricate(:user, refresh_auto_groups: true)
    categories = Fabricate.times(10, :category)
    tags = Fabricate.times(23, :tag)
    count = Integer(ENV.fetch("PF_SCALE")).clamp(1000, 100_000)
    build_forum(count, categories, tags)
    store_vectors if ENV["PF_VECTORS"] == "1"
    seeds = DB.query_single("SELECT topic_id FROM pf_fixture WHERE i <= 12 ORDER BY i")
    readers.each do |member|
      seeds.each do |topic_id|
        TopicUser.create!(
          user: member,
          topic_id:,
          last_visited_at: Time.current,
          total_msecs_viewed: 60_000,
        )
      end
      PersonalizedFeed::State.enable_processing(member)
    end
    puts "PF_SCALE #{({ topics: count, likes: count * 20 + 280, vectors: ENV["PF_VECTORS"] == "1" }).to_json}"

    queries = []
    capture_first = true
    setup = ->(index) do
      Discourse.cache.clear
      capture_first = index.zero?
    end
    capture = ->(*args) { queries << args.last[:sql] if capture_first }
    ActiveSupport::Notifications.subscribed(capture, /\Asql\.(active_record|mini_sql)\z/) do
      probe("scale_cold", samples:, setup:) { |i| described_class.call(readers[i]) }
      capture_first = true
      TopicQuery.new(newcomer).list_personalized
    end
    expect(PersonalizedFeed::Feed::Metrics.summary).to include(
      seeds: samples * 12,
      matched_preparations: samples,
      partial_preparations: 0,
      fill_timeouts: 0,
    )
    report_plans(queries)
    if ENV["PF_LIKE_INDEX"] == "1"
      DB.exec(<<~SQL, like: PostActionType.types[:like])
        CREATE INDEX pf_like_index_probe ON post_actions (user_id, created_at DESC, id DESC)
          INCLUDE (post_id) WHERE post_action_type_id = :like AND deleted_at IS NULL
      SQL
      puts "PF_LIKE_INDEX #{DB.query_single("SELECT pg_relation_size('pf_like_index_probe')").first} bytes"
      report_plans(queries.select { |query| query.include?("WITH seed_actions AS MATERIALIZED") })
    end
    probe("scale_cached", samples:) { |i| described_class.call(readers[samples + i]) }
    expect(PersonalizedFeed::Feed::Metrics.summary).to include(
      seeds: samples * 24,
      matched_preparations: samples * 2,
      partial_preparations: 0,
    )
    expect(PersonalizedFeed::Feed::Prepare.inventory(reader)[:candidates].size).to be_between(
      30,
      300,
    )
    probe("scale_latest") { TopicQuery.new(reader).list_latest }
    probe("scale_personal") { TopicQuery.new(reader).list_personalized }
    probe("scale_new") { TopicQuery.new(newcomer).list_personalized }
    if ENV["PF_REPLIES"]
      measure_active_discussions(reader, Integer(ENV.fetch("PF_REPLIES")).clamp(10, 200))
    end
    report_storage(reader)
    expect(PersonalizedFeed::Feed::Metrics.summary[:fill_timeouts]).to eq(0)
  end
end
