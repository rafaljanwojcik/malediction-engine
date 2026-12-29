"""S406: the version of an evaluation run and one index over all runs.

1. eval_pairs: a manifest `design` writes carries a `run` block (created, code: git commit / dirty / tree_hash,
   content hashes, pilot_model) and each game an `options_key`, stable under the arguments' order and blind to ports,
   paths and the seat the treatment sits on (the two games of a seed pair share it).
2. tree_hash: the same for CRLF and LF checkouts, changed by an edit.
3. eval_index build: one row per manifest game, the fingerprint from the run block or back-filled (marked), finished
   and unfinished games, no absolute path in the output; an old manifest without the block still indexes and still
   analyzes (eval_pairs.analysis_rows).

    python -m unittest scripts.agent_bridge.tests.test_s406_eval_index
"""

from __future__ import annotations

import contextlib
import csv
import io
import json
import os
import stat
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

HERE = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(HERE))
import eval_index as X  # noqa: E402
import eval_pairs as E  # noqa: E402


class Out(io.StringIO):
    def reconfigure(self, **kw) -> None:
        pass


def game(run_dir_rel: str, row: dict, arm="plan", against="control", notes="N.json", new=False) -> dict:
    """A manifest game of the real shape (eval_pairs.manifest's fields that the index reads)."""
    r = {**row, "arm": arm, "against": against}
    args = E.serve_args(r, token_dir=f"{run_dir_rel}/tokens", workdir_base=f"{run_dir_rel}/games", arm=arm,
                        against=against, notes_file=notes)  # fmt: skip
    plan_seat = E.SEAT_OF[r["plan_seat"]]
    g = {
        "index": r["index"],
        "id": E.game_id(r),
        "label": E.label(r),
        "matchup": r["matchup"],
        "seed": r["seed"],
        "plan_seat": plan_seat,
        "control_seat": "player2" if plan_seat == "player1" else "player1",
        "seekers": {"player1": r["p1"], "player2": r["p2"]},
        "plan_seeker": r["plan_seeker"],
        "arm": arm,
        "against": against,
        "arm_pairing": E.arm_pairing(arm, against),
        "args": args,
        "workdir": args[args.index("--workdir") + 1].replace("/", "\\"),
    }
    if new:
        g["options"] = E.options_text(arm, against, args, plan_seat)
        g["options_key"] = E.options_key(arm, against, args, plan_seat)
    return g


def over(winner: str, m1: int, m2: int, rnd: int = 5) -> dict:
    return {"over": {"mastery": {"player1": m1, "player2": m2}, "outcome": "x", "reason": "mastery", "round": rnd,
                     "status": "over", "winner": winner, "_seat_result": True}}  # fmt: skip


