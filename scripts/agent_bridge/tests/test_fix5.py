"""Fix round 5 (the review of fix round 4: scratchpad review s4_connector F1-F9, s4_drift D1 / D7 / D9): one_defeat_to_40
at the decisive moment, pact_line's floor at 0, the Spirit Master pre-check after a charge, the ECHO line across a
Refresh on the game's own cast lines, a refused swift order, the AFTER line, summary.layers, the GAINS husk words.

python -m unittest scripts.agent_bridge.tests.test_fix5
"""

from __future__ import annotations

import copy
import os
import sys
import unittest
from pathlib import Path
from unittest import mock

HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(Path(__file__).resolve().parent))
import core as C  # noqa: E402
from core import Core  # noqa: E402
from test_core import Fake, menu, prompt  # noqa: E402
from test_fix4 import (  # noqa: E402
    ABSORB_OPTS,
    TestNamedDoNotStep,
    TestPactLine,
    TestSpiritMasterBeforeActivating,
    _p,
    _units,
)
from test_strategy import NO_ENTRY, On, hint_lines, view  # noqa: E402

# the game's own cast lines (h3a_s8 out/219.txt): no "(you)", the seat's colour only
PACT_RAW = [
    "[spell] Red casts Pact of Demise (channel) on M5 (Brighthold Custodian), E1 (Twinblades Skirmisher)",
    "Red casts Pact of Demise on Brighthold Custodian, Twinblades Skirmisher.",
]
# h3p_s2 out/581.txt, 583.txt, 589.txt: Echo of Sarstan, its reveal, the free Somber Surrender
SARSTAN_RAW = [
    "[swift] Red casts Echo of Sarstan",
    "[Echo of Sarstan] player1 reveals Somber Surrender.",
    "[swift] Red casts Somber Surrender on M8 (Tragedy of Greed), M7 (Tragedy of the Wronged)",
    "Red casts Somber Surrender on Tragedy of Greed, Tragedy of the Wronged.",
    "[heal] M7 (Tragedy of the Wronged) 2 -> 5 (healed 3, Somber Surrender)",
]


