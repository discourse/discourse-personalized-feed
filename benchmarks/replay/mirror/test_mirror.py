"""Synthetic checks for the offline replay. No backup, credentials or site needed."""

import base64
import gzip
import json
import tempfile
import unittest
from pathlib import Path

import numpy as np

from experiment import activity, affinity, design, fit, matched_donors, order, profiles
from extract import ACTIVITY, CATALOG, catalog, extract
from measures import DISCOUNT, Coverage, Evaluation, metrics
from neighbors import Branch, branch_input, distances, neighbors
from quiet import quiet_orders
from serving import (
    MAX_DISCUSSIONS,
    MISSING,
    REPLY_LIMIT,
    participation,
    recent_replies,
    window,
)
from serving_checks import inputs
from timeline import DAY, HOUR, Timeline, midnight, profile

NOW = midnight("2026-08-01")


class DumpTest(unittest.TestCase):
    def test_public_projection(self):
        created, imported = "2026-05-01 23:00:00", "2026-05-02 00:00:00"
        records = {
            "categories": [(7, "f", 901), (8, "t", 902)],
            "users": [(444, "t"), (111, "t"), (555, "f")],
            "topics": [
                (t, c, kind, "t", r"\N", "f", "f", 444, created, 0)
                for t, c, kind in [
                    (900, 7, "regular"),
                    (901, 7, "regular"),
                    (902, 8, "regular"),
                    (903, 7, "private_message"),
                    (904, 7, "regular"),
                ]
            ],
            "shared_drafts": [(904, 7)],
            "topic_custom_fields": [(i, "hn_id", imported) for i in range(900, 905)],
            "post_custom_fields": [(i, "hn_id", created) for i in range(50, 56)],
            "posts": [
                (i, t, u, 2, 1, hidden, "f", r"\N", created)
                for i, t, u, hidden in [
                    (50, 900, 111, "f"),
                    (51, 900, 555, "f"),
                    (52, 900, 111, "t"),
                    (53, 903, 111, "f"),
                    (54, 904, 111, "f"),
                    (55, 902, 111, "f"),
                ]
            ],
            "ai_topics_embeddings": [
                (900, 3, 1, 1, 1, created, "[0,1]"),
                (900, 3, 2, 1, 1, imported, "[1,0]"),
            ],
            "site_settings": [("ai_embeddings_selected_model", 3)],
            "embedding_definitions": [(3, 2, 2, "<=>")],
        }
        with tempfile.TemporaryDirectory() as home:
            dump = Path(home, "test.gz")
            with gzip.open(dump, "wt") as stream:
                for table, names in {**CATALOG, **ACTIVITY}.items():
                    fields = ", ".join(names.split())
                    stream.write(
                        f"COPY public.{table} (unused, {fields}) FROM stdin;\n"
                    )
                    for values in records.get(table, []):
                        stream.write(
                            "unused\\tfield\t" + "\t".join(map(str, values)) + "\n"
                        )
                    stream.write("\\.\n")
            with self.assertRaisesRegex(ValueError, "public HN"):
                catalog(dump, 8)
            data = extract(dump, 7)
        stamp = midnight("2026-05-02")
        self.assertEqual(data["stories"].tolist(), [[1, stamp - HOUR, stamp]])
        self.assertEqual(data["events"].tolist(), [[0, 0, stamp - HOUR, stamp]])
        self.assertEqual(data["vectors"].tolist(), [[1, 0]])


