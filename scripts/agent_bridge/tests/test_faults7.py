"""Pilot-report triage round 7 (Auric p2p / p1v, Londriel b1i, Griza n6p): the faults and gaps whose fix is in core.py.
The shapes are the recorded ones (scripts/cache/seeker_runs/<seeker>/games/<run>/agent_trail.jsonl, cited as
run #trail index); the Lua side's halves are in lua/agent_view.lua.

    python -m unittest scripts.agent_bridge.tests.test_faults7
"""

from __future__ import annotations

import json
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
sys.path.insert(0, str(Path(__file__).resolve().parent))
from core import Core  # noqa: E402
from session import bot_level_name  # noqa: E402
from test_core import VIEW, Fake, menu, prompt  # noqa: E402

WAIT_OPP = {"status": "waiting", "who": "opponent"}


def view(**kw):
    v = json.loads(json.dumps(VIEW))
    v.update(kw)
    return v


def core_at(dec, more=(), view_data=None, on_answer=None, **replies):
    ad = Fake([dec, *more, menu(99)], on_answer)
    if view_data is not None:
        ad.view_data = view_data
    ad.query_reply.update(replies)
    c = Core(ad)
    c.wait_for_turn(1)
    return c, ad


# p1v_s8 #75 DECISION #54 (M4, Wild Strike), the option the pilot sent as '5'
ENGAGED_E5 = (
    "M4 ends engaged with E5: it gets a free hit when M4 later moves away (rules 6.6: it 'can be performed regardless "
    "of refreshed/exhausted state')"
)
P1V_S8_MENU = [
    {"code": "2", "label": "charge E5 (Dead-at-Arms)", "kind": "charge", "target": "E5", "x": 9.8, "z": -3.3},
    {
        "code": "5",
        "label": "move toward E5 (Dead-at-Arms) (gets there)",
        "kind": "move",
        "x": 9.9,
        "z": -3.2,
        "stops": [ENGAGED_E5],
    },
    {"code": "6", "label": "move X,Z", "kind": "move_any"},
    {"code": "7", "label": "skill Wild Strike", "kind": "skill", "skill": "Wild Strike"},
    {"code": "8", "label": "end activation", "kind": "end"},
]


class TestFault3SkillLevelInTheName(unittest.TestCase):
    """p1v_s3: "STOPPED at step 2 ('skill Pray 3'): no skill 'Pray 3' at this menu" (the guide's own name)."""

    OPTS = [
        {"code": "1", "label": "skill Pray", "kind": "skill", "skill": "Pray"},
        {"code": "2", "label": "end activation", "kind": "end"},
    ]

    def test_a_trailing_level_is_the_skill(self):
        c, ad = core_at(menu(1, opts=self.OPTS), more=[menu(2, opts=self.OPTS)])
        out = c.act(["skill Pray 3"])
        self.assertEqual(ad.answers[0][:2], (1, "1"), out)

    def test_control_another_name_is_still_refused(self):
        c, ad = core_at(menu(1, opts=self.OPTS))
        out = c.act(["skill Inspire 2"])
        self.assertEqual(ad.answers, [])
        self.assertIn("no skill 'Inspire 2' at this menu", out)


