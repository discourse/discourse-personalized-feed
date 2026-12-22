"""Build time-ordered replay fixtures from a local Stack Exchange site dump.

Run in a disposable directory outside the plugin. No posts, reader IDs or
embeddings are sent to a service. This produces no production artifacts.
"""

import argparse
import json
import math
import re
import sys
from collections import Counter, defaultdict, deque
from datetime import UTC, datetime
from pathlib import Path

import numpy as np
import onnxruntime
from lxml import etree
from tokenizers import Tokenizer

DAY = 86400


def rows(name):
    for _, row in etree.iterparse(f"{name}.xml", tag="row", resolve_entities=False):
        yield row.attrib
        row.clear()
        while row.getprevious() is not None:
            del row.getparent()[0]


def timestamp(value):
    return int(datetime.fromisoformat(value).replace(tzinfo=UTC).timestamp())


def inputs():
    questions, parents, events = {}, {}, []
    for row in rows("Posts"):
        post = int(row["Id"])
        date = timestamp(row["CreationDate"])
        user = int(row.get("OwnerUserId", "0"))
        if row["PostTypeId"] == "1":
            questions[post] = (date, user)
            parents[post] = post
        elif row["PostTypeId"] == "2":
            parents[post] = int(row["ParentId"])
            events.append((date, user, parents[post], True))
    for row in rows("Comments"):
        topic = parents.get(int(row["PostId"]))
        if topic:
            events.append(
                (
                    timestamp(row["CreationDate"]),
                    int(row.get("UserId", "0")),
                    topic,
                    False,
                )
            )

    # Never use the end-of-dump title, tags, votes, edit time or last answer.
    titles, tags = {}, {}
    for row in rows("PostHistory"):
        topic = int(row["PostId"])
        if topic not in questions:
            continue
        kind = row["PostHistoryTypeId"]
        if (
            kind in ("1", "3")
            and timestamp(row["CreationDate"]) <= questions[topic][0] + 1
        ):
            text = row.get("Text", "")
            if kind == "1":
                titles[topic] = text
            else:
                tags[topic] = set(re.findall(r"[^<>|]+", text))
    print(
        f"{len(questions)} questions, {len(titles)} initial titles, {len(tags)} tag sets, {len(events)} events",
        file=sys.stderr,
    )
    return questions, titles, tags, sorted(events)


def embed(titles):
    tokenizer = Tokenizer.from_file("tokenizer.json")
    tokenizer.enable_padding()
    tokenizer.enable_truncation(max_length=256)
    config = onnxruntime.SessionOptions()
    config.intra_op_num_threads = 4
    model = onnxruntime.InferenceSession(
        "model.onnx", sess_options=config, providers=["CPUExecutionProvider"]
    )
    ids = sorted(titles)
    vectors = []
    for i in range(0, len(ids), 64):
        batch = tokenizer.encode_batch([titles[j] for j in ids[i : i + 64]])
        mask = np.asarray([x.attention_mask for x in batch], dtype=np.int64)
        values = {
            "input_ids": np.asarray([x.ids for x in batch], dtype=np.int64),
            "token_type_ids": np.asarray([x.type_ids for x in batch], dtype=np.int64),
            "attention_mask": mask,
        }
        hidden = model.run(None, values)[0]
        pooled = (hidden * mask[:, :, None].astype(np.float32)).sum(axis=1)
        vectors.append(
            pooled / np.maximum(np.linalg.norm(pooled, axis=1, keepdims=True), 1e-9)
        )
        if i % 3200 == 0:
            print(f"Embedded {i} of {len(ids)} titles", file=sys.stderr)
    np.savez("titles.npz", ids=ids, vectors=np.concatenate(vectors))


