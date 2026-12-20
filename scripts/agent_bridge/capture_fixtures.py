"""Agent bridge: capture REAL views for the hint tests (tests/fixtures/strategy_real.json.xz), and rebuild that file.

    python scripts/agent_bridge/capture_fixtures.py capture --seeker griza --bot polinore --seeds 7,11 \
        --seat player1 --out <dir>/cap_griza_p1.json
    python scripts/agent_bridge/capture_fixtures.py build <dir>/cap_griza_p1.json [<more capture files> ...]

`capture` plays headless console games in this process (no port, no TTS: the play console, scripts/play_console)
with a simple driver (the first option that is not a pass; Pact of Demise and Somber Surrender once a game when
offered) and keeps, for each situation in SITUATIONS, the first decision that shows it: the decision, the view the
bridge read for it and the game side's own `deck enemy` answer. A seat's key ends in "_p2" for player2. Files are
merged: an existing capture keeps its situations.

`build` writes the fixture: every captured situation (the first file to hold a key wins), plus one recorded setup
prompt (tests/fixtures/recorded_prompts.json.xz), each with the lines EVERY hint gives on it alone (HINTS, the
strategy switch on; the lookups' pointer, core.LOOKUP_HINT_ROWS, with the lookups on). Read the printed lines before
keeping the file: they are what the tests then pin.

docs/dev/agent_hints.md, "Adding a Seeker" and "The real-view fixtures".
"""

from __future__ import annotations

import argparse
import copy
import json
import lzma
import os
import re
import sys
import tempfile
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
sys.path.insert(0, str(HERE / "tests"))
FIXTURE = HERE / "tests" / "fixtures" / "strategy_real.json.xz"
PREF = ("end", "decline", "pass", "keep", "done", "no ", "skip")
OPT = re.compile(r" \| (?=[^\s|=]+=)")


def _worth(u: dict):
    m = re.search(r"\b(you|enemy) \+(\d+)", str(u.get("defeat") or ""))
    return (m.group(1), int(m.group(2))) if m else None


