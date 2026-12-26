"""S296 (2026-12-25, the owner: "the plan and lessons are to improve how agent plays, not hinder its performance"):
nothing in the plan step stops, delays or refuses a game action.

- plan rules are advisory: a breach is sent with one reminder line (once per rule per round), recorded as an
  advisory rule_nudge row;
- the rule checks lose their noise: keep-echo spares the card the echo is kept for, every swift / out-of-turn cast
  and counts refunds; out-of-reach judges the final landing and needs a real kill figure; claim-with spares a claim
  that takes nothing from the named unit;
- the round check is no duty: the plan is shown again only when something big changed;
- a refused plan step never drops the act's game steps;
- amends: a unit's code and name count once, round ranges, a win with no round, a score-only win amend;
- the setup plan: an optional bid cap and corner, nothing required.

    python -m unittest scripts.agent_bridge.tests.test_s296_plan_advisory
"""

from __future__ import annotations

import copy
import os
import sys
import unittest
from pathlib import Path
from unittest import mock

HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(Path(__file__).resolve().parent))
import game_plan as G  # noqa: E402
import plan_rules as R  # noqa: E402
from core import Core  # noqa: E402
from test_core import VIEW, Fake, menu, prompt  # noqa: E402
from test_game_plan import clean_env  # noqa: E402
from test_plan_wiring import FX, WIN, EnvCase, plan_rows  # noqa: E402

UNITS = [
    {"id": "M1", "card": "Knight", "mine": True, "seeker": True, "hp": 10, "max_hp": 12, "x": 1, "z": 1},
    {"id": "E1", "card": "Raider", "mine": False, "hp": 6, "max_hp": 12, "x": 4, "z": 4},
    {"id": "E2", "card": "Archer", "mine": False, "hp": 6, "max_hp": 8, "x": 8, "z": 8},
]


def rule(text: str) -> R.Rule:
    r = R.parse(text)
    assert isinstance(r, R.Rule), r
    return r


# --------------------------------------------------------------------------------------------- the pure checks
class TestKeepEcho(unittest.TestCase):
    R1 = rule("keep 3 echo")

    def cast(self, **kw) -> dict:
        f = {"kind": "cast", "card": "Neutralizing Ward", "echo": 4, "cost": 3, "what": "cast Neutralizing Ward (3)"}
        f.update(kw)
        return f

    def test_a_cast_that_spends_the_reserve_is_said(self):
        self.assertIsNotNone(R.check(self.R1, self.cast(), {}))

    def test_the_card_the_echo_is_kept_for_is_spared(self):
        self.assertIsNone(R.check(self.R1, self.cast(echo_cards=["Neutralizing Ward"]), {}))
        self.assertIsNotNone(R.check(self.R1, self.cast(echo_cards=["Reversion"]), {}))

    def test_every_cast_out_of_turn_or_in_a_swift_window_is_spared(self):
        self.assertIsNone(R.check(self.R1, self.cast(out_of_turn=True), {}))
        self.assertIsNone(R.check(self.R1, self.cast(swift=True), {}))

    def test_a_refund_counts(self):
        self.assertIsNone(R.check(self.R1, self.cast(refund=2), {}), "4 - 3 + 2 = 3 left")
        self.assertIsNotNone(R.check(self.R1, self.cast(refund=1), {}))
        self.assertIsNone(R.check(self.R1, self.cast(refund=True), {}), "a refund of unknown size: no reminder")

    def test_a_stage_is_still_said(self):
        f = {"kind": "stage", "card": "Warden's Lancer", "echo": 5, "cost": 5, "what": "stage Warden's Lancer"}
        self.assertIsNotNone(R.check(self.R1, f, {}))


class TestOutOfReach(unittest.TestCase):
    VIEW = {"units": UNITS}

    def land(self, **kw) -> dict:
        f = {"kind": "move", "unit": "M1", "x": 5.0, "z": 5.0, "exposed": ["E1"]}
        f.update(kw)
        return f

    def test_no_kill_figure_says_nothing(self):
        self.assertIsNone(R.check(rule("Seeker out of reach of any"), self.land(), self.VIEW))

    def test_a_trivial_threat_says_nothing(self):
        self.assertIsNone(R.check(rule("Seeker out of reach of any"), self.land(kill_now=10), self.VIEW))

    def test_a_real_kill_chance_is_said_with_its_figure(self):
        v = R.check(rule("Seeker out of reach of any"), self.land(kill_now=45), self.VIEW)
        self.assertIsNotNone(v)
        self.assertIn("kill 45% this round", v.text)

    def test_the_figure_comes_from_the_exposure_text_too(self):
        ex = "EXPOSURE rest of this round: E1 2 hits, together kill 60%"
        v = R.check(rule("Seeker out of reach of E1"), self.land(exposure=ex), self.VIEW)
        self.assertIsNotNone(v)
        self.assertIsNone(R.check(rule("Seeker out of reach of E2"), self.land(exposure=ex), self.VIEW))


