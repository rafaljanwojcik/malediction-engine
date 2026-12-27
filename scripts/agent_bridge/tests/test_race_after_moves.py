"""The husk forecast counts units that can still move in (2026-12-23; docs/dev/agent_bridge.md "The husk forecast
counts units that can still move in (2026-12-23)"): the RACE line's after-moves figure (the Lua `after_moves`, built
from the HUSKS `could` units of each side, one unit per husk) and one unit printed once against the husks it alone can
claim. The race dicts are the recorded ones of the Griza run 10 games (b10p_s28 req 171 = trail row 57, b10p_s29 req
99 = row 36, b10p_s24 req 206 = row 83), cut to the fields the RACE line reads; `after_moves` is the figure the Lua
side gives on those boards (spec/s282_race_after_moves_spec.lua rebuilds them from the recorded positions).

    python -m unittest scripts.agent_bridge.tests.test_race_after_moves
"""

from __future__ import annotations

import copy
import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(Path(__file__).resolve().parent))
from core import Core  # noqa: E402
from test_core import Fake  # noqa: E402

DENY = 'M2 (within 1" of it after 2 moves)'

# b10p_s28 req 171 (trail row 57, the last view before the End Phase): enemy 21; E4 alone can claim husk_1 and
# husk_5 now; E2 (the enemy Seeker, not yet activated) in claim range of both after moves. The End Phase: 21 -> 41.
S28 = {
    "me": {
        "mastery": 13,
        "need": 27,
        "claims": [],
        "attackable": [],
        "decided_at": {"need": 9, "round": 13},
    },
    "opp": {
        "mastery": 21,
        "need": 19,
        "claims": [{"by": ["E4"], "husk": "husk_1"}, {"by": ["E4"], "husk": "husk_5"}],
        "after_claims": {"claims": 1, "mastery": 31, "need": 9},
        "after_moves": {"claims": 2, "mastery": 41, "need": 0},
        "ahead": True,
        "decided_at": {"need": 0, "round": 13},
        "defeats": [{"by": [], "target": "M1", "with_claims": True, "worth": 10}],
        "defeats_need": 9,
    },
}

# b10p_s29 req 99 (trail row 36): enemy 10; E2 can claim husk_1 now; husk_2 has no claimer now; E3 and E5 in claim
# range of both after moves. The End Phase: 10 -> 30 (husk_1 by E5, husk_2 by E3).
S29 = {
    "me": {"mastery": 10, "need": 30, "claims": [], "attackable": [], "decided_at": {"need": 1, "round": 13}},
    "opp": {
        "mastery": 10,
        "need": 30,
        "claims": [{"by": ["E2"], "husk": "husk_1"}],
        "after_claims": {"claims": 1, "mastery": 20, "need": 20},
        "after_moves": {"claims": 2, "mastery": 30, "need": 10},
        "decided_at": {"need": 1, "round": 13},
    },
}

# b10p_s24 req 206 (trail row 83): enemy 26 (the pending Last Wail +3 counted); E6 alone can claim husk_5 and husk_6
# now (husk_6 deniable by M2); E7, E1, E5 in claim range of both after moves. Your M2 reaches husk_6 after moves, but
# E6 stands within 1" of it now: no own figure (fix round item 5). Two open husks: at most two claims, 26 + 20 = 46
# (the End Phase: M2 fell first, +10, then two claims: 56).
S24 = {
    "me": {
        "mastery": 8,
        "need": 32,
        "claims": [],
        "attackable": [],
        "decided_at": {"need": 19, "round": 13},
        "pending": "with the pending Last Wail defeat counted: +3 for M1's defeat, -10 to its owner (relic carrier)",
    },
    "opp": {
        "mastery": 26,
        "need": 14,
        "claims": [
            {"by": ["E6"], "husk": "husk_5"},
            {"by": ["E6"], "denied_by": [DENY], "husk": "husk_6"},
        ],
        "after_claims": {"claims": 1, "mastery": 36, "need": 4},
        "after_moves": {"claims": 2, "mastery": 46, "need": 0},
        "ahead": True,
        "decided_at": {"need": 0, "round": 13},
        "pending": "with the pending Last Wail defeat counted: +3 for M1's defeat, -10 to its owner (relic carrier)",
    },
}

WARN = " (40 or more: the game can end this End Phase)"


def line(rc: dict) -> str:
    return Core._race_line(rc, {"mastery": rc["me"]["mastery"]}, {"mastery": rc["opp"]["mastery"]}, 40)


def enemy_part(rc: dict) -> str:
    return line(rc).split(" | enemy ", 1)[1]


def you_part(rc: dict) -> str:
    return line(rc).split(" | enemy ", 1)[0]


class RecordedShapes(unittest.TestCase):
    def test_s28_enemy_up_to_41_and_the_win_warning(self):
        out = enemy_part(S28)
        self.assertIn(
            "end-phase claims as things stand (+10 each): husk_1 or husk_5 by E4 (one claim); after those claims: 31, "
            "needs 9; if units in claim range after moves also claim: up to 41" + WARN,
            out,
        )
        # one unit is never printed against two husks under "+10 each"
        self.assertNotIn("husk_1 by E4; husk_5 by E4", out)

    def test_s29_enemy_up_to_30_no_warning(self):
        out = enemy_part(S29)
        self.assertIn(
            "husk_1 by E2; after those claims: 20, needs 20; if units in claim range after moves also claim: up to 30",
            out,
        )
        self.assertNotIn("40 or more", out)

    def test_s24_enemy_up_to_46_deniable_husk_kept_in_the_one_claim_entry(self):
        out = enemy_part(S24)
        self.assertIn(
            "end-phase claims as things stand (+10 each): husk_5 or husk_6 (deniable by " + DENY + ") by E6 (one claim)"
            "; after those claims: 36, needs 4; if units in claim range after moves also claim: up to 46" + WARN,
            out,
        )

    def test_s24_own_side(self):
        # recorded: no own figure; varied: an own figure with no claim open now is printed on its own
        self.assertNotIn("after moves", you_part(S24))
        rc = copy.deepcopy(S24)
        rc["me"]["after_moves"] = {"claims": 1, "mastery": 18, "need": 22}
        out = you_part(rc)
        self.assertIn(
            "needs 32 (with the pending Last Wail defeat counted: +3 for M1's defeat, -10 to its owner "
            "(relic carrier)); if your units in claim range after moves also claim: up to 18; at the R13",
            out,
        )
        self.assertNotIn("40 or more", out)