def make_root(base: Path, name: str, with_block: bool, code: bool = True) -> Path:
    """A repo copy with one run: two games of a seed pair, the first finished (summaries and a mined file), the
    second started and unfinished (a summary without a result)."""
    root = base / name
    if code:
        (root / "lua").mkdir(parents=True)
        (root / "lua" / "engine.lua").write_bytes(b"local x = 1\r\nreturn x\r\n")
        (root / "scripts" / "agent_bridge").mkdir(parents=True)
        (root / "scripts" / "agent_bridge" / "cli.py").write_bytes(b"print('hi')\n")
    run = root / "scripts" / "cache" / "planeval7"
    rel = "scripts/cache/planeval7"
    rows = E.design([("auric", "vorendal")], 1, seed=90001, stride=1)
    games = [game(rel, r, new=with_block) for r in rows]
    man = {"design": {"arm_pairing": "plan_vs_control"}, "pairings": [], "games": games}
    if with_block:
        man = {
            "run": {
                "created": "2026-12-29T08:00:00Z",
                "code": {"git_commit": "abc123", "git_dirty": False, "tree_hash": "f" * 64, "tree_files": 2},
                "content": {},
                "pilot_model": "claude-test",
            },
            **man,
        }
    run.mkdir(parents=True)
    (run / "m_pc.json").write_text(json.dumps(man), encoding="utf-8")
    (run / "designs.json").write_text("[]", encoding="utf-8")  # the ledger: no manifest
    g0, g1 = (run / "games" / g["label"] for g in games)
    g0.mkdir(parents=True)
    g1.mkdir(parents=True)
    (g0 / "summary_player1.json").write_text(json.dumps(over("player1", 50, 20)), encoding="utf-8")
    (g0 / "summary_player2.json").write_text(json.dumps(over("player1", 50, 20)), encoding="utf-8")
    (g0 / "decks.json").write_text(json.dumps({"player1": None, "player2": None}), encoding="utf-8")
    (g1 / "summary_player1.json").write_text(json.dumps({"seat": "player1", "over": {"events": []}}), "utf-8")
    mined = {
        "games": [
            {"game": f"{g0.name}/player1", "seat": "player1", "through": {"result": "win", "final_me": 50,
             "final_opp": 20, "rounds": 5}, "scalars": {"mean_lead_r2_on": 12.5}},
            {"game": f"{g0.name}/player2", "seat": "player2", "through": {"result": "loss"},
             "scalars": {"mean_lead_r2_on": -12.5}},
        ]
    }  # fmt: skip
    (run / "mined.json").write_text(json.dumps(mined), encoding="utf-8")
    return root


class Base(unittest.TestCase):
    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory(ignore_cleanup_errors=True)
        self.base = Path(self.tmp.name)

    def tearDown(self):
        for p in self.base.rglob("*"):
            with contextlib.suppress(OSError):
                os.chmod(p, stat.S_IWRITE | stat.S_IREAD)
        self.tmp.cleanup()


class TestOptionsKey(Base):
    ARGS = ["--port", "9900", "--token-file", "C:\\x\\t", "serve", "--two-seats", "--p1-seeker", "auric",
            "--p2-seeker", "vorendal", "--seed", "4001", "--game-plan-seat", "p1", "--lessons-seat", "p1",
            "--released-guides", "--notes-file", "C:\\Users\\someone\\notes_ab.json", "--workdir", "/w/000_x"]  # fmt: skip

    def test_stable_under_order_and_blind_to_ports_paths_and_seeds(self):
        k = E.options_key("plan", "control", self.ARGS, "player1")
        pairs = [self.ARGS[i : i + 2] for i in (0, 2)]
        tail = self.ARGS[4:]
        flat = [tail[0], tail[1]]
        rest = tail[2:]
        # reorder: the flag-value pairs in reverse, the switch last
        chunks, i = [], 0
        while i < len(rest):
            if i + 1 < len(rest) and not rest[i + 1].startswith("--"):
                chunks.append(rest[i : i + 2])
                i += 2
            else:
                chunks.append([rest[i]])
                i += 1
        shuffled = [x for c in reversed(pairs) for x in c] + flat + [x for c in reversed(chunks) for x in c]
        self.assertNotEqual(self.ARGS, shuffled)
        self.assertEqual(k, E.options_key("plan", "control", shuffled, "player1"))
        other = [
            {"9900": "9917", "4001": "5001", "auric": "griza"}.get(a, a)
            .replace("someone", "another").replace("000_x", "017_y")
            for a in self.ARGS
        ]  # fmt: skip
        self.assertEqual(k, E.options_key("plan", "control", other, "player1"))
        text = E.options_text("plan", "control", self.ARGS, "player1")
        for leak in ("9900", "4001", "auric", "someone", "notes_ab", "\\", "/"):
            self.assertNotIn(leak, text)
        self.assertIn("notes-file=yes", text)
        self.assertIn("game-plan-seat=treated", text)

    def test_seed_pair_shares_a_key_and_a_switch_changes_it(self):
        b = [{"p1": "p2"}.get(a, a) for a in self.ARGS]
        k = E.options_key("plan", "control", self.ARGS, "player1")
        self.assertEqual(k, E.options_key("plan", "control", b, "player2"))
        self.assertEqual(k, E.options_key("plan", "control", b, "p2"))
        self.assertNotEqual(k, E.options_key("plan", "control", b, "player1"), "the treatment on the other seat")
        self.assertNotEqual(k, E.options_key("plan", "control", [*self.ARGS, "--lookups-seat", "p1"], "player1"))
        self.assertNotEqual(k, E.options_key("plan", "notes", self.ARGS, "player1"))
        self.assertTrue(k.startswith("plan_vs_control:"))

    def test_deck_file_counts_by_its_stem(self):
        a = [
            "serve",
            "--deck-seat",
            "p1",
            "--deck-list",
            "x-ranked",
            "--deck-file",
            "C:\\r\\ranked_decks_0123456789abcdef.json",
        ]
        b = ["serve", "--deck-seat", "p1", "--deck-list", "y-ranked", "--deck-file", "/other/ranked_decks.json"]
        self.assertEqual(E.option_switches(a, "p1"), E.option_switches(b, "p1"))
        self.assertIn("deck-file=ranked_decks", E.option_switches(a, "p1"))

    def test_manifest_games_carry_it(self):
        rows = E.design([("auric", "vorendal")], 1, seed=90001, stride=1)
        m = E.manifest(rows, None, token_dir="T", workdir_base="W", arm="plan", notes_file="N.json")
        a, b = m["games"]
        self.assertEqual(a["options_key"], b["options_key"])
        self.assertEqual(a["options_key"], E.game_options_key({k: v for k, v in a.items() if k != "options_key"}))


