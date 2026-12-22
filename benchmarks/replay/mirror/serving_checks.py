"""Stress the Ruby ranking with delayed inputs, missing vectors and exchanged interests."""

import argparse
import json
import sys
from concurrent.futures import ThreadPoolExecutor
from contextlib import ExitStack
from pathlib import Path

import numpy as np

from experiment import activity, matched_donors
from measures import Coverage, Evaluation
from neighbors import Branch, branch_input, distances, neighbors
from run import batches, unseen
from serving import window
from timeline import HOUR, Timeline, midnight, profile


def inputs(t, delayed, examples, hot, cosine, hamming):
    # Hold the discovery exclusions and fallback Hot list fixed at delivery.
    # Retrieve with the same clock used to build each reader's interests.
    delayed.advance(t.now - HOUR)
    old = [
        (u, profile(delayed.history[u], delayed.now), seen, [])
        for u, _, seen, _ in examples
    ]
    old_pool = neighbors(delayed, old, cosine, hamming)
    current_pool = neighbors(t, examples, cosine, hamming)
    local_pool = {
        seed: {"category": match["category"]} for seed, match in current_pool.items()
    }
    donors = matched_donors(examples, t.now)
    exchanged = [
        (u, examples[j][1], seen, []) for (u, _, seen, _), j in zip(examples, donors)
    ]

    def make(readers, inventory, sample, control=None):
        return branch_input(
            t,
            readers,
            hot,
            cosine,
            hamming,
            sample,
            inventory=inventory,
            control=control,
        )

    # This first condition deliberately bypasses the five-minute expiry to
    # estimate what would happen if the whole sample refreshed only hourly.
    yield "expired_60m", make(old, old_pool, window(delayed, cosine))
    for minutes in (4, 2):
        delayed.advance(t.now - minutes * 60)
        yield (
            f"profile_60m_window_{minutes}m",
            make(old, old_pool, window(delayed, cosine)),
        )
    fresh = window(t, cosine)
    yield "profile_60m_window_0m", make(old, old_pool, fresh)
    yield "no_vectors", make(examples, local_pool, window(t, None))
    yield "exchanged", make(exchanged, current_pool, fresh)
    yield "ruby", make(examples, current_pool, fresh, control="no_slot")


def evaluate(data, start, days, workers):
    cosine, hamming = distances(data["vectors"])
    result = Evaluation()
    coverage = Coverage()
    changed = 0
    delayed = Timeline(data["stories"], data["events"], data["encoded"])
    with ExitStack() as stack:
        children = []
        for _ in range(workers):
            child = Branch()
            stack.callback(child.close)
            children.append(child)
        pool = stack.enter_context(ThreadPoolExecutor(workers))
        for index, (t, examples, counts) in enumerate(batches(data, start, days, 3)):
            hot = t.sorted_by(t.hot())
            orders = {"latest": unseen(t.recent, examples)}
            pending = []
            for i, (name, payload) in enumerate(
                inputs(t, delayed, examples, hot, cosine, hamming)
            ):
                # Finish the previous request on this subprocess before reusing its pipe.
                if len(pending) == workers:
                    previous, future = pending.pop(0)
                    orders[previous] = future.result()
                pending.append((name, pool.submit(children[i % workers].rank, payload)))
            for name, future in pending:
                orders[name] = future.result()
            ranked = orders.pop("ruby")
            orders["no_slot"], orders["ruby"] = ranked[:, 0], ranked[:, 1]
            if not np.array_equal(orders["no_slot"][:, :9], orders["ruby"][:, :9]):
                raise ValueError("The quiet placement changed an earlier position")
            changed += int(np.sum(orders["no_slot"][:, 9] != orders["ruby"][:, 9]))
            result.add(t.now, examples, counts, orders)
            _, commenters = activity(t)
            coverage.add(examples, orders, Coverage.bands(t, commenters))
            if index % 16 == 0:
                print(f"Cutoff {index + 1} of {days * 8}", file=sys.stderr)
    return {
        **result.report("ruby"),
        "coverage": coverage.report(),
        "changed_tenth": changed,
    }


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("fixture", type=Path)
    parser.add_argument("--start", required=True)
    parser.add_argument("--days", type=int, default=7)
    parser.add_argument("--workers", type=int, choices=range(1, 5), default=3)
    args = parser.parse_args()
    if args.days < 1:
        parser.error("Use at least one complete day")
    with np.load(args.fixture, allow_pickle=False) as data:
        stats = evaluate(data, midnight(args.start), args.days, args.workers)
    print(json.dumps({"start": args.start, **stats}, indent=2, allow_nan=False))
