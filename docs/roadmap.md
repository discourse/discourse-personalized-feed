# Evaluating a Discourse pilot

**Current recommendation.** Keep For you optional, alongside Latest. Start with a small
group on a public community whose members expect the feature. The [offline evaluation](../benchmarks/replay/README.md)
favored the combined signals over the individual inputs and favored chronological order
over all of them for next-day participation. Public participation data says little about
readers who seldom reply.

## Staff check

1. Leave the homepage unchanged. Enable the plugin for staff and set excluded categories
   and tags before adding pilot members. Check that background queues are running.
2. Try an account with normal public reading history, a new account and a reader whose
   interests are mostly private. Check the first page, its explanation, an excluded seed,
   undo and a second page. Pick a public topic in Tune on the new account. Check that a
   move into a private category removes both the candidate and any reason that uses it.
3. Verify a small community with embeddings disabled. Inspect the supply of public topics
   and actual graph, tag, category and vector contributions in the [report](metrics.md).
   Broad support from one category may say very little about individual relevance.
4. Inspect desktop, mobile and the community's own theme. Test a populated list during
   a refresh, a lost snapshot and returning via browser history. Verify that any custom
   row still offers a reason, keyboard access and a reliable view event.
5. Compare queue delay and server list construction against baseline requests over peak
   traffic. Check plans and memory on that site's scale using the [cost guide](performance.md).
   The local fixture establishes no universal latency target.

## Questions for the pilot

- Do active members open the feed and come back on another day? Do people with little
  writing history get useful recommendations? Ask occasional and frequent readers.
- Can they name a worthwhile discussion they would otherwise have missed? Check the
  count of previously unvisited recommendations read for 30 seconds and how many fell
  outside the newest ten public discussions.
- Do repetitive authors or categories crowd out smaller interests? Compare the first
  five positions, caught-up fraction, sources, evidence mix and age distribution with
  reader feedback about repetition, stale answers and explanation quality.
- If engagement looks weak, first separate poor readiness, little history, no eligible
  matches, fill-only visits and actual empty pages. Inspect partial retrieval failures,
  missing vectors and queue latency. A faster preparer cannot fix weak recommendations.

Interview a small sample with consent. Ask what was useful, what felt intrusive, which
recommendation they would remove and how they would correct it. Distinguish reading for
pleasure from finding a short solution. Do not retain a per-reader browsing ledger to
answer these questions.

## Before claiming an improvement

The built-in report is observational. A group selected for access can have unusually
high activity. The activity comparison inside For you is a description of overlap.
It does not observe how the same readers would have behaved on Latest.

For a controlled evaluation, agree on a minimum useful effect and operating limits in
advance. Power the test from the site's own baseline. Randomize eligible members once,
stratifying by prior activity and whether they usually post. Compare equally prominent
entry points for chronological and personalized discovery. Keep navigation and reading
instrumentation comparable and do not force a homepage switch. Assignment and measurement
for the control arm require a separate reviewed experiment. They are not enabled here.

On a busy site, compare with a third ordering based on recent activity alone if the
sample supports three groups. The [mirror replay](../benchmarks/replay/mirror/README.md)
includes a simple control that counts distinct commenters in the last hour and
breaks ties by last post. To isolate the contribution of personal interests, compare
two versions of the same ranker with the same candidate pool, exclusions, refresh
schedule and layout. Omit the reader's interests in one version. Decide which
comparison is primary before sizing the trial.

- **Primary outcome** can be the fraction of assigned members who open and read a
  previously unvisited discussion for 30 seconds during a complete week. Count each
  assigned member once, including those who never try the entry point.
- **Secondary checks** include returns on a later day, reads beyond the chronological
  top ten, short useful answers reported by readers, author and category concentration,
  hides and negative preferences. Track displacement of other reading across the site.
- **Quieter discussions** can disappear even when total reading rises. Choose a
  quiet period suited to the site's pace before the trial. At list construction,
  mark whether each story has had any visible replies in that period. Compare the
  share of slots given to quiet stories and the fraction of assigned readers who
  read a previously unvisited quiet story for 30 seconds. Carry that flag through
  attribution so a later reply cannot change the original classification. Compare
  distinct topic counts across equal numbers of slots.
- **Guardrails** include unauthorized topics or explanations, empty visits, report
  completeness, list p95 and p99, queue delay, statement timeouts, retries, Redis memory,
  database write pressure and moderation reports. Disable access on any privacy failure.
- Analyze by assigned reader, keep whole weekly cycles and show uncertainty. Predefine
  how to handle missing telemetry and multiple outcomes. Report results even if Latest
  wins. Avoid repeatedly tuning against the held-out proxy year.

## Deployment and rollback

Run additive migrations first. Drain old workers before the irreversible post-deployment
cleanup of method settings, choices and alternate inventories. During a transition, older
pages may require refresh. Retain a backup if reverting to method selection matters.
Limit exposure by narrowing the allowed groups or disabling the plugin. Aggregate flush
and expiry work continue while disabled. Leave Latest available throughout.
