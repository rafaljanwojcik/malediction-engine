"""S318 (fix round 7, why7): plan + notes design changes.

1. Notes at the decision they are about: a note's `when` {"decision": [kinds], "rounds": [lo, hi], "cond": [tags]};
   notes_view.pick honours it; at most 2 timed notes a decision, each at most twice a game (never twice a round);
   `mine_lessons.py check` validates it.
3. The deck end is not offered as a way to win unless it is within 2 rounds on the actual counts.
4. The `focus <enemy>` rule form is retired: a stored plan still parses it and it reminds of nothing.
5. No two-round re-show timer; the re-show on a big change stays.
6. Behaviour measures: decisions per seat (mine_games), note uptake, notes per round, the twin comparison (eval_pairs).
7. The miner sees a channel's targets on their own line (planeval5 023 reconciles).

Every store here is synthetic; the decks and views are the repo's card data and the recorded fixture the plan tests
already use.

    python -m unittest scripts.agent_bridge.tests.test_s318_plan_notes7
"""

from __future__ import annotations

import copy
import json
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(Path(__file__).resolve().parent))
import eval_pairs as E  # noqa: E402
import game_plan as G  # noqa: E402
import mine_games as MG  # noqa: E402
import mine_lessons as ML  # noqa: E402
import notes_view as NV  # noqa: E402
import plan_rules as R  # noqa: E402
from test_game_plan import setup_case  # noqa: E402
from test_s298_notes_wiring import Env, note, store  # noqa: E402

REPO = HERE.parents[1]


def timed(nid, text, decision, rounds=None, cond=None, own="griza", enemy="polinore", **kw):
    n = note(nid, text, own=own, enemy=enemy)
    w = {"decision": decision if isinstance(decision, list) else [decision]}
    if rounds:
        w["rounds"] = rounds
    if cond:
        w["cond"] = cond
    n["when"] = w
    n.update(kw)
    return n


def ids(r) -> list:
    return [n["id"] for n in r["picked"]]


# ---------------------------------------------------------------------------------------------- 1. the schema
class TestWhenSchema(unittest.TestCase):
    def test_sound_shapes(self):
        for w in (
            None,
            "deck_clock_favours_me",
            {"decision": ["activation"]},
            {"decision": "relic_claim", "rounds": [2, 6]},
            {"decision": ["deploy", "activation"], "cond": ["own_carrier"]},
            {"cond": ["behind"]},
        ):
            with self.subTest(w=w):
                self.assertEqual(ML.when_problems(w, tuple(NV.WHEN_TEXT)), [])

    def test_unsound_shapes(self):
        for w, word in (
            ({"decision": ["charge"]}, "when.decision"),
            ({"decision": []}, "not a kind"),
            ({"decision": ["activation"], "rounds": [5, 2]}, "rounds"),
            ({"decision": ["activation"], "rounds": [0, 2]}, "rounds"),
            ({"decision": ["activation"], "cond": ["moon_is_full"]}, "unknown when cond"),
            ({"rounds": [1, 2]}, "neither a decision nor a cond"),
            ({"decision": ["activation"], "at": "x"}, "unknown fields"),
            (7, "neither a string nor an object"),
        ):
            with self.subTest(w=w):
                probs = ML.when_problems(w, tuple(NV.WHEN_TEXT))
                self.assertTrue(any(word in p for p in probs), probs)

    def test_check_validates_when_and_favours(self):
        good = timed("good_note", "A shooter with range 12 killed 21 units.", "activation")
        bad = timed("bad_note", "A shooter with range 12 killed 21 units.", "charge")
        both = timed("both_note", "A shooter with range 12 killed 21 units.", "relic_claim", at="claim")
        fav = timed("fav_note", "A shooter with range 12 killed 21 units.", "activation", favours={"match": "("})
        out = {
            r["id"]: r["refusals"]
            for r in ML.check(store(good, bad, both, fav), card_check=lambda t: ([], None), known_when=NV.WHEN_TEXT)
        }
        self.assertNotIn("good_note", out)
        self.assertTrue(any("when.decision" in x for x in out["bad_note"]))
        self.assertTrue(any("both `at` and `when.decision`" in x for x in out["both_note"]))
        self.assertTrue(any("favours regex" in x for x in out["fav_note"]))

    def test_validate_store_takes_the_object_form(self):
        n = timed("t1", "A fact.", "activation", rounds=[2, 5])
        self.assertEqual(NV.validate_store(store(n)), [])
        n["when"] = {"decision": "nope"}
        self.assertTrue(NV.validate_store(store(n)))


