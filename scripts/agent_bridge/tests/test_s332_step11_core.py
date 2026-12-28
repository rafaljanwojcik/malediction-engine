"""S332 step 11 (pilot reports, planeval11): the connector faults in core.py.

- F2a (r011 p1): a quiet point woke the seat once an activation; after one pass, later quiet points in that activation
  were passed while the carrier kept losing health. The wake key now holds the units' health (the Lua
  `quiet_guard.unit_state`), so a new loss wakes the seat again.
- F2b: a pass while a unit at stake has lost health this activation, or the activating enemy likely kills it, is never
  silent: the pass says so.
- F2c (r000 p2): 'swift <card> at quiet points' woke the seat at its OWN activation-start swift step too. Fix round
  (D2): that step is raised only before an activation-start effect resolves, so it wakes the seat again.
- Fix round: HELP_ORDERS as built, B-WAKE (only something new wakes), D3 (a lethal spell at an activation start), D4
  (the Disruptor surcharge on the HAND line), TC8 / TC18 cover.
- F30 (r007 p1): 'move toward X all' stopped on its FIRST leg's exposure, though a middle landing's exposure is no stop.
- F17 (r012 p1): 'activate M4', 'skill Rushdown on E1' activated M4, then found no charge.
- F35 (r006 p1): `reach`'s husk line offered a move point farther from the husk than where the unit stands.
- F58 (r018 p1): "AFTER YOUR retaliation_offer ANSWER: E11 hp 10 -> defeated" after a free hit of 4; a later Pact of
  Demise defeated it.
- F49 (r011 p1): the Lobotomy decline note said a Seeker "has no spell ability"; Lobotomy chooses "a non-Seeker enemy".
- F57 (r003 p1): Graft's target prompt said "the spell you are casting"; Graft is a skill.
- F43 (r004 p1): the Everkeep prompt help names the order as a command to send with `orders`.

    python -m unittest test_s332_step11_core      (from scripts/agent_bridge/tests)
"""

from __future__ import annotations

import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(Path(__file__).resolve().parent))
import core as C  # noqa: E402
from core import Core, Orders  # noqa: E402
from test_core import VIEW, Fake, menu, prompt  # noqa: E402

# ------------------------------------------------------------------------------------------------------------ F2


def guard(hp: int = 12, lost: int = 0, why=("carrier",), unit: str = "M2", carrier_seeker=True, act="E3") -> dict:
    return {
        "units": [unit],
        "act": act,
        "carrier_seeker": carrier_seeker,
        "text": f"Chimer Improvement castable now; at stake this activation: {unit} (RELIC carrier, hp {hp}) can be "
        "attacked by E3 melee x2 (in reach now), kill 40%",
        "unit_state": [{"unit": unit, "hp": hp, "lost": lost, "worth": 8, "kill": 40, "why": list(why)}],
    }


def window(n: int, g: dict | None, rnd: int = 2, **kw) -> dict:
    d = {
        "id": n,
        "type": "proactive_swift_window",
        "round": rnd,
        "options": [
            {"code": "1", "kind": "swift", "card": "Chimer Improvement", "label": "cast Chimer Improvement (3)"},
            {"code": "2", "kind": "pass", "label": "pass"},
        ],
    }
    if g is not None:
        d["quiet_guard"] = g
    d.update(kw)
    return d


class TestF2aWakeAgainOnNewLoss(unittest.TestCase):
    def test_a_new_loss_of_health_wakes_the_seat_again(self):
        o = Orders()
        self.assertIsNone(o.apply(window(1, guard(12))))
        self.assertEqual(o.apply(window(2, guard(12)))[0], "2")  # nothing changed: passed
        self.assertIsNone(o.apply(window(3, guard(3, lost=9))))  # the carrier lost 9: asked again
        self.assertIn("QUIET POINT", o.held[3])
        self.assertIn("hp 3", o.held[3])

    def test_the_wake_line_says_when_it_asks_again(self):
        o = Orders()
        o.apply(window(1, guard(12)))
        self.assertIn("asked again when one of these units loses health", o.held[1])

    def test_control_an_older_game_side_without_unit_state_keeps_the_once_key(self):
        o = Orders()
        g = guard(12)
        g.pop("unit_state")
        self.assertIsNone(o.apply(window(1, g)))
        self.assertEqual(o.apply(window(2, g)), ("2", None))


