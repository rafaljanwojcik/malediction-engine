"""Agent bridge: one session = at most one game, shared by both transports (mcp_server.py, cli.py).

A two-agent game (two_seats.py) has one Session per seat: each with its own Core (standing orders, plan, helpers),
its own trail file (agent_trail_<seat>.jsonl) and its own summary; the seat is fixed when the session is made.
"""

from __future__ import annotations

import contextlib
import json
import os
import re
import sys
import threading
import time
from pathlib import Path

from adapter import ConsoleAdapter
from core import Core, _game_plan_module, prompt_key

SEEKERS = (
    "auric",
    "griza",
    "ingor",
    "jonru",
    "liena",
    "londriel",
    "morrida",
    "nartak",
    "polinore",
    "sigrith",
    "thundersteps",
    "vorendal",
)


# the start_game arguments a transport may pass (any other is refused)
START_ARGS = {
    "me": lambda v: v in ("player1", "player2"),
    "my_seeker": lambda v: v in SEEKERS,
    "bot_seeker": lambda v: v in SEEKERS,
    "seed": lambda v: isinstance(v, int) and not isinstance(v, bool) and 0 <= v < 2**31,
}


GAMES = Path(__file__).resolve().parents[1] / "cache" / "bridge_games"
PAIRING_CODE = re.compile(r"(PAIRING CODE )\d{6}")
HELPERS = ("threats", "odds", "combos", "husks", "kill_plan")
# LD3-2: the CLI client's HTTP timeout, and the bound every reply keeps safely below it. A pilot runs each CLI call as
# a shell command under a 120 s tool timeout, so the client stops first (CLIENT_TIMEOUT_S, start-up included) and the
# bridge answers every call within CALL_BOUND_S of its arrival (75 s by default; AGENT_BRIDGE_CALL_S or
# `serve --call-s`). A call whose work is not done by then is answered "STILL RUNNING" and goes on in the background;
# its reply is owed to the seat's next wait or act. The core's own waits (a wait, an act's fold, a paused 'end all') are
# capped below the bound (WAIT_SLACK_S), so they end with their own replies first.
CLIENT_TIMEOUT_S = 100.0
CALL_BOUND_S = float(os.environ.get("AGENT_BRIDGE_CALL_S") or 75.0)
WAIT_SLACK_S = 15.0
STILL_RUNNING = "STILL RUNNING:"
SUPERSEDED = "SUPERSEDED:"
# the calls that block on the game (a newer call of the same seat releases them); every other call is read-only
BLOCKING = ("wait_for_turn", "act")

# the scripted bot's code keys (lua/bot.lua Bot.LEVELS) by the name the game's menu gives them: the key `hard` is the
# menu's Normal (the menu's Hard is an agent through this connector); `normal` is the scripted level the menu dropped
BOT_LEVEL_NAMES = {"hard": "Normal", "easy": "Easy", "normal": "old Normal (key normal, not in the menu)"}


ACTIVITY_BY_FN = {
    "act": "move",
    "odds": "attack",
    "kill_plan": "attack",
    "threats": "threats",
    "reach": "distances",
    "husks": "husks",
    "combos": "card",
    "handbook": "rules",
}


def _is_card_name(topic: str) -> bool:
    """Does `rules <topic>` read a card's text (core.Core.rules' name paths: the exact name in any case, or the start of
    exactly one name, apostrophes optional)?"""
    from core import known_names, names_starting

    t = topic.strip().lower()
    if not t:
        return False
    if any(n.lower() == t for n in known_names()):
        return True
    # (names_starting also matches a name typed without its apostrophes: every such name is the start of itself alone)
    return len([n for n in names_starting(topic) if n.lower() != t]) == 1


# (2026-12-24, the plan rework: spec 2.2) the round check block's first words, at the start of a reply line (core's
# `_plan_lines`); a wait or act whose reply holds it narrates "plan_check" instead of "board"
PLAN_CHECK_HEAD = "GAME PLAN CHECK ("
_PLAN_CHECK_RX = re.compile(r"(?m)^" + re.escape(PLAN_CHECK_HEAD))
# the plan's own forms (spec 2.1 / 2.2): `plan setup ...`, `plan game ...` write a plan; `plan keep`, `plan amend
# <field>: <text>`, `plan rule <n>: <rule>` / `plan rule <n> off` answer the round check (also as an act's first steps)
# (fix round, review drift #10: core takes `plan setup ...` / `plan game ...` as an act's leading steps too)
_PSEUDO_RX = re.compile(r"^plan\s+(keep|amend|rule|setup|game)\b", re.I)
# the planning step's decision type (game_plan.STEP_TYPE; http_adapter.PLAN_STEP)
_STEP_TYPE = "agent_plan"


def _pseudo_steps(args) -> list:
    """The leading `plan keep` / `plan amend ...` / `plan rule ...` / `plan setup ...` / `plan game ...` steps of an
    act's plan (their verbs, lower case)."""
    steps = args.get("plan") if isinstance(args, dict) else None
    out = []
    for st in steps if isinstance(steps, list) else []:
        m = _PSEUDO_RX.match(st.strip()) if isinstance(st, str) else None
        if m is None:
            break
        out.append(m.group(1).lower())
    return out


def activity_then(fn: str, args) -> str | None:
    """(2026-12-24) the key that follows activity_of's once a reply has told it: an act that answers the round check
    first ("plan keep", "plan amend ...") and then plays a step is "move" after it. None otherwise."""
    try:
        if fn != "act":
            return None
        n = len(_pseudo_steps(args))
        steps = args.get("plan")
        return "move" if n and len(steps) > n else None
    except Exception:  # the narration never breaks a call
        return None


def plan_stages(plan) -> set:
    """(2026-12-24) which of the two plans core.plan holds stored: "setup" and/or "game" (the PlanBook, spec 2.0: a
    dict or an object whose `setup` / `game` is not None once that plan is written)."""
    out = set()
    try:
        for k in ("setup", "game"):
            v = plan.get(k) if isinstance(plan, dict) else getattr(plan, k, None)
            if v is not None:
                out.add(k)
    except Exception:  # the narration never breaks a call
        return set()
    return out


def shows_check(text) -> bool:
    """(2026-12-24) does a reply hold the round check block (PLAN_CHECK_HEAD at a line's start)?"""
    return isinstance(text, str) and _PLAN_CHECK_RX.search(text) is not None


