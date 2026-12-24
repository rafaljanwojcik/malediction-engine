"""The review of the faults of runs 10 and 11 (docs/dev/agent_bridge.md "The faults of runs 10 and 11 (2026-12-23)",
its fix round): the halves in core.py. The Lua halves are in spec/s291_faults9_review_spec.lua.

    python -m unittest scripts.agent_bridge.tests.test_faults9_review
"""

from __future__ import annotations

import copy
import json
import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(Path(__file__).resolve().parent))
import core as C  # noqa: E402
from core import Core  # noqa: E402
from test_core import VIEW, Fake, menu  # noqa: E402

FX = json.loads((HERE / "tests" / "fixtures" / "faults9_real.json").read_text(encoding="utf-8"))

# the engine's swifts with no reaction window (SpellsSwift.is_reaction_only false); spec/s291_faults9_review_spec.lua
# computes the same list from the engine and compares it with lua/agent_view.lua AB.QUIET_SWIFTS
QUIET = (
    "Body Harvest",
    "Brutal Outburst",
    "Chimer Improvement",
    "Death Undone",
    "Drown in Oblivion",
    "Endless Rage",
    "Enforce Balance",
    "Ritual of the Bloodfruit",
    "Somber Surrender",
)


def core(seat: str = "player1") -> Core:
    c = Core(Fake([menu(1)]))
    c.seat = seat
    return c


def shown(c: Core, events: list) -> list:
    c.events = list(events)
    return c._event_lines(None)


class TestQuietSwiftsFromTheLuaTable(unittest.TestCase):
    """Item 2: the 'if' refusal parsed lua/effects/*.lua and missed Body Harvest, Chimer Improvement and Ritual of the
    Bloodfruit (`Spells.DEFINITIONS[JonruSpells.X] = {`)."""

    def test_all_nine_by_name(self):
        for n in QUIET:
            self.assertEqual(C.quiet_only_swift(n.lower()), n, n)

    def test_the_count_is_the_engines(self):
        self.assertEqual(C.lua_quiet_swifts(), set(QUIET))

    def test_the_three_jonru_cards_are_refused(self):
        for n in ("Body Harvest", "Chimer Improvement", "Ritual of the Bloodfruit"):
            o = C.Orders()
            out = o.set(f"swift {n} if lethal")
            self.assertIn(f"{n} has no reaction window", out, n)
            self.assertNotIn(n.lower(), o.swift_if)

    def test_control_windowed_swifts_are_not_quiet(self):
        for n in ("Rush of Salvation", "Ward of Valcaris", "Back for More", "Diehard"):
            self.assertIsNone(C.quiet_only_swift(n), n)
        self.assertIsNone(C.quiet_only_swift("Twin Flames"))

    def test_no_table_judges_nothing(self):
        self.assertIsNone(C.lua_quiet_swifts(HERE / "no_such_file.lua"))


