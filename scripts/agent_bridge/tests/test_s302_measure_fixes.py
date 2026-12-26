"""S302 fix round, group A (the measurement tooling): seeds, the frozen notes store, arm pairings, the stop rule, the
miner's per-seat measures, the hanging tests. No game is started.

python -m unittest scripts.agent_bridge.tests.test_s302_measure_fixes
"""

from __future__ import annotations

import contextlib
import io
import json
import os
import shutil
import stat
import sys
import tempfile
import unittest
from pathlib import Path
from types import SimpleNamespace
from unittest import mock

HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE))
import cli  # noqa: E402
import eval_pairs as E  # noqa: E402
import mine_games as MG  # noqa: E402


def run(argv) -> tuple[int, str, str]:
    out, err = io.TextIOWrapper(io.BytesIO(), encoding="utf-8"), io.StringIO()
    with contextlib.redirect_stdout(out), contextlib.redirect_stderr(err):
        rc = E.main(argv)
    out.seek(0)
    return rc, out.read(), err.getvalue()


def note(i, **kw) -> dict:
    n = {
        "id": f"n{i}",
        "text": f"note {i}",
        "keys": {"own": "any", "enemy": "any", "effects": []},
        "status": "live",
        "kind": "play",
        "evidence": {"strength": "strong"},
    }
    n.update(kw)
    return n


def store(notes) -> str:
    return json.dumps({"notes": notes, "pairs": {}}, indent=1)


class Tmp(unittest.TestCase):
    def setUp(self):
        self.td = Path(tempfile.mkdtemp(prefix="s302_"))
        self.addCleanup(self._rm)

    def _rm(self):
        for p in self.td.rglob("*"):
            with contextlib.suppress(OSError):
                os.chmod(p, stat.S_IWRITE | stat.S_IREAD)
        shutil.rmtree(self.td, ignore_errors=True)

    def notes_file(self, notes=None, name="notes.json") -> Path:
        p = self.td / name
        p.write_text(store(notes if notes is not None else [note(1), note(2)]), encoding="utf-8")
        return p

    def dirs(self, run_dir="run") -> list:
        return ["--token-dir", str(self.td / "tok"), "--workdir-base", str(self.td / run_dir)]


# ------------------------------------------------------------------------------------------------ B2: seeds
class TestSeeds(Tmp):
    def test_default_base_is_above_every_earlier_seed(self):
        self.assertGreater(E.SEED_BASE, 3513)
        rows = E.design([("liena", "jonru")], 3)
        self.assertEqual(min(r["seed"] for r in rows), E.SEED_BASE)
        self.assertFalse({r["seed"] for r in rows} & E.OLD_SEEDS)

    def test_the_120_games_and_their_second_design_are_refused(self):
        for sd in (2001, 2707, 2801, 3513):
            with self.assertRaisesRegex(ValueError, f"seeds used before: {sd}"):
                E.design([("liena", "jonru")], 1, seed=sd)
        with self.assertRaisesRegex(ValueError, "seeds used before: 5"):
            E.design([("liena", "jonru")], 1, seed=5)

    def test_planeval2_seeds_are_all_in_the_guard(self):
        base = Path(os.environ.get("AGENT_BRIDGE_PLANEVAL2", "planeval2-not-on-this-machine"))
        for f in ("run.json", "run2.json"):
            if not (base / f).is_file():
                self.skipTest("planeval2 not on this machine")
            seeds = E.read_used_seeds(str(base / f))
            self.assertTrue(seeds)
            self.assertLessEqual(seeds, set(E.OLD_SEEDS), f)

    def test_used_seeds_takes_several_files(self):
        a, b = self.td / "a.txt", self.td / "b.txt"
        a.write_text("4001", encoding="utf-8")
        b.write_text("[4101]", encoding="utf-8")
        nf = self.notes_file()
        rc, _, err = run(
            ["design", "griza:polinore", "--seeds", "1", "--notes-file", str(nf), "--used-seeds", str(a), str(b)]
            + self.dirs()
        )
        self.assertEqual(rc, 2)
        self.assertIn("seeds used before: 4001", err)


