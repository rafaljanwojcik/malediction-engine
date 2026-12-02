"""S176 (game f12, player1): the standing order 'push none' answered a Knockback prompt with push 1". The menu lists
the distances ascending and the "no push" row LAST (agent_view forced_options, round 16 D11), so the old pick
(the first push row for none, the last for max) was push 1" for none and no push for max.

    python -m unittest scripts.agent_bridge.tests.test_s176
"""

from __future__ import annotations

import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
sys.path.insert(0, str(Path(__file__).resolve().parent))
from core import Core  # noqa: E402
from test_core import Fake, menu, prompt  # noqa: E402


def knockback(i):
    return prompt(
        i,
        "knockback_decision",
        [
            {"code": "1", "label": 'push 1"', "kind": "push"},
            {"code": "2", "label": 'push 2-4"', "kind": "push"},
            {"code": "3", "label": 'push 5"', "kind": "push"},
            {"code": "4", "label": "no push", "kind": "push"},
        ],
    )


class TestPushOrders(unittest.TestCase):
    def _answer(self, order):
        ad = Fake([knockback(1), menu(2)])
        core = Core(ad)
        core.orders.set(order)
        core.wait_for_turn(5)
        return ad.answers

    def test_push_none_answers_no_push(self):
        self.assertEqual(self._answer("push none")[0][:2], (1, "4"))

    def test_push_max_answers_the_longest_push(self):
        self.assertEqual(self._answer("push max")[0][:2], (1, "3"))


if __name__ == "__main__":
    unittest.main()
