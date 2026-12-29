"""Agent bridge: a CLI over the same core, for pilots measured through Bash.

    python scripts/agent_bridge/cli.py serve [--port 8765] [--me player1] [--my-seeker sigrith]
                                             [--bot-seeker thundersteps] [--seed 1] [--no-game]
    python scripts/agent_bridge/cli.py wait [--timeout 100]
    python scripts/agent_bridge/cli.py act "move 3,-2" "attack E1" "end"      (or one JSON list)
    python scripts/agent_bridge/cli.py state [full | brief | terrain]            (--brief = brief)
    python scripts/agent_bridge/cli.py reach [M3]
    python scripts/agent_bridge/cli.py rules [topic | card / skill / relic name]
    python scripts/agent_bridge/cli.py handbook [seeker]
    python scripts/agent_bridge/cli.py summary | stop
    python scripts/agent_bridge/cli.py serve --mod [--mod-port 8766]            (Blue in a live TTS game)
    python scripts/agent_bridge/cli.py pair                                      (a fresh pairing code)

`serve` runs the game host (one game) on 127.0.0.1 only; every other command is one HTTP request to it and
prints the reply text.

Two-agent games (both seats piloted, no bot seat):

    python scripts/agent_bridge/cli.py serve --two-seats [--p1-seeker sigrith] [--p2-seeker thundersteps]
                                             [--seed 1] [--seat-timeout 0] [--pilot1 NAME] [--pilot2 NAME]
    python scripts/agent_bridge/cli.py --token-file <token file>_player1 wait      (each pilot its own file)

One port, one token per seat (<token file>_player1, <token file>_player2): the token names the seat, so a pilot
reaches only its own seat; a request body never names a seat (a `seat` field is refused).

Security: any web page in the player's browser can send a request to 127.0.0.1, so the host accepts a request
only when it carries `Authorization: Bearer <token>` (a fresh secrets.token_urlsafe(32) per serve and seat, written
to a token file only the user can read, which the client commands read), no `Origin` header (browsers always send
one on a cross-site POST; this CLI never does) and `Content-Type: application/json`; only the functions in
FUNCTIONS may be called, and start_game only with the arguments in START_ARGS.
"""

from __future__ import annotations

import argparse
import contextlib
import hmac
import json
import os
import secrets
import sys
import threading
import time
import urllib.error
import urllib.request
from http.server import BaseHTTPRequestHandler
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
from core import CONTENT_SETS, Orders  # noqa: E402
from http_adapter import HANDLER_TIMEOUT_S, ExclusiveHTTPServer, local_host  # noqa: E402
from session import (  # noqa: E402
    CLIENT_TIMEOUT_S,
    SEEKERS,
    START_ARGS,
    Session,
    two_seat_sessions,
)
from two_seats import (  # noqa: E402
    COMMUNITY_MODES,
    SEAT_CHOICES,
    SEAT_COMMUNITY_MODES,
    apply_seat_switches,
    record_notes_store,
    seat_switches,
    switches_line,
)

# S292 (H12): the helpers' --help lines (the handbook has the full forms)
HELPER_HELP = {
    "threats": "threats [unit]: who can attack each unit this round and how, with the odds of one attack",
    "odds": "odds <attacker> <target> [with <skill>]: hit / graze / crit, damage, the chance this attack defeats it, "
    "retaliation, mastery at stake",
    "combos": "combos [unit]: spells, skills, relic and legacy verbs usable now (the active unit, or the one named); "
    "combos sheet: your Seeker's sheet again",
    "husks": "husks: who claims at the end phase as things stand, who can get there this round and next",
    "kill-plan": "kill-plan <enemy> | all: your units that can still attack it this round and the chance to defeat it",
    # (2026-12-24, the plan rework) the two plans and their changes; S296: the plan never stops a game step
    "plan": "plan ...: your setup plan and game plan, when your seat has them. 'plan help' has the fields. Forms: "
    "plan setup (then one field per line: bid: max <N>, corner:, r1:, terrain:, husks:); plan game (then one field per "
    "line: win:, targets:, carrier:, echo:, husks:, rule:, note:); plan amend <field>: <text>; plan rule <n>: <rule>; "
    "plan rule <n> off; plan material; plan skip. Quote the whole body as one argument, or give one quoted argument "
    "per field line.",
    "lessons": "lessons ...: notes from earlier games, when your seat has them ('lessons help' has the forms)",
}

DEFAULT_PORT = 8765
TOKEN_FILE = Path(os.environ.get("AGENT_BRIDGE_TOKEN_FILE") or (Path.home() / ".malediction_agent_bridge" / "token"))
FUNCTIONS = {
    "wait_for_turn",
    "act",
    "state",
    "reach",
    "orders",
    "threats",
    "odds",
    "combos",
    "husks",
    "kill_plan",
    "rules",
    "handbook",
    "summary",
    "stop",
    "concede",
    "start_game",
    "pair",  # S-D: a fresh pairing code for the TTS mod
    # the game plan and the lessons (docs/dev/agent_game_plan.md): accepted only while their switch is on (SWITCHED);
    # while off they are refused as unknown, as before they existed
    "plan",
    "lessons",
}
SWITCHED = {"plan": "AGENT_BRIDGE_GAME_PLAN", "lessons": "AGENT_BRIDGE_LESSONS"}
# a two-agent host's per-seat switches (two_seats.seat_switches): the key each switched function reads
SEAT_SWITCH_KEY = {"plan": "game_plan", "lessons": "lessons"}
# S3 (U15): the key each switched function reads in a game style's switches (core.resolve_style)
STYLE_SWITCH_KEY = {"plan": "plan", "lessons": "lessons"}
# S322: the lookups' commands, refused for a seat whose per-seat lookups switch is off (`serve --two-seats
# --lookups-seat`); not in SWITCHED: with no per-seat switch they stay open for every seat, as before
LOOKUP_FNS = ("threats", "combos")
MAX_BODY = 64 * 1024