# ------------------------------------------------------------------------------------------------ B3: notes store
class TestNotesStoreCheck(Tmp):
    def test_good_store_facts(self):
        p = self.notes_file([note(1), note(2, status="retired"), note(3, kind="connector"), note(4, evidence=None)])
        f = cli.notes_store_facts(p)
        self.assertEqual((f["notes"], f["live"]), (4, 1))
        self.assertEqual(len(f["sha256"]), 64)
        self.assertEqual(f["sha"], f["sha256"][:16])

    def test_bad_stores_are_refused_with_a_plain_message(self):
        cases = {
            "missing": (None, "cannot be read"),
            "notjson": ("{oops", "is not JSON"),
            "shape": ('{"notes": {}}', "not a notes store"),
            "noid": (store([note(1, id="")]), "no text id"),
            "dup": (store([note(1), note(1)]), "id given twice"),
            "status": (store([note(1, status="maybe")]), "status 'maybe'"),
            "keys": (store([note(1, keys=[])]), "`keys` is not an object"),
            "nolive": (store([note(1, status="retired")]), "holds no live play note"),
        }
        for name, (text, msg) in cases.items():
            p = self.td / f"{name}.json"
            if text is not None:
                p.write_text(text, encoding="utf-8")
            with self.subTest(name), self.assertRaisesRegex(ValueError, msg):
                cli.notes_store_facts(p)

    def test_serve_exits_before_any_game_on_a_bad_store(self):
        p = self.td / "empty.json"
        p.write_text(store([]), encoding="utf-8")
        ns = SimpleNamespace(
            strategy=False,
            hints_off=None,
            lookups=False,
            two_seats=True,
            me="player1",
            game_plan=False,
            lessons=False,
            game_plan_seat="p1",
            lessons_seat="p1",
            lessons_file=None,
            notes_file=str(p),
        )
        with (
            mock.patch.object(cli, "two_seat_sessions", side_effect=AssertionError("a game was started")),
            self.assertRaises(SystemExit) as cm,
        ):
            cli.serve(ns)
        self.assertIn("holds no live play note", str(cm.exception))

    def test_serve_prints_the_hash_and_records_it(self):
        import notes_view

        notes_view.reset()
        self.addCleanup(notes_view.reset)
        p = self.notes_file()
        facts = cli.notes_store_facts(p)

        class Stop(Exception):
            pass

        def fake_sessions(**kw):
            raise Stop

        ns = SimpleNamespace(
            strategy=False,
            hints_off=None,
            lookups=False,
            two_seats=True,
            me="player1",
            game_plan=False,
            lessons=False,
            game_plan_seat="p1",
            lessons_seat="p1",
            lessons_file=None,
            notes_file=str(p),
            no_game=False,
            token_file=str(self.td / "tok"),
            p1_seeker="griza",
            p2_seeker="polinore",
            my_seeker=None,
            bot_seeker=None,
            seed=4001,
            workdir=str(self.td / "g"),
            seat_timeout=0,
            pilot1=None,
            pilot2=None,
            record_why=False,
            call_s=None,
        )
        out = io.StringIO()
        env = dict(os.environ)
        self.addCleanup(lambda: (os.environ.clear(), os.environ.update(env)))
        with (
            mock.patch.object(cli, "two_seat_sessions", side_effect=fake_sessions),
            mock.patch.object(cli, "write_token", return_value="t"),
            contextlib.redirect_stdout(out),
            self.assertRaises(Stop),
        ):
            cli.serve(ns)
        self.assertIn(f"sha256 {facts['sha256']}, 2 live play notes of 2", out.getvalue())
        # the record: each seat's trail row and summary file
        import two_seats as T

        game = SimpleNamespace(seat_switches=None)
        rows = []
        sess = {s: SimpleNamespace(_trail=lambda k, a, r, s=s: rows.append((s, k, a))) for s in T.SEATS}
        T.record_notes_store(game, sess, facts)
        self.assertEqual(game.notes_store["sha"], facts["sha"])
        self.assertEqual([(s, k) for s, k, _a in rows], [("player1", "notes_store"), ("player2", "notes_store")])

    def test_leave_writes_the_store_into_the_summary(self):
        import two_seats as T

        g = T.TwoSeatGame.__new__(T.TwoSeatGame)
        g.seat_switches, g.notes_store, g.dir = None, {"sha": "abc", "live": 3}, str(self.td)
        g.over, g.left = None, set()
        g.leave("player1", {"calls": 5})
        got = json.loads((self.td / "summary_player1.json").read_text(encoding="utf-8"))
        self.assertEqual(got["notes_store"], {"sha": "abc", "live": 3})


