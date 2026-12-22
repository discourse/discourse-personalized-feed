# Cost of one unified feed

## Reading these measurements

These are local cost probes from December 22, 2026. Core `8ad29adc06c`, this plugin,
the bundled plugins, Ruby 4.0.7, PostgreSQL 16.14 with pgvector 0.8.5 and Redis 7.2.6
ran on the same Apple M4 Pro with 48 GiB of memory. All topics, vectors, replies and likes
in this test were generated. See the [separate relevance experiment](../benchmarks/replay/README.md).

**The first page costs more than Latest.** Budget for both the web request and a
background preparation when a pool is missing or due. Workload, database statistics,
permissions, plugins and cache effectiveness will differ between sites.

- Timings are elapsed milliseconds from a monotonic clock, with nearest-rank
  percentiles. The probes run sequentially inside transactional tests.
- A page covers server list construction, including ranking, applicable list delivery
  checks and issue accounting. It excludes HTTP, serialization, network and browser
  work. A preparation covers `Feed::Prepare.call`, excluding Sidekiq queue delay.
- SQL counts use Active Record and MiniSql notifications. They exclude cache hits,
  schema and transaction events. They include configuration statements such as
  `SET LOCAL`. Writes count top-level inserts, updates and deletes. Maxima are per call.
- A cold preparation has empty Discourse caches. A warm one reuses neighbors and
  supply counts. Both prepare new readers with the same twelve interests. Database
  buffers and operating system caches can be warm throughout.

## Generated forum

### Busy discussions and the shared refresh

The [scale probe](../benchmarks/scale_spec.rb) starts with 100,000 topics, 2,000,280
likes and 5,000 participating accounts. It adds 80 replies to each of 2,000 topics,
then measures Latest, the prepared pool alone, the shared worker and the resulting
ranking with the same reader and data. All 128 sampled discussions
have replies in the last hour. The vector run uses 384 dimensions. The second run
uses a fresh test database with embeddings disabled.

| Embeddings | Operation | Samples | p50 ms | p95 ms | Max SQL | Max writes |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| Enabled | Latest | 100 | 14.8 | 28.8 | 9 | 0 |
| Enabled | Prepared list only | 100 | 56.7 | 74.0 | 21 | 0 |
| Enabled | Shared refresh | 5 | 471.8 | 583.8 | 19 | 0 |
| Enabled | For you with recent activity | 100 | 73.1 | 83.9 | 23 | 0 |
| Disabled | Latest | 100 | 14.1 | 19.0 | 9 | 0 |
| Disabled | Prepared list only | 100 | 63.3 | 82.9 | 20 | 0 |
| Disabled | Shared refresh | 5 | 228.4 | 250.7 | 15 | 0 |
| Disabled | For you with recent activity | 100 | 70.2 | 83.7 | 22 | 0 |

The page samples load at most 30 Topic objects. The refresh loads none and
writes to Redis. Its p95 is the slowest of only five samples. Applying the sample
added two queries to the maximum page count in each configuration. The medians
rose by about 16 ms with embeddings and 7 ms without. These are sequential local
measurements subject to cache effects and other work on the same machine.
The two-second limit is per database statement.
Longer threads, a denser reply graph or wider vectors can change the cost substantially.

A complete matrix of 2,000 × 128 pairs takes 1,024,000 bytes before overhead.
Redis `MEMORY USAGE` reported 1,376,544 bytes per generation in both runs. At a
two-minute cadence and five-minute expiry, allow for three overlapping generations
(about 4.1 MB here) plus the activity scores, cache metadata and reader state.
One `HMGET` reads at most 12 rows, or 6,144 bytes of packed values per ranking.
Sparse sites with fewer than four active discussions skip the matrix entirely.

### Earlier measurements of the prepared pool

[Scale probe](../benchmarks/scale_spec.rb) with 100,000 one-post topics over a year,
2,000,280 likes from 5,000 accounts, ten categories, 23 tags and one Hot score per
topic. Eleven interests have 20 likers each and one has 300. Half-precision vectors
have 384 random dimensions. The vector run uses Discourse AI's own search indexes.
The second run disables embeddings on a fresh copy of the test database.

