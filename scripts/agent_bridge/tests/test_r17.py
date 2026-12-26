"""Round 17, the Python side (reviews 14a-14d: games v31, v34, v35, v36): core.py, the handbook, on the Fake adapter.

python -m unittest scripts.agent_bridge.tests.test_r17
"""

from __future__ import annotations

import json
import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(Path(__file__).resolve().parent))
import core as _C  # noqa: E402
from core import PROMPT_HELP, Core, Orders, scrub, stake_damage, stake_lethal  # noqa: E402
from test_core import VIEW, Fake, menu, prompt  # noqa: E402

SWIFTS = [
    {"code": "1", "label": "cast Disembody (2)", "kind": "swift", "card": "Disembody"},
    {"code": "2", "label": "decline", "kind": "decline"},
]


def view(**kw):
    v = json.loads(json.dumps(VIEW))
    v.update(kw)
    return v


def window(i, stakes, opts=None, ty="swift_reaction"):
    d = prompt(i, ty, opts or SWIFTS)
    d["stakes"] = stakes
    return d


def core_at(dec, more=(), vd=None, **replies):
    ad = Fake([dec, *more, menu(99)])
    ad.query_reply.update(replies)
    if vd is not None:
        ad.view_data = vd
    c = Core(ad)
    c.wait_for_turn(1)
    return c, ad


# the engine's hit_scored context (review14a n=272): the damage only in the result table
HIT = {
    "unit": "M1",
    "hp": 2,
    "worth": 6,
    "mine": True,
    "window": "hit_scored",
    "result": {"damage": 3, "result_type": "hit"},
}


class TestJ1LethalAtEveryWindow(unittest.TestCase):
    """review14a J1 (SEVERE): 'swift X if lethal' and the lethal GUARD read the damage at every window type."""

    def orders(self, text):
        o = Orders()
        o.set(text)
        return o

    def test_the_shared_test(self):
        self.assertEqual(stake_damage(HIT), 3)
        self.assertTrue(stake_lethal(HIT))
        self.assertTrue(stake_lethal({"hp": 4, "damage": 4}))
        self.assertFalse(stake_lethal({"hp": 5, "damage": 4}))
        self.assertTrue(stake_lethal({"hp": 9, "damage": 1, "lethal": True}))
        # a window after the damage landed: its hp is the hp after, never compared
        self.assertFalse(stake_lethal({"hp": 3, "damage": 4, "post_damage": True}))
        self.assertFalse(stake_lethal(dict(HIT, damage_prevented=True)))
        self.assertEqual(stake_damage({"damage": {"damage": 5}}), 5)

    def test_hit_scored_wakes_the_if_lethal_order(self):
        o = self.orders("swift disembody if lethal")
        self.assertIsNone(o.apply(window(1, HIT)))
        # not lethal: declined silently
        r = o.apply(window(2, dict(HIT, hp=5)))
        self.assertEqual(r[0], "2")

    def test_the_damage_field_and_dmg_n(self):
        o = self.orders("swift disembody if dmg>=3")
        self.assertIsNone(o.apply(window(1, {"unit": "M2", "hp": 9, "mine": True, "result": {"damage": 3}})))
        self.assertEqual(o.apply(window(2, {"unit": "M2", "hp": 9, "mine": True, "damage": 2}))[0], "2")

    def test_a_pre_damage_window(self):
        o = self.orders("swift disembody if lethal")
        self.assertIsNone(o.apply(window(1, {"unit": "M1", "hp": 4, "mine": True, "pre_damage": True, "damage": 4})))

    def test_the_order_itself_reads_it_where_the_guard_does_not(self):
        # 'if lethal!' keeps the guard out: the order alone must see the lethal hit and wake the agent
        o = self.orders("swift disembody if lethal!")
        self.assertIsNone(o.apply(window(1, HIT)))
        self.assertEqual(o.apply(window(2, dict(HIT, hp=5)))[0], "2")

    def test_a_lethal_hit_on_the_carrier_names_both(self):
        o = self.orders("decline swifts")
        self.assertIsNone(o.apply(window(1, dict(HIT, carrier=True))))
        self.assertIn("M1 is your relic carrier", o.held[1])

    def test_the_guard_holds_a_decline_of_a_lethal_hit(self):
        o = self.orders("decline swifts")
        self.assertIsNone(o.apply(window(1, HIT)))
        self.assertIn("LETHAL to M1 (hp 2, damage 3)", o.held[1])

    def test_absorb_and_andravon_if_prevents_defeat(self):
        ab = [{"code": "1", "label": "absorb", "kind": "absorb"}, {"code": "2", "label": "decline", "kind": "decline"}]
        o = self.orders("absorb if prevents defeat")
        st = {"unit": "M1", "hp": 4, "mine": True, "absorber": "M2", "absorber_hp": 12, "result": {"damage": 5}}
        self.assertEqual(o.apply(window(1, st, ab, "damage_absorb"))[0], "1")
        an = [
            {"code": "1", "label": "discard Ward (3)", "kind": "discard"},
            {"code": "2", "label": "decline", "kind": "decline"},
        ]
        o = self.orders("andravon if prevents defeat")
        self.assertEqual(
            o.apply(window(2, {"unit": "M1", "hp": 2, "mine": True, "damage": 3}, an, "andravons_protection"))[0], "1"
        )

    def test_a_prompt_decline_order_is_guarded_too(self):
        ev = [{"code": "1", "label": "trade"}, {"code": "2", "label": "decline", "kind": "decline"}]
        o = self.orders("decline everkeep_reliquary always")
        self.assertIsNone(o.apply(window(1, HIT, ev, "everkeep_reliquary")))

    def test_at_stake_says_lethal_and_no_table_address(self):
        st = dict(HIT, attacks_note="the attack: E4 ranged, result table: 00000217f6dd58b0")
        c, _ = core_at(window(1, st))
        out = c.wait_for_turn(1) if False else c._render(c.cur, False)
        out = scrub(out)
        self.assertIn("damage 3 (LETHAL)", out)
        self.assertNotIn("table:", out)
        self.assertIn("the attack: E4 ranged", out)


