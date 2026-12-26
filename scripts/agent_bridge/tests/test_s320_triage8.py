"""S320 (step 8 triage, planeval6: 24 games; the Python items in core.py / mine_games.py / HANDBOOK.md).

- H8: 'cast Unstoppable Rush on M2' then 'charge E2' is not stopped when the grant note says M2 can charge;
- (e) / M1: a bare number answers only the menu the seat was shown (an amount prompt's number is its value);
- (c) / M2: the runefold row says that it uses this activation's channel;
- L-P16: the ECHO line names a cut price the menu showed (the engine's note comes a reply later);
- (f): the miner books a unit deployed and defeated between two views;
- L-P18: the miner makes no record of a path that names no game;
- the MEDIUM / LOW items below.

    python -m unittest tests.test_s320_triage8   (from scripts/agent_bridge)
"""

from __future__ import annotations

import contextlib
import io
import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(Path(__file__).resolve().parent))
import core as C  # noqa: E402
import mine_games as MG  # noqa: E402
from core import Core  # noqa: E402
from test_core import Fake, menu, prompt  # noqa: E402

CACHE = HERE.parents[1] / "scripts" / "cache" / "planeval6" / "games"

# ------------------------------------------------------------------------------------------------ recorded text
# 013p1 l42 (013_thundersteps_griza_s8201_planp2, decision #26): the note on Unstoppable Rush
URUSH_NOTE_G013 = (
    "M1: no attack target now, only a move or a shift or skills Wild Strike; M2: no attack target now, only a charge "
    "or a move or a shift; M3: no attack target now, only a charge or a move or a shift"
)


def rush_menu(card, unit="M4"):
    return menu(26, unit=unit, ap=1, opts=[{"code": "2", "label": f"cast {card}", "kind": "spell", "card": card}])


# ------------------------------------------------------------------------------------------------------------ H8
class TestRushCharge(unittest.TestCase):
    def _err(self, note, nxt, step="cast Unstoppable Rush on M2"):
        c = Core(Fake([]))
        d = rush_menu("Unstoppable Rush")
        d["grant_notes"] = {"Unstoppable Rush": note}
        c._plan_after = [nxt]
        return c._match_core(step, d, first=True)

    def test_h8_g013_a_charge_the_note_allows_is_not_stopped(self):
        code, _v, err = self._err(URUSH_NOTE_G013, "charge E2")
        self.assertIsNone(err)
        self.assertEqual(code, "2")

    def test_h8_the_target_as_the_next_step_then_a_charge(self):
        c = Core(Fake([]))
        d = rush_menu("Unstoppable Rush")
        d["grant_notes"] = {"Unstoppable Rush": URUSH_NOTE_G013}
        c._plan_after = ["M2", "charge E2"]
        self.assertIsNone(c._match_core("cast Unstoppable Rush", d, first=True)[2])

    def test_h8_an_attack_step_is_still_stopped(self):
        _c, _v, err = self._err(URUSH_NOTE_G013, "attack E2")
        self.assertIsNotNone(err)
        self.assertIn("M2 has none", err)

    def test_h8_a_charge_the_note_does_not_allow_is_still_stopped(self):
        # M1's row: a move, a shift and a skill, no charge
        _c, _v, err = self._err(URUSH_NOTE_G013, "charge E2", step="cast Unstoppable Rush on M1")
        self.assertIsNotNone(err)
        self.assertIn("M1", err)
        self.assertIn("no charge", err)


# ------------------------------------------------------------------------------------------------------- (e) / M1
def target_prompt(i, asked, labels):
    # the recorded row form (planeval6 005 out/421.txt): {code, kind "target", label "target E1 (...)", target "E1"}
    def row(k, x):
        t = x.split()[1] if x.startswith("target ") else None
        return {"code": str(k), "kind": "target", "label": x, "target": t} if t else {"code": str(k), "label": x}

    d = prompt(i, "action_select_spell_target", [row(k, x) for k, x in enumerate(labels, 1)])
    d["prompt"] = asked
    d["unit"] = "M7"
    return d


def amount_prompt(i, top):
    opts = [{"code": str(k), "label": f"amount {k}"} for k in range(1, top + 1)]
    opts.append({"code": str(top + 1), "label": "decline"})
    d = prompt(i, "action_select_spell_slot_number", opts)
    d["prompt"] = "Somber Surrender — how much damage?"
    return d


