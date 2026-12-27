"""S344 step 12 fix round 2 (REVIEW12, group PYTHON): the review of the step 12 connector fixes, each finding with a test
that a wrong value turns red.

- P1: the triggered-window key had no activation, so the same event kind in another activation of the round passed.
- P2: an 'orders ...' call forgot which carrier hits were told.
- P3: the Relentless Surge default declined a Surge whose INFO opens an attack; the discard's own value; once a GAME.
- P4: the Lobotomy wake's damage spell read a card field the card data does not have (`ability_text`).
- P5: guards of S342 / S343 no test reached.
- P10: the bare 'swift <card> ...' form outside an orders reply.
- P11: the Expropriate replay said up to three times.
- P12: an engaged shot's free hit named twice in one row.
- P16 (R38): the pilot's own setup sentence refused as copied.

    python -m unittest test_s344_step12_review      (from scripts/agent_bridge/tests)
"""

from __future__ import annotations

import ast
import json
import re
import sys
import unittest
from pathlib import Path
from unittest import mock

HERE = Path(__file__).resolve().parents[1]
ROOT = HERE.parents[1]
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(Path(__file__).resolve().parent))
import core as C  # noqa: E402
import game_plan as G  # noqa: E402
from core import Core, Orders  # noqa: E402
from test_core import Fake  # noqa: E402
from test_game_plan import lists_of  # noqa: E402
from test_s342_step12_core import (  # noqa: E402
    FakeThreats,
    bh_window,
    core_with,
    guard_m1,
    lobo_window,
    surge,
    units_011,
    view_004,
    window,
)

CARDS = {c["name"]: c for c in json.loads((ROOT / "data" / "card_database.json").read_text(encoding="utf-8"))["cards"]}

# ------------------------------------------------------------------------------------------------------------ P1

# lua/agent_view.lua AB.window_triggers: the discard kind's fixed words (no event named)
CC_TEXT = (
    "a unit card entered a discard pile this activation: Consume Carcass is castable only because of it (its "
    "Quicken), in this activation"
)


def cc_window(n: int, act: str) -> dict:
    trig = {"kind": "discard", "text": CC_TEXT}
    opts = [
        {"code": "1", "kind": "swift", "card": "Consume Carcass", "label": "cast Consume Carcass (2)", "trigger": trig},
        {"code": "2", "kind": "pass", "label": "pass"},
    ]
    return window(n, rnd=4, options=opts, unit=act)


class TestP1AnotherActivationAsksAgain(unittest.TestCase):
    def test_the_discard_kind_in_another_activation_wakes(self):
        o = Orders()
        self.assertIsNone(o.apply(cc_window(60, "E1")))
        self.assertIsNone(o.apply(cc_window(75, "E4")), "a new discard in E4's activation")

    def test_the_same_defeat_text_in_another_activation_wakes(self):
        o = Orders()
        self.assertIsNone(o.apply(dict(bh_window(147), unit="E2")))
        self.assertIsNone(o.apply(dict(bh_window(160), unit="E5")), "another Corpseleech (2) defeated in E5's")

    def test_control_the_same_activation_still_asks_once(self):
        o = Orders()
        self.assertIsNone(o.apply(dict(bh_window(147), unit="E2")))
        r = o.apply(dict(bh_window(148), unit="E2"))
        self.assertEqual(r[0], "2")
        self.assertIn("you were asked at this event already", r[1])

    def test_the_guards_activation_when_the_decision_names_none(self):
        o = Orders()
        qg = {"act": "E3"}
        self.assertIsNone(o.apply(dict(bh_window(147), quiet_guard=qg)))
        self.assertIsNone(o.apply(dict(bh_window(148), quiet_guard={"act": "E6"})))
        self.assertEqual(o.apply(dict(bh_window(149), quiet_guard=qg))[0], "2")


# ------------------------------------------------------------------------------------------------------------ P2


