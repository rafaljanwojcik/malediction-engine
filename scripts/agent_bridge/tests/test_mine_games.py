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
        self.assertEqual((x["risk_where_left_this_round"], x["risk_where_left_this_or_next"]), (99, 100))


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

    def test_losses_flagged_by_half(self):
        # where each loss was left: M6 (R6) 0 this round / 99 with its next activations; M3 93 / 93; M8 99 / 100;
        # M4 0 / 0; M7 and M9 no figure. This round: M3, M8; either half: M6 too
        g = game("h3p_s8")
        by = {x["unit"]: x for x in g["losses"] if not x.get("banished")}
        self.assertEqual((by["M6"]["risk_where_left_this_round"], by["M6"]["risk_where_left_this_or_next"]), (0, 99))
        s = g["scalars"]
        self.assertEqual((s["losses_flagged_50_this_round"], s["losses_flagged_50_this_or_next"]), (2, 3))


class OlderEngineBanishedCarrier(unittest.TestCase):
    """plan_pol_s5 (an earlier run, earlier code). R4: Red's Deadly Bargain banishes M1 Disgraced Kinship, carrying
    Guardian's Aegis: Red 34 -> 24 with no defeat (the carrier's 10 on a banish), and Blue claims Fang of the Damned
    at the husk it left (husk_7): 24-43. The R4 header read 'mastery you 22 -> 32, enemy 33 -> 33'. h3p_s8 is no
    counter-example: there the Bargain deployed M7 Tragedy of Greed (a Spirit) where M1 stood, which equips the relic
    (the card's text, shown in the target option: "unless a Spirit this cast deploys in its place ... equips the
    relic"), so no -10 was due (trail lines 169 and 174)."""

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

    def test_run3_banish_replaced_by_a_spirit_costs_nothing(self):
        led = game("h3p_s8")["ledger"]
        self.assertEqual([r for r in led["rows"] if r["round"] == 7 and r["cause"] == "carrier_lost"], [])


class RiskByHalf(unittest.TestCase):
    """The exposure text has two halves: 'rest of this round' and 'their next activations there' (next round). The
    risk metrics give each, and the old combined figure under `this_or_next`. h3a_s1 trail line 49 (R2): 'M3 at
    (4.9,1.6): rest of this round: E3 melee x1 (charge), E4 melee x1 (after a move) = 2 attacks, ... together kill
    45%; their next activations there: E1 Onslaught x3, ... = 5 attacks, ... together kill 99%' -- M3 ended its R2
    activation there and was not defeated that round (it fell in R3). Line 59: 'M1: their next activations there: E4
    Onslaught x3 = 3 attacks, ... together kill 63%' (no enemy attack this round)."""

    def test_risky_end_rows_split(self):
        rows = {(x["round"], x["unit"]): x for x in game("h3a_s1")["risky_ends"]}
        m3 = rows[(2, "M3")]
        self.assertEqual((m3["risk_this_round"], m3["risk_next_round"], m3["risk_this_or_next"]), (45, 99, 99))
        self.assertFalse(m3["died_this_round"])
        m1 = rows[(2, "M1")]
        self.assertEqual((m1["risk_this_round"], m1["risk_next_round"], m1["risk_this_or_next"]), (0, 63, 63))

    def test_scalars_split(self):
        s = game("h3a_s1")["scalars"]
        self.assertNotIn("risky_ends_50", s)
        # R3 M3 is the only end at >= 50% this round (99 there; it fell to Valorous Command's free attack that round)
        self.assertEqual(s["risky_ends_50_this_round"], 1)
        self.assertEqual(s["risky_ends_50_this_or_next"], 4)
        self.assertEqual(s["risky_ends_50_this_round_died_this_round_share"], 1.0)

    def test_died_in_a_later_round_before_its_next_activation(self):
        # h3p_s8: M3 ended its R6 activation (its last) where the view gave it 93% this round, and fell in R7 (its
        # 'M3 defeated' alarm, item 957 of the record; R7 begins at item 822) before it activated again: it died before
        # its next activation, not this round. M6 (R4, 0% this round) fell in R6, the same way
        rows = {(x["round"], x["unit"]): x for x in game("h3p_s8")["risky_ends"]}
        m3 = rows[(6, "M3")]
        self.assertEqual((m3["risk_this_round"], m3["died"], m3["died_this_round"]), (93, True, False))
        self.assertEqual((rows[(4, "M6")]["died"], rows[(4, "M6")]["died_this_round"]), (True, False))
        # the ends at >= 50% this round: R6 M3 (fell in R7), R7 M1 and R8 M8 (fell that round)
        s = game("h3p_s8")["scalars"]
        self.assertEqual(s["risky_ends_50_this_round"], 3)
        self.assertAlmostEqual(s["risky_ends_50_this_round_died_this_round_share"], 2 / 3, places=2)