def write_token(path: Path) -> str:
    token = secrets.token_urlsafe(32)
    path.parent.mkdir(parents=True, exist_ok=True)
    # created for the user only (POSIX mode 600; on Windows the file inherits the user profile's ACL)
    fd = os.open(str(path), os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w", encoding="utf-8") as f:
        f.write(token)
    with contextlib.suppress(OSError):
        os.chmod(path, 0o600)
    return token


def token_seat(auth: str, tokens: dict) -> tuple[bool, str | None]:
    """(accepted, seat) for an Authorization header: `tokens` maps each seat (None: the single-seat host) to its
    token; every token is compared (constant time each), and the seat is the one whose token matched."""
    got = auth[7:].encode() if auth.startswith("Bearer ") else b""
    hit, seat = False, None
    for s, tok in tokens.items():
        if hmac.compare_digest(got, tok.encode()) and got:
            hit, seat = True, s
    return hit, seat


def switched_on(fn: str, seat: str | None, switches: dict | None, style: dict | None = None) -> bool:
    """Whether a switched function (SWITCHED) is on for this request: the seat's own switch when the host has
    per-seat switches (`serve --two-seats --game-plan-seat / --lessons-seat`), else (S3, U15) the single-seat host's
    game style (the mod's /setup: Session.style_switches), else the host's variable."""
    if switches is not None and seat in switches:
        return bool(switches[seat].get(SEAT_SWITCH_KEY[fn]))
    if style is not None:
        return bool(style.get(STYLE_SWITCH_KEY[fn]))
    return os.environ.get(SWITCHED[fn]) == "1"


def check_request(
    headers, body_bytes: bytes, tokens, switches: dict | None = None, style: dict | None = None
) -> tuple[int, str, dict | None, str | None]:
    """(status, error, body, seat) for one request: 200, the parsed body and the token's seat when it may run.
    `tokens` is one token (the single-seat host) or {seat: token} (a two-agent host); `switches` the two-agent host's
    per-seat switches (None: the host-wide ones); `style` (S3, U15) the single-seat host's game style switches
    (core.resolve_style's, from the mod's /setup; None: none came). A function switched off for the seat is refused
    as unknown, the same reply as a host without the switch."""
    if isinstance(tokens, str):
        tokens = {None: tokens}
    ok, seat = token_seat(headers.get("Authorization") or "", tokens)
    if not ok:
        return 401, "missing or wrong token", None, None
    if headers.get("Origin") is not None:
        return 403, "requests from a web page are refused", None, None
    if not local_host(headers.get("Host")):
        # S-D fix round B7: a DNS-rebinding page reaches 127.0.0.1 under its own host name
        return 403, "requests addressed to another host are refused", None, None
    if (headers.get("Content-Type") or "").split(";")[0].strip().lower() != "application/json":
        return 415, "the body must be application/json", None, None
    try:
        body = json.loads(body_bytes or b"{}")
    except ValueError:
        return 400, "the body is not JSON", None, None
    if not isinstance(body, dict):
        return 400, "the body must be a JSON object", None, None
    fn, args = body.get("fn"), body.get("args") or {}
    if fn not in FUNCTIONS or (fn in SWITCHED and not switched_on(fn, seat, switches, style)):
        return 400, f"unknown function {str(fn)[:40]!r}", None, None
    if fn in LOOKUP_FNS and switches is not None and seat in switches and switches[seat].get("lookups", True) is False:
        # S322: a seat without the lookups (a two-agent host's --lookups-seat names the other seat or none)
        return 400, f"the lookup {fn!r} is off for this seat in this game", None, None
    if fn in LOOKUP_FNS and (switches is None or seat not in switches) and style is not None and not style.get("sheet"):
        # S3 (U15): the game's style takes the lookups away (mstats, as the csd arm's --lookups-seat none)
        return 400, f"the lookup {fn!r} is off for this seat in this game", None, None
    if not isinstance(args, dict):
        return 400, "args must be an object", None, None
    if "seat" in body or "seat" in args:
        # the seat is the token's: a request never names one
        return 400, "a request never names a seat (the token does)", None, None
    if fn == "start_game":
        if seat is not None:
            return 400, "start_game is refused in a two-agent game (the host started it)", None, None
        for k, v in args.items():
            if k not in START_ARGS:
                return 400, f"start_game takes no argument {str(k)[:40]!r}", None, None
            if not START_ARGS[k](v):
                return 400, f"start_game: bad {k}", None, None
    return 200, "", body, seat


def seat_token_file(base: Path, seat: str) -> Path:
    return Path(f"{base}_{seat}")


def make_httpd(port: int, handler):
    """The host's server on 127.0.0.1, owning its port alone (S-D fix round B1: no co-bound second server on
    Windows), its handler threads with a socket timeout."""
    if getattr(handler, "timeout", None) is None:
        handler.timeout = HANDLER_TIMEOUT_S
    return ExclusiveHTTPServer(("127.0.0.1", int(port)), handler)


NOTE_STATUS = ("live", "retired")
NOTE_KINDS = ("play", "connector")


def notes_store_facts(path) -> dict:
    """S302 (B3): a notes store checked before any game sees it: {"path", "sha256", "sha" (its first 16 characters,
    the hash notes_view.snapshot records), "notes" (all), "live" (live play notes with evidence: the ones a pick can
    show)}. ValueError with a plain message when the file cannot be read, is not JSON, has the wrong shape (a dict
    with a list `notes`; each note a dict with a text `id` (unique), a text `text`, a dict `keys`, `status` live or
    retired, `kind` play or connector) or holds no live play note."""
    import hashlib

    p = Path(path)
    try:
        raw = p.read_bytes()
    except OSError as e:
        raise ValueError(f"the notes file {p} cannot be read ({type(e).__name__}: {e.strerror or e})") from None
    try:
        st = json.loads(raw.decode("utf-8-sig"))
    except (UnicodeDecodeError, ValueError) as e:
        raise ValueError(f"the notes file {p} is not JSON ({e})") from None
    if not isinstance(st, dict) or not isinstance(st.get("notes"), list):
        raise ValueError(f"the notes file {p} is not a notes store: a JSON object with a list `notes`")
    bad, seen = [], set()
    for i, n in enumerate(st["notes"]):
        if not isinstance(n, dict):
            bad.append(f"note {i}: not an object")
            continue
        nid = n.get("id")
        who = f"note {i} ({nid!r})" if nid is not None else f"note {i}"
        if not isinstance(nid, str) or not nid.strip():
            bad.append(f"{who}: no text id")
        elif nid in seen:
            bad.append(f"{who}: id given twice")
        seen.add(nid)
        if not isinstance(n.get("text"), str) or not n["text"].strip():
            bad.append(f"{who}: no text")
        if not isinstance(n.get("keys"), dict):
            bad.append(f"{who}: `keys` is not an object")
        if n.get("status") not in NOTE_STATUS:
            bad.append(f"{who}: status {n.get('status')!r} (live or retired)")
        if n.get("kind", "play") not in NOTE_KINDS:
            bad.append(f"{who}: kind {n.get('kind')!r} (play or connector)")
        if "evidence" in n and n["evidence"] is not None and not isinstance(n["evidence"], dict):
            bad.append(f"{who}: `evidence` is not an object")
    if bad:
        more = f" (and {len(bad) - 5} more)" if len(bad) > 5 else ""
        raise ValueError(f"the notes file {p} has malformed notes: {'; '.join(bad[:5])}{more}")
    # S322: a written note (source "written", merge8.md) is live with no evidence: it states a rule, not a count
    live = [
        n
        for n in st["notes"]
        if n.get("status") == "live"
        and n.get("kind", "play") == "play"
        and (isinstance(n.get("evidence"), dict) or n.get("source") == "written")
    ]
    if not live:
        raise ValueError(
            f"the notes file {p} holds no live play note ({len(st['notes'])} notes, none live, of kind play and with "
            "evidence): a treated seat would be shown nothing"
        )
    sha = hashlib.sha256(raw).hexdigest()
    return {"path": str(p), "sha256": sha, "sha": sha[:16], "notes": len(st["notes"]), "live": len(live)}


def serve(args) -> int:
    if getattr(args, "strategy", False):
        # the per-Seeker layer ON for this host (core.strategy_on reads it; off by default since 2026-12-19): set
        # before any session or Core is made. `--no-strategy` (the old switch) is accepted and changes nothing.
        os.environ["AGENT_BRIDGE_STRATEGY"] = "1"
    if getattr(args, "hints_off", None):
        os.environ["AGENT_BRIDGE_HINTS_OFF"] = str(args.hints_off)
    if getattr(args, "lookups", False):
        # the lookups ON for this host (core.lookups_on; docs/dev/agent_lookups.md; off by default)
        os.environ["AGENT_BRIDGE_LOOKUPS"] = "1"
    if getattr(args, "released_guides", False):
        # the tuned deck guides OFF for this host (core.tuned_guides_on; on by default since 2026-12-26): every seat
        # without its own --guide-seat switch reads the released DECKS.md
        os.environ["AGENT_BRIDGE_TUNED_GUIDES"] = "0"
    if getattr(args, "community", None):
        # the community mode ON for this host (core.community_mode; off by default): every seat without its own
        # --community-seat switch reads the community advice
        os.environ["AGENT_BRIDGE_COMMUNITY"] = str(args.community)
    if getattr(args, "content_set", None):
        # S407: the content set the community advice is read from (core.content_set), before any seat reads it
        os.environ["AGENT_BRIDGE_CONTENT_SET"] = str(args.content_set)
    two = args.two_seats or args.me == "both"
    try:
        # a two-agent host's per-seat switches (docs/dev/agent_game_plan.md, "Per-seat switches"); None: host-wide
        switches = seat_switches(
            two,
            bool(getattr(args, "game_plan", False)),
            bool(getattr(args, "lessons", False)),
            getattr(args, "game_plan_seat", None),
            getattr(args, "lessons_seat", None),
            getattr(args, "lookups_seat", None),
            guide_seat=getattr(args, "guide_seat", None),
            community_seat=getattr(args, "community_seat", None),
            community_mode=getattr(args, "community_mode", None),
            # S302: the seat that plays a community deck list (two_seats.seat_switches checks it here, before any game)
            deck_seat=getattr(args, "deck_seat", None),
            deck_list=getattr(args, "deck_list", None),
            # S395: the file the deck seat's list is read from (default community_decks.json) and its advice switch
            deck_file=getattr(args, "deck_file", None),
            deck_advice=getattr(args, "deck_advice", None),
            seekers={
                "player1": getattr(args, "p1_seeker", None) or getattr(args, "my_seeker", None),
                "player2": getattr(args, "p2_seeker", None) or getattr(args, "bot_seeker", None),
            },
        )
    except ValueError as e:
        raise SystemExit(str(e)) from None
    if switches is not None:
        # each seat's Core gets its own switches (apply_seat_switches); the host-wide variables stay off, so nothing
        # read from them turns a seat's game plan or lessons on
        os.environ.pop("AGENT_BRIDGE_GAME_PLAN", None)
        os.environ.pop("AGENT_BRIDGE_LESSONS", None)
    else:
        if getattr(args, "game_plan", False):
            # the game plan ON for this host (core.game_plan_on; docs/dev/agent_game_plan.md; off by default)
            os.environ["AGENT_BRIDGE_GAME_PLAN"] = "1"
        if getattr(args, "lessons", False):
            # the lessons ON (core.lessons_on; off by default); `--lessons-file` names their local file
            os.environ["AGENT_BRIDGE_LESSONS"] = "1"
    if getattr(args, "lessons_file", None):
        os.environ["AGENT_BRIDGE_LESSONS_FILE"] = str(Path(args.lessons_file).resolve())
    notes_store = None
    if getattr(args, "notes_file", None):
        # S302 (B3): a notes store that cannot be read, has the wrong shape or holds no live note stops the host here,
        # before any game: a treated seat never plays silently without its notes
        try:
            notes_store = notes_store_facts(args.notes_file)
        except ValueError as e:
            raise SystemExit(f"serve: {e}") from None
        # S298: the mined notes store (notes_view.py), read ONCE here: every game of this host sees the same snapshot
        os.environ["AGENT_BRIDGE_NOTES_FILE"] = str(Path(args.notes_file).resolve())
        try:
            import notes_view

            snap = notes_view.snapshot()
        except ImportError:
            snap = None
        if snap is not None and snap.get("sha") != notes_store["sha"]:
            raise SystemExit(
                f"serve: the notes file {args.notes_file} changed while the host started (hash {notes_store['sha']}, "
                f"then {snap.get('sha')}{', ' + snap['error'] if snap.get('error') else ''}): start again"
            )
        print(
            f"notes store: {notes_store['path']}, sha256 {notes_store['sha256']}, {notes_store['live']} live play "
            f"notes of {notes_store['notes']}",
            flush=True,
        )
    plan_seats = sorted(s for s, sw in (switches or {}).items() if (sw or {}).get("community") == "plan")
    if plan_seats:
        # Step 12, fix round 3 (R2, R20, and the notes group's refused-store check): a seat in the `plan` community
        # mode whose content is not all here, or whose community notes store is refused, stops the host here, before
        # any game (never silently a seat without its treatment); the files' hashes are printed
        import core  # noqa: PLC0415

        problem = core.community_problem()
        if problem:
            raise SystemExit(f"serve: the plan community mode ({', '.join(plan_seats)}) cannot run: {problem}")
        print(
            "community content: "
            + ", ".join(f"{n} {str(s)[:16]}" for n, s in core.community_files_sha(fresh=True).items()),
            flush=True,
        )
    if two:
        if args.no_game:
            raise SystemExit("--two-seats starts its game: --no-game does not apply")
        tokens = {seat: write_token(seat_token_file(Path(args.token_file), seat)) for seat in ("player1", "player2")}
        game, sessions = two_seat_sessions(
            p1_seeker=args.p1_seeker or args.my_seeker,
            p2_seeker=args.p2_seeker or args.bot_seeker,
            seed=args.seed,
            workdir=args.workdir,
            seat_timeout=args.seat_timeout,
            pilots={"player1": args.pilot1, "player2": args.pilot2},
            record_why=args.record_why,
        )
        if args.call_s is not None:
            for sess in sessions.values():
                sess.call_bound_s = float(args.call_s)
        if switches is not None:
            apply_seat_switches(game, sessions, switches)
        if notes_store is not None:
            # S302 (B3): the store's hash and live-note count in the game record (each seat's trail and summary file)
            record_notes_store(game, sessions, notes_store)
        print(
            f"two-agent game started: player1 ({args.p1_seeker or args.my_seeker}) against player2 "
            f"({args.p2_seeker or args.bot_seeker}), seed {args.seed}, seat timeout "
            f"{(str(args.seat_timeout) + ' s') if args.seat_timeout else 'off'}; game folder {game.dir}; token files "
            + ", ".join(str(seat_token_file(Path(args.token_file), s)) for s in ("player1", "player2"))
            + (f"; {switches_line(switches)}" if switches is not None else ""),
            flush=True,
        )
    else:
        session = Session(workdir=args.workdir, call_bound_s=args.call_s, record_why=args.record_why)
        sessions = {None: session}
        # LD3-2 (b): no host lock: the session runs one call at a time itself, and a newer call releases a blocked one
        # (a lock here kept every later call behind the handler of a killed client)
        tokens = {None: write_token(Path(args.token_file))}
        if args.mod:
            # S-D: the agent's seat is Blue in a live TTS game; the mod connects to its own port (127.0.0.1 only)
            print(session.start_mod_game(port=args.mod_port), flush=True)
        elif not args.no_game:
            print(
                session.start_game(me=args.me, my_seeker=args.my_seeker, bot_seeker=args.bot_seeker, seed=args.seed),
                flush=True,
            )
        else:
            print("no game started", flush=True)
    left: set = set()

    class H(BaseHTTPRequestHandler):
        def log_message(self, *a):
            pass

        def reply(self, code: int, text: str):
            data = text.encode("utf-8")
            self.send_response(code)
            self.send_header("Content-Type", "text/plain; charset=utf-8")
            self.send_header("Content-Length", str(len(data)))
            self.end_headers()
            self.wfile.write(data)

        def do_GET(self):
            self.reply(405, "POST only")

        def do_POST(self):
            n = int(self.headers.get("Content-Length") or 0)
            if n > MAX_BODY:
                self.reply(413, "body too large")
                return
            # S3 (U15): the single-seat host follows the game's style (the mod's /setup) before the process flags
            style = None if two else sessions[None].style_switches()
            code, err, body, seat = check_request(self.headers, self.rfile.read(n), tokens, switches, style)
            if code != 200:
                self.reply(code, "refused: " + err)
                return
            # the token's own seat: the session is chosen by the token, never by anything in the body
            sess = sessions[seat]
            # LD3-2: the reply is due within the session's bound from the request's arrival (the session serialises
            # the seat's calls; a newer one releases an older blocked one)
            deadline = time.monotonic() + sess.call_bound_s
            try:
                text, code = sess.call(body["fn"], body.get("args") or {}, deadline=deadline), 200
            except Exception as e:
                text, code = f"error: {e}", 400
            self.reply(code, text)
            if body["fn"] in ("stop", "concede") and two:
                left.add(seat)
            if (body["fn"] == "stop" and not two) or (two and left >= {"player1", "player2"}):
                threading.Thread(target=httpd.shutdown, daemon=True).start()

    httpd = make_httpd(args.port, H)
    print(f"serving on 127.0.0.1:{args.port}", flush=True)
    httpd.serve_forever()
    if two:
        # round 10: the host's own record of the result, a draw said as a draw (owner ruling 2026-11-20)
        print(game.result_line(), flush=True)
    return 0


def call(port: int, fn: str, a: dict, token_file: Path = TOKEN_FILE) -> str:
    token = Path(token_file).read_text(encoding="utf-8").strip()
    req = urllib.request.Request(
        f"http://127.0.0.1:{port}/",
        data=json.dumps({"fn": fn, "args": a}).encode("utf-8"),
        headers={"Content-Type": "application/json", "Authorization": f"Bearer {token}"},
        method="POST",
    )
    try:
        with urllib.request.urlopen(req, timeout=CLIENT_TIMEOUT_S) as r:
            return r.read().decode("utf-8")
    except urllib.error.HTTPError as e:
        return e.read().decode("utf-8")
    except TimeoutError as e:
        return timeout_line(fn, e)
    except urllib.error.URLError as e:
        if isinstance(e.reason, TimeoutError):
            return timeout_line(fn, e)
        return f"error: the agent bridge on 127.0.0.1:{port} cannot be reached ({e.reason})"
    except (ConnectionError, OSError) as e:
        # a reply cut off mid-read (the bridge stopped, a reset): one line, never a traceback
        return f"error: the agent bridge connection broke ({type(e).__name__}: {e})"


def timeout_line(fn: str, _err=None) -> str:
    """LD3-2: the client's own timeout as one clean line (the call goes on in the bridge; its reply is the next
    call's)."""
    name = {"wait_for_turn": "wait", "kill_plan": "kill-plan"}.get(fn, fn)
    return (
        f"still waiting: the bridge did not answer your {name} call within {int(CLIENT_TIMEOUT_S)} s (it goes on "
        "there): call wait again"
    )


def orders_text(parts: list) -> str:
    """The `orders` arguments as one order text. S292 (A8, 108_p2: two quoted orders glued into one bogus order):
    quoted arguments (any with a space inside) are one order line each; S292 fix round (C2: an unquoted
    `orders absorb never` became two refused lines): plain words are one order, joined with spaces."""
    parts = [str(p) for p in parts]
    if any(" " in p.strip() for p in parts):
        return "\n".join(parts)
    return " ".join(parts)


# (2026-12-24) the fields of `plan setup` / `plan game` (spec 2.1): in plain words, each starts a new line
PLAN_FIELDS = {"terrain", "husks", "bid", "corner", "r1", "win", "targets", "carrier", "echo", "rule", "note"}


def plan_text(parts: list) -> str:
    """The `plan` arguments as one text (2026-12-24). A `plan setup` / `plan game` body keeps its lines: a quoted
    argument (one with a space or a line break inside) is a line of its own, a whole body in one argument passes
    unchanged, and in plain words each field name (`bid:`, `win:`, `rule:` ...) starts a new line. Every other form is
    joined with spaces, as before (S292 learned this on `orders`: quoted lines glued into one were refused)."""
    parts = [str(p) for p in parts]
    if len(parts) < 2 or parts[0].strip().lower() not in ("setup", "game"):
        return " ".join(parts)
    lines: list[str] = []
    cur: list[str] = []
    for p in parts[1:]:
        if any(c.isspace() for c in p.strip()):
            if cur:
                lines.append(" ".join(cur))
                cur = []
            lines += [ln.strip() for ln in p.strip().splitlines() if ln.strip()]
            continue
        w = p.strip()
        if not w:
            continue
        if cur and w.endswith(":") and w[:-1].lower() in PLAN_FIELDS:
            lines.append(" ".join(cur))
            cur = []
        cur.append(w)
    if cur:
        lines.append(" ".join(cur))
    return "\n".join([parts[0].strip()] + lines)


def clean_steps(steps: list) -> list:
    """The act command's steps: one argument per step, or one JSON list. Round 16 (v27 p2 report 4: a shell kept a
    step's own quotes, '"move 3.4,5"'): quotes around a whole step are dropped."""
    if len(steps) == 1 and steps[0].lstrip().startswith("["):
        steps = json.loads(steps[0])
    out = []
    for s in steps:
        t = str(s).strip()
        out.append(t[1:-1].strip() if len(t) > 1 and t[0] == t[-1] and t[0] in "\"'" else s)
    return out


def lessons_import(args) -> int:
    """`lessons-import --from <file> --my-seeker X --enemy-seeker Y [--lessons-file PATH]`: each paragraph of the file
    is one lesson, checked as a game's `lessons write` is (the cap, no seed number or unit code, no card in neither
    Seeker's standard list) and stored under the matchup; a text already stored for the matchup is skipped (a second
    run adds nothing); prints one line per lesson and exits 1 when any was refused."""
    import core
    import game_plan as gp

    own, enemy = core.standard_deck(args.my_seeker), core.standard_deck(args.enemy_seeker)
    allowed = gp.allowed_cards(own, enemy)
    path = Path(args.lessons_file) if args.lessons_file else gp.lessons_path()
    rows = gp.import_lessons(Path(args.src), args.my_seeker, args.enemy_seeker, path, allowed)
    for text, why in rows:
        said = "stored: " if why is None else ("skipped (already stored): " if why == gp.ALREADY_STORED else None)
        print((said or f"REFUSED ({why}): ") + text[:80])
    skipped = sum(1 for _, w in rows if w == gp.ALREADY_STORED)
    print(
        f"{sum(1 for _, w in rows if w is None)} of {len(rows)} stored in {path}"
        + (f" ({skipped} already stored)" if skipped else "")
    )
    return 0 if all(w in (None, gp.ALREADY_STORED) for _, w in rows) else 1


def main(argv=None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    ap.add_argument("--port", type=int, default=DEFAULT_PORT)
    ap.add_argument("--token-file", default=str(TOKEN_FILE))
    sub = ap.add_subparsers(dest="cmd", required=True)
    s = sub.add_parser("serve")
    s.add_argument("--me", default="player1", choices=("player1", "player2", "both"))
    s.add_argument("--two-seats", action="store_true", help="a two-agent game: both seats piloted, one token each")
    s.add_argument("--p1-seeker", default=None, choices=SEEKERS, help="two seats: player1's seeker")
    s.add_argument("--p2-seeker", default=None, choices=SEEKERS, help="two seats: player2's seeker")
    s.add_argument(
        "--seat-timeout",
        type=float,
        default=0.0,
        help="two seats: seconds a decision may wait before the built-in bot answers it (0: off)",
    )
    s.add_argument("--pilot1", default="agent", help="two seats: player1's pilot name in the records")
    s.add_argument("--pilot2", default="agent", help="two seats: player2's pilot name in the records")
    s.add_argument("--my-seeker", default="sigrith", choices=SEEKERS)
    s.add_argument("--bot-seeker", default="thundersteps", choices=SEEKERS)
    s.add_argument("--seed", type=int, default=1)
    s.add_argument("--no-game", action="store_true", help="serve without starting a game (start_game starts one)")
    s.add_argument("--mod", action="store_true", help="play Blue in a live TTS game (the mod pairs with a code)")
    s.add_argument("--mod-port", type=int, default=8766, help="the port the TTS mod connects to (127.0.0.1)")
    s.add_argument("--workdir", default=None, help="the game folder (default scripts/cache/bridge_games/<name>/)")
    s.add_argument(
        "--call-s",
        type=float,
        default=None,
        help="every reply within this many seconds (default 75, AGENT_BRIDGE_CALL_S); keep it well under the "
        "pilot's tool timeout",
    )
    # S183 (battle reports): a recording run asks the agent for a one-line reason with each plan (`act --why`); it is
    # kept in the trail and the markers only. Not in the help text: without the switch nothing the agent reads changes.
    s.add_argument("--record-why", action="store_true", help=argparse.SUPPRESS)
    # the per-Seeker layer's switch (round card, the handbook's strategy notes, the per-Seeker hints ON; the same as
    # AGENT_BRIDGE_STRATEGY=1; off by default since 2026-12-19). `--no-strategy`, the old switch, is kept as a no-op
    # so old commands still run. Not in the help text: nothing the agent reads says which mode it plays in.
    s.add_argument("--strategy", action="store_true", help=argparse.SUPPRESS)
    s.add_argument("--no-strategy", action="store_true", help=argparse.SUPPRESS)
    # the hints' run-time switch (docs/dev/agent_hints.md): names or the words general / seeker, comma separated (the
    # same as AGENT_BRIDGE_HINTS_OFF). Not in the help text.
    s.add_argument("--hints-off", default=None, help=argparse.SUPPRESS)
    # the lookups' switch (`threats` by effect class, `combos` sheets, the pointer; the same as AGENT_BRIDGE_LOOKUPS=1;
    # off by default). Not in the help text.
    s.add_argument("--lookups", action="store_true", help=argparse.SUPPRESS)
    # the game plan's and the lessons' switches (docs/dev/agent_game_plan.md; the same as AGENT_BRIDGE_GAME_PLAN=1,
    # AGENT_BRIDGE_LESSONS=1, AGENT_BRIDGE_LESSONS_FILE; off by default). Not in the help text.
    s.add_argument("--game-plan", action="store_true", help=argparse.SUPPRESS)
    s.add_argument("--lessons", action="store_true", help=argparse.SUPPRESS)
    s.add_argument("--lessons-file", default=None, help=argparse.SUPPRESS)
    # S298: the notes store mined offline (mine_lessons.py), shown to a seat with the lessons; default none
    s.add_argument("--notes-file", default=None, help=argparse.SUPPRESS)
    # two seats: which seat has the game plan / the lessons (docs/dev/agent_game_plan.md, "Per-seat switches"):
    # p1, p2, both or none. Default: as --game-plan / --lessons say for both seats (today's host-wide switches); with
    # --game-plan-seat, --lessons-seat defaults to the plan's seats when --lessons is given. Lessons go only to a seat
    # with the game plan. The seat without them reads what a host without the switches gives. Not in the help text.
    s.add_argument("--game-plan-seat", default=None, choices=SEAT_CHOICES, help=argparse.SUPPRESS)
    s.add_argument("--lessons-seat", default=None, choices=SEAT_CHOICES, help=argparse.SUPPRESS)
    # S322: which seat has the Seeker's combo sheet, the lookups and `threats` / `combos` (p1, p2, both or none); the
    # others get none of them, everything else unchanged. Default: as today for both seats. Not in the help text.
    s.add_argument("--lookups-seat", default=None, choices=SEAT_CHOICES, help=argparse.SUPPRESS)
    # S323: which seat reads its Seeker's tuned deck guide (DECKS_TUNED.md; p1, p2, both or none); the others the
    # released DECKS.md, everything else unchanged. Default: the host's switch for both seats (since 2026-12-26 the
    # tuned guide; --released-guides turns it off). Not in the help text.
    s.add_argument("--guide-seat", default=None, choices=SEAT_CHOICES, help=argparse.SUPPRESS)
    # (2026-12-26) the tuned deck guides' off switch: every Seeker reads its released DECKS.md section (the same as
    # AGENT_BRIDGE_TUNED_GUIDES=0; on by default). Not in the help text.
    s.add_argument("--released-guides", action="store_true", help=argparse.SUPPRESS)
    # the community advice (docs/dev/agent_game_plan.md, "The community advice"; the same as AGENT_BRIDGE_COMMUNITY;
    # off by default): general (HANDBOOK_COMMUNITY.md's block and swaps) or seeker (also DECKS_COMMUNITY.md's section
    # of the Seeker). Per seat in a two-agent game: --community-seat (p1, p2, both or none; the others off) with
    # --community-mode (default general; Step 12: also plan, the community content inside the seat's plan, lookups and
    # notes, a seat's own only). Not in the help text.
    s.add_argument("--community", default=None, choices=COMMUNITY_MODES, help=argparse.SUPPRESS)
    s.add_argument("--community-seat", default=None, choices=SEAT_CHOICES, help=argparse.SUPPRESS)
    s.add_argument("--community-mode", default=None, choices=SEAT_COMMUNITY_MODES, help=argparse.SUPPRESS)
    # S407: the content set the community advice is read from (core.content_set; the same as
    # AGENT_BRIDGE_CONTENT_SET): community (default; the mixed community files) or mstats (Malediction Stats' own
    # guidelines, the *_MSTATS.* files, each falling back to its community file while missing). The eval arm
    # mstats_plan_deck. Not in the help text.
    s.add_argument("--content-set", default=None, choices=CONTENT_SETS, help=argparse.SUPPRESS)
    # S302 (community content step 3): the seat that plays a community deck list (scripts/agent_bridge/
    # community_decks.json) instead of its Seeker's box deck (p1, p2, both or none), and the list (NAME for every such
    # seat, or p1=NAME,p2=NAME; default each Seeker's first). Not in the help text.
    s.add_argument("--deck-seat", default=None, choices=SEAT_CHOICES, help=argparse.SUPPRESS)
    s.add_argument("--deck-list", default=None, help=argparse.SUPPRESS)
    # S395 (eval_pairs deck_only / ranked_deck): the file the deck seat's list is read from (the shape of
    # community_decks.json; default that file), and off: the seat's handbook shows its list without the LIST ADVICE
    # lines. Both need --deck-seat. Not in the help text.
    s.add_argument("--deck-file", default=None, help=argparse.SUPPRESS)
    s.add_argument("--deck-advice", default=None, choices=("on", "off"), help=argparse.SUPPRESS)
    # S292 (H12: `orders --help` printed only the usage line): each helper's --help says what it takes
    o = sub.add_parser(
        "orders",
        description="Standing orders (one per argument or per line; bare 'orders' lists them):\n\n"
        + Orders.__doc__.split("\n\n")[1].rstrip(),
        formatter_class=argparse.RawDescriptionHelpFormatter,
    )
    o.add_argument("text", nargs="*", help="the orders; each argument is one order line")
    for h in ("threats", "odds", "combos", "husks", "kill-plan", "plan", "lessons"):
        hp = sub.add_parser(h, description=HELPER_HELP[h])
        hp.add_argument("args", nargs="*")
    # offline: lesson texts written outside a game added to the lessons file, with the checks a game's
    # `lessons write` makes (docs/dev/agent_game_plan.md)
    li = sub.add_parser("lessons-import")
    li.add_argument("--from", dest="src", required=True, help="a text file: one lesson per paragraph")
    li.add_argument("--my-seeker", required=True, choices=SEEKERS)
    li.add_argument("--enemy-seeker", required=True, choices=SEEKERS)
    li.add_argument("--lessons-file", default=None, help="default scripts/cache/agent_lessons.json")
    w = sub.add_parser("wait")
    # round 18 (R11), S174: the server clamps it (a two-seat game up to 60 s, a single seat 50 s; every reply within 75 s)
    w.add_argument("--timeout", type=float, default=60)
    a = sub.add_parser("act")
    a.add_argument("steps", nargs="+")
    a.add_argument("--why", default=None, help=argparse.SUPPRESS)
    st = sub.add_parser("state")
    # round 11 (review8 B10): `state full` (the handbook's form) and `state brief`, as MCP's detail
    # round 13: `state full!` sends the whole view even when it is unchanged since the last `state full`
    st.add_argument("detail", nargs="?", default="full", choices=["full", "full!", "brief", "terrain", "events"])
    st.add_argument("--brief", action="store_true")
    rc = sub.add_parser("reach")
    rc.add_argument("unit", nargs="?", default=None)
    r = sub.add_parser("rules")
    # round 14 (review11a Y14): an unquoted name of several words ('rules Horned Helmet') is joined
    r.add_argument("topic", nargs="*", default=[])
    hb = sub.add_parser("handbook")
    # `handbook griza` / `handbook "Griza, Lingering Wound"`: that Seeker's deck guide (default: your Seeker's)
    hb.add_argument("seeker", nargs="*", default=[])
    dk = sub.add_parser("deck")  # round 12b: your own remaining deck, sorted (state detail "deck")
    # round 13 (ruling 24): `deck enemy`, the enemy Seeker's standard deck list (state detail "deck enemy")
    dk.add_argument("side", nargs="?", default="mine", choices=["mine", "enemy"])
    sub.add_parser("summary")
    sub.add_parser("stop")
    sub.add_parser("concede")
    sub.add_parser("pair")
    # the switched commands (plan, lessons, lessons-import) are left out of the usage line, as the switches are
    sub.metavar = "{" + ",".join(n for n in sub.choices if n not in ("plan", "lessons", "lessons-import")) + "}"
    args = ap.parse_args(argv)
    sys.stdout.reconfigure(encoding="utf-8")
    if args.cmd == "serve":
        return serve(args)
    if args.cmd == "lessons-import":
        return lessons_import(args)
    tf = Path(args.token_file)
    if args.cmd == "wait":
        out = call(args.port, "wait_for_turn", {"timeout_s": args.timeout}, tf)
    elif args.cmd == "act":
        steps = args.steps
        steps = clean_steps(steps)
        body = {"plan": steps}
        if args.why is not None:
            body["why"] = args.why
        out = call(args.port, "act", body, tf)
    elif args.cmd == "state":
        out = call(args.port, "state", {"detail": "brief" if args.brief else args.detail}, tf)
    elif args.cmd == "reach":
        out = call(args.port, "reach", {"unit": args.unit}, tf)
    elif args.cmd == "orders":
        out = call(args.port, "orders", {"text": orders_text(args.text)}, tf)
    elif args.cmd == "plan":
        out = call(args.port, "plan", {"args": plan_text(args.args)}, tf)
    elif args.cmd in ("threats", "odds", "combos", "husks", "kill-plan", "lessons"):
        out = call(args.port, args.cmd.replace("-", "_"), {"args": " ".join(args.args)}, tf)
    elif args.cmd == "rules":
        out = call(args.port, "rules", {"topic": " ".join(args.topic)}, tf)
    elif args.cmd == "deck":
        out = call(args.port, "state", {"detail": "deck enemy" if args.side == "enemy" else "deck"}, tf)
    elif args.cmd == "handbook" and args.seeker:
        out = call(args.port, "handbook", {"seeker": " ".join(args.seeker)}, tf)
    else:
        out = call(args.port, args.cmd, {}, tf)
    print(out)
    return 0


if __name__ == "__main__":
    sys.exit(main())
