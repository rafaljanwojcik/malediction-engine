"""The game plan's wiring in core.py (2026-12-24 rework, spec 2.1, 2.2, 2.4 hooks, 2.7, 2.9, 2.10, 2.12; the owner's
decisions of 2026-12-24 and, S296, of 2026-12-25: the plan never hinders a game action): the two plans, the plan shown
again on a big change, the act's plan steps, the rule reminders as a step is sent, the Seeker's sheet in every seat's
first decision reply, PLAN_STATE, the summary and the trail.

Two halves:
- TestRuleHooks: one Core over a scripted adapter (test_core.Fake) fed the recorded shapes of the planeval games
  (tests/fixtures/plan_rules_losses.json.xz, package R's extracts): each hook (_match on a charge row, a stage, a
  payment with health, a bid; _stops on a toward reply; _hazard_check on a typed move; _place_check; the activation's
  end for a focus rule) sends its step with one reminder line and an advisory rule_nudge row (S296).
- TestRealGame: a real headless two-seat game (Griza against Polinore, seed 1; `lua` on PATH), player1 with the game
  plan, player2 a control seat: the setup plan's start line at terrain_1 and the game plan's at the first R1 deploy
  decision (no stop), the plan shown again by R3 (never a stop), a re-paired Core carrying PLAN_STATE, ["plan keep",
  <a real step>] at R3 (a no-op), the summary, and the control seat's replies.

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
import plan_rules as R  # noqa: E402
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


def reminders(out: str) -> list:
    """S296: the reply's reminder lines (one per rule broken for the first time in the round; the step was sent)."""
    return [ln.strip() for ln in out.split("\n") if ln.strip().startswith("(plan rule ")]


