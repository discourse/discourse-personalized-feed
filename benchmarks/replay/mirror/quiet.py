"""Check a conditional or guaranteed quiet-story slot in a later, separate week."""

import argparse
import json
from collections import Counter, defaultdict
from pathlib import Path

import numpy as np

from experiment import activity, design, order
from measures import Evaluation, K
from neighbors import distances
from run import batches, unseen
from timeline import DAY, midnight


def quiet_orders(candidates, mask, features, weights, replies):
    scores = sum(features[key] * w for key, w in weights.items())
    standard = order(candidates, mask, features, weights)
    already_quiet = np.any(replies[standard] == 0, axis=1)
    quiet = mask & (replies[candidates] == 0)
    rows = np.arange(len(standard))
    best = np.argmax(np.where(quiet, scores, -np.inf), axis=1)
    last = np.argmax(candidates == standard[:, -1, None], axis=1)
    margin = scores[rows, best] - scores[rows, last]

    def replace(eligible):
        revised = standard.copy()
        revised[eligible, -1] = candidates[best[eligible]]
        return revised

    use = quiet.any(axis=1) & ~already_quiet
    return {
        "personal": standard,
        "guard": replace(use & (margin >= -np.log(2.0))),
        "hard": replace(use),
    }


def evaluate_quiet(data, report, start, days, cosine):
    result = Evaluation()
    targets = slots = 0
    exposure, found, changed = Counter(), Counter(), Counter()
    stories = defaultdict(set)
    for t, xs, counts in batches(data, start, days, 3):
        context, replies = activity(t)
        pool, mask, values, _ = design(t, xs, cosine, context)
        orders = {
            "latest": unseen(t.recent, xs),
            "hot": unseen(t.sorted_by(t.hot()), xs),
        }
        orders.update(
            quiet_orders(pool, mask, values, report["weights"]["personal"], replies)
        )
        result.add(t.now, xs, counts, orders)
        slots += K * len(xs)
        quiet = [
            (i, s)
            for i, (_, _, _, labels) in enumerate(xs)
            for s in labels
            if replies[s] == 0
        ]
        targets += len(quiet)
        for key, picks in orders.items():
            found[key] += sum(s in picks[i] for i, s in quiet)
            exposure[key] += int((replies[picks] == 0).sum())
            changed[key] += int((picks[:, -1] != orders["personal"][:, -1]).sum())
            stories[key].update(picks.ravel().tolist())

    summary = result.report()
    summary.update(quiet_targets=targets, slots=slots)
    for key, model in summary["cohorts"]["all"]["models"].items():
        model.update(
            quiet_hits=found[key],
            quiet_share=exposure[key] / slots,
            quiet_recall=found[key] / targets if targets else None,
            distinct_stories=len(stories[key]),
        )
        if key in ("guard", "hard"):
            model["changed"] = changed[key]
    return summary


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("fixture", type=Path)
    parser.add_argument("report", type=Path)
    parser.add_argument("--start", required=True)
    parser.add_argument("--days", type=int, default=7)
    args = parser.parse_args()
    report = json.loads(args.report.read_text())
    start = midnight(args.start)
    if args.days < 1 or start < midnight(report["start"]) + report["days"] * DAY:
        parser.error("Choose a separate period after the main test")
    with np.load(args.fixture, allow_pickle=False) as data:
        if data["events"][:, 3].max() < start + (args.days + 1) * DAY:
            parser.error("Allow at least one extra day for imports")
        cosine, _ = distances(data["vectors"])
        summary = evaluate_quiet(data, report, start, args.days, cosine)
    print(json.dumps(summary, indent=2, allow_nan=False))
