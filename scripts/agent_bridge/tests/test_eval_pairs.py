"""The launch plan of a plan-against-no-plan evaluation (eval_pairs.py): pure functions, no game started.

python -m unittest scripts.agent_bridge.tests.test_eval_pairs
"""

from __future__ import annotations

import contextlib
import io
import json
import math
import re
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


def notes_store(td) -> str:
    """S302: a minimal notes store (one live play note) for `design --notes-file`."""
    p = Path(td) / "notes.json"
    note = {"id": "n1", "text": "a fact", "keys": {"own": "any", "enemy": "any"}, "status": "live", "evidence": {}}
    p.write_text(json.dumps({"notes": [note]}), encoding="utf-8")
    return str(p)


def tdirs(td) -> list:
    """S302: the token and run folders inside a temporary folder (design writes the notes copy into the run folder)."""
    return ["--token-dir", str(Path(td) / "T"), "--workdir-base", str(Path(td) / "W")]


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
                # (2026-12-26) both seats on the released DECKS.md, said explicitly: the tuned guide is the default
                "--released-guides",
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
        self.assertIn("--seed 5 --game-plan-seat p2 --released-guides --workdir", out)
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


class TestDesign(unittest.TestCase):
    """The agreed measurement: N seeds per matchup, each seed twice with the plan seat swapped."""

    def setUp(self):
        self.rows = E.design([("griza", "polinore"), ("auric", "vorendal")], 4)
        self.man = E.manifest(self.rows, "L", brief_dir="D", **KW)

    def test_each_seed_twice_with_the_plan_swapped(self):
        games = self.man["games"]
        self.assertEqual(len(games), 2 * 4 * 2)
        pairs: dict = {}
        for g in games:
            pairs.setdefault((g["matchup"], g["seed"]), []).append(g)
        self.assertEqual(len(pairs), 8)
        for (mu, _sd), gs in pairs.items():
            self.assertEqual(len(gs), 2, mu)
            a, b = gs
            self.assertEqual((a["game"], a["plan_seat"]), ("A", "player1"))
            self.assertEqual((b["game"], b["plan_seat"]), ("B", "player2"))
            self.assertEqual(a["seekers"], b["seekers"], "the same seats and Seekers in both games")
            self.assertEqual((a["control_seat"], b["control_seat"]), ("player2", "player1"))

    def test_seat_and_seeker_balanced(self):
        for mu in ("griza:polinore", "auric:vorendal"):
            gs = [g for g in self.man["games"] if g["matchup"] == mu]
            on_p1 = [g["seekers"]["player1"] for g in gs]
            a, b = mu.split(":")
            self.assertEqual((on_p1.count(a), on_p1.count(b)), (4, 4), mu)
            for k in (a, b):
                held = [(g["plan_seat"]) for g in gs if g["plan_seeker"] == k]
                self.assertEqual(sorted(held), ["player1", "player1", "player2", "player2"], k)

    def test_the_plan_seat_has_plan_and_lessons_the_control_neither(self):
        from unittest import mock

        import cli
        import two_seats as T

        seen = []
        with mock.patch.object(cli, "serve", side_effect=lambda ns: seen.append(ns) or 0):
            for g in self.man["games"]:
                cli.main(g["args"])
        for g, ns in zip(self.man["games"], seen, strict=True):
            a = g["args"]
            plan = "p1" if g["plan_seat"] == "player1" else "p2"
            self.assertEqual(a[a.index("--lessons-file") + 1], str(Path("L") / "lessons.json"))
            sw = T.seat_switches(ns.two_seats, ns.game_plan, ns.lessons, ns.game_plan_seat, ns.lessons_seat)
            self.assertEqual(sw[g["plan_seat"]], {"game_plan": True, "lessons": True}, plan)
            self.assertEqual(sw[g["control_seat"]], {"game_plan": False, "lessons": False})
            self.assertEqual((ns.p1_seeker, ns.p2_seeker), (g["seekers"]["player1"], g["seekers"]["player2"]))
            self.assertEqual(g["workdir"], str(Path("W") / g["label"]))
            self.assertEqual(g["token_files"]["player2"], str(Path("T") / f"token_{g['label']}") + "_player2")
            self.assertEqual(g["briefs"]["player1"], str(Path("D") / f"{g['label']}_player1.txt"))
        self.assertEqual(len({g["port"] for g in self.man["games"]}), len(self.man["games"]))

    def test_main_writes_the_manifest_and_briefs(self):
        import tempfile

        with tempfile.TemporaryDirectory() as td:
            mf, bd = str(Path(td) / "m.json"), str(Path(td) / "briefs")
            argv = ["design", "griza:polinore", "--seeds", "2", "--lessons-dir", "L", "--manifest", mf]
            argv += ["--notes-file", notes_store(td)]
            rc, out, err = run([*argv, "--brief-dir", bd, "--repo", "R", *tdirs(td)])
            self.assertEqual(rc, 0, err)
            man = json.loads(Path(mf).read_text(encoding="utf-8"))
            self.assertEqual(len(man["games"]), 4)
            self.assertEqual(len(list(Path(bd).glob("*.txt"))), 8)
            self.assertIn("NOTE: ", out)
            raw = (Path(bd) / f"{man['games'][0]['label']}_player1.txt").read_bytes()
            self.assertNotIn(b"\r", raw)
        # S298: the shared lessons file is optional now; the notes arm needs its notes file (S302: both arms)
        rc, _, err = run(["design", "griza:polinore", "--arm", "notes", *DIRS])
        self.assertEqual(rc, 2)
        self.assertIn("--arm notes needs --notes-file", err)


