# Bounded, activity-seeded topic feed

## Native list and instance isolation

`TopicQuery#list_personalized` produces a normal `TopicList`; the core discovery UI renders it.
Homepage selection is optional placement of that list. Existing Discourse AI topic embeddings
supply symmetric semantic retrieval. No training, cross-site behavioral data, or LLM labeling
is required. All Redis commands, including Lua keys and HyperLogLog commands, use the site's
Discourse Redis namespace.

Feed options use Core's `topic-list-before-link` outlet on desktop and mobile, aligned to
the end of the topic content. This keeps the title and unread indicators together without
replacing Core's row markup. The menu explains the recommendation and offers more/less like
this and reversible hiding; mobile uses Core's menu modal. Themes replacing the topic cell
must preserve that outlet for controls and exposure tracking. Horizon's high-context cards
require the companion Core change adding it to the header status group outside the heading.
The plugin places options in the status grid area for Horizon's compact cards and reserves
space beside existing status badges.

## Storage ownership

`personalized_feed_user_states` contains at most one record per user. Its bounded JSONB profile
and candidate pool are prepared state, accompanied by scalar model, expiry, generation and
activity-scan metadata. Database constraints cap the profile at 48 topics and the pool at 300
candidates. Successful preparation retains the profile for 30 days and the pool for 14 days.
Expiry is checked when reading; hourly cleanup clears expired pools independently and removes
fully expired records. Normal browsing does not extend the database record's lifetime or write
an activity timestamp. Explicit feedback and opt-out remain in their existing database records.

Redis owns transient reading batches, feed snapshots, exposure state, request throttling and
worker leases. It also caches shared semantic neighbors. Its user state uses the `pf:v5`
namespace; the durable generation and the transient snapshot revision have separate purposes.
Database generation fences preference changes, and a durable owner token fences replaced
workers. Redis revision invalidates snapshots and work after transient state is recreated.

## Collection and profile

After core `PostTiming.process_timings`, the plugin's narrow, failure-isolated prepend checks
feature/group access and submits a reading increment. Core's normal timing and read-state
updates are unchanged. The access check can use core's memoized group membership; the buffer
operation itself is one Redis script, with no SQL and no job scheduling.

A user must have visited the feed in the past 24 hours. The script cannot create or reactivate
state. It accepts at most 60 seconds per callback, caps a pending topic at five minutes, and
retains at most 64 recently updated topics. Pending IDs are tentative evidence: eligibility and
privacy are checked before profile inclusion, and explicit exclusions are applied before seed
use. The buffer is lossy by design under heavy activity and has its own 24-hour expiry.

At preparation time, up to 48 saved weighted evidence topics decay with a 14-day half-life.
Coalesced reading contributes capped/logarithmic strength. A fresh profile bootstraps once from
up to 100 recently visited core topic-user records with meaningful cumulative reading. That is
approximate historical evidence, not a claim that cumulative time was spent on the last visit.
At most 300 like/reply actions are read in the time interval since the last successful activity
scan (or 30 days for bootstrap). Very busy intervals intentionally favor the most recent 300.
Eligibility filtering and ranking reduce inferred evidence to 48 stored topics. Explicit
more-like-this is overlaid when selecting seeds, without becoming inferred evidence.
Exclusion/dismissal prevents seed use without deleting the saved inference, allowing restoration.
The strongest 12 permitted seeds drive semantic retrieval. No named interests or single averaged
user vector are necessary. Preferences read saved evidence and current explicit choices; they do
not bootstrap reading history or scan new actions during navigation.

A Redis script atomically moves the pending reading buffer into one immutable batch, with a
random token and a 24-hour expiry. Each buffer holds at most 64 topics. New reading starts a
separate pending buffer while retrieval runs. Retries reuse the captured batch until it is
acknowledged or expires.

Preparation first claims a durable owner token under the user's database lock. Publication
checks that owner, the preference generation, the transient revision and both Redis leases,
then saves profile, candidates, action watermark and consumed batch token in one transaction.
Only after commit does a token-matched Redis acknowledgement remove the batch. If a worker
stops after commit but before acknowledgement, the next worker recognizes the consumed token
and acknowledges it without adding its reading again. If publication fails, the unconsumed batch
remains available. An old acknowledgement cannot remove a replacement batch.

## Background preparation and budgets

Only feed requests and explicit controls request preparation; ordinary reading never does.
A normal feed visit requests refresh when the prepared pool is over an hour old, missing,
or from another embedding model. Warm visits within an hour reuse it. Explicit feedback
marks preparation needed, including when the request must wait for the minimum interval.
Requests coalesce for 15 minutes while a job is queued. Preparation requests and successful publications have a five-minute
minimum interval, including across feedback changes. Explicit dismissal still takes effect
immediately; semantic preference changes may wait for this preparation interval.

