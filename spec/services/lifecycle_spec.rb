# frozen_string_literal: true
RSpec.describe PersonalizedFeed do
  fab!(:user) { Fabricate(:user, refresh_auto_groups: true) }
  fab!(:topic, :topic_with_op)
  fab!(:neighbor, :topic_with_op)
  before do
    SiteSetting.personalized_feed_enabled = true
    SiteSetting.personalized_feed_allowed_groups = Group::AUTO_GROUPS[:trust_level_0].to_s
  end

  it "uses explicit more-like-this as evidence without requiring reading" do
    PersonalizedFeed::Feedback.create!(user:, topic:, affinity: 1)
    expect(PersonalizedFeed::Activity::Seeds.call(user)).to include(topic_id: topic.id, weight: 1.0)
  end

  it "applies less-like-this to neighbors independently of inferred reading" do
    PersonalizedFeed::Feedback.create!(user:, topic:, affinity: -1)
    PersonalizedFeed::Semantic::Neighbors.stubs(:call).with(topic).returns([neighbor.id])
    PersonalizedFeed::Feed::Prepare.call(user)
    candidates = Discourse.cache.read(PersonalizedFeed::Feed::Prepare.key(user.id))[:candidates]
    expect(candidates.find { |c| c[:topic_id] == neighbor.id }[:penalty]).to be > 0
    expect(PersonalizedFeed::Feedback.find_by(user:, topic:).affinity).to eq(-1)
  end

  it "expires telemetry even while disabled, preserving explicit feedback" do
    PersonalizedFeed::Event.create!(
      user:,
      topic:,
      snapshot_id: "old",
      position: 0,
      source: "fresh",
      ranking_version: 2,
      created_at: 31.days.ago,
    )
    PersonalizedFeed::Session.create!(
      user:,
      token: "old",
      ranking_version: 2,
      created_at: 31.days.ago,
    )
    PersonalizedFeed::Engagement.create!(
      user:,
      topic:,
      day: 31.days.ago.to_date,
      reading_msecs: 100,
    )
    PersonalizedFeed::Feedback.create!(user:, topic:, dismissed: true)
    SiteSetting.personalized_feed_enabled = false
    Jobs::PersonalizedFeedCleanup.new.execute({})
    expect(PersonalizedFeed::Event.count).to eq(0)
    expect(PersonalizedFeed::Session.count).to eq(0)
    expect(PersonalizedFeed::Engagement.count).to eq(0)
    expect(PersonalizedFeed::Feedback.count).to eq(1)
  end

  it "records empty feed visits, not just nonempty topic responses" do
    PersonalizedFeed::Feed::Build.stubs(:call).returns([])
    expect { PersonalizedFeed::Feed::Snapshot.fetch(user) }.to change(
      PersonalizedFeed::Session,
      :count,
    ).by(1)
  end
end
