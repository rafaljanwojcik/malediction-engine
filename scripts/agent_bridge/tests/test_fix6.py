"""Fix round 6 (the independent verification of fix round 5: scratchpad review s5_verify.md): the two halves of
one_defeat_to_40's metric apart (P1b, P1c), "every own defeat ends the game" shown past the game cap (3c), the free
cast by Expropriate (P6b), summary.layers' general_hints from what runs (P9b).

python -m unittest scripts.agent_bridge.tests.test_fix6
"""

from __future__ import annotations

import os
import sys
import unittest
from pathlib import Path
from unittest import mock

HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(Path(__file__).resolve().parent))
import core as C  # noqa: E402
from core import Core  # noqa: E402
from test_core import Fake, menu  # noqa: E402
from test_strategy import On, hint_lines, view  # noqa: E402

GRIZA = {"id": "M2", "card": "Griza, Lingering Wound", "mine": True, "seeker": True, "hp": 14, "max_hp": 14, "x": 6,
         "z": 6, "defeat": "defeat: enemy +10, you -10 (back to your Seeker zone)"}  # fmt: skip
DEFILER = {"id": "M3", "card": "Barrow Defiler", "mine": True, "hp": 7, "max_hp": 7, "x": 8, "z": 8,
           "defeat": "defeat: enemy +5"}  # fmt: skip
ROGARTH = {"id": "E7", "card": "Rogarth, the Breaker", "mine": False, "hp": 7, "max_hp": 7, "x": 9, "z": 9,
           "defeat": "defeat: you +10"}  # fmt: skip
MASHR = {"id": "E8", "card": "Mashr", "mine": False, "hp": 6, "max_hp": 6, "x": 9, "z": 3, "defeat": "defeat: you +4"}


def board(opp, rnd, me=20, knight=True, defiler=True, enemies=False):
    """M1 Knight (+3), M2 Griza (+10, Seeker), M3 Barrow Defiler (+5); with `enemies`, E7 (+10 to you) and E8 (+4)."""
    v = view(rnd=rnd)
    v["opp"]["mastery"], v["me"]["mastery"] = opp, me
    if knight:
        v["units"][0].update(defeat="defeat: enemy +3")
    else:
        v["units"].pop(0)  # M1 defeated: gone from the view
    v["units"].append(dict(GRIZA))
    if defiler:
        v["units"].append(dict(DEFILER))
    if enemies:
        v["units"] += [dict(ROGARTH), dict(MASHR)]
    return v


class Walk(On):
    def setUp(self):
        super().setUp()
        self.only("one_defeat_to_40")

    def walk(self, boards):
        """One reply a round (each board its own round): the hint lines of each reply."""
        c = self.core([menu(i) for i in range(1, len(boards) + 3)], boards[0])
        out = [hint_lines(c.wait_for_turn(1))]
        for b in boards[1:]:
            c.adapter.queue.pop(0)
            c.adapter.view_data = b
            out.append(hint_lines(c.wait_for_turn(1)))
        return c, out


class TestMetricHalvesApart(Walk):
    """P1b / P1c: each half of the metric (every own unit reaches the win total; the cheapest that does) moves alone."""

    def test_every_unit_with_the_same_cheapest(self):
        # R3 enemy 30: M2 (+10) reaches it, M1 (+3) not. R4: M1 has fallen (+3: 33); M2 is every unit now, still +10
        c, got = self.walk([board(30, 3, defiler=False), board(33, 4, knight=False, defiler=False)])
        self.assertEqual(len(got[0]), 1, got)
        self.assertIn("only M2 of yours reaches it", got[0][0])
        self.assertEqual(len(got[1]), 1, got)
        self.assertIn("one defeat of your M2 (Griza, Lingering Wound, +10) gives the enemy 43", got[1][0])
        self.assertNotIn("not every unit", got[1][0])

    def test_a_cheaper_unit_still_not_every_unit(self):
        # R3 enemy 30: only M2 (+10). R4 enemy 35: M3 (+5) too, M1 (+3) still not: cheaper, not every
        c, got = self.walk([board(30, 3), board(35, 4)])
        self.assertIn("only M2 of yours reaches it", got[0][0])
        self.assertEqual(len(got[1]), 1, got)
        self.assertIn("one defeat of your M3 (Barrow Defiler, +5) gives the enemy 40", got[1][0])
        self.assertIn("only M3, M2 of yours reach it", got[1][0])


