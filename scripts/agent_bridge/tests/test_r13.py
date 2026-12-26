"""Round 13, the Python side (reviews 10a-10d: games v15-v18): core.py, the CLI / MCP entry points, the handbook and
the deck guides, on the Fake adapter.

    python -m unittest scripts.agent_bridge.tests.test_r13
"""

from __future__ import annotations

import io
import json
import sys
import unittest
from contextlib import redirect_stdout
from pathlib import Path

HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(Path(__file__).resolve().parent))
import cli  # noqa: E402
import decks  # noqa: E402
import mcp_server  # noqa: E402
from adapter import ConsoleAdapter  # noqa: E402
from core import Core, Orders, handbook_text, seat_events, you_words  # noqa: E402
from test_core import VIEW, Fake, menu, prompt  # noqa: E402

WAIT_OPP = {"status": "waiting", "who": "opponent"}
HIDDEN = "[OPP] proactive_swift_window -> pass"


def view(**kw):
    v = json.loads(json.dumps(VIEW))
    v.update(kw)
    return v


def units(active=None, e_exhausted=False, more_mine=()):
    us = [
        {"id": "M1", "card": "Knight", "mine": True, "hp": 10, "max_hp": 12, "x": 1, "z": 1, "active": active == "M1"},
        {"id": "E1", "card": "Raider", "mine": False, "hp": 6, "max_hp": 12, "x": 4, "z": 4, "exhausted": e_exhausted},
    ]
    for uid in more_mine:
        us.append({"id": uid, "card": "Knight", "mine": True, "hp": 10, "max_hp": 12, "x": 2, "z": 2})
    return us


def two_seat(queue, window_ids, vd=None, hold_ids=()):
    """A Fake two-seat game: an answer to a decision in `window_ids` hands the turn to the opponent (a window the
    seat is never told about: the next decision carries its hidden line); any other answer gives the next decision at
    once. The two runs differ ONLY in what the opponent was asked."""

    def on_answer(dec, code, value, ad):
        nxt = dict(WAIT_OPP) if dec and dec.get("id") in window_ids else (ad.queue[0] if ad.queue else WAIT_OPP)
        if dec and dec.get("id") in hold_ids:
            ad.hold += 1  # an answer the bridge's own pull makes (a die roll): the next read finds the opponent's turn
        return {"delivered": f"answer {code or value}", "events": [], "next": nxt}

    class HoldFake(Fake):
        hold = 0

        def decision(self, timeout_s=50.0):
            if self.hold:
                self.hold -= 1
                return dict(WAIT_OPP)
            return super().decision(timeout_s)

    ad = HoldFake(queue, on_answer)
    if vd is not None:
        ad.view_data = vd
    c = Core(ad, two_seat=True)
    c.seat = "player1"
    c.window_wait_s = 0.5
    return c, ad


ARKS = [{"code": "1", "label": "gain 2 echo"}, {"code": "2", "label": "draw Resonant Guard"}]


