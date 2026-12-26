"""S317 (step 7 triage, planeval5: 24 games; the Python items in core.py / cli.py / HANDBOOK.md).

- H1: the Adrenaline / Unstoppable Rush pre-check stops only when the NAMED ally is listed with no attack target;
- H3: a later leg's Hazardous crossing is printed with that leg's other stop (it was recorded as shown, unprinted);
- H4: when a later leg stops a 'move toward ... all', the first leg's own stops are said in the same text;
- A9: the kept 'on M3' of a cast is not kept once sent, and waits past a card prompt for the target prompt;
- A6: 'end all!' that declines a prompt and opens the opponent's window waits through it;
- the MEDIUM / LOW items below.

    python -m unittest tests.test_s317_triage7   (from scripts/agent_bridge)
"""

from __future__ import annotations

import copy
import os
import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(Path(__file__).resolve().parent))
import core as C  # noqa: E402
from core import Core  # noqa: E402
from test_core import Fake, menu, prompt  # noqa: E402

# ------------------------------------------------------------------------------------------------ recorded text
# g006p1 l79 (planeval5/games/006_thundersteps_griza_s7101_planp1, decision #46): the note on Adrenaline Rush
RUSH_NOTE_G006 = "M2: no attack target now, only a move; M4: no attack target now, only a move or skills Wild Strike"
# g016p2 l49: Unstoppable Rush
URUSH_NOTE_G016 = "M2: no attack target now, only a move or a shift"

# g004p2 l152 (004_liena_jonru_s7003_planp1 out/757.txt, the toward reply for 'move toward husk_1 all', M6)
TOWARD_G004 = {
    "claim_rim": 2.87002,
    "closer": True,
    "exposed": ["E6"],
    "exposure": {
        "attackers": ["E3", "E5", "E6"],
        "kill_next": 98,
        "kill_now": 1,
        "text": "EXPOSURE M6 at (2.1,0.5): rest of this round: E6 ranged x2 = 2 attacks, mean 6.7 dmg on hp 12, "
        "together kill 1%; their next activations there: E6 ranged x2, E5 melee x1 (after a move), E3 ranged x2 = 5 "
        "attacks, mean 16.5 dmg on hp 12, together kill 98%; its defeat: the enemy +3",
    },
    "final_claim_rim": 0.6,
    "hazard": 3,
    "hp": 12,
    "left": 0,
    "legs": [
        {"hazard": 3, "left": 2.3, "moved": 6, "x": 2.0561, "z": 0.491512},
        {
            "check": {
                "exposed": ["E6"],
                "exposure": {
                    "attackers": ["E3", "E5", "E6"],
                    "kill_next": 98,
                    "kill_now": 1,
                    "text": "EXPOSURE M6 at (4,2.3): rest of this round: E6 ranged x2 = 2 attacks, mean 6.7 dmg on hp "
                    "12, together kill 1%; its defeat: the enemy +3, opens claims +10",
                },
                "hp": 12,
                "overwatch": [
                    "E6 Overwatch, 1 reaction shot (ranged, +2 POW): hit 60% (dmg 6), graze 30% (4), crit 5% (8), "
                    "nat-1 5% (3); this one attack: mean dmg 5.3, kills 0%"
                ],
                "stops": [
                    "M6 ends in the Overwatch reach of E6: 1 reaction shot (one per refreshed holder; see the "
                    "Overwatch lines)"
                ],
                "valid": True,
            },
            "dry_retry": True,
            "left": 0,
            "moved": 2.6,
            "x": 4,
            "z": 2.259,
        },
    ],
    "moves": 2,
    "overwatch": [
        "E6 Overwatch, 1 reaction shot (ranged, +2 POW): hit 60% (dmg 6), graze 30% (4), crit 5% (8), nat-1 5% (3); "
        "this one attack: mean dmg 5.3, kills 0%"
    ],
    "stops": [
        "M6 ends in Hazardous terrain: 3 damage as it enters (after the move), and 3 at its next activation start if "
        "it is still there",
        {
            "kind": "exposure",
            "kill_next": 99,
            "kill_now": 6,
            "text": "EXPOSURE M6 at (2.1,0.5): rest of this round: E6 ranged x2 = 2 attacks, mean 6.7 dmg on hp 9 (12 - "
            "3 as it enters Hazardous), together kill 6%; its defeat: the enemy +3",
        },
        "M6 ends in the Overwatch reach of E6: 1 reaction shot (one per refreshed holder; see the Overwatch lines)",
    ],
    "warning": 'M6 crosses Hazardous 3; leaves husk_2\'s 1" (0.7" -> 6.4"): it no longer denies or claims it from '
    "there",
    "x": 4,
    "z": 2.259,
}

