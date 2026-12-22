"""S180-B fix round (REVIEW180B M1, M2, m2, m3): two distinct decisions never share a number; the stale-answer texts
say only what is true; the two-seat "plan done" lines name the shown number; a second start_mod_game on the same
game keeps the seat's numbering. Game ids in these fixtures differ from the shown numbers on purpose.

python -m unittest scripts/agent_bridge/tests/test_s180_fix.py
"""

from __future__ import annotations

import re
import sys
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
sys.path.insert(0, str(Path(__file__).resolve().parent))
import record_fixtures as rf  # noqa: E402
from core import Core  # noqa: E402
from http_adapter import HttpAdapter  # noqa: E402
from test_core import Fake, menu  # noqa: E402

HEAD = re.compile(r"(?m)^DECISION #(\d+) (\S+)")


def heads(text):
    return [(int(n), t) for n, t in HEAD.findall(text)]


def sel(i):
    return {
        "status": "decision",
        "id": i,
        "seat": "player1",
        "type": "action_select_unit",
        "options": [{"code": "1", "label": "activate M2"}, {"code": "2", "label": "activate M3"}],
    }


class Spy:
    """Every (number, game-side key) a Core shows, read off its shown_no after each reply."""

    def __init__(self, core):
        self.core, self.seen = core, []

    def note(self):
        sn = self.core.shown_no
        if sn is not None and (sn[1], sn[0]) not in self.seen:
            self.seen.append((sn[1], sn[0]))


def check_injective(test, seen, reasks=frozenset()):
    """number -> key is one-to-one, except the documented re-ask pairs (number, key) in `reasks`."""
    by_no: dict = {}
    for n, k in seen:
        if (n, k) not in reasks:
            by_no.setdefault(n, set()).add(k)
    for n, ks in by_no.items():
        test.assertEqual(len(ks), 1, f"#{n} shows {sorted(map(str, ks))}")


def refuse_open(ids):
    """The agent's answer to a decision in `ids` refused before delivery: the same decision stays open (re-sent)."""

    def on(dec, code, value, ad):
        if dec and dec.get("id") in ids:
            ad.queue.insert(0, dict(dec))
            return {"delivered": "x", "refused": True, "reason": "out of range", "events": [], "next": dict(dec)}
        return None

    return on


def refuse_nothing_next(dec, code, value, ad):
    return {"delivered": "x", "refused": True, "reason": "no", "events": [], "next": {"status": "waiting"}}


