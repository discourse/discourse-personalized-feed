# frozen_string_literal: true
RSpec.describe "Activity-based personalized topic list" do
  fab!(:user) { Fabricate(:user, refresh_auto_groups: true) }
  fab!(:topic, :topic_with_op)

  before do |example|
    SiteSetting.personalized_feed_enabled = true
    SiteSetting.personalized_feed_allowed_groups = Group::AUTO_GROUPS[:trust_level_0].to_s
    sign_in(user) unless example.metadata[:anonymous]
  end

  def topics
    response.parsed_body.dig("topic_list", "topics")
  end

  def ranked(*records)
    records.map do |t|
      { topic_id: t.id, category_id: t.category_id, score: 1.0, source: "semantic" }
    end
  end

  def build_limiter(limited_user = user)
    RateLimiter.new(limited_user, "personalized-feed-build", 60, 1.minute)
  end

  it "returns an empty standard list before personalized recommendations are ready" do
    get "/personalized.json"
    expect(response.status).to eq(200)
    expect(topics).to be_empty
    expect(PersonalizedFeed::Feed::Metrics.summary[:served]).to eq(topics.length)
    expect(PersonalizedFeed::Feed::Metrics.summary[:exposed]).to eq(0)
    expect(PersonalizedFeed::State.read(user.id, "pending", {})).to be_empty
  end

  it "fills a first visit with labeled popular topics that are not counted as personalized" do
    TopicHotScore.create!(topic:, score: 10)

    get "/personalized.json"

    expect(topics.map { |row| row.slice("id", "personalized_reasons") }).to eq(
      [{ "id" => topic.id, "personalized_reasons" => [{ "kind" => "popular" }] }],
    )
    expect(PersonalizedFeed::Feed::Metrics.summary).to include(
      first_page_topics: 1,
      personalized_first_page_topics: 0,
      semantic_empty_visits: 0,
    )
  end

  it "gates access" do
    SiteSetting.personalized_feed_allowed_groups = Group::AUTO_GROUPS[:staff].to_s
    get "/personalized.json"
    expect(response.status).to eq(404)
  end

  describe "GET /personalized.json for a returning reader" do
    it "serves an eight-day-old pool while a background job prepares the next visit" do
      freeze_time
      related = Fabricate(:topic_with_op)
      replacement = Fabricate(:topic_with_op)
      private_topic = Fabricate(:topic_with_op)
      muted = Fabricate(:topic_with_op)
      dismissed = Fabricate(:topic_with_op)
      PersonalizedFeed::Semantic::Neighbors.stubs(:model_key).returns("test-model")
      PersonalizedFeed::Semantic::Neighbors.stubs(:call).returns([replacement.id])
      TopicUser.create!(user:, topic:, total_msecs_viewed: 30_000, last_visited_at: Time.current)
      store_inventory(
        user.id,
        {
          candidates:
            [related, private_topic, muted, dismissed].map do |candidate|
              { topic_id: candidate.id, score: 1.0, seed_id: topic.id }
            end,
          prepared_at: 8.days.ago.to_i,
        },
      )
      private_topic.update!(category: Fabricate(:private_category, group: Fabricate(:group)))
      TopicUser.change(user.id, muted.id, notification_level: TopicUser.notification_levels[:muted])
      PersonalizedFeed::Feedback.create!(user:, topic: dismissed, dismissed: true)

      expect { get "/personalized.json" }.to change { Jobs::PersonalizedFeedPrepare.jobs.size }.by(
        1,
      )

      expect(response.status).to eq(200)
      expect(topics.map { |row| row["id"] }).to eq([related.id])
      expect(topics.first).to include(
        "id" => related.id,
        "personalized_reasons" => [{ "kind" => "semantic" }],
      )
      first_page = topics
      snapshot = topics.first["personalized_snapshot"]
      job_args = Jobs::PersonalizedFeedPrepare.jobs.last["args"].first.symbolize_keys
      Jobs::PersonalizedFeedPrepare.new.execute(job_args)

      get "/personalized.json", params: { snapshot: }
      expect(response.status).to eq(200)
      expect(topics).to eq(first_page)

      expect { get "/personalized.json" }.not_to change { Jobs::PersonalizedFeedPrepare.jobs.size }
      expect(response.status).to eq(200)
      expect(topics.first).to include(
        "id" => replacement.id,
        "personalized_reasons" => [{ "kind" => "semantic" }],
      )
    end
  end

  it "requires login", anonymous: true do
    get "/personalized.json"
    expect(response.status).to eq(403)
  end

  describe "archive backfill" do
    it "keeps archived-age topics off every page when a reader has a full recent first page" do
      freeze_time
      TopicQuery.any_instance.stubs(:per_page_setting).returns(2)
      recent = Fabricate(:topic_with_op, last_posted_at: 25.days.ago)
      archive = Fabricate(:topic_with_op, last_posted_at: 4.years.ago, bumped_at: Time.current)
      PersonalizedFeed::Semantic::Neighbors.stubs(:model_key).returns("test-model")
      store_inventory(
        user.id,
        {
          candidates:
            [topic, recent, archive].map { |candidate| { topic_id: candidate.id, score: 1.0 } },
          prepared_at: 8.days.ago.to_i,
        },
      )

      get "/personalized.json"
      expect(response.status).to eq(200)
      expect(topics.map { |row| row["id"] }).to contain_exactly(topic.id, recent.id)
      expect(response.parsed_body.dig("topic_list", "more_topics_url")).to be_nil
      snapshot = topics.first["personalized_snapshot"]
      get "/personalized.json", params: { snapshot:, cursor: 2 }
      expect(topics).to be_empty
      expect(PersonalizedFeed::Feed::Metrics.summary).to include(
        freshness_measured_visits: 1,
        first_page_recent_topics: 2,
        first_page_archive_topics: 0,
      )

      TopicUser.change(
        user.id,
        recent.id,
        notification_level: TopicUser.notification_levels[:muted],
      )
      get "/personalized.json"
      expect(topics.map { |row| row["id"] }).to eq([topic.id, archive.id])
      expect(PersonalizedFeed::Feed::Metrics.summary).to include(
        freshness_measured_visits: 2,
        first_page_recent_topics: 3,
        first_page_archive_topics: 1,
      )
    end

    it "keeps a reader's archive matches ahead of popular fill" do
      freeze_time
      TopicQuery.any_instance.stubs(:per_page_setting).returns(2)
      archive = Fabricate(:topic_with_op, last_posted_at: 4.years.ago, bumped_at: Time.current)
      popular = Fabricate.times(2, :topic_with_op)
      popular.each_with_index do |fill, index|
        TopicHotScore.create!(topic: fill, score: 10 - index)
      end
      PersonalizedFeed::Semantic::Neighbors.stubs(:model_key).returns("test-model")
      store_inventory(user.id, { candidates: [{ topic_id: archive.id, score: 1.0 }] })

      get "/personalized.json"

      expect(topics.map { |row| row["id"] }).to eq([archive.id, popular.first.id])
    end

    it "counts the four disjoint last-post age ranges on delivered first pages" do
      freeze_time
      aged_topics =
        [100, 250, 1000].map do |days|
          Fabricate(:topic_with_op, last_posted_at: days.days.ago, bumped_at: Time.current)
        end
      PersonalizedFeed::Semantic::Neighbors.stubs(:model_key).returns("test-model")
      store_inventory(
        user.id,
        {
          candidates:
            ([topic] + aged_topics).map { |candidate| { topic_id: candidate.id, score: 1.0 } },
        },
      )

      get "/personalized.json"
      expect(response.status).to eq(200)
      expect(PersonalizedFeed::Feed::Metrics.summary).to include(
        freshness_measured_visits: 1,
        first_page_recent_topics: 1,
        first_page_mid_age_topics: 1,
        first_page_older_topics: 1,
        first_page_archive_topics: 1,
      )
    end
  end

  describe "fresh-build rate limiting" do
    before do
      RateLimiter.enable
      build_limiter.clear!
    end

    after do
      build_limiter.clear!
      RateLimiter.disable
    end

    it "rejects an over-limit fresh build before building" do
      59.times { build_limiter.performed! }
      PersonalizedFeed::Feed::Build.expects(:call).once.returns(ranked(topic))

      get "/personalized.json"
      expect(response.status).to eq(200)
      get "/personalized.json"
      expect(response.status).to eq(429)
    end

    it "does not count snapshot pagination requests" do
      PersonalizedFeed::Feed::Build.expects(:call).once.returns(ranked(topic))
      snapshot = PersonalizedFeed::Feed::Snapshot.fetch(user)
      60.times { build_limiter.performed! }

      get "/personalized.json", params: { snapshot: snapshot[:token], cursor: 0 }

      expect(response.status).to eq(200)
      expect(build_limiter.remaining).to eq(0)
    end

    it "checks access and cursor validity before rate limiting" do
      PersonalizedFeed::Feed::Build.expects(:call).never
      60.times { build_limiter.performed! }

      SiteSetting.personalized_feed_allowed_groups = Group::AUTO_GROUPS[:staff].to_s
      get "/personalized.json"
      expect(response.status).to eq(404)

      SiteSetting.personalized_feed_allowed_groups = Group::AUTO_GROUPS[:trust_level_0].to_s
      get "/personalized.json", params: { cursor: PersonalizedFeed::Feed::Build::LIMIT + 1 }
      expect(response.status).to eq(400)
    end

    it "checks authentication before rate limiting", anonymous: true do
      anonymous_limiter = build_limiter(nil)
      anonymous_limiter.clear!

      get "/personalized.json"

      expect(response.status).to eq(403)
      expect(anonymous_limiter.remaining).to eq(60)
    ensure
      anonymous_limiter&.clear!
    end
  end

  it "backfills filtered first-page rows and keeps an immutable cursor across pages" do
    TopicQuery.any_instance.stubs(:per_page_setting).returns(2)
    private_topic =
      Fabricate(:topic_with_op, category: Fabricate(:private_category, group: Fabricate(:group)))
    muted = Fabricate(:topic_with_op)
    TopicUser.change(user.id, muted.id, notification_level: TopicUser.notification_levels[:muted])
    second = Fabricate(:topic_with_op)
    third = Fabricate(:topic_with_op)
    PersonalizedFeed::Feed::Build
      .expects(:call)
      .once
      .returns(ranked(private_topic, muted, topic, second, third))
    get "/personalized.json"
    expect(response.status).to eq(200)
    expect(topics.map { |t| t["id"] }).to eq([topic.id, second.id])
    url = response.parsed_body.dig("topic_list", "more_topics_url")
    expect(url).to include("cursor=4")
    get url
    expect(response.status).to eq(200)
    expect(topics.map { |t| t["id"] }).to eq([third.id])
    expect(response.parsed_body.dig("topic_list", "more_topics_url")).to be_nil
  end

  it "rechecks permission after a snapshot is created" do
    PersonalizedFeed::Semantic::Neighbors.stubs(:model_key).returns("test-model")
    store_inventory(user.id, { candidates: [{ topic_id: topic.id, score: 1.0 }] })
    snapshot = PersonalizedFeed::Feed::Snapshot.fetch(user)
    topic.update!(category: Fabricate(:private_category, group: Fabricate(:group)))
    get "/personalized.json", params: { snapshot: snapshot[:token] }
    expect(topics).to be_empty
  end

  it "does not let another user reuse a snapshot" do
    token =
      PersonalizedFeed::Feed::Snapshot.fetch(Fabricate(:user, refresh_auto_groups: true))[:token]
    get "/personalized.json", params: { snapshot: token }
    expect(response.status).to eq(404)
  end

  it "requires refresh when the snapshot expires instead of mixing rankings" do
    get "/personalized.json", params: { snapshot: "a" * 32, cursor: 1 }
    expect(response.status).to eq(404)
  end

  it "records only issued exposures, idempotently, without learning from them" do
    PersonalizedFeed::Semantic::Neighbors.stubs(:model_key).returns("test-model")
    store_inventory(user.id, { candidates: [{ topic_id: topic.id, score: 1.0 }] })
    get "/personalized.json"
    snapshot = topics.first["personalized_snapshot"]
    payload = { events: [{ topic_id: topic.id, snapshot:, kind: "exposed" }] }
    2.times { post "/personalized-feed/events.json", params: payload }
    expect(response.status).to eq(204)
    expect(PersonalizedFeed::Feed::Metrics.summary[:exposed]).to eq(1)
    expect(PersonalizedFeed::State.read(user.id, "pending", {})).to be_empty
    post "/personalized-feed/events.json",
         params: {
           events: [{ topic_id: topic.id, snapshot: "forged", kind: "opened" }],
         }
    expect(PersonalizedFeed::Feed::Metrics.summary[:opened]).to eq(0)
    post "/personalized-feed/events.json",
         params: {
           events: [{ topic_id: topic.id, snapshot:, kind: "opened" }],
         }
    expect(PersonalizedFeed::Feed::Metrics.summary[:opened]).to eq(1)
  end

  it "dismisses a topic across every source and supports undo" do
    PersonalizedFeed::Semantic::Neighbors.stubs(:model_key).returns("test-model")
    store_inventory(user.id, { candidates: [{ topic_id: topic.id, score: 1.0 }] })
    put "/personalized-feed/feedback/#{topic.id}.json", params: { mode: "dismiss" }
    expect(response.status).to eq(200)
    get "/personalized.json"
    expect(topics.map { |t| t["id"] }).not_to include(topic.id)
    put "/personalized-feed/feedback/#{topic.id}.json", params: { mode: "undo" }
    get "/personalized.json"
    expect(topics.map { |t| t["id"] }).to include(topic.id)
  end

  it "does not accept feedback on private topics" do
    private_topic =
      Fabricate(:topic_with_op, category: Fabricate(:private_category, group: Fabricate(:group)))
    put "/personalized-feed/feedback/#{private_topic.id}.json", params: { mode: "dismiss" }
    expect(response.status).to eq(404)
  end

  it "serves recommendations and captures reading despite a legacy per-user opt-out" do
    user.custom_fields["personalized_feed_opted_out"] = true
    user.save_custom_fields
    Discourse.redis.hset(PersonalizedFeed::State.key(user.id), "enabled", "0")
    PersonalizedFeed::Semantic::Neighbors.stubs(:model_key).returns("test-model")
    store_inventory(user.id, { candidates: [{ topic_id: topic.id, score: 1.0 }] })

    get "/personalized.json"

    expect(response.status).to eq(200)
    expect(topics.map { |row| row["id"] }).to include(topic.id)
    PersonalizedFeed::Activity::RecordReading.call(
      user_id: user.id,
      topic_id: topic.id,
      msecs: 30_000,
    )
    expect(PersonalizedFeed::State.read(user.id, "pending", {})).to be_present
    get "/personalized-feed/status.json"
    expect(response.parsed_body["preparation_status"]).to eq("ready")
  end

  it "rejects malformed and oversized event batches" do
    post "/personalized-feed/events.json", params: { events: ["not-an-event"] }
    expect(response.status).to eq(400)
    post "/personalized-feed/events.json", params: { events: Array.new(51) { { kind: "exposed" } } }
    expect(response.status).to eq(400)
  end

  it "keeps feedback independent and exposes eligible evidence only" do
    put "/personalized-feed/feedback/#{topic.id}.json", params: { mode: "more" }
    expect(response.status).to eq(200)
    get "/personalized-feed/preferences.json"
    expect(response.status).to eq(200)
    expect(response.parsed_body["seeds"].map { |seed| seed["id"] }).to include(topic.id)
    put "/personalized-feed/feedback/#{topic.id}.json", params: { mode: "exclude_seed" }
    feedback = PersonalizedFeed::Feedback.find_by(user:, topic:)
    expect(feedback.affinity).to eq(1)
    expect(feedback.excluded_seed).to eq(true)
    get "/personalized-feed/preferences.json"
    expect(response.parsed_body["seeds"].first["excluded"]).to eq(true)
    put "/personalized-feed/feedback/#{topic.id}.json", params: { mode: "automatic" }
    expect(feedback.reload.affinity).to eq(0)
  end

  it "measures eligible personalized availability and first-page contribution once per fresh visit" do
    TopicQuery.any_instance.stubs(:per_page_setting).returns(2)
    muted = Fabricate(:topic_with_op)
    TopicUser.change(user.id, muted.id, notification_level: TopicUser.notification_levels[:muted])
    private_topic =
      Fabricate(:topic_with_op, category: Fabricate(:private_category, group: Fabricate(:group)))
    dismissed = Fabricate(:topic_with_op)
    PersonalizedFeed::Feedback.create!(user:, topic: dismissed, dismissed: true)
    exploration = Fabricate(:topic_with_op)
    related = Fabricate(:topic_with_op)
    PersonalizedFeed::Feed::Build
      .stubs(:call)
      .yields([muted.id, private_topic.id, dismissed.id, topic.id, related.id])
      .returns(
        ranked(muted, private_topic, dismissed) + [{ topic_id: exploration.id, source: "fresh" }] +
          ranked(topic, related),
      )
    PersonalizedFeed::Feed::Metrics.record(user.id, sessions: 100)

    get "/personalized.json"
    expect(topics.map { |row| row["id"] }).to eq([exploration.id, topic.id])
    url = response.parsed_body.dig("topic_list", "more_topics_url")
    get url
    get url

    expect(PersonalizedFeed::Feed::Metrics.summary).to include(
      measured_visits: 1,
      eligible_personalized_visits: 1,
      personalized_first_page_topics: 1,
      first_page_topics: 2,
    )
    PersonalizedFeed::Feed::Build
      .stubs(:call)
      .yields([muted.id, private_topic.id, dismissed.id])
      .returns(ranked(muted, private_topic, dismissed))
    get "/personalized.json"
    expect(topics).to be_empty
    expect(PersonalizedFeed::Feed::Metrics.summary).to include(
      measured_visits: 2,
      eligible_personalized_visits: 1,
      personalized_first_page_topics: 1,
      first_page_topics: 2,
    )
  end

  it "counts eligible input candidates even when ranking truncation omits them" do
    related = Fabricate(:topic_with_op)
    PersonalizedFeed::Semantic::Neighbors.stubs(:model_key).returns("test-model")
    store_inventory(
      user.id,
      {
        candidates: [{ topic_id: related.id, score: 0.01, seed_id: topic.id }],
        model: "test-model",
        prepared_at: Time.current.to_i,
      },
    )

    stub_const(PersonalizedFeed::Feed::Build, :LIMIT, 0) { get "/personalized.json" }

    expect(topics).to be_empty
    expect(PersonalizedFeed::Feed::Metrics.summary).to include(
      measured_visits: 1,
      eligible_personalized_visits: 1,
      personalized_first_page_topics: 0,
      first_page_topics: 0,
    )
  end

  it "shows saved evidence without bootstrapping reading history in preferences" do
    TopicUser.create!(user:, topic:, total_msecs_viewed: 30_000, last_visited_at: Time.current)

    get "/personalized-feed/preferences.json"

    expect(response.status).to eq(200)
    expect(response.parsed_body["seeds"]).to be_empty
    expect(PersonalizedFeed::UserState.where(user:)).not_to exist
  end
end
