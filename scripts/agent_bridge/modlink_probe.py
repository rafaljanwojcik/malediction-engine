"""The mod-link regression probe's harness (S173): the MOD's link Lua (lua/agent_link.lua, lua/agent_view.lua) in the
headless engine (scripts/agent_bridge/modlink_host.lua), connected over real localhost HTTP to the bridge's ModServer
(http_adapter.py), and the agent's Session / Core on the other end -- the path a live TTS agent game takes, with
WebRequest relayed by this file (the one transport stub; the host's header lists the others).

    probe = ModLinkProbe(seed=3); probe.start(); probe.pair()
    probe.session.call("wait_for_turn", {"timeout_s": 30}); ...; probe.stop()
"""

from __future__ import annotations

import json
import math
import queue
import re
import subprocess
import sys
import tempfile
import threading
import time
import urllib.error
import urllib.request
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
sys.path.insert(0, str(HERE))

PREFIX = "@@HOST@@ "


class Host:
    """The Lua game host: one JSON request per line, one prefixed JSON reply line."""

    def __init__(
        self,
        seed: int = 3,
        p1: str = "sigrith",
        p2: str = "thundersteps",
        workdir: Path | None = None,
        stamp: str = "",
        world: str = "",
        frames: bool | None = None,
        lua: str = "",
        det: str = "",
    ):
        self.dir = Path(workdir or tempfile.mkdtemp(prefix="modlink_probe_"))
        frames = bool(stamp) if frames is None else frames
        self.err = open(self.dir / "host.err", "w", encoding="utf-8")  # noqa: SIM115 (lives as long as the host)
        # (round 5) lua=52: the host under Lua 5.2 (lupa), the Lua MoonSharp follows; default: the `lua` on PATH
        interp = [sys.executable, str(HERE / "lua52_host.py")] if lua == "52" else ["lua"]
        self.proc = subprocess.Popen(
            [
                *interp,
                str(HERE / "modlink_host.lua"),
                str(ROOT).replace("\\", "/"),
                f"seed={seed}",
                f"p1={p1}",
                f"p2={p2}",
                f"stamp={stamp}",
                # with a stamp, a real frame queue (a sliced capture crosses game ticks)
                "frames=" + ("1" if frames else "0"),
                # S178 round 5: "tts", the TTS-like world (modlink_host.lua)
                f"world={world}",
                f"det={det}",
            ],
            cwd=ROOT,
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=self.err,
            text=True,
            encoding="utf-8",
            errors="replace",
        )

    def call(self, req: dict) -> dict:
        assert self.proc.stdin and self.proc.stdout
        self.proc.stdin.write(json.dumps(req) + "\n")
        self.proc.stdin.flush()
        while True:
            line = self.proc.stdout.readline()
            if not line:
                raise RuntimeError(f"the host exited; see {self.dir / 'host.err'}")
            if line.startswith(PREFIX):
                return json.loads(line[len(PREFIX) :])

    def close(self) -> None:
        if self.proc.poll() is None:
            try:
                self.proc.stdin.close()
                self.proc.wait(timeout=10)
            except Exception:
                self.proc.kill()
        if self.proc.stdout:
            self.proc.stdout.close()
        self.err.close()


