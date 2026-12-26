"""mine_games.py on a two-agent game's folder (`serve --two-seats`): one seat at a time (`--seat`, or each seat when
none is named), that seat's requests, answers and trail only, the seat from its own trail, its switches from the
trail's `seat_switches` row, and `--by plan`. The folder is synthetic, in the shapes a real two-seat host writes
(req/<n>.json with a `seat`, out/<n>.txt, decisions.jsonl whose first row names whichever seat decided first,
agent_trail_<seat>.jsonl whose first row is `seat_switches`).

    python -m unittest scripts.agent_bridge.tests.test_mine_two_seats
"""

from __future__ import annotations

import contextlib
import io
import json
import sys
import tempfile
import unittest
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import mine_games as MG  # noqa: E402

SW = {"player1": {"game_plan": True, "lessons": True}, "player2": {"game_plan": False, "lessons": False}}
SEEKER = {"player1": "Griza, Lingering Wound", "player2": "Polinore, Prime Archivist"}


def view(seat: str, rnd: int, mine: int, theirs: int, phase: str = "action") -> dict:
    other = "player2" if seat == "player1" else "player1"
    return {
        "view": {
            "round": rnd,
            "phase": phase,
            "units": [],
            "husks": [],
            "win_at": 40,
            "me": {"mastery": mine, "echo": 5, "seat": seat, "seeker": SEEKER[seat], "hand": []},
            "opp": {"mastery": theirs, "echo": 5, "seat": other, "seeker": SEEKER[other], "hand_size": 3},
        }
    }


def over_line(seat: str, p1: int, p2: int) -> str:
    won = (p1 > p2) == (seat == "player1")
    return (
        f"GAME OVER: YOU {'WON' if won else 'LOST'} (winner player1, mastery, round 2, mastery "
        f"{{'player1': {p1}, 'player2': {p2}}})"
    )


def make_folder(root: Path, switches: dict | None = SW) -> Path:
    d = root / "007_griza_polinore_s3_planp1"
    (d / "req").mkdir(parents=True)
    (d / "out").mkdir()
    n = 0

    def put(req: dict, ans: dict) -> None:
        nonlocal n
        n += 1
        (d / "req" / f"{n}.json").write_text(json.dumps(req), encoding="utf-8")
        (d / "out" / f"{n}.txt").write_text(json.dumps(ans), encoding="utf-8")

    # the two seats' requests interleave as a real host writes them; each view is that seat's own
    put({"op": "view", "active": None, "full": True, "seat": "player1"}, view("player1", 1, 0, 0))
    put({"op": "view", "active": None, "full": True, "seat": "player2"}, view("player2", 1, 0, 0))
    put({"op": "view", "active": None, "full": False, "seat": "player1"}, view("player1", 2, 10, 4))
    put({"op": "view", "active": None, "full": False, "seat": "player2"}, view("player2", 2, 4, 10))
    put({"op": "view", "active": None, "full": False, "seat": "player2"}, view("player2", 2, 22, 40))
    # decisions.jsonl's first row names the seat that decided first (player1), never the seat being mined
    row = {"kind": "decision", "me": "player1", "n": 1, "p1": "griza:hard", "p2": "polinore:hard", "seed": 3}
    (d / "decisions.jsonl").write_text(json.dumps(row) + "\n", encoding="utf-8")
    for seat in ("player1", "player2"):
        rows = []
        if switches is not None:
            rows.append(
                {"t": 1.0, "kind": "seat_switches", "args": {"seat_switches": switches}, "reply": "", "seat": seat}
            )
        rows.append({"t": 2.0, "kind": "wait_for_turn", "args": {"timeout_s": 60}, "reply": "R1 setup", "seat": seat})
        rows.append({"t": 3.0, "kind": "act", "args": {"plan": ["1"]}, "reply": over_line(seat, 40, 22), "seat": seat})
        text = "".join(json.dumps(r) + "\n" for r in rows)
        (d / f"agent_trail_{seat}.jsonl").write_text(text, encoding="utf-8")
    return d