class TestP2HitsToldSurviveAnOrdersCall(unittest.TestCase):
    HIT = [{"seq": 40, "unit": "M4", "amount": 10, "source": "an attack by E1"}]

    def test_an_orders_call_between_keeps_them_told(self):
        o = Orders()
        self.assertIsNone(o.apply(window(56, guard_m1(5), carriers_hit=self.HIT)))
        o.set("swift chimer improvement never")
        o.set("clear")
        self.assertEqual(o.apply(window(57, None, carriers_hit=self.HIT)), ("2", None))

    def test_the_restart_mark_survives_too(self):
        o = Orders()
        o.apply(window(56, guard_m1(5), carriers_hit=self.HIT))
        o.set("absorb never")
        self.assertEqual(o.hit_max_seq, 40)


# ------------------------------------------------------------------------------------------------------------ P3


class TestP3SurgeDefault(unittest.TestCase):
    def core(self, hand=None, hand_types=None):
        c = core_with(dict(view_004(), husks=[]))
        if hand is not None:
            c.orders.hand = hand
            c.hand_types = hand_types or {}
        return c

    def test_the_alone_form_with_an_attack_after_the_move_wakes(self):
        # the probe's INFO (review12/iso/probe_surge.py): a useful Surge, a move and then a charge
        d = surge(25, "M3")
        d["info"] = (
            'RELENTLESS SURGE: no enemy M3 cannot attack now comes into its reach with the 3" move alone; with its AP '
            "after the move it can attack what it cannot this activation without it: E4 melee charge after the move "
            "to (1.2,3.4)"
        )
        self.assertIsNone(self.core()._auto_rule(d))

    def test_the_alone_form_without_a_tail_is_not_the_nothing_sentence(self):
        d = surge(25)
        d["info"] = 'RELENTLESS SURGE: no enemy M1 cannot attack now comes into its reach with the 3" move alone'
        self.assertIsNone(self.core()._auto_rule(d))

    def test_a_unit_card_discard_feeds_consume_carcass(self):
        # Consume Carcass: "If a unit card entered a discard pile during this activation, this card gains Quicken."
        d = surge(25)
        d["options"] = [
            {"card": "Corpseleech", "code": "1", "kind": "discard", "label": "discard Corpseleech (2)"},
            {"card": "Consume Carcass", "code": "2", "kind": "discard", "label": "discard Consume Carcass (2)"},
            {"code": "4", "kind": "decline", "label": "decline"},
        ]
        types = {"corpseleech": "unit", "consume carcass": "channel"}
        c = self.core({"corpseleech": 1, "consume carcass": 1}, types)
        self.assertIsNone(c._auto_rule(d))
        # control: no Consume Carcass in hand, or no unit card to discard: declined
        c = self.core({"corpseleech": 1}, types)
        self.assertEqual(c._auto_rule(d)[0], "4")
        d2 = dict(d, options=[o for o in d["options"] if o.get("card") != "Corpseleech"])
        c = self.core({"consume carcass": 1, "lobotomy": 1}, types)
        self.assertEqual(c._auto_rule(d2)[0], "4")

    def test_the_note_is_said_again_in_a_new_game(self):
        c = self.core()
        self.assertIsNotNone(c._auto_rule(surge(25))[1])
        self.assertIsNone(c._auto_rule(surge(26))[1])
        c._new_game()
        c.view_now = dict(view_004(), husks=[])
        self.assertIsNotNone(c._auto_rule(surge(27))[1], "said once a game")

    # P5 (G0-15's three guards)
    def test_an_enemy_units_surge_is_not_answered(self):
        d = dict(surge(25), unit_mine=False)
        self.assertIsNone(self.core()._auto_rule(d))

    def test_info_about_another_unit_is_not_answered(self):
        d = surge(25, "M1")
        d["info"] = d["info"].replace("enemy M1 cannot", "enemy M2 cannot")
        self.assertIsNone(self.core()._auto_rule(d))

    def test_another_units_surge_claim_does_not_hold_it(self):
        c = core_with(
            dict(view_004(), husks=[{"id": "husk_2", "could_with": ["M2 with Relentless Surge (your Legacy)"]}])
        )
        self.assertEqual(c._auto_rule(surge(25))[0], "4")


