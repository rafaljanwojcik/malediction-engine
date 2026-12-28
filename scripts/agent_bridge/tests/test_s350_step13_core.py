"""S350 step 13 (planeval13, games 000-023): the connector faults in core.py and threats.py (TRIAGE13.md, group
PYTHON). Each fixture is shaped like the recorded moment (scripts/cache/planeval13/games/<game>/agent_trail_*.jsonl):

- M16 (007 p2): a granted Stride 'move toward husk_2' that ended farther (NO CLOSER) was sent and spent the grant.
- M17 (020 p1): 'activate M4', 'decline', 'charge E7': the pre-activation check read only the step after 'activate'.
- M18 (003 p2): 'end all' activated a unit whose activation start milled 2 (Mind Drain) with no stop.
- M20 (000 p1): a typed point checked with no hazard was sent as a neighbouring option the menu flagged Hazardous 3.
- M24 (009 p1, 020 p1): 'skill Spell Recall Twin Flames' / 'skill Necromancy Umberland Shade' refused beside a row
  labelled with another pick.
- M29 (013 p1): the Everkeep help said 'always' passes every one; the GUARD held it for the bearer (a carrier).
- M30 (000 p2): 'cast Jonrus Mastercraft' refused against "Jonru's Mastercraft" in the hand.
- M31 (000 p2): "STOPPED before step 2: the decision is the opponent's now" with no word on what.
- M34 (018 p1): the ECHO line's "+2 not itemised" for a Catalyst cut.
- M36 (021 p2, 021 p1, 023 p2): the AFTER-YOUR-ANSWER split counted a [damage]-line hit twice, said rolled for dealt,
  and folded a later defeat into a persist answer.
- M39 (002 p2): Relentless Surge vs Regeneration woke the seat at every activation: a standing order for the order.
- M40 (011 p1, 020 p2): "offered no bearer" when the item step was skipped for echo.
- M44 (014 p2): the carrier-hit note counted the carrier's own Fang of the Damned cost.
- M47 (001 p1): the TTS panel's "[Knockback] ... panel caps at 5\"" chat line reached the seat's events.
- M54 (016 p2, 019 p1): the plan-step echo of a jinx_discard answer named both Jinx and Feverish Study.
- M59 (001 p2): the 'end all' help header "(once a game)" read as a once-a-game command.
- M1 (017 p1, C1): Essence Burst never counted as damage with no roll.
- CT9 (all six community lists): the box deck's guide lines on cards the played list lacks.

    python -m unittest test_s350_step13_core      (from scripts/agent_bridge/tests)
"""

from __future__ import annotations

import re
import sys
import unittest
from pathlib import Path
from unittest import mock

HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(Path(__file__).resolve().parent))
import core as C  # noqa: E402
import threats as T  # noqa: E402
from core import PROMPT_HELP, Core, Orders  # noqa: E402
from test_core import VIEW, Fake, menu, prompt  # noqa: E402


def core_at(dec, view=None, **replies):
    ad = Fake([dec, menu(99)])
    if view is not None:
        ad.view_data = view
    ad.query_reply.update(replies)
    c = Core(ad)
    c.wait_for_turn(1)
    return c, ad


# ------------------------------------------------------------------------------------------------------------ M16


class TestM16NoCloserStops(unittest.TestCase):
    TOWARD = {"x": 8.8, "z": 4.6, "moved": 2.9, "closer": False, "goal_now": 11.7, "goal_after": 14.0, "left": 11.8}

    def granted(self):
        # trail 007 p2 #86: Liastrum Stride's granted move of M5
        return prompt(1, "action_granted_move", [{"code": "1", "label": "cancel", "kind": "cancel"}]) | {"unit": "M1"}

    def test_a_granted_move_toward_that_ends_farther_is_not_sent(self):
        c, ad = core_at(self.granted(), toward=self.TOWARD)
        out = c.act(["move toward husk_2"])
        self.assertEqual(ad.answers, [])
        self.assertIn("it ends no nearer husk_2", out)
        self.assertIn('14" from it there, 11.7" now', out)
        self.assertIn("keeps this move", out)

    def test_bang_after_the_stop_sends_it(self):
        c, ad = core_at(self.granted(), toward=self.TOWARD)
        c.act(["move toward husk_2"])
        c.act(["move toward husk_2!"])
        self.assertEqual(len(ad.answers), 1)

    def test_review_13_a_toward_all_stop_is_a_shown_stop_for_its_legs(self):
        q = dict(self.TOWARD, legs=[{"x": 8.8, "z": 4.6}, {"x": 8.8, "z": 8}])
        c, ad = core_at(self.granted(), toward=q)
        out = c.act(["move toward husk_2 all"])
        self.assertIn("it ends no nearer husk_2", out)
        self.assertIn(0, c.legs_shown.get((c.round_now, "M1", "husk_2"), {}))

    def test_control_a_nearer_landing_goes(self):
        c, ad = core_at(self.granted(), toward=dict(self.TOWARD, closer=True, goal_after=9.0))
        c.act(["move toward husk_2"])
        self.assertEqual(len(ad.answers), 1)

    def test_control_a_landing_in_claim_range_goes(self):
        c, ad = core_at(self.granted(), toward=dict(self.TOWARD, claim_rim=0.5))
        c.act(["move toward husk_2"])
        self.assertEqual(len(ad.answers), 1)


# ------------------------------------------------------------------------------------------------------------ M17


class TestM17AnswerStepsBeforeTheFirstAction(unittest.TestCase):
    def pick(self):
        return prompt(1, "action_select_unit", [{"code": "1", "label": "activate M4", "unit": "M4"}])

    REACH = {"reach": [{"id": "E7", "now": False, "charge": False, "charge_why": "no line of sight (Starcast Halls)"}]}

    def test_a_decline_between_activate_and_the_charge_is_skipped_by_the_check(self):
        c, ad = core_at(self.pick(), reach=self.REACH)
        out = c.act(["activate M4", "decline", "charge E7"])
        self.assertEqual(ad.answers, [], "M4 was activated")
        self.assertIn("step 3 'charge E7' would be refused: no line of sight (Starcast Halls)", out)

    def test_review_13_a_pick_that_gives_an_ability_judges_nothing_before(self):
        # Soul Tethering's picks may give M4 the ability its charge needs (Flying): nothing is pre-refused
        c, ad = core_at(self.pick(), reach=self.REACH)
        c.act(["activate M4", "Umberland Shade", "M6 (Stitched Corpse)", "Flying", "charge E7"])
        self.assertEqual(ad.answers[0][:2], (1, "1"))

    def test_control_a_legal_charge_activates(self):
        reach = {"reach": [{"id": "E7", "charge": True}]}
        c, ad = core_at(self.pick(), reach=reach)
        c.act(["activate M4", "decline", "charge E7"])
        self.assertEqual(ad.answers[0][:2], (1, "1"))

    def test_bang_sends_it(self):
        c, ad = core_at(self.pick(), reach=self.REACH)
        c.act(["activate M4!", "decline", "charge E7"])
        self.assertEqual(ad.answers[0][:2], (1, "1"))


# ------------------------------------------------------------------------------------------------------------ M18


