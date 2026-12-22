"""Sensitivity to stale activity versus stale interests on the same three-hour cases."""

import argparse
import json
from pathlib import Path

import numpy as np

from experiment import activity, design, order
from measures import Evaluation
from neighbors import distances
from run import batches, unseen
from timeline import Timeline, midnight, profile


def predict(state, examples, cosine, weights):
    context, _ = activity(state)
    ids, mask, features, _ = design(state, examples, cosine, context)
    personal = order(ids, mask, features, weights["personal"])
    # A delayed profile may predate a first-ever reply. Serve activity alone in that case.
    cold = [i for i, x in enumerate(examples) if not x[1]]
    if cold:
        personal[cold] = order(ids, mask, features, weights["pace"])[cold]
    return personal


def evaluate_lags(data, report, cosine):
    result = Evaluation()
    state = Timeline(data["stories"], data["events"], data["encoded"])
    start = midnight(report["start"])
    for current, examples, counts in batches(data, start, report["days"], 3):
        orders = {"latest": unseen(current.recent, examples)}
        # Exclude prior participation at delivery in every condition, even when the
        # candidate list is stale. Never admit a more recent seed than the active clock.
        for minutes in (60, 30, 15, 5, 0):
            state.advance(current.now - minutes * 60)
            histories = [
                (user, profile(state.history[user], state.now), seen, labels)
                for user, _, seen, labels in examples
            ]
            if minutes == 60:
                hourly = histories
            key = f"both_{minutes}m" if minutes else "personal"
            orders[key] = predict(state, histories, cosine, report["weights"])
            if minutes in (5, 0):
                key = f"profile_60m_activity_{minutes}m"
                orders[key] = predict(state, hourly, cosine, report["weights"])
        result.add(current.now, examples, counts, orders)
    return result.report()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("fixture", type=Path)
    parser.add_argument("report", type=Path)
    args = parser.parse_args()
    report = json.loads(args.report.read_text())
    with np.load(args.fixture, allow_pickle=False) as data:
        cosine, _ = distances(data["vectors"])
        results = evaluate_lags(data, report, cosine)
    expected = report["hours"]["3"]["cohorts"]["all"]["models"]["personal"]
    if (
        results["cohorts"]["all"]["models"]["personal"]["hit_windows"]
        != expected["hit_windows"]
    ):
        raise ValueError("The fresh predictions differ from the supplied run")
    print(json.dumps(results, indent=2, allow_nan=False))
