"""S342 step 12 (planeval12, games 000-011): the connector faults in core.py and the guide texts.

Rows of the step 12 triage (TRIAGE12.md), each reproduced from the recorded moment with a fixture shaped like the real
decision / view (scripts/cache/planeval12/games/<game>/out/<n>.txt):

- V2 (009 p2): the same quiet-point decision evaluated twice passed "asked already" though the seat never saw it.
- A1 (004 p2): the quiet point named M1 at risk in the reply whose events defeated M1 (the last view was older).
- A4 (004 p2) / A13 (006 p1): the no-roll check read carriers and the Seeker at half health or less only.
- V3 (011 p1): Lobotomy declined at M7's start while E5's Protection stood beside E1, the Reclaim Spell target.
- V13 (009): DECK CLOCK "(2/Refresh)" for both seats while the enemy's Feverish Study draws 3.
- A18 (007 p1): GAINS "swing 12" for a carrier kill CARRIERS called "net 0 if reclaimed".
- A11 / V11 (005 p2, 011 p1): an auto-pass named carrier hits the seat had already been shown.
- V6 (008 p2): the Body Harvest window for one defeat came back 4 times.
- A12 (005 p2): the QUIET POINT texts wrote "'swift <card> never'" for the 'orders swift ...' command.
- V14 (008 p2): the jinx_discard ASKED named both Jinx and Feverish Study.
- G0-20 (000 p2): the deploy item step ended for the seat with an item in hand and no word.
- G0-16 (001 p1): a 'move toward' stop left out the Hazardous crossing; the WARNING came twice after '!'.
- A2 / A3 (004 p2): a bare "WARNING: M4"; a later leg's husk-leave stop for a husk the walk started 6" from.
- G0-02 (002 p1): BEST SHOTS rows carry the shooter's own free hits when the game side sends them.
- G0-15 (001 p1): Relentless Surge woke the seat 11 times with nothing to do.
- V4 / R9 (008 p1): Expropriate's replay reached the other seat as a bare "[spell] ... casts Twin Flames".
- G0-14 / R27, combo 3: the Jonru deck clock line in the deck guides; Relentless in the Polinore shield combo.

    python -m unittest test_s342_step12_core      (from scripts/agent_bridge/tests)
"""

from __future__ import annotations

import json
import sys
import unittest
from pathlib import Path
from unittest import mock

HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(Path(__file__).resolve().parent))
import core as C  # noqa: E402
from core import Core, Orders  # noqa: E402
from test_core import Fake, menu  # noqa: E402


def window(n: int, qg: dict | None = None, rnd: int = 3, options=None, **kw) -> dict:
    d = {
        "status": "decision",
        "id": n,
        "type": "proactive_swift_window",
        "round": rnd,
        "options": options
        or [
            {"code": "1", "kind": "swift", "card": "Chimer Improvement", "label": "cast Chimer Improvement (3)"},
            {"code": "2", "kind": "pass", "label": "pass"},
        ],
    }
    if qg is not None:
        d["quiet_guard"] = qg
    d.update(kw)
    return d


def guard_m1(lost: int) -> dict:
    # out/461 and out/462 of game 009 (player2): decision 102, `quiet_guard.units ["M1"]`, lost 5
    return {
        "units": ["M1"],
        "act": "E3",
        "carrier_seeker": True,
        "text": f"Chimer Improvement castable now; at stake this activation: M1 (RELIC carrier, hp {10 - lost}) can be "
        "attacked by E3 ranged x1 (in reach now), kill 22%",
        "unit_state": [{"unit": "M1", "hp": 10 - lost, "lost": lost, "worth": 3, "kill": 22, "why": ["carrier"]}],
    }


# ------------------------------------------------------------------------------------------------------------ V2


class TestV2SameDecisionTwiceStillWakes(unittest.TestCase):
    def test_the_same_decision_applied_again_still_wakes(self):
        o = Orders()
        self.assertIsNone(o.apply(window(102, guard_m1(5))))
        self.assertIsNone(o.apply(window(102, guard_m1(5))), "the second evaluation of decision 102 was passed")
        self.assertIn("QUIET POINT", o.held[102])

    def test_control_another_decision_with_nothing_new_is_passed(self):
        o = Orders()
        o.apply(window(102, guard_m1(5)))
        self.assertEqual(o.apply(window(103, guard_m1(5)))[0], "2")

    def test_control_more_loss_at_the_next_decision_wakes(self):
        o = Orders()
        o.apply(window(102, guard_m1(5)))
        o.apply(window(102, guard_m1(5)))
        self.assertIsNone(o.apply(window(103, guard_m1(10 - 1))))


# ------------------------------------------------------------------------------------------------------------ A1


