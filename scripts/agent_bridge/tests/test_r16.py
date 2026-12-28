"""Round 16, the Python side (reviews 13a-13d: games v27-v30): core.py, the CLI, the handbook, on the Fake adapter.

python -m unittest scripts.agent_bridge.tests.test_r16
"""

from __future__ import annotations

import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(Path(__file__).resolve().parent))
import core as _C  # noqa: E402
from cli import clean_steps  # noqa: E402
from core import PROMPT_HELP, Core, Orders, clean_nudge, rules_text, seat_events  # noqa: E402
from test_core import VIEW, Fake, menu, prompt  # noqa: E402
from test_r13 import view  # noqa: E402


def core_at(dec, more=(), **replies):
    ad = Fake([dec, *more, menu(99)])
    ad.query_reply.update(replies)
    c = Core(ad)
    c.wait_for_turn(1)
    return c, ad


SHORT = 'M1 has 1 AP; husk_3 is 2.6" away: one more move reaches claim range'


def husk_menu(i, ap=1, **kw):
    m = menu(i, ap=ap, **kw)
    m["husk_short"] = [{"husk": "husk_3", "unit": "M1", "ap": ap, "rim": 2.6, "moves": 1, "text": SHORT}]
    return m


class TestG6BidWords(unittest.TestCase):
    """review13c G6 / 13b F5 / 13d H12, ruling 37: every bid card is banished whoever wins."""

    def test_the_challenger_prompt_states_the_cost(self):
        t = PROMPT_HELP["initiative_bid_challenger"]
        self.assertNotIn("lost if you lose", t)
        self.assertIn("banished whether you win or lose", t)
        self.assertIn("if the holder does not contest, your bid wins", t)
        self.assertIn("you keep your card", t)
        self.assertIn("banished whether you win or lose", PROMPT_HELP["initiative_bid_holder"])

    def test_it_reaches_the_seat(self):
        opts = [{"code": "1", "label": "bid Boar (2)", "kind": "bid"}, {"code": "2", "label": "pass", "kind": "pass"}]
        c, _ = core_at(prompt(1, "initiative_bid_challenger", opts))
        # AMENDED efficiency pass: a prompt's fixed help is shown once a game (core_at's wait showed it) and in a full
        # state; a second plain render of the same prompt no longer repeats it
        self.assertIn("banished whether you win or lose", c.state("full"))


class TestG5HuskShortFromTheMenu(unittest.TestCase):
    """review13c G5: the "one more move reaches claim range" stop at any 'end', whatever steps came before."""

    def test_an_end_after_a_cast_stops(self):
        c, ad = core_at(menu(1), more=[husk_menu(2)])
        out = c.act(["attack E1", "end"])
        self.assertIn("STOPPED before step 2: " + SHORT, out)
        self.assertEqual([a[1] for a in ad.answers], ["2"])

    def test_an_end_as_the_first_step_stops_and_bang_ends(self):
        c, ad = core_at(husk_menu(1))
        out = c.act(["end"])
        self.assertIn("STOPPED before step 1: " + SHORT, out)
        self.assertEqual(ad.answers, [])
        c.act(["end!"])
        self.assertEqual(ad.answers[0][1], "4")

    def test_end_all_stops_too(self):
        c, ad = core_at(husk_menu(1))
        self.assertIn("STOPPED before step 1: " + SHORT, c.act(["end all"]))
        self.assertEqual(ad.answers, [])

    def test_no_stop_at_0_ap_or_when_another_unit_claims_it(self):
        c, ad = core_at(husk_menu(1, ap=0))
        c.act(["end"])
        self.assertEqual(len(ad.answers), 1)
        c, ad = core_at(husk_menu(1))
        c.own_claim = {"husk_3": ["M2"]}
        c.act(["end"])
        self.assertEqual(len(ad.answers), 1)

    def test_the_menu_says_it_while_it_holds(self):
        c, _ = core_at(husk_menu(1))
        self.assertIn("CLAIM RANGE: " + SHORT, c._render(c.cur, False))


