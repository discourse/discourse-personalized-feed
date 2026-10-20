-- Current saved choices, not historical action counts or total feed users.
-- Each feedback row describes one user's preference for one topic.
SELECT
  COUNT(DISTINCT user_id) AS users_with_saved_feedback,
  COUNT(*) FILTER (WHERE dismissed) AS current_dismissals,
  COUNT(*) FILTER (WHERE affinity = 1) AS current_more_like_this,
  COUNT(*) FILTER (WHERE affinity = -1) AS current_less_like_this,
  COUNT(*) FILTER (WHERE excluded_seed) AS current_excluded_seeds,
  (
    SELECT COUNT(DISTINCT user_id)
    FROM user_custom_fields
    WHERE name = 'personalized_feed_opted_out'
      AND value = 't'
  ) AS currently_opted_out_users
FROM personalized_feed_feedback