def guard2(units: dict, act="E3") -> dict:
    """A quiet_guard for several units: {code: (hp, lost)}."""
    return {
        "units": list(units),
        "act": act,
        "carrier_seeker": True,
        "text": "Chimer Improvement castable now; at stake this activation: " + ", ".join(units),
        "unit_state": [
            {"unit": u, "hp": hp, "lost": lost, "worth": 8, "kill": 40, "why": ["carrier"]}
            for u, (hp, lost) in units.items()
        ],
    }


class TestBWakeOnlyOnSomethingNew(unittest.TestCase):
    """Fix round (B-WAKE-SET-CHANGE): the wake key held the set of units at stake, so a unit LEAVING the set (its kill
    chance dropped, or it was defeated) woke the seat again with nothing new."""

    def test_a_unit_leaving_the_stake_does_not_wake_again(self):
        o = Orders()
        self.assertIsNone(o.apply(window(1, guard2({"M2": (12, 0), "M3": (6, 0)}))))
        self.assertEqual(o.apply(window(2, guard2({"M2": (12, 0)})))[0], "2")

    def test_a_unit_coming_back_with_no_new_loss_does_not_wake(self):
        o = Orders()
        o.apply(window(1, guard2({"M2": (12, 0), "M3": (6, 0)})))
        o.apply(window(2, guard2({"M2": (12, 0)})))
        self.assertEqual(o.apply(window(3, guard2({"M2": (12, 0), "M3": (6, 0)})))[0], "2")

    def test_control_a_new_unit_at_stake_wakes(self):
        o = Orders()
        o.apply(window(1, guard2({"M2": (12, 0)})))
        self.assertIsNone(o.apply(window(2, guard2({"M2": (12, 0), "M3": (6, 0)}))))

    def test_control_more_loss_on_one_unit_wakes(self):
        o = Orders()
        o.apply(window(1, guard2({"M2": (12, 0), "M3": (6, 1)})))
        self.assertEqual(o.apply(window(2, guard2({"M2": (12, 0), "M3": (6, 1)})))[0], "2")
        self.assertIsNone(o.apply(window(3, guard2({"M2": (12, 0), "M3": (4, 3)}))))

    def test_control_a_heal_is_no_new_loss(self):
        # an older game side (no `lost`): the hp is read, and a higher hp is no loss
        o = Orders()
        g = guard2({"M2": (6, 0)})
        g["unit_state"][0].pop("lost")
        o.apply(window(1, g))
        g2 = guard2({"M2": (8, 0)})
        g2["unit_state"][0].pop("lost")
        self.assertEqual(o.apply(window(2, g2))[0], "2")
        g3 = guard2({"M2": (5, 0)})
        g3["unit_state"][0].pop("lost")
        self.assertIsNone(o.apply(window(3, g3)))

    def test_control_another_activation_wakes_again(self):
        o = Orders()
        o.apply(window(1, guard2({"M2": (12, 0)})))
        self.assertIsNone(o.apply(window(2, guard2({"M2": (12, 0)}, act="E4"))))

    def test_control_no_unit_state_a_unit_leaving_does_not_wake_one_joining_does(self):
        o = Orders()
        g = guard2({"M2": (12, 0), "M3": (6, 0)})
        g.pop("unit_state")
        self.assertIsNone(o.apply(window(1, g)))
        g1 = guard2({"M2": (12, 0)})
        g1.pop("unit_state")
        self.assertEqual(o.apply(window(2, g1)), ("2", None))
        g2 = guard2({"M2": (12, 0), "M4": (6, 0)})
        g2.pop("unit_state")
        self.assertIsNone(o.apply(window(3, g2)))


