"""Advance by import time. Judge first comments by their original publication time."""

from collections import Counter, defaultdict
from datetime import UTC, datetime

import numpy as np

HOUR = 3600
DAY = 24 * HOUR


def midnight(day):
    return int(datetime.fromisoformat(day).replace(tzinfo=UTC).timestamp())


def first_comments(events, stories):
    # A later reply on the same story cannot turn a previous participant into a discovery.
    topic, author, published, _ = events.T
    order = np.lexsort((published, author, topic))
    distinct = np.r_[True, (np.diff(topic[order]) != 0) | (np.diff(author[order]) != 0)]
    first = events[order[distinct]]
    other = first[first[:, 1] != stories[first[:, 0], 0]]
    return other[np.argsort(other[:, 2], kind="stable")]


def profile(history, now):
    weights = Counter()
    for topic, at in sorted(history, key=lambda e: -e[1])[:300]:
        if at < now - 30 * DAY:
            break
        weights[topic] += 0.5 ** (1 + (now - at) / (14 * DAY))
    return sorted(((min(1.0, w / 4), t) for t, w in weights.items()), reverse=True)[:12]


class Timeline:
    def __init__(self, stories, events, encoded):
        self.stories = stories
        self.encoded = encoded
        self.first = first_comments(events, stories)
        self.published = events[events[:, 2].argsort(kind="stable")]
        self.arrivals = events[events[:, 3].argsort(kind="stable")]
        self.owners = defaultdict(set)
        for t, (user, _, _) in enumerate(stories):
            self.owners[int(user)].add(t)
        self.latest = stories[:, 1].copy()
        self.history = defaultdict(list)
        self.position = self.now = 0

    def advance(self, now):
        if now < self.now:
            raise ValueError("Time must advance monotonically")
        self.now = now
        stop = self.arrivals[:, 3].searchsorted(now)
        arrivals = self.arrivals[self.position : stop]
        np.maximum.at(self.latest, arrivals[:, 0], arrivals[:, 2])
        for topic, user, at, _ in arrivals.tolist():
            self.history[user].append((topic, at))
        self.position = stop
        self.live = self.stories[:, 2] < now
        self.active = np.flatnonzero(self.live & (self.latest >= now - 365 * DAY))
        # Higher topic IDs break ties, including ties on a single import pass.
        self.recent = self.active[
            np.argsort(self.latest[self.active], kind="stable")[::-1]
        ]

    def past(self, seconds):
        lower, upper = self.published[:, 2].searchsorted([self.now - seconds, self.now])
        segment = self.published[lower:upper]
        return segment[segment[:, 3] < self.now]

    def examples(self, horizon):
        if self.now + horizon > self.arrivals[-1, 3]:
            raise ValueError("The outcome window extends past the last import")
        lower, upper = self.first[:, 2].searchsorted([self.now, self.now + horizon])
        targets = defaultdict(list)
        for topic, user, _, _ in self.first[lower:upper].tolist():
            if self.live[topic] and self.latest[topic] >= self.now - 365 * DAY:
                targets[user].append(topic)
        examples = []
        for user, labels in targets.items():
            history = self.history[user]
            seeds = profile(history, self.now)
            if seeds:
                seen = {t for t, _ in history} | {
                    t for t in self.owners[user] if self.live[t]
                }
                examples.append((user, seeds, seen, labels))
        counts = {
            "first_comments": int(upper - lower),
            "on_available_stories": sum(map(len, targets.values())),
            "eligible_windows": len(targets),
            "warm_windows": len(examples),
            "warm_labels": sum(len(x[3]) for x in examples),
        }
        return examples, counts

    def hot(self):
        # Core's TopicHotScore with zero likes, recomputed now instead of in batches.
        posts = self.past(7 * DAY)
        stories = np.flatnonzero(self.live & (self.stories[:, 1] >= self.now - 7 * DAY))
        topics = np.r_[stories, posts[:, 0]]
        users = np.r_[self.stories[stories, 0], posts[:, 1]]
        published = np.r_[self.stories[stories, 1], posts[:, 2]]
        ids = np.unique(users * len(self.stories) + topics) % len(self.stories)
        posters = np.bincount(ids, minlength=len(self.stories))
        first = np.full(len(self.stories), self.now)
        np.minimum.at(first, topics, published)
        return np.maximum(posters - 1, 0) / (2 + (self.now - first) / HOUR) ** 1.2

    def sorted_by(self, scores):
        return self.recent[np.argsort(-scores[self.recent], kind="stable")]
