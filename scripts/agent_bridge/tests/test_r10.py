"""Agent bridge round 10 (review7: multi-target skills from a plan step, bid facts, 'end all' through the opponent's
turns, reaction outcomes, named AP caps, refused useless skills, the both-short mastery rule and the draw). Fake-adapter
tests of the core; the game-side halves are in spec/agent_bridge_view_spec.lua ("round 12").

    python -m unittest scripts/agent_bridge/tests/test_r10.py
"""

from __future__ import annotations

import json
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
sys.path.insert(0, str(Path(__file__).resolve().parent))
from core import BOTH_SHORT_RULE, Core, step_targets  # noqa: E402
from test_core import VIEW, Fake, menu, prompt  # noqa: E402
from two_seats import result_line  # noqa: E402


def view(**kw):
    v = json.loads(json.dumps(VIEW))
    v.update(kw)
    return v


def skill_menu(i, skill, multi=None, **extra):
    o = {"code": "1", "label": f"skill {skill}", "kind": "skill", "skill": skill, "ap": 2}
    if multi:
        o["multi"] = multi
    o.update(extra)
    return menu(i, opts=[o, {"code": "2", "label": "end activation", "kind": "end"}])


def target_prompt(i, skill, multi):
    d = prompt(
        i,
        "action_select_skill_target",
        [
            {"code": "1", "label": "target E1 (Raider)", "kind": "target", "target": "E1"},
            {"code": "2", "label": "target E2 (Raider)", "kind": "target", "target": "E2"},
            {"code": "3", "label": "target M5 (Spirit)", "kind": "target", "target": "M5"},
            {"code": "4", "label": "cancel", "kind": "cancel"},
        ],
    )
    d["unit"] = "M1"
    d["multi"] = dict(multi, skill=skill)
    return d


ONSLAUGHT = {"max": 3, "min": 1, "distinct": False}
PAIR = {"max": 2, "min": 2, "distinct": True}