def activity_of(fn: str, args) -> str | None:
    """(2026-12-23) the activity key (http_adapter.ACTIVITY_KEYS) a command of the agent sets as it arrives, for the
    table's narration; None: it sets none (a wait sets "board" after it, when it handed a decision: Session).
    (2026-12-24) `plan setup <body>` "setup_write", `plan game <body>` "plan_write", `plan keep` "plan_check", `plan
    amend <field>: <text>` / `plan rule ...` "plan_amend"; an act whose first steps are those forms the same (then
    "move": activity_then)."""
    args = args if isinstance(args, dict) else {}
    try:
        if fn == "act":
            pseudo = _pseudo_steps(args)
            if pseudo:
                if pseudo[0] in ("setup", "game"):
                    # the act writes a plan first: narrated as plan writing (then "move": activity_then)
                    return "setup_write" if pseudo[0] == "setup" else "plan_write"
                return "plan_check" if set(pseudo) == {"keep"} else "plan_amend"
        if fn in ACTIVITY_BY_FN:
            return ACTIVITY_BY_FN[fn]
        if fn == "state":
            return "decks" if str(args.get("detail") or "full").startswith("deck") else "board"
        if fn == "rules":
            topic = args.get("topic")
            return "card" if isinstance(topic, str) and _is_card_name(topic) else "rules"
        text = args.get("args")
        t = text.strip() if isinstance(text, str) else ""
        m = re.match(r"^(\S+)\s*(.*)$", t, re.S)
        verb, rest = (m.group(1).lower(), m.group(2).strip()) if m else ("", "")
        if fn == "lessons":
            return None if verb in ("write", "consolidate") else "lessons"
        if fn == "plan":
            if not verb:
                return "plan_read"
            if verb == "material":
                return "decks"
            if verb == "skip" and not rest:
                return "move"  # (2026-12-23) it answers the table's planning step: the game starts
            if verb in ("setup", "game"):
                if not rest:
                    return "plan_read"
                return "setup_write" if verb == "setup" else "plan_write"
            if verb == "keep":
                return "plan_check" if not rest else None
            if verb in ("amend", "rule"):
                return "plan_amend" if rest else None
            if verb == "write":
                return "plan_write" if rest else None
            gp = _game_plan_module()
            parts = gp.PARTS if gp is not None else ("plan", "combos", "threats")
            return "plan_read" if verb in parts and not rest else None
    except Exception:  # the narration never breaks a call
        return None
    return None


def bot_level_name(level) -> str:
    """The menu's name of a scripted bot level key ('hard' -> 'Normal'); an unknown key as it is."""
    return BOT_LEVEL_NAMES.get(str(level).lower(), str(level))


# S183 (battle reports): the agent's one-line reason on `act`, asked for only when the bridge is started with the
# recording switch (`serve --record-why`, `mcp_server.py --record-why`). It is stored in the seat's own trail and in the
# markers, never handed to the core, the mod or the other seat. Too long or several lines: trimmed, never refused.
WHY_MAX = 160
WHY_SENTENCE = (
    "- Recording run: give each activation plan and each important choice a one-line reason in `why` (CLI: "
    '`act --why "..."`), at most 160 characters; only the recording sees it, never the opponent.'
)


def clean_why(v) -> str | None:
    """The `why` as stored: one line (every run of white space, newlines included, is one space), at most WHY_MAX
    characters; None when empty."""
    if v is None:
        return None
    # (S183 review F1, F4) control characters are dropped and anything that cannot be written as UTF-8 (a lone
    # surrogate from a JSON body) is replaced, so the trail and the markers can always store it
    s = "".join(ch if ch.isprintable() or ch.isspace() else " " for ch in str(v))
    s = " ".join(s.split())
    s = s.encode("utf-8", "replace").decode("utf-8")
    return s[:WHY_MAX].rstrip() or None


def with_why(text: str) -> str:
    """The handbook as a recording run reads it: WHY_SENTENCE as the first bullet of 'The turn loop' (one sentence
    more, nothing else changed)."""
    head = "\n## The turn loop\n"
    i = text.find(head)
    if i < 0:
        return text + "\n" + WHY_SENTENCE + "\n"
    j = i + len(head)
    return text[:j] + WHY_SENTENCE + "\n" + text[j:]


SCORE_YOU = re.compile(r"\byou \(player\d\) mastery (\d+)/(\d+)")
SCORE_ENEMY = re.compile(r"\benemy mastery (\d+)/(\d+)")
OUTCOME = re.compile(r"(?m)^((?:AFTER YOUR|GONE \(|STOPPED|REFUSED|NOT CARRIED OUT|GAME OVER)[^\n]*|plan done[^\n]*)$")
# the prompt types' phase, for a decision body that names none (the mod's body carries `round`, not the phase)
PHASE_OF = (
    ("turn:placement", "setup"),
    ("placement", "setup"),
    ("mulligan", "setup"),
    ("setup_", "setup"),
    ("deployment_zone", "setup"),
    ("deploy", "deploy"),
    ("initiative", "deploy"),
    ("end_phase", "end_phase"),
    ("relic_claim", "end_phase"),
    ("action", "action"),
)


def reply_score(text: str) -> dict | None:
    """The mastery a reply's head line shows ({"you", "enemy", "win"}); None when the reply shows neither side."""
    you, enemy = SCORE_YOU.search(text or ""), SCORE_ENEMY.search(text or "")
    if not you and not enemy:
        return None
    win = (you or enemy).group(2)
    return {
        "you": int(you.group(1)) if you else None,
        "enemy": int(enemy.group(1)) if enemy else None,
        "win": int(win),
    }


def reply_outcome(text: str) -> str | None:
    """The first line of a reply that states what came of it (an AFTER YOUR / GONE / STOPPED / REFUSED / GAME OVER
    line, else 'plan done'), at most 200 characters; None when it states none."""
    lines = OUTCOME.findall(text or "")
    if not lines:
        return None
    pick = next((s for s in lines if not s.startswith("plan done")), lines[0])
    return pick[:200]