class TestM1DistinctDecisionsNeverShareANumber(unittest.TestCase):
    def test_r1_ported_refused_then_taken_by_the_bot(self):
        # the reviewer's r1: shown #1 (menu 60), the attack refused before delivery (60 open again, shown #1), the
        # built-in bot takes 60 (a /decided_by_bot handover); 61 (ap 1) is ANOTHER decision: #2
        ad = Fake([menu(60)], refuse_open({60}))
        core = Core(ad)
        core.wait_for_turn(1)
        out = core.act(["attack E1"])
        self.assertEqual(heads(out)[-1:], [(1, "action_choose_action")], out)
        ad.queue = [menu(61, ap=1)]
        core.cur = None
        self.assertEqual(heads(core.wait_for_turn(1))[:1], [(2, "action_choose_action")])

    def test_p1_refused_reply_with_nothing_next_then_decided_by_bot(self):
        # the refusal's reply has no next decision (the mod's re-send not here yet); the bot takes the decision
        ad = Fake([menu(70)], refuse_nothing_next)
        core = Core(ad)
        core.wait_for_turn(1)
        core.act(["attack E1"])
        ad.queue = [menu(71, ap=1)]
        core.cur = None
        self.assertEqual(heads(core.wait_for_turn(1))[:1], [(2, "action_choose_action")])

    def test_p2_two_seat_timeout_fallback_clears_the_mark(self):
        # two_seats.py fallback: the built-in bot answered the shown decision for the seat (Core.taken_elsewhere)
        ad = Fake([menu(80)], refuse_nothing_next)
        core = Core(ad, two_seat=True)
        core.act_fold_s = 0
        core.wait_for_turn(1)
        core.act(["attack E1"])
        core.taken_elsewhere()
        self.assertIsNone(core._dno_ans)
        self.assertIsNone(core.cur)
        ad.queue = [menu(81, ap=1)]
        self.assertEqual(heads(core.wait_for_turn(1))[:1], [(2, "action_choose_action")])

    def test_p2b_two_seats_fallback_calls_it(self):
        import two_seats as T

        src = Path(T.__file__).read_text(encoding="utf-8")
        i = src.index("    def fallback(")
        self.assertIn("sess.core.taken_elsewhere()", src[i : src.index("\n    def ", i + 10)])

    def test_p3_unchanged_refusal_whose_slow_carry_completes(self):
        # the answer was told refused ("unchanged") and re-sent under its id; the carry then completes: the engine's
        # next decision (no refusal on it) is a new one
        ad = Fake([menu(90)], refuse_open({90}))
        core = Core(ad)
        core.wait_for_turn(1)
        core.act(["move 1,2"])
        ad.queue = [dict(menu(90), refused=True, refusals=1)]
        core.cur = None
        self.assertEqual(heads(core.wait_for_turn(1))[:1], [(1, "action_choose_action")])
        ad.queue = [menu(91, ap=1)]
        core.cur = None
        self.assertEqual(heads(core.wait_for_turn(1))[:1], [(2, "action_choose_action")])

    def test_p4_the_mark_is_consumed_by_its_re_ask(self):
        # refused; the re-ask (a new id) keeps #1 ONCE; it is then taken by the bot: the next one is #2
        def on(dec, code, value, ad):
            if dec and dec.get("id") == 100:
                return {"delivered": "x", "refused": True, "reason": "no", "events": [], "next": menu(101)}
            return None

        ad = Fake([menu(100), menu(101)], on)
        core = Core(ad)
        core.wait_for_turn(1)
        out = core.act(["attack E1"])
        self.assertEqual(heads(out)[-1:], [(1, "action_choose_action")], out)
        self.assertIsNone(core._dno_ans, "the mark is consumed by the re-ask it named")
        ad.queue = [menu(102)]
        core.cur = None
        self.assertEqual(heads(core.wait_for_turn(1))[:1], [(2, "action_choose_action")])

    def test_p4b_the_mods_body_flag_still_keeps_it_after_the_answer_returned(self):
        # the answer came back delivered; the re-ask arrives later with `refused` on its body (the mod's re-raise)
        ad = Fake([menu(120)])
        core = Core(ad)
        core.wait_for_turn(1)
        core.act(["move 1,2"])
        ad.queue = [dict(menu(121), refused=True, refusals=1)]
        core.cur = None
        self.assertEqual(heads(core.wait_for_turn(1))[:1], [(1, "action_choose_action")])
        ad.queue = [menu(122)]
        core.cur = None
        self.assertEqual(heads(core.wait_for_turn(1))[:1], [(2, "action_choose_action")])

    def test_p5_a_new_id_of_another_type_ends_the_mark(self):
        ad = Fake([menu(110)], refuse_nothing_next)
        core = Core(ad)
        core.wait_for_turn(1)
        core.act(["attack E1"])
        ad.queue = [sel(111)]
        core.cur = None
        self.assertEqual(heads(core.wait_for_turn(1))[:1], [(2, "action_select_unit")])
        self.assertIsNone(core._dno_ans)
        ad.queue = [menu(112)]
        core.cur = None
        self.assertEqual(heads(core.wait_for_turn(1))[:1], [(3, "action_choose_action")])

    def test_invariant_number_to_decision_is_one_to_one(self):
        # every recorded seat sequence (no refusals in them): 1, 2, 3 ... one decision each
        for seq in rf.load()["sequences"]:
            core = rf.new_core(seq["seat"], seq.get("two_seat", True))
            spy = Spy(core)
            for st in seq["steps"]:
                core.adapter.put(st["decision"], st["view"])
                core.wait_for_turn(1.0)
                spy.note()
            with self.subTest(seq=f"{seq['game']}-{seq['seat']}"):
                self.assertTrue(spy.seen)
                check_injective(self, spy.seen)
                nos = [n for n, _k in spy.seen]
                self.assertEqual(nos, list(range(1, len(nos) + 1)))

        # this round's paths through one Core: only the documented re-ask (205 under 204's number) shares one
        def on(dec, code, value, ad):
            i = dec and dec.get("id")
            if i in (200, 203):
                ad.queue.insert(0, dict(dec))
                return {"delivered": "x", "refused": True, "reason": "no", "events": [], "next": dict(dec)}
            if i == 204:
                return {"delivered": "x", "refused": True, "reason": "no", "events": [], "next": menu(205)}
            return None

        ad = Fake([menu(200)], on)
        core = Core(ad)
        spy = Spy(core)
        core.wait_for_turn(1)
        spy.note()
        core.act(["attack E1"])  # refused, 200 open again; then the bot takes it
        spy.note()
        for q in ([menu(201, ap=1)], [menu(203)], None, [menu(204)], None, [menu(206)]):
            if q is None:
                core.act(["attack E1"])
            else:
                ad.queue = q
                core.cur = None
                core.wait_for_turn(1)
            spy.note()
        keys = [k[0] for _n, k in spy.seen]
        self.assertEqual(keys, [200, 201, 203, 204, 205, 206], spy.seen)
        reasks = frozenset((n, k) for n, k in spy.seen if k[0] == 205)
        check_injective(self, spy.seen, reasks)
        self.assertEqual(dict((k[0], n) for n, k in spy.seen), {200: 1, 201: 2, 203: 3, 204: 4, 205: 4, 206: 5})


