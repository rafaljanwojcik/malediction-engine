"""S303 fix round, group B (the plan step; the adjudicated verdict of 2026-12-25): the plan exists to help the agent
play; nothing in it may stop, delay, refuse or drop a game action, and it must not flood the context.

- B1: a plan step anywhere in an act is taken out of it; the game steps run in order;
- M1: a win that counts on the deck end gets one line of live facts when the deck clock no longer favours holding
  (at the write and at each re-show), and that flip shows the plan again;
- M2: a write with some bad fields or rules stores the rest and names what was dropped in one line;
- M16: a card written beside its own code (or named again away from it) counts once;
- keep-echo says nothing on a stage before R3 unless the rule names a round; the missing-win note asks no round;
- M17: the table's planning step never refuses a setup plan;
- core: a claim note only when its relic is offered (M11); a refused step's reminder is dropped with it; rules
  already reminded this round build no facts; `plan keep` is out of the usage;
- M9: a Seeker out-of-reach rule is reminded once a game, and the help suggests none;
- M12: the enemy threat list in both treated arms, never for a control seat.

    python -m unittest scripts.agent_bridge.tests.test_s303_plan_fixes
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
import game_plan as G  # noqa: E402
import notes_view as NV  # noqa: E402
import plan_rules as R  # noqa: E402
from core import Core  # noqa: E402
from test_core import VIEW, Fake, menu, prompt  # noqa: E402
from test_game_plan import clean_env, plan_core, setup_case  # noqa: E402
from test_plan_wiring import WIN, EnvCase, plan_rows  # noqa: E402

LIENA_JONRU = {
    "own": {"Epitaph Librarian": 2, "Arcane Sentinel": 2},
    "enemy": {"Stitched Corpse": 2, "Fleshripper": 2, "Tormented Head": 1},
    "own_seeker": "Liena, Who Dreams",
    "enemy_seeker": "Mad Jonru, Starving Maw",
}
WIN_103 = (
    "claim husk_3 in R1 and husk_1 later, deny enemy claims; Jonru's deck runs short at the R9 Refresh, so lead and "
    "hold to R9"
)


def snap(rnd, lead, me_short=13, opp_short=9):
    v = {
        "round": rnd,
        "me": {"mastery": max(lead, 0) + 10},
        "opp": {"mastery": max(-lead, 0) + 10},
        "units": [{"id": "M1", "card": "Liena, Who Dreams", "mine": True, "seeker": True}],
        "clock": {"me": {"short_round": me_short}, "opp": {"short_round": opp_short}},
    }
    return G.snapshot(v)


# --------------------------------------------------------------------------------------------- B1
class TestPlanStepsAnywhere(EnvCase):
    def test_split_takes_plan_steps_from_any_place(self):
        self.assertEqual(G.split_plan_steps(["1", "plan keep", "2"]), (["plan keep"], ["1", "2"]))
        self.assertEqual(
            G.split_plan_steps(["plan rule 1 off", "end", "plan amend win: husk_2 by R5"]),
            (["plan rule 1 off", "plan amend win: husk_2 by R5"], ["end"]),
        )
        self.assertEqual(G.split_plan_steps(["plan keep"]), (["plan keep"], []))

    def test_the_verdict_probe_a_trailing_plan_step_stops_nothing(self):
        # probe1 case A: act ["1", "plan amend targets: E1", "4"] stopped at step 2 and dropped the '4'
        c, ad = self.core([dict(menu(1), round=2), menu(2), menu(99)])
        c.plan_cmd("game\n" + WIN)
        out = c.act(["1", "plan amend targets: E1", "end"])
        self.assertEqual([a[1] for a in ad.answers], ["1", "4"], out)
        self.assertNotIn("STOPPED", out)
        self.assertNotIn("NOT CARRIED OUT", out)
        self.assertEqual(c.plan.game.fields.get("targets"), "E1", "the amend applied")

    def test_a_refused_plan_step_in_the_middle_drops_nothing(self):
        c, ad = self.core([dict(menu(1), round=2), menu(2), menu(99)])
        c.plan_cmd("game\n" + WIN)
        out = c.act(["1", "plan amend targets: the archers", "end"])
        self.assertEqual(len(ad.answers), 2, out)
        self.assertIn(G.PLAN_STEP_REFUSED, out)
        self.assertNotIn("STOPPED", out)

    def test_a_plan_step_after_the_last_game_step(self):
        c, ad = self.core([dict(menu(1), round=3), menu(99)], rnd=3)
        c.plan_cmd("game\n" + WIN)
        out = c.act(["4", "plan amend win: claims on husk_1 and husk_2 for 40 by R7"])
        self.assertEqual(len(ad.answers), 1, out)
        self.assertIn("plan amended", out)
        self.assertNotIn("STOPPED", out)


# --------------------------------------------------------------------------------------------- M1
class TestDeckHoldLine(unittest.TestCase):
    def setUp(self):
        self._env = mock.patch.dict(os.environ, {})
        self._env.start()
        clean_env()

    def tearDown(self):
        self._env.stop()

    def test_the_line_reads_the_live_clock_and_lead(self):
        # S318: the enemy's deck end far off (more than 2 rounds) is said as a distance, never as a way to win
        line = G.hold_line(WIN_103, snap(1, 0))
        self.assertIn("8 rounds away (the enemy short at the R9 Refresh)", line)
        self.assertNotIn("wins for you", line)
        line = G.hold_line(WIN_103, snap(3, -20))
        self.assertIn("behind by 20", line)
        self.assertIn("the enemy short at the R9 Refresh", line)
        self.assertIsNone(G.hold_line(WIN_103, snap(7, 0)), "level, the enemy short first and near: holding still wins")
        line = G.hold_line(WIN_103, snap(3, 5, me_short=8, opp_short=9))
        self.assertIn("you run short first (you at the R8 Refresh, the enemy at R9)", line)
        self.assertNotIn("behind", line)
        self.assertIsNone(G.hold_line("claims on husk_1 for 40 by R6", snap(3, -20)), "no deck-end win: no line")
        self.assertIsNone(G.hold_line(WIN_103, {"lead": None, "deck_short": None}), "nothing known: no line")
        for word in ("must", "should", "attack"):
            self.assertNotIn(word, line, "facts, not an order")

    def test_game_103_replayed(self):
        # replay_reshow_103: the recorded plan, the lead 0, 0, -20, -20, -39, the clock me R13 / the enemy R9
        b = G.PlanBook()
        ok, rep = b.write_game(
            "game\nwin: " + WIN_103 + "\ntargets: E2 Epitaph Librarian", {"lists": LIENA_JONRU}, 1, 5, snap=snap(1, 0)
        )
        self.assertTrue(ok, rep)
        self.assertNotIn("deck clock no longer favours", rep)
        self.assertIsNone(b.reshow(snap(2, 0), 2, 102))
        r3 = b.reshow(snap(3, -20), 3, 103)
        self.assertIn("behind by 20", r3)
        # S313 (P1): the enemy runs short first: the deck end still wins, whatever the mastery; S318: said only within
        # 2 rounds of it (here 6 rounds away: the distance instead)
        self.assertEqual(r3.count("that Refresh wins for you whatever the mastery"), 0)
        self.assertIn("6 rounds away", r3)
        self.assertNotIn("deck clock no longer favours", r3)
        rows = [e for e in b.events if e["event"] == "check_shown"]
        self.assertIn("hold", rows[-1]["trigger"])
        r5 = b.reshow(snap(5, -39), 5, 105)
        self.assertIn("behind by 39", r5)

    def test_the_flip_alone_shows_the_plan(self):
        b = G.PlanBook()
        b.write_game("game\nwin: hold until their deck runs out", {"lists": LIENA_JONRU}, 1, 5, snap=snap(1, 5))
        text = b.reshow(snap(2, -3), 2, 50)  # a drop of 8: under the lead trigger
        self.assertIsNotNone(text)
        self.assertIn("behind by 3", text)
        self.assertEqual([e for e in b.events if e["event"] == "check_shown"][-1]["trigger"], ["hold"])
        self.assertIsNone(b.reshow(snap(2, -4), 2, 51), "once: no new flip")

    def test_said_at_the_write_when_already_against(self):
        b = G.PlanBook()
        ok, rep = b.write_game(
            "game\nwin: hold until their deck runs out", {"lists": LIENA_JONRU}, 1, 5, snap=snap(1, 0, 8, 9)
        )
        self.assertTrue(ok)
        self.assertEqual(rep.count("deck clock no longer favours"), 1)

    def test_an_amend_of_the_win_through_core_says_it(self):
        with mock.patch.dict(os.environ, {"AGENT_BRIDGE_GAME_PLAN": "1"}):
            clean_env()
            os.environ["AGENT_BRIDGE_GAME_PLAN"] = "1"
            v = copy.deepcopy(VIEW)
            v["me"]["mastery"], v["opp"]["mastery"] = 5, 20
            v["clock"] = {"first_short": "opp", "me": {"short_round": 12}, "opp": {"short_round": 9}}
            ad = Fake([menu(1), menu(99)])
            ad.view_data = v
            c = Core(ad)
            c.trail = lambda *a: None
            c.wait_for_turn(1.0)
            self.assertIn("stored", c.plan_cmd("game\n" + WIN))
            out = c.plan_cmd("amend win: hold until their deck runs out at R9")
            self.assertIn("plan amended", out)
            self.assertIn("behind by 15", out)


# --------------------------------------------------------------------------------------------- M2
class TestPartialWrites(unittest.TestCase):
    def setUp(self):
        self._env = mock.patch.dict(os.environ, {})
        self._env.start()
        clean_env()

    def tearDown(self):
        self._env.stop()

    CTX = {"lists": LIENA_JONRU, "units": {"E1": "Fleshripper", "E2": "Stitched Corpse", "M1": "Epitaph Librarian"}}

    def test_a_bad_field_is_dropped_the_rest_stored(self):
        g = G.GamePlan()
        ok, rep = g.write("win: husk_2 by R6\ntargets: their fragile units\necho: keep 2 for Arcane Sentinel", self.CTX)
        self.assertTrue(ok, rep)
        self.assertEqual(set(g.fields), {"win", "echo"})
        lines = rep.split("\n")
        self.assertTrue(lines[0].startswith("plan game: stored"), rep)
        self.assertEqual(len(lines), 2, rep)
        self.assertTrue(lines[1].startswith("plan game: dropped (1): targets: names no enemy unit"), rep)

    def test_a_bad_rule_is_dropped_the_good_ones_renumbered(self):
        g = G.GamePlan()
        ok, rep = g.write(
            "win: husk_2 by R6\nrule: keep Griza out of the charge lanes\nrule: keep 3 echo\nrule: never feed it",
            self.CTX,
        )
        self.assertTrue(ok, rep)
        self.assertEqual([(r["n"], r["text"]) for r in g.rules], [(1, "keep 3 echo")])
        self.assertIn("dropped (2): rule 1:", rep)
        self.assertEqual(rep.count("forms: "), 1, "the forms are listed once")

    def test_an_unknown_field_line_is_dropped_not_the_plan(self):
        g = G.GamePlan()
        ok, rep = g.write("win: husk_2 by R6\ncombos: Onslaught then Cleave\ntargets: E1", self.CTX)
        self.assertTrue(ok, rep)
        self.assertEqual(g.fields, {"win": "husk_2 by R6", "targets": "E1"})
        self.assertIn("unknown field 'combos'", rep)

    def test_a_missing_win_is_noted_without_asking_for_a_round(self):
        g = G.GamePlan()
        ok, rep = g.write("targets: E1", self.CTX)
        self.assertTrue(ok, rep)
        self.assertIn("win missing", rep)
        note = rep[rep.index("win missing") :]
        self.assertNotIn("round", note)

    def test_nothing_usable_is_still_refused(self):
        for t in ("win: Press every round and keep carriers safe.", "", "plan: win the bid"):
            ok, rep = G.GamePlan().write(t, self.CTX)
            self.assertFalse(ok, t)
            self.assertTrue(rep.startswith("plan game: REFUSED, nothing stored: "), rep)

    def test_the_book_stores_it_and_records_what_was_dropped(self):
        b = G.PlanBook()
        ok, rep = b.write_game("game\nwin: husk_2 by R6\ntargets: their fragile units", self.CTX, 1, 3)
        self.assertTrue(ok)
        row = [e for e in b.events if e["event"] == "game_write"][-1]
        self.assertEqual(len(row["dropped"]), 1)
        self.assertEqual(b.refused, 0)

    def test_setup_plan_partial(self):
        sp = G.SetupPlan()
        ok, rep = sp.write("bid: a cheap card\ncorner: whatever comes\nr1: two units to husk_1", {})
        self.assertTrue(ok, rep)
        self.assertEqual(set(sp.fields), {"bid", "r1"})  # S313: the bid is free text
        self.assertIsNone(sp.bid_max)
        self.assertIsNone(sp.rule_text)
        self.assertIn("dropped (1): corner: say what you take", rep)
        ok, rep = G.SetupPlan().write("bid: max 2\ncorner: either", {})
        self.assertTrue(ok, rep)
        self.assertIn("r1 missing", rep)

    def test_a_setup_amend_with_a_bad_text_changes_nothing(self):
        b = G.PlanBook()
        self.assertTrue(b.write_setup("setup\nbid: max 2\ncorner: zone\nr1: husk_1", {}, 1, 1)[0])
        ok, rep = b.amend("corner", "whatever comes", {}, 1, 2)
        self.assertFalse(ok, rep)
        self.assertIn("REFUSED, nothing changed", rep)
        self.assertEqual(b.setup.fields["corner"], "zone")

    def test_the_recorded_refused_writes(self):
        # replay_writes: the recorded refusals' shapes; each now stores the fields that pass
        cases = (
            "win: husk_2 and husk_3 by R6\ntargets: their archers first\ncarrier: M1",
            "win: husk_2 by R6\nrule: keep Griza out of Thundersteps charge lanes",
            "win: husk_2 by R6\necho: keep 3 for later",
            "win: husk_2 by R6\nnote: avoid Hazardous terrain. Stay patient.",
        )
        for t in cases:
            ok, rep = G.GamePlan().write(t, self.CTX)
            self.assertTrue(ok, f"{t}\n{rep}")
            self.assertIn("dropped (1)", rep)


# --------------------------------------------------------------------------------------------- M16
class TestFoundUnits(unittest.TestCase):
    def setUp(self):
        self._env = mock.patch.dict(os.environ, {})
        self._env.start()
        clean_env()

    def tearDown(self):
        self._env.stop()

    def test_099_a_code_then_its_seeker_name(self):
        for units in (None, {"E4": "Mad Jonru, Starving Maw", "E5": "Fleshripper", "E2": "Stitched Corpse"}):
            ctx = G.PlanCtx({"lists": LIENA_JONRU, "units": units})
            for t in (
                "E4 Mad Jonru (came alone into my half), then carriers E5 and E2",
                "E4 Mad Jonru, then carriers E5 and E2",
            ):
                with self.subTest(t=t, units=bool(units)):
                    self.assertIsNone(G.GamePlan.check_field("targets", t, ctx))

    def test_045_a_coded_card_named_again(self):
        lists = {"own": {"Boneclaw Raider": 2}, "enemy": {"Cabra Mauler": 2}, "own_seeker": "Griza, Lingering Wound",
                 "enemy_seeker": "Thundersteps, Tribe Leader"}  # fmt: skip
        units = {"M1": "Boneclaw Raider", "M2": "Griza, Lingering Wound", "E2": "Thundersteps, Tribe Leader"}
        ctx = G.PlanCtx({"lists": lists, "units": units})
        t = "M1 and Griza (M2) hold relics; keep Griza far from Thundersteps (E2)"
        self.assertIsNone(G.GamePlan.check_field("carrier", t, ctx))

    def test_four_real_targets_are_still_four(self):
        ctx = G.PlanCtx({"lists": LIENA_JONRU, "units": {"E4": "Mad Jonru, Starving Maw", "E5": "Fleshripper"}})
        why = G.GamePlan.check_field("targets", "E5, E4, Stitched Corpse and Tormented Head", ctx)
        self.assertIn("names 4 enemy units or cards", why)


# --------------------------------------------------------------------------------------------- keep-echo, texts
class TestKeepEchoEarlyStages(unittest.TestCase):
    def stage(self, rnd):
        return {"kind": "stage", "card": "Warden's Lancer", "echo": 5, "cost": 5, "what": "stage W", "round": rnd}

    def test_no_stage_reminder_before_r3(self):
        r = R.parse("keep 3 echo")
        self.assertIsNone(R.check(r, self.stage(1), {}))
        self.assertIsNone(R.check(r, self.stage(2), {}))
        self.assertIsNotNone(R.check(r, self.stage(3), {}))

    def test_a_rule_naming_a_round_is_still_said_early(self):
        self.assertIsNotNone(R.check(R.parse("keep 3 echo until R4"), self.stage(2), {}))

    def test_a_cast_early_is_still_said(self):
        f = {"kind": "cast", "card": "Ward", "echo": 4, "cost": 3, "what": "cast Ward", "round": 2}
        self.assertIsNotNone(R.check(R.parse("keep 3 echo"), f, {}))


# --------------------------------------------------------------------------------------------- M17
class TestPlanningStepNeverRefuses(unittest.TestCase):
    def setUp(self):
        self._env = mock.patch.dict(os.environ, {})
        self._env.start()
        clean_env()
        os.environ["AGENT_BRIDGE_GAME_PLAN"] = "1"

    def tearDown(self):
        self._env.stop()

    def core(self):
        d, v, _ = setup_case()
        st = {
            "status": "decision",
            "id": 1,
            "seat": v["me"]["seat"],
            "type": G.STEP_TYPE,
            "round": 1,
            "options": [{"code": "1", "label": "start"}],
        }
        c = plan_core(queue=[st, d])
        c.trail = lambda *a: None
        c.wait_for_turn(1.0)
        return c

    def test_every_setup_text_is_stored_at_the_step(self):
        for bad in (
            "setup\nbid: max 2\ncorner: either",
            "setup\nbid: all of it\ncorner: zone\nr1: husk_1",
            "setup\nwhatever I like",
            "setup",
        ):
            with self.subTest(bad=bad):
                c = self.core()
                out = c.plan_cmd(bad)
                self.assertNotIn("REFUSED", out)
                self.assertTrue(c.plan.complete(), out)
                self.assertEqual(G.SETUP_STEP_DONE_LINE, c.act(["1"]), "the hold itself is as before")

    def test_away_from_the_step_nothing_usable_is_refused(self):
        ok, rep = G.SetupPlan().write("whatever I like", {})
        self.assertFalse(ok)
        self.assertIn("REFUSED", rep)


# --------------------------------------------------------------------------------------------- core
class TestCoreFixes(EnvCase):
    def test_plan_lines_hold_the_reminder(self):
        self.assertTrue(any("(plan rule 1 ".startswith(p) for p in Core.PLAN_LINES))

    def test_the_usage_has_no_keep(self):
        self.assertNotIn("plan keep", Core.PLAN_USAGE)
        ok, rep = G.PlanBook().apply("plan nonsense", {})
        self.assertNotIn("plan keep", rep)

    def test_a_rule_reminded_this_round_builds_no_facts(self):
        sw = dict(prompt(1, "action_choose_action", [{"code": "1", "label": "cast Ward (3)", "kind": "spell",
                  "card": "Ward"}, {"code": "2", "label": "end activation", "kind": "end"}]), round=3)  # fmt: skip
        sw2 = dict(sw, id=2)
        c, ad = self.core([sw, sw2], [], me={"echo": 4}, rules=["keep 3 echo"], rnd=3)
        out = c.act(["cast Ward"])
        self.assertIn('(plan rule 1 "keep 3 echo"', out)
        c.wait_for_turn(1.0)
        with mock.patch.object(Core, "_step_facts", wraps=c._step_facts) as sf:
            out2 = c.act(["cast Ward"])
        self.assertEqual(sf.call_count, 0, "already reminded in R3: no facts asked")
        self.assertNotIn("plan rule", out2)
        self.assertEqual(len(ad.answers), 2)

    def test_a_seeker_out_of_reach_rule_is_reminded_once_a_game(self):
        reply = {"x": 2.0, "z": 2.0, "moved": 3, "gain": 3, "left": 3.0, "exposed": ["E1"], "kill_now": 60}
        c, ad = self.core(
            [menu(60, ap=2), menu(61)], replies={"toward": reply}, rules=["Seeker out of reach of any"], rnd=3
        )
        c.view_now["units"][0]["seeker"] = True
        out = c.act(["move toward 5,5"])
        self.assertIn('(plan rule 1 "Seeker out of reach of any"', out)
        c.round_now = 4
        c.wait_for_turn(1.0)
        c.view_now["round"] = 4
        c.view_now["units"][0]["seeker"] = True
        ad.queue = [dict(menu(62, ap=2), round=4), menu(99)]
        c.wait_for_turn(1.0)
        out2 = c.act(["move toward 5,5"])
        self.assertNotIn("plan rule 1", out2, "once a game, not once a round")
        self.assertEqual(len(plan_rows(self.trail, "rule_nudge")), 1)

    def test_the_help_suggests_no_seeker_out_of_reach(self):
        for text in (G.plan_help_full(), G.help_text(True, True), G.GAME_START_LINE, G.SETUP_START_LINE):
            self.assertNotIn("Seeker out of reach", text)


class TestClaimNote(unittest.TestCase):
    def setUp(self):
        self._env = mock.patch.dict(os.environ, {})
        self._env.start()
        clean_env()
        os.environ["AGENT_BRIDGE_LESSONS"] = "1"
        NV.reset()
        self.tmp = Path(tempfile.mkdtemp())

    def tearDown(self):
        NV.reset()
        self._env.stop()

    def note(self, nid, text):
        return {
            "id": nid,
            "text": text,
            "keys": {"own": "any", "enemy": "any", "effects": []},
            "candidate": f"c_{nid}@all",
            "sign": "+",
            "kind": "play",
            "status": "live",
            "at": "claim",
            "evidence": {
                "n_with": 10,
                "n_without": 10,
                "wins_with": 7,
                "wins_without": 3,
                "wr_with": 0.7,
                "wr_without": 0.3,
                "diff": 0.4,
                "strength": "strong",
                "halves_agree": True,
                "gain": 0.4,
                "gain_lo": 0.2,
            },  # fmt: skip
        }

    def show(self, offered):
        p = self.tmp / "notes.json"
        p.write_text(
            json.dumps({"notes": [self.note("fang", "Fang of the Damned on a high-hp unit: it never fell.")],
                        "pairs": {}, "pair_min": 5}),
            encoding="utf-8",
        )  # fmt: skip
        os.environ["AGENT_BRIDGE_NOTES_FILE"] = str(p)
        NV.reset()
        c = plan_core()
        c.game_dir = self.tmp / "game"
        c.game_dir.mkdir(exist_ok=True)
        d, v, _ = setup_case()
        c.adapter.view_data = v
        c.adapter.queue = [d]
        c.wait_for_turn(1.0)
        v3 = copy.deepcopy(v)
        v3["phase"] = "end"
        opts = [{"code": str(i), "label": f"{r} at husk_1", "card": r} for i, r in enumerate(offered, 1)]
        c.adapter.view_data = v3
        c.adapter.queue = [dict(d, id=6, type="relic_claim", options=opts)]
        # the line's own wording is notes_view's (another file): only whether the note is shown is checked here
        with mock.patch.object(NV, "at_line", lambda n: "LESSONS (at a relic claim): " + n["text"]):
            return c.wait_for_turn(1.0)

    def test_shown_only_when_offered(self):
        self.assertNotIn("Fang of the Damned on a high-hp", self.show(["Everkeep Reliquary"]))
        self.assertIn("Fang of the Damned on a high-hp", self.show(["Everkeep Reliquary", "Fang of the Damned"]))


# --------------------------------------------------------------------------------------------- M12
class TestThreatArms(unittest.TestCase):
    def setUp(self):
        self._env = mock.patch.dict(os.environ, {})
        self._env.start()

    def tearDown(self):
        self._env.stop()

    def deploy_reply(self, plan: bool, lessons: bool) -> str:
        clean_env()
        if plan:
            os.environ["AGENT_BRIDGE_GAME_PLAN"] = "1"
        if lessons:
            os.environ["AGENT_BRIDGE_LESSONS"] = "1"
        NV.reset()
        c = plan_core()
        d, v, _ = setup_case()
        c.adapter.view_data = v
        c.adapter.queue = [d]
        c.wait_for_turn(1.0)
        v2 = copy.deepcopy(v)
        v2["phase"] = "deploy"
        c.adapter.view_data = v2
        c.adapter.queue = [dict(d, id=4, type="deploy_select")]
        return c.wait_for_turn(1.0)

    def test_both_treated_arms_see_it_a_control_seat_never(self):
        self.assertIn("ENEMY THREATS", self.deploy_reply(plan=True, lessons=True), "plan + notes")
        self.assertIn("ENEMY THREATS", self.deploy_reply(plan=False, lessons=True), "notes only")
        self.assertNotIn("ENEMY THREATS", self.deploy_reply(plan=False, lessons=False), "control")


if __name__ == "__main__":
    unittest.main()