# situation -> (the hint it is captured for (None: a plain view for silences), predicate(core, d, v))
def _situations():
    def own(v):
        return [u for u in v.get("units") or [] if u.get("mine")]

    def last_unit_swift(c, d, v):
        me = v.get("me") or {}
        return (
            d.get("type") == "action_choose_action"
            and d.get("unit_mine", True)
            and c._last_unit(d)
            and any(
                x.get("type") == "swift" and (x.get("cost") or 0) > (me.get("echo") or 0) for x in me.get("hand") or []
            )
        )

    def low(c, d, v):
        return any(
            (u.get("carrier") or u.get("seeker")) and (u.get("hp") or 0) > 0 and u["hp"] * 2 <= (u.get("max_hp") or 0)
            for u in own(v)
        )

    def one_defeat(c, d, v):
        me, op = v.get("me") or {}, v.get("opp") or {}
        rows = [(_worth(u), u) for u in v.get("units") or []]
        risk = [w[1] for w, _ in rows if w and w[0] == "enemy"]
        gain = [w[1] for w, _ in rows if w and w[0] == "you"]
        return (risk and (op.get("mastery") or 0) + min(risk) >= 40) or (
            gain and (me.get("mastery") or 0) + min(gain) >= 40
        )

    def spirit(c, d, v):
        sk = next((u for u in own(v) if u.get("seeker")), None)
        return bool(
            sk
            and not sk.get("exhausted")
            and (v.get("me") or {}).get("spirit_master")
            and any("Spirit" in (u.get("traits") or []) and u.get("engaged") and not u.get("seeker") for u in own(v))
        )

    def carrier_menu(c, d, v):
        u = next((x for x in own(v) if x.get("id") == d.get("unit")), None)
        return (
            d.get("type") == "action_choose_action"
            and bool(u and u.get("carrier"))
            and any(o.get("kind") in ("move", "charge") for o in d.get("options") or [])
        )

    return {
        "low": ("low_health", low),
        
        
        "e2": ("one_defeat_to_40", one_defeat),
        "e3": (
            None,
            lambda c, d, v: bool(v.get("husks")) and all(h.get("used") for h in v["husks"]) and v.get("phase") != "setup",
        ),
        "e4": (None, lambda c, d, v: bool((v.get("clock") or {}).get("first_short")) and v.get("phase") == "action"),
        "e5": (
            None,
            lambda c, d, v: any(u.get("seeker") and not u.get("rng") for u in own(v))
            and any((u.get("rng") or 0) >= 8 for u in v.get("units") or [] if not u.get("mine")),
        ),
        "lone": (
            "lone_engager",
            lambda c, d, v: v.get("phase") == "action" and any(u.get("engaged") and not u.get("seeker") for u in own(v)),
        ),
        "lastwail": (None, lambda c, d, v: d.get("type") == "last_wail"),
        "lastwail_carrier": (
            "husk_lands",
            lambda c, d, v: d.get("type") == "last_wail"
            and any(u.get("id") == d.get("unit") and u.get("carrier") for u in own(v)),
        ),
        "carrier_move": ("husk_lands", carrier_menu),
        "pact": ("husk_lands", lambda c, d, v: "Pact of Demise" in json.dumps(d) and str(d.get("type")).startswith("action_select_spell")),
        "somber_amount": ("self_damage_reach", lambda c, d, v: "how much damage" in str(d.get("prompt") or "")),
        "spirit": ("proxy_attack", spirit),
        # the play hints: the hint itself is the predicate (a fire on a real view is what the tests need)
        "proxy": ("proxy_attack", lambda c, d, v: bool(c._hint_proxy_attack(d, v))),
        "heal_burst": ("heal_burst", lambda c, d, v: bool(c._hint_heal_burst(d, v))),
        "pact_line": ("pact_line", lambda c, d, v: bool(c._hint_pact_line(d, v))),
        "action_plain": (
            None,
            lambda c, d, v: d.get("type") == "action_choose_action"
            and v.get("phase") == "action"
            and not any(u.get("engaged") for u in own(v)),
        ),
        "bs_absorb": (
            None,
            lambda c, d, v: any(x.get("absorbers") for x in ((v.get("me") or {}).get("best_shots") or {}).get("shots") or []),
        ),
        "exp_note": (None, lambda c, d, v: bool((v.get("me") or {}).get("exposure_note"))),
    }  # fmt: skip


