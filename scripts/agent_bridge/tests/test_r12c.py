"""Round 12c, the Python side (review9b on games v13 / v14, and the Lua side's round 12b): Fake-adapter tests of
core.py, the handbook and the deck primer.

    python -m unittest scripts.agent_bridge.tests.test_r12c
"""

from __future__ import annotations

import json
import re
import sys
import tempfile
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parents[1]
ROOT = HERE.parents[1]
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(Path(__file__).resolve().parent))
import core as _C  # noqa: E402
from core import (  # noqa: E402
    HAND_GATED,
    HAND_GATED_FALLBACK,
    PROMPT_HELP,
    Core,
    lua_hand_gated,
    seat_events,
    you_words,
)
from test_core import VIEW, Fake, menu, prompt  # noqa: E402

WAIT_OPP = {"status": "waiting", "who": "opponent"}
NOT_OFFERED = (
    "FRENZIED: M1 can charge an enemy now, so the engine refuses its end, move, shift, attack and skills until it has "
    "charged. NOT OFFERED (the engine refuses them now): end activation (Frenzied: must charge an enemy); move toward "
    "E1 (Knight) (Frenzied: must charge an enemy first)"
)
FRENZIED_OPTS = [
    {"code": "1", "label": "charge E1", "kind": "charge", "target": "E1"},
    {"code": "2", "label": "cast Fireball", "kind": "spell", "card": "Fireball"},
]


def view(**kw):
    v = json.loads(json.dumps(VIEW))
    v.update(kw)
    return v


def frenzied(i, ap=2):
    return dict(menu(i, ap=ap, opts=FRENZIED_OPTS), info=NOT_OFFERED)


def two_seat(ad, seat="player1"):
    c = Core(ad, two_seat=True)
    c.seat = seat
    c.window_wait_s = 0.5
    return c


def hand_over_on(ids):
    def on_answer(dec, code, value, ad):
        if dec and dec.get("id") in ids:
            return {"delivered": f"answer {code or value}", "events": [], "next": dict(WAIT_OPP)}
        return None

    return on_answer


class TestHandGatedFromLua(unittest.TestCase):
    """Part 3: core's hand-gated list is the Lua table, read at start-up; no hard-coded count."""

    def lua_set(self):
        # an independent reader of the same table (test_r12's), so a fault in core's reader shows
        src = (ROOT / "lua" / "agent_view.lua").read_text(encoding="utf-8")
        m = re.search(r"AB\.HAND_GATED = \{(.*?)\n    \}", src, re.S)
        self.assertIsNotNone(m)
        return set(re.findall(r"^\s*([a-z_]+) = true", m.group(1), re.M))

    def test_core_reads_the_lua_table(self):
        self.assertEqual(lua_hand_gated(), self.lua_set())
        self.assertEqual(set(HAND_GATED), self.lua_set() | set(HAND_GATED_FALLBACK))

    def test_the_fallback_names_no_type_the_lua_table_dropped(self):
        self.assertLessEqual(set(HAND_GATED_FALLBACK), self.lua_set())

    def test_the_reader(self):
        src = (
            "local x = 1\n"
            "    AB.HAND_GATED = {\n"
            "        swift_reaction = true, -- a comment with } in it\n"
            "        -- commented_out = true,\n"
            '        ["deploy_equip_select"] = true,\n'
            "    }\n"
            "    AB.HAND_GATED.late_one = true\n"
            '    AB.HAND_GATED["late_two"] = true\n'
            "    -- AB.HAND_GATED.never_this = true\n"
        )
        with tempfile.TemporaryDirectory() as td:
            p = Path(td) / "agent_view.lua"
            p.write_text(src, encoding="utf-8")
            self.assertEqual(lua_hand_gated(p), {"swift_reaction", "deploy_equip_select", "late_one", "late_two"})
            self.assertIsNone(lua_hand_gated(Path(td) / "missing.lua"))

    def test_a_type_only_the_lua_table_has_is_filtered(self):
        extra = sorted(set(HAND_GATED) - set(HAND_GATED_FALLBACK))
        self.assertTrue(extra, "the Lua table has grown past the fallback (deploy_equip_select, review9b N3)")
        for ty in extra:
            self.assertEqual(seat_events([f"[OPP] {ty} -> me done", "[damage] x"], "player1"), ["[damage] x"])


