"""S292: event-log and odds lines of the connector (CD.md D2, D15, D4, C11, C9, C1-e, D20) and the movement stops
(B.md B2, B3, B4, B7, B13).

    python -m unittest scripts.agent_bridge.tests.test_s292_lines
"""

from __future__ import annotations

import json
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
sys.path.insert(0, str(Path(__file__).resolve().parent))
from core import Core  # noqa: E402
from test_core import VIEW, Fake, menu, prompt  # noqa: E402

WAIT_OPP = {"status": "waiting", "who": "opponent"}


def view_with(**hp):
    v = json.loads(json.dumps(VIEW))
    for u in v["units"]:
        if u["id"] in hp:
            u["hp"] = hp[u["id"]]
    return v


class FoldFake(Fake):
    """A two-seat game: the answer passes the turn; once answered the view changes (the opponent's play)."""

    after_view = None
    answered = False

    def decision(self, timeout_s=50.0):
        if self.answered and self.after_view is not None:
            self.view_data = self.after_view
        return super().decision(timeout_s)


def fold_core(first, nxt, after_view, answer_events=()):
    def on_answer(dec, code, value, ad):
        ad.answered = True
        return {"delivered": code, "events": list(answer_events), "next": dict(WAIT_OPP)}

    ad = FoldFake([first, nxt], on_answer)
    ad.after_view = after_view
    c = Core(ad, two_seat=True)
    c.seat = "player1"
    c.wait_for_turn(1)
    return c, ad


class TestD15DeclinedAbsorbAfterTheWait(unittest.TestCase):
    """007_p2 entry 120, plan ["decline"]: "AFTER YOUR damage_absorb ANSWER: M4 hp 12 -> 12 (unchanged: the absorber
    took the whole hit) (read at your next decision, after the opponent's play)"."""

    def test_a_decline_never_reads_as_absorbed(self):
        d = prompt(1, "damage_absorb", [{"code": "1", "label": "absorb with M2", "kind": "absorb"},
                                        {"code": "2", "label": "decline", "kind": "decline"}])  # fmt: skip
        d["stakes"] = {"unit": "M1", "mine": True, "hp": 10, "damage": 3, "absorber": "M2", "absorber_hp": 9,
                       "protected_hp_after": 10}  # fmt: skip
        v = json.loads(json.dumps(VIEW))
        v["units"].append({"id": "M2", "card": "Herald", "mine": True, "hp": 9, "max_hp": 9, "x": 2, "z": 1})
        c, ad = fold_core(d, menu(2), v)
        c.adapter.view_data = v
        out = c.act(["decline"])
        self.assertIn("read at your next decision", out)
        self.assertNotIn("the absorber took the whole hit", out)


class TestD2SettledLineSplitsLaterHits(unittest.TestCase):
    """087_p2 entry 115: the AFTER line read after the wait compared the hp before the answer with the hp after every
    later hit ("M7 hp 2 -> defeated"), while the answered hit left it alive."""

    def test_the_later_attack_is_said_apart(self):
        d = prompt(1, "distract", [{"code": "1", "label": "distract", "kind": "distract"},
                                   {"code": "2", "label": "do not distract", "kind": "decline"}])  # fmt: skip
        d["stakes"] = {"unit": "M1", "mine": True, "hp": 10, "damage": 5, "after_reaction": {"damage": 1}}
        later = "Blue Raider vs Knight — d20=15 + acc=5 = 20 vs def=14 → hit, damage=4"
        nxt = dict(menu(2), events=[later])
        c, ad = fold_core(d, nxt, view_with(M1=5))
        out = c.act(["distract"])
        self.assertIn("read at your next decision", out)
        self.assertIn("4 from a later attack", out)


class TestD4EchoLineItemised(unittest.TestCase):
    """000_p2: "ECHO 11 -> 11 (net 0 (what it cost and what it gained cancel out, or it cost nothing))"."""

    CAST = "[spell] Red casts Rebounding Throw (channel) on M1 (Auric Evenhand)"
    GAIN = "Essence Binder (In'Gor, the Spiritbound): Stitched Corpse was defeated -- Red (you) gains 2 echo (3 -> 5)."

    def outcome(self, e0, e1, evs):
        c = Core(Fake([menu(1)]))
        c.seat = "player1"
        c.wait_for_turn(1)
        c.echo_now = e1
        return c._plan_outcome(["cast Rebounding Throw on M1, E7"], e0, {}, "M1", menu(2), evs=evs)

    def test_a_named_gain_is_itemised(self):
        out = self.outcome(5, 5, [self.CAST, self.GAIN])
        self.assertIn("ECHO 5 -> 5 (net 0: -2 Rebounding Throw, +2 Essence Binder)", out)

    def test_an_untold_part_is_said_as_such(self):
        out = self.outcome(11, 11, [self.CAST])
        self.assertIn("-2 Rebounding Throw, +2 not itemised by the events", out)

    def test_control_one_cast_alone_keeps_spent(self):
        out = self.outcome(11, 9, [self.CAST])
        self.assertIn("ECHO 11 -> 9 (spent 2)", out)


