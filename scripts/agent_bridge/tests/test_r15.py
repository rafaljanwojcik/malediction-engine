"""Round 15, the Python side (reviews 12a-12d: games v23-v26): core.py, the CLI, on the Fake adapter.

python -m unittest scripts.agent_bridge.tests.test_r15
"""

from __future__ import annotations

import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(Path(__file__).resolve().parent))
from core import NEVER_AUTO, PROMPT_HELP, Core, Orders  # noqa: E402
from test_core import VIEW, Fake, menu, prompt  # noqa: E402
from test_r13 import view  # noqa: E402

WAY = (
    'exceeds speed; its speed is 5"; the point is 7.8" away (12.2" by path); nearest legal point toward it: '
    '(-5.3,0.2) (7.2" short)'
)


def core_at(dec, **replies):
    ad = Fake([dec, menu(99)])
    ad.query_reply.update(replies)
    c = Core(ad)
    c.wait_for_turn(1)
    return c, ad


class TestA3InvalidMoveStops(unittest.TestCase):
    """review12a A3 / 12c C2 / 12d D2: the Lua check says invalid: stop before sending, its reason, nothing spent."""

    INVALID = {"valid": False, "reason": WAY, "nearest": {"x": -5.3, "z": 0.2}}

    def test_a_move_the_check_refuses_is_not_sent(self):
        c, ad = core_at(menu(1), check_move=self.INVALID)
        out = c.act(["move 9,9"])
        self.assertEqual(ad.answers, [])
        self.assertIn("move to (9,9) is not legal: exceeds speed; its speed is 5", out)
        self.assertIn("'move -5.3,0.2' goes to the nearest legal point", out)
        self.assertIn("nothing was sent: M1 keeps its AP", out)

    def test_bang_sends_it_anyway(self):
        c, ad = core_at(menu(1), check_move=self.INVALID)
        c.act(["move 9,9!"])
        self.assertEqual(ad.answers[0][2], {"action": "move", "destination": [9.0, 1.1, 9.0]})

    def test_a_shift_the_check_refuses_stops_too(self):
        c, ad = core_at(menu(1), check_move=self.INVALID)
        out = c.act(["shift 9,9"])
        self.assertEqual(ad.answers, [])
        self.assertIn("'shift -5.3,0.2' goes to the nearest legal point", out)

    def test_b18_a_nearest_point_equal_to_the_asked_one_is_no_refusal(self):
        c, ad = core_at(menu(1), check_move={"valid": False, "reason": "exceeds speed", "nearest": {"x": 9, "z": 9}})
        out = c.act(["shift 9,9"])
        self.assertEqual(len(ad.answers), 1)
        self.assertNotIn("exceeds speed", out)

    def test_a_granted_point_stops_only_when_the_check_judged_the_grant(self):
        g = dict(prompt(1, "action_granted_move", [{"code": "1", "label": "decline", "kind": "decline"}]), unit="M2")
        c, ad = core_at(g, check_move=dict(self.INVALID, granted=True))
        out = c.act(["-1.2,0.8"])
        self.assertEqual(ad.answers, [])
        self.assertIn("is not legal", out)
        # faults7 #21: the typed move's own check (_hazard_check) asks it, `name` (the next step's melee target) beside
        self.assertIn(("check_move", {"unit": "M2", "target": [-1.2, 0.8], "name": None, "granted": True}), ad.queries)
        # a check that judged the unit's own SPD (no `granted` in the reply) never stops a grant
        c, ad = core_at(dict(g), check_move=self.INVALID)
        c.act(["-1.2,0.8"])
        self.assertEqual(ad.answers[0][2], {"destination": [-1.2, 0.8]})


class TestA5PlaceFacts(unittest.TestCase):
    """review12a A5 / A4 / 12d D2: a hand-typed deploy point says the Lua facts, stops when flagged; '@' form."""

    def place(self):
        opts = [{"code": "1", "label": "place Sestinar", "kind": "place", "x": 3.0, "z": 4.0, "staged_idx": 1}]
        pr = prompt(1, "deploy_place", opts)
        pr["staged"] = [{"idx": 1, "card": "Sestinar"}]
        pr["staged_idx"] = 1
        return pr

    def test_a_flagged_point_stops_with_its_facts(self):
        facts = ["engaged with E6 on landing", "its defeat gives the enemy 9: 31 -> 40"]
        c, ad = core_at(self.place(), check_place={"facts": facts, "stop": True})
        out = c.act(["place 2.5,-1.7"])
        self.assertEqual(ad.answers, [])
        self.assertIn("engaged with E6 on landing; its defeat gives the enemy 9: 31 -> 40", out)
        # S174 (anti-stall, amended): the override says what it sends, not "anyway"
        self.assertIn("'!' to send it as written", out)
        c.act(["place 2.5,-1.7!"])
        self.assertEqual(ad.answers[0][2], {"staged_idx": 1, "position": [2.5, -1.7]})

    def test_unflagged_facts_are_said_and_it_goes(self):
        c, ad = core_at(self.place(), check_place={"facts": 'nearest enemy E5 13.1"'})
        out = c.act(["place Sestinar 2.5,-1.7"])
        self.assertEqual(ad.answers[0][2], {"staged_idx": 1, "position": [2.5, -1.7]})
        self.assertIn('(place at (2.5,-1.7): nearest enemy E5 13.1")', out)

    def test_a_refused_point_names_the_nearest_that_fits(self):
        c, ad = core_at(
            self.place(),
            check_place={"valid": False, "reason": "base not fully inside the zone", "nearest": {"x": 12, "z": 9}},
        )
        out = c.act(["place 13.5,10"])
        self.assertEqual(ad.answers, [])
        self.assertIn("'place 12,9' is the nearest point that fits", out)

    def test_b10_the_card_at_form(self):
        c, ad = core_at(self.place())
        c.act(["place Sestinar@(-11.4,-13.3)"])
        self.assertEqual(ad.answers[0][2], {"staged_idx": 1, "position": [-11.4, -13.3]})
        # the listed point by its label less the overlap bracket
        pr = self.place()
        pr["options"][0]["label"] = "place Sestinar (its base overlaps option 2, 3's: not both)"
        c, ad = core_at(pr)
        c.act(["place Sestinar@(3,4)"])
        self.assertEqual(ad.answers[0][1], "1")


