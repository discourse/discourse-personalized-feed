"""Aggregate top-ten comparisons without writing any contributor-level output."""

from collections import Counter, defaultdict
from typing import ClassVar

import numpy as np

from timeline import DAY, HOUR

K = 10
DISCOUNT = 1 / np.log2(np.arange(2, K + 2))
METRICS = (
    "hit",
    "ndcg",
    "recall",
    "outside_latest",
    "extra_hits",
    "displaced_hits",
    "top_one",
)


class Coverage:
    """Count first comments and recommendation slots separately from successful lists."""

    cuts: ClassVar[dict[str, list[int]]] = {
        "activity": [1, 5, 20],
        "imported_hours": [1, 3, 24, 72],
        "recent_rank": [10, 30, 128],
    }

    def __init__(self):
        self.labels = self.empty()
        self.exposure = defaultdict(self.empty)
        self.recovered = defaultdict(self.empty)
        self.stories = defaultdict(Counter)

    def empty(self):
        return {
            key: np.zeros(len(cuts) + 1, dtype=int) for key, cuts in self.cuts.items()
        }

    @classmethod
    def bands(cls, timeline, commenters):
        # Freeze the bands before advancing the timeline while Ruby ranks this batch.
        rank = np.full(len(timeline.stories), len(timeline.stories))
        rank[timeline.recent] = np.arange(len(timeline.recent))
        values = {
            "activity": commenters,
            "imported_hours": (timeline.now - timeline.stories[:, 2]) / HOUR,
            "recent_rank": rank,
        }
        return {
            key: np.searchsorted(cuts, values[key], side="right")
            for key, cuts in cls.cuts.items()
        }

    def add(self, examples, orders, bands):
        rows, targets = np.array(
            [(i, s) for i, (_, _, _, labels) in enumerate(examples) for s in labels]
        ).T
        for key, band in bands.items():
            np.add.at(self.labels[key], band[targets], 1)
        for name, picks in orders.items():
            self.stories[name].update(picks.ravel().tolist())
            found = targets[(picks[rows] == targets[:, None]).any(axis=1)]
            for key, band in bands.items():
                np.add.at(self.exposure[name][key], band[picks], 1)
                np.add.at(self.recovered[name][key], band[found], 1)

    def report(self):
        def counts(bands):
            return {k: v.tolist() for k, v in bands.items()}

        models = {}
        for name, stories in self.stories.items():
            models[name] = {
                "exposure": counts(self.exposure[name]),
                "recovered": counts(self.recovered[name]),
                "unique_offered": len(stories),
                "top100_share": sum(n for _, n in stories.most_common(100))
                / stories.total(),
            }
        return {"cuts": self.cuts, "labels": counts(self.labels), "models": models}


def metrics(orders, labels):
    size = np.array(list(map(len, labels)))
    truth = np.full((len(labels), size.max()), -1, dtype=np.int32)
    for i, targets in enumerate(labels):
        truth[i, : len(targets)] = targets
    ideal = np.cumsum(DISCOUNT)[np.minimum(size, K) - 1]
    latest = orders["latest"]
    baseline = (latest[:, :, None] == truth[:, None, :]).any(axis=2).sum(axis=1)
    scores = []
    for choices in orders.values():
        if choices.shape != (len(labels), K) or np.any(
            np.diff(np.sort(choices, axis=1), axis=1) == 0
        ):
            raise ValueError("Expected ten distinct choices per reader")
        matches = (choices[:, :, None] == truth[:, None, :]).any(axis=2)
        outside = ~(choices[:, :, None] == latest[:, None, :]).any(axis=2)
        hits = matches.sum(axis=1)
        extra = (outside & matches).sum(axis=1)
        scores.append(
            np.column_stack(
                (
                    hits > 0,
                    (matches @ DISCOUNT) / ideal,
                    hits / size,
                    outside.sum(axis=1),
                    extra,
                    baseline - hits + extra,
                    matches[:, 0],
                )
            )
        )
    return np.stack(scores, axis=1)