MILL = "activating it mills your top 2 (Mind Drain of E5 2; a spell milled costs that many echo)"


class TestM18EndAllStartCost(unittest.TestCase):
    def test_start_cost_reads_the_rows_facts(self):
        self.assertIn("mills your top 2", Core._start_cost({"text": MILL}))
        self.assertIn(
            "Hazardous 3", Core._start_cost({"on_activation": "on activation: Hazardous 3 (hp 7 -> 4)"}) or ""
        )
        self.assertIsNone(Core._start_cost({"on_activation": "on activation: Regeneration +3 (hp 7 -> 10)"}))
        self.assertIsNone(Core._start_cost({"text": "activating it ends its Persist this round"}))

    def units(self, costly_first=True):
        a = {"code": "1", "label": "activate M6 (Tarok Beast)", "unit": "M6", "text": MILL}
        b = {"code": "2", "label": "activate M4 (Cabra Mauler)", "unit": "M4"}
        return prompt(1, "action_select_unit", [a, b] if costly_first else [b, a])

    def test_review_7_the_activation_order_is_kept(self):
        # the first unit (with the cost) is not passed over for the second: a plain 'end all' stops before it
        c = Core(Fake([]))
        with mock.patch.object(Core, "_deliver") as dv:
            _d, stop = c._end_all_run(self.units(), [], force=False)
        dv.assert_not_called()
        self.assertIn("before activating M6", stop)

    def test_control_a_costless_first_unit_goes(self):
        c = Core(Fake([]))
        log: list = []
        with mock.patch.object(
            Core, "_deliver", side_effect=[{"delivered": "activate M4", "next": {"status": "waiting"}}]
        ):
            _d, stop = c._end_all_run(self.units(costly_first=False), log, force=False)
        self.assertIsNone(stop)
        self.assertEqual(log, ["end all: activate M4"])

    def test_a_net_heal_is_no_cost(self):
        self.assertIsNone(Core._start_cost({"on_activation": "on activation: Decaying 2, Regeneration +3 (hp 7 -> 8)"}))

    def test_only_a_costly_unit_left_stops_a_plain_end_all(self):
        c = Core(Fake([]))
        d = prompt(
            1, "action_select_unit", [{"code": "1", "label": "activate M6 (Tarok Beast)", "unit": "M6", "text": MILL}]
        )
        with mock.patch.object(Core, "_deliver") as dv:
            _d, stop = c._end_all_run(d, [], force=False)
        dv.assert_not_called()
        self.assertIn("STOPPED in 'end all' before activating M6: activating it mills your top 2", stop)
        self.assertIn("'end all!' activates and ends it anyway", stop)

    def test_bang_activates_it_and_says_the_cost(self):
        c = Core(Fake([]))
        d = prompt(
            1, "action_select_unit", [{"code": "1", "label": "activate M6 (Tarok Beast)", "unit": "M6", "text": MILL}]
        )
        log: list = []
        with mock.patch.object(
            Core, "_deliver", return_value={"delivered": "activate M6", "next": {"status": "waiting"}}
        ):
            _d, stop = c._end_all_run(d, log, force=True)
        self.assertIsNone(stop)
        self.assertIn("end all!: activating M6: activating it mills your top 2", log[0])


# ------------------------------------------------------------------------------------------------------------ M20


class TestM20ThePointSentIsThePointChecked(unittest.TestCase):
    # game 000 p1, leg 3: checked at (-4.8705,5.4922) with no hazard; option 4 at (-4.765,5.548) flagged Hazardous 3
    OPTS = [
        {"code": "4", "label": "move", "kind": "move", "x": -4.765, "z": 5.548, "hazard": 3},
        {"code": "9", "label": "end activation", "kind": "end"},
    ]

    def test_a_neighbouring_option_is_not_sent_for_the_checked_point(self):
        c, ad = core_at(menu(1, opts=self.OPTS), check_move={"valid": True})
        c.act(["move -4.8705,5.4922"])
        self.assertEqual(ad.answers[0][1], None)
        self.assertEqual(ad.answers[0][2], {"action": "move", "destination": [-4.8705, 1.1, 5.4922]})

    def test_review_10_a_rerouted_point_near_an_option_is_sent_as_judged(self):
        # the move check's detour (a point the check judged) 0.03" from option 4 is not swapped for option 4
        c, ad = core_at(menu(1, opts=self.OPTS), check_move={"valid": True})
        with mock.patch.object(Core, "_hazard_check", lambda self, *a, **k: (-4.79, 5.53)):
            c.act(["move -3,3"])
        self.assertEqual(ad.answers[0][2], {"action": "move", "destination": [-4.79, 1.1, 5.53]})

    def test_control_the_menu_point_itself_goes_by_its_code(self):
        c, ad = core_at(menu(1, opts=self.OPTS), check_move={"valid": True})
        c.act(["move -4.8,5.5"])  # the menu's own point as printed (to a tenth): snapped and checked there
        self.assertEqual(ad.answers[0][1], "4")
        self.assertEqual([q[1]["target"] for q in ad.queries if q[0] == "check_move"], [[-4.765, 5.548]])


# ------------------------------------------------------------------------------------------------------------ M24


