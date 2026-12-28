"""S292 fix round: the connector and text findings of the ring-fix review (R_connector.md C1-C9, R_drift.md X4,
R_view.md V6, R_text.md T1-T10, the owner's answers of 2026-12-24).

python -m unittest scripts.agent_bridge.tests.test_s292_fixround
"""

from __future__ import annotations

import json
import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(Path(__file__).resolve().parent))
import core as C  # noqa: E402
from core import Core, Orders  # noqa: E402
from test_core import VIEW, Fake, menu, prompt  # noqa: E402

HANDBOOK = (HERE / "HANDBOOK.md").read_text(encoding="utf-8")
DECKS_MD = (HERE / "DECKS.md").read_text(encoding="utf-8")


def flat(t: str) -> str:
    return " ".join(t.split())


def section(key: str) -> str:
    return flat(DECKS_MD.split(f"## {key}\n", 1)[1].split("\n## ", 1)[0])


def core_at(dec, more=(), view_data=None, **replies):
    ad = Fake([dec, *more, menu(99)])
    if view_data is not None:
        ad.view_data = view_data
    ad.query_reply.update(replies)
    c = Core(ad)
    c.wait_for_turn(1)
    return c, ad


# ---------------------------------------------------------------------------------------------- connector


class TestC1EnemyWithinIsTheEnginesAnswer(unittest.TestCase):
    """An enemy 0.9" from a husk with no line of effect does not stand nearby: the view's `enemy_within` false is
    final; the rounded rim is read only when the key is missing (an older view)."""

    SHORT = [{"husk": "husk_1", "text": 'M7 has 1 AP; husk_1 is 1.5" away'}]

    def texts(self, **husk):
        v = json.loads(json.dumps(VIEW))
        v["husks"] = [dict({"id": "husk_1", "x": 0, "z": 0, "enemy_rim": 0.9}, **husk)]
        c = Core(Fake([menu(1)]))
        c._view_lines(v)
        m = menu(1, unit="M7")
        m["husk_short"] = self.SHORT
        return c._husk_short_texts(m, stop=True), c._husk_short_texts(m)

    def test_false_is_final_the_stop_is_made(self):
        stop, said = self.texts(enemy_within=False)
        self.assertEqual(stop, [self.SHORT[0]["text"]])
        self.assertNotIn("an enemy is within 1", said[0])

    def test_true_means_no_stop(self):
        stop, said = self.texts(enemy_within=True)
        self.assertEqual(stop, [])
        self.assertIn('an enemy is within 1" of husk_1 now', said[0])

    def test_an_older_view_without_the_key_reads_the_rim(self):
        stop, _ = self.texts()
        self.assertEqual(stop, [])


class TestC3CurlyApostrophes(unittest.TestCase):
    def test_a_curly_apostrophe_is_the_straight_one(self):
        curly = Orders().set("swift Dreadheart’s Presence when any activates")
        self.assertNotIn("REFUSED", curly)
        self.assertEqual(curly, Orders().set("swift Dreadheart's Presence when any activates"))


class TestC4ClosedInStopsOnlyAMove(unittest.TestCase):
    def run_plan(self, plan):
        v = json.loads(json.dumps(VIEW))
        v["me"]["closed_in"] = [
            {"id": "M2", "text": "M2: closed in: no legal move found of its SPD 6", "kind": "closed"}
        ]
        units = prompt(1, "action_select_unit", [{"code": "1", "label": "activate M1", "unit": "M1"},
                                                 {"code": "2", "label": "activate M2", "unit": "M2"}])  # fmt: skip
        c, ad = core_at(units, more=[menu(2, unit="M2")], view_data=v)
        return c.act(plan), ad

    def test_an_attack_next_is_not_stopped(self):
        out, ad = self.run_plan(["activate M2", "attack E1"])
        self.assertNotIn("is CLOSED IN", out)
        self.assertEqual(ad.answers[0][1], "2", out)

    def test_a_move_next_still_stops(self):
        out, ad = self.run_plan(["activate M2", "move 3,4"])
        self.assertIn("M2 is CLOSED IN", out)
        self.assertEqual(ad.answers, [], out)