class TestFault5MoveToReachJudgesBothLegsFirst(unittest.TestCase):
    """n6p_s3 #69: "step 1 'move to reach E4 melee': M3 moved to (-4.7,7) / STOPPED at step 2 ('move 0.6,6'): EXPOSURE
    M3 at (0.6,6) ..." (the free move spent); p2p_s9 #82: the Dash leg itself ended engaged with E3, sent unchecked."""

    OPTS = [
        {"code": "1", "label": "move", "kind": "move", "x": 1.0, "z": 2.0, "ap": 0},
        {"code": "2", "label": "end activation", "kind": "end"},
    ]
    EXPO = (
        "EXPOSURE M3 at (0.6,6): rest of this round: E2 ranged x2, E8 melee x2 = 4 attacks, mean 9.1 dmg on hp 7, "
        "together kill 98%"
    )

    def rp(self, landing_stops=None, dash_stops=None):
        rp = {"x": 0.6, "z": 6.0, "dash": {"x": -4.7, "z": 7.0}, "text": "reach: the free move (Dash) to (-4.7,7)"}
        if landing_stops:
            rp["stops"] = landing_stops
        if dash_stops:
            rp["dash"]["stops"] = dash_stops
        return rp

    def test_a_landing_stop_stops_before_the_dash_leg_is_sent(self):
        rp = self.rp(landing_stops=[{"text": self.EXPO, "kind": "exposure"}])
        c, ad = core_at(menu(1, opts=self.OPTS), more=[menu(2, opts=self.OPTS)], reach_point=rp)
        out = c.act(["move to reach E4 melee"])
        self.assertEqual(ad.answers, [], out)
        self.assertIn("STOPPED at step 1", out)
        self.assertIn("together kill 98%", out)
        self.assertIn("nothing was sent", out)

    def test_a_dash_leg_stop_stops_too(self):
        eng = (
            "M1 ends engaged with E3: it gets a free hit when M1 later moves away (rules 6.6: it 'can be performed "
            "regardless of refreshed/exhausted state')"
        )
        c, ad = core_at(menu(1, opts=self.OPTS), more=[menu(2, opts=self.OPTS)], reach_point=self.rp(dash_stops=[eng]))
        out = c.act(["move to reach E5 melee"])
        self.assertEqual(ad.answers, [], out)
        self.assertIn("ends engaged with E3", out)
        self.assertIn("free (Dash) leg", out)

    def test_the_merged_lua_shape_stops(self):
        # the round-7 Lua reply: `stops` holds both legs (the free leg's prefixed), `dash_stops` / `final_stops` beside
        free = (
            "the free move (Dash) to (-4.7,7): M3 ends engaged with E3: it gets a free hit when M3 later moves away "
            "(rules 6.6: it 'can be performed regardless of refreshed/exhausted state')"
        )
        expo = {"text": self.EXPO, "kind": "exposure"}
        rp = self.rp()
        rp.update(stops=[free, expo], dash_stops=[free], final_stops=[expo])
        c, ad = core_at(menu(1, opts=self.OPTS), more=[menu(2, opts=self.OPTS)], reach_point=rp)
        out = c.act(["move to reach E4 melee"])
        self.assertEqual(ad.answers, [], out)
        self.assertIn("the free move (Dash) to (-4.7,7): M3 ends engaged with E3", out)
        self.assertIn("together kill 98%", out)
        self.assertNotIn("at the landing: the free move", out)

    def test_bang_sends_both_legs(self):
        rp = self.rp(landing_stops=[{"text": self.EXPO, "kind": "exposure"}])
        c, ad = core_at(
            menu(1, opts=self.OPTS), more=[menu(2, opts=self.OPTS), menu(3, opts=self.OPTS)], reach_point=rp
        )
        c.act(["move to reach E4 melee!"])
        self.assertEqual(ad.answers[0][2], {"action": "move", "destination": [-4.7, 1.1, 7.0]})
        self.assertEqual(ad.answers[1][2], {"action": "move", "destination": [0.6, 1.1, 6.0]})

    def test_control_no_stops_sends_both_legs_as_before(self):
        c, ad = core_at(menu(1, opts=self.OPTS), more=[menu(2, opts=self.OPTS), menu(3, opts=self.OPTS)],
                        reach_point=self.rp())  # fmt: skip
        c.act(["move to reach E4 melee"])
        self.assertEqual(len(ad.answers), 2)


def retaliation(i, unit="E1", hp=6):
    d = prompt(i, "retaliation_offer", [{"code": "1", "label": "free hit"}, {"code": "2", "label": "decline"}])
    d["stakes"] = {"unit": unit, "mine": False, "hp": hp, "damage": 4, "lethal": False}
    return d


class TestFault6OwnPreDamagePromptHoldsTheHit(unittest.TestCase):
    """p2p_s10 #76: "AFTER YOUR retaliation_offer ANSWER: E1 hp 14 -> 14 (unchanged)" then "DECISION #63 calderas_fist
    ... CONTEXT: attacker M5, target E1, damage 4, your unit is attacking"; p2p_s7 #59 the same before a
    knockback_decision ("CONTEXT: attacker M6, target E2, pending_damage 3")."""

    HIT = "Red (you) Auric Evenhand free-hits Raider — d20=2 + acc=4 = 6 vs def=13 → graze, rolled damage 4"

    def run_with(self, nxt):
        def on_answer(dec, code, value, ad):
            return {"delivered": "free hit", "events": [self.HIT], "next": nxt}

        c, ad = core_at(retaliation(1), on_answer=on_answer)
        return c.act(["free hit"])

    def test_calderas_fist_below_holds_the_damage(self):
        cf = prompt(
            2, "calderas_fist", [{"code": "1", "label": "Horned Helmet (+2 dmg)"}, {"code": "3", "label": "decline"}]
        )
        cf["unit"] = "M5"
        cf["context"] = "attacker M5, target E1, damage 4, your unit is attacking"
        cf["stakes"] = {"unit": "E1", "mine": False, "hp": 6, "damage": 4, "attacker": "M5"}
        out = self.run_with(cf)
        self.assertIn("E1 hp 6 -> 6 (not landed yet: your calderas_fist choice below comes before the damage)", out)
        self.assertNotIn("(unchanged)", out)

    def test_knockback_below_holds_the_damage(self):
        kb = prompt(2, "knockback_decision", [{"code": "1", "label": 'push 1"'}, {"code": "5", "label": "no push"}])
        kb["context"] = "attacker M6, target E1, pending_damage 3"
        out = self.run_with(kb)
        self.assertIn("(not landed yet: your knockback_decision choice below comes before the damage)", out)

    def test_control_a_prompt_on_another_unit_keeps_unchanged(self):
        kb = prompt(2, "knockback_decision", [{"code": "1", "label": 'push 1"'}, {"code": "5", "label": "no push"}])
        kb["context"] = "attacker M6, target E2, pending_damage 3"
        out = self.run_with(kb)
        self.assertIn("E1 hp 6 -> 6 (unchanged)", out)


