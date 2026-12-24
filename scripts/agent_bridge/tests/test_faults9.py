"""The faults of runs 10 and 11 (Griza b11p / l11p, 2026-12-23; docs/dev/agent_bridge.md "The faults of runs 10 and 11
(2026-12-23)"): the items whose fix is in core.py. The shapes are the recorded ones, extracted once into
tests/fixtures/faults9_real.json (the game side's own payloads: out/<n>.txt of scripts/cache/seeker_runs/griza/games/
<arm>); the tests never read scripts/cache. The Lua halves are in spec/s287_faults8_view_spec.lua.

    python -m unittest scripts.agent_bridge.tests.test_faults9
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


def fx(key: str) -> dict:
    return copy.deepcopy(FX[key])


def view(units: list, **kw) -> dict:
    v = json.loads(json.dumps(VIEW))
    v["units"] = units
    v.update(kw)
    return v


GRIZA_UNITS = [
    {"id": "M6", "card": "Griza, Lingering Wound", "mine": True, "hp": 0, "max_hp": 14, "x": -4.7, "z": 8.4},
    {"id": "M2", "card": "Brighthold Custodian", "mine": True, "hp": 0, "max_hp": 10, "x": 0, "z": 6},
    {"id": "E5", "card": "Momentum Weaver", "mine": False, "hp": 10, "max_hp": 10, "x": -0.6, "z": 6.8},
    {"id": "E2", "card": "Momentum Weaver", "mine": False, "hp": 2, "max_hp": 10, "x": 1.2, "z": 6.7},
    {"id": "E3", "card": "Conclave Scholar", "mine": False, "hp": 13, "max_hp": 13, "x": 1.9, "z": 3.1},
]


class TestA1EventsAreNeverCutSilently(unittest.TestCase):
    """Items 5a / 13. b11p_s21 row 101 (out/282.txt: 32 events): the reply showed the last 25, so the answered attack's
    own roll ("Blue Momentum Weaver vs Griza ... d20=15 ... hit, damage=4") and its push were cut with no mark;
    l11p_s27 row 118 (out/278 + 282: 43 events): the round-crossing reply began in the enemy's turn, M2's and M3's
    hits cut."""

    def reply(self, events, units, nxt=None):
        d = dict(menu(1), events=events) if nxt is None else dict(nxt, events=events)
        ad = Fake([d])
        ad.view_data = view(units)
        c = Core(ad)
        c.seat = "player1"
        return c, c.wait_for_turn(1)

    def test_b11p_s21_the_answered_attacks_roll_is_kept_and_the_cut_is_said(self):
        k = fx("b11p_s21_282")
        c, out = self.reply(k["events"], GRIZA_UNITS, k["next"])
        ev = out.split("EVENTS:", 1)[1]
        self.assertIn("Momentum Weaver vs Griza, Lingering Wound — d20=15 + acc=3 = 18 vs def=16", ev)
        self.assertIn("M6 (Griza, Lingering Wound) was pushed 1", ev)
        self.assertRegex(ev, r"\((\d+) of these 3\d event lines not shown .*'state events' lists them all\)")
        self.assertLessEqual(len([ln for ln in ev.split("\n") if ln.startswith("  ")]), 26 + 1)
        # every line is still there to read
        full = c.state("events")
        self.assertIn("[OPP] knockback_decision -> push 1 in 1", full)
        self.assertIn("Momentum Weaver vs Griza, Lingering Wound — d20=15", full)

    def test_l11p_s27_the_round_crossing_reply_keeps_the_hits_on_own_units(self):
        units = [
            {"id": "M4", "card": "Griza, Lingering Wound", "mine": True, "hp": 1, "max_hp": 14, "x": 0, "z": 0},
            {"id": "M5", "card": "Tragedy of Greed", "mine": True, "hp": 3, "max_hp": 8, "x": 1, "z": 0},
            {"id": "M3", "card": "Brighthold Custodian", "mine": True, "hp": 2, "max_hp": 10, "x": 2, "z": 0},
            {"id": "M2", "card": "Disgraced Kinship", "mine": True, "hp": 1, "max_hp": 10, "x": 3, "z": 0},
            {"id": "E3", "card": "Momentum Weaver", "mine": False, "hp": 10, "max_hp": 10, "x": 6, "z": 3},
        ]
        c, out = self.reply(fx("l11p_s27_278_282")["events"], units)
        ev = out.split("EVENTS:", 1)[1]
        self.assertIn("Momentum Weaver vs Disgraced Kinship — d20=10", ev)
        self.assertIn("Momentum Weaver vs Brighthold Custodian — d20=4", ev)
        self.assertIn("[damage] M5 (Tragedy of Greed) lost 2 health", ev)
        self.assertIn("claims Everkeep Reliquary with Momentum Weaver: +10 Mastery", ev)
        self.assertIn("of these 43 event lines not shown", ev)

    def test_control_25_or_fewer_lines_are_all_shown_with_no_mark(self):
        k = fx("b11p_s21_282")
        c, out = self.reply(k["events"][-20:], GRIZA_UNITS, k["next"])
        self.assertNotIn("not shown", out)
        self.assertIn("[OPP] pull_decision", out)


class TestA2ALaterGrazeIsQuotedAtTheDamageDealt(unittest.TestCase):
    """Item 5b. l11p_s26 row 122: "M6 hp 8 -> 4 (the answered hit; then, in these events: 2 from a later attack (a
    graze))" while the graze's line read "rolled damage 2, 0 after Phasing"."""

    def answer(self, events):
        from test_griza4_triage import _answer

        k = fx("l11p_s26_262_264")
        units = [
            {"id": "M6", "card": "Brighthold Custodian", "mine": True, "hp": 4, "max_hp": 10, "x": 9, "z": -2.2},
            {"id": "E7", "card": "Spellbound Devourer", "mine": False, "hp": 16, "max_hp": 16, "x": 9.1, "z": 2},
        ]
        return _answer(k["decision"], k["next"], units, events, step="1")

    def test_the_phased_graze_is_no_later_damage(self):
        line = self.answer(fx("l11p_s26_262_264")["events"])
        self.assertTrue(line.startswith("AFTER YOUR swift_reaction ANSWER: M6 hp 8 -> 4"), line)
        self.assertNotIn("2 from a later attack", line)

    def test_the_bridges_own_tail_is_read_too(self):
        evs = [
            "Blue (enemy) Spellbound Devourer vs Brighthold Custodian — d20=5 + acc=4 = 9 vs def=11 → graze, "
            "rolled damage 2, 0 after Phasing",
            "[OPP] action_choose_action -> attack M6 (Brighthold Custodian)",
        ]
        self.assertNotIn("from a later attack", self.answer(evs))

    def test_a_reduced_but_landed_hit_says_dealt_and_why(self):
        evs = [
            "Blue (enemy) Spellbound Devourer vs Brighthold Custodian — d20=15 + acc=4 = 19 vs def=11 → hit, "
            "rolled damage 4, 3 after Shielded",
            "[OPP] action_choose_action -> attack M6 (Brighthold Custodian)",
        ]
        line = self.answer(evs)
        self.assertIn("3 from a later attack (a hit; rolled 4, 3 after Shielded)", line)

    def test_control_an_unreduced_later_hit_is_said_as_before(self):
        evs = [
            "Blue (enemy) Spellbound Devourer vs Brighthold Custodian — d20=15 + acc=4 = 19 vs def=11 → hit, "
            "rolled damage 4",
            "[OPP] action_choose_action -> attack M6 (Brighthold Custodian)",
        ]
        self.assertIn("4 from a later attack (a hit)", self.answer(evs))