class TestJ9NearestForms(unittest.TestCase):
    def test_a_bare_carrier(self):
        out = Orders().set("swift Curse of Lethargy carrier")
        self.assertIn("NOT UNDERSTOOD: swift curse of lethargy carrier", out)
        self.assertIn("'swift Curse of Lethargy when carrier activates'", out)
        self.assertIn("'swift Curse of Lethargy vs carrier'", out)

    def test_absorb(self):
        self.assertIn("NEAREST FORMS: 'absorb never | always", Orders().set("absorb sometimes"))


V34 = [
    "[OPP] E2 (Sek'Takar, Scarred Arsonist): cast Trample Through, action_select_spell_target: E2 (Sek'Takar, Scarred "
    "Arsonist) (for Trample Through), action_select_spell_slot_position: to (1.7,-13.6) (for Trample Through)",
    "Trample Through: the shift is longer than the ally's SPD",
    "[decision] action_select_spell_slot_position: the destination was refused: that answer was refused; asked again",
    "[OPP] action_select_spell_slot_position -> to (1.8,-12.9) (for Trample Through)",
    "[decision] action_select_spell_slot_position: the destination was refused: that answer was refused; asked again",
    "[OPP] action_select_spell_slot_position -> cancel (for Trample Through)",
]


class TestM1CastsHeldUntilTheyResolve(unittest.TestCase):
    """review14d M1 (SEVERE), review14b K7, review14a (Telekinesis); rulings 33, 34, 40."""

    def lines(self, evs, own=None, c=None):
        c = c or Core(Fake([]))
        c.seat = "player1"
        return c._seat_lines(evs, own=own), c

    def test_a_cancelled_cast_leaves_nothing(self):
        out, c = self.lines(V34)
        self.assertEqual(out, [])
        self.assertEqual(c.cast_hold, {})

    def test_a_played_cast_shows_its_slots_but_not_its_refusals(self):
        out, c = self.lines(
            [
                "[OPP] E1 (Archer): move to (1,2), cast Telekinesis, action_select_spell_target: E8 (Y) (for Telekinesis)",
                "[OPP] action_select_spell_slot_position -> to (-4.5,1.7) (for Telekinesis)",
                "Telekinesis: destination overlaps obstacle Starcast Halls",
                "[decision] action_select_spell_slot_position: the destination was refused: that answer was refused; "
                "asked again",
            ]
        )
        self.assertEqual(out, ["[OPP] E1 (Archer): move to (1,2)"])
        # the next batch: the second point and the played cast
        out2, _ = self.lines(
            [
                "[OPP] action_select_spell_slot_position -> to (-3,1) (for Telekinesis)",
                "[spell] Blue casts Telekinesis (channel) on E8 (Y)",
            ],
            c=c,
        )
        text = "\n".join(out2)
        self.assertIn("[OPP] E1 (Archer): cast Telekinesis, action_select_spell_target: E8 (Y) (for Telekinesis)", text)
        self.assertIn("to (-3,1) (for Telekinesis)", text)
        self.assertNotIn("-4.5", text)
        self.assertNotIn("overlaps", text)
        self.assertNotIn("asked again", text)
        self.assertTrue(text.endswith("[spell] Blue casts Telekinesis (channel) on E8 (Y)"))

    def test_steps_after_the_played_line_are_public(self):
        evs = [
            "[spell] Blue casts Healing Light (channel) on E1 (Revenant)",
            "[OPP] action_choose_action -> cast Healing Light",
            "[OPP] action_select_spell_target -> E1 (Revenant) (for Healing Light)",
            "[OPP] E4 (Priest): move to (1,2), end",
        ]
        out, c = self.lines(evs[:3])
        self.assertEqual(out, evs[:3])  # shown at once, not held for a played line that already came
        out, c = self.lines(evs)
        self.assertEqual(out, evs)
        self.assertEqual(c.cast_hold, {})
        # a later cast of the same card is held again
        out, c = self.lines(["[OPP] action_choose_action -> cast Healing Light"], c=c)
        self.assertEqual(out, [])

    def test_a_swift_refusal_inside_the_seats_own_act(self):
        out, _ = self.lines(
            [
                "Rush of Salvation: that is not a legal move (destination overlaps E5 (Tragedy of Greed))",
                "[decision] action_select_spell_slot_position: the destination was refused: that answer was refused; "
                "asked again",
                "[swift] Red casts Rush of Salvation on E2 (Disgraced Kinship)",
            ],
            own="action_choose_action",
        )
        self.assertEqual(out, ["[swift] Red casts Rush of Salvation on E2 (Disgraced Kinship)"])

    def test_the_seats_own_refusal_stays(self):
        evs = [
            "Telekinesis: destination overlaps obstacle Starcast Halls",
            "[decision] action_select_spell_slot_position: the destination was refused: that answer was refused; "
            "asked again",
        ]
        out, _ = self.lines(evs, own="action_select_spell_slot_position")
        self.assertEqual(out, evs)

    def test_a_cast_cancelled_by_a_counter_is_public(self):
        out, _ = self.lines(
            [
                "[OPP] E1 (Z): cast Duplicate, action_select_spell_target: E1 (Z) (for Duplicate)",
                "Duplicate is cancelled -- it does not resolve",
            ]
        )
        self.assertEqual(out[0], "[OPP] E1 (Z): cast Duplicate, action_select_spell_target: E1 (Z) (for Duplicate)")

    def test_a_revealed_cast_is_not_held(self):
        # amended round 18 (ruling 40; review15b R1, review15d R1): a "[revealed]" tag no longer lets a cast step
        # through; what the card's text reveals before the cast is said alone, the cast step is held until it plays
        for ln in (
            "[OPP] chaotic_impulse -> cast Writhing Pain (revealed: Writhing Pain)  [revealed]",
            "[OPP] E1 (Boar): cast Writhing Pain [revealed]",
        ):
            out, c = self.lines([ln])
            self.assertNotIn(ln, out)
            self.assertEqual(list(c.cast_hold), ["writhing pain"])
            self.assertFalse(any("cast" in x for x in out))

    def test_a_two_seat_wait_shows_nothing_of_a_cancelled_cast(self):
        d = dict(menu(1), events=V34 + ["[OPP] E2 (Sek'Takar, Scarred Arsonist): end"])
        ad = Fake([d])
        c = Core(ad, two_seat=True)
        c.seat = "player1"
        out = c.wait_for_turn(1)
        for word in ("Trample", "asked again", "1.7,-13.6", "SPD"):
            self.assertNotIn(word, out)
        self.assertIn("[OPP] E2 (Sek'Takar, Scarred Arsonist): end", out)


