# Reading the feed report

Open **Admin → Plugins → Personalized feed**. The report uses 7 or 28 UTC calendar days,
including the partial current day. Select a day to see daily counts. A dash indicates an
unavailable denominator or no timing samples. The admin-only JSON endpoint is
`/admin/personalized-feed.json?days=7` or `?days=28`.

## Overview

Start with **reach**, **readiness** and **discovery**. A large number of topics delivered
can come entirely from the fallback list.

| Measure | Interpretation |
| --- | --- |
| Feed visits | New first pages, including refreshes. Opening another page of an existing list adds no visit. |
| Unique readers | Estimated distinct members who opened the feed during the period. |
| Active members with access | Estimated eligible members observed via site activity or a feed visit, even when the warm queue is full. This measures observed activity, not total enabled accounts. |
| Returning readers | Estimated visitors with a previous visit on a different UTC day within the preceding seven days. That earlier day may precede the report. This is a count, not a cohort retention rate. |
| Ready on arrival | Fraction of new first pages that actually contain at least one personal match. A preparation completing later leaves the original state unchanged. Older versions of Discourse show a count on the tile. The tooltip gives both the count and rate. |
| Discovery read | An unvisited personalized recommendation opened from the feed with at least 30 seconds of supported reading time within 30 minutes. |
| Readers with a discovery | Estimated distinct members with at least one discovery read. |

### Reading by source

Each topic on a list has a single source. **Personalized** requires surviving evidence.
**Recent activity** is exploration. **Followed interests** and **Popular** are fill.
All pages contribute, and each stage counts at most once per topic on each issued list.

- **Delivered** counts topics returned in a page, including those below the fold.
- **Viewed** needs at least half of the row visible in an active tab for one second.
- **Opened** counts an attempt to open the row's topic, including its title and activity
  links, core mobile row taps and keyboard opens. A quick open can precede a view.
  Selecting a row in bulk or opening a menu gives no credit. A navigation that later
  fails can count as an open.
- **Read for 30s** uses core post timing increments. Opening a discussion creates a
  temporary attribution entry. The most recent tracked open for the same topic wins
  and starts the timer over. At most 32 such entries are retained. It is possible for
  time later spent in a different tab on the same topic to contribute.

The server accepts only a reader's own issued snapshot and topic IDs. It derives the
source, read state and comparison group itself. Reports are best effort. Network loss,
disabled JavaScript, missing theme outlets, eviction and timeouts can cause undercounts.
An open resets the repeat penalty. Exposure alone never indicates positive interest.

Each stage belongs to its own event day. Do not treat opens divided by views as a
conversion probability. A short answer may solve a problem instantly and a long reading
session can indicate confusion. Use feedback, repeated use and reader interviews too.

### Discovery beyond recent activity

For previously unvisited personal matches, compare topics inside and outside the ten
public discussions with the most recent posts **when the list was built**. The table
shows delivery through sustained reading. It is a reference for overlap. It ignores
pins, bump-only activity, the reader's mute list and personal sorting in the reference
set. The [offline study](../benchmarks/replay/README.md) instead compares with the ten
most recent **unseen** questions. Neither comparison measures causal lift over Latest.

Reader feedback counts changes saved in this period. A repeated identical action is
ignored. Undo, restore and resetting a preference are separate events. The current
stock of choices is available from the saved-feedback query.

## First page

- Read state and average category breadth cover **personalized** rows in the first five
  positions only. Breadth sums each page's distinct categories and divides by ready visits.
- Source and last-post age cover every delivered row on the first page. Creation time
  substitutes for missing last-post time. A bump by itself does not refresh age.
- **Reading on the first page** tracks the same four stages as the overview. Group by
  **Position** to see who had a chance to notice the recommendations. The bands cover
  all rows in slots 1–5, 6–10 and the remainder of the first page, after access
  filtering. A row stays in its original band even after a reload of that snapshot.
  Group by **Evidence** for personal matches only. Group by **Replies** for all
  first-page rows. Never add these breakdowns together. Later pages still contribute
  to the overview.
- **Replies** uses the hour before the shared activity measurement. The server fixes
  the classification at ranking time, so a later reply cannot move a view, open or
  read into another group. Quiet means zero qualifying public replies in that hour.
  A topic can have many older replies. Unmeasured rows include fill, topics outside
  the scored set and visits without an applicable sample. Compare quiet reads with
  the number of quiet slots offered. Neither count distinguishes unique topics or
  readers. The three groups start with ranking version 8.
- The **Replies** summary estimates distinct discussions across first-page slots
  and the subset that appeared at least once while quiet. A discussion shown both
  before and after a reply counts once in each applicable estimate. Compare periods
  with a similar number of slots. Higher traffic alone can increase the number of
  different topics shown. The counts start at rollout and can reset with Redis.
