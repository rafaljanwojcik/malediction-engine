"""The game plan's wiring in core.py (2026-12-24 rework, spec 2.1, 2.2, 2.4 hooks, 2.7, 2.9, 2.10, 2.12; the owner's
decisions of 2026-12-24): the two plans, the round check and its one stop, the act's plan steps, the rule stops before
a step is sent, the Seeker's sheet in every seat's first decision reply, PLAN_STATE, the summary and the trail.

Two halves:
- TestRuleHooks: one Core over a scripted adapter (test_core.Fake) fed the recorded shapes of the planeval games
  (tests/fixtures/plan_rules_losses.json.xz, package R's extracts): each hook (_match on a charge row, a stage, a
  payment with health, a bid; _stops on a toward reply; _hazard_check on a typed move; _place_check; the act's start
  for a focus rule) stops once, and the same step sent again goes through with a rule_override row.
- TestRealGame: a real headless two-seat game (Griza against Polinore, seed 1; `lua` on PATH), player1 with the game
  plan, player2 a control seat: the setup plan's start line and one stop at terrain_1, the game plan's one stop at
  the first R1 deploy decision, the round check at R2 and its one stop, the implicit keep, a re-paired Core carrying
  PLAN_STATE, ["plan keep", <a real step>] at R3, the summary, and the control seat's replies.

    python -m unittest scripts.agent_bridge.tests.test_plan_wiring
"""

from __future__ import annotations

import contextlib
import copy
import json
import lzma
import os
import re
import shutil
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(Path(__file__).resolve().parent))
import core as C  # noqa: E402
import game_plan as G  # noqa: E402
from core import Core  # noqa: E402
from test_core import VIEW, Fake, menu, prompt  # noqa: E402
from test_game_plan import clean_env  # noqa: E402

FX = json.loads(lzma.decompress((HERE / "tests" / "fixtures" / "plan_rules_losses.json.xz").read_bytes()).decode())
LUA = shutil.which("lua")
WIN = "win: claims on husk_1 for 40 by R6"


def plan_rows(trail: list, event: str) -> list:
    return [a for k, a in trail if k == "plan" and a.get("event") == event]


class EnvCase(unittest.TestCase):
    def setUp(self):
        self._env = mock.patch.dict(os.environ, {})
        self._env.start()
        clean_env()
        os.environ["AGENT_BRIDGE_GAME_PLAN"] = "1"
        self.trail: list = []

    def tearDown(self):
        self._env.stop()

    def core(self, decs, units=None, me=None, replies=None, rules=(), setup=None, rnd=2) -> tuple[Core, Fake]:
        """A Core at its first decision (a Core made at round `rnd`: no start stop, the late line), with a game plan
        holding `rules` (written through the `plan` command, as a pilot writes it) and the setup plan `setup`."""
        v = copy.deepcopy(VIEW)
        v["round"] = rnd
        if units is not None:
            v["units"] = copy.deepcopy(units)
        v["me"] = dict(v["me"], **(me or {}))
        ad = Fake(list(decs) + [menu(99)])
        ad.view_data = v
        ad.query_reply.update(replies or {})
        c = Core(ad)
        c.trail = lambda kind, a, reply: self.trail.append((kind, a))
        c.wait_for_turn(1.0)
        if setup:
            self.assertIn("stored", c.plan_cmd(setup))
        if rules:
            out = c.plan_cmd("game\n" + WIN + "".join("\nrule: " + r for r in rules))
            self.assertIn("plan game: stored", out)
        return c, ad


