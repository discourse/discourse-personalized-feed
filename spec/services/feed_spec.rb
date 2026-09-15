# frozen_string_literal: true
RSpec.describe PersonalizedFeed::Feed::Build do
  fab!(:user) { Fabricate(:user, refresh_auto_groups: true) }
  fab!(:seed, :topic_with_op)
  fab!(:related, :topic_with_op)
  before do
    freeze_time
    SiteSetting.personalized_feed_enabled = true
    SiteSetting.personalized_feed_allowed_groups = Group::AUTO_GROUPS[:trust_level_0].to_s
  end

  it "prepares semantic neighbors in a job and never retrieves vectors in a feed request" do
    PersonalizedFeed::Activity::Seeds.stubs(:call).returns([{ topic_id: seed.id, weight: 1.0 }])
    PersonalizedFeed::Semantic::Neighbors.expects(:call).with(seed).once.returns([related.id])
    PersonalizedFeed::Feed::Prepare.call(user)
    rows = described_class.call(user)
    expect(rows.first[:topic_id]).to eq(related.id)
    expect(rows.first[:source]).to eq("semantic")
  end

  it "discounts exhausted topics and recovers when new replies arrive" do
    Discourse.cache.write(
      PersonalizedFeed::Feed::Prepare.key(user.id),
      {
        candidates: [{ topic_id: related.id, score: 1.0, seed_id: seed.id }],
        prepared_at: Time.current,
      },
    )
    before_score = described_class.call(user).find { |r| r[:topic_id] == related.id }[:score]
    TopicUser.create!(user:, topic: related, last_read_post_number: related.highest_post_number)
    read_score = described_class.call(user).find { |r| r[:topic_id] == related.id }[:score]
    expect(read_score).to be < before_score
    related.update!(highest_post_number: related.highest_post_number + 1)
    expect(described_class.call(user).find { |r| r[:topic_id] == related.id }[:score]).to eq(
      before_score,
    )
  end

  it "does not penalize served-but-unseen topics" do
    base = described_class.call(user).find { |r| r[:topic_id] == related.id }[:score]
    event =
      PersonalizedFeed::Event.create!(
        user:,
        topic: related,
        snapshot_id: "a",
        position: 0,
        source: "fresh",
        ranking_version: 2,
        created_at: Time.current,
      )
    expect(described_class.call(user).find { |r| r[:topic_id] == related.id }[:score]).to eq(base)
    event.update!(exposed_at: Time.current)
    expect(described_class.call(user).find { |r| r[:topic_id] == related.id }[:score]).to be < base
  end

  it "does not publish an in-flight preparation after opt-out" do
    PersonalizedFeed::Activity::Seeds.stubs(:call).returns([{ topic_id: seed.id, weight: 1.0 }])
    old_key = PersonalizedFeed::Feed::Prepare.key(user.id)
    PersonalizedFeed::Semantic::Neighbors
      .stubs(:call)
      .with do
        user.custom_fields[PersonalizedFeed::OPTED_OUT_FIELD] = true
        user.save_custom_fields
        PersonalizedFeed::Feed::Snapshot.invalidate(user.id)
        true
      end
      .returns([related.id])
    PersonalizedFeed::Feed::Prepare.call(user)
    expect(Discourse.cache.read(old_key)).to be_nil
    expect(described_class.call(user).none? { |r| r[:source] == "semantic" }).to eq(true)
  end
end
