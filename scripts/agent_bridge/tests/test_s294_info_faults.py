"""S294: the connector's information faults of the 120-game plan run (step 4 triage), the halves in core.py. The Lua
halves are in spec/s294_agent_view_info_faults_spec.lua.

    python -m unittest scripts.agent_bridge.tests.test_s294_info_faults
"""

from __future__ import annotations

import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(Path(__file__).resolve().parent))
from core import Core, Orders  # noqa: E402
from test_core import Fake, menu, prompt  # noqa: E402


def toward_reply(legs, **kw):
    r = {"legs": legs, "x": legs[-1]["x"], "z": legs[-1]["z"], "moves_left": 0}
    r.update(kw)
    return r


class TestG1MoveTowardAllJudgesEveryLegFirst(unittest.TestCase):
    """Group 1 (g060p2 row 53: leg 2 "REFUSED ... path blocked ... no path within 6\"" after leg 1's AP was spent;
    g019p2 row 46: leg 2 STOPPED on Hazardous 3; g040p1 row 151: leg 2 STOPPED on leaving husk_2's 1")."""

    def run_plan(self, reply, plan="move toward E1 all"):
        ad = Fake([menu(1), menu(2, ap=1), menu(3, ap=0)])
        ad.query_reply["toward"] = reply
        core = Core(ad)
        core.wait_for_turn(5)
        return ad, core.act([plan])

    def test_a_later_leg_the_engine_refuses_stops_before_the_first_is_sent(self):
        ad, out = self.run_plan(
            toward_reply(
                [
                    {"x": 1.0, "z": 1.0, "moved": 6, "left": 6},
                    {
                        "x": 2.3,
                        "z": -3.4,
                        "moved": 6,
                        "left": 0,
                        "check": {"valid": False, "reason": 'path blocked by Starcast Halls -- no path within 6"'},
                    },
                ]
            )
        )
        self.assertEqual(ad.answers, [])
        self.assertIn("move 2 of 2 (to (2.3,-3.4)) would be refused: path blocked by Starcast Halls", out)
        self.assertIn("nothing was sent", out)

    def test_the_last_legs_exposure_stops_before_the_first_is_sent(self):
        st = [{"text": "E1 and E2 together kill it there: 80%", "kind": "exposure"}]
        ad, out = self.run_plan(
            toward_reply(
                [
                    {"x": 1.0, "z": 1.0, "moved": 6, "left": 6},
                    {"x": 2.0, "z": 3.0, "moved": 6, "left": 0, "check": {"valid": True, "stops": st}},
                ]
            )
        )
        self.assertEqual(ad.answers, [])
        self.assertIn("move 2 of 2 (to (2,3)): E1 and E2 together kill it there: 80%", out)

    def test_a_middle_legs_exposure_is_no_stop_the_unit_moves_on(self):
        st = [{"text": "E1 and E2 together kill it there: 80%", "kind": "exposure"}]
        ad = Fake([menu(1), menu(2, ap=1), menu(3, ap=1), menu(4, ap=0)])
        ad.query_reply["toward"] = toward_reply(
            [
                {"x": 1.0, "z": 1.0, "moved": 6, "left": 12},
                {"x": 2.0, "z": 3.0, "moved": 6, "left": 6, "check": {"valid": True, "stops": st}},
                {"x": 3.0, "z": 5.0, "moved": 6, "left": 0, "check": {"valid": True}},
            ]
        )
        core = Core(ad)
        core.wait_for_turn(5)
        core.act(["move toward E1 all"])
        self.assertEqual(len(ad.answers), 3)

    def test_a_hazardous_later_leg_stops_before_the_first_is_sent(self):
        ad, out = self.run_plan(
            toward_reply(
                [
                    {"x": 1.0, "z": 1.0, "moved": 6, "left": 6},
                    {"x": -9.0, "z": -5.7, "moved": 6, "left": 0, "check": {"valid": True, "hazard": 3, "hp": 8}},
                ]
            )
        )
        self.assertEqual(ad.answers, [])
        self.assertIn("move 2 of 2 (to (-9,-5.7)): the path takes Hazardous 3 (M1 at 8 hp)", out)

    def test_a_hazardous_leg_with_a_way_round_is_no_stop(self):
        ad, _ = self.run_plan(
            toward_reply(
                [
                    {"x": 1.0, "z": 1.0, "moved": 6, "left": 6},
                    {
                        "x": -9.0,
                        "z": -5.7,
                        "moved": 6,
                        "left": 0,
                        "check": {"valid": True, "hazard": 3, "hp": 8, "around": {"x": -9, "z": -5}},
                    },
                ]
            )
        )
        self.assertEqual(len(ad.answers), 2)

    def test_later_legs_are_sent_at_the_judged_point_not_a_tenth(self):
        ad, _ = self.run_plan(
            toward_reply(
                [
                    {"x": 1.0, "z": 1.0, "moved": 6, "left": 6},
                    {"x": 2.3456, "z": -3.4049, "moved": 6, "left": 0, "check": {"valid": True}},
                ]
            )
        )
        self.assertEqual(ad.answers[1][2]["destination"], [2.3456, 1.1, -3.4049])

    def test_a_husk_goal_short_of_claim_range_after_all_moves_stops_and_says_claim_range(self):
        ad, out = self.run_plan(
            toward_reply(
                [
                    {"x": 1.0, "z": 1.0, "moved": 6, "left": 6},
                    {"x": 2.0, "z": 3.0, "moved": 6, "left": 0.5, "check": {"valid": True}},
                ],
                final_claim_rim=1.06,
            ),
            plan="move toward husk_1 all",
        )
        self.assertEqual(ad.answers, [])
        self.assertIn("after 2 moves M1 ends 0.06\" short of husk_1's claim range", out)

    def test_a_husk_goal_reached_is_said_against_claim_range(self):
        ad, out = self.run_plan(
            toward_reply(
                [
                    {"x": 1.0, "z": 1.0, "moved": 6, "left": 6},
                    {"x": 2.0, "z": 3.0, "moved": 6, "left": 0.1, "check": {"valid": True}},
                ],
                final_claim_rim=0.6,
            ),
            plan="move toward husk_1 all",
        )
        self.assertEqual(len(ad.answers), 2)
        self.assertIn('(move toward all: 2 moves, ends in claim range of husk_1 (0.6" rim to rim)', out)

    def test_bang_sends_every_leg_without_the_checks(self):
        ad, _ = self.run_plan(
            toward_reply(
                [
                    {"x": 1.0, "z": 1.0, "moved": 6, "left": 6},
                    {"x": 2.0, "z": 3.0, "moved": 6, "left": 0, "check": {"valid": False, "reason": "blocked"}},
                ]
            ),
            plan="move toward E1 all!",
        )
        self.assertEqual(len(ad.answers), 2)  # '!': every leg sent as written