class TestBareNumbers(unittest.TestCase):
    def _somber(self):
        # 013p2 l134-135: decision #90's list (recorded); the heal list after it drops M6, the ally just damaged
        # (recorded: its '1' was M7); then the amount prompt (recorded list form)
        a = target_prompt(
            90,
            "Somber Surrender — deal damage to which ally?",
            [
                "target M1 (Barrow Defiler)",
                "target M7 (Griza, Lingering Wound)",
                "target M6 (Tragedy of the Wronged)",
                "cancel",
            ],
        )
        b = target_prompt(
            91,
            "Somber Surrender — which ally recovers that much health?",
            ["target M7 (Griza, Lingering Wound)", "target M1 (Barrow Defiler)", "cancel"],
        )
        return a, b, amount_prompt(92, 10)

    def test_e_g013_a_number_never_answers_a_menu_not_shown(self):
        a, b, n = self._somber()
        ad = Fake([a, b, n, menu(93, unit="M7")])
        core = Core(ad)
        core.wait_for_turn(1)
        out = core.act(["3", "1", "3"])
        self.assertEqual([x[:2] for x in ad.answers], [(90, "3")], out)
        self.assertIn("a menu you have not seen", out)
        self.assertIn("which ally recovers that much health", out, "the new menu is shown")
        self.assertIn("1=target M7", out)

    def test_e_g000_necrophage_then_salvage_the_flesh(self):
        # 000p2 l213: ['2', '1'] banished Arcane Sentinel, then the '1' healed M7 at an ability_choice never shown
        a = prompt(
            156,
            "necrophage",
            [
                {"code": "1", "label": "banish Paxos Gorehorn (opponent's discard): gain Frenzied"},
                {
                    "code": "2",
                    "label": "banish Arcane Sentinel (opponent's discard): gain Clumsy, Overwatch 2, Pinpoint",
                },
                {"code": "3", "label": "decline"},
            ],
        )
        b = prompt(157, "ability_choice", [{"code": "1", "label": "M7 Epitaph Librarian (8/16)"}])
        b["options"].append({"code": "2", "label": "M2 Mad Jonru, Starving Maw (16/18)"})
        ad = Fake([a, b, menu(158, unit="M2")])
        core = Core(ad)
        core.wait_for_turn(1)
        out = core.act(["2", "1"])
        self.assertEqual([x[:2] for x in ad.answers], [(156, "2")], out)
        self.assertIn("a menu you have not seen", out)

    def test_e_an_amount_prompt_takes_its_number_as_the_value(self):
        a, b, n = self._somber()
        ad = Fake([a, b, n, menu(93, unit="M7")])
        core = Core(ad)
        core.wait_for_turn(1)
        out = core.act(["target M6", "target M1", "3"])
        self.assertEqual([x[:2] for x in ad.answers], [(90, "3"), (91, "2"), (92, "3")], out)

    def test_e_a_number_past_the_amounts_is_not_a_value(self):
        a, b, n = self._somber()
        ad = Fake([a, b, n, menu(93, unit="M7")])
        core = Core(ad)
        core.wait_for_turn(1)
        out = core.act(["target M6", "target M1", "11"])  # 11 is 'decline' at a 10-amount prompt
        self.assertEqual(len(ad.answers), 2, out)
        self.assertIn("a menu you have not seen", out)

    def test_e_the_shown_menu_still_takes_a_number(self):
        a, b, n = self._somber()
        ad = Fake([a, b, n, menu(93, unit="M7")])
        core = Core(ad)
        core.wait_for_turn(1)
        core.act(["3"])
        self.assertEqual([x[:2] for x in ad.answers], [(90, "3")])


# ------------------------------------------------------------------------------------------------------- (c) / M2
# 008p2 (008_londriel_polinore_s8102_planp1, player2): an action menu with the runefold row (recorded labels)
RUNEFOLD_OPTS = [
    {
        "code": "1",
        "label": "cast Amblis Transposition",
        "kind": "spell",
        "card": "Amblis Transposition",
        "ap": 0,
        "price": 3,
        "price_why": "4 - 1 Arcane (Starcast Halls under M2)",
    },
    {
        "code": "2",
        "label": "cast Liastrum Stride",
        "kind": "spell",
        "card": "Liastrum Stride",
        "ap": 0,
        "price": 0,
        "price_why": "1 - 1 Arcane (Starcast Halls under M2)",
    },
    {
        "code": "3",
        "label": "runefold (from your discard: Liastrum Discharge 3, Liastrum Stride 1)",
        "kind": "legacy",
        "card": "Runefold Gauntlet",
    },
    {"code": "4", "label": "end activation", "kind": "end", "ap": 0},
]