class TimeTest(unittest.TestCase):
    def test_import_lag_prior_participation_self_and_time_boundaries(self):
        stories = np.array(
            [
                [1, NOW - DAY, NOW - DAY],
                [1, NOW - DAY, NOW],
                [2, NOW - DAY, NOW - 1],
                [3, NOW - HOUR, NOW - 5],
            ]
        )
        events = np.array(
            [
                [0, 2, NOW - 50, NOW - 10],
                [0, 2, NOW + 2, NOW + 7],
                [0, 3, NOW - 30, NOW + 10],
                [1, 2, NOW + 3, NOW + 4],
                [2, 2, NOW + 1, NOW + 2],
                [3, 2, NOW, NOW + 8],
                [3, 2, NOW + 10, NOW + 20],
                [3, 4, NOW + 1, NOW + 1],
                [2, 5, NOW + HOUR, NOW + HOUR],
            ]
        )
        t = Timeline(stories, events, stories[:, 2])
        t.advance(NOW)
        examples, counts = t.examples(HOUR)
        self.assertEqual(t.latest[0], NOW - 50)
        self.assertEqual(t.recent.tolist(), [0, 3, 2])
        self.assertEqual(t.past(DAY).tolist(), [events[0].tolist()])
        self.assertEqual(
            counts,
            {
                "first_comments": 3,
                "on_available_stories": 2,
                "eligible_windows": 2,
                "warm_windows": 1,
                "warm_labels": 1,
            },
        )
        self.assertEqual(examples[0][2:], ({0, 2}, [3]))
        self.assertEqual(len(t.history[3]), 0)
        # The original poster and one reply author were active on topic 0.
        self.assertAlmostEqual(t.hot()[0], 1 / 26**1.2)
        t.advance(NOW + 11)
        self.assertEqual(t.latest[0], NOW + 2)
        with self.assertRaises(ValueError):
            t.advance(NOW)
        with self.assertRaises(ValueError):
            t.examples(DAY)

    def test_bootstrap_decay_and_caps(self):
        self.assertEqual(
            profile([(1, NOW - 14 * DAY), (2, NOW - 31 * DAY)], NOW), [(0.0625, 1)]
        )
        self.assertEqual(
            profile([(3, NOW - 1)] * 300 + [(1, NOW - 2)], NOW), [(1.0, 3)]
        )
        self.assertEqual(len(profile([(t, NOW - 1) for t in range(20)], NOW)), 12)


def scenario():
    # Include a seed in each age band, an unavailable vector and a future story.
    ages = np.repeat([1, 40, 195], 90) * DAY + np.arange(270)
    stories = np.column_stack([np.arange(270) + 100, NOW - ages, NOW - ages])
    stories[6, 2] = NOW
    encoded = stories[:, 2].copy()
    encoded[8] = NOW + 1
    events = np.array(
        [
            [0, 2, NOW - 90, NOW - 90],
            [1, 3, NOW - 90, NOW + 100],
            [2, 4, NOW - 10, NOW - 5],
        ]
    )
    t = Timeline(stories, events, encoded)
    t.advance(NOW)
    vectors = np.random.default_rng(43).normal(size=(270, 8)).astype(np.float32)
    return t, vectors, [(2, [(0.25, 0)], {0}, [3]), (4, [(0.5, 2)], {2}, [12])]