class TestPromptHelp(unittest.TestCase):
    def test_lines(self):
        ci = PROMPT_HELP["chaotic_impulse"]
        self.assertIn("paying its echo", ci)
        self.assertIn("stays on top of your deck", ci)
        self.assertNotIn("discarded", ci)
        self.assertNotIn("free", ci)
        self.assertIn("2 echo less", PROMPT_HELP["liastrum_transmuter"])
        self.assertNotIn("Pays when", PROMPT_HELP["relentless_surge"])
        self.assertIn("moves, charges, shoots", PROMPT_HELP["retaliation_offer"])
        self.assertIn("Counterattack / Riposte): a 0-AP melee attack", PROMPT_HELP["retaliation_offer"])
        self.assertNotIn("was attacked in melee", PROMPT_HELP["retaliation_offer"])
        self.assertIn("any point", PROMPT_HELP["turn:placement"])


class TestFrenziedEnd(unittest.TestCase):
    """A Frenzied menu leaves out the end the engine refuses: a plan's 'end' and 'end all' stop once, nothing sent."""

    def test_end_step(self):
        for step in ("end", "end!"):
            ad = Fake([frenzied(1)])
            core = Core(ad)
            core.wait_for_turn(1)
            out = core.act([step])
            self.assertEqual(ad.answers, [], out)
            self.assertIn("the engine refuses 'end' for M1 now (Frenzied: must charge an enemy)", out)
            self.assertEqual(out.count("NOT OFFERED"), 1, out)
            self.assertNotIn("'end' ends its activation", out)

    def test_end_all_stops_once(self):
        for step in ("end all", "end all!"):
            ad = Fake([frenzied(1)])
            core = Core(ad)
            core.wait_for_turn(1)
            out = core.act([step])
            self.assertEqual(ad.answers, [], out)
            self.assertEqual(out.count("STOPPED"), 1, out)
            if step == "end all!":
                self.assertIn("STOPPED in 'end all' at M1: the engine refuses 'end'", out)

    def test_end_then_end_all(self):
        ad = Fake([frenzied(1)])
        core = Core(ad)
        core.wait_for_turn(1)
        out = core.act(["end", "end all!"])
        self.assertEqual(ad.answers, [])
        self.assertIn("the engine refuses 'end'", out)

    def test_after_a_step(self):
        first = FRENZIED_OPTS + [{"code": "3", "label": "end activation", "kind": "end"}]
        ad = Fake([menu(1, opts=first), frenzied(2, ap=1)])
        core = Core(ad)
        core.wait_for_turn(1)
        out = core.act(["cast Fireball", "end"])
        self.assertEqual([a[0] for a in ad.answers], [1])
        self.assertIn("STOPPED at step 2 ('end'): the engine refuses 'end'", out)

    def test_a_structured_gated_list(self):
        d = dict(menu(1, opts=FRENZIED_OPTS), gated=[{"label": "end activation", "kind": "end", "reason": "Frenzied"}])
        self.assertEqual(Core._end_refused(d), "Frenzied")
        self.assertIsNone(Core._end_refused(menu(1)))


class TestMoveWaiting(unittest.TestCase):
    def test_its_text_never_moved_to(self):
        txt = "M13 has not moved yet (still at (1.0,1.0)): its move to (3.0,4.0) waits on a prompt the engine raised first"

        def on_answer(dec, code, value, ad):
            mw = {"unit": "M1", "x": 1, "z": 1, "to_x": 3, "to_z": 4, "text": txt}
            return {"delivered": "value", "events": [], "move_waiting": mw, "next": menu(2, ap=1)}

        ad = Fake([menu(1), menu(2, ap=1)], on_answer)
        core = Core(ad)
        core.wait_for_turn(1)
        out = core.act(["move 3,4"])
        self.assertIn(txt, out)
        self.assertNotIn("moved to", out)
        self.assertNotIn("move to (3,4)", out)


