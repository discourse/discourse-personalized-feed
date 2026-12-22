"""A research-only, short-horizon reranker. No online configuration or model is changed."""

import numpy as np
from scipy.optimize import minimize
from scipy.sparse import csr_matrix

from timeline import DAY, HOUR

POOL = 128
CONTEXT = (
    "recency",
    "age",
    "people_15m",
    "people_4h",
    "posts_1h",
    "new_15m",
    "new_1h",
    "new_4h",
    "breadth",
)
CONTENT = ("mean_similarity", "peak_similarity")
OVERLAP = ("mean_overlap", "peak_overlap")
MODELS = {
    "pace": CONTEXT,
    "pace_vectors": CONTEXT + CONTENT,
    "pace_replies": CONTEXT + OVERLAP,
    "personal": CONTEXT + CONTENT + OVERLAP,
}


def activity(t):
    # A person contributes once, at the time of their most recent visible reply.
    posts = t.past(DAY)
    topics, users, at, _ = posts.T
    n = len(t.stories)
    _, index = np.unique((users * n + topics)[::-1], return_index=True)
    index = len(posts) - 1 - index
    elapsed = (t.now - at) / HOUR
    hours = elapsed[index]

    def people(weight):
        return np.bincount(topics[index], weights=weight, minlength=n)

    features = {
        "recency": np.log1p(np.maximum(t.now - t.latest, 0) / 600),
        "age": np.log1p(np.maximum(t.now - t.stories[:, 1], 0) / HOUR),
        "posts_1h": np.log1p(
            np.bincount(topics, weights=np.exp(-elapsed), minlength=n)
        ),
    }
    for name, scale in (("people_15m", 0.25), ("people_4h", 4)):
        features[name] = np.log1p(people(np.exp(-hours / scale)))
    # Distinguish new arrivals from a long back-and-forth between regulars.
    recent = t.past(7 * DAY)
    _, earliest = np.unique(recent[:, 1] * n + recent[:, 0], return_index=True)
    first_topics = recent[earliest, 0]
    first_hours = (t.now - recent[earliest, 2]) / HOUR
    for name, scale in (("new_15m", 0.25), ("new_1h", 1), ("new_4h", 4)):
        fresh = np.bincount(
            first_topics, weights=np.exp(-first_hours / scale), minlength=n
        )
        features[name] = np.log(0.25 + fresh)
    features["breadth"] = np.log1p(np.bincount(first_topics, minlength=n))
    return features, people(hours <= 1)


def shared(t, candidates):
    # A single person has less influence when they participate everywhere.
    topic, user, _, _ = t.past(30 * DAY).T
    if not len(user):
        return np.zeros((len(t.stories), len(candidates)))
    edges = csr_matrix(
        (np.ones(len(topic), dtype=np.float32), (topic, user)),
        shape=(len(t.stories), int(user.max()) + 1),
    )
    edges.data.fill(1)
    size = np.diff(edges.indptr)
    breadth = np.bincount(edges.indices)
    # A pair gets one inverse square root of a shared participant's breadth.
    edges.data /= np.sqrt(np.maximum(1, breadth[edges.indices])) ** 0.5
    common = (edges[candidates] @ edges.T).toarray().T
    return common / np.sqrt((size[:, None] + 10.0) * (size[candidates] + 10.0))


def profiles(examples):
    ids = np.zeros((len(examples), 12), dtype=np.int32)
    weights = np.zeros_like(ids, dtype=np.float32)
    for i, (_, seeds, _, _) in enumerate(examples):
        for j, (weight, topic) in enumerate(seeds):
            ids[i, j], weights[i, j] = topic, weight
    return ids, weights


def matched_donors(examples, now):
    # Random cycles within seed count hold time and profile size fixed.
    sizes = np.array([len(x[1]) for x in examples])
    rng = np.random.default_rng(now)
    order = np.arange(len(examples))
    for size in np.unique(sizes):
        idx = np.flatnonzero(sizes == size)
        idx = rng.permutation(sorted(idx, key=lambda i: examples[i][0]))
        order[idx] = np.roll(idx, 1)
    return order


def affinity(seeds, weights, candidates, cosine, overlap, valid, center):
    # Exclude an identical story even in the swapped-profile placebo.
    different = seeds[:, :, None] != candidates
    support = weights[:, :, None] * different
    has_vector = valid[seeds, None] & valid[candidates]
    similarity = cosine[seeds[:, :, None], candidates] - center
    connection = overlap[seeds]

    def pool(values, w):
        mean = (values * w).sum(axis=1) / np.maximum(w.sum(axis=1), 1e-9)
        # A profile with all 12 slots in use must have the same neutral floor as a padded one.
        peak = np.max(values, axis=1, where=w > 0, initial=0)
        return mean, peak

    mean, peak = pool(similarity, support * has_vector)
    common, strongest = pool(connection, support)
    return {
        "mean_similarity": mean * 10,
        "peak_similarity": peak * 10,
        "mean_overlap": common * 100,
        "peak_overlap": strongest * 100,
    }


def design(t, examples, cosine, context, placebo=False):
    candidates = t.recent[:POOL]
    if len(candidates) != POOL:
        raise ValueError("Not enough stories")
    allowed = np.ones((len(examples), POOL), dtype=bool)
    position = {topic: j for j, topic in enumerate(candidates.tolist())}
    for i, (_, _, seen, _) in enumerate(examples):
        allowed[i, [position[topic] for topic in seen if topic in position]] = False
    if np.min(allowed.sum(axis=1)) < 10:
        raise ValueError("Not enough eligible candidates for this profile")
    overlap = shared(t, candidates)
    valid = t.live & (t.encoded < t.now)
    background = t.recent[valid[t.recent]][:2000]
    center = (
        cosine[np.ix_(background, candidates)].mean(axis=0) if len(background) else 0
    )
    seeds, weights = profiles(examples)

    def make(idx):
        values = {key: context[key][candidates] for key in CONTEXT}
        values.update(
            affinity(
                seeds[idx], weights[idx], candidates, cosine, overlap, valid, center
            )
        )
        return values

    return (
        candidates,
        allowed,
        make(slice(None)),
        make(matched_donors(examples, t.now)) if placebo else None,
    )


def order(candidates, allowed, values, weights):
    logits = sum(values[k] * w for k, w in weights.items())
    ranked = np.argsort(-np.where(allowed, logits, -np.inf), axis=1, kind="stable")
    return candidates[ranked[:, :10]]


def fit(x, y, allowed, keys):
    # Conditional choice among the same eligible 128-story pool used at evaluation.
    # Normalize across a reader's positive topics. Ineligible labels remain misses at test time.
    n = len(y)
    if not n:
        raise ValueError("No training labels in the candidate pool")
    a = x.reshape(-1, len(keys))
    observed = a.T @ y.ravel() / n

    def objective(params):
        logits = (a @ params).reshape(y.shape)
        logits[~allowed] = -np.inf
        maximum = logits.max(axis=1)
        scores = np.exp(logits - maximum[:, None])
        normalizer = scores.sum(axis=1)
        loss = np.mean(maximum + np.log(normalizer)) - observed @ params
        change = a.T @ (scores / normalizer[:, None]).ravel() / n - observed
        return loss + 0.0005 * params @ params, change + 0.001 * params

    result = minimize(objective, np.zeros(len(keys)), jac=True, method="L-BFGS-B")
    if not result.success:
        raise ValueError(result.message)
    return dict(zip(keys, np.round(result.x, 6).tolist()))