# ---------------------------------------------------------------------------------------------- 1. the pick
class TestTimedPick(unittest.TestCase):
    ACT = timed("act_fact", "Farsight Ambusher killed 21 units.", "activation", rounds=[2, 6])
    PLAIN = note("plain_fact", "A plan-time fact.", own="griza", enemy="polinore")
    CLAIM = timed("claim_fact", "Boneclaw Raider lost 5 of 8 carries.", "relic_claim")
    COND = timed("cond_fact", "Your carriers died engaged.", "activation", cond=["own_carrier"])

    def pick(self, **kw):
        st = store(self.ACT, self.PLAIN, self.CLAIM, self.COND)
        snap = {"store": st}
        return ids(NV.pick(snap, "griza", "polinore", **kw))

    def test_a_timed_note_is_never_in_the_plan_time_pick(self):
        self.assertEqual(self.pick(), ["plain_fact"])

    def test_it_comes_at_its_decision_and_rounds(self):
        self.assertEqual(self.pick(decision="activation", rnd=3), ["act_fact"])
        self.assertEqual(self.pick(decision="activation", rnd=1), [])
        self.assertEqual(self.pick(decision="activation", rnd=7), [])
        self.assertEqual(self.pick(decision="relic_claim", rnd=1), ["claim_fact"])
        self.assertEqual(self.pick(decision="deploy", rnd=1), [])

    def test_its_cond_tags_must_hold(self):
        self.assertEqual(
            sorted(self.pick(decision="activation", rnd=3, live={"own_carrier"})), ["act_fact", "cond_fact"]
        )

    def test_an_at_note_pick_leaves_timed_notes_out(self):
        bid = note("bid_fact", "Setup-bid winners won {wr_with}.", at="bid", sign="=")
        snap = {"store": store(bid, timed("tb", "A bid fact.", "setup_bid"))}
        self.assertEqual(ids(NV.pick(snap, "griza", "polinore", at="bid")), ["bid_fact"])
        self.assertEqual(ids(NV.pick(snap, "griza", "polinore", decision="setup_bid", rnd=1)), ["tb"])

    def test_decision_kinds(self):
        for ty, kind in (
            ("turn:placement:terrain_3", "terrain"),
            ("turn:placement:husk_1", "husk_place"),
            ("setup_bid", "setup_bid"),
            ("deploy_select", "deploy"),
            ("action_select_unit", "activation"),
            ("swift_reaction", "swift"),
            ("relic_claim", "relic_claim"),
            ("end_phase_claim_order", "end_phase"),
            ("action_select_spell_target", None),
        ):
            with self.subTest(ty=ty):
                self.assertEqual(NV.decision_kind(ty), kind)
        self.assertTrue(set(NV.KIND_OF_TYPE.values()) <= set(ML.DECISION_KINDS))
        self.assertTrue(set(NV.KIND_LABEL) == set(ML.DECISION_KINDS))


class TestLiveTags(unittest.TestCase):
    def view(self, **kw):
        v = {
            "round": 4,
            "me": {"mastery": 10},
            "opp": {"mastery": 20},
            "units": [
                {"id": "M1", "card": "Griza", "mine": True, "seeker": True, "hp": 7, "max_hp": 16},
                {"id": "M2", "card": "X", "mine": True, "carrier": True, "hp": 5, "max_hp": 8},
                {"id": "E1", "card": "Y", "mine": False, "carrier": True},
            ],
            "race": {
                "me": {"carriers": [{"target": "E1", "by": ["M2"]}]},
                "opp": {"carriers": [{"target": "M2", "by": []}]},
            },
            "clock": {"me": {"short_round": 9}, "opp": {"short_round": 6}},
        }
        v.update(kw)
        return v

    def test_the_board_conditions(self):
        t = NV.live_tags(self.view())
        for tag in ("behind", "own_seeker_half_hp", "own_carrier", "enemy_carrier", "enemy_carrier_in_reach",
                    "own_seeker_on_board", "deck_end_near"):  # fmt: skip
            self.assertIn(tag, t)
        self.assertNotIn("own_carrier_threatened", t, "an empty `by` is not attackable")
        self.assertNotIn("ahead", t)
        # S321: the "<kind>:<arg>" conditions (PARAM_COND) join WHEN_TEXT's; every tag made is one check accepts
        self.assertTrue(all(NV.cond_known(x) for x in t))

    def test_far_deck_end_and_lead(self):
        t = NV.live_tags(self.view(round=2, me={"mastery": 30}))
        self.assertIn("ahead", t)
        self.assertNotIn("deck_end_near", t)