class TestUseless(unittest.TestCase):
    """A spell option or a spell's target the bridge marks `useful = false` stops once; '!' sends it."""

    WHY = "no copy of Boar in your deck"

    def opts(self, useful=False):
        o = {"code": "1", "label": "cast Duplicate", "kind": "spell", "card": "Duplicate"}
        if not useful:
            o.update(useful=False, why_not=self.WHY)
        return [o, {"code": "2", "label": "end activation", "kind": "end"}]

    def test_the_cast_option(self):
        ad = Fake([menu(1, opts=self.opts()), menu(2, ap=1)])
        core = Core(ad)
        core.wait_for_turn(1)
        out = core.act(["cast Duplicate"])
        self.assertEqual(ad.answers, [])
        self.assertIn(f"cast Duplicate would do nothing now: {self.WHY}", out)
        out2 = core.act(["cast Duplicate!"])
        self.assertEqual([a[:2] for a in ad.answers], [(1, "1")], out2)

    def test_the_target(self):
        tgt = [
            {"code": "1", "label": "target M3 (Boar)", "kind": "target", "target": "M3", "useful": False},
            {"code": "2", "label": "cancel"},
        ]
        tgt[0]["why_not"] = self.WHY
        for step, n in (("cast Duplicate on M3", 1), ("cast Duplicate on M3!", 2)):
            ad = Fake([menu(1, opts=self.opts(True)), prompt(2, "action_select_spell_target", tgt), menu(3, ap=1)])
            core = Core(ad)
            core.wait_for_turn(1)
            out = core.act([step])
            self.assertEqual(len(ad.answers), n, out)
            if n == 1:
                self.assertIn("STOPPED at step 1's target", out)
                self.assertIn(self.WHY, out)
                self.assertNotIn("NOT CARRIED OUT", out)


class TestEquipForms(unittest.TestCase):
    OPTS = [
        {"code": "1", "label": "equip Horned Helmet on M2 (Knight)", "kind": "equip", "card": "Horned Helmet",
         "target": "M2"},
        {"code": "2", "label": "equip Horned Helmet on M4 (Raider)", "kind": "equip", "card": "Horned Helmet",
         "target": "M4"},
        {"code": "3", "label": "cancel"},
    ]  # fmt: skip

    def test_forms(self):
        for step in ("M4", "target M4", "on M4", "equip M4", "equip Horned Helmet on M4", "Horned Helmet on M4",
                     "equip horned on M4", "equip Horned Helmet on M4 (Raider)", "M4 (Raider)"):  # fmt: skip
            ad = Fake([prompt(1, "deploy_equip_target", self.OPTS), menu(2)])
            core = Core(ad)
            core.wait_for_turn(1)
            core.act([step])
            self.assertEqual([a[:2] for a in ad.answers], [(1, "2")], step)

    def test_a_wrong_item_or_unit(self):
        ad = Fake([prompt(1, "deploy_equip_target", self.OPTS)])
        core = Core(ad)
        core.wait_for_turn(1)
        self.assertIn("no equip on M9", core.act(["M9"]))
        self.assertIn("no equip on M4 at this prompt of 'axe'", core.act(["equip Axe on M4"]))
        self.assertEqual(ad.answers, [])

    def test_after_the_item_pick(self):
        sel = [{"code": "1", "label": "Horned Helmet (2)", "kind": "item", "card": "Horned Helmet"}]
        ad = Fake([prompt(1, "deploy_equip_select", sel), prompt(2, "deploy_equip_target", self.OPTS), menu(3)])
        core = Core(ad)
        core.wait_for_turn(1)
        core.act(["1", "equip Horned Helmet on M2"])
        self.assertEqual([a[:2] for a in ad.answers], [(1, "1"), (2, "1")])


