"""S298: the mined notes store wired into the plan step (notes_view.py, core.py, game_plan.py), the enemy threat list,
decision-time facts, the live `lessons write` as a game report, the measurement arms (eval_pairs.py, two_seats.py,
mine_games.py), the carry-over of the old shared notes (mine_lessons.py import-old), the card guard's relic wordings,
and the stale setup-bid line.

Every store here is synthetic (invented ids, texts and figures); the decks and views are the repo's card data and
the recorded fixture the plan tests already use.

    python -m unittest scripts.agent_bridge.tests.test_s298_notes_wiring
"""

from __future__ import annotations

import copy
import json
import os
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(Path(__file__).resolve().parent))
import card_facts as F  # noqa: E402
import eval_pairs as E  # noqa: E402
import game_plan as G  # noqa: E402
import mine_games as MG  # noqa: E402
import mine_lessons as ML  # noqa: E402
import notes_view as NV  # noqa: E402
import two_seats as T  # noqa: E402
from test_game_plan import clean_env, deck30, plan_core, setup_case  # noqa: E402

NOTES_ENV = "AGENT_BRIDGE_NOTES_FILE"


def ev(strength="strong", gain_lo=0.2, n=(10, 10), wr=(0.7, 0.3)):
    return {
        "n_with": n[0],
        "n_without": n[1],
        "wins_with": round(wr[0] * n[0]),
        "wins_without": round(wr[1] * n[1]),
        "wr_with": wr[0],
        "wr_without": wr[1],
        "lead_with": 3.0,
        "lead_without": -2.0,
        "diff": round(wr[0] - wr[1], 3),
        "ci": [0.1, 0.6],
        "strength": strength,
        "halves_agree": True,
        "gain": round(wr[0] - wr[1], 3),
        "gain_lo": gain_lo,
    }


def note(nid, text, cand=None, own="any", enemy="any", effects=(), sign="+", when=None, at=None, kind="play", **e):
    n = {
        "id": nid,
        "text": text,
        "keys": {"own": own, "enemy": enemy, "effects": list(effects)},
        "candidate": cand or f"cond_{nid}@all",
        "sign": sign,
        "kind": kind,
        "status": "live",
        "evidence": ev(**e),
    }
    if when:
        n["when"] = when
    if at:
        n["at"] = at
    return n


def store(*notes):
    return {"notes": list(notes), "pairs": {}, "pair_min": 5}


class Env(unittest.TestCase):
    """A clean environment, the notes cache reset, a temporary folder."""

    def setUp(self):
        self._env = mock.patch.dict(os.environ, {})
        self._env.start()
        clean_env()
        os.environ.pop(NOTES_ENV, None)
        NV.reset()
        self.tmp = Path(tempfile.mkdtemp())

    def tearDown(self):
        NV.reset()
        self._env.stop()

    def notes_file(self, st) -> Path:
        p = self.tmp / "notes.json"
        p.write_text(json.dumps(st), encoding="utf-8")
        os.environ[NOTES_ENV] = str(p)
        NV.reset()
        return p

    def core(self, lessons=True, plan=False):
        if lessons:
            os.environ["AGENT_BRIDGE_LESSONS"] = "1"
        if plan:
            os.environ["AGENT_BRIDGE_GAME_PLAN"] = "1"
        c = plan_core()
        c.game_dir = self.tmp / "game"
        c.game_dir.mkdir(exist_ok=True)
        return c

    @staticmethod
    def show(c, v, d):
        c.adapter.view_data = v
        c.adapter.queue = [d]
        return c.wait_for_turn(1.0)


GRIZA_NOTE = note("griza_fact", "Griza seats won {wr_with} with it vs {wr_without} ({n} seat-games).", own="griza")
OTHER_NOTE = note("sigrith_fact", "A Sigrith fact.", own="sigrith")
CANCEL_NOTE = note("cancel_fact", "Against spell cancels: {wr_with} vs {wr_without}.", effects=["enemy:spell_cancel"])
MILL_NOTE = note("mill_fact", "Against mill: a fact.", effects=["enemy:mill"])
WEAK_NOTE = note("weak_fact", "A weak fact about husks.", strength="weak", gain_lo=-0.1)


