"""Agent bridge regression probes: recorded engine payloads, replayed through today's renderer.

Two-seat console games record every request the bridge sent the game side and the game side's JSON reply
(`<game>/req/<n>.json`, `<game>/out/<n>.txt`). Those replies ARE the payloads core.py renders: a decision (from a
`decision` request, or the `next` of an `answer` reply, whose own events come with it) and the `view` the core read
for it. The agent trails (`agent_trail_<seat>.jsonl`) hold only the rendered replies, not the payloads, and a mod game
(live02) recorded nothing else: its decision types are read from the reply headers, for coverage only.

    python scripts/agent_bridge/record_fixtures.py extract [--games v41 v42 v43 v44] [--trail-only live02]
        rebuild tests/fixtures/recorded_prompts.json.xz from scripts/cache/bridge_games (untracked; needed once)
    python scripts/agent_bridge/record_fixtures.py golden
        rewrite the golden replies and the reply budgets from today's renderer (same as AGENT_BRIDGE_REGOLD=1 with
        the two probe tests)
    python scripts/agent_bridge/record_fixtures.py table [--top 25]
        the size table of today's renderer over the recorded game sequences: the biggest reply types and the biggest
        line kinds with their share of the characters; with the cache present, the recorded trails' table too
    python scripts/agent_bridge/record_fixtures.py show <fixture id> [full|update]
        print one fixture's rendered reply

The replay (`TapeAdapter`) serves one recorded decision and its view; every other adapter call is answered the way a
busy game answers it (an answer is taken and the game "goes on", a query reads {"error": "the game is busy"}). Only
wait_for_turn replies are replayed: an act reply's plan outcome needs the game side to move.
"""

from __future__ import annotations

import argparse
import collections
import copy
import json
import lzma
import re
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
from adapter import GameAdapter  # noqa: E402
from core import Core  # noqa: E402

GAMES = HERE.parents[0] / "cache" / "bridge_games"
FIXTURES = HERE / "tests" / "fixtures"
PROMPTS = FIXTURES / "recorded_prompts.json.xz"
GOLDEN = FIXTURES / "recorded_golden.json.xz"
BUDGET = FIXTURES / "reply_budget.json"
DEFAULT_GAMES = ("v41", "v42", "v43", "v44")
TRAIL_ONLY = ("live02",)
# the whole-seat sequences pinned for the per-step figure (the shortest complete games: v44 4 rounds, v43 8)
SEQUENCES = (("v44", "player1"), ("v43", "player2"))
PER_TYPE = 2  # examples kept per decision type (more where a payload feature is seen nowhere else)
HEADROOM = 1.10  # a budget is the measured size plus this headroom
REGEN_ENV = "AGENT_BRIDGE_REGOLD"
OTHER = {"player1": "player2", "player2": "player1"}
DECISION_HEAD = re.compile(r"(?m)^DECISION #\d+ (\S+)")


# ---------------------------------------------------------------------------------------------- reading the cache
def _load_rows(game: Path) -> list:
    """(n, request, reply) of one recorded game, in request order."""
    rows = []
    for rq in (game / "req").glob("*.json"):
        n = int(rq.stem)
        out = game / "out" / f"{n}.txt"
        if not out.exists():
            continue
        js = [ln for ln in out.read_text(encoding="utf-8", errors="replace").strip().splitlines() if ln.startswith("{")]
        if not js:
            continue
        rows.append((n, json.loads(rq.read_text(encoding="utf-8")), json.loads(js[-1])))
    rows.sort(key=lambda r: r[0])
    return rows


def _hand_names(view: dict) -> list:
    return [str(c.get("card")) for c in ((view or {}).get("me") or {}).get("hand") or [] if c.get("card")]