# ------------------------------------------------------------------------------------------------------------ P4


class TestP4DamageSpellByTheRealCardData(unittest.TestCase):
    def orders(self, hand, echo=None):
        o = Orders()
        u = units_011()
        u["M7"]["skills"] = "Death's Whisper, Dash, Single Minded"  # no cast-from-discard skill
        u["E5"].update(x=-9.8, z=-17.0)  # beside no enemy M7 can attack
        u["E1"].update(x=-10.0, z=-15.5)  # E5 beside E1 (rim to rim 0.0")
        o.units, o.hand, o.echo = u, hand, echo
        return o

    def test_the_card_row_has_ability_text_not_text(self):
        tf = CARDS["Twin Flames"]
        self.assertIn("ability_text", tf)
        self.assertNotIn("text", tf)

    def test_twin_flames_from_the_card_data_wakes(self):
        o = self.orders({"lobotomy": 1, "twin flames": 1})
        self.assertIsNone(o.apply(lobo_window()))

    def test_control_no_damage_spell_declines(self):
        o = self.orders({"lobotomy": 1, "body harvest": 1})
        self.assertEqual(o.apply(lobo_window())[0], "2")

    def test_a_spell_the_seat_cannot_pay_for_does_not_wake(self):
        # Twin Flames costs 2 (echo_cost); at 1 echo the seat cannot cast it now
        self.assertEqual(CARDS["Twin Flames"]["echo_cost"], 2)
        self.assertEqual(self.orders({"lobotomy": 1, "twin flames": 1}, echo=1).apply(lobo_window())[0], "2")
        self.assertIsNone(self.orders({"lobotomy": 1, "twin flames": 1}, echo=2).apply(lobo_window()))

    def test_the_view_sets_the_echo(self):
        v = dict(view_004(), me={"mastery": 10, "echo": 4, "hand": []})
        c = core_with(v)
        c._view_lines(v)
        self.assertEqual(c.orders.echo, 4)
        c.orders.set("absorb never")
        self.assertEqual(c.orders.echo, 4, "kept across an orders call")


# ------------------------------------------------------------------------------------------------------- P5: V3


class TestP5LobotomyProtectionGuards(unittest.TestCase):
    def orders(self, u, hand=None):
        o = Orders()
        o.units, o.hand = u, hand or {"lobotomy": 1}
        return o

    def base(self):
        u = units_011()
        u["M7"]["skills"] = "Death's Whisper, Dash, Single Minded"
        u["E1"].update(x=0.0, z=0.0)
        return u

    def test_the_centre_bound_without_base_radii(self):
        # PROTECTION_NEAR 3.5" centre to centre when the view sends no base_r
        for d, wakes in ((3.0, True), (4.0, False)):
            u = self.base()
            for k in u:
                u[k].pop("base_r", None)
            u["E5"].update(x=-10.3, z=-6.4 - d)
            r = self.orders(u).apply(lobo_window())
            self.assertEqual(r is None, wakes, d)

    def test_a_holder_beside_only_your_own_unit_declines(self):
        # the seat's spell can hit any enemy, but the holder stands beside M7 (yours) only
        u = self.base()
        u["E2"].update(x=20.0, z=20.0)
        u["E5"].update(x=-6.8, z=-3.2)  # beside M7
        o = self.orders(u, {"lobotomy": 1})
        u["M7"]["skills"] = "Reclaim Spell, Death's Whisper"
        self.assertEqual(o.apply(lobo_window())[0], "2")

    def test_a_dead_enemy_beside_the_holder_does_not_count(self):
        u = self.base()
        u["M7"]["skills"] = "Reclaim Spell, Death's Whisper"
        u["E2"].update(x=20.0, z=20.0)
        u["E1"].update(x=-9.8, z=-15.8, hp=0, skills="Resistance 1")  # beside E5, defeated (no Protection of its own)
        self.assertEqual(self.orders(u).apply(lobo_window())[0], "2")
        u["E1"]["hp"] = 2
        self.assertIsNone(self.orders(u).apply(lobo_window()))


