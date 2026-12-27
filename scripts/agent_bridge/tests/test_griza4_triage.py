"""Griza run 4 (arms b4p / l4p, seeds 1-25): the connector faults its triage confirmed, each from a recorded reply
(scripts/cache/seeker_runs/griza/games/<arm>_s<seed>/agent_trail.jsonl, "L<n>" = line n).

python -m unittest scripts.agent_bridge.tests.test_griza4_triage
"""

from __future__ import annotations

import copy
import os
import sys
import unittest
from pathlib import Path
from unittest import mock

HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(Path(__file__).resolve().parent))
import core as C  # noqa: E402
from core import Core, Orders  # noqa: E402
from test_core import Fake, menu, prompt  # noqa: E402
from test_strategy import SM_SHOT, On, hint_lines, view  # noqa: E402

DISTRACT_OPTS = [{"code": "1", "label": "distract"}, {"code": "2", "label": "do not distract"}]
WAIL_OPTS = [
    {"code": "1", "label": "last_wail: one action of up to 2 AP, then it is removed"},
    {"code": "2", "label": "decline (it is removed now)"},
]


def _p(i, ty, opts, **kw):
    return dict(prompt(i, ty, opts), **kw)


def _answer(d, nxt, units_after, events, step="1"):
    """The AFTER line of answering reaction prompt `d` with `step` (its first option), the next decision `nxt`."""

    def on_answer(dec, code, value, ad):
        ad.view_data = after
        return {"delivered": code, "events": events, "next": nxt}

    after = view()
    after["units"] = [dict(u) for u in units_after]
    ad = Fake([d], on_answer=on_answer)
    ad.view_data = view()
    ad.view_data["units"] = copy.deepcopy(after["units"])
    if not any(u["id"] == d["stakes"]["unit"] for u in ad.view_data["units"]):
        ad.view_data["units"].append({"id": d["stakes"]["unit"], "card": "Brighthold Custodian", "mine": True,
                                      "hp": d["stakes"]["hp"], "max_hp": 15, "x": 0, "z": 0})  # fmt: skip
    for u in ad.view_data["units"]:
        if u["id"] == d["stakes"]["unit"]:
            u["hp"] = d["stakes"]["hp"]
    c = Core(ad)
    c.wait_for_turn(1)
    out = c.act([step])
    return next((ln for ln in out.split("\n") if ln.startswith("AFTER YOUR")), out)


