"""S256 (2026-12-16 reading of games 3, 4, 4b, pilot04): four connector texts.

1. the trigger-order prompt's help names the standing answer that settles it;
2. a decision the built-in bot took is told in the agent's next reply (once);
3. a planned move that leaves a husk's 1" stops before it is sent ('!' sends it);
4. a mastery GAME OVER says when the totals were checked.
Also: a 'move toward' with no route stops the plan and shows the error.

python -m unittest scripts.agent_bridge.tests.test_s256_text
"""

from __future__ import annotations

import json
import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(Path(__file__).resolve().parent))
from core import Core  # noqa: E402
from http_adapter import HttpAdapter  # noqa: E402
from test_core import Fake, menu, prompt  # noqa: E402

TRIG = [
    {"code": "1", "label": "resolve next: Relentless Surge"},
    {"code": "2", "label": "resolve next: Regeneration — Muq'Tovor, Bodybreaker [M1]"},
]
SURGE = [{"code": "1", "label": "discard Hunter's Sense"}, {"code": "2", "label": "decline", "kind": "decline"}]


def core_at(dec, **replies):
    ad = Fake([dec, menu(99)])
    ad.query_reply.update(replies)
    c = Core(ad)
    c.wait_for_turn(1)
    return c, ad


class TestTriggerOrderHint(unittest.TestCase):
    def test_the_help_names_the_standing_answer(self):
        c = Core(Fake([]))
        text = c._decision_text(prompt(1, "concurrent_trigger_order", TRIG))
        self.assertIn("'legacy relentless_surge never' settles it too", text)

    def test_the_hint_is_true_the_order_answers_both_prompts(self):
        c = Core(Fake([]))
        c.orders.set("legacy relentless_surge never")
        got = c._auto_rule(prompt(1, "concurrent_trigger_order", TRIG))
        self.assertEqual(got[0], "2", "Regeneration first")
        surge = dict(prompt(2, "relentless_surge", SURGE), unit="M1")
        self.assertTrue(c._answers(surge), "then the Surge is declined by the same order")


class TestBotTookTheDecision(unittest.TestCase):
    H = {"Content-Type": "application/json", "Authorization": "Bearer tok", "Host": "127.0.0.1:8766"}

    def setUp(self):
        self.ad = HttpAdapter(poll_hold_s=0.05, query_timeout_s=0.3, log=lambda _l: None)
        self.ad.token = "tok"
        self.call("/hello", {"game_id": "g123456", "seat": "player2", "protocol": 1, "serial": 1})
        self.ad.notices()

    def call(self, route, body):
        return self.ad.handle(route, self.H, json.dumps(body).encode())

    def bot(self, did=283, gen=1, **extra):
        body = {"game_id": "g123456", "id": did, "gen": gen, "reason": "the capture stopped", **extra}
        return self.call("/decided_by_bot", body)

    def test_the_next_reply_carries_one_note(self):
        self.call(
            "/decision",
            {
                "game_id": "g123456",
                "status": "decision",
                "id": 283,
                "gen": 1,
                "type": "swift_reaction",
                "options": [{"code": "1"}],
            },
        )
        self.bot()
        notes = self.ad.notices()
        self.assertEqual(
            [n for n in notes if "built-in bot" in n],
            [
                "the built-in bot took a decision of your seat (swift_reaction: the capture stopped); "
                "what it did is in EVENTS"
            ],
        )
        self.bot()  # the same decision told again by the mod: no second note
        self.assertFalse([n for n in self.ad.notices() if "built-in bot" in n])

    def test_an_unknown_type_is_left_out(self):
        self.bot(did=7)
        self.assertIn(
            "the built-in bot took a decision of your seat (the capture stopped); what it did is in EVENTS",
            self.ad.notices(),
        )

    def test_the_answer_error_replaces_the_note(self):
        self.call(
            "/decision", {"game_id": "g123456", "status": "decision", "id": 9, "gen": 1, "options": [{"code": "1"}]}
        )
        with self.ad.cv:
            self.ad._decision_locked()
        self.bot(did=9)
        r = self.ad.answer(9, code="1", timeout_s=0.1)
        self.assertTrue(r.get("bot_decided"), r)
        self.assertFalse([n for n in self.ad.notices() if "built-in bot" in n], "told once, by the error")

    def test_a_paused_seat_gets_only_the_pause_note(self):
        self.bot(did=8, mirror_off=True, paused=True)
        self.assertFalse([n for n in self.ad.notices() if "took a decision of your seat" in n])

    def test_a_refused_ack_drops_the_note_too(self):
        # the answer was sent; the mod refused it because its bot had taken the decision: told once, by the error
        self.call(
            "/decision", {"game_id": "g123456", "status": "decision", "id": 9, "gen": 1, "options": [{"code": "1"}]}
        )
        with self.ad.cv:
            self.ad._decision_locked()
        self.bot(did=9)
        ans = {"item": {}, "seq": 1, "served": True, "ack": False, "reason": "x", "lost": False, "caller": True}
        with self.ad.cv:
            r = self.ad._await_answer(ans, 9, "label", self.ad.posts, 0.0)
        self.assertTrue(r.get("bot_decided"), r)
        self.assertFalse([n for n in self.ad.notices() if "built-in bot" in n], "told once, by the error")

    def test_a_read_note_is_forgotten_and_an_equal_newer_one_stays(self):
        self.bot(did=7)
        self.assertTrue([n for n in self.ad.notices() if "built-in bot" in n])
        self.assertEqual(self.ad.bot_notes, {}, "read notes are not kept all game")
        self.bot(did=8)  # the same text, a newer decision
        with self.ad.cv:
            self.ad._drop_bot_note(7)  # an answer to the older one, already told
        self.assertEqual(len([n for n in self.ad.notices() if "built-in bot" in n]), 1)

    def test_two_unread_equal_notes_lose_only_the_answered_one(self):
        self.bot(did=7)
        self.bot(did=8)
        with self.ad.cv:
            self.ad._drop_bot_note(8)
            self.assertEqual(list(self.ad.bot_notes), [(self.ad.link_epoch, 7, 1)])
            left = [n for n in self.ad.notes if "built-in bot" in n]
            self.assertEqual(len(left), 1)
            self.assertIs(left[0], self.ad.bot_notes[(self.ad.link_epoch, 7, 1)], "decision 7's own note stays")


