"""S322: the per-seat lookups switch of a two-agent host (`serve --two-seats --lookups-seat p1|p2|both|none`) and
the notes' new board inputs (merge8.md section 6).

A seat the switch does not name gets no Seeker combo sheet in its first reply, no lookups' start line or pointer, no
lookups section in its handbook, and `threats` / `combos` answer that the lookup is off for this seat; nothing else
changes for it (every game action is accepted). Without the option every seat is exactly as before.

    python -m unittest scripts.agent_bridge.tests.test_s322_lookups_seat
"""

from __future__ import annotations

import contextlib
import copy
import io
import json
import os
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(Path(__file__).resolve().parent))
import cli  # noqa: E402
import core as C  # noqa: E402
import two_seats as T  # noqa: E402
from core import Core  # noqa: E402
from test_core import VIEW, Fake, menu  # noqa: E402
from test_game_plan import clean_env  # noqa: E402

HDR = {"Content-Type": "application/json", "Host": "127.0.0.1:8765"}
TOKENS = {"player1": "tok1", "player2": "tok2"}
OFF = {"game_plan": False, "lessons": False}
FULL = {"game_plan": False, "lessons": True, "lookups": True}
BARE = {"game_plan": False, "lessons": False, "lookups": False}
SHEETS = {"game_plan": False, "lessons": False, "lookups": True}
# every function a seat may call that is not a lookup (game actions and reads)
NOT_LOOKUPS = sorted(cli.FUNCTIONS - {"threats", "combos", "plan", "lessons", "start_game"})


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
    def test_no_option_is_as_before(self):
        self.assertIsNone(T.seat_switches(True, False, False, None, None, None))
        self.assertIsNone(T.seat_switches(True, False, False))
        # the plan / lessons options alone: no lookups key at all (the record and the Cores as before)
        self.assertEqual(
            T.seat_switches(True, False, False, "none", "p1"), {"player1": dict(OFF, lessons=True), "player2": OFF}
        )

    def test_the_full_vs_bare_and_full_vs_sheets_commands(self):
        self.assertEqual(T.seat_switches(True, False, False, "none", "p1", "p1"), {"player1": FULL, "player2": BARE})
        self.assertEqual(
            T.seat_switches(True, False, False, "none", "p2", "both"), {"player1": SHEETS, "player2": FULL}
        )
        self.assertEqual(T.seat_switches(True, False, False, None, None, "none"), {"player1": BARE, "player2": BARE})

    def test_only_two_seats(self):
        with self.assertRaisesRegex(ValueError, "--lookups-seat"):
            T.seat_switches(False, False, False, None, None, "p1")
        with self.assertRaisesRegex(ValueError, "takes one of"):
            T.seat_switches(True, False, False, None, None, "player1")

    def test_arms(self):
        self.assertEqual(T.arm_of(FULL), "full")
        self.assertEqual(T.arm_of(BARE), "bare")
        self.assertEqual(T.arm_of(SHEETS), "sheets")
        self.assertEqual(T.arm_of(dict(OFF, lessons=True)), "notes", "no lookups key: as before")
        self.assertEqual(T.arm_of(OFF), "control")

    def test_the_host_line(self):
        self.assertEqual(
            T.switches_line({"player1": FULL, "player2": BARE}),
            "seat switches: player1 lessons + lookups, player2 none",
        )
        self.assertEqual(
            T.switches_line({"player1": OFF, "player2": OFF}), "seat switches: player1 none, player2 none", "as before"
        )


class TestCheckRequest(EnvCase):
    def test_a_bare_seat_is_told_the_lookup_is_off(self):
        sw = {"player1": FULL, "player2": BARE}
        for fn in ("threats", "combos"):
            code, err, _, _ = cli.check_request(*req(fn, "player2", {"name": "deck"}), TOKENS, sw)
            self.assertEqual(code, 400, fn)
            self.assertIn("off for this seat", err)
            self.assertEqual(cli.check_request(*req(fn, "player1"), TOKENS, sw)[0], 200, fn)

    def test_a_bare_seat_is_never_refused_anything_else(self):
        sw = {"player1": FULL, "player2": BARE}
        for fn in NOT_LOOKUPS:
            self.assertEqual(
                cli.check_request(*req(fn, "player2"), TOKENS, sw), cli.check_request(*req(fn, "player2"), TOKENS), fn
            )

    def test_without_the_lookups_key_threats_and_combos_stay(self):
        sw = {"player1": OFF, "player2": OFF}
        for fn in ("threats", "combos"):
            self.assertEqual(cli.check_request(*req(fn, "player2"), TOKENS, sw)[0], 200, fn)
            self.assertEqual(cli.check_request(*req(fn, "player2"), TOKENS)[0], 200, fn)