def core_with(view: dict) -> Core:
    ad = Fake([])
    ad.view_data = view
    c = Core(ad)
    c.view_now = view
    c.units_now = {u["id"]: u for u in view["units"]}
    return c


def view_004() -> dict:
    # trail 004 p2 L115: M1 Knight of the Takras, RELIC carrier, hp 1/12; Polinore's side
    return {
        "round": 3,
        "phase": "action",
        "win_at": 40,
        "me": {"mastery": 10},
        "opp": {"mastery": 25},
        "units": [
            {"id": "M1", "card": "Knight of the Takras", "mine": True, "carrier": True, "hp": 1, "max_hp": 12,
             "defeat": "defeat: enemy +5, you -10", "x": 1.2, "z": -1.6},
            {"id": "M4", "card": "Spellbound Gargoyle", "mine": True, "hp": 3, "max_hp": 5,
             "defeat": "defeat: enemy +2", "x": 1.7, "z": 0.3},
            {"id": "E2", "card": "Polinore, Prime Archivist", "mine": False, "seeker": True, "hp": 14, "max_hp": 14,
             "skills": "Dual Spell, Empower Spell, Pinpoint", "x": -5, "z": 9},
        ],
    }  # fmt: skip


class TestA1QuietPointAfterTheDefeat(unittest.TestCase):
    LINES = [
        "[spell] Red (enemy) casts Liastrum Discharge (channel)",
        "[damage] M1 (Knight of the Takras) lost 1 health to a spell (Liastrum Discharge)",
        "[damage] M1 (Knight of the Takras) was dealt 5, more than the 1 health it had",
    ]

    def risks(self, c):
        rows = [(u, [("Liastrum Discharge (3)", "")]) for u in c.view_now["units"] if u["id"] == "M1"]
        return mock.patch.object(Core, "_no_roll_risks", lambda self, v: rows)

    def test_a_unit_the_events_defeated_is_not_named(self):
        c = core_with(view_004())
        c._rolled_damage(list(self.LINES))
        with self.risks(c):
            self.assertIsNone(c._quiet_no_roll(window(56)))

    def test_control_no_damage_seen_names_it(self):
        c = core_with(view_004())
        with self.risks(c):
            r = c._quiet_no_roll(window(56))
        self.assertEqual(r[0], ("M1",))
        self.assertIn("M1 (RELIC carrier, hp 1)", r[1])

    def test_control_damage_short_of_its_health_names_it_with_the_health_now(self):
        v = view_004()
        v["units"][0]["hp"] = 4
        c = core_with(v)
        c._rolled_damage(["[damage] M1 (Knight of the Takras) lost 1 health to a spell (Liastrum Discharge)"])
        with self.risks(c):
            r = c._quiet_no_roll(window(56))
        self.assertEqual(r[0], ("M1",))
        self.assertIn("hp 3)", r[1])

    def test_the_damage_by_code_is_reset_by_a_new_view(self):
        c = core_with(view_004())
        c._rolled_damage(list(self.LINES))
        self.assertEqual(c._dmg_code, {"M1": 1})
        c._view_lines(view_004())
        self.assertEqual(c._dmg_code, {})


# ------------------------------------------------------------------------------------------------------ A4 / A13


class FakeThreats:
    """threats.py's no-roll facts: Twin Flames (3) lethal on any unit at hp 3 or less."""

    @staticmethod
    def data_ok():
        return True

    @staticmethod
    def unit_facts(uid, deck, v):
        u = next(x for x in v["units"] if x["id"] == uid)
        lethal = [{"card": "Twin Flames", "effective": 3, "amount": 3}] if u["hp"] <= 3 else []
        return {"defences": {}, "facts": {"no_roll": {"lethal": lethal}}}