class TestDistractAfterLine(unittest.TestCase):
    """Item 2: each attack's outcome for that attack only. The distracted hit's roll line came in the reply BEFORE the
    prompt; every attack line in the answer's events is a later attack."""

    STAKES = {"name": "Distract", "damage": 1, "hp": 3}

    def test_b4p_s6_l92_the_later_attack_is_not_this_attack(self):
        # L91: "after Distract: 1 damage (a critical graze) on hp 3, it survives at 2"; L92: "M3 hp 3 -> 0 (lost 3)",
        # the events holding only E6's SECOND attack (a critical hit for 6)
        st = {"unit": "M3", "hp": 3, "worth": 5, "carrier": True, "damage": 4, "attacker": "E6",
              "after_reaction": dict(self.STAKES)}  # fmt: skip
        d = _p(69, "distract", DISTRACT_OPTS, unit="M3", stakes=st)
        wail = _p(70, "last_wail", WAIL_OPTS, unit="M3")
        units = [
            {"id": "M3", "card": "Brighthold Custodian", "mine": True, "hp": 0, "max_hp": 15, "x": 1, "z": 1},
            {"id": "E6", "card": "Momentum Weaver", "mine": False, "hp": 10, "max_hp": 10, "x": 2, "z": 1},
        ]
        events = [
            "[OPP] pull_decision -> no pull 0",
            "Blue (enemy) Momentum Weaver vs Brighthold Custodian — d20=20 + acc=3 = 23 vs def=11 → "
            "crit_hit, damage=6",
        ]
        line = _answer(d, wail, units, events)
        self.assertEqual(
            line,
            "AFTER YOUR distract ANSWER: M3 hp 3 -> 0 (the distracted hit: 1 (a critical graze); then, in these "
            "events: 6 from a later attack (a critical hit))",
        )

    def test_b4p_s1_l93_a_defeated_unit_is_split_too(self):
        # L93: "M3 hp 5 -> defeated (gone from the board)" after "it survives at 4"; the events: E1's next hit for 4
        st = {"unit": "M3", "hp": 5, "worth": 5, "damage": 4, "attacker": "E1",
              "after_reaction": {"name": "Distract", "damage": 1, "hp": 5}}  # fmt: skip
        d = _p(64, "distract", DISTRACT_OPTS, unit="M3", stakes=st)
        sel = _p(65, "action_select_unit", [{"code": "1", "label": "activate M1 (Griza, Lingering Wound)"}])
        units = [
            {"id": "M1", "card": "Griza, Lingering Wound", "mine": True, "hp": 11, "max_hp": 14, "x": 1, "z": 1},
            {"id": "E1", "card": "Polinore, Prime Archivist", "mine": False, "hp": 14, "max_hp": 14, "x": 3, "z": 1},
        ]
        events = [
            "Blue (enemy) Polinore, Prime Archivist vs Brighthold Custodian — d20=13 + acc=4 = 17 vs def=11 "
            "→ hit, damage=4",
            "[spell] Blue (enemy) casts Liastrum Discharge (channel) on M1 (Griza, Lingering Wound)",
            "[damage] M1 (Griza, Lingering Wound) lost 3 health to a spell (Liastrum Discharge)",
        ]
        line = _answer(d, sel, units, events)
        self.assertEqual(
            line,
            "AFTER YOUR distract ANSWER: M3 hp 5 -> defeated (gone from the board; the distracted hit: 1 (a critical "
            "graze); then, in these events: 4 from a later attack (a hit))",
        )

    def test_l4p_s14_l60_a_shared_card_is_said_with_the_doubt(self):
        # L60: "M4 hp 10 -> 3 (this attack's own damage; then, in these events: 2 to a spell (Twin Flames))": the
        # graze of 4 on "Disgraced Kinship" (M1 has that card too) was not counted at all
        st = {"unit": "M4", "hp": 10, "worth": 3, "damage": 6, "attacker": "E3",
              "after_reaction": {"name": "Distract", "damage": 1, "hp": 10}}  # fmt: skip
        d = _p(42, "distract", DISTRACT_OPTS, unit="M5", stakes=st)
        sel = _p(43, "action_select_unit", [{"code": "1", "label": "activate M1 (Disgraced Kinship)"}])
        units = [
            {"id": "M4", "card": "Disgraced Kinship", "mine": True, "hp": 3, "max_hp": 10, "x": 1, "z": 1},
            {"id": "M1", "card": "Disgraced Kinship", "mine": True, "hp": 8, "max_hp": 10, "x": 2, "z": 1},
            {"id": "E3", "card": "Momentum Weaver", "mine": False, "hp": 10, "max_hp": 10, "x": 3, "z": 1},
        ]
        events = [
            "Blue (enemy) Momentum Weaver vs Disgraced Kinship — d20=4 + acc=3 = 7 vs def=11 → graze, damage=4",
            "[spell] Blue (enemy) casts Twin Flames (channel) on M1 (Disgraced Kinship), M4 (Disgraced Kinship)",
            "[damage] M4 (Disgraced Kinship) lost 2 health to a spell (Twin Flames)",
        ]
        line = _answer(d, sel, units, events)
        self.assertEqual(
            line,
            "AFTER YOUR distract ANSWER: M4 hp 10 -> 3 (the distracted hit: 1 (a critical graze); then, in these "
            "events: 4 from a later attack (a graze) on a Disgraced Kinship (another unit has that card too); 2 to a "
            "spell (Twin Flames))",
        )

    def test_n5p_s1_a_declined_distract_is_the_plain_hit(self):
        # Griza n5p_s1 L119: "do not distract" -> "M6 hp 8 -> 4 (the distracted hit: 1 (a critical graze); then ...)";
        # the hit was not distracted: it dealt the stakes' 3
        st = {"unit": "M6", "hp": 8, "worth": 5, "damage": 3, "attacker": "E6",
              "after_reaction": {"name": "Distract", "damage": 1, "hp": 8}}  # fmt: skip
        d = _p(91, "distract", DISTRACT_OPTS, unit="M6", stakes=st)
        sel = _p(92, "action_select_unit", [{"code": "1", "label": "activate M1 (Disgraced Kinship)"}])
        units = [
            {"id": "M6", "card": "Brighthold Custodian", "mine": True, "hp": 4, "max_hp": 10, "x": 1, "z": 1},
            {"id": "M8", "card": "Brighthold Custodian", "mine": True, "hp": 10, "max_hp": 10, "x": 5, "z": 1},
            {"id": "E6", "card": "Akhenzan Shieldmage", "mine": False, "hp": 12, "max_hp": 12, "x": 2, "z": 1},
        ]
        events = [
            "Blue (enemy) Akhenzan Shieldmage vs Brighthold Custodian — d20=1 + acc=2 = 3 vs def=11 → crit_graze, "
            "rolled damage 1",
        ]
        line = _answer(d, sel, units, events, step="do not distract")
        self.assertEqual(
            line,
            "AFTER YOUR distract ANSWER: M6 hp 8 -> 4 (the answered hit: 3; then, in these events: 1 from a later attack (a "
            "critical graze) on a Brighthold Custodian (another unit has that card too))",
        )

    def test_a_declined_distract_on_a_unit_defeated_after(self):
        # review (F's defeated branch): the unit gone from the board, the hit not distracted: the plain hit too
        st = {"unit": "M3", "hp": 5, "worth": 5, "damage": 3, "attacker": "E1",
              "after_reaction": {"name": "Distract", "damage": 1, "hp": 5}}  # fmt: skip
        d = _p(64, "distract", DISTRACT_OPTS, unit="M3", stakes=st)
        sel = _p(65, "action_select_unit", [{"code": "1", "label": "activate M1 (Griza, Lingering Wound)"}])
        units = [
            {"id": "M1", "card": "Griza, Lingering Wound", "mine": True, "hp": 11, "max_hp": 14, "x": 1, "z": 1},
            {"id": "E1", "card": "Polinore, Prime Archivist", "mine": False, "hp": 14, "max_hp": 14, "x": 3, "z": 1},
        ]
        events = [
            "Blue (enemy) Polinore, Prime Archivist vs Brighthold Custodian — d20=13 + acc=4 = 17 vs def=11 "
            "→ hit, damage=4",
        ]
        line = _answer(d, sel, units, events, step="do not distract")
        self.assertEqual(
            line,
            "AFTER YOUR distract ANSWER: M3 hp 5 -> defeated (gone from the board; the answered hit: 3; then, in "
            "these events: 4 from a later attack (a hit))",
        )

    def test_the_answered_hit_is_before_the_units_reductions(self):
        # review nit: the stakes' damage is the attack's before the target's reductions (agent_view.lua: "before the
        # target's reductions"); a unit with a Resistance gets less: said, never computed (S269)
        st = {"unit": "M6", "hp": 8, "worth": 5, "damage": 3, "attacker": "E6",
              "after_reaction": {"name": "Distract", "damage": 1, "hp": 8}}  # fmt: skip
        d = _p(91, "distract", DISTRACT_OPTS, unit="M6", stakes=st)
        sel = _p(92, "action_select_unit", [{"code": "1", "label": "activate M1 (Disgraced Kinship)"}])
        units = [
            {"id": "M6", "card": "Brighthold Custodian", "mine": True, "hp": 6, "max_hp": 10, "x": 1, "z": 1,
             "skills": ["Resistance 1"]},
            {"id": "E6", "card": "Akhenzan Shieldmage", "mine": False, "hp": 12, "max_hp": 12, "x": 2, "z": 1},
        ]  # fmt: skip
        events = [
            "Blue (enemy) Akhenzan Shieldmage vs Brighthold Custodian — d20=1 + acc=2 = 3 vs def=11 → crit_graze, "
            "rolled damage 1",
        ]
        line = _answer(d, sel, units, events, step="do not distract")
        self.assertIn("(the answered hit: 3 before its reductions (Resistance 1); then, in these events:", line)


