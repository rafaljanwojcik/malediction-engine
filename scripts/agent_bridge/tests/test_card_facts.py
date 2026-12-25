"""Card facts in a note (card_facts.py, spec 2.6 "Card facts"): the claims a note makes next to an exact card name,
checked against data/card_database.json and data/skill_taxonomy.json. The notes below are recorded ones (the
planeval lessons file, D section 1c and 1e); precision first: no true note is refused.

    python -m unittest scripts.agent_bridge.tests.test_card_facts

With AGENT_BRIDGE_PLANEVAL_DIR set to a planeval folder (games/, lessons/), the sweep test reads every live and
archived lessons note and every recorded plan text and asserts the refusals are exactly the known wrong ones.
"""

from __future__ import annotations

import glob
import json
import os
import sys
import unittest
from pathlib import Path
from unittest import mock

HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE))
import card_facts as F  # noqa: E402
import game_plan as G  # noqa: E402

# D section 1c: the notes coded S (specific and correct), as stored (key and position in the lessons file)
S_NOTES = {
    "auric_vs_vorendal#1": (
        "Late game: Corpse Explosion (3 to all within 3 inches) can sacrifice his own Seeker to kill your wounded units; Spell Immunity (Spelleater Mask) on Auric ignores it and Death's Call. Keep wounded units out of 3 inches of his units."
    ),
    "auric_vs_vorendal#2": (
        "Never spread lone units into his half; Forced March, Dreadful Command free attacks and Death's Call sweep them. Hold husks with two units or a sturdy Seeker; a Truestone within 1 inch of a wounded Auric kept the carrier alive."
    ),
    "auric_vs_vorendal#3": (
        "Carriers with 7-10 hp (Twinblades) die fast to Sestinar's Ambush and archers: each costs -10. Keep them out of two-move reach, Teleport them away, or give relics to sturdy units; carriers cannot claim, so keep a fresh unit for late husks."
    ),
    "auric_vs_vorendal#5": (
        "Vorendal and his Fallen have Persist only while refreshed: strike after they activate, or force Persist with a first lethal hit (it loses its activation), then finish with Valorous Command, Rebounding Throw, Caldera's Fist +2 (echo refund) or Auric's Counterattack."
    ),
    "auric_vs_vorendal#7": (
        "Shaping terrain and husks so one corner reached three husks first, then a high setup bid for it, gave three R1 claims (30-10). Then hold back out of reach and wait until Vorendal activates (Persist gone): one charge plus Valorous Command in the same activation (Rend), a second Valorous Command cast from another unit's activation, then Rebounding Throw of Feral Gauntlets killed him from 18 hp in one round. One channel per activation, so spread the casts over several units. Watch the deck clock before Hammerhaft draws."
    ),
    "sigrith_vs_auric#1": (
        "Never Teleport a low-hp relic carrier to a far corner: Rogarth (Dash) chases it. Knockback pushes deniers off husks: keep two deniers. A carrier's defeat drops a husk: park a claimer there."
    ),
    "sigrith_vs_auric#2": (
        "When the enemy's deck runs short first, you only need to stay ahead: hold a tight formation and let it come, keep carriers out of two-move reach, and kill its carriers (-10 each). The enemy often turtles and loses to its deck."
    ),
    "sigrith_vs_auric#3": (
        "Auric's Counterattack plus Caldera's Fist punish weak melee: finish him with ranged and healthy units; when he charges into a tight formation (Shield Wall, Aura, Herald Protection/Vexillum absorbs), counterattack with everything. Killing him while he carries a relic or sits on husks opens claims."
    ),
    "sigrith_vs_auric#7": (
        "Auric walking deep into your lines is the chance: gang him with Battle Cry grants and ranged shots while Herald of Salvation's Protection 3 absorbs his Counterattack retaliations on your low-hp carriers, then finish with Smite (+5 lands even on a graze). His death drops a husk beside your units: a second claim. Rebounding Throw kills a wounded Knight from range; heal or pull back carriers under 6 hp. Shield/Ward on lethal hits to carriers saved 13-point swings. Keep the claimer still on the husk; park a second claimer beside it."
    ),
    "vorendal_vs_thundersteps#3": (
        "Thundersteps reach is about 15-19 inches (charge, surge, sandals); never leave a lone fragile denier or two expensive units adjacent in it unless he is exhausted; Thunderous Devastation plus Cleave kills two at once. Dreadheart's Presence cast by hand on Thundersteps or Muq'Tovor as it activates saves Vorendal; orders misfire on cheap units."
    ),
    "vorendal_vs_thundersteps#4": (
        "Defensive cluster works: let enemy melee walk in and exhaust, then Forced March or Brutal Outburst (each triggers Dreadful Command: a free Fallen attack) plus Corpse Explosion on a doomed own body beside wounded enemies turns them into kills. Every own defeat feeds enemy mastery: avoid near enemy 40."
    ),
    "vorendal_vs_thundersteps#6": (
        "Husk race decides this matchup: losses came on 3-4 enemy claims. Keep a cheap body near every open husk the enemy can reach (count Relentless Surge, Adrenaline Rush, Winged Sandals); check paths through Mire and Hazardous so a runner does not end short. A carrier or Seeker that falls leaves a husk: keep a second denier within 1 inch of it."
    ),
    "vorendal_vs_auric#1": (
        "R1 husks: fast units take far husks; Vorendal and Stitched Corpses reach nothing R1. Deathshroud Mire tall pieces wall paths (Ambush deploy and reinforcement routes): check exits. Reinforcements can deploy within 1in of an open husk to claim."
    ),
    "thundersteps_vs_vorendal#1": (
        "Corpse Explosion and Death's Call punish clusters of low-hp bodies; every cheap unit is mastery for him near 40; keep away from concealing terrain he can Ambush into."
    ),
    "thundersteps_vs_vorendal#3": (
        "Dreadheart's Presence stops your Seeker's attacks for one activation: expect it on the first big Seeker attack; Sestinar's Spell Immunity ignores Retribution, but Retribution kills 1-hp attackers like archers."
    ),
    "thundersteps_vs_vorendal#7": (
        "Relic carriers decided it: each carrier death cost 10 plus its cost, and he farmed low-hp carriers with archers and Forced March/Brutal Outburst. Swap relics to healthy units at Deploy (within 1 inch, unengaged) before they get low. A second Hunter's Sense moved my deck-out a round earlier, forcing me to attack into his cluster. Vorendal kill worked by lethal-hitting him before he activated (Persist exhausts him), then finishing with an Unstoppable/Adrenaline grant. After reaching 40, low-hp carriers next to his archers handed the lead straight back."
    ),
    "auric_vs_sigrith#3": (
        "Andravon discards and Enforce Balance punish held cards: cast Valorous Command / Rebounding Throw early; strike hardest once the enemy hand is empty."
    ),
    "auric_vs_sigrith#7": (
        "Led 20-10 after R1 claims, then deferred and let Sigrith's blob walk into my corner; Andravon discards plus two Wards and Shield fully prevented my key hits and Divine Retribution punished each. A relic-carrying Seeker in melee range of Revenants+Sigrith+Knight+Warfront dies in one round: carrier+Seeker death = 20-30 swing plus a husk claim. Keep Auric out of reach until the enemy hand is empty; strike only when their hand is 0. Totems become free +2 kills once the enemy is near 40."
    ),
}