class TestEveryDefeatEndsTheGame(Walk):
    """3c: the hint's game cap of 4 (shared by the gain and the risk side) was spent, and the enemy at 37, where every
    own defeat ends the game, showed nothing."""

    def test_past_the_game_cap(self):
        # the verifier's sequence (enemy, me): gain at me 30 (E7 +10), risk at 30 (M2 +10), gain at me 36 (E8 +4: every
        # enemy unit), risk at 35 (M3 +5): the cap's 4; then the enemy at 37 (every own unit, M1 +3) and 38
        seq = [(28, 30), (30, 31), (32, 36), (35, 36), (37, 36), (38, 36)]
        c, got = self.walk([board(o, r + 1, me=m, enemies=True) for r, (o, m) in enumerate(seq)])
        self.assertEqual([len(x) for x in got], [1, 1, 1, 1, 1, 0], got)
        self.assertTrue(got[0][0].startswith("NOTE: you 30/40"), got[0])
        self.assertTrue(got[1][0].startswith("NOTE: the enemy 30/40"), got[1])
        self.assertTrue(got[2][0].startswith("NOTE: you 36/40"), got[2])
        self.assertTrue(got[3][0].startswith("NOTE: the enemy 35/40"), got[3])
        self.assertIn("NOTE: the enemy 37/40: one defeat of your M1 (Knight, +3) gives the enemy 40", got[4][0])
        self.assertNotIn("not every unit", got[4][0])
        self.assertEqual(c.summary()["hints"], {"one_defeat_to_40": 5})

    def test_the_other_lines_keep_the_cap(self):
        # the cap spent as above; then a cheaper own unit that is still not every unit (M4 +4 at 36), a cheaper enemy
        # unit for the gain (E9 +3 at me 37): neither is shown; every own unit at 37: shown
        seq = [(28, 30), (30, 31), (32, 36), (35, 36)]
        boards = [board(o, r + 1, me=m, enemies=True) for r, (o, m) in enumerate(seq)]
        b = board(36, 5, me=37, knight=False, enemies=True)
        b["units"].append({"id": "M4", "card": "Mashr", "mine": True, "hp": 6, "max_hp": 6, "x": 2, "z": 2,
                           "defeat": "defeat: enemy +4"})  # fmt: skip
        b["units"].append({"id": "M5", "card": "Knight", "mine": True, "hp": 6, "max_hp": 6, "x": 3, "z": 3,
                           "defeat": "defeat: enemy +3"})  # fmt: skip
        b["units"].append({"id": "E9", "card": "Knight", "mine": False, "hp": 6, "max_hp": 6, "x": 9, "z": 1,
                           "defeat": "defeat: you +3"})  # fmt: skip
        boards.append(b)
        b2 = board(37, 6, me=37, knight=False, enemies=True)
        b2["units"] += [dict(x) for x in b["units"][-3:]]
        boards.append(b2)
        c, got = self.walk(boards)
        self.assertEqual([len(x) for x in got], [1, 1, 1, 1, 0, 1], got)
        self.assertIn("NOTE: the enemy 37/40: one defeat of your M5 (Knight, +3) gives the enemy 40", got[5][0])
        self.assertNotIn("not every unit", got[5][0])

    def test_never_twice_in_a_round_nor_for_the_same_state(self):
        # R3 enemy 35 with M2 (+10) and M3 (+5) only: every own unit; then, the same round, M1 (+3) is there and the
        # enemy at 37: every unit still, a cheaper one: not shown again this round; R4, R5 unchanged: nothing
        c, got = self.walk([board(35, 3, knight=False), board(37, 3), board(37, 3), board(37, 4), board(38, 5)])
        self.assertEqual([len(x) for x in got], [1, 0, 0, 0, 0], got)
        self.assertIn("one defeat of your M3 (Barrow Defiler, +5) gives the enemy 40", got[0][0])

    def test_after_two_higher_lines_in_the_next_reply(self):
        # the cap spent; two LOW HEALTH facts (priority 100, above the hint's 95) take the reply's two lines; the
        # every-unit line is the next reply's, the same round
        self.only("one_defeat_to_40", "low_health")
        v = board(37, 3, defiler=False)
        v["units"][0].update(carrier=True, hp=4, max_hp=12, defeat="defeat: enemy +3, you -10")
        next(u for u in v["units"] if u["id"] == "M2").update(hp=6)
        piles = {"piles": True, "standard": True, "cards": [{"card": "Twin Flames", "n": 3, "left": 2}]}
        c = self.core([menu(1), menu(2), menu(3)], v, query_reply={"deck": piles})
        c.hint_counts["one_defeat_to_40"] = C.HINTS["one_defeat_to_40"].cap_game
        got = hint_lines(c.wait_for_turn(1))
        self.assertEqual(len(got), 2, got)
        self.assertTrue(all(x.startswith("LOW HEALTH: ") for x in got), got)
        c.adapter.queue.pop(0)
        got = hint_lines(c.wait_for_turn(1))
        self.assertEqual(len(got), 1, got)
        self.assertIn("NOTE: the enemy 37/40: one defeat of your M1 (Knight, +3) gives the enemy 40", got[0])
        c.adapter.queue.pop(0)
        self.assertEqual(hint_lines(c.wait_for_turn(1)), [])

    def test_walk_28_to_39(self):
        # own units +3 (M1), +10 (M2, the Seeker), +5 (M3), the enemy 28 .. 39, one reply a round: a line at 30 (M2), 35
        # (M3), 37 (every unit, M1); never again while the state stays
        opp = list(range(28, 40))
        c, got = self.walk([board(o, r + 1) for r, o in enumerate(opp)])
        fired = [o for o, x in zip(opp, got, strict=True) if x]
        self.assertEqual(fired, [30, 35, 37], got)
        self.assertTrue(all(len(x) <= 1 for x in got), got)
        by = dict(zip(opp, got, strict=True))
        self.assertIn("one defeat of your M2 (Griza, Lingering Wound, +10) gives the enemy 40", by[30][0])
        self.assertIn("only M2 of yours reaches it", by[30][0])
        self.assertIn("one defeat of your M3 (Barrow Defiler, +5) gives the enemy 40", by[35][0])
        self.assertIn("only M3, M2 of yours reach it", by[35][0])
        self.assertIn("one defeat of your M1 (Knight, +3) gives the enemy 40", by[37][0])
        self.assertNotIn("not every unit", by[37][0])
        self.assertEqual(c.summary()["hints"], {"one_defeat_to_40": 3})

    def test_walk_28_to_39_after_the_cap(self):
        # the same walk with the hint's game cap already spent: only the every-unit line (37) shows
        c, _ = self.walk([board(30, 1, defiler=False)])
        c.hint_counts["one_defeat_to_40"] = C.HINTS["one_defeat_to_40"].cap_game
        opp = list(range(28, 40))
        got = []
        for r, o in enumerate(opp):
            c.adapter.queue.append(menu(100 + r))
            c.adapter.queue.pop(0)
            c.adapter.view_data = board(o, r + 2)
            got.append(hint_lines(c.wait_for_turn(1)))
        self.assertEqual([o for o, x in zip(opp, got, strict=True) if x], [37], got)