# ---------------------------------------------------------------------------------------------- item 1
class TestNotesAtPlanTime(Env):
    def test_no_notes_file_nothing_is_shown(self):
        c = self.core()
        out = c.wait_for_turn(1.0)
        self.assertNotIn("LESSONS", out)
        self.assertNotIn("lessons`", out, "no pointer to the old shared file")

    def test_the_snapshot_is_read_once(self):
        p = self.notes_file(store(GRIZA_NOTE))
        a = NV.snapshot()
        p.write_text(json.dumps(store(OTHER_NOTE)), encoding="utf-8")
        b = NV.snapshot()
        self.assertIs(a, b)
        self.assertEqual([n["id"] for n in b["store"]["notes"]], ["griza_fact"])

    def test_the_first_decision_shows_the_picked_notes_with_numbers(self):
        self.notes_file(store(GRIZA_NOTE, OTHER_NOTE, CANCEL_NOTE, MILL_NOTE, WEAK_NOTE))
        c = self.core()
        out = c.wait_for_turn(1.0)
        lines = [ln for ln in out.split("\n") if ln.startswith(("LESSONS", "  - "))]
        head = next(ln for ln in lines if ln.startswith("LESSONS ("))
        self.assertIn("`lessons more`", head)
        body = "\n".join(lines)
        self.assertIn("Griza seats won 70% with it vs 30% (20 seat-games).", body)
        self.assertIn("Against spell cancels: 70% vs 30%.", body, "the enemy deck (Polinore) has spell_cancel")
        for absent in ("A Sigrith fact", "Against mill", "A weak fact"):
            self.assertNotIn(absent, body)
        self.assertNotIn(G.START_LESSONS, out)
        self.assertEqual(sorted(c.notes_state["shown"]), ["cancel_fact", "griza_fact"])

    def test_at_most_five_notes_and_800_characters(self):
        # "=" notes: the pair check lets them stand together (no untested-pair limit), so only the budget cuts
        many = [note(f"n{i:02d}", f"Fact {i:02d} " + "x" * 150, sign="=", gain_lo=0.5 - i / 100) for i in range(9)]
        self.notes_file(store(*many))
        c = self.core()
        out = c.wait_for_turn(1.0)
        notes = [ln for ln in out.split("\n") if ln.startswith("  - Fact")]
        self.assertLessEqual(len(notes), 5)
        self.assertLessEqual(sum(len(ln) for ln in notes), 800)
        self.assertGreaterEqual(len(notes), 4)

    def test_shown_once_a_game(self):
        self.notes_file(store(GRIZA_NOTE))
        c = self.core()
        c.wait_for_turn(1.0)
        d, v, _ = setup_case()
        out = self.show(c, v, dict(d, id=2, type="turn:placement:terrain_3"))
        self.assertNotIn("Griza seats won", out)

    def test_a_seat_with_the_plan_but_without_lessons_sees_no_notes(self):
        self.notes_file(store(GRIZA_NOTE))
        c = self.core(lessons=False, plan=True)
        self.assertNotIn("Griza seats won", c.wait_for_turn(1.0))


# ---------------------------------------------------------------------------------------------- item 2
class TestLessonsMore(Env):
    def test_more_lists_the_others_and_a_word_searches(self):
        self.notes_file(store(GRIZA_NOTE, WEAK_NOTE, OTHER_NOTE, MILL_NOTE))
        c = self.core()
        c.wait_for_turn(1.0)
        out = c.lessons_cmd("more")
        self.assertIn("A weak fact about husks.", out)
        self.assertNotIn("Griza seats won", out, "shown already")
        self.assertNotIn("A Sigrith fact", out, "another Seeker's")
        w = c.lessons_cmd("more sigrith")
        self.assertIn("A Sigrith fact.", w, "a word finds notes by their keys")
        self.assertIn("Against mill", c.lessons_cmd("more mill"))

    def test_more_keeps_the_budget(self):
        many = [note(f"w{i:02d}", f"Weak {i:02d} " + "y" * 150, strength="weak", gain_lo=-i / 100) for i in range(9)]
        self.notes_file(store(*many))
        c = self.core()
        c.wait_for_turn(1.0)
        out = c.lessons_cmd("more")
        lines = [ln for ln in out.split("\n") if ln.startswith("- Weak")]
        self.assertLessEqual(len(lines), 5)
        self.assertLessEqual(sum(len(ln) + 1 for ln in lines), 800)
        self.assertIn("more", out.split("\n")[-1])

    def test_without_a_notes_file(self):
        c = self.core()
        c.wait_for_turn(1.0)
        self.assertIn("no notes", c.lessons_cmd("more").lower())