class PerPointFake(Fake):
    """check_move answers by the typed point (x rounded to a tenth): `moves[x]`, else {"valid": True}."""

    def __init__(self, queue, moves):
        super().__init__(queue)
        self.moves = moves

    def query(self, op, **kw):
        if op == "check_move":
            self.queries.append((op, kw))
            return dict(self.moves.get(round(float(kw["target"][0]), 1), {"valid": True}))
        return super().query(op, **kw)


class TestG1QueuedLegsKeepWhatWasJudged(unittest.TestCase):
    """Pass 2, group 1: a queued later leg is not stopped again for what the first judgement already settled -- a
    middle leg's EXPOSURE (the unit moves on from there) and a stop already shown and answered with '!'. A fact not
    shown before still stops a leg sent WITHOUT '!'; since planeval14 (item 1) the '!' of the one command sends every
    move as written."""

    EXPO = [{"text": "E1 and E2 together kill it there: 80% at (2,3)", "kind": "exposure"}]

    def test_a_middle_legs_exposure_does_not_stop_its_queued_move(self):
        ad = PerPointFake(
            [menu(1), menu(2, ap=1), menu(3, ap=1), menu(4, ap=0)],
            {2.0: {"valid": True, "stops": self.EXPO}},
        )
        ad.query_reply["toward"] = toward_reply(
            [
                {"x": 1.0, "z": 1.0, "moved": 6, "left": 12},
                {"x": 2.0, "z": 3.0, "moved": 6, "left": 6, "check": {"valid": True, "stops": self.EXPO}},
                {"x": 3.0, "z": 5.0, "moved": 6, "left": 0, "check": {"valid": True}},
            ]
        )
        core = Core(ad)
        core.wait_for_turn(5)
        out = core.act(["move toward E1 all"])
        self.assertEqual(len(ad.answers), 3, out)

    def test_control_the_last_legs_exposure_seen_only_at_its_send_still_stops(self):
        ad = PerPointFake(
            [menu(1), menu(2, ap=1), menu(3, ap=0)],
            {2.0: {"valid": True, "stops": self.EXPO}},
        )
        ad.query_reply["toward"] = toward_reply(
            [
                {"x": 1.0, "z": 1.0, "moved": 6, "left": 6},
                {"x": 2.0, "z": 3.0, "moved": 6, "left": 0, "check": {"valid": True}},
            ]
        )
        core = Core(ad)
        core.wait_for_turn(5)
        out = core.act(["move toward E1 all"])
        self.assertEqual(len(ad.answers), 1, out)
        self.assertIn("together kill it there", out)

    def test_a_later_legs_stop_shown_then_answered_with_bang_does_not_stop_it_again(self):
        warn = "M1 leaves husk_2's 1\" (it denies husk_2 now)"
        ad = PerPointFake([menu(1), menu(2, ap=1), menu(3, ap=0)], {2.0: {"valid": True, "warning": warn}})
        ad.query_reply["toward"] = toward_reply(
            [
                {"x": 1.0, "z": 1.0, "moved": 6, "left": 6},
                {"x": 2.0, "z": 3.0, "moved": 6, "left": 0, "check": {"valid": True, "warning": warn}},
            ]
        )
        core = Core(ad)
        core.wait_for_turn(5)
        out = core.act(["move toward E1 all"])
        self.assertEqual(ad.answers, [], out)
        self.assertIn("leaves husk_2", out)
        out = core.act(["move toward E1 all!"])
        self.assertEqual(len(ad.answers), 2, out)

    def test_bang_after_a_shown_stop_covers_a_new_fact_on_a_later_leg(self):
        # leg 1's own stop is shown; leg 2 was clean when judged; at its send a free hit appears (the board moved).
        # planeval14 (item 1, game 000 p2): the '!' of the one command sends every move as written, as the stop
        # says ("end the step with '!' to send every move as written"): this case reversed the S294 pass-2 rule
        ad = PerPointFake(
            [menu(1), menu(2, ap=1), menu(3, ap=0)],
            {2.0: {"valid": True, "stops": ["E3 gets a free hit as M1 leaves it"]}},
        )
        ad.query_reply["toward"] = toward_reply(
            [
                {"x": 1.0, "z": 1.0, "moved": 6, "left": 6},
                {"x": 2.0, "z": 3.0, "moved": 6, "left": 0, "check": {"valid": True}},
            ],
            warning="M1 leaves husk_2's 1\" (it denies husk_2 now)",
        )
        core = Core(ad)
        core.wait_for_turn(5)
        out = core.act(["move toward E1 all"])
        self.assertEqual(ad.answers, [], out)
        out = core.act(["move toward E1 all!"])
        self.assertEqual(len(ad.answers), 2, out)