class Markers:
    """S183: <game folder>/markers.jsonl, one line per decision this seat's side answered (the agent's own step, a
    plan's inner step, a routine answer of the bridge) or the mod's built-in bot took for it, and one `end` line. Fed
    by the HttpAdapter's `rec` hook (its observations, as they happen) and by the session (the call around them).
    Every time is time.time() (rec.py's and the mod's clock); a time not observed stays None. Never raises into the
    game: the adapter calls it under suppress()."""

    def __init__(self, path: Path, seat: str | None, wall=time.time):
        self.path = Path(path)
        self.seat = seat
        self.wall = wall
        self.lock = threading.Lock()
        self.caps: dict = {}  # (id, gen) -> what the capture of that decision said, and when it arrived
        self.shown: dict = {}  # (id, gen) -> (shown number, t_shown)
        self.open: list = []  # answered, not yet written
        self.pending: dict | None = None  # the answer whose settle is still to come
        self.ctx: dict | None = None  # the session call running now
        self.calls = 0
        self.written = 0
        # (S183 review F3) the adapter calls this hook while it holds its own lock: nothing here touches the disk.
        # Finished rows wait in `out` and are written by drain(), which the session calls outside that lock and a
        # small daemon thread calls about once a second (so a killed server loses at most that second)
        self.out: list = []
        self.io_lock = threading.Lock()
        self._stop = threading.Event()
        self._thread = threading.Thread(target=self._pump, name="markers-writer", daemon=True)
        self._thread.start()

    def _pump(self) -> None:
        while not self._stop.wait(1.0):
            self.drain()

    def drain(self) -> None:
        """Write the finished rows (never under the adapter's lock; never raises)."""
        with self.io_lock:
            with self.lock:
                rows, self.out = self.out, []
            if not rows:
                return
            try:
                with open(self.path, "a", encoding="utf-8", newline="\n") as f:
                    for row in rows:
                        try:
                            line = json.dumps(row, ensure_ascii=False)
                            line.encode("utf-8")
                        except (ValueError, TypeError):
                            # (review F2) one row that cannot be written never blocks the rows after it
                            line = json.dumps(row, ensure_ascii=True, default=str)
                        f.write(line + "\n")
                        self.written += 1
            except OSError:
                pass

    # ---- the adapter's observations
    def __call__(self, event: str, **f) -> None:
        with self.lock:
            getattr(self, "_on_" + event, lambda **_k: None)(**f)
            self._flush()

    def _on_capture(self, id=None, gen=None, epoch=None, type=None, round=None, phase=None, t_post=None, refused=False):
        t = t_post if t_post is not None else self.wall()
        key = (id, gen)
        if key not in self.caps:
            self.caps[key] = {"t_snapshot": t, "type": type, "round": round, "phase": phase, "epoch": epoch}
        p = self.pending
        if p is not None and (p["_key"] != key or refused):
            self._settle(p, t, "refused" if refused and p["_key"] == key else "next")
            if refused and p["_key"] == key:
                p["refused"] = True

    def _on_answer(self, id=None, gen=None, epoch=None, seq=None, auto=None, t=None, type=None):
        key = (id, gen)
        cap = self.caps.get(key, {})
        ctx = self.ctx or {}
        by = auto if auto else ("agent" if ctx.get("fn") == "act" else "bridge")
        no, t_shown = self.shown.get(key, (None, None))
        m = {
            "kind": "decision",
            "seat": self.seat,
            "no": no,
            "id": id,
            "gen": gen,
            "type": type or cap.get("type"),
            "round": cap.get("round"),
            "phase": cap.get("phase") or phase_of(type or cap.get("type")),
            "by": by,
            "t_snapshot": cap.get("t_snapshot"),
            "t_shown": t_shown,
            "t_answer": ctx.get("t_answer") if by == "agent" else None,
            "t_sent": t if t is not None else self.wall(),
            "t_delivered": None,
            "t_settled": None,
            "settled_by": None,
            "refused": False,
            "reason": None,
            "plan": ctx.get("plan") if by == "agent" else None,
            "why": ctx.get("why") if by == "agent" else None,
            "outcome": None,
            "score": None,
            "seq": seq,
            "_call": ctx.get("n"),
            "_key": key,
        }
        if self.pending is not None:
            self._settle(self.pending, m["t_sent"], "next")
        self.pending = m
        self.open.append(m)

    def _on_delivered(self, seq=None, id=None, gen=None, ok=True, reason=None, t=None):
        t = t if t is not None else self.wall()
        m = next((x for x in reversed(self.open) if x["seq"] == seq and (x["id"], x["gen"]) == (id, gen)), None)
        if m is None:
            return
        m["t_delivered"] = t
        if not ok:
            m["refused"], m["reason"] = True, reason
            self._settle(m, t, "refused")

    def _on_bot(self, id=None, gen=None, reason=None, t=None):
        t = t if t is not None else self.wall()
        cap = self.caps.get((id, gen), {})
        no, t_shown = self.shown.get((id, gen), (None, None))
        self.open.append(
            {
                "kind": "decision",
                "seat": self.seat,
                "no": no,
                "id": id,
                "gen": gen,
                "type": cap.get("type"),
                "round": cap.get("round"),
                "phase": cap.get("phase") or phase_of(cap.get("type")),
                "by": "bot",
                "t_snapshot": cap.get("t_snapshot"),
                "t_shown": t_shown,
                "t_answer": None,
                "t_sent": None,
                "t_delivered": None,
                "t_settled": t,
                "settled_by": "bot",
                "refused": False,
                "reason": reason,
                "plan": None,
                "why": None,
                "outcome": None,
                "score": None,
                "seq": None,
                "_call": None,
                "_done": True,
            }
        )

    def _on_ended(self, t=None, reason=None, result=None):
        t = t if t is not None else self.wall()
        if self.pending is not None:
            self._settle(self.pending, t, "end")
        for m in self.open:
            m["_done"] = True
        self._flush()
        res = result if isinstance(result, dict) else {}
        self._write(
            {
                "kind": "end",
                "seat": self.seat,
                "t": t,
                "reason": reason,
                **{k: res.get(k) for k in ("winner", "round", "mastery")},
                "why_end": res.get("reason"),
            }
        )

    def _settle(self, m: dict, t: float, by: str) -> None:
        if m.get("t_settled") is None:
            m["t_settled"], m["settled_by"] = t, by
        if self.pending is m:
            self.pending = None

    # ---- the session's call around them
    def begin(self, fn: str, args: dict, t_wall: float | None) -> None:
        with self.lock:
            self.calls += 1
            plan = args.get("plan") if fn == "act" else None
            if isinstance(plan, str):
                plan = [plan]
            self.ctx = {
                "fn": fn,
                "n": self.calls,
                "t_answer": t_wall if fn == "act" else None,
                "plan": [s if isinstance(s, str) else json.dumps(s, sort_keys=True) for s in plan] if plan else None,
                "why": args.get("why") if fn == "act" else None,
            }

    def end(self, fn: str, out: str | None, core) -> None:
        with self.lock:
            n = (self.ctx or {}).get("n")
            sn = getattr(core, "shown_no", None) if core is not None else None
            if isinstance(sn, tuple) and len(sn) == 2 and isinstance(sn[0], tuple):
                key = (sn[0][0], sn[0][1])
                if key not in self.shown:
                    self.shown[key] = (sn[1], self.wall())
            score = reply_score(out or "") if fn == "act" else None
            outcome = reply_outcome(out or "") if fn == "act" else None
            for m in self.open:
                if m.get("_call") == n:
                    m["_done"] = True
                    if fn == "act":
                        m["score"], m["outcome"] = score, outcome
            self.ctx = None
            self._flush()
        self.drain()

    def close(self) -> None:
        """The session stops: whatever is open is written (its missing times stay None)."""
        with self.lock:
            for m in self.open:
                m["_done"] = True
            self.pending = None
            self._flush(force=True)
        self._stop.set()
        self.drain()

    def _flush(self, force: bool = False) -> None:
        keep = []
        for m in self.open:
            if force or (m.get("_done") and m.get("t_settled") is not None):
                self._write({k: v for k, v in m.items() if not k.startswith("_")})
            else:
                keep.append(m)
        self.open = keep

    def _write(self, row: dict) -> None:
        self.out.append(row)


