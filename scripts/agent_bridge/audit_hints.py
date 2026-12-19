"""Agent bridge: replay recorded console games through the hint registry (core.HINTS) and report, per hint, how often
it would fire per game and what the pilot did next. It measures whether the model NEEDS a hint, not whether it obeys.

    python scripts/agent_bridge/audit_hints.py <game folder> [<game folder> ...] [--json out.json]

A game folder is a headless console game's record (serve / start_game's workdir): req/<n>.json (each request the
bridge sent the game side) and out/<n>.txt (its answer); or a TTS mod game's views.jsonl (AGENT_BRIDGE_RECORD_VIEWS=1:
the decisions and views only). The decisions and the views the bridge read are in it, so each
hint is run on each (decision, view) pair as the live bridge would, alone (one Core per hint, every other hint off:
its own edge-triggered fires, no competition for the reply budget). The `deck enemy` answer is in a record only when
the pilot asked for it; otherwise the audit answers with the enemy Seeker's printed standard list, every copy still to
come (an upper bound: the record has no piles), and says so.

Per fire it reads what followed:
  - a play: did the pilot take that line in the same activation (the play's verb in an answered option's label)?
    "missed" = it did not; a hint the pilot already takes unprompted is not needed;
  - a risk: did the loss it names follow within the round (the unit it names gone from the next views of the round)?
    Hints with no such loss to read are reported as fires only.

docs/dev/agent_hints.md, "The audit".
"""

from __future__ import annotations

import argparse
import collections
import copy
import json
import os
import re
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE / "tests"))

# a play's verb in an answered option's label (lower case), per play hint
PLAY_VERBS = {
    "proxy_attack": ("skill spirit master",),
    "heal_burst": ("cast somber surrender",),
    "pact_line": ("cast pact of demise",),
}
# a risk's loss: the unit the fact names is gone within the round (key index of the unit code in the fact key)
RISK_UNIT = {"low_health": 0, "lone_engager": 0, "husk_lands": 0}


def _num_key(p: Path) -> int:
    return int(p.stem)


def load_game(folder: Path) -> list:
    """The record in order: [(op, request, answer)]."""
    out = []
    for req in sorted((folder / "req").glob("*.json"), key=_num_key):
        n = req.stem
        ans = folder / "out" / f"{n}.txt"
        try:
            r = json.loads(req.read_text(encoding="utf-8"))
            a = json.loads(ans.read_text(encoding="utf-8")) if ans.exists() else None
        except ValueError:
            continue
        out.append((r.get("op"), r, a))
    return out


def seats(folder: Path) -> tuple[str | None, str | None]:
    """(the piloted seat's Seeker key, the enemy's) from decisions.jsonl's first row (p1 / p2 / me)."""
    f = folder / "decisions.jsonl"
    if not f.exists():
        return None, None
    try:
        row = json.loads(f.read_text(encoding="utf-8").split("\n", 1)[0])
    except ValueError:
        return None, None
    me = row.get("me") or "player1"
    p1, p2 = str(row.get("p1") or "").split(":")[0], str(row.get("p2") or "").split(":")[0]
    return (p1, p2) if me == "player1" else (p2, p1)


def standard_piles(enemy: str | None) -> dict:
    import decks

    deck = decks.TAGS["decks"].get(enemy or "") or {}
    return {
        "piles": True,
        "standard": True,
        "cards": [{"card": c, "n": n, "left": n} for c, n in deck.items()],
        "reuse": [],
        "_assumed": True,
    }


class _Rec:
    """A stand-in adapter: the replay's `deck enemy` answer."""

    def __init__(self):
        self.deck = {}

    def query(self, op, **kw):
        return self.deck if op == "deck" else {}