class TestU1HiddenWindowWaitedThrough(unittest.TestCase):
    """review10b U1 (SEVERE): a hidden opponent window opened after a non-action answer mid-activation, or after the
    plan's last step, must read exactly like no window."""

    def _pair(self, queue_fn, plan, window_id, vd, hold=False):
        outs = []
        for window in (True, False):
            q = queue_fn(window)
            w = {window_id} if window else set()
            c, ad = two_seat(q, set() if hold else w, vd, hold_ids=w if hold else ())
            c.wait_for_turn(1)
            outs.append((c.act(plan), [a[0] for a in ad.answers]))
        return outs

    def test_a_non_action_prompt_mid_activation_then_the_rest_of_the_plan(self):
        vd = view(units=units(active="M1"))

        def q(window):
            m2 = dict(menu(2, unit="M1"), events=[HIDDEN] if window else [])
            return [prompt(1, "arks_vision", ARKS), m2, menu(3, unit="M1", ap=1)]

        (w, wa), (n, na) = self._pair(q, ["2", "attack E1"], 1, vd)
        self.assertEqual(w, n)
        self.assertEqual(wa, na)
        self.assertNotIn("turn passed", w)
        self.assertEqual(wa, [1, 2])

    def test_the_plans_last_step_then_the_menu(self):
        vd = view(units=units(active="M1"))
        pay = [{"code": "1", "label": "pay with health"}, {"code": "2", "label": "pay 2 echo"}]

        def q(window):
            m2 = dict(menu(2, unit="M1"), events=[HIDDEN] if window else [])
            return [prompt(1, "soul_sacrifice", pay), m2]

        (w, _), (n, _) = self._pair(q, ["2"], 1, vd)
        self.assertEqual(w, n)
        self.assertNotIn("STATUS: waiting", w)
        self.assertIn("DECISION #2 action_choose_action", w)

    def test_activating_first_then_the_menu(self):
        first = [{"code": "1", "label": "I go first"}, {"code": "2", "label": "defer"}]
        sel = prompt(2, "action_select_unit", [{"code": "1", "label": "activate M1 (Knight)", "kind": "activate"}])

        def q(window):
            return [prompt(1, "action_first_activator", first), dict(sel, events=[HIDDEN] if window else [])]

        (w, _), (n, _) = self._pair(q, ["I go first"], 1, view())
        self.assertEqual(w, n)
        self.assertIn("DECISION #2 action_select_unit", w)

    def test_an_end_while_the_enemy_has_no_unit_left(self):
        vd = view(units=units(active="M1", e_exhausted=True, more_mine=("M2",)))
        sel = prompt(2, "action_select_unit", [{"code": "1", "label": "activate M2 (Knight)", "kind": "activate"}])

        def q(window):
            return [menu(1), dict(sel, events=[HIDDEN] if window else [])]

        (w, _), (n, _) = self._pair(q, ["end"], 1, vd)
        self.assertEqual(w, n)
        self.assertIn("DECISION #2 action_select_unit", w)

    def test_the_routine_follow_up_path_with_no_menu_seen_in_the_plan(self):
        vd = view(units=units(active="M1"))
        die = prompt(2, "die_roll", [{"code": "1", "label": "roll"}])

        def q(window):
            m3 = dict(menu(3, unit="M1"), events=[HIDDEN] if window else [])
            return [prompt(1, "arks_vision", ARKS), die, m3, menu(4, unit="M1", ap=1)]

        (w, wa), (n, na) = self._pair(q, ["2", "attack E1"], 2, vd, hold=True)
        self.assertEqual(w, n)
        self.assertEqual(wa, na)
        self.assertNotIn("STATUS: waiting", w)

    def test_the_opponents_own_activation_is_still_not_waited(self):
        # the turn passes for real (a public fact): an answer during the ENEMY's activation is not waited through
        vd = view(units=units(active=None))
        c, ad = two_seat([prompt(1, "retaliation_offer", [{"code": "1", "label": "decline", "kind": "decline"}])], {1})
        ad.view_data = vd
        c.wait_for_turn(1)
        out = c.act(["decline"])
        self.assertIn("STATUS: waiting", out)


