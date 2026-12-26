"""Round 14, the Python side (reviews 11a-11d: games v19-v22): core.py, the CLI, the handbook and the deck guides, on
the Fake adapter.

    python -m unittest scripts.agent_bridge.tests.test_r14
"""

from __future__ import annotations

import io
import sys
import unittest
from contextlib import redirect_stdout
from pathlib import Path

HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(Path(__file__).resolve().parent))
import cli  # noqa: E402
import core as _C  # noqa: E402
from core import Core, Orders, handbook_text, rules_text, seat_events  # noqa: E402
from test_core import VIEW, Fake, menu, prompt  # noqa: E402
from test_r13 import two_seat, units, view  # noqa: E402

PASS = {"code": "2", "label": "pass", "kind": "pass"}


def quiet(i, card="Endless Rage", rnd=2, **o):
    opt = dict({"code": "1", "label": f"cast {card} (2)", "kind": "swift", "card": card}, **o)
    return dict(prompt(i, "proactive_swift_window", [opt, PASS]), round=rnd)


TRIG = {"kind": "own_defeat", "unit": "M7", "text": "M7 Gateway Guardian (yours) was defeated this activation"}


class TestV1QuietPointTriggers(unittest.TestCase):
    """review11c V1 (SEVERE): a card made castable by an event wakes the seat; the line is said every round."""

    def test_a_triggered_card_wakes_with_its_trigger(self):
        ad = Fake([quiet(1, "Death Undone", trigger=TRIG), menu(2)])
        out = Core(ad).wait_for_turn(1)
        self.assertEqual(ad.answers, [])
        self.assertIn("DECISION #1 proactive_swift_window", out)
        self.assertIn("TRIGGERED", out)
        self.assertIn("M7 Gateway Guardian (yours) was defeated this activation", out)

    def test_window_triggers_field_and_the_fallback(self):
        # (a card outside the fallback list, so the field alone decides)
        d = dict(quiet(1, "Odd Swift"), window_triggers=[dict(TRIG, card="Odd Swift")])
        self.assertIsNone(Orders().apply(d))
        self.assertEqual(Orders().apply(quiet(1, "Odd Swift"))[0], "2")
        # no Lua field at all: the event-only cards still wake the seat (by name, or by the card text)
        self.assertIsNone(Orders().apply(quiet(1, "Death Undone")))
        self.assertIsNone(Orders().apply(quiet(1, "Odd Card", text="If an ally was defeated during this activation")))
        self.assertEqual(Orders().apply(quiet(1, "Endless Rage"))[0], "2")

    def test_an_untriggered_window_passes_and_is_named_once_a_round(self):
        ad = Fake([quiet(1), quiet(2), menu(3)])
        c = Core(ad)
        out = c.wait_for_turn(1)
        self.assertEqual([a[:2] for a in ad.answers], [(1, "2"), (2, "2")])
        self.assertEqual(out.count("QUIET POINTS: castable then and passed for you: Endless Rage"), 1)
        ad.queue = [quiet(4), menu(5)]
        self.assertNotIn("QUIET POINTS", c.wait_for_turn(1))  # the same round
        ad.queue = [quiet(6, rnd=3), dict(menu(7), round=3)]
        self.assertIn("QUIET POINTS: castable then and passed for you: Endless Rage", c.wait_for_turn(1))

    def test_swift_never_passes_a_triggered_window_and_says_so(self):
        ad = Fake([quiet(1, "Death Undone", trigger=TRIG), menu(2)])
        c = Core(ad)
        c.orders.set("swift death undone never")
        out = c.wait_for_turn(1)
        self.assertEqual(ad.answers[0][:2], (1, "2"))
        self.assertIn("passed Death Undone at a quiet point after its event ('swift death undone never')", out)


def swift_win(i=1, **st):
    return dict(
        prompt(
            i,
            "swift_reaction",
            [
                {"code": "1", "label": "cast Ward (3)", "kind": "swift", "card": "Ward"},
                {"code": "2", "label": "decline", "kind": "decline"},
            ],
        ),
        stakes=dict({"unit": "M3", "hp": 8, "damage": 2, "echo": 9, "mine": True}, **st),
    )


