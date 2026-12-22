# Collaborative filtering for the Discourse personalized feed

> Historical design notes. The current [unified ranker](unified-ranking.md) incorporates
> this graph alongside other signals. The method-selection proposals below are superseded.

Research assessment, October 30, 2026. Source inspection refers to plugin revision
`de2f230`; recommendations below are proposals, not measured ranking improvements.

Likes overlap deserves a serious prototype as an alternative candidate source to
text similarity. The strongest reason is that shared taste can reveal relationships
between discussions that are not semantically similar. Replacement should depend on
the availability of fresh, useful recommendations across the intended audience, not
the elegance of the algorithm or total database size.

The [For You infrastructure article](https://atproto.com/blog/serving-the-for-you-feed)
describes a simple graph approach, but its deployment has a 419 GB interaction
database covering 90 days, about 72,000 daily users, and A/B instrumentation. It is
evidence of operational feasibility, not a comparison against embeddings or a
demonstration on sparse communities.

## Why this could improve Discourse discovery

Content similarity answers which discussions resemble a reader's previous topics.
Collaborative evidence answers which other discussions interested people with
overlapping interests. The latter can capture local taste, useful answers, style,
and relationships across categories. In a narrow support forum, semantic similarity
may repeatedly retrieve similar problem reports rather than worthwhile new reading.
Co-likes could distinguish these, although popularity and social relationships can
also distort them.

A collaborative implementation could remove the Discourse AI embedding prerequisite
for personalization. This is a distribution and operational advantage even if ranking
quality merely matches the existing approach. The present semantic lookup reuses
stored vectors; it does not invoke an embedding model for each feed request
(`app/services/personalized_feed/semantic/neighbors.rb:25`).

Simple methods deserve a fair comparison. [Ferrari Dacrema et al.](https://arxiv.org/abs/1907.06902)
found that simple nearest-neighbor and graph baselines often outperformed the neural
recommenders they could reproduce. That result does not establish superiority over
modern text embeddings for Discourse.

## A suitable first challenger

The current feed already derives seed topics from reading, likes, replies, and
explicit feedback (`app/services/personalized_feed/activity/seeds.rb`). Its semantic
lookup supplies candidates to background preparation; Hot/recent candidates,
freshness, read/exposure penalties, diversity, and delivery eligibility are separate
parts of the pipeline (`feed/prepare.rb`, `feed/build.rb`, and
`lib/personalized_feed/topic_query_extension.rb`).

Keep that pipeline and compare replacing semantic neighbors with topic neighbors
derived from co-likes:

1. Identify topics in which the target reader showed interest.
2. Find people who liked posts in those topics.
3. Find other topics containing posts those people liked.
4. Weight repeated, distinctive connections more than incidental overlap.
5. Apply the existing eligibility, freshness, and presentation rules.

This is an item-based collaborative alternative to explicitly selecting similar
users. [Sarwar et al.](https://ra.ethz.ch/cdstore/www10/papers/519/sdm2.html) describe
the underlying item-based formulation. Different normalizations and truncations
mean item-based and user-based variants need not produce identical rankings.

The target reader need not click Like: their read-derived seeds can enter a graph
learned from other users' likes. This preserves a path for lurkers, provided their
seed topics have useful collaborative connections. Reading is weaker evidence than
an explicit preference; increased interaction counts indicate varying confidence,
not interchangeable endorsements. See [Hu, Koren, and Volinsky](https://yifanhu.net/PUB/cf.pdf).

A first prototype should use a small set of explainable rules:

- Deduplicate each user's likes within a topic. Ten liked replies must not count as
  ten independent topic preferences.
- Reduce the influence of ubiquitous announcements and users who like almost
  everything. Popularity normalization and per-user contribution bounds address
  different sources of distortion.
- Shrink scores supported by very few people or overlaps. Rare overlap alone is
  not proof of shared taste.
- Bound seed histories, co-likers, and per-user candidate contributions; avoid
  unbounded pairwise joins over all historical interactions.
- Restrict evidence as well as output to the intended public-content scope, exclude
  deleted/hidden posts, and preserve feedback semantics.
- Preserve a route for new discussions and diversify supporting seeds as well as
  categories. A graph can reproduce a narrow interest repeatedly.

The current inventory validity check is tied to the embedding model key
(`feed/prepare.rb:31`). A provider replacement therefore needs explicit source and
version metadata, truthful explanations, and defined “more/less like this” behavior;
it is not a literal one-method substitution.

## Discourse specific limits

**Likes belong to posts while recommendations belong to topics.** A liked reply may
be a correction, joke, or opposing argument. Topic-level overlap indicates possible
interest, not agreement. Same-post overlap is more precise but sparser. Measure both
definitions before treating either as settled; start with topic-level deduplication
for the item-based challenger and retain post IDs for inspection.

**Freshness reduces the usable graph.** Established users can share many historical
likes yet provide few recent recommendations. Old interests can still identify
useful neighbors, so the history used to establish affinity and the age allowed for
recommended discussions should be separate policies. A recent like on an abandoned
thread is not evidence of recent discussion activity.

**Brand-new topics have no collaborative evidence.** Embeddings can connect a new
topic to existing interests before it receives a like. Hot/recent or category/tag
exploration can provide a non-embedding alternative, but a likes-only source cannot
discover zero-like candidates on its own.

**Community structure matters more than a universal user-count threshold.** A small
recurring community may have useful overlap; a large one-off support community may
not. A feed serving only habitual likers could look strong on their outcomes while
providing little personalization to the intended readership.

The creator's later [rebalancing post](https://blog.foryou.club/3mt4pirfqpk2a) describes
continued problems with reactivity and diversity and a seed-diversification change.
Their [older-likes experiment](https://blog.foryou.club/3mleuhpjz622h) used 27 days of
A/B testing. Simplicity does not eliminate product choices or the need for evidence.

## Evaluation with limited data and testing opportunities

Start with a bounded Data Explorer coverage report on a consenting real community,
using dated, distinct user-topic likes and public eligible topics. Report the share
of recent readers with useful seeds, supported connections, and enough recent
eligible candidates. Inspect candidate age, overlap with Hot, concentration in a
few prolific users, and coverage by user-history cohort. For read-derived seeds,
measure whether read topics have co-like neighbors. These are feasibility measures,
not relevance scores.

Compare the current semantic feed, a collaborative challenger, and a simple
recent/popular-in-preferred-categories baseline. Hold filtering and presentation
constant when isolating retrieval differences. Inspect the actual first page and
its supporting evidence with willing readers, including occasional readers and
people who rarely like posts. Blinded list comparisons can uncover useful patterns
without claiming an engagement lift.

Use several global chronological cutoffs for a small historical benchmark. Freeze
everyone's interaction graph and candidate features at each cutoff, then measure
which subsequently liked topics were retrieved and ranked well. Do not allow
future likes, topic edits, embeddings of later replies, or later popularity into
the inputs. Reconstruct historical eligibility where possible and disclose remaining
approximations. [Ji et al.](https://arxiv.org/abs/2010.11060) show that ignoring the
global timeline can change the ordering of competing recommenders.

Evaluate against all eligible topics when feasible, or the actual production
retrieval process. Small arbitrary negative samples can reverse model comparisons;
see [Krichene and Rendle](https://research.google/pubs/on-sampled-metrics-for-item-recommendation/).
Report coverage and ranking separately, retain cold-start users in population
totals, and reserve later periods from tuning. A tiny difference with few users is
inconclusive.

Historical reads cannot be reconstructed faithfully from current cumulative reading
totals. Core's dated likes provide a better starting substrate. A like-only replay
can compare sources under matched seeds, but cannot fully evaluate the present
read-driven experience. Existing plugin daily aggregate metrics also cannot provide
per-impression causal attribution; a prospective shadow comparison would be needed
for fuller current-state coverage and outcome diagnostics.

Future likes remain biased by what existing navigation exposed. Missing likes are
not dislikes. Offline performance can reject poor designs and justify a pilot; it
cannot prove better discovery or retention. Synthetic data is useful for arithmetic,
bounds, sparse fallbacks, and performance shape, but not real recommendation quality.

## Decision

Prioritize a small collaborative candidate prototype and coverage audit over further
speculative tuning of semantic weights. Do not automatically commit to maintaining
both systems. If collaborative recommendations have broad fresh coverage and useful
lists, a collaborative feed with Hot/recent exploration is a credible simpler
product. If coverage is localized, optional collaborative contribution or continued
semantic retrieval may be justified. If it mostly reproduces Hot or serves only a
small clique, do not add it solely because the mechanism is appealing.

No real-community ranking comparison or production load test accompanies this
assessment. The unresolved decision input is usable collaborative coverage and
quality on representative Discourse communities.

## First visit preparation if Hot is removed

The proposed rollout uses an empty-by-default collaborative group setting within
the existing feed-access groups. Removing the Hot candidate pool and score boost
is a separate proposed follow-up. A popular topic may still qualify through personal
relevance; removal does not mean excluding every topic that also appears in Hot.

Current preparation starts with feed use. An established user's first feed visit
can bootstrap interests from existing Core reading and action records, but the
first response is built before background preparation completes. Its snapshot does
not automatically change when the job finishes. A genuinely new user without
history has a separate lack-of-evidence problem that precomputation cannot solve.

Prefer throttled preparation for eligible users showing recent site
activity over a sweep of all eligible accounts. Give actual feed requests priority
over speculative preparation; cap dispatch and concurrency and use bounded retries
when capacity is unavailable. Normal authenticated activity covers returning users
with persistent sessions better than a login-only trigger. Preparation should not
create feed snapshots or exposures before a feed visit.

If no inventory is ready at first visit, present an explicit preparation state with
a bounded wait and a retry/navigation path; refresh the initial list when ready
without disrupting an already-read or paginated list. Do not promise an instant
result without measuring queue delay and preparation time. Distinguish pending work,
failure, and successfully prepared inventory with insufficient relevant candidates.
For no-history users, choosing interests/categories or browsing first is a more
honest starting point than presenting a generic list as personalized.

Prepared pools already live in PostgreSQL (up to 300 candidates, retained 14 days),
alongside bounded interest profiles. Redis holds temporary reading buffers,
snapshots, exposures, coordination and shared caches. Broader preparation increases
database work and writes, queue load, and cache use; moving state to PostgreSQL does
not establish capacity. Cache bounded co-like neighbors by seed topic where useful
rather than duplicating a whole interaction graph for each user. Validate cold
preparation time, queue contention, storage growth and usable-result coverage before
expanding speculative warming.
