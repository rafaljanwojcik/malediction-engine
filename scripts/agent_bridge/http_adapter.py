"""Agent bridge, game side for the TTS mod: the HttpAdapter (stage 2 S-D, docs/progress/phase_4f.md).

The mod (lua/agent_link.lua) can only make outbound HTTP calls, so it is the CLIENT and this module the server, on
127.0.0.1 only. The agent-facing core (core.py) sees an ordinary GameAdapter (adapter.py): decision(), answer(),
view(), query(), stop(). The mod feeds it:

    POST /pair          {code}                      -> {ok, token}       (no token yet; 403 / 410 / 423 / 400)
    POST /pair_request  {}                          -> {ok, issued}      (no token; a fresh code in the agent's chat)
    POST /hello         {game_id, seat, protocol}   -> {ok, agent, resumed}  (409: another game is connected)
    POST /decision      {game_id, <AgentView.payload>}  -> {ok}
    POST /poll          {game_id, last_id, got}     -> held up to POLL_HOLD_S:
                            {kind: "answer", id, gen, seq, code | value} | {kind: "query", qid, req}
                            | {kind: "idle", agent_seen_s} | {kind: "bye", reason}
                        `got` (live_setup_g1): the seq of the last answer a poll reply brought the mod on this link (0:
                        none). An answer served to an earlier poll whose seq is not `got` was lost and is served again.
                        (2026-12-23) Every reply but a bye may carry `activity` {key, age_s} (one of ACTIVITY_KEYS, the
                        agent's last command, for the table's narration) and `plan_done` (once); a held poll ends early
                        (idle) for a new activity, at most once per ACTIVITY_GAP_S. (2026-12-24) `plan_stage`: "setup"
                        rides with plan_done (the setup plan stored), "game" alone (the game plan stored), once each.
    POST /delivered     {game_id, id, ok, reason}   -> {ok}   (Bot.remote_answer's verdict on an answer)
    POST /query_result  {game_id, qid, result}      -> {ok}
    POST /bye           {game_id, reason: "switched" | "over" | "cancel", waited_s, result} -> {ok}
    POST /workshop      {req_id, seeker, cards, analysis, candidates}  (S399, the Deck Workshop; no game_id)
                            -> {ok: true, req_id, agent_listening} | 400 {ok: false, error}
                        S414: optional counter_edits {seeker, from_kind, from_name, added, removed}: the player's
                        edits of the built counter, which the agent's `workshop request` text names (workshop.py).
                        workshop.py checks the request; a newer one replaces the older. It ends a held wait of the
                        agent while no game is connected (workshop_news; mcp_server.py says WORKSHOP REQUEST ...).
    POST /workshop_result {req_id}                  -> held up to WORKSHOP_HOLD_S while the request is pending:
                            {state: "pending", req_id, attempts, agent_listening[, why]}
                            | {state: "done", req_id, analysis?, counter?}  (workshop.answer_for_mod's fields)
                            | {state: "refused", req_id, why: [..]} | {state: "unknown", req_id}
    POST /workshop_cancel {req_id}                  -> {ok: true, dropped}  (fix round: the Workshop closed: Back, or a
                        test game starting); the request and its news go, a held /workshop_result ends ("unknown").
                        A request is keyed by (vm, req_id) where the mod sends its Lua VM token `vm`; the same request
                        posted again (vm, id and body) keeps the current one and its answer. A game's /hello drops a
                        pending Workshop request (the Workshop closed for that game).
                        The three Workshop routes need the token and are exempt from the game id check; nothing in them
                        starts, stops, delays or changes a game. A reply is at most WORKSHOP_REPLY_MAX bytes.
    POST /snapshot      {game_id, id, gen, snapshot: <lua/agent_snapshot.lua's graph>}  (S178 phase I, the mirror)
                            -> {ok, writeback, terrain} | {ok: false, fallback: true, why}
                        The bridge builds the decision's body itself (scripts/agent_bridge/mirror.py) and serves it as if
                        the mod had posted it; queries for that decision are answered from the same mirror state; every
                        build's write-back reaches the mod in this reply or in a later poll reply ("writebacks").
                        `fallback`: the mod builds that decision itself (POST /decision).

Every route is POST with a JSON object body (one check for all: a browser's cross-site JSON POST is preflighted and
carries an Origin). Every route but /pair and /pair_request needs `Authorization: Bearer <token>`, the token /pair
returned (a fresh secrets.token_urlsafe(32), compared in constant time; a new pairing replaces it). A request with an
`Origin` header is refused (403), a body that is not application/json (415), a body too large (413), a game id other
than the connected one (409).

Pairing: a 6-digit code (secrets.randbelow), shown in the agent's chat (the next reply's notices) and on stderr, valid
for CODE_TTL_S, usable once; CODE_TRIES wrong codes lock pairing until the bridge restarts. /pair_request issues a new
code only when none is live, at most one per CODE_REISSUE_S.

No timeout answer (owner decision 3): nothing here ever answers for the agent. A player who switched Blue to the
built-in bot sends /bye "switched"; the agent's next call says so.
"""

from __future__ import annotations

import contextlib
import hmac
import json
import re
import secrets
import socket
import sys
import threading
import time
from collections import deque
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

from adapter import SAFE_STR, BadValue, ConsoleAdapter, GameAdapter, check_value

MOD_PORT = 8766
# (S178 round 8, M-E) 2: the mod echoes each answer's sequence number (round 7 K-C: /delivered `seq`, a refusing
# re-send's `answer_seq`). A mod of protocol 1 echoes none: its acks are matched the old way (link epoch, id, gen)
PROTOCOL = 2
POLL_HOLD_S = 20.0
CODE_TTL_S = 300.0
CODE_TRIES = 5
CODE_REISSUE_S = 10.0
# LD3-3: a query is computed by TTS inside one frame (MoonSharp: a full view or `kill-plan all` mid-game measured 1.2 s
# and 2 s in plain Lua headless, 27 s for a `state full` live), then posted back behind the poll. The bound fits a slow
# table and stays under the session's reply bound (session.CALL_BOUND_S, 110 s): a query not answered by then is "still
# being computed": asked again (the same query, no new decision since), it waits for that same result and the game is
# not asked twice.
QUERY_TIMEOUT_S = 75.0
MAX_MOD_BODY = 1024 * 1024
# S178 phase I: a snapshot may be bigger than a decision body
MAX_SNAPSHOT_BODY = 4 * 1024 * 1024
# the query ops the mod's AgentLink.QUERY_OPS answers (a mirrored query is checked against the same list): the
# console's read-only questions without "orders" (the mod's orders are its option list), plus the view
# (tests/test_mirror.py checks it against lua/agent_link.lua)
MIRROR_QUERY_OPS = (frozenset(ConsoleAdapter.QUERY_OPS) - {"orders"}) | {"view"}
WAITED_NOTICE_S = 90.0
# (live_g3, fault 2) how long the mod may be silent (no request at all) before the agent is told it may be gone and the
# player may need to pair again. live_g3: the Normal bot's setup and deploy thinking froze TTS 78-91 s with no poll, the
# mod alive; the old bound (3 poll holds, 60 s) told the agent to re-pair in a normal slow window. With an answer of the
# agent out and not confirmed, TTS is busy with it: twice as long.
MOD_GONE_S = 180.0
GAME_ID = re.compile(r"^[A-Za-z0-9]{4,40}$")
# (2026-12-23) the table narrates what the agent is doing (docs/dev/agent_bridge.md "The table narrates what the agent
# is doing"): the activity keys a poll reply may carry (lua/agent_link.lua AL.NARRATION holds the words). A key is one
# of these fixed words, never game content: no unit, target, card name or text leaves the connector through it.
ACTIVITY_KEYS = frozenset(
    {
        "decks",
        "lessons",
        # (2026-12-24, the plan rework) the setup plan, the round check and an amend (lua/agent_link.lua has the words)
        "setup_write",
        "plan_write",
        "plan_read",
        "plan_check",
        "plan_amend",
        "board",
        "attack",
        "threats",
        "distances",
        "husks",
        "card",
        "rules",
        "move",
    }
)
# a held poll returns early for a new activity at most once per this many seconds
ACTIVITY_GAP_S = 1.0
# (2026-12-23) the table's planning step (lua/agent_link.lua AL.PLAN_STEP; game_plan.STEP_TYPE): a decision of the
# agent's seat raised before anyone's first prompt when the hello said `game_plan`; the mod ends it on plan_done
PLAN_STEP = "agent_plan"
# (2026-12-24) the two plans a poll reply names in `plan_stage`: "setup" (with plan_done, which an older mod reads as
# its step's end) and "game" (alone: an older mod ignores it)
PLAN_STAGES = ("setup", "game")
NO_TOKEN_ROUTES = ("/pair", "/pair_request")
ROUTES = (
    "/pair",
    "/pair_request",
    "/hello",
    "/decision",
    "/poll",
    "/delivered",
    "/query_result",
    "/bye",
    "/snapshot",
    "/decided_by_bot",
    # S3 (the Decks screen): the opponent style the player picked for this game (HttpAdapter._r_setup)
    "/setup",
    # S399 (the Deck Workshop): a request for the agent and its answer; token only, no game id (HttpAdapter._r_workshop)
    "/workshop",
    "/workshop_result",
    # fix round: the Workshop closed (HttpAdapter._r_workshop_cancel)
    "/workshop_cancel",
)
# S399: the routes that need the token but no connected game (the Workshop is opened from the main menu)
WORKSHOP_ROUTES = ("/workshop", "/workshop_result", "/workshop_cancel")
# S399: a /workshop_result is held this long while its request is pending; an agent call (a wait, a tool) within
# WORKSHOP_LISTEN_S, or a wait in progress, counts as "listening"; the reply's bound (workshop.REPLY_BUDGET and the
# state's few fields)
WORKSHOP_HOLD_S = 15.0
WORKSHOP_LISTEN_S = 60.0
WORKSHOP_REPLY_MAX = 24 * 1024


def clock_text(s: float) -> str:
    s = max(0, int(s))
    return f"{s // 60}:{s % 60:02d}"


LOCAL_HOSTS = ("127.0.0.1", "localhost")


def local_host(host) -> bool:
    """Is a Host header this computer (127.0.0.1 / localhost, any port)? No header is local: a browser always sends
    one, so only a non-browser client (the mod, a test) omits it."""
    if host is None:
        return True
    name = str(host).strip().lower()
    m = re.fullmatch(r"([^:]+)(:\d{1,5})?", name)
    return bool(m) and m.group(1) in LOCAL_HOSTS


class ExclusiveHTTPServer(ThreadingHTTPServer):
    """A threading HTTP server that owns its port alone (fix round B1): no SO_REUSEADDR (on Windows it lets a second
    socket bind the same port and take requests meant for this one) and, on Windows, SO_EXCLUSIVEADDRUSE."""

    daemon_threads = True
    allow_reuse_address = False

    def server_bind(self):
        if sys.platform == "win32" and hasattr(socket, "SO_EXCLUSIVEADDRUSE"):
            self.socket.setsockopt(socket.SOL_SOCKET, socket.SO_EXCLUSIVEADDRUSE, 1)
        super().server_bind()


HANDLER_TIMEOUT_S = 60.0  # fix round B7: a client that stops sending mid-request frees its thread