class TestBriefs(unittest.TestCase):
    """The planeval run's brief, with the command list per seat (spec 2.9: two control pilots tried `plan`)."""

    def setUp(self):
        rows = E.design([("auric", "sigrith")], 1, seed=4002)
        self.game = E.manifest(rows, "L", **KW)["games"][0]  # plan on player1 (Auric)

    def commands(self, text: str) -> list:
        line = next(x for x in text.splitlines() if x.startswith("Commands:"))
        listed = line.split("the whole current decision), ", 1)[1].split(". Each has", 1)[0]
        return re.findall(r"`([a-z-]+)`", listed)

    def test_control_seat_has_no_plan_or_lessons(self):
        t = E.brief_text(self.game, "player2", "R")
        self.assertNotIn("plan", self.commands(t))
        self.assertNotIn("lessons", self.commands(t))
        self.assertNotIn("plan keep", t)
        self.assertNotIn("plan setup", t)
        self.assertIn("You play player2 with the seeker Sigrith against another agent playing Auric", t)

    def test_plan_seat_has_them_and_the_new_forms(self):
        t = E.brief_text(self.game, "player1", "R")
        self.assertEqual(self.commands(t)[-3:], ["plan", "lessons", "summary"])
        for form in ("`plan setup`", "`plan game`", '`"plan amend <field>: <text>"`'):
            self.assertIn(form, t)
        # S296: no round check waits for `plan keep`; the brief says the plan never stops a step
        self.assertNotIn("plan keep", t)
        self.assertIn("The plan never stops a step.", t)

    def test_the_cli_line_and_the_rest_as_recorded(self):
        t = E.brief_text(self.game, "player1", "R")
        tok = (Path("T") / "token_000_auric_sigrith_s4002_planp1").as_posix() + "_player1"
        self.assertIn(f"  cd 'R' && python scripts/agent_bridge/cli.py --port 9900 --token-file '{tok}' <command>", t)
        # the recorded brief's command list, less `plan` and `lessons`, for the control seat
        self.assertEqual(
            self.commands(E.brief_text(self.game, "player2")),
            [
                "handbook",
                "rules",
                "deck",
                "orders",
                "threats",
                "odds",
                "combos",
                "husks",
                "kill-plan",
                "reach",
                "summary",
            ],
        )
        for line in ("Hard rules:", "5. Anything this brief got wrong.", "Do not concede."):
            self.assertIn(line, t)
        self.assertNotIn("Claude", t)
        self.assertNotIn("bot", t.lower().replace("both", ""))