class TestG2HuskRouteNotes(unittest.TestCase):
    """Group 2 (g044p1: "counts Boosting speed that is lost on leaving the terrain"; g019p2 / g043p2: the route took
    Hazardous terrain unsaid): what the husks line's route takes is said beside "in claim range after moves"."""

    HUSK = {
        "id": "husk_1",
        "x": 0,
        "z": 9,
        "could": ["M1", "E2"],
        "could_notes": ["M1 through Hazardous 3", "E2 only with a Boosting piece's +2 SPD"],
    }

    def test_gains_line_names_the_own_units_route_notes_only(self):
        out = Core._gains_line([], [dict(self.HUSK)])
        self.assertIn("husk_1 in claim range after moves (M1; M1 through Hazardous 3)", out)
        self.assertNotIn("Boosting", out)

    def test_husks_line_says_the_notes(self):
        ad = Fake([menu(1)])
        c = Core(ad)
        v = dict(ad.view_data, husks=[dict(self.HUSK)])
        joined = " | ".join(str(x) for x in c._view_lines(v).values())
        self.assertIn(
            "in claim range after moves: M1, E2 (M1 through Hazardous 3; E2 only with a Boosting piece's +2 SPD)",
            joined,
        )

    def test_move_toward_husk_all_by_the_husks_route_says_so(self):
        ad = Fake([menu(1), menu(2, ap=1), menu(3, ap=0)])
        ad.query_reply["toward"] = toward_reply(
            [
                {"x": 1.0, "z": 1.0, "moved": 6, "left": 6},
                {"x": 2.0, "z": 3.0, "moved": 6, "left": 0, "check": {"valid": True}},
            ],
            final_claim_rim=0.6,
            husk_route=True,
        )
        core = Core(ad)
        core.wait_for_turn(5)
        out = core.act(["move toward husk_1 all"])
        self.assertIn("(move toward all: 2 moves, the husks line's route, ends in claim range of husk_1", out)