def seat_steps(game: Path) -> dict:
    """seat -> its recorded steps in order: {"n", "decision", "view", "secret"}. A decision is paired with the first
    view the seat read after it (the one the core rendered it with), once per decision id; `secret` is the opponent's hand at that moment
    (its own latest view) less every name this seat's payload holds (a card both hands hold, a card played)."""
    rows = _load_rows(game)
    pend: dict = {}
    hand: dict = {}
    last_view: dict = {}
    steps: dict = collections.defaultdict(list)
    done: dict = collections.defaultdict(set)  # seat -> decision ids already paired (a decision read again is skipped)

    def add(seat, n0, d, v, view_from=None) -> None:
        if d.get("id") in done[seat]:
            return
        done[seat].add(d.get("id"))
        blob = json.dumps(d) + json.dumps(v)
        secret = sorted({c for c in hand.get(OTHER.get(seat), []) if c not in blob})
        st = {"n": n0, "decision": d, "view": v, "secret": secret}
        if view_from:
            st["view_from"] = view_from
        steps[seat].append(st)

    for n, req, r in rows:
        seat = req.get("seat")
        op = req.get("op")
        got = None
        if op == "decision":
            got = dict(r)
        elif op == "answer" and isinstance(r.get("next"), dict):
            got = dict(r["next"])
            # the answer's own events reach the seat with the next decision (core._deliver / adapter in-flight)
            got["events"] = (r.get("events") or []) + (got.get("events") or [])
        if got is not None and got.get("status") == "decision":
            if seat in pend and pend[seat][1].get("id") != got.get("id") and seat in last_view:
                # a decision the bridge answered without reading a view (a routine one): the seat's last view
                n0, d = pend.pop(seat)
                add(seat, n0, d, last_view[seat], view_from="earlier")
            pend[seat] = (n, got)
        if op == "view" and isinstance(r.get("view"), dict):
            v = r["view"]
            if seat in pend:
                n0, d = pend.pop(seat)
                add(seat, n0, d, v)
            hand[seat] = _hand_names(v)
            last_view[seat] = v
    return dict(steps)


def trail_types(path: Path) -> collections.Counter:
    """The decision types a trail's replies show (their DECISION headers)."""
    c: collections.Counter = collections.Counter()
    for ln in path.read_text(encoding="utf-8").splitlines():
        try:
            row = json.loads(ln)
        except ValueError:
            continue
        for m in DECISION_HEAD.finditer(str(row.get("reply") or "")):
            c[m.group(1)] += 1
    return c


def _features(d: dict) -> set:
    """The payload shapes a decision exercises (its keys, its options' keys, marked event lines)."""
    f = {f"d:{k}" for k in d}
    for o in d.get("options") or []:
        f |= {f"o:{k}" for k in o}
    for e in d.get("events") or []:
        s = str(e)
        for tag, pat in (
            ("private", r"^\[private "),
            ("opp", r"^\[OPP\] "),
            ("undo", r"^Undo no longer"),
            ("invalid", r"^Invalid move"),
            ("swift", r"^\[swift\] "),
            ("spell", r"^\[spell\] "),
        ):
            if re.match(pat, s):
                f.add(f"e:{tag}")
    if isinstance(d.get("stakes"), dict):
        f |= {f"st:{k}" for k in d["stakes"]}
    return f


def select(per_seat: dict, game: str) -> list:
    """A compact set: PER_TYPE examples of each decision type (the largest payload, then the one adding the most
    payload features), then any step that adds a feature no kept one has."""
    flat = []
    for seat, steps in per_seat.items():
        for i, st in enumerate(steps):
            flat.append((seat, i, st))
    by_type: dict = collections.defaultdict(list)
    for x in flat:
        by_type[str(x[2]["decision"].get("type"))].append(x)
    keep, seen = [], set()
    for _ty, xs in sorted(by_type.items()):
        big = max(xs, key=lambda x: len(json.dumps(x[2]["decision"])))
        picks = [big]
        f0 = _features(big[2]["decision"])
        rest = [x for x in xs if x is not big]
        if rest and PER_TYPE > 1:
            nxt = max(rest, key=lambda x: (len(_features(x[2]["decision"]) - f0), x[2]["n"]))
            if _features(nxt[2]["decision"]) - f0 or len(xs) > 3:
                picks.append(nxt)
        for p in picks:
            keep.append(p)
            seen |= _features(p[2]["decision"])
    for x in sorted(flat, key=lambda x: x[2]["n"]):
        new = _features(x[2]["decision"]) - seen
        if new:
            keep.append(x)
            seen |= _features(x[2]["decision"])
    out = []
    for seat, i, st in keep:
        prev = per_seat[seat][i - 1] if i else None  # the update render renders the step before first
        ty = str(st["decision"].get("type"))
        out.append(
            {
                "id": f"{game}-{seat[-1]}-n{st['n']}-{ty.replace(':', '.')}",
                "game": game,
                "seat": seat,
                "two_seat": True,
                "type": ty,
                "decision": st["decision"],
                "view": st["view"],
                "secret": st["secret"],
                **({"view_from": st["view_from"]} if st.get("view_from") else {}),
                "prev": {"decision": prev["decision"], "view": prev["view"]} if prev else None,
            }
        )
    return out