class TestM2StaleTextsAreTrue(unittest.TestCase):
    def _stale(self, err):
        def stale(dec, code, value, ad):
            return {"error": err, "next": {"status": "waiting"}}

        ad = Fake([menu(77)], stale)
        core = Core(ad)
        core.wait_for_turn(1)
        return core.act(["end"])

    def test_r3a_ported_nothing_pending(self):
        out = self._stale("stale decision id 77 (current None)")
        self.assertNotIn("a newer decision is pending", out)
        self.assertIn("stale decision #1 (it is no longer pending)", out)
        self.assertNotIn("77", out)

    def test_r3b_ported_the_same_decision_closed(self):
        out = self._stale("stale decision id 77 (current 77)")
        self.assertNotIn("a newer decision is pending", out)
        self.assertIn("stale decision #1 (it is no longer pending)", out)

    def test_an_old_style_text_naming_another_id_says_nothing_untrue(self):
        out = self._stale("stale decision id 77 (current 78)")
        self.assertIn("stale decision #1 (it is no longer the one pending)", out)
        self.assertNotIn("78", out)

    def test_the_adapters_own_cases(self):
        ad = HttpAdapter(seat="player2", log=lambda m: None)
        ad.token, ad.game_id = "t", "g1"
        no_longer = "stale decision id 77 (it is no longer pending)"
        # (b) nothing pending
        self.assertEqual(ad.answer(77, code="1", timeout_s=0)["error"], no_longer)
        # (b) the same decision, closed (an answer to it already on its way / released)
        ad.cur, ad.cur_open = {"id": 77, "gen": 1}, False
        self.assertEqual(ad.answer(77, code="1", timeout_s=0)["error"], no_longer)
        # (b) another decision, but not open either
        ad.cur, ad.cur_open = {"id": 78, "gen": 1}, False
        self.assertEqual(ad.answer(77, code="1", timeout_s=0)["error"], no_longer)
        # (a) a newer decision is pending
        ad.cur, ad.cur_open = {"id": 78, "gen": 1}, True
        self.assertEqual(
            ad.answer(77, code="1", timeout_s=0)["error"], "stale decision id 77 (a newer decision is pending)"
        )

    def test_a_newer_one_pending_is_said_and_numbered(self):
        out = self._stale("stale decision id 77 (a newer decision is pending)")
        self.assertIn("stale decision #1 (a newer decision is pending)", out)

    def test_an_unknown_decision_is_that_decision(self):
        core = Core(Fake([menu(77)]))
        core.wait_for_turn(1)
        self.assertEqual(
            core._shown_ids("stale decision id 55 (it is no longer pending)"),
            "that decision is stale (it is no longer pending)",
        )
        self.assertEqual(
            core._shown_ids("decision 55 changed since you read it (the TTS mod re-sent it): read it again"),
            "that decision changed since you read it (the TTS mod re-sent it): read it again",
        )
        self.assertEqual(
            core._shown_ids("your answer (end) was not confirmed by the game: decision 77 is open again"),
            "your answer (end) was not confirmed by the game: decision #1 is open again",
        )

    def test_the_console_says_a_newer_one_is_pending(self):
        src = (Path(__file__).resolve().parents[1] / "bridge.lua").read_text(encoding="utf-8")
        self.assertIn('" (a newer decision is pending)"', src)
        self.assertNotIn('" (current "', src)