class TestRuleHooks(EnvCase):
    def assert_override(self, n: int, form: int):
        ov = plan_rows(self.trail, "rule_override")
        self.assertEqual(len(ov), 1, ov)
        self.assertEqual((ov[0]["n"], ov[0]["same_step"]), (n, True))
        nd = plan_rows(self.trail, "rule_nudge")
        self.assertEqual((nd[0]["n"], nd[0]["form"]), (n, form))
        self.assertEqual(ov[0]["nudge_decision"], nd[0]["decision"], "the override names the nudge's decision")

    def test_match_a_charge_row_form_3_then_the_resend_goes(self):
        f = FX["002"]
        allies = {"unit": "M2", "allies": {"M1": 10.3, "M3": 12.0, "M4": 9.1}, "allies_within": [], "within": 3}
        c, ad = self.core(
            [f["decision"]], f["units"], replies={"rule_facts": allies}, rules=["carriers no lone charge"]
        )
        out = c.act(["charge E1"])
        self.assertEqual(ad.answers, [], "nothing was sent")
        self.assertTrue(out.startswith("STOPPED at step 1 ('charge E1'): PLAN RULE 1 (\"carriers no lone charge\"): "))
        self.assertIn('would land at (6.7,-8.8) with no unit of yours within 3" (nearest: M4, 9.1")', out)
        self.assertIn("This step was not sent; send it again to play it anyway.", out)
        q = [kw for op, kw in ad.queries if op == "rule_facts"]
        self.assertEqual(q, [{"unit": "M2", "target": [6.7, -8.8], "max": 3.0}])
        nd = plan_rows(self.trail, "rule_nudge")[0]
        self.assertEqual((nd["unit"], nd["kind"], nd["step"], nd["step_no"]), ("M2", "charge", "charge E1", 1))
        c.act(["charge E1"])
        self.assertEqual(ad.answers, [(50, "1", None)], "the second send goes through")
        self.assert_override(1, 3)
        s = c.summary()["game_plan"]
        self.assertEqual((s["nudges"], s["overrides"]), ({"by_form": {"3": 1}}, {"by_form": {"3": 1}}))

    def test_a_later_breach_in_the_round_is_sent_with_its_line(self):
        f = FX["002"]
        d2 = dict(copy.deepcopy(f["decision"]), id=51)
        allies = {"allies": {"M4": 9.1}, "allies_within": {}, "within": 3}
        c, ad = self.core([f["decision"], d2], f["units"], replies={"rule_facts": allies}, rules=["M2 no lone charge"])
        c.act(["charge E1"])
        c.act(["charge E1"])
        c.wait_for_turn(1.0)
        out = c.act(["1"])
        self.assertEqual([a[0] for a in ad.answers], [50, 51])
        self.assertIn("(plan rule 1 broken again at '1': stopped once this round already, so sent)", out)
        self.assertEqual([r["n"] for r in plan_rows(self.trail, "rule_again")], [1])

    def test_the_same_words_at_a_later_prompt_are_a_breach_again(self):
        # fix round (the real game: a bare '1' at each later deploy prompt was booked as the stopped step's override)
        f = FX["002"]
        d2 = dict(copy.deepcopy(f["decision"]), id=51)
        allies = {"allies": {"M4": 9.1}, "allies_within": {}, "within": 3}
        c, ad = self.core([f["decision"], d2], f["units"], replies={"rule_facts": allies}, rules=["M2 no lone charge"])
        c.act(["1"])
        c.act(["1"])
        c.wait_for_turn(1.0)
        c.act(["1"])
        self.assertEqual([a[0] for a in ad.answers], [50, 51])
        self.assertEqual(len(plan_rows(self.trail, "rule_override")), 1)
        self.assertEqual([r["step"] for r in plan_rows(self.trail, "rule_again")], ["1"])

    def test_no_rule_written_sends_as_before_with_no_query(self):
        f = FX["002"]
        c, ad = self.core([f["decision"]], f["units"])
        c.plan_cmd("game\n" + WIN)
        c.act(["charge E1"])
        self.assertEqual(ad.answers, [(50, "1", None)])
        self.assertNotIn("rule_facts", [op for op, _ in ad.queries])

    def test_stops_on_a_toward_reply_form_4(self):
        f = FX["111"]
        d = menu(60, unit="M2")
        c, ad = self.core([d], f["units"], replies={"toward": f["toward"]}, rules=["carriers out of reach of E2"])
        out = c.act(["move toward -12.5,7"])
        self.assertEqual(ad.answers, [])
        self.assertIn('PLAN RULE 1 ("carriers out of reach of E2"): M2 ', out)
        self.assertIn("can attack it this round (exposed: E2; only with a card: E4, E6, E3)", out)
        c.act(["move toward -12.5,7"])
        self.assertEqual(len(ad.answers), 1)
        self.assert_override(1, 4)

    def test_a_bang_does_not_skip_the_first_stop_form_6(self):
        f = FX["038"]["r1"]
        allies = {"allies": {"M1": 2.4, "M2": 11.8}, "allies_within": {"M1": 2.4}, "within": 6}
        c, ad = self.core(
            [menu(61, unit="M3")],
            f["units"],
            replies={"toward": f["toward"], "rule_facts": allies},
            rules=['Seeker within 6" of Tragedy of Greed'],
        )
        out = c.act(["move toward 7.5,16!"])
        self.assertEqual(ad.answers, [], "'!' does not skip a rule's first stop")
        self.assertIn('would land 11.8" from the nearest Tragedy of Greed (M2) (rule: 6")', out)
        c.act(["move toward 7.5,16!"])
        self.assertEqual(len(ad.answers), 1)
        self.assert_override(1, 6)

    def test_hazard_check_a_typed_move_form_4_any(self):
        f = FX["038"]["r2"]
        q = {"valid": True, "x": -2, "z": 13.5, "exposed": f["toward"]["exposed"], "exposure": f["toward"]["exposure"]}
        c, ad = self.core(
            [menu(62, unit="M3")], f["units"], replies={"check_move": q}, rules=["Seeker out of reach of any"]
        )
        out = c.act(["move -2,13.5"])
        self.assertEqual(ad.answers, [])
        self.assertIn("STOPPED at step 1 ('move -2,13.5'): PLAN RULE 1 (\"Seeker out of reach of any\")", out)
        self.assertIn("(exposed: E1, E4; only with a card: E2)", out)
        c.act(["move -2,13.5"])
        self.assertEqual(len(ad.answers), 1)
        self.assert_override(1, 4)

    def test_place_check_form_4_on_a_typed_point(self):
        opts = [{"code": "1", "label": "place Griza, Lingering Wound", "kind": "place", "x": 3.0, "z": 4.0}]
        pr = prompt(63, "deploy_place", opts)
        pr["staged"] = [{"idx": 1, "card": "Griza, Lingering Wound"}]
        pr["staged_idx"] = 1
        cp = {"facts": ["E5 can attack it before it acts"], "exposed": ["E5"]}
        c, ad = self.core([pr], replies={"check_place": cp}, rules=["Seeker out of reach of any"])
        out = c.act(["place 2.5,-1.7"])
        self.assertEqual(ad.answers, [])
        self.assertIn("can attack it before it acts (exposed: E5)", out)
        c.act(["place 2.5,-1.7"])
        self.assertEqual(ad.answers[0][2], {"staged_idx": 1, "position": [2.5, -1.7]})
        self.assert_override(1, 4)

    def test_match_a_stage_form_1(self):
        f = FX["075"]
        c, ad = self.core([f["decisions"][1]], [], me={"echo": 5}, rules=["keep 3 echo"], rnd=1)
        out = c.act(["stage Warden's Lancer"])
        self.assertEqual(ad.answers, [])
        self.assertIn(
            'PLAN RULE 1 ("keep 3 echo"): this step leaves you 0 echo (stage Warden\'s Lancer, 5; echo 5', out
        )
        c.act(["stage Warden's Lancer"])
        self.assertEqual(len(ad.answers), 1)
        self.assert_override(1, 1)

    def test_match_a_payment_with_health_form_2(self):
        f = FX["048"]
        d = f["decisions"][-1]
        c, ad = self.core([d], f["units"], rules=["Seeker hp >= 3"], rnd=3)
        out = c.act(["1"])
        self.assertEqual(ad.answers, [])
        self.assertIn("to 2 hp (5 -> 2)", out)
        c.act(["1"])
        self.assertEqual(len(ad.answers), 1)
        self.assert_override(1, 2)

    def test_match_a_bid_form_8_from_the_setup_plan(self):
        f = FX["bid"]
        setup = "setup\nbid: max 2 keep the echo\ncorner: win -> initiative; lose -> either\nr1: one unit to husk_1"
        ini = copy.deepcopy(f["decision"])
        c0, ad0 = self.core([ini], setup=setup, rules=["keep 1 echo"])
        c0.act(["bid Brighthold Custodian"])
        self.assertEqual(len(ad0.answers), 1, "the setup plan's ceiling is the setup bid's, not an initiative bid's")
        self.trail.clear()
        sb = dict(copy.deepcopy(f["decision"]), type="setup_bid", round=1)
        c, ad = self.core([sb], setup=setup, rnd=1)
        out = c.act(["bid Brighthold Custodian"])
        self.assertEqual(ad.answers, [])
        self.assertIn('PLAN RULE 0 ("bid at most 2"): this bid is Brighthold Custodian (5); your plan: at most 2', out)
        c.act(["bid Brighthold Custodian"])
        self.assertEqual(len(ad.answers), 1)
        self.assert_override(0, 8)

    def test_focus_form_7_on_the_recorded_activation(self):
        # fix round (review rules #5): judged at the step that ends M5's activation (its second 'move toward M6'
        # spends the last AP), not at 'activate M5'
        f = FX["062"]
        units = f["m1_end"]["units"]
        me = {"best_shots": {"shots": f["m5"]["best_shots"]}}
        opts = TestFixRoundRules.FOCUS_OPTS
        m = [dict(menu(119 + k, unit="M5", ap=a, opts=copy.deepcopy(opts)), round=5) for k, a in enumerate((2, 1))]
        reply = {"x": -3.0, "z": -6.9, "moved": 0.8, "gain": 0.8, "left": 0}
        c, ad = self.core([f["m5"]["select"], *m], units, me=me, replies={"toward": reply}, rules=["focus Polinore"],
                          rnd=5)  # fmt: skip
        plan = f["m5"]["plan"]
        out = c.act(plan)
        self.assertEqual([a[0] for a in ad.answers], [118, 119], "the activation and its first move go")
        self.assertIn("STOPPED at step 3 ('move toward M6'): PLAN RULE 1 (\"focus Polinore\"): M5 ", out)
        self.assertIn("and 'move toward M6' spends its last AP without that", out)
        c.act(plan[2:])
        self.assertEqual(ad.answers[-1][0], 120, "sent again: the move goes")
        self.assert_override(1, 7)

    def test_the_ablation_switch_turns_the_rules_off(self):
        os.environ["AGENT_BRIDGE_PLAN_PARTS"] = "setup,game,check"
        f = FX["002"]
        c, ad = self.core([f["decision"]], f["units"])
        self.assertIn("not part of the game plan", c.plan_cmd("rule 1: carriers no lone charge"))
        c.plan_cmd("game\n" + WIN + "\nrule: carriers no lone charge")
        c.act(["charge E1"])
        self.assertEqual(len(ad.answers), 1, "no rule is checked")
        self.assertEqual(c.summary()["game_plan"]["parts"], ["check", "game", "setup"])
        self.assertEqual(plan_rows(self.trail, "start")[0]["parts"], ["check", "game", "setup"])