class TestF2bNoSilentPassWhileAUnitLosesHealth(unittest.TestCase):
    def test_a_pass_after_the_wake_names_the_loss(self):
        o = Orders()
        self.assertIsNone(o.apply(window(1, guard(3, lost=9))))
        r = o.apply(window(2, guard(3, lost=9)))
        self.assertEqual(r[0], "2")
        self.assertIsNotNone(r[1])
        self.assertIn("M2", r[1])
        self.assertIn("lost 9", r[1])
        self.assertIn("Chimer Improvement", r[1])
        # TC18: no decline order made this pass: the seat was asked already
        self.assertIn("asked already for this state this activation", r[1])
        self.assertNotIn("passes it", r[1])

    def test_tc18_the_carrier_damage_since_the_last_pass_is_said_with_it(self):
        o = Orders()
        self.assertIsNone(o.apply(window(1, guard(3, lost=9))))
        hits = [{"seq": 4, "unit": "M2", "amount": 9, "source": "an attack by E3"}]
        r = o.apply(window(2, guard(3, lost=9), carriers_hit=hits))
        self.assertIn("; carrier damage since the last one: M2 lost 9 hp (an attack by E3)", r[1] or "")

    def test_a_likely_kill_is_named_too(self):
        o = Orders()
        g = guard(2, lost=0, why=("likely_kill",), unit="M3", carrier_seeker=None)
        self.assertIsNone(o.apply(window(1, g)))
        r = o.apply(window(2, g))
        self.assertEqual(r[0], "2")
        self.assertIn("M3", r[1] or "")

    def test_a_decline_order_still_passes_but_says_so(self):
        o = Orders()
        o.set("swift chimer improvement never")
        g = guard(2, lost=4, why=("likely_kill",), unit="M3", carrier_seeker=None)
        r = o.apply(window(1, g))
        self.assertEqual(r[0], "2")
        self.assertIn("M3", r[1] or "")
        # TC18: the decline order made the pass, and the note names it
        self.assertIn("'swift chimer improvement never' passes it", r[1] or "")
        self.assertNotIn("asked already", r[1] or "")

    def test_control_a_stake_with_no_loss_and_no_likely_kill_passes_silently_after_the_wake(self):
        o = Orders()
        o.apply(window(1, guard(12)))
        self.assertEqual(o.apply(window(2, guard(12))), ("2", None))


class TestF2cOwnActivationStartStep(unittest.TestCase):
    """Fix round (D2-OWN-START-SKIP): the engine raises the seat's own activation-start swift step only when an
    activation-start effect is about to resolve (spells_swift.lua offer_activation_start_swifts: names_for gives the
    active seat nothing otherwise), e.g. a unit starting in Hazardous terrain. It is the one cast before that effect, so
    'swift X at quiet points' wakes the seat there. The decision carries no field telling a harmful effect from a heal,
    so it always wakes."""

    OWN = "A SWIFT STEP (an activation starts, before its 'whenever you activate' abilities) in your activation of M1"

    def test_the_quiet_points_order_wakes_at_the_seats_own_activation_start_step(self):
        # M1 starts its activation in Hazardous terrain: the step is raised before the damage resolves
        o = Orders()
        o.set("swift chimer improvement at quiet points")
        r = o.apply(window(1, None, unit="M1", unit_mine=True, info=self.OWN + ": you may cast one listed swift now"))
        self.assertIsNone(r)

    def test_control_without_the_order_the_own_step_is_passed(self):
        o = Orders()
        r = o.apply(window(1, None, unit="M1", unit_mine=True, info=self.OWN + ": you may cast one listed swift now"))
        self.assertEqual(r, ("2", None))

    def test_control_the_enemys_quiet_point_still_wakes(self):
        o = Orders()
        o.set("swift chimer improvement at quiet points")
        info = "A QUIET POINT in the enemy's activation of E1: you may cast one listed swift now, or pass"
        self.assertIsNone(o.apply(window(1, None, unit="E1", unit_mine=False, info=info)))

    def test_control_another_own_swift_step_still_wakes(self):
        o = Orders()
        o.set("swift chimer improvement at quiet points")
        info = "A SWIFT STEP (your attack roll is known, before the result is scored) in your activation of M1"
        self.assertIsNone(o.apply(window(1, None, unit="M1", unit_mine=True, info=info)))


# ----------------------------------------------------------------------------------------------------------- F30


def toward_reply(legs, **kw):
    r = {"legs": legs, "x": legs[-1]["x"], "z": legs[-1]["z"], "moves_left": 0}
    r.update(kw)
    return r


EXPO = [{"text": "EXPOSURE M1 at (1,1): E1 melee x2 = 2 attacks, together kill 60%", "kind": "exposure"}]