# ---------------------------------------------------------------------------------------------- item 3
class TestGameReport(Env):
    def test_a_report_is_stored_and_never_shown(self):
        p = self.notes_file(store(GRIZA_NOTE))
        c = self.core()
        c.wait_for_turn(1.0)
        text = "What decided it: " + "z" * 2000
        out = c.lessons_cmd("write " + text)
        self.assertNotIn("REFUSED", out)
        self.assertIn("report", out)
        c.lessons_cmd("write a second report")
        stored = (c.game_dir / NV.GAME_REPORT_FILE).read_text(encoding="utf-8")
        self.assertIn(text, stored, "whole, no length cut")
        self.assertIn("a second report", stored)
        rows = [json.loads(x) for x in (p.parent / NV.REPORTS_FILE).read_text(encoding="utf-8").splitlines()]
        self.assertEqual([r["text"] for r in rows], [text, "a second report"])
        self.assertEqual(rows[0]["seeker"], "griza")
        for ask in ("", "more", "more decided"):
            self.assertNotIn("zzzz", c.lessons_cmd(ask))
        d, v, _ = setup_case()
        self.assertNotIn("zzzz", self.show(c, v, dict(d, id=5, type="turn:placement:terrain_3")))

    def test_a_report_without_a_notes_file_goes_to_the_game_folder(self):
        c = self.core()
        c.wait_for_turn(1.0)
        self.assertNotIn("REFUSED", c.lessons_cmd("write short"))
        self.assertTrue((c.game_dir / NV.GAME_REPORT_FILE).is_file())

    def test_consolidate_is_gone_and_the_end_line_is_one_optional_line(self):
        c = self.core()
        c.wait_for_turn(1.0)
        self.assertIn("no longer", c.lessons_cmd("consolidate a\nb"))
        self.assertEqual(G.LESSONS_END_LINE.count("\n"), 0)
        self.assertIn("optional", G.LESSONS_END_LINE.lower())
        self.assertIn("never shown", G.LESSONS_END_LINE)
        self.assertNotIn("consolidate", G.help_text(False, True))
        self.assertIn("optional", E.PLAN_LINES[-1].lower())


# ---------------------------------------------------------------------------------------------- item 4
CLOCK_NOTE = note(
    "clock_fact", "With the deck clock on your side and level or ahead: {wr_with}.", when="deck_clock_favours_me"
)
UNKNOWN_WHEN = note("odd_fact", "A fact under a condition the connector cannot judge.", when="moon_is_full")


def clock_view(v, me_short, opp_short, me_m, opp_m, rnd=None, phase=None):
    v = copy.deepcopy(v)
    v["clock"] = {"me": {"short_round": me_short}, "opp": {"short_round": opp_short}}
    v["me"]["mastery"], v["opp"]["mastery"] = me_m, opp_m
    if rnd is not None:
        v["round"] = rnd
    if phase is not None:
        v["phase"] = phase
    return v


