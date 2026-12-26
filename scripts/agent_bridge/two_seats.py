"""Agent bridge: two-agent games. One play-console game with both seats piloted (console me=both), each seat
reached through its own SeatAdapter, Core and Session (and, over HTTP, its own token), never through the other's.

    game = TwoSeatGame(p1="sigrith:hard", p2="thundersteps:hard", seed=3, workdir=..., seat_timeout=0)
    sessions = game.sessions        # {"player1": Session, "player2": Session}, after start()

Seat separation: every request the console gets names its seat (SeatAdapter adds it; the transport never reads a
seat from a request body), and the game side (bridge.lua AB.call) builds every reply for that seat: its view, its
unit codes, its decision, its event lines (the other seat's hidden choices redacted, its face-down bid held until
both have bid). A seat's standing orders, plan, helper queries and trail live in its own Core and Session.

Waiting: a seat's wait_for_turn blocks (a condition, not the console) while the other seat decides and returns
{"status": "waiting", "who": "opponent"} at its timeout. Physical and forced steps stay automatic (each Core's
routine answers; the dice are the console's).

Timeout: with seat_timeout > 0 a decision left unanswered that long, while its seat is not inside a call, is
answered by the built-in bot (its first answer for that seat, bridge.lua AB.fallback), counted in the seat's summary
and told to the seat in its next reply.
"""

from __future__ import annotations

import contextlib
import json
import threading
import time
from pathlib import Path

from adapter import SAFE_STR, BadValue, ConsoleAdapter, GameAdapter

SEATS = ("player1", "player2")
# `serve --two-seats --game-plan-seat / --lessons-seat` (docs/dev/agent_game_plan.md, "Per-seat switches")
SEAT_CHOICES = ("p1", "p2", "both", "none")
_SEATS_OF = {"p1": ("player1",), "p2": ("player2",), "both": SEATS, "none": ()}


def other(seat: str) -> str:
    return "player2" if seat == "player1" else "player1"


def seat_switches(
    two: bool,
    game_plan: bool = False,
    lessons: bool = False,
    plan_seat: str | None = None,
    lessons_seat: str | None = None,
    lookups_seat: str | None = None,
    guide_seat: str | None = None,
) -> dict | None:
    """Per-seat game plan / lessons switches of a two-agent host: None when neither --game-plan-seat nor
    --lessons-seat is given (the host-wide switches, as before); else {seat: {"game_plan": bool, "lessons": bool}}.
    --game-plan-seat defaults to both with --game-plan, else none; --lessons-seat defaults to the plan's seats with
    --lessons, else none. S298: a seat may have the lessons (the mined notes and the threat list) without the game
    plan: the measurement's notes arm. S322: --lookups-seat (merge8.md section 6) adds a "lookups" key to each seat's
    switches (the seat named gets the combo sheet, the lookups and `threats` / `combos`; the others none of them);
    without it there is no "lookups" key and every seat is as before. S323: --guide-seat adds a "guide" key the same
    way (the seat named reads its Seeker's tuned deck guide, DECKS_TUNED.md; the others the released one; without
    it every seat reads what the host's switch says, core.tuned_guides_on: the tuned guide unless switched off). Raises
    ValueError with a plain message."""
    if plan_seat is None and lessons_seat is None and lookups_seat is None and guide_seat is None:
        return None
    if not two:
        if guide_seat is not None:
            raise ValueError("--guide-seat is for a two-agent game: add --two-seats")
        if lookups_seat is not None:
            raise ValueError(
                "--game-plan-seat, --lessons-seat and --lookups-seat are for a two-agent game: add --two-seats"
            )
        raise ValueError("--game-plan-seat and --lessons-seat are for a two-agent game: add --two-seats")
    for opt, v in (
        ("--game-plan-seat", plan_seat),
        ("--lessons-seat", lessons_seat),
        ("--lookups-seat", lookups_seat),
        ("--guide-seat", guide_seat),
    ):
        if v is not None and v not in SEAT_CHOICES:
            raise ValueError(f"{opt} takes one of {', '.join(SEAT_CHOICES)}, not {v!r}")
    plan = set(_SEATS_OF[plan_seat if plan_seat is not None else ("both" if game_plan else "none")])
    less = (set(plan) if lessons else set()) if lessons_seat is None else set(_SEATS_OF[lessons_seat])
    out = {s: {"game_plan": s in plan, "lessons": s in less} for s in SEATS}
    if lookups_seat is not None:
        for s in SEATS:
            out[s]["lookups"] = s in _SEATS_OF[lookups_seat]
    if guide_seat is not None:
        for s in SEATS:
            out[s]["guide"] = s in _SEATS_OF[guide_seat]
    return out


