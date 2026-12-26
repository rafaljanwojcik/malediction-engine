"""S313 (step 6 triage, planeval4: 24 games; the Python items, and the setup-bid analysis why6.md).

- the setup plan's `bid:` is optional free text: no `bid at most N` rule is made from it (the plan is written before
  the hand exists); the help says the bid is a card picked at the bid, banished, no echo spent; at the setup bid one
  neutral line says the bid is decided now;
- P5: a win that races BEFORE a deck end is not a deck-end win;
- P1: the deck-end lines agree with the rules: the enemy short first wins at that Refresh whatever the mastery;
- P2: PLAY says "press your lead" only when ahead;
- P11: the once-a-round passive stop never pushes a shot whose own option gives up a husk's deny;
- the notes at the bid: none whose halves disagree; a null result shown with a neutral tail; `check` refuses a null
  result worded as advice;
- P10, R4, H3a, H3b, H12, H6b, H19, L22, L25f, L26, L28, L31, L29, E21 (Unstoppable Rush), P6.

    python -m unittest tests.test_s313_triage6   (from scripts/agent_bridge)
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
import game_plan as G  # noqa: E402
import mine_lessons as ML  # noqa: E402
from core import Core  # noqa: E402
from test_core import VIEW, Fake, menu, prompt  # noqa: E402
from test_game_plan import clean_env, plan_core, setup_case  # noqa: E402

BODY = "\ncorner: zone; the husks are on my side\nr1: two units to husk_1"


def snap(lead, me_short=13, opp_short=9, rnd=3):
    v = {
        "round": rnd,
        "me": {"mastery": max(lead, 0) + 10},
        "opp": {"mastery": max(-lead, 0) + 10},
        "units": [{"id": "M1", "card": "Liena, Who Dreams", "mine": True, "seeker": True}],
        "clock": {"me": {"short_round": me_short}, "opp": {"short_round": opp_short}},
    }
    return G.snapshot(v)


# ------------------------------------------------------------------------------------------- the setup plan's bid
class TestSetupBidOptional(unittest.TestCase):
    def setUp(self):
        self._env = mock.patch.dict(os.environ, {})
        self._env.start()
        clean_env()

    def tearDown(self):
        self._env.stop()

    def test_bid_is_not_required(self):
        self.assertNotIn("bid", G.SETUP_REQUIRED)
        ok, rep = G.SetupPlan().write("corner: zone\nr1: two units to husk_1", {})
        self.assertTrue(ok, rep)
        self.assertNotIn("missing", rep)

    def test_no_bid_rule_is_made(self):
        b = G.PlanBook()
        ok, rep = b.write_setup("setup\nbid: max 2" + BODY, {}, 1, 1)
        self.assertTrue(ok, rep)
        self.assertEqual(b.setup.fields.get("bid"), "max 2")
        self.assertIsNone(b.setup.rule_text)
        self.assertEqual(b.rules(), [])
        self.assertNotIn("rule 0", rep)

    def test_a_bid_in_words_is_stored(self):
        b = G.PlanBook()
        ok, rep = b.write_setup("setup\nbid: the corner is worth a good card here" + BODY, {}, 1, 1)
        self.assertTrue(ok, rep)
        self.assertNotIn("dropped", rep)
        self.assertEqual(b.setup.fields["bid"], "the corner is worth a good card here")
        ok, rep = b.amend("bid", "decide from the hand", {}, 1, 2)
        self.assertTrue(ok, rep)

    def test_a_carried_setup_rule_is_not_restored(self):
        old = {"setup": {"fields": {"bid": "max 2", "corner": "zone"}, "bid_max": 2, "rule": "bid at most 2"}}
        b = G.PlanBook.from_dict(old)
        self.assertEqual(b.rules(), [])

    def test_help_and_start_lines(self):
        h = G.plan_help_full()
        self.assertNotIn("the most echo", h)
        self.assertNotIn("becomes the rule", h)
        self.assertIn("banished", h)
        self.assertIn("no echo is spent", h)
        for line in (G.SETUP_START_LINE, G.setup_step_line(False)):
            self.assertNotIn("max <N>", line)
            self.assertIn("bid:", line)

    def test_the_bid_step_line_once(self):
        os.environ["AGENT_BRIDGE_GAME_PLAN"] = "1"
        d, v, _de = setup_case()
        c = plan_core()
        c._plan_lines(d, v)
        bid = {"status": "decision", "id": 8, "seat": d["seat"], "type": "setup_bid", "round": 1, "options": []}
        out = c._plan_lines(bid, v)
        self.assertIn(G.BID_STEP_LINE, out)
        self.assertNotIn(G.BID_STEP_LINE, c._plan_lines(bid, v), "once a game")
        for word in ("must", "should", "low", "cheap", "high"):
            self.assertNotIn(word, G.BID_STEP_LINE.lower().split(), "neutral")

    def test_no_bid_step_line_with_the_plan_off(self):
        d, v, _de = setup_case()
        c = plan_core()
        bid = {"status": "decision", "id": 8, "seat": d["seat"], "type": "setup_bid", "round": 1, "options": []}
        self.assertEqual(c._plan_lines(bid, v), [])


# ------------------------------------------------------------------------------------------- P5, P1: the deck end
class TestDeckEnd(unittest.TestCase):
    def test_a_race_before_the_deck_end_is_no_deck_end_win(self):
        for win in (
            "claims on husk_2 and husk_3 to reach 40 by R7 before my deck runs out at R9",
            "to reach 40 before my R9 deck end",
            "score 40 before their deck runs out, deny their claims",
            "reach 40 before the R9 Refresh; deny husk_1",
        ):
            self.assertFalse(G.deck_end_win(win), win)
        for win in (
            "hold until their deck runs out",
            "Jonru's deck runs short at the R9 Refresh, so lead and hold to R9",
            "deny their claims and wait for the R9 Refresh",
        ):
            self.assertTrue(G.deck_end_win(win), win)

    def test_enemy_short_first_and_behind_says_the_deck_end_still_wins(self):
        # S318: said only within 2 rounds of the enemy's short Refresh (R9); far off, the distance instead
        far = G.hold_line("hold until their deck runs out", snap(-3))
        self.assertIn("6 rounds away", far)
        self.assertNotIn("whatever the mastery", far)
        line = G.hold_line("hold until their deck runs out", snap(-3, rnd=7))
        self.assertIn("behind by 3", line)
        self.assertIn("the enemy runs short first (R9)", line)
        self.assertIn("whatever the mastery", line)
        self.assertNotIn("no longer favours", line)
        self.assertNotIn("no longer works", line)

    def test_own_deck_short_first_is_unchanged(self):
        line = G.hold_line("hold until their deck runs out", snap(5, me_short=8, opp_short=9))
        self.assertIn("no longer favours holding", line)
        self.assertIn("you run short first", line)

    def test_the_reshow_reason_by_cause(self):
        b = G.PlanBook()
        b.write_game("game\nwin: hold until their deck runs out", {}, 1, 5, snap=snap(5, rnd=1))
        text = b.reshow(snap(-3, rnd=2), 2, 50)
        self.assertNotIn("the deck end no longer works for your win", text)
        # S318: the deck end 7 rounds away is not said to win; within 2 rounds it is
        self.assertIn("the deck end is 7 rounds away", text)
        self.assertNotIn("still wins", text)
        b = G.PlanBook()
        b.write_game("game\nwin: hold until their deck runs out", {}, 1, 5, snap=snap(5, rnd=6))
        text = b.reshow(snap(-3, rnd=7), 7, 50)
        self.assertIn("the deck end still wins for you", text)
        b = G.PlanBook()
        b.write_game("game\nwin: hold until their deck runs out", {}, 1, 5, snap=snap(5, rnd=1))
        text = b.reshow(snap(5, me_short=8, opp_short=9, rnd=2), 2, 50)
        self.assertIn("the deck end no longer works for your win", text)

    def test_the_race_win_field_gives_no_hold_line(self):
        win = "claims on husk_2 and husk_3 to reach 40 by R7 before my deck runs out at R9"
        self.assertIsNone(G.hold_line(win, snap(5, me_short=9, opp_short=13)))


# ------------------------------------------------------------------------------------------- P2: PLAY
class TestPlayLine(unittest.TestCase):
    def view(self, m, o):
        v = copy.deepcopy(VIEW)
        v["phase"] = "action"
        v["me"]["mastery"], v["opp"]["mastery"] = m, o
        v["clock"] = {"first_short": "opp", "me": {"short_round": 13}, "opp": {"short_round": 9}}
        return v

    def test_behind_with_the_clock_never_says_press_your_lead(self):
        c = Core(Fake([]))
        c.standing = "you win"
        text = c._play_text(self.view(20, 32))
        self.assertNotIn(C.PLAY_AHEAD, text)
        self.assertIn("behind", text)
        self.assertIn("R9", text)

    def test_ahead_still_says_it(self):
        c = Core(Fake([]))
        c.standing = "you win"
        v = self.view(30, 20)
        v["clock"]["first_short"] = "me"
        self.assertIn(C.PLAY_AHEAD, c._play_text(v))


# ------------------------------------------------------------------------------------------- P11: the passive stop
DENY_WARN = 'WARNING: M5 leaves husk_1\'s 1" (0.5" -> 2.1"): it no longer denies or claims it from there'
SHOT = {"unit": "M5", "target": "E8", "via": "charge", "kind": "melee", "n": 1, "hit": 40, "kill": 0, "mean": 3,
        "worth": 4, "ev": 0}  # fmt: skip


class TestPassiveStopDeny(unittest.TestCase):
    def core_at(self, shots, opts):
        c = Core(Fake([]))
        c.best_shots = {"shots": shots}
        c.facts_dec = 7
        return c, dict(menu(7, unit="M5", opts=opts), round=5)

    def test_a_shot_that_gives_up_the_deny_is_left_out(self):
        opts = [
            {"code": "1", "label": "charge E8", "kind": "charge", "target": "E8", "x": 1, "z": 2, "text": DENY_WARN},
            {"code": "2", "label": "end activation", "kind": "end"},
        ]
        c, d = self.core_at([SHOT], opts)
        self.assertIsNone(c._passive_stop(d))
        c, d = self.core_at([SHOT, dict(SHOT, target="E2", via="now")], opts)
        out = c._passive_stop(d)
        self.assertIn("M5 attack E2", out)
        self.assertNotIn("E8", out.split("BEST SHOTS: ", 1)[1])

    def test_without_the_warning_the_shot_stays(self):
        opts = [{"code": "1", "label": "charge E8", "kind": "charge", "target": "E8", "x": 1, "z": 2}]
        c, d = self.core_at([SHOT], opts)
        self.assertIn("M5 charge E8", c._passive_stop(d))


# ------------------------------------------------------------------------------------------- the notes at the bid
def note(i, sign="+", halves=True, at="bid", text="Bid winners won {wr_with} ({n_with} games)."):
    return {
        "id": i,
        "text": text,
        "keys": {"own": "any", "enemy": "any"},
        "candidate": f"{i}@all",
        "sign": sign,
        "kind": "play",
        "status": "live",
        "at": at,
        "evidence": {
            "n_with": 60,
            "n_without": 60,
            "wr_with": 0.5,
            "wr_without": 0.5,
            "strength": "strong",
            "halves_agree": halves,
            "gain_lo": 0.05,
            "diff": 0.0,
            "ci": [-0.1, 0.1],
        },
    }


class TestBidNotes(unittest.TestCase):
    def test_halves_that_disagree_are_not_shown_at_the_bid(self):
        st = {"notes": [note("split", halves=False), note("agree", halves=True)]}
        r = ML.select(st, st, "griza", "polinore", at="bid", limit=5)
        self.assertEqual([n["id"] for n in r["picked"]], ["agree"])
        st = {"notes": [note("split", halves=False)]}
        self.assertEqual(ML.select(st, st, "griza", "polinore", at="bid")["picked"], [])

    def test_a_null_result_is_shown_with_a_neutral_tail(self):
        t = ML.shown_text(note("flat", sign="="))
        self.assertTrue(t.endswith(ML.NULL_TAIL), t)
        self.assertNotIn(ML.NULL_TAIL, ML.shown_text(note("plus", sign="+")))

    def test_check_refuses_a_null_result_worded_as_advice(self):
        bad = note("flat", sign="=", text="Winning the bid made no difference ({n} games): do not spend a good card.")
        ok = note("flat2", sign="=", text="Bid winners won {wr_with}, bid losers {wr_without} ({n} games).")
        refs = {r["id"]: r for r in ML.check({"notes": [bad, ok]}, card_check=lambda t: ([], None))}
        self.assertIn("flat", refs)
        self.assertNotIn("flat2", refs)


# ------------------------------------------------------------------------------------------- the MED / LOW items
class TestNotNeededAtASwiftWindow(unittest.TestCase):
    def test_p10_a_swift_step_opening_first_is_not_proof(self):
        c = Core(Fake([]))
        c.labels_seen["decline"] = "necrophage"
        d = prompt(49, "proactive_swift_window", [{"code": "1", "label": "pass"}])
        self.assertIsNone(c._not_needed("decline", d))
        d2 = prompt(50, "relentless_surge", [{"code": "1", "label": "use"}])
        self.assertEqual(c._not_needed("decline", d2), "necrophage")


class TestShieldedOnTheActiveUnit(unittest.TestCase):
    def test_r4_no_shielded_tail_for_the_active_unit(self):
        c = Core(Fake([]))
        line = "Red (enemy) Cabra Mauler vs Kar-Mamok — d20=17 + acc=0 = 17 vs def=12 → hit, damage=3"
        c.units_now = {"M1": {"card": "Kar-Mamok", "skills": "Shielded 2", "exhausted": False, "active": True}}
        out = c._rolled_damage([line])
        self.assertNotIn("Shielded", out[0])
        c.units_now = {"M1": {"card": "Kar-Mamok", "skills": "Shielded 2", "exhausted": False}}
        self.assertIn("Shielded 2 applies", c._rolled_damage([line])[0])


def legs(*pts, check=None):
    out = []
    for k, (x, z) in enumerate(pts):
        lg = {"x": x, "z": z, "moved": 4, "left": 3}
        if k and check is not None:
            lg["check"] = dict(check)
        out.append(lg)
    return out


class TestLaterLegs(unittest.TestCase):
    def core(self):
        c = Core(Fake([]))
        c.round_now = 1
        return c

    def test_h3a_a_new_walk_is_stopped_again(self):
        c = self.core()
        q = {"final_claim_rim": 2.4}
        self.assertIn("neither claims", c._later_legs_stop(legs((1, 1), (2, 2), check={}), "M3", "husk_1", q))
        self.assertIsNone(c._later_legs_stop(legs((1, 1), (2, 2), check={}), "M3", "husk_1", q), "same walk: once")
        q2 = {"final_claim_rim": 1.05}
        out = c._later_legs_stop(legs((4, 1), (5, 2), check={}), "M3", "husk_1", q2)
        self.assertIsNotNone(out, "a walk from a new start is judged again")

    def test_h3b_a_leg_stop_says_the_shortfall(self):
        c = self.core()
        chk = {"valid": True, "hazard": 3, "hp": 9, "hazard_ends": True}
        out = c._later_legs_stop(legs((1, 1), (2, 2), check=chk), "M3", "husk_4", {"final_claim_rim": 1.4})
        self.assertIn("Hazardous", out)
        self.assertIn("short of", out)

    def test_h12_no_shortfall_stop_when_another_unit_claims(self):
        c = self.core()
        c.own_claim = {"husk_1": ["M1"]}
        self.assertIsNone(c._later_legs_stop(legs((1, 1), (2, 2), check={}), "M3", "husk_1", {"final_claim_rim": 2}))


class TestTowardReplies(unittest.TestCase):
    def test_h19_a_toward_all_reply_without_moved_names_the_first_leg(self):
        os.environ.pop("AGENT_BRIDGE_GAME_PLAN", None)
        ad = Fake([menu(1)])
        ad.query_reply["toward"] = {
            "x": 1.1,
            "z": 2.0,
            "gain": 0.3,
            "left": 5,
            "legs": [{"x": 1.1, "z": 2.0, "moved": 0.4}],
        }
        c = Core(ad)
        c.wait_for_turn(1)
        out = c.act(["move toward husk_3"])
        self.assertIn('this step moves M1 only 0.4" for 1 AP', out)
        ad = Fake([menu(1)])
        ad.query_reply["toward"] = {"x": 1.1, "z": 2.0, "gain": 0.3, "left": 5}
        c = Core(ad)
        c.wait_for_turn(1)
        out = c.act(["move toward husk_3"])
        self.assertIn("this step moves M1 for 1 AP", out)
        self.assertNotIn("?", out.split("this step moves", 1)[1].split("\n", 1)[0])

    def test_h6b_the_wet_husk_route_gets_the_hazard_check(self):
        os.environ.pop("AGENT_BRIDGE_GAME_PLAN", None)
        ad = Fake([menu(1), menu(2, ap=1)])
        ad.query_reply["toward"] = {"x": 1.1, "z": 2.0, "moved": 4, "gain": 4, "left": 0.5, "hazard_route": 3}
        c = Core(ad)
        c.wait_for_turn(1)
        seen = []
        with mock.patch.object(Core, "_hazard_check", side_effect=lambda *a, **k: seen.append(a[1:4]) or "HZ STOP"):
            out = c.act(["move toward husk_3"])
        self.assertEqual(seen, [(1.1, 2.0, False)], "the once-a-round Hazardous check ran on the first leg")
        self.assertIn("HZ STOP", out)


class TestOpenPromptHint(unittest.TestCase):
    def test_l22_spell_immunity_hint_names_both_answers(self):
        c = Core(Fake([]))
        d = prompt(9, "spell_immunity", [{"code": "1", "label": "ignore"}, {"code": "2", "label": "do not ignore"}])
        hint = c._open_prompt_hint(d)
        self.assertIn("'do not ignore'", hint)
        self.assertIn("'ignore'", hint)
        d = prompt(9, "concurrent_trigger_order", [{"code": "1", "label": "A first"}, {"code": "2", "label": "B"}])
        self.assertIn("'A first' | 'B'", c._open_prompt_hint(d))


class TestActivateTheActiveUnit(unittest.TestCase):
    def test_l25f_activate_at_another_prompt_of_the_active_unit_is_a_no_op(self):
        os.environ.pop("AGENT_BRIDGE_GAME_PLAN", None)
        rs = dict(prompt(30, "relentless_surge", [{"code": "1", "label": "use"}]), unit="M2")
        ad = Fake([rs, menu(99, unit="M2")])
        ad.view_data = copy.deepcopy(VIEW)
        c = Core(ad)
        c.wait_for_turn(1.0)
        c.units_now["M2"] = {"card": "Cabra Mauler", "active": True}
        out = c.act(["activate M2", "use"])
        self.assertIn("M2 is already active", out)
        self.assertEqual([a[:2] for a in ad.answers], [(30, "1")])
        c2 = Core(Fake([]))
        c2.units_now = {"M2": {"active": False}}
        self.assertFalse(c2._is_active_unit(rs))
        self.assertFalse(c2._is_active_unit(dict(rs, type="action_select_unit")))


class TestEndAllDeclineWaits(unittest.TestCase):
    def test_l26_a_decline_whose_next_decision_is_late_is_pulled(self):
        os.environ.pop("AGENT_BRIDGE_GAME_PLAN", None)
        nec = prompt(5, "necrophage", [{"code": "1", "label": "decline"}])
        nec["round"] = 3
        ad = Fake([menu(6, unit="M2"), menu(99, unit="M3")])
        c = Core(ad)
        c.end_all_declined = {3: {"necrophage"}}
        pulled = []
        real = c._pull

        def pull(t):
            pulled.append(t)
            return real(t)

        c._pull = pull
        c._deliver = lambda d, code, value: {"next": {"status": "waiting", "who": "you"}, "delivered": "decline"}
        d, _stop = c._end_all_run(nec, [], force=True)
        self.assertTrue(pulled, "the next decision was waited for")


class TestDeployNoneKeepsAP(unittest.TestCase):
    def test_l28(self):
        c = Core(Fake([]))
        d = prompt(3, "deploy_place", [])
        with mock.patch.object(
            Core, "_match_rules", return_value=(None, None, "x (nothing was sent: None keeps its AP)")
        ):
            _c, _v, err = c._match("place 1,1", d, first=True)
        self.assertNotIn("None", err)
        self.assertIn("the unit stays staged", err)


class TestCarrierGoneWords(unittest.TestCase):
    def test_l31(self):
        then = {"carriers": ["M7"], "own": {"M7": "Duskwood Prowler"}, "seeker": []}
        now = {"carriers": [], "own": {}, "seeker": []}
        txt = G.reshow_changes(then, now)[0][1]
        self.assertIn("gone (defeated or removed)", txt)


class TestEvalPromptSize(unittest.TestCase):
    def test_l29(self):
        src = (HERE / "eval_pairs.py").read_text(encoding="utf-8")
        self.assertNotIn("about 30 KB", src)


class TestUnstoppableRushNoTarget(unittest.TestCase):
    def test_e21_a_cast_whose_grant_cannot_attack_stops_before_an_attack_step(self):
        c = Core(Fake([]))
        d = menu(4, unit="M2", opts=[{"code": "1", "label": "cast Unstoppable Rush", "kind": "spell",
                                      "card": "Unstoppable Rush"}])  # fmt: skip
        d["grant_notes"] = {"Unstoppable Rush": "M2: no attack target now, only a move or a shift"}
        c._plan_after = ["charge E5"]
        # S317 (triage7 H1): the stop needs the named ally to be the one listed with no target
        _code, _v, err = c._match_core("cast Unstoppable Rush on M2", d, first=True)
        self.assertIsNotNone(err)
        self.assertIn("no attack target", err)
        self.assertIn("'!'", err)
        c._plan_after = ["move toward E5"]
        _code, _v, err = c._match_core("cast Unstoppable Rush on M2", d, first=True)
        self.assertIsNone(err)


class TestTableTerrain(unittest.TestCase):
    def test_p6_material_table_uses_the_kept_terrain(self):
        c = Core(Fake([]))
        c.terrain_rows = [{"card": "Noxious Fleshgardens", "x": 1, "z": 2}]
        c.view_now = {"round": 1, "phase": "deploy", "me": {}, "opp": {}}
        seen = {}

        def tt(v):
            seen["v"] = v
            return "THE TABLE NOW"

        with mock.patch.object(G, "table_text", side_effect=tt):
            c._table_view_text()
        self.assertEqual(seen["v"].get("terrain"), c.terrain_rows)


if __name__ == "__main__":
    unittest.main()
