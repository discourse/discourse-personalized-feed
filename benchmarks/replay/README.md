# Offline discovery replay

**Question.** At midnight UTC, which already published discussions will an active reader
participate in for the first time during the next day? This is a check on the ranking rules
under a public proxy. It gives no estimate of the effect of actually showing the feed.

The separate [Hacker News mirror replay](mirror/README.md) accounts for import delays,
compares the branch with Hot and reply activity, and tests how long interests and
story activity can be cached independently.

## Checking ranking version 8 on the same forums

The [transfer check](transfer.py) applies the fixed Ruby ranking to the same 2023
cutoffs, without fitting any parameters here. Its previous plugin and chronological
controls reproduced the original hit, recall and nDCG results below. The new activity
score engages when at least four of the 128 sampled discussions have recent replies.
Every top ten on a sparse day had to match the previous plugin exactly.

| Forum and activity definition | Active cutoffs with cases | Changed lists / reader-days | Previous hit@10 | Version 8 hit@10 | Chronological hit@10 | Version 8 nDCG@10 |
| --- | ---: | ---: | ---: | ---: | ---: | ---: |
| Music, answers | 1 / 353 | 1 / 1,830 | 81.64% | 81.64% | 83.06% | 0.5387 |
| Home Improvement, answers | 29 / 365 | 505 / 5,702 | 58.77% | 59.01% | 62.15% | 0.3010 |
| Music, answers and comments | 11 / 354 | 50 / 1,875 | 76.96% | 76.75% | 78.51% | 0.4801 |
| Home Improvement, answers and comments | 285 / 365 | 4,566 / 5,738 | 54.22% | 59.31% | 56.81% | 0.3083 |

The first two rows preserve the original protocol. Only answers update a question's
activity after publication. At the midnight UTC cutoffs, neither community approached
the sustained participation needed for full weight. Chronological order still won.

The second pair asks what happens when comments also count as replies, as they might
in a Discourse import. Comments then update both the last activity time and the
participant counts. The eligible catalog, profiles selected for evaluation, retrieval
and chronological baseline can all change. Compare within each row. On Home Improvement
this variant gained 2.49 percentage points over chronology (95% paired interval by
day +1.22 to +3.72). Music still favored chronology. This sensitivity check uses
an already studied year. Neither comparison estimates a reader benefit.

## Results

2022 was the development period. An early Music variant relying mostly on relevance with
a small age bonus hit 48.29% versus 82.99% for chronological order. This prompted the
site-relative activity prior and flexible exploration slots in the [ranker](../../docs/unified-ranking.md).
With that design, varying only the reciprocal-rank constant gave these nDCG@10 values.

| Development | Reader-days | k = 3 | k = 10 | k = 60 | Chronological |
| --- | ---: | ---: | ---: | ---: | ---: |
| Music | 1,928 | 0.5141 | 0.5159 | 0.5033 | 0.5270 |
| Home Improvement | 5,220 | 0.3286 | 0.3253 | 0.3163 | 0.3379 |

We kept 10 as a compromise and froze the rules before evaluating 2023. The two shorter
decays were close. No claim of an optimal value follows from this comparison.

| 2023 test | Input | Hit@10 | Recall@10 | nDCG@10 | Mean rows outside chronological top ten |
| --- | --- | ---: | ---: | ---: | ---: |
| Music | Chronological | 83.06% | 81.43% | 0.5511 | 0.00 |
| | Title vectors | 79.34% | 77.53% | 0.5272 | 2.18 |
| | Co-participation | 73.22% | 70.93% | 0.4313 | 3.98 |
| | Tags | 72.95% | 70.82% | 0.4750 | 3.58 |
| | **Unified** | **81.64%** | **79.59%** | **0.5385** | **2.13** |
| Home Improvement | Chronological | 62.15% | 54.01% | 0.3127 | 0.00 |
| | Title vectors | 51.16% | 42.38% | 0.2598 | 5.13 |
| | Co-participation | 45.79% | 37.11% | 0.2059 | 5.45 |
| | Tags | 55.21% | 46.86% | 0.2847 | 4.69 |
| | **Unified** | **58.77%** | **50.33%** | **0.2983** | **3.38** |