class TestC11TempestOnAPlainAttackStep(unittest.TestCase):
    """097_p2 entry 53: ['I go first', 'activate M2', 'attack E3', 'attack E3'] sent both attacks; one path hit line
    "(Tempest Scepter) — d20" struck the seat's own unit."""

    NOTE = ("TEMPEST SCEPTER: the shot also attacks every unit on its line: M3 (YOURS, hp 12, one shot: mean dmg 3.1, "
            "kills 5%), E4 (enemy, hp 8)")  # fmt: skip

    def opts(self, note):
        return [
            {"code": "2", "label": "attack E3 (Knight) ranged", "kind": "attack", "target": "E3", "text": note},
            {"code": "4", "label": "end activation", "kind": "end"},
        ]

    def test_an_own_unit_on_the_line_stops_the_step(self):
        c = Core(Fake([menu(1, opts=self.opts(self.NOTE))]))
        c.wait_for_turn(1)
        code, value, err = c._match("attack E3", menu(1, opts=self.opts(self.NOTE)), True)
        self.assertIsNone(code)
        self.assertIn("M3 (YOURS", err)
        self.assertIn("'attack E3!'", err)
        code, value, err = c._match("attack E3!", menu(1, opts=self.opts(self.NOTE)), True)
        self.assertEqual(code, "2")

    def test_control_only_enemies_on_the_line(self):
        note = "TEMPEST SCEPTER: the shot also attacks every unit on its line: E4 (enemy, hp 8)"
        c = Core(Fake([menu(1, opts=self.opts(note))]))
        c.wait_for_turn(1)
        self.assertEqual(c._match("attack E3", menu(1, opts=self.opts(note)), True)[0], "2")


class TestC9StillToComeSaysWhere(unittest.TestCase):
    """034_p2 reply 159: "1 still to come: Retribution" with the enemy's hand 0 (it cannot come before a draw)."""

    def test_the_hand_is_named(self):
        from test_faults8 import case, core_for  # the recorded b7p_s4 R5 view (tests/fixtures/faults8_real.json.xz)

        k = case("b7p_s4_R5_M2")
        v = k["view"]
        text = core_for(v, k["deck_enemy"])._hint_low_health({"round": 5}, v)[0][2]
        self.assertNotIn("still to come = in its deck or hand", text)  # a hand of 4: as before
        v["opp"]["hand_size"] = 0
        text = core_for(v, k["deck_enemy"])._hint_low_health({"round": 5}, v)[0][2]
        self.assertIn("(enemy hand 0: none before its next draw)", text)


class TestD20StatsBeforeTheWait(unittest.TestCase):
    def test_the_first_of_two_stats_lines_is_marked(self):
        rendered = "STATS E1 Raider hp 6/12\nSTATS M1 Knight hp 10/12\n"
        folded = "EVENTS:\n  x\nSTATS E1 Raider hp 6/12 [items: Horned Helmet]\n"
        out = Core._before_wait_stats(rendered, folded)
        self.assertIn("STATS E1 Raider hp 6/12 (before the wait)\n", out)
        self.assertIn("STATS M1 Knight hp 10/12\n", out)


def core_at(dec, more=(), view_data=None, **replies):
    ad = Fake([dec, *more, menu(99)])
    if view_data is not None:
        ad.view_data = view_data
    ad.query_reply.update(replies)
    c = Core(ad)
    c.wait_for_turn(1)
    return c, ad