class TestMultiTarget(unittest.TestCase):
    """Item 1 (review7 c1, c12): a multi-target skill from a plan step gets every target in ONE answer."""

    def _run(self, step, skill, multi):
        ad = Fake([skill_menu(1, skill, multi), target_prompt(2, skill, multi), menu(3)])
        core = Core(ad)
        core.wait_for_turn(1)
        return core.act([step]), ad

    def test_one_named_target_takes_every_attack(self):
        for step in ("skill Onslaught E1", "skill Onslaught on E1", "skill Onslaught on E1 (Raider)"):
            out, ad = self._run(step, "Onslaught", ONSLAUGHT)
            self.assertEqual(ad.answers[0][1], "1", step)
            self.assertEqual(ad.answers[1][2], {"targets": ["E1", "E1", "E1"]}, step)
            self.assertIn("targets E1, E1, E1", out)

    def test_a_list_is_sent_as_written(self):
        for step in ("skill Onslaught on E1, E2", "skill Onslaught E1, E2", "skill Onslaught on E1 and E2"):
            _, ad = self._run(step, "Onslaught", ONSLAUGHT)
            self.assertEqual(ad.answers[1][2], {"targets": ["E1", "E2"]}, step)

    def test_a_different_targets_skill_named_with_one_is_refused_before_sending(self):
        out, ad = self._run("skill Spirit Master on E1", "Spirit Master", PAIR)
        self.assertEqual(ad.answers, [], "nothing was sent")
        self.assertIn("skill Spirit Master takes 2 different targets in one answer, the step names 1", out)
        self.assertIn("'skill Spirit Master on E1, E2'", out)
        self.assertIn("either order", out)
        out, ad = self._run("skill Spirit Master on E1, E1", "Spirit Master", PAIR)
        self.assertEqual(ad.answers, [], "a repeat is refused too")

    def test_a_pair_goes_in_one_answer_either_form(self):
        for step in ("skill Spirit Master on M5, E1", "skill Spirit Master M5, E1"):
            _, ad = self._run(step, "Spirit Master", PAIR)
            self.assertEqual(ad.answers[1][2], {"targets": ["M5", "E1"]}, step)

    def test_a_target_prompt_without_the_skill_menu_info_still_takes_the_list(self):
        # the multi info only at the target prompt (a bot-labelled option): one target repeats there
        ad = Fake([skill_menu(1, "Onslaught"), target_prompt(2, "Onslaught", ONSLAUGHT), menu(3)])
        core = Core(ad)
        core.wait_for_turn(1)
        core.act(["skill Onslaught on E2"])
        self.assertEqual(ad.answers[1][2], {"targets": ["E2", "E2", "E2"]})
        # and a different-targets prompt named with one target is left to the agent (its prompt says the form)
        ad2 = Fake([skill_menu(1, "Sweep"), target_prompt(2, "Sweep", PAIR), menu(3)])
        core2 = Core(ad2)
        core2.wait_for_turn(1)
        out = core2.act(["skill Sweep on E2"])
        self.assertEqual(len(ad2.answers), 1)
        self.assertIn("DECISION #2 action_select_skill_target", out)

    def test_step_targets(self):
        self.assertEqual(step_targets("e6"), ["E6"])
        self.assertEqual(step_targets("M5, E6"), ["M5", "E6"])
        self.assertEqual(step_targets("3,4"), [])
        self.assertEqual(step_targets(None), [])
        # I (Griza n5p_s1 L204: 'skill Spirit Master on M1 E9' named no target and left the prompt open)
        self.assertEqual(step_targets("M1 E9"), ["M1", "E9"])
        self.assertEqual(step_targets("m1  e9"), ["M1", "E9"])
        self.assertEqual(step_targets("M5 and E6"), ["M5", "E6"])
        self.assertEqual(step_targets("-11.5,-7"), [])
        self.assertEqual(step_targets("Spirit Master"), [])

    def test_a_pair_by_spaces_goes_in_one_answer(self):
        for step in ("skill Spirit Master on M5 E1", "skill Spirit Master M5 E1"):
            out, ad = self._run(step, "Spirit Master", PAIR)
            self.assertEqual(ad.answers[1][2], {"targets": ["M5", "E1"]}, step)

    def test_a_target_prompt_the_step_left_open_is_not_plan_done(self):
        # the named targets do not answer the prompt (three different ones asked): it stays open, said so
        ad = Fake([skill_menu(1, "Sweep"), target_prompt(2, "Sweep", dict(PAIR, min=3, max=3)), menu(3)])
        core = Core(ad)
        core.wait_for_turn(1)
        out = core.act(["skill Sweep on E1, E2"])
        self.assertEqual(len(ad.answers), 1)
        self.assertNotIn("plan done", out)
        self.assertIn("E1, E2 does not answer it (the target prompt is open: answer it, or cancel)", out)

    def test_not_the_last_step_leaves_it_to_the_next_step(self):
        # review (I's last-step condition): a later step may answer the open prompt itself
        ad = Fake([skill_menu(1, "Sweep"), target_prompt(2, "Sweep", dict(PAIR, min=3, max=3)), menu(3)])
        core = Core(ad)
        core.wait_for_turn(1)
        out = core.act(["skill Sweep on E1, E2", "cancel"])
        self.assertNotIn("does not answer it (the target prompt is open", out)
        self.assertEqual([a[:2] for a in ad.answers][1:], [(2, "4")], out)

    def test_a_cast_prompt_with_no_target_options_is_not_it(self):
        # review (I's "any target option"): the cast's own prompt is open but asks something other than a unit (an
        # item's slot: Equip / Hand, test_s260's shape); the named unit waits for the target prompt after it
        cast = {"code": "1", "label": "cast Call to Arms", "kind": "spell", "card": "Call to Arms"}
        mode = prompt(
            2, "action_select_spell_slot_mode", [{"code": "1", "label": "Equip"}, {"code": "2", "label": "Hand"}]
        )
        ad = Fake([menu(1, opts=[cast, {"code": "2", "label": "end activation", "kind": "end"}]), mode, menu(3)])
        core = Core(ad)
        core.wait_for_turn(1)
        out = core.act(["cast Call to Arms on M1"])
        self.assertNotIn("does not answer it (the target prompt is open", out)
        self.assertIn("DECISION #2 action_select_spell_slot_mode", out)

    def test_a_prompt_that_is_not_the_casts_is_not_it(self):
        # review (I's _cast_open): the next prompt, a multi-target one the step's targets do not fill, is not the
        # skill's own (a granted skill's: lua's action_granted_ap_skill_target)
        granted = target_prompt(2, "Sweep", dict(PAIR, min=3, max=3))
        granted["type"] = "action_granted_ap_skill_target"
        ad = Fake([skill_menu(1, "Sweep"), granted, menu(3)])
        core = Core(ad)
        core.wait_for_turn(1)
        out = core.act(["skill Sweep on E1, E2"])
        self.assertNotIn("does not answer it (the target prompt is open", out)


