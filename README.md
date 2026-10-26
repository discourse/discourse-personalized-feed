# Discourse personalized feed

A native **For you** topic list powered by this community's activity and existing Discourse AI
embeddings. No named interest catalog, cross-site activity, per-site training, or remote
inference in a feed request. Experimental and staff-gated; ranking quality is not yet validated
on a real community.

## Setup

1. Install and migrate; enable `personalized_feed_enabled`.
2. Access defaults to staff. Widen `personalized_feed_allowed_groups` deliberately.
3. Configure Discourse AI topic embeddings for semantic recommendations. Without them,
   Hot/recent discussions remain available.
4. Open `/personalized` or **For you**. A cold visit uses the fallback while a background job
   prepares recommendations from existing activity. A later ordinary visit/refresh uses them;
   there is no live refresh, polling, or "recommendations ready" prompt.
5. Rows offer more/less like this and dismissal with Undo. **Tune your feed** supports evidence
   exclusion/restoration and personalization opt-out.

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

Reading collection requires a feed visit within the preceding 24 hours. Merely belonging to an
allowed group does not start collection. Reading callbacks update a capped Redis buffer; they
perform no plugin SQL write and enqueue no job. Existing core read tracking remains unchanged.

Preparation is driven by feed use/explicit feedback, coalesced, and separated by at least five
minutes. Worker leases prevent concurrent preparation for one user and limit an instance to two
preparations. Vector queries have a two-second statement timeout. Busy/failed preparation does
not block serving the fallback.

Visits, served rows, exposures, and opens increment Redis counters. A scheduled job checkpoints
their totals into Postgres without resetting the live counters. Repeated flushes do not count
the same increments twice. Approximate seven-day unique visitors still use Redis HyperLogLog;
daily visitor estimates must not be added to calculate weekly visitors. Counters not yet flushed
can be lost if Redis data is lost. These remain best-effort diagnostics, not proof of engagement lift.

Use [daily metrics](docs/data-explorer-metrics.sql) and
[prepared inventory](docs/data-explorer-inventory.sql), alongside
[saved feedback](docs/data-explorer-feedback.sql), in Data Explorer. Prepared pools describe
available recommendations; the daily delivery counters describe what was actually served.
The daily query also reports first-page age bands and successful preparations that searched
the archive. These counters start at rollout, without historical reconstruction. Use the
[topic activity query](docs/data-explorer-topic-freshness.sql) to inspect the site's supply.

## Scope and privacy

- Public categories only, with current visibility, mutes, exclusions and dismissal checked at
  delivery. Buffered IDs are filtered before becoming profile evidence or semantic seeds.
- Opt-out clears buffered activity and inferred profile, invalidates prepared results and
  snapshots, and prevents in-flight work from republishing them. Explicit feedback persists.
- Core Discourse reading history is unchanged. Re-enabling can bootstrap from it again.
- Exposure state and aggregate diagnostics still operate for the non-personalized feed.
- Redis loss can discard unprocessed reading, exposure state and snapshots; saved profiles and
  recommendation pools survive. Expired/evicted snapshots require a fresh feed visit.
- Existing embedding generation/provider configuration remains Discourse AI's responsibility;
  this plugin requests no new inference.

## Upgrade from earlier PR #9 prototypes

Post-deployment migrations remove both the original named-interest catalog and the later
reading/session/event ledgers. This is intentional replacement, not historical data conversion.
Back up prototype data before migrating if you need it. Durable topic feedback and the user's
opt-out preference are retained. Previous short-lived caches expire naturally.

The Postgres/Redis split uses a new Redis user-state namespace. Old transient state expires
naturally; inferred profiles and pools rebuild on demand into Postgres. Existing explicit
feedback and opt-out choices remain in their database records. Daily metrics begin with the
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
```