def row(mu, seed, seat, plan, **values):
    return {"matchup": mu, "seed": seed, "seat": seat, "plan": plan, "values": values}


# a hand-made table with a known answer: per seed pair, each seat's value with the plan minus its value as control,
# averaged over the two seats. a:b seed 1: p1 10 - 4 = 6, p2 2 - (-6) = 8 -> 7; seed 2: 3, 1 -> 2. c:d seed 11:
# 5, 5 -> 5; seed 12: -1, -3 -> -2. Overall [7, 2, 5, -2]: mean 3, SD sqrt(46 / 3) = 3.916, SE 1.958, t(3) 3.182,
# 95% [-3.23, +9.23]
TABLE = [
    row("a:b", 1, "player1", True, mean_lead_r2_on=10, setup_bid_cost=4),
    row("a:b", 1, "player2", False, mean_lead_r2_on=-6, setup_bid_cost=1),
    row("a:b", 1, "player1", False, mean_lead_r2_on=4, setup_bid_cost=2),
    row("a:b", 1, "player2", True, mean_lead_r2_on=2, setup_bid_cost=3),
    row("a:b", 2, "player1", True, mean_lead_r2_on=3),
    row("a:b", 2, "player1", False, mean_lead_r2_on=0),
    row("a:b", 2, "player2", True, mean_lead_r2_on=1),
    row("a:b", 2, "player2", False, mean_lead_r2_on=0),
    row("c:d", 11, "player1", True, mean_lead_r2_on=5),
    row("c:d", 11, "player1", False, mean_lead_r2_on=0),
    row("c:d", 11, "player2", True, mean_lead_r2_on=5),
    row("c:d", 11, "player2", False, mean_lead_r2_on=0),
    row("c:d", 12, "player1", True, mean_lead_r2_on=-1),
    row("c:d", 12, "player1", False, mean_lead_r2_on=0),
    row("c:d", 12, "player2", True, mean_lead_r2_on=-3),
    row("c:d", 12, "player2", False, mean_lead_r2_on=0),
]


