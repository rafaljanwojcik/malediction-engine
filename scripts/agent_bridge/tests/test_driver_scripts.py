"""The live drivers walk the Decks screen: the release smoke test and the terrain-fixture capture.

    python -m unittest scripts.agent_bridge.tests.test_driver_scripts

Confirm Seekers opens the Decks screen (lua/decks_ui.lua), and nothing unpacks until its decks are confirmed. Both
drivers confirm them (onConfirmDecks) and stop with a clear message when the screen keeps waiting, instead of timing
out ten minutes later (workshop_release.py) or recording a fixture with empty trays (capture_terrain_fixture.py).
spec/s354_driver_sequences_spec.lua runs the same Lua strings against the engine.
"""

from __future__ import annotations

import sys
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[3]
sys.path.insert(0, str(ROOT / "scripts"))
import capture_terrain_fixture as ctf  # noqa: E402
import workshop_release as wr  # noqa: E402


class FakeLua:
    """Answers each Lua string from a script: step strings get `steps[code]`, state polls take `states` in order
    (the last one repeats)."""

    def __init__(self, states, steps=None, poll=None):
        self.states = list(states)
        self.steps = steps or {}
        self.poll = poll
        self.calls = []
        self.polls = 0

    def __call__(self, code, *_a, **_k):
        self.calls.append(code)
        if code == self.poll:
            self.polls += 1
            return self.states.pop(0) if len(self.states) > 1 else self.states[0]
        return self.steps.get(code, "ok")


class TestSmokeSteps(unittest.TestCase):
    def test_the_decks_step_follows_the_seat_change(self):
        labels = [s[0] for s in wr.SMOKE_STEPS]
        self.assertEqual(["mode", "seekers", "bots", "decks"], labels)
        self.assertIn("onConfirmDecks()", dict((s[0], s[1]) for s in wr.SMOKE_STEPS)["decks"])

    def test_a_decks_step_that_did_not_confirm_fails_at_once(self):
        lua = FakeLua(["x"], steps={wr.SMOKE_DECKS_LUA: "choose"})
        with self.assertRaises(wr.Fail) as e:
            wr.run_smoke_steps(lua, lambda _s: None)
        self.assertIn("Decks screen", str(e.exception))

    def test_a_confirmed_decks_step_passes(self):
        for stage in ("loading", "start"):
            sleeps = []
            wr.run_smoke_steps(FakeLua(["x"], steps={wr.SMOKE_DECKS_LUA: stage}), sleeps.append)
            self.assertEqual([12, 6, 2, 2], sleeps)


class TestSmokePoll(unittest.TestCase):
    def test_a_game_stuck_on_the_decks_screen_fails_within_a_minute(self):
        lua = FakeLua(["nil|setup|1|choose"], poll=wr.SMOKE_STATE)
        sleeps = []
        with self.assertRaises(wr.Fail) as e:
            wr.poll_smoke(lua, sleeps.append)
        self.assertIn("Decks screen", str(e.exception))
        self.assertLessEqual(lua.polls, 8)
        self.assertLessEqual(sum(sleeps), 64)

    def test_a_moving_game_is_polled_until_round_2(self):
        states = ["nil|setup|1|loading", "setup_ready|setup|1|start", "nil|deploy|1|nil", "nil|action|2|nil"]
        lua = FakeLua(states, poll=wr.SMOKE_STATE)
        self.assertEqual("nil|action|2|nil", wr.poll_smoke(lua, lambda _s: None))
        self.assertEqual(4, lua.polls)

    def test_choose_polls_must_be_in_a_row(self):
        states = ["nil|setup|1|choose"] * 7 + ["nil|setup|1|loading"] + ["nil|setup|1|choose"] * 7 + ["x|a|2|nil"]
        lua = FakeLua(states, poll=wr.SMOKE_STATE)
        self.assertEqual("x|a|2|nil", wr.poll_smoke(lua, lambda _s: None))

    def test_the_state_reads_four_fields(self):
        self.assertEqual(
            {"pending": "setup_ready", "phase": "setup", "round": "1", "decks": "start"},
            wr.parse_smoke_state("setup_ready|setup|1|start"),
        )
        self.assertTrue(wr.reached_round_2("nil|action|2|nil"))
        self.assertFalse(wr.reached_round_2("nil|action|1|nil"))
        self.assertFalse(wr.reached_round_2("nil|action|nil|2"))


class TestTerrainCapture(unittest.TestCase):
    def test_the_seeker_step_names_the_pair(self):
        code = ctf.seekers_lua("vorendal", "jonru")
        self.assertIn("onSeekerRed_vorendal()", code)
        self.assertIn("onSeekerBlue_jonru()", code)
        self.assertIn("onConfirmSeekers()", code)
        self.assertNotIn("@", code)
        self.assertIn("onConfirmDecks()", ctf.DECKS_LUA)

    def test_setup_ready_ends_the_wait(self):
        ex = FakeLua(["nil|0|loading", "nil|4|loading", "setup_ready|10|start"], poll=ctf.POLL_LUA)
        self.assertEqual("setup_ready|10|start", ctf.wait_setup_ready(ex, lambda _s: None))
        self.assertEqual(3, ex.polls)

    def test_a_waiting_decks_screen_stops_the_capture(self):
        ex = FakeLua(["nil|0|choose"], poll=ctf.POLL_LUA)
        with self.assertRaises(RuntimeError) as e:
            ctf.wait_setup_ready(ex, lambda _s: None)
        self.assertIn("Decks screen", str(e.exception))
        self.assertLessEqual(ex.polls, 5)

    def test_no_setup_ready_stops_the_capture(self):
        ex = FakeLua(["nil|0|loading"], poll=ctf.POLL_LUA)
        with self.assertRaises(RuntimeError) as e:
            ctf.wait_setup_ready(ex, lambda _s: None, polls=6)
        self.assertIn("setup_ready did not come", str(e.exception))
        self.assertEqual(6, ex.polls)

    def test_an_empty_kept_tray_is_refused(self):
        recs = [{"seat": "player1", "key": 1}, {"seat": "player1", "key": 2}]
        ctf.check_pieces("sigrith", "auric", recs, ("player1",))
        with self.assertRaises(RuntimeError) as e:
            ctf.check_pieces("sigrith", "auric", recs, ("player1", "player2"))
        self.assertIn("player2 (auric)", str(e.exception))
        with self.assertRaises(RuntimeError):
            ctf.check_pieces("sigrith", "auric", [], ("player1",))


if __name__ == "__main__":
    unittest.main()