class TestItem2Guard(unittest.TestCase):
    """review11c V2 / V3, review10d X3 extended: one guard for every order kind; '!' keeps it automatic."""

    def test_swift_never_on_a_carrier_wakes_with_the_order_named(self):
        o = Orders()
        o.set("swift ward never")
        # amended in round 16 (review13a E10): the hit's damage not known (its defeat possible): held; known and not
        # lethal: the order declines it
        self.assertEqual(o.apply(swift_win(carrier=True))[0], "2")
        self.assertIsNone(o.apply(swift_win(carrier=True, damage=None)))
        self.assertIn("ORDER HELD: 'swift ward never'", o.held[1])
        self.assertIn("M3 is your relic carrier", o.held[1])
        self.assertEqual(o.apply(swift_win())[0], "2")
        o.set("swift ward never!")
        self.assertEqual(o.apply(swift_win(carrier=True))[0], "2")

    def test_the_held_line_reaches_the_seat(self):
        ad = Fake([swift_win(seeker=True, damage=None)])  # round 16 (E10): a hit whose damage is not known
        c = Core(ad)
        c.orders.set("swift ward never")
        out = c.wait_for_turn(1)
        self.assertIn("ORDER HELD: 'swift ward never'", out)
        self.assertIn("M3 is your Seeker", out)

    def test_v2_a_when_order_at_an_activation_that_can_attack_the_carrier(self):
        act = {"unit": "E7", "can_attack": ["M1"], "can_attack_carrier": True}
        w = dict(
            prompt(
                1,
                "swift_reaction",
                [
                    {"code": "1", "label": "cast Presence (2)", "kind": "swift", "card": "Presence"},
                    {"code": "2", "label": "decline", "kind": "decline"},
                ],
            ),
            swift_window={"kind": "enemy_activation_start"},
            stakes={"echo": 6, "unit": "E7", "mine": False, "carrier": False, "activation": act},
        )
        o = Orders()
        o.set("swift presence when seeker activates and can attack carrier")
        self.assertIsNone(o.apply(w))
        self.assertIn("E7 can attack a relic carrier of yours", o.held[1])
        quiet_act = dict(w, stakes=dict(w["stakes"], activation=dict(act, can_attack_carrier=False)))
        self.assertEqual(o.apply(quiet_act)[0], "2")
        o.set("swift presence when seeker activates and can attack carrier!")
        self.assertEqual(o.apply(w)[0], "2")

    def _absorb(self, **st):
        return dict(
            prompt(
                1,
                "damage_absorb",
                [
                    {"code": "1", "label": "absorb (Martyr's Vexillum)", "kind": "absorb"},
                    {"code": "2", "label": "decline", "kind": "decline"},
                ],
            ),
            stakes=dict({"unit": "M4", "hp": 2, "damage": 3, "lethal": True, "absorber": "M2"}, **st),
        )

    def test_v3_an_absorb_with_a_carrier_or_into_death_range_wakes(self):
        o = Orders()
        o.set("absorb if prevents defeat")
        o.units = {"M2": {"id": "M2", "carrier": True, "hp": 7}}
        self.assertIsNone(o.apply(self._absorb(absorber_hp=7)))
        self.assertIn("the absorber M2 is your relic carrier", o.held[1])
        o.units = {"M2": {"id": "M2", "hp": 5}}
        self.assertIsNone(o.apply(self._absorb(absorber_hp=5)))
        self.assertIn("absorbing leaves M2 at hp 2, which the same damage (3) defeats", o.held[1])
        o.units = {"M2": {"id": "M2", "hp": 10}}
        self.assertEqual(o.apply(self._absorb(absorber_hp=10))[0], "1")
        o.set("absorb if prevents defeat!")
        o.units = {"M2": {"id": "M2", "carrier": True, "hp": 7}}
        self.assertEqual(o.apply(self._absorb(absorber_hp=7))[0], "1")

    def test_decline_prompt_always_is_guarded_too(self):
        d = dict(
            prompt(1, "distract", [{"code": "1", "label": "distract"}, {"code": "2", "label": "do not distract"}]),
            stakes={"unit": "M5", "hp": 3, "damage": 5, "lethal": True},
        )
        o = Orders()
        o.set("decline distract always")
        self.assertIsNone(o.apply(d))
        self.assertIn("'decline distract always'", o.held[1])
        d2 = dict(d, stakes={"unit": "M5", "hp": 9, "damage": 2})
        self.assertEqual(o.apply(d2)[0], "2")

    def test_orders_reply_has_the_guard_and_every_kinds_windows(self):
        out = Orders().set("absorb never; retaliate always; decline soul_tethering always; claim first")
        self.assertIn("GUARD: no order answers alone", out)
        for tag in ("[damage_absorb prompts]", "[retaliation offers]", "[soul_tethering prompts]",
                    "[end_phase_claim_order]"):  # fmt: skip
            self.assertIn(tag, out)

    def test_v13_the_last_copy_is_said(self):
        w = swift_win(seeker=True, damage=6, hp=18, window="attack")
        o = Orders()
        o.set("swift ward vs seeker")
        o.hand = {"ward": 1}
        self.assertIn("your last Ward in hand", o.apply(w)[1])
        o.hand = {"ward": 2}
        self.assertNotIn("last", o.apply(w)[1])