class TestB2HuskRouteBeforeTheMove(unittest.TestCase):
    """031_p2 / 098_p2: 'move toward husk_4' walked its own way; the husks line's route came as a WARNING after."""

    WARN = ("the husks line's route reaches claim range in 2 moves by a first move to (5.2,-3.1) ('move 5.2,-3.1'); "
            "this landing takes another way")  # fmt: skip

    def test_the_husks_line_first_move_is_sent(self):
        tw = {"x": 7.4, "z": -1.6, "moved": 5.5, "warning": self.WARN,
              "plan_first": {"x": 5.23, "z": -3.14, "moves": 2}}  # fmt: skip
        c, ad = core_at(menu(1), more=[menu(2)], toward=tw, check_move={"valid": True})
        out = c.act(["move toward husk_4"])
        self.assertEqual(ad.answers[0][2], {"action": "move", "destination": [5.23, 1.1, -3.14]}, out)
        self.assertIn("the husks line's route to husk_4 (first of 2 moves)", out)

    def test_without_plan_first_the_warning_stops(self):
        tw = {"x": 7.4, "z": -1.6, "moved": 5.5, "warning": self.WARN}
        c, ad = core_at(menu(1), more=[menu(2)], toward=tw)
        out = c.act(["move toward husk_4"])
        self.assertEqual(ad.answers, [], out)
        self.assertIn("this landing takes another way", out)
        self.assertIn("nothing was sent", out)

    def test_no_route_says_the_search_reason(self):
        tw = {"no_closer": True, "error": "no route reaches it from here", "route": "none (search limit 10000 nodes)"}
        c, ad = core_at(menu(1), more=[menu(2)], toward=tw)
        out = c.act(["move toward E5"])
        self.assertIn("route search: none (search limit 10000 nodes)", out)


class TestB3TinyMoveThatReachesClaimRange(unittest.TestCase):
    """121_p2 #35: "this step moves M2 only 0.5\" for 1 AP" while the move entered claim range."""

    def test_a_landing_in_claim_range_is_sent(self):
        tw = {"x": -7.9, "z": 8.5, "moved": 0.5, "left": 0.0, "claim_rim": 0.9}
        c, ad = core_at(menu(1), more=[menu(2)], toward=tw)
        out = c.act(["move toward husk_3"])
        self.assertEqual(len(ad.answers), 1, out)

    def test_control_a_tiny_move_short_of_it_stops(self):
        tw = {"x": -7.9, "z": 8.5, "moved": 0.5, "left": 0.6, "claim_rim": 1.6}
        c, ad = core_at(menu(1), more=[menu(2)], toward=tw)
        out = c.act(["move toward husk_3"])
        self.assertEqual(ad.answers, [], out)
        self.assertIn("only 0.5", out)


class TestB7TypedPointEqualToAnOption(unittest.TestCase):
    """133_p1 #57-58: menu "6=shift@(8.4,-5.3)", typed 'shift 8.4,-5.3' -> STOPPED "exceeds speed" (the rounded point)."""

    def test_the_listed_option_is_taken(self):
        opts = [{"code": "6", "label": "shift", "kind": "shift", "x": 8.43, "z": -5.27},
                {"code": "7", "label": "end activation", "kind": "end"}]  # fmt: skip

        class ExactFake(Fake):
            def query(self, op, **kw):
                self.queries.append((op, kw))
                if op == "check_move":
                    ok = list(kw.get("target") or []) == [8.43, -5.27]
                    return {"valid": True} if ok else {"valid": False, "reason": "exceeds speed; its speed is 6"}
                return {}

        ad = ExactFake([menu(1, opts=opts), menu(2)])
        c = Core(ad)
        c.wait_for_turn(1)
        code, value, err = c._match_step("shift 8.4,-5.3", menu(1, opts=opts), True)
        self.assertEqual((code, err), ("6", None))
        self.assertEqual([kw.get("target") for op, kw in ad.queries if op == "check_move"], [[8.43, -5.27]])


class TestB13ActivateAClosedInUnit(unittest.TestCase):
    def test_the_fact_stops_the_activation_once(self):
        v = json.loads(json.dumps(VIEW))
        v["me"]["closed_in"] = [
            {"id": "M2", "text": "M2: closed in: no legal move found of its SPD 6", "kind": "closed"}
        ]
        units = prompt(1, "action_select_unit", [{"code": "1", "label": "activate M1", "unit": "M1"},
                                                 {"code": "2", "label": "activate M2", "unit": "M2"}])  # fmt: skip
        c, ad = core_at(units, more=[menu(2, unit="M2")], view_data=v)
        out = c.act(["activate M2"])
        self.assertEqual(ad.answers, [], out)
        self.assertIn("M2 is CLOSED IN", out)
        out = c.act(["activate M2"])
        self.assertEqual(len(ad.answers), 1, out)


