-- Daily unified-feed outcomes. Missing counters within a measured day mean zero.
-- Leaving ratios NULL distinguishes a missing denominator from an observed zero.
-- Discovery counts measure unseen personalized recommendations. The comparison
-- uses the ten most recently active public topics when each list was built.
-- Timings, opens and reads are attributed on their own UTC event dates.
WITH measured AS (
  SELECT day, diagnostics AS d, last_flushed_at
  FROM personalized_feed_daily_metrics
  WHERE last_flushed_at IS NOT NULL AND diagnostics <> '{}'::jsonb
)
SELECT
  day,
  COALESCE((d->>'visits')::bigint, 0) AS visits,
  ROUND(
    100.0 * COALESCE((d->>'ready_visits')::bigint, 0)
    / NULLIF((d->>'visits')::bigint, 0), 2
  ) AS ready_on_arrival_pct,
  COALESCE((d->>'pending_visits')::bigint, 0) AS pending,
  COALESCE((d->>'no_history_visits')::bigint, 0) AS no_history,
  COALESCE((d->>'no_matches_visits')::bigint, 0) AS no_matches,
  COALESCE((d->>'failed_visits')::bigint, 0) AS failed,
  COALESCE((d->>'empty_first_pages')::bigint, 0) AS empty_pages,
  COALESCE((d->>'fill_only_visits')::bigint, 0) AS fill_only,
  COALESCE((d->>'stale_visits')::bigint, 0) AS older_pool,
  COALESCE((d->>'momentum_visits')::bigint, 0) AS visits_showing_recent_reply_scores,
  COALESCE((d->>'personalized_first_page')::bigint, 0) AS personal_first_page_topics,
  COALESCE((d->>'combined_topics_served')::bigint, 0) AS multiple_signals,
  COALESCE((d->>'semantic_topics_served')::bigint, 0) AS similarity_only,
  COALESCE((d->>'collaborative_topics_served')::bigint, 0) AS shared_likes_only,
  COALESCE((d->>'participants_topics_served')::bigint, 0) AS shared_participants_only,
  COALESCE((d->>'tag_topics_served')::bigint, 0) AS shared_tag_only,
  COALESCE((d->>'category_topics_served')::bigint, 0) AS category_only,
  COALESCE((d->>'discovery_opens')::bigint, 0) AS discoveries_opened,
  COALESCE((d->>'discovery_reads')::bigint, 0) AS discoveries_read_30s,
  COALESCE((d->>'other_discovery_reads')::bigint, 0) AS discoveries_read_outside_recent_ten,
  COALESCE((d->>'active_topics_served')::bigint, 0) AS recent_reply_slots,
  COALESCE((d->>'active_topics_reads')::bigint, 0) AS recent_reply_reads_30s,
  COALESCE((d->>'quiet_topics_served')::bigint, 0) AS quiet_slots,
  COALESCE((d->>'quiet_topics_reads')::bigint, 0) AS quiet_reads_30s,
  COALESCE((d->>'unmeasured_topics_served')::bigint, 0) AS unmeasured_slots,
  COALESCE((d->>'pending_ready')::bigint, 0) AS waits_ending_with_matches,
  COALESCE((d->>'failed_preparations')::bigint, 0) AS failed_jobs,
  COALESCE((d->>'partial_preparations')::bigint, 0) AS partial_jobs,
  last_flushed_at
FROM measured
ORDER BY day DESC