class TestDesignFreezesTheNotes(Tmp):
    def test_both_treated_arms_need_a_notes_file(self):
        for arm in ("plan", "notes"):
            rc, _, err = run(["design", "griza:polinore", "--seeds", "1", "--arm", arm] + self.dirs())
            self.assertEqual(rc, 2, arm)
            self.assertIn(f"--arm {arm} needs --notes-file", err)

    def test_design_copies_hashes_and_points_every_game_at_the_copy(self):
        nf = self.notes_file()
        facts = cli.notes_store_facts(nf)
        mf = self.td / "m.json"
        rc, out, err = run(
            ["design", "griza:polinore", "--seeds", "2", "--notes-file", str(nf), "--manifest", str(mf)] + self.dirs()
        )
        self.assertEqual(rc, 0, err)
        man = json.loads(mf.read_text(encoding="utf-8"))
        copy = self.td / "run" / f"notes_{facts['sha']}.json"
        self.assertTrue(copy.is_file())
        self.assertEqual(copy.read_bytes(), nf.read_bytes())
        self.assertFalse(os.access(copy, os.W_OK), "the copy is read-only")
        self.assertEqual(man["design"]["notes"]["sha256"], facts["sha256"])
        self.assertEqual(man["design"]["notes"]["live"], 2)
        for g in man["games"]:
            a = g["args"]
            self.assertEqual(a[a.index("--notes-file") + 1], str(copy))
            self.assertEqual(g["notes_sha"], facts["sha"])
        self.assertIn(f"sha256 {facts['sha256']}", out)
        self.assertNotIn("lessons are carried over", out)

    def test_a_bad_notes_file_is_refused_at_design(self):
        nf = self.notes_file([note(1, status="retired")])
        rc, _, err = run(["design", "griza:polinore", "--seeds", "1", "--notes-file", str(nf)] + self.dirs())
        self.assertEqual(rc, 2)
        self.assertIn("no live play note", err)


# ------------------------------------------------------------------------------------------------ minor 14: ledger
class TestSecondDesignCall(Tmp):
    def test_a_second_call_continues_indexes_ports_pairings_and_seeds(self):
        nf = self.notes_file()
        m1, m2 = self.td / "m1.json", self.td / "m2.json"
        base = ["griza:polinore", "liena:jonru", "--seeds", "2", "--notes-file", str(nf)]
        self.assertEqual(run(["design", *base, "--manifest", str(m1)] + self.dirs())[0], 0)
        rc, _, err = run(["design", *base, "--arm", "notes", "--manifest", str(m2)] + self.dirs())
        self.assertEqual(rc, 0, err)
        g1 = json.loads(m1.read_text(encoding="utf-8"))["games"]
        g2 = json.loads(m2.read_text(encoding="utf-8"))["games"]
        self.assertFalse({g["index"] for g in g1} & {g["index"] for g in g2})
        self.assertFalse({g["port"] for g in g1} & {g["port"] for g in g2})
        self.assertFalse({g["seed"] for g in g1} & {g["seed"] for g in g2})
        self.assertEqual(min(g["index"] for g in g2), 8)

    def test_an_explicit_clash_is_refused(self):
        nf = self.notes_file()
        m1, m2 = self.td / "m1.json", self.td / "m2.json"
        base = ["griza:polinore", "--seeds", "1", "--notes-file", str(nf)]
        self.assertEqual(run(["design", *base, "--manifest", str(m1)] + self.dirs())[0], 0)
        rc, _, err = run(
            ["design", *base, "--index-base", "1", "--seed", "5001", "--pairing-base", "3", "--manifest", str(m2)]
            + self.dirs()
        )
        self.assertEqual(rc, 2)
        self.assertIn("game indexes 1-1", err)


