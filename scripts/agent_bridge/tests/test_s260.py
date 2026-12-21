"""S260: the connector's text faults seen in a recorded headless game (Sigrith v Auric, both Hard). The Lua side's
faults are in spec/s260_agent_text_faults_spec.lua.

2. "AFTER YOUR retaliation_offer ANSWER: E5 hp 13 -> 13 (unchanged)" while the retaliation hit for 5: the line was
   read while the opponent's own prompt (its Andravon's Protection) held the damage. Fix round: "not settled" only
   for a hit on the stake unit the answer's events show; a decline, a pass or a miss is "unchanged so far".
5. "ECHO 3 -> 2 (spent 1)" for a 2-echo Call to Arms: the plan's Pray (+1) came first and the line netted the two.
   Fix round: the line waits only for a cast still open AND unpaid (no "[spell] ... casts" line for it yet).
8. a move stopped for leaving a husk's 1" did not show the landing's exposure until resent with '!'.
9. the Divine Retribution prompt said "answer the damage your unit took": the legacy fires on a FULL prevention.

python -m unittest scripts.agent_bridge.tests.test_s260
"""

from __future__ import annotations

import json
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
sys.path.insert(0, str(Path(__file__).resolve().parent))
from core import Core  # noqa: E402
from test_core import VIEW, Fake, menu, prompt  # noqa: E402

WAIT_OPP = {"status": "waiting", "who": "opponent"}


def view(**kw):
    v = json.loads(json.dumps(VIEW))
    v.update(kw)
    return v


def with_echo(n):
    v = view()
    v["me"]["echo"] = n
    return v


def with_e1_hp(hp):
    v = view()
    for u in v["units"]:
        if u["id"] == "E1":
            u["hp"] = hp
    return v


def retaliation(i):
    d = prompt(i, "retaliation_offer", [{"code": "1", "label": "retaliate"}, {"code": "2", "label": "decline"}])
    d["stakes"] = {"unit": "E1", "mine": False, "hp": 6, "damage": 4, "lethal": False}
    return d


HIT = "Red Knight retaliates vs Raider — d20=12 + acc=5 = 17 vs def=14 → hit, damage=5"
MISS = "Red Knight retaliates vs Raider — d20=3 + acc=5 = 8 vs def=14 → miss, damage=0"


def spell_line(card):
    return f"[spell] Red casts {card} (channel) on M1 (Knight)"


