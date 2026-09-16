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

## Bounded state, not interaction ledgers

Only explicit user feedback is stored durably in plugin database tables. Rebuildable state is
held in site-namespaced Redis with fixed per-user limits:

| State | Limit | Expiry |
| --- | --- | --- |
| Inferred profile | 48 evidence topics | 30 days since feed activation |
| Coalesced pending activity | 64 topics | 24 hours since last accepted increment |
| Prepared recommendations | 300 candidates | 1 hour |
| Recent exposure history | 200 topics | 7 days |
| Feed snapshots | 3, each up to 300 compact rows | 30 minutes |

Reading collection requires a feed visit within the preceding 24 hours. Merely belonging to an
allowed group does not start collection. Reading callbacks update a capped Redis buffer; they
perform no plugin SQL write and enqueue no job. Existing core read tracking remains unchanged.

Preparation is driven by feed use/explicit feedback, coalesced, and separated by at least five
minutes. Worker leases prevent concurrent preparation for one user and limit an instance to two
preparations. Vector queries have a two-second statement timeout. Busy/failed preparation does
not block serving the fallback.

Visits, served rows, exposures, and opens are short-lived daily aggregate counters, not per-row
SQL events. Approximate unique visitor counts use namespaced HyperLogLog keys. Counts are
best-effort diagnostics, not billing-grade analytics or proof of engagement lift.

## Scope and privacy

- Public categories only, with current visibility, mutes, exclusions and dismissal checked at
  delivery. Buffered IDs are filtered before becoming profile evidence or semantic seeds.
- Opt-out clears buffered activity and inferred profile, invalidates prepared results and
  snapshots, and prevents in-flight work from republishing them. Explicit feedback persists.
- Core Discourse reading history is unchanged. Re-enabling can bootstrap from it again.
- Exposure state and aggregate diagnostics still operate for the non-personalized feed.
- Redis eviction safely loses derived state: a cold fallback/bootstrap is preferable to
  requiring permanent interaction history. Expired/evicted snapshots require a fresh feed visit.
- Existing embedding generation/provider configuration remains Discourse AI's responsibility;
  this plugin requests no new inference.

## Upgrade from earlier PR #9 prototypes

Post-deployment migrations remove both the original named-interest catalog and the later
reading/session/event ledgers. This is intentional replacement, not historical data conversion.
Back up prototype data before migrating if you need it. Durable topic feedback and the user's
opt-out preference are retained. Previous short-lived caches expire naturally.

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
