# Personalized feed architecture

## Goal and acceptance criteria

The vertical slice is complete when a signed-in user can:

1. Open `/personalized` from Discourse navigation and see a standard Discourse topic list.
2. See a deduplicated mixture of generally Hot topics and topics relevant to their inferred
   interests.
3. See a plain-language explanation for every recommendation.
4. Choose more, less, always show, hide, or automatic for an interest.
5. Reload the page and observe that the saved preference still affects ranking.
6. Run interest inference again without losing the explicit preference.

The plugin must also demonstrate scheduled candidate refresh and active-user inference, use real
Discourse activity, pass focused server and frontend tests, lint cleanly, and work in a rendered
local browser session.

An administrator can separately:

1. Run community analysis and see a bounded draft list.
2. Inspect the topics and activity evidence behind every draft.
3. Approve, rename, merge, reject, pause, resume, or delete interests.
4. Configure Staff/group promotion without representing a role as a user interest.
5. Exclude categories and tags from discovery and every feed input.

## Governance model

Discovery is advisory. It never activates an interest, creates an editorial source, or invents an
open-ended label. It ranks existing category and tag names using eligible topic activity, distinct
authors, coverage, stability across the analysis window, and topic-list overlap. One run returns
at most `personalized_feed_discovery_proposal_limit` drafts, and the active catalog is capped by
`personalized_feed_max_interests`.

Rejected sources remain recorded so a later analysis does not silently recreate them. Merging a
draft adds its query as a durable term on an existing interest. This lets candidate refresh use
both concepts without adding another user-facing interest.

The category/tag approach is intentionally conservative and explainable. A future clustering or
LLM labeler may propose less obvious subjects, but it must preserve the same bounded draft and
administrator-review contract.

## Data model

- `personalized_feed_interests` is the administrator-approved semantic catalog. An interest is
  active or paused.
- `personalized_feed_interest_terms` preserves additional semantic queries introduced by merges.
- `personalized_feed_interest_proposals` and its topic evidence table store discovery drafts,
  metrics, representative topics, and final review state.
- `personalized_feed_editorial_sources` stores independently weighted Staff/group promotion rules;
  its candidate table is separate from semantic candidates.
- `personalized_feed_user_interests` stores inferred weights from 0 through 100. Jobs own this
  value.
- `personalized_feed_user_interest_overrides` stores the user's independent preference. Jobs never
  update this table.
- `personalized_feed_topic_candidates` is the request-time cache. It records semantic relevance,
  normalized Hot relevance, the combined candidate score, the cache generation time, and an
  `active` flag. Only active rows are served; inactive rows are retained for the activity
  lookback window so inference stays stable as the served set churns.
- `personalized_feed_impressions` records each topic served on the feed and whether the user
  opened it, for the admin quality dashboard. Rows are pruned after
  `personalized_feed_impression_retention_days`.

## Candidate generation

Approved semantic interests use Discourse AI's selected topic embedding model when embeddings are
enabled. The primary query and merged terms are each embedded as asymmetric queries, then searched
against existing full-topic embeddings. When embeddings are unavailable, deterministic title and
tag matching keeps the POC usable and makes the degraded behavior visible. Keyword matches receive
a fixed semantic score comparable to a strong embedding similarity, so interests refreshed by
different modes rank on the same scale.

Staff editorial candidates are public topics created by an administrator or moderator. Group
candidates are public topics created by members of the configured group. Role lists are ordered by
Hot score and contribute using the administrator-selected source weight.

All caches and the Hot pool exclude personal messages, deleted or invisible topics, category
definition topics, read-restricted categories, and administrator-excluded categories or tags.
Request-time eligibility and Guardian visibility are checked again for the current user.

Within one semantic interest, candidate relevance is:

`candidate = 0.75 * semantic_or_role_relevance + 0.25 * normalized_hot`

The scheduled refresh is bounded by `personalized_feed_candidate_limit` for each enabled interest.

## Interest inference

Inference uses activity within `personalized_feed_activity_lookback_days`:

- topic view: 1 signal point
- like: 3 signal points
- reply: 4 signal points