class TestA3SkipTerrainOnlyWhenListed(unittest.TestCase):
    """Item 8. l11p_s30 row 18: "answer 'skip terrain' to confirm, or place a piece to continue" over four terrain
    points and no 'skip terrain' (listed only when no piece of the seat's fits); row 19 refused it."""

    def render(self, d, events):
        ad = Fake([dict(d, events=events)])
        c = Core(ad)
        c.seat = "player1"
        return c.wait_for_turn(1)

    def test_not_listed_the_answer_is_not_invited(self):
        k = fx("l11p_s30_20")
        out = self.render(k["decision"], k["events"])
        self.assertNotIn("answer 'skip terrain' to confirm, or place", out)
        self.assertIn("'skip terrain' is not listed: a piece of yours still fits, so place a piece to continue", out)

    def test_listed_the_answer_is_invited(self):
        k = fx("l11p_s30_20")
        d = k["decision"]
        d["options"].append({"code": "5", "kind": "answer", "label": "skip terrain"})
        out = self.render(d, k["events"])
        self.assertIn("answer 'skip terrain' to confirm, or place a piece to continue", out)

    def test_with_no_decision_shown_it_is_conditional(self):
        line = Core._skip_terrain_line("Player 1 (Red): " + Core.SKIP_ASK + ".", None)
        self.assertIn("when it is listed (only when no piece of yours fits)", line)