def stage_dec(i: int, opts: list) -> dict:
    """A deploy_select of the recorded shape (FX['075']): stage options with '...; cost N' texts."""
    return {"id": i, "status": "decision", "seat": "player1", "type": "deploy_select", "round": 1,
            "info": "Units in hand: ...", "options": opts}  # fmt: skip


LONDRIEL = {"card": "Londriel, Spellwarden", "code": "1", "kind": "answer", "label": "stage Londriel, Spellwarden",
            "text": "hp16 spd6 rng8 def12; cost 10"}  # fmt: skip
LANCER = {"card": "Warden's Lancer", "code": "2", "kind": "answer", "label": "stage Warden's Lancer",
          "text": "hp10 spd8 rng0 def13 acc2 pow h3/g2/c5 [skills: Riposte, Spell Strike]; cost 5"}  # fmt: skip
DONE = {"code": "3", "kind": "answer", "label": "done staging"}


class TestFixRoundRules(EnvCase):
    """The fix round of 2026-12-25 (review rules / lua): the gate runs once per step about to be sent, a stopped
    step leaves nothing queued, a landing stop and a rule make one stop with one instruction, the kinds of attack,
    form 7 at the activation's end, no_next_round, the rule's own subject, the route taken, nudges keyed on rules."""

    def stages(self, echo: int, rules: list) -> tuple[Core, Fake]:
        d1 = stage_dec(17, [LONDRIEL, LANCER, DONE])
        d2 = stage_dec(18, [dict(LANCER, code="1"), dict(DONE, code="2")])
        c, ad = self.core([d1, d2], [], me={"echo": echo}, rules=rules, rnd=1)
        c.wait_for_turn(1.0)
        return c, ad

    def test_two_stages_are_judged_once_each(self):
        # echo 22: 22 - 10 - 5 = 7 left, 'keep 3 echo' is kept (before: the look-ahead added each cost twice)
        c, ad = self.stages(22, ["keep 3 echo"])
        out = c.act(["stage Londriel, Spellwarden", "stage Warden's Lancer"])
        self.assertEqual([a[0] for a in ad.answers], [17, 18], out)
        self.assertNotIn("PLAN RULE", out)
        self.assertEqual(plan_rows(self.trail, "rule_nudge"), [])
        self.assertEqual(c._act_spent, 15)

    def test_a_stop_at_a_new_prompt_names_its_step(self):
        c, ad = self.stages(11, ["keep 1 echo"])
        out = c.act(["stage Londriel, Spellwarden", "stage Warden's Lancer"])
        self.assertEqual(ad.answers, [(17, "1", None)])
        self.assertIn(
            'STOPPED at step 2 ("stage Warden\'s Lancer"): PLAN RULE 1 ("keep 1 echo"): this step leaves you -4 echo '
            "(stage Warden's Lancer, 5; echo 1 now). This step was not sent (step 1 was); send it again",
            out,
        )
        self.assertEqual([r["step_no"] for r in plan_rows(self.trail, "rule_nudge")], [2])

    def test_one_override_row_per_nudge_on_a_two_step_breach(self):
        # fix round 2 (verify #4): the act's second breach of the overridden rule is a breach again, not an override
        c, ad = self.stages(11, ["keep 3 echo"])
        c.act(["stage Londriel, Spellwarden"])
        self.assertEqual(ad.answers, [])
        out = c.act(["stage Londriel, Spellwarden", "stage Warden's Lancer"])
        self.assertEqual([a[0] for a in ad.answers], [17, 18])
        ov = plan_rows(self.trail, "rule_override")
        self.assertEqual([r["step"] for r in ov], ["stage Londriel, Spellwarden"], ov)
        self.assertEqual([r["step"] for r in plan_rows(self.trail, "rule_again")], ["stage Warden's Lancer"])
        self.assertIn("(plan rule 1 broken again at 'stage Warden's Lancer': stopped once this round already", out)
        self.assertEqual(len(plan_rows(self.trail, "rule_nudge")), 1)

    def test_two_rules_of_the_same_text_make_one_override_per_nudge(self):
        # fix round 2 (verify #4): one resend breaking two rules of one text: one nudge, one override
        c, ad = self.stages(11, ["keep 3 echo", "keep 3 echo"])
        out = c.act(["stage Londriel, Spellwarden"])
        self.assertIn('PLAN RULE 1 ("keep 3 echo")', out)
        self.assertEqual(ad.answers, [])
        c.act(["stage Londriel, Spellwarden"])
        self.assertEqual(len(ad.answers), 1)
        self.assertEqual(len(plan_rows(self.trail, "rule_nudge")), 1)
        self.assertEqual(len(plan_rows(self.trail, "rule_override")), 1)
        s = c.summary()["game_plan"]
        self.assertEqual((s["nudges"], s["overrides"]), ({"by_form": {"1": 1}}, {"by_form": {"1": 1}}))

    def toward(self, reply: dict, rules: list) -> tuple[Core, Fake]:
        v_units = copy.deepcopy(VIEW["units"])
        c, ad = self.core(
            [menu(60, ap=2), menu(61, ap=1), menu(62, ap=0)], v_units, replies={"toward": reply}, rules=rules, rnd=3
        )
        return c, ad

    def test_a_rule_stop_leaves_no_later_leg_queued(self):
        reply = {
            "x": 2.0, "z": 2.0, "moved": 1.5, "gain": 1.5, "left": 3.0, "exposed": ["E1"],
            "legs": [{"x": 2.0, "z": 2.0, "moved": 1.5, "left": 3.0}, {"x": 3.0, "z": 3.0, "moved": 1.5, "left": 1.5}],
        }  # fmt: skip
        c, ad = self.toward(reply, ["M1 out of reach of any"])
        out = c.act(["move toward 5,5 all"])
        self.assertIn('PLAN RULE 1 ("M1 out of reach of any")', out)
        self.assertEqual(c._extra_steps, [])
        c.act(["1"])
        self.assertEqual(ad.answers, [(60, "1", None)], "only the step the pilot ordered is sent")

    def test_a_landing_stop_leaves_no_later_leg_queued(self):
        """A game of the paired run (2026-12-25): 'move toward E1 all' was stopped by a landing warning (no plan rule
        involved), its second leg stayed queued, and the next act's own move was followed by that leg, unordered."""
        reply = {
            "x": 2.0, "z": 2.0, "moved": 1.5, "gain": 1.5, "left": 3.0, "exposed": ["E1"],
            "denier_stop": "M1 is the last unit denying husk_2 (+10 to the enemy at the End Phase)",
            "legs": [{"x": 2.0, "z": 2.0, "moved": 1.5, "left": 3.0}, {"x": 3.0, "z": 3.0, "moved": 1.5, "left": 1.5}],
        }  # fmt: skip
        c, ad = self.toward(reply, [])
        out = c.act(["move toward 5,5 all"])
        self.assertIn("this step would land at (2,2)", out)
        self.assertEqual(ad.answers, [], "the stopped step was not sent")
        self.assertEqual(c._extra_steps, [], "nothing of a step that was not sent stays queued")
        c.act(["1"])
        self.assertEqual(ad.answers, [(60, "1", None)], "only the step the pilot ordered is sent")

    def test_a_landing_stop_and_a_rule_make_one_stop_and_its_resend_is_no_override(self):
        reply = {
            "x": 2.0, "z": 2.0, "moved": 3, "gain": 3, "left": 3.0, "exposed": ["E1"],
            "denier_stop": "M1 is the last unit denying husk_2 (+10 to the enemy at the End Phase)",
        }  # fmt: skip
        c, ad = self.toward(reply, ["M1 out of reach of any"])
        first = c.act(["move toward 5,5"])
        self.assertIn('PLAN RULE 1 ("M1 out of reach of any")', first)
        self.assertIn("The landing stops it too: this step would land at (2,2): M1 is the last unit denying", first)
        self.assertNotIn("send it again", first, "one instruction: the landing's '!'")
        again = c.act(["move toward 5,5"])
        self.assertNotIn("PLAN RULE", again)
        self.assertEqual((ad.answers, plan_rows(self.trail, "rule_override")), ([], []), "nothing sent, no override")
        c.act(["move toward 5,5!"])
        self.assertEqual(len(ad.answers), 1)
        self.assertEqual(len(plan_rows(self.trail, "rule_override")), 1)
        self.assertEqual(len(plan_rows(self.trail, "rule_nudge")), 1)

    def lone(self, rng) -> tuple[str, Fake]:
        units = copy.deepcopy(VIEW["units"]) + [
            {"id": "M2", "card": "Archer", "mine": True, "hp": 8, "max_hp": 8, "x": 9, "z": 9, "rng": rng}
        ]
        c, ad = self.core(
            [menu(60, unit="M2", ap=2), menu(61, unit="M2", ap=1)],
            units,
            replies={
                "check_move": {"valid": True, "x": 8.0, "z": 8.0},
                "rule_facts": {"allies": {"M1": 9.0}, "allies_within": {}, "within": 3},
            },
            rules=["all no lone charge"],
            rnd=3,
        )
        return c.act(["move 8,8", "attack E1"]), ad

    def test_form_3_reads_a_ranged_unit_s_attack_as_a_shot(self):
        out, ad = self.lone(12)
        self.assertNotIn("PLAN RULE", out)
        self.assertEqual([a[0] for a in ad.answers], [60, 61])
        out, ad = self.lone(0)
        self.assertIn('PLAN RULE 1 ("all no lone charge"): M2 (Archer) would land at (8,8)', out, "melee: stopped")

    def focus(self, opts: list, ap=(2, 1), rules=("focus Polinore",)) -> tuple[Core, Fake]:
        f = FX["062"]
        m = [dict(menu(119 + k, unit="M5", ap=a, opts=copy.deepcopy(opts)), round=5) for k, a in enumerate(ap)]
        me = {"best_shots": {"shots": f["m5"]["best_shots"]}}
        reply = {"x": -3.0, "z": -6.9, "moved": 0.8, "gain": 0.8, "left": 0}
        c, ad = self.core(
            [f["m5"]["select"], *m], f["m1_end"]["units"], me=me, replies={"toward": reply}, rules=list(rules), rnd=5
        )
        return c, ad

    FOCUS_OPTS = [
        {"ap": 1, "code": "1", "kind": "move", "label": "move", "x": 2.9, "z": -12.9},
        {"ap": 1, "code": "2", "kind": "attack", "label": "attack E2 (Polinore, Prime Archivist)", "target": "E2"},
        {"ap": 1, "code": "3", "kind": "attack", "label": "attack E3 (Spellbound Bahig'udjin)", "target": "E3"},
        {"ap": 0, "code": "4", "kind": "end", "label": "end activation"},
    ]

    def test_form_7_is_not_judged_at_the_activation_start(self):
        c, ad = self.focus(self.FOCUS_OPTS)
        out = c.act(["activate M5", "move toward E2"])
        self.assertNotIn("PLAN RULE", out)
        self.assertEqual([a[0] for a in ad.answers], [118, 119])

    def test_form_7_stops_the_step_that_spends_the_last_ap(self):
        c, ad = self.focus(self.FOCUS_OPTS)
        c.act(["activate M5", "move toward M6"])
        self.assertEqual([a[0] for a in ad.answers], [118, 119])
        out = c.act(["move toward M6"])
        self.assertEqual(len(ad.answers), 2, out)
        self.assertIn('PLAN RULE 1 ("focus Polinore"): M5 can attack ', out)
        self.assertIn("and 'move toward M6' spends its last AP without that", out)
        c.act(["move toward M6"])
        self.assertEqual(len(ad.answers), 3)
        self.assertEqual(len(plan_rows(self.trail, "rule_override")), 1)

    def test_form_7_stops_a_bare_code_on_another_enemy_and_not_after_the_target(self):
        c, ad = self.focus(self.FOCUS_OPTS)
        c.act(["activate M5"])
        out = c.act(["3"])
        self.assertEqual([a[0] for a in ad.answers], [118])
        self.assertIn("STOPPED at step 1 ('3'): PLAN RULE 1 (\"focus Polinore\"): M5 can attack ", out)
        self.assertIn("instead", out)
        self.trail.clear()
        c2, ad2 = self.focus(self.FOCUS_OPTS)
        out = c2.act(["activate M5", "attack E2", "attack E3"])
        self.assertNotIn("PLAN RULE", out)
        self.assertEqual([a[0] for a in ad2.answers], [118, 119, 120])

    def test_form_7_an_end_after_the_target_was_attacked_is_not_stopped(self):
        c, ad = self.focus(self.FOCUS_OPTS, ap=(2, 1))
        out = c.act(["activate M5", "attack E2", "end"])
        self.assertNotIn("PLAN RULE", out)
        self.assertEqual([a[0] for a in ad.answers], [118, 119, 120])
        c2, ad2 = self.focus(self.FOCUS_OPTS, ap=(2, 1))
        out = c2.act(["activate M5", "end"])
        self.assertIn("and 'end' ends it without that", out)

    LAST_AP_OPTS = [
        *FOCUS_OPTS,
        {"ap": 1, "code": "5", "kind": "spell", "label": "cast Fireball", "card": "Fireball"},
        {"ap": 1, "code": "6", "kind": "runefold", "label": "runefold Liastrum Discharge",
         "cards": ["Liastrum Discharge"]},
    ]  # fmt: skip

    def last_ap(self) -> tuple[Core, Fake]:
        c, ad = self.focus(self.LAST_AP_OPTS)
        for m in ad.queue:
            if m.get("id") == 120:
                m["grant_notes"] = {"Fireball": "a test note"}
        c.act(["activate M5", "move toward M6"])
        self.assertEqual([a[0] for a in ad.answers], [118, 119])
        return c, ad

    def test_a_rule_stop_drops_the_step_s_event_lines(self):
        # fix round 2 (verify #3): the cast's note line is the step's; a step stopped by a rule says none of it
        c, ad = self.last_ap()
        out = c.act(["cast Fireball"])
        self.assertIn('PLAN RULE 1 ("focus Polinore")', out)
        self.assertNotIn("a test note", out)
        self.assertEqual(c.events, [])
        out = c.act(["cast Fireball"])
        self.assertEqual(len(ad.answers), 3)
        self.assertEqual(out.count("(note: Fireball: a test note)"), 1, out)

    def test_a_rule_stop_restores_the_card_pick(self):
        # fix round 2 (verify #3): a stopped 'runefold <card>' leaves no card pick for a later runefold_pick
        c, ad = self.last_ap()
        out = c.act(["runefold Liastrum Discharge"])
        self.assertIn('PLAN RULE 1 ("focus Polinore")', out)
        self.assertEqual(len(ad.answers), 2)
        self.assertIsNone(c._pick_card)

    def risk(self, facts: dict) -> tuple[str, Fake]:
        f = FX["002"]
        q = {"allies": {"M4": 9.1}, "allies_within": {}, "within": 3, **facts}
        c, ad = self.core(
            [f["decision"]], f["units"], replies={"rule_facts": q}, rules=["M2 risk below 50%", "M2 no lone charge"]
        )
        c.plan_nudges = {}
        return c.act(["charge E1"]), ad

    def test_form_5_a_charge_in_the_last_round_reads_no_next_round(self):
        out, _ad = self.risk({"kill_now": 10, "kill_next": 60})
        self.assertIn('PLAN RULE 1 ("M2 risk below 50%"): M2 ', out)
        self.assertIn("kill 60% next round", out)
        self.trail.clear()
        out, _ad = self.risk({"kill_now": 10, "kill_next": 60, "no_next_round": 12})
        self.assertNotIn("PLAN RULE 1", out)

    def test_form_5_missing_figures_stop_nothing(self):
        out, _ad = self.risk({})
        self.assertNotIn("PLAN RULE 1", out)

    def test_rule_facts_is_asked_for_the_rule_s_subject_only(self):
        f = FX["002"]
        c, ad = self.core([f["decision"]], f["units"], replies={"rule_facts": {}}, rules=["M3 no lone charge"])
        c.act(["charge E1"])
        self.assertNotIn("rule_facts", [op for op, _ in ad.queries], "M2 charges, the rule is M3's")
        self.assertEqual(len(ad.answers), 1)

    def test_form_2_reads_the_route_taken(self):
        q = {"valid": True, "x": 3.0, "z": 3.0, "hazard": 3, "hp": 6, "around": {"x": 2.5, "z": 3.4}}
        c, ad = self.core([menu(60, ap=2)], replies={"check_move": q}, rules=["M1 hp at least 5"], rnd=3)
        out = c.act(["move 3,3"])
        self.assertNotIn("PLAN RULE", out)
        self.assertEqual(len(ad.answers), 1)
        c2, ad2 = self.core(
            [menu(60, ap=2)], replies={"check_move": dict(q, around=None)}, rules=["M1 hp at least 5"], rnd=3
        )
        out = c2.act(["move 3,3!"])
        self.assertIn("takes M1 (Knight) to 3 hp (6 -> 3)", out, "the straight path: stopped")

    def test_a_new_rule_in_a_spent_rule_s_place_stops_once_of_its_own(self):
        c, ad = self.stages(11, ["keep 3 echo"])
        c.act(["stage Londriel, Spellwarden"])
        self.assertEqual(len(plan_rows(self.trail, "rule_nudge")), 1)
        self.assertIn("plan amended", c.plan_cmd("rule 1: keep 2 echo"))
        out = c.act(["stage Londriel, Spellwarden"])
        self.assertIn('PLAN RULE 1 ("keep 2 echo")', out, "a new rule: its own first stop")
        self.assertEqual(ad.answers, [])
        rows = plan_rows(self.trail, "rule_nudge")
        self.assertEqual([(r["n"], r["text"]) for r in rows], [(1, "keep 3 echo"), (1, "keep 2 echo")])

    def assert_one_visible_stop(self, out: str, c: Core, ad: Fake, sent: int):
        """The breach's one stop is the reply the pilot reads, its one nudge row; the resend goes with one override."""
        self.assertIn('PLAN RULE 1 ("keep 3 echo"): this step leaves you 1 echo', out)
        self.assertEqual(len(ad.answers), sent, out)
        self.assertEqual(len(plan_rows(self.trail, "rule_nudge")), 1)
        self.assertEqual(plan_rows(self.trail, "rule_override"), [])
        c.act(["stage Londriel, Spellwarden"])
        self.assertEqual(len(ad.answers), sent + 1, "the resend goes through")
        self.assertEqual(len(plan_rows(self.trail, "rule_nudge")), 1)
        self.assertEqual(len(plan_rows(self.trail, "rule_override")), 1)

    def test_the_not_needed_look_ahead_spends_no_nudge(self):
        # fix round 2 (verify #2a): the probe of the step after a not-needed one is matching only
        sw = dict(prompt(1, "swift_reaction", [{"code": "1", "label": "decline", "kind": "decline"},
                  {"code": "2", "label": "cast Ward", "kind": "swift", "card": "Ward"}]), round=1)  # fmt: skip
        c, ad = self.core([sw, stage_dec(2, [LONDRIEL, LANCER, DONE])], [], me={"echo": 11}, rules=["keep 3 echo"])
        c.wait_for_turn(1.0)
        out = c.act(["decline", "do not distract", "stage Londriel, Spellwarden"])
        self.assertIn("step 2 'do not distract' not needed: distract did not open", out)
        self.assertIn("STOPPED at step 3 ('stage Londriel, Spellwarden'): PLAN RULE 1", out)
        self.assert_one_visible_stop(out, c, ad, 1)

    def test_the_paused_plan_s_resume_check_spends_no_nudge(self):
        # fix round 2 (verify #2b): the resume check matches the paused plan's next step only; the resumed act judges it
        from test_live_g3 import SlowGame

        v = dict(copy.deepcopy(VIEW), round=1, units=[])
        v["me"] = dict(v["me"], echo=11)
        ad = SlowGame([stage_dec(11, [dict(LANCER, code="1"), dict(LONDRIEL, code="2"), DONE])])
        ad.view_data = v
        ad.slow_ids = {11}
        ad.held = [stage_dec(12, [dict(LONDRIEL, code="1"), dict(DONE, code="2")]), menu(99)]
        c = Core(ad)
        c.trail = lambda kind, a, reply: self.trail.append((kind, a))
        c.wait_for_turn(1.0)
        self.assertIn("plan game: stored", c.plan_cmd("game\n" + WIN + "\nrule: keep 3 echo"))
        self.assertIn("PAUSED before step 2", c.act(["stage Warden's Lancer", "stage Londriel, Spellwarden"]))
        self.assertEqual(plan_rows(self.trail, "rule_nudge"), [])
        ad.confirm()
        out = c.wait_for_turn(5)
        self.assertIn("RESUMED", out)
        self.assertNotIn("PAUSED PLAN DROPPED", out)
        self.assertIn('PLAN RULE 1 ("keep 3 echo")', out)
        self.assertEqual(len(ad.answers), 1, out)
        self.assertEqual(len(plan_rows(self.trail, "rule_nudge")), 1)
        c.act(["stage Londriel, Spellwarden"])
        self.assertEqual([a[0] for a in ad.answers], [11, 12], "the resend goes through")
        self.assertEqual(len(plan_rows(self.trail, "rule_nudge")), 1)
        self.assertEqual(len(plan_rows(self.trail, "rule_override")), 1)