def audit_game(folder: Path) -> dict:
    os.environ["AGENT_BRIDGE_STRATEGY"] = "1"  # the per-Seeker layer on (off by default)
    import core as C

    mine, enemy = seats(folder)
    rec = load_game(folder)
    # the decisions shown, each with the view read after it, and the answers given to it
    steps: list = []
    cur = None
    deck_answer = None
    for op, r, a in rec:
        if op == "decision" and isinstance(a, dict) and a.get("status") == "decision":
            cur = {"d": a, "v": None, "answers": []}
            steps.append(cur)
        elif op == "answer" and isinstance(a, dict):
            if cur is not None and r.get("id") == cur["d"].get("id"):
                o = next((x for x in cur["d"].get("options") or [] if x.get("code") == r.get("code")), {})
                cur["answers"].append(str(o.get("label") or r.get("value") or "").lower())
            nxt = a.get("next")
            if isinstance(nxt, dict) and nxt.get("status") == "decision":
                cur = {"d": nxt, "v": None, "answers": []}
                steps.append(cur)
        elif op == "view" and isinstance(a, dict) and isinstance(a.get("view"), dict) and cur is not None:
            if cur["v"] is None:
                cur["v"] = a["view"]
        elif op == "deck" and (r.get("name") == "enemy" or r.get("side") == "enemy") and isinstance(a, dict):
            deck_answer = a
    if not rec:
        # a TTS mod game's record (AGENT_BRIDGE_RECORD_VIEWS=1): views*.jsonl, one {d, v} per decision shown; the
        # answers are not in it, so the plays' "taken" reads nothing there
        for f in sorted(folder.glob("views*.jsonl")):
            for line in f.read_text(encoding="utf-8").splitlines():
                try:
                    row = json.loads(line)
                except ValueError:
                    continue
                steps.append({"d": row.get("d") or {}, "v": row.get("v"), "answers": []})
    steps = [s for s in steps if s["v"] is not None]
    assumed = deck_answer is None
    piles = deck_answer or standard_piles(enemy)
    result: dict = {"game": folder.name, "seeker": mine, "enemy": enemy, "views": len(steps), "piles_assumed": assumed}
    per: dict = {}
    for name, h in C.HINTS.items():
        os.environ["AGENT_BRIDGE_HINTS_OFF"] = ",".join(n for n in C.HINTS if n != name)
        try:
            ad = _Rec()
            ad.deck = piles
            core = C.Core(ad)
            core.strategy = True
            fires = []
            for i, s in enumerate(steps):
                d, v = s["d"], copy.deepcopy(s["v"])
                core._view_lines(v)
                before = dict(core.hint_counts)
                core._hint_lines(d, v)
                if core.hint_counts.get(name, 0) > before.get(name, 0):
                    keys = [
                        k for k, st in core.hint_state.items() if k[0] == name and st.get("round") == v.get("round")
                    ]
                    fires.append((i, keys[-1] if keys else (name,)))
        finally:
            os.environ.pop("AGENT_BRIDGE_HINTS_OFF", None)
        row = {"kind": h.kind, "group": h.group, "fires": len(fires)}
        if name in PLAY_VERBS:
            took = 0
            for i, _k in fires:
                rnd = steps[i]["v"].get("round")
                unit = steps[i]["d"].get("unit")
                act = []
                for s in steps[i:]:
                    if s["v"].get("round") != rnd or (s["d"].get("type") == "action_select_unit" and s is not steps[i]):
                        break
                    if unit and s["d"].get("unit") not in (None, unit):
                        break
                    act += s["answers"]
                took += any(a.startswith(PLAY_VERBS[name]) for a in act)
            row.update({"taken": took, "missed": len(fires) - took})
        elif name in RISK_UNIT:
            lost = 0
            for i, k in fires:
                uid = k[1 + RISK_UNIT[name]] if len(k) > 1 + RISK_UNIT[name] else None
                rnd = steps[i]["v"].get("round")
                later = [s["v"] for s in steps[i + 1 :] if s["v"].get("round") in (rnd, (rnd or 0) + 1)]
                gone = bool(later) and not any(
                    str(u.get("id")) == uid and (u.get("hp") or 0) > 0 for u in later[-1].get("units") or []
                )
                lost += gone
            row.update({"loss_followed": lost})
        elif name == "one_defeat_to_40":
            # the side the fact names reached the win total by the views of that round or the next
            reached = 0
            for i, k in fires:
                side = k[1] if len(k) > 1 else "risk"
                rnd = steps[i]["v"].get("round")
                win = steps[i]["v"].get("win_at") or 40
                later = [s["v"] for s in steps[i + 1 :] if s["v"].get("round") in (rnd, (rnd or 0) + 1)]
                who = "opp" if side == "risk" else "me"
                reached += any(((x.get(who) or {}).get("mastery") or 0) >= win for x in later)
            row.update({"loss_followed": reached})
        elif name == "self_damage_reach":
            # the amount chosen at that prompt is one the line names (it leaves the unit at or below the smallest
            # enemy no-roll damage)
            into = 0
            for i, _k in fires:
                lines = core._hint_self_damage_reach(steps[i]["d"], copy.deepcopy(steps[i]["v"])) or []
                m = re.search(r"amounts of (\d+) or more", lines[0][2] if lines else "")
                cut = int(m.group(1)) if m else None
                amt = [int(x) for a_ in steps[i]["answers"] for x in re.findall(r"^amount (\d+)", a_)]
                into += bool(cut and amt and max(amt) >= cut)
            row.update({"loss_followed": into})
        per[name] = row
    result["hints"] = per
    return result


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("folders", nargs="+")
    ap.add_argument("--json", default=None)
    a = ap.parse_args(argv)
    games = [audit_game(Path(f)) for f in a.folders]
    tot: dict = collections.defaultdict(lambda: collections.Counter())
    for g in games:
        for n, r in g["hints"].items():
            for k, x in r.items():
                if isinstance(x, int):
                    tot[n][k] += x
    print(
        f"{len(games)} games; piles assumed (no `deck enemy` in the record) in {sum(g['piles_assumed'] for g in games)}"
    )
    for n, c in tot.items():
        extra = " ".join(f"{k} {c[k]}" for k in ("taken", "missed", "loss_followed") if k in c)
        print(f"{n:22} fires {c['fires']:3} ({c['fires'] / max(1, len(games)):.1f}/game) {extra}")
    if a.json:
        Path(a.json).write_text(json.dumps(games, indent=1), encoding="utf-8")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