class TestC5APointAtTheActionMenu(unittest.TestCase):
    def test_a_bare_point_is_not_a_paid_move(self):
        c = Core(Fake([menu(1)]))
        c.wait_for_turn(1)
        for step in ("3,4", "at 3,4"):
            code, value, err = c._match_step(step, menu(1), True)
            self.assertEqual((code, value), (None, None), step)
            self.assertIn("'move 3,4' moves there", err, step)

    def test_a_typed_move_still_moves(self):
        c = Core(Fake([menu(1)]))
        c.wait_for_turn(1)
        c.adapter.query_reply["check_move"] = {"valid": True}
        code, value, err = c._match_step("move 3,4", menu(1), True)
        self.assertIsNone(err)


class TestC6PlainHelpSaidOnce(unittest.TestCase):
    def test_the_plain_asked_line_does_not_come_back(self):
        d = prompt(1, "action_select_spell_target", [{"code": "1", "label": "target E1", "target": "E1"}])
        c = Core(Fake([d]))
        first = c._decision_text(d)
        self.assertIn(C.PROMPT_HELP["action_select_spell_target"], first)
        second = c._decision_text(dict(d, id=2))
        self.assertNotIn(C.PROMPT_HELP["action_select_spell_target"], second)


class TestC7IfOrderWithNoReachDataWakes(unittest.TestCase):
    def test_no_can_attack_list_wakes_you(self):
        from test_s292_orders import core as ocore
        from test_s292_orders import window

        w = window(False, can_attack=["M3"])
        del w["activating"]["can_attack"]
        self.assertIsNone(ocore("swift lobotomy if carrier").orders.apply(w))
        # control: with the list (no carrier reachable) the window is declined as before
        r = ocore("swift lobotomy if carrier").orders.apply(window(False, can_attack=["M3"]))
        self.assertEqual(r[0], "2")


class TestC8HelpAgainInANewGame(unittest.TestCase):
    def test_order_forms_and_end_all_after_a_new_game(self):
        c = Core(Fake([]))
        self.assertIn("ORDER FORMS", c.set_orders("absorb never"))
        c._end_all_run = lambda d, log, force, end_this: (d, "STOPPED in 'end all' at M2: it can attack")
        c._end_all(menu(1), [])
        c._new_game()
        self.assertIn("ORDER FORMS", c.set_orders("reserve 2"))
        c._end_all_run = lambda d, log, force, end_this: (d, "STOPPED in 'end all' at M2: it can attack")
        _, s = c._end_all(menu(1), [])
        self.assertIn("`end all except M1`", s)


class TestC9DeployHelpAtTheFirstDeployPrompt(unittest.TestCase):
    def test_deploy_order_carries_it_and_deploy_place_does_not_repeat_it(self):
        d0 = prompt(1, "deploy_order", [{"code": "1", "label": "I deploy first"},
                                        {"code": "2", "label": "I deploy second"}])  # fmt: skip
        c = Core(Fake([d0]))
        first = c._decision_text(d0)
        self.assertIn("`place near` fails", first)
        self.assertIn("`NOT TOGETHER` pairs listed points", first)
        self.assertNotIn("OVERLAPS", first)
        self.assertIn("then opens the item step", first)
        self.assertIn("a unit you deploy can be attacked before it acts", first)
        d1 = prompt(2, "deploy_place", [{"code": "1", "label": "place", "kind": "place", "x": 1.0, "z": 1.0}])
        self.assertNotIn("`place near` fails", c._decision_text(d1))


class TestMovedHelpReachesThePilot(unittest.TestCase):
    """The doc tests read HANDBOOK.md or the HELP_* constants; these check each block is shown at its first prompt."""

    def once(self, ty, block, opts=None):
        d = prompt(1, ty, opts or [{"code": "1", "label": "decline", "kind": "decline"},
                                   {"code": "2", "label": "attack E1", "kind": "attack", "target": "E1"}])  # fmt: skip
        d["unit"] = "M1"
        c = Core(Fake([d]))
        self.assertIn(block[:80], c._decision_text(d), ty)
        self.assertNotIn(block[:80], c._decision_text(dict(d, id=2)), ty)

    def test_grant(self):
        self.once("action_granted_choose", C.HELP_GRANT)

    def test_targets(self):
        self.once("action_select_skill_target", C.HELP_TARGETS)

    def test_items(self):
        self.once("deploy_equip_select", C.HELP_ITEMS, [{"code": "1", "label": "done", "kind": "done"}])