class TestEventForms(unittest.TestCase):
    def test_an_enemy_channel_cast_line_stops_a_plan(self):
        line = "[spell] Blue casts Consume Carcass (channel) on E2"
        m2 = dict(menu(2, unit="M6"), events=[line])
        ad = Fake([menu(1, unit="M6"), m2], hand_over_on({1}))
        core = two_seat(ad)
        core.wait_for_turn(5)
        out = core.act(["move 1,2", "attack E1"])
        # round 13 (review10a T12(1)): a seat reads the engine's colours as "Blue (enemy)" / "Red (you)"
        self.assertIn(f"the enemy reacted: {you_words(line, 'player1')}", out)
        self.assertEqual(len(ad.answers), 1)
        own = two_seat(Fake([]))
        own.events = ["[spell] Red casts Fireball (channel) on E1"]
        self.assertIsNone(own._opp_verdict(0, 0, []))

    def test_new_answer_forms(self):
        for line, stops in (
            ("[OPP] damage_absorb -> decline absorb", False),
            ("[OPP] retaliation_offer -> decline retaliation", False),
            ("[OPP] damage_absorb -> absorb", True),
            # amended round 17 (review14d M1, ruling 40): a cast's slot line is held until the cast resolves, so the
            # target answer stops the plan with its resolution line
            (
                "[OPP] action_select_spell_target -> E12 (Fleshripper) (for Writhing Pain)|"
                "[swift] Blue casts Writhing Pain on E12 (Fleshripper)",
                True,
            ),
            ("[OPP] chaotic_impulse -> cast Writhing Pain (revealed: Writhing Pain)  [revealed]", True),
        ):
            m2 = dict(menu(2, ap=1), events=line.split("|"))
            ad = Fake([menu(1), m2, menu(3, ap=0)], hand_over_on({1}))
            core = two_seat(ad)
            core.wait_for_turn(5)
            out = core.act(["move 1,2", "attack E1"])
            self.assertEqual("reacted" in out, stops, (line, out))
            self.assertEqual("window passed" in out, not stops, (line, out))

    def test_private_lines_by_seat_word(self):
        ev = ["[private Red] MIND HARVEST: you look at the enemy's hand ...", "[damage] x"]
        self.assertEqual(seat_events(ev, "player1"), ev)
        self.assertEqual(seat_events(ev, "player2"), ["[damage] x"])
        self.assertEqual(seat_events(ev, None), ["[damage] x"])

    def test_private_line_in_a_waiting_reply_and_an_answer(self):
        secret = "[private player1] MIND HARVEST: Boar, Fireball"
        ad = Fake([dict(WAIT_OPP, events=[secret])])
        c2 = two_seat(ad, "player2")
        c2.wait_for_turn(0.5)
        self.assertNotIn(secret, c2.events)

        def on_answer(dec, code, value, ad):
            return {"delivered": "x", "events": [secret], "next": menu(2, ap=1)}

        ad2 = Fake([dict(menu(1), seat="player2"), dict(menu(2, ap=1), seat="player2")], on_answer)
        c3 = two_seat(ad2, "player2")
        c3.wait_for_turn(1)
        self.assertNotIn("Boar", c3.act(["cast Fireball"]))

    def test_andravon_public_line_and_decline(self):
        # delegated ruling 21: once paid, the discard and the amount prevented are public; a decline shows nothing new
        paid = "[OPP] andravons_protection -> discard Answer the Call: prevents 3 of 6 to E5"
        m2 = dict(menu(2, ap=1), events=[paid])
        ad = Fake([menu(1), m2], hand_over_on({1}))
        core = two_seat(ad)
        core.wait_for_turn(5)
        out = core.act(["move 1,2", "attack E1"])
        self.assertIn("Answer the Call: prevents 3 of 6 to E5", out)
        dec = dict(menu(2, ap=1), events=["[OPP] andravons_protection -> decline"])
        ad2 = Fake([menu(1), dec, menu(3, ap=0)], hand_over_on({1}))
        c2 = two_seat(ad2)
        c2.wait_for_turn(5)
        out2 = c2.act(["move 1,2", "attack E1"])
        self.assertNotIn("Answer the Call", out2)
        self.assertNotIn("prevent", out2)


class TestDeckFacts(unittest.TestCase):
    FACT = "DECK: this takes 1 card off your deck (23 -> 22): your first Refresh short stays R13 (the enemy's: R14)"

    def test_clock_lists(self):
        ck = {
            "me": {"deck": 23, "need": 2, "short_round": 13, "deck_takers": ["Duplicate (hand)"]},
            "opp": {"deck": 24, "need": 2, "short_round": 14, "extra_draws": ["Hammerhaft's Heritage (Legacy)"]},
            "first_short": "me",
            "margin_rounds": 1,
        }
        ad = Fake([menu(1)])
        # AMENDED S319 (triage7 item 1): the deck end's words only within 2 rounds of it; R11 for the R13 short Refresh
        ad.view_data = view(round=11, clock=ck)
        out = Core(ad).wait_for_turn(1)
        self.assertIn("short at the R13 Refresh [takes off it: Duplicate (hand)]", out)
        self.assertIn("[draws: Hammerhaft's Heritage (Legacy)]", out)
        self.assertEqual(out.count("Duplicate (hand)"), 1)

    def test_a_deck_fact_once(self):
        opts = [
            {"code": "1", "label": "cast Duplicate", "kind": "swift", "card": "Duplicate", "text": self.FACT},
            {"code": "2", "label": "cast Duplicate on M2", "kind": "swift", "card": "Duplicate",
             "text": self.FACT + "; copies M2"},
            {"code": "3", "label": "decline", "kind": "decline"},
        ]  # fmt: skip
        d = dict(prompt(1, "swift_reaction", opts), info="MASTERY PENDING (...): E3 (Boar): +3 for you. " + self.FACT)
        out = Core(Fake([d])).wait_for_turn(1)
        self.assertEqual(out.count("DECK: this takes"), 1, out)
        self.assertEqual(out.count("MASTERY PENDING"), 1, out)
        self.assertIn("copies M2", out)