class TestF30FirstLegExposureIsNoStop(unittest.TestCase):
    def run_plan(self, reply, n_menus=3):
        ad = Fake([menu(1), menu(2, ap=1), menu(3, ap=0)][:n_menus])
        ad.query_reply["toward"] = reply
        core = Core(ad)
        core.wait_for_turn(5)
        return ad, core.act(["move toward E1 all"])

    def test_the_first_legs_exposure_does_not_stop_a_two_move_walk(self):
        ad, out = self.run_plan(
            toward_reply(
                [
                    {"x": 1.0, "z": 1.0, "moved": 6, "left": 6},
                    {"x": 2.0, "z": 3.0, "moved": 6, "left": 0, "check": {"valid": True}},
                ],
                stops=EXPO,
            )
        )
        self.assertEqual(len(ad.answers), 2, out)

    def test_control_a_first_leg_hazard_stop_still_stops(self):
        ad, out = self.run_plan(
            toward_reply(
                [
                    {"x": 1.0, "z": 1.0, "moved": 6, "left": 6},
                    {"x": 2.0, "z": 3.0, "moved": 6, "left": 0, "check": {"valid": True}},
                ],
                stops=[{"text": "M1 ends in Hazardous 3 at (1,1)", "kind": "hazard_end"}],
            )
        )
        self.assertEqual(ad.answers, [], out)
        self.assertIn("Hazardous 3", out)

    def test_control_a_single_move_still_stops_on_its_exposure(self):
        ad = Fake([menu(1), menu(2, ap=1)])
        ad.query_reply["toward"] = {"x": 1.0, "z": 1.0, "moved": 6, "left": 0, "stops": EXPO}
        core = Core(ad)
        core.wait_for_turn(5)
        out = core.act(["move toward E1"])
        self.assertEqual(ad.answers, [], out)
        self.assertIn("together kill 60%", out)

    def test_control_an_older_reply_without_the_last_legs_check_keeps_the_first_legs_exposure(self):
        ad, out = self.run_plan(
            toward_reply(
                [{"x": 1.0, "z": 1.0, "moved": 6, "left": 6}, {"x": 2.0, "z": 3.0, "moved": 6, "left": 0}],
                stops=EXPO,
            )
        )
        self.assertEqual(ad.answers, [], out)


# ----------------------------------------------------------------------------------------------------------- F17


class TestF17RushdownCheckedBeforeActivation(unittest.TestCase):
    WHY = "no charge: E1 is 14.2\" away, beyond M4's charge range"

    def _core(self, row):
        sel = prompt(30, "action_select_unit", [{"code": "1", "label": "activate M4 (Nar'Tak Bluebane)"}])
        sel["options"].append({"code": "2", "label": "activate M2 (Hunter's Scenthound)"})
        ad = Fake([sel, menu(31, unit="M4")])
        ad.query_reply["reach"] = {"reach": [row]}
        core = Core(ad)
        core.wait_for_turn(1)
        return ad, core

    def test_a_rushdown_step_with_no_charge_stops_before_the_activation(self):
        ad, core = self._core({"id": "E1", "rim": 14.2, "charge": False, "charge_why": self.WHY})
        out = core.act(["activate M4", "skill Rushdown on E1"])
        self.assertEqual(ad.answers, [], out)
        self.assertIn("would be refused", out)
        self.assertIn("beyond M4's charge range", out)

    def test_the_form_without_on_too(self):
        ad, core = self._core({"id": "E1", "rim": 14.2, "charge": False, "charge_why": self.WHY})
        core.act(["activate M4", "skill rushdown E1"])
        self.assertEqual(ad.answers, [])

    def test_control_a_rushdown_with_a_charge_goes(self):
        ad, core = self._core({"id": "E1", "rim": 5.0, "charge": True})
        core.act(["activate M4", "skill Rushdown on E1"])
        self.assertEqual(ad.answers[0][:2], (30, "1"))

    def test_control_another_skill_is_not_checked_as_a_charge(self):
        ad, core = self._core({"id": "E1", "rim": 14.2, "charge": False, "charge_why": self.WHY})
        core.act(["activate M4", "skill Onslaught on E1"])
        self.assertEqual(ad.answers[0][:2], (30, "1"))


# ----------------------------------------------------------------------------------------------------------- F35


