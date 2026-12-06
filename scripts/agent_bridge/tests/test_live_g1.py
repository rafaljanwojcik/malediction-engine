"""Live game live_setup_g1 (2026-12-06, Opus on Blue vs Normal): the connector's faults found in it.

Fault 1: a slow or silent TTS mod (frozen by a long capture, or throttled in the background) made an answer that had
been handed to a poll read as "not confirmed ... open again" at the call's deadline, although the game had taken it
(#48 'move 6.5,-1.6', #60 'cast Adrenaline Rush'). A served answer is now lost only when the mod says so: its next poll
names the last answer it received (`got`), and an answer it did not receive is handed to it again.

    python -m unittest scripts/agent_bridge/tests/test_live_g1.py -v
"""

from __future__ import annotations

import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(Path(__file__).resolve().parent))
from test_sd import decision  # noqa: E402
from test_sd3 import Base  # noqa: E402


class TestSilentModIsNotALostAnswer(Base):
    def served(self, timeout_s=0.4):
        self.pair()
        self.post("/decision", decision(i=1))
        self.ad.decision(0.05)
        t, out = self.answer_in_thread(1, code="1", timeout_s=timeout_s)
        self.wait_outbox()
        item = self.post("/poll", {"got": 0})[1]
        self.assertEqual(item["kind"], "answer")
        return t, out, item

    def test_a_mod_silent_past_the_deadline_never_reopens_the_answer(self):
        t, out, _item = self.served()
        t.join(5)  # the mod is frozen: no poll, no ack, no decision until after the call's deadline
        r = out["r"]
        self.assertNotIn("error", r, "a silent mod is not a lost answer")
        self.assertIn("delivered", r)
        self.assertEqual(r["next"], {"status": "waiting"})
        self.assertTrue(any("not confirmed it yet" in s for s in self.ad.notices()))
        self.assertEqual(self.ad.decision(0.05), {"status": "waiting"}, "the answered decision is not open again")
        # the mod wakes up: its ack and the next decision arrive; the next wait brings them
        self.post("/delivered", {"id": 1, "gen": 1, "ok": True, "seq": _item["seq"]})
        self.post("/decision", decision(i=2))
        self.assertEqual(self.ad.decision(0.05)["id"], 2)

    def test_a_late_refusal_reopens_the_decision_and_says_so(self):
        t, out, item = self.served()
        t.join(5)
        self.assertIn("delivered", out["r"])
        self.ad.notices()
        self.post(
            "/delivered", {"id": 1, "gen": 1, "ok": False, "seq": item["seq"], "reason": "not legal now", "refusals": 1}
        )
        d = self.ad.decision(0.05)
        self.assertEqual((d.get("status"), d.get("id")), ("decision", 1), "refused: the same decision is open again")
        self.assertTrue(any("refused by the game: not legal now" in s for s in self.ad.notices()))

    def test_a_poll_that_received_the_answer_gets_no_second_copy(self):
        t, out, item = self.served(timeout_s=0.6)
        self.assertEqual(self.post("/poll", {"got": item["seq"]})[1]["kind"], "idle")
        t.join(5)
        self.assertNotIn("error", out["r"])

    def test_a_mod_without_got_is_never_handed_a_second_copy(self):
        t, out, _item = self.served(timeout_s=0.6)
        self.assertEqual(self.post("/poll", {})[1]["kind"], "idle", "an older mod: nothing says the reply was lost")
        t.join(5)
        self.assertNotIn("error", out["r"])
        self.assertEqual(self.ad.decision(0.05), {"status": "waiting"})


class TestLostPollReply(Base):
    def test_a_poll_naming_an_older_answer_gets_the_answer_again(self):
        self.pair()
        self.post("/decision", decision(i=1))
        self.ad.decision(0.05)
        t, out = self.answer_in_thread(1, code="1", timeout_s=3)
        self.wait_outbox()
        first = self.post("/poll", {"got": 0})[1]
        self.assertEqual(first["kind"], "answer")
        again = self.post("/poll", {"got": 0})[1]  # the first reply was lost: the mod polls again, nothing received
        self.assertEqual((again["kind"], again["seq"], again["code"]), ("answer", first["seq"], "1"))
        self.post("/delivered", {"id": 1, "gen": 1, "ok": True, "seq": first["seq"]})
        self.post("/decision", decision(i=2))
        t.join(5)
        self.assertEqual(out["r"]["next"]["id"], 2)
        self.assertNotIn("error", out["r"])


if __name__ == "__main__":
    unittest.main()


# --- the agent text faults (core.py) ---------------------------------------------------------------------------
from core import Core  # noqa: E402
from test_core import Fake, menu, prompt  # noqa: E402