class TestFault7TwoTargetCastSaysTheFirstWasTaken(unittest.TestCase):
    """p2p_s8 #63: 'cast Rebounding Throw on M2' -> "-> action_select_spell_target: target M2 (Auric Evenhand) /
    STOPPED at step 1's target ...: M2 does not answer it" while the open prompt asked "which enemy within 6 inches?"."""

    def test_the_named_unit_was_used_at_the_first_prompt(self):
        mn = menu(1, opts=[
            {"code": "2", "label": "cast Rebounding Throw [0AP] [2 echo]", "kind": "spell", "card": "Rebounding Throw"},
            {"code": "4", "label": "end activation", "kind": "end"},
        ])  # fmt: skip
        ally = prompt(2, "action_select_spell_target", [{"code": "1", "label": "target M2 (Auric Evenhand)", "target": "M2"},
                                                        {"code": "2", "label": "cancel"}])  # fmt: skip
        enemy = prompt(3, "action_select_spell_target", [
            {"code": "1", "label": "target E1 (Spellbound Devourer)", "target": "E1"},
            {"code": "2", "label": "target E2 (Polinore, Prime Archivist)", "target": "E2"},
            {"code": "4", "label": "cancel"},
        ])  # fmt: skip
        enemy["prompt"] = "Rebounding Throw -- which enemy within 6 inches?"
        c, ad = core_at(mn, more=[ally, enemy])
        out = c.act(["cast Rebounding Throw on M2"])
        self.assertNotIn("M2 does not answer it", out)
        self.assertIn("M2 was taken at its first target prompt", out)
        self.assertIn("which enemy within 6 inches?", out)
        self.assertIn("'target E1'", out)


class TestFault8RepeatDangerBesideAnotherStop(unittest.TestCase):
    """n6p_s2 #152: STOPPED (NO CLOSER) while the EVENTS said "(M3 leaves its engagement ... free hit ...: stopped once
    this round already, so sent)"."""

    FREE = {
        "text": "M3 leaves its engagement: E8 (hit 50% for 3, graze 40% for 1, crit 5% for 4) gets a free hit before it "
        "moves (rules 6.6, refreshed or exhausted); together kill 0% on hp 7",
        "kind": "free_hit",
    }
    NOCLOSER = 'this move ends at (-1.8,5.1), 2.4" from the goal in a straight line (now 2.3"): NO CLOSER'

    def test_the_repeat_is_not_said_sent_when_the_step_stops(self):
        tw = {"x": -1.8, "z": 5.1, "moved": 1.0, "stops": [self.FREE, self.NOCLOSER]}
        c, ad = core_at(menu(1), more=[menu(2)], toward=tw)
        c.act(["move toward husk_5 max 1"])
        out = c.act(["move toward husk_5 max 1"])
        self.assertEqual(ad.answers, [], out)
        self.assertIn("NO CLOSER", out)
        self.assertNotIn("so sent", out)
        # AMENDED S320 (triage8 L-P13): the words say which stop held the step
        self.assertIn("stopped once this round already, so by itself no stop now; the step stopped on the flag", out)

    def test_control_the_repeat_alone_is_sent(self):
        tw = {"x": -1.8, "z": 5.1, "moved": 1.0, "stops": [self.FREE]}
        c, ad = core_at(menu(1), more=[menu(2), menu(3)], toward=tw)
        c.act(["move toward husk_5 max 1"])
        out = c.act(["move toward husk_5 max 1"])
        self.assertEqual(len(ad.answers), 1, out)
        self.assertIn("stopped once this round already, so sent", out)


