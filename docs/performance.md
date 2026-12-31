# Cost of one unified feed

## Reading these measurements

These are local cost probes from December 22, 2026. Core `8ad29adc06c`, this plugin,
the bundled plugins, Ruby 4.0.7, PostgreSQL 16.14 with pgvector 0.8.5 and Redis 7.2.6
ran on the same Apple M4 Pro with 48 GiB of memory. All topics, vectors, replies and likes
in this test were generated.

**The first page costs more than Latest.** Budget for both the web request and a
background preparation when a pool is missing or due. Workload, database statistics,
permissions, plugins and cache effectiveness will differ between sites.

- Timings are elapsed milliseconds from a monotonic clock, with nearest-rank
  percentiles. The probes run sequentially inside transactional tests.
- A page covers server list construction, including ranking, applicable list delivery
  checks and issue accounting. It excludes HTTP, serialization, network and browser
  work.
- SQL counts use Active Record and MiniSql notifications. They exclude cache hits,
  schema and transaction events. They include configuration statements such as
  `SET LOCAL`. Writes count top-level inserts, updates and deletes. Maxima are per call.

## Generated forum

The test used 100,000 topics, 2,000,280 likes and 5,000 participating accounts.
We added 80 replies to each of 2,000 topics,
then measured Latest, the prepared pool alone, the shared worker and the resulting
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

## Local checks

From the Discourse root, run the two smaller benchmarks against a test database.

```sh
plugin=plugins/discourse-personalized-feed
LOAD_PLUGINS=1 bin/rspec "$plugin/benchmarks/feed_spec.rb" "$plugin/benchmarks/collaborative_spec.rb"
```

The [feed benchmark](../benchmarks/feed_spec.rb) compares list construction on
120 topics and times the Redis buffer in isolation. The full post timing callback
also checks the processing window and reads the topic's post limit for active readers.
The [shared-like benchmark](../benchmarks/collaborative_spec.rb) exercises cold and
cached lookups on 100 topics. These fixtures are for spotting regressions locally.
The larger measurements above came from a separate one-time load test.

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