def lobotomy_window(activating, extra_cards=()):
    opts = [{"code": "1", "label": "cast Lobotomy (3)", "kind": "swift", "card": "Lobotomy"}]
    for i, c in enumerate(extra_cards):
        opts.append({"code": str(i + 2), "label": f"cast {c} (2)", "kind": "swift", "card": c})
    opts.append({"code": "9", "label": "decline", "kind": "decline"})
    return {
        "status": "decision",
        "id": 7,
        "seat": "player1",
        "type": "swift_reaction",
        "window": "enemy_activation_start",
        "activating": activating,
        "options": opts,
    }


class TestG11LobotomyDefault(unittest.TestCase):
    """Group 11 (g103p1: ~15 wakes; g111p1: stopped 'activate' plans on own units): Lobotomy at an activation start
    is declined unless it could matter this activation."""

    def orders(self, units=None):
        o = Orders()
        o.units = units or {}
        return o

    def test_an_enemy_that_can_attack_nothing_and_has_no_key_skill_is_declined_with_the_default_said_once(self):
        o = self.orders({"E2": {"skills": "Nimble"}})
        r = o.apply(lobotomy_window({"id": "E2", "can_attack": []}))
        self.assertEqual(r[0], "9")
        self.assertIn("declined Lobotomy as E2 activates", r[1])
        self.assertIn("[default: Lobotomy at an activation start", r[1])
        r2 = o.apply(lobotomy_window({"id": "E2", "can_attack": []}))
        self.assertEqual(r2[0], "9")
        self.assertNotIn("[default:", r2[1])

    def test_an_enemy_that_can_attack_wakes_you(self):
        self.assertIsNone(self.orders().apply(lobotomy_window({"id": "E2", "can_attack": ["M1"]})))

    def test_an_enemy_with_protection_wakes_you(self):
        o = self.orders({"E2": {"skills": "Protection 1, Nimble"}})
        self.assertIsNone(o.apply(lobotomy_window({"id": "E2", "can_attack": []})))

    def test_no_reach_data_wakes_you(self):
        self.assertIsNone(self.orders().apply(lobotomy_window({"id": "E2"})))

    def test_own_activation_declined_unless_an_enemy_in_reach_has_a_key_skill(self):
        o = self.orders({"E3": {"skills": "Overwatch"}, "E4": {"skills": ""}})
        r = o.apply(lobotomy_window({"id": "M1", "own": True, "can_attack": ["E4"]}))
        self.assertEqual(r[0], "9")
        self.assertIn("your own unit", r[1])
        self.assertIsNone(o.apply(lobotomy_window({"id": "M1", "own": True, "can_attack": ["E3"]})))

    def test_an_order_naming_lobotomy_replaces_the_default(self):
        o = self.orders()
        o.swift_when.append(("lobotomy", "any", None))
        r = o.apply(lobotomy_window({"id": "E2", "can_attack": []}))
        self.assertFalse(r and "default:" in str(r[1]))

    def test_another_swift_offered_too_is_left_to_you(self):
        self.assertIsNone(self.orders().apply(lobotomy_window({"id": "E2", "can_attack": []}, ("Curse of Lethargy",))))