def arm_of(sw: dict | None) -> str | None:
    """S298: a seat's measurement arm from its switches: "plan" (the game plan and the lessons), "notes" (the lessons,
    no plan: the notes and the threat list), "plan_only" (the plan, no lessons), "control" (neither); None unknown."""
    if not isinstance(sw, dict):
        return None
    if sw.get("arm"):
        return str(sw["arm"])
    gp, le = sw.get("game_plan"), sw.get("lessons")
    if gp is None and le is None:
        return None
    lk = sw.get("lookups")
    gd = sw.get("guide")
    if gd is not None and not gp and not lk:
        # S323: "tuned" (the tuned deck guide and the notes; no plan, no sheet, no lookups), "released" (none of them)
        if gd and le:
            return "tuned"
        if not gd and not le:
            return "released"
    if lk is not None and not gp:
        # S322: with the per-seat lookups switch: "full" (notes, sheet, lookups; no plan), "sheets" (sheet and lookups
        # only), "bare" (none of them), "notes" (notes without the lookups)
        return {(True, True): "full", (False, True): "sheets", (True, False): "notes"}.get((bool(le), bool(lk)), "bare")
    return {(True, True): "plan", (False, True): "notes", (True, False): "plan_only"}.get(
        (bool(gp), bool(le)), "control"
    )


def switches_line(switches: dict) -> str:
    """The host's line on which seat has what (its console log): 'seat switches: player1 game plan + lessons,
    player2 none'."""

    def one(s: str) -> str:
        on = [
            n
            for n, k in (
                ("game plan", "game_plan"),
                ("lessons", "lessons"),
                ("lookups", "lookups"),
                ("tuned guide", "guide"),
            )
            if switches[s].get(k)
        ]
        return f"{s} {' + '.join(on) if on else 'none'}"

    return "seat switches: " + ", ".join(one(s) for s in SEATS)


def apply_seat_switches(game: TwoSeatGame, sessions: dict, switches: dict) -> None:
    """Gives each seat's Core its own switches (before any call) and records them: the first row of each seat's
    trail (kind `seat_switches`) and each seat's summary file (TwoSeatGame.leave). Nothing a seat reads changes."""
    import core as C

    # S298: the record says each seat's measurement arm (arm_of) beside its switches
    game.seat_switches = {s: {**switches[s], "arm": arm_of(switches[s])} for s in SEATS}
    for s in SEATS:
        sess = sessions[s]
        # S322: the seat's lookups (None without --lookups-seat: the Core's own, as before)
        sess.core.set_seat_switches(
            switches[s]["game_plan"],
            switches[s]["lessons"],
            lookups=switches[s].get("lookups"),
            guide=switches[s].get("guide"),  # S323 (None without --guide-seat: the host's switch, tuned_guides_on)
        )
        # the handbook's switches once the seat has stopped or conceded (its Core is gone: session.py `handbook`)
        sess.seat_kw = C.seat_handbook_kw(sess.core)
        sess._trail("seat_switches", {"seat_switches": game.seat_switches}, "")


def record_notes_store(game: TwoSeatGame, sessions: dict, facts: dict) -> None:
    """S302 (B3): the notes store this host read (cli.notes_store_facts: its path, sha256, short hash, note and
    live-note counts) in the game record: a row of each seat's trail (kind `notes_store`) and each seat's summary
    file (TwoSeatGame.leave). Nothing a seat reads changes."""
    game.notes_store = {k: facts.get(k) for k in ("path", "sha256", "sha", "notes", "live")}
    for s in SEATS:
        sessions[s]._trail("notes_store", {"notes_store": game.notes_store}, "")


def result_line(over: dict | None) -> str:
    """The game's result as the host prints it: who won, or a draw (the engine's winner "draw": both decks short at
    the same Refresh with equal mastery, owner ruling 2026-11-20; no winner reads as a draw too)."""
    if not isinstance(over, dict):
        return "game over: no result recorded"
    w = over.get("winner")
    who = "a DRAW (no winner)" if not w or w == "draw" else f"{w} won"
    tail = ", ".join(f"{k} {over[k]}" for k in ("reason", "round", "mastery") if over.get(k) not in (None, "", {}))
    return f"game over: {who}" + (f" ({tail})" if tail else "")


