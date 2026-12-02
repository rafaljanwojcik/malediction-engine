"""Round 12d: a mod reconnect (the adapter's `link_epoch` going up) drops core's cached decision and makes the next
view a full one with a one-line notice.

    python -m unittest scripts.agent_bridge.tests.test_r12d
"""

from __future__ import annotations

import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(Path(__file__).resolve().parent))
from core import Core  # noqa: E402
from test_core import Fake, menu  # noqa: E402

NOTE = "RECONNECTED"


def with_epoch(d, epoch):
    d = dict(d)
    if epoch is not None:
        d["link_epoch"] = epoch
    return d


class TestLinkEpoch(unittest.TestCase):
    def core(self, epoch):
        ad = Fake([with_epoch(menu(1), epoch)])
        return Core(ad), ad

    def test_epoch_change_drops_cache_shows_full_view_and_line_once(self):
        c, ad = self.core(1)
        first = c.wait_for_turn(1)
        self.assertNotIn(NOTE, first)
        self.assertIsNotNone(c.cur)
        ad.queue[0] = with_epoch(menu(2), 2)
        ad.views.clear()
        text = c.wait_for_turn(1)
        self.assertEqual(text.count(NOTE), 1)
        self.assertIn("UNITS (M = yours", text)  # the full view
        self.assertTrue(ad.views[-1][1])  # the terrain list is asked for again
        self.assertEqual(c.cur["id"], 2)
        again = c.wait_for_turn(1)
        self.assertNotIn(NOTE, again)
        self.assertNotIn("UNITS (M = yours", again)

    def test_epoch_change_drops_cur_before_the_state_call(self):
        c, ad = self.core(1)
        c.wait_for_turn(1)
        ad.queue[0] = with_epoch(menu(2), 2)
        c._pull(1)
        self.assertIsNone(c.cur)
        self.assertEqual(c.last, {})
        self.assertFalse(c.terrain_shown)

    def test_same_epoch_changes_nothing(self):
        c, ad = self.core(3)
        c.wait_for_turn(1)
        ad.queue[0] = with_epoch(menu(2), 3)
        text = c.wait_for_turn(1)
        self.assertNotIn(NOTE, text)
        self.assertNotIn("UNITS (M = yours", text)

    def test_no_epoch_changes_nothing(self):
        c, ad = self.core(None)
        c.wait_for_turn(1)
        ad.queue[0] = with_epoch(menu(2), None)
        text = c.wait_for_turn(1)
        self.assertNotIn(NOTE, text)
        self.assertNotIn("UNITS (M = yours", text)


if __name__ == "__main__":
    unittest.main()
