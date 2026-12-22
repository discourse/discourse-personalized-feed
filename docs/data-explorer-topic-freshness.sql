-- Public topic supply for choosing personalized-feed freshness windows.
-- No parameters. The first five rows are cumulative; do not add them together.
-- Matches the plugin's public-topic scope and saved category/tag exclusions.
-- Counts are site-wide, before any reader's mutes, dismissals, read state, or
-- embedding coverage. Closed/archived topics remain eligible, as in the plugin.
-- Uses stored topic timestamps, not a scan of replies. A topic without a
-- last_posted_at uses created_at. Bump time can differ from last-post time.
-- Rolling windows end at query execution time; timestamps are interpreted as UTC.
WITH settings AS (
  SELECT
    COALESCE(
      (SELECT string_to_array(value, '|') FROM site_settings
       WHERE name = 'personalized_feed_excluded_categories'),
      ARRAY[]::text[]
    ) AS excluded_categories,
    COALESCE(
      (SELECT string_to_array(value, '|') FROM site_settings
       WHERE name = 'personalized_feed_excluded_tags'),
      ARRAY[]::text[]
    ) AS excluded_tags
), eligible_topics AS (
  SELECT
    t.id,
    GREATEST(0, EXTRACT(EPOCH FROM (
      (CURRENT_TIMESTAMP AT TIME ZONE 'UTC') - COALESCE(t.bumped_at, t.created_at)
    )) / 86400.0) AS bump_age_days,
    GREATEST(0, EXTRACT(EPOCH FROM (
      (CURRENT_TIMESTAMP AT TIME ZONE 'UTC') - COALESCE(t.last_posted_at, t.created_at)
    )) / 86400.0) AS last_post_age_days,
    GREATEST(0, EXTRACT(EPOCH FROM (
      (CURRENT_TIMESTAMP AT TIME ZONE 'UTC') - t.created_at
    )) / 86400.0) AS creation_age_days
  FROM topics t
  JOIN categories c ON c.id = t.category_id
  CROSS JOIN settings s
  WHERE t.archetype = 'regular'
    AND t.visible = TRUE
    AND t.deleted_at IS NULL
    AND c.read_restricted = FALSE
    AND NOT EXISTS (SELECT 1 FROM categories about WHERE about.topic_id = t.id)
    AND NOT EXISTS (SELECT 1 FROM shared_drafts draft WHERE draft.topic_id = t.id)
    AND NOT (t.category_id::text = ANY(s.excluded_categories))
    AND NOT EXISTS (
      SELECT 1
      FROM topic_tags tt
      JOIN tags tag ON tag.id = tt.tag_id
      WHERE tt.topic_id = t.id
        AND tag.name = ANY(s.excluded_tags)
    )
), windows(sort_order, activity_window, min_days, max_days) AS (
  VALUES
    (1, 'Within 7 days', NULL::integer, 7),
    (2, 'Within 30 days', NULL, 30),
    (3, 'Within 90 days', NULL, 90),
    (4, 'Within 180 days', NULL, 180),
    (5, 'Within 365 days', NULL, 365),
    (6, 'Older than 365 days', 365, NULL),
    (7, 'All ages', NULL, NULL)
)
SELECT
  w.activity_window,
  COUNT(t.id) FILTER (WHERE matches.by_bump) AS topics_by_last_bump,
  COUNT(t.id) FILTER (WHERE matches.by_last_post) AS topics_by_last_post,
  COUNT(t.id) FILTER (WHERE matches.by_creation) AS topics_by_creation,
  COUNT(t.id) FILTER (
    WHERE matches.by_bump AND NOT matches.by_last_post
  ) AS bump_in_window_but_last_post_outside
FROM windows w
LEFT JOIN eligible_topics t ON TRUE
CROSS JOIN LATERAL (
  SELECT
    (w.min_days IS NULL OR t.bump_age_days > w.min_days)
      AND (w.max_days IS NULL OR t.bump_age_days <= w.max_days) AS by_bump,
    (w.min_days IS NULL OR t.last_post_age_days > w.min_days)
      AND (w.max_days IS NULL OR t.last_post_age_days <= w.max_days) AS by_last_post,
    (w.min_days IS NULL OR t.creation_age_days > w.min_days)
      AND (w.max_days IS NULL OR t.creation_age_days <= w.max_days) AS by_creation
) matches
GROUP BY w.sort_order, w.activity_window
ORDER BY w.sort_order
