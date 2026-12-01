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
The extra first-page read serializes enabling processing with state invalidation; it is not a write to the user row.

The reading-buffer service changed from 6 SQL statements (including an upsert) to **zero SQL**,
no enqueue, and one atomic Redis buffer operation. The latest three local samples were
0.09–0.12 ms, versus roughly 2–4 ms before. The surrounding core reading operations and
feature/group gate are not included in that incremental service measurement.

An intermediate ID-only implementation still had poor latency. `EXPLAIN (ANALYZE, BUFFERS)`
identified a redundant `topics.id IN (SELECT topics.id ...)` semi-join doing repeated scans.
Applying the plugin eligibility conditions directly to the core guarded relation eliminated
that plan, without dropping permission, exclusion, mute, or delivery-time checks.

## Local probe before the storage split, 2026-10-19

On the local development host, Core `0d2e57325b5` and the plugin working tree based on
`f0715cea85d` with retained inventory and background refresh changes:

| Construction | Three-sample range | SQL statements | SQL writes | Topic objects |
| --- | --- | --- | --- | --- |
| Latest | 21.98–26.71 ms | 8 | 0 | 30 |
| Personalized first page | 47.38–63.22 ms | 15 | 0 | 30 |
| Personalized second page | 22.89–31.83 ms | 7 | 0 | 30 |

Reading-buffer service samples were 1.38, 0.19 and 0.15 ms, with zero SQL statements.
The probe passed (1 example, seed 4426). Different hosts and Core versions make these
timings unsuitable for a regression comparison with the earlier container results.

The inventory contains 119 candidates, and the embedding model key is stubbed. This omits
real model-configuration checks as well as embedding retrieval. The browser also awaits
`/personalized-feed/preferences.json` after loading the list; at this revision that endpoint
calculated seeds synchronously, including activity queries and a history bootstrap until
preparation had published. This additional request is outside the probe. Returning lightweight status with
the list and loading detailed seeds when the preferences modal opens would remove that work
from ordinary feed navigation.

## Local probe after the storage split, 2026-10-19

The same fixture now reads prepared inventory from Postgres:

| Construction | Three-sample range | SQL statements | SQL writes | Topic objects |
| --- | --- | --- | --- | --- |
| Latest | 38.99–41.99 ms | 8 | 0 | 30 |
| Personalized first page | 36.65–45.41 ms | 17 | 0 | 30 |
| Personalized second page | 21.70–23.74 ms | 7 | 0 | 30 |

The first page adds two database reads for inventory and refresh status. Reading-buffer samples
were 0.65, 0.27 and 0.17 ms, still with zero SQL. The probe passed (1 example, seed 40777).
Host load varied, including a concurrent lint run; these timings do not establish a speedup or
production capacity. Query counts and the absence of browsing-time SQL writes are the useful
structural checks. Background preparation and periodic reporting do write to Postgres.

Preferences now read the saved profile and current explicit choices, avoiding the historical
activity scan during navigation. The additional HTTP request remains outside this probe.
The storage split was chosen for durable prepared state, reduced retained Redis payload, and
SQL reporting, not on evidence that Postgres is faster than Redis.

## Collaborative retrieval probe, 2026-10-30

`benchmarks/collaborative_spec.rb` creates 100 public topics, 100 likers and 2,000 likes.
The sampled seed has 13 likers, and preparation uses three reading-derived seeds with
embeddings disabled. The local transactional probe measured:

| Operation | Sample range | SQL statements | SQL writes | Candidates |
| --- | --- | --- | --- | --- |
| Cold neighbors, three samples | 8.20–13.64 ms | 11 | 0 | 58 |
| Cached neighbors, three samples | 1.74–1.87 ms | 2 | 0 | 58 |
| Cold preparation, one sample | 118.79 ms | 62 | 2 | 92 |
| Cached preparation, two samples | 55.61–63.13 ms | 42 | 2 | 92 |

The cached neighbor path skips graph retrieval but rechecks current topic eligibility.
`EXPLAIN (ANALYZE, BUFFERS)` on the actual graph query reported 2.4 ms planning and
1.648 ms execution. PostgreSQL used the post-action post index for seed evidence and
the user index for each liker's history, processing 260 sampled history rows. Small
topic/post tables used sequential scans; this fixture did not scan all post actions or
construct all topic pairs. A larger or skewed dataset may choose a different plan.