class TestD3RoutedToward(unittest.TestCase):
    """review12d D3: a 'move toward X' step equal to a menu label still goes through the bridge's route."""

    def test_the_menu_label_does_not_win(self):
        opts = [
            {"code": "1", "label": 'move toward husk_2 (12.5" left)', "kind": "move"},
            {"code": "2", "label": "end activation", "kind": "end"},
        ]
        c, ad = core_at(menu(1, opts=opts), toward={"x": 3.0, "z": 3.0, "moved": 5, "closer": False})
        out = c.act(["move toward husk_2"])
        self.assertIn(("toward", {"unit": "M1", "target": "husk_2", "max": None, "all": False}), ad.queries)
        # S350 (step 13 M16): a landing no nearer the goal stops before it is sent; '!' sends it with the note
        self.assertEqual(ad.answers, [])
        self.assertIn("it ends no nearer husk_2", out)
        out = c.act(["move toward husk_2!"])
        self.assertEqual(ad.answers[0][2], {"action": "move", "destination": [3.0, 1.1, 3.0]})
        self.assertIn("NO CLOSER", out)


class TestD8TinyProgress(unittest.TestCase):
    """review12d D8: 0.55" moved (Lua says 0.5), 0.2" nearer, 1 AP: stopped."""

    def test_half_an_inch_and_little_progress_stop(self):
        for reply in (
            {"x": -2.65, "z": -1.69, "moved": 0.5, "left": 8.2},
            {"x": -2.65, "z": -1.69, "moved": 3, "left": 8.2, "goal_now": 10.6, "goal_after": 10.4},
        ):
            c, ad = core_at(menu(1), toward=reply)
            out = c.act(["move toward E2 max 5"])
            self.assertEqual(ad.answers, [], reply)
            self.assertIn("for 1 AP", out)
        c, ad = core_at(menu(1), toward={"x": 1, "z": 2, "moved": 0.8, "left": 0, "goal_now": 2.0, "goal_after": 1.2})
        c.act(["move toward E2"])
        self.assertEqual(len(ad.answers), 1)  # it reaches the goal: no stop
        # the bar is 1" (a quarter of SPD when that is less): SPD 8, 0.8" nearer stops; SPD 2 (bar 0.5), 0.6" does not
        for spd, stops in ((8, True), (2, False)):
            ad = Fake([menu(1), menu(99)])
            ad.view_data = view(units=[dict(VIEW["units"][0], spd=spd), VIEW["units"][1]])
            ad.query_reply["toward"] = {"x": 1, "z": 2, "moved": 2, "left": 5, "goal_now": 7.0, "goal_after": 6.2}
            if not stops:
                ad.query_reply["toward"]["goal_after"] = 6.4
            c = Core(ad)
            c.wait_for_turn(1)
            c.act(["move toward E2"])
            self.assertEqual(ad.answers == [], stops, spd)

    def test_c9_own_units_that_lengthen_the_way_stop_before_the_move(self):
        st = 'speed 5"; your own M3, M8 make the way 3.4" longer (8.5" with them out of the way): move M3 first'
        c, ad = core_at(menu(1), toward={"x": 0.6, "z": 3.8, "moved": 5, "left": 7, "stopped": st})
        out = c.act(["move toward E2"])
        self.assertEqual(ad.answers, [])
        self.assertIn('make the way 3.4" longer', out)
        c.act(["move toward E2!"])
        self.assertEqual(len(ad.answers), 1)


class TestC15FirstActivator(unittest.TestCase):
    def test_i_go_first_at_the_unit_choice_names_its_prompt_and_the_answer(self):
        fa = prompt(
            1, "action_first_activator", [{"code": "1", "label": "defer"}, {"code": "2", "label": "I go first"}]
        )
        sel = prompt(2, "action_select_unit", [{"code": "1", "label": "activate M1"}])
        ad = Fake([fa, sel])
        c = Core(ad)
        c.wait_for_turn(1)
        c.act(["2"])
        out = c.act(["I go first"])
        self.assertIn("answers the first-activator prompt (action_first_activator); this is a action_select_unit", out)
        self.assertIn("answered at #1: I go first", out)
        self.assertEqual(len(ad.answers), 1)


class TestC10Samples(unittest.TestCase):
    def test_sample_points_say_they_are_samples_once_a_round(self):
        ad = Fake([menu(1), menu(2)])
        ad.view_data = view(units=[dict(VIEW["units"][0], spd=6), VIEW["units"][1]])
        c = Core(ad)
        out = c.wait_for_turn(1)
        self.assertIn("MOVES: the listed points are samples; 'move X,Z' goes to any point within 6\"", out)
        self.assertNotIn("MOVES:", c.act(["1"]))


