"""Agent bridge: one index over every evaluation run (S406), so games can be grouped by the options that defined them
and the code that played them. Read-only: it reads manifests, game folders' summaries and decks, and mined files;
it writes only the index.

    python scripts/agent_bridge/eval_index.py build --root R [--root R ...] [--frozen R ...] --out games.jsonl
        [--csv games.csv]
    python scripts/agent_bridge/eval_index.py summary --index games.jsonl

`build` finds every run folder `scripts/cache/planeval*/` under each root (a repo checkout or a copy) and in it every
manifest (a JSON object with `design` and `games`: eval_pairs.py design's `m_*.json`, and the older `run*.json`),
and writes one row per manifest game: the run (root folder name / run folder name), the manifest, arm, against,
options key (eval_pairs.game_options_key: the manifest's, else computed from the game's arguments), matchup, Seekers,
seed, treated seat and Seeker, the code fingerprint, git commit and pilot model (the manifest's `run` block), whether
the game was played and finished, the winner, each seat's final mastery, rounds, the treated seat's margin, its mean
lead from round 2 on (mine_games' `mean_lead_r2_on`, from the run's mined*.json; None when no mined file has the
game) and each seat's deck list (decks.json, else the manifest; "box" for the box deck).

The code fingerprint: the `run` block's tree_hash (`fingerprint_source` "manifest"); a manifest without one gets the
tree_hash of the root's files as they are now: "backfilled_from_tree" for a root named by `--frozen` (a copy frozen
with its runs), else "backfilled_from_tree_may_differ" (a worktree that may have moved on since); "unknown" when the
root has no code files. The result fields come from the game folder's summary_<seat>.json (`over`, status "over"),
else from the mined record. Paths in the index are the root's folder name and paths below it, never absolute.

`summary` prints the games grouped by (options key, short code fingerprint): planned, played, finished, treated wins,
mean treated margin and mean lead from round 2 on.
"""

from __future__ import annotations

import argparse
import csv
import json
import statistics
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
import eval_pairs as E  # noqa: E402

SEATS = ("player1", "player2")
SHORT = 12  # the short code fingerprint's hex digits
FIELDS = (
    "run_id",
    "root",
    "run",
    "manifest",
    "index",
    "game_id",
    "label",
    "folder",
    "replay",
    "arm",
    "against",
    "arm_pairing",
    "options_key",
    "options",
    "options_key_source",
    "matchup",
    "seeker_player1",
    "seeker_player2",
    "seed",
    "treated_seat",
    "treated_seeker",
    "code_fingerprint",
    "code_short",
    "fingerprint_source",
    "git_commit",
    "git_dirty",
    "pilot_model",
    "run_created",
    "played",
    "finished",
    "result_source",
    "winner",
    "treated_won",
    "ended_by",
    "mastery_player1",
    "mastery_player2",
    "rounds",
    "treated_margin",
    "treated_lead_r2_on",
    "mined_file",
    "deck_player1",
    "deck_player2",
)


def _rel(root: Path, p: Path) -> str:
    """`p` as the root's folder name and the path below it (never absolute)."""
    return f"{root.name}/{p.relative_to(root).as_posix()}"