# g003p1 l64 (003_jonru_liena_s7002_planp2 out/311.txt): leg 1 crosses Hazardous 3 (no stop of its own); leg 2 stops
# on its EXPOSURE
TOWARD_G003 = {
    "exposed": ["E2"],
    "final_claim_rim": 1.564,
    "hazard": 3,
    "hp": 18,
    "left": 1.6,
    "legs": [
        {"hazard": 3, "left": 6.6, "moved": 5, "x": -2.92183, "z": -5.6111},
        {
            "check": {
                "exposed": ["E2", "E3"],
                "hp": 18,
                "stops": [
                    {
                        "kind": "exposure",
                        "kill_next": 16,
                        "kill_now": 0,
                        "text": "EXPOSURE M2 at (2.1,-5.2): rest of this round: E2 ranged x2 (after a move), E3 melee "
                        "x1 (charge) = 3 attacks, mean 8.6 dmg on hp 18, together kill 0%; their next activations "
                        "there: 5 attacks, mean 15.1 dmg on hp 18, together kill 16%; its defeat: the enemy +10",
                    }
                ],
                "valid": True,
            },
            "left": 1.6,
            "moved": 5,
            "x": 2.0576,
            "z": -5.1584,
        },
    ],
    "warning": "M2 crosses Hazardous 3",
    "x": 2.05764,
    "z": -5.15842,
}


def rush_menu(card, unit="M1"):
    d = menu(46, unit=unit, ap=0, opts=[{"code": "1", "label": f"cast {card}", "kind": "spell", "card": card}])
    return d


# ------------------------------------------------------------------------------------------------------------ H1
class TestRushNamedTarget(unittest.TestCase):
    def test_h1_a_named_ally_that_has_a_target_is_not_stopped(self):
        # g006p1 l79: 'cast Adrenaline Rush on M1', 'attack E5' refused because M2 and M4 had no target
        c = Core(Fake([]))
        d = rush_menu("Adrenaline Rush", unit="M4")
        d["grant_notes"] = {"Adrenaline Rush": RUSH_NOTE_G006}
        c._plan_after = ["attack E5"]
        code, _v, err = c._match_core("cast Adrenaline Rush on M1", d, first=True)
        self.assertIsNone(err)
        self.assertEqual(code, "1")

    def test_h1_a_named_ally_listed_with_no_target_is_stopped(self):
        c = Core(Fake([]))
        d = rush_menu("Adrenaline Rush", unit="M4")
        d["grant_notes"] = {"Adrenaline Rush": RUSH_NOTE_G006}
        c._plan_after = ["attack E5"]
        _code, _v, err = c._match_core("cast Adrenaline Rush on M2", d, first=True)
        self.assertIsNotNone(err)
        self.assertIn("M2 has none", err)
        self.assertIn("'!'", err)
        _code, _v, err = c._match_core("cast Adrenaline Rush on M2!", d, first=True)
        self.assertIsNone(err, "'!' sends it")

    def test_h1_unstoppable_rush_g016(self):
        c = Core(Fake([]))
        d = rush_menu("Unstoppable Rush", unit="M1")
        d["grant_notes"] = {"Unstoppable Rush": URUSH_NOTE_G016}
        c._plan_after = ["attack E1"]
        self.assertIsNone(c._match_core("cast Unstoppable Rush on M1", d, first=True)[2])

    def test_h1_the_target_as_the_next_step(self):
        c = Core(Fake([]))
        d = rush_menu("Adrenaline Rush", unit="M4")
        d["grant_notes"] = {"Adrenaline Rush": RUSH_NOTE_G006}
        c._plan_after = ["M2", "attack E5"]
        self.assertIsNotNone(c._match_core("cast Adrenaline Rush", d, first=True)[2])
        c._plan_after = ["M1", "attack E5"]
        self.assertIsNone(c._match_core("cast Adrenaline Rush", d, first=True)[2])

    def test_h1_no_named_ally_is_never_stopped(self):
        c = Core(Fake([]))
        d = rush_menu("Adrenaline Rush", unit="M4")
        d["grant_notes"] = {"Adrenaline Rush": RUSH_NOTE_G006}
        c._plan_after = ["attack E5"]
        self.assertIsNone(c._match_core("cast Adrenaline Rush", d, first=True)[2])


