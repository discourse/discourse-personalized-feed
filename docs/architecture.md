# Bounded, activity-seeded topic feed

## Native list and instance isolation

`TopicQuery#list_personalized` produces a normal `TopicList`; the core discovery UI renders it.
Homepage selection is optional placement of that list. Existing Discourse AI topic embeddings
supply symmetric semantic retrieval. No training, cross-site behavioral data, or LLM labeling
is required. All Redis commands, including Lua keys and HyperLogLog commands, use the site's
Discourse Redis namespace.

## Collection and profile

After core `PostTiming.process_timings`, the plugin's narrow, failure-isolated prepend checks
feature/group access and submits a reading increment. Core's normal timing and read-state
updates are unchanged. The access check can use core's memoized group membership; the buffer
operation itself is one Redis script, with no SQL and no job scheduling.

A user must have visited the feed in the past 24 hours. The script cannot create or reactivate
state. It accepts at most 60 seconds per callback, caps a pending topic at five minutes, and
retains at most 64 recently updated topics. Pending IDs are tentative evidence: eligibility,
privacy and explicit exclusions are checked before profile inclusion. The buffer is lossy by
design under heavy activity and has its own 24-hour expiry.

At preparation time, up to 48 existing weighted evidence topics decay with a 14-day half-life.
Coalesced reading contributes capped/logarithmic strength. A fresh profile bootstraps once from
up to 100 recently visited core topic-user records with meaningful cumulative reading. That is
approximate historical evidence, not a claim that cumulative time was spent on the last visit.
At most 300 like/reply actions are read in the time interval since the last successful activity
scan (or 30 days for bootstrap). Very busy intervals intentionally favor the most recent 300.
Explicit more-like-this is an independent input; exclusion/dismissal wins over positive seeds.
Eligibility filtering and ranking reduce the result to 48 stored topics; the strongest 12 seed
semantic retrieval. No named interests or single averaged user vector are necessary.

A successful publication subtracts only the buffered increments it consumed. New reading
arriving during retrieval remains pending. Failures leave the buffer intact for a later attempt.

## Background preparation and budgets

Only feed requests and explicit controls request preparation; ordinary reading never does.
Requests coalesce for 15 minutes while a job is queued. Preparation requests and successful publications have a five-minute
minimum interval, including across feedback changes. Explicit dismissal still takes effect
immediately; semantic preference changes may wait for this preparation interval.

Owner-token leases permit one running preparation per user and two per site, with a 120-second
lease. Queries check ownership during retrieval, and publication is fenced against expired or
replaced leases. Two-second statement timeouts constrain individual vector searches. Capacity
contention leaves the fallback usable; a later feed request retries rather than generating an
unbounded chain of delayed jobs. Failures have no automatic Sidekiq retry chain; a later
feed request can retry after the same request floor. Stale, disabled, or inactive jobs do no semantic work.

The strongest contribution from each seed's ranked neighbors becomes candidate relevance.
At most six explicit negative seeds add penalties. Neighbor caches are keyed by site, embedding
model/strategy and topic revision, limited to 60 IDs and expire after an hour. The user's inventory
is capped at 300 candidates, stored separately with a one-hour TTL.

## Ranking and pagination

The request combines prepared candidates, 100 Hot topics and 50 recently bumped topics. Only
lightweight columns are loaded for ranking. Read-state, bounded repeated-exposure penalties,
explicit affinity, freshness and soft diversity affect ordering. Every tenth slot prefers an
available nonsemantic candidate. These are starting heuristics, not calibrated probabilities.

Each fresh visit creates one of at most three user-scoped snapshots. A snapshot contains up to
300 compact topic/source rows, a revision, and bounded issued-topic/interaction flags. It has
its own 30-minute TTL, independent of the profile's 30-day TTL. Older tabs may lose their snapshot
when the three-snapshot cap is exceeded and must refresh.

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
there are no user event rows behind the admin dashboard. Aggregate keys expire after 30 days.
There is no SQL retention sweep or full-event-table dashboard scan.

Explicit dismissal, evidence exclusion and affinity remain durable SQL feedback. Opt-out and
first activation serialize against the user's row; atomic revision changes clear/invalidate
derived state. Queued/in-flight work cannot publish across a preference revision, opt-out,
cache eviction/recreation, or worker lease loss. User deletion removes explicit feedback and
all current bounded state. No new feature settings are introduced.

## Failure and scope boundaries

Caches are disposable, not a requirement to retain exhaustive personal history. Missing
inventory serves Hot/recent; missing snapshots require refreshing. Snapshot/source attribution
and aggregate diagnostics are best effort. Redis is still part of Discourse's infrastructure,
not a claim that this implementation can operate through a Redis outage.

Public-topic recommendations only. Detailed sampled experiments, secured-category retrieval,
more diverse seed selection and a supported replacement for the core timing prepend remain
separate release work. See the roadmap and performance notes.