class TestE9NamedTargetNotOffered(unittest.TestCase):
    """review13a E9: 'skill Battle Cry on M4' never goes out as another target or as the plain skill silently."""

    BC = [
        {"code": "1", "label": "skill Battle Cry", "kind": "skill", "skill": "Battle Cry"},
        {
            "code": "2",
            "label": "skill Battle Cry on M3 (Crossbowman)",
            "kind": "skill",
            "skill": "Battle Cry",
            "target": "M3",
        },
        {"code": "3", "label": "end activation", "kind": "end"},
    ]
    TGT = [
        {"code": "1", "label": "target M3 (Crossbowman)", "target": "M3"},
        {"code": "2", "label": "target M6 (Knight)", "target": "M6"},
        {"code": "3", "label": "cancel", "kind": "cancel"},
    ]

    def test_the_plain_row_then_a_target_prompt_without_it_is_refused(self):
        c, ad = core_at(menu(1, opts=self.BC), more=[prompt(2, "action_select_skill_target", self.TGT)])
        out = c.act(["skill Battle Cry on M4"])
        self.assertIn("REFUSED at step 1's target ('skill Battle Cry on M4'): M4 is not among the targets", out)
        self.assertIn("target M3 (Crossbowman) | target M6 (Knight)", out)
        self.assertIn(", or cancel", out)
        self.assertEqual([a[1] for a in ad.answers], ["1"])  # the plain row only; the target prompt is left open

    def test_a_named_target_on_the_prompt_is_answered(self):
        c, ad = core_at(menu(1, opts=self.BC), more=[prompt(2, "action_select_skill_target", self.TGT)])
        c.act(["skill Battle Cry on M6"])
        self.assertEqual([a[1] for a in ad.answers], ["1", "2"])

    def test_only_per_target_rows_refuse_before_sending(self):
        opts = [o for o in self.BC if o["code"] != "1"]
        c, ad = core_at(menu(1, opts=opts))
        out = c.act(["skill Battle Cry on M4"])
        self.assertIn("M4 is not among the targets this menu offers for skill Battle Cry: M3", out)
        self.assertEqual(ad.answers, [])

    def test_a_slot_prompt_first_keeps_the_unit_waiting(self):
        spell = [{"code": "1", "label": "cast Dilemma", "kind": "spell", "card": "Dilemma"}]
        mode = prompt(
            2, "action_select_spell_slot_mode", [{"code": "1", "label": "heal"}, {"code": "2", "label": "harm"}]
        )
        c, _ = core_at(menu(1, opts=spell), more=[mode])
        c._want_target = None
        out = c.act(["cast Dilemma on M4"])
        self.assertNotIn("is not among the targets", out)


class TestE10GuardOnlyWhereADefeatIsPossible(unittest.TestCase):
    """review13a E10: Noxious Fumes ticks of 2 on a 14-hp Seeker no longer held."""

    def win(self, **st):
        opts = [
            {"code": "1", "label": "cast Ward (3)", "kind": "swift", "card": "Ward"},
            {"code": "2", "label": "decline", "kind": "decline"},
        ]
        d = prompt(1, "swift_reaction", opts)
        d["stakes"] = dict({"unit": "M4", "hp": 14, "mine": True, "seeker": True, "echo": 9}, **st)
        return d

    def test_known_non_lethal_is_declined_unknown_or_lethal_is_held(self):
        o = Orders()
        o.set("swift ward never")
        self.assertEqual(o.apply(self.win(damage=2))[0], "2")
        self.assertIsNone(o.apply(self.win()))
        self.assertIsNone(o.apply(self.win(damage=14)))  # lethal by the figures, no `lethal` flag
        self.assertIsNone(o.apply(self.win(damage=3, lethal=True)))
        self.assertEqual(o.apply(self.win(post_damage=True, took=3))[0], "2")

    def test_a_pre_written_decline_goes_through_a_non_lethal_seeker_prompt(self):
        andr = prompt(
            2,
            "andravons_protection",
            [
                {"code": "1", "label": "decline", "kind": "decline"},
                {"code": "2", "label": "Boar (2)", "kind": "discard"},
            ],
        )
        andr["stakes"] = {"unit": "M4", "hp": 14, "damage": 2, "seeker": True, "mine": True}
        sw = prompt(1, "swift_reaction", [{"code": "1", "label": "decline", "kind": "decline"}])
        c, ad = core_at(sw, more=[andr])
        c.act(["decline", "decline"])
        self.assertEqual([a[0] for a in ad.answers], [1, 2])


class TestE11ClaimRangeWords(unittest.TestCase):
    """review13a E11: "0.1" short of the goal" for a move that ended in claim range."""

    def test_husk_goal(self):
        self.assertIn('in claim range of husk_4 (0.7" rim to rim or less)', Core._left_words({"left": 0.1}, "husk_4"))
        self.assertIn('at most 1.6" short of husk_4', Core._left_words({"left": 2.0}, "husk_4"))
        self.assertIn('in claim range of husk_4 (0.8" rim to rim)', Core._left_words({"claim_rim": 0.8}, "husk_4"))
        self.assertIn('ends 0.5" short of husk_4', Core._left_words({"claim_rim": 1.5, "left": 3}, "husk_4"))
        self.assertEqual(Core._left_words({"left": 2.0}, "E3"), ', 2" short of the goal')

    def test_the_move_plan_says_it(self):
        c, _ = core_at(menu(1), toward={"x": 5.0, "z": 5.0, "moved": 5.0, "left": 0.1})
        out = c.act(["move toward husk_4"])
        self.assertIn("it ends in claim range of husk_4", out)
        self.assertNotIn("short of the goal", out)