DUP = [
    {"code": "1", "label": "cast Neutralizing Ward (3)", "kind": "swift", "card": "Neutralizing Ward"},
    {"code": "2", "label": "cast Neutralizing Ward (3)", "kind": "swift", "card": "Neutralizing Ward"},
    {"code": "3", "label": "decline", "kind": "decline"},
]


class TestM6CopiesOfOneCard(unittest.TestCase):
    def test_the_label_and_the_number_are_one_answer(self):
        for step in ("cast Neutralizing Ward", "1", "2"):
            c, ad = core_at(window(1, {"unit": "M1", "hp": 9, "mine": True}, DUP))
            out = c.act([step])
            self.assertNotIn("print the same label", out)
            self.assertNotIn("with its husk", out)
            self.assertEqual(len(ad.answers), 1, (step, out))

    def test_no_copy_tag_in_the_options(self):
        c, _ = core_at(window(1, {"unit": "M1", "hp": 9, "mine": True}, DUP))
        self.assertNotIn("of that label", c._render(c.cur, False))

    def test_rows_that_differ_still_refuse_without_husk_words(self):
        opts = [
            {"code": "1", "label": "target M2", "target": "M2", "card": "X"},
            {"code": "2", "label": "target M2", "target": "M3", "card": "X"},
        ]
        c, ad = core_at(prompt(1, "action_select_spell_target", opts))
        out = c.act(["target M2"])
        self.assertIn("name one by its number (1, 2) with '!'", out)
        self.assertNotIn("husk", out)
        self.assertEqual(ad.answers, [])