# the engine's line for a free replay (lua/effects/jonru_spells.lua JonruSpells.expropriate_replay: "[Expropriate] "
# .. seat .. " plays " .. name .. " without spending echo.", the seat by GameLog.seat = Bridge.seat_word, the seat's
# colour; pinned by spec/s223_jonru_expropriate_spec.lua FX7). No recorded game has the line (none of the recorded games
# under scripts/cache played Expropriate's replay). The cast line after it: agent_view.lua AB.spell_cast_line's shape.
EXPROPRIATE_RAW = [
    "[Expropriate] Red plays Healing Light without spending echo.",
    "Expropriate: Red plays Healing Light from Blue's discard pile",
    "[spell] Red casts Healing Light (channel) on M1 (Knight)",
    "Red casts Healing Light on Knight.",
]


class TestEchoAcrossTheRefreshExpropriate(unittest.TestCase):
    """P6b: a card Expropriate replays costs no echo."""

    def core(self):
        c = Core(Fake([]))
        c.seat, c.round_now = "player1", 5
        return c

    def test_a_replay_costs_nothing(self):
        out = self.core()._echo_across_refresh(1, 11, 4, EXPROPRIATE_RAW)
        self.assertEqual(
            out,
            "ECHO 1 -> 1 (spent 0: Healing Light (free)), then 1 -> 11 (+10 after the cast: R4 ended and the R5 Refresh "
            "came in this plan)",
        )

    def test_the_other_seats_replay_frees_nothing(self):
        evs = [EXPROPRIATE_RAW[0].replace("Red", "Blue")] + EXPROPRIATE_RAW[1:]
        self.assertIsNone(self.core()._echo_across_refresh(1, 11, 4, evs), "1 - 2 < 0: no figure")