class TestFault10ClaimRimRounding(unittest.TestCase):
    """n6p_s10 #25: "it ends in claim range of husk_1 (1" rim to rim)" at a 1.04" landing; n6p_s5 #155 "nearest: you 1""
    beside "too far" (the engine allows the claim at 1.0" + 0.001)."""

    def test_1_04_is_not_in_claim_range(self):
        w = Core._left_words({"claim_rim": 1.04}, "husk_1")
        self.assertNotIn("ends in claim range", w)
        self.assertIn('0.04" short', w)

    def test_0_98_is_in_claim_range_to_the_hundredth(self):
        self.assertIn('claim range of husk_1 (0.98" rim to rim)', Core._left_words({"claim_rim": 0.98}, "husk_1"))

    def test_control_far_figures_keep_a_tenth(self):
        self.assertIn('1.5" short', Core._left_words({"claim_rim": 2.5}, "husk_1"))

    def test_the_husks_line_shows_the_hundredth_near_1(self):
        v = view(husks=[{"id": "husk_6", "x": 2.4, "z": 6.1, "mine_rim": 1.04, "enemy_rim": 2.6}])
        c, ad = core_at(menu(1), view_data=v)
        out = c.state("full")
        self.assertIn('nearest: you 1.04" enemy 2.6"', out)


class TestFault17MoveThenMeleeSkill(unittest.TestCase):
    """p1v_s8 #76: plan ['5', 'skill Wild Strike on E5'] -> "STOPPED at step 1 ('5'): M4 ends engaged with E5 ..."."""

    def test_a_skill_attack_on_the_enemy_is_the_point_of_the_move(self):
        c, ad = core_at(menu(1, unit="M4", opts=P1V_S8_MENU), more=[menu(2, unit="M4", ap=1, opts=P1V_S8_MENU)])
        out = c.act(["5", "skill Wild Strike on E5"])
        self.assertEqual(ad.answers[0][:2], (1, "5"), out)

    def test_an_attack_step_too(self):
        c, ad = core_at(menu(1, unit="M4", opts=P1V_S8_MENU), more=[menu(2, unit="M4", ap=1, opts=P1V_S8_MENU)])
        c.act(["5", "attack E5"])
        self.assertEqual(ad.answers[0][:2], (1, "5"))

    def test_control_an_end_after_it_still_stops(self):
        c, ad = core_at(menu(1, unit="M4", opts=P1V_S8_MENU))
        out = c.act(["5", "end"])
        self.assertEqual(ad.answers, [])
        self.assertIn("ends engaged with E5", out)

    def test_control_a_skill_on_another_enemy_still_stops(self):
        c, ad = core_at(menu(1, unit="M4", opts=P1V_S8_MENU))
        c.act(["5", "skill Wild Strike on E6"])
        self.assertEqual(ad.answers, [])

    def test_a_typed_move_names_the_skill_target_to_the_move_check(self):
        c, ad = core_at(menu(1, unit="M4", opts=P1V_S8_MENU), more=[menu(2, unit="M4", ap=1, opts=P1V_S8_MENU)])
        c.act(["move 9.9,-3.2", "skill Wild Strike on E5"])
        names = [kw.get("name") for op, kw in ad.queries if op == "check_move"]
        self.assertIn("E5", names)


def place(code, card, x, z, idx, excludes=()):
    o = {"card": card, "code": code, "kind": "place", "label": f"place {card}", "staged_idx": idx, "x": x, "z": z}
    if excludes:
        o["excludes"] = list(excludes)
    return o