class TestClaimWith(unittest.TestCase):
    def facts(self, husk_alt: str) -> dict:
        return {
            "kind": "claim",
            "unit": "M2",
            "husk": "husk_1",
            "card": None,
            "claim_options": [
                {"code": "1", "unit": "M2", "card": None, "husk": "husk_1"},
                {"code": "2", "unit": "M3", "card": None, "husk": husk_alt},
            ],
        }

    VIEW = {
        "units": [{"id": "M2", "card": "Twinblades", "mine": True}, {"id": "M3", "card": "Cabra Mauler", "mine": True}]
    }

    def test_a_claim_at_another_husk_takes_nothing_from_the_named_unit(self):
        # 040 (planeval2): M2 claimed at husk_1 while M3 kept its own claim at husk_2
        self.assertIsNone(R.check(rule("claim with Cabra Mauler"), self.facts("husk_2"), self.VIEW))

    def test_a_claim_at_the_same_husk_is_said(self):
        self.assertIsNotNone(R.check(rule("claim with Cabra Mauler"), self.facts("husk_1"), self.VIEW))

    def test_the_recorded_claim(self):
        d = FX["claim"]["decision"]
        o = next(x for x in d["options"] if x["code"] == "1")
        f = R.claim_facts(o, d["options"])
        self.assertEqual(f["husk"], "husk_1")
        v = {"units": [{"id": "M2", "card": "Twinblades Skirmisher", "mine": True},
                       {"id": "M3", "card": "Cabra Mauler", "mine": True}]}  # fmt: skip
        self.assertIsNone(R.check(rule("claim with Cabra Mauler"), f, v))


class TestReminderText(unittest.TestCase):
    def test_one_short_line(self):
        r = rule("keep 3 echo")
        v = R.Violation(1, "this step leaves you 1 echo (cast X, 3; echo 4 now)")
        t = R.reminder_text(1, r, v)
        self.assertEqual(t, '(plan rule 1 "keep 3 echo": this step leaves you 1 echo (cast X, 3; echo 4 now); sent)')
        self.assertNotIn("\n", t)