class TestX4EchoGainAnyCase(unittest.TestCase):
    CAST = "[spell] Red casts Rebounding Throw (channel) on M1 (Auric Evenhand)"
    GAIN = "Echoing: Stitched Corpse was defeated -- Red gains 2 Echo"  # templates.lua's GameLog line

    def test_echoing_is_itemised(self):
        c = Core(Fake([menu(1)]))
        c.seat = "player1"
        c.wait_for_turn(1)
        c.echo_now = 5
        out = c._plan_outcome(["cast Rebounding Throw on M1, E7"], 5, {}, "M1", menu(2), evs=[self.CAST, self.GAIN])
        self.assertIn("-2 Rebounding Throw, +2 Echoing", out)


class TestV6PlanFirstHasItsOwnStops(unittest.TestCase):
    """The husks line's first move is judged at its OWN point (check_move there: Overwatch, a husk left, the denier,
    exposure), never by the straight-line landing's stops."""

    def toward(self, **kw):
        return dict({"x": 7.4, "z": -1.6, "moved": 5.5, "plan_first": {"x": 5.23, "z": -3.14, "moves": 2}}, **kw)

    def test_the_straight_landings_stops_do_not_stop_it(self):
        tw = self.toward(stops=[{"kind": "overwatch", "text": "ends in E3's Overwatch reach at (7.4,-1.6)"}])
        c, ad = core_at(menu(1), more=[menu(2)], toward=tw, check_move={"valid": True})
        out = c.act(["move toward husk_4"])
        self.assertEqual(ad.answers[0][2], {"action": "move", "destination": [5.23, 1.1, -3.14]}, out)
        self.assertIn(("check_move", [5.23, -3.14]), [(op, kw.get("target")) for op, kw in ad.queries])

    def test_its_own_point_stops_it(self):
        cm = {"valid": True, "stops": [{"kind": "overwatch", "text": "ends in E4's Overwatch reach at (5.23,-3.14)"}]}
        c, ad = core_at(menu(1), more=[menu(2)], toward=self.toward(), check_move=cm)
        out = c.act(["move toward husk_4"])
        self.assertEqual(ad.answers, [], out)
        self.assertIn("E4's Overwatch reach", out)

    def test_leaving_a_husk_at_its_own_point_stops_it(self):
        cm = {"valid": True, "warning": "leaves husk_2's 1\" (no claim there at the End Phase)"}
        c, ad = core_at(menu(1), more=[menu(2)], toward=self.toward(), check_move=cm)
        out = c.act(["move toward husk_4"])
        self.assertEqual(ad.answers, [], out)
        self.assertIn("leaves husk_2's 1\"", out)

    def test_the_views_plan_first_stops_stop_it(self):
        # the view's real shape (agent_view.lua `plan_first.stops` / `.overwatch` / `.exposure`): the planned point's
        # own Overwatch stop, while the straight landing (the toward reply's own fields) is clean
        pf = {"x": 5.23, "z": -3.14, "moves": 2,
              "stops": [{"kind": "overwatch", "text": "ends in E4's Overwatch reach at (5.23,-3.14)"}],
              "overwatch": ["E4 (Overwatch, RNG 8): mean dmg 3.1"],
              "exposure": {"text": "EXPOSURE at (5.23,-3.14): E4 2 attacks, kills 12%"}}  # fmt: skip
        tw = {"x": 7.4, "z": -1.6, "moved": 5.5, "plan_first": pf}
        c, ad = core_at(menu(1), more=[menu(2)], toward=tw, check_move={"valid": True})
        out = c.act(["move toward husk_4"])
        self.assertEqual(ad.answers, [], out)
        self.assertIn("E4's Overwatch reach at (5.23,-3.14)", out)
        out = c.act(["move toward husk_4!"])
        self.assertEqual(len(ad.answers), 1, out)

    def test_the_views_plan_first_denier_stop_stops_it(self):
        pf = {"x": 5.23, "z": -3.14, "moves": 2,
              "denier_stop": {"text": "M3 is the last unit that denies husk_1: this move takes it out of deny reach"}}  # fmt: skip
        tw = {"x": 7.4, "z": -1.6, "moved": 5.5, "plan_first": pf}
        c, ad = core_at(menu(1), more=[menu(2)], toward=tw, check_move={"valid": True})
        out = c.act(["move toward husk_4"])
        self.assertEqual(ad.answers, [], out)
        self.assertIn("last unit that denies husk_1", out)