class LossClass(unittest.TestCase):
    """The class of a '[damage]' line on an own unit, from the event text. The lines are the records' own (h3a_s4
    items 682-686, b3a_s4 577-579, b3a_s2 227-228, h3a_s5 328-329, h3p_s8 trail line 174); the round-5 engine's names
    for a rider ('Rend of E3 (Auric Evenhand)', a bare 'Decaying' / 'Recoil') are agent_view.lua AB.damage_source's
    shapes, put in place of the record's 'an effect' / 'its own Decaying'."""

    class G:
        def __init__(self, items, seat="player1"):
            self.items = [
                {"k": k, "text": t if k == "E" else "", "label": t if k == "A" else "", "round": 1} for k, t in items
            ]
            self.mine_seat = seat

    RETALIATION = [
        ("A", "attack E2 (Auric Evenhand) melee"),
        (
            "E",
            "Red Brighthold Custodian vs Auric Evenhand (granted attack) — d20=11 + acc=2 = 13 vs def=13 → hit, "
            "damage=4",
        ),
        ("E", "Blue Auric Evenhand retaliates vs Brighthold Custodian — d20=2 + acc=6 = 8 vs def=11 → graze, damage=3"),
        ("E", "[Phasing] Brighthold Custodian prevents the graze damage (3 -> 0)."),
    ]

    def cls(self, items, card, src):
        g = self.G(items + [("E", f"[damage] M5 ({card}) lost 3 health to {src}")])
        return MG._damage_class(g, len(g.items) - 1, card, src)

    def test_rider_of_an_attack_on_it(self):
        # h3a_s4 M5: classed 'effect (no roll)' before; the damage rode the retaliation on it
        self.assertEqual(self.cls(self.RETALIATION, "Brighthold Custodian", "an effect"), "attack rider")
        g = self.G(self.RETALIATION + [("E", "[damage] M5 (Brighthold Custodian) lost 3 health to an effect")])
        self.assertEqual(MG._killer(g, "M5", "Brighthold Custodian", 0, len(g.items) - 1)["how"], "attack rider")

    def test_named_rider(self):
        free = [
            ("E", "[OPP] action_select_spell_target -> target E3 (Auric Evenhand) (for Valorous Command) {walk=1}"),
            (
                "E",
                "Blue Auric Evenhand vs Epher, the Setting Sun (free attack) — d20=17 + acc=7 = 24 vs def=15 → hit, "
                "damage=5",
            ),
        ]
        card = "Epher, the Setting Sun"
        self.assertEqual(self.cls(free, card, "an effect"), "attack rider")
        self.assertEqual(self.cls(free, card, "Rend of E3 (Auric Evenhand)"), "attack rider")
        # a unit named that did not make the attack: not its rider
        self.assertEqual(self.cls(free, card, "Noxious Fumes of E4 (Revalis Penitent)"), "effect (no roll)")

    def test_unnamed_after_its_own_attack(self):
        # b3a_s4 M7 (a Last Wail attack): 'an effect' right after its own attack line
        items = [
            ("A", "attack E6 (Rogarth, the Breaker) melee"),
            (
                "E",
                "Red Tragedy of the Wronged vs Rogarth, the Breaker (granted attack) — d20=3 + acc=3 = 6 vs def=14 → "
                "graze, damage=2",
            ),
        ]
        self.assertEqual(self.cls(items, "Tragedy of the Wronged", "an effect"), "attack rider")
        # the same place with the unit's own skill named (Recoil): its own effect
        self.assertEqual(self.cls(items, "Tragedy of the Wronged", "Recoil"), "own effect")

    def test_own_skill_not_a_card_list(self):
        act = [("A", "activate M4 (Revalis Penitent)")]
        self.assertEqual(self.cls(act, "Revalis Penitent", "its own Decaying"), "own effect")
        self.assertEqual(self.cls(act, "Revalis Penitent", "Decaying"), "own effect")
        # an enemy's aura at the start of its activation is not its own
        self.assertEqual(
            self.cls(act, "Revalis Penitent", "Noxious Fumes of E4 (Revalis Penitent)"), "effect (no roll)"
        )
        self.assertEqual(self.cls(act, "Revalis Penitent", "a spell (Twin Flames)"), "spell (no roll)")
        # an unnamed effect with nothing telling before it stays unknown
        self.assertEqual(self.cls(act, "Revalis Penitent", "an effect"), "effect (no roll)")

    def test_a_named_own_unit(self):
        # base_morrida_s1 out/247 (Red's view): Red's attack on Fleshripper, whose Death Throes then hit both sides'
        # units ('lost 4 health to death_throes', E7 Dead-at-Arms among them). Here Blue's view: its own M2 Fleshripper
        # hits its own M7, in the round-5 engine's words (AB.damage_source: 'Death Throes of <code> (<card>)')
        items = [
            ("E", "Red Brighthold Custodian vs Fleshripper — d20=1 + acc=2 = 3 vs def=12 → crit_graze, damage=1"),
            ("E", "[damage] M7 (Dead-at-Arms) lost 4 health to Death Throes of M2 (Fleshripper)"),
        ]
        g = self.G(items, "player2")
        src = "Death Throes of M2 (Fleshripper)"
        self.assertEqual(MG._damage_class(g, 1, "Dead-at-Arms", src), "own effect")
        # the same line from Red's side: the enemy's unit
        g = self.G(
            [items[0], ("E", "[damage] M6 (Brighthold Custodian) lost 4 health to Death Throes of E2 (Fleshripper)")]
        )
        self.assertEqual(
            MG._damage_class(g, 1, "Brighthold Custodian", "Death Throes of E2 (Fleshripper)"), "effect (no roll)"
        )

    def test_an_effect_right_after_a_cast_by_the_casters_side(self):
        # Heartstab Blast (cards.lua: 'Deal 3 damage to all other units nearby that ally. Push damaged units 2 inches
        # away from it') pushes M5 into Hazardous terrain. The lines: the cast (agent_view.lua AB.spell_cast_line), the
        # spell's damage, the hazard (terrain.lua hazard_line), its damage (AB.damage_source: 'Hazardous terrain').
        # No recorded game has a bare-named effect after a cast; the shapes are the engine's
        def cls(colour, seat):
            items = [
                ("E", f"[spell] {colour} casts Heartstab Blast (channel) on E2 (Dead-at-Arms)"),
                ("E", "[damage] M5 (Tragedy of Greed) lost 3 health to a spell (Heartstab Blast)"),
                ("E", "Tragedy of Greed enters Noxious Fleshgardens — Hazardous 2"),
                ("E", "[damage] M5 (Tragedy of Greed) lost 2 health to Hazardous terrain"),
            ]
            return MG._damage_class(self.G(items, seat), 3, "Tragedy of Greed", "Hazardous terrain")

        self.assertEqual(cls("Blue", "player1"), "effect (no roll)")
        self.assertEqual(cls("Red", "player1"), "own effect")
        self.assertEqual(cls("Red", "player2"), "effect (no roll)")

    def test_a_cost_paid_with_health_is_the_last_hurt(self):
        # h3a_s6 out/313's attack on Griza, then b3a's Soul Sacrifice payment (the record's words, 'takes 3 damage
        # instead of 3 echo for Dilemma of Fate.') and the cast it paid for (b3a_s1 trail)
        items = [
            (
                "E",
                "Blue Rogarth, the Breaker vs Griza, Lingering Wound — d20=20 + acc=4 = 24 vs def=16 → crit_hit, "
                "damage=8",
            ),
            ("E", "[Soul Sacrifice] Griza, Lingering Wound takes 3 damage instead of 3 echo for Dilemma of Fate."),
            ("E", "[spell] Red casts Dilemma of Fate (channel) on M2 (Disgraced Kinship)"),
        ]
        k = MG._killer(self.G(items), "M3", "Griza, Lingering Wound", 0, 2)
        self.assertEqual((k["how"], k["by"], k["item"]), ("own effect", "Soul Sacrifice", 1))

    def test_removal_by_a_cast_by_the_casters_side(self):
        # the engine's raw line (the trail renders it 'Red (you) casts ...')
        cast = [("E", "Red casts Deadly Bargain on Tragedy of the Wronged.")]
        self.assertEqual(MG._killer(self.G(cast), "M1", "Tragedy of the Wronged", 0, 0)["how"], "own effect")
        self.assertEqual(
            MG._killer(self.G(cast, "player2"), "M1", "Tragedy of the Wronged", 0, 0)["how"], "spell (no roll)"
        )