def phase_of(dtype) -> str | None:
    t = str(dtype or "")
    for prefix, phase in PHASE_OF:
        if t.startswith(prefix):
            return phase
    return None


def carry_numbering(old: Core | None, new: Core) -> None:
    """S180 fix round (REVIEW180B m3): a second start_mod_game builds a new Core; when its first decision comes from
    the same TTS game (the mod's game id, kept across a re-pairing) the seat's decision numbering goes on from the old
    Core's (the same decision keeps its number, the next one is the next number); a new game starts at 1."""
    if old is not None and getattr(old, "game_seen", None) is not None and getattr(old, "shown_no", None) is not None:
        new._carry_no = (old.game_seen, old.shown_no)
    # the strategy layer: its switch stays as the replaced Core had it (an evaluation run that turned it off), and the
    # round card (and a situational line) already shown this round is not shown again by the new Core in the same game
    if old is not None and hasattr(old, "strategy"):
        new.strategy = old.strategy
    # the lookups' switch likewise (docs/dev/agent_lookups.md)
    if old is not None and hasattr(old, "lookups"):
        new.lookups = old.lookups
    # the game plan's and the lessons' switches likewise (docs/dev/agent_game_plan.md)
    for k in ("plan_switch", "lessons_switch"):
        if old is not None and hasattr(old, k):
            setattr(new, k, getattr(old, k))
    if hasattr(new, "_ensure_plan"):
        new._ensure_plan()
    # the hints' state, caps and counts (and the failures) go with the GAME, whatever the Seeker and the switch: a
    # re-pairing never shows a hint again or resets a cap
    if old is not None and getattr(old, "game_seen", None) is not None:
        import copy

        said = {
            k: copy.deepcopy(getattr(old, k))
            for k in (
                "hint_state",
                "hint_pending",
                "_hint_seq",
                "hint_counts",
                "hint_round_counts",
                "hints_round",
                "hint_kind_counts",
                "trigger_failures",
                # the lookups: the calls per form, the (round, unit) pairs looked up (the pointer stays quiet for
                # them), the start lines shown (never twice in one game); the pointer's counts and caps are the
                # hints' above
                "lookup_calls",
                "lookup_seen",
                "lookups_started",
                # the last view read: the lookups answer from it, so a re-paired Core asks the game side for no view
                # the command did not ask for before (fix round, drift M-7)
                "view_now",
            )
            if hasattr(old, k)
        }
        new._carry_strat = (old.game_seen, getattr(old, "strat_round", None), said)
        # the game plan (the parts and their counts, the start block and the first act's stop said, the last
        # reminder's round, the seat's own starting list, the lists read) and the lessons' state go over AT ONCE: the
        # new Core shows and keeps the plan before its first decision too. Its first decision from another TTS game
        # gives it a fresh plan (Core._check_new_game, Core._reset_plan_state)
        for k in Core.PLAN_STATE:
            if hasattr(old, k):
                setattr(new, k, copy.deepcopy(getattr(old, k)))
        new._carry_plan_game = old.game_seen


class _Job:
    """One call's work, run on its own thread so the transport can answer within the bound (LD3-2)."""

    def __init__(self, fn: str, args: dict):
        self.fn, self.args = fn, args
        self.done = threading.Event()
        self.out: str | None = None
        self.exc: BaseException | None = None
        self.t0 = time.monotonic()
        self.t_wall = time.time()  # S183: the request's arrival on rec.py's clock (a marker's t_answer)
        self.t1: float | None = None
        self.parked = False  # its caller was answered STILL RUNNING: the reply is owed to the next wait / act
        self.superseded = False  # a newer call of the seat released its waits: its caller is answered SUPERSEDED