class TestOneDefeatAtTheDecisiveMoment(On):
    """F1: the fact fired at the enemy 30 (Griza's +10 reaches 40) and then never again: at 38, when every defeat
    ends the game, nothing showed. F5: each card staged at a deploy prompt spent the hint's game cap."""

    def setUp(self):
        super().setUp()
        self.only("one_defeat_to_40")

    def at(self, opp, rnd):
        v = view(rnd=rnd)
        v["opp"]["mastery"], v["me"]["mastery"] = opp, 20
        v["units"][0].update(defeat="defeat: enemy +3")
        v["units"].append({"id": "M2", "card": "Griza, Lingering Wound", "mine": True, "seeker": True, "hp": 14,
                           "max_hp": 14, "x": 6, "z": 6, "defeat": "defeat: enemy +10, you -10 (back to your "
                           "Seeker zone)"})  # fmt: skip
        return v

    def test_said_again_when_every_defeat_ends_it_not_every_round(self):
        c = self.core([menu(i) for i in range(1, 7)], self.at(30, 3))
        got = hint_lines(c.wait_for_turn(1))
        self.assertEqual(len(got), 1)
        self.assertIn("only M2 of yours reaches it", got[0])
        for opp, rnd, n in ((30, 4, 0), (31, 5, 0), (38, 6, 1), (38, 7, 0), (39, 8, 0)):
            c.adapter.queue.pop(0)
            c.adapter.view_data = self.at(opp, rnd)
            got = hint_lines(c.wait_for_turn(1))
            self.assertEqual(len(got), n, (opp, rnd, got))
            if n:
                self.assertIn("one defeat of your M1 (Knight, +3) gives the enemy 41", got[0])
                self.assertNotIn("not every unit", got[0])

    def test_a_cheaper_unit_with_as_many_units_reaching(self):
        # R3 at 30: M2 and M3 (+10 each) reach it, M1 (+3) not; R4: M3 is gone and the enemy is at 38: still two units
        # reach it (M1, M2), every one now, the cheapest +3
        v = self.at(30, 3)
        v["units"].append({"id": "M3", "card": "Epher, the Setting Sun", "mine": True, "hp": 21, "max_hp": 21, "x": 8,
                           "z": 8, "defeat": "defeat: enemy +10"})  # fmt: skip
        c = self.core([menu(1), menu(2)], v)
        self.assertIn("only M2, M3 of yours reach it", hint_lines(c.wait_for_turn(1))[0])
        c.adapter.queue.pop(0)
        c.adapter.view_data = self.at(38, 4)
        got = hint_lines(c.wait_for_turn(1))
        self.assertEqual(len(got), 1, got)
        self.assertIn("one defeat of your M1 (Knight, +3) gives the enemy 41", got[0])

    def test_deploy_facts_spend_no_game_cap(self):
        v = self.at(35, 8)
        v["phase"] = "deploy"
        cards = ("Disgraced Kinship", "Tragedy of Greed", "Barrow Defiler", "Revalis Penitent")
        q = [menu(1)]
        for k, card in enumerate(cards):
            opts = [{"code": "1", "kind": "place", "card": card, "label": f"place {card}@(11.4,-3.8)",
                     "text": "its defeat gives the enemy 5: 35 -> 40; (40 or more)"},
                    {"code": "2", "kind": "done", "label": "done"}]  # fmt: skip
            q.append({"status": "decision", "id": 10 + k, "seat": "player1", "type": "deploy_place", "options": opts})
        q.append(menu(30))
        c = self.core(q, v)
        self.assertEqual(len(hint_lines(c.wait_for_turn(1))), 1, "the standing fact (M2 +10)")
        for card in cards:
            c.adapter.queue.pop(0)
            got = hint_lines(c.wait_for_turn(1))
            self.assertEqual(len(got), 1, card)
            self.assertIn(f"the {card} you are placing", got[0])
        # the standing fact keeps its game cap: worse at 38 (every unit), it is said
        c.adapter.queue.pop(0)
        c.adapter.view_data = self.at(38, 9)
        got = hint_lines(c.wait_for_turn(1))
        self.assertEqual(len(got), 1, got)
        self.assertIn("one defeat of your M1 (Knight, +3)", got[0])
        self.assertEqual(c.summary()["hints"], {"one_defeat_to_40": 2, "one_defeat_to_40 (deploy)": 4})

    def test_a_floored_carrier_loss_in_the_carriers_list(self):
        v = self.at(35, 3)
        v["me"]["mastery"] = 4
        v["units"][0].update(carrier=True, defeat="defeat: enemy +3, you -4 (10, never below 0)")
        got = hint_lines(self.core([menu(1)], v).wait_for_turn(1))
        self.assertIn("carriers: M1 (+3, carrier: its owner -4)", got[0])