class SetupScoring(unittest.TestCase):
    """The setup, scored apart from play (spec 2.11), on planeval records (me-planstep scripts/cache/planeval/games,
    packed for one seat with the setup decisions' INFO kept, trail left out):

    - 002 player1 (Auric, the plan seat): 'BID REVEAL — Red bid Call to Arms (echo 2) vs Blue bid Answer the Call
      (echo 2)', the die roll to Blue (7 vs 17), '[OPP] setup_bid_choice -> deployment_zone', '[OPP]
      deployment_zone_choice -> chooses corner 4': Red deploys at corner 1, 'value -3.6' in the setup bid's INFO;
    - 048 player1 (Griza, the plan seat): bid Disgraced Kinship (3) against Liastrum Stride (1), won, took the zone,
      chose 'corner 1 at (15,15), the enemy then deploys at corner 4; value -1.3';
    - 008 player1 (Sigrith): won 2 against 1 and took round-1 initiative; Auric chose corner 1, so Sigrith deploys at
      corner 4 ('value +2.8')."""

    def setup(self, name):
        return MG.mine(FIX / f"mine_setup_{name}.json.xz")["setup"]

    def test_002_lost_on_the_tie_and_the_enemy_took_the_zone(self):
        s = self.setup("002_player1")
        self.assertEqual((s["setup_bid_cost"], s["setup_bid_cost_opp"], s["setup_bid_won"]), (2, 2, False))
        self.assertEqual((s["took"], s["took_by"], s["corner"], s["corner_value"]), ("zone", "opp", 1, -3.6))
        self.assertEqual((s["r1_claims_me"], s["r1_claims_opp"], s["lead_after_r1"]), (2, 1, 10))

    def test_048_won_and_chose_the_worse_corner(self):
        s = self.setup("048_player1")
        self.assertEqual((s["setup_bid_cost"], s["setup_bid_cost_opp"], s["setup_bid_won"]), (3, 1, True))
        self.assertEqual((s["took"], s["took_by"], s["corner"], s["corner_value"]), ("zone", "me", 1, -1.3))
        self.assertEqual((s["r1_claims_me"], s["r1_claims_opp"], s["lead_after_r1"]), (2, 2, 0))
        # no setup plan in this record: no cap to go over
        self.assertIsNone(s["bid_over_plan_cap"])

    def test_008_initiative(self):
        s = self.setup("008_player1")
        self.assertEqual((s["setup_bid_won"], s["took"], s["took_by"]), (True, "initiative", "me"))
        self.assertEqual((s["corner"], s["corner_value"]), (4, 2.8))

    def test_setup_scalars_are_numbers(self):
        sc = MG.mine(FIX / "mine_setup_048_player1.json.xz")["scalars"]
        self.assertEqual((sc["setup_bid_won"], sc["setup_bid_cost"], sc["corner_value"]), (1, 3, -1.3))
        self.assertIsNone(sc["bid_over_plan_cap"])

    def test_the_record_keeps_the_setup_info_only(self):
        # 002 out/77.txt's shape: a setup bid's INFO holds the corner values; an action decision's INFO is dropped
        info = "AT STAKE (the zone choice): ... corner 1 at (15,15), the enemy then deploys at corner 4; value -3.6"
        for typ in MG.SETUP_TYPES:
            self.assertEqual(MG._trim_dec({"id": 14, "type": typ, "info": info})["info"], info, typ)
        self.assertNotIn("info", MG._trim_dec({"id": 30, "type": "action_choose_action", "info": info}))
        nxt = MG._trim_answer("answer", {"op": "answer"}, {"next": {"type": "setup_bid_choice", "info": info}})
        self.assertEqual(nxt[2]["next"]["info"], info)