def curse_window(activating):
    return {
        "status": "decision",
        "id": 8,
        "seat": "player1",
        "type": "swift_reaction",
        "window": "enemy_activation_start",
        "activating": activating,
        "stakes": {"echo": 10},
        "options": [
            {"code": "1", "label": "cast Curse of Lethargy (2)", "kind": "swift", "card": "Curse of Lethargy"},
            {"code": "9", "label": "decline", "kind": "decline"},
        ],
    }


class TestG6OrderCastSkipsSpellImmunity(unittest.TestCase):
    """Pass 2, group 6 (g067p1 row 182: "STANDING ORDERS DID: cast Curse of Lethargy as E1 (Londriel, Spellwarden)
    activates" -- Londriel has Spell Immunity: its owner may ignore the spell, the card and echo are wasted)."""

    def orders(self, skills):
        o = Orders()
        o.units = {"E1": {"skills": skills, "card": "Londriel, Spellwarden"}}
        o.swift_when.append(("curse of lethargy", "any", None))
        return o

    def test_the_order_does_not_cast_on_a_spell_immune_activating_enemy(self):
        r = self.orders("Spell Immunity, Seeker").apply(curse_window({"id": "E1", "can_attack": []}))
        self.assertEqual(r[0], "9", r)
        self.assertIn("Curse of Lethargy not cast: E1 has Spell Immunity", r[1])

    def test_control_without_spell_immunity_the_order_casts(self):
        r = self.orders("Seeker").apply(curse_window({"id": "E1", "can_attack": []}))
        self.assertEqual(r[0], "1", r)


class TestRelentlessHitsNoResistanceLabel(unittest.TestCase):
    """g107p1 row 59: "Blue (enemy) Anga Ravager vs Chimer Fleshgrafter -- ... rolled damage 4; Resistance 2 applies"
    (Anga Ravager has Relentless: its damage cannot be reduced). The engine's raw line is "Blue Anga Ravager vs ..."
    (the "(enemy)" tag is added later): the attacker was read as "Blue Anga Ravager" and matched no unit."""

    LINE = "Blue Anga Ravager vs Chimer Fleshgrafter \u2014 d20=2 + acc=4 = 6 vs def=12 \u2192 graze, damage=4"

    def core(self, att_skills):
        c = Core(Fake([]))
        c.seat = "player1"
        c.units_now = {
            "E4": {"id": "E4", "card": "Anga Ravager", "skills": att_skills},
            "M2": {"id": "M2", "card": "Chimer Fleshgrafter", "skills": "Resistance 2"},
        }
        return c

    def test_a_relentless_attackers_hit_gets_no_resistance_label(self):
        out = self.core("Relentless, Rend 4")._seat_lines([self.LINE])[0]
        self.assertIn("rolled damage 4", out)
        self.assertNotIn("Resistance 2 applies", out)

    def test_control_an_attacker_without_relentless_keeps_the_label(self):
        out = self.core("Rend 4")._seat_lines([self.LINE])[0]
        self.assertIn("rolled damage 4; Resistance 2 applies", out)

    def test_relentless_surge_is_not_relentless(self):
        out = self.core("Relentless Surge")._seat_lines([self.LINE])[0]
        self.assertIn("Resistance 2 applies", out)


