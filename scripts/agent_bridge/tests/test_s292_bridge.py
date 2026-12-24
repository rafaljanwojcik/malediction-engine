"""S292 (G.md G56): bridge.lua AB.standard_deck matched the box name, not the Seeker card, so the standard Morrida
("Countess Morrida" box, Seeker card "Countess Morrida Umberland") and Liena ("Liena, Who Dreams" box, Seeker card
Kar-Mamok) lists read "imported, hidden". A real console game (no port) per pairing.

    python -m unittest scripts.agent_bridge.tests.test_s292_bridge
"""

from __future__ import annotations

import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from adapter import ConsoleAdapter  # noqa: E402


def enemy_deck(p1: str, p2: str) -> dict:
    ad = ConsoleAdapter(p1=p1, p2=p2, seed=1)
    ad.start()
    try:
        ad.decision(30)
        return ad.query("deck", name="enemy")
    finally:
        ad.stop()


class TestStandardListsOfMorridaAndLiena(unittest.TestCase):
    def test_liena_seen_from_morrida(self):
        q = enemy_deck("morrida:hard", "liena:hard")
        self.assertTrue(q.get("standard"), q)
        self.assertEqual(q.get("seeker"), "Kar-Mamok")
        self.assertIn("printed 30-card standard list", q.get("text", ""))

    def test_morrida_seen_from_liena(self):
        q = enemy_deck("liena:hard", "morrida:hard")
        self.assertTrue(q.get("standard"), q)
        self.assertEqual(q.get("seeker"), "Countess Morrida Umberland")


if __name__ == "__main__":
    unittest.main()
