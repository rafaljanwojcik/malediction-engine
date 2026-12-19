"""mine_games.py against three recorded games read by hand (Griza, run 3, commit 24598e4): the lead through the game,
the mastery ledger and the own losses. Each expected value below was read from the game's agent_trail.jsonl text
(the ROUND headers, the head lines' mastery, the GONE lines and the events), not from the tool's output.

  - h3a_s1: a short win (round 3, 40-13) vs Auric
  - b3p_s5: a Seeker death (Griza defeated in round 5; a 19-54 loss) vs Polinore
  - h3p_s8: a long loss (round 8, 38-49) vs Polinore

The fixtures (tests/fixtures/mine_<game>.json.xz) are the records packed by `mine_games.py --pack`, trimmed to the
fields the tool reads.

    python -m unittest scripts.agent_bridge.tests.test_mine_games
"""

from __future__ import annotations

import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import mine_games as MG  # noqa: E402

FIX = Path(__file__).resolve().parent / "fixtures"
_CACHE: dict = {}


def game(name: str) -> dict:
    if name not in _CACHE:
        _CACHE[name] = MG.mine(FIX / f"mine_{name}.json.xz")
    return _CACHE[name]


def loss_rows(g: dict) -> list:
    return [
        (x["round"], x["unit"], x["card"], x["worth"], x["carrier"], x["seeker"], x["killed_by"])
        for x in g["losses"]
        if not x.get("banished")
    ]


class ShortWin(unittest.TestCase):
    """h3a_s1. R1: Blue claims Fang of the Damned (10); Red claims Helm of Wrath (husk_4) and Boots of Celerity
    (husk_3): 20-10. R2: no change. R3: E4 Twinblades Skirmisher (+4) and E1 Astaris Battlemaster (+6) fall to Red;
    M3 Tragedy of Greed falls to Auric Evenhand's free attack (Valorous Command), +3 Blue; Red claims Everlasting
    Heart at husk_2 in the End Phase: 40-13."""

    def test_lead(self):
        th = game("h3a_s1")["through"]
        self.assertEqual(th["lead_after_round"], {1: 10, 2: 10, 3: 27})
        self.assertEqual((th["result"], th["rounds"], th["final_me"], th["final_opp"]), ("win", 3, 40, 13))
        self.assertEqual(th["ended_by"], "mastery")
        self.assertAlmostEqual(th["mean_lead"], 15.67, places=2)
        self.assertEqual(th["share_rounds_ahead"], 1.0)
        self.assertEqual(th["decided_after_round"], {"side": "ahead", "from_round": 1})
        self.assertTrue(th["views_agree"])

    def test_ledger(self):
        led = game("h3a_s1")["ledger"]
        self.assertTrue(led["reconciles"])
        self.assertEqual(
            led["totals"]["me"],
            {
                "relic_claim": 30,
                "husk_reclaim": 0,
                "unit_defeat": 10,
                "seeker_defeat": 0,
                "carrier_lost": 0,
                "other": 0,
            },
        )
        self.assertEqual(
            led["totals"]["opp"],
            {"relic_claim": 10, "husk_reclaim": 0, "unit_defeat": 3, "seeker_defeat": 0, "carrier_lost": 0, "other": 0},
        )
        self.assertEqual(led["per_round"][3]["me"], {"unit_defeat": 10, "relic_claim": 10})
        self.assertEqual(
            sorted(r["husk"] for r in led["rows"] if r["side"] == "me" and "husk" in r), ["husk_2", "husk_3", "husk_4"]
        )

    def test_losses(self):
        g = game("h3a_s1")
        self.assertEqual(loss_rows(g), [(3, "M3", "Tragedy of Greed", 3, False, False, "attack")])
        x = g["losses"][0]
        self.assertEqual(x["killer"], "Blue Auric Evenhand (free attack)")
        # M3 hp 4/8 in the reply before E2's activation (Valorous Command) began; that reply's EXPOSURE gave it 99% /
        # 100% where it stood after its own attacks
        self.assertEqual(x["hp_when_killing_activation_began"], 4)
        self.assertEqual(x["risk_where_left"], 100)


