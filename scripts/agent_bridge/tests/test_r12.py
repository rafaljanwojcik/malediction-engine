"""Round 12: the opponent's hand-gated windows stay hidden, and a console game is reproducible.

- TestHiddenWindowsCore: the Fake adapter, two seats. An opponent's answer to a hand-gated prompt (a swift window,
  Convoke Fallen, Death's Whisper, ...) never reaches the seat: not as an event line, not as a "window passed" note,
  not as a stop. A plan cut by such a window and declined reads exactly like a plan no window cut; a swift that IS
  cast is public and stops the plan, named by its public line. The window's timeout reads like any other wait.
- TestHiddenWindowsLua: the real console's AB.events (lua/agent_view.lua AB.seat_line): an opponent's line for each
  hand-gated type makes no line, also inside its activation's one-line summary; public lines stay.
- TestDeterministicConsole: the same seed and the same answers give the same game (det=1, the default). Skipped
  unless AGENT_BRIDGE_CONSOLE=1 (two console games).

    python -m unittest scripts.agent_bridge.tests.test_r12
"""

from __future__ import annotations

import os
import re
import sys
import unittest
from pathlib import Path

HERE = Path(__file__).resolve().parents[1]
ROOT = HERE.parents[1]
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(Path(__file__).resolve().parent))
from adapter import ConsoleAdapter  # noqa: E402
from core import HAND_GATED, Core, you_words  # noqa: E402
from test_core import Fake, menu, prompt  # noqa: E402

WAIT_OPP = {"status": "waiting", "who": "opponent"}
CAST = "Blue plays Neutralizing Ward in response to Unstoppable Rush."


def select_unit(i):
    return prompt(i, "action_select_unit", [{"code": "1", "label": "activate M6 (Knight)", "kind": "activate"}])


def hand_over_on(ids):
    def on_answer(dec, code, value, ad):
        if dec and dec.get("id") in ids:
            return {"delivered": f"answer {code or value}", "events": [], "next": dict(WAIT_OPP)}
        return None

    return on_answer


def core_of(ad, seat="player1"):
    c = Core(ad, two_seat=True)
    c.seat = seat
    c.window_wait_s = 0.5
    return c