class TestA4A13NoRollReadsMore(unittest.TestCase):
    def read(self, v):
        c = core_with(v)
        with (
            mock.patch.object(C, "_lookup_module", lambda name: FakeThreats if name == "threats" else None),
            mock.patch.object(Core, "_no_roll_deck", lambda self, v: {"piles": {"discard": []}}),
        ):
            return [u["id"] for u, _named in c._no_roll_risks(v)]

    def test_a4_a_unit_whose_defeat_takes_the_enemy_to_40_is_read_above_half_health(self):
        v = view_004()
        v["opp"]["mastery"] = 38  # trail 004 p2 L225: "ONE DEFEAT TAKES THE ENEMY TO 40 ... M4 2"
        v["units"] = [u for u in v["units"] if u["id"] != "M1"]
        v["units"][1]["skills"] = "Pinpoint"  # no spell raiser: the A4 rule alone
        self.assertEqual(self.read(v), ["M4"])

    def test_a4_control_its_defeat_short_of_40_is_not_read(self):
        v = view_004()
        v["opp"]["mastery"] = 30
        v["units"] = [u for u in v["units"] if u["id"] != "M1"]
        v["units"][1]["skills"] = "Pinpoint"
        self.assertEqual(self.read(v), [])

    def test_a4_the_quiet_point_says_why_a_plain_unit_is_at_stake(self):
        v = view_004()
        v["opp"]["mastery"] = 38
        v["units"] = [u for u in v["units"] if u["id"] != "M1"]
        c = core_with(v)
        with (
            mock.patch.object(C, "_lookup_module", lambda name: FakeThreats if name == "threats" else None),
            mock.patch.object(Core, "_no_roll_deck", lambda self, v: {"piles": {"discard": []}}),
        ):
            r = c._quiet_no_roll(window(57))
        self.assertIn("M4 (its defeat alone takes the enemy to the win total, hp 3)", r[1])

    def test_a13_a_full_health_carrier_is_read_while_an_enemy_has_dual_spell(self):
        v = view_004()
        v["units"][0].update(hp=3, max_hp=5)  # a carrier at 3/5: above half health
        v["units"] = [v["units"][0], v["units"][2]]
        self.assertEqual(self.read(v), ["M1"])

    def test_a13_control_no_spell_raiser_keeps_the_half_health_gate(self):
        v = view_004()
        v["units"][0].update(hp=3, max_hp=5)
        v["units"] = [v["units"][0], v["units"][2]]
        v["units"][1]["skills"] = "Pinpoint"
        self.assertEqual(self.read(v), [])


# ------------------------------------------------------------------------------------------------------------ V3


def lobo_window() -> dict:
    # out/843 of game 011 (player1): decision 183, M7 (Epitaph Librarian) activating, can attack E2 only
    act = {"can_attack": ["E2"], "card": "Epitaph Librarian", "carrier": True, "id": "M7", "own": True}
    return {
        "status": "decision",
        "id": 183,
        "type": "swift_reaction",
        "round": 6,
        "own_activation": True,
        "info": "window: your unit's activation start. YOUR OWN unit M7 (Epitaph Librarian) is being activated: a "
        "swift cast now acts on an ENEMY of your choice.",
        "activating": act,
        "stakes": {"activation": dict(act, unit="M7")},
        "options": [
            {"card": "Lobotomy", "code": "1", "kind": "swift", "label": "cast Lobotomy (3)"},
            {"code": "2", "kind": "decline", "label": "decline"},
        ],
    }


def units_011() -> dict:
    # out/839 of game 011 (player1): the view just before decision 183
    rows = [
        ("M7", "Epitaph Librarian", True, 16, -6.8, -4.9, 1.18, "Reclaim Spell, Death's Whisper, Dash, Single Minded"),
        ("E5", "Akhenzan Shieldmage", False, 12, -9.8, -13.8, 0.89, "Protection 1, Resistance 1"),
        ("E1", "Akhenzan Shieldmage", False, 2, -8.2, -12.3, 0.89, "Protection 1, Resistance 1"),
        ("E2", "Polinore, Prime Archivist", False, 3, -10.3, -6.4, 0.89, "Dual Spell, Empower Spell, Pinpoint"),
    ]
    return {
        uid: {"id": uid, "card": card, "mine": mine, "hp": hp, "x": x, "z": z, "base_r": r, "skills": sk,
              "seeker": card.startswith("Polinore")}
        for uid, card, mine, hp, x, z, r, sk in rows
    }  # fmt: skip


class TestV3LobotomyProtectionNearby(unittest.TestCase):
    def orders(self, units, hand=None):
        o = Orders()
        o.units = units
        o.hand = hand or {"lobotomy": 1, "body harvest": 2}
        return o

    def test_a_protection_holder_beside_an_enemy_the_reclaim_spell_can_hit_wakes(self):
        self.assertIsNone(self.orders(units_011()).apply(lobo_window()))

    def test_control_no_spell_source_and_no_holder_beside_the_attack_target_declines(self):
        u = units_011()
        u["M7"]["skills"] = "Death's Whisper, Dash, Single Minded"
        r = self.orders(u).apply(lobo_window())
        self.assertEqual(r[0], "2")
        self.assertIn("no enemy with Protection stands nearby", r[1])

    def test_a_holder_beside_the_attack_target_wakes_without_a_spell(self):
        u = units_011()
        u["M7"]["skills"] = "Death's Whisper, Dash, Single Minded"
        u["E5"].update(x=-10.3, z=-8.6)  # 2.2" centre to centre from E2: 0.42" rim to rim
        self.assertIsNone(self.orders(u).apply(lobo_window()))

    def test_control_a_holder_two_inches_off_rim_to_rim_declines(self):
        u = units_011()
        u["E5"].update(x=-9.8, z=-17.0)
        u["E1"].update(x=0.0, z=0.0)
        self.assertEqual(self.orders(u).apply(lobo_window())[0], "2")

    def test_a_damage_spell_in_hand_counts(self):
        u = units_011()
        u["M7"]["skills"] = "Death's Whisper, Dash, Single Minded"
        # S344 (review12 P4): the card row as data/card_database.json holds it (its text is `ability_text`)
        fake = type("T", (), {"_db": staticmethod(lambda: {"Twin Flames": {
            "name": "Twin Flames", "card_type": "channel", "echo_cost": 3, "rank": "basic",
            "ability_text": "Choose up to two enemies. Deal 2 damage to each of them."}})})  # fmt: skip
        with mock.patch.object(C, "_lookup_module", lambda name: fake if name == "threats" else None):
            self.assertIsNone(self.orders(u, {"lobotomy": 1, "twin flames": 1}).apply(lobo_window()))
            self.assertEqual(self.orders(u, {"lobotomy": 1}).apply(lobo_window())[0], "2")