class ModLinkProbe:
    """The host, a driver thread that relays its WebRequests to the ModServer, and the agent's Session."""

    def __init__(
        self,
        seed: int = 3,
        p1: str = "sigrith",
        p2: str = "thundersteps",
        poll_hold_s: float = 0.4,
        mirror: bool = False,
        world: str = "",
        frames: bool | None = None,
        lua: str = "",
        det: str = "",
    ):
        from session import Session

        self.workdir = Path(tempfile.mkdtemp(prefix="modlink_probe_"))
        self.session = Session(workdir=self.workdir)
        kw = {}
        if not mirror:
            # (round 5) the control of a mirror probe game: the mod builds every decision itself, as without lupa
            kw["mirror"] = None
        self.session.start_mod_game(port=0, log=lambda m: None, poll_hold_s=poll_hold_s, query_timeout_s=120.0, **kw)
        self.adapter = self.session.core.adapter
        self.port = self.adapter.server.port
        stamp = ""
        if mirror:
            # S178 phase I: the host's mod sends snapshots; the session's adapter mirrors them
            import mirror as _mirror

            stamp = _mirror.code_stamp()
        self.host = Host(seed, p1, p2, self.workdir, stamp=stamp, world=world, frames=frames, lua=lua, det=det)
        self.ops: queue.Queue = queue.Queue()
        self.done: queue.Queue = queue.Queue()
        self.replies: list = []
        self.sizes: dict = {}
        self.rlock = threading.Lock()
        self.snaps: list = []
        self.log: list = []
        self.requests: list = []
        self.last: dict = {}
        self.stopping = False
        self.thread = threading.Thread(target=self._run, name="modlink-driver", daemon=True)

    # ---- the relay
    def _http(self, r: dict) -> None:
        h = {"Content-Type": r.get("ctype") or "application/json"}
        if r.get("auth"):
            h["Authorization"] = r["auth"]
        body = (r.get("body") or "").encode("utf-8")
        req = urllib.request.Request(f"http://127.0.0.1:{self.port}{r['route']}", data=body, headers=h, method="POST")
        try:
            with urllib.request.urlopen(req, timeout=60) as resp:
                st, text = resp.status, resp.read().decode("utf-8", errors="replace")
        except urllib.error.HTTPError as e:
            st, text = e.code, (e.read() or b"").decode("utf-8", errors="replace")
        except OSError:
            st, text = 0, None
        with self.rlock:
            self.replies.append({"rid": r["rid"], "status": st, "text": text})
            # (round 6, REVIEW6A I-C) the reply sizes by route (the measured caps)
            n = len((text or "").encode("utf-8"))
            self.sizes[r["route"]] = max(self.sizes.get(r["route"], 0), n)

    def _run(self) -> None:
        last_timer = time.monotonic()
        while not self.stopping:
            try:
                op = self.ops.get_nowait()
            except queue.Empty:
                op = None
            if op is not None:
                snap = self.host.call(op)
                self._take(snap)
                self.done.put(snap)
                continue
            with self.rlock:
                reps, self.replies = self.replies, []
            now = time.monotonic()
            timers = now - last_timer >= 1.0
            if timers:
                last_timer = now
            snap = self.host.call({"op": "step", "replies": reps, "timers": timers})
            self._take(snap)
            if snap.get("status") in ("over", "error") and not snap.get("requests") and not reps:
                time.sleep(0.05)
            elif not snap.get("requests") and not reps:
                # nothing on the wire: the remote seat waits for the agent (a tick every 50 ms)
                time.sleep(0.05)

    def _take(self, snap: dict) -> None:
        self.last = snap
        self.log += snap.get("log") or []
        for r in snap.get("requests") or []:
            self.requests.append(r["route"])
            threading.Thread(target=self._http, args=(r,), daemon=True).start()

    def op(self, req: dict, timeout: float = 60) -> dict:
        self.ops.put(req)
        return self.done.get(timeout=timeout)

    def eval(self, src: str):
        return self.op({"op": "eval", "src": src}).get("value")

    # ---- the session
    def start(self) -> None:
        self.thread.start()

    def wait_until(self, pred, timeout: float = 60.0) -> bool:
        t0 = time.monotonic()
        while time.monotonic() - t0 < timeout:
            if pred(self.last):
                return True
            time.sleep(0.05)
        return False

    def pair(self, timeout: float = 60.0) -> None:
        """The player types the code the agent's chat shows (the bridge's live code) and presses Pair."""
        assert self.wait_until(lambda s: s.get("status") == "pairing" or s.get("link", {}).get("state") == "unpaired")
        code = self.adapter.pairing.code
        if code is None:
            self.session.call("pair")
            code = self.adapter.pairing.code
        self.op({"op": "pair", "code": code})
        assert self.wait_until(lambda s: (s.get("link") or {}).get("hello_done"), timeout), self.last

    def reload(self) -> None:
        """The link half of a mod reload (the token is gone; the seat waits for a new pairing)."""
        self.op({"op": "reload"})

    def call(self, fn: str, args: dict | None = None) -> str:
        return self.session.call(fn, args or {})

    def stop(self) -> None:
        self.stopping = True
        self.thread.join(10)
        self.host.close()
        if self.session.core is not None:
            self.session.core.stop()


# ---------------------------------------------------------------------------------------------------------------------
# The scripted pilot: the same commands on either transport (a Session's call: the mod probe's or a console game's)
# ---------------------------------------------------------------------------------------------------------------------

REFUSED = ("REFUSED", "STOPPED", "NOT CARRIED OUT")


def options_of(txt: str) -> list[tuple[str, str]]:
    m = re.search(r"^OPTIONS: (.*)$", txt, re.M)
    return re.findall(r"(\d+)=(.*?)(?= \| \d+=|$)", m.group(1)) if m else []


