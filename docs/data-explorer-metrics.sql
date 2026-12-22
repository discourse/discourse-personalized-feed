-- Daily cross-version totals, retained for 90 UTC calendar days. For unified-feed
-- readiness and sustained reads, see data-explorer-unified.sql.
-- A scheduled job snapshots cumulative Redis counters every 15 minutes, including
-- while the plugin is disabled. Run after migrations and the first flush.
-- No per-user/topic event ledger or historical backfill is stored. Missing days
-- mean no saved observations, not necessarily zero usage. Still-retained Redis
-- counters can be captured on the first flush.
-- Events since the last successful flush may be lost if Redis is cleared.
-- first_saved_at shows when the oldest retained daily row was first persisted;
-- first_retained_day is the earliest observed day still retained, not a promise
-- of complete measurement since that date. Today's row remains partial.
-- minutes_since_last_flush is the age of the last changed checkpoint.
-- Unchanged days keep their previous timestamp, even during a successful flush.
-- Users are omitted: daily distinct counts cannot be summed into weekly uniques.
-- The admin's approximate 7- or 28-day users figure is a live Redis HLL union and may
-- reset after Redis loss even while the SQL event totals remain available.
-- Availability and share use only measured first pages. Older visit counters
-- may predate first-page measurement, so sessions is not the denominator.
-- Age bands use last_posted_at, falling back to created_at, at delivery time.
-- Freshness counters start at rollout; older rows' zeros are not observations.
-- Archive preparations count successful jobs that searched beyond one year,
-- not visits that displayed archive topics. A search may return no matches.
SELECT
  day,
  sessions AS snapshots_created,
  measured_visits,
  eligible_personalized_visits,
  ROUND(
    100.0 * eligible_personalized_visits / NULLIF(measured_visits, 0),
    2
  ) AS personalized_available_pct,
  personalized_first_page_topics,
  first_page_topics,
  ROUND(
    100.0 * personalized_first_page_topics / NULLIF(first_page_topics, 0),
    2
  ) AS personalized_first_page_share_pct,
  served AS topics_served,
  exposed AS topics_exposed,
  opened AS topics_opened,
  freshness_measured_visits,
  first_page_recent_topics AS first_page_topics_0_to_30_days,
  first_page_mid_age_topics AS first_page_topics_31_to_180_days,
  first_page_older_topics AS first_page_topics_181_to_365_days,
  first_page_archive_topics AS first_page_topics_over_365_days,
  preparations,
  archive_preparations,
  last_flushed_at,
  ROUND(EXTRACT(EPOCH FROM (CURRENT_TIMESTAMP - last_flushed_at)) / 60, 1)
    AS minutes_since_last_flush,
  MIN(day) OVER () AS first_retained_day,
  MIN(created_at) OVER () AS first_saved_at
FROM personalized_feed_daily_metrics
WHERE last_flushed_at IS NOT NULL
ORDER BY day DESC