# -------------------------------------------------------------------------------------------------------- H3 / H4
class TestAllWalkLegs(unittest.TestCase):
    def core(self):
        c = Core(Fake([]))
        c.round_now = 4
        return c

    def test_h3_a_later_legs_hazard_is_printed_beside_its_other_stop(self):
        c = self.core()
        q = copy.deepcopy(TOWARD_G003)
        q.pop("hazard")
        q["legs"][0].pop("hazard")
        q["legs"][1]["check"]["hazard"] = 3  # the later leg crosses it (the triage's H3 case)
        lg = [dict(x) for x in q["legs"]]
        out = c._later_legs_stop(lg, "M2", "husk_1", q)
        self.assertIn("move 2 of 2", out)
        self.assertIn("EXPOSURE", out)
        self.assertIn("Hazardous 3", out, "the leg's crossing is printed")
        self.assertIn("hazard", c._legs_stop_at[1], "and so recorded as shown")

    def test_h3_no_key_recorded_for_words_not_printed(self):
        c = self.core()
        q = copy.deepcopy(TOWARD_G003)
        q.pop("hazard")
        q["legs"][0].pop("hazard")
        q["legs"][1]["check"]["hazard"] = 3
        q["legs"][1]["check"]["around"] = {"x": 1, "z": 1}
        c._later_legs_stop([dict(x) for x in q["legs"]], "M2", "husk_1", q)
        self.assertNotIn("hazard", c._legs_stop_at[1])

    def test_h4_g004_the_first_legs_stops_come_with_the_later_legs(self):
        c = self.core()
        q = dict(copy.deepcopy(TOWARD_G004))
        lg = q["legs"]
        q = dict(q, x=lg[0]["x"], z=lg[0]["z"])
        out = c._later_legs_stop(lg, "M6", "husk_1", q)
        self.assertTrue(out.startswith("move 1 of 2 (to (2.06,0.49)): "), out)
        first = out.split(" | move 2 of 2", 1)[0]
        self.assertIn("Hazardous terrain", first)
        self.assertIn("Overwatch reach of E6", first)
        self.assertNotIn("EXPOSURE", first, "a middle leg's exposure is not a stop")
        self.assertIn("move 2 of 2", out)

    def test_h4_g003_the_first_legs_crossing_is_said(self):
        c = self.core()
        q = copy.deepcopy(TOWARD_G003)
        lg = q["legs"]
        q = dict(q, x=lg[0]["x"], z=lg[0]["z"])
        out = c._later_legs_stop(lg, "M2", "husk_1", q)
        self.assertIn("move 1 of 2", out)
        self.assertIn("the path takes Hazardous 3 (M2 at 18 hp)", out)
        self.assertIn("move 2 of 2", out)

    def test_h4_through_act_and_the_bang_sends_it(self):
        os.environ.pop("AGENT_BRIDGE_GAME_PLAN", None)
        ad = Fake([menu(85, unit="M6"), menu(86, unit="M6", ap=1)])
        ad.query_reply["toward"] = copy.deepcopy(TOWARD_G004)
        ad.query_reply["check_move"] = {"valid": True}
        c = Core(ad)
        c.wait_for_turn(1)
        out = c.act(["move toward husk_1 all"])
        self.assertIn("move 1 of 2", out)
        self.assertIn("Hazardous terrain", out)
        self.assertEqual(ad.answers, [], "nothing was sent")
        out = c.act(["move toward husk_1 all!"])
        self.assertTrue(ad.answers, "'!' sends it: " + out)