def retrieve(
    seeds,
    recent,
    activity,
    tags,
    histories,
    fans,
    popularity,
    vector_idx,
    vectors,
    cutoff,
):
    # Keep the same quotas as TopicActivity. Music has ample supply in each band.
    windows = (30, 180, 365)
    bands = {}
    for topic in recent:
        age = cutoff - activity[topic]
        bands[topic] = next(i for i, days in enumerate(windows) if age <= days * DAY)
    limits = (30, 20, 10)
    candidate_ids = np.asarray([t for t in recent if t in vector_idx], dtype=int)
    band_indices = [
        np.asarray([i for i, t in enumerate(candidate_ids) if bands[t] == b], dtype=int)
        for b in range(3)
    ]
    nearest = {}
    valid = [t for t in seeds if t in vector_idx]
    if valid:
        similarity = (
            vectors[[vector_idx[t] for t in valid]]
            @ vectors[[vector_idx[t] for t in candidate_ids]].T
        )
        for seed, scores in zip(valid, similarity):
            scores[candidate_ids == seed] = -np.inf
            chosen = []
            for subset, limit in zip(band_indices, limits):
                indices = subset[np.argsort(-scores[subset], kind="stable")[:limit]]
                chosen.extend(i for i in indices if candidate_ids[i] != seed)
            nearest[seed] = [
                int(candidate_ids[i])
                for i in sorted(chosen, key=lambda i: (-scores[i], -candidate_ids[i]))
            ]

    neighbors = {}
    for seed in seeds:
        # A participation is only a proxy for a like. Cap per-reader histories
        # before deduplicating them, then require two independent supporters.
        supporters = list(
            dict.fromkeys(
                u for at, u in reversed(fans[seed]) if at >= cutoff - 180 * DAY
            )
        )[:200]
        support, weighted = Counter(), Counter()
        for user in supporters:
            items = {t for at, t in histories[user] if at >= cutoff - 180 * DAY}
            if not items:
                continue
            weight = 1 / math.sqrt(len(items))
            for t in items:
                if t != seed and t in bands:
                    support[t] += 1
                    weighted[t] += weight
        graph = []
        for t, n in support.items():
            if n >= 2:
                score = weighted[t] / math.sqrt(max(popularity[t], n)) * n / (n + 3)
                graph.append((score, t))
        collaborative = []
        taken = Counter()
        for _, t in sorted(graph, reverse=True):
            if taken[bands[t]] < limits[bands[t]]:
                collaborative.append(t)
                taken[bands[t]] += 1

        shared = [
            t
            for t in recent[:300]
            if bands[t] == 0
            and t != seed
            and tags.get(seed, set()) & tags.get(t, set())
        ]
        neighbors[seed] = {
            "semantic": nearest.get(seed, []),
            "collaborative": collaborative,
            "tag": shared[:15],
        }
    return neighbors


def days(year, questions, titles, tags, events):
    if not Path("titles.npz").is_file():
        embed(titles)
    with np.load("titles.npz") as data:
        vectors = data["vectors"]
        vector_idx = {int(t): i for i, t in enumerate(data["ids"])}
    if set(vector_idx) != set(titles):
        raise ValueError("Remove stale titles.npz and run again.")
    start = timestamp(f"{year}-01-01")
    stop = timestamp(f"{year + 1}-01-01")
    if events[-1][0] < stop:
        raise ValueError("Use a full year before the archive cutoff.")
    # Advance the global clock once per day. Future answers never enter a
    # history, activity timestamp, popularity count or candidate list.
    created = deque(sorted((date, t) for t, (date, _) in questions.items()))
    stream = deque(events)
    activity, readers = {}, {}
    histories = defaultdict(lambda: deque(maxlen=200))
    fans = defaultdict(lambda: deque(maxlen=1000))
    profile = defaultdict(lambda: deque(maxlen=300))
    seen = defaultdict(set)
    popularity = Counter()
    counts = Counter()
    for cutoff in range(start, stop, DAY):
        while created and created[0][0] < cutoff:
            at, t = created.popleft()
            activity[t] = at
            seen[questions[t][1]].add(t)
        while stream and stream[0][0] < cutoff:
            at, user, t, answer = stream.popleft()
            if t not in activity:
                continue
            if answer:
                activity[t] = at
            if user > 0:
                seen[user].add(t)
                histories[user].append((at, t))
                fans[t].append((at, user))
                profile[user].append((at, t))
                popularity[t] += 1

        targets = defaultdict(set)
        valid = {t for t, at in activity.items() if at >= cutoff - 365 * DAY}
        for at, user, t, _ in stream:
            if at >= cutoff + DAY:
                break
            if user > 0 and t not in seen[user]:
                counts["first_time_events"] += 1
                if t in valid:
                    targets[user].add(t)
        examples, seeds = [], set()
        for user, labels in targets.items():
            counts["eligible_days"] += 1
            scores = Counter()
            for at, t in profile[user]:
                if at >= cutoff - 30 * DAY:
                    scores[t] += 0.5 * 0.5 ** ((cutoff - at) / (14 * DAY))
            if not scores:
                continue
            interest = sorted(
                ((min(1.0, w / 4), t) for t, w in scores.items()), reverse=True
            )[:12]
            seeds.update(t for _, t in interest)
            counts["warm_days"] += 1
            counts["labels"] += len(labels)
            examples.append(
                [
                    readers.setdefault(user, len(readers)),
                    interest,
                    sorted(seen[user] & valid),
                    sorted(labels),
                ]
            )
        if not examples:
            continue
        recent = sorted(valid, key=lambda t: (activity[t], t), reverse=True)
        neighbors = retrieve(
            sorted(seeds),
            recent,
            activity,
            tags,
            histories,
            fans,
            popularity,
            vector_idx,
            vectors,
            cutoff,
        )
        # Use local integer keys for author repetition. Never write user names or post text.
        authors = {}
        pool = [
            [t, cutoff - activity[t], authors.setdefault(questions[t][1], len(authors))]
            for t in recent
        ]
        yield cutoff, pool, neighbors, examples, vector_idx, vectors
    print(f"{year}: {dict(counts)}, {len(readers)} readers", file=sys.stderr)


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("year", type=int)
    for _, pool, neighbors, examples, _, _ in days(parser.parse_args().year, *inputs()):
        print(json.dumps([pool, neighbors, examples], separators=(",", ":")))