class TestStalling(unittest.TestCase):
    """review10b U8, review10a T3 / T8, review10d X9: the deck-alarm stop at the first unit with an attack, listing
    every unit's; a cast alone never stops it; a unit that can move and then attack stops 'end all'."""

    def _core(self, queue, rnd=6, m=20, o=25, units_=None):
        # AMENDED S319 (triage7 item 1): the deck end's words only within 2 rounds of it; both short at R8 (was R12),
        # 2 rounds from the default R6
        ck = {
            "me": {"deck": 6, "need": 2, "short_round": 8},
            "opp": {"deck": 6, "need": 2, "short_round": 8},
            "first_short": "both",
            "margin_rounds": 0,
            "both_short_round": 8,
        }
        ad = Fake(queue)
        ad.view_data = view(
            round=rnd, me=dict(VIEW["me"], mastery=m), opp=dict(VIEW["opp"], mastery=o), clock=ck, units=units_
        )
        c = Core(ad)
        c.mastery_by_round = {r: m for r in range(2, rnd)}
        return c, ad

    CAST = [
        {"code": "1", "label": "cast Barter", "kind": "spell", "card": "Barter"},
        {"code": "2", "label": "skill Pray", "kind": "skill", "skill": "Pray"},
        {"code": "3", "label": "end activation", "kind": "end"},
    ]
    CHARGE = [
        {"code": "1", "label": "charge E1 (Raider)", "kind": "charge", "target": "E1"},
        {"code": "2", "label": "end activation", "kind": "end"},
    ]

    def test_the_stop_skips_a_cast_only_unit_and_fires_at_the_charge(self):
        sel = dict(prompt(2, "action_select_unit", [{"code": "1", "label": "activate M2"}]), round=6)
        q = [dict(menu(1, opts=self.CAST), round=6), sel, dict(menu(3, unit="M2", opts=self.CHARGE), round=6)]
        c, ad = self._core(q, units_=units(more_mine=("M2", "M3")))
        # the reach check per unit: only M3 (not yet activated) can attack after a move
        am = {"reach": [{"id": "E1", "after_move": {"x": 1, "z": 1, "attack_type": "melee"}}]}
        ad.query = lambda op, **kw: (ad.queries.append((op, kw)) or (am if kw.get("unit") == "M3" else {}))
        c.wait_for_turn(1)
        # owner's ruling 2026-12-25: only the plain `end all` stops on the deck alarm (`end all!` ends regardless)
        out = c.act(["end all"])
        self.assertEqual([a[0] for a in ad.answers], [1, 2], out)  # M1 ended, M2 activated, stopped at M2
        self.assertIn("STOPPED in 'end all' at M2 (2 AP): !!! DECK", out)
        self.assertIn("Attacks legal this round: M2: charge E1 (Raider)", out)
        self.assertIn("M3: attack E1 after a move", out)  # the other unit left, by the reach check
        self.assertNotIn("Barter", out.split("STOPPED")[1].split("\n")[0])

    def test_silent_when_nothing_scores(self):
        q = [dict(menu(1, opts=self.CAST), round=6), dict(prompt(2, "deploy_select", []), round=7)]
        c, ad = self._core(q)
        c.wait_for_turn(1)
        out = c.act(["end all!"])
        self.assertNotIn("STOPPED", out)
        self.assertEqual([a[0] for a in ad.answers], [1])

    def test_end_all_stops_for_a_move_then_an_attack(self):
        q = [dict(menu(1, opts=self.CAST), round=3), dict(prompt(2, "deploy_select", []), round=4)]
        ad = Fake(q)
        ad.query_reply["reach"] = {
            "reach": [{"id": "E1", "why": "out of range", "after_move": {"x": 3, "z": 3, "attack_type": "melee"}}]
        }
        c = Core(ad)
        c.wait_for_turn(1)
        out = c.act(["end all"])
        self.assertIn("STOPPED in 'end all' at M1 (2 AP): still legal attack E1 after a move (melee)", out)
        self.assertEqual(ad.answers, [])

    def test_after_move_from_the_decision_field_needs_no_query(self):
        d = dict(menu(1, opts=self.CAST), round=3, after_move_attacks=[{"target": "E1", "attack_type": "ranged"}])
        ad = Fake([d, dict(prompt(2, "deploy_select", []), round=4)])
        c = Core(ad)
        c.wait_for_turn(1)
        out = c.act(["end all"])
        self.assertIn("still legal attack E1 after a move (ranged)", out)
        self.assertNotIn("reach", [q[0] for q in ad.queries])
        # one AP left: a move and an attack do not fit
        d1 = dict(d, ap=1)
        self.assertEqual(Core(Fake([d1]))._after_move(d1), [])

    def test_end_all_bang_still_ends_a_move_then_attack_unit(self):
        q = [dict(menu(1, opts=self.CAST), round=3), dict(prompt(2, "deploy_select", []), round=4)]
        ad = Fake(q)
        ad.query_reply["reach"] = {"reach": [{"id": "E1", "after_move": {"x": 3, "z": 3}}]}
        c = Core(ad)
        c.wait_for_turn(1)
        self.assertNotIn("STOPPED", c.act(["end all!"]))

    def test_the_race_renders_the_lua_facts(self):
        rc = {
            "me": {
                "mastery": 20,
                "need": 20,
                "attackable": [{"target": "E12", "worth": 5, "by": ["M10 charge"]}],
                "net_needed": 16,
                "held": {"units": ["Revalis Penitent 5", "Greed 3"], "echo": 35, "cards": 9},
            },
            "opp": {"mastery": 35, "need": 5},
        }
        ad = Fake([menu(1)])
        ad.view_data = view(race=rc)
        out = Core(ad).wait_for_turn(1)
        # round 13b (amended): the facts are one DECK END line under the clock, not a tail of the RACE line (the Lua
        # side's real `held` is {units = count, echo, cards, text}; a list of names is still read)
        ln = next(x for x in out.splitlines() if x.startswith("DECK END"))
        self.assertIn("attackable this round (worth: by): E12 5: M10 charge", ln)
        self.assertIn("+16 net to be ahead there", ln)
        self.assertIn("held then scores nothing: 2 units in hand (Revalis Penitent 5, Greed 3), 35 echo, 9 cards", ln)
        self.assertNotIn("attackable", next(x for x in out.splitlines() if x.startswith("RACE")))
        rc["me"]["attackable"] = "enemy units you can attack this round: E3 4 (M3)"
        rc["me"]["held"] = None
        ad.view_data = view(race=rc)
        self.assertIn(" | enemy units you can attack this round: E3 4 (M3)", Core(ad).wait_for_turn(1))

    def test_the_net_needed_is_not_said_twice_under_the_alarm(self):
        q = [dict(menu(1), round=6)]
        c, ad = self._core(q)
        ad.view_data["race"] = {"me": {"mastery": 20, "need": 20, "net_needed": 6}, "opp": {"mastery": 25, "need": 15}}
        out = c.wait_for_turn(1)
        self.assertIn("+6 net needed to be ahead there", out)  # the alarm's
        self.assertNotIn("at the shared short Refresh", out)

    def test_the_handbook_states_the_race_facts(self):
        hb = handbook_text()
        self.assertIn("the enemy reaching 40 earlier is the same result for you", hb)
        self.assertIn("score nothing", hb)


