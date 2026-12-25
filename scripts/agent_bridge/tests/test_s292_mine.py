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


class TestLegacyRecordsGiveNoneForTheNewMeasures(unittest.TestCase):
    """The S292 fixtures (no trail): the plan measures are None, the old measures as before."""

    def test_none(self):
        for name in ("000_player2", "002_player1", "005_player2", "012_player2"):
            m = MG.mine(FIX / f"mine_s292_{name}.json.xz")
            self.assertIsNone(m["play"]["plan_format"], name)
            for k in MG.PLAN_PLAY_KEYS:
                self.assertIsNone(m["play"][k], (name, k))
                if k in m["scalars"]:
                    self.assertIsNone(m["scalars"][k], (name, k))
            self.assertIsNone(m["setup"]["bid_over_plan_cap"], name)
            self.assertTrue(m["ledger"]["reconciles"], name)


def _005(drop_final: bool = False) -> list:
    """005 (Sigrith on player1, Auric on player2; Red won 63-3 by relic dominance in R6), both seats. `drop_final`:
    player2's record without the game-over decision's events, the shape the recap measured (C §7: the winner's last
    two claims, +20, booked as `other`)."""
    r1 = MG.load(FIX / "mine_s292_005_player1.json.xz")
    r2 = MG.load(FIX / "mine_s292_005_player2.json.xz")
    r2["name"] = r1["name"]  # the older fixture was packed under its fixture name; the game is one folder
    if drop_final:
        r2["entries"] = [
            e
            for e in r2["entries"]
            if not (e[0] == "decision" and isinstance(e[2], dict) and e[2].get("status") == "over")
        ]
    return [MG.mine(r1), MG.mine(r2)]


class TestOpponentTotalsFromTheOtherSeat(unittest.TestCase):
    def test_005_the_missing_20_is_restored(self):
        p1, p2 = _005(drop_final=True)
        self.assertEqual(p2["ledger"]["check"]["opp"]["other"], 20, "the recap's shape")
        self.assertEqual(p2["scalars"]["opp_husk_reclaims"], 0)
        MG.cross_fill([p1, p2])
        self.assertEqual(p2["scalars"]["opp_husk_reclaims"], 20)
        self.assertEqual(p2["scalars"]["opp_husk_reclaims"], p1["scalars"]["me_husk_reclaims"])
        self.assertEqual(p2["opp_own_record"]["opp_husk_reclaims"], 0)
        self.assertEqual(p2["opp_source"], "other seat")

    def test_each_seat_takes_the_others_own_figures(self):
        p1, p2 = _005()
        MG.cross_fill([p1, p2])
        for me, other in ((p1, p2), (p2, p1)):
            for k, src in MG.OPP_FROM_OTHER.items():
                self.assertEqual(me["scalars"][k], other["scalars"][src], k)
        self.assertEqual(p2["setup"]["r1_claims_opp"], p1["scalars"]["r1_claims_me"])

    def test_one_seat_alone_is_left_as_it_is(self):
        p1, p2 = _005(drop_final=True)
        MG.cross_fill([p2])
        self.assertEqual(p2["scalars"]["opp_husk_reclaims"], 0)
        self.assertNotIn("opp_source", p2)


if __name__ == "__main__":
    unittest.main()