class TestRuleHooks(EnvCase):
    """S296 (the owner, 2026-12-25: the plan never hinders a game action): each hook still judges its step, but the
    step is SENT at once; the reply carries one reminder line and the trail one advisory rule_nudge row. Before S296
    these tests pinned a stop and a resend (rule_override)."""

    def assert_reminded(self, n: int, form: int):
        nd = plan_rows(self.trail, "rule_nudge")
        self.assertEqual(len(nd), 1, nd)
        self.assertEqual((nd[0]["n"], nd[0]["form"], nd[0]["advisory"]), (n, form, True))
        self.assertEqual(plan_rows(self.trail, "rule_override"), [])

    def test_match_a_charge_row_form_3_is_sent_with_its_reminder(self):
        f = FX["002"]
        allies = {"unit": "M2", "allies": {"M1": 10.3, "M3": 12.0, "M4": 9.1}, "allies_within": [], "within": 3}
        c, ad = self.core(
            [f["decision"]], f["units"], replies={"rule_facts": allies}, rules=["carriers no lone charge"]
        )
        out = c.act(["charge E1"])
        self.assertEqual(ad.answers, [(50, "1", None)], "sent at once")
        self.assertEqual(
            reminders(out),
            ['(plan rule 1 "carriers no lone charge": M2 (Twinblades Skirmisher, carrier) would land at (6.7,-8.8) '
             'with no unit of yours within 3" (nearest: M4, 9.1"); sent)'],
        )  # fmt: skip
        q = [kw for op, kw in ad.queries if op == "rule_facts"]
        self.assertEqual(q, [{"unit": "M2", "target": [6.7, -8.8], "max": 3.0}])
        nd = plan_rows(self.trail, "rule_nudge")[0]
        self.assertEqual((nd["unit"], nd["kind"], nd["step"], nd["step_no"]), ("M2", "charge", "charge E1", 1))
        self.assert_reminded(1, 3)
        s = c.summary()["game_plan"]
        self.assertEqual((s["nudges"], s["overrides"]), ({"by_form": {"3": 1}}, {"by_form": {}}))

    def test_a_later_breach_in_the_round_says_nothing(self):
        f = FX["002"]
        d2 = dict(copy.deepcopy(f["decision"]), id=51)
        allies = {"allies": {"M4": 9.1}, "allies_within": {}, "within": 3}
        c, ad = self.core([f["decision"], d2], f["units"], replies={"rule_facts": allies}, rules=["M2 no lone charge"])
        self.assertEqual(len(reminders(c.act(["charge E1"]))), 1)
        c.wait_for_turn(1.0)
        out = c.act(["1"])
        self.assertEqual([a[0] for a in ad.answers], [50, 51])
        self.assertEqual(reminders(out), [], "once per rule per round")
        self.assertEqual(plan_rows(self.trail, "rule_again"), [])
        self.assert_reminded(1, 3)

    def test_no_rule_written_sends_as_before_with_no_query(self):
        f = FX["002"]
        c, ad = self.core([f["decision"]], f["units"])
        c.plan_cmd("game\n" + WIN)
        c.act(["charge E1"])
        self.assertEqual(ad.answers, [(50, "1", None)])
        self.assertNotIn("rule_facts", [op for op, _ in ad.queries])

    def test_a_toward_reply_form_4_needs_a_real_kill_figure(self):
        # S296: the recorded landing's kill figure was 0% (a trivial threat): no reminder; at 40% one
        f = FX["111"]
        c, ad = self.core([menu(60, unit="M2")], f["units"], replies={"toward": f["toward"]},
                          rules=["carriers out of reach of E2"])  # fmt: skip
        out = c.act(["move toward -12.5,7"])
        self.assertEqual(len(ad.answers), 1)
        self.assertEqual(reminders(out), [])
        self.trail.clear()
        tw = dict(copy.deepcopy(f["toward"]), kill_now=40)
        c, ad = self.core(
            [menu(60, unit="M2")], f["units"], replies={"toward": tw}, rules=["carriers out of reach of E2"]
        )
        out = c.act(["move toward -12.5,7"])
        self.assertEqual(len(ad.answers), 1)
        self.assertIn("can attack it: kill 40% this round (exposed: E2; only with a card: E4, E6, E3)", out)
        self.assert_reminded(1, 4)

    def test_a_bang_changes_nothing_form_6(self):
        f = FX["038"]["r1"]
        allies = {"allies": {"M1": 2.4, "M2": 11.8}, "allies_within": {"M1": 2.4}, "within": 6}
        c, ad = self.core(
            [menu(61, unit="M3")],
            f["units"],
            replies={"toward": f["toward"], "rule_facts": allies},
            rules=['Seeker within 6" of Tragedy of Greed'],
        )
        out = c.act(["move toward 7.5,16!"])
        self.assertEqual(len(ad.answers), 1)
        self.assertIn('would land 11.8" from the nearest Tragedy of Greed (M2) (rule: 6")', out)
        self.assert_reminded(1, 6)

    def test_hazard_check_a_typed_move_form_4_any(self):
        f = FX["038"]["r2"]
        q = {"valid": True, "x": -2, "z": 13.5, "exposed": f["toward"]["exposed"], "exposure": f["toward"]["exposure"],
             "kill_now": 50}  # fmt: skip
        c, ad = self.core(
            [menu(62, unit="M3")], f["units"], replies={"check_move": q}, rules=["Seeker out of reach of any"]
        )
        out = c.act(["move -2,13.5"])
        self.assertEqual(len(ad.answers), 1)
        self.assertIn('(plan rule 1 "Seeker out of reach of any": M3 ', out)
        self.assertIn("(exposed: E1, E4; only with a card: E2)", out)
        self.assert_reminded(1, 4)

    def test_place_check_form_4_on_a_typed_point(self):
        opts = [{"code": "1", "label": "place Griza, Lingering Wound", "kind": "place", "x": 3.0, "z": 4.0}]
        pr = prompt(63, "deploy_place", opts)
        pr["staged"] = [{"idx": 1, "card": "Griza, Lingering Wound"}]
        pr["staged_idx"] = 1
        cp = {"facts": ["E5 can attack it before it acts"], "exposed": ["E5"], "kill_now": 35}
        c, ad = self.core([pr], replies={"check_place": cp}, rules=["Seeker out of reach of any"])
        out = c.act(["place 2.5,-1.7"])
        self.assertEqual(ad.answers[0][2], {"staged_idx": 1, "position": [2.5, -1.7]})
        self.assertIn("can attack it: kill 35% before it acts (exposed: E5)", out)
        self.assert_reminded(1, 4)

    def test_match_a_stage_form_1(self):
        f = FX["075"]
        # S303: the recorded R1 stage moved to R3 (before R3 a rule that names no round says nothing on a stage)
        c, ad = self.core([dict(f["decisions"][1], round=3)], [], me={"echo": 5}, rules=["keep 3 echo"], rnd=3)
        out = c.act(["stage Warden's Lancer"])
        self.assertEqual(len(ad.answers), 1)
        self.assertIn('(plan rule 1 "keep 3 echo": this step leaves you 0 echo (stage Warden\'s Lancer, 5; echo 5', out)
        self.assert_reminded(1, 1)

    def test_match_a_payment_with_health_form_2(self):
        f = FX["048"]
        d = f["decisions"][-1]
        c, ad = self.core([d], f["units"], rules=["Seeker hp >= 3"], rnd=3)
        out = c.act(["1"])
        self.assertEqual(len(ad.answers), 1)
        self.assertIn("to 2 hp (5 -> 2)", out)
        self.assert_reminded(1, 2)

    def test_the_setup_plan_bid_makes_no_rule(self):
        # S313 (why6: 24 of 24 plan seats bid under a cap written before their hand existed): no rule 0
        f = FX["bid"]
        setup = "setup\nbid: max 2 keep the echo\ncorner: win -> initiative; lose -> either\nr1: one unit to husk_1"
        sb = dict(copy.deepcopy(f["decision"]), type="setup_bid", round=1)
        c, ad = self.core([sb], setup=setup, rnd=1)
        out = c.act(["bid Brighthold Custodian"])
        self.assertEqual(len(ad.answers), 1)
        self.assertNotIn("plan rule", out)
        self.assertEqual(plan_rows(self.trail, "rule_nudge"), [])

    def test_match_a_bid_form_8_from_a_game_rule(self):
        f = FX["bid"]
        c, ad = self.core([copy.deepcopy(f["decision"])], rules=["bid at most 2"])
        out = c.act(["bid Brighthold Custodian"])
        self.assertEqual(len(ad.answers), 1)
        self.assertIn(
            '(plan rule 1 "bid at most 2": this bid is Brighthold Custodian (5); your plan: at most 2; sent)', out
        )
        self.assert_reminded(1, 8)

    @mock.patch.object(R, "RETIRED_FORMS", frozenset())  # S318: focus is retired; its check is turned back on here
    def test_focus_form_7_on_the_recorded_activation(self):
        # judged at the step that ends M5's activation (its second 'move toward M6' spends the last AP)
        f = FX["062"]
        units = f["m1_end"]["units"]
        me = {"best_shots": {"shots": f["m5"]["best_shots"]}}
        opts = TestFixRoundRules.FOCUS_OPTS
        m = [dict(menu(119 + k, unit="M5", ap=a, opts=copy.deepcopy(opts)), round=5) for k, a in enumerate((2, 1))]
        reply = {"x": -3.0, "z": -6.9, "moved": 0.8, "gain": 0.8, "left": 0}
        c, ad = self.core([f["m5"]["select"], *m], units, me=me, replies={"toward": reply}, rules=["focus Polinore"],
                          rnd=5)  # fmt: skip
        out = c.act(f["m5"]["plan"])
        self.assertEqual([a[0] for a in ad.answers], [118, 119, 120], "every step goes")
        self.assertIn('(plan rule 1 "focus Polinore": M5 ', out)
        self.assertIn("and 'move toward M6' spends its last AP without that; sent)", out)
        self.assert_reminded(1, 7)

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
    """A deploy_select of the recorded shape (FX['075']): stage options with '...; cost N' texts. S303: at R3 (a
    keep-echo rule that names no round says nothing on a stage before R3; these tests are about the reminder)."""
    return {"id": i, "status": "decision", "seat": "player1", "type": "deploy_select", "round": 3,
            "info": "Units in hand: ...", "options": opts}  # fmt: skip


