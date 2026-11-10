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
    PersonalizedFeed::Semantic::Neighbors
      .stubs(:call)
      .with(topic, mode: :all)
      .returns([neighbor.id])
    PersonalizedFeed::Feed::Prepare.call(user)
    candidates = PersonalizedFeed::Feed::Prepare.inventory(user)[:candidates]
    expect(candidates.find { |c| c[:topic_id] == neighbor.id }[:penalty]).to be > 0
  end

  it "keeps only three snapshots and records empty visits without database inserts" do
    PersonalizedFeed::Feed::Build.stubs(:call).returns([])
    first = PersonalizedFeed::Feed::Snapshot.fetch(user)
    4.times { PersonalizedFeed::Feed::Snapshot.fetch(user) }
    expect(PersonalizedFeed::State.read(user.id, "snapshots").size).to eq(3)
    expect { PersonalizedFeed::Feed::Snapshot.fetch(user, first[:token]) }.to raise_error(
      Discourse::NotFound,
    )
    expect(PersonalizedFeed::Feed::Metrics.summary[:sessions]).to eq(5)
    expect(Discourse.redis.ttl(PersonalizedFeed::State.key(user.id))).to be > 0
  end

  it "keeps at most 200 exposure records, deduplicates reports, and clears repetition on open" do
    rows = (1..300).map { |id| { topic_id: id, source: "fresh" } }
    PersonalizedFeed::Feed::Build.stubs(:call).returns(rows)
    snapshot = PersonalizedFeed::Feed::Snapshot.fetch(user)
    PersonalizedFeed::Feed::Snapshot.issue(user.id, snapshot[:token], (1..300).to_a)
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

  it "does not create state for forged events" do
    Discourse.redis.del(PersonalizedFeed::State.key(user.id))
    PersonalizedFeed::Feed::Snapshot.events(
      user.id,
      [{ topic_id: topic.id, snapshot: "a" * 32, kind: "exposed" }],
    )
    expect(Discourse.redis.exists?(PersonalizedFeed::State.key(user.id))).to eq(false)
  end
end
