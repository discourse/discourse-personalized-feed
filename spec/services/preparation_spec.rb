# frozen_string_literal: true
RSpec.describe PersonalizedFeed::Feed::Prepare do
  fab!(:user) { Fabricate(:user, refresh_auto_groups: true) }
  fab!(:topic, :topic_with_op)
  before do
    PersonalizedFeed::Semantic::Neighbors.stubs(:model_key).returns("test-model")
    SiteSetting.personalized_feed_enabled = true
    SiteSetting.personalized_feed_allowed_groups = Group::AUTO_GROUPS[:trust_level_0].to_s
    freeze_time
  end

  it "enqueues only for active feed users, coalesces requests, and observes a five-minute floor" do
    expect { described_class.enqueue(user) }.not_to change {
      Jobs::PersonalizedFeedPrepare.jobs.size
    }
    PersonalizedFeed::State.enable_processing(user)
    expect { 10.times { described_class.enqueue(user) } }.to change {
      Jobs::PersonalizedFeedPrepare.jobs.size
    }.by(1)
    described_class.call(user)
    PersonalizedFeed::State.invalidate(user.id)
    expect { described_class.enqueue(user) }.not_to change {
      Jobs::PersonalizedFeedPrepare.jobs.size
    }
    freeze_time(6.minutes.from_now)
    expect { described_class.enqueue(user) }.to change {
      Jobs::PersonalizedFeedPrepare.jobs.size
    }.by(1)
  end

  it "does not run concurrently for the same user or beyond the instance budget" do
    PersonalizedFeed::State.enable_processing(user)
    PersonalizedFeed::Activity::Seeds.expects(:profile).never
    Discourse.redis.set("pf:v5:prepare:#{user.id}", "other", ex: 120)
    described_class.call(user)
    expect(Discourse.redis.get("pf:v5:prepare:#{user.id}")).to eq("other")
    Discourse.redis.del("pf:v5:prepare:#{user.id}")
    2.times { |i| Discourse.redis.set("pf:v5:prepare-slot:#{i}", "other", ex: 120) }
    described_class.call(user)
    expect(PersonalizedFeed::UserState.find_by(user_id: user.id)&.inventory).to be_nil
  end

  it "keeps the request floor when instance capacity is exhausted" do
    PersonalizedFeed::State.enable_processing(user)
    described_class.enqueue(user)
    2.times { |i| Discourse.redis.set("pf:v5:prepare-slot:#{i}", "other", ex: 120) }
    described_class.call(user)
    expect { 10.times { described_class.enqueue(user) } }.not_to change {
      Jobs::PersonalizedFeedPrepare.jobs.size
    }
  end

  it "consumes the coalesced buffer once, retaining increments arriving during retrieval" do
    PersonalizedFeed::State.enable_processing(user)
    PersonalizedFeed::Activity::RecordReading.call(
      user_id: user.id,
      topic_id: topic.id,
      msecs: 10_000,
    )
    PersonalizedFeed::Semantic::Neighbors
      .stubs(:call)
      .with do |candidate, options|
        next false if options
        PersonalizedFeed::Activity::RecordReading.call(
          user_id: user.id,
          topic_id: topic.id,
          msecs: 20_000,
        )
        true
      end
      .returns([])
    PersonalizedFeed::Semantic::Neighbors.stubs(:call).with(topic, mode: :archive).returns([])
    described_class.call(user)
    expect(PersonalizedFeed::State.read(user.id, "pending")[topic.id.to_s.to_sym][:msecs]).to eq(
      20_000,
    )
    expect(PersonalizedFeed::UserState.find_by(user_id: user.id).profile.size).to eq(1)
    expect(PersonalizedFeed::UserState.find_by(user_id: user.id).bootstrapped).to eq(true)
  end

  it "cannot publish after a concurrent invalidation" do
    PersonalizedFeed::State.enable_processing(user)
    PersonalizedFeed::Activity::RecordReading.call(
      user_id: user.id,
      topic_id: topic.id,
      msecs: 10_000,
    )
    PersonalizedFeed::Semantic::Neighbors
      .stubs(:call)
      .with do
        PersonalizedFeed::State.invalidate(user.id)
        true
      end
      .returns([topic.id])
    described_class.call(user)
    expect(PersonalizedFeed::UserState.find_by(user_id: user.id)&.inventory).to be_nil
    expect(PersonalizedFeed::UserState.find_by(user_id: user.id)&.profile.presence).to be_nil
  end

  it "fences publication after worker lease loss without releasing another owner's lock" do
    PersonalizedFeed::State.enable_processing(user)
    PersonalizedFeed::Activity::RecordReading.call(
      user_id: user.id,
      topic_id: topic.id,
      msecs: 10_000,
    )
    lock_key = "pf:v5:prepare:#{user.id}"
    PersonalizedFeed::Semantic::Neighbors
      .stubs(:call)
      .with do
        Discourse.redis.set(lock_key, "replacement", ex: 120)
        true
      end
      .returns([topic.id])
    described_class.call(user)
    expect(PersonalizedFeed::UserState.find_by(user_id: user.id)&.inventory).to be_nil
    expect(Discourse.redis.get(lock_key)).to eq("replacement")
  end

  it "retains published candidates for two weeks and rejects expired or mismatched models" do
    PersonalizedFeed::State.enable_processing(user)
    described_class.call(user)
    inventory = described_class.inventory(user)
    expect(inventory).to be_present
    expect(PersonalizedFeed::UserState.find_by(user_id: user.id).inventory_expires_at).to eq_time(
      14.days.from_now,
    )
    freeze_time(14.days.from_now - 1.hour)
    Jobs::PersonalizedFeedCleanup.new.execute({})
    expect(described_class.inventory(user)).to eq(inventory)
    freeze_time(1.hour.from_now)
    expect(described_class.inventory(user)).to be_nil
    Jobs::PersonalizedFeedCleanup.new.execute({})
    expect(PersonalizedFeed::UserState.find_by(user:).inventory_expires_at).to be_nil
    store_inventory(
      user.id,
      inventory.merge(prepared_at: Time.current.to_i, model: "previous-model"),
    )
    expect(described_class.inventory(user)).to be_nil
  end

  it "preserves a usable pool across feedback while fencing an in-flight publication" do
    PersonalizedFeed::State.enable_processing(user)
    previous_inventory = { candidates: [], model: "test-model", prepared_at: 1.hour.ago.to_i }
    store_inventory(user.id, previous_inventory)
    PersonalizedFeed::Activity::RecordReading.call(
      user_id: user.id,
      topic_id: topic.id,
      msecs: 10_000,
    )
    PersonalizedFeed::Semantic::Neighbors
      .stubs(:call)
      .with do
        PersonalizedFeed::Feed::Snapshot.invalidate(user.id)
        true
      end
      .returns([topic.id])

    described_class.call(user)

    expect(described_class.inventory(user)).to eq(previous_inventory)
    expect(described_class.refresh_needed?(user.id, previous_inventory)).to eq(true)
  end
