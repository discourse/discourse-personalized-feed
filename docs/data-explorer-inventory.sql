-- Current prepared state. Reader and site exclusions can change after preparation.
-- Expiry checks do not verify the current retrieval model or group assignment or delivery-time
-- visibility/mute/exclusion filters. Use daily metrics for actual delivery.
-- This query excludes matches computed from the short-lived shared activity sample.
SELECT
  COUNT(*) AS stored_user_records,
  COUNT(*) FILTER (
    WHERE profile_expires_at > CURRENT_TIMESTAMP AND profile <> '[]'::jsonb
  ) AS users_with_current_inferred_profile,
  COUNT(*) FILTER (
    WHERE inventory_expires_at > CURRENT_TIMESTAMP
  ) AS users_with_unexpired_pool,
  COUNT(*) FILTER (
    WHERE inventory_expires_at > CURRENT_TIMESTAMP AND model LIKE 'unified:%'
      AND jsonb_path_exists(candidates, '$[*] ? (@.score > 0)')
  ) AS users_with_unexpired_unified_matches,
  COUNT(*) FILTER (
    WHERE inventory_expires_at > CURRENT_TIMESTAMP
      AND (preparation_needed OR prepared_at <= CURRENT_TIMESTAMP - INTERVAL '1 hour'
        OR (prepared_at <= CURRENT_TIMESTAMP - INTERVAL '5 minutes'
          AND NOT jsonb_path_exists(candidates, '$[*] ? (@.score > 0)')))
  ) AS unexpired_pools_due_for_refresh_on_visit,
  ROUND((
    PERCENTILE_CONT(0.5) WITHIN GROUP (
      ORDER BY EXTRACT(EPOCH FROM (CURRENT_TIMESTAMP - prepared_at)) / 60.0
    ) FILTER (WHERE inventory_expires_at > CURRENT_TIMESTAMP)
  )::numeric, 1) AS median_unexpired_pool_age_minutes
FROM personalized_feed_user_states