class TwoSeatGame:
    """One console game, both seats piloted. One console request at a time (the console is single-threaded); who
    decides now (`pending`) is known from each reply, so a waiting seat never polls the console."""

    REQUEST_TIMEOUT = 300.0  # one request: the game runs on only between the two seats' decisions (no bot turn)

    def __init__(
        self,
        p1: str = "sigrith:hard",
        p2: str = "thundersteps:hard",
        seed: int = 1,
        workdir: str | Path | None = None,
        pilots: dict | None = None,
        seat_timeout: float = 0.0,
        record: bool = True,
        lua: str = "lua",
    ):
        pilots = {s: (pilots or {}).get(s) or "agent" for s in SEATS}
        self.ad = ConsoleAdapter(
            p1=p1,
            p2=p2,
            me="both",
            seed=int(seed),
            workdir=workdir,
            pilot="agent",
            record=record,
            lua=lua,
            pilots=pilots,
        )
        self.dir = self.ad.dir
        self.cfg = dict(p1=p1, p2=p2, seed=int(seed), pilots=pilots)
        self.io = threading.Lock()  # the console: one request at a time
        self.cv = threading.Condition()  # `pending` and the stats
        self.pending: str | None = None  # a seat, "over", or None (not known yet: the next request finds out)
        self.since = time.monotonic()
        self.seat_timeout = float(seat_timeout or 0)
        self.stats = {
            s: {"deciding_s": 0.0, "waiting_s": 0.0, "timeouts": 0, "timeouts_by_type": {}, "answers": 0} for s in SEATS
        }
        self.sessions: dict = {}
        self.left: set = set()
        self.final: dict | None = None  # the game ended outside the console (a concession)
        self.over: dict | None = None  # the game-over record a seat's summary carried (result_line)
        self.stopped = False
        self._dog: threading.Thread | None = None
        # per-seat game plan / lessons switches (apply_seat_switches), written into each seat's summary file; None:
        # the host-wide switches, and the file as before
        self.seat_switches: dict | None = None
        # S302: the notes store the host read (record_notes_store), written into each seat's summary file; None: none
        self.notes_store: dict | None = None

    # ------------------------------------------------------------------ the console
    def start(self) -> None:
        self.ad.start()
        if self.seat_timeout > 0:
            self._dog = threading.Thread(target=self._watch, name="seat-timeout", daemon=True)
            self._dog.start()

    @staticmethod
    def _who(seat: str, d: dict) -> str | None:
        st = d.get("status")
        if st == "decision":
            return seat
        if st == "over":
            return "over"
        if st == "waiting" and d.get("who") == "opponent":
            return other(seat)
        return None

    def _note(self, new: str | None, answered: bool) -> None:
        with self.cv:
            if answered or new != self.pending:
                now = time.monotonic()
                if self.pending in SEATS:
                    self.stats[self.pending]["deciding_s"] += now - self.since
                self.pending, self.since = new, now
            self.cv.notify_all()

    def request(self, seat: str, req: dict) -> dict:
        """One console request for `seat` (the seat is set here, from the caller's binding, never from data)."""
        if seat not in SEATS:
            raise ValueError("not a seat")
        if self.stopped:
            raise RuntimeError("the game has stopped")
        with self.io:
            r = self.ad._call(dict(req, seat=seat), self.REQUEST_TIMEOUT)
        if r is None:
            self.stopped = True
            raise RuntimeError(f"the console did not reply within {self.REQUEST_TIMEOUT:g} s")
        op = req.get("op")
        if op == "decision":
            self._note(self._who(seat, r), False)
        elif op == "answer" and not r.get("error"):
            self.stats[seat]["answers"] += 1
            self._note(self._who(seat, r.get("next") or {}), True)
        elif op == "fallback" and not r.get("error"):
            self._note("over" if r.get("over") else r.get("pending"), True)
        return r

    # ------------------------------------------------------------------ the seat timeout
    def _watch(self) -> None:
        while not self.stopped:
            time.sleep(0.2)
            with self.cv:
                s = self.pending
                late = s in SEATS and time.monotonic() - self.since >= self.seat_timeout
            if late and not self.stopped:
                # a console that has gone is reported by the seats' own calls
                with contextlib.suppress(Exception):
                    self.fallback(s)

    def fallback(self, seat: str) -> bool:
        """The built-in bot answers `seat`'s pending decision, unless the seat is inside a call (its pilot is acting)."""
        sess = self.sessions.get(seat)
        lock = getattr(sess, "lock", None)
        if lock is not None and not lock.acquire(blocking=False):
            return False
        try:
            r = self.request(seat, {"op": "fallback"})
            if r.get("error"):
                return False
            ty = str(r.get("type"))
            with self.cv:
                st = self.stats[seat]
                st["timeouts"] += 1
                st["timeouts_by_type"][ty] = st["timeouts_by_type"].get(ty, 0) + 1
            if sess is not None and sess.core is not None:
                # the decision it was shown is answered: an act on it is refused, and (S180 fix round, REVIEW180B
                # M1) no later decision is its re-ask under its number
                sess.core.taken_elsewhere()
                sess.core.events.append(
                    f"TIMEOUT: no answer within {self.seat_timeout:g} s, so the built-in bot answered {ty} for you "
                    f"({r.get('delivered')})"
                )
                sess._trail("timeout", {"type": ty, "seconds": self.seat_timeout}, str(r.get("delivered")))
            return True
        finally:
            if lock is not None:
                lock.release()

    # ------------------------------------------------------------------ the seats
    def concede(self, seat: str) -> None:
        with self.cv:
            if self.final is None:
                self.final = {"status": "over", "winner": other(seat), "reason": f"{seat} conceded", "round": None}
            self.pending = "over"
            self.cv.notify_all()

    def seat_summary(self, seat: str) -> dict:
        with self.cv:
            st = dict(self.stats[seat])
            st["timeouts_by_type"] = dict(st["timeouts_by_type"])
            if self.pending == seat:
                st["deciding_s"] += time.monotonic() - self.since
        st["deciding_s"] = round(st["deciding_s"], 1)
        st["waiting_s"] = round(st["waiting_s"], 1)
        return st

    def leave(self, seat: str, summary: dict | None = None) -> None:
        """A seat is done (stop / concede): its summary is written; the console stops once both seats have left."""
        if summary is not None:
            if self.seat_switches is not None:
                # the record only (the seat's reply was sent before): which seat had the game plan and the lessons
                summary = {**summary, "seat_switches": self.seat_switches}
            if self.notes_store is not None:
                summary = {**summary, "notes_store": self.notes_store}
            try:
                with open(Path(self.dir) / f"summary_{seat}.json", "w", encoding="utf-8", newline="\n") as f:
                    f.write(json.dumps(summary, ensure_ascii=False, indent=1) + "\n")
            except OSError:
                pass
            if isinstance(summary.get("over"), dict) and self.over is None:
                self.over = summary["over"]
        self.left.add(seat)
        if self.left >= set(SEATS):
            self.stop()

    def result_line(self) -> str:
        """The host's one line on the game's end (round 10: a draw is said as a draw, owner ruling 2026-11-20)."""
        return result_line(self.over or self.final)

    def stop(self) -> None:
        self.stopped = True
        with self.cv:
            self.cv.notify_all()
        with self.io:
            self.ad.stop()