class TestItem3Plans(unittest.TestCase):
    def test_end_all_except(self):
        sel = prompt(
            2,
            "action_select_unit",
            [{"code": "1", "label": "activate M2 (Knight)"}, {"code": "2", "label": "activate M3 (Knight)"}],
        )
        m1 = dict(menu(1), round=2)
        m3 = dict(menu(3, unit="M3"), round=2)
        sel2 = dict(prompt(4, "action_select_unit", [{"code": "1", "label": "activate M2 (Knight)"}]), round=2)
        ad = Fake([m1, dict(sel, round=2), m3, sel2])
        c = Core(ad)
        c.wait_for_turn(1)
        out = c.act(["end all except M2!"])
        self.assertEqual([a[1] for a in ad.answers], ["4", "2", "4"])
        self.assertIn("only those units are left this round", out)

    def test_move_toward_a_tiny_advance_stops(self):
        ad = Fake([menu(1)])
        ad.query_reply["toward"] = {"x": 1.1, "z": 2.0, "moved": 0.1, "left": 0.4}
        c = Core(ad)
        c.wait_for_turn(1)
        out = c.act(["move toward husk_3"])
        self.assertIn('this step moves M1 only 0.1" for 1 AP', out)
        self.assertEqual(ad.answers, [])
        ad.queue = [menu(2), menu(3, ap=1)]
        c.wait_for_turn(1)
        c.act(["move toward husk_3!"])
        self.assertEqual(len(ad.answers), 1)

    def test_a_free_move_is_not_a_tiny_paid_move(self):
        opts = [{"code": "1", "label": "move", "kind": "move", "x": 1.0, "z": 2.0, "ap": 0}]
        ad = Fake([menu(1, opts=opts + menu(1)["options"][1:]), menu(2, ap=1)])
        ad.query_reply["toward"] = {"x": 1.1, "z": 2.0, "moved": 0.1}
        c = Core(ad)
        c.wait_for_turn(1)
        c.act(["move toward husk_3"])
        self.assertEqual(len(ad.answers), 1)

    def test_y8_the_stop_names_the_landing(self):
        ad = Fake([menu(1)])
        ad.query_reply["toward"] = {"x": -2.7, "z": -1.5, "moved": 6, "stops": ["M1 ends engaged with E3"]}
        c = Core(ad)
        c.wait_for_turn(1)
        self.assertIn("this step would land at (-2.7,-1.5): M1 ends engaged with E3", c.act(["move toward husk_1"]))

    def test_v9_i_go_first_is_never_taken_by_deploy_order(self):
        # amended S181 item 1: at the deploy_order prompt the agent was SHOWN, 'I go first' can only mean 'I deploy
        # first' and is accepted (test_s181); a deploy_order a plan reaches unseen still refuses it (below)
        opts = [{"code": "1", "label": "I go first"}, {"code": "2", "label": "opponent first"}]
        bid = prompt(0, "initiative_bid_challenger", [{"code": "1", "label": "pass"}])
        ad = Fake([bid, prompt(1, "deploy_order", opts)])
        c = Core(ad)
        c.wait_for_turn(1)
        out = c.act(["pass", "I go first", "activate M1"])
        self.assertEqual([a[0] for a in ad.answers], [0])
        self.assertIn("answers the first-activator prompt", out)
        c.act(["I deploy first"])
        self.assertEqual(ad.answers[1][1], "1")

    def test_a_stale_number_refusal_names_this_prompts_form(self):
        place = prompt(2, "deploy_place", [{"code": "1", "label": "place Knight", "kind": "place", "x": 1, "z": 1}])
        ad = Fake([menu(1), place])
        c = Core(ad)
        c.wait_for_turn(1)
        out = c.act(["end", "1"])
        self.assertIn("this deploy_place prompt, shown below", out)
        self.assertIn("'place <card> X,Z'", out)
        self.assertIn("DECISION #2 deploy_place", out)

    def test_the_auto_activated_next_unit_is_said(self):
        ad = Fake([menu(1), menu(2, unit="M4")])
        c = Core(ad)
        c.wait_for_turn(1)
        out = c.act(["end"])
        self.assertIn("M4's activation has started: the unit choice had one answer", out)

    def test_rules_two_words_from_the_cli(self):
        sent = {}

        def fake_call(port, fn, a, tf):
            sent.update(a)
            return "ok"

        old = cli.call
        cli.call = fake_call
        try:

            class Out(io.StringIO):
                def reconfigure(self, **kw):
                    pass

            with redirect_stdout(Out()):
                cli.main(["rules", "Horned", "Helmet"])
        finally:
            cli.call = old
        self.assertEqual(sent["topic"], "Horned Helmet")

    def test_rules_skill_texts_and_section_bodies(self):
        ad = Fake([])
        ad.query_reply["card"] = {"name": "Horned Helmet", "type": "attachment", "cost": 2, "text": "[skills: Power]"}
        out = Core(ad).rules("Horned Helmet")
        # AMENDED round 15 (item 0): the Fake answers the skill query with the parent card itself; that reply is not
        # Power's text and is no longer printed under Power's name (test_r15 covers a real per-skill reply)
        self.assertNotIn("\n  Power:", out)
        self.assertIn('Within 1" and in LoE', rules_text("nearby").splitlines()[0])
        self.assertIn("###", rules_text("Defeating"))