class TestActPlanSteps(EnvCase):
    """The act's leading plan forms and the round check's one stop, on a scripted adapter."""

    def checked(self) -> tuple[Core, Fake]:
        d1 = dict(menu(1), round=1)
        v = copy.deepcopy(VIEW)
        v["round"], v["phase"] = 1, "action"
        c, ad = self.core([d1], rnd=1)
        c.plan_cmd("game\n" + WIN + "\nrule: keep 1 echo")
        ad.view_data = dict(copy.deepcopy(VIEW), round=2)
        ad.queue = [dict(menu(2), round=2), dict(menu(3), round=2), dict(menu(4), round=3), menu(99)]
        text = c.wait_for_turn(1.0)
        self.assertIn(G.CHECK_HEAD + "R2, plan v1;", text)
        return c, ad

    def test_an_act_without_an_answer_is_stopped_once_then_counted_as_a_keep(self):
        c, ad = self.checked()
        self.assertEqual(c.act(["4"]), G.CHECK_STOP)
        self.assertEqual(ad.answers, [])
        out = c.act(["4"])
        self.assertTrue(out.startswith(G.CHECK_IMPLICIT + "\n"), out[:200])
        self.assertEqual(len(ad.answers), 1)
        self.assertEqual([r["how"] for r in plan_rows(self.trail, "keep")], ["implicit"])
        self.assertEqual(c.act(["4"])[:12] != G.CHECK_STOP[:12], True, "once a round")

    def test_plan_keep_first_in_the_act(self):
        c, ad = self.checked()
        out = c.act(["plan keep", "4"])
        self.assertTrue(out.startswith("plan kept (v1)\n"), out[:200])
        self.assertEqual(len(ad.answers), 1)
        self.assertEqual([r["how"] for r in plan_rows(self.trail, "keep")], ["explicit"])

    def test_an_amend_answers_it_and_a_plan_step_alone_sends_nothing(self):
        c, ad = self.checked()
        out = c.act(["plan amend win: claims on husk_1 and husk_2 for 40 by R7"])
        self.assertEqual(out, "plan amended: v2 (win)")
        self.assertEqual(ad.answers, [])
        self.assertNotEqual(c.act(["4"]), G.CHECK_STOP, "the amend answered the check")
        self.assertEqual(len(ad.answers), 1)

    def test_plan_keep_with_no_check_open_counts_nothing(self):
        # fix round (review lifecycle #1, drift #5): a keep is an answer to an open check, and only that
        c, ad = self.checked()
        c.act(["plan keep", "4"])
        out = c.act(["plan keep", "4"])
        self.assertTrue(out.startswith(G.NO_CHECK_KEEP + "\n"), out[:200])
        self.assertEqual(c.plan_cmd("keep"), G.NO_CHECK_KEEP)
        self.assertEqual(len(ad.answers), 2, "the act's game steps go on")
        self.assertEqual([r["how"] for r in plan_rows(self.trail, "keep")], ["explicit"])
        self.assertEqual(c.plan.keeps, {"explicit": 1, "implicit": 0})

    def test_plan_keep_in_round_1_counts_nothing(self):
        d1 = dict(menu(1), round=1)
        c, ad = self.core([d1], rnd=1)
        c.plan_cmd("game\n" + WIN)
        out = c.act(["plan keep", "4"])
        self.assertTrue(out.startswith(G.NO_CHECK_KEEP + "\n"), out[:200])
        self.assertEqual(len(ad.answers), 1)
        self.assertEqual(plan_rows(self.trail, "keep"), [])

    def test_a_refused_plan_step_answers_nothing_and_sends_nothing(self):
        # fix round (review drift #1, lifecycle #2)
        c, ad = self.checked()
        out = c.act(["plan amend targets: the archers", "4"])
        self.assertIn("plan amend: REFUSED, nothing changed: targets: ", out)
        self.assertTrue(out.endswith(G.PLAN_STEP_REFUSED), out)
        self.assertEqual(ad.answers, [])
        self.assertTrue(c.plan.check_open(), "a refusal is no answer")
        out = c.act(["plan keep", "4"])
        self.assertTrue(out.startswith("plan kept (v1)\n"), out[:120])
        self.assertEqual(len(ad.answers), 1)
        self.assertEqual([r["how"] for r in plan_rows(self.trail, "keep")], ["explicit"])

    def test_the_act_sent_again_without_a_refused_plan_step_is_the_implicit_keep(self):
        # fix round 2 (verify #5): the refusal's reply was the check's one stop ("send the act without it")
        c, ad = self.checked()
        out = c.act(["plan amend targets: the archers", "4"])
        self.assertTrue(out.endswith(G.PLAN_STEP_REFUSED), out)
        self.assertTrue(c.plan.check_open())
        out = c.act(["4"])
        self.assertTrue(out.startswith(G.CHECK_IMPLICIT + "\n"), out[:200])
        self.assertEqual(len(ad.answers), 1)
        self.assertEqual([r["how"] for r in plan_rows(self.trail, "keep")], ["implicit"])
        self.assertEqual(plan_rows(self.trail, "check_stop"), [])

    def test_plan_help_and_an_unknown_plan_step_in_an_act(self):
        c, ad = self.checked()
        out = c.act(["plan help", "4"])
        self.assertTrue(out.startswith("plan help: not an act step"), out)
        self.assertNotIn("| plan help", out)
        self.assertTrue(out.endswith(G.PLAN_STEP_REFUSED))
        out = c.act(["plan frobnicate", "4"])
        self.assertIn("plan: no such act step (an act's plan steps: plan setup ... | plan game ... | plan keep", out)
        self.assertNotIn("plan help", out)
        self.assertEqual(ad.answers, [])
        self.assertTrue(c.plan.check_open())

    def test_the_change_limit_closes_an_open_check_as_a_keep(self):
        c, ad = self.checked()
        for k in range(3):
            self.assertIn("plan amended", c.plan_cmd(f"rule {k + 2}: keep {k + 1} echo"))
        c.plan.check["answered"] = None  # (the probe's shape: a check open with the round's changes spent)
        out = c.act(["plan amend win: claims on husk_1 for 42 by R7", "4"])
        self.assertIn("3 changes this round already; the plan is kept as v4", out)
        self.assertFalse(c.plan.check_open(), "the limit closed the check as a keep")
        self.assertEqual([r["how"] for r in plan_rows(self.trail, "keep")], ["limit"])
        self.assertEqual(ad.answers, [], "the plan step was refused: the act's steps were not sent")
        self.assertNotEqual(c.act(["4"]), G.CHECK_STOP)
        self.assertEqual(len(ad.answers), 1)

    def test_a_new_game_plan_answers_the_check(self):
        c, ad = self.checked()
        self.assertIn("stored as v2", c.plan_cmd("game\nwin: claims on husk_1 and a kill, 45 by R7"))
        self.assertFalse(c.plan.check_open())
        self.assertNotEqual(c.act(["4"]), G.CHECK_STOP)
        self.assertEqual(len(ad.answers), 1)

    def test_the_check_block_names_the_answer_forms(self):
        c, _ad = self.checked()
        block = c.plan.text()
        self.assertIn("rule 1: keep 1 echo", block)
        rows = plan_rows(self.trail, "check_shown")
        self.assertEqual((rows[0]["round"], rows[0]["v"]), (2, 1))