class TestRunefoldRow(unittest.TestCase):
    def _text(self, hand, opts=None):
        c = Core(Fake([]))
        c.seat = "player2"
        c.hand_now = hand
        d = menu(70, unit="M2", ap=0, opts=[dict(o) for o in (opts or RUNEFOLD_OPTS)])
        return c._decision_text(d)

    def test_c_g008_the_row_says_it_takes_the_channel(self):
        out = self._text(
            [
                {"card": "Amblis Transposition", "type": "channel", "cost": 4},
                {"card": "Liastrum Stride", "type": "channel", "cost": 1},
            ]
        )
        row = next(x for x in out.split(" | ") if "runefold" in x)
        self.assertIn("this activation's channel", row)
        self.assertIn("Amblis Transposition", row)
        self.assertIn("Dual Spell", row)

    def test_c_no_note_without_a_hand_channel_on_the_menu(self):
        opts = [o for o in RUNEFOLD_OPTS if o["code"] in ("3", "4")]
        out = self._text([], opts)
        self.assertNotIn("this activation's channel", out)

    def test_c_a_swift_is_not_a_channel(self):
        opts = [dict(RUNEFOLD_OPTS[0], card="Chimer Improvement", label="cast Chimer Improvement")] + RUNEFOLD_OPTS[2:]
        out = self._text([{"card": "Chimer Improvement", "type": "swift", "cost": 1}], opts)
        self.assertNotIn("this activation's channel", out)


# ------------------------------------------------------------------------------------------------------- L-P16
# 008p1 l160 (008_londriel_polinore_s8102_planp1): the cast line of that reply has no price; the engine's
# "(price 0: 1 - 1 Arcane terrain)" note came in the next reply (l161)
CAST_G008 = "[spell] Red (you) casts Liastrum Stride (channel)"


class TestEchoCutPrice(unittest.TestCase):
    def test_lp16_the_menus_price_names_the_cut(self):
        c = Core(Fake([]))
        c.seat = "player1"
        c._menu_price = {"liastrum stride": (0, "1 - 1 Arcane (Starcast Halls under M7)")}
        out = c._echo_items(12, 12, [CAST_G008])
        self.assertNotIn("not itemised", out)
        self.assertIn("Liastrum Stride (price 0: 1 - 1 Arcane (Starcast Halls under M7))", out)

    def test_lp16_without_the_menus_price_it_is_as_before(self):
        c = Core(Fake([]))
        c.seat = "player1"
        out = c._echo_items(12, 12, [CAST_G008])
        self.assertIn("not itemised", out)

    def test_lp16_through_act(self):
        opts = [
            {
                "code": "1",
                "label": "cast Liastrum Stride",
                "kind": "spell",
                "card": "Liastrum Stride",
                "ap": 0,
                "price": 0,
                "price_why": "1 - 1 Arcane (Starcast Halls under M7)",
            },
            {"code": "2", "label": "end activation", "kind": "end", "ap": 0},
        ]
        nxt = prompt(108, "spell_immunity", [{"code": "1", "label": "ignore"}, {"code": "2", "label": "do not ignore"}])

        def on_answer(dec, code, value, ad):
            return {"delivered": "cast Liastrum Stride", "events": [CAST_G008], "next": nxt}

        ad = Fake([menu(107, unit="M7", opts=opts), nxt], on_answer)
        core = Core(ad)
        core.wait_for_turn(1)
        out = core.act(["cast Liastrum Stride"])
        self.assertIn("price 0: 1 - 1 Arcane", out)
        self.assertNotIn("not itemised", out)

    def test_lp16_the_price_is_for_this_plan_only(self):
        ad = Fake([menu(1, unit="M7"), menu(2, unit="M7")])
        core = Core(ad)
        core.wait_for_turn(1)
        core._menu_price = {"liastrum stride": (0, "x")}
        core.act(["move"])
        self.assertEqual(core._menu_price, {})


