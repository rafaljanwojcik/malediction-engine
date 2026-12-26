"""S319 (step 7 triage, fix round 7b: core.py items left after fixV7 / fixE7 / fixP7 / fixN7).

- 1: the DECK CLOCK block says a far-off deck end (more than game_plan.DECK_END_NEAR rounds away) as one neutral line
  of the counts, with no Refresh round and no win-path words; within 2 rounds the exact Refresh statement stays;
- 2 (M29, Python half): the engine's price-cut note on the cast line ("price 0: 1 - 1 Arcane terrain") and Pray's echo
  line ("Pray: <card> -- Red gains N echo (...)") are passed through; a Refresh in the same plan is said as the
  Refresh, never as "not itemised (Pray, ...)";
- 3 (M22, Python half): "Resistance N applies" for a Resistance granted "during this activation" is said only with
  that limit (a roll read with a snapshot taken in the granting activation);
- 4 (L1 order): the channel's "[spell] <seat>'s <card> targets ..." line now comes before the engine's cast line and
  the effect lines; the cast readers still see one paid cast;
- D15 (engine roll note): the "(POW 4 + 2 from modifiers)" note stays beside the damage, before a Resistance tail.

Recorded text: scripts/cache/planeval5/games (000 p1 out/4.txt and out/1000.txt clock dicts; 018 p2 l44 Liastrum
Stride; 015 p1 l90 Pray + R5 Refresh; 000 p1 Chimer Improvement grant line; 001 p1 roll lines). The engine's new
lines (S318) are built from lua/effects/spells.lua Spells.discount_note and lua/effects/skills.lua pray_aoe.

    python -m unittest tests.test_s319_triage7b   (from scripts/agent_bridge)
"""

from __future__ import annotations

import copy
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
sys.path.insert(0, str(Path(__file__).resolve().parent))
from core import Core  # noqa: E402
from test_core import Fake, menu  # noqa: E402

# 000_liena_jonru_s7001_planp1 player1 out/4.txt (setup, round 1): the clock that printed "R13" / "R9" at setup
CK_SETUP = {
    "first_short": "opp",
    "initiative": "player1",
    "margin_rounds": 4,
    "me": {"deck": 30, "earlier_after": 2, "need": 2, "opening_draw": 7, "short_round": 13},
    "opp": {"deck": 30, "earlier_after": 3, "need": 3, "opening_draw": 7, "short_round": 9},
}
# 000 p1 out/1000.txt (late game): this seat short first at R9
CK_LATE = {
    "first_short": "me",
    "initiative": "player2",
    "margin_rounds": 1,
    "me": {"deck": 8, "earlier_after": 3, "need": 3, "short_round": 9},
    "opp": {
        "deck": 7,
        "deck_takers": ["Call Spellbound (E2; by its text)", "Choice of Brutality (seen played: discard)"],
        "earlier_after": 2,
        "extra_draws": ["Trial of Stone (seen played: discard)"],
        "need": 2,
        "short_round": 10,
    },
}


def v_at(rnd, phase="action", m=0, o=0):
    return {"phase": phase, "round": rnd, "me": {"mastery": m}, "opp": {"mastery": o}}


class TestDeckClockFar(unittest.TestCase):
    def test_setup_far_deck_end_is_one_neutral_line(self):
        s = Core(Fake([]))._clock_line(copy.deepcopy(CK_SETUP), v_at(1, "setup"))
        self.assertNotIn("\n", s)
        for bad in ("R13", "R9", "R12", "R8", "short", "wins", "loses", "Refresh("):
            self.assertNotIn(bad, s, s)
        self.assertIn("deck 30", s)
        self.assertTrue(s.startswith("DECK CLOCK"), s)

    def test_mid_game_far_is_neutral_too_and_raises_no_alarm(self):
        c = Core(Fake([]))
        s = c._clock_line(copy.deepcopy(CK_LATE), v_at(5, m=10, o=20))
        self.assertNotIn("R9", s)
        self.assertNotIn("!!!", s)
        self.assertIsNone(c.deck_alarm)
        self.assertIn("deck 8", s)
        self.assertIn("deck 7", s)

    def test_near_keeps_the_exact_refresh_statement(self):
        c = Core(Fake([]))
        s = c._clock_line(copy.deepcopy(CK_LATE), v_at(7, m=10, o=20))
        self.assertIn("short at the R9 Refresh", s)
        self.assertIn("!!! DECK: you come up short at the R9 Refresh before the enemy", s)
        self.assertIsNotNone(c.deck_alarm)
        # exactly DECK_END_NEAR (2) rounds away still counts as near
        s2 = Core(Fake([]))._clock_line(copy.deepcopy(CK_SETUP), v_at(7))
        self.assertIn("short at the R9 Refresh", s2)