# D section 1e: the wrong or misleading notes, as stored
AS2 = (
    "Armored Revenant (Counterattack + Riposte) retaliates on every hit or graze: attack it only with units that can "
    "survive the swing, or with ranged and spells."
)
INGOR = (
    "Lost 10-41 in R4 after leading 20-10 on two R1 claims. Both carriers stood within range of the Soulwhisperer "
    "(RNG 12) and In'Gor; Adrenaline Rush gave an extra shot and each carrier loss cost 16. In'Gor's Guardian's Aegis "
    "gives Resistance 1 to nearby allies, so weak spell damage (Choice of Brutality) shrinks."
)
UNCHECKABLE = {
    "VT1": "Death's Call hits only the enemy (all but Disciples and Sestinar are Fallen): hold it until several enemies "
    "are at 3 hp or less.",
    "VA4": "Dreadful Command: a damage spell (Forced March, Brutal Outburst swift, Corpse Explosion, Death's Call at 0 "
    "AP) grants each non-Seeker Fallen ally a move or attack, exhausted ones too.",
    "AS3": "Herald absorbs damage for allies within 3in: hitting its neighbours drains the Herald (it can die from "
    "absorbs). Knockback (Mauler, Horned Helmet) splits the web: use it first.",
    "AS1": "never send a lone unit or a relic carrier into reach of Herald (Protection 3, Vexillum 3in), Knight "
    "(Protection), Revenant and Sigrith (Smite); arrive together.",
    "VA6": "Carriers: move exposed carriers out of reach FIRST (Twinblades SPD 8 + charge, Rogarth Teleport/Dash, "
    "Valorous Command, Rebounding Throw).",
    "TV6": "Keep Thundersteps (and any carrier) out of Vorendal's charge/Teleport reach and off husks: "
    "charge+Fang+Brutal Outburst+Dreadful Command, or Teleport+Onslaught, take a 20-hp Seeker to near 0.",
    "AV4": "Martyr's Vexillum on a Dead-at-Arms absorbs killing blows for allies within 3 inches (twice cost a Seeker "
    "kill).",
    "VT5": "Win initiative first (bid a 5-7 card); Boots of Celerity Dash then Onslaught also works.",
    "LP": "Spell Immunity makes Londriel immune to Discharge/Twin Flames: push it forward with Fang of the Damned (2 "
    "attacks) to kill Polinore and carriers.",
    "PL": "Ring of Time Spell Recall plus a Runefold replay gave two free-ish channels in one activation.",
    "JL": "Liena to 40; Woe-Caster's Aegis (Resistance 1, Shield Wall) blunts POW 3 attacks to 0-2.",
    "PG": "Martyr's Vexillum absorbs (Vexillum redirects every hit/spell to the bearer, so aim the second spell at the "
    "bearer).",
}

