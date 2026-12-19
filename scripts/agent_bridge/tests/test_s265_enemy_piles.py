"""S265 (owner's request 2026-12-18): `deck enemy` with the enemy's public piles, and the ENEMY DISCARD view fact.

python -m unittest scripts.agent_bridge.tests.test_s265_enemy_piles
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

# the shape lua/agent_view.lua AB.enemy_deck_list returns (spec/s265_enemy_piles_spec.lua builds it from real state)
PILES = {
    "piles": True,
    "standard": True,
    "seeker": "Polinore, Prime Archivist",
    "cards": [{"card": "Twin Flames", "n": 3, "left": 2, "type": "channel", "cost": 2}],
    "discard": [{"card": "Twin Flames", "n": 1, "type": "channel", "cost": 2}],
    "banished": [],
    "on_table": [],
    "over": [],
    "reuse": [
        {
            "effect": "Runefold Acquisition",
            "pile": "its",
            "from": ["its Legacy Runefold Gauntlet"],
            "does": "plays a basic or elite spell from its own discard (1 extra echo; banished after)",
            "cards": [{"card": "Twin Flames", "n": 1}],
            "n": 1,
        }
    ],
    "text": "THE ENEMY'S DECK (Polinore, Prime Archivist's printed 30-card standard list, public; ...)\n"
    "STILL TO COME 29 (...): 2x Twin Flames (channel, 2)\n"
    "IN ITS DISCARD 1 (these can come back by Runefold Acquisition): 1x Twin Flames\n"
    "BANISHED 0 (gone for good): none\n"
    "DISCARD REUSE: Runefold Acquisition (its Legacy Runefold Gauntlet): plays a basic or elite spell from its own "
    "discard (1 extra echo; banished after); reaches in its discard now: 1x Twin Flames",
}


def view(**opp):
    v = json.loads(json.dumps(VIEW))
    v["opp"] = dict(v["opp"], **opp)
    return v


class TestDeckEnemyPiles(unittest.TestCase):
    def test_the_pile_aware_answer_is_the_lua_text(self):
        ad = Fake([])
        ad.query_reply["deck"] = PILES
        out = Core(ad).state("deck enemy")
        self.assertEqual(out, PILES["text"])
        self.assertEqual(ad.queries[-1], ("deck", {"name": "enemy"}))

    def test_a_custom_deck_answer_is_not_refused(self):
        ad = Fake([])
        ad.query_reply["deck"] = {
            "piles": True,
            "standard": False,
            "cards": [],
            "discard": [],
            "banished": [],
            "reuse": [],
            "text": "THE ENEMY'S DECK: its deck list is unknown (a custom deck); its public zones only\n"
            "IN ITS DISCARD 0: empty",  # S269: no reuse effect of its known: no claim
        }
        out = Core(ad).state("deck enemy")
        self.assertTrue(out.startswith("THE ENEMY'S DECK: its deck list is unknown"), out)
        self.assertNotIn("not available", out)

    def test_the_old_shape_still_renders(self):
        ad = Fake([])
        ad.query_reply["deck"] = {"seeker": "Auric", "cards": [{"card": "Barter", "n": 2}]}
        self.assertTrue(Core(ad).state("deck enemy").startswith("ENEMY DECK LIST (the standard Auric deck"))


class TestEnemyDiscardLine(unittest.TestCase):
    L1 = (
        "ENEMY DISCARD: 2 cards, banished 0; reuse: Runefold Acquisition (its Legacy Runefold Gauntlet) reaches 1 in "
        "its discard: Twin Flames"
    )
    L2 = (
        "ENEMY DISCARD: 3 cards, banished 0; reuse: Runefold Acquisition (its Legacy Runefold Gauntlet) reaches 2 in "
        "its discard: Liastrum Stride, Twin Flames"
    )

    def test_shown_when_it_changes(self):
        ad = Fake([menu(1), menu(2), menu(3), menu(4)])
        ad.view_data = view(discard_reuse=self.L1)
        c = Core(ad)
        first = c.wait_for_turn(1)
        self.assertIn(self.L1, first)
        # the same line: not again
        out = c.act(["move 1,2"])
        self.assertNotIn("ENEMY DISCARD", out)
        # a pile changed: the new line
        ad.view_data = view(discard_reuse=self.L2)
        out2 = c.act(["move 1,2"])
        self.assertIn(self.L2, out2)
        # nothing reachable any more: no line
        ad.view_data = view()
        self.assertNotIn("ENEMY DISCARD", c._render(menu(9), True))

    def test_not_after_the_game(self):
        c = Core(Fake([]))
        v = view(discard_reuse=self.L1)
        v["phase"] = "game_over"
        self.assertNotIn("enemy_discard", c._view_lines(v))


class TestHandbook(unittest.TestCase):
    def test_one_sentence_names_the_piles(self):
        hb = (HERE / "HANDBOOK.md").read_text(encoding="utf-8")
        self.assertIn("still to come", hb)
        self.assertNotIn("not what is left", hb)


if __name__ == "__main__":
    unittest.main()