class TestLiveConditions(Env):
    def test_live_tags(self):
        _d, v, _ = setup_case()

        def clock(*a):
            # S318: live_tags also gives board conditions (behind, carriers, ...); this test reads the clock tag
            return NV.live_tags(clock_view(v, *a)) & {"deck_clock_favours_me"}

        self.assertEqual(clock(16, 13, 10, 10), {"deck_clock_favours_me"})
        self.assertEqual(clock(16, 13, 9, 10), set(), "behind")
        self.assertEqual(clock(12, 13, 20, 10), set(), "my deck runs out first")
        self.assertEqual(clock(None, 13, 0, 0), {"deck_clock_favours_me"})
        self.assertEqual(NV.live_tags({"me": {}, "opp": {}}), set(), "no clock: not known")

    def test_gated_shown_and_withdrawn(self):
        self.notes_file(store(CLOCK_NOTE, UNKNOWN_WHEN))
        c = self.core()
        d, v, _ = setup_case()
        out = self.show(c, clock_view(v, 16, 13, 0, 0), d)
        self.assertIn("With the deck clock on your side", out)
        self.assertNotIn("cannot judge", out)
        # R2, the seat now behind: one line says the note no longer holds, once
        v2 = clock_view(v, 16, 13, 5, 20, rnd=2, phase="action")
        out2 = self.show(c, v2, dict(d, id=7, round=2, type="action_select_unit", own_activation=True))
        withdrawn = [ln for ln in out2.split("\n") if ln.startswith("LESSONS: no longer holds")]
        self.assertEqual(len(withdrawn), 1, out2)
        self.assertIn("deck clock", withdrawn[0])
        out3 = self.show(c, v2, dict(d, id=8, round=2, type="action_select_unit", own_activation=True))
        self.assertNotIn("no longer holds", out3)
        # true again: shown again, as a new fact
        v4 = clock_view(v, 16, 13, 25, 20, rnd=3, phase="action")
        out4 = self.show(c, v4, dict(d, id=9, round=3, type="action_select_unit", own_activation=True))
        self.assertIn("With the deck clock on your side", out4)

    def test_false_at_the_start_not_shown_then_shown_when_true(self):
        self.notes_file(store(CLOCK_NOTE))
        c = self.core()
        d, v, _ = setup_case()
        self.assertNotIn("deck clock on your side", self.show(c, clock_view(v, 16, 13, 0, 5), d))
        v2 = clock_view(v, 16, 13, 12, 5, rnd=2, phase="action")
        out = self.show(c, v2, dict(d, id=3, round=2, type="action_select_unit", own_activation=True))
        self.assertIn("With the deck clock on your side", out)

    def test_with_the_plan_check_the_withdrawal_waits_for_the_re_show(self):
        self.notes_file(store(CLOCK_NOTE))
        c = self.core(plan=True)
        d, v, _ = setup_case()
        self.show(c, clock_view(v, 16, 13, 0, 0), d)
        self.assertIn("clock_fact", c.notes_state["when_live"])
        v2 = clock_view(v, 16, 13, 5, 20, rnd=2, phase="action")
        with mock.patch.object(G.PlanBook, "reshow", return_value=None):
            out = self.show(c, v2, dict(d, id=7, round=2, type="action_select_unit", own_activation=True))
        self.assertNotIn("no longer holds", out)
        with mock.patch.object(G.PlanBook, "reshow", return_value="GAME PLAN CHECK (R2, plan v1): test."):
            out = self.show(c, v2, dict(d, id=8, round=2, type="action_select_unit", own_activation=True))
        self.assertIn("GAME PLAN CHECK (", out)
        self.assertEqual(sum(ln.startswith("LESSONS: no longer holds") for ln in out.split("\n")), 1)


# ---------------------------------------------------------------------------------------------- item 5
class TestThreatList(Env):
    def test_from_the_enemy_deck_with_numbers_and_short(self):
        t = NV.threat_list(deck30("polinore"), "Polinore, Prime Archivist", "Runefold Gauntlet")
        self.assertTrue(t.startswith("ENEMY THREATS"), t)
        self.assertLessEqual(len(t), 600)
        for s in (
            "Polinore, Prime Archivist RNG 12",
            "Momentum Weaver RNG 10",
            "Liastrum Discharge up to 4",
            "Demanifest",
        ):
            self.assertIn(s, t)
        self.assertIn("Neutralizing Ward", t)
        self.assertIn("cancel", t)

    def test_mill_long_charges(self):
        j = NV.threat_list(deck30("jonru"), "Mad Jonru, Starving Maw", "Malwat Cauldron")
        self.assertIn("mill", j)
        self.assertLessEqual(len(j), 600)
        th = NV.threat_list(deck30("thundersteps"), "Thundersteps", "Storm's Eye")
        self.assertIn("Tarok Beast SPD 10", th)
        self.assertIsNone(NV.threat_list(None, "Thundersteps", None), "an unknown list: nothing")

    def test_shown_once_at_the_first_deploy_decision(self):
        c = self.core()
        d, v, _ = setup_case()
        self.assertNotIn("ENEMY THREATS", self.show(c, v, d))
        v2 = copy.deepcopy(v)
        v2["phase"] = "deploy"
        out = self.show(c, v2, dict(d, id=4, type="deploy_select"))
        self.assertEqual(sum(ln.startswith("ENEMY THREATS") for ln in out.split("\n")), 1)
        self.assertIn("Polinore, Prime Archivist RNG 12", out)
        self.assertNotIn("ENEMY THREATS", self.show(c, v2, dict(d, id=5, type="deploy_select")))

    def test_the_control_seat_sees_none(self):
        c = self.core(lessons=False)
        d, v, _ = setup_case()
        self.show(c, v, d)
        v2 = copy.deepcopy(v)
        v2["phase"] = "deploy"
        self.assertNotIn("ENEMY THREATS", self.show(c, v2, dict(d, id=4, type="deploy_select")))


# ---------------------------------------------------------------------------------------------- item 6
BID_NOTE = note("bid_fact", "Setup-bid winners won {wr_with} ({n} seat-games).", at="bid", sign="=")
CLAIM_NOTE = note("claim_fact", "Carriers that stay back keep relics: {wr_with} vs {wr_without}.", at="claim")
DEPLOY_NOTE = note("deploy_fact", "Round-1 claim leaders won {wr_with}.", at="deploy")