# ---------------------------------------------------------------------------------------------- text


class TestTextFacts(unittest.TestCase):
    hb = flat(HANDBOOK)

    def test_t1_distract_before_knockback(self):
        # owner, 2026-12-24: Distract is asked before Knockback's push
        self.assertIn(
            "It is asked before Knockback pushes: after it turns a hit into a graze, Knockback does not push, and "
            "Thunderous Devastation pushes by the damage actually dealt.",
            self.hb,
        )
        self.assertNotIn("pushes before Distract", self.hb)
        self.assertNotIn("the push stands", self.hb)
        self.assertIn("Knockback pushes before the damage", self.hb)

    def test_t2_cleave_on_any_melee_kill_but_divine_retribution(self):
        # owner, 2026-12-24 (any melee attack of the unit); decisions.md 2026-12-17 (Divine Retribution: none)
        self.assertIn(
            "Cleave fires on a kill by any melee attack of the unit, whatever granted it, in any activation; never on "
            "Divine Retribution's attack.",
            self.hb,
        )
        self.assertNotIn("Cleave fires on a kill by a granted attack too", self.hb)
        self.assertNotIn("Spellbreaker's", self.hb)

    def test_t3_nimble_exempts_its_moves_and_charges_only(self):
        self.assertIn("a Nimble unit's move or charge, or anything a Boots of Celerity bearer does", self.hb)
        self.assertNotIn("Nimble / Boots of Celerity unit", self.hb)

    def test_dreadheart_no_attack_of_any_kind(self):
        self.assertIn(
            "Dreadheart's Presence: that activation the enemy makes no attack of any kind (no retaliation, Divine "
            "Retribution, Cleave or granted attack).",
            self.hb,
        )

    def test_call_spellbound_pays_its_echo(self):
        self.assertIn("for its printed echo (offered only when you can pay; otherwise it goes to your hand)",
                      section("liena"))  # fmt: skip

    def test_t4_expropriate_condition(self):
        self.assertIn("banish a card of that spell's rank from your discard (none: no cancel) to cancel it",
                      section("jonru"))  # fmt: skip

    def test_kills_and_extra_channels(self):
        j = section("jonru")
        self.assertIn("Experiment 2's kill (attack or ability, not a spell) draws a card once per activation and "
                      "allows an extra channel", j)  # fmt: skip
        self.assertIn("Epitaph Librarian's kill in its activation casts a basic / elite spell", j)
        self.assertIn("Experiment 2's Transmuter after a kill", self.hb)

    def test_t5_no_trigger_swifts_agree(self):
        self.assertIn("is cast from your own unit's menu, and in the enemy's activation at its quiet points", self.hb)
        self.assertIn("ONLY at quiet points in the enemy's activation; in yours, on your unit's menu", C.HELP_ORDERS)

    def test_t6_quiet_point_defined(self):
        self.assertIn("quiet points (before the active unit's menu rises, where the other seat may cast a swift;",
                      self.hb)  # fmt: skip

    def test_t7_deck_clock_case(self):
        self.assertIn("or in the deck-clock case above", self.hb)
        self.assertIn("a failure for both seats (one exception below)", self.hb)

    def test_t8_t9_t10(self):
        self.assertIn("The Retribution attack is a plain attack, never Smite (FAQ)", section("sigrith"))
        self.assertIn("a graze on a Phasing ally", section("sigrith"))
        self.assertIn("+2 or -2 to that attack (the item's bonus goes too; an HP item can defeat it)", section("auric"))
        self.assertIn("never follows a paid move on the unit's own AP (a grant of up to 2 AP still can)", self.hb)

    def test_sizes(self):
        for p in DECKS_MD.split("\n## ")[1:]:
            # S344 (the owner: the text goes in whole, the cap is raised): 3,500 -> 4,000 for Jonru's deck clock line
            self.assertLessEqual(len("## " + p), 4000, p.split("\n", 1)[0])
        for key in sorted(set(C.SEEKER_CARDS.values())):
            for on in (False, True):
                n = len(C.handbook_text(key, strategy=False, plan=on, lessons=on, live=False))
                self.assertLess(n, 40_000, key)  # test_s292_handbook.REPLY_CAP


if __name__ == "__main__":
    unittest.main()