def capture(seeker: str, bot: str, seeds: list, seat: str, out: Path, steps: int = 450, hold: bool = False) -> dict:
    import core as C
    from session import Session

    got = json.loads(out.read_text(encoding="utf-8")) if out.exists() else {}
    sit = _situations()
    suffix = "_p2" if seat == "player2" else ""
    orig_render, orig_view = C.Core._render, C.Core._view

    def vspy(self, *a, **k):
        v = orig_view(self, *a, **k)
        self._cap_v = v
        return v

    def rspy(self, d, full, asked=False):
        text = orig_render(self, d, full, asked)
        v = getattr(self, "_cap_v", None)
        if d.get("status") == "decision" and isinstance(v, dict):
            for name, (_hint, pred) in sit.items():
                key = name + suffix
                if key in got:
                    continue
                try:
                    hit = pred(self, d, v)
                except Exception:  # noqa: BLE001 (a predicate on an odd view: not this one)
                    hit = False
                if hit:
                    e = {"decision": d, "view": copy.deepcopy(v), "seeker": seeker, "seat": seat}
                    try:
                        e["deck_enemy"] = self.adapter.query("deck", name="enemy")
                    except Exception:  # noqa: BLE001
                        e["deck_enemy"] = None
                    got[key] = e
                    print("captured", key, d.get("type"), "round", v.get("round"), flush=True)
        return text

    C.Core._render, C.Core._view = rspy, vspy
    used: set = set()

    def choose(opts):
        if hold:
            # keep Pact of Demise and Somber Surrender in hand (the play hints' situations need them there)
            opts = [(c, lab) for c, lab in opts if not lab.startswith(("cast pact", "cast somber"))] or opts
        for want in ("cast pact", "cast somber") if not hold else ():
            for c, lab in opts:
                if lab.startswith(want) and want not in used:
                    used.add(want)
                    return c
        return next((c for c, lab in opts if not lab.startswith(PREF) and "concede" not in lab), opts[0][0])

    try:
        for seed in seeds:
            used.clear()
            with tempfile.TemporaryDirectory() as wd:
                s = Session(workdir=wd)
                s.call("start_game", {"me": seat, "my_seeker": seeker, "bot_seeker": bot, "seed": int(seed)})
                r = s.call("wait_for_turn", {})
                for _ in range(steps):
                    if "GAME OVER" in r:
                        break
                    line = next((ln for ln in reversed(r.split("\n")) if ln.startswith("OPTIONS: ")), None)
                    if "DECISION #" not in r or not line:
                        r = s.call("wait_for_turn", {})
                        continue
                    opts = [(p.partition("=")[0].strip(), p.partition("=")[2].lower()) for p in OPT.split(line[9:])]
                    r = s.call("act", {"plan": [choose(opts)]})
                s.call("stop", {})
            out.write_text(json.dumps(got, indent=1, default=str), encoding="utf-8")
            print("seed", seed, "have", sorted(got), flush=True)
    finally:
        C.Core._render, C.Core._view = orig_render, orig_view
    return got


def from_record(folders: list, out: Path, only: set | None = None) -> dict:
    """The situations found in recorded console games (their req/ and out/ files, audit_hints.load_game): the
    decisions and the views the bridge read then, and the recorded `deck enemy` answer (else the enemy's printed
    standard list, marked `deck_enemy_assumed`). Merged into `out` as `capture` does."""
    import audit_hints as A
    import core as C

    got = json.loads(out.read_text(encoding="utf-8")) if out.exists() else {}
    sit = _situations()
    for f in folders:
        folder = Path(f)
        _mine, enemy = A.seats(folder)
        rec = A.load_game(folder)
        steps, cur, deck = [], None, None
        for op, r, a in rec:
            if op == "decision" and isinstance(a, dict) and a.get("status") == "decision":
                cur = {"d": a, "v": None}
                steps.append(cur)
            elif op == "answer" and isinstance(a, dict) and isinstance(a.get("next"), dict):
                if a["next"].get("status") == "decision":
                    cur = {"d": a["next"], "v": None}
                    steps.append(cur)
            elif op == "view" and isinstance(a, dict) and isinstance(a.get("view"), dict) and cur and cur["v"] is None:
                cur["v"] = a["view"]
            elif op == "deck" and (r.get("name") == "enemy" or r.get("side") == "enemy") and isinstance(a, dict):
                deck = a
        piles = deck or A.standard_piles(enemy)

        class _Q:
            def __init__(self, p):
                self.p = p

            def query(self, op, **kw):
                return self.p if op == "deck" else {}

        core = C.Core(_Q(piles))
        core.strategy = True
        for s_ in steps:
            if s_["v"] is None:
                continue
            core._view_lines(copy.deepcopy(s_["v"]))
            for name, (_hint, pred) in sit.items():
                if (only and name not in only) or name in got:
                    continue
                try:
                    hit = pred(core, s_["d"], s_["v"])
                except Exception:  # noqa: BLE001
                    hit = False
                if hit:
                    got[name] = {
                        "decision": s_["d"],
                        "view": copy.deepcopy(s_["v"]),
                        "deck_enemy": piles,
                        "deck_enemy_assumed": deck is None,
                        "record": folder.name,
                    }
                    print("found", name, "in", folder.name, "round", s_["v"].get("round"), flush=True)
        out.write_text(json.dumps(got, indent=1, default=str), encoding="utf-8")
    return got