# ------------------------------------------------------------------------------------------------------ P5: A13


class TestP5SpellRaiserGuards(unittest.TestCase):
    def read(self, v):
        c = core_with(v)
        with (
            mock.patch.object(C, "_lookup_module", lambda name: FakeThreats if name == "threats" else None),
            mock.patch.object(Core, "_no_roll_deck", lambda self, v: {"piles": {"discard": []}}),
        ):
            return [u["id"] for u, _named in c._no_roll_risks(v)]

    def carrier_view(self):
        v = view_004()
        v["units"][0].update(hp=3, max_hp=5)  # a carrier above half health
        v["units"][2]["skills"] = "Pinpoint"  # the enemy Seeker raises nothing
        return v

    def test_your_own_dual_spell_unit_does_not_widen_the_read(self):
        v = self.carrier_view()
        v["units"].append({"id": "M9", "card": "Conclave Scholar", "mine": True, "hp": 6, "max_hp": 6,
                           "skills": "Dual Spell, Empower Spell", "x": 0, "z": 0})  # fmt: skip
        self.assertEqual(self.read(v), [])

    def test_a_defeated_enemy_raiser_does_not_widen_it(self):
        v = self.carrier_view()
        v["units"].append({"id": "E7", "card": "Conclave Scholar", "mine": False, "hp": 0, "max_hp": 6,
                           "skills": "Empower Spell", "x": 0, "z": 0})  # fmt: skip
        self.assertEqual(self.read(v), [])
        v["units"][-1]["hp"] = 6
        self.assertEqual(self.read(v), ["M1"])


# ------------------------------------------------------------------------------------- P5: G0-20, G0-16, R3, V4


class TestP5OtherGuards(unittest.TestCase):
    def test_g020_two_options_are_no_auto_answer(self):
        v = dict(view_004(), me={"mastery": 10, "hand": [{"card": "Liastrum Mindcage", "type": "attachment"}]})
        d = {"type": "deploy_equip_select", "options": [{"code": "1", "kind": "done", "label": "done"},
                                                        {"code": "2", "kind": "equip", "label": "M1"}]}  # fmt: skip
        self.assertIsNone(core_with(v)._no_bearer_note(d))

    def test_g016_a_stop_that_names_the_crossing_gets_no_second(self):
        c = core_with(view_004())
        stop = {"text": "M2 crosses Hazardous 3 on the way (hp 20)", "kind": "detour"}
        q = {"x": -7.5, "z": -5.1, "hazard": 3, "hp": 20, "stops": [stop]}
        out = c._stops(q, "M2", False)
        self.assertEqual(out.lower().count("hazardous"), 1, out)

    def test_r3_a_low_fall_chance_is_said_too(self):
        row = {"unit": "M2", "target": "E2", "kind": "ranged", "n": 1, "hit": 60, "mean": 3, "kill": 30,
               "worth": 6, "ev": 2, "free_hits": ["E4"], "falls_first": 12, "kill_if_stands": 34}  # fmt: skip
        out = Core._shot_texts({"shots": [row]})[0]
        self.assertIn("they defeat M2 first 12%; kill 34% if it stands", out)

    FEED = [
        "[Expropriate] Blue banishes Body Harvest (basic) from the discard pile: Twin Flames is cancelled.",
        "[spell] Blue casts Twin Flames (channel) {walk=17 played}",
    ]

    def test_v4_another_cast_of_that_side_ends_the_wait(self):
        c = Core(Fake([]))
        c.seat = "player1"
        feed = [self.FEED[0], "[spell] Blue casts Liastrum Discharge (channel)", self.FEED[1]]
        out = c._seat_lines(list(feed), {"seat": "player1"})
        self.assertFalse(any("replay of the cancelled" in x for x in out if isinstance(x, str)), out)

    def test_v4_a_cast_that_says_it_already_gets_no_tag(self):
        c = Core(Fake([]))
        c.seat = "player1"
        # (a "(channel)" tail ends the cast pattern; a target clause carries the rest of the line)
        line = "[spell] Blue casts Twin Flames on M2 (Conclave Scholar), without spending echo"
        out = c._seat_lines([self.FEED[0], line], {"seat": "player1"})
        self.assertNotIn("replay of the cancelled", " ".join(x for x in out if isinstance(x, str)))