# ------------------------------------------------------------------------------------------------------------ A9
class TestKeptCastTarget(unittest.TestCase):
    def test_a9_chimer_target_already_sent_is_not_kept(self):
        # g003p1 l231: target first, then the mode
        c = Core(Fake([]))
        c.cur = prompt(130, "action_select_spell_slot_mode", [{"code": "1", "label": "Resistance 2"}])
        out = (
            "step 1 'cast Chimer Improvement on M9': cast Chimer Improvement\n"
            "  -> action_select_spell_target: target M9 (Abyssal Hybrid)\nplan done"
        )
        self.assertIsNone(c._note_mode_target(["cast Chimer Improvement on M9"], out))
        self.assertIsNone(c._mode_target)

    def test_a9_still_kept_when_nothing_was_sent(self):
        c = Core(Fake([]))
        c.cur = prompt(43, "action_select_spell_slot_mode", [{"code": "1", "label": "Your discard (2)"}])
        note = c._note_mode_target(["cast Consume Carcass on M3"], "step 1: cast Consume Carcass\nplan done")
        self.assertIn("'on M3' is kept", note)

    def test_a9_consume_carcass_mode_card_target(self):
        # g008p2 l59-61: mode, then a card prompt, then the target prompt
        os.environ.pop("AGENT_BRIDGE_GAME_PLAN", None)
        mode = prompt(43, "action_select_spell_slot_mode", [{"code": "1", "label": "Your discard (2)"}, {"code": "2", "label": "decline"}])  # fmt: skip
        card = prompt(44, "action_select_spell_slot_card_name", [{"code": "1", "label": "Primal Totem (unit)"}, {"code": "2", "label": "Cabra Mauler (unit)"}, {"code": "3", "label": "decline"}])  # fmt: skip
        tgt = prompt(45, "action_select_spell_target", [{"code": "1", "label": "target M1 (Berserker)", "target": "M1"}, {"code": "3", "label": "target M3 (Boneclaw Raider)", "target": "M3"}, {"code": "4", "label": "cancel"}])  # fmt: skip
        ad = Fake([mode, card, tgt, menu(46, unit="M2", ap=0)])
        c = Core(ad)
        c.wait_for_turn(1)
        c.cur = mode
        c._mode_target = {"key": c._dkey(mode), "target": "M3"}
        out = c.act(["1"])
        self.assertNotIn("NOT CARRIED OUT", out)
        self.assertIn("'on M3' is still kept", out)
        self.assertEqual([a[0] for a in ad.answers], [43])
        out = c.act(["2"])
        self.assertEqual([a[0] for a in ad.answers], [43, 44, 45], out)
        self.assertEqual(ad.answers[-1][1], "3", "M3 went to the target prompt")


# ------------------------------------------------------------------------------------------------------------ A6
class TestEndAllDeclineOpponentWindow(unittest.TestCase):
    def test_a6_the_opponents_window_after_a_decline_is_waited_through(self):
        os.environ.pop("AGENT_BRIDGE_GAME_PLAN", None)
        surge = prompt(63, "relentless_surge", [{"code": "1", "label": "decline"}])
        surge["round"] = 4
        surge["unit"] = "M4"
        m4 = menu(64, unit="M4")
        m4["round"] = 4
        c = Core(Fake([]))
        c.two_seat = True
        c.end_all_declined = {4: {"relentless_surge"}}
        sent = []

        def deliver(d, code, value):
            sent.append(d.get("id"))
            return {"next": {"status": "waiting", "who": "opponent"}, "delivered": code}

        pulls = [m4]

        def pull(t):
            return pulls.pop(0) if pulls else {"status": "waiting", "who": "opponent"}

        c._deliver = deliver
        c._pull = pull
        c._acted_against = lambda snap: []
        c._own_snapshot = lambda: {}
        c._passive_stop = lambda *a, **k: None
        c._deck_stop = lambda *a, **k: None
        c._end_all_run(surge, [], force=True)
        self.assertEqual(sent[:2], [63, 64], "the window was waited through, then M4's activation was ended")