class TestM14Names(unittest.TestCase):
    def test_stage_a_word_inside_the_name(self):
        opts = [
            {"code": "1", "label": "stage Spellbound Bahig'udjin", "kind": "stage", "card": "Spellbound Bahig'udjin"},
            {"code": "2", "label": "stage Spellbound Gargoyle", "kind": "stage", "card": "Spellbound Gargoyle"},
            {"code": "4", "label": "stage Grim Gargoyle", "kind": "stage", "card": "Grim Gargoyle"},
            {"code": "3", "label": "done staging", "kind": "done"},
        ]
        c, ad = core_at(prompt(1, "deploy_select", opts))
        c.act(["stage Bahig"])
        self.assertEqual(ad.answers[0][1], "1")
        c, ad = core_at(prompt(1, "deploy_select", opts))
        self.assertIn("no option named", c.act(["stage Gargoyle"]))  # two match: refused, nothing sent
        self.assertEqual(ad.answers, [])

    def test_claim_with_the_brackets_left_out(self):
        opts = [
            {"code": "1", "label": "claim Reaper's Edge for M2 (Spellbound Bahig'udjin) at husk_1 (0,-1)"},
            {"code": "2", "label": "claim Reaper's Edge for M3 (Spellbound Gargoyle) at husk_1 (0,-1)"},
        ]
        c, ad = core_at(prompt(1, "relic_claim", opts))
        c.act(["claim Reaper's Edge for M2 at husk_1"])
        self.assertEqual(ad.answers[0][1], "1")

    def test_place_a_staged_card_by_a_word(self):
        d = prompt(1, "deploy_place", [{"code": "1", "label": "place", "kind": "place", "x": 1.0, "z": 1.0}])
        d["staged"] = [{"idx": 1, "card": "Spellbound Bahig'udjin"}, {"idx": 2, "card": "Knight"}]
        c, ad = core_at(d, place_near={"x": 3.0, "z": 3.0})
        c.act(["place Bahig near M1"])
        self.assertEqual(ad.answers[0][2], {"staged_idx": 1, "position": [3.0, 3.0]})


class TestJ11DeploySecond(unittest.TestCase):
    OPTS = [{"code": "1", "label": "I deploy first"}, {"code": "2", "label": "the opponent deploys first"}]

    def test_aliases(self):
        for step, code in (("the opponent deploys second", "1"), ("I deploy second", "2"), ("deploy second", "2")):
            c, ad = core_at(prompt(1, "deploy_order", self.OPTS))
            c.act([step])
            self.assertEqual(ad.answers[0][1], code, step)


class TestK13RefusedPointFacts(unittest.TestCase):
    def test_no_facts_for_a_refused_point(self):
        d = prompt(1, "deploy_place", [{"code": "1", "label": "place", "kind": "place", "x": 1.0, "z": 1.0}])
        cp = {"valid": False, "reason": "would overlap M1", "facts": ["its defeat gives the enemy 5"]}
        c, ad = core_at(d, check_place=cp)
        out = c.act(["place 4,4"])
        self.assertIn("cannot take the unit: would overlap M1", out)
        self.assertNotIn("its defeat gives", out)


class TestJ10SwapCancel(unittest.TestCase):
    def test_one_cancel_leaves_the_swap(self):
        tgt = prompt(
            1, "deploy_swap_target", [{"code": "1", "label": "M3"}, {"code": "2", "label": "cancel", "kind": "cancel"}]
        )
        src = prompt(
            2, "deploy_swap_source", [{"code": "1", "label": "M2"}, {"code": "2", "label": "cancel", "kind": "cancel"}]
        )
        eq = prompt(3, "deploy_equip_select", [{"code": "1", "label": "done"}])
        c, ad = core_at(tgt, more=[src, eq])
        out = c.act(["cancel", "done"])
        self.assertEqual([a[0] for a in ad.answers], [1, 2, 3])
        self.assertIn("the swap is left", out)