def griza_view() -> dict:
    v = copy.deepcopy(VIEW)
    v["me"]["seeker_key"] = "griza"
    return v


class TestCore(EnvCase):
    def first(self, lookups):
        ad = Fake([menu(1), menu(2)])
        ad.view_data = griza_view()
        c = Core(ad)
        if lookups != "default":
            c.set_seat_switches(False, False, lookups=lookups)
        return c, c.wait_for_turn(1.0)

    def test_a_bare_seat_gets_no_sheet_and_no_lookups(self):
        c, first = self.first(False)
        self.assertNotIn(C.SHEET_HEAD, first)
        self.assertNotIn(C.START_PREFIX, first)
        self.assertFalse(c.lookups)
        self.assertNotIn("threats_lookup", c._hints_active())

    def test_a_lookups_seat_gets_the_sheet_and_the_start_line(self):
        c, first = self.first(True)
        self.assertIn(C.SHEET_HEAD, first)
        self.assertIn(C.START_PREFIX, first)
        self.assertTrue(c.lookups)

    def test_the_default_is_as_before(self):
        _, first = self.first("default")
        self.assertIn(C.SHEET_HEAD, first)
        self.assertNotIn(C.START_PREFIX, first)
        # set_seat_switches without lookups leaves the lookups and the sheet as they were
        ad = Fake([menu(1)])
        ad.view_data = griza_view()
        c = Core(ad)
        c.set_seat_switches(False, False)
        self.assertIn(C.SHEET_HEAD, c.wait_for_turn(1.0))
        self.assertFalse(c.lookups)
        self.assertNotIn("lookups", C.seat_handbook_kw(c))

    def test_the_handbook_follows_the_seat(self):
        os.environ["AGENT_BRIDGE_LOOKUPS"] = "1"  # the host's switch: the bare seat's own wins
        ad = Fake([])
        bare, full = Core(ad), Core(ad)
        bare.set_seat_switches(False, False, lookups=False)
        full.set_seat_switches(False, True, lookups=True)
        self.assertNotIn(C.LOOKUPS_HELP_HEAD, bare.handbook("griza"))
        self.assertFalse(bare.lookups)
        clean_env()
        self.assertIn(C.LOOKUPS_HELP_HEAD, full.handbook("griza"))

    def test_kept_across_games(self):
        self.assertIn("sheet_on", Core.KEEP_ACROSS_GAMES)
        self.assertIn("lookups_switch", Core.KEEP_ACROSS_GAMES)


class TestApply(EnvCase):
    def test_apply_seat_switches_gives_each_core_its_lookups(self):
        class Sess:
            def __init__(self):
                self.core = Core(Fake([]))
                self.rows = []

            def _trail(self, kind, data, _x):
                self.rows.append((kind, data))

        class Game:
            seat_switches = None

        sessions = {s: Sess() for s in T.SEATS}
        game = Game()
        T.apply_seat_switches(game, sessions, {"player1": FULL, "player2": BARE})
        self.assertTrue(sessions["player1"].core.lookups and sessions["player1"].core.sheet_on)
        self.assertFalse(sessions["player2"].core.lookups or sessions["player2"].core.sheet_on)
        self.assertEqual(game.seat_switches["player1"]["arm"], "full")
        self.assertEqual(game.seat_switches["player2"]["arm"], "bare")
        self.assertEqual(sessions["player2"].seat_kw.get("lookups"), False)