class TestM24SkillWithAPick(unittest.TestCase):
    RECALL = (
        "skill Spell Recall Liastrum Discharge (one of 4 spells it can recall now: Liastrum Discharge, Liastrum Stride, "
        "Telekinesis, Twin Flames; its next prompt asks which)"
    )

    def recall_menu(self):
        return menu(
            1,
            opts=[
                {"code": "7", "label": self.RECALL, "kind": "skill", "skill": "Spell Recall"},
                {"code": "8", "label": "end activation", "kind": "end"},
            ],
        )

    def picker(self, n):
        return {
            "status": "decision",
            "id": n,
            "type": "action_select_skill_discard_spell",
            "unit": "M1",
            "options": [
                {"code": "1", "label": "recall Liastrum Discharge"},
                {"code": "2", "label": "recall Twin Flames (from your discard; basic; its targets are asked next)"},
                {"code": "3", "label": "cancel", "kind": "cancel"},
            ],
        }

    def test_a_listed_pick_sends_the_row_and_answers_the_picker(self):
        ad = Fake([self.recall_menu(), self.picker(2), menu(3)])
        c = Core(ad)
        c.wait_for_turn(1)
        out = c.act(["skill Spell Recall Twin Flames"])
        self.assertEqual([a[:2] for a in ad.answers], [(1, "7"), (2, "2")], out)

    def test_review_9_a_pick_and_a_target(self):
        tp = {"status": "decision", "id": 3, "type": "action_select_spell_target", "unit": "M1",
              "options": [{"code": "1", "label": "target E1 (Knight)", "target": "E1"},
                          {"code": "2", "label": "target E2 (Raider)", "target": "E2"}]}  # fmt: skip
        ad = Fake([self.recall_menu(), self.picker(2), tp, menu(4)])
        c = Core(ad)
        c.wait_for_turn(1)
        c.act(["skill Spell Recall Twin Flames on E2"])
        self.assertEqual([a[:2] for a in ad.answers], [(1, "7"), (2, "2"), (3, "2")])

    def test_a_pick_off_the_rows_list_is_refused_with_the_list(self):
        c, ad = core_at(self.recall_menu())
        out = c.act(["skill Spell Recall Unmake"])
        self.assertEqual(ad.answers, [])
        self.assertIn(
            "'unmake' is not among what skill Spell Recall can take now (Liastrum Discharge, Liastrum Stride, "
            "Telekinesis, Twin Flames): nothing was sent",
            out,
        )

    def test_necromancy_another_pick_than_the_label_names(self):
        # trail 020 p1 l123 / l124
        m = menu(
            1,
            opts=[
                {"code": "6", "label": "skill Necromancy Disgraced Kinship", "kind": "skill", "skill": "Necromancy"},
                {"code": "7", "label": "end activation", "kind": "end"},
            ],
        )
        pk = {
            "status": "decision",
            "id": 2,
            "type": "action_select_skill_necromancy",
            "unit": "M1",
            "options": [
                {"code": "1", "label": "raise Disgraced Kinship"},
                {"code": "2", "label": "raise Stitched Corpse"},
                {"code": "3", "label": "raise Umberland Shade"},
                {"code": "4", "label": "cancel", "kind": "cancel"},
            ],
        }
        ad = Fake([m, pk, menu(3)])
        c = Core(ad)
        c.wait_for_turn(1)
        c.act(["skill Necromancy Umberland Shade"])
        self.assertEqual([a[:2] for a in ad.answers], [(1, "6"), (2, "3")])

    def test_a_pick_the_picker_lacks_stops_there(self):
        pk = self.picker(2)
        pk["options"] = [pk["options"][0], pk["options"][2]]
        ad = Fake([menu(1, opts=[{"code": "7", "label": "skill Spell Recall Liastrum Discharge", "kind": "skill",
                                   "skill": "Spell Recall"}]), pk, menu(3)])  # fmt: skip
        c = Core(ad)
        c.wait_for_turn(1)
        out = c.act(["skill Spell Recall Twin Flames"])
        self.assertEqual([a[:2] for a in ad.answers], [(1, "7")])
        self.assertIn("'twin flames' is not among what Spell Recall offers (the pick is open", out)

    def test_a_next_step_naming_the_pick_answers_it_itself(self):
        ad = Fake([self.recall_menu(), self.picker(2), menu(3)])
        c = Core(ad)
        c.wait_for_turn(1)
        out = c.act(["skill Spell Recall Twin Flames", "recall Twin Flames"])
        self.assertEqual([a[:2] for a in ad.answers], [(1, "7"), (2, "2")])
        self.assertIn("step 2 'recall Twin Flames'", out)
        self.assertNotIn("NOT CARRIED OUT", out)


# ------------------------------------------------------------------------------------------------- M29, M54, M59


class TestWordings(unittest.TestCase):
    def test_m29_everkeep_names_the_bang_form(self):
        h = PROMPT_HELP["everkeep_reliquary"]
        self.assertIn("'orders decline everkeep_reliquary always!' passes every one", h)
        self.assertIn("the GUARD still wakes you, as the bearer is a relic carrier", h)

    def test_m29_the_bang_order_answers_it(self):
        o = Orders()
        o.set("decline everkeep_reliquary always!")
        self.assertIn("prompt:everkeep_reliquary", o.bang)

    def test_m54_the_step_echo_names_the_one_that_raised_it(self):
        d = {"type": "jinx_discard", "feverish": True, "prompt": "discard a card"}
        said = Core._asked(d)
        self.assertIn("Feverish Study (your Legacy, the refresh)", said)
        self.assertNotIn("Jinx (an enemy unit", said)
        d2 = {"type": "jinx_discard", "info": "Jinx: E3 was defeated"}
        self.assertIn("Jinx (an enemy unit with Jinx was defeated)", Core._asked(d2))
        self.assertNotIn("Feverish", Core._asked(d2))

    def test_m54_control_no_flag_keeps_the_general_text(self):
        self.assertIn("or your Legacy's Feverish Study", Core._asked({"type": "jinx_discard"}))

    def test_m59_the_help_header(self):
        c = Core(Fake([]))
        with mock.patch.object(Core, "_end_all_run", return_value=({"status": "waiting"}, "STOPPED in 'end all': x")):
            _d, stop = c._end_all({"status": "decision", "round": 2}, [])
        self.assertIn("'END ALL' (this help is shown once a game): ", stop)
        self.assertNotIn("'END ALL' (once a game)", stop)


# ------------------------------------------------------------------------------------------------------------ M30


class TestM30Apostrophes(unittest.TestCase):
    def view(self):
        v = dict(VIEW)
        v["me"] = dict(VIEW["me"], hand=[{"card": "Jonru's Mastercraft", "type": "channel", "cost": 3}])
        return v

    def test_pre_activate_finds_the_card_without_its_apostrophe(self):
        pick = prompt(1, "action_select_unit", [{"code": "1", "label": "activate M5", "unit": "M5"}])
        c, ad = core_at(pick, view=self.view())
        c.hand_now = self.view()["me"]["hand"]
        self.assertIsNone(c._pre_activate(["activate M5", "cast Jonrus Mastercraft on M1"], 0, "M5"))

    def test_control_a_card_not_in_hand_is_still_refused(self):
        c, _ad = core_at(menu(1), view=self.view())
        c.hand_now = self.view()["me"]["hand"]
        self.assertIn("is not in your hand", c._pre_activate(["activate M5", "cast Twin Flames"], 0, "M5"))

    def test_the_menu_matcher_finds_it_too(self):
        opts = [
            {"code": "3", "label": "cast Jonru's Mastercraft", "kind": "spell", "card": "Jonru's Mastercraft"},
            {"code": "4", "label": "end activation", "kind": "end"},
        ]
        c, ad = core_at(menu(1, opts=opts))
        c.act(["cast Jonrus Mastercraft"])
        self.assertEqual(ad.answers[0][:2], (1, "3"))


# ------------------------------------------------------------------------------------------------------------ M31


class TestM31TheOpponentDecides(unittest.TestCase):
    def test_after_an_activate_the_stop_says_it_is_an_answer_inside_the_activation(self):
        pick = prompt(1, "action_select_unit", [{"code": "1", "label": "activate M5", "unit": "M5"}])
        ad = Fake([pick])
        ad.on_answer = lambda dec, code, value, fake: {"delivered": "activate M5", "events": [],
                                                       "next": {"status": "waiting", "who": "opponent"}}  # fmt: skip
        c = Core(ad, two_seat=True)
        c.wait_for_turn(1)
        # (000 p2 #76: the act did not wait through the window: the stop was made with the opponent deciding)
        with mock.patch.object(Core, "_next_is_mine", lambda self, *a, **k: False):
            out = c.act(["activate M5", "move 1,1"])
        self.assertIn("the decision is the opponent's now (at the start of M5's activation: the enemy answers", out)
        self.assertIn("what it is asked is hidden; M5 stays active", out)


# ------------------------------------------------------------------------------------------------------------ M34