class TestPactFloor(On):
    """F2: a carrier's loss is floored at 0 (combat.lua, AB.floored_loss), in the engine's order (spells.lua
    pact_of_demise: the ally's defeat, then the enemy's). Words: the Lua AB.defeat_words shapes; the records hold
    the unfloored ones ("defeat: enemy +3, you -10", "defeat: you +6, enemy -10"), no floored one was recorded."""

    def setUp(self):
        super().setUp()
        self.only("pact_line")

    def test_own_carrier_under_10(self):
        # the reviewer's board: own mastery 3; true net 6 - 6 + 10 - 3 = +7
        v = TestPactLine.pact_view(self)
        v["me"]["mastery"], v["opp"]["mastery"] = 3, 20
        v["units"][0]["defeat"] = "defeat: enemy +6, you -3 (10, never below 0)"
        v["units"][1]["defeat"] = "defeat: you +6, enemy -10"
        got = hint_lines(self.core([menu(1)], v).wait_for_turn(1))
        self.assertEqual(len(got), 1, got)
        self.assertIn("M1 carries a relic: you -3 (10, never below 0), a husk at (0,0) where it stood", got[0])
        self.assertTrue(got[0].endswith("net +7 for you"), got)

    def test_enemy_carrier_after_the_allys_defeat(self):
        # the enemy at 2: the ally's defeat first gives it 3 (2 -> 5), then its carrier's defeat costs it 5
        v = TestPactLine.pact_view(self)
        v["me"]["mastery"], v["opp"]["mastery"] = 20, 2
        v["units"][0].update(carrier=False, traits=["basic", "Spirit"], defeat="defeat: enemy +3")
        v["units"][1]["defeat"] = "defeat: you +6, enemy -2 (10, never below 0)"
        got = hint_lines(self.core([menu(1)], v).wait_for_turn(1))
        self.assertEqual(len(got), 1, got)
        self.assertIn("E1 carries a relic: the enemy -5 (10, never below 0), a husk at (1.2,0) where it stood", got[0])
        self.assertIn("net +8 for you", got[0])

    def test_both_over_10_as_recorded(self):
        v = TestPactLine.pact_view(self)
        v["me"]["mastery"], v["opp"]["mastery"] = 13, 13
        v["units"][0]["defeat"] = "defeat: enemy +3, you -10"
        v["units"][1]["defeat"] = "defeat: you +6, enemy -10"
        got = hint_lines(self.core([menu(1)], v).wait_for_turn(1))
        self.assertIn("you +6, the enemy +3; E1 carries a relic: the enemy -10, a husk", got[0])
        self.assertIn("M1 carries a relic: you -10, a husk", got[0])
        self.assertIn("net +3 for you", got[0])
        self.assertNotIn("never below 0", got[0])

    def test_a_spirit_carriers_husk_lies_where_its_action_ends(self):
        # D7: the Last Wail action moves the Spirit first
        v = TestPactLine.pact_view(self)
        v["me"]["mastery"], v["opp"]["mastery"] = 13, 13
        v["units"][0]["traits"] = ["basic", "Spirit"]
        got = hint_lines(self.core([menu(1)], v).wait_for_turn(1))
        self.assertIn("M1 carries a relic: you -10, a husk where its Last Wail action ends (it stands at (0,0) now)",
                      got[0])  # fmt: skip
        self.assertNotIn("(0,0) where it stood", got[0])


class TestSpiritMasterAfterACharge(unittest.TestCase):
    """F3: the guide's own recipe (a Spirit sent in first, the master after it) was stopped on the view read before
    the plan; and the Spirit's own Reach does not exempt it (the recorded case, b3p_s5: Epher, Reach 3)."""

    def test_a_plan_whose_charge_engages_the_spirit_goes_on(self):
        v = TestSpiritMasterBeforeActivating.plan_view(None, [])
        sel1 = prompt(77, "action_select_unit", [{"code": "1", "label": "activate M4 (Epher, the Setting Sun)"},
                                                 {"code": "2", "label": "activate M2 (Griza, Lingering Wound)"}])  # fmt: skip
        m4 = menu(78, unit="M4", opts=[{"code": "1", "label": "charge E3 (Conclave Scholar)", "kind": "charge",
                                        "target": "E3"}, {"code": "2", "label": "end activation", "kind": "end"}])  # fmt: skip
        m4b = menu(79, unit="M4", ap=0, opts=[{"code": "1", "label": "end activation", "kind": "end"}])
        sel2 = prompt(80, "action_select_unit", [{"code": "1", "label": "activate M2 (Griza, Lingering Wound)"}])
        m2 = menu(81, unit="M2", opts=[{"code": "1", "label": "skill Spirit Master", "kind": "skill",
                                        "skill": "Spirit Master"}, {"code": "2", "label": "end activation",
                                        "kind": "end"}])  # fmt: skip
        ad = Fake([sel1, m4, m4b, sel2, m2])
        ad.view_data = v
        c = Core(ad)
        c.wait_for_turn(1)
        out = c.act(["activate M4", "charge E3", "end", "activate M2", "skill Spirit Master on M4, E3"])
        self.assertNotIn("STOPPED before step 4", out)
        self.assertIn(80, [a[0] for a in ad.answers], out)

    def test_the_spirits_own_reach_does_not_exempt_it(self):
        v = TestSpiritMasterBeforeActivating.plan_view(None, [])
        v["units"][1]["skills"] = "Reach 3, Last Wail"
        ad, out = TestSpiritMasterBeforeActivating.run_plan(None, v)
        self.assertEqual(ad.answers, [], out)
        self.assertIn("M4 is not engaged with E3", out)