# ---------------------------------------------------------------------------------------------- 1. in core
class TestTimedNotesInCore(Env):
    @staticmethod
    def record(c) -> list:
        """The trail rows the Core writes (the session sets `trail`; a test catches them)."""
        got: list = []
        c.trail = lambda fn, args, reply: got.append((fn, args))
        return got

    def act(self, c, v, d, rnd, i, ty="action_select_unit"):
        v2 = copy.deepcopy(v)
        v2["round"], v2["phase"] = rnd, "action"
        return self.show(c, v2, dict(d, id=i, type=ty, round=rnd))

    def notes(self):
        return [
            timed(f"act_{k}", f"Fact number {k} about Farsight Ambusher reach.", "activation", gain_lo=0.5 - k / 100)
            for k in range(1, 5)
        ]

    def test_not_at_the_first_decision_then_at_its_kind(self):
        self.notes_file(store(*self.notes()))
        c = self.core()
        d, v, _ = setup_case()
        first = self.show(c, v, d)
        self.assertNotIn("Fact number", first, "a timed note is not in the round-1 block")
        out = self.act(c, v, d, 2, 10)
        self.assertEqual(out.count("LESSONS (at this activation"), 2, "two at one decision")

    def test_twice_a_game_never_twice_a_round(self):
        self.notes_file(store(*self.notes()[:1]))
        c = self.core()
        d, v, _ = setup_case()
        self.show(c, v, d)
        seen = [("Fact number 1" in self.act(c, v, d, rnd, 10 + k)) for k, rnd in enumerate((2, 2, 3, 3, 4, 5))]
        self.assertEqual(seen, [True, False, True, False, False, False])
        self.assertEqual(c.notes_state["timed"], {"act_1": [2, 3]})

    def test_the_trail_row_carries_favours(self):
        n = self.notes()[0]
        n["favours"] = {"match": "Farsight"}
        self.notes_file(store(n))
        c = self.core()
        got = self.record(c)
        d, v, _ = setup_case()
        self.show(c, v, d)
        self.act(c, v, d, 2, 10)
        rows = [a for fn, a in got if fn == "notes" and a.get("event") == "timed"]
        self.assertEqual(
            [(r["id"], r["kind"], r.get("favours")) for r in rows], [("act_1", "activation", n["favours"])]
        )

    def test_a_swift_window_out_of_turn_gets_its_note(self):
        n = timed("swift_fact", "Retribution reflected 3-6 per hit.", "swift")
        self.notes_file(store(n))
        c = self.core()
        d, v, _ = setup_case()
        self.show(c, v, d)
        out = self.act(c, v, d, 3, 20, ty="swift_reaction")
        self.assertIn("Retribution reflected", out)


# ---------------------------------------------------------------------------------------------- 3. the deck end
def snap(rnd, lead, me_short=13, opp_short=9):
    v = {
        "round": rnd,
        "me": {"mastery": max(lead, 0) + 10},
        "opp": {"mastery": max(-lead, 0) + 10},
        "units": [],
        "clock": {"me": {"short_round": me_short}, "opp": {"short_round": opp_short}},
    }
    return G.snapshot(v)


WIN = "hold husk_1 and husk_3 until the enemy deck runs out at the R9 Refresh"


class TestDeckEnd(unittest.TestCase):
    def test_far_off_it_is_not_offered_as_a_win(self):
        for lead in (5, -10):
            with self.subTest(lead=lead):
                line = G.hold_line(WIN, snap(3, lead))
                self.assertIn("6 rounds away", line)
                self.assertNotIn("wins for you", line)

    def test_near_and_behind_it_states_the_exact_refresh(self):
        line = G.hold_line(WIN, snap(7, -10))
        self.assertIn("the enemy runs short first (R9): that Refresh wins for you", line)

    def test_near_and_level_says_nothing(self):
        self.assertIsNone(G.hold_line(WIN, snap(7, 0)))

    def test_the_far_line_is_no_reshow_trigger(self):
        self.assertEqual(G.hold_kind(WIN, snap(3, 5)), "far")
        self.assertEqual(G.hold_kind(WIN, snap(3, -5)), "turned", "far off and behind: a re-show is due")
        self.assertIn("deck end is 6 rounds away", G.hold_cause(snap(3, -5)))
        self.assertEqual(G.hold_kind(WIN, snap(7, -3)), "turned")
        self.assertIsNone(G.hold_kind(WIN, snap(7, 3)))

    def test_the_help_offers_no_deck_end(self):
        help_ = G.plan_help_full()
        win_line = next(ln for ln in help_.split("\n") if ln.strip().startswith("win:"))
        self.assertNotIn("deck end", win_line)
        self.assertNotIn("two rounds", help_)


