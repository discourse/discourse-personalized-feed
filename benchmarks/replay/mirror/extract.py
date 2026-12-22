"""Read an HN mirror's local pg_dump as data. Never run SQL or restore a site."""

import argparse
import gzip
import os
import re
from datetime import UTC, datetime
from operator import itemgetter
from pathlib import Path

import numpy as np

NULL = rb"\N"
COPY = re.compile(rb'COPY (?:public\.)?"?(\w+)"? \(([^)]+)\) FROM stdin;\n')
CATALOG = {
    "categories": "id read_restricted topic_id",
    "shared_drafts": "topic_id category_id",
    "topic_custom_fields": "topic_id name created_at",
    "topics": "id category_id archetype visible deleted_at closed archived user_id created_at like_count",
    "users": "id staged",
    "site_settings": "name value",
    "embedding_definitions": "id version dimensions pg_function",
    "topic_tags": "topic_id tag_id",
}
ACTIVITY = {
    "ai_topics_embeddings": "topic_id model_id model_version strategy_id strategy_version updated_at embeddings",
    "post_custom_fields": "post_id name created_at",
    "posts": "id topic_id user_id post_number post_type hidden user_deleted deleted_at created_at",
}


def rows(path, tables):
    """Project COPY columns by name. Unselected tables and free text stay out of the fixture."""
    found = set()
    with gzip.open(path, "rb") as stream:
        for header in stream:
            if not header.startswith(b"COPY "):
                continue
            match = COPY.fullmatch(header)
            if match is None:
                raise ValueError(
                    "Unsupported COPY header, expected a plain Discourse backup"
                )
            table = match[1].decode()
            if table not in tables:
                continue
            if table in found:
                raise ValueError(f"Duplicate COPY for {table}")
            found.add(table)
            columns = match[2].decode().replace('"', "").split(", ")
            take = itemgetter(*(columns.index(k) for k in tables[table].split()))
            for raw in stream:
                if raw == b"\\.\n":
                    break
                values = raw[:-1].split(b"\t")
                if len(values) != len(columns):
                    raise ValueError(f"Invalid row in {table}")
                yield table, take(values)
            else:
                raise ValueError(f"Truncated COPY for {table}")
    if tables.keys() - found:
        raise ValueError(f"Missing tables: {sorted(tables.keys() - found)}")


def timestamp(value):
    date = datetime.fromisoformat(value.decode("ascii"))
    return int((date if date.tzinfo else date.replace(tzinfo=UTC)).timestamp())


def catalog(path, category):
    public = False
    omitted, tagged, staged = set(), set(), set()
    imported, candidates, models, settings = {}, {}, {}, {}
    for table, r in rows(path, CATALOG):
        if table == "categories" and int(r[0]) == category:
            public = r[1] == b"f"
            if r[2] != NULL:
                omitted.add(int(r[2]))
        elif table == "shared_drafts":
            omitted.add(int(r[0]))
        elif table == "topic_custom_fields" and r[1] == b"hn_id":
            imported[int(r[0])] = timestamp(r[2])
        elif table == "topic_tags":
            tagged.add(int(r[0]))
        elif table == "users" and r[1] == b"t" and int(r[0]) > 0:
            staged.add(int(r[0]))
        elif table == "topics" and r[1] == str(category).encode():
            if r[2:7] == (b"regular", b"t", NULL, b"f", b"f"):
                candidates[int(r[0])] = (int(r[7]), timestamp(r[8]), int(r[9]))
        elif table == "embedding_definitions":
            models[int(r[0])] = (int(r[1]), int(r[2]), r[3])
        elif table == "site_settings" and r[0] in (
            b"ai_embeddings_selected_model",
            b"hot_topics_recent_days",
            b"hot_topics_gravity",
        ):
            settings[r[0]] = r[1]
    if not public:
        raise ValueError("Choose a public HN category")
    ids = sorted((imported.keys() & candidates.keys()) - omitted)
    if not ids or tagged.intersection(ids) or any(candidates[t][2] for t in ids):
        raise ValueError("Expected a mirror with public, untagged stories and no likes")
    model = int(settings[b"ai_embeddings_selected_model"])
    version, width, distance = models[model]
    if distance != b"<=>":
        raise ValueError("Only cosine models are supported")
    if (
        int(settings.get(b"hot_topics_recent_days", 7)) != 7
        or float(settings.get(b"hot_topics_gravity", 1.2)) != 1.2
    ):
        raise ValueError("Check the Hot comparator against the site's settings")
    if any(candidates[t][0] not in staged for t in ids):
        raise ValueError("Only staged HN story authors are supported")
    if len(ids) > 22_000:
        raise ValueError("This in-memory replay supports up to 22,000 stories")
    people = {u: i for i, u in enumerate(sorted(staged))}
    stories = np.array(
        [
            [
                people[candidates[t][0]],
                candidates[t][1],
                max(imported[t], candidates[t][1]),
            ]
            for t in ids
        ],
        dtype=np.int64,
    )
    return {t: i for i, t in enumerate(ids)}, people, stories, model, version, width


def extract(path, category):
    lookup, people, stories, model, version, width = catalog(path, category)
    print(
        f"{len(lookup)} stories, {len(people)} staged accounts, {width} dimensions",
        flush=True,
    )
    vectors = np.zeros((len(lookup), width), dtype=np.float32)
    encoded = np.full(len(lookup), np.iinfo(np.int64).max, dtype=np.int64)
    registered, comments = {}, []
    for table, r in rows(path, ACTIVITY):
        if table == "post_custom_fields" and r[1] == b"hn_id":
            registered[int(r[0])] = timestamp(r[2])
        elif table == "posts" and r[4:8] == (b"1", b"f", b"f", NULL):
            if r[3] == b"1" or int(r[1]) not in lookup or int(r[2]) not in people:
                continue
            comments.append(
                (int(r[0]), lookup[int(r[1])], people[int(r[2])], timestamp(r[8]))
            )
        elif table == "ai_topics_embeddings" and int(r[0]) in lookup:
            if tuple(map(int, r[1:5])) != (model, version, 1, 1):
                continue
            i = lookup[int(r[0])]
            vector = np.fromstring(r[6][1:-1], dtype=np.float32, sep=",")
            if (
                len(vector) != width
                or not np.isfinite(vector).all()
                or not vector.any()
            ):
                raise ValueError("Unexpected embedding")
            vectors[i] = vector
            encoded[i] = timestamp(r[5])
    # Re-key locally. Never persist original topic, post, user or external IDs.
    events = np.asarray(
        [
            (t, u, at, max(at, registered[post], stories[t, 2]))
            for post, t, u, at in comments
            if post in registered
        ],
        dtype=np.int64,
    )
    if events.size == 0:
        raise ValueError(
            "Expected imported public comments and hn_id registration times"
        )
    print(
        f"{len(events)} comments, {len(comments) - len(events)} skipped without import times, "
        f"{np.count_nonzero(encoded < events[:, 3].max())} available vectors",
        flush=True,
    )
    return {
        "stories": stories,
        "encoded": encoded,
        "vectors": vectors,
        "events": events,
    }


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("dump", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--category", type=int, required=True)
    args = parser.parse_args()
    os.umask(0o077)
    if args.output.exists():
        parser.error("Use a new private scratch file")
    data = extract(args.dump, args.category)
    with args.output.open("xb") as out:
        np.savez(out, **data)