class TestM34CatalystItemised(unittest.TestCase):
    def test_a_catalyst_cut_is_named_in_the_echo_items(self):
        c = Core(Fake([]))
        c.seat = "player1"
        c.units_now = {"M3": {"id": "M3", "card": "Liastrum Accumulator", "mine": True}}
        evs = [
            "[spell] Red casts Twin Flames (channel) on E1",
            "[Catalyst] Liastrum Accumulator is exhausted to reduce a spell's cost by 2.",
        ]
        with mock.patch.object(C, "card_cost", lambda name: 2):
            items = c._echo_items(9, 9, evs)
        self.assertIn("-2 Twin Flames", items)
        self.assertIn("+2 Catalyst (Liastrum Accumulator exhausted)", items)
        self.assertNotIn("not itemised", items)

    def test_a_syphon_discard_is_named(self):
        c = Core(Fake([]))
        c.seat = "player1"
        evs = [
            "[spell] Red casts Twin Flames (channel) on E1",
            "[Syphon] Red (you) discards Warana to reduce Twin Flames's cost by 1.",
        ]
        with mock.patch.object(C, "card_cost", lambda name: 2):
            items = c._echo_items(5, 4, evs + ["Red gains 0 echo"])
        self.assertIsNone(items)  # a plain spend of 1 is "spent 1", as before
        with mock.patch.object(C, "card_cost", lambda name: 1):
            items = c._echo_items(5, 5, evs)
        self.assertIn("+1 Syphon (Warana discarded for Twin Flames)", items)

    def test_control_the_enemys_catalyst_is_not_counted(self):
        c = Core(Fake([]))
        c.seat = "player1"
        c.units_now = {"E3": {"id": "E3", "card": "Liastrum Accumulator", "mine": False}}
        evs = [
            "[spell] Red casts Twin Flames (channel) on E1",
            "[Catalyst] Liastrum Accumulator is exhausted to reduce a spell's cost by 2.",
        ]
        with mock.patch.object(C, "card_cost", lambda name: 2):
            items = c._echo_items(9, 9, evs)
        self.assertIn("+2 not itemised", items)


# ------------------------------------------------------------------------------------------------------------ M36


class TestM36AfterSplit(unittest.TestCase):
    def core(self, card="Stitched Corpse", skills=""):
        c = Core(Fake([]))
        c.units_now = {"M4": {"id": "M4", "card": card, "mine": True, "skills": skills}}
        return c

    def test_c8_the_answered_hit_as_a_damage_line_is_not_counted_twice(self):
        # trail 021 p2 l67: M4 hp 15 -> 14, the answered hit 1 arrives as Trial of Stone's damage line
        c = self.core()
        evs = ["[damage] M4 (Stitched Corpse) lost 1 health to Trial of Stone's attack by E3"]
        out = c._after_split("distract", "M4", 15, 14, evs, {"damage": 1}, declined=True)
        self.assertEqual(out, "")

    def test_c8_death_throes(self):
        c = self.core()
        evs = ["[damage] M4 (Stitched Corpse) lost 4 health to Death Throes of E2 (Cursehost Boar)"]
        self.assertEqual(c._after_split("distract", "M4", 14, 10, evs, {"damage": 4}, declined=True), "")

    def test_control_a_later_damage_line_beside_the_answered_hit_stays(self):
        c = self.core()
        evs = ["[damage] M4 (Stitched Corpse) lost 3 health to a spell (Twin Flames)"]
        out = c._after_split("distract", "M4", 15, 11, evs, {"damage": 1}, declined=True)
        self.assertIn("3 to a spell (Twin Flames)", out)

    def test_c8_a_later_attack_says_what_landed(self):
        # trail 021 p1 l67: Resistance 1; the bridge's "suffered" line gives the figure
        c = self.core()
        evs = [
            "E5 (Deadeye Archer) vs Stitched Corpse — d20=15 → hit, rolled damage 3; Resistance 1 applies",
            "[damage] M4 (Stitched Corpse) suffered 2 from the attack (rolled 3; it has Resistance 1)",
        ]
        out = c._after_split("swift_reaction", "M4", 6, 4, evs, {"pre_damage": True})
        self.assertIn("2 from a later attack (a hit; rolled 3, 2 after its reductions)", out)

    def test_review_1_a_separate_later_hit_under_a_reduction_stays(self):
        # M4 Resistance 1, hp 10 -> 7: the answered hit 2 landed as 1 (the bridge's "suffered" line), then Twin Flames 2
        c = self.core(card="Brighthold Custodian", skills="Resistance 1")
        evs = [
            "[damage] M4 (Brighthold Custodian) suffered 1 from the attack (rolled 2; it has Resistance 1)",
            "[damage] M4 (Brighthold Custodian) lost 2 health to Twin Flames (E3)",
        ]
        self.assertIn(
            "2 to Twin Flames (E3)", c._after_split("distract", "M4", 10, 7, evs, {"damage": 2}, declined=True)
        )
        self.assertIn(
            "2 to Twin Flames (E3)",
            c._after_split("swift_reaction", "M4", 10, 7, evs, {"damage": 2, "pre_damage": True}),
        )

    def test_review_1_a_new_cast_before_the_line_makes_it_a_later_event(self):
        c = self.core()
        evs = [
            "[spell] Blue (enemy) casts Twin Flames (channel) on M4",
            "[damage] M4 (Stitched Corpse) lost 1 health to a spell (Twin Flames)",
        ]
        self.assertIn(
            "1 to a spell (Twin Flames)", c._after_split("distract", "M4", 15, 14, evs, {"damage": 1}, declined=True)
        )

    def test_review_2_the_persisted_hits_own_line_is_not_a_later_event(self):
        c = self.core()
        evs = [
            "[damage] M4 (Stitched Corpse) lost 5 health to a spell (Twin Flames)",
            "E2 (Anga Ravager) vs Stitched Corpse — d20=12 → hit, rolled damage 5",
        ]
        out = c._after_split("persist", "M4", 6, None, evs, {"damage": 7})
        self.assertEqual(out, "it survived on 1 (Persist); then, in these events: 5 from a later attack (a hit)")

    def test_review_2_a_shared_card_is_not_claimed(self):
        c = self.core()
        c.units_now["M9"] = {"id": "M9", "card": "Stitched Corpse", "mine": True}
        evs = ["E2 (Anga Ravager) vs Stitched Corpse — d20=12 → hit, rolled damage 5"]
        self.assertEqual(c._after_split("persist", "M4", 6, None, evs, {}), "")

    def test_c23_a_persist_answer_with_a_later_defeat(self):
        c = self.core()
        evs = [
            "Blue M4 uses Persist: it survives this hit on 1 health and is exhausted",
            "E2 (Anga Ravager) vs Stitched Corpse — d20=12 → hit, rolled damage 5",
        ]
        out = c._after_split("persist", "M4", 6, None, evs, {})
        self.assertEqual(out, "it survived on 1 (Persist); then, in these events: 5 from a later attack (a hit)")

    def test_control_a_persist_still_on_the_board_is_left_alone(self):
        c = self.core()
        self.assertEqual(c._after_split("persist", "M4", 6, 1, ["x"], {}), "")


# ------------------------------------------------------------------------------------------------------------ M39


