"""The launch plan of a plan-against-no-plan evaluation (eval_pairs.py): pure functions, no game started.

python -m unittest scripts.agent_bridge.tests.test_eval_pairs
"""

from __future__ import annotations

import contextlib
import io
import json
import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE))
import eval_pairs as E  # noqa: E402

ORDER = ["griza", "polinore", "auric", "vorendal", "ingor", "londriel"]
ORDER += ["sigrith", "thundersteps", "morrida", "liena", "nartak", "jonru"]
DIRS = ["--token-dir", "T", "--workdir-base", "W"]
KW = {"token_dir": "T", "workdir_base": "W"}


def run(argv) -> tuple[int, str, str]:
    out, err = io.TextIOWrapper(io.BytesIO(), encoding="utf-8"), io.StringIO()
    with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
        rc = E.main(argv)
    out.seek(0)
    return rc, out.read(), err.getvalue()


class TestSeekers(unittest.TestCase):
    def test_the_twelve_are_the_hosts(self):
        from session import SEEKERS

        self.assertEqual(E.SEEKERS, SEEKERS)
        self.assertEqual(len(E.SEEKERS), 12)


class TestPlanGames(unittest.TestCase):
    def test_a_pair_on_one_seed_swaps_only_the_plan(self):
        rows = E.plan_games([("griza", "polinore")], 4, seed=7)
        self.assertEqual(
            [(r["seed"], r["p1"], r["p2"], r["plan_seat"], r["plan_seeker"]) for r in rows],
            [
                (7, "griza", "polinore", "p1", "griza"),
                (7, "griza", "polinore", "p2", "polinore"),
                (8, "polinore", "griza", "p1", "polinore"),
                (8, "polinore", "griza", "p2", "griza"),
            ],
        )
        self.assertEqual([r["index"] for r in rows], [0, 1, 2, 3])

    def test_seeds_are_decorrelated_across_pairings(self):
        rows = E.plan_games([("griza", "polinore"), ("auric", "vorendal"), ("ingor", "ingor")], 4, seed=1)
        self.assertEqual([r["seed"] for r in rows], [1, 1, 2, 2, 101, 101, 102, 102, 201, 201, 202, 202])
        rows = E.plan_games([("griza", "polinore")], 2, seed=1, pairing_base=5, index_base=30)
        self.assertEqual([(r["index"], r["pairing"], r["seed"]) for r in rows], [(30, 5, 501), (31, 5, 501)])

    def test_each_seeker_has_the_plan_in_half_its_games_from_each_seat(self):
        rows = E.plan_games(E.ring(ORDER), 8)
        b = E.balance(rows)
        self.assertEqual(set(b), set(E.SEEKERS))
        for k, v in b.items():
            self.assertEqual(v["seats"], 16, k)  # two pairings of 8 games
            self.assertEqual(v["plan"], 8, k)
            self.assertEqual((v["plan_p1"], v["plan_p2"]), (4, 4), k)

    def test_any_even_number_and_its_balance_in_the_header(self):
        rows = E.plan_games([("griza", "polinore")], 10)
        self.assertEqual(
            E.pairing_lines(rows),
            [
                "pairing 0: griza vs polinore, 10 games, seeds 1-5; the plan held by griza: p1 x3, p2 x2; "
                "polinore: p1 x2, p2 x3"
            ],
        )
        m = E.plan_games([("auric", "auric")], 10, pairing_base=3)
        self.assertEqual(
            E.pairing_lines(m),
            ["pairing 3: auric vs auric, 10 games, seeds 301-305; the plan held by auric: p1 x5, p2 x5"],
        )
        r12 = E.plan_games([("griza", "polinore")], 12)
        self.assertIn("griza: p1 x3, p2 x3; polinore: p1 x3, p2 x3", E.pairing_lines(r12)[0])

    def test_a_mirror_gives_each_seat_the_plan_in_half(self):
        rows = E.plan_games(E.mirrors(), 2)
        self.assertEqual(len(rows), 24)
        for k in E.SEEKERS:
            sub = [r for r in rows if r["p1"] == k]
            self.assertEqual([r["p2"] for r in sub], [k, k])
            self.assertEqual(sorted(r["plan_seat"] for r in sub), ["p1", "p2"])
            self.assertEqual(len({r["seed"] for r in sub}), 1, "both on one seed")

    def test_bad_counts(self):
        for g in (0, 1, 3, -2, True, 2.0, 202):
            with self.assertRaises(ValueError, msg=g):
                E.plan_games([("griza", "auric")], g)
        self.assertEqual(len(E.plan_games([("griza", "auric")], 200)), 200)
        for kw in ({"seed": -1}, {"index_base": -1}, {"pairing_base": True}):
            with self.assertRaises(ValueError, msg=kw):
                E.plan_games([("griza", "auric")], 2, **kw)


