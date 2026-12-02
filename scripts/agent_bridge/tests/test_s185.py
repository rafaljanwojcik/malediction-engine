"""S185: a step whose checked path still takes Hazardous damage stops BEFORE it is sent (the engine walks round
Hazardous terrain whenever a route within the move fits, so the Lua move check's `hazard` is the walked route's).
Fix round: the cause is said as it is (the landing or the way there); the stop is a danger stop, once per unit per
round, and the warning line comes every time."""

from __future__ import annotations

import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
sys.path.insert(0, str(Path(__file__).resolve().parent))
from core import Core  # noqa: E402
from test_core import Fake, menu  # noqa: E402

SENT = {"action": "move", "destination": [5.0, 1.1, 5.0]}


class HazardStepStops(unittest.TestCase):
    def test_a_non_lethal_crossing_stops_before_it_is_sent_and_bang_sends_it(self):
        ad = Fake([menu(1), menu(2, ap=1)])
        ad.query_reply["check_move"] = {"valid": True, "hazard": 3, "hp": 9}
        core = Core(ad)
        core.wait_for_turn(1)
        out = core.act(["move 5,5"])
        self.assertEqual(ad.answers, [], out)
        self.assertIn("takes Hazardous 3 (M1 at 9 hp): no route round it fits this one move", out)
        self.assertIn("nothing was sent", out)
        out = core.act(["move 5,5!"])
        self.assertEqual(ad.answers[0][2], SENT, out)
        self.assertIn("sent as written", out)
        self.assertIn("takes Hazardous 3", out)

    def test_the_stop_is_once_per_unit_per_round_and_the_line_comes_every_time(self):
        ad = Fake([menu(1), menu(2, ap=1), menu(3, ap=0)])
        ad.query_reply["check_move"] = {"valid": True, "hazard": 3, "hp": 9}
        core = Core(ad)
        core.wait_for_turn(1)
        out1 = core.act(["move 5,5"])
        self.assertEqual(ad.answers, [], out1)
        out2 = core.act(["move 5,5"])
        self.assertEqual(ad.answers[0][2], SENT, out2)
        self.assertIn("takes Hazardous 3", out2)
        self.assertIn("stopped once this round already, so sent", out2)

    def test_a_landing_on_the_piece_is_said_as_the_cause(self):
        ad = Fake([menu(1), menu(2, ap=1)])
        ad.query_reply["check_move"] = {"valid": True, "hazard": 3, "hp": 9, "hazard_ends": True}
        core = Core(ad)
        core.wait_for_turn(1)
        out = core.act(["move 5,5!"])
        self.assertEqual(ad.answers[0][2], SENT, out)
        self.assertIn("it ends in Hazardous terrain", out)
        self.assertNotIn("no route round it fits", out)

    def test_a_dry_step_is_sent_without_a_word_of_hazard(self):
        ad = Fake([menu(1), menu(2, ap=1)])
        ad.query_reply["check_move"] = {"valid": True, "hp": 9}
        core = Core(ad)
        core.wait_for_turn(1)
        out = core.act(["move 5,5"])
        self.assertEqual(ad.answers[0][2], SENT, out)
        self.assertNotIn("Hazardous", out)


if __name__ == "__main__":
    unittest.main()
