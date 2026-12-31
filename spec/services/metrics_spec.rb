# frozen_string_literal: true

RSpec.describe PersonalizedFeed::Feed::Metrics do
  let(:day) { Time.current.utc.to_date }
  let(:key) { "pf:v4:metrics:#{day.iso8601}" }

  before { freeze_time(Time.utc(2026, 10, 19, 12)) }

  describe ".record" do
    it "records bounded, expiring counters and visitor sketches without SQL" do
      queries = track_sql_queries { described_class.record(1, sessions: 1, visits: 1, exposed: 3) }

      expect(queries).to be_empty
      expect(Discourse.redis.hgetall(key)).to include("sessions" => "1", "exposed" => "3")
      expect(Discourse.redis.ttl(key)).to be_between(1, described_class::TTL.to_i)
      expect(Discourse.redis.ttl("pf:v5:visitors:#{day.iso8601}")).to be_between(
        1,
        described_class::TTL.to_i,
      )
      expect(described_class.summary[:users]).to eq(1)
    end

    it "estimates distinct first-page and quiet topics across readers and UTC days" do
      rows = [{ topic_id: 11, quiet: true }, { topic_id: 12, quiet: false }]
      described_class.record(1, { visits: 1 }, rows)
      described_class.record(2, { visits: 1 }, rows)
      expect(Discourse.redis.ttl("pf:v5:quiet_topics:#{day.iso8601}")).to be_positive
      freeze_time(8.days.from_now)
      now = [{ topic_id: 11, quiet: false }, { topic_id: 13 }]
      described_class.record(1, { visits: 1 }, now)

      expect(described_class.summary).to include(
        visits: 1,
        users: 1,
        distinct_first_page_topics: 2,
        distinct_quiet_topics: 0,
      )
      expect(described_class.summary(period: 28)).to include(
        visits: 3,
        users: 2,
        distinct_first_page_topics: 3,
        distinct_quiet_topics: 1,
      )
    end
  end

  it "counts readers once per period and only recognizes a return on a different day within a week" do
    SiteSetting.personalized_feed_enabled = true
    SiteSetting.personalized_feed_allowed_groups = Group::AUTO_GROUPS[:trust_level_0].to_s
    visitor = Fabricate(:user, refresh_auto_groups: true)
    PersonalizedFeed::State.enable_processing(visitor)
    2.times { described_class.record(visitor.id, visits: 1, discovery_reads: 2) }
    expect(described_class.summary).to include(
      users: 1,
      returning_users: 0,
      discovery_readers: 1,
      discovery_reads: 4,
    )
    freeze_time 8.days.from_now
    described_class.record(visitor.id, visits: 1)
    expect(described_class.summary(period: 28)).to include(users: 1, returning_users: 0)
    freeze_time 7.days.from_now
    2.times { described_class.record(visitor.id, visits: 1) }
    expect(described_class.summary).to include(users: 1, returning_users: 1, discovery_readers: 0)
    expect(described_class.summary(period: 28)).to include(
      users: 1,
      returning_users: 1,
      discovery_readers: 1,
    )
    expect(Discourse.redis.ttl(PersonalizedFeed::State.key(visitor.id))).to be_positive
  end

  describe ".flush_day!" do
    it "saves each counter once and adds only later increments on repeated flushes" do
      counts = described_class::COUNTERS.index_with(2)
      described_class.record(1, counts)
      described_class.flush_day!(day)
      described_class.flush_day!(day)
      described_class.record(1, sessions: 1, opened: 3)
      described_class.flush_day!(day)
      described_class.flush_day!(day)

      row = PersonalizedFeed::DailyMetric.find_by!(day:)
      expected = counts.merge(sessions: 3, opened: 5).stringify_keys
      expect(row.attributes.slice(*expected.keys)).to eq(expected)
      expect(row.last_flushed_at).to eq_time(Time.current)
      expect(PersonalizedFeed::DailyMetric.where(day:).count).to eq(1)
    end

    it "leaves an unchanged checkpoint alone until new measurements arrive" do
      described_class.record(1, sessions: 1, visits: 1, tag_topics_served: 2)
      described_class.flush_day!(day)
      row = PersonalizedFeed::DailyMetric.find_by!(day:)
      freeze_time(15.minutes.from_now)

      expect { described_class.flush_day!(day) }.not_to change { row.reload.last_flushed_at }

      described_class.record(1, discovery_reads: 1)
      expect { described_class.flush_day!(day) }.to change { row.reload.last_flushed_at }
      expect(row.diagnostics["discovery_reads"]).to eq(1)
    end

    it "retains saved totals when Redis is lost and counts a recreated day's hash separately" do
      described_class.record(1, sessions: 5, exposed: 8)
      described_class.flush_day!(day)
      Discourse.redis.del(key)

      expect(described_class.summary).to include(sessions: 5, exposed: 8)
      described_class.record(2, sessions: 2, exposed: 1)
      expect(described_class.summary).to include(sessions: 7, exposed: 9)
      described_class.flush_day!(day)
      described_class.flush_day!(day)

      expect(PersonalizedFeed::DailyMetric.find_by!(day:)).to have_attributes(
        sessions: 7,
        exposed: 9,
      )
      expect(described_class.summary).to include(sessions: 7, exposed: 9)
    end

    it "adopts legacy Redis counters without counting them again after the next event" do
      Discourse.redis.hset(key, "sessions", 3)
      described_class.flush_day!(day)
      described_class.record(1, sessions: 2)
      described_class.flush_day!(day)

      expect(PersonalizedFeed::DailyMetric.find_by!(day:).sessions).to eq(5)
      expect(described_class.summary[:sessions]).to eq(5)
    end

    it "retries a rolled-back flush without losing or duplicating counts" do
      described_class.record(1, sessions: 3)
      PersonalizedFeed::DailyMetric.transaction(requires_new: true) do
        described_class.flush_day!(day)
        raise ActiveRecord::Rollback
      end
      expect(PersonalizedFeed::DailyMetric.where(day:)).to be_empty

      described_class.flush_day!(day)

      expect(PersonalizedFeed::DailyMetric.find_by!(day:).sessions).to eq(3)
    end

    it "captures events reported for an earlier UTC day after its first flush" do
      described_class.record(1, sessions: 1)
      described_class.flush_day!(day)
      described_class.record(1, opened: 1)
      previous_day = day
      freeze_time(1.day.from_now)

      described_class.flush!

      expect(PersonalizedFeed::DailyMetric.find_by!(day: previous_day)).to have_attributes(
        sessions: 1,
        opened: 1,
      )
    end
  end

  describe ".summary" do
    it "preserves diagnostics across mixed-version flushes and a Redis reset" do
      described_class.record(1, visits: 3, combined_topics_served: 2, unknown_counter: 10)
      described_class.flush_day!(day)
      row = PersonalizedFeed::DailyMetric.find_by!(day:)
      expect(row.diagnostics).to eq("visits" => 3, "combined_topics_served" => 2)
      row.update!(redis_checkpoint: { "sessions" => 0 })
      described_class.record(1, visits: 2)
      2.times { described_class.flush_day!(day) }
      Discourse.redis.del(key)
      described_class.record(1, visits: 1)
      expect(described_class.summary).to include(visits: 6, combined_topics_served: 2)
      described_class.flush_day!(day)
      expect(row.reload.diagnostics).to eq("visits" => 6, "combined_topics_served" => 2)
    end

    it "combines durable counters with live increments and unions visitors across seven days" do
      now = Time.current
      freeze_time(1.day.ago)
      described_class.record(1, sessions: 2, visits: 2, served: 4)
      described_class.flush_day!(Time.current.utc.to_date)
      freeze_time(now)
      described_class.record(1, sessions: 1, visits: 1)
      described_class.record(2, sessions: 1, visits: 1)
      described_class.flush_day!(day)
      described_class.record(2, sessions: 1, visits: 1, served: 2)

      result = nil
      queries = track_sql_queries { result = described_class.summary }

      expect(result).to include(sessions: 5, served: 6, users: 2)
      expect(queries.grep(/\A\s*(INSERT|UPDATE|DELETE)/i)).to be_empty
    end

    it "excludes days before the seven-day window even when their SQL counters remain" do
      now = Time.current
      freeze_time(7.days.ago)
      described_class.record(1, sessions: 4, visits: 4)
      described_class.flush_day!(Time.current.utc.to_date)
      freeze_time(now)
      described_class.record(2, sessions: 1, visits: 1)

      expect(described_class.summary).to include(sessions: 1, users: 1)
    end
  end

  context "with concurrent flushes" do
    self.use_transactional_tests = false

    after { PersonalizedFeed::DailyMetric.delete_all }

    it "serializes overlapping flushes without counting the snapshot twice" do
      described_class.record(1, sessions: 3)
      ready = Queue.new
      start = Queue.new
      current_day = day
      ActiveRecord::Base.connection_pool.release_connection
      threads =
        2.times.map do
          Thread.new do
            ActiveRecord::Base.connection_pool.with_connection do
              ready << true
              start.pop
              described_class.flush_day!(current_day)
            end
          end
        end
      Timeout.timeout(10) { 2.times { ready.pop } }
      2.times { start << true }
      threads.each(&:value)

      expect(PersonalizedFeed::DailyMetric.where(day: current_day).pluck(:sessions)).to eq([3])
    end
  end
end
