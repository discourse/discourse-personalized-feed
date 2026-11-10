# frozen_string_literal: true

RSpec.describe PersonalizedFeed::Feed::Snapshot do
  fab!(:user) { Fabricate(:user, refresh_auto_groups: true) }
  fab!(:group)
  fab!(:seed, :topic_with_op)
  fab!(:related, :topic_with_op)

  before do
    SiteSetting.personalized_feed_enabled = true
    SiteSetting.personalized_feed_allowed_groups = Group::AUTO_GROUPS[:trust_level_0].to_s
    SiteSetting.personalized_feed_default_method = "collaborative"
    group.add(user)
    store_inventory(
      user.id,
      candidates: [{ topic_id: related.id, score: 1.0, seed_id: seed.id }],
      model: PersonalizedFeed::Collaborative::Neighbors.model_key,
    )
  end

  describe ".events" do
    it "attributes deduplicated interactions to the issued method after the site default changes" do
      snapshot = described_class.fetch(user)
      described_class.issue(user.id, snapshot[:token], [related.id])
      SiteSetting.personalized_feed_default_method = "semantic"
      events =
        %w[exposed opened].map do |kind|
          { topic_id: related.id, snapshot: snapshot[:token], kind: }
        end

      2.times { described_class.events(user.id, events) }
      PersonalizedFeed::Feed::Metrics.flush!

      expect(PersonalizedFeed::Feed::Metrics.summary[:by_method]).to include(
        "semantic" => include(exposed: 0, opened: 0),
        "collaborative" => include(exposed: 1, opened: 1),
      )
    end
  end
end
