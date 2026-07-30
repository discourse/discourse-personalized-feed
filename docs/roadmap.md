# Personalized feed roadmap

This document records the launch plan and the remaining engineering work. It is written so a
future contributor (human or agent) can pick up any item without additional context. Read
[architecture.md](architecture.md) first.

## Launch phases

- **Phase 0 — pre-beta engineering: DONE.** Group-gated rollout
  (`personalized_feed_allowed_groups`), impression/click instrumentation with an admin quality
  dashboard, inference decoupled from the candidate cache lifecycle, confidence scaling for
  sparse activity, a per-user personalization opt-out, profile cleanup on user destroy,
  background discovery, cached query embeddings, and impression retention cleanup.
- **Phase 1 — dogfood: READY TO RUN.** Enable on one large public community with Discourse AI
  embeddings already configured. Set `personalized_feed_allowed_groups` to staff, seed the
  interest catalog through discovery, and watch the metrics below for at least two weeks.
- **Phase 2 — opt-in beta: NOT STARTED.** Requires the work items below. Widen
  `personalized_feed_allowed_groups` to a beta group on a handful of sites.
- **GA gate.** Measured engagement lift on beta sites, the inference sweep comfortably inside
  its hourly schedule at the largest beta site's scale, and a documented privacy/disclosure
  story. Until secured-category support exists, position the plugin explicitly as a
  public-community feature.

### What to watch during Phase 1

- Admin dashboard: impressions, opens, click-through rate, distinct users served, and whether
  people return to the feed after week one.
- `Jobs::PersonalizedFeedInferUserInterests` duration relative to its hourly schedule.
- `/personalized` p99 latency.
- Embedding API spend (query embeddings are cached for a week, so spend should be near zero
  after the first refresh per interest term).
- Weight stability: a user's inferred weights should not swing materially between hourly runs
  without new activity. Inactive candidate rows are retained for the lookback window
  specifically to keep this stable — verify it holds on a busy site.
- Log warnings matching `Personalized feed: embedding candidate refresh failed` — this means
  interests silently degraded to keyword matching.

## Phase 2 work items

Each item is independent unless noted. They are roughly ordered by expected impact.

### 1. Read and impression discounting (freshness)

**Problem:** ranking is deterministic over a small candidate pool, so a returning user sees
nearly the same list every visit. This is the largest product gap: feeds live on inventory
churn and repeat-exposure discounting.

**Direction:** in `PersonalizedFeed::Feed::Build`, penalize (a) topics the user has fully read
— `topic_users.last_read_post_number >= topics.highest_post_number` — and (b) topics served
several times without a click, using `personalized_feed_impressions` (e.g. multiply the
personalized score by a decay per unclicked impression in the last N days). Keep the penalty
out of the cached candidate tables; it is per-user and belongs at request time. Add settings
for both decay factors so the beta can tune them.

### 2. Per-user feed caching and pagination consistency

**Problem:** `Feed::Build` recomputes the full ranking on every request, including every
pagination page. If a candidate refresh lands between page 1 and page 2, topics shift across
pages (duplicates or gaps), and request cost is paid repeatedly.

**Direction:** cache the ranked id list + reasons per user (Redis via `Discourse.cache`, keyed
by user id, TTL a few minutes) in `TopicQuery#list_personalized`, so pagination pages over a
stable snapshot. Invalidate on override changes (`UserInterests::UpdateOverride`) and opt-out.
This must land before any site with meaningful traffic joins the beta.

### 3. Keyword-fallback health indicator

**Problem:** when Discourse AI embeddings fail, candidate refresh silently degrades to ILIKE
keyword matching (see `Candidates::Refresh#semantic_candidates`). Feed quality drops a tier
with only a log line.

**Direction:** record the refresh mode (`embeddings` or `keyword`) and last error per interest
(new columns on `personalized_feed_interests` or a small status table). Surface it in the admin
dashboard next to each interest, with a warning banner when any active interest is degraded.
Consider also an `AdminDashboardData` problem check.

### 4. Inference job scale work

**Problem:** the hourly sweep runs one inference per active allowed user and upserts
`users × interests` rows, most of them zero. At large-site scale the job will not finish
inside its hour.

**Direction (in order):**
- Skip users with no new activity since their last inference (compare `users.last_seen_at` /
  latest `topic_views.viewed_at`/`user_actions.created_at` against
  `personalized_feed_user_interests.inferred_at`).
- Stop persisting zero-weight rows: delete instead of upsert when the inferred weight is 0.
  `UserInterests::Summary` already treats a missing row as weight 0.
- If still needed, spread the sweep across the day by user id bucket.

### 5. Exploration slice (feedback-loop guard)

**Problem:** recommendations drive views, views drive weights, weights drive the same
recommendations. The hot blend is the only diversity valve, and there is no way to measure or
correct narrowing.

**Direction:** reserve a small, configurable fraction of feed slots (e.g. 10%) for topics from
active interests currently *below* the user's effective-weight threshold and for fresh eligible
topics with low impression counts. Label their reason chip honestly (e.g. "Something
different"). Use the impressions table to measure whether exploration items earn clicks.

### 6. Per-topic negative feedback

**Problem:** users can only tune at the interest level. A single unwanted topic cannot be
dismissed, which is table stakes for a feed.

**Direction:** a per-topic "not interested" affordance on feed rows, stored per user
(new table), applied as a hard exclusion in `Feed::Build`, and optionally counted as negative
signal for the contributing interest during inference.

### 7. Secured-category positioning (decision, then maybe engineering)

**Problem:** all candidate caches are public-topics-only by design, so the feed never surfaces
read-restricted categories, even to users entitled to see them. Many hosted instances are
mostly private, where this plugin is effectively inert.

**Direction:** this is a product decision before it is an engineering task. Either document the
public-community scope explicitly at GA, or design per-visibility-bucket candidate caches
(cache per category-permission signature, never per user) with Guardian still re-checked at
request time. Do not attempt per-user caches.

### 8. Discovery beyond categories and tags

**Problem:** discovery ranks existing category/tag names, so on a well-organized site the
catalog reproduces the category tree and the feed's value-add over category tracking is
modest.

**Direction:** cluster topic embeddings (they already exist when Discourse AI is enabled) and
have an LLM propose a human-readable label per cluster. Everything else must keep the existing
governance contract: bounded number of drafts, evidence topics attached, nothing active without
administrator approval, rejected proposals never silently recreated.

### 9. Impression write-path hardening

**Problem:** impressions are written synchronously in the request (`Impressions::Record` from
`ListController#personalized`), one row per served topic. Fine for beta scale; at GA scale this
adds write latency and table growth.

**Direction:** move recording to a `Jobs.enqueue` fire-and-forget job or buffer in Redis and
flush in batches. Consider daily aggregation into a rollup table once the raw rows exceed the
retention window's usefulness (the cleanup job already prunes by
`personalized_feed_impression_retention_days`).

## Known accepted limitations (not scheduled)

- Interest inference uses coarse signals (view/like/reply) with no dwell time or read depth.
  `topic_users.total_msecs_viewed` is available if a stronger signal is ever needed.
- A user's inferred profile resets to zero if they have no matched activity in the lookback
  window. This is treated as intended forgetting, not a bug.
- Editorial sources are site-level promotion and intentionally never enter user profiles.
- The plugin depends on private internals of Discourse AI
  (`DiscourseAi::Embeddings::Vector/Schema`). Breakage degrades to keyword mode (see item 3);
  a stable core API for embedding search would remove this risk.