# ------------------------------------------------------------------------------------------------ M13: arm pairings
def mined(label, seat, lead, arm, sha=None, result="win") -> dict:
    g = {
        "game": f"{label}/{seat}",
        "seat": seat,
        "arm": arm,
        "scalars": {"mean_lead_r2_on": lead, "calls": 10},
        "through": {"result": result},
    }
    if sha is not None:
        g["connector"] = {"notes_file_sha": sha}
    return g


class TestArmPairings(Tmp):
    def manifests(self):
        nf = self.notes_file()
        out = []
        for i, extra in enumerate((["--arm", "plan"], ["--arm", "notes"], ["--arm", "plan", "--against", "notes"])):
            mf = self.td / f"m{i}.json"
            rc, _, err = run(
                ["design", "griza:polinore", "--seeds", "1", "--notes-file", str(nf), "--manifest", str(mf), *extra]
                + self.dirs()
            )
            self.assertEqual(rc, 0, err)
            out.append(mf)
        return out

    def test_plan_against_notes_is_expressible(self):
        row = E.plan_games([("griza", "polinore")], 2, seed=4001)[0]
        a = E.serve_args(row, against="notes", notes_file="N", token_dir="T", workdir_base="W")
        self.assertEqual(a[a.index("--game-plan-seat") + 1], "p1")
        self.assertEqual(a[a.index("--lessons-seat") + 1], "both")
        self.assertIn("_pvnp1", a[a.index("--workdir") + 1])
        with self.assertRaisesRegex(ValueError, "needs --notes-file"):
            E.serve_args(row, against="notes", token_dir="T", workdir_base="W")
        with self.assertRaisesRegex(ValueError, "no arm pairing notes against notes"):
            E.serve_args(row, arm="notes", against="notes", notes_file="N", token_dir="T", workdir_base="W")
        import two_seats as T

        sw = T.seat_switches(True, False, False, "p1", "both")
        self.assertEqual(T.arm_of(sw["player1"]), "plan")
        self.assertEqual(T.arm_of(sw["player2"]), "notes")

    def test_briefs_of_plan_against_notes(self):
        mfs = self.manifests()
        g = json.loads(mfs[2].read_text(encoding="utf-8"))["games"][0]
        self.assertEqual(g["arm_pairing"], "plan_vs_notes")
        other = g["control_seat"]
        self.assertEqual(g["seat_arms"], {g["plan_seat"]: "plan", other: "notes"})
        t_plan, t_other = E.brief_text(g, g["plan_seat"]), E.brief_text(g, other)
        self.assertIn("Your seat has the game plan", t_plan)
        self.assertIn("Your seat is shown notes", t_other)
        self.assertNotIn("Your seat has the game plan", t_other)

    def test_analysis_groups_by_arm_pairing_with_the_seat_arm(self):
        mfs = self.manifests()
        sha = json.loads(mfs[0].read_text(encoding="utf-8"))["design"]["notes"]["sha"]
        games = []
        leads = {"plan_vs_control": 4, "notes_vs_control": -2, "plan_vs_notes": 1}
        for mf in mfs:
            man = json.loads(mf.read_text(encoding="utf-8"))
            for g in man["games"]:
                for seat in ("player1", "player2"):
                    treated = seat == g["plan_seat"]
                    v = leads[g["arm_pairing"]]
                    games.append(mined(g["label"], seat, v if treated else -v, g["seat_arms"][seat], sha))
        mp = self.td / "mined.json"
        mp.write_text(json.dumps({"games": games}), encoding="utf-8")
        rows = E._load_rows(str(mp), [str(m) for m in mfs])
        arms = {(r["arm_pairing"], r["plan"]): r["arm"] for r in rows}
        self.assertEqual(arms[("plan_vs_notes", True)], "plan")
        self.assertEqual(arms[("plan_vs_notes", False)], "notes")
        self.assertEqual(arms[("notes_vs_control", False)], "control")
        res = E.paired_analysis(rows)
        self.assertEqual(res["arm_pairings"], ["plan_vs_control", "notes_vs_control", "plan_vs_notes"])
        self.assertNotIn("play", res, "a mixed run has no pooled estimate")
        for ap, v in leads.items():
            self.assertEqual(res["by_arm_pairing"][ap]["play"]["overall"]["mean_lead_r2_on"]["mean"], v, ap)
        # M15: the connector's measures are paired too (both seats made 10 calls: a difference of 0, one pair)
        calls = res["by_arm_pairing"]["plan_vs_control"]["connector"]["overall"]["calls"]
        self.assertEqual((calls["n"], calls["mean"]), (1, 0))
        rc, out, _ = run(["analyze", str(mp), "--manifest", *map(str, mfs)])
        self.assertEqual(rc, 0)
        self.assertIn("=== plan_vs_notes: plan + notes against notes", out)
        self.assertIn("Connector use, scored apart", out)
        rc, out, _ = run(["stop", str(mp), "--manifest", *map(str, mfs)])
        self.assertEqual(rc, 0)
        self.assertEqual(out.count("no verdict: 1 complete seed pair of 20"), 3)
        # without the manifests: the labels' arm words still split the arms
        res2 = E.paired_analysis(E._load_rows(str(mp)))
        self.assertEqual(sorted(res2["by_arm_pairing"]), sorted(leads))

    def test_analyze_refuses_a_treated_seat_with_another_hash(self):
        mfs = self.manifests()
        man = json.loads(mfs[0].read_text(encoding="utf-8"))
        sha = man["design"]["notes"]["sha"]
        a, b = man["games"]
        games = [
            mined(a["label"], "player1", 3, "plan", sha),
            mined(a["label"], "player2", -3, "control", sha),
            mined(b["label"], "player1", -1, "control", "0123456789abcdef"),
            mined(b["label"], "player2", 1, "plan", "0123456789abcdef"),
        ]
        with self.assertRaisesRegex(ValueError, r"1 treated seat\(s\) did not play with the run's notes store"):
            E.analysis_rows(games, man)
        games[3] = mined(b["label"], "player2", 1, "plan")  # no hash recorded at all
        with self.assertRaisesRegex(ValueError, "no hash recorded"):
            E.analysis_rows(games, man)