def build(files: list) -> dict:
    os.environ["AGENT_BRIDGE_STRATEGY"] = "1"  # the per-Seeker layer on (off by default)
    import core as C
    import record_fixtures as rf
    from test_core import Fake

    hint_of = {k: h for k, (h, _p) in _situations().items()}
    src: dict = {}
    for f in files:
        for k, x in json.loads(Path(f).read_text(encoding="utf-8")).items():
            src.setdefault(k, x)
    seq = rf.load()["sequences"][0]
    st = next(x for x in seq["steps"] if (x.get("view") or {}).get("phase") == "setup")
    v = copy.deepcopy(st["view"])
    v.setdefault("me", {})["seeker_key"] = "griza"
    src["setup_plain"] = {"decision": st["decision"], "view": v}

    def lines_for(x, hint):
        # every row of the registry, the lookups' pointer included (C.ALL_HINTS; the pointer runs with the lookups on)
        os.environ["AGENT_BRIDGE_HINTS_OFF"] = ",".join(n for n in C.ALL_HINTS if n != hint)
        try:
            ad = Fake([x["decision"]])
            ad.view_data = copy.deepcopy(x["view"])
            ad.query_reply = {"deck": x.get("deck_enemy") or {}}
            c = C.Core(ad)
            c.strategy = True
            c.lookups = hint in C.LOOKUP_HINTS
            t = c.wait_for_turn(1)
        finally:
            os.environ.pop("AGENT_BRIDGE_HINTS_OFF", None)
        heads = ("NOTE: ", "LOW HEALTH: ", "NOTE (play): ", C.POINTER_PREFIX)
        return [ln for ln in t.split("\n") if ln.startswith(heads)]

    out = {}
    for k, x in sorted(src.items()):
        base = re.sub(r"_(p2|rec)$", "", k)  # a player2 capture; a situation found in a recorded game
        e = {
            "decision": x["decision"],
            "view": x["view"],
            "deck_enemy": x.get("deck_enemy"),
            "hint": hint_of.get(base),
            "expect": {h: lines_for(x, h) for h in C.ALL_HINTS},
        }
        out[k] = e
        print(k, e["hint"], "->", json.dumps({h: y for h, y in e["expect"].items() if y}, ensure_ascii=False)[:600])
    FIXTURE.write_bytes(lzma.compress(json.dumps(out, sort_keys=True, ensure_ascii=False).encode("utf-8"), preset=9))
    print("wrote", FIXTURE, FIXTURE.stat().st_size)
    return out


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    sub = ap.add_subparsers(dest="cmd", required=True)
    c = sub.add_parser("capture")
    c.add_argument("--seeker", default="griza")
    c.add_argument("--bot", default="polinore")
    c.add_argument("--seeds", default="7")
    c.add_argument("--seat", default="player1", choices=("player1", "player2"))
    c.add_argument("--steps", type=int, default=450)
    c.add_argument("--out", required=True)
    c.add_argument(
        "--hold", action="store_true", help="never cast Pact of Demise / Somber Surrender (keep them in hand)"
    )
    r = sub.add_parser("record", help="find the situations in recorded console games (req/ and out/)")
    r.add_argument("folders", nargs="+")
    r.add_argument("--out", required=True)
    r.add_argument("--only", default=None, help="comma-separated situation names")
    b = sub.add_parser("build")
    b.add_argument("files", nargs="+")
    a = ap.parse_args(argv)
    if a.cmd == "capture":
        capture(a.seeker, a.bot, [int(x) for x in a.seeds.split(",")], a.seat, Path(a.out), a.steps, a.hold)
    elif a.cmd == "record":
        from_record(a.folders, Path(a.out), set(a.only.split(",")) if a.only else None)
    else:
        build(a.files)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