class TestHeldMoveSettled(unittest.TestCase):
    """review12a A13(2), 12c C12: a move held on a prompt is said by where the unit ends up."""

    def run_it(self, events, moved):
        def on_answer(dec, code, value, ad):
            if dec and dec.get("id") == 1:
                mw = {"unit": "M1", "x": 1, "z": 1, "to_x": 3, "to_z": 4}
                if moved:
                    ad.view_data = view(units=[dict(VIEW["units"][0], x=3, z=4), VIEW["units"][1]])
                return {"delivered": "v", "events": events, "move_waiting": mw, "next": ad.queue[0]}
            return None

        ad = Fake([menu(1), menu(2, ap=1)], on_answer)
        c = Core(ad)
        c.wait_for_turn(1)
        return c.act(["move 3,4"])

    def test_moved_after_the_prompt(self):
        out = self.run_it([], True)
        self.assertIn("M1 moved to (3,4) (after a prompt the engine raised first)", out)
        self.assertNotIn("waits on", out)

    def test_refused_by_the_engine(self):
        out = self.run_it(['Invalid granted move: path blocked by M2 -- no path within 5"'], False)
        self.assertIn("M1 did not move: the engine refused it (Invalid granted move: path blocked", out)


class TestEngineRefusalLine(unittest.TestCase):
    """A scripted two-seat game looped 650 times: a charge pick the engine refused ("Invalid charge: ... cannot
    flank") read as carried out, the unit back at its menu with its AP."""

    def test_an_invalid_line_and_the_same_menu_is_a_refusal(self):
        pick = dict(
            prompt(1, "action_charge_pick_target", [{"code": "1", "label": "charge E7"}, {"code": "2", "label": "x"}]),
            unit="M1",
        )
        line = "Invalid charge: the landing leaves the traced line of sight to Primal Totem (a charge cannot flank)"

        def on_answer(dec, code, value, ad):
            return {"delivered": "charge E7", "events": [line], "next": ad.queue[0]}

        ad = Fake([pick, menu(2)], on_answer)
        c = Core(ad)
        c.wait_for_turn(1)
        out = c.act(["1"])
        self.assertIn("REFUSED at step 1 ('1'): " + line, out)
        # the B3 refusal of a bare number between identical rows: 'N!' sends it as it is
        dup = prompt(
            3, "relic_claim", [{"code": "1", "label": "claim A for M6"}, {"code": "2", "label": "claim A for M6"}]
        )
        ad = Fake([dup, menu(4)])
        c = Core(ad)
        c.wait_for_turn(1)
        c.act(["1!"])
        self.assertEqual(ad.answers[0][1], "1")


class TestA7DeckStopKills(unittest.TestCase):
    """review12a A7: the 'end all' alarm stop only when something can kill; else one line a round."""

    def run_it(self, kills, step="end all!"):
        ck = {
            "me": {"deck": 12, "need": 2, "short_round": 13},
            "opp": {"deck": 14, "need": 2, "short_round": 14},
            "first_short": "me",
            "margin_rounds": 1,
        }
        rc = {"me": {"kills": kills, "spell_kills": []}, "opp": {}}
        ad = Fake([menu(1), menu(2, unit="M2")])
        # AMENDED S319 (triage7 item 1): a deck end more than 2 rounds away is one neutral clock line, so the round is
        # R11 (was R6) for the R13 short Refresh
        ad.view_data = view(round=11, me=dict(VIEW["me"], mastery=20), clock=ck, race=rc)
        c = Core(ad)
        c.wait_for_turn(1)
        return c.act([step]), ad

    def test_no_kill_no_stop(self):
        out, ad = self.run_it([{"target": "E6", "kill": 0, "text": "E6 6: no kill this round"}])
        self.assertNotIn("STOPPED in 'end all", out)
        # amended in round 16 (review13c G8): the line no longer says "no stop" (the generic stop may follow)
        self.assertIn("no kill plan or spell defeats a unit this round, so the alarm's stop is not made", out)

    def test_a_kill_stops_and_is_named(self):
        # owner's ruling 2026-12-25: only the plain `end all` stops; `end all!` ends regardless, the kill in a note
        out, ad = self.run_it([{"target": "E6", "kill": 70, "text": "E6 6: 70% this round"}], step="end all")
        self.assertIn("STOPPED in 'end all' at M1", out)
        self.assertIn("Kills this round: E6 6: 70% this round", out)
        out, ad = self.run_it([{"target": "E6", "kill": 70, "text": "E6 6: 70% this round"}])
        self.assertNotIn("STOPPED in 'end all", out)
        self.assertIn("Kills this round: E6 6: 70% this round", out)