class TestUselessSkills(unittest.TestCase):
    """Item 8 (review7 c7): a Heal step that would heal nothing is refused with the reason; '!' sends it."""

    def test_a_skill_the_bridge_marks_useless_is_refused(self):
        m = skill_menu(1, "Heal", useful=False, why_not="every ally it can reach is at full health")
        ad = Fake([m, menu(2)])
        core = Core(ad)
        core.wait_for_turn(1)
        out = core.act(["skill Heal M4"])
        self.assertIn("skill Heal would do nothing now: every ally it can reach is at full health", out)
        self.assertEqual(ad.answers, [])
        core.act(["skill Heal M4!"])
        self.assertEqual(ad.answers[0][1], "1")

    def test_a_heal_on_a_full_health_target_is_refused(self):
        m = skill_menu(1, "Heal", full_hp=["M4", "M1"])
        ad = Fake([m, menu(2)])
        core = Core(ad)
        core.wait_for_turn(1)
        out = core.act(["skill Heal on M4"])
        self.assertIn("M4 is at full health: skill Heal would heal nothing there", out)
        self.assertEqual(ad.answers, [])
        core.act(["skill Heal on M2"])
        self.assertEqual(ad.answers[0][1], "1", "a wounded target goes")


class TestBidFacts(unittest.TestCase):
    """Item 2 (review7 d5 items 1, 2): the staging note; the bid prompt's facts come from the bridge's info."""

    def _deploy(self, hand):
        opts = [
            {"code": str(k + 1), "label": f"stage {c}", "kind": "stage", "card": c} for k, (c, _) in enumerate(hand)
        ] + [{"code": str(len(hand) + 1), "label": "done staging", "kind": "answer"}]
        ad = Fake([prompt(1, "deploy_select", opts)])
        ad.view_data = view(me=dict(VIEW["me"], hand=[{"card": c, "type": "unit", "cost": n} for c, n in hand]))
        return Core(ad).wait_for_turn(1)

    def test_staging_the_only_highest_card_says_the_new_highest(self):
        out = self._deploy([("Warfront Commander", 6), ("Armored Revenant", 5), ("Knight", 2)])
        self.assertIn("1=stage Warfront Commander [staging this lowers your highest bid card from 6 to 5]", out)
        self.assertNotIn("Armored Revenant [", out)
        self.assertNotIn("Knight [", out)

    def test_no_note_when_another_card_ties_the_highest(self):
        out = self._deploy([("Warfront Commander", 6), ("Fleshripper", 6)])
        self.assertNotIn("lowers your highest bid card", out)

    def test_the_last_card(self):
        out = self._deploy([("Knight", 2)])
        self.assertIn("[staging this leaves you no bid card (it is your last card)]", out)

    def test_the_bid_prompt_shows_the_bridge_facts(self):
        d = prompt(1, "initiative_bid_challenger", [{"code": "1", "label": "pass", "kind": "pass"}])
        d["info"] = "BID FACTS: your highest bid card: Warfront Commander (6)"
        out = Core(Fake([d])).wait_for_turn(1)
        self.assertIn("INFO: BID FACTS: your highest bid card: Warfront Commander (6)", out)


