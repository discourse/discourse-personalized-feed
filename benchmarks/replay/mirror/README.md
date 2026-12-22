# First comments on a Hacker News mirror

Can a feed predict a contributor's first comment in a discussion that is already
available? This benchmark compares the plugin with last activity, Hot, recent
participation and a fitted ranking. Discourse uses fixed, rounded starting coefficients
in the [Ruby scorer](../../../app/services/personalized_feed/feed/momentum.rb).
The replay refits the statistical comparisons offline. Neither the fixture nor the
fitted report is read by Discourse.

## Run locally

Use the Discourse checkout and its Ruby bundle. The mirror needs a single public
category with staged HN authors, `hn_id` fields on stories and replies, timestamped
cosine topic vectors, no tags and no likes. The extractor rejects incompatible
categories and Hot settings. It expects a regular, plain-text PostgreSQL COPY
dump compressed with gzip. No SQL runs from the backup.

Use private scratch space outside Git. The numeric fixture contains linkable
activity histories and embeddings even though the extractor remaps IDs and omits
names, post text, email addresses, secrets and uploads. Keep it on the local machine
and delete it after analysis. The pair matrices alone use roughly six bytes per
ordered pair of stories. The in-memory implementation supports up to 22,000 stories.

The following commands run from the plugin root with Python 3.12. Set `DUMP` to
the local `dump.sql.gz` path and `CATEGORY` to the mirror's public category ID.
Choose dates with at least a month of prior history and a buffer after the last
test day for late imports. The example uses UTC.

```sh
umask 077
scripts="$PWD/benchmarks/replay/mirror"
scratch="$(mktemp -d)"
cd "$scratch"
python3.12 -m venv venv
venv/bin/pip install -r "$scripts/requirements.txt"
export PYTHONDONTWRITEBYTECODE=1
venv/bin/python "$scripts/test_mirror.py"
venv/bin/python "$scripts/extract.py" "$DUMP" events.npz --category "$CATEGORY"
venv/bin/python "$scripts/run.py" events.npz results.json \
  --fit-start 2026-10-01 --fit-days 14 --start 2026-11-05 --days 28 --serving
venv/bin/python "$scripts/serving_checks.py" events.npz \
  --start 2026-11-05 --days 28 > serving-checks.json
venv/bin/python "$scripts/freshness.py" events.npz results.json > freshness.json
venv/bin/python "$scripts/quiet.py" events.npz results.json \
  --start 2026-12-04 --days 7 > quiet.json
```

The Ruby subprocess expects the plugin under `plugins/discourse-personalized-feed`
in core. It runs the actual [fusion and ranking code](../../../docs/unified-ranking.md)
without booting Rails. `--workers 1` reduces CPU use. `--hours 3` runs only the main
evaluation. The default also checks 1 and 24 hours using the same fitted coefficients.
Use `--serving` for ranking version 8. Omitting it reproduces the older comparison
using the prototype as reference. Use the same fixture throughout. The only reports
are aggregate JSON.

## What the clock means

- A story or comment becomes usable at the later of its original timestamp and
  creation of its `hn_id` field. Comments also wait for the parent story. The field
  time approximates availability. The dump cannot tell us exactly when a post
  was visible to every visitor.
- A vector must match the selected model revision and strategy 1, version 1.
  Withhold it until its stored update time. Pairwise computations have no fitted
  statistics. The background similarity average uses up to 2,000 already available
  vectors at the cutoff.
- Use public, visible, open, surviving HN discussions. Exclude shared drafts, category
  descriptions, private messages, hidden or deleted replies, and non-staged authors.
  The final snapshot cannot recover earlier versions, removals or visibility changes.
- At each fixed UTC cutoff, predict original first comments in the next interval.
  Each contributor and story count once. Exclude the author's own stories, all prior
  participation and stories unavailable at the cutoff. Include a contributor only
  when they have an eligible target and a prior reply during the preceding 30 days.
  Use the most recent 300 replies and at most 12 weighted interests. The outcome
  labels never enter the Ruby scorer.
- Keep intervals within an evaluation non-overlapping. Use an earlier period to fit
  coefficients and a separate period for development. Freeze design choices before
  measuring later weeks. Hourly, three-hour and daily results cover overlapping dates
  with different eligible populations.

## What is compared

All methods apply the same prior-participation exclusions. The branch simulation
reproduces a discovery list. The served plugin can also show continuations.

| Output key | Ordering |
| --- | --- |
| `latest` | Last visible post or story creation, newest first. Pins, moderation bumps and pagination are absent. |
| `hot` | Core's zero-like Hot formula. Distinct authors in the previous week minus one, divided by the age in hours of the first such post plus two raised to 1.2. Recalculate every cutoff without the scheduled job's batch limits. |
| `velocity` | Distinct commenters during the preceding hour. |
| `decay` | One contribution per commenter in 24 hours, weighted by `exp(-minutes / 15)` since their latest reply. |
| `branch` | The ranking before the activity update with site embeddings, recent category matches, exploration and Hot fill. The simulator finds exact nearest sign vectors and reranks by cosine. The server uses an approximate HNSW index. No feedback, repeat exposures, simulated reads or collaborative likes are invented. |
| `ruby` | The current serving score and placement rules using time-filtered replicas of the shared worker inputs. Requires `--serving`. |
| `pace` | Fitted activity features with no personal affinity. Prior participation still removes stories. |
| `pace_vectors` | Activity plus similarity to past interests. |
| `pace_replies` | Activity plus overlap between contributors to a story and contributors to past interests. |
| `personal` | A single fitted score using all three groups of features. |
| `swapped` | Same combined coefficients with an alternate profile from the same cutoff and seed count. Preserve the real contributor's exclusions. A singleton group retains its profile. This is a diagnostic control. |