class Session:
    def __init__(
        self,
        workdir: str | Path | None = None,
        seat: str | None = None,
        game=None,
        call_bound_s: float | None = None,
        record_why: bool = False,
    ):
        self.core: Core | None = None
        # S183: the recording switch (the `why` is asked for, kept in the trail and the markers) and the markers of a
        # TTS mod game (markers.jsonl in the game folder)
        self.record_why = bool(record_why)
        self.markers: Markers | None = None
        self.cfg: dict = {}
        self.workdir = workdir  # None: scripts/cache/bridge_games/<name>/
        self.seat = seat  # a two-agent game's seat (fixed); None: the single-seat harness
        self.game = game  # the two-agent game (two_seats.TwoSeatGame) this seat plays in
        self.lock = threading.Lock()  # one call of this seat at a time (the seat timeout waits for it too)
        self.calls = 0
        # LD3-2: the reply bound; the call running now; the finished calls whose replies are owed (their callers were
        # answered STILL RUNNING or SUPERSEDED); the event that releases a blocked wait (the adapters and core read it)
        self.call_bound_s = float(call_bound_s if call_bound_s is not None else CALL_BOUND_S)
        self.gate = threading.Lock()
        self.job: _Job | None = None
        self.owed: list[_Job] = []
        self.interrupt = threading.Event()
        self.ended_core: Core | None = None  # a game conceded or stopped: still takes `lessons write`
        # (2026-12-23) the plan whose completion the table was told of (once per plan); 2026-12-24: per stage, "setup"
        # and "game", the PlanBook each was told for (a new game's book may tell both again)
        self._plan_told: dict = {}
        # S3: the opponent style of the mod's last /setup ({"name", "switches"}; apply_style), kept for a new Core of a
        # re-pairing; None: none came (the process flags)
        self.style: dict | None = None

    def style_switches(self) -> dict | None:
        """S3: the current game's style switches (core.resolve_style's), or None (the process flags)."""
        return dict(self.style["switches"]) if self.style else None

    def apply_style(self, name: str, switches: dict) -> bool:
        """S3: the mod's /setup (HttpAdapter.on_setup, on the link's thread): the style is kept for the session and set
        on the Core (Core.set_style). Returns whether the game plan runs (the mod's planning step)."""
        c = self.core
        gid = getattr(getattr(c, "adapter", None), "game_id", None) if c is not None else None
        # (U7) the game the style was sent for: a hello of another game forgets it (forget_style)
        self.style = {"name": str(name), "switches": dict(switches), "game_id": gid}
        if c is not None and hasattr(c, "set_style"):
            c.set_style(switches)
            return getattr(c, "plan", None) is not None
        return bool(switches.get("plan")) and _game_plan_module() is not None

    def forget_style(self, game_id) -> bool | None:
        """S3 (U7; HttpAdapter.on_new_game, on the link's thread): a hello of a game this link does not resume. A
        style sent for that same game id (the TTS game re-paired on a new adapter) is kept; any other is dropped, and
        the Core plays the process flags again (Core.set_style(None)), so a game whose /setup never arrives never
        plays the previous game's style. Returns whether the game plan runs now (None: nothing changed)."""
        st = self.style
        if st is None or (st.get("game_id") is not None and st.get("game_id") == game_id):
            return None
        self.style = None
        c = self.core
        if c is not None and hasattr(c, "set_style"):
            c.set_style(None)
            return getattr(c, "plan", None) is not None
        return None

    def _trail(self, kind: str, args, reply: str) -> None:
        """Every agent-facing request and reply, as sent and as shown, in <game folder>/agent_trail.jsonl (a
        two-agent game: agent_trail_<seat>.jsonl, one per seat)."""
        d = self.cfg.get("workdir")
        if not d:
            return
        # fix round B7: a pairing code is a secret for its 5 minutes: never in the trail file
        reply = PAIRING_CODE.sub(r"\1******", reply) if isinstance(reply, str) else reply
        row = {"t": round(time.time(), 3), "kind": kind, "args": args, "reply": reply}
        if self.seat:
            row["seat"] = self.seat
        if self.core is not None and self.core.orders.lines:
            row["orders"] = list(self.core.orders.lines)
        tf = getattr(self.core, "trigger_failures", None) if self.core is not None else None
        if tf:
            row["trigger_failures"] = dict(tf)  # a broken trigger in the session record (never in a reply)
        shown = getattr(self.core, "_hint_shown_since", None) if self.core is not None else None
        if shown:
            # the hints this reply showed (scripts/agent_bridge/audit_hints.py reads them beside the views)
            row["hints"] = list(shown)
            self.core._hint_shown_since = []
        name = f"agent_trail_{self.seat}.jsonl" if self.seat else "agent_trail.jsonl"
        try:
            with open(Path(d) / name, "a", encoding="utf-8", newline="\n") as f:
                f.write(json.dumps(row, ensure_ascii=False) + "\n")
        except (OSError, ValueError):
            pass

    def start_game(self, me="player1", my_seeker="sigrith", bot_seeker="thundersteps", seed=1, bot_level="hard", **kw):
        """Harness only: a play-console game, the agent's seat against the bot."""
        if self.game is not None:
            return "this is a two-agent game: its host started it, and start_game is refused"
        if my_seeker not in SEEKERS or bot_seeker not in SEEKERS:
            return f"unknown seeker; choose from {', '.join(SEEKERS)}"
        if self.core is not None:
            self.core.stop()
        mine, theirs = f"{my_seeker}:hard", f"{bot_seeker}:{bot_level}"
        p1, p2 = (mine, theirs) if me == "player1" else (theirs, mine)
        wd = Path(self.workdir) if self.workdir else GAMES / time.strftime(f"g%Y%m%d_%H%M%S_{my_seeker}_{seed}")
        wd.mkdir(parents=True, exist_ok=True)
        ad = ConsoleAdapter(p1=p1, p2=p2, me=me, seed=int(seed), pilot=kw.get("pilot", "agent"), workdir=wd)
        ad.start()
        self.core = Core(ad, **({"routine": kw["routine"]} if kw.get("routine") else {}))
        self.cfg = dict(me=me, my_seeker=my_seeker, bot_seeker=bot_seeker, seed=seed, workdir=str(ad.dir))
        self.core.trail = lambda kind, a, reply: self._trail(kind, a, reply)
        self.core.game_dir = Path(self.cfg["workdir"]) if self.cfg.get("workdir") else None  # S298: game reports
        return (
            f"game started: you are {me} ({my_seeker}) against the {bot_level_name(bot_level)} bot ({bot_seeker}), "
            f"seed {seed}. "
            "Read handbook() once, then call wait_for_turn."
        )

    def start_mod_game(self, port: int | None = None, seat: str = "player2", **kw) -> str:
        """Stage 2 S-D: the agent's seat in a live TTS game. The mod (lua/agent_link.lua) connects to the HttpAdapter's
        server on 127.0.0.1 (http_adapter.py); the player pairs it with the code this reply shows."""
        from http_adapter import MOD_PORT, HttpAdapter, ModServer

        if self.game is not None:
            return "this is a two-agent game: its host started it, and start_mod_game is refused"
        if "mirror" not in kw:
            # S178 phase I: with lupa installed the bridge builds the agent's bodies and queries itself (the mod sends
            # a snapshot when its code stamp is ours). (connector setup) The factory boots the source the adapter
            # resolved for the game (the installed mod's code, or ours). (owner ruling 2026-12-05) The mirror is
            # REQUIRED: without it the mod built every decision itself and froze the game on each AI turn. Without
            # lupa no game starts; a game the mirror cannot run is refused at its pairing (HttpAdapter._refuse_hello).
            # AGENT_BRIDGE_ALLOW_SLOW=1 (developers and tests only) lets the mod build the decisions, as before.
            import mirror as _mirror

            slow_ok = os.environ.get("AGENT_BRIDGE_ALLOW_SLOW") == "1"
            mirror_off = os.environ.get("AGENT_BRIDGE_MIRROR", "1") == "0"
            if not mirror_off and _mirror.available():
                kw["mirror"] = lambda source=None: _mirror.MirrorSession(
                    runtime=_mirror.default_runtime(), world="facts", source=source
                )
            elif mirror_off and not slow_ok:
                return "CANNOT PLAY: AGENT_BRIDGE_MIRROR=0 turns the mirror off; set AGENT_BRIDGE_ALLOW_SLOW=1 as well."
            elif not slow_ok:
                return "CANNOT PLAY: " + _mirror.lupa_missing_note(sys.executable)
            kw.setdefault("require_mirror", not slow_ok)
            kw.setdefault("slow_ok", slow_ok)
        ad = HttpAdapter(seat=seat, **kw)
        want = MOD_PORT if port is None else int(port)
        # fix round B7: bind the new port BEFORE the old game is stopped, so a port that cannot be bound leaves the
        # old game as it was; only a TTS game of this session on the same port is stopped first (it holds the port)
        old = self.core
        old_core = old  # S180 fix round (REVIEW180B m3): its numbering carries over to the same game
        old_srv = getattr(getattr(old, "adapter", None), "server", None)
        if old is not None and want != 0 and getattr(old_srv, "port", None) == want:
            old.stop()
            old = None
        ModServer(ad, want)  # raises OSError when the port is taken
        if old is not None:
            old.stop()
        wd = Path(self.workdir) if self.workdir else GAMES / time.strftime("g%Y%m%d_%H%M%S_mod")
        wd.mkdir(parents=True, exist_ok=True)
        ad.start()
        self.core = Core(ad)
        carry_numbering(old_core, self.core)
        if self.style is not None:
            # S3: a re-pairing (the same game after a reload, or the agent's new start_mod_game) keeps the game's style:
            # the mod sends its /setup once, at the Decks screen's Ready
            self.core.set_style(self.style["switches"])
        ad.on_setup = self.apply_style
        ad.on_new_game = self.forget_style
        # (2026-12-23) the game plan's switch, told to the mod in every hello: on, a game opens with the planning step
        ad.plan_on = getattr(self.core, "plan", None) is not None
        if self.markers is not None:
            self.markers.close()
        # S183: the adapter's observations of each decision (capture, answer, ack, settle) as markers; a seat other
        # than Blue (the developer-only second agent seat) writes its own file, so two bridges may share a folder
        self.markers = Markers(Path(wd) / ("markers.jsonl" if seat == "player2" else f"markers_{seat}.jsonl"), seat)
        ad.rec = self.markers
        self.cfg = dict(me=seat, my_seeker=None, bot_seeker=None, seed=None, workdir=str(wd), mod_port=ad.server.port)
        self.core.trail = lambda kind, a, reply: self._trail(kind, a, reply)
        self.core.game_dir = Path(self.cfg["workdir"]) if self.cfg.get("workdir") else None  # S298: game reports
        if os.environ.get("AGENT_BRIDGE_RECORD_VIEWS") == "1":
            # a TTS game keeps no console record: the views, for scripts/agent_bridge/audit_hints.py
            self.core.view_record = str(Path(wd) / ("views.jsonl" if seat == "player2" else f"views_{seat}.jsonl"))
        # (round 5, L1) the bridge's own records (a decision the mod's bot took, and why) in the same trail
        ad.trail = lambda kind, a, reply: self._trail(kind, a, reply)
        ad.on_relink = self._relink
        return (
            f"waiting for the TTS mod on 127.0.0.1:{ad.server.port}: you will play {seat} (Blue). "
            + " | ".join(ad.notices())
            + ". FIRST write the pairing code to the player in your chat reply: the player does not see tool results. "
            "THEN, in the same turn, call wait_for_turn: it waits until the code is typed in TTS, so the player does "
            "not have to come back to the chat. Do not ask them to tell you when it is typed. Read handbook() once."
        )

    def _relink(self) -> None:
        """Fix round B6: the TTS mod connected again (HttpAdapter.on_relink, called before the decision is returned):
        the codes may have been renumbered, so the next view is a full one (what core.state("full") resets). The
        proper home is core.py, reading the decision's `link_epoch` (docs/progress/phase_4f.md section 7)."""
        c = self.core
        if c is not None:
            c.last = {}
            c.terrain_shown = False

    def need(self) -> Core:
        if self.core is None:
            raise RuntimeError("no game: call start_game first")
        return self.core

    def call(self, fn: str, args: dict | None = None, deadline: float | None = None) -> str:
        """One agent call, answered by `deadline` (default: now + call_bound_s; LD3-2). The work runs on its own
        thread; past the deadline the reply is a one-line STILL RUNNING and the work goes on, its reply owed.

        A newer call of the same seat never queues behind an older blocked one (a pilot killed its client during a
        wait): it releases the older call's waits (`interrupt`: the adapters' and the core's wait loops return), so
        the older call ends at once and its caller is answered SUPERSEDED. An owed reply is delivered by the seat's
        next wait (as its own reply) or act (first, the act not run: it was sent before its sender read that reply);
        a read-only call runs and says the reply is owed. An owed plain "waiting" of a released wait is dropped (the
        next wait reads the game afresh). An exception of a call answered in time is raised as before."""
        args = args or {}
        if fn == "act" and "why" in args:
            # S183: the `why` is the recording's alone: kept (trimmed to one line) only with the recording switch, and
            # never part of what the core is handed
            args = dict(args)
            why = clean_why(args.pop("why"))
            if why and self.record_why:
                args["why"] = why
        if deadline is None:
            deadline = time.monotonic() + self.call_bound_s
        while True:
            with self.gate:
                prev = self.job
                if prev is None:
                    if self.owed and fn in BLOCKING:
                        owed, self.owed = self.owed, []
                        return self._earlier(owed, fn, args)
                    self.interrupt.clear()
                    job = self.job = _Job(fn, args)
                    note = self._owed_note() if self.owed else ""
                    break
                if not prev.done.is_set():
                    prev.superseded = True
                    self.interrupt.set()
            if not prev.done.wait(max(0.0, deadline - time.monotonic())):
                return self._still_running(prev, fn, args, same=False)
        threading.Thread(target=self._run, args=(job,), name=f"bridge-{fn}", daemon=True).start()
        finished = job.done.wait(max(0.0, deadline - time.monotonic()))
        with self.gate:
            if not finished and not job.done.is_set():
                job.parked = True
                return self._still_running(job, fn, args, same=True)
            if job.superseded:
                text = (
                    f"{SUPERSEDED} a newer call of this seat took over; this {self._label(fn)} call's reply goes to it"
                )
                self._trail(fn, args, text)
                return text
        if job.exc is not None:
            raise job.exc
        return note + (job.out or "")

    def _note_seeker(self) -> None:
        """S267 (L): a TTS mod game starts with no Seeker known (`my_seeker` None): the first view names it (the Lua
        side's `me.seeker_key`, read by Core._view_lines), so `handbook` gives that Seeker's deck guide."""
        sk = getattr(self.core, "my_seeker", None) if self.core is not None else None
        if not sk:
            return
        # S269: in a mod game (a TTS link: `mod_port`) the view's Seeker wins whenever it differs: a new game in the
        # same connection gets its own guide; a console game keeps the Seeker its start_game named
        if not self.cfg.get("my_seeker") or (self.cfg.get("mod_port") is not None and sk != self.cfg["my_seeker"]):
            self.cfg["my_seeker"] = sk

    def _run(self, job: _Job) -> None:
        try:
            job.out = self._locked_call(job.fn, job.args, job.t_wall)
            self._note_seeker()
        except BaseException as e:  # handed to the caller (or owed as an error line)
            job.exc = e
        finally:
            with self.gate:
                job.t1 = time.monotonic()
                job.done.set()
                if self.job is job:
                    self.job = None
                if (job.parked or job.superseded) and not self._droppable(job):
                    self.owed.append(job)

    @staticmethod
    def _droppable(job: _Job) -> bool:
        """A released wait that read nothing (its reply a bare STATUS waiting line): nothing in it is news."""
        return (
            job.fn == "wait_for_turn"
            and job.exc is None
            and str(job.out or "").startswith("STATUS: waiting")
            and "\n" not in str(job.out or "").strip()
        )

    def _owed_note(self) -> str:
        names = ", ".join(self._label(j.fn) for j in self.owed)
        return f"NOTICE: the reply of your earlier {names} call is waiting for you: call wait for it\n"

    @staticmethod
    def _label(fn: str) -> str:
        return {"wait_for_turn": "wait", "kill_plan": "kill-plan"}.get(fn, fn)

    def _still_running(self, job: _Job, fn: str, args: dict, same: bool) -> str:
        secs = int(time.monotonic() - job.t0)
        if same:
            text = (
                f"{STILL_RUNNING} your {self._label(fn)} call is still being carried out ({secs} s so far: the game is "
                "slow or the opponent is playing); nothing is lost: call wait for its reply"
            )
        else:
            text = (
                f"{STILL_RUNNING} your earlier {self._label(job.fn)} call is still being carried out ({secs} s so "
                f"far); this {self._label(fn)} call was not run: call wait for the earlier reply"
            )
        self._trail(fn, args, text)
        return text

    def _earlier(self, jobs: list, fn: str, args: dict) -> str:
        parts = []
        for job in jobs:
            secs = int((job.t1 or time.monotonic()) - job.t0)
            body = f"error: {job.exc}" if job.exc is not None else (job.out or "")
            parts.append(
                f"(the reply of your earlier {self._label(job.fn)} call, which finished after {secs} s)\n{body}"
            )
        text = "\n".join(parts)
        if fn != "wait_for_turn":
            text += (
                f"\n(this {self._label(fn)} call was not run: the earlier reply above came first; send it again if "
                "it still applies)"
            )
        self._trail(fn, args, text)
        return text

    def _bound_core(self) -> None:
        """LD3-2 (a): the core's own waits end below the reply bound, with their own replies; the adapter's wait loops
        read the session's release event."""
        c = self.core
        if c is None:
            return
        cap = max(1.0, self.call_bound_s - WAIT_SLACK_S)
        base = getattr(c, "_bound_base", None)
        if base is None:
            base = c._bound_base = {
                "max_wait": getattr(c, "max_wait", cap),
                "act_fold_s": getattr(c, "act_fold_s", 0),
                "end_all_budget_s": getattr(c, "end_all_budget_s", cap),
            }
        c.max_wait = min(base["max_wait"], cap)
        c.act_fold_s = min(base["act_fold_s"], cap) if base["act_fold_s"] else base["act_fold_s"]
        c.end_all_budget_s = min(base["end_all_budget_s"], cap)
        c.call_s = max(1.0, self.call_bound_s - WAIT_SLACK_S / 2)
        c.interrupt = self.interrupt
        ad = getattr(c, "adapter", None)
        if ad is not None:
            with contextlib.suppress(AttributeError, TypeError):
                ad.interrupt = self.interrupt

    def _narrate(self, key: str | None, **kw) -> None:
        """(2026-12-23) the table's narration: the agent's activity key to the TTS mod's adapter (HttpAdapter.
        note_activity; another adapter has none). Never breaks a call."""
        ad = getattr(self.core, "adapter", None) if self.core is not None else None
        fn = getattr(ad, "note_activity", None)
        if key and callable(fn):
            with contextlib.suppress(Exception):
                fn(key, **kw)

    def _narrate_after(self, fn: str, args, handed0, out: str | None = None) -> None:
        """(2026-12-23) after a call: a wait or an act that handed the agent a decision is "board" (2026-12-24:
        "plan_check" when its reply `out` holds the round check block); `plan material` is followed by "setup_write"
        at the planning step, else "plan_write" (the agent composes its plan next; the table shows "decks" first); each
        of the two plans, once stored, is told to the table once (per PlanBook: a new game's book may tell it again):
        the setup plan as plan_done (an older mod ends its planning step on it), the game plan as plan_stage "game"."""
        core = self.core
        ad = getattr(core, "adapter", None) if core is not None else None
        try:
            if fn in ("wait_for_turn", "act") and handed0 is not None and getattr(ad, "handed", None) != handed0:
                self._narrate("plan_check" if shows_check(out) else "board")
            if fn == "plan" and activity_of(fn, args) == "decks":
                self._narrate("setup_write" if self._step_open(ad) else "plan_write", after_told=True)
            plan = getattr(core, "plan", None)
            note = getattr(ad, "note_plan_done", None)
            if not callable(note):
                return
            stages = plan_stages(plan)
            told = False
            if fn in ("plan", "act"):
                for stage in ("setup", "game"):
                    if stage in stages and self._plan_told.get(stage) is not plan:
                        self._plan_told[stage] = plan
                        told = told or stage == "setup"
                        note(stage)
            if not told and "setup" in stages and fn in ("wait_for_turn", "act") and self._step_open(ad):
                # (2026-12-23) the table's planning step handed to an agent whose setup plan is already stored (a
                # connector started again, a reload): the table is told again, so the step ends. Only while the step
                # is the open decision (a wait that handed it leaves it open): a plain wait after it says nothing again
                note("setup")
        except Exception:  # the narration never breaks a call
            pass

    @staticmethod
    def _step_open(ad, gp=None) -> bool:
        """(2026-12-23 fix round) is the planning step the adapter's open decision (just handed by this wait or act,
        or still open)? A plain wait after the step was closed is not."""
        cur = getattr(ad, "cur", None)
        step = getattr(gp, "STEP_TYPE", None) or _STEP_TYPE
        return isinstance(cur, dict) and prompt_key(cur) == step and getattr(ad, "cur_open", False) is True

    def _locked_call(self, fn: str, args: dict, t_wall: float | None = None) -> str:
        with self.lock:
            self._bound_core()
            self.calls += 1
            mk = self.markers
            if mk is not None:
                mk.begin(fn, args, t_wall if t_wall is not None else time.time())
            self._narrate(activity_of(fn, args))
            self._narrate(activity_then(fn, args), after_told=True)
            handed0 = getattr(getattr(self.core, "adapter", None), "handed", None)
            try:
                out = self._call(fn, args)
                self._narrate_after(fn, args, handed0, out)
            except BaseException:
                if mk is not None:
                    with contextlib.suppress(Exception):
                        mk.end(fn, None, self.core)
                raise
            # S-D: the mod adapter's lines for the agent (a pairing code, a reconnect, a switch, a long wait)
            notes = getattr(getattr(self.core, "adapter", None), "notices", None)
            if callable(notes) and fn in ("wait_for_turn", "act", "state", "pair"):
                # fix round B7: `pair` shows the pending lines too (its own code line is the reply itself)
                lines = [s for s in notes() if not (fn == "pair" and s == out)]
                if lines:
                    out = "\n".join(f"NOTICE: {s}" for s in lines) + "\n" + out
            self._trail(fn, args, out)
            if mk is not None:
                with contextlib.suppress(Exception):
                    mk.end(fn, out, self.core)
                    if fn in ("stop", "concede"):
                        mk.close()
        return out

    def _host_seekers(self, core) -> None:
        """The two Seekers as the host started the game (a headless or two-seat game; a TTS game names none): the
        lessons and the plan read them before the seat's first decision shows its own."""
        mine, enemy = self.cfg.get("my_seeker"), self.cfg.get("bot_seeker")
        if mine and enemy and hasattr(core, "host_seekers"):
            core.host_seekers = (str(mine), str(enemy))

    def _end_for_lessons(self, core, fn: str) -> str:
        """With the lessons on, a game conceded or stopped before it was over: its Core is kept for `lessons write`
        (until the next game) and the reply ends with the lessons' end line, once. "" otherwise."""
        if not getattr(core, "lessons_switch", False):
            return ""
        gp = _game_plan_module()
        if gp is None:
            return ""
        self._host_seekers(core)
        self.ended_core = core
        if core.over is None and (core.cur or {}).get("status") != "over":
            core.ended = {"outcome": "conceded" if fn == "concede" else "stopped", "round": core.round_now}
        with contextlib.suppress(Exception):
            core._plan_allowed()  # the deck lists read while the game side still answers
        if core.lessons_said:
            return ""
        core.lessons_said = True
        return "\n" + gp.LESSONS_END_LINE

    def summary(self) -> dict:
        s = self.need().summary()
        if self.game is not None:
            s = {"seat": self.seat, "calls": self.calls, **self.game.seat_summary(self.seat), **s}
        return s

    def _call(self, fn: str, args: dict) -> str:
        if fn == "start_game":
            for k, v in args.items():
                if k not in START_ARGS or not START_ARGS[k](v):
                    raise ValueError(f"start_game: argument {str(k)[:40]!r} is not allowed or has a bad value")
            return self.start_game(**args)
        if fn == "handbook":
            from core import handbook_text, seat_handbook_kw

            self._note_seeker()
            # a two-agent host with per-seat switches: this seat's own game plan / lessons section ({} otherwise)
            # (after a stop or concede there is no Core: the switches kept on the session by apply_seat_switches)
            c = self.core if self.core is not None else getattr(self, "ended_core", None)
            kw = seat_handbook_kw(c) if c is not None else dict(getattr(self, "seat_kw", None) or {})
            if getattr(self, "game", None) is not None:
                kw.setdefault("live", False)  # S292 (H1): a two-agent game is headless, also after a stop
            text = handbook_text(args.get("seeker") or self.cfg.get("my_seeker"), **kw)
            return with_why(text) if self.record_why else text
        if fn == "rules":
            from core import rules_text

            topic = str(args.get("topic", ""))
            return self.core.rules(topic) if self.core is not None else rules_text(topic)
        if fn == "lessons":
            # the lessons (docs/dev/agent_game_plan.md): after a concede or a stop the ended game's Core still takes
            # `lessons write`, until the next game starts (then self.core answers)
            core = self.core if self.core is not None else self.ended_core
            if core is None:
                core = self.need()
            self._host_seekers(core)
            return core.lessons_cmd(str(args.get("args", "")))
        core = self.need()
        if fn == "pair":
            # S-D: a fresh pairing code for the TTS mod (after a reload, or when the last one expired)
            new_code = getattr(core.adapter, "new_code", None)
            return new_code() if callable(new_code) else "pairing is for a TTS mod game only"
        if fn == "wait_for_turn":
            return core.wait_for_turn(float(args.get("timeout_s", getattr(core, "max_wait", 50))))
        if fn == "act":
            plan = args.get("plan")
            if isinstance(plan, str):
                try:
                    plan = json.loads(plan)
                except ValueError:
                    plan = [p.strip() for p in plan.split(";") if p.strip()]
            return core.act(plan)
        if fn == "reach":
            return core.reach(args.get("unit"))
        if fn == "orders":
            t = args.get("text", "")
            return core.set_orders(t if isinstance(t, list) else str(t))
        if fn == "plan":
            # the game plan (docs/dev/agent_game_plan.md): the text is kept whole (a part's own spaces and lines)
            self._host_seekers(core)
            return core.plan_cmd(str(args.get("args", "")))
        if fn in HELPERS:
            parts = [p for p in re.split(r"\s+", str(args.get("args", "")).strip()) if p]
            return core.helper(fn, *parts)
        if fn == "state":
            return core.state(args.get("detail", "full"))
        if fn == "summary":
            return json.dumps(self.summary())
        if fn in ("concede", "stop"):
            end = self._end_for_lessons(core, fn)
            if self.game is not None:
                if fn == "concede":
                    self.game.concede(self.seat)
                out = json.dumps(self.summary())
                self.game.leave(self.seat, json.loads(out))
                self.core = None
                return ("conceded; " if fn == "concede" else "stopped; ") + out + end
            out = json.dumps(core.summary())
            core.stop()
            self.core = None
            return ("conceded; " if fn == "concede" else "stopped; ") + out + end
        raise KeyError(f"unknown function {fn}")