class TestDeckEndBlocksFar(unittest.TestCase):
    """The DECK END block and RACE's deck clauses carry the same win-path words: only within 2 rounds too."""

    def render(self, rnd, first):
        from test_core import VIEW
        from test_r13 import view

        ck = {
            "me": {"deck": 20, "need": 2, "short_round": 13 if first != "me" else 9},
            "opp": {"deck": 8, "need": 2, "short_round": 9 if first != "me" else 13},
            "first_short": first,
            "margin_rounds": 4,
        }
        rc = {"me": {"mastery": 20, "need": 20}, "opp": {"mastery": 25, "need": 15}}
        ad = Fake([menu(1)])
        ad.view_data = view(
            round=rnd, me=dict(VIEW["me"], mastery=20), opp=dict(VIEW["opp"], mastery=25), clock=ck, race=rc
        )
        return Core(ad).wait_for_turn(1)

    def test_far_has_no_race_clause(self):
        self.assertNotIn("comes up short first (R9 Refresh)", self.render(3, "opp"))
        self.assertIn("comes up short first (R9 Refresh)", self.render(7, "opp"))

    def test_far_has_no_deck_end_block_with_its_facts(self):
        from test_core import VIEW
        from test_r13b import CLOCK_BOTH, race, view

        def out(rnd):
            ad = Fake([dict(menu(1), round=rnd)])
            ad.view_data = view(
                round=rnd,
                me=dict(VIEW["me"], mastery=20),
                opp=dict(VIEW["opp"], mastery=25),
                clock=CLOCK_BOTH,
                race=race(),
            )
            return Core(ad).wait_for_turn(1)

        self.assertNotIn("DECK END", out(6))  # R12 is 6 rounds away
        self.assertIn("DECK END (R12 Refresh", out(10))

    def test_far_has_no_alarm(self):
        out = self.render(3, "me")
        self.assertNotIn("DECK END", out)
        self.assertNotIn("!!! DECK", out)
        self.assertIn("!!! DECK: you come up short at the R9 Refresh", self.render(7, "me"))


# 018_polinore_londriel_s7301_planp1 player2 l44: "ECHO 4 -> 4 (net 0: -1 Liastrum Stride, +1 not itemised by the
# events (Pray, a refund, a cut price))"; the engine's cast line now carries the cut (Spells.discount_note), and the
# held target line comes before it (fixV7 L1-order)
STRIDE = [
    "[spell] Blue casts Liastrum Stride (channel)",
    "[spell] Blue's Liastrum Stride targets M3 (Gateway Guardian)",
    "Blue casts Liastrum Stride on Gateway Guardian (price 0: 1 - 1 Arcane terrain).",
]
# 015_thundersteps_vorendal_s7202_planp2 player1 l90: ["decline", "skill Pray", "end"] read "ECHO 7 -> 19 (gained
# 12)" across the R5 Refresh; Pray's own line now (effects/skills.lua pray_aoe)
PRAY = 'Pray: Primal Totem -- Red gains 2 echo (2 other allies within 3").'
PACT = [
    "[spell] Red casts Pact of Demise (channel) on M5 (Brighthold Custodian), E1 (Twinblades Skirmisher)",
    "Red casts Pact of Demise on Brighthold Custodian, Twinblades Skirmisher.",
]