class TestPlans(unittest.TestCase):
    SEL = [{"code": "1", "label": "activate M3 (Knight)", "kind": "activate"}]

    def test_u9_a_refused_charge_stops_before_the_activation(self):
        ad = Fake([prompt(1, "action_select_unit", self.SEL), menu(2, unit="M3")])
        ad.query_reply["reach"] = {"reach": [{"id": "E4", "charge_why": "no line of sight (blocked by M7)"}]}
        c = Core(ad)
        c.wait_for_turn(1)
        out = c.act(["activate M3", "charge E4"])
        self.assertEqual(ad.answers, [])
        self.assertIn("nothing was sent: M3 not activated", out)
        self.assertIn("charge E4' would be refused: no line of sight (blocked by M7)", out)
        # '!' on the activation sends it
        out2 = c.act(["activate M3!", "charge E4"])
        self.assertEqual([a[0] for a in ad.answers], [1], out2)

    def test_u9_a_legal_charge_activates(self):
        ad = Fake([prompt(1, "action_select_unit", self.SEL), menu(2, unit="M3")])
        ad.query_reply["reach"] = {"reach": [{"id": "E4", "charge": True}]}
        c = Core(ad)
        c.wait_for_turn(1)
        c.act(["activate M3", "charge E4"])
        self.assertEqual([a[0] for a in ad.answers][:1], [1])

    def test_t11_a_card_not_in_hand_does_not_activate(self):
        ad = Fake([prompt(1, "action_select_unit", self.SEL), menu(2, unit="M3")])
        c = Core(ad)
        c.wait_for_turn(1)
        out = c.act(["activate M3", "cast Writhing Pain on E6", "end"])
        self.assertEqual(ad.answers, [])
        self.assertIn("Writhing Pain is not in your hand (HAND: Fireball)", out)
        self.assertIn("M3 not activated", out)
        ok = c.act(["activate M3", "cast Fireball on E1"])
        self.assertEqual([a[0] for a in ad.answers][:1], [1], ok)

    def test_u4_end_all_at_an_optional_prompt_declines_it_and_goes_on(self):
        nec = prompt(2, "necrophage", [{"code": "1", "label": "banish Boar"}, {"code": "2", "label": "decline"}])
        sel = dict(prompt(1, "action_select_unit", [{"code": "1", "label": "activate M13"}]), round=4)
        ad = Fake([sel, dict(nec, round=4, unit="M13"), dict(menu(3, unit="M13", ap=2), round=4)])
        ad.queue.append(dict(prompt(4, "deploy_select", []), round=5))
        c = Core(ad)
        c.wait_for_turn(1)
        out = c.act(["end all"])
        self.assertIn(
            "STOPPED in 'end all': a necrophage prompt for M13 needs a choice ('end all' at it answers "
            "'decline' and goes on)",
            out,
        )
        out2 = c.act(["end all!"])
        self.assertIn("necrophage: decline", out2)
        self.assertEqual([a[:2] for a in ad.answers], [(1, "1"), (2, "2"), (3, "4")], out2)

    def test_t5_target_m9_is_the_listed_option(self):
        opts = [
            {"code": "1", "label": "reforge onto M6 (Auric Evenhand)", "target": "M6"},
            {"code": "2", "label": "cancel"},
            {"code": "3", "label": "target M9 (Rogarth, the Breaker)", "target": "M9"},
        ]
        ad = Fake([prompt(1, "action_select_skill_reforge_target", opts)])
        c = Core(ad)
        c.wait_for_turn(1)
        c.act(["target M9"])
        self.assertEqual(ad.answers, [(1, "3", None)])
        # the same when the option's label does not start with 'target' (only its target names the unit)
        opts2 = [dict(o) for o in opts]
        opts2[2]["label"] = "reforge onto M9 (Rogarth, the Breaker)"
        d2 = prompt(2, "action_select_skill_reforge_target", opts2)
        self.assertEqual(Core(Fake([]))._match_step("target M9", d2, True)[:2], ("3", None))
        # a multi-target picker still takes the raw list
        mp = dict(prompt(2, "action_select_spell_target", opts), multi={"max": 2, "min": 1})
        self.assertEqual(Core(Fake([]))._match_step("targets M9", mp, True)[1], {"targets": ["M9"]})

    def test_t12_4_a_label_without_its_bracket(self):
        opts = [
            {
                "code": "3",
                "label": "skill Reforge Horned Helmet M6 (Auric Evenhand)",
                "kind": "skill",
                "skill": "Reforge",
            }
        ]
        self.assertEqual(Core(Fake([]))._match_step("skill Reforge Horned Helmet M6", menu(1, opts=opts), True)[0], "3")

    def test_x1_a_bare_place_point_places_the_named_unit(self):
        opts = [
            {"code": "13", "label": "place Sigrith", "kind": "place", "x": 9.0, "z": -9.0, "staged_idx": 1},
            {
                "code": "14",
                "label": "place Warfront Commander",
                "kind": "place",
                "x": 11.5,
                "z": -11.5,
                "staged_idx": 2,
            },
        ]
        d = dict(prompt(1, "deploy_place", opts), staged_idx=1)
        code, value, err = Core(Fake([]))._match_step("place 11.5,-11.5", d, True)
        self.assertIsNone(code)
        self.assertEqual(value, {"staged_idx": 1, "position": [11.5, -11.5]})
        self.assertEqual(Core(Fake([]))._match_step("place 9,-9", d, True)[0], "13")

    def test_w3_a_point_answers_the_position_prompt_only(self):
        pos = prompt(2, "action_select_spell_slot_position", [{"code": "1", "label": "cancel"}])
        order = prompt(
            3,
            "action_select_spell_target",
            [{"code": "1", "label": "E2 (Knight)", "target": "E2"}, {"code": "2", "label": "cancel"}],
        )
        menu1 = menu(
            1, opts=[{"code": "1", "label": "cast Cataclysmic Blast", "kind": "spell", "card": "Cataclysmic Blast"}]
        )
        ad = Fake([menu1, pos, order])
        c = Core(ad)
        c.wait_for_turn(1)
        out = c.act(["cast Cataclysmic Blast at -10.5,8.2"])
        self.assertEqual([a[0] for a in ad.answers], [1, 2], out)
        self.assertEqual(ad.answers[1][2], {"destination": [-10.5, 1.1, 8.2]})
        self.assertNotIn("REFUSED", out)
        self.assertNotIn("NOT CARRIED OUT", out)
        # S180: the number counts the decisions SHOWN to this seat (the cast's point prompt took none)
        self.assertIn("DECISION #2 action_select_spell_target", out)

    def test_w8_a_step_answers_one_grant_prompt(self):
        g = [
            {"code": "1", "label": "attack E8 (Devourer)", "kind": "attack", "target": "E8"},
            {"code": "2", "label": "end_granted"},
        ]
        ad = Fake([prompt(1, "action_granted_ap_choose", g), prompt(2, "action_granted_ap_choose", g)])
        c = Core(ad)
        c.wait_for_turn(1)
        out = c.act(["attack E8"])
        self.assertEqual([a[0] for a in ad.answers], [1], out)
        self.assertIn("DECISION #2 action_granted_ap_choose", out)

    def test_u13_steering_replies(self):
        c = Core(Fake([]))
        self.assertIn("'reach' is its own command", c._match_step("reach M4", menu(1), True)[2])
        err = c._match_step("activate M3", menu(1, unit="M8"), True)[2]
        self.assertIn("M8 is the active unit (2 AP): 'end' it first", err)