def two_seat_sessions(
    p1_seeker: str = "sigrith",
    p2_seeker: str = "thundersteps",
    seed: int = 1,
    workdir: str | Path | None = None,
    seat_timeout: float = 0.0,
    pilots: dict | None = None,
    record_why: bool = False,
):
    """A two-agent game, started: (the game, {seat: Session}). Both seats are piloted; no seat is the bot's."""
    from two_seats import SEATS, SeatAdapter, TwoSeatGame

    if p1_seeker not in SEEKERS or p2_seeker not in SEEKERS:
        raise ValueError(f"unknown seeker; choose from {', '.join(SEEKERS)}")
    wd = Path(workdir) if workdir else GAMES / time.strftime(f"g%Y%m%d_%H%M%S_two_{p1_seeker}_{p2_seeker}_{seed}")
    wd.mkdir(parents=True, exist_ok=True)
    game = TwoSeatGame(
        p1=f"{p1_seeker}:hard",
        p2=f"{p2_seeker}:hard",
        seed=int(seed),
        workdir=wd,
        pilots=pilots,
        seat_timeout=seat_timeout,
    )
    seekers = {"player1": p1_seeker, "player2": p2_seeker}
    sessions = {}
    for seat in SEATS:
        s = Session(workdir=wd, seat=seat, game=game, record_why=record_why)
        s.core = Core(SeatAdapter(game, seat), two_seat=True)
        s.core.seat = seat
        s.core.trail = lambda kind, a, reply, s=s: s._trail(kind, a, reply)
        s.core.game_dir = Path(wd)  # S298: the game report is kept in the game folder
        opp = "player2" if seat == "player1" else "player1"
        s.cfg = dict(me=seat, my_seeker=seekers[seat], bot_seeker=seekers[opp], seed=seed, workdir=str(wd))
        sessions[seat] = s
    game.sessions = sessions
    game.start()
    return game, sessions