def plan_row(event: str, rnd: int, decision: int, **args) -> dict:
    """A trail row as core writes it: `self.trail("plan", {"event": ..., "round": ..., "decision": ..., ...}, "")`."""
    return {"kind": "plan", "args": {"event": event, "round": rnd, "decision": decision, **args}, "reply": ""}


# spec 2.10's records, in a plausible order for 048 player1 (Griza): the setup plan caps the bid at 2 (it paid 3),
# the game plan at the first deploy decision, two round checks (one explicit keep, one implicit) and a third keep
# (explicit) with no check, two amends (the
# second, of `bid`, after the bid was revealed), four nudges, two overrides: rule 1 on M1's charge in R2 (M1 fell in
# R3 before it activated again) and rule 3 on M3 in R3 (M3 lived to the end)
V2_TRAIL = [
    plan_row(
        "setup_write",
        1,
        1,
        v=1,
        fields={"terrain": "tall pieces by husk_3", "bid": "max 2", "corner": "win -> zone", "r1": "two claims"},
        chars=60,
        notes=[],
    ),
    {
        "kind": "act",
        "args": {"plan": ["1"]},
        "reply": "BID REVEAL — Red bid Disgraced Kinship (echo 3)   vs   Blue bid Liastrum Stride (echo 1)",
    },
    plan_row("refused", 1, 20, cmd="plan game", field="targets", why="names no enemy unit or card"),
    plan_row(
        "game_write",
        1,
        21,
        v=2,
        fields={"win": "husk_2 and husk_4 by R6"},
        rules=[{"n": 1, "text": "carriers no lone charge", "form": "carriers"}],
        chars=300,
    ),
    plan_row("check_shown", 2, 38, v=2, deltas={"lead": 6}),
    plan_row("keep", 2, 38, v=2, how="explicit"),
    plan_row(
        "rule_nudge",
        2,
        40,
        n=1,
        form="carriers",
        text="carriers no lone charge",
        step="charge E1",
        step_no=1,
        unit="M1",
    ),
    plan_row("rule_override", 2, 41, n=1, step="charge E1", nudge_decision=40, same_step=True),
    plan_row("rule_nudge", 2, 45, n=2, form="echo", text="keep 3 echo", step="stage x", step_no=1, unit=None),
    plan_row("rule_again", 2, 45, n=2, step="stage x"),
    plan_row("check_shown", 3, 55, v=2, deltas={}),
    plan_row("keep", 3, 55, v=2, how="implicit"),
    plan_row("amend", 3, 56, v_from=2, v_to=3, field="echo", old="keep 3", new="keep 2 for Twin Flames"),
    plan_row("rule_set", 3, 56, n=3, text="M3 out of reach of E2", form="exposure", parsed={}),
    plan_row("rule_nudge", 3, 60, n=3, form="exposure", text="M3 out of reach", step="move M3", step_no=2, unit="M3"),
    plan_row("rule_override", 3, 61, n=3, step="move M3", nudge_decision=60, same_step=False),
    plan_row("keep", 4, 69, v=3, how="explicit"),
    plan_row("rule_off", 4, 70, n=1),
    plan_row("amend", 4, 70, v_from=3, v_to=4, field="bid", old="max 2", new="max 5"),
    plan_row("rule_nudge", 4, 72, n=2, form="echo", text="keep 3 echo", step="stage y", step_no=1, unit=None),
]


