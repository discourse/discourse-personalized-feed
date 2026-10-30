# frozen_string_literal: true

module PersonalizedFeed::CollaborativeBenchmarkHelpers
  def probe(label)
    queries = []
    callback = ->(*args) do
      payload = args.last
      unless payload[:cached] || %w[SCHEMA TRANSACTION].include?(payload[:name])
        queries << payload[:sql]
      end
    end
    started = Process.clock_gettime(Process::CLOCK_MONOTONIC)
    result = nil
    ActiveSupport::Notifications.subscribed(callback, /\Asql\.(active_record|mini_sql)\z/) do
      result = yield
    end
    measurement = {
      ms: ((Process.clock_gettime(Process::CLOCK_MONOTONIC) - started) * 1000).round(2),
      sql: queries.length,
      writes: queries.count { |query| query.match?(/\A\s*(INSERT|UPDATE|DELETE)/i) },
      candidates: result.length,
    }
    puts "PF_COLLABORATIVE_PROBE #{label} #{measurement.to_json}"
    [result, queries, measurement]
  end

  def scan_nodes(node)
    own =
      if node["Node Type"].include?("Scan")
        [node.slice("Node Type", "Relation Name", "Index Name", "Actual Rows", "Actual Loops")]
      else
        []
      end
    own + (node["Plans"] || []).flat_map { |child| scan_nodes(child) }
  end
end

RSpec.describe PersonalizedFeed::Collaborative::Neighbors do
  include PersonalizedFeed::CollaborativeBenchmarkHelpers

  it "reports local cold and warm retrieval and preparation on a synthetic connected graph" do
    freeze_time
    SiteSetting.personalized_feed_enabled = true
    SiteSetting.personalized_feed_allowed_groups = Group::AUTO_GROUPS[:trust_level_0].to_s
    SiteSetting.personalized_feed_collaborative_groups = Group::AUTO_GROUPS[:trust_level_0].to_s
    SiteSetting.ai_embeddings_enabled = false
    reader = Fabricate(:user, refresh_auto_groups: true)
    likers = Fabricate.times(100, :user)
    topics = Fabricate.times(100, :topic_with_op)
    post_ids = Post.where(topic: topics).pluck(:topic_id, :id).to_h
    random = Random.new(17)
    actions =
      likers.flat_map do |liker|
        topics
          .sample(20, random:)
          .map do |topic|
            {
              user_id: liker.id,
              post_id: post_ids.fetch(topic.id),
              post_action_type_id: PostActionType.types[:like],
              created_at: Time.current,
              updated_at: Time.current,
            }
          end
      end
    PostAction.insert_all!(actions)
    topics.each do |topic|
      topic.update_column(
        :like_count,
        actions.count { |action| action[:post_id] == post_ids[topic.id] },
      )
    end
    DB.exec("ANALYZE post_actions, posts, topics")
    seed = topics.first
    puts "PF_COLLABORATIVE_FIXTURE #{({ topics: topics.length, likers: likers.length, likes: actions.length, seed_likers: actions.count { |action| action[:post_id] == post_ids[seed.id] } }).to_json}"

    graph_query = nil
    3.times do
      Discourse.cache.clear
      ids, queries, measurement = probe("neighbors_cold") { described_class.call(seed) }
      graph_query ||= queries.find { |query| query.include?("WITH seed_actions AS MATERIALIZED") }
      expect(ids.length).to be_between(1, described_class::LIMIT)
      expect(measurement[:writes]).to eq(0)
    end
    3.times do
      ids, queries, measurement = probe("neighbors_warm") { described_class.call(seed) }
      expect(ids.length).to be_between(1, described_class::LIMIT)
      expect(measurement[:writes]).to eq(0)
      expect(queries.grep(/WITH seed_actions AS MATERIALIZED/)).to be_empty
    end

    expect(graph_query).to be_present
    plan = DB.query_single("EXPLAIN (ANALYZE, BUFFERS, FORMAT JSON) #{graph_query}").first.first
    puts "PF_COLLABORATIVE_PLAN #{plan.slice("Planning Time", "Execution Time").merge(scans: scan_nodes(plan.fetch("Plan"))).to_json}"

    topics
      .first(3)
      .each do |topic|
        TopicUser.create!(
          user: reader,
          topic:,
          total_msecs_viewed: 30_000,
          last_visited_at: Time.current,
        )
      end
    PersonalizedFeed::State.activate(reader)
    3.times do |index|
      freeze_time(6.minutes.from_now) if index.positive?
      Discourse.cache.clear if index.zero?
      candidates, =
        probe(index.zero? ? "prepare_cold" : "prepare_warm") do
          PersonalizedFeed::Feed::Prepare.call(reader)
          PersonalizedFeed::Feed::Prepare.inventory(reader.id).fetch(:candidates)
        end
      expect(candidates.length).to be_between(1, 300)
    end
  end
end