class TestOrders(unittest.TestCase):
    def _andravon(self, **st):
        return {
            "status": "decision",
            "id": 1,
            "type": "andravons_protection",
            "stakes": dict({"unit": "M14", "hp": 2, "damage": 3}, **st),
            "options": [
                {"code": "1", "label": "decline", "kind": "decline"},
                {"code": "2", "label": "Boar (2)", "kind": "discard"},
            ],
        }

    def test_x3_never_wakes_on_a_lethal_or_carrier_hit(self):
        o = Orders()
        o.set("andravon never")
        self.assertIsNone(o.apply(self._andravon(lethal=True)))
        # amended in round 16 (review13a E10): a carrier or Seeker hit is held only where its defeat is possible (a
        # damage not yet known); a known non-lethal hit on it is declined by the order
        self.assertIsNone(o.apply(self._andravon(carrier=True, damage=None, hp=9)))
        self.assertIsNone(o.apply(self._andravon(seeker=True, damage=None, hp=9)))
        self.assertEqual(o.apply(self._andravon(seeker=True, damage=1, hp=9))[0], "1")
        self.assertEqual(o.apply(self._andravon(damage=1, hp=9))[0], "1")
        o.set("andravon never!")
        self.assertEqual(o.apply(self._andravon(lethal=True))[0], "1")

    def test_x3_a_saves_rule_never_lets_a_lethal_hit_through_silently(self):
        o = Orders()
        o.set("absorb if saves 5")
        d = {
            "type": "damage_absorb",
            "stakes": {"unit": "M2", "hp": 2, "damage": 3, "lethal": True},
            "options": [
                {"code": "1", "label": "absorb", "kind": "absorb"},
                {"code": "2", "label": "decline", "kind": "decline"},
            ],
        }
        self.assertIsNone(o.apply(d))
        # round 14: one GUARD line for every order kind replaces the absorb / andravon NOTE
        self.assertIn("GUARD: no order answers alone", o.set("absorb never"))

    def _swift(self, **st):
        return {
            "type": "swift_reaction",
            "round": 4,
            "stakes": dict({"unit": "M3", "hp": 8, "damage": 3, "echo": 9, "window": "Bombardment splash"}, **st),
            "options": [
                {"code": "1", "label": "cast Shield of Andravos (3)", "kind": "swift", "card": "Shield of Andravos"},
                {"code": "2", "label": "decline", "kind": "decline"},
            ],
        }

    def test_x8_swift_if_declines_small_hits_and_asks_for_lethal_ones(self):
        o = Orders()
        out = o.set("swift shield of andravos if lethal | carrier | dmg>=6")
        self.assertIn("[reaction windows: asks you when one holds, else declines]", out)
        self.assertEqual(o.apply(self._swift())[0], "2")
        self.assertIsNone(o.apply(self._swift(lethal=True, hp=3)))
        self.assertIsNone(o.apply(self._swift(carrier=True)))
        self.assertIsNone(o.apply(self._swift(damage=6)))
        o2 = Orders()
        o2.set("swift shield of andravos if seeker or lethal")
        self.assertIsNone(o2.apply(self._swift(seeker=True)))
        self.assertEqual(o2.apply(self._swift())[0], "2")
        self.assertIn("NOT UNDERSTOOD", Orders().set("swift shield of andravos if sometimes"))

    def test_swift_never_says_what_it_covers_once_a_round(self):
        o = Orders()
        self.assertIn("NOTE swift never: activation starts are windows too", o.set("swift shield of andravos never"))
        n1 = o.apply(self._swift())[1]
        n2 = o.apply(self._swift())[1]
        self.assertIn("declines it at every window, activation starts included", n1)
        self.assertNotIn("every window", n2)
        n3 = o.apply(dict(self._swift(), round=5))[1]
        self.assertIn("activation starts included", n3)