class TestHiddenWindowsCore(unittest.TestCase):
    def test_the_python_list_is_the_lua_list(self):
        src = (ROOT / "lua" / "agent_view.lua").read_text(encoding="utf-8")
        m = re.search(r"AB\.HAND_GATED = \{(.*?)\n    \}", src, re.S)
        self.assertIsNotNone(m, "AB.HAND_GATED not found in lua/agent_view.lua")
        lua = set(re.findall(r"^\s*([a-z_]+) = true", m.group(1), re.M))
        self.assertEqual(lua, set(HAND_GATED))
        # round 12c: the hard-coded count (9) is gone: core reads the Lua table at start-up, so the Lua side may add
        # types (review9b N3) without a Python edit; test_r12c checks the reader and the fallback constant
        self.assertGreaterEqual(len(lua), 9)

    def test_no_hand_gated_answer_line_reaches_the_seat(self):
        for ty in HAND_GATED:
            for ans in ("decline", "pass", "(a hidden choice)", "keep"):
                line = f"[OPP] {ty} -> {ans}"
                m2 = dict(menu(2, unit="M6"), events=[line])
                ad = Fake([select_unit(1), m2, menu(3, unit="M6", ap=1)], hand_over_on({1}))
                core = core_of(ad)
                core.wait_for_turn(5)
                out = core.act(["activate M6", "move 1,2", "end"])
                self.assertNotIn(ty, out, out)
                self.assertNotIn("window passed", out)
                self.assertNotIn("reacted", out)
                self.assertNotIn("declined", out)
                # the plan went on: the window changed nothing the seat can see
                self.assertEqual([a[0] for a in ad.answers], [1, 2, 3], out)

    def test_a_declined_hidden_window_reads_exactly_like_no_window(self):
        def run(window: bool) -> str:
            m2 = dict(menu(2, unit="M6"), events=["[OPP] swift_reaction -> decline"] if window else [])

            def straight_on(dec, code, value, ad):
                # the same delivery text as hand_over_on, the menu at once (no window)
                if dec and dec.get("id") == 1:
                    return {"delivered": f"answer {code or value}", "events": [], "next": ad.queue[0]}
                return None

            ad = Fake([select_unit(1), m2, menu(3, unit="M6", ap=1)], hand_over_on({1}) if window else straight_on)
            core = core_of(ad)
            core.wait_for_turn(5)
            return core.act(["activate M6", "move 1,2", "end"])

        self.assertEqual(run(True), run(False))

    def test_the_wait_reply_while_the_opponent_is_in_a_hidden_window(self):
        ad = Fake([dict(WAIT_OPP, events=["[OPP] proactive_swift_window -> pass"])])
        core = core_of(ad)
        # amended round 17 (review14b K13(4)): the two-seat wait is the plain STATUS line, no raw JSON
        self.assertEqual(
            core.wait_for_turn(0.5), "STATUS: waiting (the opponent is deciding); call wait_for_turn again (CLI: wait)"
        )
        # the line is not kept for the next reply either
        self.assertFalse(any("proactive_swift_window" in e for e in core.events), core.events)

    def test_a_cast_swift_is_public_and_stops_the_plan(self):
        for cast in (CAST, "[swift] Blue casts Resonant Guard on E8 (Knight)"):
            m2 = dict(menu(2, unit="M6"), events=["[OPP] swift_reaction -> (a hidden choice)", cast])
            ad = Fake([select_unit(1), m2], hand_over_on({1}))
            core = core_of(ad)
            core.wait_for_turn(5)
            out = core.act(["activate M6", "move 1,2", "end"])
            # round 13 (review10a T12(1)): a seat reads the engine's colours as "Blue (enemy)" / "Red (you)"
            self.assertIn(f"the enemy reacted: {you_words(cast, 'player1')}", out)
            self.assertNotIn("swift_reaction ->", out)
            self.assertNotIn("hidden choice", out)
            self.assertEqual([a[0] for a in ad.answers], [1], out)

    def test_the_seats_own_swift_is_not_the_enemys_reaction(self):
        core = core_of(Fake([]), seat="player1")
        core.events = [
            "[swift] Red casts Resonant Guard on M2 (Knight)",
            "Red plays Neutralizing Ward in response to X.",
        ]
        self.assertIsNone(core._opp_verdict(0, 0, []))
        core2 = core_of(Fake([]), seat="player2")
        core2.events = list(core.events)
        self.assertIn("the enemy reacted", core2._opp_verdict(0, 0, []) or "")

    def test_a_public_reaction_still_shows(self):
        # a retaliation offer is no secret (the engagement is on the board): its decline and its answer are told
        m = dict(menu(2, ap=1), events=["[OPP] retaliation_offer -> decline"])
        ad = Fake([menu(1), m, menu(3, ap=0)], hand_over_on({1}))
        core = core_of(ad)
        core.wait_for_turn(5)
        out = core.act(["move 1,2", "attack E1", "end"])
        self.assertIn("window passed", out)
        self.assertIn("retaliation_offer -> decline", out)

    def test_the_windows_timeout_reads_like_any_other_wait(self):
        ad = Fake([menu(1)], hand_over_on({1}))
        core = core_of(ad)
        core.wait_for_turn(5)
        out = core.act(["move 1,2", "attack E1", "end"])
        self.assertIn("the opponent is playing", out)
        self.assertNotIn("reaction", out)
        self.assertNotIn("window", out)


PROBE = r"""
local n0 = #C.log
local rows = {
    { "[OPP] action_select_unit -> activate deployed_x_1 (act=nil)", "player2" },
    { "[OPP] proactive_swift_window -> pass (act=x_1)", "player2" },
    { "[OPP] soul_tethering -> decline (act=x_1)", "player2" },
    { "[OPP] action_choose_action -> end activation (act=x_1)", "player2" },
__ROWS__
    { "[OPP] retaliation_offer -> decline (act=nil)", "player2" },
    { "Blue plays Neutralizing Ward in response to Unstoppable Rush.", nil },
}
for _, r in ipairs(rows) do
    C.log[#C.log + 1] = r[1]
    C.log_seat[#C.log] = r[2]
end
AB.enter_seat("player1")
AB.log_mark = n0
local ev = AB.events()
AB.leave_seat()
p(GAME_REF.json({ events = ev }))
"""