# --------------------------------------------------------------------------------------------- the wiring
class TestAdvisoryRules(EnvCase):
    def test_a_breach_is_sent_with_one_reminder_and_an_advisory_row(self):
        f = FX["002"]
        allies = {"allies": {"M4": 9.1}, "allies_within": {}, "within": 3}
        d2 = dict(copy.deepcopy(f["decision"]), id=51)
        c, ad = self.core([f["decision"], d2], f["units"], replies={"rule_facts": allies}, rules=["M2 no lone charge"])
        out = c.act(["charge E1"])
        self.assertEqual(ad.answers, [(50, "1", None)], "sent at once")
        self.assertNotIn("STOPPED", out)
        self.assertEqual(out.count('(plan rule 1 "M2 no lone charge": '), 1, out)
        rows = plan_rows(self.trail, "rule_nudge")
        self.assertEqual(len(rows), 1)
        self.assertIs(rows[0]["advisory"], True)
        c.wait_for_turn(1.0)
        out2 = c.act(["charge E1"])
        self.assertEqual([a[0] for a in ad.answers], [50, 51])
        self.assertNotIn("plan rule 1", out2, "once per rule per round")
        self.assertEqual(len(plan_rows(self.trail, "rule_nudge")), 1)
        self.assertEqual(plan_rows(self.trail, "rule_override") + plan_rows(self.trail, "rule_again"), [])

    def test_a_bang_changes_nothing(self):
        f = FX["002"]
        allies = {"allies": {"M4": 9.1}, "allies_within": {}, "within": 3}
        c, ad = self.core([f["decision"]], f["units"], replies={"rule_facts": allies}, rules=["M2 no lone charge"])
        out = c.act(["charge E1!"])
        self.assertEqual(len(ad.answers), 1)
        self.assertIn('(plan rule 1 "M2 no lone charge": ', out)

    def test_a_landing_stop_speaks_alone_and_its_resend_carries_the_reminder(self):
        reply = {
            "x": 2.0, "z": 2.0, "moved": 3, "gain": 3, "left": 3.0, "exposed": ["E1"], "kill_now": 60,
            "denier_stop": "M1 is the last unit denying husk_2 (+10 to the enemy at the End Phase)",
        }  # fmt: skip
        c, ad = self.core(
            [menu(60, ap=2), menu(61)], replies={"toward": reply}, rules=["M1 out of reach of any"], rnd=3
        )
        first = c.act(["move toward 5,5"])
        self.assertIn("M1 is the last unit denying", first)
        self.assertNotIn("plan rule", first)
        self.assertEqual(plan_rows(self.trail, "rule_nudge"), [])
        out = c.act(["move toward 5,5!"])
        self.assertEqual(len(ad.answers), 1)
        self.assertIn('(plan rule 1 "M1 out of reach of any": ', out)

    def test_the_keep_echo_rule_spares_the_card_named_in_the_echo_field(self):
        f = FX["075"]
        c, ad = self.core([f["decisions"][1]], [], me={"echo": 5}, rnd=1)
        c.plan_cmd("game\n" + WIN + "\necho: keep 3 for Warden's Lancer\nrule: keep 3 echo")
        out = c.act(["stage Warden's Lancer"])
        self.assertEqual(len(ad.answers), 1)
        self.assertNotIn("plan rule", out)

    def test_a_swift_cast_is_spared(self):
        sw = dict(prompt(1, "swift_reaction", [{"code": "1", "label": "decline", "kind": "decline"},
                  {"code": "2", "label": "cast Ward (3)", "kind": "swift", "card": "Ward"}]), round=2)  # fmt: skip
        c, ad = self.core([sw], [], me={"echo": 4}, rules=["keep 3 echo"])
        out = c.act(["cast Ward"])
        self.assertEqual(len(ad.answers), 1)
        self.assertNotIn("plan rule", out)
        self.assertEqual(plan_rows(self.trail, "rule_nudge"), [])


class TestFinalLanding(EnvCase):
    """Form 4 judges where the unit ENDS its move: the last leg of 'move toward X all', the last of two typed moves;
    a plain move asks rule_facts for the figures."""

    def test_move_toward_all_is_judged_at_its_last_leg(self):
        reply = {
            "x": 2.0, "z": 2.0, "moved": 1.5, "gain": 1.5, "left": 0.0, "exposed": ["E1"], "kill_now": 90,
            "legs": [{"x": 2.0, "z": 2.0, "moved": 1.5, "left": 3.0}, {"x": 3.0, "z": 3.0, "moved": 1.5, "left": 0}],
        }  # fmt: skip
        rf = {"allies": {}, "allies_within": {}, "within": 3, "exposed": ["E1"], "kill_now": 40}
        c, ad = self.core(
            [menu(60, ap=2), menu(61, ap=1), menu(62, ap=0)],
            replies={"toward": reply, "check_move": {"valid": True, "x": 3.0, "z": 3.0}, "rule_facts": rf},
            rules=["M1 out of reach of any"],
            rnd=3,
        )
        out = c.act(["move toward 5,5 all"])
        self.assertEqual([a[0] for a in ad.answers], [60, 61], out)
        self.assertEqual(out.count('(plan rule 1 "M1 out of reach of any": '), 1, out)
        self.assertIn("(3,3)", out.split('(plan rule 1 "M1 out of reach of any": ')[1])
        q = [kw["target"] for op, kw in ad.queries if op == "rule_facts"]
        self.assertEqual(q, [[3.0, 3.0]], "the figures read at the final landing only")

    def test_of_two_typed_moves_only_the_second_is_judged(self):
        rf = {"allies": {}, "allies_within": {}, "within": 3, "exposed": ["E1"], "kill_now": 40}
        c, ad = self.core(
            [menu(60, ap=2), menu(61, ap=1), menu(62, ap=0)],
            replies={"check_move": {"valid": True, "x": 2.0, "z": 2.0}, "rule_facts": rf},
            rules=["M1 out of reach of any"],
            rnd=3,
        )
        out = c.act(["move 2,2", "move 3,3"])
        self.assertEqual([a[0] for a in ad.answers], [60, 61], out)
        self.assertEqual(len(plan_rows(self.trail, "rule_nudge")), 1)
        self.assertEqual(plan_rows(self.trail, "rule_nudge")[0]["step_no"], 2)

    def test_a_plain_move_with_no_exposed_field_asks_for_the_figures(self):
        rf = {"allies": {}, "allies_within": {}, "within": 3, "exposed": ["E1"], "kill_now": 55}
        c, ad = self.core(
            [menu(60, ap=2), menu(61)],
            replies={"check_move": {"valid": True, "x": 3.0, "z": 3.0}, "rule_facts": rf},
            rules=["M1 out of reach of any"],
            rnd=3,
        )
        out = c.act(["move 3,3"])
        self.assertEqual(len(ad.answers), 1)
        self.assertIn('(plan rule 1 "M1 out of reach of any": ', out)
        self.assertIn("kill 55% this round", out)