class TestStopsWording(unittest.TestCase):
    def test_a10_a_spell_hitting_only_own_units_is_not_newly_legal(self):
        hb = {
            "code": "3",
            "label": "cast Heartstab Blast",
            "kind": "spell",
            "card": "Heartstab Blast",
            "only_own": True,
        }
        m2 = menu(2, ap=1, opts=[hb, {"code": "4", "label": "end activation", "kind": "end"}])
        c, ad = core_at(menu(1, opts=[{"code": "1", "label": "move", "kind": "move", "x": 1, "z": 2}]))
        ad.queue.insert(1, m2)
        out = c.act(["1", "end"])
        self.assertNotIn("earlier step made legal", out)
        self.assertEqual(len(ad.answers), 2)

    def test_a11_the_own_defeat_stop_states_the_cost_once_a_round(self):
        o = {
            "code": "1",
            "label": "target M6",
            "kind": "target",
            "target": "M6",
            "ends_activation": True,
            "text": "M6 is defeated (+3 to the enemy); no Dreadful Command grant follows",
        }
        c, ad = core_at(prompt(1, "action_select_spell_target", [o, {"code": "2", "label": "cancel"}]))
        out = c.act(["target M6"])
        self.assertIn("M6 ends this activation: M6 is defeated (+3 to the enemy)", out)
        self.assertEqual(ad.answers, [])
        c.act(["target M6"])  # the same card in the same round: no second stop
        self.assertEqual(len(ad.answers), 1)

    def test_the_last_line_says_the_plan_did_not_finish(self):
        c, ad = core_at(menu(1))
        out = c.act(["attack E9"])
        # AMENDED efficiency pass: the last line also names the decision shown above (trails: a wait call after it)
        self.assertTrue(
            out.endswith(
                "PLAN NOT FINISHED: the reason is at the top of this reply; DECISION #1 above is yours now (no wait "
                "needed)"
            ),
            out[-200:],
        )


class TestB3DuplicateLabels(unittest.TestCase):
    def claim(self, husks=True):
        opts = [
            {"code": "1", "label": "claim Boots of Celerity for M6"},
            {"code": "2", "label": "claim Boots of Celerity for M6"},
            {"code": "3", "label": "claim Boots of Celerity for M7"},
        ]
        if husks:
            for o, h in zip(opts, ("husk_1", "husk_5", "husk_1"), strict=True):
                o["husk"] = h
        return prompt(1, "relic_claim", opts)

    def test_the_husk_is_printed_and_named(self):
        ad = Fake([self.claim(), menu(9)])
        c = Core(ad)
        out = c.wait_for_turn(1)
        self.assertIn("1=claim Boots of Celerity for M6 at husk_1 | 2=claim Boots of Celerity for M6 at husk_5", out)
        c.act(["claim Boots of Celerity for M6 at husk_5"])
        self.assertEqual(ad.answers[0][1], "2")

    def test_a_bare_number_never_picks_between_identical_rows(self):
        ad = Fake([self.claim(husks=False), menu(9)])
        c = Core(ad)
        c.wait_for_turn(1)
        out = c.act(["1"])
        self.assertEqual(ad.answers, [])
        self.assertIn("options 1, 2 print the same label", out)
        self.assertIn("options print 'claim Boots of Celerity for M6'", c.act(["claim Boots of Celerity for M6"]))


class TestSmallPrompts(unittest.TestCase):
    def test_a6_the_one_real_answer_is_given(self):
        p = prompt(1, "price_of_devotion", [{"code": "1", "label": "target M2"}, {"code": "2", "label": "cancel"}])
        p["only_answer"] = {"code": "1", "why": "the lethal target is the window's"}
        ad = Fake([p, menu(2)])
        out = Core(ad).wait_for_turn(1)
        self.assertEqual(ad.answers[0][:2], (1, "1"))
        self.assertIn("price_of_devotion: target M2 (its one real answer: the lethal target is the window's)", out)

    def test_c5_runefold_any_eligible_card(self):
        rf = {"code": "3", "label": "runefold Twin Flames", "kind": "legacy"}
        pick = prompt(
            2,
            "runefold_pick",
            [
                {"code": "1", "label": "Liastrum Discharge (4 echo)", "card": "Liastrum Discharge"},
                {"code": "2", "label": "Twin Flames (3 echo)", "card": "Twin Flames"},
            ],
        )
        ad = Fake([menu(1, opts=[rf, {"code": "4", "label": "end activation", "kind": "end"}]), pick, menu(3)])
        c = Core(ad)
        c.wait_for_turn(1)
        out = c.act(["runefold Liastrum Discharge"])
        self.assertEqual([a[1] for a in ad.answers], ["3", "1"], out)
        self.assertIn("-> runefold_pick: Liastrum Discharge (4 echo)", out)

    def test_c6_help_lines(self):
        for ty in ("molechs_augury", "runefold_pick", "pull_decision", "persist"):
            self.assertIn(ty, PROMPT_HELP)

    def test_s200_ability_choice_help_line(self):
        # engine S200: the generic labelled-button choice (Stance) has an ASKED line
        self.assertIn("choose one option", PROMPT_HELP["ability_choice"])

    def test_s204_optional_discard_help_line(self):
        # engine S204: the generic optional discard (Syphon, Harvest) has an ASKED line, and it is a cast's own prompt
        self.assertIn("discard a card", PROMPT_HELP["optional_discard"])
        self.assertTrue(Core.CAST_OPEN.match("optional_discard"))


DEMAND_OPTS = [
    {"code": "1", "label": "discard Healing Light", "card": "Healing Light"},
    {"code": "2", "label": "decline: Take 2 extra damage", "kind": "decline"},
]
CAST_OPTS = [
    {"code": "1", "label": "discard Healing Light", "card": "Healing Light"},
    {"code": "2", "label": "decline", "kind": "decline"},
]


def demand(i, **kw):
    """Demand Spell's answer as the view sends it: the generic optional_discard with the `demand` mark."""
    return dict(prompt(i, "optional_discard", DEMAND_OPTS), demand=True, unit="M2", **kw)


def cast_cost(i, **kw):
    """The cast-cost offer (Syphon, Harvest): the same prompt type, no mark."""
    return dict(prompt(i, "optional_discard", CAST_OPTS), **kw)