class PlanPlayV2(unittest.TestCase):
    """The plan's use from the two-plan records (spec 2.10) on a recorded game (048 player1)."""

    @classmethod
    def setUpClass(cls):
        rec = MG.load(FIX / "mine_setup_048_player1.json.xz")
        rec["trail"] = list(V2_TRAIL)
        cls.m = MG.mine(rec)

    def test_counts(self):
        p = self.m["play"]
        self.assertEqual(p["plan_format"], "v2")
        self.assertEqual(
            (p["plan_versions"], p["amends"], p["keeps_explicit"], p["keeps_implicit"], p["checks_shown"]),
            # the keep in round 4 answers no check (no check_shown before it that round): not counted
            (4, 2, 1, 1, 2),
        )
        self.assertEqual((p["nudges"], p["overrides"], p["override_rate"]), (4, 2, 0.5))
        self.assertEqual(p["nudges_by_form"], {"carriers": 1, "echo": 2, "exposure": 1})
        self.assertEqual(p["overrides_by_form"], {"carriers": 1, "exposure": 1})

    def test_overrides_then_lost(self):
        p = self.m["play"]
        self.assertEqual(
            [(r["unit"], r["round"], r["lost"]) for r in p["override_rows"]], [("M1", 2, True), ("M3", 3, False)]
        )
        self.assertEqual(p["overrides_then_lost"], 1)

    def test_bid_over_the_cap_in_force_at_the_reveal(self):
        s = self.m["setup"]
        # the amend to `max 5` came after the reveal: the cap was 2 and the bid 3
        self.assertEqual((s["bid_cap"], s["setup_bid_cost"], s["bid_over_plan_cap"]), (2, 3, True))
        self.assertEqual(self.m["scalars"]["bid_over_plan_cap"], 1)

    def test_lead_by_round_and_from_round_2(self):
        p = self.m["play"]
        self.assertEqual(p["lead_by_round"], [0, 6, 5, -5, -10, -30])
        self.assertAlmostEqual(p["mean_lead_r2_on"], -6.8)
        sc = self.m["scalars"]
        self.assertEqual((sc["nudges"], sc["overrides"], sc["overrides_then_lost"]), (4, 2, 1))


# the older records' plan rows, as recorded (048 player1's trail, texts cut)
LEGACY_TRAIL = [
    {"kind": "plan", "args": {"event": "material", "part": None, "round": 1, "decision": None}, "reply": ""},
    {"kind": "plan", "args": {"args": "material"}, "reply": ""},
    {"kind": "plan", "args": {"event": "write", "part": "plan", "round": 1, "decision": 1, "text": "Win by relics"}},
    {"kind": "plan", "args": {"event": "write", "part": "combos", "round": 1, "decision": 1, "text": "engage"}},
    {"kind": "plan", "args": {"event": "write", "part": "threats", "round": 1, "decision": 1, "text": "Twin"}},
    {"kind": "plan", "args": {"event": "shown", "round": 2}, "reply": ""},
]


