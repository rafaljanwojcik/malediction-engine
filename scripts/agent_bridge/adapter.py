"""Agent bridge, game side: the adapter interface and the play-console implementation.

A GameAdapter is one game with one seat piloted by the agent and the other by the built-in bot. The agent-facing
core (core.py) only calls these methods, so an HttpAdapter for the TTS mod (docs/dev/agent_bridge.md) can be
added without touching it:

    start()                         start the game
    decision(timeout_s) -> dict     the piloted seat's pending decision, run the game on to it if needed;
                                    {"status": "waiting"} when the game is still busy after timeout_s,
                                    {"status": "over", ...} when it has ended
    answer(dec_id, code=None, value=None, timeout_s) -> dict
                                    deliver option `code` (or a raw engine `value`); returns
                                    {"delivered", "refused", "reason", "events", "next": <decision()>}
    view(active=None) -> dict       the seat's public view (the board, counters, own hand, reach)
    stop()

Decisions: {"status": "decision", "id", "seat", "type", "unit", "ap", "prompt", "options": [{"code", "label",
"kind", "target", "card", "skill", "x", "z"}], "events": [...]}. Unit ids are short codes (M1.. own, E1..
enemy), stable for the game.
"""

from __future__ import annotations

import json
import math
import os
import re
import subprocess
import tempfile
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]

SAFE_STR = re.compile(r"^[\w ,.'!:()/&+-]{1,80}$")
VALUE_KEYS = {
    "action": {"move", "shift", "charge", "attack", "spell", "skill", "relic", "legacy", "end"},
    "destination": "point",
    "position": "point",
    "target_id": "id",
    "unit_id": "id",
    "card_name": "name",
    "skill_name": "name",
    "relic_button": "name",
    "legacy_name": "name",
    "attack_type": {"melee", "ranged"},
    "confirmed": "bool",
    "targets": "ids",
    "staged_idx": "index",
    # round 12d: a placement answer's yaw ({destination=[x, z], yaw=N}: bridge.lua's placement branch passes it to
    # AB.placement_answer); allowed only in that shape, see check_value
    "yaw": "yaw",
}
# the keys a placement answer may carry beside its yaw
PLACEMENT_KEYS = {"destination", "position", "yaw"}
VALUE_WORDS = {"end", "decline", "pass", "done", "keep", "accept", "skip", "cancel", "yes", "no"}


class BadValue(ValueError):
    pass


def check_value(v):
    """A raw engine answer, checked against the shapes an answer may have: a word from VALUE_WORDS, or a small
    table of VALUE_KEYS (numbers finite; names and ids of safe characters only; points of 2 or 3 numbers).
    Anything else raises BadValue and is never sent."""
    if isinstance(v, str):
        if v in VALUE_WORDS:
            return v
        raise BadValue(f"not an answer word: {v[:40]!r}")
    if not isinstance(v, dict) or not v or len(v) > 6:
        raise BadValue("an answer value is a word or a small table")
    out = {}
    for k, x in v.items():
        rule = VALUE_KEYS.get(k)
        if rule is None:
            raise BadValue(f"unknown answer field {str(k)[:40]!r}")
        if isinstance(rule, set):
            if x not in rule:
                raise BadValue(f"{k} must be one of {sorted(rule)}")
        elif rule == "point":
            ok = isinstance(x, list) and len(x) in (2, 3)
            ok = ok and all(isinstance(n, int | float) and not isinstance(n, bool) and math.isfinite(n) for n in x)
            if not ok:
                raise BadValue(f"{k} must be [x, z] or [x, y, z]")
            x = [float(x[0]), 1.1, float(x[-1])]
        elif rule in ("id", "name"):
            if not (isinstance(x, str) and SAFE_STR.match(x)):
                raise BadValue(f"{k} has characters an id or a card name never has")
        elif rule == "ids":
            if not (
                isinstance(x, list) and 0 < len(x) <= 4 and all(isinstance(t, str) and SAFE_STR.match(t) for t in x)
            ):
                raise BadValue(f"{k} must be a list of up to 4 ids")
        elif rule == "index":
            if not (isinstance(x, int) and not isinstance(x, bool) and 1 <= x <= 20):
                raise BadValue(f"{k} must be a small whole number")
        elif rule == "bool" and not isinstance(x, bool):
            raise BadValue(f"{k} must be true or false")
        elif rule == "yaw":
            # a placement answer only: a point and its yaw, nothing else (a move's destination carries no yaw)
            if not (set(v) <= PLACEMENT_KEYS and ("destination" in v or "position" in v)):
                raise BadValue("yaw is for a placement answer only: {destination=[x, z], yaw=N}")
            if not (isinstance(x, int | float) and not isinstance(x, bool) and math.isfinite(x)):
                raise BadValue("yaw must be a finite number")
            x = float(x)
        out[k] = x
    return out