class SeatAdapter(GameAdapter):
    """One seat's door to a TwoSeatGame: the GameAdapter a Core sees. Every request it sends names its own seat."""

    def __init__(self, game: TwoSeatGame, seat: str):
        if seat not in SEATS:
            raise ValueError("not a seat")
        self.game, self.seat = game, seat

    def start(self) -> None:
        pass  # the game is started once, by its host

    def decision(self, timeout_s: float = 50.0) -> dict:
        g = self.game
        t0 = time.monotonic()
        events: list = []
        while True:
            if g.final is not None:
                return dict(g.final, events=events)
            with g.cv:
                tw = time.monotonic()
                while g.pending not in (None, self.seat, "over") and not g.stopped:
                    left = timeout_s - (time.monotonic() - t0)
                    # LD3-2 (b): a newer call of this seat releases the wait (polled: the release does not notify)
                    if left <= 0 or self.released():
                        break
                    g.cv.wait(min(left, 0.25))
                g.stats[self.seat]["waiting_s"] += time.monotonic() - tw
                blocked = g.pending not in (None, self.seat, "over")
            if g.final is not None:
                return dict(g.final, events=events)
            if blocked or g.stopped:
                return {"status": "waiting", "who": "opponent", "events": events}
            r = g.request(self.seat, {"op": "decision"})
            events += r.get("events") or []
            if (
                r.get("status") == "waiting"
                and r.get("who") == "opponent"
                and time.monotonic() - t0 < timeout_s
                and not self.released()
            ):
                continue
            return dict(r, events=events)

    def answer(
        self, dec_id: int, code: str | None = None, value=None, timeout_s: float = 50.0, auto: str | None = None
    ) -> dict:
        if self.game.final is not None:
            return {"error": "the game is over", "next": dict(self.game.final)}
        return self.game.request(self.seat, ConsoleAdapter.answer_request(dec_id, code, value, auto))

    def view(self, active: str | None = None, full: bool = False) -> dict:
        if active is not None and not (isinstance(active, str) and SAFE_STR.match(active)):
            raise BadValue("active must be a unit id")
        r = self.game.request(self.seat, {"op": "view", "active": active, "full": bool(full)})
        return (r or {}).get("view") or {}

    def query(self, op: str, **kw) -> dict:
        return self.game.request(self.seat, ConsoleAdapter.query_request(op, **kw))

    def stop(self) -> None:
        pass  # the seat's Session leaves the game (TwoSeatGame.leave); the console stops when both have