class TestE1DeckFactStopsACast(unittest.TestCase):
    """034_p1: a second Hunter's Sense moved the short Refresh R13 -> R12; the DECK fact was text only. The view builder
    puts `stops` on such a cast row; the step stops on it ('!' casts anyway)."""

    FACT = ("DECK: this takes 1 card off your deck (23 -> 22): your first Refresh short moves from R13 to R12 (the "
            "enemy's: R13); you would then be short alone at that Refresh")  # fmt: skip

    def opts(self):
        return [{"code": "4", "label": "cast Hunter's Sense [0AP] [1 echo]", "kind": "spell", "card": "Hunter's Sense",
                 "text": self.FACT, "stops": [{"text": self.FACT, "kind": "deck"}]},
                {"code": "5", "label": "end activation", "kind": "end"}]  # fmt: skip

    def test_the_cast_stops_and_bang_sends_it(self):
        c = Core(Fake([menu(1, opts=self.opts())]))
        c.wait_for_turn(1)
        code, value, err = c._match("cast Hunter's Sense", menu(1, opts=self.opts()), True)
        self.assertIsNone(code)
        self.assertIn("moves from R13 to R12", err)
        self.assertEqual(c._match("cast Hunter's Sense!", menu(1, opts=self.opts()), True)[0], "4")


class TestE3bNoEarlierRefreshLeft(unittest.TestCase):
    """003_p2: "enemy deck 0, short at the R11 Refresh (R10 after 1)" printed during R10."""

    def line(self, rnd):
        c = Core(Fake([menu(1)]))
        ck = {"me": {"deck": 20, "short_round": 15, "earlier_after": 2},
              "opp": {"deck": 0, "short_round": 11, "earlier_after": 1}, "first_short": "opp"}  # fmt: skip
        return c._clock_line(ck, {"round": rnd, "me": {"mastery": 5}, "opp": {"mastery": 5}})

    def test_the_stale_clause_is_replaced(self):
        out = self.line(10)
        self.assertNotIn("(R10 after 1)", out)
        self.assertIn("a draw beyond its 0 cards loses at once", out)

    def test_control_an_earlier_round_keeps_it(self):
        # AMENDED S319 (triage7 item 1): a deck end more than 2 rounds away is one neutral clock line, so the round is
        # R9 (was R8: 3 rounds from the R11 short Refresh)
        self.assertIn("(R10 after 1)", self.line(9))


class TestSingleMindedMoveToReach(unittest.TestCase):
    """FAQ (owner, 2026-12-24): Single Minded never moves and attacks in one activation."""

    def test_move_to_reach_stops(self):
        v = json.loads(json.dumps(VIEW))
        v["units"][0]["skills"] = ["Single Minded", "Frenzied"]
        c, ad = core_at(menu(1), more=[menu(2)], view_data=v, reach_point={"x": 3.0, "z": 3.0, "kind": "melee"})
        out = c.act(["move to reach E1"])
        self.assertEqual(ad.answers, [], out)
        self.assertIn("Single Minded", out)

    def test_control_without_it(self):
        c, ad = core_at(menu(1), more=[menu(2)], reach_point={"x": 3.0, "z": 3.0, "kind": "melee"})
        out = c.act(["move to reach E1"])
        self.assertNotIn("Single Minded", out)


class TestG22PlayLineWhenTheClockFavoursYou(unittest.TestCase):
    """Owner's ruling 2026-12-24 (G.md G22): a seat the deck clock favours (the opponent short first) that is not behind
    is told that holding and denying wins at that Refresh, never to take risks or never to wait."""

    def text(self, me_m, opp_m, first):
        from core import PLAY_LINE  # noqa: F401

        v = json.loads(json.dumps(VIEW))
        v["me"]["mastery"], v["opp"]["mastery"] = me_m, opp_m
        v["clock"] = {"first_short": first, "me": {"deck": 20, "short_round": 12}, "opp": {"deck": 8, "short_round": 9}}
        c = Core(Fake([menu(1)]))
        return c._play_text(v)

    def test_ahead_or_level_with_the_clock_holds(self):
        for me_m in (12, 10):
            out = self.text(me_m, 10, "opp")
            self.assertIn("holding your position and denying the enemy's claims wins at the R9 Refresh", out)
            self.assertNotIn("aggressive", out)
            self.assertNotIn("never to wait", out)

    def test_clock_holds_reading(self):
        v = json.loads(json.dumps(VIEW))
        v["me"]["mastery"], v["opp"]["mastery"] = 10, 10
        v["clock"] = {"first_short": "opp"}
        self.assertTrue(Core._clock_holds(v))
        v["me"]["mastery"] = 9
        self.assertFalse(Core._clock_holds(v))
        v["me"]["mastery"], v["phase"] = 10, "setup"
        self.assertFalse(Core._clock_holds(v))

    def test_behind_or_clock_against_keeps_the_play_line(self):
        from core import PLAY_LINE

        self.assertIn(PLAY_LINE, self.text(8, 10, "opp"))
        self.assertIn(PLAY_LINE, self.text(12, 10, "me"))
        self.assertIn(PLAY_LINE, self.text(12, 10, "both"))