class TestL10PlaceNear(unittest.TestCase):
    def test_the_fact_and_the_units_that_have_a_point(self):
        d = prompt(1, "deploy_place", [{"code": "1", "label": "place", "kind": "place", "x": 1.0, "z": 1.0}])
        vd = view(
            units=[*VIEW["units"], {"id": "M4", "card": "Knight", "mine": True, "hp": 5, "max_hp": 5, "x": 6, "z": 6}]
        )
        ad = Fake([d])
        ad.view_data = vd

        def query(op, **kw):
            ad.queries.append((op, kw))
            if op == "place_near":
                return {"x": 7.0, "z": 7.0} if kw.get("unit") == "M4" else {"error": "no free legal point next to M3"}
            return {}

        ad.query = query
        c = Core(ad)
        c.wait_for_turn(1)
        out = c.act(["place near M3"])
        self.assertIn("no free legal point next to M3", out)
        self.assertIn("units of yours with one now: M4 ('place near M4')", out)
        self.assertNotIn("does not answer it", out)

    def test_as_a_later_step_it_names_the_point_not_the_prompt(self):
        sel = prompt(1, "deploy_select", [{"code": "1", "label": "stage Knight", "kind": "stage", "card": "Knight"}])
        d = prompt(2, "deploy_place", [{"code": "1", "label": "place", "kind": "place", "x": 1.0, "z": 1.0}])
        c, ad = core_at(sel, more=[d], place_near={"error": "no free legal point next to M3"})
        out = c.act(["stage Knight", "place near M3"])
        self.assertIn("STOPPED before step 2 ('place near M3', at deploy_place): no free legal point next to M3", out)
        self.assertNotIn("does not answer it", out)

    def test_closes_in_stops_and_bang_places(self):
        d = prompt(1, "deploy_place", [{"code": "1", "label": "place", "kind": "place", "x": 1.0, "z": 1.0}])
        c, ad = core_at(d, place_near={"x": 3.0, "z": 3.0, "closes_in": ["M1", "M2"]})
        out = c.act(["place near M1"])
        self.assertIn(  # S292 (B15): the fact holds while the unit stands there
            "closes in your M1, M2 (no legal move while this unit stands there; activate this unit first to free them)",
            out,
        )
        self.assertEqual(ad.answers, [])
        c.act(["place near M1!"])
        self.assertEqual(ad.answers[0][2], {"staged_idx": 1, "position": [3.0, 3.0]})

    def test_the_placed_unit_closed_in_itself(self):
        d = prompt(1, "deploy_place", [{"code": "1", "label": "place", "kind": "place", "x": 1.0, "z": 1.0}])
        t = "the placed unit itself would have no legal move from here"
        c, ad = core_at(d, place_near={"x": 3.0, "z": 3.0, "closes_self": True, "closes_text": t})
        self.assertIn(t, c.act(["place near M1"]))
        self.assertEqual(ad.answers, [])

    def test_a_typed_point_that_closes_in(self):
        d = prompt(1, "deploy_place", [{"code": "1", "label": "place", "kind": "place", "x": 1.0, "z": 1.0}])
        c, ad = core_at(d, check_place={"closes_in": ["M5"]})
        self.assertIn("closes in your M5", c.act(["place 4,4"]))
        self.assertEqual(ad.answers, [])


class TestM13NoWarningAfterEnd(unittest.TestCase):
    def test_an_end_with_a_legal_attack(self):
        c, _ = core_at(menu(1), more=[menu(2, unit="M2")])
        self.assertNotIn("WARNING", c.act(["end"]))