class TestTreeHash(Base):
    def test_crlf_and_lf_alike_an_edit_differs(self):
        roots = []
        for name, eol in (("lf", b"\n"), ("crlf", b"\r\n")):
            r = self.base / name
            (r / "lua" / "sub").mkdir(parents=True)
            (r / "scripts" / "bot_match").mkdir(parents=True)
            (r / "lua" / "sub" / "a.lua").write_bytes(b"local a = 1" + eol + b"return a" + eol)
            (r / "scripts" / "bot_match" / "world.lua").write_bytes(b"w" + eol)
            (r / "lua" / "notes.txt").write_bytes(b"not code")  # not a .lua: outside the hash
            roots.append(r)
        h_lf, h_crlf = (E.tree_hash(r) for r in roots)
        self.assertEqual(h_lf, h_crlf)
        self.assertEqual(2, h_lf["files"])
        (roots[0] / "lua" / "notes.txt").write_bytes(b"changed")
        self.assertEqual(h_lf, E.tree_hash(roots[0]))
        (roots[0] / "lua" / "sub" / "a.lua").write_bytes(b"local a = 2\nreturn a\n")
        self.assertNotEqual(h_lf, E.tree_hash(roots[0]))
        self.assertIsNone(E.tree_hash(self.base / "empty"))

    def test_run_block(self):
        r = make_root(self.base, "copy", with_block=False)
        with mock.patch.object(E, "git_facts", return_value=(None, None)):
            blk = E.run_block({"design": {"notes": {"sha256": "n" * 64}}, "games": []}, root=r, pilot_model="m1")
        self.assertRegex(blk["created"], r"^\d{4}-\d\d-\d\dT\d\d:\d\d:\d\dZ$")
        self.assertEqual(E.tree_hash(r)["sha256"], blk["code"]["tree_hash"])
        self.assertIsNone(blk["code"]["git_commit"])
        self.assertEqual("m1", blk["pilot_model"])
        self.assertEqual("n" * 64, blk["content"]["run_notes_store"])
        self.assertIn("scripts/agent_bridge/HANDBOOK.md", blk["content"])
        self.assertIsNone(blk["content"]["scripts/agent_bridge/HANDBOOK.md"], "absent in this copy")

    def test_git_facts_outside_a_checkout(self):
        self.assertEqual((None, None), E.git_facts(self.base))


