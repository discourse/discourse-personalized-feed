# frozen_string_literal: true

RSpec.describe PersonalizedFeed::Feed::Popular do
  fab!(:user) { Fabricate(:user, refresh_auto_groups: true) }
  fab!(:hottest, :topic_with_op)
  fab!(:warm, :topic_with_op)
  fab!(:cool, :topic_with_op)

  before do
    SiteSetting.personalized_feed_enabled = true
    SiteSetting.personalized_feed_allowed_groups = Group::AUTO_GROUPS[:trust_level_0].to_s
    TopicHotScore.create!(topic: hottest, score: 3)
    TopicHotScore.create!(topic: warm, score: 2)
    TopicHotScore.create!(topic: cool, score: 1)
  end

  describe ".call" do
    it "returns eligible topics by descending hot score" do
      Fabricate(:topic_with_op)

      expect(described_class.call(user)).to eq(
        [hottest, warm, cool].map { |topic| { topic_id: topic.id, source: "popular" } },
      )
    end

    it "ranks topics from watched or tracked categories and tags first" do
      tracked_category = Fabricate(:category)
      watched_tag = Fabricate(:tag)
      cool.update!(category: tracked_category)
      warm.tags << watched_tag
      CategoryUser.set_notification_level_for_category(
        user,
        CategoryUser.notification_levels[:tracking],
        tracked_category.id,
      )
      TagUser.change(user.id, watched_tag.id, TagUser.notification_levels[:watching])

      expect(described_class.call(user)).to eq(
        [
          { topic_id: warm.id, source: "followed" },
          { topic_id: cool.id, source: "followed" },
          { topic_id: hottest.id, source: "popular" },
        ],
      )
    end

    it "treats a tracked tag as followed only for readers who can see it" do
      hidden_tag = Fabricate(:tag)
      Fabricate(:tag_group, permissions: { "staff" => 1 }, tag_names: [hidden_tag.name])
      cool.tags << hidden_tag
      moderator = Fabricate(:moderator, refresh_auto_groups: true)
      [user, moderator].each do |reader|
        TagUser.change(reader.id, hidden_tag.id, TagUser.notification_levels[:tracking])
      end

      expect(described_class.call(user)).to eq(
        [hottest, warm, cool].map { |topic| { topic_id: topic.id, source: "popular" } },
      )
      expect(described_class.call(moderator).first).to eq({ topic_id: cool.id, source: "followed" })
    end

    it "moves fully read topics after unread ones until they receive a new reply" do
      TopicUser.create!(user:, topic: hottest, last_read_post_number: hottest.highest_post_number)

      expect(described_class.call(user).map { |row| row[:topic_id] }).to eq(
        [warm.id, cool.id, hottest.id],
      )

      hottest.update!(highest_post_number: hottest.highest_post_number + 1)

      expect(described_class.call(user).map { |row| row[:topic_id] }).to eq(
        [hottest.id, warm.id, cool.id],
      )
    end

    it "omits topics that are dismissed, muted, restricted, excluded, or already listed" do
      dismissed = Fabricate(:topic_with_op)
      muted = Fabricate(:topic_with_op)
      restricted =
        Fabricate(:topic_with_op, category: Fabricate(:private_category, group: Fabricate(:group)))
      excluded = Fabricate(:topic_with_op, category: Fabricate(:category))
      [dismissed, muted, restricted, excluded].each do |topic|
        TopicHotScore.create!(topic:, score: 10)
      end
      PersonalizedFeed::Feedback.create!(user:, topic: dismissed, dismissed: true)
      TopicUser.change(user.id, muted.id, notification_level: TopicUser.notification_levels[:muted])
      SiteSetting.personalized_feed_excluded_categories = excluded.category_id.to_s

      expect(described_class.call(user, except: [hottest.id]).map { |row| row[:topic_id] }).to eq(
        [warm.id, cool.id],
      )
    end

    it "returns no rows when the hot score query times out" do
      PersonalizedFeed::TopicActivity.stubs(:with_timeout).raises(ActiveRecord::QueryCanceled)

      expect(described_class.call(user)).to eq([])
    end
  end
end