class TestM39TriggerOrder(unittest.TestCase):
    def dec(self):
        return prompt(
            5,
            "concurrent_trigger_order",
            [
                {"code": "1", "label": "resolve next: Relentless Surge — M3 [k1]"},
                {"code": "2", "label": "resolve next: Regeneration — M3 [k2]"},
            ],
        )

    def test_the_order_answers_it(self):
        o = Orders()
        out = o.set("trigger order regeneration first")
        self.assertIn("trigger order regeneration first [concurrent_trigger_order: that ability first]", out)
        self.assertEqual(o.apply(self.dec())[0], "2")

    def test_a_name_with_spaces(self):
        o = Orders()
        o.set("trigger order Relentless Surge first")
        self.assertEqual(o.apply(self.dec())[0], "1")

    def test_control_no_order_wakes(self):
        self.assertIsNone(Orders().apply(self.dec()))

    def test_an_order_naming_neither_wakes(self):
        o = Orders()
        o.set("trigger order necrophage first")
        self.assertIsNone(o.apply(self.dec()))

    def test_the_help_and_the_form_list_name_it(self):
        self.assertIn("'trigger order <ability> first'", PROMPT_HELP["concurrent_trigger_order"])
        self.assertTrue(C.ORDER_FORM.match("trigger order regeneration first"))


# ------------------------------------------------------------------------------------------------------------ M40


class TestM40EchoNotBearer(unittest.TestCase):
    def core(self, echo, cost=3):
        c = Core(Fake([]))
        c.view_now = {"me": {"echo": echo, "hand": [{"card": "Intemerate Charm", "type": "attachment", "cost": cost}]}}
        return c

    DONE = prompt(4, "deploy_equip_select", [{"code": "1", "label": "done", "kind": "done"}])

    def test_echo_short_is_said(self):
        self.assertEqual(
            self.core(1)._no_bearer_note(self.DONE),
            "(deploy items: Intemerate Charm costs 3, you have 1 echo: the item step offered none, so it ended for you)",
        )

    def test_control_echo_enough_keeps_the_bearer_words(self):
        self.assertIn("offered no bearer", self.core(5)._no_bearer_note(self.DONE))


# ------------------------------------------------------------------------------------------------------------ M44


class TestM44SelfDamage(unittest.TestCase):
    def test_the_carriers_own_cost_is_left_out(self):
        o = Orders()
        d = {
            "id": 9,
            "round": 3,
            "carriers_hit": [
                {"seq": 1, "unit": "M1", "amount": 3, "source": "an attack"},
                {"seq": 2, "unit": "M2", "amount": 3, "self": True},
            ],
        }
        self.assertEqual(o._carrier_hits(d), "M1 lost 3 hp (an attack)")

    # (the Lua view sets the `self` mark on AB.quiet_carriers_hit rows, S360 review round: this side reads it)

    def test_control_unmarked_rows_are_said(self):
        o = Orders()
        d = {"id": 9, "round": 3, "carriers_hit": [{"seq": 2, "unit": "M2", "amount": 3}]}
        self.assertEqual(o._carrier_hits(d), "M2 lost 3 hp")


# ------------------------------------------------------------------------------------------------------------ M47


class TestM47PanelLine(unittest.TestCase):
    def test_the_panel_cap_line_is_dropped(self):
        line = '[Knockback] Thundersteps may push Tarok Beast up to 5" — panel caps at 5"; damage was 7.'
        self.assertEqual(C.seat_events([line, "kept"], "player1"), ["kept"])

    def test_control_a_knockback_line_of_the_game_stays(self):
        line = '[Knockback] Thundersteps pushes Tarok Beast 5".'
        self.assertEqual(C.seat_events([line], "player1"), [line])


# ------------------------------------------------------------------------------------------------------------- M1


class TestM1EssenceBurst(unittest.TestCase):
    TEXT = (
        "Whenever one or more allies you own recover health from a spell you play, deal damage equal to that spell's "
        "cost to one enemy engaged with one of those allies."
    )

    def view(self, e_hp=8):
        return {
            "units": [
                {"id": "M2", "card": "Polinore, Prime Archivist", "mine": True, "seeker": True, "hp": 3, "max_hp": 14,
                 "engaged_with": ["E1"]},
                {"id": "E1", "card": "Brighthold Custodian", "mine": False, "hp": e_hp, "max_hp": 10},
            ],
            "opp": {"echo": 6, "hand_size": 2, "legacy": {"skills": [{"name": "Essence Burst", "text": self.TEXT}]}},
        }  # fmt: skip

    def src(self):
        return {"card": "Essence Burst", "kind": "legacy", "text": self.TEXT, "cost": 0, "spell": False}

    def test_engaged_with_a_wounded_enemy_it_is_now(self):
        v = self.view()
        row = T.own_row("M2", v)
        j = T.judge(self.src(), row, v, T.sources({}, v), "no_roll")
        self.assertIs(j["now"], True)
        self.assertIn("E1 (wounded, engaged with it)", j["why"])

    def test_control_a_full_health_enemy_is_not(self):
        v = self.view(e_hp=10)
        j = T.judge(self.src(), T.own_row("M2", v), v, T.sources({}, v), "no_roll")
        self.assertIs(j["now"], False)

    def test_the_bound_is_a_heal_it_can_play_from_a_discard_only(self):
        listed = {"card": "Rites of Healing", "kind": "deck", "spell": True, "printed": 4, "left": 2, "discard": 0,
                  "yours": 0}  # fmt: skip
        sr = {"echo": 6, "classes": {"heal": [listed]}}
        self.assertIsNone(T.bound(self.src(), sr, None), "a copy merely on its list gave a figure")
        sr["classes"]["heal"] = [dict(listed, discard=1, reuse_cost=5)]
        self.assertEqual(T.bound(self.src(), sr, None)[0], 4)

    def test_no_roll_risks_names_it(self):
        c = Core(Fake([]))
        v = dict(self.view(), phase="action", round=3)
        lethal = [dict(self.src(), amount=None, bound=(4, "the cost of Rites of Healing"), raw=4, why="via E1")]

        class FT:
            @staticmethod
            def data_ok():
                return True

            @staticmethod
            def unit_facts(uid, deck, v):
                return {"defences": {}, "facts": {"no_roll": {"lethal": lethal}}}

        with (
            mock.patch.object(C, "_lookup_module", lambda name: FT if name == "threats" else None),
            mock.patch.object(Core, "_no_roll_deck", lambda self, v: {"piles": {"discard": []}}),
        ):
            r = c._no_roll_risks(v)
        self.assertEqual([u["id"] for u, _ in r], ["M2"])
        self.assertIn("Essence Burst (up to 4: the cost of Rites of Healing; via E1)", r[0][1][0][0])


# ------------------------------------------------------------------------------------------------------------ CT9