# ----------------------------------------------------------------------------------------------------------- A7a
class TestRelicStepOwnPrompt(unittest.TestCase):
    TRADE = [
        {"code": "1", "label": "trade Everkeep for Fang of the Damned", "kind": "relic", "card": "Fang of the Damned"},
        {"code": "2", "label": "pass", "kind": "pass"},
    ]

    def test_a7a_the_real_relic_row_has_no_card(self):
        # g004p1 out/374.txt: {"code":"5","kind":"relic","label":"relic Everkeep Reliquary"} (no `card`)
        os.environ.pop("AGENT_BRIDGE_GAME_PLAN", None)
        m = menu(
            79,
            unit="M2",
            opts=[
                {"code": "5", "kind": "relic", "label": "relic Everkeep Reliquary"},
                {"ap": 0, "code": "6", "kind": "end", "label": "end activation"},
            ],
        )
        ad = Fake([m, prompt(80, "everkeep_reliquary", self.TRADE)])
        c = Core(ad)
        c.set_orders("decline everkeep_reliquary always")
        c.wait_for_turn(1)
        out = c.act(["relic Everkeep Reliquary"])
        self.assertNotIn("STANDING ORDERS DID", out)
        self.assertEqual([a[0] for a in ad.answers], [79], "the trade prompt is the step's own: left to the agent")


# ------------------------------------------------------------------------------------------------------- A5d (M4)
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


class TestLobotomyOwnUnit(unittest.TestCase):
    def orders(self, units):
        o = C.Orders()
        o.units = units
        return o

    def test_m4_a_refreshed_overwatch_enemy_wakes_you(self):
        units = {
            "M1": {"id": "M1", "mine": True, "skills": "Nimble"},
            "E3": {"id": "E3", "mine": False, "skills": "Overwatch, Flying"},
            "E4": {"id": "E4", "mine": False, "skills": ""},
        }
        self.assertIsNone(self.orders(units).apply(lobotomy_window({"id": "M1", "own": True, "can_attack": ["E4"]})))
        units["E3"]["exhausted"] = True
        r = self.orders(units).apply(lobotomy_window({"id": "M1", "own": True, "can_attack": ["E4"]}))
        self.assertEqual(r[0], "9", "an exhausted Overwatch holder reacts to nothing")

    def test_m4_graft_attacks_count(self):
        units = {
            "M1": {"id": "M1", "mine": True, "skills": "Graft, Necrophage"},
            "E5": {"id": "E5", "mine": False, "skills": "Protection 1"},
        }
        self.assertIsNone(self.orders(units).apply(lobotomy_window({"id": "M1", "own": True, "can_attack": []})))


# ------------------------------------------------------------------------------------------------------- B6b (M12)
class ByTarget(Fake):
    """check_move replies by target point (rounded to a tenth)."""

    def __init__(self, queue, by_point):
        super().__init__(queue)
        self.by_point = by_point

    def query(self, op, **kw):
        self.queries.append((op, kw))
        if op == "check_move" and kw.get("target"):
            k = (round(float(kw["target"][0]), 1), round(float(kw["target"][1]), 1))
            if k in self.by_point:
                return self.by_point[k]
        return self.query_reply.get(op, {})