# ------------------------------------------------------------------------------------------------ M14: stop rule
def zero_sum(values, ap="plan_vs_control") -> list:
    out = []
    for k, v in enumerate(values):
        for seat, plan, x in (
            ("player1", True, v),
            ("player2", False, -v),
            ("player1", False, -v),
            ("player2", True, v),
        ):
            out.append(
                {
                    "matchup": "a:b",
                    "seed": k + 1,
                    "seat": seat,
                    "plan": plan,
                    "arm_pairing": ap,
                    "values": {"mean_lead_r2_on": x},
                }
            )
    return out


class TestStopRule(unittest.TestCase):
    def test_no_verdict_under_20_pairs(self):
        stop, line = E.stop_check(zero_sum([5] * 19))
        self.assertFalse(stop)
        self.assertIn("no verdict: 19 complete seed pairs of 20 for the look (1 more;", line)

    def test_look_at_20_pairs_on_99(self):
        stop, line = E.stop_check(zero_sum([4, 6] * 10))
        self.assertTrue(stop)
        self.assertIn("look (20 seed pairs, 40 games)", line)
        self.assertIn("99% interval", line)
        self.assertIn("clear, the treated seat is better: stop", line)

    def test_futility_at_the_look(self):
        stop, line = E.stop_check(zero_sum([3, -3.5] * 10))
        self.assertTrue(stop)
        self.assertIn("not above zero (futility)", line)
        stop, line = E.stop_check(zero_sum([0] * 20))
        self.assertTrue(stop)  # a mean of exactly zero is not above zero
        self.assertIn("futility", line)

    def test_continue_when_ahead_but_not_clear(self):
        stop, line = E.stop_check(zero_sum([1 + 4, 1 - 4] * 10))
        self.assertFalse(stop)
        self.assertIn("not clear: continue to 40 pairs (80 games)", line)

    def test_final_look_at_40_pairs_on_95(self):
        stop, line = E.stop_check(zero_sum([1 + 2.5, 1 - 2.5] * 20))
        self.assertTrue(stop)
        self.assertIn("final look (40 seed pairs, 80 games)", line)
        self.assertIn("95% interval", line)
        self.assertIn("clear, the treated seat is better", line)
        stop, line = E.stop_check(zero_sum([5, -5] * 20))
        self.assertIn("not clear at the final look", line)

    def test_per_arm_pairing(self):
        rows = zero_sum([4, 6] * 10) + zero_sum([5] * 3, "plan_vs_notes")
        with self.assertRaisesRegex(ValueError, "2 arm pairings"):
            E.stop_check(rows)
        got = {ap: (stop, line) for ap, stop, line in E.stop_lines(rows)}
        self.assertTrue(got["plan_vs_control"][0])
        self.assertIn(
            "plan_vs_notes (plan + notes against notes), mean_lead_r2_on: no verdict: 3", got["plan_vs_notes"][1]
        )


