-- Daily delivery, views, opens and reads. Each breakdown has its own population.
-- Never sum across breakdowns. Position, reply activity and evidence cover page one.
-- Source and discovery cover every page. Discovery requires an unseen personal match.
-- Repeated reports of the same stage for an issued topic in one snapshot are counted once.
-- Reads may follow opens from the previous day. Opens can precede measured views.
SELECT
  m.day,
  s.breakdown,
  s.source,
  COALESCE((m.diagnostics->>(s.source || '_served'))::bigint, 0) AS delivered,
  COALESCE((m.diagnostics->>(s.source || '_exposed'))::bigint, 0) AS viewed,
  COALESCE((m.diagnostics->>(s.source || '_opened'))::bigint, 0) AS opened,
  COALESCE((m.diagnostics->>(s.source || '_reads'))::bigint, 0) AS read_30s
FROM personalized_feed_daily_metrics m
CROSS JOIN (
  VALUES
    ('source', 'personalized'),
    ('source', 'fresh'),
    ('source', 'followed'),
    ('source', 'popular'),
    ('discovery', 'recent_discovery'),
    ('discovery', 'other_discovery'),
    ('position', 'positions_1_5'),
    ('position', 'positions_6_10'),
    ('position', 'positions_11_plus'),
    ('replies', 'active_topics'),
    ('replies', 'quiet_topics'),
    ('replies', 'unmeasured_topics'),
    ('evidence', 'combined_topics'),
    ('evidence', 'semantic_topics'),
    ('evidence', 'collaborative_topics'),
    ('evidence', 'participants_topics'),
    ('evidence', 'tag_topics'),
    ('evidence', 'category_topics')
) AS s(breakdown, source)
WHERE m.last_flushed_at IS NOT NULL AND m.diagnostics <> '{}'::jsonb
ORDER BY m.day DESC, s.breakdown, s.source
