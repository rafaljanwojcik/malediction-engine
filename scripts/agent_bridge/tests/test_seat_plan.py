"""Per-seat game plan and lessons switches in a two-agent game (docs/dev/agent_game_plan.md, "Per-seat switches"):
`serve --two-seats --game-plan-seat {p1,p2,both,none} --lessons-seat {p1,p2,both,none}`. The seat without the plan
reads what a host without the switches gives; the record says which seat had what; a mirror's lessons key.

    python -m unittest scripts.agent_bridge.tests.test_seat_plan
"""

from __future__ import annotations

import contextlib
import io
import json
import os
import shutil
import sys
import tempfile
import threading
import unittest
from pathlib import Path
from unittest import mock

HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(Path(__file__).resolve().parent))
import cli  # noqa: E402
import core as C  # noqa: E402
import game_plan as G  # noqa: E402
import two_seats as T  # noqa: E402
from core import Core  # noqa: E402
from session import Session  # noqa: E402
from test_core import Fake  # noqa: E402
from test_game_plan import ENV, clean_env, deck30  # noqa: E402

LUA = shutil.which("lua")
OFF = {"game_plan": False, "lessons": False}
PLAN = {"game_plan": True, "lessons": False}
BOTH = {"game_plan": True, "lessons": True}
HDR = {"Content-Type": "application/json", "Host": "127.0.0.1:8765"}
TOKENS = {"player1": "tok1", "player2": "tok2"}


def req(fn: str, seat: str, args=None):
    h = dict(HDR, Authorization=f"Bearer {TOKENS[seat]}")
    return h, json.dumps({"fn": fn, "args": args or {}}).encode()


class EnvCase(unittest.TestCase):
    def setUp(self):
        self._env = mock.patch.dict(os.environ, {})
        self._env.start()
        clean_env()

    def tearDown(self):
        self._env.stop()


class TestSeatSwitches(EnvCase):
    """two_seats.seat_switches: the options as the host reads them."""

    def test_no_option_is_the_host_wide_switch(self):
        for gp in (False, True):
            for le in (False, True):
                self.assertIsNone(T.seat_switches(True, gp, le, None, None))
                self.assertIsNone(T.seat_switches(False, gp, le, None, None))

    def test_one_seat_or_both_or_none(self):
        self.assertEqual(T.seat_switches(True, False, False, "p1"), {"player1": PLAN, "player2": OFF})
        self.assertEqual(T.seat_switches(True, False, False, "p2"), {"player1": OFF, "player2": PLAN})
        self.assertEqual(T.seat_switches(True, False, False, "both"), {"player1": PLAN, "player2": PLAN})
        self.assertEqual(T.seat_switches(True, True, True, "none"), {"player1": OFF, "player2": OFF})

    def test_the_defaults(self):
        # --game-plan-seat defaults to both with --game-plan, else none
        self.assertEqual(T.seat_switches(True, True, False, None, "p2"), {"player1": PLAN, "player2": BOTH})
        with self.assertRaises(ValueError):
            T.seat_switches(True, False, False, None, "p2")
        # --lessons-seat defaults to the plan's seats with --lessons, else none
        self.assertEqual(T.seat_switches(True, True, True, "p2"), {"player1": OFF, "player2": BOTH})
        self.assertEqual(T.seat_switches(True, True, False, "p2"), {"player1": OFF, "player2": PLAN})
        self.assertEqual(T.seat_switches(True, False, False, "p1", "p1"), {"player1": BOTH, "player2": OFF})
        self.assertEqual(T.seat_switches(True, False, False, "both", "p1"), {"player1": BOTH, "player2": PLAN})

    def test_lessons_on_a_seat_without_the_plan_are_refused(self):
        with self.assertRaises(ValueError) as e:
            T.seat_switches(True, False, False, "p1", "p2")
        self.assertEqual(
            str(e.exception),
            "--lessons-seat p2: player2 has no game plan (--game-plan-seat p1); lessons go only to a seat with the "
            "game plan",
        )
        with self.assertRaisesRegex(ValueError, "player1 and player2 have no game plan"):
            T.seat_switches(True, False, False, "none", "both")
        with self.assertRaisesRegex(ValueError, "player2 has no game plan"):
            T.seat_switches(True, False, False, "p1", "both")

    def test_only_two_seats_and_known_words(self):
        with self.assertRaisesRegex(ValueError, "for a two-agent game: add --two-seats"):
            T.seat_switches(False, True, False, "p1")
        with self.assertRaisesRegex(ValueError, "for a two-agent game"):
            T.seat_switches(False, False, False, None, "none")
        with self.assertRaisesRegex(ValueError, "takes one of p1, p2, both, none"):
            T.seat_switches(True, False, False, "player1")

    def test_the_host_line(self):
        self.assertEqual(
            T.switches_line({"player1": BOTH, "player2": OFF}),
            "seat switches: player1 game plan + lessons, player2 none",
        )
        self.assertEqual(
            T.switches_line({"player1": OFF, "player2": PLAN}), "seat switches: player1 none, player2 game plan"
        )


