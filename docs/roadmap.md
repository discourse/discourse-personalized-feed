# Release gates

This is an experimental vertical slice, not a claim of production-quality ranking or validated
large-site capacity.

## Before a broader pilot

- Evaluate both recommendation methods with representative readers on a consenting public
  community. Inspect evidence coverage, missing vectors, sparse likes, repeated subjects and
  empty-feed frequency.
- Benchmark on realistic data: Postgres storage/write volume, Redis memory per active user,
  vector retrieval, bootstrap and incremental action query plans, feed p95/p99 latency, and preparation queue capacity. Local
  fixture improvements are recorded separately in `performance.md`.
- Tune bounded-state budgets only with evidence; do not turn every heuristic into a setting.
- Exercise mobile layouts, significant themes, and the newer-core optional homepage registry.
- Improve the expired/evicted-snapshot error, while retaining stable populated lists.
- Expand the reset/history UI for explicit more/less choices and prior dismissals.
- Replace the narrow timing prepend with a supported core reading event if accepted upstream.
- Add preparation-latency and queue-delay diagnostics alongside the method coverage and
  empty-visit counters.

## Quality experiment

Compare shared-like and embedding recommendations within one site, with existing topic lists
as a useful baseline. Group selection is not randomized and cannot establish causal lift.
Use a deliberately scoped, sampled experiment to measure useful reading, discovery, return
visits and dismissals. Do not reintroduce an exhaustive
per-user interaction ledger to support a dashboard. Redis counters and their durable daily
checkpoints are usage diagnostics, not engagement-lift measurement or A/B assignment.

## Deliberately out of scope

- Automatic replacement of populated feeds or continuous background-job polling. Empty
  first visits use bounded readiness polling and one refresh when recommendations are ready.
- Additional semantic feature flags for now.
- Private-category retrieval, collaborative training, cross-instance activity pooling.
- LLM labels for implicit interests, bespoke feed layouts, or replacing Latest by default.