# ---------------------------------------------------------------------------------------------------------- M13
# 005p1 l24-25 (005_liena_jonru_s8003_planp2, player1): out/165 (toward), out/164 (decision #30), out/172 (#31),
# out/173 (leg 2's check_move)
HZ_STOP = (
    "M2 ends in Hazardous terrain: 3 damage as it enters (after the move), and 3 at its next activation start if it "
    "is still there"
)
HZ_WARN = "M2 crosses Hazardous 3; ends inside Hazardous 3: 3 now and 3 more when its next activation starts (hp 12 -> 9 -> 6)"
CHECK_G005 = {"hazard": 3, "hazard_ends": True, "hp": 12, "stops": [HZ_STOP], "valid": True, "warning": HZ_WARN}
TOWARD_G005 = {
    "claim_rim": 4.66394,
    "closer": True,
    "final_claim_rim": 0.95,
    "gain": 6,
    "goal_after": 6.1,
    "goal_now": 12.1,
    "hazard_route": 3,
    "hp": 12,
    "husk_route": True,
    "left": 0,
    "legs": [
        {"moved": 6, "x": 14.0382, "z": 4.10032},
        {"check": dict(CHECK_G005), "left": 0, "moved": 3.7, "x": 14, "z": 0.3865},
    ],
    "moves": 2,
    "moves_left": 0,
    "progress": 'this move ends at (14,4.1), 6.1" from the goal in a straight line (now 12.1")',
    "x": 14,
    "z": 0.3865,
}
MOVES_30 = [
    {"ap": 1, "code": "1", "kind": "move", "label": "move", "x": 11.1, "z": 5},
    {"ap": 1, "code": "2", "kind": "move", "label": "move", "x": 12.5, "z": 4.4},
    {"ap": 1, "code": "3", "kind": "move", "label": "move", "x": 14.1, "z": 4.1},
    {"ap": 0, "code": "7", "kind": "end", "label": "end activation"},
]
MOVES_31 = [
    {
        "ap": 1,
        "code": "1",
        "kind": "move",
        "label": "move",
        "stops": [HZ_STOP],
        "text": "WARNING: M2 crosses Hazardous 3",
    }
    | {"x": 14, "z": 0.4},
    {"ap": 1, "code": "2", "kind": "move", "label": "move", "x": 14, "z": 2.7},
    {"ap": 0, "code": "6", "kind": "end", "label": "end activation"},
]


class FakeLegs(Fake):
    def query(self, op, **kw):
        self.queries.append((op, kw))
        if op == "toward":
            return dict(TOWARD_G005, legs=[dict(x) for x in TOWARD_G005["legs"]])
        if op == "check_move":
            t = kw.get("target") or [0, 0]
            return {"hp": 12, "valid": True} if t[1] > 3 else dict(CHECK_G005)
        return {}


class TestAllBangLaterLeg(unittest.TestCase):
    def test_m13_g005_the_shown_leg_stop_is_answered_by_the_bang(self):
        ad = FakeLegs([menu(30, unit="M2", opts=MOVES_30), menu(31, unit="M2", ap=1, opts=MOVES_31), menu(32, ap=0)])
        core = Core(ad)
        core.wait_for_turn(1)
        out1 = core.act(["move toward husk_4 all"])
        self.assertIn("move 2 of 2", out1)
        self.assertEqual(ad.answers, [])
        out2 = core.act(["move toward husk_4 all!"])
        self.assertEqual([a[0] for a in ad.answers], [30, 31], out2)
        self.assertNotIn("STOPPED", out2)

    def test_m13_an_unshown_stop_on_the_row_still_stops(self):
        # no earlier stop was shown, no '!': the leg is judged before the first leg goes (the walk stops unsent)
        ad = FakeLegs([menu(30, unit="M2", opts=MOVES_30), menu(31, unit="M2", ap=1, opts=MOVES_31), menu(32, ap=0)])
        core = Core(ad)
        core.wait_for_turn(1)
        out = core.act(["move toward husk_4 all"])
        self.assertIn("STOPPED", out)
        self.assertEqual(ad.answers, [])


# ---------------------------------------------------------------------------------------------------------- M14
# 016p2 l180-182 (016_thundersteps_griza_s8203_planp1, player2): out/927 (the toward reply; the same at 929 and 931)
EXPO_016 = (
    "EXPOSURE M7 at (8.1,-10.9): their next activations there: E5 ranged x1 (after a move), E3 melee x1 (charge) = 2 "
    "attacks, mean 12.7 dmg on hp 5, together kill 95%; its defeat: the enemy +5"
)
TOWARD_G016 = {
    "claim_rim": 3.57727,
    "closer": False,
    "exposure": {"attackers": ["E3", "E5"], "kill_next": 95, "kill_now": 0, "text": EXPO_016},
    "final_claim_rim": 0.849975,
    "gain": -0.5,
    "goal_after": 5,
    "goal_now": 4.5,
    "hp": 5,
    "left": 0.2,
    "legs": [
        {"left": 4.4, "moved": 4, "x": 8.11311, "z": -10.9206},
        {"check": {"hp": 5, "valid": True}, "left": 0.2, "moved": 3.4, "x": 6.5811, "z": -7.9021},
    ],
    "moves": 2,
    "moves_left": 0,
    "own_blockers": ["M8"],
    "progress": 'this move ends at (8.1,-10.9), 5" from the goal in a straight line (now 4.5"): NO CLOSER',
    "x": 6.58111,
    "z": -7.90213,
}