class TestText(unittest.TestCase):
    def test_t10_no_echo_line_while_the_cast_waits_on_its_target(self):
        tgt = prompt(2, "action_select_spell_target", [{"code": "1", "label": "E1 (Raider)", "target": "E1"}])
        ad = Fake([menu(1), tgt, menu(3, ap=1)])
        c = Core(ad)
        c.wait_for_turn(1)
        out = c.act(["cast Fireball"])
        self.assertNotIn("ECHO", out)
        ad.view_data = view(me=dict(VIEW["me"], echo=1))
        out2 = c.act(["E1"])
        self.assertIn("ECHO 4 -> 1 (spent 3)", out2)

    def test_colour_words_and_me_labels(self):
        self.assertEqual(you_words("Red casts Unmake on E1", "player1"), "Red (you) casts Unmake on E1")
        self.assertEqual(you_words("Blue Auric retaliates", "player1"), "Blue (enemy) Auric retaliates")
        self.assertEqual(you_words("Red casts X", "player2"), "Red (enemy) casts X")
        self.assertEqual(you_words("Red casts X", None), "Red casts X")
        ev = seat_events(
            [
                "[OPP] setup_bid -> me Primal Totem",
                "[OPP] pull_decision -> me",
                "[decision] action_select_spell_slot_position: the destination was refused (table {destination=<table>}) — re-prompting.",
            ]
        )
        self.assertEqual(ev[0], "[OPP] setup_bid -> Primal Totem")
        self.assertEqual(ev[1], "[OPP] pull_decision -> answered")
        self.assertNotIn("table {", ev[2])
        chat = "Player 1 (Red) wishes to end terrain placement. Player 2 (Blue): click Skip rest to confirm, or place"
        self.assertIn("answer 'skip terrain' to confirm", seat_events([chat])[0])
        ad = Fake([dict(menu(1), events=["Red rolled 20"])])
        c = Core(ad)
        c.seat = "player1"
        self.assertIn("Red (you) rolled 20", c.wait_for_turn(1))

    def test_no_claim_guess(self):
        c = Core(Fake([]))
        c._own_snapshot = lambda: {"own": {}, "opp_m": 20}
        self.assertEqual(c._acted_against({"own": {}, "opp_m": 10}), ["the enemy gained 10 mastery"])

    def test_b16_8_the_runefold_verb_once_a_round_and_a_self_skill_once_a_game(self):
        opts = [
            {"code": "1", "label": "runefold Twin Flames", "kind": "legacy"},
            {"code": "2", "label": "skill Teleport", "kind": "skill", "skill": "Teleport"},
            {"code": "3", "label": "end activation", "kind": "end"},
        ]
        # amended round 17 (review14d M13): the after-the-end WARNING is dropped (it could change nothing)
        ad = Fake([dict(menu(1, opts=opts), round=3), menu(2, unit="M2")])
        c = Core(ad)
        c.wait_for_turn(1)
        self.assertNotIn("WARNING", c.act(["end"]))

    def test_wait_for_turn_does_not_reprint_a_shown_decision(self):
        ad = Fake([menu(1)])
        c = Core(ad)
        first = c.wait_for_turn(1)
        self.assertIn("DECISION #1", first)
        again = c.wait_for_turn(1)
        self.assertEqual(again.count("\n"), 0, again)
        self.assertIn("DECISION #1 action_choose_action is the one your last reply showed", again)
        ad.queue[0] = dict(menu(1), events=["E1 moved"])
        self.assertIn("E1 moved", c.wait_for_turn(1))

    def test_a_repeated_state_full_is_one_line(self):
        c = Core(Fake([menu(1)]))
        c.wait_for_turn(1)
        a = c.state("full")
        b = c.state("full")
        self.assertIn("UNITS", a)
        self.assertTrue(b.startswith("STATE unchanged since your last 'state full' (decision #1)"), b)
        self.assertIn("UNITS", c.state("full!"))

    def test_husks_once_all_are_used(self):
        used = [{"id": "husk_1", "used": True, "by": "you"}, {"id": "husk_2", "used": True, "by": "enemy"}]
        ad = Fake([menu(1), menu(2, ap=1), menu(3, ap=0)])
        ad.view_data = view(husks=used)
        c = Core(ad)
        c.wait_for_turn(1)
        out = c.act(["move 1,2"])
        self.assertNotIn("HUSKS", out)
        ad.view_data = view(husks=used + [{"id": "husk_5", "x": 1, "z": 1, "mine_rim": 2}])
        out2 = c.act(["move 1,2"])
        self.assertIn('husk_5@(1,1) open, nearest: you 2"', out2)
        self.assertNotIn("enemy ?", out2)

    def test_hand_texts_at_first_sight(self):
        hand = [{"card": "Fireball", "type": "channel", "cost": 3, "text": "Deal 3 damage."}]
        ad = Fake([menu(1), menu(2, ap=1), menu(3, ap=0)])
        ad.view_data = view(me=dict(VIEW["me"], hand=hand))
        c = Core(ad)
        self.assertIn("Fireball (channel, 3): Deal 3 damage.", c.wait_for_turn(1))
        hand2 = hand + [{"card": "Ward", "type": "swift", "cost": 2, "text": "Cancel a spell."}]
        ad.view_data = view(me=dict(VIEW["me"], hand=hand2))
        out = c.act(["move 1,2"])
        self.assertIn("HAND: Fireball (channel, 3); Ward (swift, 2): Cancel a spell.", out)
        self.assertIn("'rules <card>' repeats it", out)
        self.assertIn("Fireball (channel, 3): Deal 3 damage.", c.state("full!"))

    def test_kill_plan_footer_once_and_never_for_an_empty_plan(self):
        foot = "  NOT COUNTED in the cumulative kill: heals\n  (each step by reach's checks from the board after the earlier"
        empty = "kill plan on E3 (Shade)\n  none of your units can attack it this round\n" + foot
        full = "kill plan on E7\n  M1 attack: 60%\n" + foot
        ad = Fake([])
        c = Core(ad)
        ad.query_reply["kill_plan"] = {"text": empty}
        self.assertNotIn("NOT COUNTED", c.helper("kill_plan", "E3"))
        ad.query_reply["kill_plan"] = {"text": full}
        self.assertIn("NOT COUNTED in the cumulative", c.helper("kill_plan", "E7"))
        again = c.helper("kill_plan", "E7")
        self.assertNotIn("NOT COUNTED in the cumulative", again)
        self.assertIn("as in your first kill plan", again)

    def test_w25_no_husk_stop_when_another_unit_holds_the_claim(self):
        c = Core(Fake([]))
        c.own_claim = {"husk_3": ["M4"]}
        d = dict(menu(1, unit="M3", ap=1), husk_short=[{"husk": "husk_3", "text": 'M3 has 1 AP; husk_3 is 1.3" away'}])
        self.assertIsNone(c._husk_short_stop(["move toward husk_3", "end"], 1, d))
        c.own_claim = {"husk_3": []}
        self.assertIn("husk_3 is 1.3", c._husk_short_stop(["move toward husk_3", "end"], 1, d))


