"""S181 wording pass (the pilots' notes, LIVE04-LIVE09): answers the agent naturally sends that are unambiguous at the
prompt it was shown are accepted there and only there; texts that said something false or unclear say the fact.
Each test names its item of REPORT_s181.txt.

python -m unittest scripts/agent_bridge/tests/test_s181.py
"""

from __future__ import annotations

import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
sys.path.insert(0, str(Path(__file__).resolve().parent))
from core import STEPS_LINE, Core  # noqa: E402
from test_core import Fake, menu, prompt  # noqa: E402

DEPLOY = [{"code": "1", "label": "I deploy first"}, {"code": "2", "label": "the opponent deploys first"}]
FIRST = [{"code": "1", "label": "I go first"}, {"code": "2", "label": "defer"}]
BID = [{"code": "1", "label": "bid Zap (2)", "card": "Zap"}, {"code": "2", "label": "pass"}]


def at(dec, *more, **replies):
    ad = Fake([dec, *more])
    ad.query_reply.update(replies)
    c = Core(ad)
    c.wait_for_turn(1)
    return c, ad


class TestI1GoFirstAtDeployOrder(unittest.TestCase):
    """Item 1 (LIVE08 pilot: 'I go first' at deploy_order refused): at the deploy-order prompt the agent was SHOWN,
    'I go first' / 'go first' can only mean 'I deploy first', and 'defer' only 'the opponent deploys first'."""

    def test_accepted_at_the_shown_deploy_order_prompt(self):
        for step, code in (("I go first", "1"), ("go first", "1"), ("I go first!", "1"), ("defer", "2")):
            c, ad = at(prompt(1, "deploy_order", DEPLOY))
            out = c.act([step])
            self.assertEqual([a[1] for a in ad.answers], [code], (step, out))

    def test_still_refused_at_a_deploy_order_the_plan_reached_unseen(self):
        # the plan was written at the bid: its 'I go first' may mean the first activator (ambiguous): not sent
        bid = prompt(1, "initiative_bid_challenger", BID)
        c, ad = at(bid, prompt(2, "deploy_order", DEPLOY))
        out = c.act(["pass", "I go first"])
        self.assertEqual([a[0] for a in ad.answers], [1], out)
        self.assertIn("answers the first-activator prompt", out)

    def test_the_first_activator_prompt_is_unchanged(self):
        c, ad = at(prompt(1, "action_first_activator", FIRST))
        c.act(["I go first"])
        self.assertEqual(ad.answers[0][1], "1")
        c, ad = at(prompt(1, "action_first_activator", FIRST))
        c.act(["defer"])
        self.assertEqual(ad.answers[0][1], "2")

    def test_i_go_first_at_another_prompt_is_still_refused(self):
        c, ad = at(prompt(1, "deploy_select", [{"code": "1", "label": "done staging"}]))
        out = c.act(["I go first"])
        self.assertEqual(ad.answers, [])
        self.assertIn("answers the first-activator prompt", out)


class TestI2AlreadyActive(unittest.TestCase):
    """Item 2 (LIVE07 pilot: "activate M2: already active" read like an error after an auto-activation)."""

    def test_the_line_says_it_is_a_no_op(self):
        c, ad = at(menu(1, unit="M2"), menu(2, unit="M2", ap=1))
        out = c.act(["activate M2", "attack E1"])
        self.assertIn("step 1 'activate M2': M2 is already active (nothing to send; the plan goes on)", out)
        self.assertEqual(ad.answers[0][1], "2")


class TestI5NothingWasSent(unittest.TestCase):
    """Item 5 (LIVE05 D43: "nothing was sent" after an earlier step of the same plan was sent): the stop of a later
    step says that step was not sent."""

    @staticmethod
    def stop_menu(i, ap):
        d = menu(i, ap=ap)
        d["end_stop"] = ["M1 ends in reach of E1, which can defeat it this round"]
        return d

    def test_a_later_step_says_this_step(self):
        c, ad = at(menu(1), self.stop_menu(2, 1))
        out = c.act(["attack E1", "end"])
        self.assertEqual(len(ad.answers), 1)
        self.assertIn("STOPPED at step 2 ('end'): M1 ends in reach of E1", out)
        self.assertIn("(this step was not sent: M1 keeps its AP;", out)
        self.assertNotIn("nothing was sent", out)

    def test_the_first_step_keeps_nothing_was_sent(self):
        c, ad = at(self.stop_menu(1, 2))
        out = c.act(["end"])
        self.assertEqual(ad.answers, [])
        self.assertIn("(nothing was sent: M1 keeps its AP;", out)