class TestFault19ExcludesBelongToAUnit(unittest.TestCase):
    """p2p_s8 #17: "(-13.9,-12.7) and step 2's point cannot both be used" for Twinblades@(-13.9,-12.7). The recorded
    menu (p2p_s8 out/43.txt): Auric@(-12.7,-13.9) (code 5) excludes 17 = Cabra Mauler@(-13.9,-12.7), not 12 =
    Twinblades@(-13.9,-12.7); the next menu (out/44.txt) lists Twinblades there."""

    SECOND = [
        place("5", "Auric Evenhand", -12.7, -13.9, 1, ["10", "11", "15", "16", "17", "18", "19"]),
        place("11", "Twinblades Skirmisher", -12.7, -13.9, 2, ["4", "5", "8", "15", "16", "19"]),
        place("12", "Twinblades Skirmisher", -13.9, -12.7, 2, ["4", "6", "8", "15", "17", "19"]),
        place("17", "Cabra Mauler", -13.9, -12.7, 3, ["4", "5", "6", "8", "10", "12"]),
        {"code": "21", "kind": "done", "label": "done"},
    ]
    THIRD = [
        place("5", "Twinblades Skirmisher", -13.9, -12.7, 1),
        place("8", "Cabra Mauler", -13.9, -12.7, 2),
        {"code": "9", "kind": "done", "label": "done"},
    ]

    def run_plan(self, plan):
        c, ad = core_at(prompt(21, "deploy_place", self.SECOND), more=[prompt(22, "deploy_place", self.THIRD)])
        return c.act(plan), ad

    def test_another_units_point_there_is_not_excluded(self):
        out, ad = self.run_plan(["place Auric Evenhand@(-12.7,-13.9)", "place Twinblades Skirmisher@(-13.9,-12.7)"])
        self.assertEqual([a[:2] for a in ad.answers], [(21, "5"), (22, "5")], out)

    def test_control_the_excluded_units_point_still_stops(self):
        out, ad = self.run_plan(["place Auric Evenhand@(-12.7,-13.9)", "place Cabra Mauler@(-13.9,-12.7)"])
        self.assertEqual([a[:2] for a in ad.answers], [(21, "5")], out)
        self.assertIn("cannot both be used", out)


class TestFault21GrantedPointGetsTheMoveStops(unittest.TestCase):
    """b1i_s1 #102: '-8.1,10.6' at the Liastrum Stride grant (action_granted_move) entered Hazardous 3 unstopped."""

    def grant(self):
        d = prompt(80, "action_granted_move", [
            {"code": "1", "label": 'move toward husk_5 (4.4" left)', "kind": "move", "x": -8.3, "z": 11.5},
            {"code": "7", "label": "decline"},
        ])  # fmt: skip
        d["unit"] = "M6"
        d["ap"] = 2
        return d

    def test_a_hazardous_landing_stops(self):
        cm = {"valid": True, "granted": True, "hazard": 3, "hazard_ends": True, "hp": 10}
        c, ad = core_at(self.grant(), check_move=cm)
        out = c.act(["-8.1,10.6"])
        self.assertEqual(ad.answers, [], out)
        self.assertIn("Hazardous 3", out)

    def test_an_overwatch_stop_stops(self):
        cm = {"valid": True, "granted": True, "stops": ["M6 ends in the Overwatch reach of E2: 1 reaction shot"]}
        c, ad = core_at(self.grant(), check_move=cm)
        out = c.act(["-8.1,10.6"])
        self.assertEqual(ad.answers, [], out)
        self.assertIn("Overwatch reach of E2", out)

    def test_bang_sends_it(self):
        cm = {"valid": True, "granted": True, "hazard": 3, "hazard_ends": True, "hp": 10}
        c, ad = core_at(self.grant(), check_move=cm)
        c.act(["-8.1,10.6!"])
        self.assertEqual(ad.answers[0][2], {"destination": [-8.1, 10.6]})


class TestFault29DistractLaterHitOnAnotherUnit(unittest.TestCase):
    """n6p_s9 #103: "M7 hp 5 -> defeated (...; the answered hit: 5; then, in these events: 5 from a later attack (a hit) on
    a Brighthold Custodian (another unit has that card too))" while the later attack was on M8."""

    def test_the_later_attack_on_m8_is_not_m7s(self):
        units = [
            {"id": "M7", "card": "Brighthold Custodian", "mine": True, "hp": 5, "max_hp": 10, "x": 1, "z": 1},
            {"id": "M8", "card": "Brighthold Custodian", "mine": True, "hp": 6, "max_hp": 10, "x": 2, "z": 1},
            {"id": "E3", "card": "Akhenzan Shieldmage", "mine": False, "hp": 12, "max_hp": 12, "x": 4, "z": 4},
        ]
        d = prompt(1, "distract", [{"code": "1", "label": "distract"}, {"code": "2", "label": "do not distract"}])
        d["unit"] = "M9"
        d["context"] = "target M7, damage 5"
        d["stakes"] = {"unit": "M7", "mine": True, "hp": 5, "worth": 5, "damage": 5, "lethal": True, "attacker": "E3"}
        evs = [
            "Blue (enemy) Akhenzan Shieldmage vs Brighthold Custodian — d20=18 + acc=2 = 20 vs def=11 → hit, rolled "
            "damage 5",
            "[OPP] action_choose_action -> attack M8 (Brighthold Custodian)",
        ]

        def on_answer(dec, code, value, ad):
            ad.view_data = view(units=[units[1], units[2]])
            return {"delivered": "do not distract", "events": evs, "next": menu(2, unit="M2")}

        c, ad = core_at(d, view_data=view(units=units), on_answer=on_answer)
        out = c.act(["do not distract"])
        self.assertIn("AFTER YOUR distract ANSWER: M7 hp 5 -> defeated", out)
        self.assertNotIn("later attack", out)


