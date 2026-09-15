# Activity-seeded topic feed

## Contract

For you is a standard Discourse `TopicList`, produced through `TopicQuery#list_personalized` and
`ListController#personalized`. Core discovery components render it. Homepage selection is an
optional placement of the same list. No parallel card renderer or reading tracker is introduced.

The recommendation algorithm is shared code, but every site's data, caches, and user adaptation
are isolated by Discourse's database/cache infrastructure. There is no collaborative model and
no training requirement. Semantic retrieval reuses the selected embedding model and strategy.

## Evidence, not named interests

`Activity::RecordReading` records dated user/topic reading increments after core
`PostTiming.process_timings` completes. The narrow prepend exists because the inspected core
version has no reading-completed event there. It delegates all core behavior and treats plugin
capture failures as nonfatal. Batches are capped at 60 seconds, daily topic contributions at
five minutes, and retained for 30 days.

`Activity::Seeds` selects at most 12 topics using:

- Dated reading aggregates, decaying with a 14-day half-life and capped/logarithmic strength.
- A modest historical bootstrap from the most recently visited 100 topic-user records with
  meaningful cumulative reading. This is approximate historical evidence, **not** a claim that
  the cumulative time was spent recently.
- At most 300 recent like/reply actions. Likes have more influence; a reply is not endorsement.
- Explicit more-like-this feedback.

Excluded evidence and hidden topics cannot become positive seeds. Everything is restricted to
currently eligible public content. Topic views and feed exposures are not positive evidence.

Seeds are unlabeled topics, not a single averaged user vector or an administrator-approved
catalog. More sophisticated diversity among seeds can be added after inspecting real retrieval.

## Background retrieval

Reading and feed visits debounce `Jobs::PersonalizedFeedPrepare`. Explicit feedback advances a
user revision so it can schedule a new job without waiting on a previous revision's debounce.
Jobs retrieve symmetric topic neighbors from the existing Discourse AI schema; no new vectors
are generated. An absent seed embedding produces no semantic candidates.

Each seed retrieves at most 60 neighbors, cached per site/model/strategy/topic revision for an
hour. Candidate contribution is seed weight discounted by neighbor rank. Keep the strongest
positive contribution, not the sum of every correlated seed. Up to six explicit negative seeds
supply bounded neighbor penalties. Prepared user inventory is capped at 300 rows and cached for
an hour; active requests request refresh after five minutes.

Opt-out/feedback and inventory publication synchronize on the user's database row and revision.
A preparation already running cannot publish into a newly opted-out or changed profile.

## Request ranking

Read cached inventory, the top 100 eligible Hot topics, and 50 recently bumped topics.
Combine semantic contribution, normalized Hot score, and freshness. Apply a strong discount to
fully read topics, recovering when their highest post number advances. Apply a bounded penalty
to repeated **exposed but unopened** recommendations over seven days. Explicit less-like-this
penalizes related candidates; dismissal is a hard exclusion.

A greedy category diversity rule discourages more than two of the preceding four rows sharing
a category, relaxing when inventory is exhausted. Every tenth slot prefers a nonsemantic item.
These are initial heuristics, not learned/calibrated relevance probabilities.

No embeddings, remote inference, or activity-history scan occurs in the list request.
The preferences inspector does inspect a bounded recent history when explicitly opened.

## Stable list delivery

A first-page request creates a random, user-scoped 30-minute snapshot and records a feed visit,
including for empty lists. Pagination carries that snapshot and a cursor in its immutable ranked
sequence. Visibility, global exclusions, dismissal, and core mute filtering happen before
filling each page. The cursor advances past filtered rows, preventing gaps from consuming the
whole page and preventing previous-page repeats when permissions change.

Expired/invalidated snapshots return 404 rather than silently splicing in a different ranking.
The user can reload the feed. Preference changes explicitly refresh the first page.

## Exposure and feedback

`personalized_feed_events` contains one issued row per user/snapshot/topic, with source, ranking
version and position. Issuance is not exposure. The browser observes the native topic-list row;
at least half must remain visible for one second while the document is visible. Events are
batched, deduplicated and attributed only to recent server-issued rows belonging to that user.
Click and middle-click topic opens are tracked separately. Delivery is best effort; metrics are
not billing-grade and browser reports cannot prove attention.

Reading anywhere on the site supplies evidence independently of feed attribution. Merely
opening a recommendation is measured, but does not independently strengthen a seed in this
version; the subsequent core reading signal does.

`personalized_feed_feedback` stores dismissal, evidence exclusion, and affinity independently.
Explicit preferences do not get overwritten by inference. The API also supports resetting an
affinity to automatic. User deletion removes plugin evidence, feedback, events and sessions.
Raw events/sessions and dated reading aggregates are pruned after 30 days, even when serving is
disabled. Redis snapshots expire naturally; user revisions make old snapshots unreachable after
preference changes.

## Boundaries

Public communities only. This plugin never requests new embedding inference; provider behavior
for generating existing embeddings remains the responsibility of Discourse AI configuration.
Private-topic recommendations, globally trained collaborative filtering, LLM interest labels,
and category/tag-derived interest catalogs are not part of this implementation.
