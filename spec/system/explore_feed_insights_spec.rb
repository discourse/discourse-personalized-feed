# frozen_string_literal: true

RSpec.describe "Explore personalized feed insights" do
  include ThemeScreenshotMarker

  fab!(:admin)
  fab!(:readers) { Fabricate.times(12, :user, refresh_auto_groups: true) }
  let(:insights) { PageObjects::Pages::PersonalizedFeedInsights.new }

  before do
    SiteSetting.personalized_feed_enabled = true
    SiteSetting.personalized_feed_allowed_groups = Group::AUTO_GROUPS[:trust_level_0].to_s
    today = Time.current
    readers.each { |member| PersonalizedFeed::State.enable_processing(member) }
    visits_by_day = [
      7,
      9,
      6,
      8,
      10,
      7,
      9,
      8,
      6,
      7,
      11,
      10,
      8,
      6,
      9,
      11,
      7,
      8,
      6,
      10,
      8,
      6,
      9,
      7,
      11,
      8,
      10,
      6,
    ]
    visits_by_day.each_with_index do |visits, index|
      freeze_time(today - (27 - index).days)
      delivered =
        Array.new(27) { |slot| { topic_id: index * 9 + slot + 1, quiet: slot.between?(18, 21) } }
      readers
        .first(visits)
        .each_with_index do |member, i|
          PersonalizedFeed::Feed::Metrics.record(
            member.id,
            { visits: 1, discovery_reads: i < visits - 2 ? 1 : 0 },
            i.zero? ? delivered : nil,
          )
        end
      PersonalizedFeed::Feed::Metrics.record(
        admin.id,
        ready_visits: visits - 2,
        pending_visits: 1,
        no_history_visits: 1,
        pending_ready: 1,
        feedback_more: 1,
        feedback_dismiss: index % 2,
        discovery_opens: visits,
        recent_discovery_served: 6,
        recent_discovery_exposed: 4,
        recent_discovery_opened: 2,
        recent_discovery_reads: 1,
        other_discovery_served: 11,
        other_discovery_exposed: 10,
        other_discovery_opened: visits - 2,
        other_discovery_reads: visits - 3,
        fill_only_visits: 2,
        personalized_first_page: 20,
        fresh_first_page: 2,
        popular_first_page: 4,
        followed_first_page: 1,
        positions_1_5_served: 18,
        positions_1_5_exposed: 15,
        positions_1_5_opened: visits,
        positions_1_5_reads: visits - 2,
        positions_6_10_served: 6,
        positions_6_10_exposed: 5,
        positions_6_10_opened: 2,
        positions_6_10_reads: 1 + index % 2,
        positions_11_plus_served: 3,
        positions_11_plus_exposed: 1,
        positions_11_plus_opened: index % 2,
        positions_11_plus_reads: index % 3 == 1 && index.odd? ? 1 : 0,
        combined_topics_served: 10,
        combined_topics_exposed: 9,
        combined_topics_opened: visits - 4,
        combined_topics_reads: visits - 5,
        semantic_topics_served: 6,
        semantic_topics_exposed: 4,
        semantic_topics_opened: 2,
        semantic_topics_reads: 2,
        collaborative_topics_served: 2,
        collaborative_topics_exposed: 1,
        collaborative_topics_opened: 1,
        collaborative_topics_reads: 1,
        participants_topics_served: 1,
        participants_topics_exposed: 1,
        category_topics_served: 1,
        momentum_visits: 4,
        active_topics_served: 18,
        active_topics_exposed: 14,
        active_topics_opened: 8,
        active_topics_reads: 5,
        quiet_topics_served: 4,
        quiet_topics_exposed: 3,
        quiet_topics_opened: 2,
        quiet_topics_reads: 1,
        unmeasured_topics_served: 5,
        recent_first_page: 22,
        older_first_page: 5,
        unseen_first_five: 10,
        continuing_first_five: 3,
        caught_up_first_five: 1,
        first_five_categories: 9,
        fresh_served: 2,
        fresh_exposed: 2,
        fresh_opened: 1,
        fresh_reads: index % 2,
        followed_served: 1,
        followed_exposed: 1,
        followed_opened: index % 2,
        followed_reads: index % 3 == 1 && index.odd? ? 1 : 0,
        personalized_served: 24,
        personalized_exposed: 17,
        personalized_opened: visits,
        personalized_reads: visits - 1,
        popular_served: 4,
        popular_exposed: 3,
        popular_opened: 2,
        popular_reads: 1,
        demand_preparations: 2,
        warm_preparations: 3,
        seeded_preparations: 4,
        matched_preparations: 3,
        seeds: 22,
        collaborative_matched_seeds: 14,
        build_ms_50: visits - 1,
        build_ms_100: 1,
        queue_ms_500: 4,
        queue_ms_1000: 1,
        prepare_ms_250: 3,
        prepare_ms_500: 2,
        wait_ms_2000: 1,
      )
    end
    PersonalizedFeed::Feed::Scheduler.request(readers.last, warm: true)
    Discourse.cache.write("pf:health", { last_success: 2.minutes.ago }, expires_in: 1.day)
    Discourse.cache.write(
      PersonalizedFeed::TopicActivity.cache_key,
      { counts: { 30 => 320, 365 => 2180 }, total: 5600, measured_at: today.to_i },
      expires_in: 1.hour,
    )
    sign_in(admin)
  end

  it "lets an admin inspect daily visits, signal overlap and timing bounds" do
    insights.visit
    expect(insights).to have_days(7)
    expect(insights).to have_metric("personalized", "168")
    expect(insights).to have_metric("other_discovery", "77")
    screenshot_marker(label: "personalized-feed-admin-overview")
    insights.show_period(28)
    expect(insights).to have_days(28)
    expect(insights).to have_metric("personalized", "672")
    screenshot_marker(label: "personalized-feed-admin-month")
    insights.show_report("composition")
    expect(insights).to have_metric("combined_topics", "50%")
    screenshot_marker(label: "personalized-feed-admin-mix")
    expect(insights).to have_metric("positions_1_5", "504")
    insights.show_reading_table
    screenshot_marker(label: "personalized-feed-admin-position")
    insights.group_reading_by("support")
    expect(insights).to have_reading("combined_topics", "280")
    insights.show_reading_table
    screenshot_marker(label: "personalized-feed-admin-evidence")
    insights.group_reading_by("replies")
    expect(insights).to have_reading("quiet_topics", "112")
    expect(insights).to have_reading("active_topics", "504")
    insights.show_reading_table
    screenshot_marker(label: "personalized-feed-admin-replies")
    insights.show_report("operations")
    expect(insights).to have_metric("momentum_visits", "112")
    expect(insights).to have_metric("build", "50 ms")
    expect(insights).to have_metric("build", "100 ms")
    expect(insights).to have_metric("wait", "2 s")
    screenshot_marker(label: "personalized-feed-admin-operations")
  end
end