def decision_of(txt: str) -> tuple[int | None, str | None]:
    m = re.search(r"DECISION #(\d+) (\S+)", txt)
    return (int(m.group(1)), m.group(2)) if m else (None, None)


def round_of(txt: str, cur: int) -> int:
    m = re.search(r"^R(\d+) (?:setup|deploy|action|end_phase)\b", txt, re.M)
    return int(m.group(1)) if m else cur


def point_of(label: str) -> tuple[float, float] | None:
    m = re.search(r"@\((-?[\d.]+),(-?[\d.]+)\)", label)
    return (float(m.group(1)), float(m.group(2))) if m else None


def fmt(x: float) -> str:
    return f"{x:.1f}"


class Pilot:
    """Plays a game by prompt type with typed points, path moves and bare numbers; records each command's class,
    whether it was carried out, and the reply's first lines."""

    def __init__(self, call, max_round: int = 3, max_calls: int = 700, hook=None):
        self.call = call
        self.max_round = max_round
        self.max_calls = max_calls
        self.hook = hook  # fn(pilot, txt) -> str | None: a reply that replaces txt (the reconnect step)
        self.rows: list[dict] = []
        self.round = 1
        self.calls = 0
        self.texts: list[str] = []
        self.k: dict = {}

    def say(self, fn, args=None) -> str:
        self.calls += 1
        out = self.call(fn, args or {})
        self.texts.append(out)
        return out

    def choose(self, txt: str, ty: str) -> tuple[str, str]:
        ops = options_of(txt)
        first = ops[0][1] if ops else ""
        if ty.startswith("turn:placement:terrain"):
            m = re.match(r"terrain at (-?[\d.]+),(-?[\d.]+) yaw (-?\d+)", first)
            if m:
                return f"terrain at {fmt(float(m.group(1)) + 0.3)},{m.group(2)} yaw {m.group(3)}", "terrain_point"
        if ty == "turn:placement:husks":
            m = re.match(r"husk at (-?[\d.]+),(-?[\d.]+)", first)
            if m:
                return f"husk {fmt(float(m.group(1)) + 0.3)},{m.group(2)}", "husk_point"
        if ty == "mulligan":
            return "keep", "keep"
        if ty == "setup_bid" and first.startswith("bid "):
            return "bid " + re.sub(r"\s*\(\d+\)$", "", first[4:]), "bid"
        if ty == "deploy_place":
            places = [(c, lab) for c, lab in ops if lab.startswith("place ") and point_of(lab)]
            # from round 2: a listed reinforcement point (outside the 6" zone) by its code, and 'place near M1',
            # one of each per round, the order alternating by round
            mz = re.search(r"corner \((-?[\d.]+),(-?[\d.]+)\)", txt)
            ring = []
            if mz:
                cx, cz = float(mz.group(1)), float(mz.group(2))
                ring = [(c, lab) for c, lab in places if math.dist(point_of(lab), (cx, cz)) > 7.0]
            n = self.k.get(("dp", self.round), 0)
            self.k[("dp", self.round)] = n + 1
            if self.round >= 2 and n < 2:
                want = ("ring", "near") if (self.round + n) % 2 == 0 else ("near", "ring")
                for w in want[:1] if n == 0 else want[1:]:
                    if w == "ring" and ring:
                        return ring[0][0], "ring_code"
                    if w == "near":
                        return "place near M1", "place_near"
            if places:
                m = re.match(r"place (.+?)@\((-?[\d.]+),(-?[\d.]+)\)", places[0][1])
                if m:
                    x, z = float(m.group(2)), float(m.group(3))
                    return f"place {m.group(1)} {fmt(x + 0.2)},{fmt(z)}", "place_point"
        if ty == "action_choose_action":
            n = self.k.get("menus", 0)
            self.k["menus"] = n + 1
            moves = [lab for _c, lab in ops if lab.startswith("move") and point_of(lab)]
            husk = re.search(r"\b(husk_\d)\b", txt)
            # S174: a move only with AP left (the GAINS line names husks at a 0-AP menu too; a move there is the
            # engine refusing an illegal answer, not a link refusal)
            apm = re.search(r"^DECISION #\d+ action_choose_action .*?\bap left (\d+)", txt, re.M)
            if apm and int(apm.group(1)) <= 0:
                moves, husk = [], None
            if n % 3 == 0 and moves:
                x, z = point_of(moves[0])
                return f"move {fmt(x + 0.2)},{fmt(z)}", "move_point"
            if n % 3 == 1 and husk:
                return f"move toward {husk.group(1)}", "move_toward"
            return "end!", "end"
        if ty == "concurrent_trigger_order":
            return "1", "trigger_bare"
        return "1", "bare"

    def run(self) -> Pilot:
        txt = self.say("wait_for_turn", {"timeout_s": 60})
        waits = 0
        while self.calls < self.max_calls:
            self.round = round_of(txt, self.round)
            if "GAME OVER" in txt or self.round > self.max_round:
                break
            if self.hook:
                got = self.hook(self, txt)
                if got is not None:
                    txt = got
                    continue
            did, ty = decision_of(txt)
            if did is None:
                waits += 1
                if waits > 40:
                    raise AssertionError("no decision came: " + txt[-800:])
                txt = self.say("wait_for_turn", {"timeout_s": 30})
                continue
            waits = 0
            cmd, cls = self.choose(txt, ty)
            rep = self.say("act", {"plan": [cmd]})
            head = rep.split("\nDECISION #")[0]
            ok = not any(w in head for w in REFUSED)
            self.rows.append(
                {"cls": cls, "type": ty, "id": did, "cmd": cmd, "ok": ok, "round": self.round, "head": head[:1500]}
            )
            # S194 (the aimed setup: another board, M1 boxed in where 'place near M1' is tried): the stop names the
            # units that have a free legal point beside them and the command for the first -- take it, as
            # tests/test_console.py's play_round3 does since S187; still the 'place near' command class
            near = re.search(r"no free legal point next to M1.*\('(place near M\d+)'\)", head)
            if not ok and cls == "place_near" and near and decision_of(rep)[0] is not None:
                cmd = near.group(1)
                rep = self.say("act", {"plan": [cmd]})
                head = rep.split("\nDECISION #")[0]
                ok = not any(w in head for w in REFUSED)
                self.rows.append(
                    {"cls": cls, "type": ty, "id": did, "cmd": cmd, "ok": ok, "round": self.round, "head": head[:1500]}
                )
            if not ok and decision_of(rep)[0] is not None:
                rep = self.say("act", {"plan": ["1!"]})
                head = rep.split("\nDECISION #")[0]
                ok = not any(w in head for w in REFUSED)
                self.rows.append(
                    {"cls": "fallback", "type": ty, "id": did, "cmd": "1!", "ok": ok, "round": self.round, "head": head}
                )
            txt = rep
        return self

    def by_class(self) -> dict:
        out: dict = {}
        for r in self.rows:
            out.setdefault(r["cls"], []).append(r)
        return out