class Pairing:
    """The 6-digit code: issued, verified once, expired, locked after CODE_TRIES wrong codes."""

    def __init__(self, clock=time.monotonic, ttl_s: float = CODE_TTL_S, tries: int = CODE_TRIES):
        self.clock = clock
        self.ttl_s = float(ttl_s)
        self.tries = int(tries)
        self.code: str | None = None
        self.issued_at = 0.0
        self.wrong = 0
        self.locked = False

    def live(self) -> bool:
        return self.code is not None and self.clock() - self.issued_at < self.ttl_s

    def issue(self) -> str | None:
        if self.locked:
            return None
        # fix round B7: a live code replaced by a newer one (the agent's `pair` while the player was typing) is
        # remembered until it would have expired, so typing it is "replaced", never a wrong try
        self.prev = (self.code, self.issued_at) if self.live() else None
        self.code = f"{secrets.randbelow(10**6):06d}"
        self.issued_at = self.clock()
        return self.code

    prev: tuple | None = None

    def _replaced(self, code: str) -> bool:
        p = self.prev
        return (
            p is not None
            and self.clock() - p[1] < self.ttl_s
            and code != self.code
            and hmac.compare_digest(code.encode(), p[0].encode())
        )

    def verify(self, code) -> tuple[int, dict]:
        if self.locked:
            return 423, {"error": "pairing is locked after too many wrong codes: restart the agent bridge"}
        if not (isinstance(code, str) and re.fullmatch(r"\d{6}", code)):
            return 400, {"error": "a code is six digits"}
        if self._replaced(code):
            return 410, {"error": "that code was replaced by a newer one: type the newest code the agent shows"}
        if not self.live():
            self.code = None
            return 410, {"error": "no live code: it expired or was used; ask the agent for a new one"}
        if hmac.compare_digest(code.encode(), self.code.encode()):
            self.code = None  # once
            self.prev = None
            self.wrong = 0  # fix round B7: the count is of wrong codes in a row
            return 200, {"ok": True}
        self.wrong += 1
        left = self.tries - self.wrong
        if left <= 0:
            self.locked = True
            self.code = None
            return 423, {"error": "pairing is locked after too many wrong codes: restart the agent bridge"}
        return 403, {"error": "wrong code", "tries_left": left}