REVENANT_NO_RIPOSTE = "Armored Revenant has no Riposte (its skills: Cleave, Counterattack)"
AEGIS_INGOR = "Guardian's Aegis is a relic, not In'Gor's: write it as a relic (only if claimed)"


class Recorded(unittest.TestCase):
    def test_as2_riposte_refused(self):
        refusals, n = F.check(AS2)
        self.assertEqual(refusals, [REVENANT_NO_RIPOSTE])
        self.assertEqual(n, 2)  # Counterattack (held) and Riposte

    def test_ingor_aegis_refused(self):
        refusals, n = F.check(INGOR)
        self.assertEqual(refusals, [AEGIS_INGOR])
        self.assertGreaterEqual(n, 2)  # Soulwhisperer RNG 12 (true) and the relic

    def test_the_rest_of_1e_stays_uncheckable(self):
        for code, text in UNCHECKABLE.items():
            with self.subTest(code):
                self.assertEqual(F.check(text)[0], [])

    def test_s_notes_never_refused(self):
        self.assertEqual(len(S_NOTES), 18)
        for key, text in S_NOTES.items():
            with self.subTest(key):
                self.assertEqual(F.check(text)[0], [])

    def test_s_notes_claims_counted(self):
        # "Auric's Counterattack" (held), "Sigrith (Smite)" is in AS1, "Rogarth (Dash)" is a partial name
        self.assertEqual(F.check(S_NOTES["auric_vs_vorendal#5"]), ([], 1))
        self.assertEqual(F.check(S_NOTES["sigrith_vs_auric#3"]), ([], 1))