# ----------------------------------------------------------------------------------------------------------- V13


class TestV13DeckClockEachSeatsRate(unittest.TestCase):
    CK = {
        # out/3 of game 009 (player1): Polinore 2 a Refresh, Jonru (Feverish Study) 3
        "first_short": "opp",
        "margin_rounds": 4,
        "me": {"deck": 21, "earlier_after": 2, "need": 2, "short_round": 13},
        "opp": {"deck": 20, "earlier_after": 3, "need": 3, "short_round": 9},
    }

    def line(self, ck, rnd=4):
        c = core_with(view_004())
        v = {"round": rnd, "me": {"mastery": 10}, "opp": {"mastery": 12}, "win_at": 40}
        return c._clock_line(ck, v)

    def test_each_seat_s_own_rate(self):
        self.assertIn("DECK CLOCK (you 2/Refresh, enemy 3/Refresh", self.line(self.CK, rnd=7))
        self.assertIn("DECK CLOCK (you 2/Refresh, enemy 3/Refresh)", self.line(self.CK, rnd=2))

    def test_control_the_same_rate_keeps_the_short_form(self):
        ck = json.loads(json.dumps(self.CK))
        ck["opp"]["need"] = 2
        self.assertIn("DECK CLOCK (2/Refresh", self.line(ck, rnd=7))


# ----------------------------------------------------------------------------------------------------------- A18


class TestA18GainsSaysTheReclaim(unittest.TestCase):
    # S344 (review12 P15): `kill` in whole percent, as Lua sends it (AB.pct_n)
    GAIN = {"unit": "M1", "target": "E3", "carrier": True, "kind": "melee", "n": 1, "via": "charge", "kill": 90,
            "mean": 6.5, "worth": 2, "swing": 12}  # fmt: skip
    CARRIER = {
        "target": "E3",
        "text": "E3 carrier: defeat = you +2, the enemy -10; if it falls, a husk at (-8.9,12.5): your claim DENIED by "
        'E2; their reclaim: E2 (+10 back at the end phase unless a unit of yours is within 1" then: none; nearest M2 '
        '(21" from the husk)) (net 0 if reclaimed); not attackable this round',
    }

    def test_the_net_after_the_reclaim(self):
        out = Core._gains_line([dict(self.GAIN)], [], None, [self.CARRIER])
        self.assertIn("kill 90%", out)
        # S344 (review12 P14): the net is the enemy's, and the swing after the reclaim is said with it
        self.assertIn(
            "swing 12 (+2 you, -10 the enemy); if E2 reclaims its husk at the End Phase, the enemy's net is +0 and the "
            "swing 2",
            out,
        )

    def test_control_no_reclaim_says_nothing_more(self):
        car = dict(self.CARRIER, text="E3 carrier: defeat = you +2, the enemy -10; not attackable this round")
        out = Core._gains_line([dict(self.GAIN)], [], None, [car])
        self.assertTrue(out.endswith("swing 12 (+2 you, -10 the enemy)"), out)

    def test_the_view_lines_pass_the_carriers(self):
        v = dict(view_004(), race={"me": {"carriers": [self.CARRIER]}, "opp": {}})
        v["me"] = dict(v["me"], gains=[dict(self.GAIN)])
        self.assertIn("if E2 reclaims its husk", core_with(v)._view_lines(v).get("gains", ""))


# --------------------------------------------------------------------------------------------------- A11 / V11


