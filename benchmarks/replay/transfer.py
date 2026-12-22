"""Check how often the busy-site ranker changes the existing Q&A replay.

Run beside the XML and cached title vectors, with the mirror helpers on PYTHONPATH.
No outcomes are included in the request to the Ruby process.
"""

import argparse
import json
from collections import Counter, defaultdict
from contextlib import closing

import numpy as np
from measures import Evaluation, K
from neighbors import Branch
from serving import BACKGROUND, MIN_ACTIVE, POOL, window
from timeline import DAY, HOUR, Timeline

from build import days, inputs


def sample(cutoff, pool, questions, replies, vector_idx, vectors):
    topics = [topic for topic, age, _ in pool[:BACKGROUND] if age <= 30 * DAY]
    active = sum(
        any(cutoff - HOUR <= at < cutoff for at, _ in reversed(replies[topic]))
        for topic in topics[:POOL]
    )
    if active < MIN_ACTIVE:
        return [], []

    # Work in a dense local index. Allocate at most one window of title similarities.
    created = np.array([questions[t][0] for t in topics])
    stories = np.column_stack([np.zeros_like(created), created, created])
    events = np.array(
        [
            (i, user, at, at)
            for i, topic in enumerate(topics)
            for at, user in replies[topic]
            if cutoff - 30 * DAY <= at < cutoff
        ]
    )
    encoded = np.array([questions[t][0] if t in vector_idx else cutoff for t in topics])
    t = Timeline(stories, events, encoded)
    t.advance(cutoff)
    # Preserve the archive's tie breaks and activity from unattributed answers.
    t.recent = np.arange(len(topics))
    t.latest = np.array([cutoff - age for _, age, _ in pool[: len(topics)]])
    title_vectors = vectors[[vector_idx.get(topic, 0) for topic in topics]]
    rows, packed = window(t, title_vectors @ title_vectors.T)
    return (
        [(topics[i], quiet, data) for i, quiet, data in rows],
        [(topics[i], row) for i, row in packed],
    )


def evaluate(year, source, ranker):
    questions, _, _, events = source
    replies = defaultdict(list)
    for at, user, topic, answer in events:
        if answer and user > 0:
            replies[topic].append((at, user))

    result = Evaluation()
    for cutoff, pool, neighbors, examples, vector_idx, vectors in days(year, *source):
        activity = sample(cutoff, pool, questions, replies, vector_idx, vectors)
        profiles = [(seeds, seen) for _, seeds, seen, _ in examples]
        payload = [pool, neighbors, profiles, [], activity]
        paired = ranker.rank(json.dumps(payload, separators=(",", ":")) + "\n")
        if paired.shape != (len(examples), 2, K):
            raise ValueError("Both rankers need full lists for this comparison")
        before, after = paired[:, 0], paired[:, 1]
        changed = (before != after).any(axis=1)
        if not activity[0] and changed.any():
            raise ValueError("A sparse day changed the fallback ranking")
        latest = []
        cases = []
        for user, seeds, seen, labels in examples:
            known = set(seen)
            latest.append([t for t, _, _ in pool if t not in known][:K])
            cases.append((user, seeds, known, labels))
        counts = Counter(
            active_cutoffs=int(bool(activity[0])),
            active_cases=len(examples) if activity[0] else 0,
            changed_lists=int(changed.sum()),
        )
        result.add(
            cutoff,
            cases,
            counts,
            {"latest": np.array(latest), "branch": before, "ruby": after},
        )
    return result.report("ruby")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("year", type=int)
    parser.add_argument(
        "--comments", action="store_true", help="Treat comments as replies too"
    )
    args = parser.parse_args()
    questions, titles, tags, events = inputs()
    if args.comments:
        events = [(at, user, topic, True) for at, user, topic, _ in events]
    with closing(Branch()) as ranker:
        report = evaluate(args.year, (questions, titles, tags, events), ranker)
    print(
        json.dumps(
            {"year": args.year, "comments": args.comments, **report},
            indent=2,
            allow_nan=False,
        )
    )