class TestEchoAcrossTheRefreshRaw(unittest.TestCase):
    """D1: the ECHO line across a Refresh never fired in a game: the game sends "[spell] Red casts ...", not
    "(you)". F7: a free cast cost its printed echo."""

    def core(self):
        c = Core(Fake([]))
        c.seat, c.round_now = "player1", 5
        return c

    def test_the_recorded_line(self):
        out = self.core()._echo_across_refresh(4, 12, 4, PACT_RAW)
        self.assertEqual(
            out,
            "ECHO 4 -> 2 (spent 2: Pact of Demise), then 2 -> 12 (+10 after the cast: R4 ended and the R5 Refresh came "
            "in this plan)",
        )
        # the other seat's cast is not this seat's
        self.assertIsNone(self.core()._echo_across_refresh(4, 12, 4, [x.replace("Red", "Blue") for x in PACT_RAW]))

    def test_a_free_cast_costs_nothing(self):
        out = self.core()._echo_across_refresh(3, 10, 4, SARSTAN_RAW)
        self.assertEqual(
            out,
            "ECHO 3 -> 0 (spent 3: Echo of Sarstan, Somber Surrender (free)), then 0 -> 10 (+10 after the cast: R4 "
            "ended and the R5 Refresh came in this plan)",
        )
        # a reveal by a card that does not play it free frees nothing (the record's "[Call the Fallen] player2 reveals
        # Fleshripper." shape, this seat and a spell put in)
        other = [x.replace("[Echo of Sarstan]", "[Call the Fallen]") for x in SARSTAN_RAW]
        self.assertIsNone(self.core()._echo_across_refresh(3, 10, 4, other), "3 - 6 < 0: no figure")
        # another seat's reveal frees nothing of this seat's
        other = [x.replace("player1 reveals", "player2 reveals") for x in SARSTAN_RAW]
        self.assertIsNone(self.core()._echo_across_refresh(3, 10, 4, other), "3 - 6 < 0: no figure")

    def test_a_cost_paid_with_health(self):
        # b3a records: "[Soul Sacrifice] Griza, Lingering Wound takes 2 damage instead of 2 echo for Deadly Bargain."
        evs = [
            "[spell] Red casts Deadly Bargain (channel) on M3 (Brighthold Custodian)",
            "[Soul Sacrifice] Griza, Lingering Wound takes 2 damage instead of 2 echo for Deadly Bargain.",
            "Red casts Deadly Bargain on Brighthold Custodian.",
        ]
        out = self.core()._echo_across_refresh(4, 14, 4, evs)
        self.assertTrue(out.startswith("ECHO 4 -> 4 (spent 0: Deadly Bargain (paid with health)), then 4 -> 14"), out)

    def test_a_raised_price(self):
        # the cast's own line with Disruptor's price (spells.lua cast_line: " (" .. cost_note .. ")")
        evs = [PACT_RAW[0], "Red casts Pact of Demise on Brighthold Custodian, Twinblades Skirmisher (price 3: 2 + 1 "
               "from E2's Disruptor)."]  # fmt: skip
        out = self.core()._echo_across_refresh(4, 11, 4, evs)
        self.assertTrue(out.startswith("ECHO 4 -> 1 (spent 3: Pact of Demise (price 3))"), out)