class TestA11HitsShownAreNotNamedAgain(unittest.TestCase):
    HIT = [{"seq": 40, "unit": "M4", "amount": 10, "source": "an attack by E1"}]

    def test_a_woken_quiet_point_marks_its_hits_told(self):
        o = Orders()
        self.assertIsNone(o.apply(window(56, guard_m1(5), carriers_hit=self.HIT)))
        r = o.apply(window(57, None, carriers_hit=self.HIT))
        self.assertEqual(r, ("2", None))

    def test_control_hits_never_shown_are_named_with_their_span(self):
        o = Orders()
        r = o.apply(window(57, None, carriers_hit=self.HIT))
        self.assertIn("M4 lost 10 hp (an attack by E1) (this round, since the last quiet point you saw", r[1])


# ------------------------------------------------------------------------------------------------------------ V6


BH = "your Corpseleech (2) defeated this activation: Body Harvest is castable only because of it, at this window of this activation"  # noqa: E501


def bh_window(n: int, text: str = BH) -> dict:
    # out/763, 773, 781 of game 008 (player2): decisions 147, 148, 149, one defeat
    trig = {"kind": "own_defeat", "text": text, "unit": "Corpseleech (2)"}
    return window(
        n,
        rnd=5,
        options=[
            {"code": "1", "kind": "swift", "card": "Body Harvest", "label": "cast Body Harvest (2)", "trigger": trig},
            {"code": "2", "kind": "pass", "label": "pass"},
        ],
    )


class TestV6TriggeredWindowOncePerEvent(unittest.TestCase):
    def test_the_same_event_asks_once(self):
        o = Orders()
        self.assertIsNone(o.apply(bh_window(147)))
        r = o.apply(bh_window(148))
        self.assertEqual(r[0], "2")
        self.assertIn("you were asked at this event already", r[1])

    def test_the_same_decision_applied_again_still_asks(self):
        o = Orders()
        self.assertIsNone(o.apply(bh_window(147)))
        self.assertIsNone(o.apply(bh_window(147)))

    def test_control_another_defeat_asks_again(self):
        o = Orders()
        o.apply(bh_window(147))
        other = BH.replace("Corpseleech (2)", "Jonru's Collector (3)")
        self.assertIsNone(o.apply(bh_window(148, other)))

    def test_control_a_never_order_still_passes_unasked(self):
        o = Orders()
        o.swift_never.add("body harvest")
        self.assertEqual(o.apply(bh_window(147))[0], "2")


# ----------------------------------------------------------------------------------------------------------- A12


class TestA12OrdersWord(unittest.TestCase):
    def test_the_quiet_point_names_the_orders_command(self):
        o = Orders()
        o.apply(window(102, guard_m1(5)))
        self.assertIn("'orders swift <card> never' passes such windows", o.held[102])
        self.assertNotIn("; 'swift <card> never'", o.held[102])

    def test_the_no_roll_wake_names_the_orders_command(self):
        o = Orders()
        o.quiet_risk = lambda d: (("M1",), "M1 (RELIC carrier, hp 1) can be defeated this round")
        self.assertIsNone(o.apply(window(60)))
        self.assertIn("'orders swift <card> never' passes such windows", o.held[60])


# ----------------------------------------------------------------------------------------------------------- V14


class TestV14JinxOrFeverish(unittest.TestCase):
    def test_feverish_study(self):
        # out/217 of game 008 (player2), decision 45
        d = {"type": "jinx_discard", "info": "Feverish Study (your Legacy): you drew an extra card this refresh ..."}
        t = Core._jinx_help(d)
        self.assertTrue(t.startswith("Feverish Study"), t)
        self.assertNotIn("Jinx", t)

    def test_jinx(self):
        t = Core._jinx_help({"type": "jinx_discard", "info": "Jinx: you must discard a card from your hand"})
        self.assertTrue(t.startswith("Jinx"), t)
        self.assertNotIn("Feverish", t)

    def test_the_flag_wins_and_nothing_known_keeps_the_old_text(self):
        self.assertTrue(Core._jinx_help({"feverish": True, "info": "Jinx: ..."}).startswith("Feverish"))
        self.assertIsNone(Core._jinx_help({"type": "jinx_discard"}))

    def test_the_asked_line(self):
        ad = Fake([{"status": "decision", "id": 45, "seat": "player2", "type": "jinx_discard", "round": 2,
                    "info": "Feverish Study (your Legacy): you drew an extra card this refresh",
                    "options": [{"code": "1", "label": "discard Twin Flames"},
                                {"code": "2", "label": "discard Body Harvest"}]}])  # fmt: skip
        out = Core(ad).wait_for_turn(5)
        asked = next(ln for ln in out.splitlines() if ln.startswith("ASKED"))
        self.assertIn("Feverish Study (your Legacy, the refresh)", asked)
        self.assertNotIn("Jinx", asked)