class TestFault2AfterLineWhileTheOpponentDecides(unittest.TestCase):
    def act_single(self, step, events, view_data=None):
        def on_answer(dec, code, value, ad):
            return {"delivered": step, "events": list(events), "next": dict(WAIT_OPP)}

        ad = Fake([retaliation(1)], on_answer)
        if view_data is not None:
            ad.view_data = view_data
        c = Core(ad)
        c.wait_for_turn(1)
        return c.act([step])

    def test_a_hit_not_landed_while_the_opponent_decides_is_not_settled(self):
        out = self.act_single("retaliate", [HIT])
        self.assertIn(
            "AFTER YOUR retaliation_offer ANSWER: E1 hp 6 -> 6 (not settled yet: the hit the events below show has "
            "not landed; the opponent answers a prompt first)",
            out,
        )
        self.assertNotIn("(unchanged", out)

    def test_control_a_decline_is_unchanged_so_far(self):
        out = self.act_single("decline", [])
        self.assertIn(
            "AFTER YOUR retaliation_offer ANSWER: E1 hp 6 -> 6 (unchanged so far; the opponent's play goes on)", out
        )
        self.assertNotIn("not settled", out)

    def test_a_decline_is_never_not_settled_even_beside_a_hit_line(self):
        # per-term cover: another attack's hit on E1 in the same reply does not make a decline "not settled"
        out = self.act_single("2", [HIT])
        self.assertIn("E1 hp 6 -> 6 (unchanged so far; the opponent's play goes on)", out)
        self.assertNotIn("not settled", out)

    def test_a_retaliation_that_misses_is_unchanged_so_far(self):
        out = self.act_single("retaliate", [MISS])
        self.assertIn("E1 hp 6 -> 6 (unchanged so far; the opponent's play goes on)", out)
        self.assertNotIn("not settled", out)

    def test_a_hit_on_another_unit_is_not_the_stake_units(self):
        out = self.act_single("retaliate", [HIT.replace("vs Raider", "vs Herald")])
        self.assertIn("E1 hp 6 -> 6 (unchanged so far; the opponent's play goes on)", out)
        self.assertNotIn("not settled", out)

    UNCHANGED = "E1 hp 6 -> 6 (unchanged so far; the opponent's play goes on)"
    NOT_SETTLED = "E1 hp 6 -> 6 (not settled yet"

    def test_review_a_the_same_card_on_another_unit_is_never_claimed(self):
        # E1 and E2 are both Raiders: E1's retaliation misses, a free hit lands 3 on E2 in the same events
        v = view()
        v["units"].append({"id": "E2", "card": "Raider", "mine": False, "hp": 9, "max_hp": 12, "x": 5, "z": 5})
        free = "Red Knight free-hits Raider — d20=15 + acc=5 = 20 vs def=14 → hit, damage=3"
        out = self.act_single("retaliate", [MISS, free], view_data=v)
        self.assertIn(self.UNCHANGED, out)
        self.assertNotIn("not settled", out)

    def test_review_b_a_ward_that_prevented_the_hit_is_not_pending(self):
        out = self.act_single("retaliate", [HIT, "[prevent] Ward of Valcaris prevented 5 of 5 damage to E1 (Raider)"])
        self.assertIn(self.UNCHANGED, out)
        self.assertNotIn("not settled", out)

    def test_control_a_prevention_on_another_unit_leaves_the_hit_pending(self):
        out = self.act_single("retaliate", [HIT, "[prevent] Ward of Valcaris prevented 5 of 5 damage to M1 (Knight)"])
        self.assertIn(self.NOT_SETTLED, out)

    def test_review_b_andravons_protection_after_the_hit_is_not_pending(self):
        hit3 = HIT.replace("damage=5", "damage=3")
        out = self.act_single("retaliate", [hit3, "Andravon's Protection prevented 3 of 3"])
        self.assertIn(self.UNCHANGED, out)
        self.assertNotIn("not settled", out)

    def test_review_b_an_absorb_answered_by_the_opponent_is_not_pending(self):
        line = "[OPP] damage_absorb -> E3 (Truestone Exemplar) absorbs 5 damage for E1 (Raider) (Protection Lv 1)"
        out = self.act_single("retaliate", [HIT, line])
        self.assertIn(self.UNCHANGED, out)
        self.assertNotIn("not settled", out)

    def test_review_b_a_rush_of_salvation_absorb_is_not_pending(self):
        line = "Blue Herald of Salvation absorbs 5 damage for Raider (Rush of Salvation)"
        out = self.act_single("retaliate", [HIT, line])
        self.assertIn(self.UNCHANGED, out)
        self.assertNotIn("not settled", out)

    def test_two_seats_the_fold_reads_the_hp_at_the_next_decision(self):
        class FoldFake(Fake):
            answered = False

            def decision(self, timeout_s=50.0):
                if self.answered:
                    # the opponent's prompt was answered meanwhile: the retaliation's damage has landed
                    self.view_data = with_e1_hp(1)
                return super().decision(timeout_s)

        def on_answer(dec, code, value, ad):
            ad.answered = True
            return {"delivered": "retaliate", "events": [HIT], "next": dict(WAIT_OPP)}

        ad = FoldFake([retaliation(1), menu(2)], on_answer)
        c = Core(ad, two_seat=True)
        c.seat = "player1"
        c.wait_for_turn(1)
        out = c.act(["retaliate"])
        self.assertIn(
            "AFTER YOUR retaliation_offer ANSWER: E1 hp 6 -> 1 (lost 5) (read at your next decision, after the "
            "opponent's play)",
            out,
        )
        self.assertNotIn("6 -> 6", out)

    def test_control_the_answer_settled_at_once_keeps_its_words(self):
        ad = Fake([retaliation(1), menu(2)])
        c = Core(ad)
        c.wait_for_turn(1)
        self.assertIn("E1 hp 6 -> 6 (unchanged)", c.act(["retaliate"]))