class TestCT9ListGuide(unittest.TestCase):
    SECTION = "\n".join(
        [
            "## nartak",
            "",
            "Seeker: **Nar'Tak Bluebane** (hp 16, spd 8, rng 0, def 11): skills: Rushdown, Disruptor 4, Nimble",
            "Deck: 15 unit, 8 channel, 4 swift, 3 attachment, 1 legacy, 1 seeker. By its tags it is good at x.",
            "",
            "Key cards (card text):",
            "- Break the Striga (x3, channel, cost 2): an ally's next attack deals X extra damage.",
            "- Hunter's Scenthound (x3, unit, cost 2): skills: Spotter, Clumsy",
            "",
            "AP skills (each is an action; compare with `odds`):",
            "- Tremor (level 2; 1 AP; Anga Pummeler): Deal 2 damage to each other unit nearby this unit.",
            "",
            "Combos (AP / echo costs in brackets):",
            '- Rushdown chains fights: Nar\'Tak charges a second enemy within 16" (20" after Ritual of the Bloodfruit).',
            "- Hold: Nar'Tak's Break the Striga hit wins races, so keep it.",
            "- Vs Polinore: Break the Striga after the charge.",
            "- Knight of the Takras, Break the Striga and Adrenaline Rush are the hits: one a round.",
            '- Ritual of the Bloodfruit (2): Knight of the Takras charges 4" farther.',
            "- Against Polinore: Polinore's Speak no Evil is no threat to a charge.",
            "- Fight on: the enemy's Speak no Evil stops a channel.",
            "- The enemy's Speak no Evil (2 in its list): hold a spell for after it.",
            "",
        ]
    )
    CARDS = {"Hunter's Scenthound": 2, "Adrenaline Rush": 3, "Knight of the Takras": 3}

    def out(self):
        box = {"Break the Striga": 3, "Hunter's Scenthound": 3, "Anga Pummeler": 3, "Ritual of the Bloodfruit": 2,
               "Speak no Evil": 2, "Knight of the Takras": 3, "Nar'Tak Bluebane": 1}  # fmt: skip
        types = {"Hunter's Scenthound": "unit", "Adrenaline Rush": "channel", "Knight of the Takras": "unit",
                 "Nar'Tak Bluebane": "seeker"}  # fmt: skip
        with (
            mock.patch.object(C, "standard_deck", lambda key: dict(box)),
            mock.patch.object(C, "_card_types", lambda: types),
        ):
            return C.list_guide_section(self.SECTION, "nartak", self.CARDS)

    def test_a_key_card_the_list_lacks_goes(self):
        self.assertNotIn("- Break the Striga (x", self.out())

    def test_the_list_counts(self):
        out = self.out()
        self.assertIn("Deck (this list): 5 unit, 3 channel, 1 legacy, 1 seeker.", out)
        self.assertIn("- Hunter's Scenthound (x2, unit", out)

    def test_an_ap_skill_no_listed_unit_has_goes_with_its_heading(self):
        out = self.out()
        self.assertNotIn("Tremor", out)
        self.assertNotIn("AP skills", out)

    def test_a_line_about_something_else_keeps_with_the_card_marked(self):
        self.assertIn('(20" after Ritual of the Bloodfruit (not in your list)).', self.out())

    def test_an_enemy_card_keeps_its_line(self):
        out = self.out()
        self.assertIn("- Fight on: the enemy's Speak no Evil stops a channel.", out)
        self.assertIn("- The enemy's Speak no Evil (2 in its list): hold a spell for after it.", out)
        self.assertIn("- Against Polinore: Polinore's Speak no Evil is no threat to a charge.", out)

    def test_the_handbook_shows_the_filtered_guide_for_a_list_seat(self):
        hb = C.handbook_text("nartak", community="seeker", deck_list="guide-built", tuned=True)
        self.assertNotIn("- Break the Striga (x3", hb)
        self.assertIn("Deck (this list): ", hb)
        self.assertIn("less its lines on box cards this list lacks", hb)
        # control: the box deck seat keeps its guide whole
        self.assertIn("- Break the Striga (x3", C.handbook_text("nartak", community="seeker", tuned=True))

    def test_review_4_vs_and_the_own_seekers_possessive_are_no_enemy_marks(self):
        out = self.out()
        self.assertNotIn("Vs Polinore: Break the Striga", out)
        # the Seeker's own possessive is no enemy mark: the off-list card is the seat's, marked
        self.assertIn("Nar'Tak's Break the Striga (not in your list) hit wins races", out)

    def test_review_5_a_line_opened_by_the_off_list_card_goes_though_it_names_a_held_one(self):
        self.assertNotIn('charges 4" farther', self.out())

    def test_review_5_a_list_of_names_keeps_the_held_ones(self):
        self.assertIn("- Knight of the Takras and Adrenaline Rush are the hits: one a round.", self.out())

    def test_control_no_list_leaves_the_section(self):
        self.assertEqual(C.list_guide_section(self.SECTION, "nartak", None), self.SECTION)

    def test_the_real_lists_keep_every_line_naming_no_off_list_card(self):
        # independent of _name_rx: a plain, case-free substring of each off-list card's name (and of its name before
        # the comma) decides which guide lines name one; every other bullet line must come out as it went in
        import json  # noqa: PLC0415

        data = json.loads(C.COMMUNITY_DECKS_PATH.read_text(encoding="utf-8"))
        for tuned, mode in ((True, "seeker"), (True, "off"), (False, "off")):
            for key, lists in data.items():
                if key.startswith("_"):
                    continue
                p = C._deck_section(key, tuned, mode)
                box = C.standard_deck(key) or {}
                for name, e in lists.items():
                    out = [re.sub(r"\(x\d+", "(x", x) for x in C.list_guide_section(p, key, e["cards"]).split("\n")]
                    words = set()
                    for c in box:
                        if c not in e["cards"]:
                            words |= {c.lower(), c.split(",")[0].strip().lower()}
                    for line in p.split("\n"):
                        if line.startswith("- ") and not any(w in line.lower() for w in words):
                            self.assertIn(re.sub(r"\(x\d+", "(x", line), out, f"{key}/{name}: {line[:60]}")