class TestConditionalResistance(unittest.TestCase):
    """Item 5: Helm of Wrath "Resistance 2 skill is active only when unit's health is lower than or equal than half
    HP" (data/card_database.json): the roll line's Resistance tail follows that condition, from the unit's hp, max_hp
    and attachments in the view."""

    HIT = (
        "Blue (enemy) Polinore, Prime Archivist vs Tragedy of the Wronged — d20=17 + acc=4 = 21 vs def=11 "
        "→ hit, damage=4"
    )

    def core(self, hp):
        c = Core(Fake([]))
        c.units_now = {
            "M1": {
                "id": "M1",
                "card": "Tragedy of the Wronged",
                "mine": True,
                "hp": hp,
                "max_hp": 10,
                "att": ["Helm of Wrath"],
                "skills": "Berserk 2, Resistance 2",
            },
        }
        return c

    def test_l4p_s25_l36_above_half_it_is_off(self):
        # M1 10/10, two hits of 4 (10 -> 6 -> 2): both landed above half health, "Resistance 2 applies" was printed
        out = self.core(10)._rolled_damage([self.HIT, "[OPP] die_roll -> d20 virtual d20", self.HIT])
        for i in (0, 2):
            self.assertNotIn("Resistance 2 applies", out[i])
            self.assertTrue(out[i].endswith("rolled damage 4; Resistance 2 off: above half health (Helm of Wrath)"))

    def test_l4p_s25_l86_at_half_it_applies(self):
        out = self.core(5)._rolled_damage([self.HIT, self.HIT])
        self.assertTrue(all(x.endswith("rolled damage 4; Resistance 2 applies") for x in out), out)

    def test_unsettled_the_condition_is_said(self):
        # 7 of 10: the first hit lands above half; after it (4 rolled, maybe less dealt) the reply cannot settle it
        out = self.core(7)._rolled_damage([self.HIT, self.HIT])
        self.assertTrue(out[0].endswith("; Resistance 2 off: above half health (Helm of Wrath)"), out[0])
        self.assertTrue(out[1].endswith("; Resistance 2 applies only at or below half health (Helm of Wrath)"), out[1])

    def test_damage_seen_since_the_view_counts(self):
        # an earlier batch of this reply's events took 4 (the view not read since): 8 - 4 = 4, at half or less
        c = self.core(8)
        c._rolled_damage([self.HIT])
        out = c._rolled_damage([self.HIT])
        self.assertTrue(out[0].endswith("; Resistance 2 applies only at or below half health (Helm of Wrath)"))

    def test_an_unconditional_resistance_is_as_before(self):
        c = Core(Fake([]))
        c.units_now = {"E1": {"id": "E1", "card": "Akhenzan Shieldmage", "hp": 12, "max_hp": 12,
                              "att": ["Helm of Wrath"], "skills": "Protection 1, Resistance 2"}}  # fmt: skip
        line = "Blue (enemy) Raider vs Akhenzan Shieldmage — d20=15 + acc=2 = 17 vs def=12 → hit, damage=4"
        # amended S310 (triage5, g006p2): the card prints Resistance 1; above half health the engine applies that
        # (EffectRegistry.primary_source: the highest level whose condition holds), not the Helm's 2
        self.assertTrue(
            c._rolled_damage([line])[0].endswith(
                "rolled damage 4; Resistance 1 applies (its card's); Resistance 2 (Helm of Wrath) off: above half health"
            )
        )
        c.units_now["E1"]["hp"] = 6
        self.assertTrue(c._rolled_damage([line])[0].endswith("rolled damage 4; Resistance 2 applies"))