# ---------------------------------------------------------------------------------------------------------- G0-20


class TestG020NoBearerSaid(unittest.TestCase):
    D = {"forced": True, "id": 163, "type": "deploy_equip_select", "options": [{"code": "1", "kind": "done",
                                                                                 "label": "done"}]}  # fmt: skip

    def view(self, hand):
        return dict(view_004(), me={"mastery": 10, "hand": hand})

    def test_an_item_in_hand_is_said(self):
        # out/816-829 of game 000 (player2): Liastrum Mindcage in hand, the item step's one option `done`
        c = core_with(self.view([{"card": "Liastrum Mindcage", "type": "attachment"},
                                 {"card": "Chimer Improvement", "type": "swift"}]))  # fmt: skip
        t = c._no_bearer_note(self.D)
        self.assertIn("Liastrum Mindcage in hand, but the item step offered no bearer", t)

    def test_control_no_item_no_line(self):
        c = core_with(self.view([{"card": "Chimer Improvement", "type": "swift"}]))
        self.assertIsNone(c._no_bearer_note(self.D))

    def test_the_auto_answer_says_it(self):
        ad = Fake([dict(self.D, status="decision", seat="player2", round=6), menu(2)])
        c = Core(ad)
        c.view_now = self.view([{"card": "Liastrum Mindcage", "type": "attachment"}])
        out = c.wait_for_turn(5)
        self.assertIn("Liastrum Mindcage in hand, but the item step offered no bearer", out)


# ---------------------------------------------------------------------------------------------------------- G0-16


class TestG016HazardInTheStop(unittest.TestCase):
    STOP = {
        "text": 'M2\'s way there is 48.2" by path, 15.5" in a straight line (more than 1.5x and 2" longer); this '
        'move ends at (-7.5,-5.1), 11.9" from the goal in a straight line (now 17.4")',
        "kind": "detour",
    }

    def test_the_stop_names_the_crossing(self):
        c = core_with(view_004())
        q = {"x": -7.5, "z": -5.1, "hazard": 3, "hp": 20, "stops": [self.STOP]}
        out = c._stops(q, "M2", False)
        self.assertIn("the path takes Hazardous 3 (M2 at 20 hp)", out)

    def test_control_a_way_round_is_no_crossing(self):
        c = core_with(view_004())
        q = {"x": -7.5, "z": -5.1, "hazard": 3, "hp": 20, "around": {"x": 1, "z": 1}, "stops": [self.STOP]}
        self.assertNotIn("Hazardous", c._stops(q, "M2", False))

    def test_the_warning_once_after_the_bang(self):
        ad = Fake([menu(1, unit="M2"), menu(2, unit="M2", ap=1)])
        q = {"x": -7.5, "z": -5.1, "moved": 6, "left": 11, "hazard": 3, "hp": 20, "valid": True,
             "warning": "M2 crosses Hazardous 3"}  # fmt: skip
        ad.query_reply["toward"] = dict(q)
        ad.query_reply["check_move"] = dict(q)
        c = Core(ad)
        c.wait_for_turn(5)
        out = c.act(["move toward E1!"])
        self.assertEqual(out.count("WARNING: M2 crosses Hazardous 3"), 1, out)


# ------------------------------------------------------------------------------------------------------- A2 / A3