class TestM5SpellMovesAnEnemy(unittest.TestCase):
    STOP = {
        "ok": True,
        "stops": [{"kind": "exposure", "text": "after the move E10 can attack M1 (Polinore, hp 9): kill 61% (now 0%)",
                   "kill_now": 61, "unit": "M1"}],
    }  # fmt: skip

    def amblis(self):
        return menu(
            1,
            opts=[
                {"code": "3", "label": "cast Amblis Transposition", "kind": "spell", "card": "Amblis Transposition"},
                {"code": "4", "label": "end activation", "kind": "end"},
            ],
        )

    def test_a_swap_that_lets_an_enemy_attack_stops(self):
        c, ad = core_at(self.amblis(), check_spell_move=self.STOP)
        out = c.act(["cast Amblis Transposition on E10, M4"])
        self.assertEqual(ad.answers, [])
        self.assertIn(("check_spell_move", {"swap": ["E10", "M4"]}), ad.queries)
        self.assertIn("Amblis Transposition on E10, M4: after the move E10 can attack M1", out)

    def test_bang_sends_it(self):
        c, ad = core_at(self.amblis(), check_spell_move=self.STOP)
        c.act(["cast Amblis Transposition on E10, M4!"])
        self.assertEqual(ad.answers[0][:2], (1, "3"))

    def test_control_two_own_units_are_not_asked(self):
        c, ad = core_at(self.amblis(), check_spell_move=self.STOP)
        c.act(["cast Amblis Transposition on M2, M4"])
        self.assertNotIn("check_spell_move", [q[0] for q in ad.queries])
        self.assertEqual(ad.answers[0][:2], (1, "3"))

    def test_facts_with_no_stop_are_a_note(self):
        c, ad = core_at(self.amblis(), check_spell_move={"ok": True, "facts": ["after the move E10 can attack M3"]})
        out = c.act(["cast Amblis Transposition on E10, M4"])
        self.assertEqual(ad.answers[0][:2], (1, "3"))
        self.assertIn("(Amblis Transposition: after the move E10 can attack M3)", out)

    def test_review_10_the_judged_point_is_sent_as_judged(self):
        pp = {"status": "decision", "id": 2, "type": "action_select_spell_position", "unit": "M1",
              "options": [{"code": "1", "label": "point", "x": -2.1, "z": 4.4}]}  # fmt: skip
        c = Core(Fake([]))
        c._judged_point = (-2.0, 4.5)
        self.assertEqual(c._subprompt("cast Telekinesis at -2,4.5", pp), (None, {"destination": [-2.0, 1.1, 4.5]}))
        # control: a point no check judged still takes the listed option near it
        c._judged_point = None
        self.assertEqual(c._subprompt("cast Telekinesis at -2,4.5", pp), ("1", None))

    def test_a_place_with_its_point_next(self):
        m = menu(1, opts=[{"code": "3", "label": "cast Telekinesis", "kind": "spell", "card": "Telekinesis"}])
        c, ad = core_at(m, check_spell_move=self.STOP)
        c.act(["cast Telekinesis on E3", "-2,4.5"])
        self.assertEqual(ad.answers, [])
        self.assertIn(("check_spell_move", {"unit": "E3", "target": [-2.0, 4.5]}), ad.queries)
        self.assertEqual(c._judged_point, (-2.0, 4.5))


class TestM6ChoiceCastWarning(unittest.TestCase):
    W = "BLOODBOIL: a spell cast now lets the enemy discard a card for a free melee attack on M6"

    def offer(self, warn=True):
        d = prompt(
            4,
            "ability_choice",
            [
                {"code": "1", "label": "Trial of Stone"},
                {"code": "2", "label": "Adrenaline Rush"},
                {"code": "3", "label": "Decline", "kind": "decline"},
            ],
        )
        d["about"] = "Reclaim Spell"
        if warn:
            d["choice_cast_warning"] = self.W
        return d

    def test_a_cast_from_the_offer_stops(self):
        c, ad = core_at(self.offer())
        out = c.act(["Trial of Stone"])
        self.assertEqual(ad.answers, [])
        self.assertIn("Reclaim Spell: BLOODBOIL: a spell cast now lets the enemy discard", out)

    def test_bang_and_decline_go(self):
        c, ad = core_at(self.offer())
        c.act(["Trial of Stone!"])
        self.assertEqual(ad.answers[0][:2], (4, "1"))
        c, ad = core_at(self.offer())
        c.act(["decline"])
        self.assertEqual(ad.answers[0][:2], (4, "3"))

    def test_control_no_warning_goes(self):
        c, ad = core_at(self.offer(warn=False))
        c.act(["Trial of Stone"])
        self.assertEqual(ad.answers[0][:2], (4, "1"))

    def test_the_spell_recall_pick_inside_a_plan_stops(self):
        pk = TestM24SkillWithAPick().picker(2)
        pk["choice_cast_warning"] = self.W
        ad = Fake([TestM24SkillWithAPick().recall_menu(), pk, menu(3)])
        c = Core(ad)
        c.wait_for_turn(1)
        out = c.act(["skill Spell Recall Twin Flames"])
        self.assertEqual([a[:2] for a in ad.answers], [(1, "7")])
        self.assertIn("BLOODBOIL", out)


class TestM6TargetPromptForm(unittest.TestCase):
    def test_the_stop_names_the_form_that_answers_it_and_that_form_sends(self):
        m = menu(1, opts=[{"code": "3", "label": "cast Twin Flames", "kind": "spell", "card": "Twin Flames"}])
        tp = {"status": "decision", "id": 2, "type": "action_select_spell_target", "unit": "M1", "about": "Twin Flames",
              "options": [{"code": "1", "label": "E1 (Knight)", "target": "E1"},
                          {"code": "9", "label": "cancel", "kind": "cancel"}],
              "choice_cast_warning": "BLOODBOIL: x"}  # fmt: skip
        ad = Fake([m, tp, menu(3)])
        c = Core(ad)
        c.wait_for_turn(1)
        out = c.act(["cast Twin Flames on E1"])
        self.assertIn("'E1!' answers this prompt and casts it anyway", out)
        self.assertEqual([a[:2] for a in ad.answers], [(1, "3")])
        c.act(["E1!"])
        self.assertEqual([a[:2] for a in ad.answers], [(1, "3"), (2, "1")])


class TestM8FreshDeploy(unittest.TestCase):
    def test_the_husks_line_prints_it(self):
        v = dict(VIEW, phase="end_phase")
        w = 'claimable next round by a fresh deploy: its fastest listed unit (SPD 8) from its zone, 9" in a straight line'
        v["husks"] = [{"id": "husk_6", "x": 3, "z": 4, "enemy_rim": 0.6, "fresh_deploy": w}]
        c = Core(Fake([]))
        lines = c._view_lines(v)
        self.assertIn(
            'husk_6@(3,4) open, nearest: enemy 0.6"; the enemy: claimable next round by a fresh deploy', str(lines)
        )


class TestM7ClaimOneDenierMark(unittest.TestCase):
    def test_the_lua_mark_is_kept(self):
        v = dict(VIEW)
        t = "!! ONE ENEMY CLAIM TAKES IT TO 40 (the enemy 30 now, you 20): husk_4 by E2, held only by M8"
        v["race"] = {"me": {"one_defeat": {"text": t}}, "opp": {}}
        lines = Core(Fake([]))._view_lines(v)
        self.assertIn(t, str(lines))
        self.assertNotIn("!!! !!", str(lines))


class TestM1DisruptorOnX(unittest.TestCase):
    DECIMATION = "Deal X damage to an enemy. If X is 6 or greater, deal X+2 damage instead."

    def test_the_x_bound_names_the_disruptor_price(self):
        s = {"text": self.DECIMATION}
        sr = {"echo": 17}
        v = {"units": [{"id": "M1", "mine": True, "skills": "Rushdown, Disruptor 4, Nimble"}]}
        b = T.bound(s, sr, None, v)
        self.assertEqual(b[0], 19)
        self.assertIn('a caster within 3" of M1 pays Disruptor 4 more: X up to 13 there (15 damage)', b[1])

    def test_control_no_disruptor(self):
        self.assertEqual(
            T.bound({"text": self.DECIMATION}, {"echo": 17}, None, {"units": []}), (19, "X is the echo it pays")
        )