class TestLoad(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.root = Path(self.tmp.name)

    def tearDown(self):
        self.tmp.cleanup()

    def test_detected_and_the_seat_is_required(self):
        d = make_folder(self.root)
        self.assertTrue(MG.two_seat_folder(d))
        with self.assertRaisesRegex(ValueError, "is a two-agent game: name the seat"):
            MG.load(d)
        with self.assertRaisesRegex(ValueError, "player1 or player2"):
            MG.load(d, "player3")
        single = self.root / "single"
        single.mkdir()
        (single / "agent_trail.jsonl").write_text("", encoding="utf-8")
        self.assertFalse(MG.two_seat_folder(single))
        with self.assertRaisesRegex(ValueError, "is not a two-agent game"):
            MG.load(single, "player1")

    def test_one_seat_only(self):
        d = make_folder(self.root)
        r2 = MG.load(d, "player2")
        self.assertEqual(r2["seats"], ["polinore", "griza", "player2"], "the seat from its trail, not decisions.jsonl")
        self.assertEqual(
            [e[2]["view"]["me"]["seat"] for e in r2["entries"]], ["player2"] * 3, "the other seat's requests left out"
        )
        self.assertTrue(all(t["seat"] == "player2" for t in r2["trail"]))
        self.assertEqual(
            r2["two_seat"], {"seat": "player2", "game_plan": False, "lessons": False, "arm": "control", "seed": 3}
        )  # S298: the arm, derived for a record that names none
        r1 = MG.load(d, "player1")
        self.assertEqual(r1["seats"], ["griza", "polinore", "player1"])
        self.assertEqual(len(r1["entries"]), 2)
        self.assertEqual(r1["two_seat"]["game_plan"], True)
        self.assertEqual([r["two_seat"]["seat"] for r in MG.records(d)], ["player1", "player2"])
        self.assertEqual([r["two_seat"]["seat"] for r in MG.records(d, "player2")], ["player2"])

    def test_unrecorded_switches_are_none(self):
        d = make_folder(self.root, switches=None)
        self.assertEqual(MG.load(d, "player1")["two_seat"]["game_plan"], None)

    def test_mined_fields_per_seat(self):
        d = make_folder(self.root)
        m1, m2 = (MG.mine(MG.load(d, s)) for s in ("player1", "player2"))
        self.assertEqual((m1["seat"], m1["game_plan"], m1["lessons"], m1["seed"]), ("player1", True, True, 3))
        self.assertEqual((m2["seat"], m2["game_plan"], m2["lessons"]), ("player2", False, False))
        self.assertEqual(m1["game"], "007_griza_polinore_s3_planp1/player1")
        self.assertEqual((m1["seeker"], m1["enemy"]), ("griza", "polinore"))
        self.assertEqual((m2["seeker"], m2["enemy"]), ("polinore", "griza"))
        self.assertEqual(m1["through"]["result"], "win")
        self.assertEqual(m2["through"]["result"], "loss", "its own trail's game-over line")
        self.assertEqual(MG.plan_group(m1), "plan")
        self.assertEqual(MG.plan_group(m2), "control")
        self.assertEqual(MG.plan_group({"game_plan": None}), "unrecorded")

    def test_a_single_seat_record_is_unchanged(self):
        """No two-seat fields on a single-seat game (the recorded fixture)."""
        m = MG.mine(Path(__file__).resolve().parent / "fixtures" / "mine_h3a_s1.json.xz")
        for k in ("seat", "game_plan", "lessons"):
            self.assertNotIn(k, m)
        self.assertEqual(m["game"], "h3a_s1")

    def test_main_by_plan(self):
        d = make_folder(self.root)
        out_json = self.root / "o.json"
        with contextlib.redirect_stdout(io.StringIO()) as said:
            rc = MG.main([str(d), "--by", "plan", "--json", str(out_json)])
        self.assertEqual(rc, 0)
        data = json.loads(out_json.read_text(encoding="utf-8"))
        self.assertEqual([g["seat"] for g in data["games"]], ["player1", "player2"])
        self.assertEqual(sorted(data["by_plan"]), ["control", "plan"])
        self.assertEqual(data["by_plan"]["plan"]["rounds"]["n"], 1)
        self.assertIn("control {", said.getvalue())
        with contextlib.redirect_stdout(io.StringIO()):
            MG.main([str(d), "--seat", "player2", "--json", str(out_json)])
        self.assertEqual([g["seat"] for g in json.loads(out_json.read_text(encoding="utf-8"))["games"]], ["player2"])
        err = io.StringIO()
        with contextlib.redirect_stderr(err):
            self.assertEqual(MG.main([str(self.root / "nothing"), "--seat", "player1"]), 2)
        # AMENDED S320 (triage8 L-P18): a path that names no game says so (it was read as an empty game folder)
        self.assertIn("no game folder or record matches", err.getvalue())
        plain = self.root / "plain"
        plain.mkdir()
        err = io.StringIO()
        with contextlib.redirect_stderr(err):
            self.assertEqual(MG.main([str(plain), "--seat", "player1"]), 2)
        self.assertIn("error: plain is not a two-agent game", err.getvalue())


if __name__ == "__main__":
    unittest.main()
