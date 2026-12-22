# frozen_string_literal: true

RSpec.describe PersonalizedFeed::Feed::TopicWindow do
  fab!(:reader) { Fabricate(:user, refresh_auto_groups: true) }
  fab!(:seed, :topic_with_op)
  fab!(:related, :topic_with_op)
  fab!(:first, :user)
  fab!(:second, :user)

  before do
    freeze_time
    SiteSetting.personalized_feed_enabled = true
    SiteSetting.personalized_feed_allowed_groups = Group::AUTO_GROUPS[:trust_level_0].to_s
    SiteSetting.ai_embeddings_enabled = false if SiteSetting.respond_to?(:ai_embeddings_enabled=)
  end

  def reply(topic, author, **attrs)
    Fabricate(:post, topic:, user: author, created_at: 10.minutes.ago, **attrs)
  end

  def run_job(job = Jobs::PersonalizedFeedMomentum.jobs.last)
    Jobs::PersonalizedFeedMomentum.new.execute(job["args"].first.symbolize_keys)
  end

  def page(**options)
    TopicQuery.new(reader).list_personalized(**options).topics
  end

  def cancel_query(pattern, &block)
    cancel = ->(*, event) { raise PG::QueryCanceled if event.fetch(:sql).match?(pattern) }
    ActiveSupport::Notifications.subscribed(cancel, "sql.mini_sql", &block)
  end

  describe ".enqueue" do
    it "runs only on demand, coalesces visits and ignores an obsolete job" do
      described_class.enqueue
      expect(Jobs::PersonalizedFeedMomentum.jobs).to be_empty
      3.times { described_class.request }
      expect(Jobs::PersonalizedFeedMomentum.jobs.size).to eq(1)
      obsolete = Jobs::PersonalizedFeedMomentum.jobs.first
      Discourse.redis.del(described_class::QUEUED)
      described_class.enqueue
      expect(Jobs::PersonalizedFeedMomentum.jobs.size).to eq(2)
      run_job(obsolete)
      expect(described_class.summary).to be_nil
      run_job
      expect(described_class.summary).to include(sparse: true, errors: [])
    end

    it "stops sampling if the site disables the feed or demand expires" do
      described_class.request
      SiteSetting.personalized_feed_enabled = false
      run_job
      expect(described_class.summary).to be_nil
      SiteSetting.personalized_feed_enabled = true
      Discourse.redis.del(described_class::WANTED)
      run_job
      expect(described_class.summary).to be_nil
    end
  end

  describe "measuring public activity" do
    it "excludes hidden posts, whispers, deleted posts, system users and restricted topics" do
      reply(seed, first, hidden: true)
      reply(seed, second, post_type: Post.types[:whisper])
      reply(seed, first, deleted_at: 1.minute.ago)
      reply(seed, Discourse.system_user)
      reply(related, first)
      restricted = Fabricate(:private_category, group: Fabricate(:group))
      secret = Fabricate(:topic_with_op, category: restricted)
      reply(secret, first)
      unlisted = Fabricate(:topic_with_op, visible: false)
      reply(unlisted, first)

      described_class.request
      run_job
      expect(described_class.summary).to include(active: 1, sparse: true)
      data = described_class.current(PersonalizedFeed::Feed::Retrieval.model_key)
      expect(data[:activity].keys).not_to include(secret.id, unlisted.id)
      expect(data[:activity][seed.id][:quiet]).to eq(true)
      expect(data[:activity][related.id][:quiet]).to eq(false)
      expect(data[:matrix]).to be_nil
    end
  end

  context "with recent public discussions" do
    before do
      [seed, related].each do |topic|
        reply(topic, first)
        reply(topic, second)
      end
      Fabricate.times(2, :topic_with_op).each { |topic| reply(topic, first) }
      PersonalizedFeed::Feedback.create!(user: reader, topic: seed, affinity: 1)
      described_class.request
    end

    it "produces a real match without likes or embeddings and resolves a waiting visit" do
      snapshot = PersonalizedFeed::Feed::Snapshot.fetch(reader)
      expect(snapshot[:status][:preparation_status]).to eq("pending")
      run_job
      PersonalizedFeed::Feed::Prepare.call(reader)
      expect(PersonalizedFeed::Feed::Prepare.inventory(reader)[:candidates]).to be_empty
      expect(PersonalizedFeed::Feed::Status.call(reader)).to include(preparation_status: "ready")
      topics = nil
      queries = track_sql_queries { topics = page }
      expect(queries.join).not_to match(/unnest\(ARRAY|ai_topics_embeddings/i)
      expect(topics.pluck(:id)).to eq([related.id])
      expect(topics.first.personalized_reasons).to eq(
        [{ kind: "participants", seed_title: seed.title }],
      )
      expect(PersonalizedFeed::Feed::Metrics.summary).to include(
        pending_ready: 1,
        pending_no_matches: 0,
        matched_preparations: 0,
        momentum_visits: 1,
        active_topics_served: 1,
        participants_topics_served: 1,
      )
    end

    it "requires distinct people and filters non-public replies out of shared participation" do
      repeat = Fabricate(:topic_with_op)
      3.times { reply(repeat, first) }
      reply(repeat, second, hidden: true)
      reply(repeat, second, post_type: Post.types[:whisper])
      run_job
      store_inventory(reader.id, candidates: [])
      expect(page.pluck(:id)).to eq([related.id])
    end

    it "keeps the last good sample only until its original expiry when a refresh times out" do
      store_inventory(reader.id, candidates: [])
      run_job
      measured = Time.current
      freeze_time(2.minutes.from_now)
      Discourse.redis.del(described_class::QUEUED)
      described_class.enqueue
      cancel_query(/WITH replies AS MATERIALIZED/) { run_job }
      expect(described_class.summary).to include(timed_out: true, measured_at: measured.to_i)
      expect(page.pluck(:id)).to eq([related.id])
      freeze_time(measured + 5.minutes)
      expect(described_class.summary).to eq(timed_out: true)
      expect(page).to be_empty
    end

    it "keeps activity scores and prepared matches when the overlap query times out" do
      store_inventory(
        reader.id,
        candidates: [{ topic_id: related.id, seed_id: seed.id, score: 0.7 }],
      )
      cancel_query(/WITH edges AS MATERIALIZED/) { run_job }
      expect(described_class.summary).to include(errors: [:overlap], active: 4)
      expect(page.first.personalized_reasons).to eq([{ kind: "semantic", seed_title: seed.title }])
      expect(PersonalizedFeed::Feed::Metrics.summary).to include(momentum_visits: 1)
    end

    it "counts a measured lack of overlap when combining interests without embeddings" do
      other = Fabricate(:topic_with_op)
      run_job
      store_inventory(reader.id, candidates: [])
      scope = TopicQuery.new(reader).personalized_eligible_topics
      inventory = PersonalizedFeed::Feed::Prepare.inventory(reader)
      original = described_class.for_reader(reader, inventory, scope:)
      PersonalizedFeed::Feedback.create!(user: reader, topic: other, affinity: 1)
      combined = described_class.for_reader(reader, inventory, scope:)
      original_strength = original.evidence.sole[:signals].sole[:strength]
      combined_strength = combined.evidence.sole[:signals].sole[:strength]
      expect(combined_strength).to be_positive
      expect(combined_strength).to be < original_strength
    end

    it "rechecks the seed on a later page as well as a new ranking" do
      run_job
      store_inventory(reader.id, candidates: [])
      token = page.first.personalized_snapshot
      seed.update!(category: Fabricate(:private_category, group: Fabricate(:group)))

      expect(page(snapshot: token)).to be_empty
      expect(page).to be_empty
      expect(PersonalizedFeed::Feed::Status.call(reader)).to include(
        preparation_status: "no_history",
      )
    end

    it "honors a muted candidate and an excluded seed after the matrix is cached" do
      run_job
      store_inventory(reader.id, candidates: [])
      expect(page.pluck(:id)).to eq([related.id])
      TopicUser.change(
        reader.id,
        related.id,
        notification_level: TopicUser.notification_levels[:muted],
      )
      expect(page).to be_empty
      TopicUser.change(
        reader.id,
        related.id,
        notification_level: TopicUser.notification_levels[:regular],
      )
      PersonalizedFeed::Feedback.find_by(user: reader, topic: seed).update!(excluded_seed: true)
      expect(page).to be_empty
    end

    it "does not use a sample after its expiry or after the public pool changes" do
      run_job
      store_inventory(reader.id, candidates: [])
      expect(page.pluck(:id)).to eq([related.id])
      SiteSetting.personalized_feed_excluded_categories = Fabricate(:category).id.to_s
      expect(described_class.summary).to be_nil
      expect(page).to be_empty
      SiteSetting.personalized_feed_excluded_categories = ""
      freeze_time(5.minutes.from_now)
      expect(described_class.summary).to be_nil
      expect(page).to be_empty
    end

    it "uses prepared matches without inventing participant evidence if Redis evicts a row" do
      run_job
      extra = Fabricate(:topic_with_op)
      store_inventory(reader.id, candidates: [{ topic_id: extra.id, seed_id: seed.id, score: 0.5 }])
      window = described_class.current(PersonalizedFeed::Feed::Retrieval.model_key)
      Discourse.redis.hdel(window[:matrix], seed.id)
      expect(page.pluck(:id)).to eq([extra.id])
      expect(PersonalizedFeed::Feed::Metrics.summary).to include(
        participants_topics_served: 0,
        unmeasured_topics_served: 1,
      )
    end

    it "carries the measured reply label through attribution even after a new public reply" do
      quiet = Fabricate(:topic_with_op)
      [first, second].each { |user| reply(quiet, user, created_at: 2.hours.ago) }
      run_job
      store_inventory(reader.id, candidates: [])
      shown = page.find { |topic| topic.id == quiet.id }
      reply(quiet, Fabricate(:user))
      events =
        %w[exposed opened].map do |kind|
          {
            snapshot: shown.personalized_snapshot,
            topic_id: quiet.id,
            kind:,
            groups: ["active_topics"],
          }
        end
      2.times { PersonalizedFeed::Feed::Snapshot.events(reader.id, events) }
      PersonalizedFeed::Activity::RecordReading.call(
        user_id: reader.id,
        topic_id: quiet.id,
        msecs: 30_000,
      )
      PersonalizedFeed::Feed::Metrics.flush!
      expect(PersonalizedFeed::Feed::Metrics.summary).to include(
        active_topics_served: 1,
        active_topics_reads: 0,
        quiet_topics_served: 1,
        quiet_topics_exposed: 1,
        quiet_topics_opened: 1,
        quiet_topics_reads: 1,
        participants_topics_reads: 1,
        distinct_first_page_topics: 2,
        distinct_quiet_topics: 1,
      )
    end
  end
end