class TestServeArguments(EnvCase):
    """cli.py serve: the options parse, refuse with a plain line, and leave the default host as it was."""

    def serve(self, *extra, tmp):
        argv = ["--token-file", str(Path(tmp) / "tok"), "serve", *extra]
        said = io.TextIOWrapper(io.BytesIO(), encoding="utf-8")
        # no game and no listener ever: a single-seat host (an option accepted without --two-seats) stops too
        with (
            mock.patch.object(cli, "two_seat_sessions", side_effect=RuntimeError("no game")),
            mock.patch.object(cli, "Session", side_effect=RuntimeError("a single-seat host")),
            mock.patch.object(cli, "make_httpd", side_effect=RuntimeError("no listener")),
            contextlib.redirect_stdout(said),
        ):
            cli.main(argv)

    def test_errors_are_plain_lines(self):
        with tempfile.TemporaryDirectory() as tmp:
            for extra, said in (
                (
                    ("--game-plan-seat", "p1"),
                    "--game-plan-seat and --lessons-seat are for a two-agent game: add --two-seats",
                ),
                (
                    ("--two-seats", "--game-plan-seat", "p1", "--lessons-seat", "p2"),
                    "--lessons-seat p2: player2 has no game plan (--game-plan-seat p1); lessons go only to a seat with "
                    "the game plan",
                ),
            ):
                with self.assertRaises(SystemExit) as e:
                    self.serve(*extra, tmp=tmp)
                self.assertEqual(str(e.exception.code), said)
            err = io.StringIO()
            with contextlib.redirect_stderr(err), self.assertRaises(SystemExit) as e:
                self.serve("--two-seats", "--game-plan-seat", "p3", tmp=tmp)
            self.assertEqual(e.exception.code, 2)
            self.assertIn("invalid choice: 'p3'", err.getvalue())

    def test_me_both_counts_as_two_seats(self):
        """`--me both` is a two-agent game as `--two-seats` is: the per-seat options are accepted and the two-seat game
        is started (here the stub refuses it), never the plain error."""
        with tempfile.TemporaryDirectory() as tmp:
            for extra in (("--me", "both", "--game-plan-seat", "p1"), ("--me", "both", "--lessons-seat", "none")):
                with self.assertRaisesRegex(RuntimeError, "^no game$"):
                    self.serve(*extra, tmp=tmp)
            self.assertNotIn("AGENT_BRIDGE_GAME_PLAN", os.environ)

    def test_hidden_from_the_help(self):
        out = io.StringIO()
        with contextlib.redirect_stdout(out), self.assertRaises(SystemExit):
            cli.main(["serve", "--help"])
        for opt in ("--game-plan-seat", "--lessons-seat", "game-plan", "lessons"):
            self.assertNotIn(opt, out.getvalue())

    def test_per_seat_leaves_the_host_variables_off(self):
        """With a per-seat option the host-wide variables are left off (popped even when set outside), so nothing that
        reads them turns the plan on for the seat without it; without one, --game-plan sets them as before."""
        with tempfile.TemporaryDirectory() as tmp:
            os.environ["AGENT_BRIDGE_GAME_PLAN"] = "1"
            os.environ["AGENT_BRIDGE_LESSONS"] = "1"
            with self.assertRaises(RuntimeError):
                self.serve("--two-seats", "--game-plan", "--lessons", "--game-plan-seat", "p1", tmp=tmp)
            self.assertNotIn("AGENT_BRIDGE_GAME_PLAN", os.environ)
            self.assertNotIn("AGENT_BRIDGE_LESSONS", os.environ)
            clean_env()
            with self.assertRaises(RuntimeError):
                self.serve("--two-seats", "--game-plan", "--lessons", tmp=tmp)
            self.assertEqual((C.game_plan_on(), C.lessons_on()), (True, True))