class TestRestartInSetup(EnvCase):
    """Fix round (review lifecycle #6): a Core made with nothing carried after the seat's first decision of R1 setup
    or deploy shows the start line and gives no first-act stop; at the seat's first decision it stops as ever."""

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

    def test_past_the_first_placement_no_stop(self):
        c, ad, first = self.fresh("turn:placement:terrain_3", "setup")
        self.assertIn(G.SETUP_START_LINE, first)
        self.assertNotEqual(c.act(["1"]), G.SETUP_FIRST_ACT_STOP)
        self.assertEqual(len(ad.answers), 1)
        self.assertEqual(plan_rows(self.trail, "first_act_stop"), [])

    def test_at_deploy_no_stop(self):
        c, ad, first = self.fresh("deploy_select", "deploy")
        self.assertIn(G.GAME_START_LINE, first)
        self.assertNotEqual(c.act(["1"]), G.GAME_FIRST_ACT_STOP)
        self.assertEqual(len(ad.answers), 1)

    def test_at_the_seat_s_first_placement_the_stop_is_given(self):
        for ty in ("turn:placement:terrain_1", "turn:placement:terrain_2"):
            with self.subTest(ty=ty):
                c, ad, first = self.fresh(ty, "setup")
                self.assertIn(G.SETUP_START_LINE, first)
                self.assertEqual(c.act(["1"]), G.SETUP_FIRST_ACT_STOP)
                self.assertEqual(ad.answers, [])