class SeekerDeath(unittest.TestCase):
    """b3p_s5. R1: four claims, 20-20. R2: 20-20. R3: M1 Disgraced Kinship (carrying Everkeep Reliquary, hp 2) falls to
    E5 Spellbound Gargoyle's crit (+3 Blue, -10 Red); E1 Gargoyle falls (+3 Red): 13-23. R4: E5 and E7 fall (+3 each),
    M5 Tragedy of Greed (hp 2) to Polinore's hit (+3 Blue); Red re-claims M1's husk (husk_5) with Epher: 29-26.
    R5: M4 Epher (carrier, hp 4) takes Twin Flames 2 then Akhenzan's graze 2 (+8 Blue, -10 Red); Griza (hp 1) falls
    to Liastrum Discharge (+10 Blue); Blue claims Umbral Cloak at Epher's husk: 19-54."""

    def test_lead(self):
        th = game("b3p_s5")["through"]
        self.assertEqual(th["lead_after_round"], {1: 0, 2: 0, 3: -10, 4: 3, 5: -35})
        self.assertEqual((th["result"], th["rounds"], th["final_me"], th["final_opp"]), ("loss", 5, 19, 54))
        self.assertAlmostEqual(th["mean_lead"], -8.4)
        self.assertEqual(th["share_rounds_ahead"], 0.2)
        self.assertEqual(th["decided_after_round"], {"side": "behind", "from_round": 5})
        self.assertTrue(th["views_agree"])

    def test_ledger(self):
        led = game("b3p_s5")["ledger"]
        self.assertTrue(led["reconciles"])
        self.assertEqual(
            led["totals"]["me"],
            {
                "relic_claim": 20,
                "husk_reclaim": 10,
                "unit_defeat": 9,
                "seeker_defeat": 0,
                "carrier_lost": -20,
                "other": 0,
            },
        )
        self.assertEqual(
            led["totals"]["opp"],
            {
                "relic_claim": 20,
                "husk_reclaim": 10,
                "unit_defeat": 14,
                "seeker_defeat": 10,
                "carrier_lost": 0,
                "other": 0,
            },
        )
        rc = [(r["round"], r["side"], r["husk"]) for r in led["rows"] if r["cause"] == "husk_reclaim"]
        self.assertEqual(rc, [(4, "me", "husk_5"), (5, "opp", "husk_6")])

    def test_losses(self):
        g = game("b3p_s5")
        self.assertEqual(
            loss_rows(g),
            [
                (3, "M1", "Disgraced Kinship", 3, True, False, "attack"),
                (4, "M5", "Tragedy of Greed", 3, False, False, "attack"),
                (5, "M4", "Epher, the Setting Sun", 8, True, False, "attack"),
                (5, "M2", "Griza, Lingering Wound", 10, False, True, "spell (no roll)"),
            ],
        )
        by = {x["unit"]: x for x in g["losses"]}
        self.assertEqual([by[u]["hp_when_killing_activation_began"] for u in ("M1", "M5", "M4", "M2")], [2, 2, 4, 1])
        self.assertEqual(by["M1"]["killer"], "Blue Spellbound Gargoyle")
        self.assertEqual(by["M4"]["hurt_in_killing_activation"], ["spell (no roll)", "attack"])
        self.assertEqual(by["M2"]["killer"], "a spell (Liastrum Discharge)")
        s = g["scalars"]
        self.assertEqual((s["own_losses"], s["own_carriers_lost"], s["own_seeker_defeats"]), (4, 2, 1))
        self.assertEqual(s["mastery_given_by_losses"], 3 + 10 + 3 + 8 + 10 + 10)
        # Epher's husk (a carrier defeated in the last round) was claimed by Blue that End Phase
        self.assertEqual(
            g["last_round_husks"], [{"round": 5, "unit": "M4", "enemy_reclaimed_that_round": True, "cost": 28}]
        )