class TestNewlyLegalEnd(unittest.TestCase):
    """review9b N9: a pre-written 'end' stops when an earlier step of the plan made a new action legal."""

    BC = {"code": "5", "label": "skill Battle Cry on M2", "kind": "skill", "skill": "Battle Cry", "target": "M2"}

    def run_plan(self, plan, after_opts, first_opts=None):
        first = menu(1, opts=first_opts) if first_opts else menu(1)
        ad = Fake([first, menu(2, ap=1, opts=after_opts)])
        core = Core(ad)
        core.wait_for_turn(1)
        return ad, core.act(plan)

    def test_a_move_brought_a_skill_into_range(self):
        after = menu(2)["options"] + [self.BC]
        ad, out = self.run_plan(["move 1,2", "end"], after)
        self.assertEqual(len(ad.answers), 1)
        self.assertIn(
            "STOPPED before step 2 ('end'): M1 has 1 AP and an earlier step made legal: skill Battle Cry on M2", out
        )
        self.assertIn("'end!' ends anyway", out)
        ad2, out2 = self.run_plan(["move 1,2", "end!"], after)
        self.assertEqual([a[:2] for a in ad2.answers], [(1, "1"), (2, "4")], out2)

    def test_an_attack_after_the_move(self):
        first = [o for o in menu(1)["options"] if o["kind"] != "attack"]
        ad, out = self.run_plan(["move 1,2", "end"], menu(2)["options"], first_opts=first)
        self.assertIn("made legal: attack E1 (Knight)", out)
        self.assertEqual(len(ad.answers), 1)

    def test_quiet_when_nothing_new(self):
        ad, out = self.run_plan(["move 1,2", "end"], menu(2)["options"])
        self.assertNotIn("made legal", out)
        self.assertEqual(len(ad.answers), 2)
        useless = dict(self.BC, useful=False, why_not="no ally in range")
        ad2, out2 = self.run_plan(["move 1,2", "end"], menu(2)["options"] + [useless])
        self.assertNotIn("made legal", out2)