class TestRingAndPairings(unittest.TestCase):
    def test_the_ring(self):
        r = E.ring(ORDER)
        self.assertEqual(len(r), 12)
        self.assertEqual(r[0], ("griza", "polinore"))
        self.assertEqual(r[-1], ("jonru", "griza"), "the last against the first")
        self.assertEqual(sorted(a for a, _ in r), sorted(E.SEEKERS))
        self.assertEqual(sorted(b for _, b in r), sorted(E.SEEKERS))

    def test_the_order_must_hold_the_twelve_once(self):
        with self.assertRaisesRegex(ValueError, "missing: jonru"):
            E.ring(ORDER[:-1])
        with self.assertRaisesRegex(ValueError, "griza given more than once"):
            E.ring(ORDER[:-1] + ["griza"])
        with self.assertRaisesRegex(ValueError, "unknown Seeker 'bob'"):
            E.ring(ORDER[:-1] + ["bob"])
        self.assertEqual(E.ring([k.upper() for k in ORDER]), E.ring(ORDER))

    def test_mirrors_in_an_order(self):
        self.assertEqual(E.mirrors(), [(k, k) for k in E.SEEKERS])
        self.assertEqual(E.mirrors(ORDER)[0], ("griza", "griza"))

    def test_parse_pairing(self):
        self.assertEqual(E.parse_pairing("Griza:Polinore"), ("griza", "polinore"))
        self.assertEqual(E.parse_pairing("griza,auric"), ("griza", "auric"))
        for bad in ("griza", "griza:bob", ":"):
            with self.assertRaises(ValueError, msg=bad):
                E.parse_pairing(bad)


class TestArgs(unittest.TestCase):
    def test_the_serve_arguments(self):
        rows = E.plan_games([("griza", "polinore")], 2, seed=3)
        self.assertEqual(
            E.serve_args(rows[1], **KW),
            [
                "--port",
                "9901",
                "--token-file",
                str(Path("T") / "token_001_griza_polinore_s3_planp2"),
                "serve",
                "--two-seats",
                "--p1-seeker",
                "griza",
                "--p2-seeker",
                "polinore",
                "--seed",
                "3",
                "--game-plan-seat",
                "p2",
                "--workdir",
                str(Path("W") / "001_griza_polinore_s3_planp2"),
            ],
        )

    def test_one_shared_lessons_file(self):
        rows = E.plan_games([("griza", "polinore"), ("auric", "auric")], 4)
        files = set()
        for r in rows:
            a = E.serve_args(r, lessons=True, lessons_dir="L", **KW)
            self.assertEqual(a[a.index("--lessons-seat") + 1], r["plan_seat"], "the lessons on the plan's seat")
            files.add(a[a.index("--lessons-file") + 1])
        self.assertEqual(files, {str(Path("L") / "lessons.json")}, "one file for the whole run")
        self.assertNotIn("--lessons-file", E.serve_args(rows[1], lessons_dir="L", **KW), "no lessons, no lessons file")
        with self.assertRaisesRegex(ValueError, "--lessons needs --lessons-dir"):
            E.serve_args(rows[0], lessons=True, **KW)

    def test_token_dir_and_workdir_base_are_required(self):
        row = E.plan_games([("griza", "polinore")], 2)[0]
        with self.assertRaisesRegex(ValueError, "--token-dir and --workdir-base are required"):
            E.serve_args(row)
        with self.assertRaisesRegex(ValueError, "^--workdir-base is required"):
            E.serve_args(row, token_dir="T")
        with self.assertRaisesRegex(ValueError, "^--token-dir is required"):
            E.serve_args(row, workdir_base="W")

    def test_ports(self):
        rows = E.plan_games([("griza", "polinore")], 4, index_base=10)
        self.assertEqual(E.serve_args(rows[0], **KW)[1], "9910", "the default base 9900 plus the index")
        self.assertEqual(E.PORT_BASE, 9900)
        for base, idx in ((8760, 5), (8766, 0), (9790, 10)):
            row = E.plan_games([("griza", "polinore")], 2, index_base=idx)[0]
            with self.assertRaisesRegex(ValueError, "would serve on port"):
                E.serve_args(row, port_base=base, **KW)
        with self.assertRaises(ValueError):
            E.serve_args(rows[0], port_base=65530, **KW)

    def test_the_arguments_parse_in_the_host(self):
        """Every planned game's argument list is accepted by cli.py's own parser, and its per-seat switches give the
        plan (and the lessons) to the planned seat alone; no seat timeout."""
        import argparse
        from unittest import mock

        import cli
        import two_seats as T

        seen = []

        def fake_serve(args):
            seen.append(args)
            return 0

        rows = E.plan_games([("griza", "polinore"), ("auric", "auric")], 4)
        with mock.patch.object(cli, "serve", side_effect=fake_serve):
            for r in rows:
                cli.main(E.serve_args(r, lessons=True, lessons_dir="L", **KW))
        self.assertEqual(len(seen), len(rows))
        for r, a in zip(rows, seen, strict=True):
            self.assertIsInstance(a, argparse.Namespace)
            self.assertEqual((a.p1_seeker, a.p2_seeker, a.seed), (r["p1"], r["p2"], r["seed"]))
            sw = T.seat_switches(a.two_seats, a.game_plan, a.lessons, a.game_plan_seat, a.lessons_seat)
            on = "player1" if r["plan_seat"] == "p1" else "player2"
            self.assertEqual(sw[on], {"game_plan": True, "lessons": True})
            self.assertEqual(sw[T.other(on)], {"game_plan": False, "lessons": False})
            self.assertEqual(a.seat_timeout, 0.0, "no seat timeout")