class LegacyPlanTrail(unittest.TestCase):
    def test_legacy_rows_give_none_and_change_nothing_else(self):
        rec = MG.load(FIX / "mine_h3a_s1.json.xz")
        plain = MG.mine(rec)
        rec2 = dict(rec, trail=list(rec["trail"]) + [dict(r, reply=r.get("reply", "")) for r in LEGACY_TRAIL])
        old = MG.mine(rec2)
        self.assertEqual(old["play"]["plan_format"], "legacy")
        self.assertEqual(old["play"]["legacy_parts"], ["combos", "plan", "threats"])
        for k in MG.PLAN_PLAY_KEYS:
            self.assertIsNone(old["play"][k], k)
        self.assertIsNone(old["setup"]["bid_over_plan_cap"])
        self.assertEqual(old["scalars"], plain["scalars"])
        self.assertEqual(old["through"], plain["through"])
        # the lead from round 2 is read from any record: h3a_s1 led 10, 10, 27
        self.assertEqual(old["play"]["lead_by_round"], [10, 10, 27])
        self.assertAlmostEqual(old["play"]["mean_lead_r2_on"], 18.5)


# the setup bid's rule (rule 0, `bid: max N`) as the headless game of the review recorded it (Griza against Polinore,
# seed 1, player1 the plan seat): its nudge and override at decision 9 of round 1
SETUP_BID_ROWS = [
    plan_row(
        "rule_nudge",
        1,
        9,
        n=0,
        form=8,
        step="1",
        step_no=1,
        text="bid at most 2",
        unit=None,
        kind="bid",
        facts={"cost": 3},
    ),
    plan_row("rule_override", 1, 9, n=0, step="1", nudge_decision=9, same_step=True),
]
# a plan seat that never stored a plan, as core records it (the same game's rows: start, the first-act stop, a
# refused game plan; then the round check's stop and a skip)
NO_PLAN_TRAIL = [
    plan_row("start", 1, None, parts=["check", "game", "rules", "setup"]),
    plan_row("first_act_stop", 1, 1, kind="setup"),
    plan_row("skip", 1, 2),
    plan_row("first_act_stop", 1, 12, kind="game"),
    plan_row("refused", 1, 12, cmd="game", field=None, why="plan game: REFUSED, nothing stored"),
    plan_row("check_stop", 2, 30),
]