class TestS205DemandIsNeverAutoAnswered(unittest.TestCase):
    """S205 fix round (review F1): a Demand Spell prompt is keyed apart from the cast-cost offer and never answered
    by 'end all', a standing order or the single-answer routine; the cast-cost offer keeps its behaviour."""

    def test_the_key(self):
        self.assertEqual(Core.prompt_key(demand(1)), "demand_spell")
        self.assertEqual(Core.prompt_key(cast_cost(1)), "optional_discard")
        self.assertIn("DEMAND SPELL", PROMPT_HELP["demand_spell"])
        self.assertIn("extra damage", PROMPT_HELP["demand_spell"])

    def test_cast_open_does_not_match_a_demand_prompt(self):
        self.assertFalse(Core._cast_open(demand(1)))
        self.assertTrue(Core._cast_open(cast_cost(1)))

    def test_end_all_bang_stops_at_a_demand_prompt(self):
        sel = [{"code": "1", "label": "activate M2 (Shade)"}]
        q = [
            dict(menu(1), round=3),
            dict(prompt(2, "action_select_unit", sel), round=3),
            demand(3, round=3),
            dict(menu(4, unit="M2"), round=3),
        ]
        ad = Fake(q)
        c = Core(ad)
        c.wait_for_turn(1)
        out = c.act(["end all!"])
        self.assertEqual([a[1] for a in ad.answers], ["4", "1"], out)
        self.assertIn("STOPPED in 'end all'", out)
        self.assertIn("demand_spell", out)
        self.assertNotIn("declined optional_discard", out)

    def test_end_all_bang_still_declines_the_cast_cost_offer(self):
        sel = [{"code": "1", "label": "activate M2 (Shade)"}]
        q = [
            dict(menu(1), round=3),
            dict(prompt(2, "action_select_unit", sel), round=3),
            dict(cast_cost(3, round=3), unit="M2"),
            dict(menu(4, unit="M2"), round=3),
            dict(menu(5), round=4),
        ]
        ad = Fake(q)
        c = Core(ad)
        c.wait_for_turn(1)
        out = c.act(["end all!"])
        self.assertEqual([a[1] for a in ad.answers], ["4", "1", "2", "4"], out)
        self.assertIn("declined optional_discard", out)

    def test_end_all_sent_at_a_demand_prompt_is_refused(self):
        ad = Fake([demand(1, round=3)])
        c = Core(ad)
        c.wait_for_turn(1)
        out = c.act(["end all"])
        self.assertEqual(ad.answers, [], out)
        self.assertIn("Demand Spell", out)

    def test_a_standing_decline_does_not_answer_a_demand_prompt(self):
        o = Orders()
        o.set("decline optional_discard always")
        self.assertIsNone(o.apply(demand(1)))
        self.assertEqual(o.apply(cast_cost(1))[0], "2", "control: the cast-cost offer is declined")
        o2 = Orders()
        o2.set("decline demand_spell always")
        self.assertIsNone(o2.apply(demand(1)))

    def test_a_demand_prompt_with_only_the_decline_wakes_the_agent(self):
        one = dict(demand(1), options=[DEMAND_OPTS[1]], forced=True)
        ad = Fake([one, menu(2)])
        c = Core(ad)
        out = c.wait_for_turn(1)
        self.assertEqual(ad.answers, [], out)
        self.assertIn("demand_spell", out)
        # control: the cast-cost offer with one answer is the routine single answer
        one_c = dict(cast_cost(1), options=[CAST_OPTS[1]], forced=True)
        ad2 = Fake([one_c, menu(2)])
        Core(ad2).wait_for_turn(1)
        self.assertEqual([a[1] for a in ad2.answers], ["2"])

    def test_a_marked_one_real_answer_does_not_answer_a_demand_prompt(self):
        # (the view marks no Demand row today; the connector's own rule holds even if a later mark did)
        p = dict(demand(1), only_answer={"code": "2", "why": "probe"})
        ad = Fake([p, menu(2)])
        out = Core(ad).wait_for_turn(1)
        self.assertEqual(ad.answers, [], out)
        ad2 = Fake([dict(cast_cost(1), only_answer={"code": "2", "why": "probe"}), menu(2)])
        Core(ad2).wait_for_turn(1)
        self.assertEqual([a[1] for a in ad2.answers], ["2"], "control")

    def test_order_notes_collapse(self):
        c = Core(Fake([menu(1)]))
        c.order_notes = ["soul_tethering: decline (standing order)"] * 2
        self.assertIn("soul_tethering: decline (standing order) (x2)", c.wait_for_turn(1))


class TestC7AndZ13(unittest.TestCase):
    def test_leader_facts_and_units_to_activate(self):
        rc = {
            "me": {"trend": "since R2: you +2, enemy +12 (M4 3, M6 6, M2 3)", "exposed": ["M5 hp 3: E1 (ranged 15)"]},
            "opp": {},
        }
        us = [dict(VIEW["units"][0]), dict(VIEW["units"][1]), {"id": "E2", "card": "X", "exhausted": True}]
        ad = Fake([menu(1)])
        ad.view_data = view(race=rc, units=us)
        out = Core(ad).wait_for_turn(1)
        self.assertIn("RACE FACTS: since R2: you +2, enemy +12 (M4 3, M6 6, M2 3) | exposed with no reply: M5", out)
        self.assertIn("| to activate this round: you 1, enemy 1 (E1)", out)
        # behind on the clock: the DECK END block has these facts, no RACE FACTS line
        ck = {"me": {"deck": 4, "short_round": 4}, "opp": {"deck": 14, "short_round": 9}, "first_short": "me"}
        ad = Fake([menu(1)])
        ad.view_data = view(race=rc, units=us, clock=ck)
        self.assertNotIn("RACE FACTS", Core(ad).wait_for_turn(1))

    def test_the_lua_count_wins(self):
        ad = Fake([menu(1)])
        ad.view_data = view(opp=dict(VIEW["opp"], to_activate=["E3", "E4"]), me=dict(VIEW["me"], to_activate=3))
        self.assertIn("to activate this round: you 3, enemy 2 (E3, E4)", Core(ad).wait_for_turn(1))