An activity signal contributes to every interest whose cache contains that topic — active or
retained-inactive — multiplied by the cached candidate score. Scores are normalized to 0 through
100 for each user, then multiplied by a confidence factor: matched signal points divided by
`Infer::FULL_CONFIDENCE_POINTS`, capped at 1. A user with only a handful of matched views gets
proportionally small weights, so sparse activity cannot dominate their feed. Editorial-source
weights are site-level inputs and are never written to a user's interest profile.

Only users in `personalized_feed_allowed_groups` are inferred. Users who opted out of
personalization are skipped entirely and their inferred rows are deleted at opt-out time.

## User controls

Overrides do not rewrite inferred weights:

| Preference | Effective behavior |
| --- | --- |
| Automatic | Use the inferred weight |
| More | Add 25, capped at 100 |
| Less | Subtract 25, floored at 0 |
| Always show | Use 100 |
| Hide | Use 0 |

This separation is what prevents scheduled inference from undoing a user's choice.

## Feed ranking

The request path reads only the current user's interest rows, their overrides, cached candidate
rows, and core Hot scores. For each visible topic:

`personalized = max(effective_interest_weight / 100 * candidate_score)`

`feed = hot_blend * normalized_hot + (1 - hot_blend) * personalized`

The Hot candidate pool is included independently, so popular topics outside known interests can
still appear. Topics are deduplicated and ordered by feed score, then Hot score, then recency.
Each result reports whether Hot, one or more interests, an editorial source, or a combination
affected its position.

## Delivery

The feed is a standard Discourse topic list rather than a bespoke page. Ranking produces an
ordered list of topic ids with per-topic reasons; `TopicQuery#list_personalized` pages over that
list, re-applies Guardian visibility and eligibility through `TopicQuery`, and returns a normal
`TopicList`. A `ListController#personalized` action serves `/personalized` with the standard
topic-list contract (`TopicListSerializer`, `more_topics_url` pagination, crawler HTML), and the
per-topic reasons ride along as a `personalized_reasons` attribute on each topic list item.

The frontend reuses the core discovery components, so read tracking, unread badges, keyboard
shortcuts, and theme customizations work unchanged. Reasons render as chips after each topic
title. Interest preference controls live in a modal on the feed page, backed by a small
interests endpoint that reports inferred and effective weights.

## Rollout, instrumentation, and opt-out

- `personalized_feed_allowed_groups` gates the feed, the preference endpoints, navigation
  links, and interest inference. It is the staged-rollout mechanism and defaults to staff.
- Every served feed page records impressions; a click endpoint attributes topic opens to a
  recent impression within a 24-hour window. The plugin admin page shows a 30-day quality
  summary (topics served, opened, click-through rate, distinct users) built from these rows.
- A user can turn personalization off in the feed's interests modal. Opting out deletes their
  inferred interest rows immediately, stops future inference, and serves them the
  non-personalized blend (Hot plus editorial sources). Explicit interest overrides are the
  user's own choices and survive an opt-out.
- Destroying a user deletes their inferred interests, overrides, and impressions.

## Privacy and security

- The feed and override endpoints require an authenticated user in the allowed groups.
- Candidate caches contain public topics only.
- Excluded categories and tags are applied to discovery, semantic caches, editorial caches, Hot,
  and final delivery.
- `TopicQuery` applies current Guardian category, mute, visibility, and topic-list rules before a
  cached topic is returned.
- A user can read and mutate only their own inferred interests and overrides.
- Only administrators can run discovery or manage proposals, interests, and editorial sources.
- Explanations expose the user's own weights, not another user's activity.

## Performance boundaries

- Expensive embedding and role searches run outside web requests.
- Every interest refresh and feed request has a configurable hard result limit.
- A feed request loads at most the feed size in cached candidates per interest and per editorial
  source, so request cost does not grow with the cache limits.
- Active-user inference runs in bounded batches and uses indexed user/time and candidate/topic
  lookups.
- The request path performs no embedding inference and does not scan `topic_views` or
  `user_actions`.
- Interest query embeddings are cached for a week, so scheduled refreshes do not re-run remote
  inference for an unchanged catalog.
- Community analysis runs as a background job; the admin request only enqueues it.
- This POC uses database cache rows for inspectability. A production rollout should measure cache
  volume, refresh duration, feed query latency, and ranking quality before increasing limits.

See [roadmap.md](roadmap.md) for the launch phases and the remaining pre-GA work.