class Forms(unittest.TestCase):
    def test_cost(self):
        self.assertEqual(
            F.check("Hold Ward of Valcaris (2) for the carrier."), (["Ward of Valcaris costs 3 echo, not 2"], 1)
        )
        self.assertEqual(F.check("Hold Ward of Valcaris (3) for the carrier."), ([], 1))
        self.assertEqual(F.check("Death's Call costs 4 echo."), (["Death's Call costs 5 echo, not 4"], 1))
        self.assertEqual(F.check("Armored Revenant (5 echo) blocks the lane."), ([], 1))
        # a unit's bare number is not read as its cost (copies, health: unsure)
        self.assertEqual(F.check("Armored Revenant (3) blocks the lane."), ([], 0))
        # costs that are not echo
        self.assertEqual(F.check("Hunter's Sense costs deck cards; Death's Call costs 2 AP."), ([], 0))

    def test_curly_apostrophes(self):
        self.assertEqual(F.check("In\u2019Gor\u2019s Guardian\u2019s Aegis shields the line."), ([AEGIS_INGOR], 1))
        self.assertEqual(F.check("Death\u2019s Call (5) clears it."), ([], 1))
        self.assertEqual(
            F.check("Death\u2019s Call deals 5 to each of them."),
            (["Death's Call does not deal 5 (its text: Deal 3 damage to each non-Fallen unit on the battlefield.)"], 1),
        )

    def test_spell_damage(self):
        self.assertEqual(F.check("Then Unmake (10 damage) the Seeker."), ([], 1))
        self.assertEqual(F.check("Liastrum Discharge deals 4 after a hit."), ([], 1))

    def test_relic_as_own(self):
        self.assertEqual(
            F.check("Rogarth, the Breaker (Boots of Celerity) reaches the far husk."),
            (["Boots of Celerity is a relic, not Rogarth, the Breaker's: write it as a relic (only if claimed)"], 1),
        )
        self.assertEqual(
            F.check("Woe-Caster's Guardian's Aegis blunts POW 3 attacks."),
            (["Guardian's Aegis is a relic, not Woe-Caster's: write it as a relic (only if claimed)"], 1),
        )
        # a relic named on its own, or carried, is not credited to the unit
        self.assertEqual(
            F.check("Give Guardian's Aegis to the Seeker; Rogarth, the Breaker (carrying Boots of Celerity)."), ([], 0)
        )

    def test_skill_presence_and_level(self):
        self.assertEqual(
            F.check("Rogarth, the Breaker (Teleport) jumps in."),
            (["Rogarth, the Breaker has no Teleport (its skills: Cleave, Dash, Devastate)"], 1),
        )
        self.assertEqual(
            F.check("Herald of Salvation (Protection 2) guards it."),
            (["Herald of Salvation has Protection 3, not Protection 2"], 1),
        )
        self.assertEqual(F.check("Herald of Salvation (Flying, Protection 3) guards it."), ([], 2))
        # a level written "Knockback 4", and a skill an item can give (Horned Helmet): the level is not checked
        self.assertEqual(F.check("Cabra Mauler (Knockback 4) pushes deniers."), ([], 1))
        self.assertEqual(F.check("Armored Revenant (Knockback 4) pushes deniers."), ([], 1))
        # Persist comes from Undying Will (Heartlock) for any Fallen ally
        self.assertEqual(F.check("Stitched Corpse (Persist) soaks a hit."), ([], 1))
        self.assertEqual(F.check("Armored Revenant has Riposte."), ([REVENANT_NO_RIPOSTE], 1))
        self.assertEqual(F.check("Armored Revenant's Riposte hurts."), ([REVENANT_NO_RIPOSTE], 1))
        self.assertEqual(F.check("Armored Revenant with Riposte hurts."), ([REVENANT_NO_RIPOSTE], 1))
        # "with" after a verb is the attacker's tool; "has no" is a true denial
        self.assertEqual(F.check("kill Armored Revenant with Riposte."), ([], 0))
        self.assertEqual(F.check("Rogarth, the Breaker has no Teleport."), ([], 0))
        # a skill whose own name starts with a card's ("Andravon's Protection") is not a possessive
        self.assertEqual(F.check("Andravon's Protection prevents 3."), ([], 0))
        # a qualifier makes the bracket conditional: not read
        self.assertEqual(F.check("Kar-Mamok (Shielded 2 while refreshed)."), ([], 0))
        self.assertEqual(F.check("Armored Revenant (Riposte, if equipped) and (DEF 14, after Fortify)."), ([], 0))
        self.assertEqual(F.check("Armored Revenant (DEF 14, when engaged)."), ([], 0))

    def test_stats(self):
        self.assertEqual(
            F.check("Armored Revenant (DEF 13) shrugs it off."), (["Armored Revenant has DEF 12, not DEF 13"], 1)
        )
        self.assertEqual(F.check("Soulwhisperer (RNG 12) and Dead-at-Arms SPD 6, Tarok Beast SPD 10 x3."), ([], 2))
        self.assertEqual(F.check("Kar-Mamok POW 6/4 Shielded 2."), ([], 1))
        self.assertEqual(F.check("Kar-Mamok POW 5/4 hits."), (["Kar-Mamok has POW 6/4, not POW 5/4"], 1))
        # not hit/graze (7, or 9 on a charge), and a stat with a modifier: not read
        self.assertEqual(F.check("Thundersteps POW 7/9 with Devastate 3"), ([], 0))
        self.assertEqual(F.check("Thundersteps (POW 7/9) and Thundersteps POW 7/9, Devastate 3."), ([], 0))
        self.assertEqual(F.check("Thundersteps (POW 7 +2 charge, knockback)"), ([], 0))
        self.assertEqual(F.check("Armored Revenant (12 HP) holds."), ([], 1))

    def test_skill_ap(self):
        self.assertEqual(F.check("Teleport (1 AP) the carrier out."), (["Teleport costs 2 AP, not 1 AP"], 1))
        self.assertEqual(F.check("Smite (2 AP) then Heal 3 (1 AP)."), ([], 2))
        # the AP a skill limits, and a free cast: not its cost
        self.assertEqual(F.check("Tragedy of the Wronged x2 Draining Presence (1 AP) - shoot it."), ([], 0))
        self.assertEqual(F.check("Onslaught (0 AP) after Valorous Command."), ([], 0))
        # Graft's own text names the AP of the action it gives ("up to 1AP"): not read
        self.assertEqual(F.check("Graft (2 AP) gives the attack."), ([], 0))

    def test_prefix_and_common_words(self):
        # "Gateway Guardian's Aegis" is not the relic Guardian's Aegis credited to anyone
        self.assertEqual(F.check("Gateway Guardian's Aegis talk is wrong."), ([], 0))
        # a partial name ("Herald") is not a card
        self.assertEqual(F.check("Herald (Protection 1) absorbs."), ([], 0))
        # a card that is also a word is read only after a word, as game_plan.card_names_in does
        self.assertEqual(F.check("Unmake (4 damage) the Seeker."), ([], 0))
        self.assertEqual(
            F.check("Cast Unmake (4 damage) on the Seeker."),
            (["Unmake does not deal 4 (its text: Deal 10 damage to a unit.)"], 1),
        )
        # Divine Retribution is a skill, not the card Retribution
        self.assertEqual(F.check("Sigrith triggers Divine Retribution (2)."), ([], 0))

    def test_both_seats(self):
        text = "Auric Evenhand (Counterattack) versus Armored Revenant (Riposte) and Sigrith (Smite)."
        self.assertEqual(F.check(text), ([REVENANT_NO_RIPOSTE], 3))

    def test_checked_line(self):
        self.assertEqual(F.checked_line(3), "checked 3 card facts; the rest is not checkable here")
        self.assertEqual(F.checked_line(1), "checked 1 card fact; the rest is not checkable here")


