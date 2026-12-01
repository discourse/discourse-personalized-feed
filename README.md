# Discourse personalized feed

A native **For you** topic list using this community's reading activity and either shared
likes or existing Discourse AI topic embeddings. No cross-site activity, per-site model
training, or inference in a feed request. Ranking quality remains experimental.

## Setup

1. Install and migrate; enable `personalized_feed_enabled`.
2. Access defaults to staff. Set `personalized_feed_allowed_groups` for feed access.
3. Choose `personalized_feed_default_method` (`semantic` or `collaborative`). Optionally set
   `personalized_feed_method_choice_groups` so trusted testers can switch methods at the top
   of For you. This does not grant feed access. Their selection is saved across devices.
4. Open `/personalized` or **For you**. Existing reading, likes and replies can seed either
   method; collaborative users need not click Like themselves or configure embeddings.
5. Rows offer more/less like this and dismissal with Undo. In embedding mode, **Tune your feed**
   supports evidence exclusion/restoration. Shared-like mode hides this control.

Hot supplies no ranking boost to personal recommendations. Recent-topic exploration can fill
every tenth position while personalized candidates remain. When a reader's own recommendations
do not fill a page, the rest of the feed is filled at request time from core's hot scores, with
topics in the reader's watched or tracked categories and tags first and fully read topics last.
Fill rows follow every personal row, carry their own explanation, and never count as
personalized in the metrics. Nothing is prepared or stored for the fill beyond the visit's
snapshot.

A feed made only of fill shows a notice for preparation, missing history, no matches,
unavailable embeddings, and failure. When preparation finishes, the notice offers the new
recommendations; a populated list is replaced only when the reader asks. The empty states remain
for sites without hot scores, where private MessageBus completion notifications refresh pending
lists, with polling for up to 30 seconds as a fallback. Pagination stays stable. Retry and Latest
navigation provide an exit from a delayed or failed preparation.

Testers retain both method inventories after each has been prepared; the alternative is prepared
on first selection. Other users retain one inventory. Switching reuses a valid inventory immediately
and preserves reading history, dismissals, and interaction attribution. Pagination is checked against
the selected method. Losing choice permission restores the site default, and hourly cleanup removes
the alternative inventory. Existing collaborative groups migrate to choice groups, with their members'
Like-based preference preserved. Collaborative retrieval never silently falls back to embeddings.

On core versions with the plugin homepage registry, admins can select this topic list as the
homepage. The canonical feed URL remains available. Ineligible authenticated users fall back
to Latest at `/`; anonymous visitors use core's homepage fallback.

## Recommendation freshness

Recommendations search three last-post age ranges: up to 30 days, 31–180 days, and
181–365 days. Each range gets a bounded candidate budget; hourly public-topic counts
redistribute unused capacity without shrinking the time windows on busy sites. Matches
share a relevance ordering across ranges. The complete ranking score decays after a
30-day grace period, with a 90-day half-life. Creation time is used when last-post time
is missing; bump-only activity does not make an old discussion recent.

Topics with no posts in over a year are backfill: they follow younger topics and are
excluded from every page when the reader has enough eligible younger topics to fill
the first page. Mutes, dismissals, and visibility are applied before that decision.
Read-state handling is unchanged; never-read topics do not receive a separate boost.

## Storage and retention

Postgres stores explicit feedback, a bounded prepared profile and recommendation pool per user,
and daily usage totals. Site-namespaced Redis handles frequent browsing updates and coordination.
There is no SQL row per reading increment, impression, open, or feed visit.

| State | Store | Limit | Expiry |
| --- | --- | --- | --- |
| Inferred profile | Postgres | 48 evidence topics per user | 30 days after preparation |
| Prepared recommendations | Postgres | 300 candidates per user | 14 days after preparation |
| Coalesced reading activity | Redis | 64 pending topics and one bounded preparation batch | 24 hours |
| Recent exposure history | Redis | 200 topics per user | 7 days |
| Feed snapshots | Redis | 3 per user, each up to 300 compact rows | 30 minutes |
| Daily usage totals | Postgres | One row per UTC date | 90 days |

Ordinary feed visits refresh recommendations in the background when they are more than an hour
old. The last usable pool serves immediately; publication does not change an open snapshot.
This lets weekly visitors receive retained recommendations while fresh ones are prepared.
Current visibility, mutes, dismissals, and seed exclusions still apply at delivery. Failed
refreshes leave the last usable pool available until its original expiry; visits alone do not
extend retention. Database cleanup retires expired pools independently of their longer-lived
profiles. Pools saved before the retention change keep their existing expiry until preparation
succeeds again; expired or cleared pools are not restored.