class Review2Mine(unittest.TestCase):
    """The step-2 review, lens measure 6-8: the setup bid's rule apart, the plan seat without a plan, per-round counts,
    the keeps that answer a check, and a replay's folder."""

    def mined(self, trail):
        rec = MG.load(FIX / "mine_setup_048_player1.json.xz")
        rec["trail"] = list(trail)
        return MG.mine(rec)

    def test_the_setup_bid_rule_is_scored_with_the_setup(self):
        m = self.mined(V2_TRAIL[:1] + SETUP_BID_ROWS + V2_TRAIL[1:])
        p, s = m["play"], m["setup"]
        self.assertEqual((p["nudges"], p["overrides"], p["override_rate"]), (4, 2, 0.5))
        self.assertEqual((s["setup_bid_nudges"], s["setup_bid_overrides"]), (1, 1))
        self.assertEqual((m["scalars"]["setup_bid_nudges"], m["scalars"]["setup_bid_overrides"]), (1, 1))
        self.assertEqual(m["scalars"]["nudges"], 4)
        # the setup bid's rule alone: play has no nudge at all
        m = self.mined(V2_TRAIL[:1] + SETUP_BID_ROWS)
        self.assertEqual((m["play"]["nudges"], m["play"]["overrides"], m["play"]["override_rate"]), (0, 0, None))

    def test_a_plan_seat_that_never_stored_a_plan(self):
        m = self.mined(NO_PLAN_TRAIL)
        p = m["play"]
        self.assertEqual(p["plan_format"], "none")
        self.assertEqual(
            (p["plan_versions"], p["amends"], p["keeps_explicit"], p["keeps_implicit"], p["nudges"], p["overrides"]),
            (0, 0, 0, 0, 0, 0),
        )
        self.assertEqual((m["setup"]["setup_bid_nudges"], m["setup"]["setup_bid_overrides"]), (0, 0))
        # with the start rows and a stored plan: v2
        self.assertEqual(self.mined(NO_PLAN_TRAIL + V2_TRAIL)["play"]["plan_format"], "v2")

    def test_a_keep_answers_a_check_only_after_it_in_that_round(self):
        rows = [
            V2_TRAIL[0],
            plan_row("keep", 2, 30, v=1, how="explicit"),  # no check yet this round
            plan_row("check_shown", 2, 31, v=1, deltas={}),
            plan_row("keep", 2, 31, v=1, how="explicit"),  # the answer
            plan_row("keep", 2, 33, v=1, how="explicit"),  # the check is answered already
            plan_row("check_shown", 3, 40, v=1, deltas={}),
            plan_row("keep", 3, 41, v=1, how="implicit"),
        ]
        p = self.mined(rows)["play"]
        self.assertEqual((p["keeps_explicit"], p["keeps_implicit"], p["checks_shown"]), (1, 1, 2))

    def test_a_limit_keep_and_a_rule_again_row(self):
        # fix round: the change limit closes an open check as a keep (how "limit"); a later breach of a nudged rule
        # is sent with a rule_again row, which is neither a nudge nor an override
        rows = [
            V2_TRAIL[0],
            V2_TRAIL[3],
            plan_row("check_shown", 2, 31, v=2, deltas={}),
            plan_row("keep", 2, 32, v=2, how="limit"),
            plan_row(
                "rule_nudge", 2, 33, n=1, form=3, step="charge E1", step_no=1, text="M2 no lone charge", unit="M2"
            ),
            plan_row("rule_override", 2, 33, n=1, step="charge E1", nudge_decision=33, same_step=True),
            plan_row("rule_again", 2, 35, n=1, step="1"),
            plan_row("rule_again", 2, 36, n=1, step="1"),
        ]
        p = self.mined(rows)["play"]
        self.assertEqual((p["keeps_explicit"], p["keeps_implicit"], p["keeps_limit"]), (0, 0, 1))
        self.assertEqual((p["nudges"], p["overrides"], p["rule_again"], p["override_rate"]), (1, 1, 2, 1.0))
        sc = self.mined(rows)["scalars"]
        self.assertEqual((sc["keeps_limit"], sc["rule_again"]), (1, 2))
        # a setup bid rule's later breach (rule 0) is the setup's, not play's
        p = self.mined(rows + [plan_row("rule_again", 1, 9, n=0, step="1")])["play"]
        self.assertEqual(p["rule_again"], 2)

    def test_counts_per_round(self):
        sc = MG.mine(FIX / "mine_h3a_s1.json.xz")["scalars"]
        rounds = sc["rounds"]
        self.assertGreater(rounds, 0)
        for k in (
            "me_relic_claims",
            "ap_left_with_attack",
            "unspent_echo_rounds",
            "seeker_low_exposed",
            "overrides_50",
            "mastery_given_by_losses",
            "own_carriers_lost",
            "me_husk_reclaims",
            "me_from_defeats",
            "opp_relic_claims",
            "opp_husk_reclaims",
            "opp_from_defeats",
        ):
            with self.subTest(k):
                v = sc[k]
                self.assertEqual(sc[k + "_per_round"], None if v is None else round(v / rounds, 3))

    def test_a_replay_folder_names_the_game_it_replaces(self):
        import tempfile

        with tempfile.TemporaryDirectory() as td:
            d = Path(td) / "130_griza_polinore_s2001_planp2"
            (d / "req").mkdir(parents=True)
            (d / "replay_of").write_text("griza_polinore_s2001_planp2\n", encoding="utf-8")
            rec = MG.load(d)
            self.assertEqual(rec["replay_of"], "griza_polinore_s2001_planp2")
            self.assertEqual(MG.mine(rec)["replay_of"], "griza_polinore_s2001_planp2")
            (d / "replay_of").unlink()
            self.assertIsNone(MG.mine(MG.load(d))["replay_of"])


def _wiring():
    """tests/test_plan_wiring.py (its scripted Core), imported on first use."""
    sys.path.insert(0, str(Path(__file__).resolve().parent))
    import test_plan_wiring as W

    return W