class TestPairedAnalysis(unittest.TestCase):
    # the lead is zero-sum: a pair's value is the plan seat's lead averaged over its two games, half the seat-averaged
    # plan-minus-control difference (review measure 5): [7, 2, 5, -2] / 2
    def test_seed_pair_differences(self):
        pairs = E.seed_pairs(TABLE, ("mean_lead_r2_on",))
        self.assertEqual([p["diffs"]["mean_lead_r2_on"] for p in pairs], [3.5, 1, 2.5, -1])

    def test_mean_se_and_interval(self):
        res = E.paired_analysis(TABLE)
        s = res["play"]["overall"]["mean_lead_r2_on"]
        self.assertEqual(s["n"], 4)
        self.assertAlmostEqual(s["mean"], 1.5)
        self.assertAlmostEqual(s["se"], math.sqrt(46 / 3) / 4, places=6)
        self.assertAlmostEqual(s["lo"], 1.5 - 3.182 * math.sqrt(46 / 3) / 4, places=6)
        self.assertAlmostEqual(s["hi"], 4.615, places=2)
        ab = res["play"]["by_matchup"]["a:b"]["mean_lead_r2_on"]
        self.assertEqual((ab["n"], ab["mean"]), (2, 2.25))
        # the setup apart: only seed 1 has the bid cost: p1 4 - 2, p2 3 - 1 -> 2 (one pair, no interval; not a lead,
        # so not halved)
        sb = res["setup"]["overall"]["setup_bid_cost"]
        self.assertEqual((sb["n"], sb["mean"], sb["lo"]), (1, 2.0, None))
        self.assertNotIn("setup_bid_cost", res["play"]["overall"])

    def test_a_seat_missing_in_one_game_uses_the_other(self):
        t = [r for r in TABLE if not (r["seed"] == 1 and r["seat"] == "player2" and not r["plan"])]
        pairs = E.seed_pairs(t, ("mean_lead_r2_on",))
        self.assertEqual(pairs[0]["diffs"]["mean_lead_r2_on"], 3)

    def test_t_quantiles(self):
        self.assertEqual(E.t975(1), 12.706)
        self.assertEqual(E.t975(30), 2.042)
        self.assertAlmostEqual(E.t975(60), 2.000, places=2)
        self.assertAlmostEqual(E.t975(1000), 1.962, places=2)
        self.assertEqual(E.t_quantile(1, 0.99), 63.657)
        self.assertAlmostEqual(E.t_quantile(59, 0.99), 2.662, places=3)
        self.assertAlmostEqual(E.t_quantile(164, 0.95), 1.975, places=3)

    def test_rows_from_mined_games_and_the_manifest(self):
        rows = E.design([("griza", "polinore")], 1, seed=4401)
        man = E.manifest(rows, "L", **KW)
        a, b = man["games"]
        mined = [
            mined_game(a["label"], "player1", 4),
            mined_game(a["label"], "player2", -4),
            mined_game(b["label"], "player1", -2),
            mined_game(b["label"], "player2", 2),
        ]
        r = E.analysis_rows(mined, man)
        self.assertEqual(
            [(x["seat"], x["plan"], x["matchup"], x["seed"]) for x in r][:2],
            [
                ("player1", True, "griza:polinore", 4401),
                ("player2", False, "griza:polinore", 4401),
            ],
        )
        self.assertEqual(E.seed_pairs(r, ("mean_lead_r2_on",))[0]["diffs"]["mean_lead_r2_on"], 3)
        # without the manifest: the recorded switch, the seed and the Seekers on their seats
        bare = [
            dict(g, game_plan=g["seat"] == "player1", seed=4401, seeker="griza", enemy="polinore") for g in mined[:2]
        ]
        self.assertEqual(E.analysis_rows(bare)[0]["matchup"], "griza:polinore")

    def test_main_analyze_and_stop(self):
        import tempfile

        rows = E.design([("griza", "polinore")], 1, seed=4401)
        man = E.manifest(rows, "L", **KW)
        a, b = man["games"]
        mined = {"games": [mined_game(a["label"], "player1", 4), mined_game(b["label"], "player1", -2)]}
        with tempfile.TemporaryDirectory() as td:
            mp, mf = Path(td) / "mined.json", Path(td) / "man.json"
            mp.write_text(json.dumps(mined), encoding="utf-8")
            mf.write_text(json.dumps(man), encoding="utf-8")
            rc, out, _ = run(["analyze", str(mp), "--manifest", str(mf)])
            self.assertEqual(rc, 0)
            self.assertIn("mean_lead_r2_on: +3.00 (1 pair)", out)
            self.assertIn("Setup, scored apart", out)
            rc, out, _ = run(["stop", str(mp), "--manifest", str(mf)])
            self.assertEqual(rc, 0)
            self.assertIn("no verdict: 1 complete seed pair of 20 for the look (19 more;", out)


def mined_game(label, seat, lead, result="win", **extra):
    """One seat of a mined game as mine_games writes it (only the keys the analysis reads)."""
    g = {"game": f"{label}/{seat}", "seat": seat, "scalars": {"mean_lead_r2_on": lead}, "through": {"result": result}}
    if result is None:
        g["through"] = {"result": None}
    g.update(extra)
    return g


def zero_sum_pairs(values, mu="a:b", seed0=1) -> list:
    """Rows of seed pairs whose plan seat leads by `v` in both games (the lead is zero-sum: the control seat trails)."""
    out = []
    for k, v in enumerate(values):
        sd = seed0 + k
        out += [
            row(mu, sd, "player1", True, mean_lead_r2_on=v),
            row(mu, sd, "player2", False, mean_lead_r2_on=-v),
            row(mu, sd, "player1", False, mean_lead_r2_on=-v),
            row(mu, sd, "player2", True, mean_lead_r2_on=v),
        ]
    return out


