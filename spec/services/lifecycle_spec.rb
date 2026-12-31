# frozen_string_literal: true
RSpec.describe PersonalizedFeed do
  fab!(:admin)
  fab!(:user) { Fabricate(:user, refresh_auto_groups: true) }
  fab!(:topic, :topic_with_op)
  fab!(:neighbor, :topic_with_op)
  before do
    PersonalizedFeed::Semantic::Neighbors.stubs(:model_key).returns("test-model")
    SiteSetting.personalized_feed_enabled = true
    SiteSetting.personalized_feed_allowed_groups = Group::AUTO_GROUPS[:trust_level_0].to_s
    PersonalizedFeed::State.enable_processing(user)
  end

  it "uses explicit more-like-this independently of the inferred profile" do
    PersonalizedFeed::Feedback.create!(user:, topic:, affinity: 1)
    expect(PersonalizedFeed::Activity::Seeds.call(user)).to include(topic_id: topic.id, weight: 1.0)
    expect(PersonalizedFeed::Activity::Seeds.profile(user)[:rows].size).to be <=
      PersonalizedFeed::State::PROFILE_LIMIT
  end

  it "applies negative feedback to neighbors" do
    PersonalizedFeed::Feedback.create!(user:, topic:, affinity: -1)
    semantic_provider.stubs(:call).with(topic, mode: :all).returns([neighbor.id])
    PersonalizedFeed::Feed::Prepare.call(user)
    candidates = PersonalizedFeed::Feed::Prepare.inventory(user)[:candidates]
    expect(candidates.find { |c| c[:topic_id] == neighbor.id }[:penalty]).to be > 0
  end

  it "keeps only three snapshots and records empty visits without database inserts" do
    PersonalizedFeed::Feed::Build.stubs(:call).returns([])
    first = PersonalizedFeed::Feed::Snapshot.fetch(user)
    4.times { PersonalizedFeed::Feed::Snapshot.fetch(user) }
    snapshots = PersonalizedFeed::State.read(user.id, "snapshots")
    expect(snapshots.size).to eq(3)
    rankings = PersonalizedFeed::State.transient_key(user.id, "rankings")
    expect(Discourse.redis.hkeys(rankings)).to match_array(snapshots.keys.map(&:to_s))
    expect(Discourse.redis.ttl(rankings)).to be_between(1, 30.minutes.to_i)
    expect(snapshots.values.pluck(:rows).compact).to be_empty
    expect { PersonalizedFeed::Feed::Snapshot.fetch(user, first[:token]) }.to raise_error(
      Discourse::NotFound,
    )
    expect(PersonalizedFeed::Feed::Metrics.summary[:sessions]).to eq(5)
    expect(Discourse.redis.ttl(PersonalizedFeed::State.key(user.id))).to be > 0
  end

  it "isolates issued rows from older workers and clears both formats" do
    key = "#{PersonalizedFeed::State.key(user.id)}:snapshots"
    legacy = { old: { issued: { "1" => 1 } } }.to_json
    Discourse.redis.setex(key, 30.minutes.to_i, legacy)
    snapshot = PersonalizedFeed::Feed::Snapshot.fetch(user)
    expect(PersonalizedFeed::State.read(user.id, "snapshots").keys).to eq([snapshot[:token].to_sym])
    expect(Discourse.redis.get(key)).to eq(legacy)

    PersonalizedFeed::State.clear(user.id)
    expect(Discourse.redis.exists?(key)).to eq(false)
    expect(PersonalizedFeed::State.read(user.id, "snapshots")).to be_nil
  end

  it "rejects an evicted ranking and clears immutable rankings on invalidation" do
    snapshot = PersonalizedFeed::Feed::Snapshot.fetch(user)
    key = PersonalizedFeed::State.transient_key(user.id, "rankings")
    Discourse.redis.del(key)
    expect { PersonalizedFeed::Feed::Snapshot.fetch(user, snapshot[:token]) }.to raise_error(
      Discourse::NotFound,
    )

    PersonalizedFeed::Feed::Snapshot.fetch(user)
    PersonalizedFeed::Feed::Snapshot.invalidate(user.id)
    expect(Discourse.redis.exists?(key)).to eq(false)
  end

  it "keeps at most 200 exposure records, deduplicates reports, and clears repetition on open" do
    rows = (1..300).map { |id| { topic_id: id, source: "fresh" } }
    PersonalizedFeed::Feed::Build.stubs(:call).returns(rows)
    snapshot = PersonalizedFeed::Feed::Snapshot.fetch(user)
    PersonalizedFeed::Feed::Snapshot.issue(user.id, snapshot, (1..300).to_a)
    events = (1..300).map { |id| { topic_id: id, snapshot: snapshot[:token], kind: "exposed" } }
    2.times { PersonalizedFeed::Feed::Snapshot.events(user.id, events) }
    expect(PersonalizedFeed::State.read(user.id, "exposures").size).to eq(200)
    expect(PersonalizedFeed::Feed::Metrics.summary[:exposed]).to eq(300)
    PersonalizedFeed::Feed::Snapshot.events(
      user.id,
      [{ topic_id: 1, snapshot: snapshot[:token], kind: "opened" }],
    )
    expect(PersonalizedFeed::State.read(user.id, "exposures")[:"1"][:count]).to eq(0)
  end

  it "cleans up feedback and state on real deletion while the plugin is disabled" do
    feedback = PersonalizedFeed::Feedback.create!(user:, topic:, affinity: 1)
    store_inventory(user.id, { candidates: [topic.id] })
    Discourse.redis.set("pf:v4:user:#{user.id}", "legacy evidence")
    SiteSetting.personalized_feed_enabled = false

    UserDestroyer.new(admin).destroy(user)

    expect(user).to be_destroyed
    expect(PersonalizedFeed::Feedback.exists?(feedback.id)).to eq(false)
    expect(PersonalizedFeed::UserState.where(user_id: user.id)).not_to exist
    expect(Discourse.redis.exists?("pf:v4:user:#{user.id}")).to eq(false)
    expect(Discourse.redis.exists?(PersonalizedFeed::State.key(user.id))).to eq(false)
    expect(
      Discourse.redis.exists?(PersonalizedFeed::State.transient_key(user.id, "inventory")),
    ).to eq(false)
  end

  it "forgets the profile, choices, snapshots and warm work when an account is anonymized" do
    PersonalizedFeed::Feedback.create!(user:, topic:, affinity: 1)
    store_inventory(user.id, candidates: [{ topic_id: neighbor.id, score: 1.0, seed_id: topic.id }])
    PersonalizedFeed::Feed::Snapshot.fetch(user)
    scheduler = PersonalizedFeed::Feed::Scheduler
    scheduler.request(user, warm: true)
    expect(Discourse.redis.zrank(scheduler::WARM_PENDING, user.id)).to be_present
    SiteSetting.personalized_feed_enabled = false

    UserAnonymizer.make_anonymous(user, admin)

    expect(PersonalizedFeed::Feedback.where(user:)).not_to exist
    expect(PersonalizedFeed::UserState.where(user:)).not_to exist
    expect(Discourse.redis.exists?(PersonalizedFeed::State.key(user.id))).to eq(false)
    expect(PersonalizedFeed::State.read(user.id, "snapshots")).to be_nil
    expect(Discourse.redis.zrank(scheduler::WARM_PENDING, user.id)).to be_nil
    expect(Discourse.redis.zrank(scheduler::WARM_RECENT, user.id)).to be_nil
    expect(PersonalizedFeed::Feed::Metrics.summary[:sessions]).to eq(1)
  end

  it "does not create state for forged events" do
    Discourse.redis.del(PersonalizedFeed::State.key(user.id))
    PersonalizedFeed::Feed::Snapshot.events(
      user.id,
      [{ topic_id: topic.id, snapshot: "a" * 32, kind: "exposed" }],
    )
    expect(Discourse.redis.exists?(PersonalizedFeed::State.key(user.id))).to eq(false)
  end
end