class TestF35HuskPointFartherIsNotOffered(unittest.TestCase):
    def reach(self, after_rim):
        ad = Fake([])
        ad.query_reply["reach"] = {
            "ap": 2,
            "husks": [
                {"id": "husk_2", "rim": 2.8, "why": "too far", "after_move": {"x": -5.7, "z": -4.2, "rim": after_rim}}
            ],
        }
        return Core(ad).reach("M1")

    def test_a_move_point_farther_than_now_is_not_offered(self):
        out = self.reach(6.5)
        self.assertNotIn("a move to (-5.7,-4.2)", out)
        self.assertIn('leaves it 6.5" away, farther than now', out)
        self.assertIn("no move point is offered", out)

    def test_control_a_nearer_point_is_offered(self):
        out = self.reach(1.5)
        self.assertIn('a move to (-5.7,-4.2) leaves it 1.5" away', out)


# ----------------------------------------------------------------------------------------------------------- F58

FREE = "Red (you) Polinore, Prime Archivist free-hits Disgraced Kinship — d20=10 + acc=4 = 14 vs def=11 → hit, rolled damage 4"


class TestF58RetaliationNotCreditedWithALaterDefeat(unittest.TestCase):
    def core(self):
        c = Core(Fake([]))
        c.units_now = {"M1": {"id": "M1", "card": "Polinore, Prime Archivist", "hp": 7}}
        c._react_card = "Disgraced Kinship"
        return c

    def test_a_free_hit_short_of_the_health_is_not_the_defeat(self):
        c = self.core()
        evs = [FREE, "[spell] Blue (enemy) casts Pact of Demise (channel)"]
        out = c._reaction_after(("retaliation_offer", "E11", 10, False, None, {}), settled=True, evs=evs)
        self.assertIn("E11 hp 10 -> defeated", out)
        self.assertIn("your free hit: 4 (a hit)", out)
        self.assertIn("the defeat came after it", out)

    def test_control_a_free_hit_that_covers_the_health_keeps_the_plain_line(self):
        c = self.core()
        out = c._reaction_after(
            ("retaliation_offer", "E11", 4, False, None, {}), settled=True, evs=[FREE.replace("damage 4", "damage 5")]
        )
        self.assertIn("E11 hp 4 -> defeated (gone from the board)", out)
        self.assertNotIn("free hit:", out)

    def test_control_a_survivor_keeps_lost_n(self):
        c = self.core()
        c.units_now["E11"] = {"id": "E11", "card": "Disgraced Kinship", "hp": 6}
        out = c._reaction_after(("retaliation_offer", "E11", 10, False, None, {}), settled=True, evs=[FREE])
        self.assertIn("E11 hp 10 -> 6 (lost 4)", out)

    # TC8: the terms only a fixture of its own decides

    LATER = "Blue (enemy) Shade attacks vs Disgraced Kinship — d20=15 + acc=3 = 18 vs def=11 → hit, rolled damage 6"

    def test_tc8_a_later_attack_line_is_said_apart(self):
        c = self.core()
        out = c._reaction_after(("retaliation_offer", "E11", 10, False, None, {}), settled=True, evs=[FREE, self.LATER])
        self.assertIn("your free hit: 4 (a hit) on hp 10; then, in these events: 6 from a later attack (a hit)", out)

    def test_tc8_a_later_damage_line_is_said_apart(self):
        c = self.core()
        dmg = "[damage] E11 (Disgraced Kinship) lost 6 health to Pact of Demise"
        out = c._reaction_after(("retaliation_offer", "E11", 10, False, None, {}), settled=True, evs=[FREE, dmg])
        self.assertIn("your free hit: 4 (a hit) on hp 10; then, in these events: 6 to Pact of Demise", out)

    def test_tc8_a_damage_line_on_another_unit_is_not_this_ones(self):
        c = self.core()
        dmg = "[damage] E12 (Disgraced Kinship) lost 6 health to Pact of Demise"
        out = c._reaction_after(("retaliation_offer", "E11", 10, False, None, {}), settled=True, evs=[FREE, dmg])
        self.assertIn("the defeat came after it", out)
        self.assertNotIn("6 to Pact of Demise", out)

    def test_tc8_another_unit_of_the_same_card_on_the_board_claims_no_later_attack(self):
        # E11 is gone; E12 has the same card, so "vs Disgraced Kinship" may be E12's: not counted as E11's
        c = self.core()
        c.units_now["E12"] = {"id": "E12", "card": "Disgraced Kinship", "hp": 8}
        out = c._reaction_after(("retaliation_offer", "E11", 10, False, None, {}), settled=True, evs=[FREE, self.LATER])
        self.assertNotIn("from a later attack", out)
        self.assertIn("your free hit: 4 (a hit) on hp 10; the defeat came after it", out)

    def test_tc8_a_free_hit_equal_to_the_health_is_the_defeat(self):
        c = self.core()
        out = c._reaction_after(("retaliation_offer", "E11", 4, False, None, {}), settled=True, evs=[FREE, self.LATER])
        self.assertIn("E11 hp 4 -> defeated (gone from the board)", out)
        self.assertNotIn("free hit:", out)

    def test_tc8_a_free_hit_one_short_of_the_health_is_not(self):
        c = self.core()
        out = c._reaction_after(("retaliation_offer", "E11", 5, False, None, {}), settled=True, evs=[FREE])
        self.assertIn("your free hit: 4 (a hit) on hp 5", out)


