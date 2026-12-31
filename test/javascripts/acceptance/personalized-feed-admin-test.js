import { click, triggerEvent, visit } from "@ember/test-helpers";
import { test } from "qunit";
import { acceptance } from "discourse/tests/helpers/qunit-helpers";

const URL = "/admin/plugins/discourse-personalized-feed/personalized-feed";
const PERIOD = ".personalized-feed-admin__periods";
const VIEWS = ".personalized-feed-admin__views";
const REPORT = ".personalized-feed-admin";
const TREND = ".personalized-feed-trend";
let data;
let failPeriod;

function report(days = 7) {
  const daily = Array.from({ length: days }, (_, i) => {
    const visits = (i % 5) + 3;
    return {
      day: moment
        .utc("2026-12-22")
        .subtract(days - i - 1, "day")
        .format("YYYY-MM-DD"),
      visits,
      ready_visits: visits - 1,
      empty_first_pages: i % 2,
      discovery_reads: i + 1,
    };
  });
  const sum = (key) => daily.reduce((total, day) => total + day[key], 0);
  return {
    days,
    daily,
    visits: sum("visits"),
    ready_visits: sum("ready_visits"),
    discovery_reads: sum("discovery_reads"),
    discovery_opens: 44,
    fill_only_visits: 4,
    empty_first_pages: sum("empty_first_pages"),
    pending_visits: 4,
    pending_ready: 2,
    pending_no_history: 1,
    no_history_visits: 1,
    no_matches_visits: 1,
    failed_visits: 1,
    users: 23,
    eligible_users: 92,
    recent_discovery_served: 124,
    recent_discovery_reads: 9,
    other_discovery_served: 274,
    other_discovery_reads: sum("discovery_reads") - 9,
    returning_users: 14,
    discovery_readers: 12,
    personalized_served: 642,
    personalized_exposed: 302,
    personalized_opened: 56,
    personalized_reads: 39,
    fresh_served: 56,
    fresh_exposed: 28,
    fresh_opened: 12,
    fresh_reads: 5,
    followed_served: 32,
    followed_exposed: 17,
    followed_opened: 8,
    followed_reads: 2,
    popular_served: 84,
    popular_exposed: 50,
    popular_opened: 7,
    popular_reads: 3,
    personalized_first_page: 400,
    fresh_first_page: 50,
    followed_first_page: 30,
    popular_first_page: 20,
    combined_topics_served: 160,
    combined_topics_exposed: 101,
    combined_topics_opened: 31,
    combined_topics_reads: 19,
    positions_1_5_served: 135,
    positions_1_5_exposed: 118,
    positions_1_5_opened: 21,
    positions_1_5_reads: 14,
    semantic_topics_served: 80,
    collaborative_topics_served: 60,
    participants_topics_served: 16,
    active_topics_served: 320,
    quiet_topics_served: 80,
    quiet_topics_exposed: 51,
    quiet_topics_opened: 18,
    quiet_topics_reads: 9,
    unmeasured_topics_served: 100,
    momentum_visits: 23,
    distinct_first_page_topics: 120,
    distinct_quiet_topics: 37,
    momentum: {
      active: 38,
      minimum_active: 4,
      topics: 128,
      measured_at: 1797939000,
      duration_ms: 370,
      errors: [],
    },
    tag_topics_served: 63,
    category_topics_served: 21,
    recent_first_page: 325,
    mid_age_first_page: 150,
    older_first_page: 20,
    archive_first_page: 5,
    unseen_first_five: 75,
    continuing_first_five: 20,
    caught_up_first_five: 5,
    first_five_categories: 61,
    feedback_more: 6,
    feedback_less: 2,
    feedback_dismiss: 4,
    feedback_exclude_seed: 1,
    warm_preparations: 90,
    demand_preparations: 32,
    partial_preparations: 2,
    seeded_preparations: 105,
    matched_preparations: 99,
    seeds: 550,
    embedding_seeds: 510,
    embedded_seeds: 228,
    semantic_matched_seeds: 102,
    collaborative_matched_seeds: 186,
    ranking_version: 8,
    embeddings_available: true,
    health: { last_success: "2026-12-22T15:05:00Z" },
    topic_activity: {
      total: 1550,
      counts: { 30: 120, 365: 900 },
      measured_at: 1797939000,
    },
    timings: {
      build: { samples: 32, p50_ms: 50, p95_ms: 200, max_bound_ms: 2000 },
      prepare: { samples: 122, p50_ms: 500, p95_ms: 2000, max_bound_ms: 60000 },
      queue: { samples: 125, p50_ms: 100, p95_ms: 1000, max_bound_ms: 120000 },
      wait: { samples: 2, p50_ms: 5000, p95_ms: "over", max_bound_ms: 120000 },
    },
  };
}