def planted(fixtures: list) -> list:
    """Defence in depth: the Lua side already drops these lines before they reach the bridge (no recorded payload
    holds one), so three copies of real payloads carry them, planted, for the core's own filters to drop:
    an opponent's answer to a hand-gated prompt (HIDDEN_OPP_LINE), a line marked private for the OTHER seat
    (PRIVATE_LINE), and the built-in bot's "planned E2" plan marker in an option label (PLANNED)."""
    out = []
    base = next((f for f in fixtures if f["type"] == "action_choose_action" and f["decision"].get("options")), None)
    if base is None:
        return out
    other = OTHER[base["seat"]]
    for tag, mutate in (
        (
            "opp_gated",
            # (not a cast: a cast step is held by _seat_lines' cast hold too, which would shadow this filter)
            lambda d: d.setdefault("events", []).append("[OPP] call_the_fallen -> decline (Planted Secret Swift)"),
        ),
        (
            "private_other",
            lambda d: d.setdefault("events", []).append(
                f"[private {other}] PLANTED: the enemy looks at your hand: Planted Secret Card"
            ),
        ),
        (
            "planned_label",
            lambda d: d["options"][0].update(label=str(d["options"][0].get("label")) + " (planned E2)"),
        ),
    ):
        f = copy.deepcopy(base)
        mutate(f["decision"])
        f["id"] = f"planted-{tag}-{base['id']}"
        f["planted"] = tag
        f["secret"] = sorted(set(f["secret"]) | {"Planted Secret Swift", "Planted Secret Card"})
        out.append(f)
    return out


def extract(games, trail_only, out: Path = PROMPTS) -> dict:
    fixtures, sequences, seen, trail_seen = [], [], collections.Counter(), {}
    for g in games:
        per = seat_steps(GAMES / g)
        for steps in per.values():
            seen.update(str(s["decision"].get("type")) for s in steps)
        fixtures += select(per, g)
        for sg, ss in SEQUENCES:
            if sg == g and ss in per:
                sequences.append(
                    {
                        "game": g,
                        "seat": ss,
                        "two_seat": True,
                        # the steps the recorded core rendered (a view read for them): a plan's inner steps are not
                        "steps": [
                            {"decision": s["decision"], "view": s["view"]} for s in per[ss] if not s.get("view_from")
                        ],
                    }
                )
    fixtures += planted(fixtures)
    for g in trail_only:
        for p in sorted((GAMES / g).glob("agent_trail*.jsonl")):
            trail_seen[f"{g}/{p.name}"] = dict(trail_types(p))
    data = {
        "format": 1,
        "about": "recorded engine payloads (decision + the view it was rendered with); record_fixtures.py extract",
        "games": list(games),
        "types_seen": dict(sorted(seen.items())),
        "trail_only_types": trail_seen,
        "fixtures": fixtures,
        "sequences": sequences,
    }
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_bytes(lzma.compress(json.dumps(data, sort_keys=True).encode("utf-8"), preset=9 | lzma.PRESET_EXTREME))
    return data