class GameAdapter:
    # LD3-2 (b): the session's release event (session.Session.interrupt): a blocked wait for the game returns at once
    # when it is set (a newer call of the same seat took over; its client may have been killed)
    interrupt = None

    def released(self) -> bool:
        ev = self.interrupt
        return ev is not None and ev.is_set()

    def answer_pending(self) -> bool:
        """(live_g3, fault 1) an answer of this seat is out and the game has not confirmed it yet (no ack, no next
        decision): a slow TTS, never the opponent's turn. Adapters whose answers are confirmed in the call: never."""
        return False

    def start(self) -> None:
        raise NotImplementedError

    def decision(self, timeout_s: float = 50.0) -> dict:
        raise NotImplementedError

    def answer(
        self, dec_id: int, code: str | None = None, value=None, timeout_s: float = 50.0, auto: str | None = None
    ) -> dict:
        raise NotImplementedError

    def view(self, active: str | None = None, full: bool = False) -> dict:
        raise NotImplementedError

    def query(self, op: str, **kw) -> dict:
        """A read-only question: "toward" (unit, target, max), "reach_point" (unit, target), "reach" (unit),
        "card" (name), "place_near" (unit: a free deploy point next to it), "check_move" (unit, target [x, z]:
        legal, the reason, Hazardous damage on the way)."""
        raise NotImplementedError

    def stop(self) -> None:
        raise NotImplementedError