class TestReachDashLeg(unittest.TestCase):
    """Fault 4b: 'after a move to (-7.9,-2.8) [2.2"]' for a spot 9.5" away: the free (Dash) leg was not said."""

    def test_the_free_leg_is_named(self):
        ad = Fake([menu(1, unit="M6")])
        ad.query_reply["reach"] = {
            "ap": 2,
            "as_if": True,
            "reach": [
                {
                    "id": "E5",
                    "rim": 9.1,
                    "why": "out of range",
                    "after_move": {
                        "x": -7.9,
                        "z": -2.8,
                        "move": 2.2,
                        "attack_type": "melee",
                        "dash": {"x": -5.7, "z": -2.5},
                    },
                },
                {"id": "E6", "rim": 11.9, "why": "out of range", "after_move": {"x": -10.9, "z": -4.6, "move": 5.6}},
            ],
        }
        c = Core(ad)
        c.wait_for_turn(1)
        out = c.reach("M6")
        e5 = next(x for x in out.splitlines() if x.strip().startswith("E5"))
        e6 = next(x for x in out.splitlines() if x.strip().startswith("E6"))
        self.assertIn('after the free move (Dash) to (-5.7,-2.5), then a move to (-7.9,-2.8) [2.2"]', e5)
        self.assertIn('after a move to (-10.9,-4.6) [5.6"]', e6)


class TestMovesLineAfterTheFreeMove(unittest.TestCase):
    """Fault 4c: after Dash's free move the paid-move menu showed one sample and no 'move X,Z' line (said once a
    round, at the free-move menu)."""

    def test_the_moves_line_is_said_again_for_the_paid_moves(self):
        free = [
            {"code": "1", "label": "move", "kind": "move", "x": 1.0, "z": 2.0, "ap": 0},
            {"code": "2", "label": "end activation", "kind": "end", "ap": 0},
        ]
        paid = [
            {"code": "1", "label": "move", "kind": "move", "x": 3.0, "z": 2.0, "ap": 1},
            {"code": "2", "label": "end activation", "kind": "end", "ap": 0},
        ]
        ad = Fake([menu(1, unit="M1", opts=free), menu(2, unit="M1", opts=paid)])
        for d in ad.queue:
            d["round"] = 5
        c = Core(ad)
        first = c.wait_for_turn(1)
        self.assertIn("MOVES: the listed points are samples", first)
        out = c.act(["1"])
        self.assertIn("MOVES: the listed points are samples", out, "the paid moves' menu says it again")
        self.assertIn("'move to reach <enemy>'", out)


class TestEndAllNamesTheAutoActivatedUnit(unittest.TestCase):
    """Fault 4d: 'end all!' ended M8, which the unit choice's only answer had activated, with a bare
    'end all: end activation' line."""

    def test_the_auto_activated_unit_is_named(self):
        only_end = [{"code": "1", "label": "end activation", "kind": "end"}]
        pick = prompt(2, "action_select_unit", [{"code": "1", "label": "activate M8 (Cabra Mauler)", "unit": "M8"}])
        pick["forced"] = True  # the engine's one legal answer: the bridge answers it (Core._routine)
        ad = Fake([menu(1, unit="M6", opts=only_end), pick, menu(3, unit="M8", opts=only_end)])
        for d in ad.queue:
            d["round"] = 7
            d["unit_mine"] = True
        c = Core(ad)
        c.wait_for_turn(1)
        out = c.act(["end all!"])
        self.assertEqual([a[0] for a in ad.answers], [1, 2, 3])
        self.assertIn("end all!: M8 (Cabra Mauler) was activated for you", out)


class TestExposureStopPerLanding(unittest.TestCase):
    """live_setup_g2 R5: 'move to reach E3 melee' stopped on M2's exposure at (-8,3.7); the DIFFERENT next step
    'charge E1' (landing at (-10,0.2), next-round kill 10% -> 83%) was sent as "stopped once this round already". The
    once-a-round rule is for the same landing sent again, not for another one."""

    EXP = (
        "EXPOSURE M2 at ({x},{z}): rest of this round: E8 ranged x2 = 2 attacks, mean 9 dmg on hp 17, together kill "
        "10%; its defeat: the enemy +6"
    )

    def test_another_landing_stops_again_and_the_same_one_does_not(self):
        c = Core(Fake([menu(1, unit="M2")]))
        c.wait_for_turn(1)
        first = self.EXP.format(x="-8", z="3.7")
        other = self.EXP.format(x="-10", z="0.2")
        self.assertEqual(c._stop_texts([{"text": first, "kind": "exposure"}], "M2", False), [first])
        self.assertEqual(c._stop_texts([{"text": first, "kind": "exposure"}], "M2", False), [], "the same landing")
        self.assertEqual(c._stop_texts([{"text": other, "kind": "exposure"}], "M2", False), [other], "another one")