class TestRefusedSwiftOrderKeepsTheStandingOne(unittest.TestCase):
    """F6: 'if carrier' then a refused 'if lethal' of the same card left no order at all."""

    def test_kept(self):
        o = C.Orders()
        o.set("swift Rush of Salvation if carrier")
        out = o.set("swift Rush of Salvation if lethal")
        self.assertIn("REFUSED", out)
        self.assertEqual(o.swift_if.get("rush of salvation"), [("carrier",)])
        self.assertIn("swift rush of salvation if carrier", out.split("\n")[0])
        # the refused line is not kept: a later order does not bring its REFUSED back
        out = o.set("reserve 2")
        self.assertNotIn("REFUSED", out)
        self.assertNotIn("if lethal", " ".join(x for v in o.kinds.values() for x in v))
        self.assertEqual(o.swift_if.get("rush of salvation"), [("carrier",)])

    def test_a_not_understood_line_keeps_it_too(self):
        o = C.Orders()
        o.set("swift Rush of Salvation if carrier")
        o.set("swift Rush of Salvation if sometimes")
        self.assertEqual(o.swift_if.get("rush of salvation"), [("carrier",)])

    def test_an_accepted_line_still_replaces(self):
        o = C.Orders()
        o.set("swift Rush of Salvation if carrier")
        o.set("swift Rush of Salvation if seeker")
        self.assertEqual(o.swift_if.get("rush of salvation"), [("seeker",)])
        # one accepted and one refused line of the kind sent together: the accepted one replaces the standing one
        o = C.Orders()
        o.set("swift Rush of Salvation if carrier")
        out = o.set("swift Rush of Salvation if seeker; swift Rush of Salvation if lethal")
        self.assertIn("REFUSED", out)
        self.assertNotIn("if carrier", out.split("\n")[0])
        self.assertEqual(o.swift_if.get("rush of salvation"), [("seeker",)])


class TestAfterLineCases(unittest.TestCase):
    """F8: the AFTER line's "not settled ... the damage past the absorber" with no absorber, and "Caldera's Fist may
    still add 2" after an absorb that took the whole hit (the Lua sets protected_hp_after_fist only when damage goes
    past the absorber)."""

    def run_answer(self, d, nxt, hp_after, events=(), step="1"):
        after = view()
        after["units"] = _units(
            {"id": "M1", "card": "Tragedy of the Wronged", "mine": True, "hp": hp_after, "max_hp": 10, "x": 1, "z": 1},
            {"id": "M3", "card": "Brighthold Custodian", "mine": True, "hp": 1, "max_hp": 10, "x": 2, "z": 1},
            {"id": "E1", "card": "Auric Evenhand", "mine": False, "hp": 20, "max_hp": 20, "x": 3, "z": 1},
        )

        def on_answer(dec, code, value, ad):
            ad.view_data = after
            return {"delivered": code, "events": list(events), "next": nxt}

        ad = Fake([d], on_answer=on_answer)
        ad.view_data = copy.deepcopy(after)
        ad.view_data["units"][0]["hp"] = d["stakes"]["hp"]
        c = Core(ad)
        c.wait_for_turn(1)
        return c.act([step])

    WAIL = staticmethod(lambda unit: _p(73, "last_wail", [{"code": "1", "label": "last_wail: one action of up to 2 AP, "
                                                          "then it is removed"}, {"code": "2", "label": "decline (it is "
                                                          "removed now)"}], unit=unit))  # fmt: skip

    def test_no_absorber(self):
        st = {"unit": "M1", "hp": 6, "worth": 7, "damage": 3, "attacker": "E1"}
        d = _p(72, "swift_reaction", [{"code": "1", "label": "decline", "kind": "decline"}], stakes=st)
        out = self.run_answer(d, self.WAIL("M3"), 6)
        self.assertIn("AFTER YOUR swift_reaction ANSWER: M1 hp 6 -> 6 (unchanged so far: M3's Last Wail comes first",
                      out)  # fmt: skip
        self.assertNotIn("past the absorber", out)

    def test_the_stake_units_own_last_wail(self):
        st = {"unit": "M1", "hp": 6, "damage": 6, "attacker": "E1", "absorber": "M3", "absorber_hp": 2}
        d = _p(72, "damage_absorb", ABSORB_OPTS, unit="E1", stakes=st)
        out = self.run_answer(d, self.WAIL("M1"), 6)
        self.assertNotIn("not settled yet", out)

    def test_the_whole_hit_absorbed(self):
        st = {"unit": "M1", "hp": 6, "damage": 4, "attacker": "E1", "absorber": "M3", "absorber_hp": 8,
              "absorbed": 4, "absorber_hp_after": 4, "protected_hp_after": 6, "fist": 2}  # fmt: skip
        d = _p(72, "damage_absorb", ABSORB_OPTS, unit="E1", stakes=st)
        out = self.run_answer(d, menu(74), 6)
        self.assertIn("AFTER YOUR damage_absorb ANSWER: M1 hp 6 -> 6 (unchanged: the absorber took the whole hit)", out)
        self.assertNotIn("Caldera's Fist may still be used", out)
        out = self.run_answer(d, self.WAIL("M3"), 6)
        self.assertNotIn("not settled yet", out)
        # declined: the stakes' absorb figures say nothing of what happened
        out = self.run_answer(d, menu(74), 6, step="2")
        self.assertNotIn("the absorber took the whole hit", out)

    def test_the_absorb_guard_needs_the_fist_to_defeat(self):
        # pa > 0 and pf > 0: the Fist's +2 does not defeat; nothing to say about it
        st = {"unit": "M1", "hp": 9, "damage": 5, "attacker": "E1", "absorber": "M3", "absorber_hp": 8, "absorbed": 1,
              "absorber_hp_after": 7, "protected_hp_after": 5, "protected_hp_after_fist": 3, "fist": 2, "mine": True}  # fmt: skip
        ad = Fake([_p(2, "damage_absorb", ABSORB_OPTS, unit="E1", stakes=st)])
        c = Core(ad)
        c.set_orders("absorb always")
        out = c.wait_for_turn(1)
        self.assertNotIn("unless Caldera's Fist", out)
        self.assertEqual([a[0] for a in ad.answers], [2], "answered by the order")