# ---------------------------------------------------------------------------------------------- 4. focus retired
class TestFocusRetired(unittest.TestCase):
    def test_a_stored_focus_rule_still_parses_and_reminds_of_nothing(self):
        r = R.parse("focus Polinore")
        self.assertIsInstance(r, R.Rule)
        self.assertEqual(r.form, 7)
        facts = {"kind": "end", "plan": ["end"], "unit": "M1", "offers": [{"target": "E1"}]}
        # the form's own check would speak here; the retired form is never asked
        with mock.patch.dict(R._CHECKS, {7: lambda *a: R.Violation(7, "would remind")}):
            self.assertIsNone(R.check(r, facts, {}))

    def test_a_stored_plan_keeps_it(self):
        b = G.PlanBook.from_dict({"game": {"fields": {"win": "claims"}, "rules": [{"text": "focus Polinore"}]}})
        self.assertEqual([x["form"] for x in b.game.rules], [7])

    def test_a_new_write_refuses_it_and_keeps_the_rest(self):
        b = G.PlanBook()
        ok, reply = b.write_game("game\nwin: claims on husk_1 for 40 by R6\nrule: focus Polinore\nrule: Seeker hp >= 6",
                                 {}, 1, 1)  # fmt: skip
        self.assertTrue(ok, reply)
        self.assertEqual([x["text"] for x in b.game.rules], ["Seeker hp >= 6"])
        self.assertIn("retired", reply)

    def test_the_help_lists_no_focus(self):
        self.assertNotIn("focus", " ".join(G.RULE_FORMS))
        self.assertNotIn("focus", R.FORMS_LINE)


# ---------------------------------------------------------------------------------------------- 5. the re-show
class TestNoTimer(unittest.TestCase):
    def book(self):
        b = G.PlanBook()
        ok, reply = b.write_game("game\nwin: claims on husk_1 for 40 by R6", {}, 1, 1)
        self.assertTrue(ok, reply)
        return b

    def view(self, rnd, units=None, lead=0):
        return G.snapshot(
            {
                "round": rnd,
                "me": {"mastery": 10 + max(lead, 0)},
                "opp": {"mastery": 10 + max(-lead, 0)},
                "units": units or [{"id": "M1", "card": "Griza", "mine": True, "seeker": True}],
            }
        )

    def test_no_reshow_after_rounds_without_a_change(self):
        b = self.book()
        b.snap = self.view(1)
        self.assertIsNone(G.RESHOW_ROUNDS)
        for rnd in range(2, 8):
            self.assertIsNone(b.reshow(self.view(rnd), rnd, 1), rnd)

    def test_a_big_change_still_shows_it(self):
        b = self.book()
        b.snap = self.view(1, [{"id": "M1", "card": "Griza", "mine": True, "seeker": True},
                               {"id": "M2", "card": "X", "mine": True, "carrier": True}])  # fmt: skip
        text = b.reshow(self.view(2), 2, 1)
        self.assertIn("carrier M2", text)