class TestBothShortAndTheDraw(unittest.TestCase):
    """The owner ruling of 2026-11-20: both decks short at one Refresh, more mastery wins, equal is a draw."""

    def _clock(self, rnd, m, o, first="both"):
        ck = {
            "me": {"deck": 4, "need": 2, "short_round": 9},
            "opp": {"deck": 4, "need": 2, "short_round": 9},
            "first_short": first,
            "margin_rounds": 0,
            "both_short_round": 9,
            "initiative": "player1",
        }
        return view(round=rnd, me=dict(VIEW["me"], mastery=m), opp=dict(VIEW["opp"], mastery=o), clock=ck)

    def test_the_line_states_the_rule_and_both_totals(self):
        ad = Fake([menu(1)])
        ad.view_data = self._clock(7, 21, 30)
        out = Core(ad).wait_for_turn(1)
        self.assertIn(f"BOTH short at the R9 Refresh: {BOTH_SHORT_RULE} (mastery now: you 21, enemy 30)", out)
        self.assertIn("!!! DECK: you and the enemy come up short at the R9 Refresh", out)
        self.assertIn("(you are behind)", out)
        self.assertNotIn("initiative holder", out)

    def test_level_is_a_draw_and_ahead_has_no_alarm(self):
        ad = Fake([menu(1)])
        ad.view_data = self._clock(7, 30, 30)
        # AMENDED S163 (live drive 1, L3): level at a shared short Refresh is a draw as things stand: the clock line
        # says it with both totals, no `!!! DECK` alarm (the owner's rule: the alarm is for a seat the clock is against)
        out = Core(ad).wait_for_turn(1)
        # AMENDED round 16 (review13d H1, the ten-round 20-20 standoff): LEVEL at a shared short Refresh gets the alarm
        # (a draw as things stand, +1 net to be ahead); ahead keeps none
        self.assertIn("!!! DECK:", out)
        self.assertIn("(you are level: a draw as things stand); +1 net needed to be ahead there", out)
        self.assertIn("(mastery now: you 30, enemy 30)", out)
        ad2 = Fake([menu(1)])
        ad2.view_data = self._clock(7, 31, 30)
        self.assertNotIn("!!! DECK:", Core(ad2).wait_for_turn(1))

    def test_since_names_the_round_the_total_dates_from(self):
        # review7: "has stayed at 21 since R10" at R12 when 21 dated from R4; now the first round of the run
        core = Core(Fake([menu(1)]))
        core.mastery_by_round = {3: 10, 4: 21, 5: 21, 6: 21}
        core.adapter.view_data = self._clock(7, 21, 30)
        out = core.wait_for_turn(1)
        self.assertIn("yours has been 21 since the start of R4", out)

    def test_a_draw_is_said_as_a_draw(self):
        over = {"status": "over", "winner": "draw", "reason": "empty_deck", "round": 13, "mastery": {"a": 30}}
        core = Core(Fake([menu(1)]))
        core.seat = "player1"
        self.assertIn("GAME OVER: DRAW (no winner, empty_deck, round 13", core._decision_text(over))
        self.assertEqual(core._seat_result(dict(over))["outcome"], "draw")
        self.assertIn("YOU WON", core._decision_text(dict(over, winner="player1")))
        self.assertEqual(core._seat_result(dict(over, winner="player2"))["outcome"], "loss")
        self.assertEqual(
            result_line(over), "game over: a DRAW (no winner) (reason empty_deck, round 13, mastery {'a': 30})"
        )
        self.assertEqual(
            result_line(dict(over, winner="player2", mastery=None)),
            "game over: player2 won (reason empty_deck, round 13)",
        )