class TestI6BridgeErrorIsNoGameFact(unittest.TestCase):
    """Item 6 (LIVE04 L6, checked everywhere): a bridge-side query failure never reads as 'no legal move'."""

    def test_transport_errors(self):
        for err in ("the query failed", "the game is busy", "unknown query", "the TTS mod is not connected"):
            c, ad = at(menu(1), toward={"error": err})
            out = c.act(["move toward husk_1"])
            self.assertEqual(ad.answers, [], err)
            self.assertNotIn("no legal move", out, err)
            self.assertIn(f"the bridge could not work this step out ({err}); nothing was sent", out, err)

    def test_a_game_reason_is_still_the_games(self):
        c, ad = at(menu(1), toward={"error": "M1 cannot move (Rooted)"})
        out = c.act(["move toward husk_1"])
        self.assertIn("no legal move: M1 cannot move (Rooted)", out)


class TestI7MoveTowardALabelWithItsName(unittest.TestCase):
    """Item 7 (LIVE08 pilot: 'move toward E2 (Stitched Corpse)' sent a second time: 'no option named'): the unit's
    own card name (or the menu's distance) in brackets is the same step as 'move toward E2'."""

    TOWARD = {"x": 2.0, "z": 3.0, "moved": 2.0}

    def test_its_own_name_routes(self):
        for step in ("move toward E1 (Raider)", 'move toward E1 (Raider) (2.5" left)', "move toward e1 (raider)!"):
            c, ad = at(menu(1, opts=[{"code": "1", "label": "end activation", "kind": "end"}]), toward=self.TOWARD)
            out = c.act([step])
            tw = [kw for op, kw in ad.queries if op == "toward"]
            self.assertEqual([kw.get("target") for kw in tw][:1], ["E1"], (step, out))
            self.assertEqual(len(ad.answers), 1, (step, out))

    def test_another_units_name_is_refused(self):
        c, ad = at(menu(1, opts=[{"code": "1", "label": "end activation", "kind": "end"}]), toward=self.TOWARD)
        out = c.act(["move toward E1 (Knight)"])
        self.assertEqual(ad.answers, [])
        self.assertIn("E1 is Raider, not Knight", out)

    def test_a_point_is_not_a_unit(self):
        c, ad = at(menu(1, opts=[{"code": "1", "label": "end activation", "kind": "end"}]), toward=self.TOWARD)
        out = c.act(["move toward husk_1 (Raider)"])
        self.assertEqual(ad.answers, [], out)


class TestI4SpentWindowNote(unittest.TestCase):
    """Item 4 (live09: a Resonant Guard window that "prevents nothing" offered four times): the order that answers
    such windows is named at the FIRST decline of a window whose own text says the card prevents nothing."""

    def win(self, i, info):
        d = prompt(
            i,
            "swift_reaction",
            [
                {"code": "1", "label": "cast Resonant Guard (2)", "kind": "swift", "card": "Resonant Guard"},
                {"code": "2", "label": "decline", "kind": "decline"},
            ],
        )
        d["info"] = info
        return d

    def test_first_decline_of_a_spent_window(self):
        info = (
            "window: damage_about_to_be_dealt. Resonant Guard here: X = 0 (no channel or swift card in your discard): it "
            "prevents nothing and gains no echo; the card and its echo are spent"
        )
        c, ad = at(self.win(1, info), menu(2))
        out = c.act(["decline"])
        self.assertIn("you have declined 1 Resonant Guard window by hand this game", out)
        self.assertIn("'orders swift resonant guard never'", out)  # S344 (review12 P10)

    def test_a_window_that_prevents_something_waits_for_the_third(self):
        info = "window: damage_about_to_be_dealt. Resonant Guard here: X = 2 (channel and swift cards in your discard)"
        c, ad = at(self.win(1, info), menu(2))
        out = c.act(["decline"])
        self.assertNotIn("declined", out)


class TestI8ClaimsAtTheEndPhase(unittest.TestCase):
    """Item 8 (pilots: claims read as happening "now", inside the action phase): a claim is made at the end phase."""

    def test_gains(self):
        text = Core._gains_line([], [{"id": "husk_1", "x": 1, "z": 1, "mine": ["M1"]}], {"id": "M1"})
        self.assertIn("claim husk_1 at the end phase as things stand (M1)", text)
        self.assertNotIn("claim husk_1 now", text)

    def test_race(self):
        rc = {"me": {"mastery": 0, "need": 40, "claims": [{"husk": "husk_3", "by": ["M1"]}]}, "opp": {"mastery": 0}}
        text = Core._race_line(rc, {"mastery": 0}, {"mastery": 0}, 40)
        self.assertIn("end-phase claims as things stand (+10 each): husk_3 by M1", text)
        self.assertNotIn("claims now", text)


class TestI9EndIsEndActivation(unittest.TestCase):
    """Item 9 (LIVE07 pilot: 'end' vs the menu's 'end activation'): the STEPS line names both as one step."""

    def test_steps_line(self):
        self.assertIn("'end' (= the menu's 'end activation')", STEPS_LINE)


if __name__ == "__main__":
    unittest.main()