class TestSheet(EnvCase):
    def test_the_sheet_once_for_a_control_seat_and_combos_shows_it(self):
        os.environ.pop("AGENT_BRIDGE_GAME_PLAN")
        v = copy.deepcopy(VIEW)
        v["me"]["seeker_key"] = "griza"
        ad = Fake([menu(1), menu(2)])
        ad.view_data = v
        c = Core(ad)
        first = c.wait_for_turn(1.0)
        import combos

        sheet = combos.sheet("griza")
        self.assertIn(C.SHEET_HEAD + "\n" + sheet, first)
        c.act(["1"])
        self.assertNotIn(C.SHEET_HEAD, c.wait_for_turn(1.0))
        self.assertNotIn(C.SHEET_HEAD, c.state("full"))
        self.assertFalse(c.lookups)
        self.assertEqual(c.helper("combos", "sheet"), sheet, "`combos sheet` with the lookups off")
        # fix round (review drift #2): bare `combos` with the lookups off is the game side's answer, as before
        c.adapter.query_reply["combos"] = {"text": "COMBOS M1: nothing to add"}
        self.assertEqual(c.helper("combos"), "COMBOS M1: nothing to add")
        self.assertIsNone(c.plan)

    def test_a_re_paired_core_does_not_show_it_again(self):
        from session import carry_numbering

        v = copy.deepcopy(VIEW)
        v["me"]["seeker_key"] = "griza"
        ad = Fake([menu(1)])
        ad.view_data, ad.game_id = v, "g1"
        c = Core(ad)
        self.assertIn(C.SHEET_HEAD, c.wait_for_turn(1.0))
        ad2 = Fake([menu(1)])
        ad2.view_data, ad2.game_id = v, "g1"
        new = Core(ad2)
        carry_numbering(c, new)
        self.assertNotIn(C.SHEET_HEAD, new.wait_for_turn(1.0))