class TestTheEventCap(unittest.TestCase):
    """Items 4 and 5: the cap was no cap (every key line kept: 70 lines, 60 naming M1, showed 61) and the marker said
    "the enemy's answer lines first" while any oldest non-key line was cut, the seat's own bridge notes included."""

    def test_the_cap_value(self):
        self.assertEqual(Core.EVENT_CAP, 25)

    def test_key_lines_are_capped_too(self):
        c = core()
        evs = [f"[damage] M1 (X) lost 1 health to Y #{i}" for i in range(60)] + [f"Blue moves E{i}" for i in range(10)]
        out = shown(c, evs)
        self.assertEqual(len(out), 26, out[0])
        self.assertTrue(out[0].startswith("(45 of these 70 event lines not shown (25 kept"), out[0])
        # the latest of them
        self.assertIn("[damage] M1 (X) lost 1 health to Y #59", out)
        self.assertNotIn("[damage] M1 (X) lost 1 health to Y #34", out)

    def test_defeat_lines_are_capped_too(self):
        c = core()
        evs = [f"Blue's Mashr #{i} was defeated: +3 Mastery to Red" for i in range(40)]
        out = shown(c, evs)
        self.assertEqual(len(out), 26, out[0])
        self.assertEqual(out[1:], evs[15:], "the latest, in their order")

    def test_twenty_five_others_exactly(self):
        c = core()
        out = shown(c, [f"Blue moves E{i}" for i in range(40)])
        self.assertEqual(len(out), 26)
        self.assertEqual(out[1:], [f"Blue moves E{i}" for i in range(15, 40)], "the latest, in their order")

    def test_defeats_first_then_own_lines(self):
        c = core()
        evs = (
            ["Blue's Mashr was defeated: +3 Mastery to Red"]
            + [f"[damage] M1 (X) lost 1 health to Y #{i}" for i in range(30)]
            + [f"Blue moves E{i}" for i in range(5)]
        )
        out = shown(c, evs)
        self.assertIn("Blue's Mashr was defeated: +3 Mastery to Red", out)
        self.assertNotIn("Blue moves E4", out, "own unit lines rank above the others")
        self.assertIn("[damage] M1 (X) lost 1 health to Y #29", out)

    def test_own_bridge_note_first_is_kept(self):
        c = core()
        out = shown(c, ["(place at 3,4)"] + [f"Blue (enemy) Weaver moves to ({i},0)" for i in range(30)])
        self.assertIn("(place at 3,4)", out)
        self.assertEqual(len(out), 26)

    def test_own_bridge_notes_rank_above_own_unit_lines(self):
        c = core()
        out = shown(c, ["(place at 3,4)"] + [f"[damage] M1 (X) lost 1 health to Y #{i}" for i in range(30)])
        self.assertIn("(place at 3,4)", out)
        self.assertNotIn("[damage] M1 (X) lost 1 health to Y #5", out)

    def test_a_move_to_reach_note_is_kept(self):
        c = core()
        note = "(move to reach E5: the free (Dash) leg 0 AP, then a move 1 AP: 2 AP -> 1 left)"
        out = shown(c, [note] + [f"Blue (enemy) Weaver moves to ({i},0)" for i in range(30)])
        self.assertIn(note, out)

    def test_the_marker_says_what_is_cut(self):
        c = core()
        out = shown(c, ["(place at 3,4)"] + [f"Blue (enemy) Weaver moves to ({i},0)" for i in range(30)])
        self.assertNotIn("the enemy's answer lines first", out[0])
        self.assertIn(
            "chosen in this order, the latest first within each: defeats, claims, relics and mastery; your bridge "
            "notes '(...)'; your units' and your own lines; the others): 'state events' lists them all)",
            out[0],
        )

    def test_an_enemy_defeat_answer_line_is_kept(self):
        c = core()
        line = "[OPP] action_choose_action -> attack M2 (Mashr): defeated"
        out = shown(c, [line] + [f"Blue (enemy) Weaver moves to ({i},0)" for i in range(30)])
        self.assertIn(line, out)

    def test_an_enemy_attack_answer_line_is_not_kept_first(self):
        c = core()
        line = "[OPP] action_choose_action -> attack M2 (Mashr)"
        out = shown(c, [line] + [f"Blue (enemy) Weaver moves to ({i},0)" for i in range(30)])
        self.assertNotIn(line, out)

    def test_the_seats_own_line_is_kept(self):
        c = core()
        line = "Red activates a unit"
        out = shown(c, [line] + [f"Blue (enemy) Weaver moves to ({i},0)" for i in range(30)])
        self.assertIn(line, out)
        c2 = core("player2")
        self.assertNotIn(line, shown(c2, [line] + [f"Green moves to ({i},0)" for i in range(30)]))

    def test_state_events_lists_every_line(self):
        c = core()
        evs = [f"Blue moves E{i}" for i in range(40)]
        shown(c, evs)
        full = c.state("events").splitlines()
        self.assertEqual(len(full), 41, full[:2])
        for i in range(40):
            self.assertIn(f"  Blue (enemy) moves E{i}", full)

    def test_the_recorded_b11p_s21_shape(self):
        k = copy.deepcopy(FX["b11p_s21_282"])
        c = core()
        c.own_cards_seen = {"Griza, Lingering Wound", "Brighthold Custodian"}
        out = shown(c, k["events"])
        self.assertLessEqual(len(out), 26)
        self.assertIn("Momentum Weaver vs Griza, Lingering Wound — d20=15 + acc=3 = 18 vs def=16", "\n".join(out))


class TestOwnCardsSeenInInit(unittest.TestCase):
    """Item 9 (nit): own_cards_seen is set in __init__."""

    def test_a_new_core_has_it(self):
        self.assertEqual(core().own_cards_seen, set())


