# frozen_string_literal: true

RSpec.describe PersonalizedFeed::Feed::Snapshot do
  fab!(:user) { Fabricate(:user, refresh_auto_groups: true) }
  fab!(:seed, :topic_with_op)
  fab!(:related, :topic_with_op)

  before do
    freeze_time
    SiteSetting.personalized_feed_enabled = true
    SiteSetting.personalized_feed_allowed_groups = Group::AUTO_GROUPS[:trust_level_0].to_s
    store_inventory(user.id, candidates: [{ topic_id: related.id, score: 1.0, seed_id: seed.id }])
  end

  def reading(topic, msecs)
    PersonalizedFeed::Activity::RecordReading.call(user_id: user.id, topic_id: topic.id, msecs:)
  end

  describe ".resolve" do
    it "credits a completion during list assembly once, including when the wall clock is frozen" do
      model = PersonalizedFeed::Feed::Retrieval.model_key
      revision = nil
      PersonalizedFeed::Feed::Build
        .expects(:call)
        .with do |reader|
          revision = PersonalizedFeed::State.version(reader.id)
          described_class.resolve(reader.id, revision, model, "ready")
          true
        end
        .returns([])

      snapshot = described_class.fetch(user)
      expect(snapshot[:status][:preparation_status]).to eq("pending")
      described_class.resolve(user.id, revision, model, "no_history")
      expect(PersonalizedFeed::Feed::Metrics.summary).to include(
        pending_ready: 1,
        pending_no_history: 0,
      )
    end
  end

  describe ".events" do
    it "counts each issued stage once and credits only reading after the open" do
      snapshot = described_class.fetch(user)
      token = snapshot[:token]
      2.times { described_class.issue(user.id, snapshot, [related.id, seed.id]) }
      reading(related, 45_000)
      events =
        [related, seed].flat_map do |topic|
          %w[opened exposed].map { |kind| { topic_id: topic.id, snapshot: token, kind: } }
        end
      2.times { described_class.events(user.id, events) }
      reading(seed, 40_000)
      reading(related, 20_000)
      expect(PersonalizedFeed::Feed::Metrics.summary).to include(
        personalized_served: 1,
        personalized_exposed: 1,
        personalized_opened: 1,
        personalized_reads: 0,
        discovery_opens: 1,
        discovery_reads: 0,
      )
      queries =
        track_sql_queries do
          reading(related, 10_000)
          described_class.events(user.id, events)
          reading(related, 60_000)
        end
      expect(queries).to be_empty
      PersonalizedFeed::Feed::Metrics.flush!
      expect(PersonalizedFeed::Feed::Metrics.summary).to include(
        personalized_reads: 1,
        discovery_reads: 1,
      )
    end

    it "keeps the public activity comparison fixed at ranking time and counts only discovery" do
      older = Fabricate(:topic_with_op, last_posted_at: 1.week.ago)
      read = Fabricate(:topic_with_op, last_posted_at: 2.weeks.ago)
      TopicUser.create!(user:, topic: read, last_visited_at: 1.week.ago)
      Fabricate.times(10, :topic_with_op, last_posted_at: 1.day.ago)
      store_inventory(
        user.id,
        candidates:
          [related, older, read].map do |topic|
            { topic_id: topic.id, seed_id: seed.id, score: 1.0 }
          end,
      )
      snapshot = described_class.fetch(user)
      older.update!(last_posted_at: 1.minute.from_now)
      described_class.issue(user.id, snapshot, [related.id, older.id, read.id])
      events =
        [related, older, read].flat_map do |topic|
          %w[exposed opened].map do |kind|
            { topic_id: topic.id, snapshot: snapshot[:token], kind: }
          end
        end
      2.times { described_class.events(user.id, events) }
      [older, read].each { |topic| reading(topic, 31_000) }
      PersonalizedFeed::Feed::Metrics.flush!
      expect(PersonalizedFeed::Feed::Metrics.summary).to include(
        recent_discovery_served: 1,
        recent_discovery_exposed: 1,
        recent_discovery_opened: 1,
        recent_discovery_reads: 0,
        other_discovery_served: 1,
        other_discovery_exposed: 1,
        other_discovery_opened: 1,
        other_discovery_reads: 1,
        personalized_reads: 2,
        discovery_reads: 1,
      )
    end

    it "credits the original position and evidence only on the first page" do
      TopicQuery.any_instance.stubs(:per_page_setting).returns(11)
      matches = [related, *Fabricate.times(12, :topic_with_op)]
      store_inventory(
        user.id,
        candidates: matches.map { |topic| { topic_id: topic.id, seed_id: seed.id, score: 1.0 } },
      )
      first = TopicQuery.new(user).list_personalized.topics
      token = first.first.personalized_snapshot
      next_page = TopicQuery.new(user).list_personalized(snapshot: token, cursor: 11).topics
      expect(first.length).to eq(11)
      expect(next_page).to be_present
      # Even after a topic is muted, reissuing a page cannot move a previous
      # impression to another band or start tracking page two as page one.
      TopicUser.change(
        user.id,
        first.first.id,
        notification_level: TopicUser.notification_levels[:muted],
      )
      TopicQuery.new(user).list_personalized(snapshot: token)
      clicked = [first[4], first[5], first[10], next_page.first]
      events =
        clicked.flat_map do |topic|
          %w[opened exposed].map do |kind|
            {
              topic_id: topic.id,
              snapshot: token,
              kind:,
              groups: %w[positions_1_5 combined_topics],
            }
          end
        end
      2.times { described_class.events(user.id, events) }
      clicked.each { |topic| reading(topic, 30_000) }
      metrics = PersonalizedFeed::Feed::Metrics
      metrics.flush!
      expect(metrics.summary).to include(
        positions_1_5_served: 5,
        positions_6_10_served: 5,
        positions_11_plus_served: 1,
        positions_1_5_exposed: 1,
        positions_6_10_opened: 1,
        positions_11_plus_reads: 1,
        positions_1_5_reads: 1,
        positions_6_10_reads: 1,
        semantic_topics_served: 11,
        semantic_topics_reads: 3,
        combined_topics_reads: 0,
        personalized_reads: 4,
      )
    end

    it "expires attribution, independently of the active reading buffer" do
      snapshot = described_class.fetch(user)
      described_class.issue(user.id, snapshot, [related.id])
      described_class.events(
        user.id,
        [{ topic_id: related.id, snapshot: snapshot[:token], kind: "opened" }],
      )
      freeze_time(31.minutes.from_now)
      reading(related, 40_000)
      expect(PersonalizedFeed::Feed::Metrics.summary).to include(
        personalized_opened: 1,
        personalized_reads: 0,
      )
      expect(PersonalizedFeed::State.read(user.id, "pending")).to be_present
    end

    it "keeps reading on popular fill and continuing threads separate from discoveries" do
      TopicHotScore.create!(topic: seed, score: 10)
      TopicUser.create!(user:, topic: related, last_visited_at: 1.day.ago)
      page = TopicQuery.new(user).list_personalized.topics
      events =
        page.map do |topic|
          { topic_id: topic.id, snapshot: topic.personalized_snapshot, kind: "opened" }
        end
      described_class.events(user.id, events)
      page.each { |topic| reading(topic, 30_000) }
      expect(PersonalizedFeed::Feed::Metrics.summary).to include(
        personalized_reads: 1,
        discovery_reads: 0,
        popular_reads: 1,
        continuing_first_five: 1,
      )
    end
  end
end
