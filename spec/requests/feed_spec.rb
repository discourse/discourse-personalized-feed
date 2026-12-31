# frozen_string_literal: true
RSpec.describe "Activity-based personalized topic list" do
  fab!(:user) { Fabricate(:user, refresh_auto_groups: true) }
  fab!(:topic, :topic_with_op)
  fab!(:seed, :topic_with_op)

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
      {
        topic_id: t.id,
        category_id: t.category_id,
        score: 1.0,
        source: "personalized",
        signals: [{ kind: "semantic", seed_id: seed.id }],
        read_state: :unseen,
      }
    end
  end

  def build_limiter(limited_user = user)
    RateLimiter.new(limited_user, "personalized-feed-build", 60, 1.minute)
  end

  if Plugin::Instance.method_defined?(:register_homepage) &&
       Plugin::Instance
         .instance_method(:register_homepage)
         .parameters
         .any? { |_, name| name == :available }
    context "with For you selected as the homepage" do
      before do
        SiteSetting.has_login_hint = false
        SiteSetting.top_menu = "categories|latest|top"
        SiteSetting.default_homepage = "personalized"
      end

      it "loads the feed on the root route for an eligible member" do
        get "/"
        expect(response.status).to eq(200)
        expect(response.body).to include(
          '<meta name="discourse_current_homepage" content="personalized">',
        )
      end

      it "resolves the configured top menu for a member outside the pilot" do
        SiteSetting.personalized_feed_allowed_groups = Group::AUTO_GROUPS[:staff].to_s
        get "/"
        expect(response.status).to eq(200)
        expect(response.body).to include(
          '<meta name="discourse_current_homepage" content="categories">',
        )
        expect(PersonalizedFeed::Feed::Metrics.summary[:visits]).to eq(0)
      end

      it "keeps anonymous visitors on the first public list", :anonymous do
        SiteSetting.top_menu = "latest|categories|top"
        get "/"
        expect(response.status).to eq(200)
        expect(response.body).to include(
          '<meta name="discourse_current_homepage" content="latest">',
        )
        expect(PersonalizedFeed::Feed::Metrics.summary[:visits]).to eq(0)
      end
    end
  end

  it "returns an empty standard list before personalized recommendations are ready" do
    get "/personalized.json"
    expect(response.status).to eq(200)
    expect(topics).to be_empty
    expect(response.parsed_body.dig("topic_list", "personalized_feed_status")).to eq(
      "preparation_status" => "pending",
      "prepared_at" => nil,
    )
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
      empty_first_pages: 0,
      fill_only_visits: 1,
      pending_visits: 1,
    )
  end

  it "resolves each pending visit once when a preparation completes" do
    freeze_time
    PersonalizedFeed::Feedback.create!(user:, topic: seed, affinity: 1)
    PersonalizedFeed::Collaborative::Neighbors.stubs(:cached_ids).returns([topic.id])
    2.times { get "/personalized.json" }
    expect(PersonalizedFeed::Feed::Metrics.summary).to include(
      pending_visits: 2,
      empty_first_pages: 2,
    )
    args = Jobs::PersonalizedFeedPrepare.jobs.last["args"].first.symbolize_keys

    freeze_time 3.seconds.from_now
    2.times { Jobs::PersonalizedFeedPrepare.new.execute(args) }

    get "/personalized.json"
    expect(response.parsed_body.dig("topic_list", "personalized_feed_status")).to eq(
      "preparation_status" => "ready",
      "prepared_at" => Time.current.to_i,
    )
    get "/personalized.json", params: { snapshot: topics.first["personalized_snapshot"] }
    expect(response.parsed_body.fetch("topic_list")).not_to have_key("personalized_feed_status")
    metrics = PersonalizedFeed::Feed::Metrics.summary
    expect(metrics).to include(visits: 3, pending_visits: 2, pending_ready: 2, ready_visits: 1)
    expect(metrics[:timings][:wait]).to include(samples: 2, p95_ms: 5000)
    expect(metrics[:timings][:queue]).to include(samples: 1, p95_ms: 5000)
  end

  it "counts a completed preparation with no activity separately from a pending or empty visit" do
    get "/personalized.json"
    args = Jobs::PersonalizedFeedPrepare.jobs.last["args"].first.symbolize_keys
    Jobs::PersonalizedFeedPrepare.new.execute(args)
    get "/personalized.json"
    expect(
      response.parsed_body.dig("topic_list", "personalized_feed_status", "preparation_status"),
    ).to eq("no_history")
    expect(PersonalizedFeed::Feed::Metrics.summary).to include(
      visits: 2,
      pending_visits: 1,
      pending_no_history: 1,
      pending_ready: 0,
      empty_first_pages: 2,
      no_history_visits: 1,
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
      semantic_provider.stubs(:call).returns([replacement.id])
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
        "personalized_reasons" => [{ "kind" => "semantic", "seed_title" => topic.title }],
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
        "personalized_reasons" => [{ "kind" => "semantic", "seed_title" => topic.title }],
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
            [topic, recent, archive].map do |candidate|
              { topic_id: candidate.id, score: 1.0, seed_id: seed.id }
            end,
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
      store_inventory(
        user.id,
        { candidates: [{ topic_id: archive.id, score: 1.0, seed_id: seed.id }] },
      )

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
            ([topic] + aged_topics).map do |candidate|
              { topic_id: candidate.id, score: 1.0, seed_id: seed.id }
            end,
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
    store_inventory(user.id, { candidates: [{ topic_id: topic.id, score: 1.0, seed_id: seed.id }] })
    snapshot = PersonalizedFeed::Feed::Snapshot.fetch(user)
    topic.update!(category: Fabricate(:private_category, group: Fabricate(:group)))
    get "/personalized.json", params: { snapshot: snapshot[:token] }
    expect(topics).to be_empty
  end

  it "rechecks each explanation without disclosing the title of a restricted or muted seed" do
    seed.update!(title: "Original private recording techniques")
    other = Fabricate(:topic_with_op, title: "Choosing a microphone cable")
    signals = [
      { kind: "semantic", seed_id: seed.id, strength: 1.0 },
      { kind: "collaborative", seed_id: other.id, strength: 0.5 },
    ]
    store_inventory(user.id, candidates: [{ topic_id: topic.id, score: 1.5, signals: }])
    get "/personalized.json"
    expect(topics.first["personalized_reasons"].first).to include("seed_title" => seed.title)
    snapshot = topics.first["personalized_snapshot"]
    seed.update!(category: Fabricate(:private_category, group: Fabricate(:group)))
    get "/personalized.json", params: { snapshot: }
    expect(topics.first["personalized_reasons"]).to eq(
      [{ "kind" => "collaborative", "seed_title" => other.title }],
    )
    expect(response.body).not_to include(seed.title)
    TopicUser.change(user.id, other.id, notification_level: TopicUser.notification_levels[:muted])
    get "/personalized.json", params: { snapshot: }
    expect(topics).to be_empty
    expect(response.body).not_to include(other.title)
  end

  it "applies new category and tag mutes to candidates and their explanations on an open list" do
    SiteSetting.tagging_enabled = true
    SiteSetting.remove_muted_tags_from_latest = "always"
    muted_category = Fabricate(:category)
    muted_tag = Fabricate(:tag)
    topic.update!(category: muted_category)
    other_seed = Fabricate(:topic_with_op)
    other_seed.tags << muted_tag
    other_topic = Fabricate(:topic_with_op)
    store_inventory(
      user.id,
      candidates: [
        { topic_id: topic.id, seed_id: seed.id, score: 1.0 },
        { topic_id: other_topic.id, seed_id: other_seed.id, score: 0.8 },
      ],
    )
    get "/personalized.json"
    expect(topics.pluck("id")).to contain_exactly(topic.id, other_topic.id)
    snapshot = topics.first.fetch("personalized_snapshot")

    CategoryUser.set_notification_level_for_category(
      user,
      CategoryUser.notification_levels[:muted],
      muted_category.id,
    )
    TagUser.change(user.id, muted_tag.id, TagUser.notification_levels[:muted])
    get "/personalized.json", params: { snapshot: }
    expect(topics).to be_empty
    expect(response.body).not_to include(other_seed.title)
  end

  it "rechecks site exclusions on both sides before serving a saved ranking" do
    SiteSetting.tagging_enabled = true
    restricted_tag = Fabricate(:tag)
    seed.tags << restricted_tag
    category = Fabricate(:category)
    other_topic = Fabricate(:topic_with_op, category:)
    other_seed = Fabricate(:topic_with_op)
    store_inventory(
      user.id,
      candidates: [
        { topic_id: topic.id, seed_id: seed.id, score: 1.0 },
        { topic_id: other_topic.id, seed_id: other_seed.id, score: 0.8 },
      ],
    )
    get "/personalized.json"
    expect(topics.pluck("id")).to contain_exactly(topic.id, other_topic.id)
    snapshot = topics.first.fetch("personalized_snapshot")

    SiteSetting.personalized_feed_excluded_categories = category.id.to_s
    SiteSetting.personalized_feed_excluded_tags = restricted_tag.name
    get "/personalized.json", params: { snapshot: }
    expect(topics).to be_empty
    expect(response.body).not_to include(seed.title)
  end

  it "respects active author ignores on both sides of a recommendation, including existing pages" do
    store_inventory(user.id, candidates: [{ topic_id: topic.id, seed_id: seed.id, score: 1.0 }])
    get "/personalized.json"
    snapshot = topics.first["personalized_snapshot"]

    ignore = IgnoredUser.create!(user:, ignored_user: topic.user, expiring_at: 1.day.from_now)
    get "/personalized.json", params: { snapshot: }
    expect(topics).to be_empty

    ignore.update!(ignored_user: seed.user)
    get "/personalized.json", params: { snapshot: }
    expect(topics).to be_empty
    expect(response.body).not_to include(seed.title)

    ignore.update!(expiring_at: 1.day.ago)
    get "/personalized.json", params: { snapshot: }
    expect(topics.pluck("id")).to eq([topic.id])
  end

  it "never promotes shared drafts from a public category" do
    SharedDraft.create!(topic:, category: topic.category)
    TopicHotScore.create!(topic:, score: 10)
    PersonalizedFeed::Feedback.create!(user:, topic:, affinity: 1)
    get "/personalized.json"
    expect(topics).to be_empty
    expect(PersonalizedFeed::Activity::Seeds.call(user)).to be_empty
  end

  it "cannot opt a muted discussion back into a feed through topic-list filters" do
    store_inventory(user.id, candidates: [{ topic_id: topic.id, seed_id: seed.id, score: 1.0 }])
    get "/personalized.json"
    token = topics.first["personalized_snapshot"]
    TopicUser.change(user.id, topic.id, notification_level: TopicUser.notification_levels[:muted])
    get "/personalized.json", params: { snapshot: token, state: "muted" }
    expect(response.status).to eq(200)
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
    store_inventory(user.id, { candidates: [{ topic_id: topic.id, score: 1.0, seed_id: seed.id }] })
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

  it "attributes an issued open through real topic timings without counting idle or invalid time" do
    user.update_column(:created_at, 1.day.ago)
    store_inventory(user.id, candidates: [{ topic_id: topic.id, seed_id: seed.id, score: 1.0 }])
    get "/personalized.json"
    event = {
      topic_id: topic.id,
      kind: "opened",
      snapshot: topics.first.fetch("personalized_snapshot"),
    }
    post "/personalized-feed/events.json", params: { events: [event] }
    expect(response.status).to eq(204)

    post "/topics/timings.json",
         params: {
           topic_id: topic.id,
           topic_time: 60_000,
           timings: {
             1 => 8_000,
             900 => 60_000,
           },
         }
    expect(response.status).to eq(200)
    expect(TopicUser.find_by(user:, topic:).last_read_post_number).to eq(1)
    expect(PersonalizedFeed::Feed::Metrics.summary[:discovery_reads]).to eq(0)
    2.times do
      post "/topics/timings.json",
           params: {
             topic_id: topic.id,
             topic_time: 22_000,
             timings: {
               1 => 22_000,
             },
           }
      expect(response.status).to eq(200)
    end
    expect(PersonalizedFeed::Feed::Metrics.summary).to include(
      discovery_opens: 1,
      personalized_reads: 1,
      discovery_reads: 1,
      discovery_readers: 1,
    )
  end

  it "expedites one first interest after an empty preparation and coalesces further edits" do
    freeze_time
    PersonalizedFeed::Semantic::Neighbors.stubs(:model_key).returns("unavailable")
    get "/personalized.json"
    worker = Jobs::PersonalizedFeedPrepare.new
    jobs = Jobs::PersonalizedFeedPrepare.jobs
    worker.execute(jobs.first["args"].first.symbolize_keys)
    expect(PersonalizedFeed::Feed::Status.call(user)[:preparation_status]).to eq("no_history")

    expect do
      put "/personalized-feed/feedback/#{seed.id}.json", params: { mode: "more" }
    end.to change { jobs.size }.by(1)
    expect(PersonalizedFeed::Feed::Status.call(user)[:preparation_status]).to eq("pending")
    worker.execute(jobs.last["args"].first.symbolize_keys)
    expect(PersonalizedFeed::Feed::Status.call(user)[:preparation_status]).to eq("no_matches")

    expect do
      put "/personalized-feed/feedback/#{topic.id}.json", params: { mode: "more" }
    end.not_to change { jobs.size }
    expect(Jobs::PersonalizedFeedAfterFeedback.jobs.size).to eq(1)
  end

  it "replaces obsolete first jobs and prepares the final feedback once at the floor" do
    freeze_time
    PersonalizedFeed::Semantic::Neighbors.stubs(:model_key).returns("unavailable")
    category = Fabricate(:category)
    seed.update!(category:)
    topic.update!(category:)
    get "/personalized.json"
    obsolete = Jobs::PersonalizedFeedPrepare.jobs.first["args"].first.symbolize_keys

    put "/personalized-feed/feedback/#{seed.id}.json", params: { mode: "more" }
    expect(Jobs::PersonalizedFeedPrepare.jobs.size).to eq(2)
    Jobs::PersonalizedFeedPrepare.new.execute(obsolete)
    expect(PersonalizedFeed::Feed::Prepare.inventory(user)).to be_nil
    Jobs::PersonalizedFeedPrepare.new.execute(
      Jobs::PersonalizedFeedPrepare.jobs.last["args"].first.symbolize_keys,
    )
    expect(PersonalizedFeed::Feed::Status.call(user)[:preparation_status]).to eq("ready")

    put "/personalized-feed/feedback/#{seed.id}.json", params: { mode: "exclude_seed" }
    put "/personalized-feed/feedback/#{seed.id}.json", params: { mode: "restore_seed" }
    put "/personalized-feed/feedback/#{seed.id}.json", params: { mode: "automatic" }
    expect(Jobs::PersonalizedFeedPrepare.jobs.size).to eq(2)
    expect(Jobs::PersonalizedFeedAfterFeedback.jobs.size).to eq(1)
    deferred = Jobs::PersonalizedFeedAfterFeedback.jobs.first
    expect(deferred["at"]).to eq(5.minutes.from_now.to_f)
    freeze_time(5.minutes.from_now)
    2.times do
      Jobs::PersonalizedFeedAfterFeedback.new.execute(deferred["args"].first.symbolize_keys)
    end
    expect(Jobs::PersonalizedFeedPrepare.jobs.size).to eq(3)
    Jobs::PersonalizedFeedPrepare.new.execute(
      Jobs::PersonalizedFeedPrepare.jobs.last["args"].first.symbolize_keys,
    )
    expect(PersonalizedFeed::Feed::Status.call(user)[:preparation_status]).to eq("no_history")
    expect(PersonalizedFeed::UserState.find_by(user:).preparation_needed).to eq(false)
  end

  it "dismisses a topic across every source and supports undo" do
    PersonalizedFeed::Semantic::Neighbors.stubs(:model_key).returns("test-model")
    store_inventory(user.id, { candidates: [{ topic_id: topic.id, score: 1.0, seed_id: seed.id }] })
    put "/personalized-feed/feedback/#{topic.id}.json", params: { mode: "dismiss" }
    expect(response.status).to eq(200)
    get "/personalized.json"
    expect(topics.map { |t| t["id"] }).not_to include(topic.id)
    put "/personalized-feed/feedback/#{topic.id}.json", params: { mode: "undo" }
    get "/personalized.json"
    expect(topics.map { |t| t["id"] }).to include(topic.id)
  end

  it "only counts changes to explicit choices, including independent resets" do
    %w[
      automatic
      undo
      restore_seed
      more
      more
      less
      less
      dismiss
      automatic
      undo
      exclude_seed
      restore_seed
    ].each do |mode|
      put "/personalized-feed/feedback/#{topic.id}.json", params: { mode: }
      expect(response.status).to eq(200)
    end
    expect(PersonalizedFeed::Feed::Metrics.summary).to include(
      feedback_more: 1,
      feedback_less: 1,
      feedback_dismiss: 1,
      feedback_automatic: 1,
      feedback_undo: 1,
      feedback_exclude_seed: 1,
      feedback_restore_seed: 1,
    )
    get "/personalized-feed/preferences.json"
    expect(response.parsed_body["choices"]).to be_empty
    expect(PersonalizedFeed::Feedback.where(user:, topic:)).not_to exist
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
    store_inventory(user.id, { candidates: [{ topic_id: topic.id, score: 1.0, seed_id: seed.id }] })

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
    expect(response.parsed_body["seeds"]).to be_empty
    expect(response.parsed_body["choices"].first["excluded"]).to eq(true)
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
      .yields(
        [muted.id, private_topic.id, dismissed.id, topic.id, related.id],
        nil,
        PersonalizedFeed::Feed::Retrieval.model_key,
      )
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
      .yields(
        [muted.id, private_topic.id, dismissed.id],
        nil,
        PersonalizedFeed::Feed::Retrieval.model_key,
      )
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
        model: PersonalizedFeed::Feed::Retrieval.model_key,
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