class TestFault5EchoBeforeAnOpenCast(unittest.TestCase):
    MENU = [
        {"code": "1", "label": "skill Pray", "kind": "skill", "skill": "Pray"},
        {"code": "2", "label": "cast Call to Arms", "kind": "spell", "card": "Call to Arms"},
        {"code": "3", "label": "cast Hunter's Sense", "kind": "spell", "card": "Hunter's Sense"},
        {"code": "4", "label": "end activation", "kind": "end"},
    ]
    TWO = [{"code": "1", "label": "target M1 (Knight)", "target": "M1"}, {"code": "2", "label": "target M2"}]

    @staticmethod
    def scripted(queue, script, echo):
        """`script`: decision id -> (echo after the answer or None, the answer's events)."""

        def on_answer(dec, code, value, ad):
            e, evs = script.get(dec.get("id") if dec else None, (None, []))
            if e is not None:
                ad.view_data = with_echo(e)
            return {"delivered": code or value, "events": list(evs), "next": ad.queue[0] if ad.queue else {}}

        ad = Fake(queue, on_answer)
        ad.view_data = with_echo(echo)
        c = Core(ad)
        c.wait_for_turn(1)
        return c

    def test_case1_the_cast_open_and_unpaid_waits_after_the_steps_before_it(self):
        mode = prompt(
            3, "action_select_spell_slot_mode", [{"code": "1", "label": "Equip"}, {"code": "2", "label": "Hand"}]
        )
        tgt = prompt(4, "action_select_spell_target", self.TWO)
        draw = prompt(5, "hammerhafts_heritage_draw", [{"code": "1", "label": "draw"}, {"code": "2", "label": "no"}])
        c = self.scripted(
            [menu(1, opts=self.MENU), menu(2, ap=1, opts=self.MENU), mode, tgt, draw],
            {1: (4, []), 4: (2, [spell_line("Call to Arms")])},  # Pray: +1; the cast pays 2 when it resolves
            3,
        )
        out1 = c.act(["skill Pray", "cast Call to Arms"])
        self.assertIn("ECHO 3 -> 4 (gained 1 by the steps before the cast; the cast pays when it resolves)", out1)
        out2 = c.act(["1"])
        self.assertNotIn("ECHO", out2)
        out3 = c.act(["target M1"])
        self.assertIn("ECHO 4 -> 2 (spent 2)", out3)
        self.assertNotIn("3 -> 2", out3)

    def test_d_a_cast_that_pays_before_its_line_is_its_own_spend(self):
        # Griza n5p_s6 #76 / #81: Dilemma of Fate pays before the opponent chooses (rulebook 7.3), so the echo fell
        # by its cost with no "[spell]" line yet; that was worded "by the steps before the cast", then "ECHO 3 -> 3 (net
        # 0 ...)" after the target
        c = self.dilemma(6, 3)
        out1 = c.act(["cast Dilemma of Fate"])
        self.assertIn("ECHO 6 -> 3 (spent 3: Dilemma of Fate)", out1)
        self.assertNotIn("by the steps before the cast", out1)
        self.assertIsNone(c.echo_pending)
        out2 = c.act(["target M1"])
        self.assertNotIn("ECHO", out2)

    # the target prompt as the game side sent it (n5p_s6 out/198.txt: its `about` / `prompt`, the [OPP] choice line)
    OPP_CHOSE = (
        "[OPP] action_select_spell_slot_mode -> chose: heal (you pick one of your units: it recovers 8) (for Dilemma "
        "of Fate)"
    )

    def dilemma(self, echo, after, events=None, about="Dilemma of Fate"):
        opts = [{"code": "1", "label": "cast Dilemma of Fate", "kind": "spell", "card": "Dilemma of Fate"}] + [
            self.MENU[-1]
        ]
        tgt = prompt(2, "action_select_spell_target", self.TWO)
        tgt.update(about=about, prompt=f"{about} -- choose the target", own_activation=True)
        return self.scripted(
            [menu(1, opts=opts), tgt, menu(3, ap=0, opts=opts)],
            {1: (after, [self.OPP_CHOSE] if events is None else events), 2: (after, [spell_line("Dilemma of Fate")])},
            echo,
        )

    def test_d_a_reduced_price_is_the_real_amount(self):
        # review S4: the only spend in the window, at a price other than the printed 3
        out = self.dilemma(6, 4).act(["cast Dilemma of Fate"])
        self.assertIn("ECHO 6 -> 4 (spent 2: Dilemma of Fate)", out)

    def test_d_another_spend_in_the_window_is_not_the_casts(self):
        # review S4: a standing order's swift of the same cost, cast in the window, explains the drop as well
        swift = "[swift] Red casts Rush of Salvation (swift) on M1 (Knight)"
        c = self.dilemma(6, 3, events=[self.OPP_CHOSE, swift])
        out = c.act(["cast Dilemma of Fate"])
        self.assertNotIn("spent 3: Dilemma of Fate", out)
        self.assertIn("by the steps before the cast", out)
        self.assertEqual(c.echo_pending, 3)

    def test_d_a_prompt_of_another_card_is_not_the_casts(self):
        c = self.dilemma(6, 3, about="Somber Surrender")
        out = c.act(["cast Dilemma of Fate"])
        self.assertNotIn("spent 3: Dilemma of Fate", out)

    def test_d_a_step_before_the_cast_could_have_spent(self):
        # review (D's "only activate steps before the cast"): a skill step first may have spent some of the drop
        opts = [self.MENU[0], {"code": "2", "label": "cast Dilemma of Fate", "kind": "spell", "card": "Dilemma of Fate"},
                self.MENU[-1]]  # fmt: skip
        tgt = prompt(3, "action_select_spell_target", self.TWO)
        tgt.update(about="Dilemma of Fate", prompt="Dilemma of Fate -- choose the target", own_activation=True)
        c = self.scripted(
            [menu(1, opts=opts), menu(2, ap=1, opts=opts), tgt, menu(4, ap=0, opts=opts)],
            {1: (5, []), 2: (2, [self.OPP_CHOSE])},
            6,
        )
        out = c.act(["skill Pray", "cast Dilemma of Fate"])
        self.assertNotIn(": Dilemma of Fate)", out)
        self.assertIn("ECHO 6 -> 2 (spent 4 by the steps before the cast", out)

    def test_d_no_drop_is_no_spend(self):
        c = self.dilemma(6, 6)
        out = c.act(["cast Dilemma of Fate"])
        self.assertNotIn("ECHO", out)
        self.assertEqual(c.echo_pending, 6)

    def test_case2_a_cast_resolved_then_a_skills_prompt_open_is_told_at_once(self):
        # the reviewer's repro: the cast resolves at once (5 -> 3), then Pray's target is left open
        stgt = prompt(3, "action_select_skill_target", self.TWO)
        c = self.scripted(
            [menu(1, opts=self.MENU), menu(2, ap=1, opts=self.MENU), stgt, menu(4, ap=0, opts=self.MENU)],
            {1: (3, [spell_line("Call to Arms")])},
            5,
        )
        out1 = c.act(["cast Call to Arms", "skill Pray"])
        self.assertIn("ECHO 5 -> 3 (spent 2)", out1)
        self.assertNotIn("by the steps before the cast", out1)
        out2 = c.act(["target M1"])
        self.assertNotIn("ECHO", out2)

    def test_case3_a_resolver_prompt_after_payment_is_told_at_once(self):
        # Hunter's Sense's re-choose (Spells._hunters_sense_rechoose): a spell prompt raised after the cast paid
        rechoose = prompt(2, "action_select_spell_slot_card_name", self.TWO)
        c = self.scripted(
            [menu(1, opts=self.MENU), rechoose, menu(3, ap=1, opts=self.MENU)],
            {1: (4, [spell_line("Hunter's Sense")])},
            5,
        )
        out1 = c.act(["cast Hunter's Sense"])
        self.assertIn("ECHO 5 -> 4 (spent 1)", out1)
        self.assertNotIn("the cast pays when it resolves", out1)
        out2 = c.act(["1"])
        self.assertNotIn("ECHO", out2)

    def test_case4_no_cast_in_the_plan_says_the_skills_change_only(self):
        stgt = prompt(2, "action_select_skill_target", self.TWO)
        c = self.scripted([menu(1, opts=self.MENU), stgt, menu(3, ap=1, opts=self.MENU)], {1: (4, [])}, 3)
        out1 = c.act(["skill Pray"])
        self.assertIn("ECHO 3 -> 4 (gained 1)", out1)
        self.assertNotIn("by the steps before the cast", out1)
        self.assertIsNone(c.echo_pending)
        out2 = c.act(["target M1"])
        self.assertNotIn("ECHO", out2)
        self.assertIsNone(c.echo_pending)

    def test_case5_two_casts_in_one_plan_the_second_open_and_unpaid(self):
        # the same card twice: the first cast's "[spell]" line came before the second cast step, so it is not the
        # second cast's payment
        slot = prompt(
            3, "action_select_spell_slot_mode", [{"code": "1", "label": "Equip"}, {"code": "2", "label": "Hand"}]
        )
        c = self.scripted(
            [menu(1, opts=self.MENU), menu(2, ap=1, opts=self.MENU), slot, menu(4, ap=0, opts=self.MENU)],
            {1: (4, [spell_line("Call to Arms")]), 3: (2, [spell_line("Call to Arms")])},
            6,
        )
        out1 = c.act(["cast Call to Arms", "cast Call to Arms"])
        self.assertIn("ECHO 6 -> 4 (spent 2 by the steps before the cast; the cast pays when it resolves)", out1)
        out2 = c.act(["1"])
        self.assertIn("ECHO 4 -> 2 (spent 2)", out2)
        self.assertNotIn("6 -> 2", out2)

    def test_case5c_a_cast_left_open_pays_in_the_next_plan_which_opens_another(self):
        slot1 = prompt(
            2, "action_select_spell_slot_mode", [{"code": "1", "label": "Equip"}, {"code": "2", "label": "Hand"}]
        )
        slot2 = prompt(4, "action_select_spell_slot_card_name", self.TWO)
        c = self.scripted(
            [menu(1, opts=self.MENU), slot1, menu(3, ap=1, opts=self.MENU), slot2, menu(5, ap=0, opts=self.MENU)],
            {2: (4, [spell_line("Call to Arms")]), 4: (3, [spell_line("Hunter's Sense")])},
            6,
        )
        out1 = c.act(["cast Call to Arms"])
        self.assertNotIn("ECHO", out1)
        out2 = c.act(["1", "cast Hunter's Sense"])
        self.assertIn("ECHO 6 -> 4 (spent 2 by the steps before the cast; the cast pays when it resolves)", out2)
        out3 = c.act(["1"])
        self.assertIn("ECHO 4 -> 3 (spent 1)", out3)
        self.assertNotIn("6 -> 3", out3)

    def test_case5b_two_casts_both_paid_the_second_resolver_prompt_open(self):
        rechoose = prompt(3, "action_select_spell_slot_card_name", self.TWO)
        c = self.scripted(
            [menu(1, opts=self.MENU), menu(2, ap=1, opts=self.MENU), rechoose, menu(4, ap=0, opts=self.MENU)],
            {1: (4, [spell_line("Call to Arms")]), 2: (3, [spell_line("Hunter's Sense")])},
            6,
        )
        out1 = c.act(["cast Call to Arms", "cast Hunter's Sense"])
        self.assertIn("ECHO 6 -> 3 (spent 3)", out1)
        self.assertNotIn("the cast pays when it resolves", out1)
        out2 = c.act(["1"])
        self.assertNotIn("ECHO", out2)

    def test_a_cancelled_cast_never_pays_a_later_skills_prompt_is_not_it(self):
        slot = prompt(
            2, "action_select_spell_slot_mode", [{"code": "1", "label": "Equip"}, {"code": "2", "label": "cancel"}]
        )
        stgt = prompt(4, "action_select_skill_target", self.TWO)
        c = self.scripted(
            [menu(1, opts=self.MENU), slot, menu(3, opts=self.MENU), stgt, menu(5, ap=0, opts=self.MENU)],
            {3: (4, [])},  # Pray: +1
            3,
        )
        out1 = c.act(["cast Call to Arms", "cancel", "skill Pray"])
        self.assertIn("ECHO 3 -> 4 (gained 1)", out1)
        self.assertNotIn("by the steps before the cast", out1)
        self.assertIsNone(c.echo_pending)

    def test_review_2_the_other_seats_cast_of_the_same_card_is_not_this_casts_payment(self):
        mode = prompt(
            2, "action_select_spell_slot_mode", [{"code": "1", "label": "Equip"}, {"code": "2", "label": "Hand"}]
        )
        enemy = "[swift] Blue casts Call to Arms on E1 (Raider)"
        c = self.scripted(
            [menu(1, opts=self.MENU), mode, menu(3, ap=1, opts=self.MENU)],
            {1: (None, [enemy]), 2: (3, [spell_line("Call to Arms")])},
            5,
        )
        out1 = c.act(["cast Call to Arms"])
        self.assertNotIn("ECHO", out1)
        self.assertEqual(c.echo_pending, 5)
        out2 = c.act(["1"])
        self.assertIn("ECHO 5 -> 3 (spent 2)", out2)

    def test_review_2_the_seat_word_as_both_seats_read_it(self):
        # player2's own line is "Blue"; "Red" is the other seat's, "(enemy)" never counts, "(you)" always does
        mode = prompt(
            2, "action_select_spell_slot_mode", [{"code": "1", "label": "Equip"}, {"code": "2", "label": "Hand"}]
        )
        mode["seat"] = "player2"
        lines = ["[spell] Red casts Call to Arms (channel)", "[swift] Blue (enemy) casts Call to Arms on M1 (Knight)"]
        c = self.scripted([menu(1, opts=self.MENU) | {"seat": "player2"}, mode], {1: (None, lines)}, 5)
        c.act(["cast Call to Arms"])
        self.assertEqual(c.echo_pending, 5)
        self.assertEqual(c.cast_unpaid, "call to arms")
        self.assertEqual(
            c._unpaid_cast(("call to arms", 0, True), ["[spell] Blue casts Call to Arms (channel)"]), (None, True)
        )
        self.assertEqual(
            c._unpaid_cast(("call to arms", 0, True), ["[spell] Red (you) casts Call to Arms"]), (None, True)
        )

    def test_review_3_a_cast_whose_line_never_came_is_told_when_its_prompts_close(self):
        # no "[spell]" line at all: once the prompt chain closes the echo line is said, and nothing is left marked
        # open for a later plan (a skill's own prompt then is not taken for the cast's)
        rechoose = prompt(2, "action_select_spell_slot_card_name", self.TWO)
        stgt = prompt(4, "action_select_skill_target", self.TWO)
        c = self.scripted(
            [menu(1, opts=self.MENU), rechoose, menu(3, ap=1, opts=self.MENU), stgt, menu(5, ap=0, opts=self.MENU)],
            {2: (4, []), 3: (5, [])},  # the echo read as spent once the chain closed; no cast line ever
            6,
        )
        out1 = c.act(["cast Hunter's Sense"])
        self.assertNotIn("ECHO", out1)
        out2 = c.act(["1"])
        self.assertIn("ECHO 6 -> 4 (spent 2)", out2)
        self.assertIsNone(c.cast_unpaid)
        out3 = c.act(["skill Pray"])
        self.assertIn("ECHO 4 -> 5 (gained 1)", out3)
        self.assertNotIn("by the steps before the cast", out3)


