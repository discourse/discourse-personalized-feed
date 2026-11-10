# frozen_string_literal: true

RSpec.describe PersonalizedFeed::Feed::Prepare do
  fab!(:user) { Fabricate(:user, refresh_auto_groups: true) }
  fab!(:topic, :topic_with_op)

  before do
    SiteSetting.personalized_feed_enabled = true
    SiteSetting.personalized_feed_allowed_groups = Group::AUTO_GROUPS[:trust_level_0].to_s
    SiteSetting.personalized_feed_method_choice_groups = Group::AUTO_GROUPS[:trust_level_0].to_s
    SiteSetting.personalized_feed_default_method = "collaborative"
    store_inventory(user.id, candidates: [], model: "test-model")
    PersonalizedFeed::UserState.find_by(user:).update!(
      alternate_inventory: {
        model: PersonalizedFeed::Collaborative::Neighbors.model_key,
        candidates: [{ topic_id: topic.id, score: 1.0 }],
        prepared_at: Time.current.to_i,
        expires_at: 1.day.from_now.to_i,
      },
    )
  end

  it "rejects expired alternate inventories and purges them after permission loss" do
    expect(described_class.inventory(user)[:candidates]).to include(include(topic_id: topic.id))
    freeze_time 2.days.from_now
    expect(described_class.inventory(user)).to be_nil
    SiteSetting.personalized_feed_method_choice_groups = ""
    Jobs::PersonalizedFeedCleanup.new.execute({})
    expect(PersonalizedFeed::UserState.find_by(user:).alternate_inventory).to be_empty
  end

  it "invalidates the alternative when shared feedback changes" do
    PersonalizedFeed::State.invalidate(user.id, retain_inventory: true)
    expect(described_class.inventory(user)).to be_nil
  end
end