class TestDisplayRollLines(unittest.TestCase):
    """Pass 2, rules-check display faults on the roll line: A5 (g096p1 / g098p1: Shielded 2 never said, the hp change
    did not add up) and A10 (g014p1: "Resistance 2 off: above half health (Helm of Wrath)" with an earlier hit's
    Devastate rider left out of the damage seen)."""

    def roll(self, att, tgt, dmg):
        return f"Blue {att} vs {tgt} — d20=12 + acc=4 = 16 vs def=12 → hit, damage={dmg}"

    def core(self, units):
        c = Core(Fake([]))
        c.seat = "player1"
        c.units_now = units
        return c

    def test_shielded_is_said_on_a_refreshed_target(self):
        c = self.core({"E1": {"card": "Mashr", "skills": ""}, "M1": {"card": "Knight", "skills": "Shielded 2"}})
        out = c._seat_lines([self.roll("Mashr", "Knight", 5)])[0]
        self.assertIn("rolled damage 5; Shielded 2 applies (it is refreshed)", out)

    def test_control_shielded_exhausted_or_relentless_is_not_said(self):
        c = self.core(
            {"E1": {"card": "Mashr", "skills": ""}, "M1": {"card": "Knight", "skills": "Shielded 2", "exhausted": True}}
        )
        self.assertNotIn("Shielded", c._seat_lines([self.roll("Mashr", "Knight", 5)])[0])
        c = self.core(
            {"E1": {"card": "Mashr", "skills": "Relentless"}, "M1": {"card": "Knight", "skills": "Shielded 2"}}
        )
        self.assertNotIn("Shielded", c._seat_lines([self.roll("Mashr", "Knight", 5)])[0])

    def test_a_rider_counts_in_the_damage_seen_for_the_half_health_label(self):
        units = {
            "E8": {"card": "Rogarth, the Breaker", "skills": "Devastate"},
            "M1": {
                "card": "Vorendal, the Dreadheart",
                "skills": "Resistance 2",
                "att": ["Helm of Wrath"],
                "hp": 18,
                "max_hp": 18,
            },
        }
        c = self.core(units)
        self.assertIsNotNone(c._half_hp_resistance(units["M1"]), "PRECONDITION: Helm of Wrath's half-health Resistance")
        lines = [
            self.roll("Rogarth, the Breaker", "Vorendal, the Dreadheart", 6),
            "Rogarth, the Breaker's Devastate adds 4 damage to the attack.",
            self.roll("Rogarth, the Breaker", "Vorendal, the Dreadheart", 8),
        ]
        out = c._seat_lines(lines)
        self.assertNotIn("off: above half health", out[-1])
        self.assertIn("applies only at or below half health", out[-1])


class TestG14TriggerSides(unittest.TestCase):
    """Group 14 (g034p2: both seats read "yours: Jinx -- Tragedy of Greed | theirs: Essence Binder -- Thundersteps";
    the engine prints the line from the initiative seat's side)."""

    LINE = "Concurrent triggers — yours: Jinx — Tragedy of Greed | theirs: Essence Binder — Thundersteps"

    def core(self, ini):
        c = Core(Fake([]))
        c.seat = "player2"
        c._ini_word = ini
        return c

    def test_the_seat_without_initiative_reads_the_sides_swapped(self):
        out = self.core("enemy")._seat_lines([self.LINE])[0]
        self.assertIn("yours: Essence Binder — Thundersteps | the enemy's: Jinx — Tragedy of Greed", out)

    def test_control_the_initiative_seat_keeps_its_side(self):
        out = self.core("you")._seat_lines([self.LINE])[0]
        self.assertIn("yours: Jinx — Tragedy of Greed | the enemy's: Essence Binder", out)

    def test_initiative_unknown_names_the_sides_by_initiative(self):
        out = self.core(None)._seat_lines([self.LINE])[0]
        self.assertIn("the initiative player's: Jinx", out)
        self.assertNotIn("yours:", out)


class TestG18DoneAtDeploySelect(unittest.TestCase):
    """Group 18 (g028p2 row 38: "STOPPED at step 1 ('done'): no 'done' at this prompt" with OPTIONS: 1=done staging)."""

    def test_done_matches_the_done_staging_option(self):
        ad = Fake([prompt(1, "deploy_select", [{"code": "1", "label": "done staging", "kind": "done"}]), menu(2)])
        core = Core(ad)
        core.wait_for_turn(5)
        core.act(["done"])
        self.assertEqual(ad.answers[0][1], "1")

    def test_control_done_with_no_such_option_is_still_refused(self):
        ad = Fake(
            [prompt(1, "deploy_select", [{"code": "1", "label": "Mashr", "kind": "unit"}, {"code": "2", "label": "x"}])]
        )
        core = Core(ad)
        core.wait_for_turn(5)
        out = core.act(["done"])
        self.assertIn("no 'done' at this prompt", out)
        self.assertEqual(ad.answers, [])


if __name__ == "__main__":
    unittest.main()