class TestEchoNotes(unittest.TestCase):
    def core(self, seat, e1, rnd=None):
        c = Core(Fake([menu(1)]))
        c.seat = seat
        c.wait_for_turn(1)
        c.echo_now = e1
        if rnd is not None:
            c.round_now = rnd
        return c

    def test_m29_the_cut_note_is_passed_through(self):
        c = self.core("player2", 4)
        out = c._plan_outcome(["activate M3", "cast Liastrum Stride on M3"], 4, {}, "M3", menu(2), evs=STRIDE)
        self.assertIn("ECHO 4 -> 4 (net 0: Liastrum Stride (price 0: 1 - 1 Arcane terrain))", out)
        self.assertNotIn("not itemised", out)
        self.assertNotIn("-0 ", out)

    def test_m29_a_partial_cut_keeps_spent_and_names_it(self):
        c = self.core("player2", 3)
        evs = [
            "[spell] Blue casts Rewrite Destiny (channel)",
            "Blue casts Rewrite Destiny (price 1: 2 - 1 Spell Focus).",
        ]
        out = c._plan_outcome(["cast Rewrite Destiny"], 4, {}, "M3", menu(2), evs=evs)
        self.assertIn("ECHO 4 -> 3 (spent 1", out)
        self.assertNotIn("not itemised", out)

    def test_m29_pray_and_the_refresh_apart(self):
        c = self.core("player1", 19, rnd=5)
        out = c._plan_outcome(["decline", "skill Pray", "end"], 7, {}, "M5", menu(2), round0=4, evs=[PRAY])
        self.assertIn("ECHO 7 -> 19 (gained 12: +2 Pray, +10 the R5 Refresh (R4 ended in this plan))", out)
        self.assertNotIn("not itemised", out)

    def test_m29_control_a_plain_refresh_gain_alone_keeps_gained(self):
        c = self.core("player1", 17, rnd=5)
        out = c._plan_outcome(["skill Pray", "end"], 7, {}, "M5", menu(2), round0=4, evs=[])
        self.assertIn("ECHO 7 -> 17 (gained 10)", out)

    def test_m29_across_refresh_a_pray_before_the_cast_is_named(self):
        c = Core(Fake([]))
        c.seat, c.round_now = "player1", 5
        out = c._echo_across_refresh(4, 14, 4, [PRAY, *PACT])
        self.assertEqual(
            out,
            "ECHO 4 -> 4 (spent 2: Pact of Demise; +2 Pray before it), then 4 -> 14 (+10 after the cast: R4 ended and "
            "the R5 Refresh came in this plan)",
        )

    def test_m29_across_refresh_a_pray_after_the_cast_is_named(self):
        c = Core(Fake([]))
        c.seat, c.round_now = "player1", 5
        out = c._echo_across_refresh(4, 14, 4, [*PACT, PRAY])
        self.assertEqual(
            out,
            "ECHO 4 -> 2 (spent 2: Pact of Demise), then 2 -> 14 (+12 after the cast: +2 Pray, +10 as R4 ended and "
            "the R5 Refresh came in this plan)",
        )

    def test_m29_control_the_recorded_pact_line_is_unchanged(self):
        c = Core(Fake([]))
        c.seat, c.round_now = "player1", 5
        self.assertEqual(
            c._echo_across_refresh(4, 12, 4, PACT),
            "ECHO 4 -> 2 (spent 2: Pact of Demise), then 2 -> 12 (+10 after the cast: R4 ended and the R5 Refresh came "
            "in this plan)",
        )


class TestTargetsLineOrder(unittest.TestCase):
    def test_l1_the_new_order_is_one_paid_cast(self):
        c = Core(Fake([]))
        c.seat = "player2"
        casts = c._cast_lines(STRIDE)
        self.assertEqual([x[3] for x in casts], ["Liastrum Stride"])
        self.assertEqual(c._unpaid_cast(("liastrum stride", 0, True), STRIDE), (None, True))


# 000_liena_jonru_s7001_planp1: "[Chimer Improvement] Preserved Atrocity gains Resistance 2 during this activation";
# the roll line's raw engine form (001 p1: "... vs Mad Jonru, Starving Maw — d20=10 + acc=3 = 13 vs def=12 → hit,
# damage=5")
GRANT = "[Chimer Improvement] Preserved Atrocity gains Resistance 2 during this activation"
ROLL = "Red Sek'Takar, Scarred Arsonist vs Preserved Atrocity — d20=10 + acc=3 = 13 vs def=12 → hit, damage=5"


class TestScopedResistance(unittest.TestCase):
    def test_m22_a_granted_for_one_activation_resistance_says_its_limit(self):
        c = Core(Fake([]))
        c.units_now = {"E3": {"card": "Preserved Atrocity", "skills": "Resistance 2", "active": True}}
        c._rolled_damage([GRANT])  # seen earlier in the game
        out = c._rolled_damage([ROLL])
        self.assertNotIn("Resistance 2 applies;", out[0] + ";")
        # AMENDED S320 (triage8 L-P3: "applies only inside ..." read as "does not apply" on a hit inside that activation)
        self.assertIn(
            "Resistance 2 (Chimer Improvement) applies during the activation it was granted in, and ends with it",
            out[0],
        )

    def test_m22_control_a_lasting_resistance_keeps_applies(self):
        c = Core(Fake([]))
        c.units_now = {"E3": {"card": "Preserved Atrocity", "skills": "Resistance 2"}}
        out = c._rolled_damage([ROLL])
        self.assertTrue(out[0].endswith("rolled damage 5; Resistance 2 applies"), out[0])


class TestRollNoteOrder(unittest.TestCase):
    def test_d15_the_pow_note_stays_by_the_damage(self):
        c = Core(Fake([]))
        c.units_now = {"E3": {"card": "Preserved Atrocity", "skills": "Resistance 2"}}
        out = c._rolled_damage([ROLL + " (POW 3 + 2 from modifiers)"])
        self.assertTrue(
            out[0].endswith("rolled damage 5 (POW 3 + 2 from modifiers); Resistance 2 applies"),
            out[0],
        )


if __name__ == "__main__":
    unittest.main()