class TestTypedMoveAround(unittest.TestCase):
    def test_m12_the_stop_is_the_point_actually_sent(self):
        # g017p1 l60-61: the typed point (-3.1,-3.4) ends in Hazardous terrain; the engine's way round (-3.1,-3.5)
        os.environ.pop("AGENT_BRIDGE_GAME_PLAN", None)
        typed = {
            "valid": True,
            "hazard": 3,
            "hp": 12,
            "hazard_ends": True,
            "stops": [
                "M2 ends in Hazardous terrain: 3 damage as it enters (after the move), and 3 at its next activation "
                "start if it is still there"
            ],
            "warning": "M2 ends inside Hazardous 3",
            "around": {"x": -3.1, "z": -3.5},
        }
        dry = {"valid": True, "hp": 12}
        ad = ByTarget([menu(37, unit="M2"), menu(38, unit="M2", ap=1)], {(-3.1, -3.4): typed, (-3.1, -3.5): dry})
        c = Core(ad)
        c.wait_for_turn(1)
        out = c.act(["move -3.1,-3.4"])
        self.assertNotIn("ends in Hazardous terrain", out.split("\n", 1)[0])
        self.assertTrue(ad.answers, out)
        self.assertEqual(ad.answers[0][2]["destination"][0], -3.1)
        self.assertEqual(ad.answers[0][2]["destination"][2], -3.5)

    def test_m12_a_stop_at_the_way_round_names_both_points(self):
        os.environ.pop("AGENT_BRIDGE_GAME_PLAN", None)
        typed = {"valid": True, "hazard": 3, "hp": 12, "around": {"x": -3.1, "z": -3.5}}
        wet_free_but_engaged = {"valid": True, "stops": ["M2 ends engaged with E2: E2 gets a free hit"]}
        ad = ByTarget([menu(37, unit="M2")], {(-3.1, -3.4): typed, (-3.1, -3.5): wet_free_but_engaged})
        c = Core(ad)
        c.wait_for_turn(1)
        out = c.act(["move -3.1,-3.4"])
        self.assertIn("goes round it to (-3.1,-3.5), judged there", out)
        self.assertEqual(ad.answers, [])


# ------------------------------------------------------------------------------------------------------- B7a (M13)
class TestGrantedMoveCap(unittest.TestCase):
    def test_m13_the_grants_cap_bounds_the_toward_query(self):
        os.environ.pop("AGENT_BRIDGE_GAME_PLAN", None)
        g = prompt(22, "action_granted_move", [{"code": "6", "label": "decline", "kind": "decline"}])
        g["unit"] = "M1"
        g["info"] = (
            'GRANT Relentless Surge: "Whenever you activate an ally you own, you may discard a card. If you do, that '
            'ally moves up to 3 inches.". M1 (Thundersteps). a move of at most 3"'
        )
        ad = Fake([g, menu(23)])
        ad.query_reply["toward"] = {"x": -10.0, "z": -9.0, "moved": 3, "left": 7}
        c = Core(ad)
        c.wait_for_turn(1)
        c.act(["move toward husk_1"])
        tw = [kw for op, kw in ad.queries if op == "toward"]
        self.assertTrue(tw)
        self.assertEqual(tw[0].get("max"), 3.0)


# ------------------------------------------------------------------------------------------------------- C17 (M24)
BOMB_INFO = (
    'BOMBARDMENT: on a hit, 3 damage to each other unit within 3" of the target, your own units included: E8: E3 3, '
    "M9 (YOURS) 3; E3: E8 1, M9 (YOURS) 3, M4 (YOURS) 3"
)  # g001p1 out/887.txt, decision #145