# ----------------------------------------------------------------------------------------------------------- P10

# the replies of the `orders` call itself list order lines (its own forms: 'swift X never', 'absorb never'); every
# other text names the command an act plan takes ('orders swift ...')
ORDERS_REPLY_FUNCS = {"_load", "_suggest", "set", "kind_of"}


def bare_swift_texts() -> list:
    tree = ast.parse((HERE / "core.py").read_text(encoding="utf-8"))
    docs = set()
    for n in ast.walk(tree):
        body = getattr(n, "body", None)
        if (
            isinstance(body, list)
            and body
            and isinstance(body[0], ast.Expr)
            and isinstance(body[0].value, ast.Constant)
        ):
            docs.add(id(body[0].value))
    skip = set()
    for n in ast.walk(tree):
        if isinstance(n, ast.FunctionDef) and n.name in ORDERS_REPLY_FUNCS:
            skip |= {id(x) for x in ast.walk(n)}
    rx = re.compile(r"(?<!orders )'swift[ {<]")
    return [
        (n.lineno, n.value[:60])
        for n in ast.walk(tree)
        if isinstance(n, ast.Constant) and isinstance(n.value, str) and id(n) not in docs | skip and rx.search(n.value)
    ]


class TestP10EveryInstructionSaysOrders(unittest.TestCase):
    def test_no_bare_swift_form_outside_the_orders_reply(self):
        self.assertEqual(bare_swift_texts(), [])

    def test_the_a11_pass_note(self):
        hit = [{"seq": 40, "unit": "M4", "amount": 10, "source": "an attack by E1"}]
        r = Orders().apply(window(57, None, carriers_hit=hit))
        self.assertIn("'orders swift <card> at quiet points' asks you there", r[1])

    def test_the_never_note(self):
        o = Orders()
        o.swift_never.add("curse of lethargy")
        t = o._never_note({"round": 2}, ["curse of lethargy"])
        self.assertIn("'orders swift curse of lethargy never' declines it", t)
        self.assertIn("'orders swift <card> when ... activates'", t)

    def test_the_quiet_points_line(self):
        c = Core(Fake([]))
        c.orders.quiet_passed = {(2, "Chimer Improvement")}
        self.assertIn("('orders swift <card> at quiet points' to be asked)", c._quiet_line())


# ----------------------------------------------------------------------------------------------------------- P11


class TestP11ExpropriateSaidOnce(unittest.TestCase):
    CANCEL = "[Expropriate] Blue banishes Body Harvest (basic) from the discard pile: Twin Flames is cancelled."
    ENGINE = "[Expropriate] Blue plays Twin Flames without spending echo."
    CAST = "[spell] Blue casts Twin Flames (channel)"

    def lines(self, feed):
        c = Core(Fake([]))
        c.seat = "player1"
        return [x for x in c._seat_lines(list(feed), {"seat": "player1"}) if isinstance(x, str)]

    def test_the_engines_line_before_the_cast(self):
        out = self.lines([self.CANCEL, self.ENGINE, self.CAST])
        self.assertEqual(sum("Expropriate" in x for x in out if x.startswith("[spell]")), 0, out)

    def test_the_engines_line_after_the_cast(self):
        out = self.lines([self.CANCEL, self.CAST, self.ENGINE])
        self.assertNotIn("replay of the cancelled", " ".join(out))

    def test_control_without_the_engines_line_the_cast_is_tagged(self):
        out = self.lines([self.CANCEL, self.CAST])
        self.assertIn("replay of the cancelled Twin Flames", " ".join(out))

    def test_the_lua_answer_words_are_left_as_they_are(self):
        # AB.opp_answer_text (S341 R9): the console's answer line names Expropriate already
        ans = (
            "[OPP] ability_choice -> Expropriate: plays Twin Flames (the cancelled spell) itself, without spending "
            "echo, with its own choices; the card then goes back to its owner's discard pile"
        )
        out = self.lines([self.CANCEL, self.ENGINE, self.CAST, ans])
        self.assertEqual(sum(x.count("Expropriate") for x in out if x.startswith("[OPP]")), 1, out)

    def test_the_engines_line_in_an_earlier_reply(self):
        c = Core(Fake([]))
        c.seat = "player1"
        c._seat_lines([self.CANCEL, self.ENGINE], {"seat": "player1"})
        out = c._seat_lines([self.CAST], {"seat": "player1"})
        self.assertNotIn("replay of the cancelled", " ".join(x for x in out if isinstance(x, str)))