class TestLayersGeneralOffByName(On):
    """P9b: general_hints says what runs: every general hint turned off by name runs none."""

    def test_every_general_hint_off_by_name(self):
        c = Core(Fake([]))
        c.my_seeker = "griza"
        general = sorted(n for n, h in C.HINTS.items() if h.group == "general")
        with mock.patch.dict(os.environ, {"AGENT_BRIDGE_HINTS_OFF": ",".join(general)}):
            lay = c.summary()["layers"]
        self.assertFalse(lay["general_hints"])
        self.assertEqual(lay["general_hints_off"], general)
        with mock.patch.dict(os.environ, {"AGENT_BRIDGE_HINTS_OFF": ",".join(general[1:])}):
            self.assertTrue(c.summary()["layers"]["general_hints"])


# A reaction to a spell is told by the engine's own line only (spells_swift.lua _play_reactive_swift: "<seat> plays <card>
# in response to <spell>." with " (<price note>)" before the stop when Disruptor raised it); AB.swift_cast_line then adds
# no "[swift] ... casts" line, only its walk mark, which the connector strips. Recorded: b3p_s2 out/169.txt (Red's
# seat; Blue's Neutralizing Ward), b3p_s3 out/271.txt (Blue's Runefold Ward).
COUNTERED_RED = [
    "[Soul Sacrifice] Griza, Lingering Wound takes 3 damage instead of 3 echo for Dilemma of Fate.",
    "[spell] Red casts Dilemma of Fate (channel) on M2 (Disgraced Kinship)",
    "Blue plays Neutralizing Ward in response to Dilemma of Fate.",
    "Dilemma of Fate is cancelled -- it does not resolve (the card and its echo are spent).",
]
# the same events as Blue's seat reads them (the unit codes are the reader's own: M2 is E2 there)
COUNTERED_BLUE = [x.replace("M2 (Disgraced", "E2 (Disgraced") for x in COUNTERED_RED]


