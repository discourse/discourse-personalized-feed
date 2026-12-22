"""Fit and test on disjoint, complete UTC periods. Write only aggregate JSON."""

import argparse
import json
import os
import sys
from collections import deque
from concurrent.futures import ThreadPoolExecutor
from contextlib import ExitStack
from itertools import islice
from pathlib import Path

import numpy as np

from experiment import MODELS, activity, design, fit, order
from measures import Coverage, Evaluation, K
from neighbors import Branch, branch_input, distances
from serving import window
from timeline import DAY, HOUR, Timeline, midnight


def batches(data, start, days, hours):
    timeline = Timeline(data["stories"], data["events"], data["encoded"])
    for now in range(start, start + days * DAY, hours * HOUR):
        timeline.advance(now)
        examples, counts = timeline.examples(hours * HOUR)
        if not examples:
            raise ValueError(
                "A cutoff had no eligible contributors. Check dates and mirror activity."
            )
        yield timeline, examples, counts


def train(data, start, days, cosine):
    keys = MODELS["personal"]
    blocks = []
    for t, examples, _ in batches(data, start, days, 3):
        context, _ = activity(t)
        candidates, allowed, values, _ = design(t, examples, cosine, context)
        x = np.stack([np.broadcast_to(values[k], allowed.shape) for k in keys], axis=-1)
        y = np.zeros(allowed.shape)
        positions = {s: j for j, s in enumerate(candidates.tolist())}
        for row, (_, _, _, labels) in enumerate(examples):
            for story in labels:
                if story in positions:
                    y[row, positions[story]] = 1
        if not allowed[y > 0].all():
            raise ValueError("A target was already known")
        keep = y.any(axis=1)
        target = y[keep]
        blocks.append(
            (x[keep], target / target.sum(axis=1, keepdims=True), allowed[keep])
        )
    x, target, allowed = (np.concatenate(columns) for columns in zip(*blocks))
    del blocks
    models = {}
    for name, subset in MODELS.items():
        fields = np.ascontiguousarray(x[:, :, [keys.index(k) for k in subset]])
        models[name] = fit(fields, target, allowed, subset)
    return models


def unseen(raw, examples):
    ranking = raw.tolist()
    return np.asarray(
        [
            list(islice((s for s in ranking if s not in seen), K))
            for _, _, seen, _ in examples
        ]
    )


def alternatives(t, examples, hot, cosine, weights):
    context, velocity = activity(t)
    candidates, allowed, values, swapped = design(
        t, examples, cosine, context, placebo=True
    )
    picks = {
        "latest": unseen(t.recent, examples),
        "hot": unseen(hot, examples),
        "velocity": unseen(t.sorted_by(velocity), examples),
        "decay": unseen(t.sorted_by(context["people_15m"]), examples),
    }
    for name, coef in weights.items():
        picks[name] = order(candidates, allowed, values, coef)
    picks["swapped"] = order(candidates, allowed, swapped, weights["personal"])
    return picks, Coverage.bands(t, velocity)


def evaluate(
    data, start, days, hours, cosine, hamming, weights, workers, serving=False
):
    result = Evaluation()
    coverage = Coverage()
    queue = deque()

    def consume():
        now, examples, counts, picks, bands, future = queue.popleft()
        orders = future.result()
        if serving:
            picks["branch"], picks["ruby"] = orders[:, 0], orders[:, 1]
        else:
            picks["branch"] = orders
        result.add(now, examples, counts, picks)
        coverage.add(examples, picks, bands)

    # Overlap CPU work in the Ruby scorer with the next Python cutoff. Each child
    # receives one request at a time, in the same order regardless of worker count.
    with ExitStack() as stack:
        children = []
        for _ in range(workers):
            child = Branch()
            stack.callback(child.close)
            children.append(child)
        pool = stack.enter_context(ThreadPoolExecutor(workers))
        for i, (t, examples, counts) in enumerate(batches(data, start, days, hours)):
            if len(queue) == workers:
                consume()
            hot = t.sorted_by(t.hot())
            payload = branch_input(
                t,
                examples,
                hot,
                cosine,
                hamming,
                window(t, cosine) if serving else None,
            )
            future = pool.submit(children[i % workers].rank, payload)
            picks, bands = alternatives(t, examples, hot, cosine, weights)
            queue.append((t.now, examples, counts, picks, bands, future))
            if i % 32 == 0:
                print(
                    f"{hours} h, cutoff {i + 1} of {days * 24 // hours}",
                    file=sys.stderr,
                )
        while queue:
            consume()
    return {
        **result.report("ruby" if serving else "personal"),
        "coverage": coverage.report(),
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("fixture", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--fit-start", required=True)
    parser.add_argument("--fit-days", type=int, default=14)
    parser.add_argument("--start", required=True)
    parser.add_argument("--days", type=int, default=28)
    parser.add_argument(
        "--hours", type=int, nargs="+", choices=[1, 3, 24], default=[3, 24, 1]
    )
    parser.add_argument("--workers", type=int, choices=range(1, 5), default=3)
    parser.add_argument(
        "--serving",
        action="store_true",
        help="Compare the Ruby serving code with the historical branch and fitted prototype",
    )
    args = parser.parse_args()
    os.umask(0o077)
    fit_start = midnight(args.fit_start)
    start = midnight(args.start)
    if args.fit_days < 1 or args.days < 1 or fit_start + args.fit_days * DAY > start:
        parser.error("Use complete, non-overlapping fit and test periods in order")
    if args.output.exists():
        parser.error("Choose a new output path")
    with np.load(args.fixture, allow_pickle=False) as data:
        if data["stories"][:, 2].min() > fit_start - 30 * DAY:
            parser.error("Allow 30 days of history before fitting")
        if data["events"][:, 3].max() < start + (args.days + 1) * DAY:
            parser.error("Allow at least one extra day after evaluation for imports")
        cosine, hamming = distances(data["vectors"])
        weights = train(data, fit_start, args.fit_days, cosine)
        report = {
            "fit_start": args.fit_start,
            "fit_days": args.fit_days,
            "start": args.start,
            "days": args.days,
            "weights": weights,
            "hours": {},
        }
        for hours in args.hours:
            report["hours"][str(hours)] = evaluate(
                data,
                start,
                args.days,
                hours,
                cosine,
                hamming,
                weights,
                args.workers,
                args.serving,
            )
    with args.output.open("x") as out:
        json.dump(report, out, indent=2, allow_nan=False)
        out.write("\n")


if __name__ == "__main__":
    main()