# ----------------------------------------------------------------------------------------------------------- F49


def lobotomy_window(activating):
    return {
        "status": "decision",
        "id": 7,
        "seat": "player1",
        "type": "swift_reaction",
        "window": "enemy_activation_start",
        "activating": activating,
        "options": [
            {"code": "1", "label": "cast Lobotomy (3)", "kind": "swift", "card": "Lobotomy"},
            {"code": "9", "label": "decline", "kind": "decline"},
        ],
    }


class TestF49LobotomyNoteForASeeker(unittest.TestCase):
    def test_a_seeker_is_said_to_be_out_of_lobotomys_reach(self):
        o = Orders()
        o.units = {"E1": {"skills": "Nimble", "seeker": True}}
        r = o.apply(lobotomy_window({"id": "E1", "seeker": True, "can_attack": []}))
        self.assertEqual(r[0], "9")
        self.assertNotIn("no spell ability of", r[1])
        self.assertIn("a Seeker: Lobotomy chooses a non-Seeker enemy", r[1])

    def test_control_a_non_seeker_keeps_the_spell_ability_clause(self):
        o = Orders()
        o.units = {"E2": {"skills": "Nimble"}}
        r = o.apply(lobotomy_window({"id": "E2", "can_attack": []}))
        self.assertIn("no spell ability of", r[1])


# ----------------------------------------------------------------------------------------------------------- F57


class TestF57SkillSlotPromptsNameTheSkill(unittest.TestCase):
    def asked(self, ty, prompt_words):
        d = prompt(5, ty, [{"code": "1", "label": "target M4 (Epitaph Librarian)"}])
        d["prompt"] = prompt_words
        return next(x for x in Core(Fake([]))._decision_text(d).split("\n") if x.startswith("ASKED: "))

    def test_graft_target_prompt_is_worded_as_a_skill(self):
        line = self.asked("action_select_spell_target", 'Graft — which ally within 3" performs the action?')
        self.assertNotIn("the spell you are casting", line)
        self.assertIn("Graft", line)
        self.assertIn("ability", line)

    def test_graft_mode_prompt_is_worded_as_a_skill(self):
        line = self.asked("action_select_spell_slot_mode", "Graft — use which of its abilities or stats?")
        self.assertNotIn("how the spell resolves", line)

    def test_control_a_spell_keeps_the_spell_words(self):
        line = self.asked("action_select_spell_target", "Twin Flames — choose up to 2 targets")
        self.assertIn("the spell you are casting", line)


# ----------------------------------------------------------------------------------------------------------- F43


class TestF43EverkeepHelpNamesTheOrdersCommand(unittest.TestCase):
    def test_the_everkeep_help_says_it_is_sent_with_orders(self):
        h = C.PROMPT_HELP["everkeep_reliquary"]
        # S350 (step 13 M29): the '!' form, as the GUARD holds the plain one for the bearer (a relic carrier)
        self.assertIn("'orders decline everkeep_reliquary always!'", h)
        self.assertIn("not a plan step", h)