class TestReachClaimPoint(unittest.TestCase):
    """Item 10: `reach` printed "(via (X,Z))" for the END point of the last move (l4p s22 L150: M6 6.5" from it with
    SPD 5); it is said as what it is."""

    def test_l4p_s22_l150(self):
        ad = Fake([])
        ad.query_reply["reach"] = {
            "ap": 2,
            "reach": [],
            "husks": [
                {
                    "id": "husk_5",
                    "rim": 2.8,
                    "why": "out of claim range",
                    "this_round": {"moves": 2, "x": -2.1, "z": 1.9},
                }
            ],
        }
        out = Core(ad).reach("M6")
        self.assertNotIn("via (", out)
        self.assertIn(
            "in claim range this round with 2 moves (the last move ends at (-2.1,1.9): not a point for the first move)",
            out,
        )

    def test_the_first_move_when_the_view_sends_it(self):
        ad = Fake([])
        ad.query_reply["reach"] = {
            "ap": 2,
            "reach": [],
            "husks": [
                {
                    "id": "husk_5",
                    "rim": 2.8,
                    "why": "out of claim range",
                    "this_round": {"moves": 2, "x": -2.1, "z": 1.9, "first": {"x": -6.0, "z": 3.1}},
                }
            ],
        }
        out = Core(ad).reach("M6")
        self.assertIn(
            "in claim range this round with 2 moves (first move to (-6,3.1), the last ends at (-2.1,1.9))", out
        )


def _quiet(i=1, rnd=4, unit="E2"):
    d = prompt(
        i,
        "proactive_swift_window",
        [
            {"code": "1", "label": "cast Somber Surrender (3)", "kind": "swift", "card": "Somber Surrender"},
            {"code": "2", "label": "pass", "kind": "pass"},
        ],
    )
    d["round"] = rnd
    d["unit"] = unit
    return d


class TestQuietPointNoRoll(unittest.TestCase):
    """Item 12 (b4p s18 L97: Somber Surrender passed for the seat while its carrier M1 stood at 2/10 and the enemy held
    Liastrum Discharge; M1 died to it): a quiet point is not passed when public facts show damage with no attack roll
    that can defeat the seat's Seeker or a relic carrier this round."""

    DECK = {"piles": True, "standard": True, "cards": [{"card": "Liastrum Discharge", "left": 2}]}

    def setUp(self):
        p = mock.patch.dict(os.environ, {})
        p.start()
        self.addCleanup(p.stop)
        os.environ.pop("AGENT_BRIDGE_LOOKUPS", None)

    def core(self, hp=2, carrier=True, deck=None):
        ad = Fake([])
        ad.query_reply["deck"] = dict(deck or self.DECK)
        c = Core(ad)
        v = view(rnd=4)
        v["opp"] = dict(v["opp"], echo=3, hand_size=3)
        v["units"] = [
            {
                "id": "M1",
                "card": "Tragedy of the Wronged",
                "mine": True,
                "hp": hp,
                "max_hp": 10,
                "carrier": carrier,
                "x": 1,
                "z": 1,
            },
            {"id": "E2", "card": "Polinore, Prime Archivist", "mine": False, "hp": 14, "max_hp": 14, "x": 5, "z": 5},
        ]
        c.view_now = v
        c.units_now = {u["id"]: u for u in v["units"]}
        c.orders.units = c.units_now
        return c

    def test_b4p_s18_wakes_once_an_activation(self):
        self.assertFalse(C.lookups_on())
        c = self.core()
        d = _quiet()
        self.assertIsNone(c.orders.apply(d))
        held = c.orders.held[d["id"]]
        self.assertTrue(held.startswith("QUIET POINT: Somber Surrender castable now; M1 (RELIC carrier, hp 2) can be "
                                        "defeated this round by damage with no attack roll: Liastrum Discharge (2)"),
                        held)  # fmt: skip
        self.assertIn("No order of yours covers this window", held)
        # the lookups are off: no lookup command or pointer in the line
        self.assertNotIn("threats", held)
        self.assertNotIn(C.POINTER_PREFIX, held)
        # asked once an activation for those units: the same window again is passed
        self.assertEqual(c.orders.apply(_quiet(2))[0], "2")

    def test_healthy_units_pass_without_a_query(self):
        c = self.core(hp=8)
        self.assertEqual(c.orders.apply(_quiet())[0], "2")
        self.assertEqual([q for q in c.adapter.queries if q[0] == "deck"], [])

    def test_not_a_carrier_nor_the_seeker(self):
        self.assertEqual(self.core(carrier=False).orders.apply(_quiet())[0], "2")

    def test_nothing_lethal_passes(self):
        deck = {"piles": True, "standard": True, "cards": [{"card": "Liastrum Discharge", "left": 2}]}
        self.assertEqual(self.core(hp=4, deck=deck).orders.apply(_quiet())[0], "2")

    def test_an_explicit_never_still_passes(self):
        c = self.core()
        c.orders.set("swift somber surrender never")
        self.assertEqual(c.orders.apply(_quiet())[0], "2")

    def test_the_view_cache_of_the_hints_is_not_touched(self):
        c = self.core()
        c.orders.apply(_quiet())
        self.assertIsNone(c._low_deck)