class TestDecisionFacts(Env):
    def test_select_filters_by_at(self):
        st = store(GRIZA_NOTE, BID_NOTE, CLAIM_NOTE)
        r = ML.select(st, st, "griza", "polinore")
        self.assertEqual([n["id"] for n in r["picked"]], ["griza_fact"], "plan time: no decision note")
        r = ML.select(st, st, "griza", "polinore", at="bid")
        self.assertEqual([n["id"] for n in r["picked"]], ["bid_fact"])

    def test_bid_claim_deploy_once_each(self):
        self.notes_file(store(GRIZA_NOTE, BID_NOTE, CLAIM_NOTE, DEPLOY_NOTE))
        c = self.core()
        d, v, _ = setup_case()
        first = self.show(c, v, d)
        self.assertNotIn("Setup-bid winners", first)
        bid = dict(d, id=2, type="setup_bid")
        out = self.show(c, v, bid)
        self.assertEqual(sum("Setup-bid winners won" in ln for ln in out.split("\n")), 1)
        self.assertNotIn("Setup-bid winners", self.show(c, v, dict(bid, id=3)))
        v2 = copy.deepcopy(v)
        v2["phase"] = "deploy"
        out = self.show(c, v2, dict(d, id=4, type="deploy_select"))
        self.assertIn("Round-1 claim leaders won", out)
        v3 = copy.deepcopy(v)
        v3["round"], v3["phase"] = 1, "end"
        out = self.show(c, v3, dict(d, id=6, type="relic_claim"))
        self.assertIn("Carriers that stay back keep relics", out)
        self.assertEqual(sorted(c.notes_state["at"]), ["bid_fact", "claim_fact", "deploy_fact"])

    def test_store_format_takes_at(self):
        self.assertEqual(set(ML.AT_KEYS), {"bid", "claim", "deploy"})


# ---------------------------------------------------------------------------------------------- item 7
KW = dict(token_dir="T", workdir_base="W")


class TestArms(Env):
    def rows(self):
        return E.plan_games([("griza", "polinore")], 2, seed=2001)

    def test_serve_args_per_arm(self):
        r = self.rows()[0]
        a = E.serve_args(r, arm="notes", notes_file="N/notes.json", **KW)
        self.assertEqual(a[a.index("--game-plan-seat") + 1], "none")
        self.assertEqual(a[a.index("--lessons-seat") + 1], r["plan_seat"])
        self.assertEqual(a[a.index("--notes-file") + 1], "N/notes.json")
        p = E.serve_args(r, arm="plan", notes_file="N/notes.json", **KW)
        self.assertEqual(p[p.index("--game-plan-seat") + 1], r["plan_seat"])
        self.assertEqual(p[p.index("--lessons-seat") + 1], r["plan_seat"])
        with self.assertRaisesRegex(ValueError, "notes arm needs --notes-file"):
            E.serve_args(r, arm="notes", **KW)

    def test_a_seat_may_have_the_notes_without_the_plan(self):
        sw = T.seat_switches(True, False, False, "none", "p1")
        self.assertEqual(sw["player1"], {"game_plan": False, "lessons": True})
        self.assertEqual(T.arm_of(sw["player1"]), "notes")
        self.assertEqual(T.arm_of({"game_plan": True, "lessons": True}), "plan")
        self.assertEqual(T.arm_of({"game_plan": False, "lessons": False}), "control")

    def test_manifest_and_briefs_say_the_arm(self):
        rows = E.design([("griza", "polinore", 1)], 1)
        man = E.manifest(rows, None, notes_file="N/notes.json", arm="notes", **KW)
        g = man["games"][0]
        self.assertEqual(g["arm"], "notes")
        self.assertIn("_notes", g["id"])
        self.assertIn("--notes-file", g["args"])
        brief = E.brief_text(g, g["plan_seat"])
        self.assertIn("`lessons`", brief)
        self.assertNotIn("`plan`", brief)
        self.assertNotIn("plan setup", brief)

    def test_analysis_reads_the_arm_and_old_records(self):
        def rec(seat, arm=None, gp=None, mean=1.0):
            g = {
                "game": f"f/{seat}",
                "seat": seat,
                "seeker": "griza" if seat == "player1" else "polinore",
                "enemy": "polinore" if seat == "player1" else "griza",
                "seed": 2001,
                "through": {"result": "win"},
                "scalars": {"mean_lead_r2_on": mean},
                "game_plan": gp,
            }
            if arm is not None:
                g["arm"] = arm
            return g

        rows = E.analysis_rows([rec("player1", arm="notes", gp=False), rec("player2", arm="control", gp=False)])
        self.assertEqual({r["seat"]: r["plan"] for r in rows}, {"player1": True, "player2": False})
        old = E.analysis_rows([rec("player1", gp=True), rec("player2", gp=False)])
        self.assertEqual({r["seat"]: r["plan"] for r in old}, {"player1": True, "player2": False})

    def test_mine_games_arm(self):
        self.assertEqual(MG.arm_of({"game_plan": True, "lessons": False, "arm": "plan_only"}), "plan_only")
        self.assertEqual(MG.arm_of({"game_plan": False, "lessons": True}), "notes")
        self.assertIsNone(MG.arm_of(None))