These are synthetic local measurements, not full HTTP latency, production capacity,
concurrency results, or recommendation-quality evidence. The random connected graph does
not establish useful coverage on a real community with sparse likes. Reproduce with
`LOAD_PLUGINS=1 bin/rspec plugins/discourse-personalized-feed/benchmarks/collaborative_spec.rb`
from the Core checkout.

## Structural guarantees versus unmeasured scale

### Freshness retrieval probe, 2026-10-26

The 120-topic warm-inventory probe after age-band retrieval changes measured:

| Construction | Three-sample range | SQL statements | SQL writes | Topic objects |
| --- | --- | --- | --- | --- |
| Latest | 16.45–22.88 ms | 8 | 0 | 30 |
| Personalized first page | 35.99–37.69 ms | 17 | 0 | 30 |
| Personalized second page | 24.16–30.05 ms | 7 | 0 | 30 |

An additional transactional probe inserted 5,000 synthetic public topics across 1,500 days.
`EXPLAIN (ANALYZE, BUFFERS)` confirmed that the newest-50 query used
`idx_topics_personalized_feed_activity`, with 0.079 ms execution time and no full topic sort.
The uncached population summary took 6.35 ms including Ruby/database overhead. These are local
fixture observations, not production latency estimates or a validation of million-topic sites.
Vector integration tests use stored vectors with both cosine and inner-product distance;
they establish retrieval behavior, not production recall or cold-cache throughput.

### Remaining scale qualification

The October 19 and 26 timings above predate collaborative retrieval and removal of Hot.
They are historical probes, not measurements of the current request or preparation pipeline.

- No SQL row per serve, exposure, open or reading increment.
- Fixed budgets for derived user state and independent TTLs for transient data.
- Preparation follows active feed use plus bounded warming of recently active eligible users;
  it never sweeps all allowed accounts or enqueues from every reading callback.
- Capped per-user/site preparation concurrency via expiring owner leases and fenced publication.
- Only page-sized Topic hydration.

These do not make costs independent of active-user count. Postgres storage and write volume,
Redis memory, large-site query plans,
cache hit rates, first-bootstrap scans, vector retrieval cost and queue capacity still need
representative production-sized benchmarking before a broad rollout.

Specific capacity questions remain:

- Each populated new snapshot fetches the shared recent-topic exploration pool. Their result sizes are capped,
  but query work still depends on production data and eligibility filters.
- A snapshot with less than a page of personal rows also runs the popular fill: one query over
  core's hot scores limited to 200 rows, plus the reader's category and tag notification levels.
  Its plan on large or mostly restricted sites is unmeasured; the two-second timeout bounds it.
- Only two preparation leases are available per site. A job that cannot acquire a slot exits;
  bounded retries and explicit retry handle contention. One slot is reserved from speculative
  warming. This protects the database but can
  delay fresh personalization during bursts. Measure preparation duration, slot contention,
  queue delay and inventory age before changing the concurrency cap.
- A preparation can perform up to 54 vector searches: three age bands for each of 12 seeds,
  one archive pass per seed when needed, and one all-age pass for each of six negative seeds.
  Shared one-hour caching helps, but cold-cache throughput is unmeasured; the two-second timeout
  applies to each search, and the existing worker lease still fences long-running preparation.
- Prepared pools and profiles now occupy Postgres storage with indexed expiry cleanup.
  Measure JSONB update volume, cleanup cost and database cache behavior at realistic user counts.
- Redis still holds snapshots, exposures, pending/captured reading, counters and shared caches.
  Per-user caps remain fixed, but total Redis memory and event-processing load grow with feed use.

Data Explorer can inspect feedback, prepared pools and saved daily delivery totals. Queue
behavior, Redis memory and request latency still require application/Sidekiq/Redis monitoring
or a representative load test. The backend suite covers publication/acknowledgement failures,
Redis reset, stale workers, expiry and concurrent metric flushes; it is not a load test.