class TestDesignWritesTheBlock(Base):
    def test_design_manifest_has_run_block_and_keys(self):
        out, err = Out(), io.StringIO()
        argv = ["design", "thundersteps:jonru", "--seeds", "1", "--seed", "90001", "--arm", "community_general",
                "--against", "released", "--token-dir", str(self.base / "t"), "--workdir-base", str(self.base / "w"),
                "--manifest", str(self.base / "m.json"), "--pilot-model", "claude-x"]  # fmt: skip
        with (
            mock.patch.dict(os.environ, {}),
            contextlib.redirect_stdout(out),
            contextlib.redirect_stderr(err),
        ):
            code = E.main(argv)
        self.assertEqual(0, code, err.getvalue())
        m = json.loads((self.base / "m.json").read_text(encoding="utf-8"))
        self.assertEqual("run", next(iter(m)))
        self.assertEqual("claude-x", m["run"]["pilot_model"])
        self.assertEqual(64, len(m["run"]["code"]["tree_hash"]))
        self.assertGreater(m["run"]["code"]["tree_files"], 10)
        keys = {g["options_key"] for g in m["games"]}
        self.assertEqual(1, len(keys))
        self.assertEqual(sorted(keys), m["run"]["options_keys"])


class TestIndex(Base):
    def build(self, *roots, frozen=()):
        out, csv_out = self.base / "idx" / "games.jsonl", self.base / "idx" / "games.csv"
        rows, stats = X.build([str(r) for r in roots], [str(f) for f in frozen], out, csv_out)
        return rows, stats, out.read_text(encoding="utf-8"), csv_out.read_text(encoding="utf-8")

    def test_rows_block_finished_unfinished(self):
        r = make_root(self.base, "me-new", with_block=True)
        rows, _stats, _text, _csv = self.build(r)
        self.assertEqual(2, len(rows))
        a, b = rows
        self.assertEqual(("manifest", "f" * 64, "abc123", "claude-test"),
                         (a["fingerprint_source"], a["code_fingerprint"], a["git_commit"], a["pilot_model"]))  # fmt: skip
        self.assertEqual("me-new/planeval7", a["run_id"])
        self.assertEqual("me-new/scripts/cache/planeval7/m_pc.json", a["manifest"])
        self.assertEqual("manifest", a["options_key_source"])
        self.assertEqual(a["options_key"], b["options_key"])
        self.assertEqual((True, True, "player1", True, 30, 12.5, 50, 20, 5),
                         (a["played"], a["finished"], a["winner"], a["treated_won"], a["treated_margin"],
                          a["treated_lead_r2_on"], a["mastery_player1"], a["mastery_player2"], a["rounds"]))  # fmt: skip
        self.assertEqual(("box", "box"), (a["deck_player1"], a["deck_player2"]))
        self.assertEqual((True, False, None, None, None), (b["played"], b["finished"], b["winner"],
                                                           b["treated_margin"], b["treated_lead_r2_on"]))  # fmt: skip
        self.assertEqual("player2", b["treated_seat"])
        self.assertEqual("vorendal", b["treated_seeker"])

    def test_backfill_marks(self):
        old = make_root(self.base, "me-old", with_block=False)
        frozen = make_root(self.base / "f", "me-frozen", with_block=False)
        bare = make_root(self.base / "b", "me-bare", with_block=False, code=False)
        rows, *_ = self.build(old, frozen, bare, frozen=[frozen])
        by = {r["root"]: r for r in rows}
        self.assertEqual("backfilled_from_tree_may_differ", by["me-old"]["fingerprint_source"])
        self.assertEqual("backfilled_from_tree", by["me-frozen"]["fingerprint_source"])
        self.assertEqual(E.tree_hash(old)["sha256"], by["me-old"]["code_fingerprint"])
        self.assertEqual(("unknown", None, "unknown"), (by["me-bare"]["fingerprint_source"],
                         by["me-bare"]["code_fingerprint"], by["me-bare"]["code_short"]))  # fmt: skip
        self.assertEqual("computed_from_args", by["me-old"]["options_key_source"])
        self.assertEqual("unknown", by["me-old"]["pilot_model"])
        self.assertIsNone(by["me-old"]["git_commit"])
        # the same options computed from the arguments as written by design: one group across old and new runs
        new = make_root(self.base / "n", "me-new", with_block=True)
        nrows, *_ = self.build(new)
        self.assertEqual(by["me-old"]["options_key"], nrows[0]["options_key"])

    def test_no_absolute_paths(self):
        r = make_root(self.base, "me-new", with_block=True)
        old = make_root(self.base / "o", "me-old", with_block=False)
        _rows, _s, text, csv_text = self.build(r, old)
        for t in (text, csv_text):
            self.assertNotIn(str(self.base), t)
            self.assertNotIn(self.base.as_posix(), t)
            self.assertNotIn(str(Path.home()), t)
            self.assertNotIn(Path.home().as_posix(), t)
            self.assertNotRegex(t, r"[A-Za-z]:[\\/]")
        for line in text.splitlines():
            row = json.loads(line)
            for k in ("manifest", "folder", "mined_file"):
                if row.get(k):
                    self.assertTrue(row[k].startswith(row["root"] + "/"), row[k])
        self.assertEqual(4, len(list(csv.DictReader(io.StringIO(csv_text)))))

    def test_summary(self):
        r = make_root(self.base, "me-new", with_block=True)
        rows, stats, *_ = self.build(r)
        s = X.summary_rows(rows)
        self.assertEqual(1, len(s))
        self.assertEqual((2, 2, 1, 1, 30, 12.5), (s[0]["planned"], s[0]["played"], s[0]["finished"],
                         s[0]["treated_wins"], s[0]["mean_margin"], s[0]["mean_lead_r2_on"]))  # fmt: skip
        self.assertIn("me-new/planeval7", X.build_text(rows, stats))
        out = Out()
        with contextlib.redirect_stdout(out):
            self.assertEqual(0, X.main(["summary", "--index", str(self.base / "idx" / "games.jsonl")]))
        self.assertIn(rows[0]["options_key"], out.getvalue())

    def test_reading_leaves_the_run_untouched(self):
        r = make_root(self.base, "me-new", with_block=True)
        before = {p: (p.stat().st_mtime_ns, p.read_bytes()) for p in r.rglob("*") if p.is_file()}
        self.build(r)
        after = {p: (p.stat().st_mtime_ns, p.read_bytes()) for p in r.rglob("*") if p.is_file()}
        self.assertEqual(before, after)


class TestOldManifestsAnalyze(Base):
    def test_analysis_rows_with_and_without_the_block(self):
        for with_block in (False, True):
            r = make_root(self.base / str(with_block), "me-x", with_block=with_block)
            mp = r / "scripts" / "cache" / "planeval7" / "m_pc.json"
            man = E._load_manifests([mp])
            g0 = man["games"][0]
            mined = [
                {"game": f"{g0['label']}/player1", "seat": "player1", "seeker": "auric", "enemy": "vorendal",
                 "seed": g0["seed"], "arm": "plan", "through": {"result": "win"}, "scalars": {"final_margin": 30}},
                {"game": f"{g0['label']}/player2", "seat": "player2", "seeker": "vorendal", "enemy": "auric",
                 "seed": g0["seed"], "arm": "control", "through": {"result": "loss"}, "scalars": {"final_margin": -30}},
            ]  # fmt: skip
            rows = E.analysis_rows(mined, man)
            self.assertEqual(3, len(rows))  # the two seats of game A, and game B not mined
            self.assertEqual({True, False}, {r_["finished"] for r_ in rows})
            res = E.paired_analysis(rows)
            self.assertIn("plan_vs_control", json.dumps(res))


if __name__ == "__main__":
    unittest.main()