class TestG9RoundMarker(unittest.TestCase):
    """review13c G9: a round that turns between two views of the seat is said."""

    def test_the_marker_names_mastery_claims_and_new_cards(self):
        c = Core(Fake([menu(1)]))
        c.adapter.view_data = view(round=4, me=dict(VIEW["me"], mastery=10), opp=dict(VIEW["opp"], mastery=20))
        c.wait_for_turn(1)
        hand = [{"card": "Fireball", "type": "channel", "cost": 3}, {"card": "Boar", "type": "unit", "cost": 2}]
        husks = [{"id": "husk_2", "used": True, "by": "enemy"}]
        c.adapter.view_data = view(
            round=5, me=dict(VIEW["me"], mastery=10, hand=hand), opp=dict(VIEW["opp"], mastery=30), husks=husks
        )
        out = c._render(c.cur, False)
        self.assertIn("=== ROUND 5 (since your last view R4's end phase passed", out)
        self.assertIn("mastery you 10 -> 10, enemy 20 -> 30", out)
        self.assertIn("relics claimed since: husk_2 (enemy)", out)
        self.assertIn("in your hand now, not at your last view: Boar", out)
        self.assertNotIn("=== ROUND", c._render(c.cur, False))


class TestEndDropWording(unittest.TestCase):
    def test_long_once_then_short(self):
        ad = Fake([menu(1), {"status": "waiting"}])
        c = Core(ad)
        c.wait_for_turn(1)
        out = c.act(["end", "activate M2", "end"])
        self.assertIn("after wait_for_turn shows your next unit choice", out)
        c.cur = menu(3)
        ad.queue = [c.cur, {"status": "waiting"}]
        out = c.act(["end", "activate M2"])
        self.assertIn("steps after an 'end' are dropped (the turn passed)", out)
        self.assertNotIn("after wait_for_turn shows", out)


class TestRaceWords(unittest.TestCase):
    ME = {"mastery": 33}

    def test_g7_defeats_counted_only_with_claims_that_reach_the_win_are_left_out(self):
        opp = {
            "mastery": 33,
            "need": 7,
            "after_claims": {"mastery": 43, "need": 0},
            "defeats": [
                {"target": "M1", "worth": 4, "with_claims": True, "by": ["E1"]},
                {"target": "M9", "worth": 7, "by": ["E2"]},
            ],
        }
        line = Core._race_line({"me": {"mastery": 10}, "opp": opp}, {"mastery": 10}, {"mastery": 33}, 40)
        self.assertIn("after those claims: 43, at 40 or more", line)
        self.assertNotIn("M1 4", line)
        self.assertIn("M9 7: E2", line)

    def test_f14_a_denier_clause_for_a_claimer_not_listed_is_dropped(self):
        opp = {
            "mastery": 33,
            "claims": [
                {
                    "husk": "husk_1",
                    "by": ["E6"],
                    "denied_by": ['M7 (within 1")', "M5 (engaged with E4 now) denies E4's claim only"],
                }
            ],
        }
        line = Core._race_line({"me": {}, "opp": opp}, {"mastery": 10}, {"mastery": 33}, 40)
        self.assertIn('husk_1 by E6 (deniable by M7 (within 1"))', line)
        self.assertNotIn("E4's claim only", line)


class TestEndAllNoKillAndWon(unittest.TestCase):
    """review13d H15 / review13c G8: no 'end all' stop on attacks that kill nothing; review13b F19: none at 40+."""

    def run_it(self, kills, mastery=20, opp=20, spell=()):
        ad = Fake([menu(1), menu(2, unit="M2")])
        ad.view_data = view(
            round=6,
            me=dict(VIEW["me"], mastery=mastery),
            opp=dict(VIEW["opp"], mastery=opp),
            race={"me": {"kills": kills, "spell_kills": list(spell) if kills is not None else None}, "opp": {}},
        )
        c = Core(ad)
        c.wait_for_turn(1)
        return c.act(["end all"]), ad

    def test_no_kill_one_line_no_stop(self):
        out, ad = self.run_it([{"target": "E1", "kill": 0}])
        self.assertNotIn("STOPPED in 'end all'", out)
        # AMENDED S175: the line names why no stop is made (the passive-round stop needs BEST SHOTS; none here)
        self.assertEqual(
            out.count("no kill plan or spell defeats a unit this round and the view lists no BEST SHOTS: no stop"), 1
        )
        self.assertEqual(len(ad.answers), 2)

    def test_a_kill_still_stops(self):
        out, ad = self.run_it([{"target": "E1", "kill": 40, "text": "E1 40%"}])
        self.assertIn("STOPPED in 'end all' at M1", out)
        self.assertEqual(ad.answers, [])

    def test_at_40_or_more_and_ahead_no_stop(self):
        out, _ = self.run_it(None, mastery=43, opp=20)
        self.assertNotIn("STOPPED in 'end all'", out)
        out, _ = self.run_it(None, mastery=30, opp=20)
        self.assertIn("STOPPED in 'end all' at M1", out)