class TestSwiftOrderNotes(unittest.TestCase):
    """Item 14: the two notes say what the code does."""

    @staticmethod
    def _rush(i=1, rnd=4):
        return {
            "id": i,
            "type": "swift_reaction",
            "round": rnd,
            "stakes": {"unit": "M3", "hp": 8, "damage": 3, "echo": 9, "window": "an attack declared"},
            "options": [
                {"code": "1", "label": "cast Rush of Salvation (2)", "kind": "swift", "card": "Rush of Salvation"},
                {"code": "2", "label": "decline", "kind": "decline"},
            ],
        }

    def test_l4p_s18_never_on_a_declaration_only_card(self):
        o = Orders()
        o.set("swift rush of salvation never")
        note = o.apply(self._rush())[1]
        self.assertNotIn("activation starts included", note)
        # S344 (review12 P10): the act plan's command form
        self.assertIn("'orders swift rush of salvation never' declines it at every window it opens in", note)
        self.assertIn("it opens only as an opponent declares an attack", note)

    def test_b4p_s14_l107_the_last_copy(self):
        o = Orders()
        o.hand = {"rush of salvation": 1}
        self.assertEqual(
            o._last_copy("Rush of Salvation"),
            " (your last Rush of Salvation in hand: once the cast resolves the order has no card left; a cancel at "
            "its next prompt keeps the card, and the order stays live)",
        )


class TestHandbookLines(unittest.TestCase):
    """Items 15, 19 and 12: the handbook's words (its 28,450-byte limit is pinned in test_eff / test_stall2)."""

    def test_reapers_edge_still_scores(self):
        hb = (HERE / "HANDBOOK.md").read_text(encoding="utf-8")
        self.assertNotIn("Banishing a unit gives no mastery", hb)
        self.assertIn("Banishing a unit without defeating it gives no mastery (Deadly Bargain)", hb)
        self.assertIn("Reaper's Edge", hb)

    def test_apostrophe_line(self):
        hb = (HERE / "HANDBOOK.md").read_text(encoding="utf-8")
        self.assertIn("`rules Martyrs Vexillum`", hb)

    def test_no_roll_quiet_point_rule(self):
        hb = (HERE / "HANDBOOK.md").read_text(encoding="utf-8")
        # S292 (H1): the order forms (quiet points included) moved to the first `orders` reply
        self.assertIn("damage with no roll can defeat your Seeker or a carrier this round", C.HELP_ORDERS)
        self.assertLessEqual(
            len(hb.encode("utf-8")), 28450
        )  # S279 (faults7 group 3): 28000 -> 28450 for six one-line facts


# the Lua rows (agent_view.lua AB.shot_rows -> AB.gains / AB.best_shots; spec/s273_view_griza4_spec.lua 7b, 11)
SM_MOVE = {"unit": "M1", "target": "E1", "through": "M2", "skill": "Spirit Master", "via": "move", "kind": "melee",
           "n": 2, "hit": 75, "kill": 60, "mean": 6, "worth": 4, "ev": 2.4}  # fmt: skip
DOOMED = "defeated anyway by Pact of Demise once M8's defeat completes: attacking it gains nothing"
SM_HEAD = (
    "M1 attack E1 through M2 with Spirit Master (1 AP each; 'skill Spirit Master on M2, E1') (melee x2, after a move"
)
GAINS_HEAD = "GAINS this round (each unit alone, its best target): "
SHOTS_HEAD = "BEST SHOTS this round (your top attacks by kill chance x worth, then mean damage; low odds included): "


class TestDoomedAndMovePoint(unittest.TestCase):
    """Items 7 and 11: a shot on the enemy a Pact of Demise now resolving defeats anyway (the Lua `doomed`, its v and
    ev 0) says so and is never the attack a stop or a note recommends; a plan "after a move" names the point the unit
    (a Spirit Master's master included) moves to (the Lua `move_x`, `move_z`)."""

    def test_rows_without_the_fields_are_unchanged(self):
        self.assertEqual(Core._gains_line([SM_MOVE], []), GAINS_HEAD + SM_HEAD + "): kill 60%, mean 6 dmg, worth 4")
        self.assertEqual(
            Core._best_shots_line({"shots": [SM_MOVE]}),
            SHOTS_HEAD + SM_HEAD + "): hit 75% an attack, mean 6 dmg, kill 60%, worth 4 if killed, kill x worth 2.4",
        )

    def test_the_spirit_master_move_point(self):
        g = dict(SM_MOVE, move_x=12.34, move_z=4.5)
        self.assertEqual(
            Core._gains_line([g], []), GAINS_HEAD + SM_HEAD + " to (12.3,4.5)): kill 60%, mean 6 dmg, worth 4"
        )
        self.assertIn(SM_HEAD + " to (12.3,4.5)): hit 75%", Core._best_shots_line({"shots": [g]}))

    def test_a_point_only_on_a_move_plan(self):
        g = dict(SM_MOVE, via="now", move_x=12.34, move_z=4.5)
        self.assertNotIn("(12.3,4.5)", Core._gains_line([g], []))

    def test_a_doomed_target_says_so(self):
        g = dict(SM_MOVE, via="now", doomed=DOOMED, ev=0)
        tail = "; Pact of Demise defeats E1 anyway: attacking it gains nothing"
        self.assertTrue(Core._gains_line([g], []).endswith("worth 4" + tail))
        self.assertTrue(Core._best_shots_line({"shots": [g]}).endswith("kill x worth 0" + tail))

    def _stop_core(self, shots):
        c = Core(Fake([]))
        c.best_shots = {"shots": shots}
        c.facts_dec = 7
        return c

    def test_no_passive_stop_on_a_doomed_shot_alone(self):
        d = dict(menu(7), round=3)
        doomed = dict(SM_MOVE, via="now", doomed=DOOMED, ev=0)
        self.assertIsNone(self._stop_core([doomed])._passive_stop(d))
        out = self._stop_core([doomed, dict(SM_MOVE, target="E2")])._passive_stop(d)
        self.assertIn("M1 attack E2", out)
        self.assertNotIn("E1", out.split("BEST SHOTS: ", 1)[1])

    def test_no_play_line_on_doomed_rows_alone(self):
        c = Core(Fake([]))
        doomed = dict(SM_MOVE, via="now", doomed=DOOMED, ev=0)
        c.best_shots = {"shots": [doomed]}
        c.gains_live = False
        c.play_round = 3
        d = dict(menu(7), round=3)
        v = {"round": 3, "phase": "action"}
        self.assertIsNone(c._play_line(d, v, {"gains": "GAINS ..."}))
        c.gains_live = True
        self.assertIsNotNone(c._play_line(d, v, {"gains": "GAINS ..."}))