class TestMain(unittest.TestCase):
    def test_pairs_prints_the_header_and_each_game(self):
        rc, out, _ = run(["pairs", "griza:polinore", "--games", "2", "--seed", "5", *DIRS])
        self.assertEqual(rc, 0)
        self.assertEqual(
            out.splitlines()[0],
            "pairing 0: griza vs polinore, 2 games, seeds 5-5; the plan held by griza: p1 x1, p2 x0; "
            "polinore: p1 x0, p2 x1",
        )
        self.assertIn("#000 seed 5: player1 griza vs player2 polinore, game plan on p1 (griza)", out)
        self.assertIn("#001 seed 5: player1 griza vs player2 polinore, game plan on p2 (polinore)", out)
        self.assertIn("--seed 5 --game-plan-seat p2 --workdir", out)
        self.assertNotIn("NOTE:", out)

    def test_lessons_print_the_order_note(self):
        rc, out, _ = run(["pairs", "griza:polinore", "--games", "2", "--lessons", "--lessons-dir", "L", *DIRS])
        self.assertEqual(rc, 0)
        self.assertIn("NOTE: " + E.ORDER_NOTE, out)

    def test_all_numbers_the_mirrors_on(self):
        rc, out, _ = run(["all", *ORDER, "--json", *DIRS])
        self.assertEqual(rc, 0)
        d = json.loads(out)
        games = d["games"]
        self.assertEqual(len(games), 12 * 12 + 12 * 10)
        self.assertEqual([g["index"] for g in games], list(range(264)))
        self.assertEqual(len({g["seed"] for g in games}), 12 * 6 + 12 * 5, "no two pairings share a seed")
        self.assertTrue(all(g["p1"] != g["p2"] for g in games[:144]))
        self.assertTrue(all(g["p1"] == g["p2"] for g in games[144:]))
        self.assertEqual(games[144]["pairing"], 12)
        self.assertEqual(len(d["pairings"]), 24)
        self.assertEqual(len({g["args"][1] for g in games}), 264, "one port each")
        # the same as a second invocation with the bases
        argv = ["mirrors", "--order", *ORDER, "--games", "10", "--index-base", "144", "--pairing-base", "12"]
        rc, out2, _ = run([*argv, "--json", *DIRS])
        self.assertEqual(rc, 0)
        self.assertEqual(json.loads(out2)["games"], games[144:])

    def test_errors_exit_2_with_a_plain_line(self):
        rc, out, err = run(["ring", *ORDER[:5], *DIRS])
        self.assertEqual((rc, out), (2, ""))
        self.assertIn("error: the order needs all 12 Seekers", err)
        rc, _, err = run(["pairs", "griza:polinore", "--games", "3", *DIRS])
        self.assertEqual(rc, 2)
        self.assertIn("must be even", err)
        rc, _, err = run(["mirrors"])
        self.assertEqual(rc, 2)
        self.assertIn("error: --token-dir and --workdir-base are required", err)


if __name__ == "__main__":
    unittest.main()