class TestE8PlannedLabels(unittest.TestCase):
    def test_option_labels_and_opp_lines(self):
        opts = [
            {"code": "1", "label": "target M1", "target": "M1"},
            {"code": "2", "label": "planned M3 (Custodian)", "target": "M3"},
        ]
        c, ad = core_at(prompt(1, "action_select_spell_target", opts))
        text = c._render(c.cur, False)
        self.assertNotIn("planned", text)
        self.assertIn("2=target M3 (Custodian)", text)
        c.act(["target M3"])
        self.assertEqual(ad.answers[0][1], "2")
        lines = seat_events(
            [
                "[OPP] action_select_spell_target: planned M2 (for Pact)",
                "[OPP] action_choose_action -> end activation end",
            ]
        )
        self.assertEqual(
            lines,
            ["[OPP] action_select_spell_target: target M2 (for Pact)", "[OPP] action_choose_action -> end activation"],
        )


class TestG1UnitPick(unittest.TestCase):
    """review13c G1 / review13a E5: the unit pick's activation-damage facts, its stop, the auto-activation line."""

    def pick(self, stops=True):
        rows = [
            {
                "code": "1",
                "label": "activate M5 (Shaman)",
                "unit": "M5",
                "on_activation": "Dire 3 of E1: hp 3 -> DEFEATED (+6 to the enemy)",
            },
            {"code": "2", "label": "activate M1 (Sentinel)", "unit": "M1"},
        ]
        if stops:
            rows[0]["stops"] = ["on activation: Dire 3 of E1 defeats M5 (+6 to the enemy)"]
        return prompt(1, "action_select_unit", rows)

    def test_a_flagged_row_stops_and_bang_activates(self):
        c, ad = core_at(self.pick())
        self.assertIn("(on activation: Dire 3 of E1: hp 3 -> DEFEATED", c._render(c.cur, False))
        out = c.act(["activate M5"])
        self.assertIn("Dire 3 of E1 defeats M5", out)
        self.assertIn("nothing was sent: M5 is not activated; end the step with '!'", out)
        self.assertEqual(ad.answers, [])
        c.act(["activate M5!"])
        self.assertEqual(ad.answers[0][1], "1")

    def test_a_one_answer_pick_never_stops(self):
        one = prompt(1, "action_select_unit", [dict(self.pick()["options"][0])])
        c, ad = core_at(one)
        c.act(["activate M5"])
        self.assertEqual(ad.answers[0][1], "1")

    def test_a_forced_pick_is_said_with_its_fact(self):
        one = prompt(
            1,
            "action_select_unit",
            [
                {
                    "code": "1",
                    "label": "activate M4 (Revalis)",
                    "unit": "M4",
                    "text": "on activation: Decaying 2: hp 1 -> DEFEATED",
                }
            ],
        )
        one["forced"] = True
        out = Core(Fake([one, menu(2, unit="M4")])).wait_for_turn(1)
        self.assertIn(
            "(activate M4 (Revalis): the unit choice had one answer, so it was activated for you; on activation: Decaying 2",
            out,
        )


class TestRowsAndEcho(unittest.TestCase):
    def test_f8_price_on_cast_rows(self):
        opts = [
            {
                "code": "1",
                "label": "cast Twin Flames",
                "kind": "spell",
                "card": "Twin Flames",
                "ap": 0,
                "price": 1,
                "price_why": "2 - 1 Arcane (Starcast Halls)",
            }
        ]
        c, _ = core_at(menu(1, opts=opts))
        self.assertIn("1=cast Twin Flames [0AP] [1 echo: 2 - 1 Arcane (Starcast Halls)]", c._render(c.cur, False))

    def test_g13_echo_unchanged_after_a_cast_is_net(self):
        c, _ = core_at(menu(1))
        c.echo_now = 4
        out = c._plan_outcome(["cast Fireball"], 4, {}, "M1", menu(2))
        self.assertIn("ECHO 4 -> 4 (net 0", out)
        self.assertIn("ECHO 4 -> 4 (nothing spent)", c._plan_outcome(["cast Fireball", "cancel"], 4, {}, "M1", menu(2)))


class TestReachWords(unittest.TestCase):
    def test_a_unit_with_no_attack_is_one_line(self):
        why = 'out of range by 7.0" for an attack from here; no charge: cannot charge: unit has no melee stats'
        rows = [
            {
                "id": "E1",
                "rim": 7,
                "why": why,
                "charge_why": "cannot charge: unit has no melee stats",
                "threatens": True,
            },
            {"id": "E2", "rim": 5.8, "why": why, "charge_why": "cannot charge: unit has no melee stats"},
        ]
        c, _ = core_at(menu(1), reach={"reach": rows, "as_if": True})
        out = c.reach("M4")
        self.assertIn('no attack on any enemy (no melee stats); distances: E1 7", E2 5.8"', out)
        self.assertIn("can reach it next activation: E1", out)
        self.assertEqual(out.count("cannot charge"), 0)

    def test_the_charge_reason_once(self):
        rows = [
            {
                "id": "E1",
                "rim": 18,
                "why": "out of range; no charge: target out of charge range",
                "charge_why": "target out of charge range",
            }
        ]
        c, _ = core_at(menu(1), reach={"reach": rows})
        self.assertEqual(c.reach("M1").count("target out of charge range"), 1)