class TestD7EndStop(unittest.TestCase):
    FACT = "one defeat of M10 (worth 9) gives the enemy 40+ (31 -> 40); M10 stays in reach of E8, E9"

    def test_end_stops_and_bang_ends(self):
        m = dict(menu(1), end_stop=self.FACT)
        c, ad = core_at(m)
        out = c.act(["end"])
        self.assertEqual(ad.answers, [])
        self.assertIn(self.FACT, out)
        c.act(["end!"])
        self.assertEqual(ad.answers[0][1], "4")

    def test_end_all_stops_too(self):
        opts = [
            {"code": "3", "label": "cast Fireball", "kind": "spell"},
            {"code": "4", "label": "end activation", "kind": "end"},
        ]
        m = dict(menu(1, opts=opts), end_stop=self.FACT)
        c, ad = core_at(m)
        out = c.act(["end all"])
        self.assertIn(self.FACT, out)
        self.assertEqual(ad.answers, [])

    def test_no_stop_when_ending_is_the_only_choice(self):
        # a console game looped 267 times on a flagged end at 0 AP, the menu's only option
        end = {"code": "1", "label": "end activation", "kind": "end", "stops": [self.FACT]}
        for m in (dict(menu(1, ap=0, opts=[end]), end_stop=self.FACT), dict(menu(1, ap=2, opts=[end]))):
            c, ad = core_at(m)
            c.act(["1"] if "end_stop" not in m else ["end"])
            self.assertEqual(len(ad.answers), 1, m)
        both = [end, {"code": "2", "label": "move", "kind": "move", "x": 1, "z": 1}]
        c, ad = core_at(menu(1, ap=2, opts=both))
        self.assertIn(self.FACT, c.act(["1"]))
        self.assertEqual(ad.answers, [])


class TestEfficiency(unittest.TestCase):
    TER = [{"name": "Noxious Fleshgardens", "x": 7, "z": 2, "r": 3, "skills": ["Hazardous 3"]}]

    def test_terrain_once_a_game_and_on_request(self):
        ad = Fake([menu(1)])
        ad.view_data = view(terrain=self.TER)
        c = Core(ad)
        self.assertIn("Noxious Fleshgardens @(7,2)", c.state("full"))
        second = c.state("full!")
        ad.view_data = view(terrain=self.TER, round=3)  # something new, so the full state is not "unchanged"
        third = c.state("full")
        self.assertIn("R3 ", third)
        self.assertNotIn("Noxious Fleshgardens @(7,2)", third)
        self.assertIn("TERRAIN: as listed before", third)
        self.assertIn("Noxious Fleshgardens @(7,2)", second)  # 'full!' sends it all again
        self.assertIn("Noxious Fleshgardens @(7,2)", c.state("terrain"))

    def test_deck_end_only_its_changed_parts(self):
        c = Core(Fake([]))
        c.round_now = 6
        a = "DECK END (R13 Refresh): kill plans this round: E6 6: no kill | held then scores nothing: 25 echo"
        self.assertEqual(c._deck_end_delta(a), a)
        self.assertIsNone(c._deck_end_delta(a))
        b = a.replace("25 echo", "22 echo")
        self.assertEqual(
            c._deck_end_delta(b),
            "DECK END (R13 Refresh): held then scores nothing: 22 echo (the other 1 parts: as before)",
        )
        c.round_now = 7
        self.assertEqual(c._deck_end_delta(b), b)  # a new round: whole

    def test_overlap_lists_are_one_line(self):
        # the Lua side's form since round 15: the overlap list in each option's `excludes`, not in its label (the old
        # "(its base overlaps option ...)" label and its OVERLAPS line are gone); one NOT TOGETHER line names the pair
        opts = [
            {"code": "1", "label": "place Tarok Beast", "x": 1, "z": 1, "excludes": ["2"]},
            {"code": "2", "label": "place Tarok Beast", "x": 1.5, "z": 1, "excludes": ["1"]},
        ]
        out = Core(Fake([prompt(1, "deploy_place", opts)])).wait_for_turn(1)
        self.assertIn("\nNOT TOGETHER (bases overlap): 1 with 2\n", out)

    def test_rules_print_each_skill_text_once(self):
        class Cards(Fake):
            def query(self, op, **kw):
                self.queries.append((op, kw))
                if kw.get("name") == "Power":
                    return {"name": "Power", "type": "skill", "text": "level 1: +1 POW"}
                return {"name": "Horned Helmet", "type": "attachment", "cost": 2, "text": "[skills: Power]"}

        out = Core(Cards([])).rules("Horned Helmet")
        self.assertIn("\n  Power: level 1: +1 POW", out)
        ad = Fake([])
        ad.query_reply["card"] = {"name": "X", "type": "unit", "text": "[skills: Power] | SKILLS: Power: +1 POW"}
        self.assertEqual(Core(ad).rules("X").count("+1 POW"), 1)
        self.assertEqual(len(ad.queries), 1)

        class Fallback(Fake):  # a skill lookup answered with another card's text is not the skill's text
            def query(self, op, **kw):
                if kw.get("name") == "Power":
                    return {"name": "Horned Helmet", "type": "attachment", "text": "a different text"}
                return {"name": "Horned Helmet", "type": "attachment", "cost": 2, "text": "[skills: Power]"}

        self.assertNotIn("a different text", Core(Fallback([])).rules("Horned Helmet"))