# ------------------------------------------------------------------------------------------------ M15: the miner
OLD = Path(os.environ.get("AGENT_BRIDGE_PLANEVAL2", "planeval2-not-on-this-machine")) / "games"


class TestMinerMeasures(Tmp):
    def folder(self) -> Path:
        d = self.td / "007_griza_polinore_s4001_notesp1"
        d.mkdir()
        trail1 = [
            {
                "kind": "seat_switches",
                "seat": "player1",
                "args": {
                    "seat_switches": {
                        "player1": {"game_plan": False, "lessons": True, "arm": "notes"},
                        "player2": {"game_plan": False, "lessons": False, "arm": "control"},
                    }
                },
            },
            {"kind": "notes_store", "seat": "player1", "args": {"notes_store": {"sha": "feedfacefeedface", "live": 7}}},
            {"kind": "notes", "seat": "player1", "args": {"event": "threats", "shown": True}},
            {"kind": "notes", "seat": "player1", "args": {"event": "shown", "ids": ["a", "b"], "file": "x"}},
            {"kind": "notes", "seat": "player1", "args": {"event": "at", "id": "c", "at": "bid"}},
            {"kind": "plan", "seat": "player1", "args": {"event": "check_shown", "trigger": ["big change"]}},
            {"kind": "plan", "seat": "player1", "args": {"event": "check_shown", "trigger": ["hold"]}},
            {
                "kind": "plan",
                "seat": "player1",
                "args": {"event": "game_write", "v": 1, "dropped": ["unknown field 'x'", "echo: given twice"]},
            },
            {"kind": "plan", "seat": "player1", "args": {"event": "check_shown", "trigger": ["two rounds"]}},
            {"kind": "plan", "seat": "player1", "args": {"event": "check_shown", "trigger": ["big change"]}},
            {"kind": "plan", "seat": "player1", "args": {"event": "rule_nudge", "n": 1, "form": "keep"}},
            {"kind": "plan", "seat": "player1", "args": {"event": "rule_nudge", "n": 0, "kind": "bid"}},
            {"kind": "act", "seat": "player1", "args": {}, "reply": "ok"},
        ]
        trail2 = [
            {"kind": "seat_switches", "seat": "player2", "args": trail1[0]["args"]},
            {"kind": "plan", "seat": "player2", "args": {"event": "rule_override", "n": 2}},
            {"kind": "act", "seat": "player2", "args": {}, "reply": "NOT SENT: a plan step stopped it"},
        ]
        for seat, tr in (("player1", trail1), ("player2", trail2)):
            (d / f"agent_trail_{seat}.jsonl").write_text("\n".join(json.dumps(t) for t in tr) + "\n", encoding="utf-8")
            (d / f"summary_{seat}.json").write_text(
                json.dumps({"calls": 40 if seat == "player1" else 30, "deciding_s": 99.5}), encoding="utf-8"
            )
        (d / "decisions.jsonl").write_text(
            json.dumps({"me": "player1", "p1": "griza:agent", "p2": "polinore:agent", "seed": 4001}) + "\n",
            encoding="utf-8",
        )
        return d

    def test_per_seat_measures(self):
        d = self.folder()
        p1, p2 = (MG.mine(r) for r in MG.records(d))
        c = p1["connector"]
        self.assertEqual((c["arm"], c["calls"], c["deciding_s"]), ("notes", 40, 99.5))
        self.assertEqual(c["reshows_by_trigger"], {"big change": 2, "hold": 1, "two rounds": 1})
        self.assertEqual((c["reshows"], c["reminders"], c["reminders_setup"]), (4, 1, 1))
        self.assertEqual((c["plan_fields_dropped"], p1["scalars"]["plan_fields_dropped"]), (2, 2))
        self.assertEqual(p2["connector"]["plan_fields_dropped"], 0, "a record without dropped fields")
        self.assertEqual((c["notes_shown"], c["notes_at"], c["threats_said"]), (["a", "b"], ["c"], True))
        self.assertEqual((c["notes_file_sha"], c["notes_live"], c["rule_stops"]), ("feedfacefeedface", 7, 0))
        self.assertEqual(p1["scalars"]["calls"], 40)
        self.assertEqual(p1["scalars"]["notes_shown_n"], 2)
        self.assertEqual(p1["scalars"]["threats_said"], 1)
        self.assertEqual(p2["connector"]["rule_stops"], 2)
        self.assertEqual(p2["connector"]["rule_stop_rows"], {"rule_override": 1})
        self.assertEqual(p2["scalars"]["calls"], 30)

    def test_by_plan_files_a_notes_seat_under_its_arm(self):
        self.assertEqual(MG.plan_group({"arm": "notes", "game_plan": False}), "notes")
        self.assertEqual(MG.plan_group({"arm": "control", "game_plan": False}), "control")
        self.assertEqual(MG.plan_group({"game_plan": True}), "plan")
        d = self.folder()
        out = self.td / "o.json"
        with contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(MG.main([str(d), "--by", "plan", "--json", str(out)]), 0)
        self.assertEqual(sorted(json.loads(out.read_text(encoding="utf-8"))["by_plan"]), ["control", "notes"])

    def test_old_games_still_mine(self):
        if not OLD.is_dir():
            self.skipTest("planeval2 not on this machine")
        d = sorted(OLD.iterdir())[0]
        for g in (MG.mine(r) for r in MG.records(d)):
            c = g["connector"]
            self.assertIsInstance(c["calls"], int)
            self.assertEqual(c["rule_stops"], c["rule_stops"])  # computed, no error
            self.assertIn(g["arm"], ("plan", "control"))


if __name__ == "__main__":
    unittest.main()