class TestFault8HuskStopCarriesTheLandingFacts(unittest.TestCase):
    WARN = 'M1 leaves husk_6\'s 1" (0.5" -> 2.3"): it no longer denies or claims it from there'
    EXPO = {"text": "EXPOSURE M1 at (1,2): rest of this round: E1 melee x1 = 1 attack, mean 3.0 dmg on hp 10"}

    def core_at(self, **replies):
        ad = Fake([menu(1), menu(99)])
        ad.query_reply.update(replies)
        c = Core(ad)
        c.wait_for_turn(1)
        return c, ad

    def test_a_typed_move_stop_shows_the_exposure_there(self):
        c, ad = self.core_at(check_move={"valid": True, "warning": self.WARN, "exposure": self.EXPO, "exposed": ["E1"]})
        out = c.act(["move 1,2"])
        self.assertIn("STOPPED at step 1", out)
        self.assertIn("leaves husk_6's 1\"", out)
        self.assertIn("AT THE LANDING: exposed there to: E1; M1 at (1,2): rest of this round: E1 melee x1", out)
        self.assertEqual(ad.answers, [])

    def test_a_move_toward_stop_shows_it_too(self):
        c, ad = self.core_at(toward={"x": 1.0, "z": 2.0, "moved": 4.0, "warning": self.WARN, "exposure": self.EXPO})
        out = c.act(["move toward E1"])
        self.assertIn("leaves husk_6's 1\"", out)
        self.assertIn("AT THE LANDING: M1 at (1,2): rest of this round", out)
        self.assertEqual(ad.answers, [])

    def test_control_no_landing_facts_no_tail(self):
        c, _ = self.core_at(check_move={"valid": True, "warning": self.WARN})
        self.assertNotIn("AT THE LANDING", c.act(["move 1,2"]))


class TestFault9DivineRetributionWords(unittest.TestCase):
    def test_the_prompt_says_the_damage_was_fully_prevented(self):
        c = Core(Fake([]))
        d = prompt(1, "divine_retribution", [{"code": "1", "label": "retribution"}, {"code": "2", "label": "decline"}])
        text = c._decision_text(d)
        self.assertIn("you fully prevented an enemy attack's damage: your unit may attack that enemy", text)
        self.assertNotIn("the damage your unit took", text)


if __name__ == "__main__":
    unittest.main()