BOT_TOOK = "taken by the built-in bot"
UNAVAILABLE = "cannot be answered right now"


class PlanPilot(Pilot):
    """S178 round 5: what a live pilot sends (live04's trail): multi-step plans (`activate X` then a typed move, then
    `end`; `stage X`, `done staging`, `place near M1`), typed values (`move toward husk_N` / `<unit>`, `move X,Z`,
    `place <unit>@(x,z)` from a listed label, `place near <unit>`, typed terrain and husk points), and queries between
    steps (`reach`, `odds`). Each row records whether a step met the built-in bot's handover sentence or a query the
    bridge could not answer."""

    def choose_plan(self, txt: str, ty: str) -> tuple[list[str], str]:
        ops = options_of(txt)
        n = self.k.get("n", 0)
        self.k["n"] = n + 1
        if ty.startswith("turn:placement") or ty in ("mulligan", "setup_bid"):
            cmd, cls = self.choose(txt, ty)
            return [cmd], cls
        if ty == "deploy_select":
            stage = [lab for _c, lab in ops if lab.startswith("stage ")]
            if stage:
                name = re.sub(r"\s*[\(\[].*$", "", stage[0][6:]).split(",")[0].strip()
                has_unit = re.search(r"\bM1\b", txt) is not None
                tail = ["place near M1"] if has_unit and n % 2 == 0 else []
                return [f"stage {name}", "done staging", *tail], "plan_stage"
        if ty == "deploy_place":
            places = [lab for _c, lab in ops if lab.startswith("place ") and point_of(lab)]
            if places and n % 3 != 2:
                # the listed label as the pilot typed it live ("place Warden's Lancer@(14.2,10)")
                return [re.sub(r"\s*\[.*$", "", places[0]).strip()], "place_listed"
            if re.search(r"\bM1\b", txt):
                return ["place near M1"], "place_near"
            if places:
                return [re.sub(r"\s*\[.*$", "", places[-1]).strip()], "place_listed"
        if ty == "action_select_unit":
            units = re.findall(r"\d+=activate (M\d+)", txt)
            if units:
                u = units[n % len(units)]
                husk = re.search(r"\b(husk_\d)\b", txt)
                enemy = re.search(r"\b(E\d+)\b", txt)
                goal = (husk.group(1) if husk and n % 2 == 0 else None) or (enemy.group(1) if enemy else None)
                if goal is None:
                    return [f"activate {u}", "end"], "activate_end"
                return [f"activate {u}", f"move toward {goal}", f"move toward {goal}", "end"], "activate_move_plan"
        if ty == "action_choose_action":
            apm = re.search(r"^DECISION #\d+ action_choose_action .*?\bap left (\d+)", txt, re.M)
            moves = [lab for _c, lab in ops if lab.startswith("move") and point_of(lab)]
            ap = int(apm.group(1)) if apm else 0
            # (round 6, LIVE05 M1 / M2) the live05 shapes: a granted move spell then two 'move toward' (D135), a typed
            # point that is not listed, sent with '!' (D77: one the engine takes, one it refuses)
            stride = next((lab for _c, lab in ops if re.match(r"cast Liastrum Stride\b", lab)), None)
            goal_m = re.search(r"\b(husk_\d)\b", txt) or re.search(r"\b(E\d+)\b", txt)
            m = self.k.get("m6", 0)
            self.k["m6"] = m + 1
            if stride and goal_m and ap > 0 and m % 2 == 0:
                g = goal_m.group(1)
                return ["cast Liastrum Stride", f"move toward {g}!", f"move toward {g}!"], "stride_plan"
            b = self.k.get("bang", 0)
            if ap > 0 and moves:
                self.k["bang"] = b + 1
            if ap > 0 and moves and b % 4 == 1:
                x, z = point_of(moves[0])
                return [f"move {fmt(x + 0.7)},{fmt(z - 0.4)}!"], "move_typed_bang"
            if ap > 0 and moves and b % 4 == 3:
                x, z = point_of(moves[0])
                return [f"move {fmt(x + 14.0)},{fmt(z)}!"], "move_far_bang"
            if apm and int(apm.group(1)) > 0 and moves:
                x, z = point_of(moves[0])
                return [f"move {fmt(x)},{fmt(z)}", "end"], "move_point_plan"
            return ["end!"], "end"
        cmd, cls = self.choose(txt, ty)
        return [cmd], cls

    def run(self) -> Pilot:
        txt = self.say("wait_for_turn", {"timeout_s": 60})
        waits = 0
        while self.calls < self.max_calls:
            self.round = round_of(txt, self.round)
            if "GAME OVER" in txt or self.round > self.max_round:
                break
            did, ty = decision_of(txt)
            if did is None:
                waits += 1
                if waits > 40:
                    raise AssertionError("no decision came: " + txt[-800:])
                txt = self.say("wait_for_turn", {"timeout_s": 30})
                continue
            waits = 0
            plan, cls = self.choose_plan(txt, ty)
            if ty == "action_select_unit" and self.k.get("n", 0) % 4 == 1:
                # a query between steps, as a pilot asks one before it commits
                m = re.search(r"\d+=activate (M\d+)", txt)
                if m:
                    q = self.say("reach", {"unit": m.group(1)})
                    self.rows.append(
                        {"cls": "query", "type": ty, "id": did, "cmd": "reach", "ok": UNAVAILABLE not in q, "head": q}
                    )
            rep = self.say("act", {"plan": plan})
            head = rep.split("\nDECISION #")[0]
            ok = not any(w in head for w in REFUSED)
            self.rows.append(
                {
                    "cls": cls,
                    "type": ty,
                    "id": did,
                    "cmd": plan,
                    "ok": ok,
                    "round": self.round,
                    "bot": BOT_TOOK in rep,
                    "unavailable": UNAVAILABLE in rep,
                    "head": head[:1500],
                }
            )
            if not ok and decision_of(rep)[0] is not None:
                rep = self.say("act", {"plan": ["1!"]})
                head = rep.split("\nDECISION #")[0]
                self.rows.append(
                    {
                        "cls": "fallback",
                        "type": ty,
                        "id": did,
                        "cmd": ["1!"],
                        "ok": not any(w in head for w in REFUSED),
                        "round": self.round,
                        "bot": BOT_TOOK in rep,
                        "unavailable": UNAVAILABLE in rep,
                        "head": head,
                    }
                )
            txt = rep
        return self