class FakeToward(Fake):
    def query(self, op, **kw):
        self.queries.append((op, kw))
        if op == "toward":
            return dict(TOWARD_G016, legs=[dict(x) for x in TOWARD_G016["legs"]])
        if op == "check_move":
            return {"hp": 5, "valid": True}
        return {}


class TestBangAfterShortStop(unittest.TestCase):
    def test_m14_g016_the_bang_after_the_short_move_stop_goes(self):
        opts = [
            {"ap": 1, "code": "1", "kind": "move", "label": "move", "x": 10.1, "z": -7.4},
            {"ap": 1, "code": "2", "kind": "move", "label": "move", "x": 10.7, "z": -7.7},
            {"ap": 0, "code": "3", "kind": "end", "label": "end activation"},
        ]
        ad = FakeToward([menu(100, unit="M7", opts=opts), menu(101, unit="M7", ap=1, opts=opts), menu(102, ap=0)])
        core = Core(ad)
        core.wait_for_turn(1)
        out1 = core.act(["move toward husk_8 all"])
        self.assertIn("for 1 AP", out1)
        self.assertEqual(ad.answers, [])
        out2 = core.act(["move toward husk_8 all!"])
        self.assertNotIn("no stop was shown", out2)
        self.assertEqual(ad.answers[0][0], 100, out2)


# ---------------------------------------------------------------------------------------------------------- M15
def lobotomy_window(activating):
    return {
        "status": "decision",
        "id": 7,
        "seat": "player1",
        "type": "swift_reaction",
        "window": "activation_start",
        "activating": activating,
        "options": [
            {"code": "1", "label": "cast Lobotomy (3)", "kind": "swift", "card": "Lobotomy"},
            {"code": "9", "label": "decline", "kind": "decline"},
        ],
    }


class TestLobotomyRetaliation(unittest.TestCase):
    def _apply(self, skills):
        o = C.Orders()
        o.units = {
            "M1": {"id": "M1", "mine": True, "skills": "Nimble"},
            "E1": {"id": "E1", "mine": False, "skills": skills},
        }
        return o.apply(lobotomy_window({"id": "M1", "own": True, "can_attack": ["E1"]}))

    def test_m15_counterattack_and_riposte_wake_you(self):
        # 002p1 R2: the target had Counterattack and Riposte (Bloodfrenzy Berserker's skills); M1 took both
        self.assertIsNone(self._apply("Counterattack, Riposte"))

    def test_m15_persist_and_distract_wake_you(self):
        self.assertIsNone(self._apply("Persist"))
        self.assertIsNone(self._apply("Distract"))

    def test_m15_no_such_skill_still_declines(self):
        r = self._apply("Flying")
        self.assertEqual(r[0], "9")
        self.assertIn("Counterattack", r[1])


# ---------------------------------------------------------------------------------------------------------- M16
class TestPreActivateMoveToReachKind(unittest.TestCase):
    # 005p2 l133: ['activate M5', 'move to reach E7 ranged', 'attack E7'] activated M5, then the move was refused
    # ("ranged attack on E7: destination overlaps the tall block ..."); the reach row here is constructed (no reach
    # query was recorded): no attack now and none after a move
    WHY = "ranged attack on E7: destination overlaps the tall block @(-2.9,-0.4) r2.8 of Noxious Fleshgardens"

    def _core(self):
        sel = prompt(62, "action_select_unit", [{"code": "1", "label": "activate M5 (Epitaph Librarian)"}])
        sel["options"].append({"code": "2", "label": "activate M6 (Barrow Defiler)"})
        ad = Fake([sel, menu(63, unit="M5")])
        ad.query_reply["reach"] = {"reach": [{"id": "E7", "rim": 11.7, "after_move_why": self.WHY}]}
        core = Core(ad)
        core.wait_for_turn(1)
        return ad, core

    def test_m16_g005_the_kind_tail_is_checked_before_the_activation(self):
        ad, core = self._core()
        out = core.act(["activate M5", "move to reach E7 ranged", "attack E7"])
        self.assertEqual(ad.answers, [], out)
        self.assertIn("would be refused", out)
        self.assertIn("tall block", out)

    def test_m16_a_reachable_target_goes(self):
        ad, core = self._core()
        ad.query_reply["reach"] = {"reach": [{"id": "E7", "after_move": {"x": 1, "z": 1, "attack_type": "ranged"}}]}
        core.act(["activate M5", "move to reach E7 (ranged)"])
        self.assertEqual(ad.answers[0][:2], (62, "1"))