class RealPlanRows(unittest.TestCase):
    """The rows a real Core writes (test_plan_wiring's scripted adapter), mined: the change limit's keep and a later
    breach's rule_again."""

    def mined(self, trail: list) -> dict:
        rec = MG.load(FIX / "mine_setup_048_player1.json.xz")
        rec["trail"] = [{"kind": k, "args": a, "reply": ""} for k, a in trail]
        return MG.mine(rec)["play"]

    def run_case(self, cls, method: str) -> list:
        t = cls(method)
        t.setUp()
        try:
            getattr(t, method)()
        finally:
            t.tearDown()
        return t.trail

    def test_the_change_limit_keep(self):
        W = _wiring()
        trail = self.run_case(W.TestActPlanSteps, "test_the_change_limit_closes_an_open_check_as_a_keep")
        self.assertEqual([a["how"] for k, a in trail if k == "plan" and a.get("event") == "keep"], ["limit"])
        p = self.mined(trail)
        self.assertEqual((p["keeps_explicit"], p["keeps_implicit"], p["keeps_limit"]), (0, 0, 1))
        self.assertEqual((p["checks_shown"], p["nudges"], p["overrides"], p["rule_again"]), (1, 0, 0, 0))

    def test_a_later_breach_is_rule_again(self):
        W = _wiring()
        trail = self.run_case(W.TestRuleHooks, "test_a_later_breach_in_the_round_is_sent_with_its_line")
        p = self.mined(trail)
        self.assertEqual((p["nudges"], p["overrides"], p["rule_again"]), (1, 1, 1))
        self.assertEqual(p["override_rate"], 1.0)

    def test_an_override_after_a_renumber_pairs_with_its_rule_s_nudge(self):
        # fix round 2 (verify #7): rule 2 is stopped, `plan rule 1 off` makes it rule 1, its resend is rule 1's
        # override; another rule 1 (of another text) was stopped at the same decision first
        W = _wiring()
        t = W.TestFixRoundRules("test_two_stages_are_judged_once_each")
        t.setUp()
        try:
            c, _ad = t.stages(11, ["keep 5 echo", "keep 3 echo"])
            c.act(["stage Londriel, Spellwarden"])
            c.plan_cmd("rule 1 off")
            c.act(["stage Londriel, Spellwarden"])
        finally:
            t.tearDown()
        nd = [(a["n"], a["text"]) for k, a in t.trail if k == "plan" and a.get("event") == "rule_nudge"]
        self.assertEqual(nd, [(1, "keep 5 echo"), (2, "keep 3 echo")])
        trail = [
            (k, dict(a, form="echo5") if a.get("event") == "rule_nudge" and a["n"] == 1 else a) for k, a in t.trail
        ]
        p = self.mined(trail)
        ov = [a for k, a in trail if k == "plan" and a.get("event") == "rule_override"]
        self.assertEqual([(a["n"], a["text"]) for a in ov], [(1, "keep 3 echo")])
        self.assertEqual(p["overrides_by_form"], {"1": 1}, "the nudge of 'keep 3 echo', not rule 1's at that decision")
        # a row with no text (an older trail) pairs by the number
        old = [
            (k, {x: y for x, y in a.items() if x != "text"} if a.get("event") == "rule_override" else a)
            for k, a in trail
        ]
        self.assertEqual(self.mined(old)["overrides_by_form"], {"echo5": 1})


class Units(unittest.TestCase):
    def test_kill_text(self):
        self.assertEqual(
            MG._kill("rest of this round: ... together kill 45%; their next activations: together kill 99%"), 99
        )
        self.assertIsNone(MG._kill("no enemy reach now"))

    def test_kill_parts(self):
        # verbatim view texts (h3p_s8 / b3a_s4 / h3a_s4 views)
        both = (
            "EXPOSURE M6: rest of this round: E3 ranged x1 (after a move) = 1 attack, mean 2.2 dmg on hp 7, together "
            "kill 0%; their next activations there: E8 melee x1 (charge), E3 ranged x1 (after a move), E2 ranged x2, E6 "
            "melee x1, E5 melee x2 = 7 attacks, mean 18.8 dmg on hp 7, together kill 100% (kill %: if every listed "
            "enemy spends these attacks on it); its defeat: the enemy +5"
        )
        self.assertEqual(MG._kill_parts(both), {"this_round": 0, "next_round": 100, "this_or_next": 100})
        same = (
            "EXPOSURE M6: this round and their next activations: E8 ranged x1 (after a move), E2 ranged x2, E4 melee x1 "
            "(charge) = 4 attacks, mean 14.2 dmg on hp 7, together kill 99% (kill %: if every listed enemy spends these "
            "attacks on it); its defeat: the enemy +5"
        )
        self.assertEqual(MG._kill_parts(same), {"this_round": 99, "next_round": 99, "this_or_next": 99})
        nxt = (
            "EXPOSURE M1: their next activations there: E1 ranged x2 = 2 attacks, mean 5.9 dmg on hp 8, together kill "
            "49% (kill %: if every listed enemy spends these attacks on it); its defeat: the enemy +7, you -10"
        )
        self.assertEqual(MG._kill_parts(nxt), {"this_round": 0, "next_round": 49, "this_or_next": 49})
        cond = (
            "EXPOSURE M6: rest of this round: E8 melee x1 (charge), E6 melee x1 (charge) = 2 attacks, mean 4.8 dmg on "
            "hp 10, together kill 0%; with Liastrum Stride (seen played): E8 ranged x2 after its move, together kill "
            "7%; their next activations there: E8 melee x1 (charge), E2 ranged x2, E6 melee x1 (charge) = 4 attacks, "
            "mean 12.3 dmg on hp 10, together kill 93%; with Liastrum Stride (seen played): E8 ranged x2 after its "
            "move, together kill 99%"
        )
        self.assertEqual(MG._kill_parts(cond), {"this_round": 7, "next_round": 99, "this_or_next": 99})
        self.assertEqual(MG._kill_parts("no enemy reach now")["this_or_next"], None)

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