class TestOwnSplash(unittest.TestCase):
    def tgt(self):
        d = prompt(
            145,
            "action_select_skill_target",
            [
                {"code": "1", "kind": "target", "label": "target E3 (Preserved Atrocity)", "target": "E3"},
                {"code": "2", "kind": "target", "label": "target E8 (Mad Jonru, Starving Maw)", "target": "E8"},
                {"code": "3", "kind": "answer", "label": "cancel"},
            ],
        )
        d["unit"] = "M9"
        d["info"] = BOMB_INFO
        return d

    def test_c17_the_reading(self):
        self.assertIn("your own M9 3", Core._own_splash(self.tgt(), "2"))
        self.assertIn("M9 3, M4 3", Core._own_splash(self.tgt(), "1"))

    def test_c17_inside_a_plan_the_target_prompt_stays_open(self):
        os.environ.pop("AGENT_BRIDGE_GAME_PLAN", None)
        m = menu(
            144,
            unit="M9",
            opts=[
                {"ap": 1, "code": "4", "kind": "skill", "label": "skill Bombardment", "skill": "Bombardment"},
                {"code": "6", "kind": "end", "label": "end activation"},
            ],
        )
        ad = Fake([m, self.tgt(), menu(146, unit="M9", ap=1)])
        c = Core(ad)
        c.wait_for_turn(1)
        out = c.act(["skill Bombardment on E8"])
        self.assertIn("also hits your own M9 3", out)
        self.assertEqual([a[0] for a in ad.answers], [144], "the target was not sent")
        c.act(["E8"])
        self.assertEqual([a[0] for a in ad.answers], [144, 145], "answered at the shown prompt it goes")

    def test_c17_bang_sends_it(self):
        os.environ.pop("AGENT_BRIDGE_GAME_PLAN", None)
        m = menu(144, unit="M9", opts=[{"ap": 1, "code": "4", "kind": "skill", "label": "skill Bombardment", "skill": "Bombardment"}])  # fmt: skip
        ad = Fake([m, self.tgt(), menu(146, unit="M9", ap=1)])
        c = Core(ad)
        c.wait_for_turn(1)
        c.act(["skill Bombardment on E8!"])
        self.assertEqual([a[0] for a in ad.answers], [144, 145])


# -------------------------------------------------------------------------------------------------------- HANDBOOK
class TestHandbookWords(unittest.TestCase):
    HB = (HERE / "HANDBOOK.md").read_text(encoding="utf-8")

    def test_a8_deploy_prompts_count_as_action_menus(self):
        # AMENDED S320 (triage8 (e) / M1): no bare number chains past a shown menu at all now (an amount prompt's
        # number is its value); the A8 words went with the chain
        self.assertIn("A bare option number answers only the menu you were shown", self.HB)
        self.assertNotIn("right after a bare number that answered one", self.HB)

    def test_a7b_the_guard_still_wakes_for_a_carrier_hit(self):
        self.assertIn("Quiet-making (bar the GUARD):", self.HB)

    def test_size_cap(self):
        self.assertLessEqual(len(self.HB.encode("utf-8")), 28450)


# ------------------------------------------------------------------------------------------------------------ A11
class TestSwapOnlyItemStep(unittest.TestCase):
    def test_a11_done_after_a_placement_whose_item_step_offers_only_a_swap(self):
        os.environ.pop("AGENT_BRIDGE_GAME_PLAN", None)
        dp = prompt(92, "deploy_place", [{"code": "7", "label": "place Spellbound Bahig'udjin", "x": 1, "z": 1}])
        eq = prompt(
            93,
            "deploy_equip_select",
            [
                {
                    "code": "1",
                    "kind": "swap",
                    "label": 'swap attachments (two unengaged allies within 1" swap items / relics: rules 4.2)',
                },  # fmt: skip
                {"code": "2", "kind": "done", "label": "done"},
            ],
        )
        ad = Fake([dp, eq, {"status": "waiting", "who": "opponent"}])
        c = Core(ad)
        c.wait_for_turn(1)
        out = c.act(["7", "done"])
        self.assertNotIn("opened the item step", out)
        self.assertEqual([a[0] for a in ad.answers], [92, 93])

    def test_a11_an_item_still_stops_it(self):
        os.environ.pop("AGENT_BRIDGE_GAME_PLAN", None)
        dp = prompt(92, "deploy_place", [{"code": "7", "label": "place Knight", "x": 1, "z": 1}])
        eq = prompt(93, "deploy_equip_select", [{"code": "1", "kind": "equip", "label": "equip Ring of Vitality", "card": "Ring of Vitality"}, {"code": "2", "kind": "done", "label": "done"}])  # fmt: skip
        ad = Fake([dp, eq])
        c = Core(ad)
        c.wait_for_turn(1)
        out = c.act(["7", "done"])
        self.assertIn("opened the item step", out)