class ServingTest(unittest.TestCase):
    def test_delayed_inputs_keep_current_exclusions_but_cannot_use_late_signals(self):
        t, vectors, examples = scenario()
        events = np.array(
            [[i, 2, NOW - 300, NOW - 180] for i in range(5)]
            + [[7, 2, NOW - 2 * HOUR, NOW - 2 * HOUR], [8, 4, NOW - 90, NOW + 1]]
        )
        t = Timeline(t.stories, events, t.encoded)
        t.advance(NOW)
        cosine, hamming = distances(vectors)

        def payloads(xs):
            delayed = Timeline(t.stories, events, t.encoded)
            return {
                name: json.loads(data)
                for name, data in inputs(
                    t, delayed, xs, t.sorted_by(t.hot()), cosine, hamming
                )
            }

        checks = payloads(examples)
        self.assertEqual(
            checks, payloads([(u, s, seen, [77]) for u, s, seen, _ in examples])
        )
        for name in ("expired_60m", "profile_60m_window_4m", "profile_60m_window_2m"):
            _, inventory, readers, _, sample, _ = checks[name]
            self.assertEqual(list(inventory), ["7"])
            self.assertEqual(readers[0][0][0][1], 7)
            self.assertEqual(readers[1][0], [])
            self.assertEqual([seen for _, seen in readers], [[0], [2]])
            self.assertEqual(bool(sample[0]), name.endswith("_2m"))
        self.assertTrue(
            all(set(row) == {"category"} for row in checks["no_vectors"][1].values())
        )
        self.assertEqual(checks["exchanged"][2][0], [[[0.5, 2]], [0]])

    def test_recent_replies_are_bounded_per_topic_and_exclude_future_imports(self):
        t, _, _ = scenario()
        rows = [[0, 2, NOW - i, NOW - i] for i in range(1, REPLY_LIMIT + 3)] + [
            [1, 2, NOW - DAY, NOW - DAY],
            [0, 2, NOW - 1, NOW],
            [2, 2, NOW - 1, NOW - 1],
        ]
        t = Timeline(t.stories, np.asarray(rows), t.encoded)
        t.advance(NOW)
        posts = recent_replies(t, np.array([0, 1]))
        self.assertEqual(len(posts), REPLY_LIMIT + 1)
        self.assertEqual(posts[0, 0], 1)
        self.assertEqual(posts[1, 2], NOW - REPLY_LIMIT)
        self.assertTrue(np.all(posts[:, 3] < NOW))

    def test_support_needs_two_distinct_people_and_excludes_ubiquitous_accounts(self):
        t, _, _ = scenario()
        rows = [[i, 2] for i in range(MAX_DISCUSSIONS + 1)]
        rows += [[0, 3], [1, 3], [1, 3], [0, 4], [2, 4], [2, 3]]
        activity = participation(
            t, np.arange(len(t.stories)), np.array([0]), np.array(rows)
        )
        self.assertEqual(activity[0, 0], 0)
        self.assertEqual(activity[1, 0], 0)
        self.assertAlmostEqual(activity[2, 0], (1 / np.sqrt(3) + 1 / np.sqrt(2)) / 13)

    def test_serving_uses_the_same_eligible_history_without_seeing_labels(self):
        t, vectors, examples = scenario()
        cosine, hamming = distances(vectors)
        self.assertEqual(window(t, cosine), ([], []))
        events = np.array(
            [[i, user, NOW - 30, NOW - 5] for i in range(5) for user in (7, 8)]
            + [[1, 5, NOW - 5, NOW], [7, 3, NOW - 2 * HOUR, NOW - 1]]
        )
        t = Timeline(t.stories, events, t.encoded)
        t.advance(NOW)
        measurement = window(t, cosine)
        rows, packed = measurement
        positions = {topic: i for i, (topic, _, _) in enumerate(rows)}
        self.assertNotIn(6, positions)
        self.assertTrue(rows[positions[7]][1])
        self.assertEqual(rows[positions[1]][2]["breadth"], 2)
        values = np.frombuffer(base64.b64decode(dict(packed)[0]), dtype="<i2").reshape(
            -1, 2
        )
        self.assertEqual(values[positions[0]].tolist(), [MISSING, 0])
        self.assertEqual(values[positions[8], 0], MISSING)
        self.assertGreater(values[positions[1], 1], 0)
        _, no_vectors = window(t, None)
        without = np.frombuffer(
            base64.b64decode(dict(no_vectors)[0]), dtype="<i2"
        ).reshape(-1, 2)
        self.assertTrue(np.all(without[:, 0] == MISSING))
        np.testing.assert_array_equal(values[:, 1], without[:, 1])

        def request(xs):
            return branch_input(
                t, xs, t.sorted_by(t.hot()), cosine, hamming, measurement
            )

        payload = request(examples)
        self.assertEqual(
            payload, request([(u, s, seen, [9]) for u, s, seen, _ in examples])
        )
        branch = Branch()
        self.addCleanup(branch.close)
        orders = branch.rank(payload)
        self.assertEqual(orders.shape, (2, 2, 10))
        comparison = branch.rank(
            branch_input(
                t,
                examples,
                t.sorted_by(t.hot()),
                cosine,
                hamming,
                measurement,
                control="no_slot",
            )
        )
        np.testing.assert_array_equal(comparison[:, 1], orders[:, 1])
        np.testing.assert_array_equal(comparison[:, 0, :9], comparison[:, 1, :9])
        for choices, (_, _, seen, _) in zip(orders[:, 1], examples):
            self.assertEqual(len(set(choices)), 10)
            self.assertTrue(seen.isdisjoint(choices))
            self.assertNotIn(6, choices)


