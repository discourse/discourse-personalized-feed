-- Method counters begin at deployment; older zeros are not historical observations.
-- Visits mean fresh first-page snapshots, including retries/refreshes.
-- Empty visits are readiness/coverage diagnostics, not failed impressions.
-- Group selection is not randomized. These totals do not establish causal lift.
-- Exposures and opens are attributed to the method of the issued snapshot.
-- Opted-out visits are excluded. Unflushed Redis increments are not included.
SELECT
  metrics.day,
  comparison.method,
  comparison.visits,
  comparison.eligible_visits,
  comparison.empty_visits,
  ROUND(100.0 * comparison.eligible_visits / NULLIF(comparison.visits, 0), 2)
    AS personalized_available_pct,
  comparison.first_page_topics,
  comparison.personalized_topics,
  comparison.exposed,
  comparison.opened,
  comparison.preparations,
  metrics.last_flushed_at
FROM personalized_feed_daily_metrics metrics
CROSS JOIN LATERAL (
  VALUES
    ('semantic', semantic_visits, semantic_eligible_visits, semantic_empty_visits,
     semantic_first_page_topics, semantic_personalized_topics, semantic_exposed,
     semantic_opened, semantic_preparations),
    ('collaborative', collaborative_visits, collaborative_eligible_visits, collaborative_empty_visits,
     collaborative_first_page_topics, collaborative_personalized_topics, collaborative_exposed,
     collaborative_opened, collaborative_preparations)
) AS comparison(method, visits, eligible_visits, empty_visits, first_page_topics,
                personalized_topics, exposed, opened, preparations)
WHERE metrics.last_flushed_at IS NOT NULL
ORDER BY metrics.day DESC, comparison.method