# --------------------------------------------------------------------------------------------- the round check
def view_at(rnd: int, m: int, o: int, units=None, clock=None) -> dict:
    v = copy.deepcopy(VIEW)
    v["round"] = rnd
    v["me"] = dict(v["me"], mastery=m)
    v["opp"] = dict(v["opp"], mastery=o)
    v["units"] = copy.deepcopy(units if units is not None else UNITS)
    if clock is not None:
        v["clock"] = clock
    return v


class TestReshow(EnvCase):
    def game(self, units=None, clock=None) -> tuple[Core, Fake]:
        c, ad = self.core([dict(menu(1), round=1)], units if units is not None else UNITS, rnd=1)
        ad.view_data = view_at(1, 10, 10, units, clock)
        c.view_now = ad.view_data  # the plan's snapshot is the view of its write
        self.assertIn("plan game: stored", c.plan_cmd("game\n" + WIN + "\ncarrier: M1"))
        c.act(["4"])
        return c, ad

    def next_round(self, c: Core, ad: Fake, rnd: int, m: int, o: int, units=None, clock=None, did=10) -> str:
        ad.view_data = view_at(rnd, m, o, units, clock)
        ad.queue = [dict(menu(did), round=rnd), menu(99)]
        return c.wait_for_turn(1.0)

    def test_nothing_big_changed_nothing_shown_nothing_stopped(self):
        c, ad = self.game()
        text = self.next_round(c, ad, 2, 15, 12)
        self.assertNotIn(G.CHECK_HEAD, text)
        out = c.act(["4"])
        self.assertNotIn("GAME PLAN CHECK", out)
        self.assertEqual(len(ad.answers), 2, "the act went at once")
        self.assertEqual(plan_rows(self.trail, "check_shown"), [])

    def test_a_drop_of_10_in_the_lead_shows_the_plan_once_and_stops_nothing(self):
        c, ad = self.game()
        text = self.next_round(c, ad, 2, 10, 20)
        block = [ln for ln in text.split("\n") if ln.startswith(G.CHECK_HEAD)]
        self.assertEqual(len(block), 1, text)
        self.assertIn("mastery lead +0 -> -10", text)
        self.assertIn("plan amend", text)
        self.assertIn("win: claims on husk_1 for 40 by R6", text)
        out = c.act(["4"])
        self.assertEqual(len(ad.answers), 2, out)
        rows = plan_rows(self.trail, "check_shown")
        self.assertEqual(len(rows), 1)
        self.assertEqual(rows[0]["trigger"], ["lead"])
        text3 = self.next_round(c, ad, 3, 10, 22, did=11)
        self.assertNotIn(G.CHECK_HEAD, text3, "measured from where it was last shown: -12 is no new drop of 10")

    def test_the_seeker_or_a_carrier_defeated_shows_it(self):
        units = copy.deepcopy(UNITS) + [{"id": "M2", "card": "Archer", "mine": True, "carrier": True, "x": 0, "z": 0}]
        c, ad = self.game(units)
        text = self.next_round(c, ad, 2, 10, 10, units=[u for u in units if u["id"] != "M2"])
        self.assertIn("carrier M2 (Archer) gone (defeated or removed)", text)  # S313 (L31)
        c2_units = [u for u in UNITS if u["id"] != "M1"]
        self.trail.clear()
        c2, ad2 = self.game()
        text2 = self.next_round(c2, ad2, 2, 10, 10, units=c2_units)
        self.assertIn("your Seeker M1 (Knight) defeated", text2)

    def test_the_deck_clock_verdict_flipping_shows_it(self):
        ck1 = {"me": {"short_round": 12}, "opp": {"short_round": 10}}
        ck2 = {"me": {"short_round": 9}, "opp": {"short_round": 10}}
        c, ad = self.game(clock=ck1)
        text = self.next_round(c, ad, 2, 10, 10, clock=ck2)
        self.assertIn("deck clock: you now run short first", text)

    def test_two_full_rounds_since_it_was_last_shown_show_it(self):
        # the owner, 2026-12-25: on a big change OR after two full rounds, whichever comes first; S318 (fix round 7,
        # why7: 102 re-shows, 7 amendments): the timer is off, rounds with nothing big changed show nothing
        c, ad = self.game()
        self.assertNotIn(G.CHECK_HEAD, self.next_round(c, ad, 2, 10, 10))
        c.act(["4"])
        text = self.next_round(c, ad, 3, 10, 10, did=11)
        self.assertNotIn(G.CHECK_HEAD, text)
        self.assertEqual(plan_rows(self.trail, "check_shown"), [])
        c.act(["4"])
        self.assertNotIn(G.CHECK_HEAD, self.next_round(c, ad, 4, 10, 10, did=12))
        self.assertEqual(len(ad.answers), 3, "nothing stopped")

    def test_plan_keep_is_a_harmless_no_op(self):
        c, ad = self.game()
        self.next_round(c, ad, 2, 10, 20)
        out = c.act(["plan keep", "4"])
        self.assertEqual(len(ad.answers), 2)
        self.assertTrue(out.startswith(G.NO_CHECK_KEEP + "\n"), out[:200])