class TestCheckRequest(EnvCase):
    """cli.check_request with the host's per-seat switches."""

    def test_the_seat_without_the_plan_is_refused_as_a_host_without_it(self):
        sw = {"player1": BOTH, "player2": OFF}
        for fn in ("plan", "lessons"):
            off_host = cli.check_request(*req(fn, "player2"), TOKENS)
            self.assertEqual(off_host[:2], (400, f"unknown function {fn!r}"))
            self.assertEqual(cli.check_request(*req(fn, "player2"), TOKENS, sw), off_host, fn)
            self.assertEqual(cli.check_request(*req(fn, "player1"), TOKENS, sw)[0], 200, fn)

    def test_the_seat_switch_wins_over_the_variable(self):
        os.environ["AGENT_BRIDGE_GAME_PLAN"] = "1"
        os.environ["AGENT_BRIDGE_LESSONS"] = "1"
        sw = {"player1": PLAN, "player2": OFF}
        self.assertEqual(cli.check_request(*req("plan", "player2"), TOKENS, sw)[0], 400)
        self.assertEqual(cli.check_request(*req("lessons", "player1"), TOKENS, sw)[0], 400, "plan without lessons")
        self.assertEqual(cli.check_request(*req("plan", "player1"), TOKENS, sw)[0], 200)
        # no per-seat switches: the variables, as before
        self.assertEqual(cli.check_request(*req("lessons", "player2"), TOKENS)[0], 200)
        clean_env()
        self.assertEqual(cli.check_request(*req("plan", "player1"), TOKENS)[0], 400)

    def test_other_functions_unchanged(self):
        sw = {"player1": OFF, "player2": OFF}
        for fn in ("wait_for_turn", "summary", "handbook", "state"):
            self.assertEqual(
                cli.check_request(*req(fn, "player2"), TOKENS, sw), cli.check_request(*req(fn, "player2"), TOKENS)
            )


class TestCoreAndHandbook(EnvCase):
    def test_set_seat_switches(self):
        os.environ["AGENT_BRIDGE_GAME_PLAN"] = "1"
        c = Core(Fake([]))
        self.assertIsInstance(c.plan, G.PlanBook)
        c.set_seat_switches(False, False)
        self.assertEqual((c.plan_switch, c.lessons_switch, c.plan, c.seat_switched), (False, False, None, True))
        clean_env()
        c2 = Core(Fake([]))
        c2.set_seat_switches(True, True)
        self.assertIsInstance(c2.plan, G.PlanBook)
        old = c2.plan
        c2._new_game()  # a new game keeps the seat's switches, with a new plan
        self.assertEqual((c2.plan_switch, c2.lessons_switch, c2.seat_switched), (True, True, True))
        self.assertIsInstance(c2.plan, G.PlanBook)
        self.assertIsNot(c2.plan, old)
        self.assertEqual(c2.summary()["lessons"], {"read": 0, "written": 0, "refused": 0, "consolidated": 0})

    def test_the_no_plan_seat_summary_has_no_plan_keys(self):
        os.environ["AGENT_BRIDGE_GAME_PLAN"] = "1"
        os.environ["AGENT_BRIDGE_LESSONS"] = "1"
        c = Core(Fake([]))
        c.set_seat_switches(False, False)
        clean_env()
        self.assertEqual(set(c.summary()), set(Core(Fake([])).summary()))

    def handbook(self, core) -> str:
        s = Session(seat="player1")
        s.core = core
        s.cfg = {"my_seeker": "griza"}
        return s.call("handbook", {})

    def test_the_session_handbook_is_the_seats(self):
        off = C.handbook_text("griza")
        os.environ["AGENT_BRIDGE_GAME_PLAN"] = "1"
        plan_on = C.handbook_text("griza")
        os.environ["AGENT_BRIDGE_LESSONS"] = "1"
        both_on = C.handbook_text("griza")
        self.assertNotEqual(off, plan_on)
        c = Core(Fake([]))
        c.set_seat_switches(False, False)
        self.assertEqual(self.handbook(c), off, "variables on, the seat off: the plain handbook")
        self.assertEqual(c.handbook("griza"), off)
        clean_env()
        c = Core(Fake([]))
        c.set_seat_switches(True, False)
        self.assertEqual(self.handbook(c), plan_on, "variables off, the seat on: the plan's section")
        c.set_seat_switches(True, True)
        self.assertEqual(self.handbook(c), both_on)
        self.assertEqual(self.handbook(Core(Fake([]))), off, "no seat switches: the variables, as before")
        self.assertEqual(C.seat_handbook_kw(Core(Fake([]))), {})
        self.assertEqual(C.seat_handbook_kw(None), {})