- Music had 2,508 reader-days with at least one eligible target. Of those, 1,830 had
  recent history (191 readers, 2,073 distinct reader-day-topic labels). Home Improvement
  had 7,204 and 5,702 respectively (432 readers, 8,890 labels). Unified filled ten
  positions on every warm day. The individual inputs are diagnostics available only in
  this harness. They use the same activity prior, exploration and diversity rules.
- The paired 95% bootstrap intervals for unified minus chronological nDCG@10 were
  [−0.0221, −0.0039] and [−0.0240, −0.0039]. Giving each reader equal weight instead of
  each day also favored chronology, 0.4161 vs 0.3807 and 0.2205 vs 0.2059.
- On Music, unified found 39 later participations outside the chronological top ten
  and missed 80 within it. On Home Improvement the counts were 627 and 942. Each
  reader-day-topic counts once. Only 2 of 199 and 1 of 815 labels at least seven days old
  were recovered. No exposure or reading data exists here. Whether these discoveries
  help Discourse readers remains an open question.
- [Aggregate output](results.json) contains both years. `full` means ten returned rows,
  `fresh` counts exploration rows per list and `extra_hits` counts overlapping target
  topics outside the baseline. `displaced_hits` counts baseline hits missing from this
  variant's top ten. The `first_time_events` counter includes events on
  questions created after the cutoff and repeat events on the first day. Only distinct
  eligible labels enter the metrics.

### What happens if a signal is missing?

We ran a follow-up diagnostic on the same 2023 days with all weights frozen. Remove
one input at a time, discard unsupported candidates, recompute the remaining scores
and then keep up to 300. The last column is a paired 95% bootstrap interval for the
change in nDCG@10 when restoring the missing input. These are exploratory comparisons.

| Community | Removed input | Hit@10 | nDCG@10 | Change when restored |
| --- | --- | ---: | ---: | ---: |
| Music | Title vectors | 79.84% | 0.5142 | +0.0163 to +0.0321 |
| Music | Tags | 80.60% | 0.5263 | +0.0069 to +0.0176 |
| Music | Co-participation | 80.27% | 0.5387 | −0.0061 to +0.0068 |
| Home Improvement | Title vectors | 57.65% | 0.2907 | +0.0049 to +0.0109 |
| Home Improvement | Tags | 52.98% | 0.2596 | +0.0320 to +0.0445 |
| Home Improvement | Co-participation | 58.51% | 0.3024 | −0.0094 to +0.0020 |

Tags carried more of the ranking improvement on Home Improvement, vectors on Music.
The two remaining inputs without vectors still filled ten positions on 99.13% and
99.49% of warm days. Neither interval for co-participation excludes zero. A person
answering a question does not necessarily endorse it. Test the contribution of actual
shared likes before drawing operational conclusions from that signal.

## Protocol and limits