class HttpAdapter(GameAdapter):
    """One agent seat of one TTS game, fed by the mod's requests (handle()); see the module doc."""

    def __init__(
        self,
        seat: str = "player2",
        clock=time.monotonic,
        poll_hold_s: float = POLL_HOLD_S,
        code_ttl_s: float = CODE_TTL_S,
        code_tries: int = CODE_TRIES,
        query_timeout_s: float = QUERY_TIMEOUT_S,
        reissue_s: float = CODE_REISSUE_S,
        log=None,
        mirror=None,
        mirror_stamp: str | None = None,
        mirror_resolver=None,
        require_mirror: bool = False,
        slow_ok: bool = False,
    ):
        if seat not in ("player1", "player2"):
            raise ValueError("not a seat")
        self.seat = seat
        self.clock = clock
        self.poll_hold_s = float(poll_hold_s)
        self.query_timeout_s = float(query_timeout_s)
        self.reissue_s = float(reissue_s)
        self.pairing = Pairing(clock, code_ttl_s, code_tries)
        self.log = log if log is not None else (lambda s: print(s, file=sys.stderr, flush=True))
        self.cv = threading.Condition()
        self.token: str | None = None
        self.fresh_pair = False
        self.pair_news = False  # a pairing a waiting agent has not been told of yet
        # S399 (the Deck Workshop): the request a waiting agent has not been told of yet (its req_id), the store of
        # the current request (workshop.Store, made at the first request), the hold of a /workshop_result, and the
        # waits of the agent in progress (decision(): "listening")
        self.workshop_news: str | None = None
        # the request whose news ended a wait, not yet said by the MCP server (a wait ends once per request: a client
        # that never takes it, the CLI, does not spin)
        self.workshop_unsaid: str | None = None
        self.workshop_store = None
        self.workshop_hold_s = WORKSHOP_HOLD_S
        self.waits_open = 0
        self.game_id: str | None = None
        self.cur: dict | None = None  # the decision the mod posted last
        self.cur_open = False  # posted and not yet answered
        self.cur_at = 0.0
        self.cur_events: list = []  # events of posts the agent has not read yet
        self.posts = 0
        self.outbox: deque = deque()
        self.results: dict = {}
        self.qseq = 0
        # LD3-3: the queries asked and not yet answered: {request key: (qid, posts when asked, clock when asked)}, and
        # each one's link epoch (a reconnect ends them)
        self.q_pending: dict = {}
        self.q_epoch: dict = {}
        self.over: dict | None = None
        self.switched: str | None = None
        self.notes: list[str] = []
        # S256: the note of each decision the built-in bot took, {(epoch, id, gen): text}; an answer's error drops it
        self.bot_notes: dict = {}
        self.agent_seen: float | None = None
        # (2026-12-23) the table's narration: the agent's activity (key, clock when set), a serial bumped by each one
        # and the serial a poll reply last carried; the monotonic time of the last poll that returned early for one
        # (ACTIVITY_GAP_S); "the agent has its plan" owed to the next poll reply; the decisions handed to the agent
        self.activity: tuple | None = None
        self.activity_next: str | None = None  # a key set once a reply has told the current one (note_activity)
        self.activity_seq = 0
        self.activity_told = 0
        self.activity_early_at = -1e9
        self.plan_done_owed = False
        self.game_stage_owed = False  # (2026-12-24) plan_stage "game" owed to the next poll reply
        # (2026-12-23) the planning step: the game plan's switch (Session.start_mod_game sets it; the hello tells the
        # mod), and the game whose plan is stored (all three parts): its step is closed and plan_done said again
        self.plan_on = False
        self.plan_stored_game: str | None = None
        self.handed = 0
        self.mod_seen: float | None = None
        self.last_code_at = -1e9
        self.waited_told: set = set()
        self.stopped = False
        self.server = None
        # fix round B3-B6: the link's epoch (bumped by every hello), the decision the agent was last handed
        # (id, gen, epoch), the answer on its way to the mod, and the agent side's "show the next view in full" hook
        self.link_epoch = 0
        # (round 8, M-E) the protocol the connected mod's hello named (None: before any hello)
        self.mod_protocol = None
        self._old_protocol_said = False
        self.ended_id: str | None = None
        self.served: tuple | None = None
        self.epoch_served: int | None = None
        self.ans: dict | None = None
        # (round 6 part three, P1) the refusals the agent was told by a /delivered ack. (round 7, REVIEW7B K-C / C8) a
        # map {(epoch, id, gen): count}, cleared with the other per-link memories at every hello
        self.refusals_told: dict = {}
        self.aseq = 0
        self.on_relink = None
        # S3: the session's hook for a /setup (Session.apply_style: (style, switches) -> the game plan on); the style
        # the last /setup played (None: none came, the process flags)
        self.on_setup = None
        self.style: str | None = None
        # S3 (U7): the game id that /setup was for, and the session's hook for a hello of a new game
        # (Session.forget_style: (game_id) -> the game plan on, or None to leave it)
        self.style_game: str | None = None
        self.on_new_game = None
        self.silent_told: float | None = None
        self.stats = {"decisions": 0, "answers": 0, "queries": 0, "refused": 0, "polls": 0}
        # S178 phase I: the mirror (a factory of mirror.MirrorSession, or None), its code stamp, whether the connected
        # mod sends snapshots (its hello's stamp equals ours), the decision the mirror holds, the write-backs owed
        self.mirror_factory = mirror
        self.mirror = None
        self.mirror_stamp = mirror_stamp
        # (connector setup, 2026-12-05) without a fixed stamp, each hello's stamp is resolved (mirror.SourceResolver):
        # the engine code of the player's installed mod when it is the game's, else this repository's when its stamp
        # is; the factory is then called with the source to boot. A fixed stamp (the tests) keeps the one code.
        self.mirror_resolver = None
        # (owner ruling 2026-12-05) the mirror is required: a hello whose game it cannot mirror is refused
        # (_refuse_hello). Off only for the tests and AGENT_BRIDGE_ALLOW_SLOW=1 (session.py).
        self.require_mirror = bool(require_mirror)
        # AGENT_BRIDGE_ALLOW_SLOW=1 (developers): the hello tells the mod it may build decisions itself after its
        # mirror fail cap; without it the mod pauses the seat there
        self.slow_ok = bool(slow_ok)
        self._mirror_src_stamp: str | None = None
        self._mirror_note_said: tuple | None = None
        if mirror is not None and mirror_stamp is None:
            try:
                import mirror as _mirror_mod

                self.mirror_resolver = mirror_resolver if mirror_resolver is not None else _mirror_mod.SourceResolver()
                self.mirror_stamp = self.mirror_resolver.repo_stamp()
            except Exception:
                self.mirror_factory = None
                self.mirror_resolver = None
            else:
                # the mod files are read now, in the background: a pairing is answered at once
                threading.Thread(target=self._warm_resolver, name="mirror-warm", daemon=True).start()
        self.mirror_on = False
        self._stamp_said: str | None = None
        # (round 3) a build of the mod's decision (rows and body) past this many seconds is logged (never cut: the mod
        # holds its clock and waits; a local build in TTS would freeze it far longer)
        self.mirror_build_log_s = 60.0
        # the decision the mirror holds: its id and the mod's capture serial (write-backs are matched by both)
        self.mirror_id = None
        self.mirror_serial = None
        # (S178 round 8, M-D) the open decision the mod KEPT shown after its re-send had no build here (round 7 K-D:
        # the mod keeps the rows it installed): (link epoch, id). Its queries go to the mod, as with the mirror off
        self.mirror_kept: tuple | None = None
        self.wb_out: list = []
        # (round 4, F-B) the highest capture serial the mod has named (a hello, a /decision, a /snapshot): a build of
        # a lower one is never shown; and the build of each /snapshot serial, so a retry of it is answered from it
        self.mod_serial = None
        self.snap_builds: dict = {}
        # (round 4, F-A) the decisions the built-in bot took for the agent seat. (round 5, REVIEW5A G-B) keyed by
        # (link epoch, id, gen) and cleared by every hello: a load of an earlier save or a new game whose ids start
        # again never meets an old entry: {(epoch, id, gen): reason}
        self.bot_decided: dict = {}
        self.mod_vm = None
        # one lock over a load and its build, and over each query: a query never runs between them
        self.mirror_lock = threading.Lock()
        # (round 5) the session's trail hook (Session.start_mod_game): bridge-side records, never the agent's text
        self.trail = None
        # S183 (battle reports): the session's markers hook, rec(event, **fields) -- what this adapter observes of each
        # decision, when (time.time(), rec.py's clock): "capture" (the mod's post of a decision arrived and was taken),
        # "answer" (an answer queued for the mod), "delivered" (the mod's ack of it), "bot" (the built-in bot took a
        # decision), "ended" (the game's /bye). Never part of anything the agent or the mod reads.
        self.rec = None
        # the arrival time of the /decision or /snapshot post being handled (one per handler thread)
        self._tl = threading.local()
        # S178 E2: the query recorded agent games ask first after a decision (scripts/cache/bridge_games: `view`,
        # 621 of 1160 first requests, and again as the second), built right after the body, before it is asked.
        # Exact: a view writes nothing back (measured) and the same view gives the same text, so the warm result is
        # the one a query on demand would give; any other query first drops it.
        self.mirror_warm = None
        self.stats["mirror_warm_hits"] = 0
        self.stats.update({"snapshots": 0, "mirrored": 0, "fallbacks": 0, "mirror_queries": 0, "bot_decided": 0})

    # ------------------------------------------------------------------ pairing
    def new_code(self) -> str:
        """Issue a fresh code (the agent's `pair`, the start, a /pair_request) and say it in the next reply."""
        with self.cv:  # an RLock: /pair_request holds it across its due-check and this call
            code = self.pairing.issue()
            self.last_code_at = self.clock()
        if code is None:
            text = "PAIRING is locked after too many wrong codes: restart the agent bridge"
        else:
            text = (
                f"PAIRING CODE {code}: ask the player to type it into the TTS pairing panel (Rules engine ON, "
                f"Clash vs Bot, Hard); it works once, for {int(self.pairing.ttl_s // 60)} minutes. Write the code in "
                "your chat reply (the player does not see tool results), then call wait_for_turn: it waits for the "
                "pairing"
            )
        self.log(f"[agent bridge] {text}")
        with self.cv:
            self.notes.append(text)
        return text

    def notices(self) -> list[str]:
        """Lines for the agent's next reply (pairing codes, connections, a switch, a long wait); drained."""
        with self.cv:
            out, self.notes = self.notes, []
            # S256 fix round: a bot note read here is told; an answer's error can no longer take it back
            self.bot_notes = {}
        return out

    def connected(self) -> bool:
        return self.token is not None and self.game_id is not None and not self.stopped

    def _warm_resolver(self) -> None:
        with contextlib.suppress(Exception):
            self.mirror_resolver.warm()

    def _refuse_hello(self, body: dict, res) -> tuple[int, dict]:
        """(connector setup, owner ruling 2026-12-05) the mirror cannot run for this game (no lupa, other game code than
        ours and no mod file holding it): the link is refused, so the mod never builds the agent's decisions itself
        (that froze the game on every AI turn). The mod drops its token and shows `refused` on its pairing panel and
        in the chat; the agent is told the fix in its next reply (once per stamp and reason); the seat waits."""
        import mirror as _mirror_mod

        why = "no_lupa" if self.mirror_factory is None else (res.why if res is not None else "other_code")
        note = res.note if res is not None and res.note else _mirror_mod.mismatch_note(why)
        line = _mirror_mod.refusal_line(why)
        with self.cv:
            # the old link's token is no good any more (the mod dropped it); a new pairing is needed after the fix
            self.token = None
            key = (body.get("stamp"), why)
            told = key == self._mirror_note_said
            self._mirror_note_said = key
            if not told and note:
                self.notes.append(note)
            self.cv.notify_all()
        if not told:
            self.log(f"[agent bridge] pairing refused ({why}): {note}")
        return 401, {"error": "the connector cannot play this game", "refused": line}

    # ------------------------------------------------------------------ the mod's requests
    def handle(self, path: str, headers, body_bytes: bytes) -> tuple[int, dict]:
        """One mod request: (status, reply object). Never raises."""
        try:
            return self._handle(path, headers, body_bytes)
        except Exception as e:  # a bad request is the mod's problem, never the server's
            return 400, {"error": f"bad request ({type(e).__name__})"}

    def _handle(self, path: str, headers, body_bytes: bytes) -> tuple[int, dict]:
        route = path.split("?", 1)[0]
        if headers.get("Origin") is not None:
            return 403, {"error": "requests from a web page are refused"}
        if not local_host(headers.get("Host")):
            # fix round B7: a DNS-rebinding page reaches 127.0.0.1 under its own host name
            return 403, {"error": "requests addressed to another host are refused"}
        if route not in ROUTES:
            return 404, {"error": "no such route"}
        if (headers.get("Content-Type") or "").split(";")[0].strip().lower() != "application/json":
            return 415, {"error": "the body must be application/json"}
        if len(body_bytes or b"") > (MAX_SNAPSHOT_BODY if route == "/snapshot" else MAX_MOD_BODY):
            return 413, {"error": "body too large"}
        try:
            # fix round B7: a stray byte in a card label must not refuse a whole decision
            # (S178: a snapshot keeps its bytes -- the mirror decodes exactly what the mod wrote: surrogateescape)
            errs = "surrogateescape" if route == "/snapshot" else "replace"
            body = json.loads((body_bytes or b"{}").decode("utf-8", errors=errs))
        except ValueError:
            return 400, {"error": "the body is not JSON"}
        if not isinstance(body, dict):
            return 400, {"error": "the body must be a JSON object"}
        if route not in NO_TOKEN_ROUTES:
            auth = headers.get("Authorization") or ""
            got = auth[7:].encode() if auth.startswith("Bearer ") else b""
            tok = self.token
            if not (tok and got and hmac.compare_digest(got, tok.encode())):
                return 401, {"error": "missing or wrong token"}
        with self.cv:
            self.mod_seen = self.clock()
        if route == "/pair":
            return self._pair(body)
        if route == "/pair_request":
            return self._pair_request()
        if route == "/hello":
            return self._hello(body)
        if route in WORKSHOP_ROUTES:
            # S399: no game id (the Workshop runs at the main menu); never touches the game's state
            return getattr(self, "_r_" + route[1:])(body)
        if self.game_id is None or body.get("game_id") != self.game_id:
            return 409, {"error": "not the connected game (say hello first)"}
        if self._other_vm(body):
            # (round 7, REVIEW7A L-B) EVERY post of another Lua VM than the latest hello's (a TTS load replaced it) is
            # dropped: never an answer handed to it, never its ack, result, bye or bot notice read
            if route == "/poll":
                return 200, {"kind": "idle", "moved_on": True}
            return 200, {"ok": False, "moved_on": True, "why": "a post of the mod before it was loaded again"}
        return getattr(self, "_r_" + route[1:])(body)

    # ------------------------------------------------------------------ S399: the Deck Workshop
    def _workshop(self):
        """(under cv) the Workshop's store of this adapter (workshop.Store), made at first use."""
        if self.workshop_store is None:
            import workshop as _ws

            self.workshop_store = _ws.Store()
        return self.workshop_store

    def agent_listening(self) -> bool:
        """S399: the agent is in a wait now, or called a tool of the game or the Workshop within WORKSHOP_LISTEN_S."""
        with self.cv:
            if self.waits_open > 0:
                return True
            return self.agent_seen is not None and self.clock() - self.agent_seen <= WORKSHOP_LISTEN_S

    def _r_workshop(self, body: dict) -> tuple[int, dict]:
        """S399: a Workshop request from the mod becomes the current one (a newer replaces it). A body workshop.py
        refuses is answered 400 {ok: false, error}; nothing is kept then."""
        with self.cv:
            store = self._workshop()
            before = store.current
            try:
                req = store.new_request(body, self.clock())
            except ValueError as e:
                return 400, {"ok": False, "error": str(e)[:500]}
            if req is before:
                # fix round: the same request posted again (a retry after a stalled callback): kept, no news again
                return 200, {"ok": True, "req_id": req.req_id, "agent_listening": self.agent_listening()}
            self.workshop_news = req.req_id
            self.workshop_unsaid = None
            listening = self.agent_listening()
            self.cv.notify_all()
        edits = ", the player's counter edits" if req.counter_edits else ""
        self.log(
            f"[agent bridge] Deck Workshop request {req.req_id} ({req.seeker}, {sum(req.cards.values())} cards{edits})"
        )
        return 200, {"ok": True, "req_id": req.req_id, "agent_listening": listening}

    def workshop_reply(self, st: dict) -> dict:
        """S399: a workshop.Store.state as the mod reads it (the answer's fields flat in a "done"); bounded."""
        state = st.get("state")
        rid = st.get("req_id")
        if state == "done":
            out = {"state": "done", "req_id": rid}
            for k in ("analysis", "counter"):
                if isinstance(st.get("answer"), dict) and st["answer"].get(k) is not None:
                    out[k] = st["answer"][k]
        elif state == "refused":
            out = {"state": "refused", "req_id": rid, "why": [str(w)[:300] for w in (st.get("why") or [])][:12]}
        elif state == "pending":
            out = {"state": "pending", "req_id": rid, "attempts": st.get("attempts", 0)}
            out["agent_listening"] = self.agent_listening()
            if st.get("why"):
                out["why"] = [str(w)[:300] for w in st["why"]][:12]
        else:
            out = {"state": "unknown", "req_id": rid}
        if len(json.dumps(out).encode("utf-8")) > WORKSHOP_REPLY_MAX:
            out = {"state": "refused", "req_id": rid, "why": ["the answer is too big for the mod"]}
        return out

    def _r_workshop_result(self, body: dict) -> tuple[int, dict]:
        """S399: the state of a Workshop request, held up to workshop_hold_s while it is pending (an answer, a
        refusal, a newer request or the bridge's stop ends the hold at once)."""
        rid, vm = body.get("req_id"), body.get("vm")
        deadline = time.monotonic() + max(0.0, float(self.workshop_hold_s))
        with self.cv:
            store = self._workshop()
            while True:
                st = store.state(rid, vm)
                left = deadline - time.monotonic()
                if st.get("state") != "pending" or self.stopped or left <= 0:
                    break
                self.cv.wait(min(left, 1.0))
            return 200, self.workshop_reply(st)

    def _drop_workshop(self) -> None:
        """(under cv) the current Workshop request goes with its news; a held /workshop_result ends."""
        self._workshop().current = None
        self.workshop_news = self.workshop_unsaid = None
        self.cv.notify_all()

    def _r_workshop_cancel(self, body: dict) -> tuple[int, dict]:
        """Fix round: the mod closed the Workshop (Back, or a test game starting): the request (vm, req_id) and its
        news are dropped when it is the current one. The agent's `workshop request` then says there is none."""
        with self.cv:
            dropped = self._workshop().cancel(body.get("req_id"), body.get("vm"))
            if dropped:
                self._drop_workshop()
        if dropped:
            self.log(f"[agent bridge] Deck Workshop request {body.get('req_id')} cancelled: the Workshop closed")
        return 200, {"ok": True, "dropped": dropped}

    def workshop_current(self):
        """S399: the current Workshop request (workshop.Request) or None; an agent call (listening)."""
        self._seen()
        with self.cv:
            return self._workshop().current

    def workshop_submit(self, answer) -> tuple[bool, list, dict]:
        """S399: the agent's answer, checked by workshop.py (ok, problems, state); a held /workshop_result ends."""
        self._seen()
        with self.cv:
            out = self._workshop().submit(answer, self.clock())
            self.cv.notify_all()
            return out

    def take_workshop_news(self, connected_ok: bool = False) -> str | None:
        """S399: the req_id of a Workshop request a waiting agent has not been told of (cleared), or None. While a
        game is connected only with `connected_ok` (the news then rides at the end of a reply, never ending a wait)."""
        with self.cv:
            rid = self.workshop_unsaid or self.workshop_news
            if rid is None or (self.connected() and not connected_ok):
                return None
            self.workshop_news = self.workshop_unsaid = None
            cur = self.workshop_store.current if self.workshop_store is not None else None
            if cur is None or cur.req_id != rid or cur.status != "pending":
                return None
            return rid

    def _pair(self, body: dict) -> tuple[int, dict]:
        with self.cv:
            status, reply = self.pairing.verify(body.get("code"))
            if status != 200:
                return status, reply
            self.token = secrets.token_urlsafe(32)
            self.fresh_pair = True  # the next hello may start a NEW game (the player typed this bridge's code)
            # 2026-12-16: a wait that began before the pairing ends now, so the agent hears "PAIRED" at once
            self.pair_news = True
            self.cv.notify_all()
            return 200, {"ok": True, "token": self.token, "protocol": PROTOCOL}

    def _pair_request(self) -> tuple[int, dict]:
        with self.cv:  # fix round B7: the due-check and the issue under one lock (two requests, one code)
            due = (
                not self.pairing.live()
                and not self.pairing.locked
                and self.clock() - self.last_code_at >= self.reissue_s
            )
            if due:
                self.new_code()
        return 200, {"ok": True, "issued": bool(due)}

    def _hello(self, body: dict) -> tuple[int, dict]:
        gid, seat = body.get("game_id"), body.get("seat")
        if not (isinstance(gid, str) and GAME_ID.match(gid)):
            return 400, {"error": "a game id is 4 to 40 letters and digits"}
        if seat != self.seat:
            return 400, {"error": f"this bridge plays {self.seat}"}
        # S178 phase I / connector setup: which code the mirror runs for this game (mirror.SourceResolver); read
        # before cv (a mod file may be read the first time)
        res = None
        if self.mirror_resolver is not None and self.mirror_factory is not None:
            try:
                res = self.mirror_resolver.resolve(body.get("stamp"))
            except Exception:
                res = None
        if self.require_mirror:
            if self.mirror_factory is None:
                can = False
            elif self.mirror_resolver is not None:
                can = res is not None and res.source is not None
            else:
                can = bool(self.mirror_stamp) and body.get("stamp") == self.mirror_stamp
            if not can:
                return self._refuse_hello(body, res)
        with self.cv:
            # (round 4, F-B) a hello starts the mod's serials again for this link (a TTS load restarts them at 1); a
            # build begun on the old link is never shown (the link epoch below)
            hs = body.get("serial")
            self.mod_serial = hs if isinstance(hs, int) and not isinstance(hs, bool) else None
            # (round 5, REVIEW5B H-F) the mod's Lua VM token: only posts of this VM count from now on (a late post of
            # the VM before a TTS load never moves the serials of the new one)
            vm = body.get("vm")
            self.mod_vm = vm if isinstance(vm, str) else None
            # (round 8, M-E) the mod's protocol: one of protocol 1 echoes no answer number
            pr = body.get("protocol")
            self.mod_protocol = pr if isinstance(pr, int) and not isinstance(pr, bool) else None
            old_mod = self.mod_protocol is not None and self.mod_protocol < 2
            say_old = old_mod and not self._old_protocol_said
            self._old_protocol_said = self._old_protocol_said or old_mod
            self.snap_builds = {}
            fresh, self.fresh_pair = self.fresh_pair, False
            if self.game_id is not None and gid != self.game_id:
                if not fresh:
                    return 409, {"error": "another game is connected: end it first (bye) or restart the bridge"}
                # a new pairing and a new game id: the player started another game at the table (the old one was
                # left without a bye); it replaces the old one, and the agent is told
                self.notes.append(f"a NEW game replaced game {self.game_id} (it was left without an end)")
                self.game_id = None
                self.cur, self.cur_open, self.cur_events = None, False, []
                self.over, self.switched = None, None
            resumed = self.game_id == gid
            self.game_id = gid
            # fix round: a game connecting means the Workshop closed for it; a request still pending goes with its news
            cur = self.workshop_store.current if self.workshop_store is not None else None
            if cur is not None and cur.status == "pending":
                self._drop_workshop()
            if not resumed and (gid != self.ended_id or fresh):
                # fix round B2: a new game (after a /bye, or the first one): nothing of an earlier game is left.
                # Verifier round V1: so is the game that ended saying hello again after a fresh pairing -- the player
                # loaded a save of it (after a /bye the mod has no token, so its every later hello follows a pairing).
                # A save from before the end goes on; a reloaded FINISHED game re-sends its own bye "over".
                if gid == self.ended_id:
                    self.notes.append(f"game {gid}, which had ended, was loaded again from a save")
                self.over, self.switched, self.ended_id = None, None, None
                self.cur, self.cur_events = None, []
                # (2026-12-23) the narration of the old game is not this one's
                self.activity, self.activity_next, self.plan_done_owed = None, None, False
                self.game_stage_owed = False
                self.activity_told = self.activity_seq
            # whatever was on its way to the old connection is stale: answers are refused by the engine anyway,
            # a query is told the mod reconnected
            for item in list(self.outbox):
                if item.get("kind") == "query":
                    self.results[item["qid"]] = {"error": "the mod reconnected; ask again"}
            # LD3-3: a query the old connection was computing is never answered on this one
            for k, (q, _p, _t) in list(self.q_pending.items()):
                if q not in self.results:
                    self.results[q] = {"error": "the mod reconnected; ask again"}
                del self.q_pending[k]
            self.outbox.clear()
            self.cur_open = False
            # (round 5, REVIEW5A G-B) the per-decision memories of the old link are never read on the new one: the
            # bot-taken decisions, the mod's acks, the "waited" notices (each keyed by an id the mod may reuse)
            self.bot_decided = {}
            self.bot_notes = {}
            self.refusals_told = {}
            self.waited_told = set()
            # fix round B4/B5: an answer not yet confirmed by the mod did not reach this connection (or is unknown):
            # its answer() says so; and the decision the agent read is no longer answerable until it reads again
            if self.ans is not None and self.ans.get("ack") is None:
                self.ans["lost"] = True
            self.served = None
            self.link_epoch += 1
            seen = self.agent_seen is not None and self.clock() - self.agent_seen < 120
            self.notes.append(
                "the TTS mod reconnected (after a reload or a new pairing): your unit codes may have been renumbered"
                if resumed
                else f"the TTS mod connected: you play {self.seat}"
            )
            self.cv.notify_all()
        if say_old:
            self.log(
                f"[agent bridge] the TTS mod speaks protocol {self.mod_protocol} (this bridge: {PROTOCOL}): its "
                "answers are acknowledged by decision only (update the mod for the answer numbers)"
            )
        if not resumed:
            # S3 (U7): a hello that does not resume this link's game: the opponent style of an earlier game is not
            # this one's. The hook (Session.forget_style) keeps a style of THIS game id (a re-pairing of the same TTS
            # game on a new adapter) and drops any other, so a game whose /setup never arrives plays the process flags,
            # never the last game's style; the mod posts its /setup after this hello (lua/agent_link.lua)
            hook = self.on_new_game
            plan = None
            if callable(hook):
                try:
                    plan = hook(gid)
                except Exception:
                    plan = None
            with self.cv:
                if plan is not None:
                    self.plan_on = bool(plan)
                if self.style_game != gid:
                    self.style, self.style_game = None, None
        reply = {"ok": True, "agent": "connected" if seen else "none", "resumed": resumed}
        if self.plan_on:
            # (2026-12-23) the game plan is on: the mod opens the game with the planning step (an older connector says
            # nothing, which the mod reads as off)
            reply["game_plan"] = True
        # S178 phase I: snapshots only from a mod whose code is ours (its build's stamp), with a mirror to load them.
        # (connector setup) with a resolver, "ours" is the code of the player's installed mod or of this repository,
        # whichever is the game's (`res`, resolved above)
        said = False
        note = None
        with self.cv:
            if self.mirror_resolver is not None:
                src = res.source if res is not None else None
                self.mirror_on = bool(self.mirror_factory is not None and src is not None)
                # off: the repository's stamp, never the game's (the mod turns its mirror on when the stamps agree)
                self.mirror_stamp = src.stamp if src is not None else self.mirror_resolver.repo_stamp()
                if res is not None and res.note and (body.get("stamp"), res.why) != self._mirror_note_said:
                    self._mirror_note_said = (body.get("stamp"), res.why)
                    note = res.note
                    self.notes.append(note)
            else:
                src = None
                self.mirror_on = bool(
                    self.mirror_factory is not None and self.mirror_stamp and body.get("stamp") == self.mirror_stamp
                )
            if not resumed:
                # a new link to a new game: nothing the mirror held is owed; a resumed link keeps the write-backs
                # still owed for the decision the mod holds (review B minor)
                self.mirror_id, self.mirror_serial = None, None
                self.wb_out = []
            # (connector setup) a game reloaded with other code needs a mirror of that code
            other_code = src is not None and self.mirror is not None and src.stamp != self._mirror_src_stamp
            need_new = self.mirror_on and (self.mirror is None or not resumed or other_code)
        if note:
            self.log(f"[agent bridge] the mirror is off ({res.why}): {note}")
        if need_new:
            # (round 6, REVIEW6B J-E) the new mirror replaces the old one only between builds: under mirror_lock
            # (taken before cv, the order of every other path), so a build under way finishes on the mirror it loaded
            with self.mirror_lock:
                try:
                    new = self.mirror_factory(src) if self.mirror_resolver is not None else self.mirror_factory()
                except Exception:
                    new = None
                with self.cv:
                    self.mirror = new
                    self._mirror_src_stamp = src.stamp if (src is not None and new is not None) else None
                    # (a late close of the old mirror's build never reaches the new one: _close_own)
                    self.mirror_loaded = None
                    if new is None:
                        self.mirror_on = False
            if new is not None and src is not None:
                self.log(f"[agent bridge] mirror on: the game's code from {src.origin}")
        with self.cv:
            if self.mirror_on:
                reply["mirror"] = {"stamp": self.mirror_stamp}
                if self.slow_ok:
                    # (connector setup) AGENT_BRIDGE_ALLOW_SLOW: the mod may build decisions itself after its fail cap
                    # (without it the mod pauses the seat: AL._mirror_pause)
                    reply["mirror"]["slow_ok"] = True
            elif self.mirror_factory is not None and self.mirror_stamp and isinstance(body.get("stamp"), str):
                # (round 3) another code: the mod is told (one chat line there) and the bridge says so once
                reply["mirror"] = {"stamp": self.mirror_stamp, "mismatch": True}
                said = body.get("stamp") != self._stamp_said
                self._stamp_said = body.get("stamp")
        if said:
            self.log(
                "[agent bridge] the TTS mod runs other game code than this bridge (stamp "
                f"{str(body.get('stamp'))[:16]} vs {str(self.mirror_stamp)[:16]}): it builds every decision itself"
            )
        return 200, reply

    def _note_serial(self, serial) -> None:
        """(round 4, F-B) the mod's rising capture serial, as a hello, a /decision or a /snapshot names it (under cv)."""
        if (
            isinstance(serial, int)
            and not isinstance(serial, bool)
            and (self.mod_serial is None or serial > self.mod_serial)
        ):
            self.mod_serial = serial

    def _other_vm(self, body: dict) -> bool:
        """(round 5, H-F) a post of another Lua VM than the latest hello's (under cv or not: one read)."""
        return self.mod_vm is not None and body.get("vm") != self.mod_vm

    def _r_decision(self, body: dict) -> tuple[int, dict]:
        self._tl.t_post = time.time()  # S183: a marker's t_snapshot
        if self._other_vm(body):
            return 200, {"ok": False, "moved_on": True}
        d = {k: v for k, v in body.items() if k not in ("game_id", "protocol", "serial", "vm")}
        with self.cv:
            # a decision the mod built itself (its mirror is off): the mirror holds nothing for it
            self._note_serial(body.get("serial"))
            self.mirror_id, self.mirror_serial = None, None
        return self._accept_decision(d)

    def _r_setup(self, body: dict) -> tuple[int, dict]:
        """S3 (the Decks screen): the opponent style the player picked for this game, {game_id, style, seeker, deck:
        {kind, name[, S409: built, cards, base, uses, why]}}, posted by the mod's Ready (lua/agent_link.lua AL.send_setup) after its hello. The style's
        switches (core.STYLES, core.resolve_style) replace the process flags' for the game (Session.apply_style). The
        reply says what the mod needs: the style played and `game_plan` (the planning step opens the game). An unknown
        style is refused with a 400 that plays the default style (official) all the same: the game goes on. S409: a
        built counter noted says `counter: true` in the reply; one sent and not noted `counter: false`."""
        from core import DEFAULT_STYLE, resolve_style

        style, seeker, deck = body.get("style"), body.get("seeker"), body.get("deck")
        style = style[:40] if isinstance(style, str) else None
        seeker = seeker[:60] if isinstance(seeker, str) else None
        if isinstance(deck, dict):
            raw = deck
            deck = {k: raw[k][:120] for k in ("kind", "name") if isinstance(raw.get(k), str)}
            if raw.get("built") is True:
                # S409: the Deck Workshop's built counter: its list, base, use lines and why-lines (core.counter_of
                # checks and bounds them; a bad one is not noted and the game goes on as without it)
                deck["built"] = True
                deck.update({k: raw[k] for k in ("cards", "base", "uses", "why") if k in raw})
        else:
            deck = None
        name, sw, known = resolve_style(style, seeker, deck)
        hook = self.on_setup
        plan = bool(sw.get("plan"))
        if callable(hook):
            plan = bool(hook(name, sw))
        with self.cv:
            self.plan_on = plan
            self.style = name
            self.style_game = self.game_id
        dk = sw.get("deck")
        cnt = dk.get("counter") if isinstance(dk, dict) else None
        shown = {k: deck[k] for k in ("kind", "name", "built") if k in deck} if deck else None
        row = {"style": style, "played": name, "seeker": seeker, "deck": shown, "noted": dk.get("name") if dk else None}
        if isinstance(cnt, dict):
            row["counter"] = {"base": cnt.get("base"), "added": cnt.get("added"), "uses": sorted(cnt.get("uses") or {})}
        self._trail("setup", row)
        reply = {"ok": known, "style": name, "game_plan": plan}
        if isinstance(cnt, dict):
            # S409: the mod reads this to know the connector noted its built counter (an older one never says it, and
            # the mod then plays it as before: the Base style)
            reply["counter"] = True
        elif isinstance(deck, dict) and deck.get("built") is True:
            # (fix round) a built counter sent and not noted (a list that is not a deck, an unknown Seeker): said, so
            # the mod does not take this connector for an older one
            reply["counter"] = False
        if not known:
            reply["error"] = f"unknown style {str(style)[:40]!r}: the agent plays {DEFAULT_STYLE}"
            return 400, reply
        return 200, reply

    def _r_decided_by_bot(self, body: dict) -> tuple[int, dict]:
        """(round 4, F-A) the mod could not have this decision built by the mirror: the built-in bot took it. Counted,
        one log line; the agent's answer to it gets one plain sentence; the agent keeps the next decisions."""
        did = body.get("id")
        why = body.get("reason") if isinstance(body.get("reason"), str) else "the bridge could not build it"
        why = why[:160]
        # (round 5, L1) what the mod refused (a rule or a path name): the log and the trail, never the agent's text
        detail = body.get("detail") if isinstance(body.get("detail"), str) else None
        detail = re.sub(r"[^ -~]", "?", detail[:200]) if detail else None
        with self.cv:
            self.stats["bot_decided"] += 1
            gen = body.get("gen")
            if isinstance(did, int) and not isinstance(did, bool):
                key = (self.link_epoch, did, gen)
                if key not in self.bot_decided and body.get("paused") is not True:
                    # S256 (game 3, #283: the agent was never told): one note for the agent's next reply. The game
                    # side's id is never shown to the agent (S180), so the note names the decision's type
                    ty = self.cur.get("type") if self.cur is not None and self.cur.get("id") == did else None
                    note = (
                        f"the built-in bot took a decision of your seat ({f'{ty}: ' if ty else ''}{why}); "
                        "what it did is in EVENTS"
                    )
                    self.notes.append(note)
                    self.bot_notes[key] = note
                self.bot_decided[key] = why
                if self.cur is not None and self.cur.get("id") == did:
                    self.cur_open = False
                if self.mirror_id == did:
                    self.mirror_id, self.mirror_serial = None, None
            if body.get("mirror_off") is True:
                # (round 5, REVIEW5B H-B) the mod builds every decision itself from now on: so does this bridge's
                # query path (queries go to the mod, as before the mirror) until a hello turns the mirror on again
                self.mirror_on = False
                self.mirror_id, self.mirror_serial = None, None
                if body.get("paused") is True:
                    # (connector setup, owner ruling 2026-12-05) the mod paused the seat and dropped the link
                    import mirror as _mirror_mod

                    self.token = None
                    self.notes.append(_mirror_mod.paused_note())
                else:
                    self.notes.append(
                        "the game could not have several decisions in a row built here: it builds them itself from "
                        "now on (it may pause briefly); a reconnect turns this back"
                    )
            self.cv.notify_all()
        self.log(
            f"[agent bridge] decision {did} was taken by the built-in bot: {why}" + (f" ({detail})" if detail else "")
        )
        # (round 5, REVIEW5B H-E) the bot may have acted against the mirror's plans for the seat: they start again
        mi = self.mirror
        ah = getattr(mi, "after_handover", None) if mi is not None else None
        if callable(ah):
            with self.mirror_lock, contextlib.suppress(Exception):
                ah()
        self._trail("decided_by_bot", {"id": did, "reason": why, "detail": detail})
        self._rec("bot", id=did, gen=body.get("gen"), reason=why, t=time.time())
        return 200, {"ok": True}

    def _rec(self, event: str, **fields) -> None:
        """S183: one observation for the session's markers (never raises into the game)."""
        fn = self.rec
        if callable(fn):
            with contextlib.suppress(Exception):
                fn(event, **fields)

    def _trail(self, kind: str, args: dict, reply: str = "") -> None:
        """(round 5) a bridge-side record in the session's trail (agent_trail.jsonl; never what the agent reads)."""
        fn = self.trail
        if callable(fn):
            with contextlib.suppress(Exception):
                fn(kind, args, reply)

    # (round 5, REVIEW5A G-C) the reason CODE the mod maps to its own sentence (lua/agent_link.lua AL.BOT_REASONS);
    # the mod never shows or stores the bridge's text
    FALLBACK_CODES = {
        "the mirror is off": "off",
        "a snapshot is a JSON object with its decision id and serial": "bad_snapshot",
        "the build of this snapshot failed": "build_failed",
        "the mirror could not build this decision": "build_failed",
        "stale code": "stale_code",
        "the mirror could not load the snapshot": "load_failed",
        "the mirror could not load it": "load_failed",
        "this decision needs the live engine": "needs_engine",
        "the mirror built another decision": "other_decision",
        "the decision was refused": "refused",
    }

    def _snapshot_fallback(self, why: str, decision: bool = False) -> tuple[int, dict]:
        with self.cv:
            self.stats["fallbacks"] += 1
            self.mirror_id, self.mirror_serial = None, None
        out = {"ok": False, "fallback": True, "why": why, "code": self.FALLBACK_CODES.get(why, "other")}
        if decision:
            # (REVIEW3B m5) this decision needs the live engine: not a sign of a broken bridge
            out["decision"] = True
        return 200, out

    def _r_snapshot(self, body: dict) -> tuple[int, dict]:
        """S178: build the decision's body (phase II: and its rows) from the mod's snapshot. Privacy: the snapshot
        is a local here, never stored, logged or echoed; a failure is told in fixed words. Every failure is a 200
        fallback (the mod builds it itself), never an error status: a 4xx would have the mod send it again."""
        self._tl.t_post = time.time()  # S183: a marker's t_snapshot (the post's arrival, before its build)
        snap = body.pop("snapshot", None)
        sid, sgen, serial = body.get("id"), body.get("gen"), body.get("serial")
        if self._other_vm(body):
            return 200, {"ok": False, "moved_on": True, "why": "a post of the mod before it was loaded again"}
        body = None
        if not self.mirror_on or self.mirror is None:
            return self._snapshot_fallback("the mirror is off")
        if not isinstance(snap, dict) or not isinstance(sid, int) or not isinstance(serial, int):
            return self._snapshot_fallback("a snapshot is a JSON object with its decision id and serial")
        with self.cv:
            # (round 4, F-B) a retry (status 0 / 5xx) of a capture whose build is under way or done: answered from
            # that build, never built twice; a capture older than one the mod named since: never built
            got = self.snap_builds.get(serial)
            build = got is None
            epoch0 = self.link_epoch
            if build:
                if self.mod_serial is not None and serial < self.mod_serial:
                    return 200, {"ok": False, "moved_on": True, "why": "a newer post of the mod replaced it"}
                self._note_serial(serial)
                got = {"done": threading.Event(), "reply": None}
                self.snap_builds = {serial: got}
        if not build:
            got["done"].wait(self.mirror_build_log_s * 3)
            rep_ = got["reply"]
            return (200, rep_) if rep_ is not None else self._snapshot_fallback("the build of this snapshot failed")
        try:
            code, rep_ = self._build_snapshot(snap, sid, sgen, serial, epoch0)
        except Exception:
            code, rep_ = self._snapshot_fallback("the mirror could not build this decision")
        self._note_kept(sid, rep_)
        got["reply"] = rep_
        got["done"].set()
        return code, rep_

    def _note_kept(self, sid, rep_) -> None:
        """(round 8, M-D) a /snapshot of the decision the agent was shown fell back (no build here): the mod keeps that
        decision open on the rows it installed (or hands it to the bot, and says so: /decided_by_bot closes it). Until
        a build of it is shown again, its queries are the mod's (design call H-B, as the mirror-off bridge)."""
        if not (isinstance(rep_, dict) and rep_.get("fallback")):
            return
        with self.cv:
            if self.cur_open and self.cur is not None and self.cur.get("id") == sid:
                self.mirror_kept = (self.link_epoch, sid)

    def _build_snapshot(self, snap, sid, sgen, serial, epoch0=None) -> tuple[int, dict]:
        """One /snapshot's build (_r_snapshot): load, rows and body; shown only while its serial is still the mod's
        newest (round 4, F-B)."""
        try:
            # (the mod's own bytes are what the mirror decodes: the adapter's JSON reader kept every character)
            text = json.dumps(snap, separators=(",", ":"), ensure_ascii=False).encode("utf-8", "surrogateescape")
            snap = None
            with self.mirror_lock:
                t_build = time.monotonic()
                # (round 6, REVIEW6B J-E) one mirror object for the whole build (bound once, under the lock)
                mi = self.mirror
                if mi is None:
                    return self._snapshot_fallback("the mirror is off")
                r = mi.load(text, stamp=self.mirror_stamp)
                # (round 5, REVIEW5B H-J) the serial the mirror holds now: a late close names its own
                self.mirror_loaded = serial
                text = None
                if not r.get("ok"):
                    return self._snapshot_fallback(r.get("why") or "the mirror could not load it")
                pj, wb, stubs, _rows = mi.payload_rows()
                took = time.monotonic() - t_build
                if took > self.mirror_build_log_s:
                    self.log(f"[agent bridge] a slow decision build: {took:.0f} s (the mod waited for it)")
            d = json.loads(pj)
            # (phase II: the rows' recipes ride inside the write-back's graph)
            wbo = json.loads(wb) if wb else None
        except Exception:
            return self._snapshot_fallback("the mirror could not build this decision")
        if stubs or not isinstance(d, dict) or d.get("status") != "decision":
            self._close_own(serial)
            # (round 5, L2) why, in the bridge's log: the stub calls and the build's own refusal (the mirror's state is
            # a seat-redacted snapshot; its words are the engine's refusal reason, never a value of the snapshot)
            what = (d.get("none") or d.get("fault") or d.get("error") or "") if isinstance(d, dict) else ""
            what = re.sub(r"[^ -~]", "?", str(what))[:160]
            self.log(
                f"[agent bridge] decision {sid} needs the live engine: {int(stubs or 0)} call(s) of the live engine"
                + (f"; {what}" if what else "")
            )
            return self._snapshot_fallback("this decision needs the live engine", decision=True)
        if d.get("id") != sid or d.get("gen") != sgen:
            # the body the mirror built is not the decision the mod posted
            self._close_own(serial)
            return self._snapshot_fallback("the mirror built another decision")
        late = False
        with self.cv:
            late = (self.mod_serial is not None and serial < self.mod_serial) or (
                epoch0 is not None and epoch0 != self.link_epoch
            )
            if not late:
                # (round 3) named before the accept: a query that arrives right after the agent sees the decision is
                # the mirror's (never routed to the mod); unnamed again if the accept fails
                self.mirror_id, self.mirror_serial = sid, serial
                self.mirror_warm = None
                code, rep_ = self._accept_decision_locked(d)
        if late:
            # (round 4, F-B, M-2) the mod posted something newer (or said hello) while this was built: never shown,
            # logged; (round 5, H-J) its close is its own decision's, under the mirror's lock (never inside cv)
            self._close_own(serial)
            self.log(f"[agent bridge] a late build of decision {sid} was dropped (the mod had moved on)")
            return 200, {"ok": False, "moved_on": True, "why": "a newer post of the mod replaced it"}
        if code != 200:
            return self._snapshot_fallback("the decision was refused")
        with self.cv:
            self.stats["snapshots"] += 1
            self.stats["mirrored"] += 1
        threading.Thread(target=self._warm_view, args=(sid, serial), daemon=True).start()
        out = {"ok": True, "id": sid, "serial": serial, "terrain": r.get("terrain")}
        if wbo is not None:
            out["writeback"] = wbo
        return 200, out

    def _close_own(self, serial) -> None:
        """(round 5, REVIEW5B H-J) close the mirror's decision only if it is still this build's (under mirror_lock: a
        newer build may have loaded its own meanwhile)."""
        with self.mirror_lock:
            if getattr(self, "mirror_loaded", None) == serial and self.mirror is not None:
                self.mirror.close_decision()
                # (round 5, REVIEW5B H-D) the build the agent never saw leaves no memory behind
                rb = getattr(self.mirror, "rollback_build", None)
                if callable(rb):
                    rb()

    def _accept_decision(self, d: dict) -> tuple[int, dict]:
        with self.cv:
            return self._accept_decision_locked(d)

    def _accept_decision_locked(self, d: dict) -> tuple[int, dict]:
        """(under cv)"""
        if d.get("status") != "decision" or not isinstance(d.get("id"), int) or not isinstance(d.get("options"), list):
            return 400, {"error": "a decision has status, id and options"}
        if d.get("type") == PLAN_STEP and self._plan_stored():
            # (2026-12-23) the planning step (re-)sent while this game's plan is stored (a re-send, a re-pairing): never
            # opened for the agent; the next poll reply says plan_done again and the mod ends the step
            self.plan_done_owed = True
            self.cv.notify_all()
            return 200, {"ok": True}
        ev = list(d.pop("events", None) or [])
        a = self.ans
        told = self._refusal_told(d)
        # (round 7, REVIEW7B K-C) a re-send names the answer it refuses (answer_seq, the number this bridge gave it):
        # a refusal of an EARLIER answer than the one out now is not that answer's outcome
        rs = self._int(d.get("answer_seq"))
        earlier = a is not None and rs is not None and rs != a.get("seq")
        if (
            a is not None
            and (not d.get("refused") or told or earlier)
            and a.get("epoch") == self.link_epoch  # (a hello, which marks an answer lost, starts a new epoch)
            and a["ack"] is not False
            and (a["item"].get("id"), a["item"].get("gen")) == (d["id"], d.get("gen"))
        ):
            # verifier round V2: the decision the agent answered, sent again on this link (the mod's retry of a
            # post that was processed, or its stall recovery): its answer is on its way or confirmed, so it is
            # not open again. A refusal, a new generation or a new link (a reload) is news.
            # (round 6 part three, P1) a refusal the agent was already told by its /delivered ack is not news: with
            # the mirror on, the mod posts a refused answer's /delivered in the tick it refuses it and the re-sent
            # decision frames later, so an answer the agent sent meanwhile is not refused by that re-send (its own
            # outcome is still to come); the re-send's events are kept for the next reply
            if told or earlier:
                self.cur_events += [str(e) for e in ev]
            return 200, {"ok": True}
        if self.over is not None or self.switched is not None:
            # verifier round V1: the mod posts a decision only while its game is live: an end recorded for this
            # game is stale (a hello without a fresh pairing kept it; the save predates the end)
            self.over, self.switched, self.ended_id = None, None, None
        if self.cur_open and self.cur is not None and self.cur.get("id") == d["id"] and not d.get("refused"):
            # the same decision sent again (a re-pairing, a stale answer): its events are not news twice
            ev = []
        self.cur_events += [str(e) for e in ev]
        self.cur = d
        self.cur_open = True
        self.cur_at = self.clock()
        self.posts += 1
        self.stats["decisions"] += 1
        view = d.get("view") if isinstance(d.get("view"), dict) else {}
        self._rec(
            "capture",
            id=d.get("id"),
            gen=d.get("gen"),
            epoch=self.link_epoch,
            type=d.get("type"),
            round=d.get("round", view.get("round")),
            phase=d.get("phase", view.get("phase")),
            t_post=getattr(self._tl, "t_post", None),
            refused=bool(d.get("refused")),
        )
        self.cv.notify_all()
        return 200, {"ok": True}

    def _r_poll(self, body: dict) -> tuple[int, dict]:
        deadline = time.monotonic() + self.poll_hold_s
        with self.cv:
            self.stats["polls"] += 1
            # (live_setup_g1, fault 1) the mod's poll names the last answer it received (`got`, its sequence number; 0
            # none since its hello). An answer handed to an earlier poll and not received (that reply was lost: a
            # failed request, or a reply of a link generation the mod dropped) is handed to it again; the mod drops a
            # copy it already has (AL._poll_reply_in). A mod that names nothing (older) is never re-sent to, and a
            # mod that is merely silent is never read as having lost it.
            got = self._int(body.get("got"))
            if body.get("planning") is True and self._plan_stored():
                # (2026-12-23) the mod's planning step is still up while this game's plan is stored (the reply that
                # said plan_done was lost): said again
                self.plan_done_owed = True
            a = self.ans
            if (
                a is not None
                and got is not None
                and got != a["seq"]
                and a["served"]
                and a["ack"] is None
                and not a["lost"]
                and a.get("epoch") == self.link_epoch
                and a["item"] not in self.outbox
            ):
                a["served"] = False
                a["resent"] = a.get("resent", 0) + 1
                self.outbox.appendleft(a["item"])
                self._rec("resent", seq=a["seq"], id=a["item"].get("id"), gen=a["item"].get("gen"), t=time.time())
            early = False
            while not self.outbox and not self.stopped:
                left = deadline - time.monotonic()
                if left <= 0:
                    break
                if self._narration_news():
                    # (2026-12-23) a new activity of the agent (or its plan done): this poll ends now, an idle reply
                    # like a hold's end, so the table follows within about a second -- never sooner than ACTIVITY_GAP_S
                    # after the last poll that ended early
                    gap = self.activity_early_at + ACTIVITY_GAP_S - time.monotonic()
                    if gap <= 0:
                        early = True
                        break
                    self.cv.wait(min(left, gap))
                    continue
                self.cv.wait(min(left, 1.0))
            wbs, self.wb_out = self.wb_out, []
            if self.outbox:
                item = self.outbox.popleft()
                if self.ans is not None and item is self.ans["item"]:
                    self.ans["served"] = True  # handed to a poll reply (which may still be lost: answer() re-opens)
                if wbs:
                    # S178 phase I: the mirror's write-backs, applied by the mod before the item
                    item = dict(item, writebacks=wbs)
                narr = self._narration_fields()
                if narr:
                    # a copy: the outbox item itself (the answer kept for a re-send) is never changed
                    item = dict(item, **narr)
                return 200, item
            if self.stopped:
                return 200, {"kind": "bye", "reason": "the bridge stopped"}
            if early:
                self.activity_early_at = time.monotonic()
            seen = None if self.agent_seen is None else int(self.clock() - self.agent_seen)
            reply = {"kind": "idle", "agent_seen_s": seen}
            if wbs:
                reply["writebacks"] = wbs
            reply.update(self._narration_fields())
            return 200, reply

    def _agent_turn(self) -> bool:
        """(under cv; 2026-12-23) is it the agent's turn: a decision of its seat open (cur_open: posted, not answered),
        or its answer on its way to the game (_in_flight)? The narration is kept and sent only then."""
        return self.cur_open or self._in_flight()

    def _narration_news(self) -> bool:
        """(under cv; 2026-12-23) is there narration no poll reply has carried yet: a new activity on the agent's turn,
        the plan done?"""
        return (
            (self.activity_seq != self.activity_told and self._agent_turn())
            or self.plan_done_owed
            or self.game_stage_owed
        )

    def _narration_fields(self) -> dict:
        """(under cv; 2026-12-23) what a poll reply carries for the table's narration: the agent's activity key and its
        age in seconds (only the fixed key, never game content), and `plan_done` once (with plan_stage "setup");
        (2026-12-24) plan_stage "game" once, alone, in a later reply than the setup's. {} with none."""
        out: dict = {}
        if not self._agent_turn():
            # the agent's turn is over: its last activity is not carried into the next one
            self.activity, self.activity_next = None, None
        if self.activity is not None:
            key, at = self.activity
            out["activity"] = {"key": key, "age_s": round(max(0.0, float(self.clock() - at)), 1)}
            self.activity_told = self.activity_seq
            if self.activity_next is not None:
                # the key waiting for this one to be told (plan material: decks, then plan_write) follows it
                self.activity = (self.activity_next, self.clock())
                self.activity_next = None
                self.activity_seq += 1
        if self.plan_done_owed:
            out["plan_done"] = True
            out["plan_stage"] = "setup"
            self.plan_done_owed = False
        elif self.game_stage_owed:
            out["plan_stage"] = "game"
            self.game_stage_owed = False
        return out

    def note_activity(self, key, after_told: bool = False) -> None:
        """(2026-12-23) a command of the agent arrived: what it is doing now, as one of ACTIVITY_KEYS (anything else is
        dropped), kept only on the agent's turn (_agent_turn: a lookup on the player's turn is not narrated). A held
        poll is woken (_r_poll returns it early). `after_told`: while the current key is not yet in a reply, this one
        waits for it (the table shows both); a newer key replaces a waiting one."""
        if not isinstance(key, str) or key not in ACTIVITY_KEYS:
            return
        with self.cv:
            if not self._agent_turn():
                return
            if after_told and self.activity is not None and self.activity_seq != self.activity_told:
                self.activity_next = key
                return
            self.activity = (key, self.clock())
            self.activity_next = None
            self.activity_seq += 1
            self.cv.notify_all()

    def _plan_stored(self) -> bool:
        """(under cv; 2026-12-23) is the game plan of the connected game stored (all three parts)?"""
        return self.plan_stored_game is not None and self.plan_stored_game == self.game_id

    def note_plan_done(self, stage: str = "setup") -> None:
        """(2026-12-23) the agent's plan is stored: the next poll reply says so, once. 2026-12-24: `stage` "setup" (the
        setup plan; the default) rides as plan_done + plan_stage "setup": the table's planning step, when it is the
        decision open, is closed here (the mod ends it on plan_done): the agent's next wait waits for its next decision.
        "game" (the game plan) rides as plan_stage "game" alone and ends "is writing its game plan". Any other stage is
        dropped."""
        if stage not in PLAN_STAGES:
            return
        with self.cv:
            if stage == "game":
                self.game_stage_owed = True
                if self.activity is not None and self.activity[0] == "plan_write":
                    self.activity = None
                if self.activity_next == "plan_write":
                    self.activity_next = None
                self.cv.notify_all()
                return
            self.plan_done_owed = True
            if self.game_id is not None:
                self.plan_stored_game = self.game_id
            if self.cur_open and isinstance(self.cur, dict) and self.cur.get("type") == PLAN_STEP:
                self.cur_open = False
            # the setup plan is written: "is writing its setup plan" (an older core's "game plan") ends (the mod drops
            # both on plan_done too)
            if self.activity is not None and self.activity[0] in ("setup_write", "plan_write"):
                self.activity = None
            if self.activity_next in ("setup_write", "plan_write"):
                self.activity_next = None
            self.cv.notify_all()

    def _refusal_told(self, d: dict) -> bool:
        """(under cv; round 6 part three, P1) is decision body `d` a refusal the agent was already told by a /delivered
        ack (the same link epoch, id and generation, and no more refusals than that ack counted)?"""
        n = self._int(d.get("refusals"))
        if not d.get("refused") or n is None:
            return False
        t = self.refusals_told.get((self.link_epoch, d.get("id"), d.get("gen")))
        return t is not None and n <= t

    @staticmethod
    def _int(v) -> int | None:
        return v if isinstance(v, int) and not isinstance(v, bool) else None

    def _ack_is_ans(self, body: dict) -> bool:
        """(under cv; round 7, REVIEW7B K-C / REVIEW7A L-B) is this /delivered the ack of the answer out now: the same
        link epoch, decision id, generation AND the answer's own sequence number (never the id alone)?"""
        a = self.ans
        if self.mod_protocol is not None and self.mod_protocol < 2:
            # (round 8, M-E) a mod of protocol 1 echoes no answer number: the old way, (link epoch, id, gen) -- never
            # the id alone (REVIEW7A L-B)
            return (
                a is not None
                and a.get("epoch") == self.link_epoch
                and body.get("id") == a["item"].get("id")
                and body.get("gen") == a["item"].get("gen")
            )
        return (
            a is not None
            and a.get("epoch") == self.link_epoch
            and self._int(body.get("seq")) is not None
            and body.get("seq") == a.get("seq")
            and body.get("id") == a["item"].get("id")
            and body.get("gen") == a["item"].get("gen")
        )

    def _r_delivered(self, body: dict) -> tuple[int, dict]:
        with self.cv:
            if self._ack_is_ans(body):
                a = self.ans
                a["ack"] = bool(body.get("ok"))
                a["reason"] = body.get("reason")
                # (round 6 part three, P1) a refusal ack names the decision's refusal count after it (the mod's
                # item): that refusal is told to the agent here, so its re-send, when it comes later, is not news
                n = self._int(body.get("refusals"))
                if not body.get("ok") and n is not None:
                    key = (a.get("epoch"), a["item"].get("id"), a["item"].get("gen"))
                    self.refusals_told[key] = max(n, self.refusals_told.get(key, n))
                if not body.get("ok") and not a.get("caller"):
                    # (live_setup_g1, fault 1) a refusal that came after the answer's call returned (the mod was slow
                    # or frozen past its deadline): nobody else re-opens the decision, so it is done here and said
                    self._late_refusal(a, body.get("reason"))
                self._rec(
                    "delivered",
                    seq=a.get("seq"),
                    id=a["item"].get("id"),
                    gen=a["item"].get("gen"),
                    ok=bool(body.get("ok")),
                    reason=body.get("reason") if isinstance(body.get("reason"), str) else None,
                    t=time.time(),
                )
            if not body.get("ok"):
                self.stats["refused"] += 1
            self.cv.notify_all()
        return 200, {"ok": True}

    def _late_refusal(self, a: dict, reason) -> None:
        """(under cv; live_setup_g1, fault 1) answer `a` was refused after its call returned: the decision it answered
        is open again when it is still the last one posted (never one the built-in bot took), and a NOTICE says so."""
        item = a["item"]
        if self.bot_decided.get((self.link_epoch, item.get("id"), item.get("gen"))) is not None:
            return
        if self.cur is None or (self.cur.get("id"), self.cur.get("gen")) != (item.get("id"), item.get("gen")):
            return
        self.cur_open = True
        why = reason if isinstance(reason, str) and reason else "the engine did not accept it"
        self.notes.append(
            f"your earlier answer ({a.get('label') or 'value'}) was refused by the game: {why}; that decision is open "
            "again: read it and answer it again"
        )

    def _r_query_result(self, body: dict) -> tuple[int, dict]:
        res = body.get("result")
        with self.cv:
            qid = body.get("qid")
            # LD3-3: only a query still asked for is kept (a late result of a stale one is dropped, never held)
            if any(q == qid for q, _p, _t in self.q_pending.values()):
                self.results[qid] = res if isinstance(res, dict) else {"error": "no result"}
            self.cv.notify_all()
        return 200, {"ok": True}

    def _r_bye(self, body: dict) -> tuple[int, dict]:
        reason = body.get("reason")
        perf = body.get("perf")
        if isinstance(perf, str) and perf:
            # (round 5, L5) the mod's per-step timers at the game's end (step names, counts and milliseconds)
            perf = re.sub(r"[^\x20-\x7e\n]", "?", perf[:16000])
            self.log("[agent bridge] the mod's timers at the end of the game:\n" + perf)
            self._trail("mod_perf", {"report": perf})
        with self.cv:
            if reason == "switched":
                w = body.get("waited_s")
                after = f" after {clock_text(w)}" if isinstance(w, int | float) and not isinstance(w, bool) else ""
                self.switched = (
                    f"the player switched {self.seat} to the built-in bot (Normal){after}; the game goes on without "
                    "you. Call stop."
                )
                self.notes.append("SWITCHED: " + self.switched)
            elif reason == "over":
                res = body.get("result") if isinstance(body.get("result"), dict) else {}
                self.over = {"status": "over", **{k: res.get(k) for k in ("winner", "reason", "round", "mastery")}}
            else:
                self.switched = "the player ended the agent game in TTS. Call stop."
                self.notes.append(self.switched)
            self.ended_id = self.game_id
            self.game_id = None  # a new game may say hello now
            self.cur_open = False
            self.cv.notify_all()
        res = body.get("result") if isinstance(body.get("result"), dict) else None
        self._rec("ended", t=time.time(), reason=reason if isinstance(reason, str) else None, result=res)
        return 200, {"ok": True}

    # ------------------------------------------------------------------ GameAdapter
    def _seen(self) -> None:
        with self.cv:
            self.agent_seen = self.clock()

    def _ended(self) -> dict | None:
        if self.over is not None:
            return dict(self.over)
        if self.switched is not None:
            return {"status": "over", "winner": None, "reason": self.switched, "switched": True}
        return None

    def start(self) -> None:
        if self.server is not None:
            self.server.start()
        self.new_code()

    def _decision_locked(self) -> dict:
        d = dict(self.cur)
        d["events"] = self.cur_events
        d["link_epoch"] = self.link_epoch
        self.cur_events = []
        did = d.get("id")
        if self.clock() - self.cur_at >= WAITED_NOTICE_S and (self.link_epoch, did) not in self.waited_told:
            self.waited_told.add((self.link_epoch, did))
            self.notes.append(f"the game waited {clock_text(self.clock() - self.cur_at)} for you")
        # fix round B4/B6: what the agent was handed (an answer must be to exactly this); a new link since the last
        # decision handed out: the agent side shows this one in full (unit codes may have been renumbered)
        self.served = (did, d.get("gen"), self.link_epoch)
        self.handed += 1  # (2026-12-23) a wait that handed a decision: the table reads "is reading the board"
        if self.epoch_served is not None and self.epoch_served != self.link_epoch and callable(self.on_relink):
            with contextlib.suppress(Exception):  # the agent side's hook never breaks a decision
                self.on_relink()
        self.epoch_served = self.link_epoch
        return d

    def _in_flight(self) -> bool:
        """(under cv; live_g3) an answer of the agent is out on this link and not confirmed: no ack, not lost, no newer
        decision posted."""
        a = self.ans
        return (
            a is not None
            and a["ack"] is None
            and not a["lost"]
            and a.get("epoch") == self.link_epoch
            and not self.cur_open
            and self._ended() is None
            and not self.stopped
        )

    def _unpaired_note(self) -> str:
        """What a wait that ended with no mod connected says (owner, 2026-12-16: the agent waits for the pairing by
        itself). While the code is good the agent keeps waiting and leaves the player alone; once it has expired
        unused, the agent stops and asks, so an absent player does not leave it waiting for ever."""
        p = self.pairing
        if self.token is not None:
            return (
                "PAIRED: the player typed the code; the game has not started yet (they pick the seekers and press "
                "Start): call wait_for_turn again"
            )
        if p.live():
            left = max(1, int((p.ttl_s - (self.clock() - p.issued_at)) // 60 + 1))
            return (
                f"the TTS mod is not paired yet (the code shown is good for about {left} more min): call wait_for_turn "
                "again; do not ask the player to confirm, the pairing is seen here when they type the code"
            )
        return (
            "the TTS mod is not connected and no pairing code is live (the last one expired or was used): end your "
            "turn and ask the player whether they are still setting up; `pair` gives a fresh code"
        )

    def answer_pending(self) -> bool:
        """(live_g3, fault 1) the agent's last answer is out and the game has not confirmed it yet (a slow or frozen
        TTS): the core says so and keeps the plan's remaining steps, never "the opponent decides"."""
        with self.cv:
            return self._in_flight()

    def _silence_note(self) -> None:
        """Fix round B6: a NOTICE (once per silence) when the mod has not been heard from for a long time. (live_g3,
        fault 2) Not within a normal slow window: MOD_GONE_S (and never less than 3 poll holds), twice that while an
        answer of the agent is out (TTS is busy with it)."""
        if self.mod_seen is None or self.game_id is None:
            return
        quiet = self.clock() - self.mod_seen
        bound = max(3 * self.poll_hold_s, MOD_GONE_S) * (2 if self._in_flight() else 1)
        if quiet >= bound and self.silent_told != self.mod_seen:
            self.silent_told = self.mod_seen
            self.notes.append(
                f"not heard from the TTS mod for {clock_text(quiet)}: TTS may be closed, reloading or paused; the "
                "player may need to pair again (call pair for a fresh code)"
            )

    def decision(self, timeout_s: float = 50.0) -> dict:
        self._seen()
        deadline = time.monotonic() + max(0.0, float(timeout_s))
        with self.cv:
            self.waits_open += 1
            ws_break = False
            try:
                while not self.cur_open and self._ended() is None and not self.stopped:
                    left = deadline - time.monotonic()
                    # LD3-2 (b): a newer call of the agent's seat releases the wait
                    if left <= 0 or self.released():
                        break
                    if self.pair_news and not self.connected():
                        self.pair_news = False
                        break
                    if self.workshop_news is not None and not self.connected():
                        # S399: a Deck Workshop request ends the wait (no game runs); mcp_server.py says it. During
                        # a connected game it never does: the news rides at the end of a later reply instead
                        ws_break = True
                        self.workshop_unsaid, self.workshop_news = self.workshop_news, None
                        break
                    self.cv.wait(min(left, 1.0))
            finally:
                self.waits_open -= 1
                self.agent_seen = self.clock()
            ended = self._ended()
            if ended is not None:
                return dict(ended, events=self._drain_events())
            if self.cur_open and self.cur is not None:
                return self._decision_locked()
            if ws_break:
                pass  # S399: the Workshop's text says what to do (mcp_server.py); no pairing line beside it
            elif not self.connected():
                self.notes.append(self._unpaired_note())
            else:
                self._silence_note()
        return {"status": "waiting"}

    def _drain_events(self) -> list:
        ev, self.cur_events = self.cur_events, []
        return ev

    def _bot_why(self, dec_id) -> str | None:
        """(round 5, REVIEW5A G-B) the reason the mod's bot took decision `dec_id` of THIS link, for the generation the
        agent holds (the open decision's, else the one it was served); None when it did not (under cv)."""
        if not str(dec_id).isdigit():
            return None
        did = int(dec_id)
        gen = None
        if self.cur is not None and self.cur.get("id") == did:
            gen = self.cur.get("gen")
        elif self.served is not None and self.served[0] == did:
            gen = self.served[1]
        return self.bot_decided.get((self.link_epoch, did, gen))

    def _drop_bot_note(self, dec_id) -> None:
        """S256 (under cv): the agent is told by its answer's error that the bot took `dec_id`: the note of it, if
        still unread, goes (told once). By identity: another note with the same text stays."""
        for key, note in list(self.bot_notes.items()):
            if key[0] == self.link_epoch and str(key[1]) == str(dec_id):
                for i, n in enumerate(self.notes):
                    if n is note:
                        del self.notes[i]
                        break
                del self.bot_notes[key]

    def answer(
        self, dec_id: int, code: str | None = None, value=None, timeout_s: float = 50.0, auto: str | None = None
    ) -> dict:
        self._seen()
        ended = self._ended()
        if ended is not None:
            return {"error": "the game is over for this seat", "next": ended}
        if value is not None:
            value = check_value(value)
        elif not (isinstance(code, str) and re.fullmatch(r"\d{1,3}", code)):
            raise BadValue("an option code is a number")
        deadline = time.monotonic() + max(0.0, float(timeout_s))
        with self.cv:
            if not self.connected():
                return {"error": "the TTS mod is not connected", "next": {"status": "waiting"}}
            why = self._bot_why(dec_id)
            if why is not None:
                # (round 4, F-A) the built-in bot took this decision: one plain sentence
                self._drop_bot_note(dec_id)
                return {
                    "error": f"this decision was taken by the built-in bot: {why}; read the next one",
                    "bot_decided": True,
                    "next": {"status": "waiting"},
                }
            if not (self.cur_open and self.cur is not None and self.cur.get("id") == int(dec_id)):
                # S180 fix round (REVIEW180B M2): only what is true -- another decision is open, or none is (the
                # one answered is closed: an answer to it on its way, released, or the game moved on); core.py
                # names the decision by the number the seat was shown (Core._shown_ids)
                newer = self.cur_open and self.cur is not None and self.cur.get("id") != int(dec_id)
                why = "a newer decision is pending" if newer else "it is no longer pending"
                return {"error": f"stale decision id {dec_id} ({why})", "next": {"status": "waiting"}}
            if self.served != (int(dec_id), self.cur.get("gen"), self.link_epoch):
                # fix round B4: the decision under this id is not the one the agent read (the mod re-sent it after a
                # reload or a reconnect: a new generation, and maybe renumbered codes); nothing is sent
                return {
                    "error": f"decision {dec_id} changed since you read it (the TTS mod re-sent it): read it again "
                    "and answer the new one",
                    "next": {"status": "waiting"},
                }
            # (round 7, REVIEW7B K-C) the answer's sequence number: the mod echoes it in its /delivered and in a re-send
            # that refuses it; only those are this answer's outcome
            self.aseq += 1
            item = {"kind": "answer", "id": int(dec_id), "gen": self.served[1], "seq": self.aseq}
            if value is not None:
                item["value"] = value
            else:
                item["code"] = code
            posts0 = self.posts
            self.cur_open = False
            ans = {
                "item": item,
                "seq": self.aseq,
                "served": False,
                "ack": None,
                "reason": None,
                "lost": False,
                "epoch": self.link_epoch,
                # (live_setup_g1) this call is still waiting for the answer's outcome (a refusal after it returned is
                # told by _late_refusal)
                "caller": True,
            }
            self.ans = ans
            self.outbox.append(item)
            self.stats["answers"] += 1
            self._rec(
                "answer",
                id=item["id"],
                gen=item["gen"],
                epoch=self.link_epoch,
                seq=self.aseq,
                auto=auto,
                t=time.time(),
                type=self.cur.get("type"),
            )
            self.cv.notify_all()
            label = "value"
            for o in self.cur.get("options") or []:
                if value is None and o.get("code") == code:
                    label = o.get("label") or code
            ans["label"] = label
            try:
                return self._await_answer(ans, dec_id, label, posts0, deadline)
            finally:
                ans["caller"] = False

    def _await_answer(self, ans: dict, dec_id, label: str, posts0: int, deadline: float) -> dict:
        """(under cv) answer()'s wait for the outcome of `ans`: the next decision, the mod's ack, the end, or the
        call's deadline."""
        while True:
            if ans["lost"]:
                # fix round B5: the mod reconnected before it confirmed this answer: it may never have arrived
                return {
                    "error": "the TTS mod reconnected before your answer was confirmed: it did not reach the "
                    "game; read the decision again (unit codes may have changed)",
                    "next": {"status": "waiting"},
                }
            if self.posts > posts0 and self.cur_open:
                nxt = self._decision_locked()
                ev = nxt.pop("events", [])
                out = {"delivered": label, "events": ev, "next": nxt}
                # the engine marks only a refusal of the agent's own answer: the same id sent again ("unchanged",
                # a bad answer) or the same question raised again straight off it ("reraised", a new id)
                rs = self._int(nxt.get("answer_seq"))
                if nxt.get("refused") and (rs is None or rs == ans["seq"]):
                    out["refused"], out["reason"] = True, nxt.get("reason")
                return out
            ack = (ans["ack"], ans["reason"]) if ans["ack"] is not None else None
            bwhy = self._bot_why(dec_id)
            if ack is not None and not ack[0] and bwhy is not None:
                # (round 5, L4; live04 #19) the mod's built-in bot took this decision before the answer was used:
                # never the stale decision re-opened ("ap left 2" after the bot moved); the next decision is built
                # from the state after the bot's action, so the caller waits for it
                self._drop_bot_note(dec_id)
                return {
                    "error": f"this decision was taken by the built-in bot: {bwhy}; read the next one",
                    "bot_decided": True,
                    "events": self._drain_events(),
                    "next": {"status": "waiting"},
                }
            if ack is not None and not ack[0]:
                # refused before delivery: the same decision is still the one to answer
                self.cur_open = True
                nxt = self._decision_locked()
                ev = nxt.pop("events", [])
                return {"delivered": label, "refused": True, "reason": ack[1], "events": ev, "next": nxt}
            ended = self._ended()
            if ended is not None:
                return {"delivered": label, "events": self._drain_events(), "next": ended}
            left = deadline - time.monotonic()
            if self.released() and left > 0 and not self.stopped:
                # LD3-2 (b): released by a newer call of the seat: the answer is on its way, nothing re-opened
                return {"delivered": label, "events": [], "next": {"status": "waiting"}}
            if left <= 0 or self.stopped:
                if not self.stopped and ans["ack"] is None and self.ans is ans:
                    if not ans["served"]:
                        self.notes.append(
                            "your answer is queued: the TTS mod has not picked it up yet (it is sent when it does)"
                        )
                    elif self.posts == posts0:
                        # (live_setup_g1, fault 1; replaces fix round B3's re-open here) handed to a poll reply and
                        # not confirmed yet. A deadline cannot tell a lost reply from a mod that is frozen (a long
                        # capture) or throttled in the background, and re-opening a decision the game had taken made
                        # the agent's second answer stale (#48, #60). A lost reply is found by the mod's next poll
                        # (`got`, _r_poll), which is handed the answer again; here the answer stays out and the next
                        # wait brings its outcome (a refusal after this call re-opens the decision: _late_refusal)
                        self.notes.append(
                            "your answer was handed to the TTS mod; the game has not confirmed it yet (TTS is busy or "
                            "in the background): it is not lost, and the next wait_for_turn brings what it did"
                        )
                return {"delivered": label, "events": [], "next": {"status": "waiting"}}
            self.cv.wait(min(left, 1.0))

    def query(self, op: str, **kw) -> dict:
        self._seen()
        if op == "orders":
            # the console's proactive flag for its own chooser wrap; in the mod a proactive window is a prompt
            return {"ok": True}
        req = ConsoleAdapter.query_request(op, **kw)
        return self._ask(req)

    WARM_REQ = {"op": "view", "active": None, "full": False}

    def _warm_view(self, mid, mser) -> None:
        """Build the decision's view now (E2): kept for the agent's first `view` of this decision."""
        try:
            with self.mirror_lock:
                with self.cv:
                    if self.mirror_id != mid or self.mirror_serial != mser or self.mirror_warm is not None:
                        return
                res, wb, stubs = self.mirror.query(self.WARM_REQ, self.seat)
                with self.cv:
                    if self.mirror_id == mid and self.mirror_serial == mser and not stubs:
                        self.mirror_warm = (mid, mser, res, wb)
        except Exception:
            return

    def _mirror_ask(self, req: dict) -> dict | None:
        """S178 phase I: a query for the decision the mirror holds, answered there (no round trip to TTS); its
        write-back is owed to the mod. None: not the mirror's to answer (the mod answers it)."""
        with self.cv:
            mid, mser = self.mirror_id, self.mirror_serial
            ok = (
                self.mirror_on
                and self.mirror is not None
                and mid is not None
                and self.cur_open
                and self.cur is not None
                and self.cur.get("id") == mid
            )
        if not ok:
            return None
        if req.get("op") not in MIRROR_QUERY_OPS:
            return {"error": "unknown query"}
        try:
            with self.mirror_lock:
                with self.cv:
                    if self.mirror_id != mid or self.mirror_serial != mser:
                        return None  # another decision was loaded meanwhile: the mod answers this one
                    warm = self.mirror_warm
                    if not (warm and warm[0] == mid and warm[1] == mser and req == self.WARM_REQ):
                        # another query changes what a later view reads: the warm one is dropped
                        warm = None
                        self.mirror_warm = None
                if warm:
                    res, wb, stubs = warm[2], warm[3], 0
                    with self.cv:
                        self.stats["mirror_warm_hits"] += 1
                else:
                    res, wb, stubs = self.mirror.query(req, self.seat)
        except Exception:
            res, wb, stubs = None, None, 1
        if stubs:
            # the query needed the live engine: this decision's queries go to the mod from here on
            with self.cv:
                if self.mirror_id == mid:
                    self.mirror_id, self.mirror_serial = None, None
            return None
        with self.cv:
            # owed only while the mirror still holds this decision (checked again under the lock)
            if wb and self.mirror_id == mid and self.mirror_serial == mser:
                with contextlib.suppress(ValueError):
                    # (round 4, M-4) each write-back of a capture is cumulative (everything its builds changed since
                    # the load): only the latest is owed, never a pile
                    w = json.loads(wb)
                    self.wb_out = [x for x in self.wb_out if (x.get("id"), x.get("serial")) != (mid, mser)]
                    self.wb_out.append({"id": mid, "serial": mser, "wb": w})
                self.cv.notify_all()
            self.stats["mirror_queries"] += 1
        try:
            out = json.loads(res)
        except ValueError:
            return {"error": "the query failed"}
        return out if isinstance(out, dict) else {"error": "the query failed"}

    UNAVAILABLE = (
        "this query cannot be answered right now (the game is between decisions, or this decision was built in the "
        "game): ask again at the next decision"
    )

    def _ask(self, req: dict) -> dict:
        got = self._mirror_ask(req)
        if got is not None:
            return got
        with self.cv:
            mirrored = self.mirror_on and self.mirror is not None
            kept = self.mirror_kept
            if (
                mirrored
                and kept is not None
                and kept == (self.link_epoch, self.cur.get("id") if self.cur is not None else None)
                and self.cur_open
                and self.mirror_id != kept[1]
            ):
                # (round 8, M-D) the open decision is shown from the mod's own rows (its re-send had no build here):
                # its queries go to the mod, as with the mirror off (H-B), never "unavailable"
                mirrored = False
            if mirrored:
                # (round 3, group 3 d) with the mirror on, a query is never computed in TTS (one call there would
                # freeze the game for seconds): a fixed sentence, counted
                self.stats["queries_unavailable"] = self.stats.get("queries_unavailable", 0) + 1
        if mirrored:
            return {"error": self.UNAVAILABLE, "unavailable": True}
        deadline = time.monotonic() + self.query_timeout_s
        key = json.dumps(req, sort_keys=True, default=str)
        with self.cv:
            if not self.connected():
                return {"error": "the TTS mod is not connected"}
            # LD3-3: a query still being computed (asked before, past its bound): the same query asked again with no
            # new decision since waits for that result; after a new decision it is stale and asked afresh
            for k, (q, posts, _t0) in list(self.q_pending.items()):
                if posts != self.posts or self.link_epoch != self.q_epoch.get(q):
                    del self.q_pending[k]
                    self.results.pop(q, None)
            hit = self.q_pending.get(key)
            if hit is not None:
                qid, t_asked = hit[0], hit[2]
            else:
                self.qseq += 1
                qid, t_asked = self.qseq, self.clock()
                self.q_pending[key] = (qid, self.posts, t_asked)
                self.q_epoch[qid] = self.link_epoch
                self.outbox.append({"kind": "query", "qid": qid, "req": req})
                self.stats["queries"] += 1
                self.cv.notify_all()
            while qid not in self.results:
                left = deadline - time.monotonic()
                if left <= 0 or self.stopped:
                    if self.stopped:
                        self.q_pending.pop(key, None)
                        return {"error": "the game did not answer the query: the bridge stopped"}
                    return {
                        "error": f"the game is still computing this query ({int(self.clock() - t_asked)} s so far: TTS "
                        "is slow); ask the same again for its result (the game is not asked twice)",
                        "still_computing": True,
                    }
                self.cv.wait(min(left, 1.0))
            if self.q_pending.get(key, (None,))[0] == qid:
                del self.q_pending[key]
            self.q_epoch.pop(qid, None)
            return self.results.pop(qid)

    def view(self, active: str | None = None, full: bool = False) -> dict:
        self._seen()
        if active is not None and not (isinstance(active, str) and SAFE_STR.match(active)):
            raise BadValue("active must be a unit id")
        r = self._ask({"op": "view", "active": active, "full": bool(full)})
        v = r.get("view") if isinstance(r, dict) else None
        if isinstance(v, dict):
            return v
        with self.cv:
            v = dict((self.cur or {}).get("view") or {})
            if v and not self.cur_open:
                # S190 (live11: 'state brief' while waiting showed "ACTIVE M2 ap 0" during the enemy's turn): the view
                # of a decision already answered; which unit was active then is no fact now
                v.pop("active", None)
                # fix round (review m8): the rest is that decision's too (health, positions, counts): the reply says so
                v["as_of_last_decision"] = True
                if isinstance(v.get("units"), list):
                    v["units"] = [
                        dict(u, active=None) if isinstance(u, dict) and u.get("active") else u for u in v["units"]
                    ]
            return v

    def stop(self) -> None:
        with self.cv:
            self.stopped = True
            self.cv.notify_all()
        if self.server is not None:
            self.server.close()


class ModServer:
    """The HTTP server the mod talks to: 127.0.0.1 only, one thread per request (a held poll beside a post)."""

    def __init__(self, adapter: HttpAdapter, port: int = MOD_PORT):
        self.adapter = adapter
        ad = adapter

        class H(BaseHTTPRequestHandler):
            timeout = HANDLER_TIMEOUT_S

            def log_message(self, *a):
                pass

            def _reply(self, code: int, obj: dict):
                data = json.dumps(obj).encode("utf-8")
                self.send_response(code)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(data)))
                self.end_headers()
                self.wfile.write(data)

            def do_GET(self):
                self._reply(405, {"error": "POST only"})

            def do_POST(self):
                try:
                    n = int(self.headers.get("Content-Length") or 0)
                except ValueError:
                    n = -1
                if n < 0 or n > max(MAX_MOD_BODY, MAX_SNAPSHOT_BODY):
                    self._reply(413, {"error": "body too large"})
                    return
                code, obj = ad.handle(self.path, self.headers, self.rfile.read(n))
                self._reply(code, obj)

        self.httpd = ExclusiveHTTPServer(("127.0.0.1", int(port)), H)
        self.port = self.httpd.server_address[1]
        self.thread: threading.Thread | None = None
        adapter.server = self

    def start(self) -> ModServer:
        if self.thread is None:
            self.thread = threading.Thread(target=self.httpd.serve_forever, name="mod-server", daemon=True)
            self.thread.start()
        return self

    def close(self) -> None:
        if self.thread is not None:
            self.httpd.shutdown()
            self.thread = None
        self.httpd.server_close()