class TestGap33FreeMoveSaid(unittest.TestCase):
    """p1v_s2 / p1v_s5: the Dash move read as a 1-AP move ("ACTIVE M6 ap 1" after move + attack)."""

    OPTS = [
        {"code": "1", "label": "move", "kind": "move", "x": 1.0, "z": 2.0, "ap": 0},
        {"code": "2", "label": "attack E1 (Raider)", "kind": "attack", "target": "E1"},
        {"code": "3", "label": "end activation", "kind": "end"},
    ]

    def test_a_move_that_kept_the_ap_says_it_was_free(self):
        v = view()
        v["units"][0]["skills"] = "Dash"

        def on_answer(dec, code, value, ad):
            nxt = ad.queue[0] if ad.queue else {"status": "waiting"}
            return {"delivered": "move", "moved_to": {"unit": "M1", "x": 1.0, "z": 2.0}, "events": [], "next": nxt}

        c, ad = core_at(menu(1, opts=self.OPTS), more=[menu(2, ap=2, opts=self.OPTS)], view_data=v, on_answer=on_answer)
        out = c.act(["move 1,2"])
        self.assertIn("M1 moved to (1,2) (a free move, 2 AP left)", out)

    def test_control_a_paid_move_says_nothing_more(self):
        def on_answer(dec, code, value, ad):
            nxt = ad.queue[0] if ad.queue else {"status": "waiting"}
            return {"delivered": "move", "moved_to": {"unit": "M1", "x": 1.0, "z": 2.0}, "events": [], "next": nxt}

        c, ad = core_at(menu(1), more=[menu(2, ap=1)], on_answer=on_answer)
        out = c.act(["move 1,2"])
        self.assertIn("M1 moved to (1,2)\n", out)
        self.assertNotIn("free move", out)


class TestGap37AbsorbAfterLineSplitsLaterHits(unittest.TestCase):
    """b1i_s3 #138: "AFTER YOUR damage_absorb ANSWER: M4 hp 8 -> 7 (lost 1); absorber M6 hp 11 -> 8" while the 1 came
    from E8's next attack ("crit_graze, rolled damage 1")."""

    def test_the_later_hit_is_said_apart(self):
        # M3 and M4 are both Valcarist Priests: the opponent's action line names M4
        units = [
            {"id": "M3", "card": "Valcarist Priest", "mine": True, "hp": 9, "max_hp": 9, "x": 3, "z": 1},
            {"id": "M4", "card": "Valcarist Priest", "mine": True, "hp": 8, "max_hp": 9, "x": 1, "z": 1},
            {"id": "M6", "card": "Akhenzan Shieldmage", "mine": True, "hp": 11, "max_hp": 12, "x": 2, "z": 1},
            {"id": "E8", "card": "Soulwhisperer", "mine": False, "hp": 9, "max_hp": 9, "x": 4, "z": 4},
        ]
        d = prompt(104, "damage_absorb", [{"code": "1", "label": "absorb (Protection Lv 1)"},
                                          {"code": "2", "label": "decline"}])  # fmt: skip
        d["unit"] = "M6"
        d["context"] = "target M4, damage 4"
        d["stakes"] = {"unit": "M4", "mine": True, "hp": 8, "damage": 4, "attacker": "E8", "absorber": "M6",
                       "absorber_hp": 11, "protected_hp_after": 8}  # fmt: skip
        evs = [
            "Blue (enemy) Soulwhisperer vs Valcarist Priest — d20=1 + acc=4 = 5 vs def=11 → crit_graze, rolled damage 1",
            "[OPP] action_choose_action -> attack M4 (Valcarist Priest)",
            "[OPP] die_roll -> d20 virtual d20",
            "[OPP] action_choose_action -> end activation",
        ]

        def on_answer(dec, code, value, ad):
            u2 = json.loads(json.dumps(units))
            u2[1]["hp"], u2[2]["hp"] = 7, 8
            ad.view_data = view(units=u2)
            return {"delivered": "absorb", "events": evs, "next": menu(2, unit="M2")}

        c, ad = core_at(d, view_data=view(units=units), on_answer=on_answer)
        out = c.act(["absorb"])
        self.assertIn("AFTER YOUR damage_absorb ANSWER: M4 hp 8 -> 7 (the answered hit: absorbed; then, in these events: "
                      "1 from a later attack (a critical graze))", out)  # fmt: skip
        self.assertNotIn("another unit has that card too", out)