class TestQ4AndQ6(unittest.TestCase):
    def test_q4_a_generic_decline_stops_at_an_unseen_carrier_prompt(self):
        absorb = dict(
            prompt(
                2,
                "damage_absorb",
                [
                    {"code": "1", "label": "absorb", "kind": "absorb"},
                    {"code": "2", "label": "decline", "kind": "decline"},
                ],
            ),
            # amended in round 16 (review13a E10): a lethal hit (a known non-lethal one on a carrier is not guarded)
            stakes={"unit": "M3", "hp": 5, "damage": 5, "carrier": True},
        )
        sw = prompt(1, "swift_reaction", [{"code": "1", "label": "decline", "kind": "decline"}])
        ad = Fake([sw, absorb])
        c = Core(ad)
        c.wait_for_turn(1)
        out = c.act(["decline", "decline"])
        self.assertEqual([a[0] for a in ad.answers], [1])
        self.assertIn("a damage_absorb prompt this plan has not seen opened", out)
        self.assertIn("step 1 'decline': 1 (at swift_reaction)", out)

    def test_q6_end_all_bang_declines_soul_tethering_and_says_it_once(self):
        st = [{"code": "1", "label": "Umberland Shade"}, {"code": "2", "label": "decline", "kind": "decline"}]
        sel = [{"code": "1", "label": "activate M2 (Shade)"}]
        q = [
            dict(menu(1), round=3),
            dict(prompt(2, "action_select_unit", sel), round=3),
            dict(prompt(3, "soul_tethering", st), round=3, unit="M2"),
            dict(menu(4, unit="M2"), round=3),
            dict(prompt(5, "action_select_unit", [{"code": "1", "label": "activate M3 (Shade)"}]), round=3),
            dict(prompt(6, "soul_tethering", st), round=3, unit="M3"),
            dict(menu(7, unit="M3"), round=3),
            dict(menu(8), round=4),
        ]
        ad = Fake(q)
        c = Core(ad)
        c.wait_for_turn(1)
        out = c.act(["end all!"])
        self.assertEqual([a[1] for a in ad.answers], ["4", "1", "2", "4", "1", "2", "4"])
        self.assertEqual(out.count("declined soul_tethering"), 1)