class TestA2A3HuskLeave(unittest.TestCase):
    def test_a2_no_bare_unit_code(self):
        c = core_with(view_004())
        q = {"warning": 'M4 leaves husk_6\'s 1" (0.2"->7")'}
        q2, _ = c._leg_filter(q, {"shown": ["husk_leave"]})
        self.assertIsNone(q2["warning"])

    def test_a2_control_other_words_stay(self):
        c = core_with(view_004())
        q = {"warning": 'M4 leaves husk_6\'s 1" (0.2"->7"); M4 crosses Hazardous 3'}
        q2, _ = c._leg_filter(q, {"shown": ["husk_leave"]})
        self.assertEqual(q2["warning"], "M4 crosses Hazardous 3")

    def view(self):
        v = view_004()
        v["husks"] = [{"id": "husk_6", "x": 2.7, "z": 6.3}]
        return v

    def test_a3_a_later_leg_does_not_stop_on_a_husk_the_walk_started_far_from(self):
        # trail 004 p2 L227: M4 at (1.7,0.3), husk_6 at (2.7,6.3); leg 2 judged from leg 1's landing 0.2" away
        c = core_with(self.view())
        legs = [
            {"x": 2.3, "z": 7.9, "moved": 5, "left": 3},
            {"x": 4.0, "z": 12.0, "moved": 5, "left": 0,
             "check": {"valid": True, "x": 4.0, "z": 12.0, "warning": "M4 leaves husk_6's 1\" (0.2\"->7\")"}},
        ]  # fmt: skip
        self.assertIsNone(c._later_legs_stop(legs, "M4", "E1", {"x": 2.3, "z": 7.9}))

    def test_a3_control_a_unit_standing_by_the_husk_still_stops(self):
        v = self.view()
        v["units"][1].update(x=2.7, z=5.0)
        c = core_with(v)
        legs = [
            {"x": 2.9, "z": 6.0, "moved": 1, "left": 3},
            {"x": 4.0, "z": 12.0, "moved": 5, "left": 0,
             "check": {"valid": True, "x": 4.0, "z": 12.0, "warning": "M4 leaves husk_6's 1\" (0.2\"->7\")"}},
        ]  # fmt: skip
        out = c._later_legs_stop(legs, "M4", "E1", {"x": 2.9, "z": 6.0})
        self.assertIn("leaves husk_6's 1\"", out)

    def test_a3_the_walk_sends_its_second_leg(self):
        leave = {"valid": True, "x": 4.0, "z": 12.0, "warning": 'M4 leaves husk_6\'s 1" (0.2"->7")'}
        ad = Fake([menu(1, unit="M4"), menu(2, unit="M4", ap=1), menu(3, unit="M4", ap=0)])
        ad.view_data = dict(self.view(), round=2)
        ad.query_reply["toward"] = {
            "legs": [
                {"x": 2.3, "z": 7.9, "moved": 5, "left": 3},
                {"x": 4.0, "z": 12.0, "moved": 5, "left": 0, "check": dict(leave)},
            ],
            "x": 4.0,
            "z": 12.0,
            "moves_left": 0,
        }
        ad.query_reply["check_move"] = dict(leave)
        c = Core(ad)
        c.wait_for_turn(5)
        out = c.act(["move toward E1 all"])
        self.assertEqual(len(ad.answers), 2, out)

    def test_a3_the_queued_leg_drops_it_too(self):
        c = core_with(self.view())
        q = {"valid": True, "warning": 'M4 leaves husk_6\'s 1" (0.2"->7")'}
        q2, _ = c._leg_filter(q, {"shown": [], "husk_far": ["husk_6"]})
        self.assertEqual(c._husk_leave(q2), [])
        q3, _ = c._leg_filter(q, {"shown": []})
        self.assertEqual(len(c._husk_leave(q3)), 1)


# ---------------------------------------------------------------------------------------------------------- G0-02


class TestG002ShotFreeHits(unittest.TestCase):
    ROW = {"unit": "M2", "target": "E2", "kind": "ranged", "n": 1, "hit": 60, "mean": 3, "kill": 1.0, "worth": 6,
           "ev": 6}  # fmt: skip

    # S343 (step 12 join): the Lua rows send `falls_first` / `kill_if_stands` (AB.shot_rows), never `survive`
    def test_the_free_hits_and_the_survival(self):
        out = Core._shot_texts({"shots": [dict(self.ROW, free_hits=["E4"], falls_first=65, kill_if_stands=100)]})[0]
        self.assertIn(
            "[free hits before it attacks: E4; they defeat M2 first 65%; kill 100% if it stands; the kill % above "
            "counts that]",
            out,
        )

    def test_without_a_survival_figure(self):
        out = Core._shot_texts({"shots": [dict(self.ROW, free_hits=["E4", "E5"])]})[0]
        self.assertIn("[free hits before it attacks: E4, E5; they cannot defeat M2 first]", out)

    def test_control_an_older_row_is_unchanged(self):
        self.assertNotIn("free hits", Core._shot_texts({"shots": [dict(self.ROW)]})[0])


# ---------------------------------------------------------------------------------------------------------- G0-15


def surge(n: int, uid: str = "M1") -> dict:
    # out/130 of game 001 (player1): decision 25
    return {
        "status": "decision",
        "id": n,
        "seat": "player1",
        "type": "relentless_surge",
        "unit": uid,
        "unit_mine": True,
        "own_activation": True,
        "round": 1,
        "info": f'RELENTLESS SURGE: no enemy {uid} cannot attack now comes into its reach with the 3" move, nor by a '
        "charge or a move and an attack after it",
        "options": [
            {"card": "Consume Carcass", "code": "1", "kind": "discard", "label": "discard Consume Carcass (2)"},
            {"code": "4", "kind": "decline", "label": "decline"},
        ],
    }


