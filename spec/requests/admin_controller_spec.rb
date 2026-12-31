# frozen_string_literal: true

RSpec.describe PersonalizedFeed::AdminController do
  fab!(:admin)
  fab!(:user)

  before do
    freeze_time(Time.utc(2026, 12, 21, 12))
    SiteSetting.personalized_feed_enabled = true
  end

  describe "#index" do
    it "keeps metrics behind the administrator permission" do
      sign_in(user)
      get "/admin/personalized-feed.json"
      expect(response.status).to eq(403)
    end

    it "reports recent discussion coverage without exposing participant or topic details" do
      sign_in(admin)
      topics = Fabricate.times(4, :topic_with_op)
      topics.each do |topic|
        Fabricate(:post, topic:, user:, created_at: 5.minutes.ago)
        Fabricate(:post, topic:, user: admin, created_at: 2.minutes.ago)
      end
      PersonalizedFeed::Feed::TopicWindow.request
      job = Jobs::PersonalizedFeedMomentum.jobs.last
      Jobs::PersonalizedFeedMomentum.new.execute(job["args"].first.symbolize_keys)

      get "/admin/personalized-feed.json"
      expect(response.status).to eq(200)
      summary = response.parsed_body["momentum"]
      expect(summary.keys).to contain_exactly(
        "measured_at",
        "errors",
        "topics",
        "minimum_active",
        "sparse",
        "active",
        "duration_ms",
        "timed_out",
      )
      expect(summary["duration_ms"]).to be_positive
      expect(summary).to include(
        "active" => 4,
        "minimum_active" => 4,
        "sparse" => false,
        "errors" => [],
      )
      expect(response.body).not_to include(topics.first.title, user.username, "pf:momentum")
    end

    it "reports daily counts, windowed visitors and timing bounds without user or topic data" do
      sign_in(admin)
      metrics = PersonalizedFeed::Feed::Metrics
      today = Time.current
      freeze_time(10.days.ago)
      metrics.record(user.id, sessions: 1, visits: 1, pending_visits: 1)
      metrics.flush!
      freeze_time(today)
      metrics.record(
        user.id,
        sessions: 1,
        visits: 1,
        ready_visits: 1,
        **metrics.duration(:build, 0.046),
      )
      metrics.record(
        admin.id,
        sessions: 1,
        visits: 1,
        ready_visits: 1,
        **metrics.duration(:build, 2.5),
      )

      get "/admin/personalized-feed.json"
      expect(response.status).to eq(200)
      expect(response.parsed_body).to include(
        "days" => 7,
        "visits" => 2,
        "users" => 2,
        "pending_visits" => 0,
      )
      expect(response.parsed_body.dig("timings", "build")).to include(
        "samples" => 2,
        "p50_ms" => 50,
        "p95_ms" => "over",
        "max_bound_ms" => 2000,
      )
      expect(response.parsed_body.dig("timings", "prepare")).to eq("samples" => 0)
      expect(response.parsed_body["daily"].size).to eq(7)
      expect(response.parsed_body["daily"].last).to include(
        "day" => "2026-12-21",
        "ready_visits" => 2,
      )
      expect(response.parsed_body).not_to have_key("by_method")
      expect(response.body).not_to include(user.username, user.email)

      get "/admin/personalized-feed.json", params: { days: 28 }
      expect(response.parsed_body).to include(
        "days" => 28,
        "visits" => 3,
        "users" => 2,
        "pending_visits" => 1,
      )
      expect(response.parsed_body["daily"].size).to eq(28)
    end

    it "limits the reporting period to supported windows" do
      sign_in(admin)
      ["7days", 0, 365, [28]].each do |value|
        get "/admin/personalized-feed.json", params: { days: value }
        expect(response.status).to eq(400)
      end
    end
  end
end