Owner-token leases permit one running preparation per user and two per site, with a 120-second
lease. Queries check ownership during retrieval, and publication is fenced against expired or
replaced leases. Two-second statement timeouts constrain individual vector searches. Capacity
contention leaves the fallback usable; a later feed request retries rather than generating an
unbounded chain of delayed jobs. Failures have no automatic Sidekiq retry chain; a later
feed request can retry after the same request floor. Stale, disabled, or inactive jobs do no semantic work.

For each of up to 12 seeds, retrieval searches three disjoint last-post age bands: 0–30,
31–180, and 181–365 days. Default budgets are 30, 20, and 10 matches. A site-namespaced hourly
cache counts eligible public topics at 7/30/90/180/365 days and in total. Sparse bands donate
unused capacity to other bands, with at least one probe per band so a stale count cannot
completely hide newly active topics. The total stays at most 60; volume never shortens a band.
Exclusion settings are part of both population and neighbor cache keys. A population-query
timeout uses the default budgets and caches its unavailable status for five minutes.

Retrieval reads the seed's stored embedding and passes it to the existing vector-search API;
it generates no new embedding or inference request. Missing seed embeddings yield no results.
Results from all three bands are merged by their actual distance under the same model and
seed vector, with topic ID as a deterministic tie-break. Only then is neighbor rank converted
to a seed-weighted contribution. A first-ranked result in a sparse band does not automatically
receive the same contribution as the best match in a busy band.

When fewer than 30 positive candidates survive the reader's eligibility checks, preparation
makes one additional archive search per seed, over topics whose last post is older than 365
days. Archive ranking is separate because archive topics never compete with younger topics
for placement. At most six negative seeds use one all-age search each to apply penalties.
The maximum is 54 vector queries per preparation (36 age-band, 12 archive, 6 negative), each
under the two-second statement timeout and existing worker-lease fencing. Cache hits avoid
those queries. These bounds do not establish large-site throughput or recommendation quality.

The strongest contribution from each seed's ranked neighbors becomes candidate relevance.
Neighbor caches are keyed by site, embedding model/strategy, exclusions, retrieval mode,
budgets and topic revision, limited to 60 IDs and expire after an hour. Preparation applies
the reader's current visibility/mutes/dismissals before truncating the saved pool, prioritizes
within-year candidates, and uses age-adjusted relevance within that group. The user's inventory
is capped at 300 candidates. Its database expiry is 14 days after successful preparation, giving
weekly visitors margin to return to personalized results. The one-hour refresh threshold is
independent of retention: a usable pool serves immediately while refresh runs in the background;
feed requests never retrieve vectors. Failed refreshes do not erase or extend the saved pool.
Current eligibility checks apply to retained candidates and their seeds. Expired pools and pools
from another embedding model are not reused; missing or unavailable embeddings use Hot/recent
fallback. Existing pools keep their saved expiry until successful preparation replaces them;
the retention change does not backfill or revive old pools.

## Ranking and pagination

The request combines prepared candidates, 100 Hot topics and 50 topics with the newest last-post
timestamps. Only
lightweight columns are loaded for ranking. Read-state, bounded repeated-exposure penalties,
explicit affinity, freshness and soft diversity affect ordering. Every tenth slot prefers an
available nonsemantic candidate. These are starting heuristics, not calibrated probabilities.

Age is measured from `last_posted_at`, falling back to `created_at`, never `bumped_at`. A
concurrently built partial index on that expression and topic ID supports recent retrieval
without a full topic-table sort; it covers visible, undeleted regular topics. The
entire relevance/Hot/freshness score is multiplied by `0.5 ** (max(age_days - 30, 0) / 90)`.
The first month has no multiplicative age penalty; the existing small additive freshness bonus
still favors newer activity. This changes no read-state policy. Topics older than a year sort
after all younger topics, including during diversity and exploration selection.

Delivery checks eligibility across the whole snapshot before selecting a page. If at least
one page of within-year topics is eligible, archive topics are excluded from all pages.
Otherwise they can backfill after younger topics. Counting the full snapshot prevents page
two from unlocking old topics simply because page one consumed the younger rows. Retained
inventories receive the new age ranking on their next build; snapshots from the previous
ranking version require a fresh visit. Current permission changes are still checked on delivery.

