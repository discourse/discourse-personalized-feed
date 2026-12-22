# One ranked list for a Discourse community

A member should be able to find a discussion worth reading, see why it appeared and change
the next list. The recommendation engine has **one profile, one pool and one final order**.
Embeddings, shared likes, tags and categories are evidence about the same topic. A discussion
that has just arrived may have only one of those signals.

## How research informed this design

- Separate expensive **candidate retrieval** from **ranking at the time of the visit**.
  [Covington, Adams and Sargin](https://research.google/pubs/deep-neural-networks-for-youtube-recommendations/)
  describe this split at very different scale. Discourse already has useful per-site data.
  This implementation needs neither a training pipeline nor an inference service.
- Give implicit actions different confidence and treat missing activity as unknown.
  [Hu, Koren and Volinsky](https://yifanhu.net/PUB/cf.pdf) motivate the distinction between
  evidence and preference. Time spent in a support incident can mean frustration. Cap it,
  let it decay and let the member remove its influence.
- Use the order of results from each retrieval source. A distance in an embedding space,
  the strength of a co-like edge and a tag match have unrelated units.
  [Cormack, Clarke and Büttcher](https://cormack.uwaterloo.ca/cormack/cormacksigir09-rrf.pdf)
  introduced reciprocal rank fusion. We adapt it with seed weights, bounded support and
  a shorter decay for these lists. [Bruch, Gai and Ingber](https://arxiv.org/abs/2210.11934)
  found substantial sensitivity to the rank constant and good results from learned
  score combinations in hybrid search. Compare calibrated combinations once a site has
  appropriate labels. The papers do not validate our weights.
- Model activity alongside subject affinity. [Lan and colleagues](https://arxiv.org/abs/1806.08468)
  studied time-dependent posting and participation history in course discussions.
  Their prediction target includes returning to a thread. We keep continuations and
  unseen recommendations separate in the report and only count the latter as discoveries.
- Penalize adjacent repetition gently. [Carbonell and Goldstein](https://www.cs.cmu.edu/afs/cs/Web/People/jgc/publication/MMR_DiversityBased_Reranking_SIGIR_1998.pdf)
  motivate trading relevance against redundancy. [Steck](https://doi.org/10.1145/3240323.3240372)
  describes how smaller interests can disappear from a list.
  [Abdollahpouri and colleagues](https://arxiv.org/abs/2007.12230) discuss the effect of
  popularity bias on different readers and suppliers. We use cheap category, seed and
  author checks in a short window. This is a heuristic, with no pairwise embedding calls.
- Make the strongest surviving reason visible and correctable. See
  [Herlocker, Konstan and Riedl](https://files.grouplens.org/papers/explain-CSCW.pdf)
  on explanations. A shared-like reason never names another member.
- Measure opens and sustained reading separately. [Wu and colleagues](https://ijcai.org/proceedings/2020/418)
  distinguish click preference from reading satisfaction. The 30-second threshold here is
  a pilot proxy. It can miss useful short answers and count struggle as success.
  Position affects the chance of a click, as discussed by [Joachims and colleagues](https://arxiv.org/abs/1608.04468).
  Track first-page position bands. Avoid learning directly from raw click totals.

## From activity to a pool

1. **Profile.** Keep up to 48 public topic scores. Bootstrap once from at most 100 recent
   topic visits with at least 10 seconds recorded. Use the larger of buffered activity and
   decayed bootstrap time (one minute reaches the bootstrap cap of 1). Add
   `log(1 + buffered_ms / 30000)` on subsequent batches. Scan at most 300 likes and replies
   since the previous watermark, initially 30 days. A like contributes 2 and a reply 0.5.
   Earlier scores and dated actions have a 14-day half-life. Drop scores below 0.05 and
   cap each retained score at 4.
2. **Seeds.** Take up to 12 qualifying topics. Recent **More like this** choices come first
   with maximum weight. For inferred topics, greedily select the highest score divided by
   `sqrt(1 + already_selected_in_category)`. This affects selection only. Divide the original
   score by 4 to get seed weight `w`. Negative, dismissed, excluded and inaccessible seeds
   cannot contribute a positive reason.
3. **Graph and vectors.** For each seed, get up to 60 public neighbors from shared likes
   and up to 60 from existing topic embeddings when available. Reserve 30, 20 and 10
   results respectively for 0–30, 31–180 and 181–365 days since the last post. Redistribute
   unused capacity according to hourly site supply. Merge each provider's bands in its own
   relevance order. Search the older archive only if eligible recent matches fall short of
   a page. Bumps alone do not count as activity.
4. **Local context.** From the 300 most recently active public topics in 30 days, take up
   to 15 with a shared visible tag and 5 in the same named category per seed. Skip the
   uncategorized bucket. These small lists give new topics a route in before they have
   likes or vectors. A site with no tags, categories, embeddings or shared likes may still
   have only popular suggestions.
5. **Shared likes.** In the last 180 days take up to 1,000 likes of visible regular posts
   on the seed, 200 distinct likers and 200 recent likes per liker. Deduplicate each
   person's eligible topics. With `n` distinct supporters, require `n >= 2` and rank by
   `sum(1 / sqrt(liker_topic_count)) / sqrt(max(topic_like_count, n)) * n / (n + 3)`.
   Topic like count is a popularity proxy. The requesting reader need not be a liker.
   See the [earlier graph analysis](collaborative-filtering-research.md).

## Fusion and ranking

For one-based position `r` in a seed's result list, compute
`strength = w × signal_weight × (k + 1) / (k + r)` with `k = 10`.
Weights for shared likes, embeddings, tags and categories are 1, 1, 0.55 and 0.20.
Deduplicate a seed's contribution to a signal. Keep its strongest two distinct seeds.
Each signal contributes its strongest value plus 25% of its second. Sum across signals
to obtain `relevance`. A topic supported by several signals still occupies a single row.

For example, a full-weight first vector match contributes 1. A second vector seed of
weight 0.5 in position one contributes 0.125. A first shared-tag match at full weight
adds 0.55. Total relevance is 1.675. Removing the first seed also removes all its
other evidence, and the next vector seed then contributes its full 0.5.

**Less like this** removes the topic as a positive seed and discounts the topic by 70%.
The six latest qualifying negative seeds propagate their strongest applicable
`0.7 × signal_weight × rank_discount` to neighbors. Penalties never stack. **Dismiss**
hides the topic outright. **Exclude** addresses the evidence without hiding the topic.
Recheck the member's choices, topic access, tag visibility and category relationship
at delivery. Discard a personalized row that has lost all its reasons.

Retain at most 300 candidates, favoring positive evidence, then non-archive topics,
then age-adjusted relevance after negative feedback. At a new visit, recompute the
surviving evidence and scores with current read state and recent activity.

```text
age      = days since last post, falling back to creation time
recency  = 4 / (4 + activity_rank) / (1 + age / 3)   or 0 outside the recent set
match    = clamp(2 × strongest_single_strength − 1, 0, 1)
interest = 0.65 × relevance + match
base     = interest + recency + 0.1 / (1 + age / 7)
score    = base × 0.5 ^ (max(age − 30, 0) / 90)
                × read_weight × 0.8 ^ min(exposures, 5) × (1 − penalty)
```

- The recent set covers the 50 most recently active public topics within 30 days.
  `activity_rank` counts topics at least a minute newer in this set, starting at zero.
  That adapts to the site's pace and avoids exaggerating small differences in a burst.
- Read weights are 1 for unseen, 0.88 for a discussion with more to read and 0.15 for
  caught up. Exposure counts use the bounded history with seven-day expiry.
- Among the next 12 matches in the same archive tier, discount an author repeated in
  the previous four positions by 30%, a repeated seed by 25% and a category already
  present twice by 35%. Costs multiply. A narrow community can still fill its list.
- Lead with a match. With at least four non-archive matches, a recent unseen topic
  without personal evidence can win the next position on score, with at least three
  personal rows between explorations. Offer one by position ten when supply permits.
  Exploration ends with the non-archive personal list.
- Older matches follow recent matches. Delivery suppresses archive matches across the
  entire snapshot if enough eligible recent matches and exploration fill page one.
  When personal supply is short, followed or popular suggestions come last. See
  [delivery](architecture.md) for the separate fallbacks and permission checks.

Constants are engineering choices. Keep the reader controls and measure changes before
changing weights. Primary implementation lives in [Seeds](../app/services/personalized_feed/activity/seeds.rb),
[Fusion](../app/services/personalized_feed/feed/fusion.rb), [Retrieval](../app/services/personalized_feed/feed/retrieval.rb)
and [Ranker](../app/services/personalized_feed/feed/ranker.rb).

## What the offline evaluation supports

On two public question-and-answer communities the combined ranking beat each isolated
signal on held-out top-ten hit rate and normalized discounted cumulative gain (nDCG).
A chronological list was stronger at predicting next-day participation on both sites.

| 2023 held-out | Warm reader-days | Combined hit@10 | Chronological hit@10 | Combined nDCG@10 | Chronological nDCG@10 |
| --- | ---: | ---: | ---: | ---: | ---: |
| Music | 1,830 | 81.64% | 83.06% | 0.5385 | 0.5511 |
| Home Improvement | 5,702 | 58.77% | 62.15% | 0.2983 | 0.3127 |

Compared with chronological order, the unified top tens gained 39 and 627 relevant
recommendations and dropped 80 and 942 respectively. These counts describe overlap
with later participation. Only 3 of 1,014 labels on topics inactive for at least seven
days were recovered. In a follow-up with unchanged weights and no vectors, hit@10 was
79.84% on Music and 57.65% on Home Improvement. The effect of the co-participation
proxy on nDCG was inconclusive on both sites.
The study used public participation as a proxy. It cannot answer whether people would
read, enjoy or return for the recommendations. Keep Latest readily available.
See [protocol, ablations and uncertainty](../benchmarks/replay/README.md) and
[the proposed Discourse pilot](roadmap.md).