class TestActivationWindowOrders(unittest.TestCase):
    """review9b N11: 'vs' orders answer reaction windows only; 'when X activates' orders answer activation starts."""

    OPTS = [
        {"code": "1", "label": "cast Dreadheart's Presence (2)", "kind": "swift", "card": "Dreadheart's Presence"},
        {"code": "2", "label": "decline", "kind": "decline"},
    ]

    def window(self, unit="E5", kind="enemy_activation_start", **kw):
        d = dict(prompt(1, "swift_reaction", self.OPTS), unit=unit, swift_window={"kind": kind}, stakes={"echo": 6})
        d.update(kw)
        return d

    def core(self, orders):
        c = Core(Fake([]))
        c.orders.units = {"E5": {"id": "E5", "seeker": True}, "E6": {"id": "E6"}}
        c.set_orders(orders)
        return c

    def test_when_seeker_activates(self):
        c = self.core("swift dreadheart's presence when seeker activates")
        self.assertEqual(c.orders.apply(self.window("E5"))[0], "1")
        self.assertEqual(c.orders.apply(self.window("E6"))[0], "2")
        self.assertEqual(c.orders.apply(self.window("E6", kind="x", info="window: enemy_activation_start"))[0], "2")
        self.assertEqual(c.orders.apply(self.window("E6", kind="x", trigger="activation_start"))[0], "2")

    def test_when_unit_and_any(self):
        self.assertEqual(
            self.core("swift dreadheart's presence when e6 activates").orders.apply(self.window("E6"))[0], "1"
        )
        self.assertEqual(
            self.core("swift dreadheart's presence when e6 activates").orders.apply(self.window("E5"))[0], "2"
        )
        self.assertEqual(
            self.core("swift dreadheart's presence when any activates").orders.apply(self.window("E6"))[0], "1"
        )

    def test_can_attack(self):
        act = {"unit": "E6", "seeker": False, "can_attack": ["M2"], "can_attack_carrier": True}
        w = self.window("E6", stakes={"echo": 6, "unit": "E6", "mine": False, "activation": act})
        for order, code in (
            ("when any activates and can attack m2", "1"),
            # round 14 (review11c V2, the guard): E6 can attack a carrier of the seat here, so a decline by the
            # order wakes the agent (None) instead of declining
            ("when any activates and can attack m3", None),
            ("when any activates and can attack carrier", "1"),
            ("when any activates and can attack your seeker", None),
            ("when e6 activates and can attack any", "1"),
        ):
            got = self.core("swift dreadheart's presence " + order).orders.apply(w)
            self.assertEqual(got[0] if got else None, code, order)
        # round 14: with no carrier or Seeker in its reach the order declines as before
        w2 = self.window(
            "E6", stakes={"echo": 6, "unit": "E6", "mine": False, "activation": dict(act, can_attack_carrier=False)}
        )
        self.assertEqual(
            self.core("swift dreadheart's presence when any activates and can attack m3").orders.apply(w2)[0], "2"
        )
        # the Lua side's `activating` field wins over the last view; no reach data for the condition: it wakes you
        self.assertIsNone(
            self.core("swift dreadheart's presence when any activates and can attack m2").orders.apply(
                self.window("E6")
            )
        )
        w2 = self.window("E5", activating={"id": "E5", "seeker": False})
        self.assertEqual(self.core("swift dreadheart's presence when seeker activates").orders.apply(w2)[0], "2")

    def test_vs_any_does_not_cover_activation_starts(self):
        c = self.core("swift dreadheart's presence vs any")
        self.assertIsNone(c.orders.apply(self.window("E5")))
        react = self.window("E5", kind="attack", stakes={"echo": 6, "unit": "M2", "mine": True})
        self.assertEqual(c.orders.apply(react)[0], "1")

    def test_a_when_order_does_not_cover_reaction_windows(self):
        c = self.core("swift dreadheart's presence when any activates")
        self.assertIsNone(c.orders.apply(self.window("E5", kind="attack", stakes={"echo": 6, "unit": "M2"})))

    def test_never_and_reserve(self):
        self.assertEqual(self.core("swift dreadheart's presence never").orders.apply(self.window())[0], "2")
        c = self.core("swift dreadheart's presence when any activates; reserve 5")
        self.assertEqual(c.orders.apply(self.window())[0], "2")

    def test_the_listing_says_which_windows(self):
        out = Core(Fake([])).set_orders(
            "swift presence when seeker activates; swift shield vs any; swift ward never; decline swifts"
        )
        self.assertIn("swift presence when seeker activates [activation starts]", out)
        self.assertIn("swift shield vs any [reaction windows]", out)
        self.assertIn("swift ward never [every window]", out)
        self.assertIn("decline swifts [every window]", out)

    def test_units_survive_a_new_order(self):
        c = self.core("swift dreadheart's presence when seeker activates")
        c.set_orders("reserve 0")
        self.assertEqual(c.orders.apply(self.window("E5"))[0], "1")


class TestLeavingEngagement(unittest.TestCase):
    """review9b N18: the game side's flag for a move that leaves an engagement stops the plan like Hazardous."""

    def test_a_raw_move(self):
        for lv in (["E5"], [{"id": "E5"}], "M1 leaves E5: E5 gets a free hit"):
            ad = Fake([menu(1), menu(2, ap=1)])
            ad.query_reply["check_move"] = {"valid": True, "leaves": lv}
            core = Core(ad)
            core.wait_for_turn(1)
            out = core.act(["move 3,4"])
            self.assertEqual(ad.answers, [], out)
            self.assertIn("E5", out)
            self.assertIn("nothing was sent", out)
            out2 = core.act(["move 3,4!"])
            self.assertEqual(len(ad.answers), 1, out2)
        self.assertIn("leaves its engagement with E5: it gets a free hit", Core._leaves({"leaves": ["E5"]}))

    def test_a_menu_option(self):
        opts = [{"code": "1", "label": "move toward E9", "kind": "move", "x": 1.0, "z": 2.0, "leaves": ["E5", "E6"]}]
        ad = Fake([menu(1, opts=opts + menu(1)["options"][1:])])
        core = Core(ad)
        core.wait_for_turn(1)
        out = core.act(["1"])
        self.assertIn("leaves its engagement with E5, E6: each gets a free hit", out)
        self.assertEqual(ad.answers, [])

    def test_no_double_line_when_the_stops_say_it(self):
        q = {"stops": ["M1 leaves its engagement with E5 ..."], "leaves": ["E5"]}
        self.assertEqual(Core(Fake([]))._stops(q, "M1", False).count("leaves"), 1)


