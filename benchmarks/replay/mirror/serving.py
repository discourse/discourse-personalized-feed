"""Reconstruct the bounded public inputs of the background job at a replay cutoff."""

import base64

import numpy as np
from scipy.sparse import csr_matrix

from experiment import POOL
from timeline import DAY, HOUR

BACKGROUND = 2_000
MIN_ACTIVE = 4
REPLY_LIMIT = 1_500
MAX_DISCUSSIONS = 256
MISSING = -32_768
SCALE = 10_000


def recent_replies(t, background):
    # The SQL job selects a descending, bounded history for each eligible story.
    posts = t.past(30 * DAY)
    posts = posts[np.isin(posts[:, 0], background)]
    if not len(posts):
        return posts
    order = np.argsort(posts[:, 0], kind="stable")
    topics = posts[order, 0]
    stops = np.flatnonzero(np.r_[np.diff(topics) != 0, True]) + 1
    remaining = np.repeat(stops, np.diff(np.r_[0, stops])) - np.arange(len(topics))
    return posts[np.sort(order[remaining <= REPLY_LIMIT])]


def features(t, candidates, posts):
    recent = posts[(posts[:, 2] >= t.now - 7 * DAY) & np.isin(posts[:, 0], candidates)]
    topic, author, at, _ = recent.T
    keys = author * len(t.stories) + topic
    first = np.unique(keys, return_index=True)[1]
    last = len(recent) - 1 - np.unique(keys[::-1], return_index=True)[1]
    hours = (t.now - at) / HOUR
    last = last[hours[last] <= 24]

    def count(idx, scale=None):
        weight = np.exp(-hours[idx] / scale) if scale else None
        return np.bincount(topic[idx], weights=weight, minlength=len(t.stories))

    fields = {
        "since_post": np.maximum(t.now - t.latest, 0),
        "age": np.maximum(t.now - t.stories[:, 1], 0),
        "people_15m": count(last, 0.25),
        "people_4h": count(last, 4),
        "replies_1h": count(hours <= 24, 1),
        "new_15m": count(first, 0.25),
        "new_1h": count(first, 1),
        "new_4h": count(first, 4),
        "breadth": count(first),
    }
    quiet = count(hours <= 1) == 0
    return [
        (int(i), bool(quiet[i]), {key: float(data[i]) for key, data in fields.items()})
        for i in candidates
    ]


def participation(t, background, candidates, posts):
    topic, author = posts[:, :2].T
    edges = csr_matrix(
        (np.ones(len(topic)), (topic, author)),
        shape=(len(t.stories), int(author.max(initial=0)) + 1),
    )
    edges.data.fill(1)
    sizes = np.diff(edges.indptr)
    breadth = np.bincount(edges.indices)
    edges.data[breadth[edges.indices] > MAX_DISCUSSIONS] = 0
    edges.eliminate_zeros()
    seed, active = edges[background], edges[candidates].T
    support = (seed @ active).toarray()
    seed.data /= np.sqrt(breadth[seed.indices])
    common = (seed @ active).toarray()
    norm = np.sqrt((sizes[background, None] + 10.0) * (sizes[candidates] + 10.0))
    supported = (support >= 2) & (background[:, None] != candidates)
    return np.where(supported, common / norm, 0)


def window(t, cosine):
    background = t.recent[t.latest[t.recent] >= t.now - 30 * DAY][:BACKGROUND]
    candidates = background[:POOL]
    posts = recent_replies(t, background)
    rows = features(t, candidates, posts)
    if sum(not quiet for _, quiet, _ in rows) < MIN_ACTIVE:
        return [], []
    common = participation(t, background, candidates, posts)
    values = np.zeros((*common.shape, 2), dtype="<i2")
    values[:, :, 1] = np.rint(SCALE * common)
    values[:, :, 0] = MISSING
    valid = t.live & (t.encoded < t.now)
    seeds = valid[background]
    if cosine is not None and seeds.any():
        scores = cosine[np.ix_(background, candidates)]
        centered = scores - scores[seeds].mean(axis=0)
        ready = seeds[:, None] & valid[candidates] & (background[:, None] != candidates)
        values[:, :, 0][ready] = np.rint(SCALE * centered[ready])
    pairs = [
        (int(i), base64.b64encode(row).decode("ascii"))
        for i, row in zip(background, values)
    ]
    return rows, pairs