class TestRulesShort(unittest.TestCase):
    def test_glossary_alone_and_bang_in_full(self):
        t = rules_text("nearby")
        self.assertTrue(t.startswith("- **Nearby**"))
        self.assertIn("'rules nearby!'", t)
        self.assertLess(len(t), 200)
        self.assertGreater(len(rules_text("nearby!")), 200)

    def test_sections_are_cut(self):
        t = rules_text("push")
        self.assertLessEqual(len(t), 1500 + 60)
        if len(t) > 1500:
            self.assertIn("'rules push!' gives it all", t)


class TestEfficiency(unittest.TestCase):
    def swift(self, i):
        opts = [
            {
                "code": "1",
                "label": "cast Mirroring (2)",
                "kind": "swift",
                "card": "Mirroring",
                "text": "After an enemy resolves ...",
            },
            {"code": "2", "label": "decline", "kind": "decline"},
        ]
        d = prompt(i, "swift_reaction", opts)
        d["stakes"] = {"unit": "M1", "hp": 10, "damage": 1, "mine": True}
        return d

    def test_a_swift_text_once_a_game_and_the_order_note_at_the_third_decline(self):
        ad = Fake([self.swift(1), self.swift(2), self.swift(3), menu(4)])
        c = Core(ad)
        first = c.wait_for_turn(1)
        self.assertIn("After an enemy resolves", first)
        o1 = c.act(["decline"])
        self.assertNotIn("After an enemy resolves", o1)
        self.assertIn("its text as at your earlier window", o1)
        c.act(["decline"])
        o3 = c.act(["decline"])
        self.assertIn("you have declined 3 Mirroring windows by hand this game", o3)
        self.assertIn("'orders swift mirroring if lethal | carrier | seeker'", o3)  # S344 (review12 P10)

    def test_steps_line_once(self):
        ad = Fake([menu(1), menu(2), menu(3)])
        c = Core(ad)
        self.assertIn("STEPS:", c.wait_for_turn(1))
        self.assertNotIn("STEPS:", c.act(["move 1,2"]))

    def test_deployment_block_once_and_the_zone_choice(self):
        blk = 'DEPLOYMENT: a zone is a 6" quarter circle. corner 1 at (15,15), the enemy then deploys at corner 4'
        p1 = dict(
            prompt(1, "turn:placement:terrain_1", [{"code": "1", "label": "skip terrain"}]),
            info="PLACING X. " + blk + " TERRAIN PLACED SO FAR: none",
        )
        p2 = dict(
            prompt(2, "turn:placement:terrain_2", [{"code": "1", "label": "skip terrain"}]),
            info="PLACING Y. " + blk + " TERRAIN PLACED SO FAR: X",
        )
        z = dict(
            prompt(
                3,
                "deployment_zone_choice",
                [{"code": "1", "label": "corner 1 at (15,15), the enemy then deploys at corner 4"}],
            ),
            info=blk,
        )
        c = Core(Fake([p1]))
        self.assertIn("corner 1 at (15,15)", c._info_line(p1))
        self.assertIn("DEPLOYMENT: as at your last prompt (unchanged) TERRAIN PLACED SO FAR: X", c._info_line(p2))
        zi = c._info_line(z)
        self.assertIn("(each corner: its option below)", zi)
        self.assertNotIn("corner 1 at", zi)

    def test_a_second_wait_is_short(self):
        c = Core(Fake([]))
        self.assertIn("(CLI: wait)", c.wait_for_turn(1))
        self.assertEqual(c.wait_for_turn(1), "STATUS: waiting (again)")

    def test_e7_a_castable_hand_swift_missing_from_the_window(self):
        d = self.swift(1)
        ad = Fake([d])
        hand = [
            {"card": "Somber Surrender", "type": "swift", "cost": 3},
            {"card": "Mirroring", "type": "swift", "cost": 2},
        ]
        ad.view_data = view(me=dict(VIEW["me"], hand=hand, echo=5))
        out = Core(ad).wait_for_turn(1)
        self.assertIn("NOT IN THIS WINDOW: Somber Surrender (in hand and affordable", out)
        self.assertNotIn("NOT IN THIS WINDOW: Somber Surrender, Mirroring", out)
        hand2 = [{"card": "Somber Surrender", "type": "swift", "cost": 6}]
        ad2 = Fake([self.swift(1)])
        ad2.view_data = view(me=dict(VIEW["me"], hand=hand2, echo=5))
        self.assertNotIn("NOT IN THIS WINDOW", Core(ad2).wait_for_turn(1))  # not affordable: not named