class TestText(unittest.TestCase):
    def test_q2_alarm_behind_at_a_shared_short_refresh_after_a_gain(self):
        clock = {
            "me": {"deck": 8, "need": 2, "short_round": 13},
            "opp": {"deck": 8, "need": 2, "short_round": 13},
            "first_short": "both",
            "both_short_round": 13,
        }
        # AMENDED S319 (triage7 item 1): the deck end's words only within 2 rounds of it; R11 (was R9) for the R13 Refresh
        ad = Fake([dict(menu(1), round=11)])
        ad.view_data = view(round=11, clock=clock, me=dict(VIEW["me"], mastery=26), opp=dict(VIEW["opp"], mastery=34))
        c = Core(ad)
        c.mastery_by_round = {9: 23, 10: 26}
        self.assertIn("!!! DECK: you and the enemy come up short at the R13 Refresh", c.wait_for_turn(1))

    def test_q19_rounds_left_and_the_new_deck_end_facts(self):
        rc = {
            "me": {
                "mastery": 26,
                "net_needed": 9,
                "attackable": [{"target": "E16", "worth": 5, "by": ["M2"], "kill": 25}],
                "spell_kills": ["Unmake kills E16 (4 hp)"],
                "two_round": "E3 carrier by M5, M7",
                "held": {"echo": 41},
            },
            "opp": {"mastery": 34},
        }
        # S163 (live drive 1, L3): the DECK END block now shows only while the clock is against the seat (core's
        # _deck_against, the Lua side's condition); the fixture gains the `both_short_round` AB.clock always sends
        # with first_short "both" (behind: 3 to the enemy's 5 in VIEW)
        clock = {
            "me": {"deck": 8, "short_round": 13},
            "opp": {"deck": 8, "short_round": 13},
            "first_short": "both",
            "both_short_round": 13,
        }
        # AMENDED S319 (triage7 item 1): the deck end's words only within 2 rounds of it; R11 (was R9) for the R13 Refresh
        ad = Fake([dict(menu(1), round=11)])
        ad.view_data = view(round=11, race=rc, clock=clock)
        out = Core(ad).wait_for_turn(1)
        de = next(x for x in out.splitlines() if x.startswith("DECK END"))
        self.assertIn("R11: 2 rounds left to score (R11-R12)", de)
        self.assertIn("E16 5: M2 kill 25%", de)
        self.assertIn("castable kills: Unmake kills E16 (4 hp)", de)
        self.assertIn("within two rounds of moves: E3 carrier by M5, M7", de)

    def test_40_rule_once(self):
        ad = Fake([menu(1), menu(2, ap=1), menu(3, ap=0)])
        ad.view_data = view(me=dict(VIEW["me"], mastery=45))
        c = Core(ad)
        self.assertIn("40+: you 45/40: the round still has to end", c.wait_for_turn(1))
        self.assertNotIn("40+:", c.act(["move 1,2"]))

    def test_q13_the_enemy_swift_cost_ap(self):
        ap_menu = dict(menu(3, ap=1), events=["[swift] Blue casts Curse of Lethargy"])
        sel = prompt(1, "action_select_unit", [{"code": "1", "label": "activate M1 (Knight)"}])
        c, ad = two_seat([sel, ap_menu], {1}, view(units=units(active="M1")))
        c.wait_for_turn(1)
        out = c.act(["activate M1", "cast Fireball on E1", "move 1,2"])
        self.assertIn("the enemy reacted: [swift] Blue (enemy) casts Curse of Lethargy; M1 AP 2 -> 1", out)
        self.assertIn("NOT CARRIED OUT (2)", out)
        self.assertNotIn("ECHO", out)  # the cast was not carried out: nothing to say about echo

    def test_opponent_refused_moves_are_left_out(self):
        ev = [
            "[OPP] E1 (Priest): move to (1.0,2.0)",
            "Invalid move: path blocked -- no path within 8",
            "[OPP] action_choose_action -> move to (3.0,2.0)",
            "Move clamped to SPD limit",
            "Invalid move: exceeds speed",
            "[OPP] action_choose_action -> skill Pray",
            "Invalid move: destination overlaps obstacle X",  # the seat's own refusal (no [OPP] line before it)
        ]
        out = seat_events(ev, "player1")
        self.assertEqual(
            out,
            [
                "[OPP] E1 (Priest):",
                "[OPP] action_choose_action -> skill Pray",
                "Invalid move: destination overlaps obstacle X",
            ],
        )

    def test_dead_fallback_labels_are_hidden(self):
        opts = [{"code": "1", "label": "deployment_zone"}, {"code": "2", "label": "first option"},
                {"code": "3", "label": "initiative"}]  # fmt: skip
        out = Core(Fake([prompt(1, "setup_bid_choice", opts)])).wait_for_turn(1)
        self.assertIn("OPTIONS: 1=deployment_zone | 3=initiative", out)

    def test_concurrent_immaterial_and_the_claim_order_with_one_side_claiming(self):
        ct = dict(prompt(1, "concurrent_trigger_order", [{"code": "1", "label": "A"}, {"code": "2", "label": "B"}]))
        ad = Fake([dict(ct, immaterial=True), menu(2)])
        out = Core(ad).wait_for_turn(1)
        self.assertEqual(ad.answers[0][:2], (1, "1"))
        self.assertIn("the order changes nothing", out)
        ad2 = Fake([ct])
        self.assertIn("concurrent_trigger_order", Core(ad2).wait_for_turn(1))  # not marked: the agent's
        co = prompt(
            1, "end_phase_claim_order", [{"code": "1", "label": "claim first"}, {"code": "2", "label": "claim second"}]
        )
        ad3 = Fake([co, menu(2)])
        ad3.view_data = view(race={"me": {"claims": []}, "opp": {"claims": [{"husk": "husk_1", "by": ["E3"]}]}})
        out3 = Core(ad3).wait_for_turn(1)
        self.assertEqual(ad3.answers[0][:2], (1, "1"))
        self.assertIn("only the enemy has a claim", out3)

    def test_carriers_and_husks_only_when_their_facts_change(self):
        c1 = "M1 carrier: its defeat gives the enemy +7, you -10; a husk at (1.3,-3): not denied; attackable this round by E3"
        c2 = "M2 carrier: its defeat gives the enemy +9, you -10; a husk at (2.7,-1.3): not denied; not attackable this round"
        rc = {"me": {"mastery": 3}, "opp": {"mastery": 5, "carriers": [{"text": c1}, {"text": c2}]}}
        h = {"id": "husk_1", "x": 1, "z": 1, "mine_rim": 3, "enemy_rim": 5}
        h2 = {"id": "husk_2", "x": 5, "z": 5, "mine_rim": 6, "enemy_rim": 2}
        ad = Fake([menu(1), menu(2, ap=1), menu(3, ap=0), menu(4, ap=0)])
        ad.view_data = view(race=rc, husks=[h, h2])
        c = Core(ad)
        c.wait_for_turn(1)
        ad.view_data = view(race=rc, husks=[dict(h, mine_rim=2.5), h2])  # a distance only
        out = c.act(["move 1,2"])
        self.assertNotIn("HUSKS", out)
        self.assertNotIn("CARRIERS", out)
        rc2 = {
            "me": {"mastery": 3},
            "opp": {"mastery": 5, "carriers": [{"text": c1.replace("by E3", "by E3, E4")}, {"text": c2}]},
        }
        ad.view_data = view(race=rc2, husks=[dict(h, mine=["M1"]), h2])
        out = c.act(["move 1,2"])
        self.assertIn("CARRIERS: M1 carrier: attackable this round by E3, E4 (the other 1: as before)", out)
        self.assertIn("HUSKS: husk_1@(1,1) open", out)
        self.assertIn("YOU CAN CLAIM with M1 (the other 1 open: as before)", out)
        full = c.state("full")
        self.assertIn(c2, full)
        self.assertIn("husk_2@(5,5)", full)