class TestGap41SkillUsedEarlierThisActivation(unittest.TestCase):
    """p1v_s1 #141: "step 1 'skill Pray' ... / STOPPED at step 2 ('skill Pray'): no skill 'Pray' at this menu (not in
    hand, not affordable or not legal now)"."""

    def test_the_second_use_says_it_was_used(self):
        first = [{"code": "1", "label": "skill Pray", "kind": "skill", "skill": "Pray"},
                 {"code": "2", "label": "end activation", "kind": "end"}]  # fmt: skip
        after = [{"code": "1", "label": "end activation", "kind": "end"}]
        c, ad = core_at(menu(1, opts=first), more=[menu(2, ap=1, opts=after)])
        out = c.act(["skill Pray", "skill Pray"])
        self.assertIn("M1 used Pray earlier this activation and this menu does not offer it again now", out)


class TestGap42NoTargetCardCondition(unittest.TestCase):
    """p2p_s1: eleven "NOT OFFERED (no valid target now): Rebounding Throw" lines with no word of what it needs."""

    def test_the_cards_condition_once_a_game(self):
        m1 = menu(1)
        m1["no_target"] = ["Rebounding Throw"]
        m2 = menu(2)
        m2["no_target"] = ["Rebounding Throw"]
        c = Core(Fake([m1]))
        first = c.wait_for_turn(1)
        again = c._decision_text(m2)
        self.assertIn(
            "Rebounding Throw (An ally equipped with an item performs a ranged attack with +2 POW against an enemy "
            "within 6 inches)",
            first,
        )
        self.assertIn("NOT OFFERED (no valid target now): Rebounding Throw", again)
        self.assertNotIn("within 6 inches", again)


class TestGap44CalderasFistAfterLine(unittest.TestCase):
    """p2p_s4 #96-97: graze 2 on M6, answer "Feral Gauntlets (-2 dmg)", no AFTER line."""

    def test_an_after_line_comes(self):
        units = [{"id": "M6", "card": "Truestone Exemplar", "mine": True, "hp": 10, "max_hp": 12, "x": 1, "z": 1}]
        d = prompt(1, "calderas_fist", [{"code": "1", "label": "Feral Gauntlets (+2 dmg)"},
                                        {"code": "2", "label": "Feral Gauntlets (-2 dmg)"},
                                        {"code": "3", "label": "decline"}])  # fmt: skip
        d["context"] = "attacker E2, target M6, damage 2"
        d["stakes"] = {"unit": "M6", "mine": True, "hp": 10, "damage": 2, "fist": True}
        c, ad = core_at(d, more=[menu(2, unit="M2")], view_data=view(units=units))
        out = c.act(["Feral Gauntlets (-2 dmg)"])
        self.assertIn("AFTER YOUR calderas_fist ANSWER: M6 hp 10 -> 10 (unchanged)", out)
        self.assertNotIn("Caldera's Fist may still be used", out)


class TestGap48CastRefusalNamesThePrice(unittest.TestCase):
    """b1i_s10 #52: "no cast 'Rites of Healing' at this menu (not in hand, not affordable or not legal now)", echo 3."""

    def test_the_printed_cost_and_the_echo(self):
        v = view()
        v["me"]["echo"] = 3
        v["me"]["hand"] = [{"card": "Rites of Healing", "type": "channel", "cost": 4}]
        c, ad = core_at(menu(1), view_data=v)
        out = c.act(["cast Rites of Healing"])
        self.assertIn("Rites of Healing is in your hand: printed cost 4, your echo 3", out)

    def test_control_a_card_not_in_hand(self):
        c, ad = core_at(menu(1))
        out = c.act(["cast Rites of Healing"])
        self.assertIn("Rites of Healing is not in your hand", out)