LONDRIEL = {"card": "Londriel, Spellwarden", "code": "1", "kind": "answer", "label": "stage Londriel, Spellwarden",
            "text": "hp16 spd6 rng8 def12; cost 10"}  # fmt: skip
LANCER = {"card": "Warden's Lancer", "code": "2", "kind": "answer", "label": "stage Warden's Lancer",
          "text": "hp10 spd8 rng0 def13 acc2 pow h3/g2/c5 [skills: Riposte, Spell Strike]; cost 5"}  # fmt: skip
DONE = {"code": "3", "kind": "answer", "label": "done staging"}


class TestFixRoundRules(EnvCase):
    """The fix round of 2026-12-25 (review rules / lua), as S296 keeps it: the gate runs once per step about to be
    sent, the kinds of attack, form 7 at the activation's end, no_next_round, the rule's own subject, the route
    taken, reminders keyed on rules. S296: a breach is a reminder line and the step is sent; the tests that pinned
    a stop and its resend now pin the step going at once with one reminder."""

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
        self.assertEqual(reminders(out), [])
        self.assertEqual(plan_rows(self.trail, "rule_nudge"), [])
        self.assertEqual(c._act_spent, 15)

    def test_the_reminder_at_a_new_prompt_names_its_step(self):
        c, ad = self.stages(11, ["keep 1 echo"])
        out = c.act(["stage Londriel, Spellwarden", "stage Warden's Lancer"])
        self.assertEqual([a[0] for a in ad.answers], [17, 18])
        self.assertEqual(
            reminders(out),
            ['(plan rule 1 "keep 1 echo": this step leaves you -4 echo (stage Warden\'s Lancer, 5; echo 1 now); sent)'],
        )
        self.assertEqual([r["step_no"] for r in plan_rows(self.trail, "rule_nudge")], [2])

    def test_one_row_per_rule_per_round_over_two_breaches(self):
        c, ad = self.stages(11, ["keep 3 echo"])
        out = c.act(["stage Londriel, Spellwarden", "stage Warden's Lancer"])
        self.assertEqual([a[0] for a in ad.answers], [17, 18])
        self.assertEqual(len(reminders(out)), 1)
        self.assertEqual([r["step"] for r in plan_rows(self.trail, "rule_nudge")], ["stage Londriel, Spellwarden"])

    def test_two_rules_of_the_same_text_make_one_reminder(self):
        c, ad = self.stages(11, ["keep 3 echo", "keep 3 echo"])
        out = c.act(["stage Londriel, Spellwarden"])
        self.assertEqual(len(ad.answers), 1)
        self.assertEqual(len(reminders(out)), 1)
        self.assertEqual(len(plan_rows(self.trail, "rule_nudge")), 1)
        s = c.summary()["game_plan"]
        self.assertEqual((s["nudges"], s["overrides"]), ({"by_form": {"1": 1}}, {"by_form": {}}))

    def toward(self, reply: dict, rules: list, more=None) -> tuple[Core, Fake]:
        v_units = copy.deepcopy(VIEW["units"])
        c, ad = self.core(
            [menu(60, ap=2), menu(61, ap=1), menu(62, ap=0)], v_units, replies={"toward": reply, **(more or {})},
            rules=rules, rnd=3,
        )  # fmt: skip
        return c, ad

    def test_a_rule_does_not_stop_move_toward_all(self):
        reply = {
            "x": 2.0, "z": 2.0, "moved": 1.5, "gain": 1.5, "left": 3.0, "exposed": ["E1"], "kill_now": 80,
            "legs": [{"x": 2.0, "z": 2.0, "moved": 1.5, "left": 3.0}, {"x": 3.0, "z": 3.0, "moved": 1.5, "left": 1.5}],
        }  # fmt: skip
        c, ad = self.toward(reply, ["M1 out of reach of any"], {"check_move": {"valid": True, "x": 3.0, "z": 3.0}})
        out = c.act(["move toward 5,5 all"])
        self.assertNotIn("STOPPED", out)
        self.assertEqual([a[0] for a in ad.answers], [60, 61], "both legs go")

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

    def test_a_landing_stop_speaks_alone_and_the_bang_resend_is_judged(self):
        reply = {
            "x": 2.0, "z": 2.0, "moved": 3, "gain": 3, "left": 3.0, "exposed": ["E1"], "kill_now": 70,
            "denier_stop": "M1 is the last unit denying husk_2 (+10 to the enemy at the End Phase)",
        }  # fmt: skip
        c, ad = self.toward(reply, ["M1 out of reach of any"])
        first = c.act(["move toward 5,5"])
        self.assertIn("this step would land at (2,2): M1 is the last unit denying", first)
        self.assertEqual(reminders(first), [], "the landing's stop speaks alone")
        self.assertEqual(plan_rows(self.trail, "rule_nudge"), [])
        out = c.act(["move toward 5,5!"])
        self.assertEqual(len(ad.answers), 1)
        self.assertEqual(len(reminders(out)), 1)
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
        self.assertEqual(reminders(out), [])
        self.assertEqual([a[0] for a in ad.answers], [60, 61])
        out, ad = self.lone(0)
        self.assertIn('(plan rule 1 "all no lone charge": M2 (Archer) would land at (8,8)', out, "melee: reminded")
        self.assertEqual([a[0] for a in ad.answers], [60, 61])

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

    @mock.patch.object(R, "RETIRED_FORMS", frozenset())  # S318: focus is retired; its check is turned back on here
    def test_form_7_is_not_judged_at_the_activation_start(self):
        c, ad = self.focus(self.FOCUS_OPTS)
        out = c.act(["activate M5", "move toward E2"])
        self.assertEqual(reminders(out), [])
        self.assertEqual([a[0] for a in ad.answers], [118, 119])

    @mock.patch.object(R, "RETIRED_FORMS", frozenset())  # S318: focus is retired; its check is turned back on here
    def test_form_7_reminds_at_the_step_that_spends_the_last_ap(self):
        c, ad = self.focus(self.FOCUS_OPTS)
        c.act(["activate M5", "move toward M6"])
        self.assertEqual([a[0] for a in ad.answers], [118, 119])
        out = c.act(["move toward M6"])
        self.assertEqual(len(ad.answers), 3, out)
        self.assertIn('(plan rule 1 "focus Polinore": M5 can attack ', out)
        self.assertIn("and 'move toward M6' spends its last AP without that; sent)", out)

    @mock.patch.object(R, "RETIRED_FORMS", frozenset())  # S318: focus is retired; its check is turned back on here
    def test_form_7_a_bare_code_on_another_enemy_and_not_after_the_target(self):
        c, ad = self.focus(self.FOCUS_OPTS)
        c.act(["activate M5"])
        out = c.act(["3"])
        self.assertEqual([a[0] for a in ad.answers], [118, 119])
        self.assertIn('(plan rule 1 "focus Polinore": M5 can attack ', out)
        self.assertIn("instead", out)
        self.trail.clear()
        c2, ad2 = self.focus(self.FOCUS_OPTS)
        out = c2.act(["activate M5", "attack E2", "attack E3"])
        self.assertEqual(reminders(out), [])
        self.assertEqual([a[0] for a in ad2.answers], [118, 119, 120])

    @mock.patch.object(R, "RETIRED_FORMS", frozenset())  # S318: focus is retired; its check is turned back on here
    def test_form_7_an_end_after_the_target_was_attacked_says_nothing(self):
        c, ad = self.focus(self.FOCUS_OPTS, ap=(2, 1))
        out = c.act(["activate M5", "attack E2", "end"])
        self.assertEqual(reminders(out), [])
        self.assertEqual([a[0] for a in ad.answers], [118, 119, 120])
        c2, ad2 = self.focus(self.FOCUS_OPTS, ap=(2, 1))
        out = c2.act(["activate M5", "end"])
        self.assertIn("and 'end' ends it without that; sent)", out)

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

    @mock.patch.object(R, "RETIRED_FORMS", frozenset())  # S318: focus is retired; its check is turned back on here
    def test_a_reminded_step_keeps_its_own_event_lines(self):
        c, ad = self.last_ap()
        out = c.act(["cast Fireball"])
        self.assertEqual(len(ad.answers), 3)
        self.assertEqual(len(reminders(out)), 1)
        self.assertEqual(out.count("(note: Fireball: a test note)"), 1, out)

    @mock.patch.object(R, "RETIRED_FORMS", frozenset())  # S318: focus is retired; its check is turned back on here
    def test_a_reminded_runefold_is_sent(self):
        c, ad = self.last_ap()
        out = c.act(["runefold Liastrum Discharge"])
        self.assertEqual(len(reminders(out)), 1)
        self.assertEqual(len(ad.answers), 3)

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
        self.assertIn('(plan rule 1 "M2 risk below 50%": M2 ', out)
        self.assertIn("kill 60% next round", out)
        self.trail.clear()
        out, _ad = self.risk({"kill_now": 10, "kill_next": 60, "no_next_round": 12})
        self.assertNotIn("(plan rule 1 ", out)

    def test_form_5_missing_figures_say_nothing(self):
        out, _ad = self.risk({})
        self.assertNotIn("(plan rule 1 ", out)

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
        self.assertEqual(reminders(out), [])
        self.assertEqual(len(ad.answers), 1)
        c2, ad2 = self.core(
            [menu(60, ap=2)], replies={"check_move": dict(q, around=None)}, rules=["M1 hp at least 5"], rnd=3
        )
        out = c2.act(["move 3,3!"])
        self.assertIn("takes M1 (Knight) to 3 hp (6 -> 3)", out, "the straight path: reminded")

    def test_a_new_rule_in_a_spent_rule_s_place_reminds_once_of_its_own(self):
        c, ad = self.stages(11, ["keep 3 echo"])
        c.act(["stage Londriel, Spellwarden"])
        self.assertEqual(len(plan_rows(self.trail, "rule_nudge")), 1)
        self.assertIn("plan amended", c.plan_cmd("rule 1: keep 9 echo"))
        out = c.act(["stage Warden's Lancer"])
        self.assertIn('(plan rule 1 "keep 9 echo"', out, "a new rule: its own reminder")
        rows = plan_rows(self.trail, "rule_nudge")
        self.assertEqual([(r["n"], r["text"]) for r in rows], [(1, "keep 3 echo"), (1, "keep 9 echo")])

    def test_the_not_needed_look_ahead_spends_no_reminder(self):
        # fix round 2 (verify #2a): the probe of the step after a not-needed one is matching only
        sw = dict(prompt(1, "swift_reaction", [{"code": "1", "label": "decline", "kind": "decline"},
                  {"code": "2", "label": "cast Ward", "kind": "swift", "card": "Ward"}]), round=1)  # fmt: skip
        c, ad = self.core([sw, stage_dec(2, [LONDRIEL, LANCER, DONE])], [], me={"echo": 11}, rules=["keep 3 echo"])
        c.wait_for_turn(1.0)
        out = c.act(["decline", "do not distract", "stage Londriel, Spellwarden"])
        self.assertIn("step 2 'do not distract' not needed: distract did not open", out)
        self.assertEqual(len(ad.answers), 2)
        self.assertEqual(len(reminders(out)), 1)
        self.assertEqual(len(plan_rows(self.trail, "rule_nudge")), 1)

    def test_the_paused_plan_s_resume_check_spends_no_reminder(self):
        # fix round 2 (verify #2b): the resume check matches the paused plan's next step only; the resumed act judges it
        from test_live_g3 import SlowGame

        v = dict(copy.deepcopy(VIEW), round=3, units=[])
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
        self.assertIn('(plan rule 1 "keep 3 echo"', out)
        self.assertEqual([a[0] for a in ad.answers], [11, 12], out)
        self.assertEqual(len(plan_rows(self.trail, "rule_nudge")), 1)


