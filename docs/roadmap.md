# Release gates

The implementation is an experimental vertical slice. Do not equate passing deterministic
fixtures with good recommendations on a real community.

## Before a broader pilot

- Evaluate with real embeddings and representative readers on a consenting public community.
  Inspect seed coverage, missing vectors, repetitive subjects, and fallback frequency.
- Benchmark candidate preparation, homepage/list latency, event-write volume, and concurrent
  preparation across active users. Current telemetry uses batched SQL inserts on the list path.
- Audit behavior with mobile layouts and significant theme customizations.
- Add an explicit refresh affordance for an expired pagination snapshot rather than core's
  generic request error. Preserve snapshots across back navigation where useful.
- Expand the feedback UI to list/reset more/less choices and historical dismissals, beyond the
  current immediate dismissal Undo and evidence exclusion/restore controls.
- Replace the narrow PostTiming prepend with a supported core reading event if accepted upstream.
- Make retrieval health more detailed: vector coverage, preparation latency, last success,
  and proportions of semantic versus fallback inventory.

## Quality experiment

Compare against a Hot/recent baseline within a site. Measure useful reading after recommendation
opens, discovery of previously unread discussions, voluntary return visits, dismissals, and
subject diversity. The current dashboard reports visits/served/exposed/opened, not engagement
lift. No automatic A/B assignment or read-attribution experiment is implemented yet.

Tune read/repeat penalties and exploration using that evidence, not an ever-growing collection
of admin settings. Investigate selection of diverse semantic seeds if several similar recent
threads dominate the 12-seed budget.

## Deliberately deferred

- Secured-category retrieval/visibility-bucket caches.
- Community-wide collaborative learning or cross-instance data sharing.
- LLM-generated labels for implicit interests.
- New feed presentation formats or replacing Latest by default.