class Host:
    """`cli.py serve --two-seats ...` in a thread on a free port, its two seats called as a pilot calls them."""

    def __init__(self, tmp: str, *extra: str, seekers=("griza", "polinore"), seed: int = 1, name: str = "h"):
        self.base = Path(tmp) / name
        self.base.mkdir(parents=True)
        self.tok = self.base / "tok"
        self.workdir = self.base / "game"
        self.argv = [
            "--port",
            "0",
            "--token-file",
            str(self.tok),
            "serve",
            "--two-seats",
            "--p1-seeker",
            seekers[0],
            "--p2-seeker",
            seekers[1],
            "--seed",
            str(seed),
            "--workdir",
            str(self.workdir),
            # the core's own waits capped at 1 s (session._bound_core: the bound less 15 s), so an act does not wait
            # out the other seat's turn; the same in every host compared
            "--call-s",
            "16",
            *extra,
        ]
        self.httpd = None
        self.ready = threading.Event()
        self.out = io.TextIOWrapper(io.BytesIO(), encoding="utf-8")
        self.rc = None
        self.exc = None
        real = cli.make_httpd

        def grab(port, handler):
            h = real(port, handler)
            self.httpd = h
            self.ready.set()
            return h

        self._p = mock.patch.object(cli, "make_httpd", side_effect=grab)
        self._p.start()
        self.t = threading.Thread(target=self._run, daemon=True)
        self.t.start()
        if not self.ready.wait(120) or self.httpd is None:
            self._p.stop()
            raise RuntimeError(f"the host did not start: {self.exc!r}")
        self.port = self.httpd.server_address[1]

    def _run(self):
        try:
            with contextlib.redirect_stdout(self.out):
                self.rc = cli.main(self.argv)
        except BaseException as e:
            self.exc = e
            self.ready.set()

    def call(self, seat: str, fn: str, a: dict | None = None) -> str:
        return cli.call(self.port, fn, a or {}, cli.seat_token_file(self.tok, seat))

    def close(self):
        # both seats stopped: the host shuts down by itself (serve never closes its socket, so a call after the
        # shutdown would wait for the client's timeout: only a host still serving is told to stop)
        self.t.join(5)
        if self.t.is_alive():
            for seat in ("player1", "player2"):
                with contextlib.suppress(Exception):
                    self.call(seat, "stop")
            self.t.join(60)
        self._p.stop()
        if self.httpd is not None:
            with contextlib.suppress(Exception):
                self.httpd.server_close()

    def printed(self) -> str:
        self.out.flush()
        self.out.seek(0)
        return self.out.read()

    def trail(self, seat: str) -> list:
        p = self.workdir / f"agent_trail_{seat}.jsonl"
        return [json.loads(ln) for ln in p.read_text(encoding="utf-8").splitlines()] if p.exists() else []


TIMING = ("deciding_s", "waiting_s")


def untimed(summary_text: str) -> dict:
    """A summary reply without its clock readings (they differ between any two runs)."""
    head, _, body = summary_text.partition("{")
    d = json.loads("{" + body)
    return {"head": head, **{k: v for k, v in d.items() if k not in TIMING}}