class TestReview2Measure(unittest.TestCase):
    """The step-2 review, lens measure: seeds, unfinished games, replays, the stop rule, the scale, the plan rows."""

    AGREED = ["auric:vorendal=8", "vorendal:thundersteps=8", "thundersteps:griza=8", "polinore:londriel=8"] + [
        "londriel:morrida=7",
        "morrida:ingor=7",
        "liena:jonru=7",
        "jonru:nartak=7",
    ]

    # 1. seeds
    def test_the_agreed_run_in_one_call_has_60_new_seeds(self):
        import cli

        pairings = [E.parse_design_pairing(t) for t in self.AGREED]
        rows = E.design(pairings, 9)
        self.assertEqual(len(rows), 120)
        seeds = sorted({r["seed"] for r in rows})
        self.assertEqual(len(seeds), 60)
        self.assertFalse(set(seeds) & E.OLD_SEEDS, "none of the 72 earlier games' seeds")
        self.assertEqual(seeds[0], 4001)  # S302: above the 120 games' seeds and their second design
        per = {}
        for r in rows:
            per.setdefault(r["matchup"], set()).add(r["seed"])
            self.assertIn(r["p1"], cli.SEEKERS)
            self.assertIn(r["p2"], cli.SEEKERS)
        self.assertEqual([len(per[m]) for m in [t.split("=")[0] for t in self.AGREED]], [8, 8, 8, 8, 7, 7, 7, 7])
        for sd in seeds:
            two = [r for r in rows if r["seed"] == sd]
            self.assertEqual(sorted(r["plan_seat"] for r in two), ["p1", "p2"], sd)
            self.assertEqual({(r["p1"], r["p2"]) for r in two}.__len__(), 1, sd)
        args = E.serve_args(rows[0], lessons=True, lessons_dir="L", **KW)
        self.assertEqual(args[args.index("--lessons-seat") + 1], args[args.index("--game-plan-seat") + 1])

    def test_main_design_prints_the_agreed_run(self):
        import tempfile

        with tempfile.TemporaryDirectory() as td:
            mf = str(Path(td) / "m.json")
            argv = ["design", *self.AGREED, "--lessons-dir", "L", "--manifest", mf, "--notes-file", notes_store(td)]
            rc, _, err = run([*argv, *tdirs(td)])
            self.assertEqual(rc, 0, err)
            man = json.loads(Path(mf).read_text(encoding="utf-8"))
            self.assertEqual(len(man["games"]), 120)
            self.assertEqual(len({g["seed"] for g in man["games"]}), 60)
            self.assertEqual(len({g["id"] for g in man["games"]}), 120)

    def test_old_seeds_and_used_seeds_are_refused(self):
        with self.assertRaisesRegex(ValueError, r"seeds used before: 1, 2"):
            E.design([("griza", "polinore")], 2, seed=1)
        import tempfile

        with tempfile.TemporaryDirectory() as td:
            used = Path(td) / "used.txt"
            used.write_text("4001\n4002 5001\n", encoding="utf-8")
            nf = notes_store(td)
            rc, _, err = run(["design", "griza:polinore", "--seeds", "2", "--notes-file", nf, *tdirs(td)])
            self.assertEqual(rc, 0, err)
            rc, _, err = run(
                ["design", "griza:polinore", "--seeds", "2", "--notes-file", nf, "--used-seeds", str(used), *tdirs(td)]
            )
            self.assertEqual(rc, 2)
            self.assertIn("seeds used before: 4001, 4002", err)
            # a manifest of an earlier run works as the list too
            man = E.manifest(E.design([("griza", "polinore")], 1), "L", **KW)
            used.write_text(json.dumps(man), encoding="utf-8")
            self.assertEqual(E.read_used_seeds(str(used)), {4001})

    # 2. unfinished games
    def test_an_unfinished_game_leaves_its_pair_out_of_every_outcome(self):
        t = [dict(r) for r in TABLE]
        for r in t:
            if r["seed"] == 1 and not r["plan"] and r["seat"] == "player1":
                r["finished"] = False
                r["label"] = "001_a_b_s1_planp2"
        res = E.paired_analysis(t)
        self.assertEqual(res["play"]["overall"]["mean_lead_r2_on"]["n"], 3)
        self.assertEqual(res["setup"]["overall"]["setup_bid_cost"]["n"], 0, "the setup too")
        self.assertEqual(res["left_out"]["games"], ["001_a_b_s1_planp2"])
        self.assertEqual(res["left_out"]["pairs"], ["a:b seed 1"])
        text = E.analysis_text(res)
        self.assertIn("Left out (no GAME OVER): 1 game and its pair (1 seed pair): 001_a_b_s1_planp2", text)
        self.assertEqual(E.stop_check(t)[1].count("3 complete seed pairs"), 1)

    def test_a_mined_game_without_a_result_is_unfinished(self):
        rows = E.design([("griza", "polinore")], 1)
        man = E.manifest(rows, "L", **KW)
        a, b = man["games"]
        mined = [mined_game(a["label"], "player1", 20), mined_game(b["label"], "player1", 23.6, result=None)]
        r = E.analysis_rows(mined, man)
        self.assertEqual([x["finished"] for x in r], [True, False])
        self.assertEqual(E.seed_pairs(r, ("mean_lead_r2_on",)), [])

    def test_a_game_of_the_manifest_that_was_not_mined_is_left_out_by_id(self):
        # fix round 2 (verify #8): a game in the manifest with no mined row at all is named, like an unfinished one
        import tempfile

        rows = E.design([("griza", "polinore")], 2)
        man = E.manifest(rows, "L", **KW)
        a1, b1, a2, b2 = man["games"]
        mined = [mined_game(g["label"], s, 3) for g in (a1, b1, a2) for s in ("player1", "player2")]
        r = E.analysis_rows(mined, man)
        res = E.paired_analysis(r)
        self.assertEqual(res["left_out"]["games"], [f"{b2['id']} (not mined)"])
        self.assertEqual(res["left_out"]["pairs"], ["griza:polinore seed 4002"])
        self.assertEqual(res["play"]["seed_pairs"], 1)
        self.assertIn(
            f"Left out (no GAME OVER): 1 game and its pair (1 seed pair): {b2['id']} (not mined)", E.analysis_text(res)
        )
        with tempfile.TemporaryDirectory() as td:
            mp, mf = Path(td) / "mined.json", Path(td) / "man.json"
            mp.write_text(json.dumps({"games": mined}), encoding="utf-8")
            mf.write_text(json.dumps(man), encoding="utf-8")
            rc, out, _ = run(["stop", str(mp), "--manifest", str(mf)])
            self.assertEqual(rc, 0)
            self.assertIn(f"left out (no GAME OVER): 1 game(s), 1 seed pair(s): {b2['id']} (not mined)", out)
        # without the manifest nothing names a game that is not there
        self.assertEqual(E.left_out(E.analysis_rows([]))["games"], [])

    # 3. replays
    def test_a_replay_takes_the_place_of_the_game_it_names(self):
        rows = E.design([("vorendal", "auric")], 1)
        man = E.manifest(rows, "L", **KW)
        a, b = man["games"]
        self.assertEqual(b["id"], "vorendal_auric_s4001_planp2")
        mined = [
            mined_game(a["label"], "player1", 4),
            mined_game(b["label"], "player1", 0, result=None),
            mined_game("900_replay", "player1", -2, replay_of=b["id"]),
        ]
        r = E.analysis_rows(mined, man)
        self.assertEqual(
            [(x["label"], x["matchup"]) for x in r], [(a["label"], "vorendal:auric"), ("900_replay", "vorendal:auric")]
        )
        self.assertEqual(E.seed_pairs(r, ("mean_lead_r2_on",))[0]["diffs"]["mean_lead_r2_on"], 3)

    def test_two_folders_of_one_game_without_a_replay_line_are_an_error(self):
        rows = E.design([("vorendal", "auric")], 1)
        man = E.manifest(rows, "L", **KW)
        a, b = man["games"]
        # a second folder of game B (seed, seats and plan seat as B's) that does not say it replaces B
        other = dict(
            mined_game("901_again", "player1", -3), seed=4001, seeker="vorendal", enemy="auric", game_plan=False
        )
        mined = [mined_game(a["label"], "player1", 4), mined_game(b["label"], "player1", -2), other]
        with self.assertRaisesRegex(ValueError, rf"{b['label']}.*901_again|901_again.*{b['label']}"):
            E.analysis_rows(mined, man)
        # without the manifest the same: the id is the seats, the seed and the plan seat, never a sorted pair
        bare = [
            dict(mined_game("1_x", "player1", -2), seed=7, seeker="vorendal", enemy="auric", game_plan=False),
            dict(mined_game("2_y", "player1", -3), seed=7, seeker="vorendal", enemy="auric", game_plan=False),
        ]
        with self.assertRaisesRegex(ValueError, r"1_x.*2_y"):
            E.analysis_rows(bare)

    # 4. the stop rule (S302, M14: a look at 20 complete seed pairs on 99%, the final look at 40 on 95%)
    def test_no_verdict_under_20_complete_pairs(self):
        ex, line = E.stop_check(zero_sum_pairs([20] * 19))
        self.assertFalse(ex)
        self.assertIn("no verdict: 19 complete seed pairs of 20 for the look (1 more;", line)

    def test_the_look_at_20_pairs_uses_99(self):
        ex, line = E.stop_check(zero_sum_pairs([4, 6] * 10))
        self.assertTrue(ex)
        self.assertIn("look (20 seed pairs, 40 games)", line)
        self.assertIn("99%", line)
        self.assertIn("clear, the treated seat is better", line)
        ex, line = E.stop_check(zero_sum_pairs([-4, -6] * 10))
        self.assertIn("clear, the treated seat is worse", line)
        # inside the 95% rule but not the 99% one, the mean above zero: at the look, continue
        ex, line = E.stop_check(zero_sum_pairs([1 + 2.6, 1 - 2.6] * 10))
        self.assertFalse(ex)
        self.assertIn("not clear: continue to 40 pairs", line)

    def test_final_look_at_40_pairs_uses_95(self):
        ex, line = E.stop_check(zero_sum_pairs([1 + 2.5, 1 - 2.5] * 20))
        self.assertTrue(ex)
        self.assertIn("final look (40 seed pairs, 80 games)", line)
        self.assertIn("95%", line)
        self.assertIn("clear, the treated seat is better", line)
        ex, line = E.stop_check(zero_sum_pairs([5, -5] * 20))
        self.assertIn("not clear at the final look", line)

    # 5. the scale
    def test_the_main_outcome_is_the_plan_seats_lead_per_game(self):
        pairs = E.seed_pairs(zero_sum_pairs([3]), ("mean_lead_r2_on", "final_margin"))
        self.assertEqual(pairs[0]["diffs"]["mean_lead_r2_on"], 3.0)
        self.assertIn("the treated seat's lead per game", E.analysis_text(E.paired_analysis(zero_sum_pairs([3, 1]))))

    # 6-8. the measures the analysis lists
    def test_quality_uses_per_round_counts(self):
        for k in E.QUALITY:
            self.assertFalse(
                k
                in (
                    "own_losses",
                    "me_relic_claims",
                    "ap_left_with_attack",
                    "unspent_echo_rounds",
                    "seeker_low_exposed",
                    "overrides_50",
                ),
                k,
            )
        for k in ("me_relic_claims_per_round", "ap_left_with_attack_per_round", "overrides_50_per_round"):
            self.assertIn(k, E.QUALITY)
        # the plan's own counts (rule nudges, the setup bid's rule among them) are the plan seat's alone: never paired
        for k in ("nudges", "overrides", "setup_bid_nudges", "setup_bid_overrides"):
            self.assertNotIn(k, E.QUALITY + E.SETUP + E.OUTCOMES)


if __name__ == "__main__":
    unittest.main()