class TestGap49MoveTowardStoppedBySpeedSaysTheApLeft(unittest.TestCase):
    """b1i_s10 #24: "(move plan: to (-7.6,7.7), 6"; it ends 8.5" short of husk_1's claim range, stopped by: speed 6.0";
    ...)" then 'end' with 1 AP left."""

    def test_the_ap_left_is_said(self):
        tw = {"x": -7.6, "z": 7.7, "moved": 6.0, "left": 8.9, "stopped": 'speed 6.0"'}
        c, ad = core_at(menu(1, ap=2), more=[menu(2, ap=1)], toward=tw)
        out = c.act(["move toward husk_1 max 6"])
        self.assertIn('M1 has 1 AP after this move: the same step again goes up to 6" more', out)

    def test_control_no_ap_left_no_line(self):
        tw = {"x": -7.6, "z": 7.7, "moved": 6.0, "left": 8.9, "stopped": 'speed 6.0"'}
        c, ad = core_at(menu(1, ap=1), more=[menu(2, ap=0)], toward=tw)
        out = c.act(["move toward husk_1 max 6"])
        self.assertNotIn("the same step again", out)


class TestGap53OwnSpellSpellImmunity(unittest.TestCase):
    """b1i_s3 #44 (the seat's own Liastrum Stride on its Seeker): the guard held 'decline spell_immunity always'."""

    def si(self, own):
        d = prompt(31, "spell_immunity", [{"code": "1", "label": "ignore"}, {"code": "2", "label": "do not ignore"}])
        d["unit"] = "M2"
        d["about"] = "Liastrum Stride"
        d["context"] = "target M2"
        d["info"] = ('SPELL IMMUNITY (M2, "may choose to ignore spells"): ignore Liastrum Stride or let it resolve on it'
                     + (" (your own spell)" if own else "")
                     + "; the order 'decline spell_immunity always' answers 'do not ignore' every time")  # fmt: skip
        d["stakes"] = {"unit": "M2", "mine": True, "hp": 12, "worth": 10, "seeker": True}
        if not own:
            d["stakes"]["attacker"] = "E1"
        return d

    def test_the_own_spell_is_answered_by_the_order(self):
        ad = Fake([self.si(True), menu(2)])
        c = Core(ad)
        c.orders.set("decline spell_immunity always")
        c.wait_for_turn(1)
        self.assertEqual(ad.answers[0][:2], (31, "2"))

    def test_control_an_own_damage_spell_on_the_seeker_wakes(self):
        d = self.si(True)
        d["about"] = "Cataclysmic Blast"
        ad = Fake([d, menu(2)])
        c = Core(ad)
        c.orders.set("decline spell_immunity always")
        c.wait_for_turn(1)
        self.assertEqual(ad.answers, [])

    def test_control_an_enemy_spell_on_the_seeker_wakes(self):
        ad = Fake([self.si(False), menu(2)])
        c = Core(ad)
        c.orders.set("decline spell_immunity always")
        out = c.wait_for_turn(1)
        self.assertEqual(ad.answers, [])
        self.assertIn("ORDER HELD", out)


class TestGap39DoneAtANonMenuPrompt(unittest.TestCase):
    """p2p_s10 #74: "step 2 'done' does not answer it: no 'end' at this prompt"."""

    def test_the_step_is_named_as_written(self):
        d = prompt(1, "hammerhafts_heritage_draw", [{"code": "1", "label": "draw"}, {"code": "2", "label": "decline"}])
        c, ad = core_at(d)
        out = c.act(["done"])
        self.assertIn("no 'done' at this prompt", out)


class TestNamingNormalBot(unittest.TestCase):
    """The scripted bot at key `hard` is the menu's Normal (the menu's Hard is an agent through the connector)."""

    def test_level_names(self):
        self.assertEqual(bot_level_name("hard"), "Normal")
        self.assertEqual(bot_level_name("easy"), "Easy")
        self.assertIn("not in the menu", bot_level_name("normal"))


class TestGap56ReachFirstLegHazard(unittest.TestCase):
    """b1i_s9 #32: "first move to (9.2,-0.6), the last ends at (12,-1.5)" while that first leg ended in Hazardous 3."""

    def reach(self, first):
        ad = Fake([])
        ad.query_reply["reach"] = {
            "ap": 2,
            "reach": [],
            "husks": [{"id": "husk_2", "rim": 6.1, "why": "out of claim range",
                       "this_round": {"moves": 2, "x": 12.0, "z": -1.5, "first": first}}],
        }  # fmt: skip
        return Core(ad).reach("M2")

    def test_the_hazard_is_said(self):
        out = self.reach({"x": 9.2, "z": -0.6, "hazard": 3})
        self.assertIn("first move to (9.2,-0.6) [ends in Hazardous 3], the last ends at (12,-1.5)", out)

    def test_control_a_dry_leg(self):
        self.assertIn("first move to (9.2,-0.6), the last ends at (12,-1.5)", self.reach({"x": 9.2, "z": -0.6}))


if __name__ == "__main__":
    unittest.main()