class TestB3MoveToReachSaysTheAPOfEachLeg(unittest.TestCase):
    """Item 14. b11p_s27 row 94: ['activate M1', 'move to reach E5 melee', 'skill Onslaught on E5']: the free Dash leg
    and a paid second leg were sent, then Onslaught (2 AP, the menu's own figure) was not legal with 1 AP left."""

    def core(self, plan_more=()):
        k = fx("b11p_s27_251_252")
        m = k["menu"]
        ad = Fake([m, dict(m, id=m["id"] + 1)])
        ad.query_reply.update(reach_point=k["reach_point"], check_move={"valid": True})
        c = Core(ad)
        c.wait_for_turn(1)
        return c, ad

    def test_stopped_before_anything_is_sent(self):
        c, ad = self.core()
        out = c.act(["move to reach E5 melee", "skill Onslaught on E5"])
        self.assertEqual(ad.answers, [], out)
        self.assertIn("STOPPED at step 1", out)
        self.assertIn("M1 would have 1 AP left of 2; 'skill Onslaught on E5' needs 2 AP: 3 AP in all", out)
        self.assertIn("'move to reach E5 melee!' sends it", out)

    def test_control_an_attack_after_it_fits_and_the_legs_ap_is_said(self):
        c, ad = self.core()
        out = c.act(["move to reach E5 melee", "attack E5"])
        self.assertTrue(ad.answers, out)
        self.assertIn("the free (Dash) leg 0 AP, then a move 1 AP: 2 AP -> 1 left", out)

    def test_the_bang_sends_it_anyway(self):
        c, ad = self.core()
        out = c.act(["move to reach E5 melee!", "skill Onslaught on E5"])
        self.assertTrue(ad.answers, out)


class TestB5AnIfOrderOnASwiftWithNoWindowIsRefused(unittest.TestCase):
    """Item 9. l11p_s24 row 143: 'swift somber surrender if lethal' was accepted ("asks you when one holds"), though
    Somber Surrender has no reaction window (no `timing` in Spells.DEFINITIONS): it is never in an attack's window."""

    def test_l11p_s24_row_143(self):
        o = C.Orders()
        out = o.set("swift Rush of Salvation if lethal; swift Somber Surrender if lethal")
        self.assertNotIn("somber surrender", o.swift_if)
        self.assertIn("'swift somber surrender if lethal': Somber Surrender has no reaction window", out)
        self.assertIn("'swift Somber Surrender at quiet points'", out)

    def test_every_condition_is_refused_for_it(self):
        for cond in ("carrier", "seeker", "dmg>=3"):
            o = C.Orders()
            self.assertIn("REFUSED", o.set(f"swift Somber Surrender if {cond}"), cond)

    def test_the_engines_list(self):
        # the engine's proactive swifts (spells_swift.lua R28-e): no timing, or timing.window "any_time"
        self.assertEqual(C.quiet_only_swift("somber surrender"), "Somber Surrender")
        self.assertEqual(C.quiet_only_swift("Death Undone"), "Death Undone")
        self.assertIsNone(C.quiet_only_swift("Ward of Valcaris"))
        self.assertIsNone(C.quiet_only_swift("Rush of Salvation"))
        self.assertIsNone(C.quiet_only_swift("Twin Flames"))

    def test_control_quiet_points_and_a_windowed_card_are_accepted(self):
        o = C.Orders()
        self.assertNotIn("REFUSED", o.set("swift Somber Surrender at quiet points"))
        self.assertNotIn("REFUSED", o.set("swift Ward of Valcaris if lethal"))