Reading collection requires processing to have been enabled by a feed visit or dispatched preparation within the
preceding 24 hours. Merely belonging to an allowed group does not start collection. Reading callbacks update a capped Redis buffer; they
perform no plugin SQL write and enqueue no job. Existing core read tracking remains unchanged.

Normal authenticated site activity offers eligible users for preparation. A
site-wide pending set holds at most 500 IDs for an hour; an hourly cooldown index holds at most
2,000 IDs. Each minute the dispatcher examines at most ten IDs and queues at most one low-priority
warm job, with only one outstanding warm lease. It skips users with usable current pools or an
unavailable provider. Actual feed requests use the default queue and can promote queued warm work.
No snapshots or exposure records are created by warming.

Preparation normally has a five-minute floor and refreshes after one hour. A pool with no
positive candidates refreshes at the floor instead, on the reader's next feed visit, so a new
reader's first activity reaches the feed without the hour's wait. Model/cohort changes
bypass the old model's floor. An explicit, rate-limited retry can bypass request throttling when
no live request remains, while retaining the five-minute floor after a successful preparation.
Worker leases allow two preparations per site, reserving one slot for feed demand.
Capacity contention retries at 15, 30 and 60 seconds, then records failure; other errors stop the job.
Individual retrieval queries have a two-second timeout. These limits bound speculative work, not
production latency or total database cost.

Collaborative retrieval uses up to 1,000 recent seed-post likes, 200 distinct co-likers and 200 recent
likes per co-liker over 180 days. It deduplicates each user's topic likes, requires two independent
supporters, and discounts broad likers and popular topics. Shared per-topic results expire after an
hour and visibility is rechecked. The existing topic like count is a popularity approximation.

Visits, served rows, exposures, and opens increment Redis counters. A scheduled job checkpoints
their totals into Postgres without resetting the live counters. Repeated flushes do not count
the same increments twice. Approximate seven-day unique visitors still use Redis HyperLogLog;
daily visitor estimates must not be added to calculate weekly visitors. Counters not yet flushed
can be lost if Redis data is lost. These remain best-effort diagnostics, not proof of engagement lift.

Use [daily metrics](docs/data-explorer-metrics.sql) and
[prepared inventory](docs/data-explorer-inventory.sql), alongside
[saved feedback](docs/data-explorer-feedback.sql), in Data Explorer. Prepared pools describe
available recommendations; the daily delivery counters describe what was actually served.
The [method comparison query](docs/data-explorer-methods.sql) separates visits, coverage, empty
visits, first-page contribution, exposures, opens and preparation by method. Group assignment is
not randomized and these totals do not prove causal lift. The daily query also reports first-page age bands and successful preparations that searched
the archive. These counters start at rollout, without historical reconstruction. Use the
[topic activity query](docs/data-explorer-topic-freshness.sql) to inspect the site's supply.

## Scope and privacy

- Public categories only, with current visibility, mutes, exclusions and dismissal checked at
  delivery. Buffered IDs are filtered before becoming profile evidence or recommendation seeds.
- Core Discourse reading history is unchanged.
- Redis loss can discard unprocessed reading, exposure state and snapshots; saved profiles and
  recommendation pools survive. Expired/evicted snapshots require a fresh feed visit.
- Existing embedding generation/provider configuration remains Discourse AI's responsibility;
  this plugin requests no new inference.

## Upgrade from earlier PR #9 prototypes

The former per-user personalization opt-out is no longer supported. Stored opt-out flags are
ignored; eligible users can receive recommendations again.

Post-deployment migrations remove both the original named-interest catalog and the later
reading/session/event ledgers. This is intentional replacement, not historical data conversion.
Back up prototype data before migrating if you need it. Durable topic feedback is retained.
Previous short-lived caches expire naturally.

The Postgres/Redis split uses a new Redis user-state namespace. Old transient state expires
naturally; inferred profiles and pools rebuild on demand into Postgres. Existing explicit
feedback remains in its database records. Daily metrics begin with the
counter history available to the new reporting job; missing history is not reconstructed.

See [architecture](docs/architecture.md), [release gates](docs/roadmap.md), and
[local performance probe](docs/performance.md).

## Verification

From the Discourse checkout with the plugin installed and databases migrated:

```sh
LOAD_PLUGINS=1 bundle exec rspec plugins/discourse-personalized-feed/spec
LOAD_PLUGINS=1 bin/qunit --standalone --target discourse-personalized-feed
# Optional, slower fixture-based cost probe (not a production benchmark):
LOAD_PLUGINS=1 bundle exec rspec plugins/discourse-personalized-feed/benchmarks/feed_spec.rb
LOAD_PLUGINS=1 bundle exec rspec plugins/discourse-personalized-feed/benchmarks/collaborative_spec.rb
```