class TestReachDoomedShot(unittest.TestCase):
    """Item 7 in `reach`: the Lua look.shots entry's `doomed` (true)."""

    def reach(self, shot):
        ad = Fake([])
        ad.query_reply["reach"] = {
            "ap": 2,
            "reach": [{"id": "E1", "rim": 0.5, "now": "melee"}],
            "look": {"moves": 1, "spd": 5, "shots": {"E1": shot}},
        }
        return Core(ad).reach("M3")

    def test_reach(self):
        shot = {"via": "now", "kind": "melee", "n": 2, "mean": 5.7, "kill": 82}
        plain = self.reach(shot)
        self.assertIn("mean 5.7 dmg, kill 82%\n", plain + "\n")
        self.assertEqual(
            self.reach(dict(shot, doomed=True)),
            plain.replace("kill 82%", "kill 82%; Pact of Demise defeats E1 anyway: attacking it gains nothing"),
        )


class TestProxyNoteDoomedAndPoint(On):
    """Items 7 and 11 in proxy_attack (the per-Seeker play note): no note on a doomed target; the move's point."""

    def test_proxy_note(self):
        self.only("proxy_attack")
        v = view()
        v["me"]["best_shots"] = {"shots": [dict(SM_MOVE, move_x=12.34, move_z=4.5)]}
        got = hint_lines(self.core([menu(1)], v).wait_for_turn(1))
        self.assertEqual(len(got), 1, got)
        self.assertIn("with Spirit Master (after a move to (12.3,4.5)):", got[0])
        v["me"]["best_shots"] = {"shots": [dict(SM_SHOT, doomed=DOOMED, ev=0)]}
        self.assertEqual(hint_lines(self.core([menu(1)], v).wait_for_turn(1)), [])


class TestRulesWithoutApostrophe(unittest.TestCase):
    """Item 19: `rules Martyr's Vexillum` broke the pilot's shell (six games); the name without its apostrophe is
    taken (the card query asked with the printed name)."""

    def test_name_without_the_apostrophe(self):
        ad = Fake([])

        def query(op, **kw):
            ad.queries.append((op, kw))
            if op == "card" and kw.get("name") == "Martyr's Vexillum":
                return {"name": "Martyr's Vexillum", "type": "relic", "cost": 2, "text": "Its text."}
            return {}

        ad.query = query
        out = Core(ad).rules("Martyrs Vexillum")
        self.assertTrue(out.startswith("Martyr's Vexillum (relic, cost 2): Its text."), out)

    def test_start_of_a_name_without_the_apostrophe(self):
        self.assertIn("Molech's Augury", C.names_starting("Molechs"))


# =====================================================================================================================
# S273 fix round: the independent verifier's report (view_verify.md: A3, A5, A6, A2 and the green mutations P5, P7, P8,
# P13-P17, P20, P24, P27)


class TestPactLineNeverItsOwnEnemy(On):
    """A3: the Spirit's Last Wail action is never advised on the enemy the Pact defeats anyway."""

    from test_strategy import TestReviewFixes

    burst_view = TestReviewFixes.burst_view
    pact_view = TestReviewFixes.pact_view

    def test_the_best_shot_is_the_paired_enemy(self):
        self.only("pact_line")
        got = hint_lines(self.core([menu(1)], self.pact_view()).wait_for_turn(1))
        self.assertEqual(len(got), 1, got)
        self.assertTrue(got[0].endswith("; M1 acts once first (Last Wail, up to 2 AP)"), got[0])
        self.assertNotIn("attack E1", got[0])

    def test_another_target_is_still_named(self):
        self.only("pact_line")
        v = self.pact_view()
        shots = v["me"]["best_shots"]["shots"]
        shots.append(dict(shots[0], target="E2", kill=20, ev=0.1))
        shots[0]["ev"] = 9.0  # the paired enemy still the best by ev
        got = hint_lines(self.core([menu(1)], v).wait_for_turn(1))
        self.assertTrue(got[0].endswith("; M1 acts once first (Last Wail, up to 2 AP): attack E2, kill 20%"), got[0])


