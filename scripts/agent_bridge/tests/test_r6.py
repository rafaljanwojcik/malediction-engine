"""S178 round 6 (LIVE05): the plan steps that stated a falsehood, mirror or not.

M2 / D135: a 'move toward' step at a spell's ally picker (Liastrum Stride's action_select_spell_target) was sent as a
move destination; the engine's picker read no target in it and cancelled the cast, while the reply said "move to
(x,z)". M2 / D43: the passive-round stop of a later plan step quoted the BEST SHOTS of the view shown before the plan.

    python -m unittest scripts.agent_bridge.tests.test_r6
"""

from __future__ import annotations

import json
import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(Path(__file__).resolve().parent))
from core import Core  # noqa: E402
from test_core import VIEW, Fake, menu, prompt  # noqa: E402

STRIDE_MENU = [
    {"code": "1", "label": "move", "kind": "move", "x": 1.0, "z": 2.0, "ap": 1},
    {"code": "6", "label": "cast Liastrum Stride", "kind": "spell", "card": "Liastrum Stride"},
    {"code": "10", "label": "end activation", "kind": "end"},
]
ALLY_PICK = dict(
    prompt(
        2,
        "action_select_spell_target",
        [
            {"code": "1", "label": "target M1 (Knight)", "kind": "target", "target": "M1"},
            {"code": "2", "label": "cancel", "kind": "cancel"},
        ],
    ),
    unit="M1",
)
TOWARD = {"x": 3.0, "z": 3.0, "moved": 3.0, "left": 2.0}
S1 = {"unit": "M1", "target": "E1", "via": "move", "kind": "melee", "n": 1, "hit": 45, "mean": 1.8, "kill": 0}


def view(**me):
    v = json.loads(json.dumps(VIEW))
    v["me"].update(me)
    v["husks"] = [{"id": "husk_1", "x": 5, "z": 5, "active": True}]
    return v


class TestMoveTowardAtAPicker(unittest.TestCase):
    def core(self):
        ad = Fake([menu(1, opts=STRIDE_MENU), ALLY_PICK, menu(3)])
        ad.view_data = view()
        ad.query_reply = {"toward": dict(TOWARD)}
        c = Core(ad)
        c.wait_for_turn(1)
        return c, ad

    def test_a_move_toward_never_answers_the_ally_picker(self):
        c, ad = self.core()
        out = c.act(["cast Liastrum Stride", "move toward husk_1!", "move toward husk_1!"])
        # catches (D135): the move destination sent to the ally picker (the engine cancels the cast) and the reply
        # saying "move to (3,3)" for a move that never happened
        self.assertEqual([a[0] for a in ad.answers], [1], ad.answers)
        self.assertNotIn("move to (3,3)", out)
        self.assertIn(
            "a action_select_spell_target prompt is open: answer it first ('target M1 (Knight)' | 'cancel')", out
        )  # S313

    def test_move_to_reach_too(self):
        ad = Fake([menu(1, opts=STRIDE_MENU), ALLY_PICK, menu(3)])
        ad.view_data = view()
        ad.query_reply = {"reach_point": dict(TOWARD)}
        c = Core(ad)
        c.wait_for_turn(1)
        c.act(["cast Liastrum Stride", "move to reach E1!"])
        self.assertEqual([a[0] for a in ad.answers], [1], ad.answers)

    def test_a_move_toward_still_answers_a_grant_and_the_menu(self):
        grant = dict(
            prompt(2, "action_granted_move", [{"code": "1", "label": "end granted", "kind": "end_granted"}]),
            unit="M1",
        )
        ad = Fake([menu(1, opts=STRIDE_MENU), grant, menu(3)])
        ad.view_data = view()
        ad.query_reply = {"toward": dict(TOWARD)}
        c = Core(ad)
        c.wait_for_turn(1)
        c.act(["cast Liastrum Stride", "move toward husk_1!"])
        self.assertEqual([a[0] for a in ad.answers], [1, 2], "the grant takes the move")
        self.assertEqual(ad.answers[1][2], {"action": "move", "destination": [3.0, 1.1, 3.0]})


class TestPassiveStopFacts(unittest.TestCase):
    QUIET0 = [
        {"code": "1", "label": "move", "kind": "move", "x": 1.0, "z": 2.0, "ap": 0},
        {"code": "4", "label": "end activation", "kind": "end"},
    ]
    QUIET = [{"code": "4", "label": "end activation", "kind": "end"}]

    def test_a_later_step_never_quotes_the_shots_of_the_view_before_the_plan(self):
        ad = Fake([menu(1, opts=self.QUIET0), menu(2, opts=self.QUIET), menu(99)])
        ad.view_data = view(best_shots={"shots": [S1]})
        c = Core(ad)
        c.wait_for_turn(1)
        out = c.act(["move 1,2", "end"])
        # catches (D43): "attacks are legal: BEST SHOTS: M1 attack E1" stated for decision 2 from decision 1's view
        self.assertNotIn("BEST SHOTS: M1 attack E1", out)
        self.assertEqual([a[0] for a in ad.answers], [1, 2])

    def test_the_first_step_still_stops(self):
        ad = Fake([menu(1, opts=self.QUIET), menu(99)])
        ad.view_data = view(best_shots={"shots": [S1]})
        c = Core(ad)
        c.wait_for_turn(1)
        out = c.act(["end"])
        self.assertIn("no attack by your units this round, and attacks are legal: BEST SHOTS: M1 attack E1", out)
        self.assertEqual(ad.answers, [])

    def test_a_shown_decision_stops_again_after_the_plan(self):
        # the plan's last decision is rendered (its own view's facts): an 'end' there is judged by them
        ad = Fake([menu(1, opts=self.QUIET0), menu(2, opts=self.QUIET), menu(99)])
        ad.view_data = view(best_shots={"shots": [S1]})
        c = Core(ad)
        c.wait_for_turn(1)
        c.act(["move 1,2"])
        out = c.act(["end"])
        self.assertIn("BEST SHOTS: M1 attack E1", out)


if __name__ == "__main__":
    unittest.main()
