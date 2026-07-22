# Personalized feed architecture

## Goal and acceptance criteria

The vertical slice is complete when a signed-in user can:

1. Open `/personalized` from Discourse navigation.
2. See a deduplicated mixture of generally Hot topics and topics relevant to their inferred
   interests.
3. See a plain-language explanation for every recommendation.
4. Choose more, less, always show, hide, or automatic for an interest.
5. Reload the page and observe that the saved preference still affects ranking.
6. Run interest inference again without losing the explicit preference.

The plugin must also demonstrate scheduled candidate refresh and active-user inference, use real
Discourse activity, pass focused server and frontend tests, lint cleanly, and work in a rendered
local browser session.

## Data model

- `personalized_feed_interests` is the predefined catalog. An interest is semantic, staff, or
  group based. The initial fixtures are `iphone`, `staff`, and `star`.
- `personalized_feed_user_interests` stores inferred weights from 0 through 100. Jobs own this
  value.
- `personalized_feed_user_interest_overrides` stores the user's independent preference. Jobs never
  update this table.
- `personalized_feed_topic_candidates` is the request-time cache. It records semantic relevance,
  normalized Hot relevance, the combined candidate score, and the cache generation time.

## Candidate generation

Semantic interests use Discourse AI's selected topic embedding model when embeddings are enabled.
The interest name is embedded as an asymmetric query, then searched against existing full-topic
embeddings. When embeddings are unavailable, a deterministic title and tag match keeps the POC
usable and makes the degraded behavior visible.

Staff candidates are public topics created by an administrator or moderator. Group candidates are
public topics created by members of the configured group; the initial `star` interest uses the
`star` group. Role lists are ordered by Hot score.

All caches exclude personal messages, deleted or invisible topics, category definition topics,
and read-restricted categories. Request-time visibility is checked again for the current user.

Within one interest, candidate relevance is:

`candidate = 0.75 * semantic_or_role_relevance + 0.25 * normalized_hot`

The scheduled refresh is bounded by `personalized_feed_candidate_limit` for each enabled interest.

## Interest inference

Inference uses activity within `personalized_feed_activity_lookback_days`:

- topic view: 1 signal point
- like: 3 signal points
- reply: 4 signal points

An activity signal contributes to every interest whose cache contains that topic, multiplied by
the cached candidate score. Scores are normalized to 0 through 100 for each user. Every active user
also receives the configured Staff base weight as the transparent role-specific example.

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
Each result reports whether Hot, one or more interests, or both affected its position.

## Privacy and security

- The feed and override endpoints require an authenticated user.
- Candidate caches contain public topics only.
- `TopicQuery` applies current Guardian category, mute, visibility, and topic-list rules before a
  cached topic is returned.
- A user can read and mutate only their own inferred interests and overrides.
- Explanations expose the user's own weights, not another user's activity.

## Performance boundaries

- Expensive embedding and role searches run outside web requests.
- Every interest refresh and feed request has a configurable hard result limit.
- Active-user inference runs in bounded batches and uses indexed user/time and candidate/topic
  lookups.
- The request path performs no embedding inference and does not scan `topic_views` or
  `user_actions`.
- This POC uses database cache rows for inspectability. A production rollout should measure cache
  volume, refresh duration, feed query latency, and ranking quality before increasing limits.
