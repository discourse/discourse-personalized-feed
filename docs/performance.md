# Local cost probe

`benchmarks/feed_spec.rb` constructs 120 public fixture topics and a warm prepared inventory,
then measures three list-construction calls for Latest, personalized page one, and page two.
It subscribes to both ActiveRecord and MiniSql notifications and counts instantiated Topics.
It does **not** measure full HTTP/serialization latency, vector-search throughput, concurrency,
production cardinalities, or p95/p99. Values vary with the dev host's load.

On the dedicated dv container, Discourse `a75083f14a`:

| Construction | Prior prototype | Bounded state, corrected query | Topic objects, before → after |
| --- | --- | --- | --- |
| Latest | 8–9 ms | 7–9 ms | 30 → 30 |
| Personalized first page | 62–69 ms | 17–19 ms | 238 → 30 |
| Personalized second page | 43–44 ms | 8–9 ms | 89 → 30 |

First-page SQL: 14 statements / 2 writes before; 15 statements / **0 writes** after.
Second-page SQL: 7 statements / 1 write before; 7 statements / **0 writes** after.
The extra first-page read serializes activation with opt-out; it is not a write to the user row.

The reading-buffer service changed from 6 SQL statements (including an upsert) to **zero SQL**,
no enqueue, and one atomic Redis buffer operation. The latest three local samples were
0.09–0.12 ms, versus roughly 2–4 ms before. The surrounding core reading operations and
feature/group gate are not included in that incremental service measurement.

An intermediate ID-only implementation still had poor latency. `EXPLAIN (ANALYZE, BUFFERS)`
identified a redundant `topics.id IN (SELECT topics.id ...)` semi-join doing repeated scans.
Applying the plugin eligibility conditions directly to the core guarded relation eliminated
that plan, without dropping permission, exclusion, mute, or delivery-time checks.

## Structural guarantees versus unmeasured scale

- No SQL row per serve, exposure, open or reading increment.
- Fixed budgets for derived user state and independent TTLs for transient data.
- Preparation follows active feed use, not a periodic sweep or every reading callback.
- Capped per-user/site preparation concurrency via expiring owner leases and fenced publication.
- Only page-sized Topic hydration.

These do not make costs independent of active-user count. Redis memory, large-site query plans,
cache hit rates, first-bootstrap scans, vector retrieval cost and queue capacity still need
representative production-sized benchmarking before a broad rollout.