class TestHandoffItems(unittest.TestCase):
    """The view / engine builders' hand-offs (S292): C1-c draws on shot rows, E1 deck stops never deduplicated, E3a no
    next round, the new move-toward label tails, F22 part 2."""

    def test_c1c_draws_on_best_shots_and_gains_rows(self):
        from core import Core as C_

        g = {"unit": "M1", "target": "E2", "kind": "melee", "n": 1, "via": "now", "kill": 40, "hit": 50, "mean": 3,
             "worth": 4, "ev": 1.6, "draws": "E2 Counterattack (melee, mean 4)", "draws_lethal": True}  # fmt: skip
        shot = C_._shot_texts({"shots": [g]})[0]
        self.assertIn("; DRAWS: E2 Counterattack (melee, mean 4) (LETHAL to the attacker)", shot)
        self.assertIn("; DRAWS: E2 Counterattack", C_._gains_line([g], []))
        g2 = dict(g, draws=None, draws_lethal=None)
        self.assertNotIn("DRAWS", C_._shot_texts({"shots": [g2]})[0])

    def test_e1_deck_stops_every_time(self):
        fact = "DECK: this takes 1 card off your deck (22 -> 21): your first Refresh short moves from R12 to R11"
        opts = [{"code": "4", "label": "cast Hunter's Sense", "kind": "spell", "card": "Hunter's Sense",
                 "stops": [{"text": fact, "kind": "deck"}]}]  # fmt: skip
        c = Core(Fake([menu(1, opts=opts)]))
        c.wait_for_turn(1)
        for _ in range(2):
            code, value, err = c._match("cast Hunter's Sense", menu(1, opts=opts), True)
            self.assertIsNone(code)
            self.assertIn("R12 to R11", err)

    def test_e3a_next_round_only_exposure_stop_is_dropped(self):
        nxt = ("M1 at (3,3): rest of this round: not attackable; their next activations there: E2 melee x2, together "
               "kill 60%")  # fmt: skip
        c = Core(Fake([menu(1)]))
        q = {"stops": [{"text": nxt, "kind": "exposure"}], "exposure": {"text": nxt, "no_next_round": 12}}
        self.assertIsNone(c._stops(q, "M1", False))
        q2 = {"stops": [{"text": nxt, "kind": "exposure"}], "exposure": {"text": nxt}}
        self.assertIsNotNone(Core(Fake([menu(1)]))._stops(q2, "M1", False))

    def test_new_label_tails_are_accepted(self):
        for tail in ('(ends in claim range: 0.9" rim to rim)', '(ends 0.8" short of claim range)',
                     '(ends 1.1" from E2, rim to rim)'):  # fmt: skip
            tw = {"x": 2.0, "z": 2.0, "moved": 3.0}
            c, ad = core_at(menu(1), more=[menu(2)], toward=tw)
            out = c.act([f"move toward husk_3 {tail}"])
            self.assertNotIn("nothing was sent", out, tail)
            self.assertEqual(len(ad.answers), 1, out)

    def test_f22_done_at_deploy_place_then_an_unseen_item_step(self):
        place = prompt(1, "deploy_place", [{"code": "1", "label": "done", "kind": "done"}])
        eq = prompt(2, "deploy_equip_select", [{"code": "1", "label": "equip Ring of Vitality (2)", "kind": "equip",
                                                "card": "Ring of Vitality"}, {"code": "2", "label": "done"}])  # fmt: skip
        c, ad = core_at(place, more=[eq])
        out = c.act(["done", "done"])
        self.assertEqual([a[0] for a in ad.answers], [1], out)
        self.assertIn("opened the item step", out)


if __name__ == "__main__":
    unittest.main()