class TestLuaRound15Fields(unittest.TestCase):
    """The field names the round-15 Lua side sends (docs/dev/agent_bridge.md, "Round 15 -- the Lua side")."""

    def place(self):
        pr = prompt(1, "deploy_place", [{"code": "1", "label": "place Sestinar", "kind": "place", "x": 3, "z": 4}])
        pr["staged"] = [{"idx": 1, "card": "Sestinar"}]
        pr["staged_idx"] = 1
        return pr

    def test_check_place_stops_refused_and_the_card_name(self):
        c, ad = core_at(
            self.place(), check_place={"ok": True, "facts": "engaged with E6", "stops": ["worth 9: 31 -> 40"]}
        )
        out = c.act(["place 2.5,-1.7"])
        self.assertEqual(ad.answers, [])
        self.assertIn("(2.5,-1.7): worth 9: 31 -> 40", out)
        self.assertIn(("check_place", {"target": [2.5, -1.7], "name": "Sestinar"}), ad.queries)
        c, ad = core_at(self.place(), check_place={"ok": True, "refused": "standee base overlaps obstacle X"})
        self.assertIn("cannot take the unit: standee base overlaps obstacle X", c.act(["place 2.5,-1.7"]))
        self.assertEqual(ad.answers, [])
        c, ad = core_at(self.place(), check_place={"ok": True, "stops": {}})  # an empty Lua table: no stop
        c.act(["place 2.5,-1.7"])
        self.assertEqual(len(ad.answers), 1)

    def test_auto_answerable_row(self):
        p = prompt(
            1,
            "price_of_devotion",
            [{"code": "1", "label": "target M2", "auto_answerable": True}, {"code": "2", "label": "cancel"}],
        )
        ad = Fake([p, menu(2)])
        Core(ad).wait_for_turn(1)
        self.assertEqual(ad.answers[0][:2], (1, "1"))

    def test_reach2_units_and_gain(self):
        rc = {"me": {"trend": "since R3: you +2, enemy +12", "reach2": "E1 10: by M3"}, "opp": {}}
        ad = Fake([menu(1)])
        ad.view_data = view(race=rc, opp=dict(VIEW["opp"], to_activate=2, to_activate_units=["E3", "E4"]))
        out = Core(ad).wait_for_turn(1)
        self.assertIn(
            "RACE FACTS: since R3: you +2, enemy +12 | no kill this round; reached by path: E1 10: by M3", out
        )
        self.assertIn("enemy 2 (E3, E4)", out)
        c, ad = core_at(menu(1), toward={"x": 1, "z": 2, "moved": 3, "left": 6, "gain": 0.3})
        c.act(["move toward E2"])
        self.assertEqual(ad.answers, [])

    def test_race_after_claims_and_seeker_risk(self):
        rc = {
            "me": {
                "mastery": 3,
                "need": 37,
                "seeker_risk": {"target": "M3", "text": "your Seeker M3 (hp 4): ONE attack by E6"},
            },
            "opp": {
                "mastery": 24,
                "need": 16,
                "claims": [{"husk": "husk_5", "by": ["E8"]}],
                "after_claims": {"mastery": 34, "need": 6},
                "defeats": [{"target": "M10", "worth": 9, "by": ["E8", "E9"], "with_claims": True}],
            },
        }
        ad = Fake([menu(1)])
        ad.view_data = view(race=rc)
        out = Core(ad).wait_for_turn(1)
        self.assertIn("end-phase claims as things stand (+10 each): husk_5 by E8; after those claims: 34, needs 6", out)
        self.assertIn("M10 9 (after the end-phase claims): E8, E9", out)
        self.assertIn("| your Seeker M3 (hp 4): ONE attack by E6", out)

    def test_one_asked_text_where_the_lua_words_it(self):
        p = dict(prompt(1, "persist", [{"code": "1", "label": "persist"}, {"code": "2", "label": "do not persist"}]))
        p["prompt"] = "Persist: exhaust M9 to survive"
        out = Core(Fake([p])).wait_for_turn(1)
        self.assertIn("ASKED: Persist: exhaust M9 to survive\n", out + "\n")
        p.pop("prompt")
        self.assertIn("ASKED: " + PROMPT_HELP["persist"], Core(Fake([p])).wait_for_turn(1))

    def test_runefold_cards_and_deck_end_key(self):
        rf = {
            "code": "3",
            "label": "runefold (from your discard: Twin Flames 3)",
            "kind": "legacy",
            "cards": ["Twin Flames"],
        }
        c, ad = core_at(menu(1, opts=[rf, {"code": "4", "label": "end activation", "kind": "end"}]))
        self.assertIn(
            "runefold offers Twin Flames now, not 'liastrum discharge'", c.act(["runefold Liastrum Discharge"])
        )
        self.assertEqual(ad.answers, [])
        c = Core(Fake([]))
        c.round_now, c.deck_end_key = 6, "k1"
        a = "DECK END (R13 Refresh): held then scores nothing: 25 echo | kill plans this round: E6 6: no kill"
        self.assertEqual(c._deck_end_delta(a), a)
        self.assertIsNone(c._deck_end_delta(a.replace("25 echo", "22 echo")))  # the key says nothing changed