class TestActPlanSteps(EnvCase):
    """The act's leading plan forms on a scripted adapter. S296: no round check waits for an answer, no act is
    stopped by the plan, and a refused plan step never drops the act's game steps (before S296 these tests pinned the
    round check's one stop, the implicit keep and the dropped act)."""

    def checked(self) -> tuple[Core, Fake]:
        d1 = dict(menu(1), round=1)
        c, ad = self.core([d1], rnd=1)
        c.plan_cmd("game\n" + WIN + "\nrule: keep 1 echo")
        ad.view_data = dict(copy.deepcopy(VIEW), round=2)
        ad.queue = [dict(menu(2), round=2), dict(menu(3), round=2), dict(menu(4), round=3), menu(99)]
        text = c.wait_for_turn(1.0)
        self.assertNotIn(G.CHECK_HEAD, text, "nothing big changed: no block, nothing to answer")
        return c, ad

    def test_an_act_at_r2_goes_at_once(self):
        c, ad = self.checked()
        out = c.act(["4"])
        self.assertEqual(len(ad.answers), 1, out)
        self.assertNotIn("GAME PLAN", out)
        self.assertEqual(plan_rows(self.trail, "keep") + plan_rows(self.trail, "check_stop"), [])

    def test_plan_keep_first_in_the_act_is_a_no_op(self):
        c, ad = self.checked()
        out = c.act(["plan keep", "4"])
        self.assertTrue(out.startswith(G.NO_CHECK_KEEP + "\n"), out[:200])
        self.assertEqual(len(ad.answers), 1)
        self.assertEqual(plan_rows(self.trail, "keep"), [])
        self.assertEqual(c.plan_cmd("keep"), G.NO_CHECK_KEEP)

    def test_an_amend_alone_sends_nothing_and_the_next_act_goes(self):
        c, ad = self.checked()
        out = c.act(["plan amend win: claims on husk_1 and husk_2 for 40 by R7"])
        self.assertEqual(out, "plan amended: v2 (win)")
        self.assertEqual(ad.answers, [])
        c.act(["4"])
        self.assertEqual(len(ad.answers), 1)

    def test_a_refused_plan_step_still_sends_the_game_steps(self):
        c, ad = self.checked()
        out = c.act(["plan amend targets: the archers", "4"])
        self.assertIn("plan amend: REFUSED, nothing changed: targets: ", out)
        self.assertIn("\n" + G.PLAN_STEP_REFUSED + "\n", out)
        self.assertEqual(len(ad.answers), 1, "the game step went")

    def test_plan_help_and_an_unknown_plan_step_in_an_act(self):
        c, ad = self.checked()
        out = c.act(["plan help", "4"])
        self.assertTrue(out.startswith("plan help: not an act step"), out)
        self.assertNotIn("| plan help", out)
        self.assertIn(G.PLAN_STEP_REFUSED, out)
        self.assertEqual(len(ad.answers), 1)
        out = c.act(["plan frobnicate", "4"])
        self.assertIn("plan: no such act step (an act's plan steps: plan setup ... | plan game ... | plan amend", out)
        self.assertNotIn("plan help", out)
        self.assertEqual(len(ad.answers), 2)

    def test_the_change_limit_refuses_the_change_and_the_act_goes(self):
        c, ad = self.checked()
        for k in range(3):
            self.assertIn("plan amended", c.plan_cmd(f"rule {k + 2}: keep {k + 1} echo"))
        out = c.act(["plan amend win: claims on husk_1 for 42 by R7", "4"])
        self.assertIn("3 changes this round already; the plan is kept as v4", out)
        self.assertEqual(len(ad.answers), 1, "the act's game step went")
        self.assertEqual(plan_rows(self.trail, "keep"), [])

    def test_a_new_game_plan_is_stored(self):
        c, ad = self.checked()
        self.assertIn("stored as v2", c.plan_cmd("game\nwin: claims on husk_1 and a kill, 45 by R7"))
        c.act(["4"])
        self.assertEqual(len(ad.answers), 1)

    def test_the_plan_text_names_the_rules(self):
        c, _ad = self.checked()
        self.assertIn("rule 1: keep 1 echo", c.plan.text())
        self.assertEqual(plan_rows(self.trail, "check_shown"), [])