# ----------------------------------------------------------------------------------------------------------- P12


class TestP12FreeHitNamedOnce(unittest.TestCase):
    ROW = {"unit": "M2", "target": "E2", "kind": "ranged", "n": 1, "hit": 60, "mean": 3, "kill": 30, "worth": 6,
           "ev": 2, "free_hits": ["E1"], "draws_lethal": True,
           "draws": "draws a free hit first from E1 (an engaged shooter's ranged attack, rules 6.6)"}  # fmt: skip

    def test_an_engaged_shot_names_its_free_hit_once(self):
        out = Core._shot_texts({"shots": [dict(self.ROW, falls_first=85, kill_if_stands=100)]})[0]
        self.assertEqual(out.count("E1"), 1, out)
        self.assertIn(
            "[those free hits defeat M2 first 85%; kill 100% if it stands; the kill % above counts that]", out
        )

    def test_with_no_fall_chance_nothing_is_added(self):
        out = Core._shot_texts({"shots": [dict(self.ROW)]})[0]
        self.assertNotIn("[", out.split("DRAWS:")[1], out)

    def test_control_a_free_hit_the_draws_do_not_name(self):
        out = Core._shot_texts({"shots": [dict(self.ROW, free_hits=["E1", "E3"], falls_first=40)]})[0]
        self.assertIn("[free hits before it attacks: E1, E3; they defeat M2 first 40%", out)

    def test_the_gains_row_too(self):
        g = dict(self.ROW, falls_first=85)
        out = Core._gains_line([g], [], None, [])
        self.assertEqual(out.count("E1"), 1, out)


# ----------------------------------------------------------------------------------------------------- P16 / R38

# trail 007 p2 (agent_trail_player2.jsonl): the setup plan the seat wrote; "husks:" was dropped as "38% copied"
SETUP_007 = (
    "setup\n"
    "terrain: Starcast Halls central so my casters stand on Arcane; tall pieces to block melee lanes toward my corner\n"
    "husks: two near my side, the others far from the enemy so Nartak's melee must walk\n"
    "bid: a cheap card; the corner matters more than initiative\n"
    "corner: zone with husks nearer to me; ranged side lets the enemy come\n"
    "r1: deploy shooters and Bahig'udjin by Polinore, claim near husks, shoot what walks in"
)


class TestP16R38OwnSentenceNotACopy(unittest.TestCase):
    def ctx(self):
        hb = (HERE / "HANDBOOK.md").read_text(encoding="utf-8")
        hbc = (HERE / "HANDBOOK_COMMUNITY.md").read_text(encoding="utf-8")
        return {"lists": lists_of("polinore", "nartak"), "handbook_text": hb + "\n" + hbc}

    def test_the_recorded_setup_keeps_its_husks(self):
        husks = SETUP_007.split("\n")[2][len("husks: ") :]
        c = G.PlanCtx(self.ctx())
        share = G.copied_share(husks, c)
        self.assertTrue(G.COPY_SHARE <= share < G.COPY_ANCHORED_SHARE, share)
        ok, reply = G.SetupPlan().write(SETUP_007, self.ctx())
        self.assertTrue(ok, reply)
        self.assertNotIn("copied", reply)

    def test_nartak_without_its_apostrophe_is_named(self):
        c = G.PlanCtx(self.ctx())
        self.assertTrue(G.has_anchor("the others far from the enemy so Nartak's melee must walk", c))
        self.assertTrue(G.has_anchor("Nartak walks", c))
        self.assertFalse(G.has_anchor("the others far from the enemy so the melee must walk", c))

    def test_control_half_copied_is_still_a_copy(self):
        src = "the others far from the enemy so it needs rounds to reach them"
        c = G.PlanCtx({**self.ctx(), "handbook_text": src})
        text = "Nartak: the others far from the enemy so it needs rounds"
        self.assertGreaterEqual(G.copied_share(text, c), G.COPY_ANCHORED_SHARE)
        self.assertIn("copied", G.text_checks("husks", text, c) or "")

    def test_control_a_field_naming_nothing_keeps_the_lower_bar(self):
        c = G.PlanCtx(self.ctx())
        text = "two near my side, the others far from the enemy so the melee must walk"
        self.assertEqual(G.copy_limit(text, c), G.COPY_SHARE)
        self.assertEqual(G.copy_limit("Nartak walks, the others far from the enemy so it needs rounds", c), 0.5)