# --------------------------------------------------------------------------------------------- the act's plan steps
class TestRefusedPlanStep(EnvCase):
    def test_the_game_steps_go_and_one_line_says_why(self):
        c, ad = self.core([dict(menu(1), round=2), menu(99)])
        c.plan_cmd("game\n" + WIN)
        out = c.act(["plan amend targets: the archers", "4"])
        self.assertEqual(len(ad.answers), 1, out)
        self.assertIn("plan amend: REFUSED, nothing changed: targets: ", out)
        self.assertIn(G.PLAN_STEP_REFUSED, out)
        self.assertEqual(out.count("\n" + G.PLAN_STEP_REFUSED), 1)

    def test_a_plan_step_alone_still_sends_nothing(self):
        c, ad = self.core([dict(menu(1), round=2), menu(99)])
        c.plan_cmd("game\n" + WIN)
        out = c.act(["plan amend win: claims on husk_1 and husk_2 for 40 by R7"])
        self.assertEqual(out, "plan amended: v2 (win)")
        self.assertEqual(ad.answers, [])


class TestNoFirstActStop(EnvCase):
    def fresh(self, ty: str, phase: str) -> tuple[Core, Fake, str]:
        v = copy.deepcopy(VIEW)
        v["round"], v["phase"], v["units"] = 1, phase, []
        d = prompt(5, ty, [{"code": "1", "label": "place here", "kind": "answer"}])
        d["round"] = 1
        ad = Fake([d, menu(99)])
        ad.view_data = v
        c = Core(ad)
        c.trail = lambda kind, a, reply: self.trail.append((kind, a))
        return c, ad, c.wait_for_turn(1.0)

    def test_the_first_act_goes_with_no_plan_written(self):
        for ty, phase, line in (
            ("turn:placement:terrain_1", "setup", G.SETUP_START_LINE),
            ("deploy_select", "deploy", G.GAME_START_LINE),
        ):
            with self.subTest(ty=ty):
                c, ad, first = self.fresh(ty, phase)
                self.assertIn(line, first)
                out = c.act(["1"])
                self.assertEqual(len(ad.answers), 1, out)
                self.assertNotIn("nothing was sent", out)


# --------------------------------------------------------------------------------------------- amends and writes
LISTS = {
    "own": {"Cabra Mauler": 2, "Fleshripper": 2},
    "enemy": {"Fleshripper": 2, "Stitched Corpse": 2, "Umberland Shade": 2, "Umberland Lantern": 1},
    "own_seeker": "Thundersteps, Tribe Leader",
    "enemy_seeker": "Countess Morrida Umberland",
}