class Review2(unittest.TestCase):
    """The step-2 review (content findings 1, 2 and 6): true notes that were refused, false ones that passed."""

    def test_current_health_is_not_the_printed_stat(self):
        # a health figure at or below the printed HP, with no wording that claims the printed stat: current health
        for text in (
            "Nar'Tak (1 HP) is a 20-point swing.",
            "Vorendal (6 HP) fled to the corner.",
            "In'Gor HP 6 left after round 2.",
            "In'Gor HP 6 by round 3 and he died.",
            "Auric (8 HP) died to archers.",
            "Vorendal (HP 6) was finished.",
            "Sigrith (wounded, 6 HP) retreated.",
            "Thundersteps (Devastate 3) wipes Twinblades Skirmisher (7 HP).",
            "Vorendal has 6 HP after the charge.",
        ):
            with self.subTest(text):
                self.assertEqual(F.check(text)[0], [])

    def test_health_above_the_printed_or_claimed_as_printed(self):
        self.assertEqual(F.check("In'Gor (20 HP) is sturdy."), (["In'Gor, the Spiritbound has HP 16, not HP 20"], 1))
        self.assertEqual(F.check("In'Gor has HP 12."), (["In'Gor, the Spiritbound has HP 16, not HP 12"], 1))
        self.assertEqual(F.check("In'Gor HP 12 on the card."), (["In'Gor, the Spiritbound has HP 16, not HP 12"], 1))
        # a full stat line is the printed card
        self.assertEqual(
            F.check("Kill the Armored Revenant (6 HP, DEF 12) first."),
            (["Armored Revenant has HP 12, not HP 6"], 2),
        )
        self.assertEqual(F.check("Kill the Armored Revenant (12 HP, DEF 12) first."), ([], 2))
        self.assertEqual(F.check("In'Gor has HP 16."), ([], 1))

    def test_costs_in_points_are_not_echo(self):
        for text in (
            "Losing Thundersteps costs 20 VP.",
            "A dead Thundersteps costs 15 points.",
            "Thundersteps costs 2 relic claims.",
            "Thundersteps costs 15 mastery when he dies.",
            "A dead Thundersteps costs 15 pts.",
        ):
            with self.subTest(text):
                self.assertEqual(F.check(text), ([], 0))

    def test_lower_case_stat_words(self):
        self.assertEqual(F.check("Soulwhisperer has range 8."), (["Soulwhisperer has RNG 12, not RNG 8"], 1))
        self.assertEqual(F.check("Soulwhisperer has range 12."), ([], 1))
        self.assertEqual(F.check("Deadeye Archer rng 12 shoots."), (["Deadeye Archer has RNG 8, not RNG 12"], 1))
        self.assertEqual(F.check("Thundersteps pow 3 is weak."), (["Thundersteps has POW 7/3, not POW 3"], 1))
        self.assertEqual(F.check("Soulwhisperer (range 8) shoots."), (["Soulwhisperer has RNG 12, not RNG 8"], 1))
        # lower-case health stays unread (a unit's current health is usually written so)
        self.assertEqual(F.check("In'Gor has 6 hp."), ([], 0))
        # a conditional stat is not read
        self.assertEqual(F.check("Thundersteps POW 9 charging."), ([], 0))
        self.assertEqual(F.check("Thundersteps power 9 on a charge."), ([], 0))
        # "charges" is a verb here, not a condition
        self.assertEqual(F.check("Thundersteps POW 6/3 charges."), (["Thundersteps has POW 7/3, not POW 6/3"], 1))

    def test_plural_unit_names(self):
        self.assertEqual(F.check("Deadeye Archers (RNG 12) shoot."), (["Deadeye Archer has RNG 8, not RNG 12"], 1))
        self.assertEqual(
            F.check("Twinblades Skirmishers (Riposte) parry."),
            (["Twinblades Skirmisher has no Riposte (its skills: Hit and Run, Onslaught)"], 1),
        )
        self.assertEqual(F.check("Deadeye Archers (RNG 8) shoot."), ([], 1))

    def test_hyphen_echo(self):
        self.assertEqual(F.check("Death's Call is a 3-echo spell."), (["Death's Call costs 5 echo, not 3"], 1))
        self.assertEqual(F.check("Death's Call (3-echo) sweeps."), (["Death's Call costs 5 echo, not 3"], 1))
        self.assertEqual(F.check("Hold the 3-echo Death's Call."), (["Death's Call costs 5 echo, not 3"], 1))
        self.assertEqual(F.check("Death's Call is a 5-echo spell."), ([], 1))

    def test_damage_with_a_comparison_is_not_read(self):
        # "deals 2 more" is a difference, not the card's figure
        self.assertEqual(F.check("Corpse Explosion deals 2 more than you think."), ([], 0))
        self.assertEqual(F.check("Corpse Explosion deals 2 extra to a wounded unit."), ([], 0))
        self.assertEqual(
            F.check("Corpse Explosion deals 2 to each."),
            (["Corpse Explosion does not deal 2 (its text: Deal 3 damage to all other units within 3 inches.)"], 1),
        )

    def test_a_card_credited_to_the_wrong_seeker(self):
        self.assertEqual(
            F.check("In'Gor's Corpse Explosion wiped the line."),
            (["Corpse Explosion is not in In'Gor, the Spiritbound's deck (it is in Vorendal, the Dreadheart's)"], 1),
        )
        self.assertEqual(F.check("Vorendal's Corpse Explosion wiped the line."), ([], 1))
        self.assertEqual(F.check("In'Gor's Soulwhisperer shot the carrier."), ([], 1))
        # a skill or a relic after the possessive is read as before
        self.assertEqual(F.check("Griza's Spirit Master 1 summons."), ([], 1))