class TestViewFacts(unittest.TestCase):
    def test_enemy_legacy_and_closed_in(self):
        ad = Fake([menu(1)])
        lg = {
            "card": "Runefold Gauntlet",
            "skills": [{"name": "Runefold Acquisition", "text": "cast from the discard"}],
        }
        ad.view_data = view(opp=dict(VIEW["opp"], legacy=lg), me=dict(VIEW["me"], closed_in=["M4", "M5"]))
        out = Core(ad).wait_for_turn(1)
        self.assertIn("ENEMY LEGACY Runefold Gauntlet: Runefold Acquisition: cast from the discard", out)
        self.assertIn("CLOSED IN (no legal move now): M4; M5", out)

    def test_f16_a_fact_line_said_once(self):
        c, _ = core_at(menu(1))
        c.events = ["(place at (1,2): x)", "(place at (1,2): x)", "[OPP] a", "[OPP] a"]
        self.assertEqual(c._event_lines(), ["(place at (1,2): x)", "[OPP] a", "[OPP] a"])

    def test_f15_no_minus_needed_at_40(self):
        ck = {
            "me": {"deck": 4, "need": 2, "short_round": 9},
            "opp": {"deck": 8, "need": 2, "short_round": 11},
            "first_short": "me",
        }
        ad = Fake([menu(1)])
        ad.view_data = view(round=7, me=dict(VIEW["me"], mastery=43), opp=dict(VIEW["opp"], mastery=20), clock=ck)
        out = Core(ad).wait_for_turn(1)
        self.assertNotIn("+-", out)
        self.assertIn("you are at 43, 40 or more and ahead of the enemy's 20 now", out)


class TestH1LevelSeat(unittest.TestCase):
    """review13d H1 / H2: a LEVEL seat at a shared short Refresh reads the alarm and the race at that Refresh."""

    def clock(self, rnd, m, o):
        ck = {
            "me": {"deck": 14, "need": 2, "short_round": 13},
            "opp": {"deck": 15, "need": 2, "short_round": 13},
            "first_short": "both",
            "both_short_round": 13,
        }
        rc = {"me": {"mastery": m}, "opp": {"mastery": o}}
        return view(round=rnd, me=dict(VIEW["me"], mastery=m), opp=dict(VIEW["opp"], mastery=o), clock=ck, race=rc)

    def test_level_20_20_in_round_5(self):
        ad = Fake([menu(1)])
        # AMENDED S319 (triage7 item 1): the deck end's words only within 2 rounds of it; R11 (was R5) for the R13 Refresh
        ad.view_data = self.clock(11, 20, 20)
        out = Core(ad).wait_for_turn(1)
        self.assertIn("!!! DECK: you and the enemy come up short at the R13 Refresh", out)
        self.assertIn("+1 net needed to be ahead there", out)
        self.assertIn("(+0 to draw)", out)
        self.assertNotIn(
            "at the R13 Refresh (both decks short) more mastery wins: you need +1 net to be ahead (level: a draw)", out
        )

    def test_not_at_0_0_in_round_1(self):
        ad = Fake([menu(1)])
        ad.view_data = self.clock(1, 0, 0)
        self.assertNotIn("!!! DECK:", Core(ad).wait_for_turn(1))

    def test_ahead_reads_the_enemys_need(self):
        ad = Fake([menu(1)])
        # AMENDED S319 (triage7 item 1): the deck end's words only within 2 rounds of it; R11 (was R5) for the R13 Refresh
        ad.view_data = self.clock(11, 22, 20)
        out = Core(ad).wait_for_turn(1)
        self.assertNotIn("!!! DECK:", out)
        self.assertIn("the enemy needs +3 net to be ahead (+2 to draw)", out)


class TestH4MoveAtAWrongPrompt(unittest.TestCase):
    def test_a_move_at_a_trigger_order_prompt_sends_nothing(self):
        tr = prompt(
            1,
            "concurrent_trigger_order",
            [{"code": "1", "label": "resolve next: Regeneration"}, {"code": "2", "label": "resolve next: Vexillum"}],
        )
        c, ad = core_at(tr)
        out = c.act(["move -6.0,1.6"])
        self.assertIn(
            "a concurrent_trigger_order prompt is open: answer it first ('resolve next: Regeneration' | 'resolve next: Vexillum')",
            out,
        )  # S313
        self.assertEqual(ad.answers, [])

    def test_a_granted_move_still_takes_a_point(self):
        g = dict(prompt(1, "action_granted_move", [{"code": "1", "label": "decline", "kind": "decline"}]), unit="M2")
        c, ad = core_at(g)
        c.act(["move 1,2"])
        self.assertEqual(ad.answers[0][2], {"destination": [1.0, 2.0]})