# ---------------------------------------------------------------------------------------------- item 8
OLD = {
    "matchups": {
        "a~b": [{"text": "Old note one, keep me."}, {"text": "Old note two, wrong."}, {"text": "Old fault note."}],
        "c~d": [{"text": "No verdict for me."}],
    },
    "archive": [],
}


class TestImportOld(Env):
    def test_import(self):
        src = self.tmp / "lessons.json"
        src.write_text(json.dumps(OLD), encoding="utf-8")
        ver = self.tmp / "verdicts.txt"
        ver.write_text("a~b#1: keep\na~b#2: drop\na~b#3: connector\n# a comment\n", encoding="utf-8")
        st_path = self.tmp / "store.json"
        rc = ML.main(["import-old", str(src), "--verdicts", str(ver), "--store", str(st_path)])
        self.assertEqual(rc, 0)
        st = json.loads(st_path.read_text(encoding="utf-8"))
        by = {n["id"]: n for n in st["notes"]}
        self.assertEqual(set(by), {"old_a~b_1", "old_a~b_3"})
        k = by["old_a~b_1"]
        self.assertEqual((k["source"], k["kind"], k["evidence"]["strength"]), ("old", "play", "weak"))
        self.assertEqual(k["keys"]["pair"], ["a", "b"])
        self.assertEqual(by["old_a~b_3"]["kind"], "connector")
        # again: nothing doubled
        ML.main(["import-old", str(src), "--verdicts", str(ver), "--store", str(st_path)])
        self.assertEqual(len(json.loads(st_path.read_text(encoding="utf-8"))["notes"]), 2)

    def test_old_notes_match_either_seat_and_only_on_lookup(self):
        old = ML.old_note("a~b", 1, "Old note one, keep me.", "keep")
        st = store(old)
        self.assertEqual(ML.select(st, st, "a", "b")["picked"], [], "weak: not at plan time")
        self.assertEqual(len(ML.select(st, st, "b", "a", include_weak=True)["picked"]), 1)
        self.assertEqual(ML.select(st, st, "a", "c", include_weak=True)["picked"], [])
        self.assertIn("Old note one", ML.render(old))
        ML.attach(st, {"candidates": {}})
        self.assertEqual(st["notes"][0]["status"], "live", "attach leaves an old note alone")


# ---------------------------------------------------------------------------------------------- item 9
class TestRelicWordings(unittest.TestCase):
    def test_refused(self):
        for t in (
            "Helm of Wrath Vorendal needs four attackers.",
            "Kar-Mamok: Tempest Scepter shooter.",
            "Liena: Tempest Scepter shooter, Arcane Mirroring.",
            "Vorendal has Helm of Wrath.",
        ):
            r, _n = F.check(t)
            self.assertTrue(any("is a relic" in x for x in r), (t, r))

    def test_still_passes(self):
        for t in (
            "Kill the Helm of Wrath carrier first.",
            "Vorendal carried Helm of Wrath in one game.",
            "Helm of Wrath on Vorendal hits hard.",
            "Claim Tempest Scepter with Kar-Mamok.",
            "Vorendal has Persist.",
        ):
            r, _n = F.check(t)
            self.assertFalse(any("is a relic" in x for x in r), (t, r))


# ---------------------------------------------------------------------------------------------- item 10
class TestStaleBidLine(unittest.TestCase):
    def test_gone(self):
        src = (HERE / "game_plan.py").read_text(encoding="utf-8")
        self.assertNotIn("35 of 72", src)
        self.assertNotIn("35 of 72", G.plan_help_full())


if __name__ == "__main__":
    unittest.main()