class TestEndAllThroughTheOpponent(unittest.TestCase):
    """Item 4 (review7 c6): two seats, 'end all' waits through the opponent's activations; it stops on what the
    enemy did to the seat, and goes on in the next wait when the opponent takes long."""

    WAIT = {"status": "waiting", "who": "opponent"}

    def _game(self, hurt_after=None):
        state = {"n": 0}

        def on_answer(dec, code, value, ad):
            state["n"] += 1
            if hurt_after and state["n"] == hurt_after:
                v = view()
                v["units"] = [dict(VIEW["units"][0], hp=4), VIEW["units"][1]]
                ad.view_data = v
            return {"delivered": "end activation", "events": [], "next": dict(self.WAIT)}

        only_end = [{"code": "1", "label": "end activation", "kind": "end"}]
        ad = Fake([menu(i, unit=f"M{i}", opts=only_end) for i in (1, 2, 3)], on_answer)
        for d in ad.queue:
            d["round"] = 4
            d["unit_mine"] = True
        core = Core(ad, two_seat=True)
        core.wait_for_turn(1)
        return core, ad

    def test_it_ends_every_unit_across_the_opponents_turns(self):
        core, ad = self._game()
        out = core.act(["end all"])
        self.assertEqual([a[0] for a in ad.answers], [1, 2, 3])
        self.assertEqual(out.count("end all: end activation"), 3)

    def test_it_stops_when_the_enemy_hurt_a_unit_meanwhile(self):
        core, ad = self._game(hurt_after=1)
        out = core.act(["end all"])
        self.assertEqual([a[0] for a in ad.answers], [1])
        self.assertIn("STOPPED in 'end all': the enemy acted against you: M1 took 6 damage", out)
        self.assertIn("DECISION #2", out)

    def test_a_long_opponent_turn_pauses_it_and_the_next_wait_goes_on(self):
        core, ad = self._game()
        later = ad.queue[1:]
        ad.queue = ad.queue[:1]
        out = core.act(["end all"])
        self.assertIn("'end all' is waiting for the enemy's activations", out)
        self.assertEqual(core.end_all_round, 4)
        ad.queue = later
        out = core.wait_for_turn(1)
        self.assertIn("('end all' from your last act goes on)", out)
        self.assertEqual([a[0] for a in ad.answers], [1, 2, 3])
        # still the round's units to come after the opponent: paused again; a decision of the next round ends it
        self.assertEqual(core.end_all_round, 4)
        nxt = dict(menu(4, unit="M1"), round=5, unit_mine=True)
        ad.queue = [nxt]
        out = core.wait_for_turn(1)
        self.assertIsNone(core.end_all_round)
        # S180: the number counts the decisions SHOWN to this seat (the 'end all' answers take none)
        self.assertIn("DECISION #2", out)
        self.assertEqual(len(ad.answers), 3, "a new round's unit is the agent's")
        # and a new act ends a paused one
        core.end_all_round = 5
        core.act(["end"])
        self.assertIsNone(core.end_all_round)


class TestReactionAndView(unittest.TestCase):
    """Items 6, 7: Distract's damage after it, the reaction's outcome after the answer, the AP cap, the card stats."""

    def test_distract_says_the_damage_after_it_and_the_outcome(self):
        d = prompt(1, "distract", [{"code": "1", "label": "distract"}, {"code": "2", "label": "do not distract"}])
        d["stakes"] = {
            "unit": "M1",
            "mine": True,
            "hp": 1,
            "damage": 4,
            "lethal": True,
            "worth": 3,
            "after_reaction": {"name": "Distract", "damage": 1, "lethal": True, "hp": 1},
        }

        def on_answer(dec, code, value, ad):
            v = view()
            v["units"] = [VIEW["units"][1]]
            ad.view_data = v
            return {"delivered": "distract", "events": [], "next": menu(2)}

        ad = Fake([d, menu(2)], on_answer)
        core = Core(ad)
        out = core.wait_for_turn(1)
        self.assertIn("after Distract: 1 damage (a critical graze) on hp 1, still LETHAL", out)
        out = core.act(["distract"])
        self.assertIn("AFTER YOUR distract ANSWER: M1 hp 1 -> defeated (gone from the board)", out)
        d2 = dict(d, stakes=dict(d["stakes"], hp=5, lethal=False, after_reaction={"name": "Distract", "damage": 1}))
        out2 = Core(Fake([d2])).wait_for_turn(1)
        self.assertIn("after Distract: 1 damage (a critical graze) on hp 5, it survives at 4", out2)

    def test_the_ap_cap_is_named_on_the_active_line(self):
        ad = Fake([menu(1)])
        cap = "Draining Presence of E5 (Tragedy of the Wronged; engaged with M1 now): a unit engaged with it ..."
        ad.view_data = view(active={"id": "M1", "ap": 1, "spd": 6, "reach": [], "caps": [cap]})
        out = Core(ad).wait_for_turn(1)
        self.assertIn("| AP CAP: Draining Presence of E5", out)

    def test_rules_gives_a_units_stats(self):
        ad = Fake([menu(1)])
        ad.query_reply["card"] = {
            "name": "Thrice Murdered",
            "type": "unit",
            "cost": 8,
            "rank": "unique",
            "stats": "spd 8 rng 0 def 12 acc 4 pow 5/3 hp 15",
            "text": "[skills: Energy Drain 3, Flying, Phasing]",
        }
        out = Core(ad).rules("Thrice Murdered")
        self.assertEqual(
            out,
            "Thrice Murdered (unit, unique, cost 8) [printed stats: spd 8 rng 0 def 12 acc 4 pow 5/3 hp 15]: [skills: "
            "Energy Drain 3, Flying, Phasing]",
        )


if __name__ == "__main__":
    unittest.main()