class NoData(unittest.TestCase):
    def tearDown(self):
        F.reset()

    def test_absent_data_checks_nothing(self):
        F.reset()
        with mock.patch.object(G, "db", return_value={}):
            self.assertEqual(F.check(AS2), ([], 0))

    def test_unreadable_data_checks_nothing(self):
        F.reset()
        with mock.patch.object(G, "db", side_effect=OSError("gone")):
            self.assertEqual(F.check(AS2), ([], 0))

    def test_empty_text(self):
        self.assertEqual(F.check(""), ([], 0))
        self.assertEqual(F.check(None), ([], 0))


# every refusal the checker makes on the 72 planeval games' plans and all lessons notes, each verified by hand
SWEEP_EXPECTED = {
    ("lessons", REVENANT_NO_RIPOSTE),
    ("lessons", AEGIS_INGOR),
    ("lessons_write", REVENANT_NO_RIPOSTE),
    ("lessons_write", AEGIS_INGOR),
}


@unittest.skipUnless(os.environ.get("AGENT_BRIDGE_PLANEVAL_DIR"), "AGENT_BRIDGE_PLANEVAL_DIR not set")
class Sweep(unittest.TestCase):
    def test_every_recorded_note_and_plan(self):
        base = Path(os.environ["AGENT_BRIDGE_PLANEVAL_DIR"])
        texts = []
        store = json.loads((base / "lessons" / "lessons.json").read_text(encoding="utf-8"))
        for group in ("matchups", "archive"):
            notes = store.get(group) or {}
            for entries in notes.values() if isinstance(notes, dict) else [notes]:
                texts += [("lessons", e.get("text", "")) for e in entries]
        for f in sorted(glob.glob(str(base / "games" / "*" / "agent_trail_*.jsonl"))):
            for line in Path(f).read_text(encoding="utf-8").splitlines():
                try:
                    r = json.loads(line)
                except ValueError:
                    continue
                a = r.get("args")
                if not isinstance(a, dict) or not a.get("text"):
                    continue
                if r.get("kind") == "plan" and a.get("event") in ("write", "amend"):
                    texts.append(("plan", a["text"]))
                elif r.get("kind") == "lessons":
                    texts.append(("lessons_write", a["text"]))
        self.assertGreater(len(texts), 400)
        got = {(kind, s) for kind, t in texts for s in F.check(t)[0]}
        self.assertEqual(got, SWEEP_EXPECTED)


if __name__ == "__main__":
    unittest.main()