# ---------------------------------------------------------------------------------------------- the replay
class TapeAdapter(GameAdapter):
    """One recorded decision and its view at a time (`put`). An answer is taken (the game then 'goes on': waiting);
    a query reads as a busy game; every call is logged."""

    def __init__(self):
        self.d: dict | None = None
        self.v: dict = {}
        self.taken = False
        self.answers: list = []
        self.queries: list = []

    def put(self, d: dict, v: dict) -> None:
        self.d, self.v, self.taken = copy.deepcopy(d), v, False

    def start(self) -> None:
        pass

    def decision(self, timeout_s: float = 50.0) -> dict:
        if self.d is None or self.taken:
            return {"status": "waiting"}
        return copy.deepcopy(self.d)

    def answer(self, dec_id, code=None, value=None, timeout_s: float = 50.0, auto=None) -> dict:
        self.taken = True
        self.answers.append({"id": dec_id, "code": code, "value": value, "auto": auto})
        return {"delivered": code or "value", "events": [], "next": {"status": "waiting"}}

    def view(self, active=None, full: bool = False) -> dict:
        return copy.deepcopy(self.v)

    def query(self, op: str, **kw) -> dict:
        self.queries.append((op, kw))
        return {"error": "the game is busy"}

    def stop(self) -> None:
        pass


def new_core(seat: str, two_seat: bool = True, strategy: bool = False) -> Core:
    # the goldens are the strategy layer's OFF state (byte-identical to the connector without it); its ON state has
    # its own tests (tests/test_strategy.py)
    core = Core(TapeAdapter(), two_seat=two_seat)
    core.seat = seat
    core.strategy = strategy
    return core


def render_full(fx: dict) -> tuple[str, list]:
    """The decision as a fresh seat's first reply (a full view). (reply, the answers the bridge sent itself)."""
    core = new_core(fx["seat"], fx.get("two_seat", True))
    core.adapter.put(fx["decision"], fx["view"])
    return core.wait_for_turn(1.0), core.adapter.answers


def render_update(fx: dict) -> tuple[str, list]:
    """The decision as an update: the seat's step before it rendered first (discarded), then this one."""
    core = new_core(fx["seat"], fx.get("two_seat", True))
    if fx.get("prev"):
        core.adapter.put(fx["prev"]["decision"], fx["prev"]["view"])
        core.wait_for_turn(1.0)
    core.adapter.put(fx["decision"], fx["view"])
    n0 = len(core.adapter.answers)
    return core.wait_for_turn(1.0), core.adapter.answers[n0:]


def render_sequence(seq: dict) -> list:
    """Every recorded decision of one seat's game through one core, in order: [(type, reply, the answers the bridge
    sent itself for it: empty when it was shown)]."""
    core = new_core(seq["seat"], seq.get("two_seat", True))
    out = []
    for st in seq["steps"]:
        core.adapter.put(st["decision"], st["view"])
        n0 = len(core.adapter.answers)
        text = core.wait_for_turn(1.0)
        out.append((str(st["decision"].get("type")), text, core.adapter.answers[n0:]))
    return out


def load(path: Path = PROMPTS) -> dict:
    return json.loads(lzma.decompress(path.read_bytes()).decode("utf-8"))


def load_golden(path: Path = GOLDEN) -> dict:
    if not path.exists():
        return {}
    return json.loads(lzma.decompress(path.read_bytes()).decode("utf-8"))


def type_key(ty: str) -> str:
    """A decision type for the budgets: the placement and drop prompts' piece suffix folded
    (turn:placement:terrain_3 -> turn:placement)."""
    parts = str(ty).split(":")
    return ":".join(parts[:2]) if parts[0] == "turn" else str(ty)