class TestAmendParsing(unittest.TestCase):
    def setUp(self):
        self._env = mock.patch.dict(os.environ, {})
        self._env.start()
        clean_env()

    def tearDown(self):
        self._env.stop()

    def book(self, units=None) -> tuple[G.PlanBook, dict]:
        ctx = {"lists": LISTS, "units": units or {"E5": "Fleshripper", "E4": "Stitched Corpse", "E7": "Umberland Shade",
               "M3": "Thundersteps, Tribe Leader", "M1": "Cabra Mauler"}}  # fmt: skip
        b = G.PlanBook()
        ok, reply = b.write_game("game\n" + WIN, ctx, 1, 1)
        self.assertTrue(ok, reply)
        return b, ctx

    def test_a_code_and_its_name_count_once(self):
        b, ctx = self.book()
        ok, reply = b.amend("targets", "E5 Fleshripper (6) and E4 Stitched Corpse (2)", ctx, 3, 9)
        self.assertTrue(ok, reply)
        ok, reply = b.amend("carrier", "Thundersteps (M3) and Cabra Mauler (M1)", ctx, 3, 9)
        self.assertTrue(ok, reply)
        ok, reply = b.amend("targets", "Umberland Shade E7, E5 and E4", ctx, 4, 9)
        self.assertTrue(ok, reply)

    def test_a_name_sharing_a_word_with_a_seeker_counts_once(self):
        b, ctx = self.book()
        ok, reply = b.amend("targets", "Umberland Shade, Umberland Lantern and E4", ctx, 3, 9)
        self.assertTrue(ok, reply)

    def test_four_real_targets_are_still_refused(self):
        b, ctx = self.book()
        ok, reply = b.amend("targets", "E5, E4, E7 and Countess Morrida Umberland", ctx, 3, 9)
        self.assertFalse(ok, reply)

    def test_round_ranges_and_a_win_with_no_round(self):
        b, ctx = self.book()
        for text in (
            "claims on husk_1 and husk_2 by R4-R5",
            "claims on husk_1 by R4–R5",
            "at 34 kill one of E4, E5",
            "hold until their deck runs out",
        ):
            with self.subTest(text=text):
                ok, reply = b.amend("win", text, ctx, 3, 9)
                self.assertTrue(ok, reply)
                b.changes.clear()

    def test_a_score_only_win_amend_is_accepted_and_changes_nothing(self):
        b, ctx = self.book()
        v0, win0 = b.v, b.game.fields["win"]
        for text in ("behind 20-23", "Lead 30-20 now.", "score 12-18"):
            with self.subTest(text=text):
                ok, reply = b.amend("win", text, ctx, 3, 9)
                self.assertTrue(ok, reply)
                self.assertNotIn("REFUSED", reply)
                self.assertEqual((b.v, b.game.fields["win"]), (v0, win0))
        self.assertEqual([e for e in b.events if e["event"] == "amend"], [])


class TestSetupPlan(unittest.TestCase):
    """The setup plan keeps its fields (the owner, 2026-12-25: its purpose is terrain, husks, the corner / bid and
    deployment); only its bid cap is read loosely."""

    BODY = "\ncorner: zone; the husks are on my side\nr1: two units to husk_1"

    def test_the_bid_is_free_text_and_makes_no_rule(self):
        # S313 (why6): the bid is optional free text; no `bid at most N` rule is made from a number in it
        for bid in ("max 3", "2 at most, the echo matters", "up to 4", "the corner is worth a good card"):
            with self.subTest(bid=bid):
                b = G.PlanBook()
                ok, reply = b.write_setup("setup\nbid: " + bid + self.BODY, {}, 1, 1)
                self.assertTrue(ok, reply)
                self.assertEqual((b.setup.fields["bid"], b.setup.rule_text, b.rules()), (bid, None, []))

    def test_its_fields_stay(self):
        self.assertEqual(G.SETUP_FIELDS, ("terrain", "husks", "bid", "corner", "r1"))
        self.assertEqual(G.SETUP_REQUIRED, ("corner", "r1"))  # S313: the bid is optional


if __name__ == "__main__":
    unittest.main()