class TestMoveFacts(unittest.TestCase):
    def test_l4_the_last_denier_stops_a_move(self):
        ds = "M2 is the last unit that can deny husk_2 this round: after this move it can no longer (+10 to the enemy)"
        c, ad = core_at(menu(1), check_move={"valid": True, "denier_stop": {"text": ds}})
        out = c.act(["move 5,5"])
        self.assertIn(ds, out)
        self.assertEqual(ad.answers, [])
        c.act(["move 5,5!"])
        self.assertEqual(len(ad.answers), 1)

    def test_l3_a_melee_landing_engaged_while_a_ranged_one_is_free(self):
        rp = {
            "x": 1.0,
            "z": 2.0,
            "kind": "melee",
            "engaged": ["E1", "E2"],
            "ranged": {"x": 3.0, "z": 3.0, "engaged": []},
        }
        c, ad = core_at(menu(1), reach_point=rp)
        out = c.act(["move to reach E1"])
        self.assertIn("ENGAGED with E1, E2 there; an unengaged spot for a ranged attack exists: 'move 3,3'", out)
        self.assertEqual(ad.answers, [])
        c.act(["move to reach E1!"])
        self.assertEqual(ad.answers[0][2], {"action": "move", "destination": [1.0, 1.1, 2.0]})

    def test_l3_the_kind_is_asked(self):
        c, ad = core_at(menu(1), reach_point={"x": 1.0, "z": 2.0, "kind": "ranged"})
        c.act(["move to reach E1 ranged"])
        self.assertIn(("reach_point", {"unit": "M1", "target": "E1", "kind": "ranged"}), ad.queries)
        self.assertEqual(len(ad.answers), 1)

    def test_k1_the_dash_leg_is_checked(self):
        rp = {"x": 0.0, "z": -2.5, "dash": {"x": -5.0, "z": -2.6}, "plain": {"x": 1.5, "z": 1.0}}
        cm = {"valid": False, "reason": 'path blocked by M4 -- no path within 6"'}
        c, ad = core_at(menu(1), reach_point=rp, check_move=cm)
        out = c.act(["move to reach E1"])
        self.assertIn("its free (Dash) leg: move to (-5,-2.6) is not legal: path blocked by M4", out)
        self.assertIn("'move 1.5,1'", out)
        self.assertEqual(ad.answers, [])

    def test_j7_a_short_move_to_reach_is_not_stopped(self):
        rp = {"x": 1.0, "z": 2.0, "moved": 1.0, "goal_now": 5.0, "goal_after": 5.1}
        c, ad = core_at(menu(1), reach_point=rp)
        out = c.act(["move to reach E1"])
        self.assertNotIn("only 1", out)
        self.assertEqual(len(ad.answers), 1)

    def test_j12_already_there_goes_on(self):
        c, ad = core_at(menu(1), toward={"error": "already there", "moved": 0})
        out = c.act(["move toward E1", "end"])
        self.assertIn("already there (nothing sent; the plan goes on)", out)
        self.assertEqual(ad.answers[0][1], "4")

    def test_exposure_on_a_move(self):
        c, _ = core_at(menu(1), check_move={"valid": True, "exposure": {"text": "M1: next activations there: E2 x2"}})
        self.assertIn("M1: next activations there: E2 x2", c.act(["move 5,5"]))


class TestL12Absorbers(unittest.TestCase):
    AB = [{"code": "1", "label": "absorb", "kind": "absorb"}, {"code": "2", "label": "decline", "kind": "decline"}]

    def st(self, ab):
        return {"unit": "M2", "hp": 12, "mine": True, "damage": 3, "absorber": ab, "absorber_hp": 18}

    def test_absorb_with(self):
        o = Orders()
        o.set("absorb with M10; absorb never")
        self.assertEqual(o.apply(window(1, self.st("M10"), self.AB, "damage_absorb"))[0], "1")
        self.assertEqual(o.apply(window(2, self.st("M1"), self.AB, "damage_absorb"))[0], "2")

    def test_absorb_never_except(self):
        o = Orders()
        o.set("absorb never except M10")
        self.assertEqual(o.apply(window(1, self.st("M1"), self.AB, "damage_absorb"))[0], "2")
        self.assertIsNone(o.apply(window(2, self.st("M10"), self.AB, "damage_absorb")))

    def test_l2_the_absorbed_amount(self):
        o = Orders()
        o.units = {}
        st = dict(self.st("M10"), absorber_hp=4, absorbed=4, damage=3)
        self.assertIn("absorbing leaves M10 at hp 0 (defeated)", o._absorber_facts(st))
        c, _ = core_at(window(1, dict(st, absorber_hp_after=0), self.AB, "damage_absorb"))
        self.assertIn("absorber M10 hp 4 -> 0", c._render(c.cur, False))


class TestEndAll(unittest.TestCase):
    def test_k10_chip_only(self):
        c = Core(Fake([]))
        c.units_now = {"M1": {"carrier": True}, "M2": {}}
        self.assertTrue(c._chip_only(["M2 took 1 damage", "M2 engaged"]))
        self.assertFalse(c._chip_only(["M1 took 1 damage"]))
        self.assertFalse(c._chip_only(["M2 defeated"]))
        self.assertFalse(c._chip_only(["the enemy gained 10 mastery"]))

    def test_j13_end_bang_then_end_all(self):
        self.assertEqual(Core._end_then_end_all(["end!", "end all!"], 0), "end all!")

    def test_k12_a_trigger_an_order_declines(self):
        # amended round 18 (review15c S4): the labels as the engine prints them (v39 p1 trail), not invented ones
        o = [
            {"code": "1", "label": "resolve next: Relentless Surge"},
            {"code": "2", "label": "resolve next: Regeneration — Muq'Tovor, Bodybreaker [M1]"},
        ]
        c = Core(Fake([]))
        c.orders.set("legacy relentless_surge never")
        code, note = c._auto_rule(prompt(1, "concurrent_trigger_order", o))
        self.assertEqual(code, "2")
        self.assertIn("the order changes nothing", note)

    def test_k9_an_enemy_at_the_husk(self):
        c = Core(Fake([]))
        c.husk_enemy_rim = {"husk_1": 0.2}
        m = menu(1, ap=1)
        m["husk_short"] = [{"husk": "husk_1", "text": 'M7 has 1 AP; husk_1 is 8.5" away'}]
        self.assertEqual(c._husk_short_texts(m, stop=True), [])
        self.assertIn('an enemy is within 1" of husk_1 now', c._husk_short_texts(m)[0])


