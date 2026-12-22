# frozen_string_literal: true

RSpec.describe PersonalizedFeed::Collaborative::Neighbors do
  fab!(:seed, :topic_with_op)
  fab!(:related, :topic_with_op)
  fab!(:first_liker, :user)
  fab!(:second_liker, :user)

  before do
    freeze_time
    [seed, related].each { |topic| like_topic(topic, [first_liker, second_liker]) }
  end

  def like_topic(topic, users, created_at: Time.current)
    users.each { |user| Fabricate(:post_action, user:, post: topic.first_post, created_at:) }
  end

  describe ".call" do
    it "finds shared appreciation without embeddings or a target reader's like history" do
      SiteSetting.ai_embeddings_enabled = false if SiteSetting.respond_to?(:ai_embeddings_enabled=)

      expect(described_class.call(seed)).to eq([related.id])
    end

    it "requires two independent supporters, even when one person likes several replies" do
      unsupported = Fabricate(:topic_with_op)
      like_topic(unsupported, [first_liker])
      3.times do
        Fabricate(:post_action, user: first_liker, post: Fabricate(:post, topic: unsupported))
      end
      unrelated = Fabricate(:topic_with_op)
      like_topic(unrelated, [Fabricate(:user), Fabricate(:user)])

      expect(described_class.call(seed)).to eq([related.id])
    end

    it "counts each supporter once and discounts broadly popular topics" do
      repeated = Fabricate(:topic_with_op)
      like_topic(repeated, [first_liker, second_liker])
      3.times do
        reply = Fabricate(:post, topic: repeated)
        [first_liker, second_liker].each { |user| Fabricate(:post_action, user:, post: reply) }
      end
      repeated.update!(like_count: 1000)

      expect(described_class.call(seed)).to eq([related.id, repeated.id])
    end

    it "reduces the influence of people who like many different topics" do
      prolific_likers = Fabricate.times(2, :user)
      weak_match = Fabricate(:topic_with_op)
      [seed, weak_match].each { |topic| like_topic(topic, prolific_likers) }
      prolific_likers.each { |user| 4.times { like_topic(Fabricate(:topic_with_op), [user]) } }

      expect(described_class.call(seed)).to eq([related.id, weak_match.id])
    end

    it "uses older public likes but never private likes to estimate the breadth of a liker" do
      other = Fabricate(:topic_with_op)
      likers = Fabricate.times(2, :user)
      [seed, other].each { |topic| like_topic(topic, likers) }
      older = Fabricate(:topic_with_op, last_posted_at: 2.years.ago)
      like_topic(older, likers)

      # If the year filter were applied before weighting, the newer ID would win.
      expect(described_class.call(seed)).to eq([related.id, other.id])

      hidden = Fabricate(:private_category, group: Fabricate(:group))
      2.times do
        topic = Fabricate(:topic_with_op, category: hidden)
        like_topic(topic, [first_liker, second_liker])
      end
      Discourse.cache.clear
      expect(described_class.call(seed)).to eq([related.id, other.id])
    end

    it "uses only public eligible topics as seeds and suggestions" do
      restricted =
        Fabricate(:topic_with_op, category: Fabricate(:private_category, group: Fabricate(:group)))
      hidden = Fabricate(:topic_with_op, visible: false)
      deleted = Fabricate(:topic_with_op, deleted_at: 1.day.ago)
      private_message = Fabricate(:private_message_topic)
      Fabricate(:post, topic: private_message)
      excluded_category = Fabricate(:category)
      excluded = Fabricate(:topic_with_op, category: excluded_category)
      SiteSetting.personalized_feed_excluded_categories = excluded_category.id.to_s
      [restricted, hidden, deleted, private_message, excluded].each do |topic|
        like_topic(topic, [first_liker, second_liker])
      end

      expect(described_class.call(seed)).to eq([related.id])
      expect(described_class.call(restricted)).to eq([])
      expect(described_class.call(excluded)).to eq([])
    end

    it "ignores removed likes and evidence from deleted, hidden, or system posts" do
      invalid_evidence = Array.new(5) { Fabricate(:topic_with_op) }
      invalid_evidence.each { |topic| like_topic(topic, [first_liker, second_liker]) }
      PostAction.where(post: invalid_evidence[0].first_post, user: second_liker).update_all(
        deleted_at: Time.current,
      )
      invalid_evidence[1].first_post.update!(deleted_at: Time.current)
      invalid_evidence[2].first_post.update!(hidden: true)
      invalid_evidence[3].first_post.update!(post_type: Post.types[:small_action])
      PostAction.where(post: invalid_evidence[4].first_post).update_all(
        post_action_type_id: PostActionType.types[:spam],
      )

      expect(described_class.call(seed)).to eq([related.id])
    end

    it "requires recent evidence on both the seed and suggested topic" do
      stale_match = Fabricate(:topic_with_op)
      like_topic(stale_match, [first_liker, second_liker], created_at: 181.days.ago)
      stale_seed = Fabricate(:topic_with_op)
      like_topic(stale_seed, [first_liker, second_liker], created_at: 181.days.ago)

      expect(described_class.call(seed)).to eq([related.id])
      expect(described_class.call(stale_seed)).to eq([])
    end

    it "uses discussion activity rather than new likes to distinguish recent and archive topics" do
      middle = Fabricate(:topic_with_op, last_posted_at: 100.days.ago)
      older = Fabricate(:topic_with_op, last_posted_at: 250.days.ago)
      dormant = Fabricate(:topic_with_op, created_at: 4.years.ago, last_posted_at: 4.years.ago)
      revived = Fabricate(:topic_with_op, created_at: 4.years.ago, last_posted_at: 2.days.ago)
      [middle, older, dormant, revived].each do |topic|
        like_topic(topic, [first_liker, second_liker])
      end

      expect(described_class.call(seed)).to contain_exactly(
        related.id,
        middle.id,
        older.id,
        revived.id,
      )
      expect(described_class.call(seed, mode: :archive)).to eq([dormant.id])
      expect(described_class.call(seed, mode: :all)).to contain_exactly(
        related.id,
        middle.id,
        older.id,
        dormant.id,
        revived.id,
      )
    end

    it "honors visibility and exclusion changes while shared neighbors are cached" do
      expect(described_class.call(seed)).to eq([related.id])

      related.update!(category: Fabricate(:private_category, group: Fabricate(:group)))
      expect(described_class.call(seed)).to eq([])

      related.update!(category: seed.category)
      SiteSetting.personalized_feed_excluded_categories = seed.category_id.to_s
      expect(described_class.call(seed)).to eq([])
    end

    it "limits the sampled history of prolific likers" do
      stale_match = Fabricate(:topic_with_op)
      like_topic(stale_match, [first_liker, second_liker], created_at: 1.day.ago)

      stub_const(described_class, :HISTORY_LIMIT, 2) do
        expect(described_class.call(seed)).to eq([related.id])
      end
    end

    it "limits seed likers to the most recent independent supporters" do
      previous_likers = Fabricate.times(2, :user)
      stale_match = Fabricate(:topic_with_op)
      [seed, stale_match].each { |topic| like_topic(topic, previous_likers, created_at: 1.day.ago) }

      stub_const(described_class, :LIKER_LIMIT, 2) do
        expect(described_class.call(seed)).to eq([related.id])
      end
    end

    it "bounds the seed action sample before deduplicating prolific likers" do
      3.times do
        Fabricate(
          :post_action,
          user: first_liker,
          post: Fabricate(:post, topic: seed),
          created_at: 1.minute.from_now,
        )
      end

      stub_const(described_class, :SEED_ACTION_LIMIT, 2) do
        expect(described_class.call(seed)).to eq([])
      end
    end
  end
end
