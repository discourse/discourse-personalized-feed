# Discourse personalized feed

A native **For you** topic list powered by this community's reading activity and existing
Discourse AI topic embeddings. No interest catalog, category-name taxonomy, cross-site activity,
per-site model training, or LLM calls on the feed path.

This is an **experimental, staff-gated implementation**, not a claim of measured recommendation
quality or production readiness.

## Setup

1. Install the plugin and migrate the database.
2. Enable `personalized_feed_enabled`. Access defaults to staff; widen
   `personalized_feed_allowed_groups` deliberately.
3. Configure Discourse AI topic embeddings for semantic recommendations. Without them the list
   still works, using popular and recently active public discussions.
4. Open `/personalized` or **For you** in navigation. Recent meaningful reading and likes/replies
   supply initial evidence; background jobs prepare semantic neighbors. A cold first visit can
   show the fallback; refresh after preparation finishes.
5. **Tune your feed** lets users exclude individual discussions from their evidence and opt out.
   Rows offer more/less like this and dismissal with Undo.

On core versions with the plugin homepage registry, **For you** can also be selected as the
site homepage. It remains a topic-list mode, not a standalone homepage application. Anonymous
visitors use core's homepage fallback; authenticated users outside the rollout group fall back
to Latest at `/`.

The admin plugin page distinguishes feed visits, served rows, actual viewport exposures, and
opens. It flags unavailable embeddings and recent background retrieval errors.

## Scope and privacy

- Public categories only, including when the viewer has access to private categories.
- Topic visibility, category/tag exclusions, and user mutes are rechecked at delivery.
- Reading evidence and feed telemetry are retained for 30 days; explicit feedback persists.
- Disabling personalization deletes plugin reading aggregates, invalidates candidate/snapshot
  caches, and stops new reading capture. Core Discourse reading history is unchanged. Re-enabling
  may bootstrap from that history. Feed exposure/open telemetry continues for repetition control
  and aggregate diagnostics while using the non-personalized feed.
- No content is sent for new embedding/LLM inference by this plugin. It queries vectors already
  stored by the site's existing Discourse AI configuration.

**Upgrade from the original PR #9 prototype:** a post-deployment migration removes its old
catalog, editorial sources, inferred weights, overrides, and served-only impressions. This is
intentional replacement, not an attempt to translate named interests into semantic evidence.
Back up any prototype configuration you want to preserve before migrating. The user's existing
personalization opt-out is retained.

See [architecture](docs/architecture.md) and [remaining release work](docs/roadmap.md).

## Tests

From the Discourse checkout with this plugin installed and databases migrated:

```sh
LOAD_PLUGINS=1 bundle exec rspec plugins/discourse-personalized-feed/spec
LOAD_PLUGINS=1 bin/qunit --standalone --target discourse-personalized-feed
```

The embedding integration tests use actual pgvector queries with deterministic stored vectors;
they make no provider API requests. Browser tests cover the standard topic list, dismissal/Undo,
excluded evidence, opt-out, and sustained viewport exposure.
