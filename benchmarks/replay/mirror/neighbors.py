"""Mirror the plugin's sign-bit shortlist and cosine rerank with exact distances."""

import json
import subprocess
from pathlib import Path

import numpy as np

from timeline import DAY

SCRIPT = Path(__file__).resolve().with_name("branch.rb")


def distances(vectors):
    if len(vectors) > 22_000 or vectors.shape[1] > 32_767:
        raise ValueError("Pair matrices are only for the small mirror fixture")
    # No corpus fitting. Each pair depends only on its two rows and is masked by time below.
    norm = np.maximum(np.linalg.norm(vectors, axis=1, keepdims=True), 1e-9)
    unit = vectors / norm
    signs = np.where(vectors > 0, np.float32(1), np.float32(-1))
    cosine = unit @ unit.T
    hamming = np.empty(cosine.shape, dtype=np.int16)
    for i in range(0, len(signs), 1024):
        dots = signs[i : i + 1024] @ signs.T
        hamming[i : i + 1024] = (signs.shape[1] - dots) / 2
    return cosine, hamming


def neighbors(timeline, examples, cosine, hamming):
    seeds = sorted({t for _, profile, _, _ in examples for _, t in profile})
    available = timeline.live & (timeline.encoded < timeline.now)
    valid = np.array([s for s in seeds if available[s]], dtype=np.int32)
    age = timeline.now - timeline.latest
    bands = [
        np.flatnonzero(available & (age > lower * DAY) & (age <= upper * DAY))
        for lower, upper in ((0, 30), (30, 180), (180, 365))
    ]
    if len(bands[0]) < 61 or len(bands[1]) < 21:
        raise ValueError("This replay needs at least two populated age bands")
    # TopicActivity redistributes unused archive capacity to the recent band.
    oldest = min(
        10, max(1, int(np.sum(timeline.live & (age > 180 * DAY) & (age <= 365 * DAY))))
    )
    budgets = (40 - oldest, 20, oldest)
    recent = [int(t) for t in timeline.recent[:6] if age[t] <= 30 * DAY]
    results = {s: {"category": [r for r in recent if r != s][:5]} for s in seeds}
    for start in range(0, len(valid), 96):
        batch = valid[start : start + 96]
        matches = []
        for band, quota in zip(bands, budgets):
            if not len(band):
                continue
            # Highest topic ID wins a tie. The online HNSW search can return a different shortlist.
            distance = hamming[np.ix_(batch, band)].astype(np.int32)
            distance *= len(age)
            distance -= band
            distance[batch[:, None] == band[None, :]] = np.iinfo(np.int32).max
            wide = min(len(band), 2 * quota)
            shortlist = band[np.argpartition(distance, wide - 1)[:, :wide]]
            similarity = cosine[batch[:, None], shortlist]
            similarity[batch[:, None] == shortlist] = -np.inf
            order = np.lexsort((-shortlist, -similarity), axis=1)
            matches.append(np.take_along_axis(shortlist, order[:, :quota], axis=1))
        chosen = np.concatenate(matches, axis=1)
        order = np.lexsort((-chosen, -cosine[batch[:, None], chosen]), axis=1)
        for seed, ids in zip(batch, np.take_along_axis(chosen, order, axis=1)):
            results[int(seed)]["semantic"] = [t for t in ids.tolist() if t != seed]
    return results


def branch_input(
    timeline,
    examples,
    hot,
    cosine,
    hamming,
    activity_window=None,
    *,
    inventory=None,
    control="branch",
):
    pool = np.column_stack(
        (
            timeline.recent,
            timeline.now - timeline.latest[timeline.recent],
            timeline.stories[timeline.recent, 0],
        )
    )
    matches = (
        inventory
        if inventory is not None
        else neighbors(timeline, examples, cosine, hamming)
    )
    profiles = [(seeds, sorted(seen)) for _, seeds, seen, _ in examples]
    return (
        json.dumps(
            (
                pool.tolist(),
                matches,
                profiles,
                hot[:400].tolist(),
                activity_window,
                control,
            ),
            separators=(",", ":"),
        )
        + "\n"
    )


class Branch:
    def __init__(self):
        self.child = subprocess.Popen(
            ["bundle", "exec", "ruby", str(SCRIPT)],
            cwd=SCRIPT.parents[5],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            text=True,
        )

    def rank(self, payload):
        self.child.stdin.write(payload)
        self.child.stdin.flush()
        return np.asarray(json.loads(self.child.stdout.readline()), dtype=np.int32)

    def close(self):
        self.child.stdin.close()
        self.child.stdout.close()
        if self.child.wait():
            raise RuntimeError("Ruby ranking failed")