# ------------------------------------------------------------------------------------- fix round: HELP_ORDERS


class TestHelpOrdersQuietPointsAsBuilt(unittest.TestCase):
    """HELP-ORDERS-STALE-QUIET: the help said 'once an activation for those units' and named no plain unit."""

    def test_the_help_says_the_seat_is_asked_again_on_a_new_loss(self):
        h = " ".join(C.HELP_ORDERS.split())
        self.assertNotIn("once an activation for those units", h)
        self.assertIn(
            "a `QUIET POINT` line, and again in that activation when one of those units loses more health or another "
            "unit comes to be at stake",
            h,
        )

    def test_the_help_names_the_likely_killed_plain_unit(self):
        h = " ".join(C.HELP_ORDERS.split())
        self.assertIn("any other unit of yours it likely kills (50%+)", h)

    def test_the_help_says_a_pass_in_that_state_is_said(self):
        h = " ".join(C.HELP_ORDERS.split())
        self.assertIn("a pass while one of them has lost health or is likely killed says so", h)


# ------------------------------------------------------------------------- fix round: D3 (stakes.activation)

LETHAL_LINE = (
    "Liastrum Discharge (3 echo): 3 dmg, any range (in its hand); a copy may be in its hand; enemy echo 4; LETHAL on M2 "
    "(hp 3)"
)


def start_window(activating):
    return {
        "status": "decision",
        "id": 8,
        "seat": "player1",
        "type": "swift_reaction",
        "window": "enemy_activation_start",
        "stakes": {"activation": activating},
        "options": [
            {"code": "1", "label": "cast Neutralizing Ward (2)", "kind": "swift", "card": "Neutralizing Ward"},
            {"code": "9", "label": "decline", "kind": "decline"},
        ],
    }


class TestD3SpellLethalAtActivationStart(unittest.TestCase):
    """D3-SPELL-LETHAL-UNREAD: the Lua `stakes.activation.spell_lethal` (a damage spell the activating side can cast
    now defeats a unit of the seat's, agent_view.lua AB.spell_exposure's "; LETHAL on ") holds the window."""

    def test_a_lethal_spell_holds_a_decline_order(self):
        o = Orders()
        o.set("decline swifts")
        act = {
            "unit": "E2",
            "card": "Conclave Scholar",
            "can_attack": [],
            "spells": [LETHAL_LINE],
            "spell_lethal": True,
        }
        self.assertIsNone(o.apply(start_window(act)))
        held = o.held.get(8) or ""
        self.assertIn("ORDER HELD", held)
        self.assertIn("Liastrum Discharge", held)
        self.assertIn("LETHAL on M2 (hp 3)", held)

    def test_a_lethal_spell_holds_a_when_order_that_would_decline(self):
        o = Orders()
        o.set("swift neutralizing ward when seeker activates")
        act = {
            "unit": "E2",
            "card": "Conclave Scholar",
            "can_attack": [],
            "spells": [LETHAL_LINE],
            "spell_lethal": True,
        }
        self.assertIsNone(o.apply(start_window(act)))
        self.assertIn("LETHAL on M2", o.held.get(8) or "")

    def test_only_the_lethal_lines_are_named_and_only_their_lethal_part(self):
        o = Orders()
        o.set("decline swifts")
        other = "Twin Flames (2 echo): 2 dmg to each of up to 2 targets, any range (in its hand); enemy echo 4"
        line = LETHAL_LINE + "; after reductions M5 takes 1"
        act = {"unit": "E2", "can_attack": [], "spells": [other, line], "spell_lethal": True}
        self.assertIsNone(o.apply(start_window(act)))
        held = o.held.get(8) or ""
        self.assertIn("a damage spell its side can cast now is LETHAL: Liastrum Discharge: LETHAL on M2 (hp 3)", held)
        self.assertNotIn("Twin Flames", held)
        self.assertNotIn("after reductions", held)

    def test_control_a_spell_that_is_not_lethal_is_declined(self):
        o = Orders()
        o.set("decline swifts")
        line = LETHAL_LINE.split("; LETHAL")[0]
        act = {"unit": "E2", "card": "Conclave Scholar", "can_attack": [], "spells": [line]}
        r = o.apply(start_window(act))
        self.assertEqual(r[0], "9")

    def test_control_the_flag_alone_holds_too(self):
        # an older line format: the flag is the engine's verdict, the lines only name the spell
        o = Orders()
        o.set("decline swifts")
        act = {"unit": "E2", "can_attack": [], "spell_lethal": True}
        self.assertIsNone(o.apply(start_window(act)))
        self.assertIn("a damage spell its side can cast now is LETHAL", o.held.get(8) or "")

    def test_control_a_bang_order_still_declines(self):
        o = Orders()
        o.set("decline swifts!")
        act = {"unit": "E2", "can_attack": [], "spells": [LETHAL_LINE], "spell_lethal": True}
        self.assertEqual(o.apply(start_window(act))[0], "9")