function setup(needs) {
  needs.user({ admin: true });
  needs.hooks.beforeEach(() => {
    data = report();
    failPeriod = false;
  });
  needs.pretender((server, helper) => {
    server.get("/admin/plugins/discourse-personalized-feed.json", () =>
      helper.response({
        id: "discourse-personalized-feed",
        name: "discourse-personalized-feed",
        enabled: true,
      })
    );
    server.get("/admin/personalized-feed.json", (request) => {
      if (request.queryParams.days === "28") {
        return failPeriod
          ? helper.response(503, { errors: ["Unavailable"] })
          : helper.response(report(28));
      }
      return helper.response(data);
    });
  });
}

acceptance("Personalized feed admin", function (needs) {
  setup(needs);

  test("shows reach, selectable UTC days and reading by source", async function (assert) {
    await visit(URL);
    assert.dom(`${REPORT} .d-stat-tile`).exists({ count: 4 });
    // The first release with stat tiles displays the raw count. Newer
    // releases show the formatted rate. Both expose the numerator and rate.
    const ready = `${REPORT} .d-stat-tile:has(.d-stat-tile__value[title="25"])`;
    assert.dom(`${ready} .d-stat-tile__value`).hasText(/^\s*(25|78\.1%)\s*$/);
    await triggerEvent(`${ready} .d-stat-tile__tooltip`, "pointermove");
    assert.dom(".fk-d-tooltip__content").includesText("25 / 32 visits (78.1%)");
    assert.dom(`${TREND}__bar`).exists({ count: 7 });
    assert.dom(`${TREND}__details`).includesText("7 discovery reads");
    await click('[data-day="2026-12-17"]');
    assert.dom('[data-day="2026-12-17"]').hasAttribute("aria-pressed", "true");
    assert.dom(`${TREND}__details`).includesText("3 / 4 visits ready");
    assert.dom(`${TREND}__details`).includesText("2 discovery reads");
    assert.dom('[data-metric="personalized"]').includesText("642");
    assert.dom('[data-metric="personalized"]').includesText("39");
    assert.dom('[data-metric="discovery_readers"] dd').hasText("12");
    assert.dom('[data-metric="eligible_users"] dd').hasText("92");
    assert.dom('[data-group="reach"]').includesText("23 / 92");
    assert.dom('[data-metric="other_discovery"]').includesText("274");
    assert.dom(REPORT).includesText("19 / 28 discovery reads");
    assert.dom('[data-metric="returning_users"] dd').hasText("14");
    assert.dom('[data-metric="feedback_less"] dd').hasText("2");
    await click(`${PERIOD} input[value="28"]`);
    assert.dom(`${TREND}__bar`).exists({ count: 28 });
    assert.dom(`${PERIOD} input[value="28"]`).isChecked();
    await click(`${PERIOD} input[value="7"]`);
    assert.dom(`${TREND}__bar`).exists({ count: 7 });
    assert.dom(REPORT).doesNotIncludeText("NaN");
  });

  test("keeps the previous window after a failed update", async function (assert) {
    failPeriod = true;
    await visit(URL);
    await click(`${PERIOD} input[value="28"]`);
    assert.dom(`${REPORT} [role="alert"]`).includesText("previous report");
    assert.dom(`${PERIOD} input[value="7"]`).isChecked();
    assert.dom(`${TREND}__bar`).exists({ count: 7 });
    failPeriod = false;
    await click(`${PERIOD} input[value="28"]`);
    assert.dom(`${REPORT} [role="alert"]`).doesNotExist();
    assert.dom(`${TREND}__bar`).exists({ count: 28 });
  });

  test("uses a separate denominator for each delivered topic breakdown", async function (assert) {
    await visit(URL);
    await click(`${VIEWS} input[value="composition"]`);
    assert.dom('[data-metric="combined_topics"]').includesText("40%");
    assert.dom('[data-metric="personalized_first_page"]').includesText("80%");
    assert.dom('[data-metric="unseen_first_five"]').includesText("75%");
    assert.dom('[data-metric="recent_first_page"]').includesText("65%");
    assert.dom('[data-group="evidence"] meter').exists({ count: 6 });
    assert.dom('[data-metric="participants_topics"]').includesText("4%");
    assert.dom(REPORT).doesNotIncludeText("NaN");
  });

  test("shows first-page reading by delivered position and evidence", async function (assert) {
    await visit(URL);
    await click(`${VIEWS} input[value="composition"]`);
    const table = ".personalized-feed-admin__table";
    assert
      .dom(`${table} [data-metric="positions_1_5"]`)
      .hasText("1–5 Delivered 135 Viewed 118 Opened 21 Read for 30s 14");
    assert.dom(`${table} [data-metric="combined_topics"]`).doesNotExist();
    await click('.personalized-feed-admin__grouping input[value="support"]');
    assert
      .dom(`${table} [data-metric="combined_topics"]`)
      .hasText(
        "Multiple signals Delivered 160 Viewed 101 Opened 31 Read for 30s 19"
      );
    assert.dom(`${table} [data-metric="positions_1_5"]`).doesNotExist();
    assert.dom(table).includesText("Placement and topic age");
    await click('.personalized-feed-admin__grouping input[value="replies"]');
    assert
      .dom(`${table} [data-metric="quiet_topics"]`)
      .hasText(
        "No recent replies Delivered 80 Viewed 51 Opened 18 Read for 30s 9"
      );
    assert
      .dom(`${table} [data-metric="unmeasured_topics"]`)
      .includesText("100");
    assert.dom(table).includesText("hour before the activity sample");
    assert.dom(table).includesText("120 distinct topics");
    assert.dom(table).includesText("37 appeared at least once");
  });

  test("distinguishes preparation from page contents and reports timing bounds", async function (assert) {
    await visit(URL);
    await click(`${VIEWS} input[value="operations"]`);
    assert.dom('[data-metric="wait"]').includesText("> 120 s");
    assert.dom('[data-metric="build"]').includesText("≤ 200 ms");
    assert.dom('[data-metric="pending_ready"] dd').hasText("2");
    assert.dom('[data-metric="empty_first_pages"] dd').hasText("3");
    assert.dom('[data-metric="embedded_seeds"] dd').hasText("228 / 510");
    assert
      .dom('[data-metric="semantic_matched_seeds"] dd')
      .hasText("102 / 228");
    assert.dom(REPORT).includesText("120 were active within 30 days");
    assert.dom(REPORT).includesText("38 of the 128");
    assert.dom(REPORT).includesText("Sampling took 370 ms");
    assert.dom('[data-metric="momentum_visits"] dd').hasText("23");
  });

  test("keeps the sample count and explains the threshold on quieter sites", async function (assert) {
    data.momentum.active = 2;
    data.momentum.sparse = true;
    await visit(URL);
    await click(`${VIEWS} input[value="operations"]`);
    assert.dom(REPORT).includesText("2 of the 128");
    assert.dom(REPORT).includesText("At least 4 topics need recent replies");
    assert.dom(REPORT).includesText("Sampling took 370 ms");
  });

  test("shows when a public activity refresh failed or has partial comparisons", async function (assert) {
    data.momentum.errors = ["overlap"];
    data.momentum.timed_out = true;
    await visit(URL);
    await click(`${VIEWS} input[value="operations"]`);
    assert.dom(REPORT).includesText("latest activity sample timed out");
    assert.dom(REPORT).includesText("Some comparisons");
  });

  test("shows operations even before the first visit and handles missing samples", async function (assert) {
    data = {
      days: 7,
      visits: 0,
      embeddings_available: false,
      ranking_version: 8,
      health: { last_error: "TimeoutError", failed_at: "2026-12-20T15:00:00Z" },
    };
    await visit(URL);
    assert.dom(REPORT).includesText("No feed visits");
    assert.dom(`${REPORT} .alert-warning`).exists();
    await click(`${VIEWS} input[value="operations"]`);
    assert.dom(REPORT).includesText("TimeoutError");
    assert.dom(REPORT).includesText("embeddings are off");
    assert.dom('[data-metric="wait"]').includesText("—");
    assert.dom('[data-metric="embedded_seeds"] dd').hasText("—");
    assert.dom(REPORT).doesNotIncludeText("NaN");
    assert.dom(REPORT).doesNotIncludeText("Invalid date");
  });
});

acceptance("Personalized feed admin - mobile", function (needs) {
  needs.mobileView();
  setup(needs);

  test("labels the counts on mobile and changes reports", async function (assert) {
    await visit(URL);
    assert
      .dom('[data-metric="popular"] .d-table__mobile-label')
      .exists({ count: 4 });
    await click(`${VIEWS} input[value="operations"]`);
    assert
      .dom('[data-metric="prepare"] .d-table__mobile-label')
      .exists({ count: 3 });
    assert.dom(REPORT).includesText("Time to ready");
  });
});