# ---------------------------------------------------------------------------------------------- 6. behaviour
class TestBehaviourMeasures(unittest.TestCase):
    def test_decision_seq_reads_the_seat_rows(self):
        rows = [
            {"kind": "decision", "me": "player1", "decision": {"type": "action_select_unit"}, "position": {"a": 1},
             "answer": {"value": 1}, "bot_answers": [{"value": 1}, {"value": 2}]},
            {"kind": "decision", "me": "player2", "decision": {"type": "x"}, "position": {}, "answer": {}},
            {"kind": "decision", "me": "player1", "item_kind": "placement", "position": {"a": 2},
             "answer": {"value": 3}, "bot_answers": [{"value": 1}]},
            {"kind": "result", "me": "both"},
        ]  # fmt: skip
        p = Path(tempfile.mkdtemp()) / "decisions.jsonl"
        p.write_text("\n".join(json.dumps(r) for r in rows) + "\nnot json\n", encoding="utf-8")
        seq = MG.decision_seq(p, "player1")
        self.assertEqual([(x[0], x[3]) for x in seq], [("action_select_unit", True), ("placement", False)])
        self.assertEqual(MG.behaviour({"decision_seq": seq})["first_choice_share"], 0.5)
        self.assertIsNone(MG.behaviour({}))

    def test_note_uptake_and_notes_per_round(self):
        trail = [
            {"kind": "notes", "args": {"event": "shown", "round": 1, "ids": ["a", "b"]}},
            {"kind": "notes", "args": {"event": "timed", "round": 2, "id": "n1", "kind": "relic_claim",
                                       "favours": {"avoid": "Boneclaw"}}},
            {"kind": "act", "args": {"plan": ["2"]}, "reply": "step 1 '2': claim Helm for M3 (Boneclaw Raider)"},
            {"kind": "notes", "args": {"event": "timed", "round": 3, "id": "n1", "kind": "relic_claim",
                                       "favours": {"avoid": "Boneclaw"}}},
            {"kind": "act", "args": {"plan": ["claim with M2"]}, "reply": "step 1 'claim with M2': claim with M2"},
            {"kind": "notes", "args": {"event": "timed", "round": 3, "id": "n2", "kind": "activation"}},
        ]  # fmt: skip
        timed_, per_round = MG.note_uptake(trail)
        self.assertEqual([(t["id"], t["took"]) for t in timed_], [("n1", False), ("n1", True), ("n2", None)])
        self.assertEqual(per_round, {"1": 2, "2": 1, "3": 2})

    def test_twin_divergence_stops_where_the_boards_part(self):
        def game(label, seat, seq, plan):
            return {
                "game": f"{label}/{seat}",
                "seat": seat,
                "behaviour": {"decisions": seq},
                "connector": {"notes_timed": [{"id": "n1", "took": True}] if plan else [],
                              "notes_per_round": {"2": 1} if plan else {}},
            }  # fmt: skip

        a = [["k1", "b1", "x", True], ["k2", "b2", "y", False], ["k3", "b3", "z", True]]
        b = [["k1", "b1", "x", True], ["k2", "b2", "q", True], ["k3", "OTHER", "z", True]]
        games = [game("g0", "player1", a, True), game("g1", "player1", b, False)]
        rows = [
            {"id": "i0", "pair": "p", "matchup": "m", "seed": 1, "arm_pairing": "plan_vs_control", "seat": "player1",
             "plan": True, "label": "g0", "finished": True, "values": {}},
            {"id": "i1", "pair": "p", "matchup": "m", "seed": 1, "arm_pairing": "plan_vs_control", "seat": "player1",
             "plan": False, "label": "g1", "finished": True, "values": {}},
        ]  # fmt: skip
        beh = E.behaviour_analysis(rows, games)["plan_vs_control"]
        self.assertEqual((beh["matched_decisions"], beh["diverged"]), (2, 1))
        self.assertEqual(beh["by_kind"]["k2"], {"matched": 1, "diverged": 1, "share": 1.0})
        self.assertEqual(beh["first_choice"]["plan"], {"of": 3, "share": 0.667})
        self.assertEqual(beh["uptake"]["n1"]["took"], 1)
        self.assertEqual(beh["notes_per_round"], {"2": 1.0})
        text = E.behaviour_text({"plan_vs_control": beh})
        self.assertIn("Behaviour (decisions and notes", text)
        self.assertIn("1 of 2 decisions made on the same board differ", text)


# ---------------------------------------------------------------------------------------------- 7. the miner
class TestCastTargetsLine(unittest.TestCase):
    def test_the_targets_line_names_the_unit(self):
        evs = [
            {"text": "[spell] Red (you) casts Demanifest (channel)"},
            {"text": "[spell] Red (you)'s Demanifest targets E2 (Warden's Lancer)"},
            {"text": "[swift] Blue (enemy) casts Retribution (swift) on M3 (Cabra Mauler)"},
        ]
        self.assertEqual(MG._casts_on(evs), {"E2": ["Demanifest"], "M3": ["Retribution"]})

    def test_game_023_reconciles(self):
        folder = REPO / "scripts" / "cache" / "planeval5" / "games" / "023_polinore_londriel_s7303_planp2"
        if not folder.is_dir():
            self.skipTest("planeval5 game 023 is not on this machine")
        for rec in MG.records(folder):
            led = MG.mine(rec)["ledger"]
            self.assertTrue(led["reconciles"], led.get("check"))


if __name__ == "__main__":
    unittest.main()