# ---------------------------------------------------------------------------------------------------------- M12
class TestTypedPlacePocket(unittest.TestCase):
    # the Lua check_place `pocket` field is the Lua view's half (AB.pocket_words: "CLOSED POCKET: no way out of <terrain>
    # within 2 moves from here"); this is core's reading of it
    POCKET = "CLOSED POCKET: no way out of Starcast Halls within 2 moves from here"

    def test_m12_a_pocket_point_stops(self):
        ad = Fake([])
        ad.query_reply["check_place"] = {"ok": True, "card": "Epitaph Librarian", "pocket": self.POCKET}
        out = Core(ad)._place_check_core(3.0, 4.0, "Epitaph Librarian", False)
        self.assertIn("CLOSED POCKET", out)
        self.assertIn("'!'", out)

    def test_m12_the_bang_places_it(self):
        ad = Fake([])
        ad.query_reply["check_place"] = {"ok": True, "pocket": self.POCKET}
        self.assertIsNone(Core(ad)._place_check_core(3.0, 4.0, "Epitaph Librarian", True))

    def test_m12_no_pocket_no_stop(self):
        ad = Fake([])
        ad.query_reply["check_place"] = {"ok": True}
        self.assertIsNone(Core(ad)._place_check_core(3.0, 4.0, "Epitaph Librarian", False))


# ---------------------------------------------------------------------------------------------------------- L-P1
class TestCastStepAtItsTargetPrompt(unittest.TestCase):
    # 001p2 l187: ['1', 'cast Chimer Improvement on M6', ...] at a quiet point; the target prompt (recorded)
    def _target(self):
        d = target_prompt(
            122,
            "Chimer Improvement -- which ally gains the ability?",
            [
                "target M1 (Corpseleech)",
                "target M4 (Mad Jonru, Starving Maw)",
                "target M6 (Jonru's Collector)",
                "target M7 (Experiment 2, Alekia)",
                "cancel",
            ],
        )
        d["about"] = "Chimer Improvement"
        return d

    def test_lp1_g001_the_cast_step_names_the_target(self):
        code, _v, err = Core(Fake([]))._match_core("cast Chimer Improvement on M6", self._target(), first=False)
        self.assertIsNone(err)
        self.assertEqual(code, "3")

    def test_lp1_another_cards_cast_is_not_a_target(self):
        _c, _v, err = Core(Fake([]))._match_core("cast Somber Surrender on M6", self._target(), first=False)
        self.assertIsNotNone(err)

    def test_lp1_through_act(self):
        # (the recorded case came from a quiet point, which a Fake game passes for the seat; an action menu row here)
        qp = menu(121, opts=[{"code": "1", "label": "cast Chimer Improvement", "kind": "spell"}])
        qp["options"][0]["card"] = "Chimer Improvement"
        ad = Fake([qp, self._target(), menu(123, ap=0)])
        core = Core(ad)
        core.wait_for_turn(1)
        out = core.act(["1", "cast Chimer Improvement on M6"])
        self.assertEqual([a[:2] for a in ad.answers], [(121, "1"), (122, "3")], out)


# ---------------------------------------------------------------------------------------------------------- L-P2
class TestKeptTargetPastCardSlot(unittest.TestCase):
    # 005p1 l65-67: 'cast Choice of Brutality on E1' stopped at "Choice of Brutality -- keep which card? (the other is
    # banished)"; the '2' sent there reached the target prompt (#49) with E1 gone
    def test_lp2_g005_the_target_is_kept_and_sent(self):
        cast = menu(47, unit="M6", opts=[{"code": "1", "label": "cast Choice of Brutality", "kind": "spell"}])
        cast["options"][0]["card"] = "Choice of Brutality"
        slot = prompt(
            48,
            "action_select_spell_slot_card_name",
            [{"code": "1", "label": "Corpseleech"}, {"code": "2", "label": "Paxos Gorehorn"}],
        )
        slot["prompt"] = "Choice of Brutality -- keep which card? (the other is banished)"
        tgt = target_prompt(49, "choose the target", ["target E1 (Polinore)", "target E3 (Thundersteps)", "cancel"])
        ad = Fake([cast, slot, tgt, menu(50, unit="M6", ap=0)])
        core = Core(ad)
        core.wait_for_turn(1)
        out1 = core.act(["cast Choice of Brutality on E1"])
        self.assertIn("is kept", out1)
        self.assertIn("card", out1)
        out2 = core.act(["2"])
        self.assertEqual([a[:2] for a in ad.answers], [(47, "1"), (48, "2"), (49, "1")], out2)


