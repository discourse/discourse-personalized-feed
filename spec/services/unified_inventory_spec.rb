# frozen_string_literal: true

RSpec.describe PersonalizedFeed::Feed::Prepare do
  fab!(:user) { Fabricate(:user, refresh_auto_groups: true) }
  fab!(:seed, :topic_with_op)
  fab!(:match, :topic_with_op)

  before do
    SiteSetting.personalized_feed_enabled = true
    SiteSetting.personalized_feed_allowed_groups = Group::AUTO_GROUPS[:trust_level_0].to_s
    SiteSetting.ai_embeddings_enabled = false if SiteSetting.respond_to?(:ai_embeddings_enabled=)
    PersonalizedFeed::State.enable_processing(user)
    PersonalizedFeed::Feedback.create!(user:, topic: seed, affinity: 1)
    freeze_time
  end

  describe ".inventory" do
    it "ignores old mode choices and pools even before post-deploy cleanup runs" do
      user.custom_fields["personalized_feed_method"] = "semantic"
      user.save_custom_fields
      store_inventory(user.id, candidates: [], model: "collaborative:v1")
      PersonalizedFeed::UserState.find_by!(user:).update!(
        alternate_inventory: {
          model: "old-model",
          candidates: [],
          expires_at: 1.day.from_now.to_i,
        },
      )
      expect(described_class.inventory(user)).to be_nil

      described_class.call(user)

      expect(described_class.inventory(user)).to include(
        model: PersonalizedFeed::Feed::Retrieval.model_key,
      )
      expect(PersonalizedFeed::Feedback.find_by(user:, topic: seed).affinity).to eq(1)
    end
  end

  describe ".call" do
    it "finds a first match via visible tags without likes or an embedding model" do
      tag = Fabricate(:tag)
      seed.tags << tag
      match.tags << tag
      described_class.call(user)
      expect(described_class.inventory(user)[:candidates]).to contain_exactly(
        include(topic_id: match.id, signals: [include(seed_id: seed.id, kind: "tag")]),
      )

      Fabricate(:tag_group, permissions: { "staff" => 1 }, tag_names: [tag.name])
      expect(PersonalizedFeed::Feed::Build.call(user)).to be_empty
      freeze_time(6.minutes.from_now)
      described_class.call(user)
      expect(described_class.inventory(user)[:candidates]).to be_empty
    end

    it "matches recent discussions in named categories and releases a match after a move" do
      category = Fabricate(:category)
      [seed, match].each { |topic| topic.update!(category:) }
      Fabricate(:topic_with_op, category:, last_posted_at: 45.days.ago)
      described_class.call(user)
      expect(described_class.inventory(user)[:candidates]).to contain_exactly(
        include(topic_id: match.id, signals: [include(kind: "category")]),
      )

      match.update!(category: Fabricate(:category))
      expect(PersonalizedFeed::Feed::Build.call(user)).to be_empty
    end

    it "uses a negative tag match only while the shared tag is visible on both topics" do
      category = Fabricate(:category)
      [seed, match].each { |topic| topic.update!(category:) }
      unwanted = Fabricate(:topic_with_op)
      PersonalizedFeed::Feedback.create!(user:, topic: unwanted, affinity: -1)
      tag = Fabricate(:tag)
      [unwanted, match].each { |topic| topic.tags << tag }

      described_class.call(user)
      first = PersonalizedFeed::Feed::Build.call(user).find { |row| row[:topic_id] == match.id }
      expect(first[:signals].pluck(:kind)).to eq(["category"])
      Fabricate(:tag_group, permissions: { "staff" => 1 }, tag_names: [tag.name])

      current = PersonalizedFeed::Feed::Build.call(user).find { |row| row[:topic_id] == match.id }
      expect(current[:score]).to be > first[:score]
    end

    it "rechecks shared-like matches and their seeds while the neighbor cache is warm" do
      likers = Fabricate.times(2, :user)
      [seed, match].each do |topic|
        likers.each { |liker| Fabricate(:post_action, user: liker, post: topic.first_post) }
      end
      described_class.call(user)
      expect(described_class.inventory(user)[:candidates]).to contain_exactly(
        include(topic_id: match.id, signals: [include(kind: "collaborative")]),
      )

      private_category = Fabricate(:private_category, group: Fabricate(:group))
      original_category = match.category
      match.update!(category: private_category)
      freeze_time(6.minutes.from_now)
      described_class.call(user)
      expect(described_class.inventory(user)[:candidates]).to be_empty

      match.update!(category: original_category)
      seed.update!(category: private_category)
      freeze_time(6.minutes.from_now)
      described_class.call(user)
      expect(described_class.inventory(user)[:candidates]).to be_empty

      excluded = Fabricate(:category)
      seed.update!(category: excluded)
      SiteSetting.personalized_feed_excluded_categories = excluded.id.to_s
      freeze_time(6.minutes.from_now)
      described_class.call(user)
      expect(described_class.inventory(user)[:candidates]).to be_empty
    end

    it "keeps supported recommendations when just one source fails" do
      PersonalizedFeed::Semantic::Neighbors.stubs(:model_key).returns("test-model")
      semantic_provider.stubs(:call).raises(ActiveRecord::QueryCanceled)
      likers = Fabricate.times(2, :user)
      [seed, match].each do |topic|
        likers.each { |liker| Fabricate(:post_action, user: liker, post: topic.first_post) }
      end

      described_class.call(user)

      expect(described_class.inventory(user)[:candidates]).to contain_exactly(
        include(topic_id: match.id, signals: [include(kind: "collaborative")]),
      )
      expect(PersonalizedFeed::Feed::Metrics.summary).to include(
        partial_preparations: 1,
        semantic_errors: 1,
        collaborative_matched_seeds: 1,
        preparations: 1,
      )
    end

    it "removes both fresh and retained positive influence when a reader asks for less" do
      category = Fabricate(:category)
      [seed, match].each { |topic| topic.update!(category:) }
      PersonalizedFeed::Activity::RecordReading.call(
        user_id: user.id,
        topic_id: seed.id,
        msecs: 30_000,
      )
      described_class.call(user)
      expect(PersonalizedFeed::Feed::Build.call(user).pluck(:topic_id)).to include(match.id)

      PersonalizedFeed::Feedback.find_by!(user:, topic: seed).update!(affinity: -1)
      expect(PersonalizedFeed::Feed::Build.call(user)).to be_empty
      expect(PersonalizedFeed::Activity::Seeds.call(user)).to be_empty

      freeze_time(6.minutes.from_now)
      described_class.call(user)
      expect(described_class.inventory(user)[:candidates].pluck(:score)).to all(eq(0))
    end
  end
end