class TestOwnReactionIsACast(unittest.TestCase):
    """Fix round 6 (follow-up): the seat's own reaction to a spell has no "[swift] ... casts" line, so the ECHO figure
    across a Refresh left it out and a plan's reaction step read as a cast not yet paid."""

    def core(self, seat):
        c = Core(Fake([]))
        c.seat, c.round_now = seat, 4
        return c

    def test_in_the_echo_figure(self):
        out = self.core("player2")._echo_across_refresh(5, 12, 3, COUNTERED_BLUE)
        self.assertEqual(
            out,
            "ECHO 5 -> 2 (spent 3: Neutralizing Ward), then 2 -> 12 (+10 after the cast: R3 ended and the R4 Refresh "
            "came in this plan)",
        )
        # as a rendered reply says it
        evs = [x.replace("Blue plays", "Blue (you) plays") for x in COUNTERED_BLUE]
        self.assertEqual(self.core("player2")._echo_across_refresh(5, 12, 3, evs), out)

    def test_the_enemys_reaction_is_not_this_seats(self):
        out = self.core("player1")._echo_across_refresh(4, 14, 3, COUNTERED_RED)
        self.assertTrue(out.startswith("ECHO 4 -> 4 (spent 0: Dilemma of Fate (paid with health)), then 4 -> 14"), out)
        evs = [x.replace("Blue plays", "Blue (enemy) plays") for x in COUNTERED_RED]
        self.assertEqual(self.core("player1")._echo_across_refresh(4, 14, 3, evs), out)

    def test_a_raised_price(self):
        evs = list(COUNTERED_BLUE)
        evs[2] = "Blue plays Neutralizing Ward in response to Dilemma of Fate (price 4: 3 + 1 from Disruptor on Mashr)."
        out = self.core("player2")._echo_across_refresh(5, 12, 3, evs)
        self.assertTrue(out.startswith("ECHO 5 -> 1 (spent 4: Neutralizing Ward (price 4)), then 1 -> 12"), out)

    def test_once_per_cast(self):
        # a "[swift] ... casts" line right after the reaction's own line (AB.swift_cast_line looks back four log lines
        # for it): the same cast, counted once
        evs = COUNTERED_BLUE[:3] + ["[swift] Blue casts Neutralizing Ward"] + COUNTERED_BLUE[3:]
        out = self.core("player2")._echo_across_refresh(5, 12, 3, evs)
        self.assertTrue(out.startswith("ECHO 5 -> 2 (spent 3: Neutralizing Ward), then"), out)
        # two reactions, each its own line: two casts
        evs = COUNTERED_BLUE + [
            "[spell] Red casts Deadly Bargain (channel) on E2 (Disgraced Kinship)",
            "Blue plays Neutralizing Ward in response to Deadly Bargain.",
        ]
        out = self.core("player2")._echo_across_refresh(7, 12, 3, evs)
        self.assertTrue(out.startswith("ECHO 7 -> 1 (spent 6: Neutralizing Ward, Neutralizing Ward), then"), out)
        # a "[swift]" line of another card, or of the other seat (the same card only to tell the seats apart: a counter
        # prints its "[swift]" line only when its reaction line is not among the four before), right after a reaction:
        # a cast of its own
        evs = COUNTERED_BLUE[:3] + ["[swift] Blue casts Somber Surrender on E7 (Brighthold Custodian)"]
        out = self.core("player2")._echo_across_refresh(7, 12, 3, evs)
        self.assertTrue(out.startswith("ECHO 7 -> 1 (spent 6: Neutralizing Ward, Somber Surrender), then"), out)
        evs = COUNTERED_RED[:3] + ["[swift] Red casts Neutralizing Ward"]
        out = self.core("player1")._echo_across_refresh(4, 12, 3, evs)
        self.assertTrue(out.startswith("ECHO 4 -> 1 (spent 3: Dilemma of Fate (paid with health), Neutralizing"), out)

    def test_a_paid_reaction_step_is_not_unpaid(self):
        mark = ("neutralizing ward", 0, True)
        self.assertEqual(self.core("player2")._unpaid_cast(mark, COUNTERED_BLUE, "player2"), (None, True))
        evs = [x.replace("Blue plays", "Blue (you) plays") for x in COUNTERED_BLUE]
        self.assertEqual(self.core("player2")._unpaid_cast(mark, evs, "player2"), (None, True))
        # the enemy's reaction of the same card does not pay this seat's
        self.assertEqual(self.core("player1")._unpaid_cast(mark, COUNTERED_RED, "player1"), ("neutralizing ward", True))


if __name__ == "__main__":
    unittest.main()