class TestHuskLeaveStop(unittest.TestCase):
    WARN = 'M1 leaves husk_6\'s 1" (0.5" -> 2.3"): it no longer denies or claims it from there'

    def test_a_move_toward_that_leaves_a_husk_stops_first(self):
        c, ad = core_at(menu(1), toward={"x": 1.0, "z": 2.0, "moved": 4.0, "warning": self.WARN})
        out = c.act(["move toward E1"])
        self.assertIn("STOPPED at step 1", out)
        self.assertIn("leaves husk_6's 1\"", out)
        self.assertIn("end the step with '!' to send it as written", out)
        self.assertEqual(ad.answers, [])

    def test_a_move_to_reach_stops_too(self):
        c, ad = core_at(menu(1), reach_point={"x": 1.0, "z": 2.0, "moved": 4.0, "warning": self.WARN})
        out = c.act(["move to reach E1"])
        self.assertIn("leaves husk_6's 1\"", out)
        self.assertEqual(ad.answers, [])

    def test_bang_sends_it_with_the_warning(self):
        c, ad = core_at(menu(1), toward={"x": 1.0, "z": 2.0, "moved": 4.0, "warning": self.WARN})
        out = c.act(["move toward E1!"])
        self.assertEqual(ad.answers[0][2], {"action": "move", "destination": [1.0, 1.1, 2.0]})
        self.assertIn("WARNING: M1 leaves husk_6's 1\"", out)

    def test_a_denier_stop_naming_husk_12_does_not_cover_husk_1(self):
        q = {"warning": self.WARN.replace("husk_6", "husk_1"), "denier_stop": "M1 is husk_12's last denier"}
        self.assertEqual(len(Core._husk_leave(q)), 1)
        q["denier_stop"] = {"text": "M1 is husk_1's last denier"}
        self.assertEqual(Core._husk_leave(q), [])

    def test_a_typed_move_stops_too(self):
        c, ad = core_at(menu(1), check_move={"valid": True, "warning": self.WARN})
        out = c.act(["move 1,2"])
        self.assertIn("STOPPED at step 1", out)
        self.assertIn("leaves husk_6's 1\"", out)
        self.assertEqual(ad.answers, [])
        out = c.act(["move 1,2!"])
        self.assertEqual(len(ad.answers), 1, "sent as written")
        self.assertIn("WARNING: M1 leaves husk_6's 1\"", out)

    def test_a_typed_shift_stops_too(self):
        c, ad = core_at(menu(1), check_move={"valid": True, "warning": self.WARN})
        out = c.act(["shift 1,2"])
        self.assertIn("leaves husk_6's 1\"", out)
        self.assertEqual(ad.answers, [])

    def test_other_warnings_do_not_stop(self):
        w = 'M1 ends within 3" of your Death Throes M2: 2 to it if M2 is defeated (hp 5)'
        c, ad = core_at(menu(1), toward={"x": 1.0, "z": 2.0, "moved": 4.0, "warning": w})
        c.act(["move toward E1"])
        self.assertEqual(len(ad.answers), 1)


class TestNoRoute(unittest.TestCase):
    def test_no_route_stops_the_plan_with_the_error(self):
        c, ad = core_at(menu(1), toward={"no_closer": True, "error": "no route reaches it from here"})
        out = c.act(["move toward E1", "end"])
        self.assertIn("STOPPED at step 1", out)
        self.assertIn("no route reaches it from here", out)
        self.assertEqual(ad.answers, [])

    def test_an_error_alone_stops_too(self):
        c, ad = core_at(menu(1), toward={"error": "no route reaches it from here"})
        out = c.act(["move toward E1", "end"])
        self.assertIn("no route reaches it from here", out)
        self.assertEqual(ad.answers, [])


class TestMasteryGameOver(unittest.TestCase):
    def test_mastery_says_when_it_was_checked(self):
        c = Core(Fake([]))
        c.seat = "player2"
        over = {"status": "over", "winner": "player1", "reason": "mastery", "round": 6, "mastery": "41-30"}
        text = c._decision_text(over)
        self.assertIn("GAME OVER: YOU LOST (winner player1, mastery, round 6", text)
        self.assertIn("the totals were checked at the end of round 6's End Phase", text)

    def test_other_reasons_unchanged(self):
        c = Core(Fake([]))
        over = {"status": "over", "winner": "draw", "reason": "empty_deck", "round": 13, "mastery": None}
        self.assertNotIn("End Phase", c._decision_text(over))


if __name__ == "__main__":
    unittest.main()