class TestM2TwoSeatPlanDone(unittest.TestCase):
    def test_r4_ported_plan_done_names_the_shown_number(self):
        core = Core(Fake([menu(41), menu(42, ap=1)]), two_seat=True)
        core.wait_for_turn(1)
        out = core.act(["move 1,2"])
        self.assertIn("plan done; DECISION #2 below is yours now", out)
        self.assertNotIn("#42", out)

    def test_folded_plan_done_names_the_shown_number(self):
        # the folded two-seat wait: the act's answer passes the turn, the same call waits on and shows 52
        class Gap(Fake):
            """After the answer the game side is busy for a moment (the opponent plays): one 'waiting' first."""

            gap = 0

            def decision(self, timeout_s=50.0):
                if self.gap > 0:
                    self.gap -= 1
                    return {"status": "waiting", "who": "opponent"}
                return super().decision(timeout_s)

        def on(dec, code, value, ad):
            ad.gap = GAP
            return {"delivered": "end", "events": [], "next": {"status": "waiting", "who": "opponent"}}

        GAP = 0
        ad = Gap([menu(51), menu(52, unit="M2")], on)
        core = Core(ad, two_seat=True)
        core.wait_for_turn(1)
        out = core.act(["end"])
        self.assertIn("WAITED", out)
        self.assertIn("plan done; DECISION #2 below is yours now", out)
        self.assertNotIn("#52", out)


class TestM3SecondStartModGame(unittest.TestCase):
    """session.py start_mod_game builds a new Core: the same game keeps the seat's count; a new game starts at 1."""

    def _carry(self, same):
        from session import carry_numbering

        oa = Fake([dict(menu(300), gen=1)])
        oa.game_id = "g555"
        old = Core(oa)
        old.wait_for_turn(1)
        self.assertEqual(old.shown_no[1], 1)
        na = Fake([dict(menu(301), gen=2)])
        na.game_id = "g555" if same else "g777"
        new = Core(na)
        carry_numbering(old, new)
        return heads(new.wait_for_turn(1))[:1]

    def test_the_same_game_carries_on(self):
        self.assertEqual(self._carry(True), [(2, "action_choose_action")])

    def test_a_new_game_starts_at_1(self):
        self.assertEqual(self._carry(False), [(1, "action_choose_action")])

    def test_the_same_decision_re_sent_keeps_its_number(self):
        from session import carry_numbering

        oa = Fake([dict(menu(300), gen=1)])
        oa.game_id = "g555"
        old = Core(oa)
        old.wait_for_turn(1)
        na = Fake([dict(menu(300), gen=1)])
        na.game_id = "g555"
        new = Core(na)
        carry_numbering(old, new)
        self.assertEqual(heads(new.wait_for_turn(1))[:1], [(1, "action_choose_action")])

    def test_start_mod_game_calls_it(self):
        import session as S

        src = Path(S.__file__).read_text(encoding="utf-8")
        i = src.index("    def start_mod_game(")
        self.assertIn("carry_numbering(old_core, self.core)", src[i : src.index("\n    def ", i + 10)])


if __name__ == "__main__":
    unittest.main()