# ------------------------------------------------------------------------------ fix round: D4 (Disruptor note)

DISR = (
    "[Disruptor 2 (E3): during E3's activation, and during the activation of a unit of yours within 3\" of it, this "
    "costs 2 more: 5 at its printed price, more than your echo 4]"
)


class TestD4DisruptorSurchargeOnTheHandLine(unittest.TestCase):
    """D4-DISRUPTOR-NOTE-HIDDEN: the Lua note rode in the card's text, which the HAND line prints only at first sight;
    a bearer coming near later was never said."""

    def setUp(self):
        from test_r13 import view

        self.view, self.VIEW = view, VIEW

    def hand(self, note: bool):
        c = {"card": "Fireball", "type": "channel", "cost": 3, "text": "Deal 3 damage."}
        if note:
            c = dict(c, disruptor=DISR, text=c["text"] + " " + DISR)
        return [c]

    def test_a_bearer_coming_near_later_reprints_the_hand_with_the_surcharge(self):
        ad = Fake([menu(1), menu(2, ap=1), menu(3, ap=0)])
        ad.view_data = self.view(me=dict(self.VIEW["me"], hand=self.hand(False)))
        c = Core(ad)
        self.assertIn("Fireball (channel, 3): Deal 3 damage.", c.wait_for_turn(1))
        ad.view_data = self.view(me=dict(self.VIEW["me"], hand=self.hand(True)))
        out = c.act(["move 1,2"])
        line = next((x for x in out.split("\n") if x.startswith("HAND: ")), "")
        self.assertIn("Fireball (channel, 3) [Disruptor 2 (E3): 5", line)
        self.assertIn("more than your echo 4", line)
        self.assertNotIn("Deal 3 damage.", line)  # the card's text is not printed again

    def test_the_first_sight_says_the_surcharge_once(self):
        ad = Fake([menu(1)])
        ad.view_data = self.view(me=dict(self.VIEW["me"], hand=self.hand(True)))
        out = Core(ad).wait_for_turn(1)
        line = next((x for x in out.split("\n") if x.startswith("HAND: ")), "")
        self.assertEqual(line.count("Disruptor 2 (E3)"), 1, line)

    def test_control_echo_spent_while_over_does_not_reprint_the_hand(self):
        ad = Fake([menu(1), menu(2, ap=1), menu(3, ap=0)])
        ad.view_data = self.view(me=dict(self.VIEW["me"], hand=self.hand(True)))
        c = Core(ad)
        c.wait_for_turn(1)
        h = self.hand(True)
        h[0]["disruptor"] = DISR.replace("your echo 4", "your echo 3")
        h[0]["text"] = "Deal 3 damage. " + h[0]["disruptor"]
        ad.view_data = self.view(me=dict(self.VIEW["me"], hand=h))
        self.assertNotIn("HAND: ", c.act(["move 1,2"]))

    def test_control_no_bearer_no_mark(self):
        ad = Fake([menu(1), menu(2, ap=1)])
        ad.view_data = self.view(me=dict(self.VIEW["me"], hand=self.hand(False)))
        c = Core(ad)
        c.wait_for_turn(1)
        self.assertNotIn("Disruptor", c.act(["move 1,2"]))

    def test_the_mark_reads_the_lua_note(self):
        self.assertEqual(
            Core._disruptor_mark(DISR),
            "[Disruptor 2 (E3): 5 in E3's activation or a unit of yours within 3\" of it, more than your echo 4]",
        )
        self.assertEqual(Core._disruptor_mark("[something else]"), "[something else]")


if __name__ == "__main__":
    unittest.main()