Each fresh visit creates one of at most three user-scoped snapshots. A snapshot contains up to
300 compact topic/source rows, up to 300 positive input candidate IDs for diagnostics, a revision,
and bounded issued-topic/interaction flags. It has
its own 30-minute TTL, independent of the profile's 30-day database expiry. Older tabs may lose their snapshot
when the three-snapshot cap is exceeded and must refresh. Background publication leaves
existing snapshots unchanged; new inventory applies on the next visit or manual refresh.
There is no polling, automatic list replacement, or readiness prompt.

Pagination uses a cursor in the immutable ranked sequence. Core Guardian/mute restrictions and
plugin public-topic/exclusion rules are applied to an ID-only eligibility query; the selected
page alone is hydrated through the same guarded relation. Apply eligibility directly to the
relation, not a redundant topics-to-topics semi-join. Check visibility again during hydration.
No per-row events or session rows are inserted into SQL.

## Exposure, controls, and diagnostics

The browser observes native list rows only on the personalized route. A row must remain at
least half visible for a second in an active document. Batched reports are accepted only for
rows actually issued in one of the user's live snapshots. Atomic bit flags deduplicate exposure
and open independently. Neither is positive interest evidence; actual core reading is.

A separate, capped history retains at most 200 exposed/opened topics for seven days. Exposure
penalties saturate at five and an open resets the repeat penalty. Exposure history is not an
exhaustive ledger; losing old entries is acceptable.

Daily Redis counters aggregate visits/served/exposed/opened. HyperLogLog estimates visitors;
there are no user event rows behind the admin dashboard. Separate counters measure fresh
first-page visits with an eligible positive personalized candidate in the input pool before ranking truncation,
and delivered first-page topics with positive personalized contribution out of all first-page
topics. Delivery visibility, mutes, and dismissals apply before counting. Semantic/Hot overlaps
count as personalized contribution. Pagination cannot add to these counters, and their visit
denominator starts alongside measurement rather than reusing older snapshot counts. Aggregate keys expire after 30 days.

Fresh first pages also record four disjoint last-post age counts (0–30, 31–180, 181–365,
and over 365 days) and a separate freshness-measured visit count. Successful preparations
record total preparations and whether an archive search was attempted; this is not a count
of archive delivery or proof the search found matches. The new counters use the same durable
checkpoint mechanism and start at rollout. The admin JSON includes the last cached site
activity distribution (or its timeout status), without triggering a population scan on request.

Every 15 minutes, a scheduled job checkpoints counters into `personalized_feed_daily_metrics`,
one row per UTC day retained for 90 days. Each Redis counter hash has a generation. A flush locks
the day's database row before reading Redis, adds only the increase since that generation's
checkpoint, and commits totals and checkpoint together. Redis counters are never reset by a
flush. Repeating or overlapping flushes cannot replay saved increments; a recreated Redis hash
starts a new generation whose increments add to the retained totals. Surviving older counter
hashes are treated as a legacy generation so deployment can preserve their remaining history.

The admin summary combines saved totals and unflushed increments for seven UTC dates. Unique
visitors remain the union of the live Redis HyperLogLog keys, not a sum of daily estimates.
Data Explorer can query daily totals, flush times and current prepared pools. There is no
durable user-level event history or feed-to-reading attribution. Unflushed counters and visitor
estimates can be lost with Redis; retaining aggregates does not make collection exhaustive.

Explicit dismissal, evidence exclusion and affinity remain durable SQL feedback. Opt-out and
first activation serialize against the user's row. Feedback invalidates snapshots and fences
in-flight preparation while preserving usable inventory. New builds remove positive and negative
influence from dismissed, excluded, or ineligible seeds; penalty provenance is bounded per candidate.
Opt-out clears inventory, snapshots, buffered activity, and inferred evidence. Queued/in-flight work cannot publish across a preference revision, opt-out,
cache eviction/recreation, or worker lease loss. User deletion removes explicit feedback,
the prepared database record and transient user state. Site-wide aggregate daily totals remain.
No new feature settings are introduced.

## Failure and scope boundaries

Redis buffers and snapshots are disposable; their loss does not erase the saved profile or
recommendation pool. Missing/expired inventory serves Hot/recent; missing snapshots require
refreshing. Snapshot/source attribution and aggregate diagnostics are best effort. Redis remains
part of Discourse's infrastructure; the database split does not support operating through a
Redis outage.

On upgrade, `pf:v4` user profiles and pools are not imported into the database. They expire
naturally while the new state rebuilds on feed use. Old snapshot tokens require a fresh visit.
Explicit choices survive unchanged. Metrics retain their existing key namespace so remaining
aggregate history can be checkpointed. No data migration enumerates Redis users or creates
application rows on a fresh install.

Public-topic recommendations only. Detailed sampled experiments, secured-category retrieval,
more diverse seed selection and a supported replacement for the core timing prepend remain
separate release work. See the roadmap and performance notes.