| Embeddings | Operation | Samples | p50 ms | p95 ms | Max SQL | Max writes | Max topics loaded |
| --- | --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Enabled | Cold job | 30 | 636.541 | 683.05 | 214 | 2 | 12 |
| Enabled | Cached job | 30 | 96.926 | 114.356 | 41 | 2 | 12 |
| Enabled | Latest | 100 | 16.133 | 22.325 | 9 | 0 | 30 |
| Enabled | For you | 100 | 64.687 | 77.992 | 21 | 0 | 30 |
| Enabled | For you, new reader | 100 | 35.735 | 46.45 | 24 | 0 | 30 |
| Disabled | Cold job | 30 | 349.998 | 410.321 | 90 | 2 | 12 |
| Disabled | Cached job | 30 | 84.852 | 110.157 | 37 | 2 | 12 |
| Disabled | Latest | 100 | 18.128 | 22.945 | 9 | 0 | 30 |
| Disabled | For you | 100 | 61.054 | 71.624 | 20 | 0 | 30 |
| Disabled | For you, new reader | 100 | 37.813 | 49.862 | 22 | 0 | 30 |

The new reader has no saved profile and can receive Hot results while awaiting
preparation. Repeated page measurements reuse the same reader. “Topics loaded” counts
Active Record Topic objects. Bounded ID and score queries can touch many more rows.

### Query plans and tradeoffs

- `EXPLAIN (ANALYZE, BUFFERS)` on the first cold build showed the activity expression
  index for recent discussions, the ordered Hot index for fallback, and the vector
  HNSW index for each of the three age bands. Run `ANALYZE` on the whole fixture.
  Incomplete statistics on the category table alone changed the join order here.
- In an early 100,000-topic run two broad bands pulled every vector in the date range
  into a sort for each seed. Using a correlated eligibility check with an `OFFSET 0`
  boundary lets PostgreSQL check the nearest vectors as it visits them. The 36 searches
  together went from roughly 2.38 s to 0.28 s in two diagnostic runs. This is an
  observed plan choice. Verify it with each site's model, index and filters. The
  approximate index can return fewer results than requested on selective filters.
- The shared-like query loads the distinct eligible topics from the sampled histories
  via primary key. The popularity of the seed and the history of each liker still
  matter. A 200-row result limit inside a lateral join does not cap the rows visited
  to find those likes.
- A separate optional test created a partial covering index for likes ordered by user
  and time. It reduced execution of the popular-seed query from 135 to 77 ms in that
  fixture and occupied 81,182,720 bytes. The plugin leaves that index out. Measure
  write overhead and the actual mix of cold seeds before considering an index on a
  core table. Reusing the test database after large rolled-back inserts increased
  costs substantially until vacuum caught up. Use a fresh one for comparisons.

## A full inventory and page turns

[Full inventory probe](../benchmarks/feed_spec.rb) with 300 personal candidates, three
supporting signals per topic, four seeds and no model lookup. The first page follows
three warmups. Page two repeatedly requests an already issued page to exercise stable
pagination. The event probe exposes 100 distinct rows one at a time. The reading probe
calls the incremental buffer service without an open to attribute. Core timing work
and the feature and group checks surrounding that service are outside the measurement.

| Operation | Samples | p50 ms | p95 ms | Max SQL | Max writes | Max topics loaded |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Latest | 100 | 14.785 | 19.21 | 8 | 0 | 30 |
| For you, page 1 | 100 | 52.847 | 61.206 | 16 | 0 | 30 |
| For you, page 2 | 100 | 32.277 | 38.132 | 10 | 0 | 30 |
| One exposure | 100 | 0.564 | 1.457 | 0 | 0 | 0 |
| One reading increment | 100 | 0.093 | 0.108 | 0 | 0 | 0 |

With three snapshots retained, all 300 topics issued on one of them and 100 exposures,
the selected per-reader keys used 39,352 bytes by Redis `MEMORY USAGE`. This includes
25,678 bytes of mutable snapshot data and 5,646 bytes of compressed rankings before
allocator overhead. The state row's profile and candidate JSONB occupied 16,225 bytes
by `pg_column_size`. Candidate JSON alone serialized to 77,536 bytes. These measurements
exclude database row and index overhead, shared caches, job queues and site-wide sketches.
A member with different signal overlap or more issued pages will have a different footprint.

The first page reuses permission and tag lookups only within the request. Each
pagination request loads them again. Compressed rankings are separate from mutable
issue and attribution data. Opening a row or reporting a view never loads the ranking.
The database still receives preparation, feedback, metric checkpoint and cleanup writes.

## Real browser check