class TestSmallTools(unittest.TestCase):
    def test_clean_nudge(self):
        self.assertEqual(clean_nudge('the engine moves your point (1,2) to (1,2) (clamped to its SPD, 0" away)'), "")
        self.assertEqual(
            clean_nudge(
                'the engine moves your point (1,2) to (1,2.1) (nudged off a base, 0.1" away); M1 leaves husk_1'
            ),
            "M1 leaves husk_1",
        )
        kept = 'the engine moves your point (1,2) to (1,3) (clamped to its SPD, 1" away)'
        self.assertEqual(clean_nudge(kept), kept)

    def test_cli_steps(self):
        self.assertEqual(
            clean_steps(['"move 3.4,5"', "'cast Pact of Demise'", "end"]), ["move 3.4,5", "cast Pact of Demise", "end"]
        )
        self.assertEqual(clean_steps(['["move 1,2", "end"]']), ["move 1,2", "end"])

    def test_state_unchanged_with_no_decision(self):
        c = Core(Fake([]))
        c.cur = {"status": "waiting"}
        c.state("full")
        self.assertIn("(no decision pending)", c.state("full"))


class TestHandbookAndDecks(unittest.TestCase):
    def test_sizes_flat_and_the_new_facts(self):
        hb = (HERE / "HANDBOOK.md").read_text(encoding="utf-8")
        dk = (HERE / "DECKS.md").read_text(encoding="utf-8")
        self.assertLessEqual(len(hb.encode("utf-8")), 36355)
        # Nar'Tak stage 15 (2026-12-08): the eleventh guide (nartak, 4204 bytes) took the file from 28813 to 33017;
        # its fix round's corrections (Disruptor, Relentless, Triumph, Spotter, rng 0) to 33229. The cap keeps the
        # old slack of 569 bytes. Mad Jonru stage 13 (2026-12-09): the twelfth guide (jonru, every card of the deck,
        # 5696 bytes) took it to 38956; the same slack.
        self.assertLessEqual(len(dk.encode("utf-8")), 39557)  # S288: +32 for the December 2026 errata card texts
        # S292 (H1): the syntax blocks moved out of HANDBOOK.md are shown at their prompts / the orders reply
        hb = (
            hb
            + "\n"
            + "\n".join(
                (_C.HELP_DEPLOY, _C.HELP_ITEMS, _C.HELP_END_ALL, _C.HELP_GRANT, _C.HELP_TARGETS, _C.HELP_ORDERS)
            )
        )
        for s in (
            "`wait_for_turn` is `wait`",
            "Entrap the",
            "activating an Overwatch unit ends its Overwatch",
            "Distract:",
            "Boosting: +2 SPD",
            "+1 mastery wins",
            "a bid always costs its card",
            "Somber Surrender, with no trigger, is offered ONLY",
        ):
            self.assertIn(s, hb, s)
        ingor = dk.split("## ingor", 1)[1].split("\n## ", 1)[0]
        self.assertIn("Entrap the Mind (6) takes a non-Seeker enemy", ingor)
        self.assertIn("Bloodfeast Raptor (8): Dire 3", ingor)
        # Nar'Tak stage 15 fix round: the guide says what the rulings say
        nartak = dk.split("## nartak", 1)[1].split("\n## ", 1)[0]
        for s in (
            "(hp 16, spd 8, rng 0, def 11)",
            "two different bearers add up, the Charm on Nar'Tak himself is still 4",
            "cannot be prevented, absorbed or reduced, but Persist and Diehard still apply",
            "it takes the attachments it had that it is able to equip",
            "the Scenthound needs line of effect to that enemy, and husks and walls still block",
        ):
            self.assertIn(s, nartak, s)
        self.assertNotIn("with every attachment it had", nartak)
        # Mad Jonru stage 13 (2026-12-09): the twelfth guide says what the built rulings say (docs/decisions.md)
        jonru = dk.split("## jonru", 1)[1].split("\n## ", 1)[0]
        for s in (
            "Seeker: **Mad Jonru, Starving Maw** (hp 18, spd 5, rng 0, def 12)",
            "a Seeker may be chosen, first or other",
            "it cannot answer your own spell",
            "a prompt before a cast is committed never names the card",
            "never DEF or HP",
            "a graze (not a hit, not a critical graze)",
            "A reaction-only swift is cancelled but not replayed",
        ):
            self.assertIn(s, jonru, s)