class TestB6ExposureUsesRacesFigures(unittest.TestCase):
    """Item 7. l11p_s24 rows 156-157: "EXPOSURE (your units, changed; you are behind on mastery, 25 to 29)" beside
    RACE's "you 15/40 ... (with the pending Last Wail defeat counted: +3 for M7's defeat, -10 to its owner (relic
    carrier)) | enemy 32/40"."""

    def lines(self, race):
        v = view(
            [
                {
                    "id": "M4",
                    "card": "Griza, Lingering Wound",
                    "mine": True,
                    "hp": 4,
                    "max_hp": 14,
                    "x": 0,
                    "z": 0,
                    "exposure": {"text": "EXPOSURE M4: rest of this round: E1 ranged x2 = 2 attacks"},
                },
            ],
            race=race,
        )
        v["me"]["mastery"], v["opp"]["mastery"] = 25, 29
        c = Core(Fake([menu(1)]))
        return c._view_lines(v)

    def test_with_a_pending_defeat_the_race_figures_and_said_so(self):
        race = {
            "me": {
                "mastery": 15,
                "need": 25,
                "pending": "with the pending Last Wail defeat counted: +3 for M7's defeat",
            },
            "opp": {
                "mastery": 32,
                "need": 8,
                "pending": "with the pending Last Wail defeat counted: +3 for M7's defeat",
            },
        }
        L = self.lines(race)
        self.assertIn(
            "you are behind on mastery, 15 to 32 with the pending defeats counted, as in RACE (now 25 to 29)",
            L["exposure"],
        )

    def test_control_no_pending_defeat_the_score_now(self):
        L = self.lines({"me": {"mastery": 25, "need": 15}, "opp": {"mastery": 29, "need": 11}})
        self.assertIn("(your units; you are behind on mastery, 25 to 29): ", L["exposure"])


class TestB7ToActivateWithAnActiveUnit(unittest.TestCase):
    """Item 6. b11p_s23 row 62: "to activate this round: you 0, enemy 4 (E2, E5, E6, E7)" while M3, activated for the
    seat in that reply, was ACTIVE with 2 AP."""

    UNITS = [
        {"id": "M3", "card": "Brighthold Custodian", "mine": True, "active": True, "x": 0, "z": 0},
        {"id": "M1", "card": "Griza, Lingering Wound", "mine": True, "exhausted": True, "x": 1, "z": 0},
    ]

    def test_you_0_names_the_active_unit(self):
        v = {"phase": "action", "units": self.UNITS}
        me = {"to_activate": 0, "to_activate_units": []}
        op = {"to_activate": 4, "to_activate_units": ["E2", "E5", "E6", "E7"]}
        self.assertEqual(
            Core._to_activate(v, me, op),
            " | to activate this round: you 0 (besides M3, active now), enemy 4 (E2, E5, E6, E7)",
        )

    def test_control_a_count_above_0_is_as_before(self):
        v = {"phase": "action", "units": self.UNITS}
        me = {"to_activate": 1, "to_activate_units": ["M2"]}
        op = {"to_activate": 0, "to_activate_units": []}
        self.assertEqual(Core._to_activate(v, me, op), " | to activate this round: you 1, enemy 0")


if __name__ == "__main__":
    unittest.main()