class RankingTest(unittest.TestCase):
    def test_unavailable_data_cannot_affect_predictions(self):
        t, vectors, xs = scenario()
        left, dist = distances(vectors)
        initial = neighbors(t, xs, left, dist)
        self.assertEqual(len(initial[0]["semantic"]), 60)
        self.assertTrue({0, 6, 8}.isdisjoint(initial[0]["semantic"]))
        self.assertNotIn(6, initial[0]["category"])
        ctx, _ = activity(t)
        ids, mask, values, _ = design(t, xs, left, ctx)
        vectors[[6, 8]] = vectors[0]
        after, new_dist = distances(vectors)
        self.assertEqual(initial, neighbors(t, xs, after, new_dist))
        _, _, second, _ = design(t, xs, after, ctx)
        for key in values:
            np.testing.assert_array_equal(values[key], second[key])
        choices = order(ids, mask, values, {"mean_similarity": 1.0})
        self.assertNotIn(0, choices[0])
        self.assertNotIn(2, choices[1])
        self.assertEqual(matched_donors(xs, NOW).tolist(), [1, 0])
        self.assertEqual(ctx["people_15m"][1], 0)

    def test_full_and_padded_profiles_have_the_same_neutral_floor(self):
        seeds, weight = profiles(
            [(1, [(1.0, 0)], set(), []), (2, [(1.0, i) for i in range(12)], set(), [])]
        )
        values = affinity(
            seeds,
            weight,
            np.array([12]),
            np.zeros((13, 13)),
            np.zeros((13, 1)),
            np.ones(13, dtype=bool),
            np.array([0.1]),
        )
        np.testing.assert_array_equal(values["peak_similarity"], [[0.0], [0.0]])
        np.testing.assert_allclose(values["mean_similarity"], [[-1.0], [-1.0]])

    def test_ruby_ranker_accepts_no_labels_and_returns_unseen_stories(self):
        t, vectors, xs = scenario()
        x1 = branch_input(t, xs, t.sorted_by(t.hot()), *distances(vectors))
        x2 = branch_input(
            t,
            [(u, p, s, [77]) for u, p, s, _ in xs],
            t.sorted_by(t.hot()),
            *distances(vectors),
        )
        self.assertEqual(x1, x2)
        branch = Branch()
        self.addCleanup(branch.close)
        orders = branch.rank(x1)
        for row, (_, _, seen, _) in zip(orders, xs):
            self.assertEqual(len(set(row)), 10)
            self.assertTrue(seen.isdisjoint(row))
            self.assertNotIn(6, row)

    def test_model_ignores_seen_candidates_in_fit_and_prediction(self):
        choices = np.array([[[100], [1], [0]], [[0], [3], [1000]]], dtype=float)
        mask = np.array([[False, True, True], [True, True, False]])
        target = np.array([[0, 1, 0], [0, 1, 0]], dtype=float)
        model = fit(choices, target, mask, ["key"])
        self.assertGreater(model["key"], 0)
        choices[~mask] = -700
        self.assertEqual(fit(choices, target, mask, ["key"]), model)
        self.assertEqual(
            order(np.arange(3), mask, {"key": choices[:, :, 0]}, model)[:, 0].tolist(),
            [1, 1],
        )

    def test_quiet_slot_respects_eligibility_and_only_changes_the_tenth_story(self):
        candidates = np.arange(12)
        scores = np.tile(np.arange(12, 0, -1), (4, 1)).astype(float)
        replies = np.ones(12)
        replies[10:] = 0
        mask = np.ones_like(scores, dtype=bool)
        mask[0, 10] = False
        mask[1, 10:] = False
        scores[0, 11] = 2.5
        scores[3, 10] = 100.0
        orders = quiet_orders(candidates, mask, {"x": scores}, {"x": 1}, replies)
        self.assertEqual(orders["guard"][:, -1].tolist(), [11, 9, 9, 8])
        self.assertEqual(orders["hard"][:, -1].tolist(), [11, 9, 10, 8])
        for values in orders.values():
            np.testing.assert_array_equal(values[:, :9], orders["personal"][:, :9])

    def test_comment_activity_counts_people_and_distinguishes_first_from_latest(self):
        t, _, _ = scenario()
        rows = np.array(
            [
                [0, 2, NOW - 500, NOW - 100],
                [0, 2, NOW - 50, NOW - 20],
                [0, 3, NOW - 200, NOW + 60],
            ]
        )
        t = Timeline(t.stories, rows, t.encoded)
        t.advance(NOW)
        data, people = activity(t)
        self.assertEqual(people[0], 1)
        self.assertAlmostEqual(data["new_15m"][0], np.log(0.25 + np.exp(-500 / 900)))
        self.assertAlmostEqual(data["people_15m"][0], np.log1p(np.exp(-50 / 900)))
        self.assertGreater(data["posts_1h"][0], np.log1p(np.exp(-50 / 3600)))