class TestG015SurgeDefault(unittest.TestCase):
    def core(self, husks=None, xp=None):
        c = core_with(dict(view_004(), husks=husks or []))
        if xp:
            c.last = {"xp:M1": xp}
        return c

    def test_nothing_to_gain_is_declined_and_said_once(self):
        c = self.core()
        r = c._auto_rule(surge(25))
        self.assertEqual(r[0], "4")
        self.assertIn("declined Relentless Surge as M1 activates", r[1])
        self.assertEqual(c._auto_rule(surge(29)), ("4", None))

    def test_control_a_husk_by_the_surge_wakes(self):
        h = [
            {"id": "husk_2", "could_with": ["M1 with Relentless Surge (your Legacy) or Adrenaline Rush (in your hand)"]}
        ]
        self.assertIsNone(self.core(husks=h)._auto_rule(surge(25)))

    def test_control_a_new_reach_wakes(self):
        # S344 (review12 P3): the Lua INFO's two other forms (AB.CHOICE_INFO.relentless_surge), never a made-up one
        for info in (
            'RELENTLESS SURGE: no enemy M1 cannot attack now comes into its reach with the 3" move alone; with its AP '
            "after the move it can attack what it cannot this activation without it: E4 melee charge after the move "
            "to (2.1,-3.4)",
            "RELENTLESS SURGE: the 3\" move brings into M1's attack reach: E2 melee from (1.5,2.0)",
        ):
            d = surge(25)
            d["info"] = info
            self.assertIsNone(self.core()._auto_rule(d), info[:60])

    def test_control_an_exposure_to_escape_wakes(self):
        xp = "M1: rest of this round: E1 melee x2 = 2 attacks, mean 9 dmg on hp 10, together kill 40%"
        self.assertIsNone(self.core(xp=xp)._auto_rule(surge(25)))

    def test_control_a_standing_order_answers_first(self):
        ad = Fake([surge(25), menu(2)])
        c = Core(ad)
        c.orders.prompts["relentless_surge"] = "always"
        c.wait_for_turn(5)
        self.assertEqual(ad.answers[0][1], "1")


# ------------------------------------------------------------------------------------------------------- V4 / R9


class TestV4ExpropriateReplaySaid(unittest.TestCase):
    # out/987 of game 008 (player1): the replay as this seat's feed had it (the "[Expropriate] Blue plays Twin Flames
    # without spending echo." line reached player2 only)
    FEED = [
        "Blue plays Expropriate in response to Twin Flames. {walk=16 played}",
        "[banished] Expropriate: Blue banishes Body Harvest from Blue's discard pile",
        "[Expropriate] Blue banishes Body Harvest (basic) from the discard pile: Twin Flames is cancelled.",
        "Twin Flames is cancelled -- it does not resolve (the card and its echo are spent).",
        "[spell] Blue casts Twin Flames (channel) {walk=17 played}",
        "[spell] Blue's Twin Flames targets M2 (Conclave Scholar), M6 (Spellbound Gargoyle)",
        "[OPP] ability_choice -> replay {walk=17}",
        "[swift] Blue casts Chimer Improvement on E1 (Abyssal Hybrid) {walk=18 played}",
    ]

    def lines(self, feed):
        c = Core(Fake([]))
        c.seat = "player1"
        return c, c._seat_lines(list(feed), {"seat": "player1"})

    def test_the_replay_cast_is_said(self):
        _c, out = self.lines(self.FEED)
        cast = next(x for x in out if "casts Twin Flames" in x)
        self.assertIn("Expropriate's replay of the cancelled Twin Flames: played free, no echo spent", cast)
        # (the replay answer: named on the Lua side now, AB.opp_answer_text; s341 R9, s344 L9)

    def test_control_another_cast_is_not_tagged(self):
        _c, out = self.lines(self.FEED)
        self.assertNotIn("Expropriate", next(x for x in out if "Chimer Improvement on" in x))

    def test_control_a_cast_with_no_cancel_before_it(self):
        _c, out = self.lines([x for x in self.FEED if not x.startswith("[Expropriate]")])
        self.assertFalse(any("replay of the cancelled" in x for x in out if isinstance(x, str)))


# ----------------------------------------------------------------------------------------------- guides / combos


class TestGuideTexts(unittest.TestCase):
    def test_jonru_deck_clock_line(self):
        for f in ("DECKS_TUNED.md", "DECKS_COMMUNITY.md"):
            t = (HERE / f).read_text(encoding="utf-8")
            self.assertIn("- Deck clock: Feverish Study draws 3 each Refresh", t, f)
            self.assertIn("Jonru is the side that must score", t, f)

    def test_polinore_shield_combo_names_relentless(self):
        d = json.loads((HERE / "COMBOS.json").read_text(encoding="utf-8"))
        play = next(p for p in d["polinore"]["plays"] if p["name"] == "A shield for Polinore")
        self.assertIn("Relentless attacker's damage cannot be absorbed", play["fails"])


if __name__ == "__main__":
    unittest.main()