@unittest.skipUnless(LUA, "SKIPPED: no `lua` on PATH, the real two-seat game did not run")
class TestRealGame(unittest.TestCase):
    """One real headless two-seat game, both seats scripted (option 1), player1 with the game plan, player2 without."""

    SETUP = (
        "setup\nterrain: tall pieces between the centre husks\nhusks: one central, one 8in from each long edge\n"
        "bid: max 2\ncorner: win -> initiative; lose -> either\nr1: two cheap units to the two nearest husks"
    )
    GAME = (
        "game\nwin: claims on husk_1 and husk_2 plus a kill, 40 by R6\ntargets: Polinore, Prime Archivist\n"
        "carrier: none\nrule: keep 1 echo"
    )

    @classmethod
    def setUpClass(cls):
        from session import two_seat_sessions

        cls._env = mock.patch.dict(os.environ, {})
        cls._env.start()
        clean_env()
        cls.tmp = tempfile.mkdtemp(prefix="plan_wiring_")
        cls.game, cls.ss = two_seat_sessions("griza", "polinore", seed=1, workdir=cls.tmp)
        for s in cls.ss.values():
            s.core.act_fold_s = 0
            s.core.adapter.game_id = "g-plan-wiring"
        cls.ss["player1"].core.set_seat_switches(True, False)
        cls.rec = {"p1": [], "p2": [], "events": {}}
        try:
            cls.play()
        except BaseException:
            cls.tearDownClass()
            raise

    @classmethod
    def tearDownClass(cls):
        for s in cls.ss.values():
            if s.core is not None:
                with contextlib.suppress(Exception):
                    s.call("stop")
        cls._env.stop()
        shutil.rmtree(cls.tmp, ignore_errors=True)

    @classmethod
    def call(cls, seat: str, fn: str, args: dict) -> str:
        out = cls.ss[seat].call(fn, args)
        cls.rec["p1" if seat == "player1" else "p2"].append((fn, copy.deepcopy(args), out))
        return out

    @classmethod
    def repair(cls) -> None:
        """A re-paired connector for player1 in the same game: a new Core, PLAN_STATE carried."""
        from session import carry_numbering
        from two_seats import SeatAdapter

        s = cls.ss["player1"]
        old = s.core
        new = Core(SeatAdapter(cls.game, "player1"), two_seat=True)
        new.seat, new.act_fold_s = "player1", 0
        new.adapter.game_id = "g-plan-wiring"
        new.trail = old.trail
        new.set_seat_switches(True, False)
        carry_numbering(old, new)
        cls.rec["old_plan"] = old.plan
        s.core = new

    @classmethod
    def play(cls, max_calls: int = 3000) -> None:
        ev = cls.rec["events"]
        k = 0
        while k < max_calls:
            k += 1
            pend = cls.game.pending
            order = [pend] if pend in ("player1", "player2") else ["player1", "player2"]
            for seat in order:
                r = cls.call(seat, "wait_for_turn", {"timeout_s": 0.2})
                if "GAME OVER" in r:
                    return
                if r.strip().startswith("STATUS: waiting"):
                    continue
                d = cls.ss[seat].core.cur or {}
                rnd = d.get("round") or 0
                if seat == "player1" and rnd >= 3 and "r3_keep" in ev:
                    return
                code = str((d.get("options") or [{}])[0].get("code") or "1")
                if seat == "player1" and rnd == 3 and G.CHECK_HEAD in r and "r3_keep" not in ev:
                    out = cls.call(seat, "act", {"plan": ["plan keep", code]})
                    ev["r3_keep"] = out
                else:
                    out = cls.call(seat, "act", {"plan": [code]})
                if seat == "player1":
                    if out == G.SETUP_FIRST_ACT_STOP:
                        ev["setup_stop"] = out
                        ev["setup_write"] = cls.call(seat, "plan", {"args": cls.SETUP})
                        out = cls.call(seat, "act", {"plan": [code]})
                    elif out == G.GAME_FIRST_ACT_STOP:
                        ev["game_stop"] = (d.get("type"), d.get("round"))
                        ev["game_write"] = cls.call(seat, "plan", {"args": cls.GAME})
                        out = cls.call(seat, "act", {"plan": [code]})
                    elif out == G.CHECK_STOP and rnd == 2:
                        ev["check_stop"] = out
                        out = cls.call(seat, "act", {"plan": [code]})
                        ev["implicit"] = out
                        cls.repair()
                if out.startswith("STOPPED at step 1"):
                    out = cls.call(seat, "act", {"plan": [code + "!"]})
                tries = 0
                while "REFUSED" in out and tries < 5:
                    tries += 1
                    code = str(int(code) + 1) if code.isdigit() else "1"
                    out = cls.call(seat, "act", {"plan": [code]})

    def p1_texts(self) -> list:
        return [out for _fn, _a, out in self.rec["p1"]]

    def test_1_the_setup_plan_start_line_and_its_one_stop_at_terrain_1(self):
        first = next(o for o in self.p1_texts() if "DECISION #1" in o)
        self.assertIn("DECISION #1 turn:placement:terrain_1", first)
        self.assertTrue(first.endswith(G.SETUP_START_LINE), first[-300:])
        self.assertEqual(self.rec["events"]["setup_stop"], G.SETUP_FIRST_ACT_STOP)
        self.assertIn("plan setup: stored as v1", self.rec["events"]["setup_write"])
        self.assertEqual(sum(o == G.SETUP_FIRST_ACT_STOP for o in self.p1_texts()), 1, "one stop")

    def test_2_the_game_plan_stop_at_the_first_r1_deploy_decision(self):
        self.assertEqual(self.rec["events"]["game_stop"][1], 1)
        self.assertIn(self.rec["events"]["game_stop"][0], G.GAME_DECISIONS)
        self.assertIn("plan game: stored as v2", self.rec["events"]["game_write"])
        self.assertEqual(sum(G.GAME_START_LINE in o for o in self.p1_texts()), 1)
        self.assertEqual(sum(o == G.GAME_FIRST_ACT_STOP for o in self.p1_texts()), 1)

    def test_3_the_check_block_at_r2_its_one_stop_and_the_implicit_keep(self):
        blocks = [o for o in self.p1_texts() if re.search(r"(?m)^" + re.escape(G.CHECK_HEAD) + "R2", o)]
        self.assertEqual(len(blocks), 1, "once in R2")
        self.assertIn("  win: claims on husk_1 and husk_2 plus a kill, 40 by R6", blocks[0])
        self.assertIn("  targets: Polinore, Prime Archivist (E", blocks[0], "the card resolved to its code")
        self.assertIn("  rules: 1 keep 1 echo", blocks[0])
        self.assertIn("SINCE R1: enemy new: ", blocks[0])
        self.assertEqual(self.rec["events"]["check_stop"], G.CHECK_STOP)
        self.assertTrue(self.rec["events"]["implicit"].startswith(G.CHECK_IMPLICIT + "\n"))

    def test_4_a_re_paired_core_carries_the_plan(self):
        new = self.ss["player1"].core
        self.assertIsNot(new.plan, self.rec["old_plan"])
        self.assertIsInstance(new.plan, G.PlanBook)
        self.assertEqual(new.plan.game.fields["carrier"], "none")
        self.assertEqual(new.plan.keeps["implicit"], 1)
        self.assertTrue(new.sheet_said)
        self.assertEqual(sum(C.SHEET_HEAD in o for o in self.p1_texts()), 1, "the sheet once, the re-pair too")

    def test_5_plan_keep_and_a_real_step_at_r3(self):
        out = self.rec["events"]["r3_keep"]
        self.assertTrue(out.startswith("plan kept (v2)\nstep 1 "), out[:200])
        blocks = [o for o in self.p1_texts() if (G.CHECK_HEAD + "R3") in o]
        self.assertEqual(len(blocks), 1)
        self.assertIn("SINCE R2: ", blocks[0], "the snapshot came over with the re-pair")
        s = self.ss["player1"].core.summary()["game_plan"]
        self.assertEqual(s["keeps"], {"explicit": 1, "implicit": 1})
        self.assertEqual((s["setup_at"]["round"], s["game_at"]["round"], s["versions"]), (1, 1, 2))
        self.assertTrue(s["first_act_stopped"])

    def test_6_the_trail(self):
        p = Path(self.game.dir) / "agent_trail_player1.jsonl"
        rows = [json.loads(ln) for ln in p.read_text(encoding="utf-8").splitlines()]
        evs = [r["args"]["event"] for r in rows if r.get("kind") == "plan" and (r.get("args") or {}).get("event")]
        for e in ("start", "first_act_stop", "setup_write", "game_write", "check_shown", "check_stop", "keep"):
            self.assertIn(e, evs)
        sw = next(r["args"] for r in rows if (r.get("args") or {}).get("event") == "setup_write")
        self.assertEqual(sw["fields"]["bid"], "max 2")

    def test_7_the_control_seat(self):
        texts = [out for _fn, _a, out in self.rec["p2"]]
        self.assertEqual(sum(C.SHEET_HEAD in o for o in texts), 1, "its sheet once")
        first = next(o for o in texts if "DECISION #" in o)
        self.assertIn(C.SHEET_HEAD, first)
        for o in texts:
            self.assertEqual([ln for ln in o.split("\n") if ln.startswith(G.ADDED_PREFIXES)], [])
        self.assertNotIn("game_plan", self.ss["player2"].core.summary())
        self.assertIsNone(self.ss["player2"].core.plan)

    def test_8_one_stop_per_breach_no_duplicate_rows_and_the_control_seat_s_combos(self):
        # fix round (review rules #2, lifecycle #1, drift #2)
        p = Path(self.game.dir) / "agent_trail_player1.jsonl"
        rows = [json.loads(ln) for ln in p.read_text(encoding="utf-8").splitlines()]
        evs = [r["args"] for r in rows if r.get("kind") == "plan" and (r.get("args") or {}).get("event")]
        nudges = [(a["round"], a.get("text")) for a in evs if a["event"] == "rule_nudge"]
        self.assertEqual(len(nudges), len(set(nudges)), "one stop per rule per round")
        overs = [(a["round"], a["n"], a["step"], a["decision"]) for a in evs if a["event"] == "rule_override"]
        self.assertEqual(len(overs), len(set(overs)), "no duplicate override rows")
        keeps = [a for a in evs if a["event"] == "keep"]
        self.assertEqual([a["how"] for a in keeps], ["implicit", "explicit"], "the R3 check answered by plan keep")
        self.assertEqual(sum(1 for a in evs if a["event"] == "check_shown"), 2)
        p2 = self.ss["player2"].core
        self.assertFalse(p2.lookups)
        self.assertEqual(p2.helper("combos"), p2._old_helper("combos"), "the control seat's bare combos as before")
        self.assertNotEqual(p2.helper("combos"), p2.helper("combos", "sheet"))


if __name__ == "__main__":
    unittest.main()