class Shapes(unittest.TestCase):
    def test_omitted_when_not_above_after_claims(self):
        rc = copy.deepcopy(S29)
        rc["opp"]["after_moves"] = {"claims": 1, "mastery": 20, "need": 20}
        self.assertNotIn("after moves also claim", line(rc))
        rc["opp"].pop("after_moves")
        self.assertNotIn("after moves also claim", line(rc))

    def test_both_sides_warn_when_each_beats_the_others_total(self):
        # fix round item 2: you 31 up to 41, the enemy 21 up to 41: either can end it this End Phase (the warning
        # compares with the other side's total now, never with its own optimistic figure)
        rc = copy.deepcopy(S28)
        rc["me"].update(mastery=31, need=9, after_moves={"claims": 1, "mastery": 41, "need": 0})
        out = line(rc)
        self.assertIn("if your units in claim range after moves also claim: up to 41" + WARN, out)
        self.assertIn("if units in claim range after moves also claim: up to 41" + WARN, out)

    def test_warning_at_exactly_40(self):
        rc = copy.deepcopy(S28)
        rc["opp"]["after_moves"] = {"claims": 2, "mastery": 40, "need": 0}
        rc["opp"]["mastery"], rc["opp"]["after_claims"] = 20, {"claims": 1, "mastery": 30, "need": 10}
        self.assertIn("up to 40" + WARN, enemy_part(rc))

    def test_no_warning_when_the_other_total_is_as_high(self):
        # the other side with no after-figures and a total of 40 or more: up to 41 against 41 is not ahead
        rc = copy.deepcopy(S28)
        rc["me"].update(mastery=41, need=0)
        out = enemy_part(rc)
        self.assertIn("up to 41", out)
        self.assertNotIn("up to 41" + WARN, out)
        rc["me"]["mastery"] = 40
        self.assertIn("up to 41" + WARN, enemy_part(rc))

    def test_two_units_two_husks_keep_the_old_wording(self):
        rc = copy.deepcopy(S28)
        rc["opp"]["claims"] = [{"by": ["E4"], "husk": "husk_1"}, {"by": ["E2", "E4"], "husk": "husk_5"}]
        out = line(rc)
        self.assertIn("(+10 each): husk_1 by E4; husk_5 by E2 or E4 (either one); after those claims", out)
        self.assertNotIn("one claim", out)
        # the other order: E4, the husk_1 claimer, listed first at husk_5
        rc["opp"]["claims"][1]["by"] = ["E4", "E2"]
        out = line(rc)
        self.assertIn("(+10 each): husk_1 by E4; husk_5 by E4 or E2 (either one); after those claims", out)
        self.assertNotIn("one claim", out)

    def test_one_claim_entry_at_the_first_husk_others_unchanged(self):
        rc = copy.deepcopy(S28)
        rc["opp"]["claims"] = [
            {"by": ["E4"], "husk": "husk_1"},
            {"by": ["E7"], "husk": "husk_2"},
            {"by": ["E4"], "husk": "husk_5"},
        ]
        self.assertIn("(+10 each): husk_1 or husk_5 by E4 (one claim); husk_2 by E7; after", line(rc))


class LastRoundClaims(unittest.TestCase):
    """Fix round item 3: the last-round claims note counts the claims the RACE line counts (the s28 shape)."""

    def test_s28_shape_agrees_with_race(self):
        # b10p_s28 req 171's husks as the Lua side now gives them (E2 in claim range of both after moves); the deck
        # clock moved to its last round with the enemy short first, so the enemy's claims decide the note
        husks = [
            {"id": "husk_1", "x": -1, "z": 2, "theirs": ["E4"], "mine": [], "could": ["E2"], "could_theirs": ["E2"]},
            {"id": "husk_5", "x": 0.4, "z": 2.8, "theirs": ["E4"], "mine": [], "could": ["E2"], "could_theirs": ["E2"]},
        ]
        for h in husks:
            h["could_mine"] = []
        v = {
            "round": 12,
            "phase": "action",
            "clock": {"first_short": "opp", "margin_rounds": 1, "me": {"short_round": 14}, "opp": {"short_round": 13}},
            "race": copy.deepcopy(S28),
            "husks": husks,
            "me": {"mastery": 13},
            "opp": {"mastery": 21},
            "win_at": 40,
        }
        out = Core(Fake([]))._hint_last_round_claims({"type": "action_choose_action"}, v)
        self.assertEqual(len(out or []), 1, out)
        text = out[0][2]
        self.assertIn("the enemy husk_1 (E4 now, E2 after moves); husk_5 (E4 now, E2 after moves)", text)
        self.assertTrue(text.endswith("the most you can claim: 0, the enemy: 2"), text)
        self.assertEqual(S28["opp"]["after_moves"]["claims"], 2, "RACE's own count")


if __name__ == "__main__":
    unittest.main()