# ----------------------------------------------------------------------------------------------------------- B15d
class TestMoveReachWords(unittest.TestCase):
    def test_b15d(self):
        os.environ.pop("AGENT_BRIDGE_GAME_PLAN", None)
        ad = Fake([menu(55, unit="M6")])
        err = 'melee attack on E4: it is 10.9" away rim to rim; one move (SPD 8") plus the attack reach (1") is 9"'
        ad.query_reply["reach_point"] = {"error": err}
        c = Core(ad)
        c.wait_for_turn(1)
        out = c.act(["move to reach E4 melee"])
        self.assertNotIn("no legal move", out)
        self.assertIn("no move reaches a spot to attack from", out)


# ------------------------------------------------------------------------------------------------------------ B8b
class TestShortfallCause(unittest.TestCase):
    def test_b8b_the_walks_stop_is_said(self):
        # g001p2 l94 (out/452.txt): 'stopped' on the toward reply
        c = Core(Fake([]))
        c.round_now = 3
        lg = [{"x": -10.78, "z": -5.48, "moved": 5.8, "left": 5.2}, {"x": -13.99, "z": -4.73, "moved": 3.3, "left": 3.6, "check": {"valid": True}}]  # fmt: skip
        q = {
            "final_claim_rim": 4.19611,
            "stopped": 'no legal point nearer the goal than where it stands (3.6" left): the straight line is blocked: '
            "destination overlaps obstacle Noxious Fleshgardens",
        }
        out = c._later_legs_stop(lg, "M3", "husk_5", q)
        self.assertIn("neither claims nor denies husk_5", out)
        self.assertIn("overlaps obstacle Noxious Fleshgardens", out)


# ------------------------------------------------------------------------------------------------------------ B13b
class TestReachHuskEnemy(unittest.TestCase):
    def test_b13b(self):
        ad = Fake([menu(29)])
        ad.query_reply["reach"] = {
            "unit": "M1",
            "ap": 2,
            "rows": [],
            "husks": [{"id": "husk_3", "rim": 3, "now": False, "why": "unit too far from husk"}],
        }
        c = Core(ad)
        c.wait_for_turn(1)
        c.husk_enemy_within = {"husk_3"}
        c.husk_enemy_known = {"husk_3"}
        out = c.reach("M1")
        line = next((x for x in out.splitlines() if "husk_3" in x), "")
        self.assertIn('an enemy is within 1" of husk_3 now', line, out)


# ------------------------------------------------------------------------------------------------------------- C21
class TestStillToComeWords(unittest.TestCase):
    def test_c21(self):
        parts = Core._no_roll_parts({"left": {"Trample Through": 1}, "reach": {}, "table": []})
        self.assertIn("printed list", parts[0])


# ------------------------------------------------------------------------------------------------------------- A10
class TestEndAfterBangMove(unittest.TestCase):
    def test_a10_the_end_stop_after_the_move_that_showed_it(self):
        # g003p2 l82-83
        os.environ.pop("AGENT_BRIDGE_GAME_PLAN", None)
        es = (
            "M5 ends where the enemy's summed attacks reach its hp: EXPOSURE M5: rest of this round: E5 melee x1 "
            "(charge), E2 ranged x1 (after a move) = 2 attacks, mean 6.9 dmg on hp 8, together kill 53%"
        )
        exp_stop = {
            "kind": "exposure",
            "text": "EXPOSURE M5 at (3.8,-0.1): rest of this round: 2 attacks, mean 6.9 dmg on hp 8, together kill 53%",
        }
        m1 = menu(45, unit="M5")
        m2 = menu(46, unit="M5", ap=1)
        m2["end_stop"] = es
        ad = Fake([m1, m2, {"status": "waiting", "who": "opponent"}])
        ad.query_reply["check_move"] = {"valid": True, "stops": [exp_stop], "exposed": ["E5", "E2"]}
        c = Core(ad)
        c.wait_for_turn(1)
        out = c.act(["move 3.8,-0.1", "end"])
        self.assertIn("EXPOSURE M5", out)
        self.assertEqual(ad.answers, [])
        out = c.act(["move 3.8,-0.1!", "end"])
        self.assertNotIn("STOPPED at step 2", out)
        self.assertEqual([a[0] for a in ad.answers], [45, 46])


if __name__ == "__main__":
    unittest.main()