@unittest.skipUnless(LUA, "SKIPPED: no `lua` on PATH, the real two-seat games did not run")
class TestTwoHosts(unittest.TestCase):
    """Two real hosts on the same seed, one with the plan on player1 only and one without the switches: player2 reads
    the same bytes in both, while player1 has the plan. The record says which seat had what."""

    @classmethod
    def setUpClass(cls):
        cls._env = mock.patch.dict(os.environ, {})
        cls._env.start()
        clean_env()
        cls.tmp = tempfile.mkdtemp(prefix="seatplan_")
        cls.lessons = Path(cls.tmp) / "lessons.json"
        cls.got = {}
        for name, extra in (
            ("off", ()),
            ("p1", ("--game-plan-seat", "p1", "--lessons-seat", "p1", "--lessons-file", str(cls.lessons))),
        ):
            clean_env()
            h = Host(cls.tmp, *extra, name=name)
            try:
                cls.got[name] = cls.drive(h)
            finally:
                h.close()
            cls.got[name]["printed"] = h.printed()
            cls.got[name]["trail1"] = h.trail("player1")
            cls.got[name]["trail2"] = h.trail("player2")
            cls.got[name]["files"] = {
                s: json.loads((h.workdir / f"summary_{s}.json").read_text(encoding="utf-8"))
                for s in ("player1", "player2")
            }
            cls.got[name]["env"] = {k: os.environ.get(k) for k in ENV}

    @classmethod
    def tearDownClass(cls):
        cls._env.stop()
        shutil.rmtree(cls.tmp, ignore_errors=True)

    @staticmethod
    def drive(h: Host) -> dict:
        r: dict = {"p2": []}
        p2 = r["p2"]
        p2.append(h.call("player2", "handbook"))
        p2.append(h.call("player2", "plan", {"args": ""}))
        p2.append(h.call("player2", "plan", {"args": "material"}))
        p2.append(h.call("player2", "lessons", {"args": ""}))
        # before the first decision: a plain line, never the game side's Lua error (lua/agent_view.lua AB.query)
        p2.append(h.call("player2", "threats", {"args": "deck"}))
        r["p1_wait"] = h.call("player1", "wait_for_turn", {"timeout_s": 30})
        r["p1_material"] = h.call("player1", "plan", {"args": "material mine"})
        r["p1_handbook"] = h.call("player1", "handbook")
        r["p1_act"] = h.call("player1", "act", {"plan": ["1!"]})
        p2.append(h.call("player2", "wait_for_turn", {"timeout_s": 30}))
        p2.append(h.call("player2", "state", {"detail": "brief"}))
        p2.append(h.call("player2", "plan", {"args": "write plan Win on relics."}))
        r["p2_summary"] = untimed(h.call("player2", "summary"))
        r["p2_stop"] = untimed(h.call("player2", "stop"))
        r["p1_stop"] = h.call("player1", "stop")
        return r

    def test_player2_reads_the_same_bytes(self):
        off, on = self.got["off"], self.got["p1"]
        self.assertEqual(len(on["p2"]), 8)
        for i, (a, b) in enumerate(zip(off["p2"], on["p2"], strict=True)):
            self.assertEqual(b, a, f"player2 reply {i}")
        self.assertIn("DECISION #1", on["p2"][5], "player2 reached its first decision")
        self.assertEqual(on["p2"][4], "threats: the game has not reached your first decision yet (call wait first)")
        self.assertEqual(on["p2"][1], "refused: unknown function 'plan'")
        self.assertEqual(on["p2"][3], "refused: unknown function 'lessons'")
        self.assertNotIn("## Your game plan", on["p2"][0])
        self.assertEqual(on["p2_summary"], off["p2_summary"])
        self.assertEqual(on["p2_stop"], off["p2_stop"])
        self.assertNotIn("game_plan", on["p2_summary"])
        self.assertNotIn("seat_switches", on["p2_summary"])

    def test_player1_has_the_plan_and_the_lessons(self):
        on, off = self.got["p1"], self.got["off"]
        self.assertIn(G.SETUP_START_LINE, on["p1_wait"])
        self.assertIn(G.START_LESSONS, on["p1_wait"])
        self.assertNotIn(G.SETUP_START_LINE, off["p1_wait"])
        self.assertIn("YOUR DECK: Griza", on["p1_material"])
        self.assertEqual(off["p1_material"], "refused: unknown function 'plan'")
        self.assertIn("## Your game plan", on["p1_handbook"])
        self.assertIn("`lessons`", on["p1_handbook"])
        self.assertNotIn("## Your game plan", off["p1_handbook"])
        self.assertIn('"game_plan"', on["p1_stop"])
        self.assertIn(G.LESSONS_END_LINE, on["p1_stop"])

    def test_the_record_says_which_seat_had_what(self):
        on, off = self.got["p1"], self.got["off"]
        sw = {"player1": BOTH, "player2": OFF}
        for seat in ("player1", "player2"):
            first = on["trail1" if seat == "player1" else "trail2"][0]
            self.assertEqual(
                (first["kind"], first["args"], first["seat"]), ("seat_switches", {"seat_switches": sw}, seat)
            )
            self.assertEqual(on["files"][seat]["seat_switches"], sw)
            self.assertNotIn("seat_switches", off["files"][seat])
            self.assertNotIn("seat_switches", [r["kind"] for r in off["trail1" if seat == "player1" else "trail2"]])
        self.assertIn("seat switches: player1 game plan + lessons, player2 none", on["printed"])
        self.assertNotIn("seat switches", off["printed"])
        # the summary file is the seat's reply plus the record (nothing else differs)
        f2 = {k: v for k, v in on["files"]["player2"].items() if k not in TIMING and k != "seat_switches"}
        self.assertEqual(f2, {k: v for k, v in on["p2_stop"].items() if k != "head"})
        self.assertIsNone(on["env"]["AGENT_BRIDGE_GAME_PLAN"])
        self.assertTrue(on["env"]["AGENT_BRIDGE_LESSONS_FILE"].endswith("lessons.json"))


