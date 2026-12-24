"""S292 (EH.md, the mine_games item): the winner's final claims were booked as `other` in the losing seat's ledger (the
game-over decision's events were dropped), and a claim event that reached a seat after the view showing it was
counted in the next interval.

The fixtures (tests/fixtures/mine_s292_<game>_<seat>.json.xz) are the planeval records (me-planstep
scripts/cache/planeval/games/<game>, read for that seat by mine_games.load, trail left out) packed by mine_games.pack.

    python -m unittest scripts.agent_bridge.tests.test_s292_mine
"""

from __future__ import annotations

import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import mine_games as MG  # noqa: E402

FIX = Path(__file__).resolve().parent / "fixtures"


def ledger(name: str) -> dict:
    return MG.ledger(MG.Game(MG.load(FIX / f"mine_s292_{name}.json.xz")))


def other(led: dict) -> list:
    return [(r["round"], r["side"], r["points"]) for r in led["rows"] if r["cause"] == "other"]


class TestFinalClaimsReachTheLoser(unittest.TestCase):
    """005 p2 (+20 R6), 000 p2 (+30 R5), 002 p1 (+10 R3): the game-over decision (status "over") carried the claims."""

    def test_each_loser_reconciles(self):
        for name in ("005_player2", "000_player2", "002_player1"):
            led = ledger(name)
            self.assertEqual(other(led), [], name)
            self.assertTrue(led["reconciles"], name)

    def test_the_claims_are_booked_as_claims(self):
        led = ledger("005_player2")
        claims = [r for r in led["rows"] if r["side"] == "opp" and r["cause"] in ("relic_claim", "husk_reclaim")]
        self.assertGreaterEqual(sum(r["points"] for r in claims if r["round"] == 6), 20)


class TestLateClaimEventBelongsToItsView(unittest.TestCase):
    """012 p2: the view of R3's refresh already showed husk_2 used; its claim event came with the next decision."""

    def test_no_plus_and_minus_other(self):
        led = ledger("012_player2")
        self.assertEqual(other(led), [])
        self.assertTrue(led["reconciles"])


if __name__ == "__main__":
    unittest.main()