# ----------------------------------------------------------------------------------------------- R27: DECKS.md


class TestR27JonruDeckClockInEveryGuide(unittest.TestCase):
    LINE = "- Deck clock: Feverish Study draws 3 each Refresh"

    def test_decks_md_holds_it_through_decks_py(self):
        import decks

        jonru = (HERE / "DECKS.md").read_text(encoding="utf-8").split("\n## jonru\n", 1)[1].split("\n## ", 1)[0]
        self.assertIn(self.LINE, jonru)
        self.assertIn("Jonru is the side that must score", jonru)
        self.assertTrue(any(x.startswith("Deck clock: Feverish Study") for x in decks.COMBOS["jonru"]))

    def test_once_in_each_jonru_section(self):
        for f in ("DECKS.md", "DECKS_TUNED.md", "DECKS_COMMUNITY.md"):
            t = ("\n" + (HERE / f).read_text(encoding="utf-8")).split("\n## jonru\n", 1)[1].split("\n## ", 1)[0]
            self.assertEqual(t.count(self.LINE), 1, f)


# ----------------------------------------------------------------------------------------------------------- P14


class TestP14ReclaimNetIsTheEnemys(unittest.TestCase):
    GAIN = {"unit": "M1", "target": "E3", "carrier": True, "kind": "melee", "n": 1, "via": "charge", "kill": 90,
            "mean": 6.5, "worth": 2, "swing": 7}  # fmt: skip

    def carrier(self, net: int) -> dict:
        # agent_view: "(net %d if reclaimed)" with 10 - the penalty; an enemy at 5 mastery loses 5, gets 10 back: +5
        return {"target": "E3", "text": f"E3 carrier: defeat = you +2, the enemy -5; their reclaim: E2 (+10 back at "
                f"the end phase) (net {net} if reclaimed)"}  # fmt: skip

    def test_a_floored_loss_nets_the_enemy_a_gain(self):
        out = Core._gains_line([dict(self.GAIN)], [], None, [self.carrier(5)])
        self.assertIn("if E2 reclaims its husk at the End Phase, the enemy's net is +5 and the swing -3", out)

    def test_the_full_loss_nets_nothing(self):
        out = Core._gains_line([dict(self.GAIN, swing=12)], [], None, [self.carrier(0)])
        self.assertIn("the enemy's net is +0 and the swing 2", out)


# ------------------------------------------------------------------------------------------------- P16 (more)


class TestP16EverySentenceMustNameTheGame(unittest.TestCase):
    def test_one_sentence_naming_nothing_keeps_the_lower_bar(self):
        c = G.PlanCtx({"lists": lists_of("polinore", "nartak")})
        text = "Nartak walks to husk_2. The others stay far from the enemy."
        self.assertEqual([G.has_anchor(x, c) for x in G.sentences(text)], [True, False])
        self.assertEqual(G.copy_limit(text, c), G.COPY_SHARE)
        self.assertEqual(G.copy_limit("Nartak walks to husk_2. The others stay off husk_3.", c), 0.5)


if __name__ == "__main__":
    unittest.main()