class TestLuaRound16Fields(unittest.TestCase):
    """The round-16 Lua fields rendered: reach_point's Dash route, race decided_at / certain / opens, unit skills."""

    def test_reach_point_dash_route(self):
        opts = [
            {"code": "1", "label": "move", "kind": "move", "x": 1.0, "z": 2.0, "ap": 0},
            {"code": "2", "label": "end activation", "kind": "end"},
        ]
        rp = {"x": 3.2, "z": -5.9, "dash": {"x": 1.3, "z": -3.2}, "text": "reach: the free move (Dash) to (1.3,-3.2)"}
        c, ad = core_at(menu(1, opts=opts), more=[menu(2, opts=opts)], reach_point=rp)
        out = c.act(["move to reach E5"])
        self.assertIn("reach: the free move (Dash) to (1.3,-3.2)", out)
        self.assertEqual(ad.answers[0][2], {"action": "move", "destination": [1.3, 1.1, -3.2]})
        self.assertEqual(ad.answers[1][2], {"action": "move", "destination": [3.2, 1.1, -5.9]})

    def test_race_decided_at_certain_opens(self):
        opp = {
            "mastery": 20,
            "need": 20,
            "decided_at": {"round": 13, "need": 1},
            "certain": [{"unit": "M4", "worth": 5, "text": "M4 (Revalis): Decaying 2 defeats it (+5)"}],
            "defeats": [{"target": "M3", "worth": 2, "opens": 10, "by": ["E1"]}],
        }
        line = Core._race_line({"me": {"mastery": 20}, "opp": opp}, {"mastery": 20}, {"mastery": 20}, 40)
        self.assertIn("at the R13 Refresh (both decks short) +1 net to be ahead", line)
        # S315 (triage6 E8): due at its own activation, not "certain"
        self.assertIn(
            "due at its own activation this round (unless its owner removes it first): M4 (Revalis): Decaying 2 "
            "defeats it (+5)",
            line,
        )
        self.assertIn("your units worth 1+", line)
        self.assertIn("M3 2 (+10: the claims its defeat opens): E1", line)
        opp["defeats"][0]["at_refresh"] = True
        line = Core._race_line({"me": {"mastery": 20}, "opp": opp}, {"mastery": 20}, {"mastery": 20}, 40)
        self.assertIn("(enough only to be ahead at the shared short Refresh)", line)

    def test_g14_the_clock_leading_seat(self):
        ck = {
            "me": {"deck": 20, "need": 2, "short_round": 14},
            "opp": {"deck": 8, "need": 2, "short_round": 13},
            "first_short": "opp",
        }
        rc = {"me": {"mastery": 10}, "opp": {"mastery": 26}}
        ad = Fake([menu(1)])
        # AMENDED S319 (triage7 item 1): the deck end's words only within 2 rounds of it; R11 (was R5) for the R13 Refresh
        ad.view_data = view(
            round=11, me=dict(VIEW["me"], mastery=10), opp=dict(VIEW["opp"], mastery=26), clock=ck, race=rc
        )
        out = Core(ad).wait_for_turn(1)
        self.assertIn(
            "the enemy's deck comes up short first (R13 Refresh): that Refresh is the enemy's loss unless", out
        )
        self.assertIn("(it needs 14)", out)

    def test_h3_spell_sums(self):
        rows = [
            {
                "target": "E13",
                "text": "E13 (hp 8): Forced March 2 + Death's Call 3 ... = 9: kills",
                "left_out": ["Arcane"],
            },
            {"target": "E2", "text": "E2 sum row", "in_deck_end": True},
        ]
        ad = Fake([menu(1), menu(2)])
        ad.view_data = view(me=dict(VIEW["me"], spell_sums=rows))
        c = Core(ad)
        out = c.wait_for_turn(1)
        self.assertIn("SPELLS IN HAND, summed (your own hand): E13 (hp 8): Forced March 2", out)
        self.assertIn("E2 sum row", out)  # no DECK END block in this view: the row is said here
        self.assertIn("(spell sums leave out: Arcane)", out)
        out2 = c.act(["move 1,2"])
        self.assertNotIn("spell sums leave out", out2)
        self.assertNotIn("spell sums leave out", c.state("full"))  # once a game, full states included
        ck = {"me": {"deck": 8, "short_round": 13}, "opp": {"deck": 8, "short_round": 13}, "first_short": "both"}
        ck["both_short_round"] = 13
        rc = {"me": {"mastery": 3, "net_needed": 9, "two_round": "E3 by M5"}, "opp": {"mastery": 5}}
        # AMENDED S319 (triage7 item 1): the deck end's words only within 2 rounds of it; R11 (was R9) for the R13 Refresh
        ad2 = Fake([dict(menu(1), round=11)])
        ad2.view_data = view(round=11, me=dict(VIEW["me"], spell_sums=rows), clock=ck, race=rc)
        out3 = Core(ad2).wait_for_turn(1)
        self.assertIn("\nDECK END", out3)
        self.assertNotIn("E2 sum row", out3)  # the DECK END block carries it
        self.assertIn("E13 (hp 8)", out3)

    def test_unit_skills_on_stats(self):
        ad = Fake([menu(1)])
        us = [dict(VIEW["units"][1], skills="Clumsy, Dire 3, Flying, Hit and Run"), VIEW["units"][0]]
        ad.view_data = view(units=us)
        self.assertIn("[skills: Clumsy, Dire 3, Flying, Hit and Run]", Core(ad).wait_for_turn(1))


if __name__ == "__main__":
    unittest.main()