- The evidence table counts a personal recommendation once. A topic with two tags or
  two seeds of the same kind is still one signal. Multiple kinds count under **Multiple
  signals**. **Shared participants only** requires at least two distinct people who
  replied in both discussions. This differs from the shared-like signal. The table
  describes what supported matches, independent of which reason won
  the explanation. It cannot isolate the contribution of a particular input. Position,
  exposure and freshness affect observed outcomes. [Joachims, Swaminathan and Schnabel](https://arxiv.org/abs/1608.04468)
  explain why raw click data can reinforce placement bias. This report makes some of
  those differences visible without assuming a correction for them.

## Operations

| Symptom | First checks |
| --- | --- |
| Many waiting visits | Compare queue delay, preparation duration, time to ready, retries and exhausted capacity. Check the default and low Sidekiq queues. |
| Little usable history | Check active member mix, qualifying public topics, recent interaction and exclusions. A configured AI model cannot supply a missing seed. |
| Few visits using recent reply scores | Check the last sample time, number of active discussions and shared worker errors. Refreshes depend on feed visits. A quiet site may rarely reach four discussions with recent replies. |
| History but few matches | Inspect the eligible topic distribution, tag availability, shared-like coverage and stored vectors. Check for permissions, mutes, expired caches and narrow activity bands. |
| Matching jobs but few ready visits | Compare prewarming volume, stale pools, pending completions, model changes and the delivery filters. A job finding a match is distinct from a page showing it. |
| Lots of ready visits but few discoveries | Inspect repeat visits, the first five read states, category breadth, the share of weak category-only evidence, feedback and the recent-ten comparison. |
| Missing rows in the report | Check support for native topic-row outlets, client network errors, Redis resets, the last changed daily checkpoint and the rollout date. |

Each initial visit has exactly one status. The possible states are ready, still preparing,
no usable history, no eligible matches and preparation failed. Empty, fill-only and stale
counts are separate dimensions. An older pool can still serve good matches. A stale visit
uses a pool at least one hour old. Requests in progress can serve followed or popular rows.

**Visits showing topics scored by recent replies** counts a visit once when the first
page contains at least one topic scored from the shared sample. It can be quiet.
The preparation panel shows the latest public sample and elapsed sampling time,
independently of the selected report period. Even on a sparse site it shows the
observed count and the minimum required. A timeout leaves the last good sample
until its original expiry. A partial comparison leaves available evidence in place. Neither
topic IDs nor participant identities are included in this report.

**After waiting** counts resolutions of pending lists when preparation finishes. Only the
last three lists per reader are eligible, for up to 30 minutes. Completion can land in a
different time range, or the list may expire, be invalidated or be evicted first. A
successful resolution means preparation found an eligible candidate, including a
current match from the public sample. Background job coverage counts only durable
retrieval matches. A resolution does not imply the reader waited or accepted a refresh.

**Processing times** use fixed histogram upper bounds, with an overflow bucket. Read the
sample sizes. P50 and p95 cover different populations.

| Timer | Starts | Stops |
| --- | --- | --- |
| First page | Server list construction | First page and issue accounting complete, before response serialization and network |
| Queue delay | Dispatch to Sidekiq | First valid worker start, excluding later capacity retries |
| Preparation | Worker preparation | Successful publication and notification, including partial results |
| Time to ready | Waiting list started | Worker found matches while that list was still retained |

Job coverage uses preparations with positive seeds. Shared-like coverage uses all such
interests. Embedding coverage uses interests with a configured model and counts stored
vectors. Embedding matches use interests with vectors. Signal returns are recent neighbors
before final per-reader filtering. Partial jobs also count as successful demand or warm jobs.
Activity counts and last preparation status are cached observations, independent of the
selected reporting period. See [performance notes](performance.md) for local costs.

## Durability and Data Explorer

The admin report merges the durable checkpoint with newer Redis increments. Every 15
minutes, even if disabled, a job locks each observed day, calculates deltas within the
same Redis generation, and writes changed totals. A recreated hash begins a new generation.
Legacy and unified diagnostics have separate checkpoints. Redis can lose increments since
the last successful save. Daily SQL totals expire after 90 calendar days. Distinct
reader and topic estimates are HyperLogLog unions over daily sketches with 30-day expiry. They can reset
after Redis loss and must never be added across days.

The following queries return aggregates only. They omit increments still awaiting a
checkpoint. Missing days do not establish zero activity. Use the deployment date when
comparing periods across versions.

- [Unified readiness, evidence and reading](data-explorer-unified.sql)
- [Reading by source, discovery, position, replies and evidence](data-explorer-sources.sql)
- [Cross-version daily totals](data-explorer-metrics.sql)
- [Prepared inventory](data-explorer-inventory.sql)
- [Saved feedback](data-explorer-feedback.sql)
- [Site-wide public topic supply](data-explorer-topic-freshness.sql)
