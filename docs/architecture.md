# How For you works

`TopicQuery#list_personalized` produces a native `TopicList` and the discovery UI renders
it. No feed request retrieves neighbors, trains a model or requests an embedding.
See [ranking](#ranking) for how topics are ordered and [Feed insights](metrics.md)
for how the plugin measures delivery and reading.

## Access and boundaries

Feed pages, preferences, feedback, events and preparation require an authenticated member
of an allowed group. Only admins can read the report. The optional homepage registration
keeps `/personalized` as the canonical list. On core versions with per-visitor
availability, members without access get the first top menu item. Earlier registry versions
fall back to Latest on the server.
Anonymous users follow core's public homepage selection.

`TopicScope.eligible` starts with regular, listed, undeleted topics in public categories.
It excludes category introductions, shared drafts and site-excluded categories and tags.
This also applies to staff. Closed or archived discussions may be useful to read. The
ranking's archive tier means time since last post, independently of the closed or archived
flags. Reader-specific queries also apply core access and mute rules, active ignores of
topic authors (with core's staff and self exceptions) and saved dismissals. A muted-view
query parameter cannot bypass these filters.

The optional interest search in Tune uses the indexed title field and the same
reader-specific eligibility query. It omits topics with saved choices, respects the
site's minimum query length and returns at most five titles. Searching adds no
profile evidence. Choosing **More like this** saves a normal explicit preference.

A single site owns every lookup. Lua keys use `Discourse.redis.namespace_key` and
HyperLogLog unions use explicitly namespaced keys. Neither title strings nor other
readers' identities go in serialized evidence stored for a reader. Resolve titles from
current authorized seed topics. The browser receives only the strongest surviving
reason for a personalized row, or an explanation of the non-personal source.

## Storage and expiry

| Owner | Data per reader unless specified | Bound | Lifetime |
| --- | --- | --- | --- |
| Postgres | Explicit feedback | One current choice record per reader and topic, deleted when neutral | Until reset or account cleanup |
| Postgres | Inferred profile | 48 public topic scores | 30 days after preparation |
| Postgres | Unified candidate pool | 300 topics, at most two supporting seeds per signal plus one negative reason | 14 days after preparation |
| Postgres | Site aggregates | One row per observed UTC date | 90 calendar days |
| Redis | Revision, processing window, queue and recent visit metadata | One expiring user hash | 30 days |
| Redis | Coalesced timing increments | 64 topic IDs plus one bounded in-flight batch | 24 hours |
| Redis | Exposure counts | 200 topics, each capped at five | Seven days |
| Redis | Visit order and issued rows | Three compressed rankings of up to 300 rows each with separate mutable metadata | 30 minutes per list |
| Redis | Recent opens awaiting a read | 32 topics | 30 minutes from each open |
| Redis | Shared supply counts and per-topic neighbor caches | Per site and per retrieval key | One hour, five minutes for empty searches and supply timeouts |
| Redis | Public activity, centered similarity and participant overlap per site | Up to 128 activity scores and 2,000 rows of 128 pairs per generation | Five minutes from measurement, refreshed at most every two minutes |
| Redis | Counters and distinct reader and topic estimates | Daily, per site | 30 days |

Reader visits do not extend the durable pool or profile expiry. Read paths enforce
expiry even before the hourly cleanup clears a pool or retires an expired record.
Account deletion and anonymization purge choices, user state, warm offers, buffers and
snapshots, including while disabled. Aggregated measurements remain. Removing a
group's access blocks the service. It does not immediately erase saved preferences.

## Collection and preparation

1. An actual feed visit, explicit retry or dispatched warm-up enables processing for
   24 hours. An offer in the warm queue alone has no such effect.
2. After core processes post timings, the plugin checks the reader's processing window.
   For active readers it looks up the highest post number visible to their role once
   per batch. Only the first timing for each in-range post counts. Reading credit is
   capped by topic time, account age and 60 seconds per batch. The Redis buffer holds
   up to five minutes per topic.
   This path enqueues no work and writes no plugin SQL. An error is logged without
   breaking core read tracking. The callback can temporarily buffer IDs of nonpublic
   and excluded topics. Profile construction checks public eligibility before use.
3. A profile rebuild bootstraps from core history. Later preparations use buffered time,
   decayed profile scores and incremental actions. Preparation atomically detaches the
   buffer, leaving new arrivals for next time. A consumed batch token stored with the
   profile prevents double counting after a commit followed by a failed acknowledgement.
4. A preparation claims an expiring per-user lease and one of two site slots for up to
   120 seconds. Warm work can take only the first slot. Claim and publish take short
   database locks on the user. Retrieval runs outside those locks. The worker verifies
   access, Redis revision, pool generation, preparation owner, leases and model before
   committing. Feedback and stale workers cannot overwrite a newer generation.
5. Only jobs retrieve shared-like neighbors and optional vectors. Topic activity bands
   use an hourly distribution, with fallback budgets on timeout. Embedding keys include
   the definition ID, version, strategy, strategy version, dimensions and distance operator.
   Skip incompatible seed and candidate vectors during a backfill. Retrieval uses
   two-second per-statement timeouts for expensive searches. It stops invoking a failing
   signal for the remainder of the preparation. If another signal produced eligible
   matches, publish a partial result and count the failure. An error with no matches
   preserves the preceding usable pool. A genuine empty result is a successful job.
6. Publishing acknowledges the batch, resolves pending visits, sends a user-scoped
   MessageBus notification and records aggregate timings. The notification carries
   no recommendation data.

## Work scheduling

- Ordinary authenticated site activity offers eligible readers through `:user_seen`.
  At most 500 pending members and 2,000 cooldown entries are kept for an hour.
  Every minute the dispatcher examines at most ten offers and queues at most one
  low-priority job. Only one warm job can be outstanding for the site.
- Feed demand uses the default queue and can promote pending warm work. A 15-minute
  request token coalesces duplicates. An explicit retry can replace a lost request
  after 30 seconds. Busy workers retry at 15, 30 and 60 seconds, then record failure.
  Other exceptions end the job. Only the request owner can mark it failed.
- Usable matching pools normally refresh after one hour. An empty pool retries on a
  subsequent visit after five minutes. A successful preparation imposes a five-minute
  minimum for that model. Feedback invalidates snapshots, rotates the generation and
  immediately filters the retained evidence. A single deferred job coalesces changes
  made inside the minimum interval. A different retrieval model bypasses the old floor.
  If a new reader's first completed job had neither profile nor results, a new positive
  choice can retire that empty result immediately, once per five minutes.

## Shared discussion activity

Opening a new feed list signals demand for 15 minutes. The request and the
minute dispatcher can each enqueue `Jobs::PersonalizedFeedMomentum`. A site-wide
two-minute token coalesces both sources. Stale jobs exit before querying or publishing.
The worker rechecks demand, the token, site enablement, exclusions and retrieval
model before switching generations. It never receives a reader ID.

The [worker queries](../app/services/personalized_feed/feed/discussion_activity.rb)
measure the most recently active public topics. A regular reply must be visible,
undeleted and from a positive user ID. The first post, staff whispers and other
post types are excluded. Shared participation requires at least two distinct
respondents. The calculation uses user IDs only in SQL. A shared cache holds
topic IDs and aggregate numbers. The browser gets no lists of participants or
scores. Access to both ends of each comparison is checked against the reader's
current eligible scope. Like other cached evidence, aggregate values can reflect
edits or removals until the next refresh or expiry.

Each expensive statement gets a two-second timeout. A failed pair query leaves
the other signals usable. A timeout measuring activity leaves the previous sample
to expire on its original schedule. Sparse samples skip both pair queries.
Generation-specific Redis hashes keep a reader from combining one sample's
column order with another's scores. Missing rows contribute no new evidence.
The admin endpoint exposes only aggregate coverage, timing and failure information.

## Ranking

1. [Seeds](../app/services/personalized_feed/activity/seeds.rb) selects up to 12 public
   topics from explicit interests and decaying reading, like and reply history.
   Explicit interests come first. Repeated categories get lower priority.
2. [Retrieval](../app/services/personalized_feed/feed/retrieval.rb) finds candidates
   through shared likes, existing embeddings, visible tags and named categories.
   [Fusion](../app/services/personalized_feed/feed/fusion.rb) combines their positions
   in each list using weighted reciprocal rank. It keeps two supporting interests
   per signal and the strongest applicable penalty from **Less like this**.
3. At each visit, [Momentum](../app/services/personalized_feed/feed/momentum.rb)
   blends the prepared matches with recent discussion activity and shared
   participants. The sample contributes only when at least four discussions have
   replies in the preceding hour. Its weight increases up to 20 active discussions.
4. [Ranker](../app/services/personalized_feed/feed/ranker.rb) accounts for recency,
   read state and repeated exposure. It spreads similar scores across authors,
   interests and categories. The first row is a match. Unseen recent discussions
   can appear between matches. On busy sites, a competitive unseen match with no
   replies in the last hour can earn position ten if no earlier row is quiet.

## Serving and pagination

`Build` reads the current pool and requests preparation if due. When a current
sample is available, it reselects up to twelve eligible interests from the retained
profile and explicit choices and reads their aggregate rows in one Redis request.
This can surface a new match even when the durable pool is empty. Status and pending
visit resolution include these matches. A reader awaiting their first preparation
still sees the ordinary waiting state. `Build` resolves read state and valid evidence
in bulk. `Ranker` produces a deterministic order.
No Hot score boosts a personal match. A short personal pool can receive up to 100
additional rows. Start from at most 400 public Hot results and, if the member follows
categories or tags, the latest 300 public topics active within 30 days. Apply reader
filters, allow at most 200 ordinary Hot candidates and identify tracked or watched
interests, including watching first posts. Prefer unfinished topics, avoid negative
feedback, prefer followed interests and discount repeated views. A timeout in this
optional step leaves the available matches intact.

A fresh request stores an immutable ranking and separate mutable attribution metadata in
Redis. Every page checks expiry, user, model, ranking version and revision. Reapply
permissions, dismissals and evidence eligibility **before** selecting topics. Recheck
visible tag overlap and actual category membership. Suppress old matches for the
whole snapshot if the current non-archive personal and exploration supply fills page
one. Fill suggestions do not displace archive matches. A cursor indexes the original
order so newly ineligible topics leave no duplicate rows behind. An expired, evicted
or incompatible snapshot returns 404 and the client offers refresh.

First pages include `topic_list.personalized_feed_status`. While pending, the client
checks status on private notifications and polls for at most 30 seconds. Empty feeds
can refresh on completion. Lists with something to read offer a button, preserving
the open page. Publishing another pool never edits an open ranking.

The native row menu uses the `topic-list-before-link` outlet and supports the
alternate latest-topic outlet when a plugin replaces the normal column. Custom
topic-list themes should preserve a supported outlet for menu and exposure tracking.

## Failure boundaries

Redis loss can drop unprocessed time, recent exposures, open attribution, snapshots,
pending work, estimates and unflushed counter increments. Saved profiles and aggregate
checkpoints survive. This plugin depends on Discourse's Redis service. There is no
separate outage mode. A model change or a move from a pre-unification pool requires
a new preparation. No migration scans Redis users. Historical counters can finish
checkpointing while old workers drain, with independent unified diagnostic checkpoints.