class TestServe(EnvCase):
    def serve(self, *extra, tmp):
        argv = ["--token-file", str(Path(tmp) / "tok"), "serve", *extra]
        with (
            mock.patch.object(cli, "two_seat_sessions", side_effect=RuntimeError("no game")),
            mock.patch.object(cli, "Session", side_effect=RuntimeError("a single-seat host")),
            mock.patch.object(cli, "make_httpd", side_effect=RuntimeError("no listener")),
            contextlib.redirect_stdout(io.TextIOWrapper(io.BytesIO(), encoding="utf-8")),
        ):
            cli.main(argv)

    def test_the_option_is_parsed_and_hidden(self):
        with tempfile.TemporaryDirectory() as tmp:
            with mock.patch.object(cli, "seat_switches", wraps=T.seat_switches) as sw, self.assertRaises(RuntimeError):
                self.serve("--two-seats", "--lessons-seat", "p1", "--lookups-seat", "p1", tmp=tmp)
            self.assertEqual(sw.call_args.args[-1], "p1")
            with self.assertRaises(SystemExit) as e:
                self.serve("--lookups-seat", "p1", tmp=tmp)
            self.assertIn("--lookups-seat", str(e.exception.code))
        out = io.StringIO()
        with contextlib.redirect_stdout(out), self.assertRaises(SystemExit):
            cli.main(["serve", "--help"])
        self.assertNotIn("--lookups-seat", out.getvalue())


class TestNotesStoreFacts(EnvCase):
    def test_written_notes_count_as_live(self):
        notes = [
            {"id": "m", "text": "x", "keys": {}, "status": "live", "evidence": {}},
            {"id": "w", "text": "y", "keys": {}, "status": "live", "source": "written"},
            {"id": "c", "text": "z", "keys": {}, "status": "live", "source": "written", "kind": "connector"},
            {"id": "r", "text": "z", "keys": {}, "status": "retired", "source": "written"},
        ]
        with tempfile.TemporaryDirectory() as tmp:
            p = Path(tmp) / "n.json"
            p.write_text(json.dumps({"notes": notes}), encoding="utf-8")
            self.assertEqual(cli.notes_store_facts(p)["live"], 2)
            p.write_text(json.dumps({"notes": notes[1:]}), encoding="utf-8")
            self.assertEqual(cli.notes_store_facts(p)["live"], 1, "a store of written notes alone is not empty")


class TestNotesPiles(EnvCase):
    PILES = {
        "piles": True,
        "standard": True,
        "cards": [{"card": "Twin Flames", "n": 3, "left": 2}, {"card": "Barter", "n": 2, "left": 0}],
        "discard": [{"card": "Twin Flames", "n": 1}],
        "reuse": [],
    }

    def test_piles_from_the_cached_deck_answer_only(self):
        ad = Fake([])
        c = Core(ad)
        v = copy.deepcopy(VIEW)
        self.assertIsNone(c._notes_piles(v), "nothing cached: no query of its own")
        self.assertEqual(ad.queries, [])
        op = v.get("opp") or {}
        key = (v.get("round"), op.get("hand_size"), op.get("deck"), op.get("discard_reuse"))
        c._low_deck = (key, self.PILES)
        self.assertEqual(c._notes_piles(v), {"enemy_left": {"Twin Flames": 2}, "enemy_discard": ["Twin Flames"]})
        c._low_deck = None
        c._quiet_deck = (key, self.PILES)
        self.assertEqual(c._notes_piles(v)["enemy_discard"], ["Twin Flames"])
        c._quiet_deck = ((99,), self.PILES)
        self.assertIsNone(c._notes_piles(v), "another public state's answer is not read")
        self.assertEqual(ad.queries, [])

    def test_live_tags_get_the_decision_and_the_piles(self):
        import notes_view as nv

        c = Core(Fake([]))
        c.lessons_switch = True
        seen = {}

        def spy(v, d=None, piles=None):
            seen["args"] = (d, piles)
            return set()

        sentinel = {"enemy_left": {}, "enemy_discard": []}
        with (
            mock.patch.object(nv, "live_tags", side_effect=spy),
            mock.patch.object(nv, "snapshot", return_value={"store": {"notes": [{"id": "a"}]}, "sha": "x"}),
            mock.patch.object(c, "_my_key", return_value="griza"),
            mock.patch.object(c, "_enemy_key", return_value="liena"),
            mock.patch.object(c, "_notes_piles", return_value=sentinel),
            mock.patch.object(c, "_notes_effects", side_effect=RuntimeError("stop here")),
            self.assertRaisesRegex(RuntimeError, "stop here"),
        ):
            c._notes_lessons_lines(nv, {"type": "x"}, copy.deepcopy(VIEW), "x", False)
        self.assertEqual(seen["args"], ({"type": "x"}, sentinel))


if __name__ == "__main__":
    unittest.main()