class ConsoleAdapter(GameAdapter):
    """Drives scripts/play_console/console.lua (the piloted seat against the built-in bot) through its chunk-file
    protocol: each request is a Lua chunk `p(AB.call(<json>))` (scripts/agent_bridge/bridge.lua) whose one
    printed JSON line comes back in <dir>/out/<n>.txt. A request still running when its timeout passes stays in
    flight: the next request waits for it first (the console runs one chunk at a time)."""

    def __init__(
        self,
        p1: str = "sigrith:hard",
        p2: str = "thundersteps:hard",
        me: str = "player1",
        seed: int = 1,
        workdir: str | Path | None = None,
        pilot: str = "agent",
        record: bool = True,
        lua: str = "lua",
        pilots: dict | None = None,
        deterministic: bool = True,
    ):
        self.args = dict(p1=p1, p2=p2, me=me, seed=seed, pilot=pilot)
        # round 12: the console plays the game deterministically (console.lua det=1, Game.set_deterministic): the
        # same seed and the same answers give the same game, on a loaded machine too. Off: the bot's terrain search
        # slices by CPU milliseconds and spells.lua's summon ids read os.clock (the game follows the machine's speed)
        self.deterministic = bool(deterministic)
        # two piloted seats (me="both"): each seat's pilot name, recorded per seat in the decision record
        self.pilots = {k: v for k, v in (pilots or {}).items() if k in ("player1", "player2")}
        for v in self.pilots.values():
            if not (isinstance(v, str) and SAFE_STR.match(v)):
                raise BadValue("a pilot name has characters a name never has")
        self.record = record
        self.lua = lua
        self.dir = Path(workdir) if workdir else Path(tempfile.mkdtemp(prefix="agent_bridge_"))
        self.proc: subprocess.Popen | None = None
        self.n = 0
        self.inflight: int | None = None

    # ---- the chunk protocol
    def _send(self, src: str) -> int:
        self.n += 1
        cmd = self.dir / "cmd" / f"{self.n}.lua"
        cmd.write_text(src, encoding="utf-8")
        assert self.proc and self.proc.stdin
        self.proc.stdin.write(f"{self.n} {cmd.as_posix()}\n")
        self.proc.stdin.flush()
        return self.n

    def _send_request(self, req: dict) -> int:
        n = self.n + 1
        (self.dir / "req" / f"{n}.json").write_text(json.dumps(req), encoding="utf-8")
        # the chunk names only our own numbered request file
        got = self._send(f'p(AB.call_file("{(self.dir / "req").as_posix()}/{n}.json"))\n')
        assert got == n
        return n

    @staticmethod
    def _read(out: Path, tries: int = 40) -> str | None:
        """The reply file, read again while Windows still holds it (Errno 13 while the console writes or the
        virus scanner looks): the action has happened, so a busy file is never reported as a failure."""
        for k in range(tries):
            try:
                return out.read_bytes().decode("utf-8", errors="replace").replace("�", "-")
            except PermissionError:
                time.sleep(min(0.25, 0.01 * (k + 1)))
        return None

    def _wait(self, n: int, timeout_s: float) -> str | None:
        out = self.dir / "out" / f"{n}.txt"
        t0 = time.monotonic()
        delay = 0.005
        while True:
            if out.exists():
                got = self._read(out)
                if got is not None:
                    return got
            if self.proc is not None and self.proc.poll() is not None:
                raise RuntimeError(f"the console exited ({self.proc.returncode}); see {self.dir / 'console.err'}")
            if time.monotonic() - t0 >= timeout_s:
                return None
            time.sleep(delay)
            delay = min(0.05, delay * 1.5)

    def _call(self, req: dict, timeout_s: float = 50.0) -> dict | None:
        """One request; None when it is still running after timeout_s (it stays in flight)."""
        t0 = time.monotonic()
        if self.inflight is not None:
            got = self._wait(self.inflight, timeout_s)
            if got is None:
                return None
            n_done, op_done = self.inflight, self._inflight_op
            self.inflight = None
            done = self._parse(got, n_done)
            if req.get("op") == "decision":
                # a decision request that was in flight IS the answer to a new decision request; an answer that
                # was in flight carries the next decision and the events on the way to it
                if op_done == "decision":
                    return done
                if op_done == "answer" and isinstance(done.get("next"), dict):
                    nxt = dict(done["next"])
                    nxt["events"] = (done.get("events") or []) + (nxt.get("events") or [])
                    if nxt.get("status") != "waiting":
                        return nxt
        # the request is DATA: a file the fixed chunk reads, never text inside the Lua source
        n = self._send_request(req)
        got = self._wait(n, max(0.0, timeout_s - (time.monotonic() - t0)))
        if got is None:
            self.inflight, self._inflight_op = n, req.get("op")
            return None
        return self._parse(got, n)

    def _parse(self, text: str, n: int) -> dict:
        for line in reversed(text.strip().splitlines()):
            line = line.strip()
            if line.startswith("{"):
                return json.loads(line)
        raise RuntimeError(f"chunk {n}: no JSON reply: {text[-800:]}")

    def _argv(self) -> list:
        """The console's command line."""
        a = self.args
        argv = [
            self.lua,
            str(ROOT / "scripts" / "play_console" / "console.lua"),
            str(ROOT).replace("\\", "/"),
            str(self.dir).replace("\\", "/"),
            f"p1={a['p1']}",
            f"p2={a['p2']}",
            f"me={a['me']}",
            f"seed={a['seed']}",
            f"pilot={a['pilot']}",
            f"record={'1' if self.record else '0'}",
        ]
        if self.deterministic:
            argv.append("det=1")
        argv += [f"pilot{pk[-1]}={name}" for pk, name in sorted(self.pilots.items())]
        return argv

    # ---- GameAdapter
    def start(self) -> None:
        (self.dir / "cmd").mkdir(parents=True, exist_ok=True)
        (self.dir / "out").mkdir(parents=True, exist_ok=True)
        (self.dir / "req").mkdir(parents=True, exist_ok=True)
        argv = self._argv()
        self.err = open(self.dir / "console.err", "w", encoding="utf-8")  # noqa: SIM115 (lives as long as the console)
        self.proc = subprocess.Popen(
            argv,
            cwd=ROOT,
            stdin=subprocess.PIPE,
            stdout=subprocess.DEVNULL,
            stderr=self.err,
            text=True,
            encoding="utf-8",
            env=dict(os.environ),
        )
        self._inflight_op = None
        root = str(ROOT).replace("\\", "/")
        n = self._send(f'AB = dofile("{root}/scripts/agent_bridge/bridge.lua")\np("{{\\"ok\\":true}}")\n')
        if self._wait(n, 120) is None:
            raise RuntimeError("the console did not load the bridge")

    def decision(self, timeout_s: float = 50.0) -> dict:
        r = self._call({"op": "decision"}, timeout_s)
        return r if r is not None else {"status": "waiting"}

    def answer(
        self, dec_id: int, code: str | None = None, value=None, timeout_s: float = 50.0, auto: str | None = None
    ) -> dict:
        r = self._call(self.answer_request(dec_id, code, value, auto), timeout_s)
        if r is None:
            # delivered; the game is still running on: the next decision() picks it up
            return {"delivered": code or "value", "events": [], "next": {"status": "waiting"}}
        return r

    def view(self, active: str | None = None, full: bool = False) -> dict:
        r = self._call({"op": "view", "active": active, "full": bool(full)}, 50.0)
        return (r or {}).get("view") or {}

    QUERY_OPS = (
        "toward",
        "reach_point",
        "reach",
        "card",
        "place_near",
        "check_move",
        "check_place",
        "orders",
        "odds",
        "threats",
        "combos",
        "husks",
        "kill_plan",
        "rule_facts",  # (2026-12-24) a plan rule's facts at a landing (lua/agent_view.lua AB.rule_facts)
        "deck",  # round 12b: the seat's own remaining deck (a sorted multiset, built by the game side)
    )

    @classmethod
    def query_request(cls, op: str, **kw) -> dict:
        """The request of a read-only question, every field checked (a name or id of safe characters, a point of
        two numbers)."""
        if op not in cls.QUERY_OPS:
            raise ValueError(f"unknown query {op!r}")
        req = {"op": op}
        if op == "orders":
            req["proactive"] = bool(kw.get("proactive"))
        if kw.get("all"):
            req["all"] = True
        if op == "check_move" and kw.get("shift"):
            req["shift"] = True  # S151: check a (granted) shift's point: the straight clear line within SPD
        if op == "reach_point" and kw.get("kind") in ("ranged", "melee"):
            req["kind"] = kw["kind"]  # round 17 (review14c L3): 'move to reach E2 ranged' asks for that landing kind
        if op == "check_move" and kw.get("granted"):
            req["granted"] = True  # round 15 (C2): a granted point, judged by the grant (core stops only on `granted`)

        def finite(n) -> bool:
            return isinstance(n, int | float) and not isinstance(n, bool) and math.isfinite(n) and abs(n) < 1e6

        for k in ("unit", "target", "max", "name"):
            if kw.get(k) is not None:
                v = kw[k]
                # S-D fix round B7: only the shapes the game side reads (a TTS mod game sends this as JSON)
                if isinstance(v, str):
                    if not SAFE_STR.match(v):
                        raise BadValue(f"{k} has characters an id or a name never has")
                elif isinstance(v, list):
                    if k != "target" or not (len(v) == 2 and all(finite(n) for n in v)):
                        raise BadValue(f"{k} must be [x, z]")
                elif k == "max":
                    # the core's "toward E1 max 3.5" step: a distance in inches (a float is right here)
                    if not (finite(v) and v >= 0):
                        raise BadValue("max is a distance in inches")
                else:
                    raise BadValue(f"{k} must be an id, a name or [x, z]")
                req[k] = v
        return req

    @staticmethod
    def answer_request(dec_id: int, code: str | None = None, value=None, auto: str | None = None) -> dict:
        req: dict = {"op": "answer", "id": int(dec_id)}
        if auto in ("auto", "order"):
            req["auto"] = auto  # marks the console's trail row: not the agent's own choice
        if value is not None:
            req["value"] = check_value(value)
        else:
            req["code"] = str(code)
        return req

    def query(self, op: str, **kw) -> dict:
        return self._call(self.query_request(op, **kw), 50.0) or {"error": "the game is busy"}

    def stop(self) -> None:
        if self.proc and self.proc.poll() is None:
            try:
                self.proc.stdin.close()
                self.proc.wait(timeout=5)
            except Exception:
                self.proc.kill()
        if getattr(self, "err", None):
            self.err.close()