class TestRestartInSetup(EnvCase):
    """A Core made with nothing carried in R1 setup or deploy shows the start line; since S296 no first act is
    stopped, at the seat's first decision or later."""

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

    def test_the_start_line_and_no_stop(self):
        for ty, phase, line in (
            ("turn:placement:terrain_3", "setup", G.SETUP_START_LINE),
            ("turn:placement:terrain_1", "setup", G.SETUP_START_LINE),
            ("turn:placement:terrain_2", "setup", G.SETUP_START_LINE),
            ("deploy_select", "deploy", G.GAME_START_LINE),
        ):
            with self.subTest(ty=ty):
                c, ad, first = self.fresh(ty, phase)
                self.assertIn(line, first)
                c.act(["1"])
                self.assertEqual(len(ad.answers), 1)
        self.assertEqual(plan_rows(self.trail, "first_act_stop"), [])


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
                if seat == "player1":
                    # S296: the start lines invite a plan; nothing waits for one (no first-act stop, no check stop)
                    if G.SETUP_START_LINE in r and "setup_write" not in ev:
                        ev["setup_write"] = cls.call(seat, "plan", {"args": cls.SETUP})
                    if G.GAME_START_LINE in r and "game_write" not in ev:
                        ev["game_at"] = (d.get("type"), d.get("round"))
                        ev["game_write"] = cls.call(seat, "plan", {"args": cls.GAME})
                if seat == "player1" and rnd == 3 and "r3_keep" not in ev:
                    out = cls.call(seat, "act", {"plan": ["plan keep", code]})
                    ev["r3_keep"] = out
                else:
                    out = cls.call(seat, "act", {"plan": [code]})
                if seat == "player1" and rnd == 2 and "r2_act" not in ev:
                    ev["r2_act"] = out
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

    def test_1_the_setup_plan_start_line_and_no_stop(self):
        first = next(o for o in self.p1_texts() if "DECISION #1" in o)
        self.assertIn("DECISION #1 turn:placement:terrain_1", first)
        self.assertTrue(first.endswith(G.SETUP_START_LINE), first[-300:])
        self.assertIn("plan setup: stored as v1", self.rec["events"]["setup_write"])
        stopped = [o for o in self.p1_texts() if o.startswith(G.START_PREFIX) and "nothing was sent" in o]
        self.assertEqual(stopped, [], "S296: no act is stopped by the plan")

    def test_2_the_game_plan_at_the_first_r1_deploy_decision(self):
        self.assertEqual(self.rec["events"]["game_at"][1], 1)
        self.assertIn(self.rec["events"]["game_at"][0], G.GAME_DECISIONS)
        self.assertIn("plan game: stored as v2", self.rec["events"]["game_write"])
        self.assertEqual(sum(G.GAME_START_LINE in o for o in self.p1_texts()), 1)

    def test_3_the_plan_shown_again_never_stops_an_act(self):
        by_round: dict = {}
        for o in self.p1_texts():
            for m in re.finditer(r"(?m)^" + re.escape(G.CHECK_HEAD) + r"R(\d+)", o):
                by_round[int(m.group(1))] = by_round.get(int(m.group(1)), 0) + 1
        self.assertTrue(all(n == 1 for n in by_round.values()), by_round)
        self.assertTrue(all(r >= 2 for r in by_round), by_round)
        self.assertTrue(set(by_round) & {2, 3}, "a big change or two full rounds by R3")
        self.assertNotIn("GAME PLAN CHECK:", self.rec["events"]["r2_act"])

    def test_4_a_re_paired_core_carries_the_plan(self):
        new = self.ss["player1"].core
        self.assertIsNot(new.plan, self.rec["old_plan"])
        self.assertIsInstance(new.plan, G.PlanBook)
        self.assertEqual(new.plan.game.fields["carrier"], "none")
        self.assertEqual(new.plan.keeps, {"explicit": 0, "implicit": 0})
        self.assertTrue(new.sheet_said)
        self.assertEqual(sum(C.SHEET_HEAD in o for o in self.p1_texts()), 1, "the sheet once, the re-pair too")

    def test_5_plan_keep_and_a_real_step_at_r3(self):
        out = self.rec["events"]["r3_keep"]
        self.assertTrue(out.startswith(G.NO_CHECK_KEEP + "\nstep 1 "), out[:200])
        s = self.ss["player1"].core.summary()["game_plan"]
        self.assertEqual(s["keeps"], {"explicit": 0, "implicit": 0})
        self.assertEqual((s["setup_at"]["round"], s["game_at"]["round"], s["versions"]), (1, 1, 2))
        self.assertFalse(s["first_act_stopped"])

    def test_6_the_trail(self):
        p = Path(self.game.dir) / "agent_trail_player1.jsonl"
        rows = [json.loads(ln) for ln in p.read_text(encoding="utf-8").splitlines()]
        evs = [r["args"]["event"] for r in rows if r.get("kind") == "plan" and (r.get("args") or {}).get("event")]
        for e in ("start", "setup_write", "game_write", "check_shown"):
            self.assertIn(e, evs)
        for e in ("first_act_stop", "check_stop", "keep", "rule_override", "rule_again"):
            self.assertNotIn(e, evs)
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

    def test_8_one_reminder_per_rule_per_round_and_the_control_seat_s_combos(self):
        # fix round (review rules #2, lifecycle #1, drift #2)
        p = Path(self.game.dir) / "agent_trail_player1.jsonl"
        rows = [json.loads(ln) for ln in p.read_text(encoding="utf-8").splitlines()]
        evs = [r["args"] for r in rows if r.get("kind") == "plan" and (r.get("args") or {}).get("event")]
        nudges = [(a["round"], a.get("text")) for a in evs if a["event"] == "rule_nudge"]
        self.assertEqual(len(nudges), len(set(nudges)), "one reminder per rule per round")
        self.assertTrue(all(a.get("advisory") is True for a in evs if a["event"] == "rule_nudge"))
        self.assertEqual([a for a in evs if a["event"] in ("rule_override", "keep")], [])
        self.assertLessEqual(sum(1 for a in evs if a["event"] == "check_shown"), 2)
        p2 = self.ss["player2"].core
        self.assertFalse(p2.lookups)
        self.assertEqual(p2.helper("combos"), p2._old_helper("combos"), "the control seat's bare combos as before")
        self.assertNotEqual(p2.helper("combos"), p2.helper("combos", "sheet"))


if __name__ == "__main__":
    unittest.main()