The [reading probe](../benchmarks/spec/system/reading_spec.rb) exercises the path from a
real browser to the report. It prepares a public match without embeddings, waits for a
measured view, follows the topic link, and waits for Discourse to flush post timings.
The check requires 30 seconds of actual post time and verifies a single sustained read
against its source, evidence, position and discovery group. It can take over a minute,
so it runs separately from the usual system tests.

## Smaller test cases

- [All four signals](../benchmarks/unified_spec.rb) with 360 topics, 8,000 likes, 200
  likers and 384-dimensional vectors. Twenty cold jobs had median 435 ms, p95 462 ms,
  at most 214 statements. Twenty warm jobs had median 83 ms, p95 100 ms, at most 41
  statements. Both paths made two writes per job and loaded 12 seed topics.
- [Shared-like lookup](../benchmarks/collaborative_spec.rb) with 100 topics, 100 likers
  and 2,000 likes. Three cold calls took 6.84–16 ms and three cached calls took 1.84–1.92 ms.
  All returned 58 matches. The standalone cached path made two SQL reads to recheck
  eligibility. The unified worker checks the set of seeds and candidates in bulk.

## Reproduction

Run from Core using a **disposable migrated test database**. The large probe bulk
inserts data, updates planner statistics, builds test indexes and advances sequences.
Transaction rollback removes the inserted rows but can leave gigabytes of disk use.
Use a new database for each scale run and remove it after disconnecting. Use local
test services and an isolated test Redis namespace. The probes clear the test cache.
The standard plugin suite does not include these files.

```sh
export RAILS_ENV=test LOAD_PLUGINS=1
plugin=plugins/discourse-personalized-feed
# Set RAILS_DB to the name of the disposable database before running.
: "${RAILS_DB:?Set a disposable test database}"
PF_SAMPLES=100 bin/rspec "$plugin/benchmarks/feed_spec.rb"
PF_PREPARATIONS=20 bin/rspec "$plugin/benchmarks/unified_spec.rb"
bin/rspec "$plugin/benchmarks/collaborative_spec.rb"
bin/rspec "$plugin/benchmarks/spec/system/reading_spec.rb"

# On separate fresh databases, once per setting of PF_VECTORS.
PF_SCALE=100000 PF_SAMPLES=100 PF_PREPARATIONS=30 PF_VECTORS=1 \
  PF_TRACE=1 bin/rspec "$plugin/benchmarks/scale_spec.rb"

# Include the worker and the busy page using a fresh database for each run.
PF_SCALE=100000 PF_SAMPLES=100 PF_PREPARATIONS=5 PF_VECTORS=1 PF_REPLIES=80 \
  PF_TRACE=1 bin/rspec "$plugin/benchmarks/scale_spec.rb"
```

Use `PF_VECTORS=0` to test the path without embeddings. `PF_TRACE=1` times SQL in
the first sample of each operation, including the actual MiniSql database call.
`PF_EXPLAIN=1` emits full JSON plans, and `PF_LIKE_INDEX=1` repeats the two graph
plans with the experimental index in the rolled-back transaction. `PF_PROFILE=1`
adds a StackProf wall-clock profile to the full inventory probe. The synthetic
fixture and measurements belong on a test machine.

## Before expanding a pilot

1. Observe web p50, p95 and p99, SQL time, timeouts, list refresh behavior and
   serialization on the site's own topic lists. Include sites with large private
   areas, exclusions, unusual topic-list joins and members who mute many tags.
2. Inspect peak demand and warm work separately. Two expiring leases limit simultaneous
   preparation per site. Only one can be used by speculative work. Measure queue delay,
   contention, retries, stale pools and failure rates before raising throughput.
3. With 12 positive and six negative seeds a cold job can run 54 vector searches
   (36 banded, 12 archive, six all-age) and 30 shared-like searches. The two-second
   statement timeout applies to individual searches. A complete job can run longer.
   Measure actual hit rates, archive demand, vector coverage and first-profile scans.
   Check the shared sample age, partial refreshes and timeouts during peak traffic.
   Verify that worker queue delay leaves room for a refresh before expiry.
4. Monitor Redis memory and script latency, Postgres JSONB writes, table bloat, WAL,
   index use and cleanup. Look at peak active readers over the different expiry periods.
   A per-reader bound does not cap site-wide costs.
5. Compare real outcomes and service costs over whole weekly cycles. See the
   [pilot plan](roadmap.md), [retention and concurrency model](architecture.md)
   and [report definitions](metrics.md).
