"""Round 17b: the damage a seat's own side caused is no "the enemy acted against you" (core.py _acted_against, the
two-seat 'end all' read): an own unit's Hazardous move or tick, Decaying, Recoil or own Death Throes (the Lua view's
`self_lost`, scripts/agent_bridge/bridge.lua AB.self_lost_of) is left out; the enemy's damage is still said.

python -m unittest discover -s scripts/agent_bridge/tests -p "test_r17b.py"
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
from test_core import VIEW, Fake, menu  # noqa: E402


def with_units(units):
    v = json.loads(json.dumps(VIEW))
    v["units"] = units
    return v


def unit(uid, hp, self_lost=None, engaged=False):
    u = {"id": uid, "mine": True, "hp": hp, "engaged": engaged}
    if self_lost is not None:
        u["self_lost"] = self_lost
    return u


class TestOwnDamageIsNoEnemyAct(unittest.TestCase):
    def core(self):
        ad = Fake([menu(1)])
        return Core(ad), ad

    def test_own_hazardous_tick_alone_is_no_alarm(self):
        core, ad = self.core()
        ad.view_data = with_units([unit("M2", 10)])
        snap = core._own_snapshot()
        ad.view_data = with_units([unit("M2", 7, self_lost=3)])
        self.assertEqual(core._acted_against(snap), [])

    def test_the_enemy_part_is_still_said(self):
        core, ad = self.core()
        ad.view_data = with_units([unit("M2", 10, self_lost=1)])
        snap = core._own_snapshot()
        # 3 more of its own (a Hazardous move) and 2 from the enemy
        ad.view_data = with_units([unit("M2", 5, self_lost=4)])
        self.assertEqual(core._acted_against(snap), ["M2 took 2 damage"])

    def test_without_the_field_every_loss_is_said_as_before(self):
        core, ad = self.core()
        ad.view_data = with_units([unit("M2", 10)])
        snap = core._own_snapshot()
        ad.view_data = with_units([unit("M2", 7)])
        self.assertEqual(core._acted_against(snap), ["M2 took 3 damage"])

    def test_a_defeat_is_said_whatever_caused_it(self):
        core, ad = self.core()
        ad.view_data = with_units([unit("M2", 3), unit("M3", 5)])
        snap = core._own_snapshot()
        ad.view_data = with_units([unit("M3", 5)])
        self.assertEqual(core._acted_against(snap), ["M2 defeated"])


if __name__ == "__main__":
    unittest.main()
