"""S316 (step 6, third Python pass): the Lua view's new `could` fields printed (E4), and the wider claim-range label
tail (H3c) a move step accepts.

    python -m unittest tests.test_s316_triage6c   (from scripts/agent_bridge)
"""

from __future__ import annotations

import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
sys.path.insert(0, str(Path(__file__).resolve().parent))
from core import Core  # noqa: E402
from test_core import menu  # noqa: E402
from test_s292_lines import core_at  # noqa: E402

COULD = "Dreadful Command (Heartlock), Graft (M3: an ally's 1-AP action, banishing a unit card)"


class TestE4CouldNamed(unittest.TestCase):
    """S314 E4: "no attack is legal" / "no enemy unit attackable" counted no own grant (g014p2: the game-winning
    Dreadful Command attack called impossible). The Lua side now sends what it left out; core.py names it."""

    NONE = {"unit": "M1", "target": "E2", "dist": 7.5, "spd": 4, "moves": 2}

    def test_best_shots_none_names_could(self):
        line = Core._best_shots_line({"none": dict(self.NONE, could=COULD)})
        self.assertIn("no attack is legal", line)
        self.assertTrue(line.endswith(f"; not counted: an attack through {COULD}"), line)

    def test_best_shots_none_without_could_unchanged(self):
        line = Core._best_shots_line({"none": dict(self.NONE)})
        self.assertNotIn("not counted", line)
        self.assertTrue(line.endswith("(speed 4, 2 moves this round)"), line)

    def test_deck_end_none_attackable_names_could(self):
        line = Core._deck_end_line({"attackable": [], "attackable_rest": 3, "attackable_could": COULD}, {}, True)
        self.assertIn(
            f"no enemy unit attackable this round (3 enemy units; not counted: an attack through {COULD})", line
        )

    def test_deck_end_without_could_unchanged(self):
        line = Core._deck_end_line({"attackable": [], "attackable_rest": 3}, {}, True)
        self.assertIn("no enemy unit attackable this round (3 enemy units)", line)
        self.assertNotIn("not counted", line)
        line = Core._deck_end_line({"attackable": [], "attackable_could": COULD}, {}, True)
        self.assertIn(f"no enemy unit attackable this round (not counted: an attack through {COULD})", line)

    def test_could_ignored_when_something_is_attackable(self):
        me = {"attackable": [{"target": "E1", "worth": 5, "by": ["M1"]}], "attackable_could": COULD}
        self.assertNotIn("not counted", Core._deck_end_line(me, {}, True))


class TestH3cStraightLineTail(unittest.TestCase):
    """triage6 H3c: the Lua side may say '(ends X" short of claim range in a straight line)'; a pasted step with that
    tail must still be sent (the old regex refused it: "nothing was sent")."""

    def test_straight_line_tail_accepted(self):
        for tail in ('(ends 8.5" short of claim range in a straight line)', '(ends 0.8" short of claim range)'):
            c, ad = core_at(menu(1), more=[menu(2)], toward={"x": 2.0, "z": 2.0, "moved": 3.0})
            out = c.act([f"move toward husk_3 {tail}"])
            self.assertNotIn("nothing was sent", out, tail)
            self.assertEqual(len(ad.answers), 1, out)

    def test_other_words_still_refused(self):
        c, ad = core_at(menu(1), more=[menu(2)], toward={"x": 2.0, "z": 2.0, "moved": 3.0})
        out = c.act(['move toward husk_3 (ends 8.5" short of claim range by any route)'])
        self.assertIn("nothing was sent", out)
        self.assertEqual(ad.answers, [])


if __name__ == "__main__":
    unittest.main()
