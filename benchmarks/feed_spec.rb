# frozen_string_literal: true

require_relative "probe"

RSpec.describe PersonalizedFeed::Feed::Build do
  include PersonalizedFeed::Probe

  it "measures warm list construction with a full inventory, page turns and event costs" do
    SiteSetting.personalized_feed_enabled = true
    SiteSetting.personalized_feed_allowed_groups = Group::AUTO_GROUPS[:trust_level_0].to_s
    SiteSetting.ai_embeddings_enabled = false if SiteSetting.respond_to?(:ai_embeddings_enabled=)
    user = Fabricate(:user, refresh_auto_groups: true)
    groups = Fabricate.times(4, :category)
    seeds = groups.map { |category| Fabricate(:topic_with_op, category:) }
    candidates =
      Array.new(described_class::LIMIT) do |index|
        topic = Fabricate(:topic_with_op, category: groups[index % groups.size])
        score = 1 / Math.sqrt(index + 1)
        {
          topic_id: topic.id,
          score:,
          signals: [
            { kind: "collaborative", seed_id: seeds[index % seeds.size].id, strength: score },
            { kind: "semantic", seed_id: seeds[(index + 1) % seeds.size].id, strength: score / 2 },
            { kind: "category", seed_id: seeds[index % seeds.size].id, strength: score / 4 },
          ],
        }
      end
    PersonalizedFeed::State.enable_processing(user)
    store_inventory(user.id, candidates:)
    DB.exec("ANALYZE topics, topic_users, categories, posts")
    3.times { TopicQuery.new(user).list_personalized }
    TopicQuery.new(user).list_latest
    probe("latest_list") { TopicQuery.new(user).list_latest }
    first = probe("personalized_first_page") { TopicQuery.new(user).list_personalized }
    snapshot = PersonalizedFeed::Feed::Snapshot.fetch(user)
    token = snapshot[:token]
    turn = -> { TopicQuery.new(user).list_personalized(snapshot: token, cursor: 30) }
    turn.call
    second = probe("personalized_page_two") { turn.call }
    slice = snapshot[:rows].first(300)
    PersonalizedFeed::Feed::Snapshot.issue(user.id, snapshot, slice.pluck(:topic_id))
    events =
      probe("exposure", samples: 100) do |i|
        PersonalizedFeed::Feed::Snapshot.events(
          user.id,
          [{ snapshot: token, topic_id: slice[i][:topic_id], kind: "exposed" }],
        )
      end
    reading =
      probe("reading") do
        PersonalizedFeed::Activity::RecordReading.call(
          user_id: user.id,
          topic_id: seeds.first.id,
          msecs: 1000,
        )
      end
    sizes = {
      snapshot_bytes:
        Discourse
          .redis
          .get(PersonalizedFeed::State.transient_key(user.id, "snapshots"))
          .to_s
          .bytesize,
    }
    sizes[:ranking_bytes] = Discourse
      .redis
      .hvals(PersonalizedFeed::State.transient_key(user.id, "rankings"))
      .sum(&:bytesize)
    sizes[:prepared_json_bytes] = PersonalizedFeed::UserState
      .find_by(user:)
      .candidates
      .to_json
      .bytesize
    puts "PF_STORAGE #{sizes.to_json}"

    report_storage(user)
    if ENV["PF_PROFILE"]
      require "stackprof"
      require "stackprof/report"
      profile =
        StackProf.run(mode: :wall, interval: 500) do
          50.times { TopicQuery.new(user).list_personalized }
        end
      report = StackProf::Report.new(profile)
      report.print_text(false, 22)
      report.print_text(true, 25, nil, nil, [/PersonalizedFeed/])
    end

    expect(snapshot[:rows].size).to eq(described_class::LIMIT)
    [first, second].each do |stats|
      expect(stats[:max_writes]).to eq(0)
      expect(stats[:max_topic_objects]).to be <= TopicQuery::DEFAULT_PER_PAGE_COUNT
    end
    expect(reading[:max_sql]).to eq(0)
    expect(events[:max_sql]).to eq(0)
  end
end