class TestDoNotStepNotALabel(unittest.TestCase):
    """Gap: a 'do not ...' step that is NOT one of the unseen prompt's labels still stops as a generic step."""

    def test_stops(self):
        sw = prompt(1, "swift_reaction", [{"code": "1", "label": "decline", "kind": "decline"}])
        imm = TestNamedDoNotStep.imm(None, 2)
        imm["options"] = [{"code": "1", "label": "ignore"}, {"code": "2", "label": "do not ignore (the spell lands)"}]
        ad = Fake([sw, imm])
        c = Core(ad)
        c.wait_for_turn(1)
        # the step picks option 2 by its words, but is not the label word for word
        out = c.act(["decline", "do not ignore"])
        self.assertEqual([a[1] for a in ad.answers], ["1"], out)
        self.assertIn("not with a generic step", out)


class TestLayers(On):
    """F9: summary.layers says what ran, not what the switch says."""

    def test_what_ran(self):
        c = Core(Fake([]))
        c.my_seeker = NO_ENTRY
        lay = c.summary()["layers"]
        self.assertFalse(lay["seeker_layer"], "a Seeker without a STRATEGY entry has no layer")
        self.assertEqual(lay["seeker_hints"], [])
        c.my_seeker = "griza"
        lay = c.summary()["layers"]
        self.assertTrue(lay["seeker_layer"])
        self.assertTrue(lay["seeker_hints"])
        with mock.patch.dict(os.environ, {"AGENT_BRIDGE_HINTS_OFF": "seeker,low_health"}):
            lay = c.summary()["layers"]
            self.assertTrue(lay["seeker_layer"], "the round card still runs")
            self.assertEqual(lay["seeker_hints"], [])
            self.assertTrue(lay["general_hints"])
            self.assertEqual(lay["general_hints_off"], ["low_health"])
            self.assertEqual(lay["hints_off"], ["low_health", "seeker"])
        # the Core's own switch (a re-paired session keeps it), not the environment now
        with mock.patch.dict(os.environ, {"AGENT_BRIDGE_STRATEGY": "0"}):
            self.assertTrue(c.summary()["layers"]["seeker_layer"])