class MeasuresTest(unittest.TestCase):
    def test_coverage_tracks_all_targets_at_the_time_lists_were_created(self):
        t, _, _ = scenario()
        rank = t.recent.copy()
        sample = rank[[0, 10, 30, 128]]
        t.stories[sample, 2] = NOW - np.array([1, 3, 24, 72]) * HOUR
        commenters = np.zeros(len(t.stories))
        commenters[sample] = [0, 1, 5, 20]
        bands = Coverage.bands(t, commenters)
        # The Ruby worker may return after the next cutoff changes all three bands.
        t.advance(NOW + DAY)
        commenters.fill(30)
        examples = [
            (1, [], set(), sample.tolist()),
            (2, [], set(), [sample[0]]),
        ]
        lists = np.stack([rank[:10], rank[:10]])
        coverage = Coverage()
        misses = np.stack([rank[11:21], rank[11:21]])
        coverage.add(examples, {"latest": lists, "miss": misses}, bands)
        report = coverage.report()
        self.assertEqual(report["labels"]["activity"], [2, 1, 1, 1])
        self.assertEqual(report["labels"]["recent_rank"], [2, 1, 1, 1])
        self.assertEqual(report["labels"]["imported_hours"], [0, 2, 1, 1, 1])
        latest = report["models"]["latest"]
        self.assertEqual(latest["exposure"]["activity"], [20, 0, 0, 0])
        self.assertEqual(latest["recovered"]["activity"], [2, 0, 0, 0])
        self.assertEqual(latest["unique_offered"], 10)
        self.assertEqual(latest["top100_share"], 1.0)
        self.assertEqual(report["models"]["miss"]["recovered"]["activity"], [0] * 4)

    def test_concentration_counts_repeat_slots_across_cutoffs(self):
        t, _, _ = scenario()
        bands = Coverage.bands(t, np.zeros(len(t.stories)))
        picks = t.recent[:110].reshape(11, 10)
        examples = [(u, [], set(), [row[0]]) for u, row in enumerate(picks)]
        coverage = Coverage()
        coverage.add(examples, {"personal": picks}, bands)
        coverage.add(examples[:1], {"personal": picks[:1]}, bands)
        counts = coverage.report()["models"]["personal"]
        self.assertEqual(counts["unique_offered"], 110)
        self.assertAlmostEqual(counts["top100_share"], 110 / 120)
        self.assertEqual(counts["exposure"]["activity"][0], 120)
        self.assertEqual(counts["recovered"]["activity"][0], 12)

    def test_hits_recall_displacement_and_pairing(self):
        latest = np.arange(10)
        shifted = np.arange(1, 11)
        orders = {
            "latest": np.array([latest, latest]),
            "personal": np.array([shifted, shifted]),
        }
        scores = metrics(orders, [[0, 1, 10], [10]])
        self.assertEqual(scores[0, 1, 0], 1)
        self.assertAlmostEqual(scores[0, 1, 1], (1 + DISCOUNT[9]) / DISCOUNT[:3].sum())
        self.assertAlmostEqual(scores[0, 1, 2], 2 / 3)
        self.assertEqual(scores[0, 1, 3:6].tolist(), [1, 1, 1])
        report = Evaluation()
        report.add(
            NOW,
            [(1, [(1, 11)], {11}, [0, 1, 10]), (2, [(1, 12)], {12}, [10])],
            {},
            orders,
        )
        comparison = report.report()["personal_minus"]["latest"]
        self.assertEqual(comparison["gained_windows"], 1)
        self.assertEqual(comparison["hit"]["delta"], 0.5)
        self.assertEqual(comparison["hit"]["day_interval"], [0.5, 0.5])


if __name__ == "__main__":
    unittest.main()