class TestLuaFields(unittest.TestCase):
    """The Lua side's round-14 fields (docs/dev/agent_bridge.md, Round 14 -- the Lua side), read defensively."""

    def test_keys_kills_reach2_legacy_known(self):
        h = {"id": "husk_1", "x": 1, "z": 1, "mine_rim": 3, "key": "k1"}
        car = {"text": "M1 carrier: its defeat gives the enemy +7, you -10; not attackable this round", "key": "c1"}
        rc = {
            "me": {
                "mastery": 20,
                "net_needed": 9,
                "kills": [{"target": "E3", "kill": 25, "text": "E3 25% (0% if Andravon)"}],
                "reach2": "E3 carrier by M5",
                "alarm": {"round": 13, "rounds_left": 4},
            },
            "opp": {"mastery": 29, "carriers": [car]},
        }
        me = dict(VIEW["me"], legacy={"card": "Storm's Eye", "skills": [{"name": "Brutal Charge", "text": "+2 POW"}]})
        op = dict(VIEW["opp"], known_cards=[{"card": "Cataclysmic Blast", "text": "Cataclysmic Blast (on top)"}])
        ad = Fake([dict(menu(1), round=9), dict(menu(2, ap=1), round=9)])
        ad.view_data = view(round=9, race=rc, husks=[h], me=me, opp=op)
        c = Core(ad)
        out = c.wait_for_turn(1)
        de = next(x for x in out.splitlines() if x.startswith("DECK END"))
        self.assertIn("kill plans this round: E3 25% (0% if Andravon)", de)
        self.assertIn("no kill this round; reached by path: E3 carrier by M5", de)
        self.assertIn("R9: 4 rounds left to score", de)
        self.assertIn("LEGACY Storm's Eye: Brutal Charge: +2 POW", out)
        self.assertIn("ENEMY CARDS KNOWN (public): Cataclysmic Blast (on top)", out)
        # the keys decide: a text change with the same key is no change
        car2 = dict(car, text=car["text"].replace("+7", "+8"))
        ad.view_data = view(
            round=9, race=dict(rc, opp=dict(rc["opp"], carriers=[car2])), husks=[dict(h, mine_rim=1, could=["E5"])]
        )
        out2 = c.act(["move 1,2"])
        self.assertNotIn("CARRIERS", out2)
        self.assertNotIn("HUSKS", out2)