class LongLoss(unittest.TestCase):
    """h3p_s8. R1: four claims, 20-20. R2 20-20. R3: E1 Devourer (+8), E7 Gargoyle (+3): 31-20. R4: E6 (+2), E5 (+3):
    36-20. R5: Pact of Demise on M7 Tragedy of Greed (hp 1) and E4: 38-23. R6: Polinore's Dual Spell takes M4
    Brighthold Custodian (Twin Flames then Liastrum Discharge), E9's Twin Flames M6 (hp 1): 38-33. R7: Red banishes
    M1 (Deadly Bargain, no mastery); Momentum Weaver's crit graze takes M3 (hp 1): 38-38. R8: Polinore's two hits take
    M9 Disgraced Kinship (hp 10), Momentum Weaver's hits take M8 Epher (+8): 38-49."""

    def test_lead(self):
        th = game("h3p_s8")["through"]
        self.assertEqual(th["lead_after_round"], {1: 0, 2: 0, 3: 11, 4: 16, 5: 15, 6: 5, 7: 0, 8: -11})
        self.assertEqual((th["result"], th["rounds"], th["final_me"], th["final_opp"]), ("loss", 8, 38, 49))
        self.assertAlmostEqual(th["mean_lead"], 4.5)
        self.assertEqual(th["share_rounds_ahead"], 0.5)
        self.assertEqual(th["decided_after_round"], {"side": "behind", "from_round": 8})

    def test_ledger(self):
        led = game("h3p_s8")["ledger"]
        self.assertTrue(led["reconciles"])
        self.assertEqual((led["totals"]["me"]["relic_claim"], led["totals"]["me"]["unit_defeat"]), (20, 18))
        self.assertEqual((led["totals"]["opp"]["relic_claim"], led["totals"]["opp"]["unit_defeat"]), (20, 29))
        self.assertEqual(led["totals"]["me"]["carrier_lost"], 0)
        self.assertEqual(
            {r: led["per_round"][r]["opp"].get("unit_defeat", 0) for r in (5, 6, 7, 8)}, {5: 3, 6: 10, 7: 5, 8: 11}
        )

    def test_losses(self):
        g = game("h3p_s8")
        self.assertEqual(
            loss_rows(g),
            [
                (5, "M7", "Tragedy of Greed", 3, False, False, "own effect"),
                (6, "M4", "Brighthold Custodian", 5, False, False, "spell (no roll)"),
                (6, "M6", "Brighthold Custodian", 5, False, False, "spell (no roll)"),
                (7, "M3", "Brighthold Custodian", 5, False, False, "attack"),
                (8, "M9", "Disgraced Kinship", 3, False, False, "attack"),
                (8, "M8", "Epher, the Setting Sun", 8, False, False, "attack"),
            ],
        )
        by = {x["unit"]: x for x in g["losses"] if not x.get("banished")}
        self.assertEqual(
            {u: by[u]["hp_when_killing_activation_began"] for u in by},
            {"M7": 1, "M4": 4, "M6": 1, "M3": 1, "M9": 10, "M8": 9},
        )
        self.assertEqual(by["M7"]["killer"], "Pact of Demise")
        # M4 and M6 are both Brighthold Custodians: Polinore's two attacks that activation were on M6, not M4
        self.assertEqual(by["M4"]["hurt_in_killing_activation"], ["spell (no roll)", "spell (no roll)"])
        self.assertEqual([x["unit"] for x in g["losses"] if x.get("banished")], ["M1"])


class OlderEngineBanishedCarrier(unittest.TestCase):
    """plan_pol_s5 (an earlier run, earlier code). R4: Red's Deadly Bargain banishes M1 Disgraced Kinship, carrying
    Guardian's Aegis: Red 34 -> 24 with no defeat (that engine took the carrier's 10 on a banish; the run-3 engine did
    not: h3p_s8's banished carrier cost nothing), and Blue claims Fang of the Damned at the husk it left (husk_7):
    24-43. The R4 header read 'mastery you 22 -> 32, enemy 33 -> 33'."""

    def test_ledger(self):
        g = game("plan_pol_s5")
        self.assertEqual(g["through"]["lead_after_round"][3], -1)
        self.assertEqual(g["through"]["lead_after_round"][4], -19)
        led = g["ledger"]
        self.assertTrue(led["reconciles"])
        r4 = [
            (r["side"], r["cause"], r["points"], r.get("unit") or r.get("husk")) for r in led["rows"] if r["round"] == 4
        ]
        self.assertIn(("me", "carrier_lost", -10, "M1"), r4)
        self.assertIn(("opp", "husk_reclaim", 10, "husk_7"), r4)
        self.assertEqual([x["unit"] for x in g["losses"] if x.get("banished")], ["M1"])

    def test_run3_banish_costs_nothing(self):
        led = game("h3p_s8")["ledger"]
        self.assertEqual([r for r in led["rows"] if r["round"] == 7 and r["cause"] == "carrier_lost"], [])


class Units(unittest.TestCase):
    def test_kill_text(self):
        self.assertEqual(
            MG._kill("rest of this round: ... together kill 45%; their next activations: together kill 99%"), 99
        )
        self.assertIsNone(MG._kill("no enemy reach now"))

    def test_attack_line(self):
        m = MG.ATTACK_RE.match(
            "Blue Twinblades Skirmisher vs Revalis Penitent (Fang of the Damned) — d20=20 + acc=2 = 22 vs def=12 "
            "→ crit_hit, damage=5"
        )
        self.assertEqual(
            (m.group(2), m.group(4), m.group(5), m.group(6)),
            ("Twinblades Skirmisher", "Revalis Penitent", "Fang of the Damned", "5"),
        )


if __name__ == "__main__":
    unittest.main()