class TestLeavesSeveralHusks(unittest.TestCase):
    """D7: the Lua text's tail ("unless another unit of yours denies it then") and, with two husks, the claim said for
    both (AB.leaves_sole_husks joins them with "; ")."""

    def test_two(self):
        t = (
            "M1 leaves husk_6 (E2, E9 in claim range); husk_7 (E3 in claim range), which it alone holds back now: from "
            "there the enemy's claims there open, +20 at the end phase (the enemy 5 -> 25) unless another unit of yours "
            "denies them then"
        )
        self.assertEqual(
            C._leaves_husk_words({"leaves_husk": t}),
            "; its move leaves husk_6 (E2, E9) and husk_7 (E3) to the enemy's claim: +20 at the end phase (the enemy "
            "5 -> 25) unless another unit of yours denies them then",
        )

    def test_one(self):
        t = (
            "E2 leaves husk_6 (M1 in claim range), which it alone holds back now: from there your claim there opens, +10 "
            "at the end phase (you 5 -> 15) unless another unit of theirs denies it then"
        )
        self.assertEqual(
            C._leaves_husk_words({"leaves_husk": t}),
            "; its move leaves husk_6 to your claim (M1): +10 at the end phase (you 5 -> 15) unless another unit of "
            "theirs denies it then",
        )


class TestViewBuilderFields(unittest.TestCase):
    """The view builder's fix round 5 fields (lua/agent_view.lua): stakes.after_reaction.damage_fist / lethal_by_fist
    (Caldera's Fist resolves after Distract, on the 1 left); the Fist's figures include the destroyed item's share, so
    no flat +2 is said; `kill` every defence, `kill_unabsorbed` all but Protection, `kill_nofist` all but the Fist."""

    def test_lethal_by_the_fist_after_distract(self):
        st = {"unit": "M1", "hp": 3, "damage": 6, "after_reaction": {"name": "Distract", "damage": 1, "hp": 3,
              "damage_fist": 3, "lethal": True, "lethal_by_fist": True}}  # fmt: skip
        t = Core._after_reaction_text(st)
        self.assertEqual(
            t,
            "; after Distract: 1 damage (a critical graze) on hp 3, it survives at 2; with Caldera's Fist used then: 3 "
            "damage, LETHAL with Caldera's Fist",
        )
        self.assertNotIn("still LETHAL", t)
        st["after_reaction"].update(damage_fist=2, lethal=None, lethal_by_fist=None)
        self.assertEqual(
            Core._after_reaction_text(st),
            "; after Distract: 1 damage (a critical graze) on hp 3, it survives at 2; with Caldera's Fist used then: 2 "
            "damage, it survives at 1",
        )
        # without the Fist: as before
        st["after_reaction"] = {"name": "Distract", "damage": 1, "hp": 1, "lethal": True}
        self.assertEqual(
            Core._after_reaction_text(st), "; after Distract: 1 damage (a critical graze) on hp 1, still LETHAL"
        )

    def test_no_flat_plus_two(self):
        src = (HERE / "core.py").read_text(encoding="utf-8")
        for words in ("Caldera's Fist (+2)", "Fist adds 2", "Fist's +2 on the rest", "may still add 2"):
            self.assertNotIn(words, src)

    def test_each_bracket_leaves_out_one_defence(self):
        row = {"unit": "M4", "target": "E1", "kind": "melee", "n": 1, "kill": 30, "absorbers": ["E4"],
               "kill_unabsorbed": 50, "fist": 1, "kill_nofist": 45}  # fmt: skip
        self.assertEqual(
            C._kill_words(row),
            "kill 30% while E4 absorbs (50% if not) with Caldera's Fist used (1 item on E1; 45% if not)",
        )


if __name__ == "__main__":
    unittest.main()