# ---------------------------------------------------------------------------------------------------------- L-P4
class TestActivateAtSurgeOfAutoActivated(unittest.TestCase):
    # 016p1 l70: ['end', 'activate M2', 'decline', ...]: the unit choice's one answer activated M2 (Cabra Mauler), then
    # its Relentless Surge prompt (#40) stopped the plan at 'activate M2'
    def test_lp4_g016_activate_is_a_no_op_there(self):
        sel = prompt(39, "action_select_unit", [{"code": "1", "label": "activate M2 (Cabra Mauler)", "unit": "M2"}])
        surge = prompt(
            40,
            "relentless_surge",
            [{"code": "1", "label": 'discard Twin Flames: move up to 3"'}, {"code": "2", "label": "decline"}],
        )
        surge["unit"] = "M2"
        sel["forced"] = True  # the one answer: auto-answered, as in the game
        ad = Fake([menu(38, unit="M1", ap=0), sel, surge, menu(41, unit="M2")])
        core = Core(ad)
        core.wait_for_turn(1)
        out = core.act(["end", "activate M2", "decline"])
        self.assertEqual([a[0] for a in ad.answers], [38, 39, 40], out)
        self.assertIn("already active", out)


# --------------------------------------------------------------------------------------------------------- L-P6
class TestAnswerItFirstNamesEveryAnswer(unittest.TestCase):
    def test_lp6_g003_decline_is_named(self):
        # 003p1 R7: "answer it first ('cast Lobotomy (3)')" with no 'decline'
        d = lobotomy_window({"id": "E2", "own": False})
        d["type"] = "swift_reaction"
        _c, _v, err = Core(Fake([]))._match_core("attack E2", d, first=False)
        self.assertIn("'decline'", err)


# --------------------------------------------------------------------------------------------------------- L-P7
class TestMeleeIntentPastACast(unittest.TestCase):
    # 016p1 R3: a move, a cast, then the melee attack on E3: the move's "ends engaged with E3: free hit" stop fired
    def _names(self, plan):
        ad = Fake([menu(1, unit="M1"), menu(2, unit="M1", ap=1), menu(3, unit="M1", ap=1), menu(4, unit="M1", ap=0)])
        ad.query_reply["check_move"] = {"valid": True, "hp": 10}
        core = Core(ad)
        core.wait_for_turn(1)
        core.act(plan)
        return [kw.get("name") for op, kw in ad.queries if op == "check_move"]

    def test_lp7_the_attack_after_a_cast_is_the_moves_intent(self):
        self.assertEqual(self._names(["move 3,4", "cast Fireball", "attack E1"])[:1], ["E1"])

    def test_lp7_control_no_attack_after_the_cast(self):
        self.assertEqual(self._names(["move 3,4", "cast Fireball", "end"])[:1], [None])


# --------------------------------------------------------------------------------------------------------- L-P5
class TestSingleMindedMoveToReach(unittest.TestCase):
    def test_lp5_the_move_alone_is_offered_by_the_bang(self):
        c = Core(Fake([]))
        c.units_now = {"M2": {"id": "M2", "skills": "Single Minded"}}
        _c, _v, err = c._match_core("move to reach E2 melee", menu(5, unit="M2"), first=True)
        self.assertIn("Single Minded", err)
        self.assertIn("'!' to make the move alone", err)


# --------------------------------------------------------------------------------------------------------- L-P8
class TestEndPhasePromptEndsTheRound(unittest.TestCase):
    def test_lp8_g007_a_relic_claim_prompt_is_after_the_round(self):
        # 007p1 l27: after 'end all', the enemy's end-phase claim, then DECISION #18 relic_claim (round 1)
        d = {"status": "decision", "type": "relic_claim", "round": 1, "options": []}
        self.assertTrue(Core._round_done(d, 1))
        self.assertFalse(Core._round_done(dict(d, type="action_choose_action"), 1))