SB_OPTS = [
    {"code": "1", "label": "Exhaust Striga Hunter: attack Boneclaw Raider"},
    {"code": "2", "label": "Decline", "kind": "decline"},
]


def spellbreaker(i, **kw):
    """Spellbreaker's offer as the view sends it: the generic ability_choice with the `spellbreaker` mark."""
    return dict(prompt(i, "ability_choice", SB_OPTS), spellbreaker=True, unit="M1", **kw)


class TestS206Spellbreaker(unittest.TestCase):
    """S206 (Nar'Tak stage 9): the Spellbreaker offer is keyed apart from other ability choices and helped; like
    Overwatch (declining is free) it is not NEVER_AUTO: 'end all' stops at it, and 'end all' sent at it declines."""

    def test_the_key_and_help(self):
        self.assertEqual(Core.prompt_key(spellbreaker(1)), "spellbreaker")
        self.assertEqual(Core.prompt_key(prompt(1, "ability_choice", SB_OPTS)), "ability_choice")
        self.assertIn("SPELLBREAKER", PROMPT_HELP["spellbreaker"])
        self.assertIn("cancel", PROMPT_HELP["spellbreaker"])
        self.assertNotIn("spellbreaker", NEVER_AUTO)

    def test_end_all_bang_stops_at_it_and_names_it(self):
        sel = [{"code": "1", "label": "activate M2 (Shade)"}]
        q = [
            dict(menu(1), round=3),
            dict(prompt(2, "action_select_unit", sel), round=3),
            spellbreaker(3, round=3),
            dict(menu(4, unit="M2"), round=3),
        ]
        ad = Fake(q)
        c = Core(ad)
        c.wait_for_turn(1)
        out = c.act(["end all!"])
        self.assertEqual([a[1] for a in ad.answers], ["4", "1"], out)
        self.assertIn("spellbreaker", out)

    def test_end_all_sent_at_it_declines(self):
        ad = Fake([spellbreaker(1, round=3), dict(menu(2), round=3)])
        c = Core(ad)
        c.wait_for_turn(1)
        c.act(["end all"])
        self.assertEqual(ad.answers[0][1], "2")


BB_OPTS = [
    {"code": "1", "label": "discard Healing Light", "card": "Healing Light"},
    {"code": "2", "label": "Decline", "kind": "decline"},
]


def bloodboil(i, **kw):
    """Bloodboil's offer as the view sends it: the generic optional_discard with the `bloodboil` mark."""
    return dict(prompt(i, "optional_discard", BB_OPTS), bloodboil=True, unit="M1", **kw)


class TestS207Bloodboil(unittest.TestCase):
    """S207 (Nar'Tak stage 10): the Bloodboil offer is keyed apart from the cast-cost offer and helped; 'end all!'
    may decline it (free) but a standing 'decline optional_discard' (meant for cast costs) never answers it."""

    def test_the_key_and_help(self):
        self.assertEqual(Core.prompt_key(bloodboil(1)), "bloodboil")
        self.assertEqual(Core.prompt_key(cast_cost(1)), "optional_discard")
        self.assertIn("BLOODBOIL", PROMPT_HELP["bloodboil"])
        self.assertIn("melee attack", PROMPT_HELP["bloodboil"])
        self.assertNotIn("bloodboil", NEVER_AUTO)

    def test_a_standing_decline_for_cast_costs_does_not_answer_it(self):
        o = Orders()
        o.set("decline optional_discard always")
        self.assertIsNone(o.apply(bloodboil(1)))
        self.assertEqual(o.apply(cast_cost(1))[0], "2", "control: the cast-cost offer is declined")
        o2 = Orders()
        o2.set("decline bloodboil always")
        self.assertEqual(o2.apply(bloodboil(1))[0], "2", "its own order answers it")

    def test_end_all_bang_declines_it_and_goes_on(self):
        sel = [{"code": "1", "label": "activate M2 (Shade)"}]
        q = [
            dict(menu(1), round=3),
            dict(prompt(2, "action_select_unit", sel), round=3),
            bloodboil(3, round=3),
            dict(menu(4, unit="M2"), round=3),
            dict(menu(5), round=4),
        ]
        ad = Fake(q)
        c = Core(ad)
        c.wait_for_turn(1)
        out = c.act(["end all!"])
        self.assertEqual([a[1] for a in ad.answers], ["4", "1", "2", "4"], out)
        self.assertIn("declined bloodboil", out)

    def test_end_all_sent_at_it_declines(self):
        ad = Fake([bloodboil(1, round=3), dict(menu(2), round=3)])
        c = Core(ad)
        c.wait_for_turn(1)
        c.act(["end all"])
        self.assertEqual(ad.answers[0][1], "2")


class TestS208SpeakNoEvilLine(unittest.TestCase):
    """S208 fix round (F1): the view's `speak_no_evil` (why the menu has no cast or skill rows) is one line."""

    NOTE = "Speak no Evil: spells cannot be played this activation; M1 cannot use action abilities"

    def test_the_ban_is_one_line_of_the_menu(self):
        c = Core(Fake([]))
        out = c._decision_text(dict(menu(1), speak_no_evil=self.NOTE))
        self.assertEqual([ln for ln in out.splitlines() if "Speak no Evil" in ln], ["BANNED: " + self.NOTE])

    def test_no_ban_no_line(self):
        self.assertNotIn("BANNED", Core(Fake([]))._decision_text(menu(1)))


if __name__ == "__main__":
    unittest.main()