class TestCT9NameForms(unittest.TestCase):
    def test_review_3_possessives_and_plurals(self):
        for card, text in (
            ("Striga Hunter", "Striga Hunter's Spellbreaker"),
            ("Anga Ravager", "Anga Ravager's Rend 4"),
            ("Muq'Tovor, Bodybreaker", "Muq'Tovor's Rend 5"),
            ("Primal Totem", "Count Primal Totems as spells"),
            ("Conclave Scholar", "a hand of Conclave Scholars"),
            ("Experiment 2, Alekia", "Experiment 2's kill"),
            ("Epitaph Librarian", "Epitaph Librarian's kill"),
        ):
            self.assertTrue(C._name_rx(card).search(text), (card, text))

    def test_review_3_never_a_longer_card_name(self):
        with mock.patch.object(C, "_card_types", lambda: {"Knight": "unit", "Knight of the Takras": "unit"}):
            self.assertIsNone(C._name_rx("Knight").search("a Knight of the Takras charges"))
            self.assertTrue(C._name_rx("Knight").search("a Knight charges"))


class TestCT9RealLinesPinned(unittest.TestCase):
    """Review fix round (findings 3-6): the real guide lines the review named, by plain substrings."""

    def out(self, key, name, tuned=True, mode="seeker"):
        import json  # noqa: PLC0415

        e = json.loads(C.COMMUNITY_DECKS_PATH.read_text(encoding="utf-8"))[key][name]
        return C.list_guide_section(C._deck_section(key, tuned, mode), key, e["cards"])

    def test_nartak(self):
        out = self.out("nartak", "guide-built")
        self.assertIn("Striga Hunter's (not in your list) Spellbreaker", out)
        self.assertNotIn("Anga Ravager's Rend 4", out)
        self.assertIn(
            "- Stone's Dominance: once per activation an attack dealing 5+ gains 1 echo, 8+ may draw a card.", out
        )
        self.assertNotIn("- Break the Striga (x", out)

    def test_thundersteps_veloma(self):
        out = self.out("thundersteps", "veloma-oct-2026")
        self.assertIn("- Unstoppable Rush and Adrenaline Rush are channels: one per activation.", out)
        self.assertNotIn("Charge with Thundersteps: cast Thunderous Devastation", out)
        self.assertNotIn("Count Primal Totems", out)
        self.assertIn("Muq'Tovor's (not in your list) Rend 5", out)
        self.assertIn("- Wild Strike (1 AP; Cabra Mauler):", out)

    def test_polinore(self):
        self.assertNotIn("Conclave Scholars", self.out("polinore", "player4-oct-2026"))

    def test_jonru(self):
        out = self.out("jonru", "guide")
        self.assertNotIn("Vs Thundersteps an Expropriate", out)
        self.assertNotIn("Tormented Head bearer", out)
        self.assertNotIn("Experiment 2's kill", out)
        self.assertNotIn("Epitaph Librarian's kill", out)
        self.assertIn("- Graft (1 AP; Mad Jonru, Starving Maw):", out)

    def test_griza_essence_burst_keeps_its_rule_not_its_off_list_examples(self):
        out = self.out("griza", "pat-sept-2026")
        self.assertIn(
            "- Essence Burst (Ihreniv): allies healed by a spell you play deal that spell's cost to an enemy engaged "
            "with one of them\n",
            out,
        )
        self.assertNotIn("Somber Surrender (3, swift", out)


class TestS361RowNotes(unittest.TestCase):
    """The Lua view's `notes` on GAINS rows (S361: Chimer Improvement's blank, Tempest's own units, a ready Persist):
    each printed as "; <note>" on the GAINS row; BEST SHOTS says them in its legend only, never twice."""

    NOTE = "COULD be blanked by the enemy's Chimer Improvement (seen): kill 40%"

    def row(self, **kw):
        g = {"unit": "M6", "target": "E7", "kind": "ranged", "n": 2, "via": "now", "kill": 100, "mean": 2, "worth": 8}
        g.update(kw)
        return g

    def test_a_gains_row_prints_its_notes(self):
        line = Core._gains_line([self.row(notes=[self.NOTE, "second note"])], [])
        self.assertIn(f"; {self.NOTE}; second note", line)
        self.assertEqual(line.count(self.NOTE), 1)

    def test_control_no_notes_nothing_added(self):
        self.assertNotIn("COULD be blanked", Core._gains_line([self.row()], []))

    def test_best_shots_says_a_note_once(self):
        bs = {"shots": [dict(self.row(notes=[self.NOTE]), hit=95, ev=8)], "legend": f"x; M6 on E7: {self.NOTE}"}
        self.assertEqual(Core._best_shots_line(bs).count(self.NOTE), 1)


class TestM6WarnedOnce(unittest.TestCase):
    """Review round: a warning stops a given cast at most once (the menu row's Bloodboil / Spellbreaker stop, forced
    with '!', is not followed by a second stop at that cast's own target prompt)."""

    W = "BLOODBOIL: a spell cast now lets the enemy discard a card for a free melee attack on M6"

    def menu_(self):
        m = menu(1, opts=[{"code": "3", "label": "cast Twin Flames", "kind": "spell", "card": "Twin Flames"},
                          {"code": "4", "label": "end activation", "kind": "end"}])  # fmt: skip
        m["cast_warning"] = {"Twin Flames": self.W}
        return m

    def target(self, n=2, about="Twin Flames"):
        return {"status": "decision", "id": n, "type": "action_select_spell_target", "unit": "M1", "about": about,
                "options": [{"code": "1", "label": "E1 (Knight)", "target": "E1"},
                            {"code": "9", "label": "cancel", "kind": "cancel"}],
                "choice_cast_warning": self.W}  # fmt: skip

    def test_the_menu_stop_then_bang_then_the_target_in_a_later_act_is_not_stopped_again(self):
        ad = Fake([self.menu_(), self.target(), menu(3)])
        c = Core(ad)
        c.wait_for_turn(1)
        self.assertIn("BLOODBOIL", c.act(["cast Twin Flames"]))  # the one stop
        self.assertEqual(ad.answers, [])
        c.act(["cast Twin Flames!"])
        out = c.act(["E1"])
        self.assertEqual([a[:2] for a in ad.answers], [(1, "3"), (2, "1")], out)

    def test_in_one_plan_too(self):
        ad = Fake([self.menu_(), self.target(), menu(3)])
        c = Core(ad)
        c.wait_for_turn(1)
        c.act(["cast Twin Flames on E1!"])
        self.assertEqual([a[:2] for a in ad.answers], [(1, "3"), (2, "1")])

    def test_control_a_cast_from_a_choice_still_stops_at_its_target(self):
        offer = prompt(
            4,
            "ability_choice",
            [{"code": "1", "label": "Twin Flames"}, {"code": "3", "label": "Decline", "kind": "decline"}],
        )
        offer["about"] = "Reclaim Spell"
        offer["choice_cast_warning"] = self.W
        ad = Fake([offer, self.target(5), menu(6)])
        c = Core(ad)
        c.wait_for_turn(1)
        out = c.act(["Twin Flames!", "E1"])
        self.assertEqual([a[:2] for a in ad.answers], [(4, "1"), (5, "1")], out)  # forced at the pick: not again
        ad = Fake([self.target(7)])
        c = Core(ad)
        c.wait_for_turn(1)
        self.assertIn("BLOODBOIL", c.act(["E1"]))  # never warned before: stops


if __name__ == "__main__":
    unittest.main()