def group_sums(values, keys):
    _, idx, counts = np.unique(keys, return_inverse=True, return_counts=True)
    sums = np.zeros((len(counts), *values.shape[1:]))
    np.add.at(sums, idx, values)
    return counts, sums


def bootstrap(paired, keys):
    # Resample a whole contributor or a whole UTC day, using identical draws across models.
    counts, sums = group_sums(paired, keys)
    size = len(counts)
    rng = np.random.default_rng(3347)
    samples = []
    for _ in range(40):
        weights = rng.multinomial(size, np.full(size, 1 / size), 50).astype(float)
        totals = weights @ sums.reshape(size, -1)
        samples.append(totals / (weights @ counts)[:, None])
    return np.quantile(np.vstack(samples), [0.025, 0.975], axis=0).reshape(
        2, *paired.shape[1:]
    )


class Evaluation:
    def __init__(self):
        self.counts = Counter()
        self.observations = []
        self.profiles = []
        self.names = None

    def add(self, now, examples, counts, orders):
        self.counts.update(counts)
        if self.names is None:
            self.names = list(orders)
        if list(orders) != self.names:
            raise ValueError("Model order changed")
        for picks in orders.values():
            for row, (_, _, seen, _) in zip(picks.tolist(), examples):
                if seen.intersection(row):
                    raise ValueError("A known story entered the discovery comparison")
        self.profiles.extend((u, now // DAY, len(s)) for u, s, _, _ in examples)
        self.observations.append(metrics(orders, [x[3] for x in examples]))

    def report(self, reference="personal"):
        users, days, histories = np.array(self.profiles).T
        scores = np.concatenate(self.observations)
        idx = self.names.index(reference)
        paired = scores[:, idx : idx + 1, :2] - scores[:, :, :2]
        by_reader = bootstrap(paired, users)
        by_day = bootstrap(paired, days)
        counts, total = group_sums(scores[:, :, :2], users)
        reader_means = (total / counts[:, None, None]).mean(axis=0)
        _, daily = group_sums(paired, days)
        comparisons = {}
        for j, name in enumerate(self.names):
            if j == idx:
                continue
            comparisons[name] = {
                "gained_windows": int(np.sum(paired[:, j, 0] > 0)),
                "lost_windows": int(np.sum(paired[:, j, 0] < 0)),
            }
            for k, key in enumerate(("hit", "ndcg")):
                comparisons[name][key] = {
                    "delta": float(paired[:, j, k].mean()),
                    "reader_interval": by_reader[:, j, k].tolist(),
                    "day_interval": by_day[:, j, k].tolist(),
                    "days_won": int((daily[:, j, k] > 0).sum()),
                    "days_lost": int((daily[:, j, k] < 0).sum()),
                }
        cohorts = {}
        for group, mask in (
            ("all", histories > 0),
            ("1-2", histories <= 2),
            ("3-11", (histories > 2) & (histories < 12)),
            ("12", histories == 12),
        ):
            if not mask.any():
                continue
            totals = scores[mask].sum(axis=0)
            models = {}
            for j, name in enumerate(self.names):
                models[name] = {
                    key: int(value)
                    if key in ("extra_hits", "displaced_hits")
                    else float(value / mask.sum())
                    for key, value in zip(METRICS, totals[j])
                }
                models[name]["hit_windows"] = int(totals[j, 0])
                if group == "all":
                    models[name]["reader_hit"], models[name]["reader_ndcg"] = (
                        reader_means[j].tolist()
                    )
            cohorts[group] = {
                "windows": int(mask.sum()),
                "people": int(np.unique(users[mask]).size),
                "models": models,
            }
        return {
            "counts": dict(self.counts),
            "cutoffs": len(self.observations),
            "days": int(np.unique(days).size),
            "cohorts": cohorts,
            f"{reference}_minus": comparisons,
        }
