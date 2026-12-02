"""S189 (backlog section 9, game 3) and its fix round, the Python side: what core.py renders of the new Lua facts
(the STATS line's relic text and `defeat:`, the win line, the `reach` own-unit half, Relentless Surge's option facts),
and the hidden-information hole TestHiddenCasts (seed 4) found in `_seat_lines`.

python -m unittest scripts.agent_bridge.tests.test_s189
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
from test_core import VIEW, Fake, menu, prompt  # noqa: E402


def view(**kw):
    v = json.loads(json.dumps(VIEW))
    v.update(kw)
    return v


# the reply TestHiddenCasts (seed 4) recorded for player1 (core._seat_lines' input, as the console gave it): the other
# seat's Cataclysmic Blast was played (its walk), then its caster answered "cancel" at the target prompt, the engine
# refused it ("this target cannot be declined") and the refusal notice came BEFORE the answer's line, unmarked
LEAK_IN = [
    "[OPP] action_first_activator -> I go first",
    "[OPP] E6 (Cursehost Boar):",
    "[spell] Blue casts Cataclysmic Blast (channel) {walk=32 played}",
    "[OPP] action_choose_action -> cast Cataclysmic Blast {walk=32}",
    "[OPP] action_select_spell_slot_position -> to (-1.6,4.8) (for Cataclysmic Blast) {walk=32}",
    "[decision] action_select_spell_target: this target cannot be declined (string cancel): that answer was refused; "
    "asked again",
    "[OPP] action_select_spell_target -> cancel (for Cataclysmic Blast)",
    "[OPP] action_select_spell_target -> blast M2 (for Cataclysmic Blast)",
    "[damage] M2 (Akhenzan Shieldmage) lost 3 health to a spell (Cataclysmic Blast)",
    "[OPP] action_choose_action -> end activation end",
]


class TestSeatLinesCancelHole(unittest.TestCase):
    """B1 (review B #1): the other seat's cancel at a slot of a cast never reaches this seat, whatever path."""

    def lines(self, evs, c=None):
        c = c or Core(Fake([]))
        c.seat = "player1"
        return c._seat_lines(evs), c

    def test_a_refused_cancel_of_a_played_cast_is_not_shown(self):
        out, _ = self.lines(LEAK_IN)
        text = "\n".join(out)
        self.assertNotIn("-> cancel", text)
        self.assertNotIn("asked again", text)
        # the played cast's public steps stay
        self.assertIn("[spell] Blue casts Cataclysmic Blast (channel)", text)
        self.assertIn("[OPP] action_select_spell_slot_position -> to (-1.6,4.8) (for Cataclysmic Blast)", text)
        self.assertIn("[OPP] action_select_spell_target -> blast M2 (for Cataclysmic Blast)", text)
        self.assertIn("[OPP] action_choose_action -> end activation", text)

    def test_the_same_unmarked_after_a_played_line(self):
        # no walk marks at all (an older Lua): the played line first, then the refused cancel
        out, _ = self.lines(
            [
                "[spell] Blue casts Healing Light (channel) on E1 (Revenant)",
                "[OPP] action_select_spell_target -> cancel (for Healing Light)",
                "[OPP] action_select_spell_target -> E1 (Revenant) (for Healing Light)",
            ]
        )
        self.assertNotIn("cancel", "\n".join(out))
        self.assertIn("[OPP] action_select_spell_target -> E1 (Revenant) (for Healing Light)", out)

    def test_a_marked_cancel_of_a_played_walk_is_not_shown(self):
        # S189 fix 2 (verify MINOR-6, kept on purpose): the cancel check runs before the walk mark, so a marked cancel
        # of a walk already played is dropped too. That hides nothing this seat is owed: the cast is public from its
        # played line, the engine either refused the cancel ("this target cannot be declined") or the cast resolves
        # without that slot, and what it did is in the resolution lines; the bare answer word adds nothing
        out, _ = self.lines(
            [
                "[spell] Blue casts Cataclysmic Blast (channel) {walk=5 played}",
                "[OPP] action_select_spell_target -> cancel (for Cataclysmic Blast) {walk=5}",
            ]
        )
        self.assertNotIn("cancel", "\n".join(out))

    def test_a_played_steps_line_after_another_casts_cancel_stays_held(self):
        # S189 fix 2 (verify B1e): a cancel of an UNPLAYED cast ends the run of a played cast's steps (as any part that
        # is not one of them), so a later unmarked "(for Healing Light)" part is a new walk of that card, held
        out, c = self.lines(
            [
                "[spell] Blue casts Healing Light (channel) on E1 (Revenant)",
                "[OPP] action_select_spell_target -> cancel (for Trample Through)",
                "[OPP] action_select_spell_target -> E1 (Revenant) (for Healing Light)",
            ]
        )
        self.assertEqual(out, ["[spell] Blue casts Healing Light (channel) on E1 (Revenant)"])
        self.assertEqual(c.cast_played, set())

    def test_a_cast_its_caster_cancelled_still_leaves_nothing(self):
        out, c = self.lines(
            [
                "[OPP] E2 (Arsonist): cast Trample Through, action_select_spell_target: E2 (Arsonist) (for Trample "
                "Through)",
                "[OPP] action_select_spell_slot_position -> cancel (for Trample Through)",
                "[OPP] E2 (Arsonist): end",
            ]
        )
        self.assertEqual(out, ["[OPP] E2 (Arsonist): end"])
        self.assertEqual(c.cast_hold, {})


class TestStatsLine(unittest.TestCase):
    """S189 item 1: the Lua row's relic_text replaces the bare relic name, its `defeat` closes the stats."""

    def lines(self, v):
        c = Core(Fake([]))
        return c._view_lines(v), c

    def test_relic_text_and_defeat(self):
        u = dict(
            VIEW["units"][0],
            spd=8,
            rng=0,
            acc=3,
            pow="h4/g2/c6",
            att=["Everlasting Heart"],
            relic_text="Everlasting Heart: When this unit is defeated, if it's not a Seeker, return it to its owner's "
            "hand.",
            defeat="defeat: enemy +7, you -10 (back to your hand)",
        )
        L, _ = self.lines(view(units=[u, VIEW["units"][1]]))
        self.assertIn(
            "M1 Knight spd8 rng0 def",
            L["u:M1"],
        )
        self.assertIn(
            " acc3 pow h4/g2/c6 [Everlasting Heart: When this unit is defeated, if it's not a Seeker, return it to its "
            "owner's hand.]; defeat: enemy +7, you -10 (back to your hand) hp 10/12",
            L["u:M1"],
        )

    def test_a_relic_without_text_keeps_its_name_and_no_defeat_says_nothing(self):
        u = dict(VIEW["units"][0], pow="h4/g2/c6", att=["Spelleater Mask"])
        L, _ = self.lines(view(units=[u, VIEW["units"][1]]))
        self.assertIn("pow h4/g2/c6 [Spelleater Mask] hp 10/12", L["u:M1"])
        self.assertNotIn("defeat:", L["u:M1"])

    def test_a_unit_with_no_attack(self):
        # S189 fix 2 (verify MINOR-3): the Lua row's no_attack: "no attack", no rng / acc / pow figures
        u = dict(VIEW["units"][0], card="Primal Totem", spd=None, rng=0, acc=0, pow="no attack", no_attack=True)
        L, _ = self.lines(view(units=[u, VIEW["units"][1]]))
        self.assertIn("M1 Primal Totem spd? def", L["u:M1"])
        self.assertIn(" no attack hp ", L["u:M1"])
        self.assertNotIn("rng0", L["u:M1"])
        self.assertNotIn("acc0", L["u:M1"])
        self.assertNotIn("pow", L["u:M1"])


class TestWinLine(unittest.TestCase):
    """S189 item 8: the Lua side's race.me.one_win, its own line."""

    def lines(self, v):
        c = Core(Fake([]))
        return c._view_lines(v), c

    def test_the_line(self):
        t = "!!! YOUR WIN BY DEFEATS: you 31/40, enemy 36: alone: E4 10 Seeker -> you 41, enemy 36 (E4 kill ~0% by M5)"
        rc = {"me": {"mastery": 31, "one_win": {"text": t}}, "opp": {"mastery": 36}}
        L, _ = self.lines(view(race=rc))
        self.assertEqual(L["one_win"], t)
        # a text without the marks gets them
        rc["me"]["one_win"] = {"text": "YOUR WIN BY CLAIMS: x"}
        L, _ = self.lines(view(race=rc))
        self.assertEqual(L["one_win"], "!!! YOUR WIN BY CLAIMS: x")

    def test_no_line_without_it(self):
        rc = {"me": {"mastery": 31}, "opp": {"mastery": 36}}
        L, _ = self.lines(view(race=rc))
        self.assertNotIn("one_win", L)

    def test_shown_in_the_reply(self):
        t = "!!! YOUR WIN BY DEFEATS: you 31/40, enemy 36: alone: E1 10 -> you 41, enemy 36 (E1 kill ~60% by M1)"
        c = Core(Fake([menu(1)]))
        c.adapter.view_data = view(race={"me": {"mastery": 31, "one_win": {"text": t}}, "opp": {"mastery": 36}})
        self.assertIn(t, c.wait_for_turn(1))


REACH = {
    "ap": 2,
    "reach": [{"id": "E1", "rim": 3.1, "now": "melee", "threatens": True}],
    "look": {
        "moves": 2,
        "spd": 5,
        "shots": {"E1": {"via": "move", "kind": "melee", "n": 1, "mean": 6.5, "kill": 42}},
        "skills": [{"name": "Heal", "ap": 1, "now": True}, {"name": "Smite", "ap": 2, "now": False}],
    },
}


class TestReachLook(unittest.TestCase):
    """S189 item 3: the own-unit half of `reach` (the Lua side's `look`)."""

    def reach(self, q):
        ad = Fake([menu(1)])
        ad.query_reply["reach"] = q
        c = Core(ad)
        c.wait_for_turn(1)
        return c.reach("M1")

    def test_moves_shots_and_skills(self):
        out = self.reach(REACH)
        self.assertIn('  moves: 2 left, up to 5" each (1 AP each)', out)
        self.assertIn(
            '  E1 3.1": attack now (melee); its attacks this activation after a move: melee x1, mean 6.5 dmg, kill 42%; '
            "it can reach you next activation",
            out,
        )
        self.assertIn("  AP skills: Heal 1 AP, Smite 2 AP (not usable now)", out)

    def test_no_moves_and_a_stationary_unit(self):
        q = json.loads(json.dumps(REACH))
        q["look"]["moves"] = 0
        self.assertIn('  moves: 0 left, up to 5" each\n', self.reach(q) + "\n")
        q["look"]["stationary"] = True
        self.assertIn("  moves: none (no SPD: it never moves)", self.reach(q))

    def test_an_enemy_unit_has_no_look(self):
        q = json.loads(json.dumps(REACH))
        del q["look"]
        out = self.reach(q)
        self.assertNotIn("moves:", out)
        self.assertNotIn("its attacks this activation", out)
        self.assertNotIn("AP skills", out)


SURGE = [
    {
        "code": "1",
        "label": "discard Cabra Mauler (4)",
        "kind": "discard",
        "card": "Cabra Mauler",
        "text": "no move follows: Primal Totem has no SPD",
    },
    {
        "code": "2",
        "label": "discard Boneclaw Raider (6)",
        "kind": "discard",
        "card": "Boneclaw Raider",
        "text": "no move follows: Primal Totem has no SPD",
    },
    {"code": "3", "label": "decline", "kind": "decline"},
]


class TestRelentlessSurge(unittest.TestCase):
    """S189 fix (the owner, 2026-11-30): every discard shown, each with the fact; the agent answers it."""

    def test_the_options_and_their_fact(self):
        ad = Fake([prompt(1, "relentless_surge", SURGE)])
        c = Core(ad)
        out = c.wait_for_turn(1)
        self.assertIn("DECISION #1 relentless_surge", out)
        self.assertEqual(ad.answers, [])  # not answered for the seat
        self.assertIn("  1 Cabra Mauler: no move follows: Primal Totem has no SPD", out)
        self.assertIn("  2 Boneclaw Raider: no move follows: Primal Totem has no SPD", out)
        self.assertIn("1=discard Cabra Mauler (4)", out)
        self.assertIn("3=decline", out)


if __name__ == "__main__":
    unittest.main()