@unittest.skipUnless(LUA, "SKIPPED: no `lua` on PATH, the real two-seat game did not run")
class TestMirrorLessons(unittest.TestCase):
    """A mirror (Griza against Griza), lessons on player1 only: player1's note is stored under griza~griza with both
    decks known; player2 cannot read or write lessons."""

    def test_the_mirror_key_and_both_decks(self):
        with mock.patch.dict(os.environ, {}), tempfile.TemporaryDirectory() as tmp:
            clean_env()
            lessons = Path(tmp) / "lessons.json"
            h = Host(
                tmp,
                "--game-plan-seat",
                "p1",
                "--lessons-seat",
                "p1",
                "--lessons-file",
                str(lessons),
                seekers=("griza", "griza"),
                seed=1,
            )
            try:
                self.assertIn("DECISION #1", h.call("player1", "wait_for_turn", {"timeout_s": 30}))
                h.call("player1", "act", {"plan": ["1!"]})
                self.assertIn("DECISION #1", h.call("player2", "wait_for_turn", {"timeout_s": 30}))
                self.assertEqual(
                    h.call("player2", "lessons", {"args": "write x"}), "refused: unknown function 'lessons'"
                )
                conceded = h.call("player1", "concede")
                self.assertTrue(conceded.startswith("conceded; "), conceded[:80])
                self.assertIn(G.LESSONS_END_LINE, conceded)
                out = h.call("player1", "lessons", {"args": "write The mirror turned on who claimed the first husk."})
                self.assertIn("stored for griza vs griza", out)
                self.assertIn("griza vs griza", h.call("player1", "lessons", {"args": ""}))
            finally:
                h.close()
            data = json.loads(lessons.read_text(encoding="utf-8"))
            # (2026-12-24) the pooled key of both sides: the two Seeker keys sorted, joined by "~"
            self.assertEqual(list(data["matchups"]), ["griza~griza"])
            e = data["matchups"]["griza~griza"][0]
            fp = G.deck_fingerprint(deck30("griza"))
            self.assertEqual((e["my_seeker"], e["enemy_seeker"], e["result"]), ("griza", "griza", "conceded"))
            self.assertEqual(e["my_deck"], fp, "the seat's own starting list")
            self.assertEqual(e["enemy_deck"], fp, "the enemy's public list: both sides known")


@unittest.skipUnless(LUA, "SKIPPED: no `lua` on PATH, the real two-seat games did not run")
class TestHandbookAfterStop(unittest.TestCase):
    """A seat that has stopped (its Core gone) reads the same handbook as on a host with the host-wide switch: the
    plan-only seat (no ended Core is kept without the lessons) and the lessons seat."""

    def stopped_handbooks(self, *extra, tmp: str, name: str) -> tuple:
        clean_env()
        h = Host(tmp, *extra, name=name)
        try:
            before = h.call("player1", "handbook")
            stopped = h.call("player1", "stop")
            self.assertTrue(stopped.startswith("stopped; "), stopped[:60])
            after = h.call("player1", "handbook")
            h.call("player2", "stop")
        finally:
            h.close()
        return before, after

    def test_the_plan_seat_and_the_lessons_seat(self):
        with mock.patch.dict(os.environ, {}), tempfile.TemporaryDirectory() as tmp:
            lf = str(Path(tmp) / "lessons.json")
            for tag, seat_args, wide_args, want in (
                ("plan", ("--game-plan-seat", "p1"), ("--game-plan",), "## Your game plan"),
                (
                    "lessons",
                    ("--game-plan-seat", "p1", "--lessons-seat", "p1", "--lessons-file", lf),
                    ("--game-plan", "--lessons", "--lessons-file", lf),
                    "`lessons`",
                ),
            ):
                b_seat, a_seat = self.stopped_handbooks(*seat_args, tmp=tmp, name=f"{tag}_seat")
                b_wide, a_wide = self.stopped_handbooks(*wide_args, tmp=tmp, name=f"{tag}_wide")
                self.assertIn(want, a_wide, tag)
                self.assertEqual(a_seat, a_wide, f"{tag}: after the stop")
                self.assertEqual(a_seat, b_seat, f"{tag}: the same as before the stop")
                self.assertEqual(b_seat, b_wide, tag)


if __name__ == "__main__":
    unittest.main()