class TestLaterHitWithNothingCut(unittest.TestCase):
    """Review P13: "rolled X, Y after Z" is said only when the damage dealt differs from the roll."""

    def answer(self, events):
        from test_griza4_triage import _answer

        k = copy.deepcopy(FX["l11p_s26_262_264"])
        units = [
            {"id": "M6", "card": "Brighthold Custodian", "mine": True, "hp": 4, "max_hp": 10, "x": 9, "z": -2.2},
            {"id": "E7", "card": "Spellbound Devourer", "mine": False, "hp": 16, "max_hp": 16, "x": 9.1, "z": 2},
        ]
        return _answer(k["decision"], k["next"], units, events, step="1")

    def test_equal_dealt_and_rolled(self):
        evs = [
            "Blue (enemy) Spellbound Devourer vs Brighthold Custodian — d20=15 + acc=4 = 19 vs def=11 → hit, "
            "rolled damage 4, 4 after Shielded",
            "[OPP] action_choose_action -> attack M6 (Brighthold Custodian)",
        ]
        line = self.answer(evs)
        self.assertIn("4 from a later attack (a hit)", line)
        self.assertNotIn("rolled 4", line)


class TestReachAPBoundaries(unittest.TestCase):
    """Review P18 / P19 / P23: the steps after 'end' are another activation's; an attack's flat cost counts; the
    plan's later steps are forgotten once the step is matched."""

    def core(self):
        k = copy.deepcopy(FX["b11p_s27_251_252"])
        m = k["menu"]
        ad = Fake([m, dict(m, id=m["id"] + 1)])
        ad.query_reply.update(reach_point=k["reach_point"], check_move={"valid": True})
        c = Core(ad)
        c.wait_for_turn(1)
        return c, ad, m

    def test_two_attacks_after_it_do_not_fit(self):
        c, ad, _ = self.core()
        out = c.act(["move to reach E5 melee", "attack E5", "attack E5"])
        self.assertEqual(ad.answers, [], out)
        self.assertIn("'attack E5' needs 1 AP", out)

    def test_steps_after_end_are_not_counted(self):
        c, ad, _ = self.core()
        out = c.act(["move to reach E5 melee", "end", "attack E5", "attack E5"])
        self.assertTrue(ad.answers, out)
        self.assertNotIn("needs 1 AP", out)

    def test_the_later_steps_are_forgotten_after_the_match(self):
        c, ad, m = self.core()
        out = c.act(["move to reach E5 melee", "skill Onslaught on E5"])
        self.assertIn("STOPPED at step 1", out)
        self.assertEqual(c._plan_after, [])
        _, _, err = c._match("move to reach E5 melee", m, False)
        self.assertNotIn("needs 2 AP", str(err or ""))


class TestExposureWithOnlyTheEnemysPending(unittest.TestCase):
    """Review P28: a pending defeat that pays only the enemy is RACE's figure too."""

    def test_only_opp_pending(self):
        v = json.loads(json.dumps(VIEW))
        v["units"] = [
            {
                "id": "M4",
                "card": "Griza, Lingering Wound",
                "mine": True,
                "hp": 4,
                "max_hp": 14,
                "x": 0,
                "z": 0,
                "exposure": {"text": "EXPOSURE M4: rest of this round: E1 ranged x2 = 2 attacks"},
            }
        ]
        v["race"] = {
            "me": {"mastery": 25, "need": 15},
            "opp": {
                "mastery": 32,
                "need": 8,
                "pending": "with the pending Last Wail defeat counted: +3 for M7's defeat",
            },
        }
        v["me"]["mastery"], v["opp"]["mastery"] = 25, 29
        L = Core(Fake([menu(1)]))._view_lines(v)
        self.assertIn("25 to 32 with the pending defeats counted, as in RACE (now 25 to 29)", L["exposure"])


class TestToActivateNamesOwnActiveOnly(unittest.TestCase):
    """Review P30: an enemy unit active now is not named beside "you 0"."""

    def test_enemy_active(self):
        v = {
            "phase": "action",
            "units": [
                {"id": "E3", "card": "Momentum Weaver", "mine": False, "active": True, "x": 0, "z": 0},
                {"id": "M1", "card": "Griza, Lingering Wound", "mine": True, "exhausted": True, "x": 1, "z": 0},
            ],
        }
        me = {"to_activate": 0, "to_activate_units": []}
        op = {"to_activate": 2, "to_activate_units": ["E2", "E5"]}
        self.assertEqual(Core._to_activate(v, me, op), " | to activate this round: you 0, enemy 2 (E2, E5)")


if __name__ == "__main__":
    unittest.main()