# -------------------------------------------------------------------------------------------------------- miner (f)
# 012p1 (012_thundersteps_griza_s8201_planp1, player1): between two views (items 436 and 450) the enemy staged,
# deployed, moved and sacrificed Tragedy of the Wronged with Pact of Demise (+7 to player1), and M1, a carrier, fell
EVENTS_G012 = [
    "player2 stages Tragedy of the Wronged (echo: 7)",
    "player2 deploys Tragedy of the Wronged",
    "[OPP] action_first_activator -> I go first",
    "[OPP] deployed_tragedy_of_the_wronged_13: move to (10.9,-0.3), move to (9.4,-0.8)",
    "[spell] Blue casts Pact of Demise (channel)",
    "[spell] Blue's Pact of Demise targets deployed_tragedy_of_the_wronged_13 (Tragedy of the Wronged), M1 "
    "(Bloodfrenzy Berserker)",
    "Blue casts Pact of Demise on Tragedy of the Wronged, Bloodfrenzy Berserker.",
]


def _view(rnd, me, opp, units):
    return {"round": rnd, "phase": "action", "me": {"mastery": me}, "opp": {"mastery": opp}, "units": units}


def _rec(events, me1=25, opp1=17, extra_units=None):
    m1 = {
        "id": "M1",
        "card": "Bloodfrenzy Berserker",
        "mine": True,
        "carrier": True,
        "defeat": "defeat: enemy +7, you -10",
    }
    v1 = _view(4, 28, 10, [m1] + list(extra_units or []))
    v2 = _view(4, me1, opp1, list(extra_units or []))
    return {
        "name": "g012",
        "seats": ["thundersteps", "griza", "player1"],
        "trail": [],
        "entries": [
            ("view", {}, {"view": v1}),
            ("answer", {"id": 1}, {"delivered": "x", "events": events, "next": None}),
            ("view", {}, {"view": v2}),
        ],
    }


class TestMinerDeployedAndGone(unittest.TestCase):
    def test_f_g012_the_unit_deployed_and_sacrificed_is_booked(self):
        led = MG.ledger(MG.Game(_rec(EVENTS_G012)))
        self.assertTrue(led["reconciles"], led["check"])
        self.assertEqual(led["totals"]["me"]["unit_defeat"], 7)
        self.assertEqual(led["totals"]["me"]["other"], 0)

    def test_f_a_deployed_unit_still_on_the_board_is_not_booked(self):
        tragedy = {"id": "E9", "card": "Tragedy of the Wronged", "mine": False, "defeat": "defeat: you +7"}
        led = MG.ledger(MG.Game(_rec(EVENTS_G012[:4], me1=18, extra_units=None)))
        self.assertEqual(led["totals"]["me"]["unit_defeat"], 0)
        # the same deploy with the unit in the later view: never a defeat
        rec = _rec(EVENTS_G012[:4], me1=18)
        rec["entries"][2][2]["view"]["units"].append(tragedy)
        led = MG.ledger(MG.Game(rec))
        self.assertEqual(led["totals"]["me"]["unit_defeat"], 0)

    def test_f_not_booked_when_the_mastery_does_not_show_it(self):
        led = MG.ledger(MG.Game(_rec(EVENTS_G012, me1=18)))
        self.assertEqual(led["totals"]["me"]["unit_defeat"], 0)

    @unittest.skipUnless((CACHE / "012_thundersteps_griza_s8201_planp1").is_dir(), "planeval6 cache not here")
    def test_f_the_recorded_game_reconciles(self):
        g = MG.Game(MG.load(CACHE / "012_thundersteps_griza_s8201_planp1", "player1"))
        led = MG.ledger(g)
        self.assertTrue(led["reconciles"], led["check"])


# ------------------------------------------------------------------------------------------------------- L-P18
class TestMinerNoPhantom(unittest.TestCase):
    def test_lp18_a_path_naming_no_game_makes_no_record(self):
        err = io.StringIO()
        out = io.StringIO()
        with contextlib.redirect_stderr(err), contextlib.redirect_stdout(out):
            MG.main([str(CACHE.parent / "no_such_dir" / "1*")])
        self.assertNotIn("None None-None", out.getvalue())
        self.assertIn("no game", err.getvalue())

    def test_lp18_records_refuses_a_missing_path(self):
        with self.assertRaises(ValueError):
            MG.records(str(CACHE.parent / "no_such_dir" / "2*"))


if __name__ == "__main__":
    unittest.main()