def race(**me):
    return {"me": dict({"mastery": 36}, **me), "opp": {"mastery": 24}}


class TestViewLines(unittest.TestCase):
    def lines(self, v):
        c = Core(Fake([]))
        return c._view_lines(v), c

    def test_j2_a_seat_ahead_lists_only_real_needs(self):
        d = [
            {"target": "E11", "worth": 3, "by": ["M8"], "at_refresh": True},
            {"target": "E5", "worth": 6, "by": ["M4"], "reaches_win": True},
        ]
        L, _ = self.lines(view(race=race(decided_at={"round": 13, "need": -11}, defeats=d)))
        self.assertNotIn("E11", L["race_defs"])
        self.assertIn("E5 6 (40 or more): M4", L["race_defs"])
        self.assertNotIn("units worth", L["race_now"])

    def test_j2_the_defeat_list_is_said_when_it_changes(self):
        d = [{"target": "E5", "worth": 6, "by": ["M4"]}]
        c = Core(Fake([menu(1)]))
        c.adapter.view_data = view(race=race(defeats=d))
        c.wait_for_turn(1)
        self.assertNotIn("RACE DEFEATS", c._render(c.cur, False))

    def test_k8_one_defeat(self):
        L, _ = self.lines(view(race=race(one_defeat={"text": "!!! ONE DEFEAT ENDS IT: the enemy needs 2"})))
        self.assertEqual(L["one_defeat"], "!!! ONE DEFEAT ENDS IT: the enemy needs 2")

    def test_the_lua_ahead_flag(self):
        d = [{"target": "E11", "worth": 3, "by": ["M8"], "at_refresh": True}]
        L, _ = self.lines(view(race=race(ahead=True, decided_at={"round": 13, "need": 1}, defeats=d)))
        self.assertNotIn("race_defs", L)

    def test_m15_the_seeker_zone(self):
        rc = race()
        rc["opp"]["seeker_zone"] = {"card": "Polinore", "text": "enemy Seeker Polinore in its Seeker zone (cost 10)"}
        L, _ = self.lines(view(race=rc))
        self.assertEqual(L["seeker_zone"], "SEEKER ZONE: enemy Seeker Polinore in its Seeker zone (cost 10)")

    def test_a_hazard_only_route_is_not_closed_in(self):
        ci = [{"id": "M1", "text": "route out: only through Hazardous 3", "kind": "hazard"}]
        L, _ = self.lines(view(me=dict(VIEW["me"], closed_in=ci)))
        self.assertNotIn("closed_in", L)
        self.assertIn("M1: route out: only through Hazardous 3", L["route_hazard"])

    def test_m17_6_no_race_at_game_over(self):
        L, _ = self.lines(view(phase="game_over", race=race()))
        self.assertNotIn("race_now", L)

    def test_m11_closed_in_names_the_unit(self):
        L, _ = self.lines(view(me=dict(VIEW["me"], closed_in=[{"id": "M9", "text": "closed in: no legal move"}])))
        self.assertEqual(L["closed_in"], "CLOSED IN (no legal move now): M9: closed in: no legal move")

    def test_l8_the_swifts_header(self):
        L, _ = self.lines(view(opp=dict(VIEW["opp"], revealed_swifts=["Endless Rage (5)"])))
        self.assertIn("enemy swifts used (played or bid: in its discard / banish): Endless Rage (5)", L["head"])

    def test_l7_level_but_short_alone(self):
        ck = {"first_short": "me", "me": {"deck": 21, "short_round": 12}, "opp": {"deck": 22, "short_round": 13}}
        rc = {"me": {"mastery": 5, "two_round": "x"}, "opp": {"mastery": 5}}
        v = view(clock=ck, race=rc, me=dict(VIEW["me"], mastery=5), opp=dict(VIEW["opp"], mastery=5))
        L, _ = self.lines(v)
        self.assertNotIn("race_facts", L)

    def test_l14_the_need_after_the_claims(self):
        ck = {"first_short": "me", "me": {"deck": 21, "short_round": 12}, "opp": {"deck": 22, "short_round": 13}}
        rc = {
            "me": {"mastery": 0, "after_claims": {"mastery": 20}},
            "opp": {"mastery": 0, "after_claims": {"mastery": 20}},
        }
        # AMENDED S319 (triage7 item 1): the deck end's words only within 2 rounds of it; R10 (was R1) for the R12 Refresh
        v = view(round=10, clock=ck, race=rc, me=dict(VIEW["me"], mastery=0), opp=dict(VIEW["opp"], mastery=0))
        L, _ = self.lines(v)
        self.assertIn("+40 needed before it", L["clock"])
        self.assertIn("(+20 after the end-phase claims: you 20, the enemy 20)", L["clock"])

    def test_the_exposure_line_and_its_diff(self):
        us = [dict(VIEW["units"][0], exposure={"text": "M1 hp 10: next activations there: E1 x2"}), VIEW["units"][1]]
        c = Core(Fake([menu(1), menu(2)]))
        c.adapter.view_data = view(units=us)
        first = c.wait_for_turn(1)
        # S189 (item 4d): the fixture's seat is behind 3 to 5, so the EXPOSURE head says the score
        self.assertIn(
            "EXPOSURE (your units; you are behind on mastery, 3 to 5): M1 hp 10: next activations there: E1 x2", first
        )
        c.act(["move 1,2"])
        c.cur = menu(2)
        self.assertNotIn("EXPOSURE", c._render(c.cur, False))

    def test_the_lua_head_is_not_said_twice(self):
        us = [dict(VIEW["units"][0], exposure={"text": "EXPOSURE M1: rest of this round: E1 x2"}), VIEW["units"][1]]
        L, _ = self.lines(view(units=us))
        # S189 (item 4d): the fixture's seat is behind 3 to 5, so the EXPOSURE head says the score
        self.assertEqual(
            L["exposure"], "EXPOSURE (your units; you are behind on mastery, 3 to 5): M1: rest of this round: E1 x2"
        )

    def test_m12_on_activation_once(self):
        o = {
            "code": "1",
            "label": "activate M1 (Polinore)",
            "kind": "activate",
            "on_activation": "on activation: Hazardous 3 (hp 11 -> 8)",
            "text": "on activation: Hazardous 3 (hp 11 -> 8)",
        }
        c, _ = core_at(prompt(1, "action_select_unit", [o, dict(o, code="2", label="activate M2 (X)")]))
        out = c._render(c.cur, False)
        self.assertEqual(out.count("on activation:"), 2, out)  # one per row, never doubled
        self.assertNotIn("on activation: on activation", out)