Use a global time cutoff for every feature following the leakage concerns in
[Ji et al.](https://arxiv.org/abs/2010.11060). Consider the available catalog without
sampling negatives, as motivated by [Krichene and Rendle](https://research.google/pubs/on-sampled-metrics-for-item-recommendation/).

1. Advance one day at a time. Use initial titles and tags from post history. Only questions
   and answers before the cutoff update activity. Only past answers and comments update
   profiles, co-participation and popularity. End-of-archive votes and activity fields are
   never features. The archive can still omit deleted content and accounts. A fixed
   pretrained text model may have seen some public text.
2. Evaluate questions active in the past 365 days, previously unseen by participation,
   excluding the reader's own questions. The label is an identifiable answer or comment
   during the following UTC day. Keep days with a positive label and at least one
   profile event in the previous 30 days. This selects active contributors. It cannot
   measure silent readers, cold starts, retention or new questions that arrive later.
3. Use the latest 300 profile events as reply-weight seeds, the bounded co-like graph
   with participation substituted for likes (votes lack voter identity), visible tag
   overlap and title cosine similarity. One site represents one category. Each age band
   has sufficient site supply for the default budgets. Evaluate the top 300 candidates
   per reader using the plugin's actual Ruby fusion, activity multiplier and reranker.
   No permission changes, past feeds, post timers, feedback, discussion continuations,
   archive backfill or Hot are simulated. The baseline sorts all eligible unseen topics
   by last answer or creation. Core Latest can also contain pins, bumps and seen topics.
4. Average binary hit, fraction of target labels recovered and binary-gain nDCG over
   reader-days at ten. Divide discounted gain by the ideal gain for up to ten labels.
   For uncertainty, resample whole readers jointly across both rankings 1,000 times
   with replacement, keeping their days together. The interval does not account for
   correlation across readers on a site or choice of dataset.

## Reproduce outside the checkout

Use the April 2024 [public Stack Exchange archive](https://archive.org/details/stackexchange)
and its [documented schema](https://meta.stackexchange.com/questions/2677/database-schema-documentation-for-the-public-data-dump-and-sede).
We used [Music](https://archive.org/download/stackexchange/music.stackexchange.com.7z) and
[Home Improvement](https://archive.org/download/stackexchange/diy.stackexchange.com.7z),
25,722 and 84,628 questions respectively. Archive links can change. Check the hashes
before assuming results are comparable. Keep each corpus in a separate scratch directory.
Keep the XML, model, cached vectors and per-day files out of Git. This code never contacts
a forum or a model service. The following example starts in a Discourse checkout and
uses an already downloaded archive.

```sh
core="$PWD"
scripts="$core/plugins/discourse-personalized-feed/benchmarks/replay"
scratch="$(mktemp -d)"
cd "$scratch"
umask 077
bsdtar -xf /path/to/music.stackexchange.com.7z Posts.xml PostHistory.xml Comments.xml
python3.12 -m venv .venv
.venv/bin/python -m pip install -r "$scripts/requirements.txt"
model=https://huggingface.co/sentence-transformers/all-MiniLM-L6-v2/resolve/1110a243fdf4706b3f48f1d95db1a4f5529b4d41
curl -fL "$model/tokenizer.json" -o tokenizer.json
curl -fL "$model/onnx/model.onnx" -o model.onnx
export TOKENIZERS_PARALLELISM=false VECLIB_MAXIMUM_THREADS=3
.venv/bin/python "$scripts/build.py" 2022 > 2022.jsonl
.venv/bin/python "$scripts/build.py" 2023 > 2023.jsonl
# Reuse the same inputs and title vectors for both ranking-version checks.
PYTHONPATH="$scripts/mirror" .venv/bin/python "$scripts/transfer.py" 2023 > answers.json
PYTHONPATH="$scripts/mirror" .venv/bin/python "$scripts/transfer.py" 2023 --comments > comments.json
cd "$core"
bundle exec ruby "$scripts/rank.rb" --sensitivity "$scratch/2022.jsonl"
bundle exec ruby "$scripts/rank.rb" "$scratch/2023.jsonl"
```

The [all-MiniLM-L6-v2 model](https://huggingface.co/sentence-transformers/all-MiniLM-L6-v2)
runs locally on CPU, with masked mean pooling and normalization. Production uses
Discourse AI's configured vectors if present. Never reuse `titles.npz` across dumps.
Delete the scratch directory after comparing the aggregate output.

| Input | SHA-256 |
| --- | --- |
| music.stackexchange.com.7z | `3c2ac909c108f5580aad724ce4e8170fc8e5a547e8cfc84850d9c235dc5adcf4` |
| diy.stackexchange.com.7z | `f795b4dbe32aabc97802bd3846484fa01d580b23b98c8ab88162bf3e90107743` |
| model.onnx | `6fd5d72fe4589f189f8ebc006442dbb529bb7ce38f8082112682524616046452` |
| tokenizer.json | `be50c3628f2bf5bb5e3a7f17b1f74611b2561a3a27eeab05e5aa30f411572037` |