end

RSpec.describe PersonalizedFeed::State do
  fab!(:user) { Fabricate(:user, refresh_auto_groups: true) }
  before do
    PersonalizedFeed::Semantic::Neighbors.stubs(:model_key).returns("test-model")
    SiteSetting.personalized_feed_enabled = true
    SiteSetting.personalized_feed_allowed_groups = Group::AUTO_GROUPS[:trust_level_0].to_s
    described_class.enable_processing(user)
  end

  it "expires transient state independently rather than retaining it for the profile lifetime" do
    %w[snapshots exposures].each { |field| described_class.write(user.id, field, {}) }
    expect(Discourse.redis.ttl(described_class.key(user.id))).to be > 29.days.to_i
    expect(Discourse.redis.ttl(described_class.transient_key(user.id, "snapshots"))).to be <=
      30.minutes.to_i
    expect(Discourse.redis.ttl(described_class.transient_key(user.id, "exposures"))).to be <=
      7.days.to_i
  end

  it "rejects surviving snapshots when the state revision is evicted and rebuilt" do
    snapshot = PersonalizedFeed::Feed::Snapshot.fetch(user)
    old_revision = described_class.version(user.id)
    Discourse.redis.del(described_class.key(user.id))
    described_class.enable_processing(user)
    expect(described_class.version(user.id)).not_to eq(old_revision)
    expect { PersonalizedFeed::Feed::Snapshot.fetch(user, snapshot[:token]) }.to raise_error(
      Discourse::NotFound,
    )
  end

  it "bounds the inferred profile even with more eligible evidence" do
    records = Array.new(60) { Fabricate(:topic) }
    records.each do |record|
      PersonalizedFeed::Activity::RecordReading.call(
        user_id: user.id,
        topic_id: record.id,
        msecs: 30_000,
      )
    end
    profile = PersonalizedFeed::Activity::Seeds.profile(user)
    expect(profile[:rows].length).to eq(described_class::PROFILE_LIMIT)
    expect(profile[:rows].map { |r| r[:topic_id] }).to all(be_in(records.map(&:id)))
  end

  it "uses namespaced aggregate visitor keys with expiration" do
    PersonalizedFeed::Feed::Metrics.record(user.id, sessions: 1)
    key = "pf:v4:visitors:#{Date.current.iso8601}"
    expect(Discourse.redis.exists?(key)).to eq(true)
    expect(Discourse.redis.ttl(key)).to be > 0
    expect(PersonalizedFeed::Feed::Metrics.summary[:users]).to eq(1)
  end
end

RSpec.describe PersonalizedFeed::TopicQueryExtension do
  fab!(:user) { Fabricate(:user, refresh_auto_groups: true) }
  before do
    PersonalizedFeed::Semantic::Neighbors.stubs(:model_key).returns("test-model")
    SiteSetting.personalized_feed_enabled = true
    SiteSetting.personalized_feed_allowed_groups = Group::AUTO_GROUPS[:trust_level_0].to_s
  end

  it "hydrates only the selected page and does not insert per-row telemetry" do
    records = Array.new(4) { Fabricate(:topic_with_op) }
    rows = records.map { |topic| { topic_id: topic.id, source: "fresh" } }
    PersonalizedFeed::Feed::Build.stubs(:call).returns(rows)
    TopicQuery.any_instance.stubs(:per_page_setting).returns(2)
    topic_objects = 0
    writes = []
    instantiation = ->(*args) do
      payload = args.last
      topic_objects += payload[:record_count] if payload[:class_name] == "Topic"
    end
    sql = ->(*args) do
      query = args.last[:sql]
      writes << query if query.match?(/\A\s*(INSERT|UPDATE|DELETE)/i)
    end
    ActiveSupport::Notifications.subscribed(instantiation, "instantiation.active_record") do
      ActiveSupport::Notifications.subscribed(sql, /\Asql\.(active_record|mini_sql)\z/) do
        expect(TopicQuery.new(user).list_personalized.topics.map(&:id)).to eq(
          records.first(2).map(&:id),
        )
      end
    end
    expect(topic_objects).to eq(2)
    expect(writes).to be_empty
  end
end