class TestWordsAndEfficiency(unittest.TestCase):
    def test_k13_2_no_raw_trigger_key(self):
        from core import seat_events

        out = seat_events(["[OPP] E8 (Muq'Tovor, Bodybreaker): concurrent_trigger_order: k1, end"], "player1")
        self.assertEqual(
            out, ["[OPP] E8 (Muq'Tovor, Bodybreaker): concurrent_trigger_order: a trigger order chosen, end"]
        )

    def test_k13_3_jinx_asked(self):
        self.assertIn("Jinx", PROMPT_HELP["jinx_discard"])

    def test_k13_4_the_two_seat_wait(self):
        c = Core(Fake([{"status": "waiting", "who": "opponent"}]), two_seat=True)
        self.assertTrue(c.wait_for_turn(0.5).startswith("STATUS: waiting (the opponent is deciding)"))
        self.assertEqual(c.wait_for_turn(0.5), "STATUS: waiting (again)")

    def test_h17_pairs_grouped_by_target(self):
        t = "COULD with Liastrum Stride (in your hand): M4 -> E4, M1 -> E4, M2 -> E4, M5 -> E4, M4 -> E1, M2 -> E1"
        self.assertEqual(scrub(t), "COULD with Liastrum Stride (in your hand): E4 by M4, M1, M2, M5; E1 by M4, M2")
        self.assertEqual(scrub("E3 -> M4, E3 -> M1"), "E3 -> M4, E3 -> M1")  # short lists stay

    def test_handbook_facts(self):
        hb = (
            (HERE / "HANDBOOK.md").read_text(encoding="utf-8")
            + "\n"
            + "\n".join(
                (_C.HELP_DEPLOY, _C.HELP_ITEMS, _C.HELP_END_ALL, _C.HELP_GRANT, _C.HELP_TARGETS, _C.HELP_ORDERS)
            )
        )  # S292 (H1): the syntax blocks moved out of HANDBOOK.md are shown at their prompts / the orders reply

        for fact in (
            "block paths and line of sight",
            "alone cannot draw at a Refresh\n  LOSES, whatever the mastery",
            "that Seeker included",
            "Spell Immunity",
            "`place near` fails",
            "attacks twice",
            "`absorb with M10`",
        ):
            self.assertIn(fact, hb)
        self.assertNotIn('{"status": "waiting"', hb)
        self.assertLessEqual(len(hb.encode("utf-8")), 36289)


if __name__ == "__main__":
    unittest.main()