class TestDocs(unittest.TestCase):
    def test_handbook_facts_not_advice(self):
        hb = (
            handbook_text()
            + "\n"
            + "\n".join(
                (_C.HELP_DEPLOY, _C.HELP_ITEMS, _C.HELP_END_ALL, _C.HELP_GRANT, _C.HELP_TARGETS, _C.HELP_ORDERS)
            )
        )  # S292 (H1): the syntax blocks moved out of HANDBOOK.md are shown at their prompts / the orders reply

        self.assertNotIn("bid your cheapest card", hb)
        for s in ("EVERY bid card is", "so also at 0 AP", "`move ... [0AP]`", "Persist", "`end all except M1`",
                  "ORDER HELD", "returns to your Seeker zone"):  # fmt: skip
            self.assertIn(s, hb)
        self.assertLess(len((HERE / "HANDBOOK.md").read_text(encoding="utf-8")), 38307)

    def test_decks_name_brutal_charge_and_the_quiet_point_cards(self):
        d = (HERE / "DECKS.md").read_text(encoding="utf-8")
        self.assertIn('Brutal Charge: "While performing a charge', d)
        self.assertIn("only at the quiet point right after your unit's defeat", d)


class TestLiveDrive1DeckAlarm(unittest.TestCase):
    """S163 (live drive 1, L3): the agent's first view (setup, 0-0, both decks 30) printed a DECK END block. The block
    and the `!!! DECK` alarm show only while the clock is against the seat (Core._deck_against, the Lua side's
    AB.race_deck_end condition): never in setup; short first; or behind at a shared short Refresh."""

    BOTH = {
        "me": {"deck": 30, "need": 2, "short_round": 13},
        "opp": {"deck": 30, "need": 2, "short_round": 13},
        "first_short": "both",
        "margin_rounds": 0,
        "both_short_round": 13,
    }
    # what the Lua side sent before S163 at a level 0-0 start (the live first view's block)
    RACE = {
        "me": {"mastery": 0, "need": 40, "net_needed": 1, "attackable": [], "held": {"echo": 25, "cards": 7}},
        "opp": {"mastery": 0, "need": 40},
    }

    def _out(self, phase, m, o, clock=None, rnd=1):
        ad = Fake([dict(menu(1), round=rnd)])
        ad.view_data = view(
            round=rnd,
            phase=phase,
            clock=clock or self.BOTH,
            race=self.RACE,
            me=dict(VIEW["me"], mastery=m),
            opp=dict(VIEW["opp"], mastery=o),
        )
        return Core(ad).wait_for_turn(1)

    def test_setup_level_start_has_neither(self):
        out = self._out("setup", 0, 0)
        self.assertNotIn("DECK END", out)
        self.assertNotIn("!!! DECK:", out)
        # AMENDED S319 (triage7 item 1): the deck end's words only within 2 rounds of it; at setup the R13 Refresh is far: the neutral line
        self.assertNotIn("R13", out)
        self.assertIn("DECK CLOCK (2/Refresh): you deck 30 | enemy deck 30", out)

    def test_level_after_scoring_is_the_plain_clock(self):
        out = self._out("action", 12, 12, rnd=11)
        # AMENDED round 16 (review13d H1, the ten-round 20-20 standoff): LEVEL at a shared short Refresh gets the alarm
        # and the DECK END facts
        self.assertIn("DECK END", out)
        self.assertIn("!!! DECK:", out)
        self.assertIn("(mastery now: you 12, enemy 12)", out)

    def test_behind_at_a_shared_refresh_and_short_first_keep_it(self):
        # AMENDED S319 (triage7 item 1): the deck end's words only within 2 rounds of it; R11 (was R4 and R2) for the R13 Refresh
        out = self._out("action", 11, 12, rnd=11)
        self.assertIn("!!! DECK: you and the enemy come up short at the R13 Refresh", out)
        self.assertIn("DECK END", out)
        first = dict(self.BOTH, first_short="me", both_short_round=None, margin_rounds=1)
        out2 = self._out("action", 0, 0, clock=first, rnd=11)
        self.assertIn("!!! DECK: you come up short at the R13 Refresh before the enemy", out2)
        self.assertIn("DECK END", out2)
        # short first, but in setup: nothing yet (no unit on the board, nothing can be scored)
        out3 = self._out("setup", 0, 0, clock=first, rnd=1)
        self.assertNotIn("!!! DECK:", out3)
        self.assertNotIn("DECK END", out3)


if __name__ == "__main__":
    unittest.main()