class TestPlacement(unittest.TestCase):
    """review9b N19: a free point at terrain / husk placement; the terrain list as it grows and after placement."""

    OPTS = [
        {"code": "1", "label": "terrain at 0,0 yaw 0"},
        {"code": "2", "label": "terrain at 0,0 yaw 90"},
        {"code": "3", "label": "skip terrain"},
    ]
    TY = "turn:placement:terrain_1"

    def test_listed_and_free_points(self):
        for step, want in (("0,0 yaw 90", ("2", None)), ("terrain at 0,0", ("1", None)),
                           ("12,-4 yaw 45", (None, {"destination": [12.0, -4.0], "yaw": 45.0})),
                           ("at 12,-4", (None, {"destination": [12.0, -4.0]})),
                           ("place 12,-4", (None, {"destination": [12.0, -4.0]}))):  # fmt: skip
            ad = Fake([prompt(1, self.TY, self.OPTS), prompt(2, "turn:placement:terrain_2", self.OPTS)])
            core = Core(ad)
            core.wait_for_turn(1)
            out = core.act([step])
            self.assertEqual(ad.answers[0][1:], want, (step, out))

    def test_husk_point(self):
        ad = Fake([prompt(1, "turn:placement:husks", [{"code": "1", "label": "husk at 9,-12"}]), menu(2)])
        core = Core(ad)
        core.wait_for_turn(1)
        core.act(["husk 3,5"])
        self.assertEqual(ad.answers[0][1:], (None, {"destination": [3.0, 5.0]}))

    def test_a_point_not_taken(self):
        def on_answer(dec, code, value, ad):
            return {"delivered": "value", "events": [], "next": prompt(1, self.TY, self.OPTS)}

        ad = Fake([prompt(1, self.TY, self.OPTS)], on_answer)
        core = Core(ad)
        core.wait_for_turn(1)
        out = core.act(["12,-4"])
        self.assertIn("REFUSED at step 1", out)
        self.assertIn("not placed there", out)

    def test_the_terrain_list(self):
        piece = {"name": "Deathshroud Mire", "x": 3, "z": 4, "r": 3, "skills": ["Concealing"], "regions": []}
        ad = Fake([prompt(1, self.TY, self.OPTS)])
        ad.view_data = view(terrain=[])
        core = Core(ad)
        self.assertNotIn("TERRAIN", core.wait_for_turn(1))
        ad.view_data = view(terrain=[piece])
        ad.queue = [prompt(2, "turn:placement:husks", [{"code": "1", "label": "husk at 9,-12"}])]
        self.assertIn("Deathshroud Mire", core.wait_for_turn(1))
        ad.queue = [prompt(3, "turn:placement:husks", [{"code": "1", "label": "husk at 9,-12"}])]
        self.assertNotIn("Deathshroud Mire", core.wait_for_turn(1), "unchanged: not again")
        piece2 = dict(piece, name="Noxious Fleshgardens", x=-3)
        ad.view_data = view(terrain=[piece, piece2])
        ad.queue = [menu(4)]
        out = core.wait_for_turn(1)
        self.assertIn("Noxious Fleshgardens", out, "the first view after placement shows the list once more")
        ad.queue = [menu(5)]
        self.assertNotIn("TERRAIN", core.wait_for_turn(1))
        self.assertEqual(ad.views[-1], ("M1", False))


class TestSmallRows(unittest.TestCase):
    def test_new_prompt_stop_says_why(self):
        # review9b N20(6): the matcher's reason for a step that does not answer the prompt that opened
        dz = prompt(2, "distract", [{"code": "1", "label": "distract"}, {"code": "2", "label": "do not distract"}])
        ad = Fake([menu(1), dz])
        core = Core(ad)
        core.wait_for_turn(1)
        out = core.act(["attack E1", "charge E9"])
        self.assertIn("a new prompt needs a choice (distract); step 2 'charge E9' does not answer it:", out)

    def test_a_dead_target(self):
        # review9b N20(7): the attack's target was defeated by an earlier step
        ad = Fake([menu(1, opts=[{"code": "4", "label": "end activation", "kind": "end"}])])
        ad.query_reply["reach"] = {"reach": [{"id": "E2", "why": "out of range"}]}
        core = Core(ad)
        core.wait_for_turn(1)
        self.assertIn("E7 is not on the board now (defeated or removed)", core.act(["attack E7"]))