class TestHiddenWindowsLua(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        import tempfile

        cls.ad = ConsoleAdapter(me="both", seed=3, record=False, workdir=tempfile.mkdtemp(prefix="ab_r12_"))
        cls.ad.start()

    @classmethod
    def tearDownClass(cls):
        cls.ad.stop()

    def test_the_opponents_hand_gated_lines_make_no_event(self):
        rows = "\n".join(f'    {{ "[OPP] {ty} -> decline (act=nil)", "player2" }},' for ty in HAND_GATED)
        n = self.ad._send(PROBE.replace("__ROWS__", rows))
        ev = self.ad._parse(self.ad._wait(n, 60) or "", n)["events"]
        text = "\n".join(ev)
        for ty in HAND_GATED:
            self.assertNotIn(ty, text)
        self.assertIn("Neutralizing Ward", text)
        # the opponent's activation line keeps its public steps only (a public answer folded in as "type: label")
        self.assertIn("[OPP] deployed_x_1: end, retaliation_offer: decline", ev)


def play(seed: int, decisions: int, pre: str | None = None, **kw) -> list:
    """One console game against the Normal bot (key `hard`), option 1 at every decision of the seat: the sequence it saw. `pre`: a
    test-only chunk run in the console before the game starts (a machine's speed, simulated)."""
    import tempfile

    ad = ConsoleAdapter(seed=seed, workdir=tempfile.mkdtemp(prefix="ab_r12_det_"), **kw)
    ad.start()
    seen = []
    try:
        if pre:
            n = ad._send(pre + '\np("{\\"ok\\":true}")\n')
            ad._wait(n, 60)
        d = ad.decision(50)
        for _ in range(decisions):
            if d.get("status") != "decision":
                seen.append(("status", d.get("status")))
                break
            seen.append((d.get("type"), d.get("unit"), tuple(str(o.get("label")) for o in d.get("options") or [])))
            r = ad.answer(d["id"], code=(d.get("options") or [{"code": "1"}])[0]["code"])
            d = r.get("next") or {}
            if d.get("status") == "waiting":
                d = ad.decision(50)
    finally:
        ad.stop()
    return seen


class TestConsoleArgs(unittest.TestCase):
    def test_a_console_game_is_deterministic_by_default(self):
        self.assertIn("det=1", ConsoleAdapter(seed=3)._argv())
        self.assertNotIn("det=1", ConsoleAdapter(seed=3, deterministic=False)._argv())


PAIRS_PROBE = r"""
local t = {}
for i = 1, 40 do t["k" .. string.format("%02d", i)] = i end
t[3], t[1], t[2] = "c", "a", "b"
t.k05 = nil
local ks = {}
for k in pairs(t) do
    ks[#ks + 1] = tostring(k)
    if k == "k10" then t.k11 = nil end -- a key removed during the walk is not visited
end
p(GAME_REF.json({ keys = ks, clock = tostring(Bot._clock), det = GAME_REF.deterministic == true }))
"""


class TestDeterministicMechanism(unittest.TestCase):
    """det=1 in the console itself: pairs visits keys sorted (Lua 5.4 seeds its string hash per process, so the raw
    order differs from run to run and two whole games agree by chance only), and the two clocks are off."""

    def test_pairs_is_sorted_and_the_clocks_are_off(self):
        import tempfile

        ad = ConsoleAdapter(seed=3, record=False, workdir=tempfile.mkdtemp(prefix="ab_r12_pairs_"))
        ad.start()
        try:
            n = ad._send(PAIRS_PROBE)
            got = ad._parse(ad._wait(n, 60) or "", n)
        finally:
            ad.stop()
        want = ["1", "2", "3"] + [f"k{i:02d}" for i in range(1, 41) if i not in (5, 11)]
        self.assertEqual(got["keys"], want)
        self.assertEqual(got["clock"], "nil")  # Bot._clock: the terrain search's CPU-millisecond cap is off
        self.assertTrue(got["det"])


@unittest.skipUnless(os.environ.get("AGENT_BRIDGE_CONSOLE") == "1", "console games: set AGENT_BRIDGE_CONSOLE=1")
class TestDeterministicConsole(unittest.TestCase):
    N = int(os.environ.get("AGENT_BRIDGE_DET_N", "900"))

    def same(self, a, b):
        first = next((i for i, (x, y) in enumerate(zip(a, b, strict=False)) if x != y), None)
        self.assertIsNone(first, f"diverged at decision {first}: {a[first] if first is not None else ''}")
        self.assertEqual(len(a), len(b))

    def test_the_same_seed_and_answers_give_the_same_game(self):
        self.same(play(3, self.N), play(3, self.N))

    def test_a_slow_machine_plays_the_same_game(self):
        # the bot's terrain search stops a slice after TERRAIN_SLICE_MS of CPU time: a loaded machine hits it, a
        # free one does not. Simulated by the cap itself (a microsecond: every slice stops after one candidate)
        self.same(play(3, self.N), play(3, self.N, pre="Bot.TERRAIN_SLICE_MS = 0.001"))


if __name__ == "__main__":
    unittest.main()