class TestConditionalResistanceFixRound(TestConditionalResistance):
    """A5 and P7, P8: the Helm of Wrath tail with a heal or a `[damage]` line in the reply, a second Resistance item,
    and the order of the lines and a view read between decisions (Core._changes)."""

    def test_a_heal_above_half_is_no_applies(self):
        # 4/10 in the view, then Somber Surrender heals 4 (8/10) before the hit: Resistance off at the hit, so never
        # "applies"; the lower bound (4) is at half: the condition is said
        c = self.core(4)
        out = c._rolled_damage(["[heal] M1 (Tragedy of the Wronged) 4 -> 8 (healed 4, Somber Surrender)", self.HIT])
        self.assertTrue(out[1].endswith("; Resistance 2 applies only at or below half health (Helm of Wrath)"), out[1])

    def test_a_heal_that_stays_at_half_still_applies(self):
        c = self.core(4)
        out = c._rolled_damage(["[heal] M1 (Tragedy of the Wronged) 4 -> 5 (healed 1, Regeneration)", self.HIT])
        self.assertTrue(out[1].endswith("rolled damage 4; Resistance 2 applies"), out[1])

    def test_a_damage_line_earlier_counts(self):
        # P7: Hazardous / a spell took 4 first (8 -> 4): the hit may land at half, never "off"
        c = self.core(8)
        out = c._rolled_damage(
            ["[damage] M1 (Tragedy of the Wronged) lost 4 health to a spell (Twin Flames)", self.HIT]
        )
        self.assertTrue(out[1].endswith("; Resistance 2 applies only at or below half health (Helm of Wrath)"), out[1])

    def test_a_second_resistance_item_is_unconditional(self):
        # P8: Guardian's Aegis prints Resistance too: the plain "applies"
        c = self.core(10)
        c.units_now["M1"]["att"] = ["Helm of Wrath", "Guardian's Aegis"]
        self.assertTrue(c._rolled_damage([self.HIT])[0].endswith("rolled damage 4; Resistance 2 applies"))

    def test_a_view_between_decisions_resets_the_count_once(self):
        # the order: a reply's lines (the hit of 4 at 10/10), then the view read when the plan ends with the turn
        # passed (Core._changes: hp 6, the hit included), then the next reply's hit: read against hp 6, the 4 not
        # subtracted again (6 > half: off)
        ad = Fake([])
        v = view()
        v["units"] = [dict(self.core(6).units_now["M1"], x=0, z=0)]
        ad.view_data = v
        c = Core(ad)
        c.units_now = self.core(10).units_now
        first = c._rolled_damage([self.HIT])
        self.assertTrue(first[0].endswith("; Resistance 2 off: above half health (Helm of Wrath)"), first)
        c._changes()
        self.assertEqual(c.units_now["M1"]["hp"], 6)
        out = c._rolled_damage([self.HIT])
        self.assertTrue(out[0].endswith("; Resistance 2 off: above half health (Helm of Wrath)"), out[0])

    def test_a_heal_before_the_view_is_not_counted_after_it(self):
        # 4/10, healed 4 (8/10), then 3 damage (5/10); the view read then (hp 5) includes both: the next hit lands at
        # half, and the heal already in that hp is not added again
        ad = Fake([])
        v = view()
        v["units"] = [dict(self.core(5).units_now["M1"], x=0, z=0)]
        ad.view_data = v
        c = Core(ad)
        c.units_now = self.core(4).units_now
        c._rolled_damage(
            [
                "[heal] M1 (Tragedy of the Wronged) 4 -> 8 (healed 4, Somber Surrender)",
                "[damage] M1 (Tragedy of the Wronged) lost 3 health to a spell (Twin Flames)",
            ]
        )
        c._changes()
        out = c._rolled_damage([self.HIT])
        self.assertTrue(out[0].endswith("rolled damage 4; Resistance 2 applies"), out[0])


class TestDistractZeroDamage(unittest.TestCase):
    """P5: an attack line of 0 damage (fully prevented) in the answer's events is no later hit."""

    def test_zero_damage_is_not_listed(self):
        st = {"unit": "M3", "hp": 5, "worth": 5, "damage": 4, "attacker": "E1",
              "after_reaction": {"name": "Distract", "damage": 1, "hp": 5}}  # fmt: skip
        d = _p(64, "distract", DISTRACT_OPTS, unit="M3", stakes=st)
        sel = _p(65, "action_select_unit", [{"code": "1", "label": "activate M1 (Griza, Lingering Wound)"}])
        units = [
            {"id": "M3", "card": "Brighthold Custodian", "mine": True, "hp": 2, "max_hp": 15, "x": 0, "z": 0},
            {"id": "E1", "card": "Polinore, Prime Archivist", "mine": False, "hp": 14, "max_hp": 14, "x": 3, "z": 1},
        ]
        events = [
            "Blue (enemy) Polinore, Prime Archivist vs Brighthold Custodian — d20=13 + acc=4 = 17 vs def=11 "
            "→ graze, damage=0",
            "[damage] M3 (Brighthold Custodian) lost 2 health to a spell (Twin Flames)",
        ]
        line = _answer(d, sel, units, events)
        self.assertNotIn("from a later attack", line)
        self.assertIn("then, in these events: 2 to a spell (Twin Flames)", line)