# ---------------------------------------------------------------------------------------------- measuring
# the reply's line kinds for the size table: a line's leading tag, else its shape
LINE_KINDS = (
    ("STATS (a unit's stats again)", re.compile(r"^STATS ")),
    ("ABOUT", re.compile(r"^ABOUT ")),
    ("UNIT LINE (full view)", re.compile(r"^[ME]\d+ \S")),
    ("HEAD (R.. phase | you ...)", re.compile(r"^R\d+ \w")),
    ("ROUND MARKER", re.compile(r"^=== ROUND")),
    ("OPTION TEXT rows", re.compile(r"^  \S[^:]*: ")),
    ("EVENTS rows", re.compile(r"^  ")),
    ("DECISION head", re.compile(r"^DECISION #")),
    ("STATUS", re.compile(r"^STATUS:")),
)
TAG = re.compile(r"^(!!! [A-Z][A-Z ]+|[A-Z][A-Z0-9 +()/,-]{2,}?)(?::| \(|$)")


def line_kind(ln: str) -> str:
    for name, pat in LINE_KINDS:
        if pat.match(ln):
            return name
    m = TAG.match(ln)
    if m and m.group(1).strip().upper() == m.group(1).strip():
        return m.group(1).strip()
    return "other"


def size_table(replies: list, top: int = 25) -> str:
    """replies: [(type, text)]. The biggest reply types and line kinds, with their share of all characters."""
    total = sum(len(t) for _, t in replies) or 1
    by_type: dict = collections.defaultdict(lambda: [0, 0, 0])
    kinds: dict = collections.defaultdict(lambda: [0, 0])
    for ty, text in replies:
        b = by_type[type_key(ty)]
        b[0] += 1
        b[1] += len(text)
        b[2] = max(b[2], len(text))
        cur = None
        for ln in text.split("\n"):
            k = line_kind(ln)
            if k == "EVENTS rows" and cur == "OPTION TEXT":
                k = "OPTION TEXT rows"
            if not ln.startswith("  "):
                cur = k
            kinds[k][0] += 1
            kinds[k][1] += len(ln) + 1
    out = [
        f"{len(replies)} replies, {total} chars (~{total // 4} tokens), {total / max(1, len(replies)):.0f} chars a reply"
    ]
    out.append("")
    out.append(f"{'reply type':38} {'n':>4} {'chars':>8} {'mean':>6} {'max':>6} {'share':>6}")
    for ty, (n, s, mx) in sorted(by_type.items(), key=lambda x: -x[1][1])[:top]:
        out.append(f"{ty[:38]:38} {n:>4} {s:>8} {s // n:>6} {mx:>6} {100 * s / total:>5.1f}%")
    out.append("")
    out.append(f"{'line kind':38} {'lines':>5} {'chars':>8} {'share':>6}")
    for k, (n, s) in sorted(kinds.items(), key=lambda x: -x[1][1])[:top]:
        out.append(f"{k[:38]:38} {n:>5} {s:>8} {100 * s / total:>5.1f}%")
    # the same line again in a later reply of the game: what a repeat costs (every copy after the first)
    again: collections.Counter = collections.Counter()
    for _, text in replies:
        again.update(ln for ln in text.split("\n") if len(ln) > 40)
    rep = sorted(((n - 1) * (len(ln) + 1), n, ln) for ln, n in again.items() if n > 1)[::-1]
    out.append("")
    out.append(f"repeated lines (the same text in more than one reply): {sum(r[0] for r in rep)} chars of repeats")
    out.append(f"{'repeat chars':>12} {'times':>5} {'share':>6}  line")
    for cost, n, ln in rep[: max(5, top // 2)]:
        out.append(f"{cost:>12} {n:>5} {100 * cost / total:>5.1f}%  {ln[:90]}")
    return "\n".join(out)


def measure(data: dict) -> dict:
    """Today's renderer over the fixture set: the golden texts and the sizes the budgets pin."""
    golden: dict = {}
    sizes: dict = collections.defaultdict(lambda: {"full": 0, "update": 0})
    for fx in data["fixtures"]:
        full, _ = render_full(fx)
        upd, _ = render_update(fx)
        golden[fx["id"]] = {"full": full, "update": upd}
        if fx.get("planted"):
            continue
        k = sizes[type_key(fx["type"])]
        k["full"] = max(k["full"], len(full))
        k["update"] = max(k["update"], len(upd))
    seqs = {}
    for seq in data["sequences"]:
        rows = render_sequence(seq)
        shown = [(ty, t) for ty, t, auto in rows if not auto]
        total = sum(len(t) for _, t in shown)
        key = f"{seq['game']}-{seq['seat']}"
        golden["seq:" + key] = [t for _, t, _ in rows]
        seqs[key] = {"steps": len(shown), "chars": total, "per_step": round(total / max(1, len(shown)), 1)}
    return {"golden": golden, "sizes": dict(sizes), "sequences": seqs}


def budgets(m: dict) -> dict:
    def up(x) -> int:
        return int(x * HEADROOM + 0.999)

    return {
        "headroom": HEADROOM,
        "about": "max rendered chars per decision type (full: a fresh seat's reply; update: after the step before), "
        "+10%; tokens ~ chars / 4. Regenerate: AGENT_BRIDGE_REGOLD=1 or record_fixtures.py golden",
        "types": {k: {"full": up(v["full"]), "update": up(v["update"])} for k, v in sorted(m["sizes"].items())},
        "measured": {k: dict(v) for k, v in sorted(m["sizes"].items())},
        "sequences": {
            k: {"per_step": round(v["per_step"] * HEADROOM, 1), "chars": up(v["chars"]), "measured": v}
            for k, v in sorted(m["sequences"].items())
        },
    }


def write_golden(data: dict | None = None) -> dict:
    data = data or load()
    m = measure(data)
    GOLDEN.write_bytes(lzma.compress(json.dumps(m["golden"], sort_keys=True).encode("utf-8"), preset=9))
    BUDGET.write_text(json.dumps(budgets(m), indent=1, sort_keys=True) + "\n", encoding="utf-8")
    return m


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    sub = ap.add_subparsers(dest="cmd", required=True)
    ex = sub.add_parser("extract")
    ex.add_argument("--games", nargs="*", default=list(DEFAULT_GAMES))
    ex.add_argument("--trail-only", nargs="*", default=list(TRAIL_ONLY))
    sub.add_parser("golden")
    tb = sub.add_parser("table")
    tb.add_argument("--top", type=int, default=25)
    sh = sub.add_parser("show")
    sh.add_argument("id")
    sh.add_argument("kind", nargs="?", default="update", choices=("full", "update"))
    a = ap.parse_args(argv)
    if a.cmd == "extract":
        data = extract(a.games, a.trail_only)
        print(
            f"{len(data['fixtures'])} fixtures, {len(data['types_seen'])} decision types, {PROMPTS.stat().st_size} bytes"
        )
        m = write_golden(data)
        print(f"golden {GOLDEN.stat().st_size} bytes, budgets {BUDGET.stat().st_size} bytes; {m['sequences']}")
    elif a.cmd == "golden":
        m = write_golden()
        print(f"golden and budgets rewritten; sequences {m['sequences']}")
    elif a.cmd == "show":
        fx = next(f for f in load()["fixtures"] if f["id"] == a.id)
        print((render_full if a.kind == "full" else render_update)(fx)[0])
    else:
        data = load()
        for seq in data["sequences"]:
            rows = [(ty, t) for ty, t, auto in render_sequence(seq) if not auto]
            print(f"== today's renderer, {seq['game']} {seq['seat']} (wait replies of every recorded decision)")
            print(size_table(rows, a.top))
            print()
        if GAMES.exists():
            for g, seat in SEQUENCES:
                p = GAMES / g / f"agent_trail_{seat}.jsonl"
                if not p.exists():
                    continue
                rows = []
                for ln in p.read_text(encoding="utf-8").splitlines():
                    r = json.loads(ln)
                    if r.get("kind") in ("wait_for_turn", "act") and r.get("reply"):
                        m = DECISION_HEAD.search(r["reply"])
                        rows.append((f"{r['kind']}:{m.group(1) if m else '-'}", r["reply"]))
                print(f"== as recorded, {g} {seat} trail (wait_for_turn + act replies, the renderer of that day)")
                print(size_table(rows, a.top))
                print()
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