def _read_json(p: Path):
    """A JSON file's data, or None when it is absent or cannot be read (a game still writing it)."""
    try:
        return json.loads(p.read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return None


def find_runs(root) -> list:
    """[(run folder, [manifest paths])] of `root`'s scripts/cache/planeval*/ folders that hold a manifest."""
    out = []
    cache = Path(root) / "scripts" / "cache"
    for d in sorted(cache.glob("planeval*")) if cache.is_dir() else []:
        if not d.is_dir():
            continue
        mans = [p for p in sorted(d.glob("*.json")) if is_manifest(_read_json(p))]
        if mans:
            out.append((d, mans))
    return out


def is_manifest(data) -> bool:
    return isinstance(data, dict) and "design" in data and isinstance(data.get("games"), list)


def mined_records(run_dir: Path) -> dict:
    """{(game folder name, seat): {"file", "result", "lead_r2", "final_me", "final_opp", "rounds", "ended_by"}} from
    the run folder's mined*.json (mine_games --json output), the newest file last; a record without a result never
    replaces one with a result."""
    out: dict = {}
    files = sorted(run_dir.glob("mined*.json"), key=lambda p: (p.stat().st_mtime, p.name))
    for f in files:
        data = _read_json(f)
        games = data.get("games") if isinstance(data, dict) else data
        for g in games if isinstance(games, list) else []:
            if not isinstance(g, dict) or not g.get("seat"):
                continue
            folder = Path(str(g.get("game") or "").replace("\\", "/").rsplit("/", 1)[0]).name
            th = g.get("through") or {}
            rec = {
                "file": f.name,
                "result": th.get("result"),
                "lead_r2": (g.get("scalars") or {}).get("mean_lead_r2_on"),
                "final_me": th.get("final_me"),
                "final_opp": th.get("final_opp"),
                "rounds": th.get("rounds"),
                "ended_by": th.get("ended_by"),
            }
            key = (folder, g["seat"])
            if key in out and out[key]["result"] and not rec["result"]:
                continue
            out[key] = rec
    return out


def game_folder(root: Path, run_dir: Path, g: dict, replays: dict) -> Path | None:
    """The folder a manifest game was played in: a replay naming its id, else its `workdir` under the root, else
    <run>/games/<label>, else <run>/<any folder>/<label> (an abandoned/ folder); None when it was never played."""
    if g.get("id") in replays:
        return replays[g["id"]]
    label = str(g.get("label") or "")
    cands = []
    if g.get("workdir"):
        w = Path(str(g["workdir"]).replace("\\", "/"))
        if not w.is_absolute():
            cands.append(root / w)
    if label:
        cands.append(run_dir / "games" / label)
        cands += sorted(run_dir.glob(f"*/{label}"))
    for c in cands:
        if c.is_dir():
            return c
    return None


def run_replays(run_dir: Path) -> dict:
    """{replayed game id: folder} of the run's folders with a `replay_of` file."""
    out = {}
    for f in sorted(run_dir.glob("*/*/replay_of")):
        try:
            gid = f.read_text(encoding="utf-8").strip()
        except OSError:
            continue
        if gid:
            out[gid] = f.parent
    return out


def seat_result(folder: Path | None) -> dict | None:
    """The game's result from summary_<seat>.json's `over` (status "over"): {winner, mastery, rounds, ended_by}."""
    if folder is None:
        return None
    for s in SEATS:
        data = _read_json(folder / f"summary_{s}.json")
        over = data.get("over") if isinstance(data, dict) else None
        if isinstance(over, dict) and over.get("status") == "over" and isinstance(over.get("mastery"), dict):
            return {
                "winner": over.get("winner"),
                "mastery": {k: over["mastery"].get(k) for k in SEATS},
                "rounds": over.get("round"),
                "ended_by": over.get("reason"),
            }
    return None


def deck_names(folder: Path | None, g: dict) -> dict:
    """Each seat's deck list name: the folder's decks.json, else the manifest's `decks`; "box" for the box deck (and
    for a game whose arguments name no deck seat); None when neither says."""
    data = _read_json(folder / "decks.json") if folder is not None else None
    if not isinstance(data, dict):
        data = g.get("decks") if isinstance(g.get("decks"), dict) else None
    if data is None:
        return {s: ("box" if E.DECK_SEAT_FLAG not in [str(a) for a in g.get("args") or []] else None) for s in SEATS}
    out = {}
    for s in SEATS:
        v = data.get(s)
        out[s] = "box" if v is None else (v.get("name") if isinstance(v, dict) else None)
    return out


class RootFacts:
    """A root's back-filled fingerprint, computed once."""

    def __init__(self, root: Path, frozen: bool):
        self.root = root
        self.frozen = frozen
        self._th = None
        self._done = False

    def backfill(self) -> tuple:
        if not self._done:
            self._th = E.tree_hash(self.root)
            self._done = True
        if self._th is None:
            return None, "unknown"
        return self._th["sha256"], "backfilled_from_tree" if self.frozen else "backfilled_from_tree_may_differ"


def index_root(root, frozen: bool = False, stats: dict | None = None) -> list:
    """The index rows of every manifest game under `root` (see the module text)."""
    root = Path(root).resolve()
    stats = stats if stats is not None else {}
    facts = RootFacts(root, frozen)
    rows = []
    for run_dir, mans in find_runs(root):
        mined = mined_records(run_dir)
        replays = run_replays(run_dir)
        stats.setdefault("runs", []).append(f"{root.name}/{run_dir.name}")
        for mp in mans:
            man = _read_json(mp)
            run = man.get("run") if isinstance(man.get("run"), dict) else None
            code = (run or {}).get("code") or {}
            if code.get("tree_hash"):
                fp, src = code["tree_hash"], "manifest"
            else:
                fp, src = facts.backfill()
            for g in man["games"]:
                try:
                    rows.append(game_row(root, run_dir, mp, g, run, fp, src, mined, replays))
                except (KeyError, TypeError, ValueError) as e:
                    stats.setdefault("unreadable", []).append(f"{_rel(root, mp)} game {g.get('label')}: {e}")
    return rows


def game_row(root, run_dir, mp, g, run, fp, src, mined, replays) -> dict:
    treated = g["plan_seat"]
    other = "player2" if treated == "player1" else "player1"
    folder = game_folder(root, run_dir, g, replays)
    res = seat_result(folder)
    rec_t = mined.get((folder.name, treated)) if folder is not None else None
    rec_o = mined.get((folder.name, other)) if folder is not None else None
    row = {
        "run_id": f"{root.name}/{run_dir.name}",
        "root": root.name,
        "run": run_dir.name,
        "manifest": _rel(root, mp),
        "index": g.get("index"),
        "game_id": g.get("id") or E.game_id(E._row_of(g)),
        "label": g.get("label"),
        "folder": _rel(root, folder) if folder is not None else None,
        "replay": folder is not None and g.get("id") in replays,
        "arm": g.get("arm") or "plan",
        "against": g.get("against") or "control",
        "arm_pairing": g.get("arm_pairing") or E.arm_pairing(g.get("arm"), g.get("against")),
        "options_key": E.game_options_key(g),
        "options": g.get("options") or E.options_text(g.get("arm"), g.get("against"), g.get("args"), treated),
        "options_key_source": "manifest" if g.get("options_key") else "computed_from_args",
        "matchup": g.get("matchup"),
        "seeker_player1": g["seekers"]["player1"],
        "seeker_player2": g["seekers"]["player2"],
        "seed": g.get("seed"),
        "treated_seat": treated,
        "treated_seeker": g["seekers"][treated],
        "code_fingerprint": fp,
        "code_short": fp[:SHORT] if fp else "unknown",
        "fingerprint_source": src,
        "git_commit": ((run or {}).get("code") or {}).get("git_commit"),
        "git_dirty": ((run or {}).get("code") or {}).get("git_dirty"),
        "pilot_model": (run or {}).get("pilot_model") or "unknown",
        "run_created": (run or {}).get("created"),
        "played": folder is not None,
        "finished": False,
        "result_source": None,
        "winner": None,
        "treated_won": None,
        "ended_by": None,
        "mastery_player1": None,
        "mastery_player2": None,
        "rounds": None,
        "treated_margin": None,
        "treated_lead_r2_on": None,
        "mined_file": None,
        "deck_player1": None,
        "deck_player2": None,
    }
    if res is None:
        # the mined record's result (a folder whose summary is gone or unreadable)
        rec = next((r for r in (rec_t, rec_o) if r and r.get("result")), None)
        if rec is not None:
            seat = treated if rec is rec_t else other
            me, opp = rec.get("final_me"), rec.get("final_opp")
            win = {"win": seat, "loss": other if seat == treated else treated}.get(rec["result"])
            res = {
                "winner": win or ("draw" if rec["result"] == "draw" else None),
                "mastery": {seat: me, (other if seat == treated else treated): opp},
                "rounds": rec.get("rounds"),
                "ended_by": rec.get("ended_by"),
            }
            row["result_source"] = "mined"
    elif folder is not None:
        row["result_source"] = "summary"
    if res is not None:
        m = res["mastery"]
        row.update(
            {
                "finished": True,
                "winner": res["winner"],
                "treated_won": res["winner"] == treated if res["winner"] else None,
                "ended_by": res["ended_by"],
                "mastery_player1": m.get("player1"),
                "mastery_player2": m.get("player2"),
                "rounds": res["rounds"],
            }
        )
        if isinstance(m.get(treated), int | float) and isinstance(m.get(other), int | float):
            row["treated_margin"] = m[treated] - m[other]
    if rec_t is not None:
        row["treated_lead_r2_on"] = rec_t.get("lead_r2")
        row["mined_file"] = _rel(root, run_dir / rec_t["file"])
    decks = deck_names(folder, g)
    row["deck_player1"], row["deck_player2"] = decks["player1"], decks["player2"]
    return row


def build(roots: list, frozen=(), out=None, csv_out=None) -> tuple:
    """(rows, stats) over the roots; writes the JSONL (and the CSV) when given."""
    frozen_names = {Path(f).resolve().name for f in frozen}
    stats: dict = {}
    rows = []
    for r in roots:
        rp = Path(r)
        if not rp.is_dir():
            stats.setdefault("unreadable", []).append(f"{rp.name}: no such folder")
            continue
        rows += index_root(rp, rp.resolve().name in frozen_names, stats)
    if out:
        Path(out).parent.mkdir(parents=True, exist_ok=True)
        with open(out, "w", encoding="utf-8", newline="\n") as f:
            for row in rows:
                f.write(json.dumps(row, sort_keys=False) + "\n")
    if csv_out:
        Path(csv_out).parent.mkdir(parents=True, exist_ok=True)
        with open(csv_out, "w", encoding="utf-8", newline="") as f:
            w = csv.DictWriter(f, fieldnames=list(FIELDS))
            w.writeheader()
            for row in rows:
                w.writerow({k: row.get(k) for k in FIELDS})
    return rows, stats


def build_text(rows: list, stats: dict) -> str:
    """Per run: games planned, played, finished, the fingerprint source; then the totals and what was left null."""
    by_run: dict = {}
    for r in rows:
        by_run.setdefault(r["run_id"], []).append(r)
    lines = [f"{'run':32} {'planned':>7} {'played':>6} {'finished':>8} {'lead_r2':>7}  fingerprint"]
    for run_id in sorted(by_run, key=lambda x: (x.split("/")[0], _run_number(x))):
        rs = by_run[run_id]
        srcs = sorted({f"{r['fingerprint_source']} {r['code_short']}" for r in rs})
        lines.append(
            f"{run_id:32} {len(rs):>7} {sum(r['played'] for r in rs):>6} {sum(r['finished'] for r in rs):>8} "
            f"{sum(r['treated_lead_r2_on'] is not None for r in rs):>7}  {'; '.join(srcs)}"
        )
    fin = [r for r in rows if r["finished"]]
    src = {}
    for r in rows:
        src[r["fingerprint_source"]] = src.get(r["fingerprint_source"], 0) + 1
    lines.append(
        f"total: {len(rows)} games in {len(by_run)} runs; {sum(r['played'] for r in rows)} played, {len(fin)} "
        f"finished, {sum(r['played'] and not r['finished'] for r in rows)} played but unfinished"
    )
    lines.append("fingerprints: " + ", ".join(f"{k} {v}" for k, v in sorted(src.items())))
    lines.append(
        f"left null: lead_r2_on for {sum(r['treated_lead_r2_on'] is None for r in fin)} finished game(s) (no mined "
        f"record of the treated seat); result from mined only: {sum(r['result_source'] == 'mined' for r in rows)}"
    )
    for u in stats.get("unreadable") or []:
        lines.append(f"unreadable: {u}")
    return "\n".join(lines)


def _run_number(run_id: str) -> int:
    tail = run_id.rsplit("planeval", 1)[-1]
    return int(tail) if tail.isdigit() else 0


def _mean(xs: list):
    xs = [x for x in xs if isinstance(x, int | float)]
    return round(statistics.mean(xs), 2) if xs else None


def summary_rows(rows: list) -> list:
    """Per (options key, short code fingerprint): runs, planned, played, finished, treated wins, mean margin, mean
    lead from round 2 on (over the finished games)."""
    groups: dict = {}
    for r in rows:
        groups.setdefault((r["options_key"], r["code_short"]), []).append(r)
    out = []
    for (key, code), rs in sorted(groups.items()):
        fin = [r for r in rs if r["finished"]]
        out.append(
            {
                "options_key": key,
                "code": code,
                "source": ",".join(sorted({r["fingerprint_source"] for r in rs})),
                "runs": ",".join(sorted({r["run_id"] for r in rs}, key=_run_number)),
                "planned": len(rs),
                "played": sum(r["played"] for r in rs),
                "finished": len(fin),
                "treated_wins": sum(bool(r["treated_won"]) for r in fin),
                "mean_margin": _mean([r["treated_margin"] for r in fin]),
                "mean_lead_r2_on": _mean([r["treated_lead_r2_on"] for r in fin]),
            }
        )
    return out


def summary_text(rows: list) -> str:
    head = f"{'options_key':44} {'code':12} {'planned':>7} {'played':>6} {'fin':>4} {'t.wins':>6} {'margin':>7} {'lead2':>6}"
    lines = [head]
    for s in summary_rows(rows):
        lines.append(
            f"{s['options_key']:44} {s['code']:12} {s['planned']:>7} {s['played']:>6} {s['finished']:>4} "
            f"{s['treated_wins']:>6} {str(s['mean_margin']):>7} {str(s['mean_lead_r2_on']):>6}  {s['runs']} "
            f"[{s['source']}]"
        )
    return "\n".join(lines)


def read_index(path) -> list:
    with open(path, encoding="utf-8") as f:
        return [json.loads(line) for line in f if line.strip()]


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    sub = ap.add_subparsers(dest="cmd", required=True)
    b = sub.add_parser("build", help="index every planeval run under the roots")
    b.add_argument("--root", action="append", required=True, help="a repo checkout or copy (repeat)")
    b.add_argument(
        "--frozen",
        action="append",
        default=[],
        help="a root frozen with its runs (a copy): its back-filled fingerprint is the run's (repeat)",
    )
    b.add_argument("--out", required=True, help="the index (JSON lines)")
    b.add_argument("--csv", default=None, help="the index as CSV too")
    s = sub.add_parser("summary", help="the games grouped by options key and code fingerprint")
    s.add_argument("--index", required=True)
    s.add_argument("--json", action="store_true")
    args = ap.parse_args(argv)
    sys.stdout.reconfigure(encoding="utf-8")
    if args.cmd == "build":
        rows, stats = build(args.root, args.frozen, args.out, args.csv)
        print(build_text(rows, stats))
        return 0
    rows = read_index(args.index)
    print(json.dumps(summary_rows(rows), indent=1) if args.json else summary_text(rows))
    return 0


if __name__ == "__main__":
    sys.exit(main())