class TestEnemyDeck(unittest.TestCase):
    """Ruling 24 (2026-11-21): the enemy Seeker's standard deck list, never for a custom deck."""

    def test_the_list_and_not_available(self):
        ad = Fake([])
        ad.query_reply["deck"] = {
            "seeker": "Auric",
            "cards": [{"card": "Barter", "n": 2, "type": "channel", "cost": 1}, {"card": "Valorous Command", "n": 3}],
        }
        out = Core(ad).state("deck enemy")
        self.assertTrue(out.startswith("ENEMY DECK LIST (the standard Auric deck as printed, 5 cards"), out)
        self.assertIn("2x Barter (channel, 1); 3x Valorous Command", out)
        self.assertEqual(ad.queries[-1], ("deck", {"name": "enemy"}))
        ad.query_reply["deck"] = {"error": "a custom deck: only cards seen in play are public"}
        self.assertEqual(
            Core(ad).state("deck enemy"),
            "enemy deck: not available (a custom deck: only cards seen in play are public)",
        )

    def test_cli_and_mcp(self):
        calls = []
        orig = cli.call
        cli.call = lambda port, fn, a, tf=None: calls.append((fn, a)) or "ok"
        try:
            with redirect_stdout(io.TextIOWrapper(io.BytesIO(), encoding="utf-8")):
                cli.main(["deck", "enemy"])
                cli.main(["state", "full!"])
        finally:
            cli.call = orig
        # the query needs no new op (adapter.py QUERY_OPS unchanged): 'deck' with the name "enemy"
        self.assertEqual(ConsoleAdapter.query_request("deck", name="enemy"), {"op": "deck", "name": "enemy"})
        self.assertEqual(calls, [("state", {"detail": "deck enemy"}), ("state", {"detail": "full!"})])
        tool = next(t for t in mcp_server.TOOLS if t["name"] == "deck")
        self.assertIn("side", tool["inputSchema"]["properties"])
        srv = mcp_server.Server(out=io.StringIO())
        seen = []
        srv.session.call = lambda name, args: seen.append((name, args)) or "ok"
        srv.handle(
            {
                "jsonrpc": "2.0",
                "id": 1,
                "method": "tools/call",
                "params": {"name": "deck", "arguments": {"side": "enemy"}},
            }
        )
        srv.handle(
            {
                "jsonrpc": "2.0",
                "id": 2,
                "method": "tools/call",
                "params": {"name": "state", "arguments": {"detail": "full", "force": True}},
            }
        )
        self.assertEqual(seen, [("state", {"detail": "deck enemy"}), ("state", {"detail": "full!"})])


class TestDecks(unittest.TestCase):
    def test_no_tag_hint_advice_lines(self):
        text = (HERE / "DECKS.md").read_text(encoding="utf-8")
        self.assertNotIn("Tag hint", text)
        self.assertNotIn("save it to finish", text)
        self.assertIn("(Fact: the spell IS the attack", text)  # Rebounding Throw's is a fact

    def test_decks_py_writes_the_same_file(self):
        out = ["# Seeker deck guides", "", decks.HEADER, ""]
        for seeker, deck in sorted(decks.TAGS["decks"].items()):
            out.append(decks.guide(seeker, deck))
            out.append("")
        self.assertEqual("\n".join(out), (HERE / "DECKS.md").read_text(encoding="utf-8"))


if __name__ == "__main__":
    unittest.main()