class TestQuietPointNoRollTerms(TestQuietPointNoRoll):
    """P13-P17, P20: each term of the quiet-point wake."""

    def core(self, hp=2, carrier=True, deck=None, **unit):
        c = super().core(hp=hp, carrier=carrier, deck=deck)
        c.view_now["units"][0].update(unit)
        return c

    def test_exactly_half_wakes(self):
        c = self.core(hp=2, max_hp=4)
        self.assertIsNone(c.orders.apply(_quiet()))

    def test_persist_ready_passes(self):
        self.assertEqual(self.core(skills="Persist").orders.apply(_quiet())[0], "2")

    def test_a_unit_in_its_last_wail_passes(self):
        self.assertEqual(self.core(wail=True).orders.apply(_quiet())[0], "2")

    def test_the_seeker_wakes(self):
        c = self.core(carrier=False, seeker=True)
        d = _quiet()
        self.assertIsNone(c.orders.apply(d))
        self.assertIn("M1 (your Seeker, hp 2) can be defeated this round", c.orders.held[d["id"]])

    def test_outside_the_action_phase_nothing_is_asked(self):
        c = self.core()
        c.view_now["phase"] = "end"
        self.assertEqual(c.orders.apply(_quiet())[0], "2")
        self.assertEqual([q for q in c.adapter.queries if q[0] == "deck"], [])

    def test_a_new_game_wakes_again(self):
        c = self.core()
        self.assertIsNone(c.orders.apply(_quiet(7)))
        v = c.view_now
        c._new_game()
        c.view_now = v
        c.units_now = {u["id"]: u for u in v["units"]}
        c.orders.units = c.units_now
        # the same round, unit, cards and units; the new game's decision ids start again
        self.assertIsNone(c.orders.apply(_quiet(1)))


class TestRulesBareNameAmongSeveral(unittest.TestCase):
    """P24: a name without its apostrophe that starts several names is the one printed name it spells."""

    def test_bare_name_with_several_starts(self):
        ad = Fake([])

        def query(op, **kw):
            ad.queries.append((op, kw))
            if op == "card" and kw.get("name") == "Martyr's Vexillum":
                return {"name": "Martyr's Vexillum", "type": "relic", "cost": 2, "text": "Its text."}
            return {}

        ad.query = query
        names = ["Martyr's Vexillum", "Martyr's Vexillum Ascendant"]
        with mock.patch.object(C, "known_names", return_value=names):
            self.assertEqual(len(C.names_starting("Martyrs Vexillum")), 2, "PRECONDITION: several starts")
            out = Core(ad).rules("Martyrs Vexillum")
        self.assertTrue(out.startswith("Martyr's Vexillum (relic, cost 2): Its text."), out)


class TestGainsLive(unittest.TestCase):
    """P27: `gains_live` (the PLAY line's GAINS) is False when every GAINS row is on a doomed target."""

    def test_doomed_rows_alone(self):
        c = Core(Fake([]))
        v = view()
        v["me"]["gains"] = [dict(SM_MOVE, via="now", doomed=DOOMED, ev=0)]
        c._view_lines(v)
        self.assertFalse(c.gains_live)
        v["me"]["gains"].append(dict(SM_MOVE, via="now", target="E2"))
        c._view_lines(v)
        self.assertTrue(c.gains_live)


class TestExposureHalvesEach(unittest.TestCase):
    """A6: the connector's merge of two identical EXPOSURE halves says each part alone (the Lua wording), and the
    game miner still reads such a text as both halves."""

    H = "E3 ranged x1 (after a move) = 1 attack, mean 2.3 dmg on hp 16, together kill 40%"

    def test_merge_wording(self):
        t = f"EXPOSURE M5: rest of this round: {self.H}; their next activations there: {self.H}"
        out = C.scrub(t)
        self.assertEqual(
            out, f"EXPOSURE M5: each of this round and next round (their next activations) there: {self.H}"
        )
        self.assertNotIn("rest of this round and", out)

    def test_the_miner_reads_both_halves(self):
        import mine_games as MG

        out = C.scrub(f"EXPOSURE M5: rest of this round: {self.H}; their next activations there: {self.H}")
        self.assertEqual(MG._kill_parts(out), {"this_round": 40, "next_round": 40, "this_or_next": 40})
        lua = C.scrub(f"EXPOSURE M5: each of this round and their next activations: {self.H}")
        self.assertEqual(MG._kill_parts(lua), {"this_round": 40, "next_round": 40, "this_or_next": 40})


class TestHandbookPlansHidden(unittest.TestCase):
    """A2: the live-game instruction to keep plans hidden is back (in the handbook's opening lines)."""

    def test_keep_your_plans_to_yourself(self):
        hb = (HERE / "HANDBOOK.md").read_text(encoding="utf-8")
        self.assertIn("keep your plans to yourself", hb.split("## How to play", 1)[0])
        flat = " ".join(hb.lower().split())
        self.assertIn("never reveal your hand, your face-down bids, your mulligan or what you intend to do next", flat)
        self.assertLessEqual(
            len(hb.encode("utf-8")), 28450
        )  # S279 (faults7 group 3): 28000 -> 28450 for six one-line facts


if __name__ == "__main__":
    unittest.main()