class TestRemoteSeatPrompts(unittest.TestCase):
    """The console seat is remote: prompts the bot used to answer reach the seat; quiet points pass by default."""

    PRO = [
        {"code": "1", "label": "cast Shield of Andravos (2)", "kind": "swift", "card": "Shield of Andravos"},
        {"code": "2", "label": "pass", "kind": "pass"},
    ]

    def test_help_lines(self):
        for ty in ("enforce_balance_discard", "concurrent_trigger_order", "concurrent_trigger_side", "essence_burst",
                   "soul_sacrifice", "catalyst", "convoke_fallen", "necrophage", "proactive_swift_window",
                   "demand_confession_discard", "triumvirate_refresh"):  # fmt: skip
            self.assertIn(ty, PROMPT_HELP)

    def test_quiet_points_pass_silently(self):
        ad = Fake(
            [prompt(1, "proactive_swift_window", self.PRO), prompt(2, "proactive_swift_window", self.PRO), menu(3)]
        )
        core = Core(ad)
        out = core.wait_for_turn(1)
        self.assertEqual([a[:2] for a in ad.answers], [(1, "2"), (2, "2")])
        # S180: the number counts the decisions SHOWN to this seat (the passed quiet points take none)
        self.assertIn("DECISION #1", out)
        self.assertNotIn("STANDING ORDERS DID", out)
        self.assertEqual(out.count("QUIET POINTS: castable then and passed for you: Shield of Andravos"), 1)
        ad.queue = [prompt(4, "proactive_swift_window", self.PRO), menu(5)]
        self.assertNotIn("QUIET POINTS", core.wait_for_turn(1), "named once")

    def test_an_order_asks(self):
        ad = Fake([prompt(1, "proactive_swift_window", self.PRO)])
        core = Core(ad)
        out = core.set_orders("swift shield of andravos at quiet points")
        self.assertIn("[quiet points]", out)
        self.assertIn("DECISION #1 proactive_swift_window", core.wait_for_turn(1))
        self.assertEqual(ad.answers, [])

    def test_quiet_point_inside_a_plan(self):
        ad = Fake([menu(1), prompt(2, "proactive_swift_window", self.PRO), menu(3, ap=1)])
        core = Core(ad)
        core.wait_for_turn(1)
        out = core.act(["move 1,2", "attack E1"])
        self.assertEqual([a[0] for a in ad.answers], [1, 2, 3], out)

    def test_code_only_answers(self):
        side = [
            {"code": "1", "label": "yours first (Death Throes [M3]), then the enemy's", "kind": "side"},
            {"code": "2", "label": "the enemy's first (2 triggers), then yours", "kind": "side"},
        ]
        trig = [
            {"code": "1", "label": "resolve next: Death Throes [M3]", "kind": "trigger", "target": "M3"},
            {"code": "2", "label": "resolve next: Martyr's Blessing [M5]", "kind": "trigger", "target": "M5"},
        ]
        burst = [{"code": "1", "label": "3 damage to E5 (Knight, hp 6/12)", "kind": "target", "target": "E5"}]
        for ty, opts, step, code in (
            ("concurrent_trigger_side", side, "the enemy's first", "2"),
            ("concurrent_trigger_order", trig, "resolve next: Martyr's Blessing", "2"),
            ("concurrent_trigger_order", trig, "M5", "2"),
            ("essence_burst", burst, "E5", "1"),
        ):
            ad = Fake([prompt(1, ty, opts), menu(2)])
            core = Core(ad)
            core.wait_for_turn(1)
            core.act([step])
            self.assertEqual(ad.answers[0][:3], (1, code, None), (ty, step))


class TestDocs(unittest.TestCase):
    def test_primer_facts(self):
        decks = (HERE / "DECKS.md").read_text(encoding="utf-8")
        self.assertNotIn("play it early", decks)
        hs = next(ln for ln in decks.splitlines() if ln.startswith("- Hunter's Sense"))
        self.assertIn("takes one card off your deck", hs)

    def test_handbook(self):
        hb = (
            (HERE / "HANDBOOK.md").read_text(encoding="utf-8")
            + "\n"
            + "\n".join(
                (_C.HELP_DEPLOY, _C.HELP_ITEMS, _C.HELP_END_ALL, _C.HELP_GRANT, _C.HELP_TARGETS, _C.HELP_ORDERS)
            )
        )  # S292 (H1): the syntax blocks moved out of HANDBOOK.md are shown at their prompts / the orders reply

        for s in ("when <unit | seeker | carrier | any> activates", "leaves an engagement", "made a new action legal",
                  "Every move costs 1 AP", "yaw N"):  # fmt: skip
            self.assertIn(s, hb)
        self.assertNotIn("The engine is being fixed to match", hb)


if __name__ == "__main__":
    unittest.main()