## How the experiment works

The serving test uses [a bounded reconstruction](serving.py) of the public activity
window and [the production Ruby methods](branch.rb) for the score, evidence merge,
diversity and quiet slot. Restrict both background inputs to up to 2,000 recently
active stories in 30 days. Use up to 1,500 visible replies per story, two supporting
respondents per pair, at most 256 discussions per respondent in the overlap query
and signed 16-bit values at 0.0001 precision. Recompute eligible profiles at each
cutoff. Unlike the full-history fitted comparison, this code uses fixed weights,
retains relevance from the prepared pool, caps extreme scores and adjusts placement.
The implementation assumes equal treatment of all surviving public mirror stories.
It does not simulate Sidekiq, the database planner, visitor mutes, continuing threads
or the read-state and feedback history of an actual reader.

The separate [serving checks](serving_checks.py) use three-hour intervals, reuse the
same Ruby code and keep prior participation exclusions current in every comparison.
They use only the fixture and specified dates. Check that the `ruby` scores reproduce
the matching `run.py --serving` scores before interpreting the differences.

| Check | What changes |
| --- | --- |
| `profile_60m_window_0m`, `2m`, `4m` | Delay interest selection and prepared neighbors by an hour. Use activity and pair values from zero, two or four minutes earlier. A profile with no history falls back to Hot. |
| `expired_60m` | Also delay activity and pair values by an hour to test the cost of an hourly schedule. A real five-minute expiry prevents this case. |
| `no_vectors` | Remove vector neighbors and centered similarity. Public replies and the mirror's category remain. |
| `exchanged` | Exchange whole interest profiles among contributors at the same cutoff with the same seed count. Keep individual exclusions. This is a diagnostic, not a randomized online experiment. |
| `no_slot` | Hide the quiet flag after scoring. Verify that positions one through nine match and count changed tenth slots. Compare both hit rate and quiet targets recovered. |

### Fitted comparisons

The [experiment](experiment.py) estimates one conditional logit score per eligible
story in the 128 most recently active discussions. Features measure last-post and
publication age, decayed reply volume, distinct recent contributors, and the pace
at which people join each discussion. For the last feature, use each person's first
reply to that story in a trailing seven-day window.

For each interest, center cosine similarity by the story's similarity to other recent
discussions. Compute overlap from distinct story and commenter pairs in a trailing
30-day window. Each shared commenter counts inversely with the square root of the
number of stories they commented on. Normalize by the geometric mean of the two
audience sizes after adding ten to each. Take the weighted mean and nonnegative
peak across valid interests for both inputs. A reply represents participation only.
It can express disagreement.

Fit each feature combination separately by minimizing mean conditional cross-entropy
with a squared coefficient penalty of 0.0005. Split positive weight equally among
in-pool targets. Omit training cases with no in-pool target. During evaluation,
out-of-pool targets count as misses. Scores rank stories within a choice set and
do not estimate absolute probabilities of engagement.

## Reading the reports

- `hit` measures the fraction of eligible contributor intervals where at least one
  target was in the first ten. `recall` averages the fraction of each interval's
  targets recovered. `ndcg` also rewards earlier placement. `reader_hit` and
  `reader_ndcg` give each contributor equal weight.
- `extra_hits` and `displaced_hits` count individual targets gained and lost against
  the chronological ten. `gained_windows` and `lost_windows` count changes to binary
  success. `personal_minus` subtracts the named comparator from `personal`.
  `ruby_minus` uses the current Ruby ranking as the reference.
- Each horizon's `coverage` counts all first-comment targets (`labels`), simulated
  recommendation slots (`exposure`) and targets found (`recovered`). The first
  `activity` bin counts quiet stories. The rest group stories by 1–4, 5–19 or 20+
  distinct commenters in the last hour. `imported_hours` measures age on the
  mirror. `recent_rank` uses the zero-based position before excluding prior
  participation. Each value in `cuts` starts the next bin. `unique_offered` counts
  distinct stories across all lists and `top100_share` measures the share of all
  slots occupied by the 100 most frequently recommended stories.
- Each paired 95% interval uses 2,000 bootstrap samples. Group by contributor and
  separately by UTC day. Neither approach captures every dependency. The three
  interest cohorts use the number of selected stories, capped at 12. Contributors
  can move between cohorts.
- The [freshness check](freshness.py) fixes the same predictions and labels while
  delaying inputs. The real prior-participation exclusion is always applied at
  delivery. Missing stale profiles fall back to activity. A fixed delay differs
  from the average age under a periodic refresh.
- The [quiet-story check](quiet.py) uses a later week. A quiet story has zero
  visible replies published in the last hour. If all ten choices are busy, try
  the best eligible quiet story in position ten. `hard` always makes this change
  when possible. `guard` requires at least half the relative odds of the current
  tenth item. Compare quiet targets recovered and overall performance together.

These tests describe what selected HN contributors commented on under an existing
discovery system. They cannot establish what Discourse readers would open, read,
enjoy or return for. See the [live evaluation plan](../../../docs/roadmap.md).
