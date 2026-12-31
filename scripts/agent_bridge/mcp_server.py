"""Agent bridge: an MCP server over stdio (hand-written JSON-RPC 2.0, standard library only).

    python scripts/agent_bridge/mcp_server.py

Dual-era (modelcontextprotocol.io, checked 2026-11-19): a legacy client opens with `initialize` (protocol
versions 2025-11-25 / 2025-06-18 / 2025-03-26 / 2024-11-05) and `notifications/initialized`; a modern client
(2026-07-28) sends `server/discover` and carries `io.modelcontextprotocol/protocolVersion` in every request's
`_meta`; an unsupported modern version gets UnsupportedProtocolVersionError (-32022). One message per line on
stdout, nothing else on stdout (logs go to stderr); the server exits when stdin closes.

Tools: start_game, start_mod_game and pair (Blue in a live TTS game), wait_for_turn, act, state, reach, orders, the helpers (threats, odds, combos, husks,
kill_plan), deck, rules, handbook, concede, workshop (S399, the Deck Workshop). Resources: the handbook and the deck
guides. Prompt: `briefing` (how to play a turn).
"""

from __future__ import annotations

import json
import os
import sys
import traceback
from pathlib import Path

HERE = Path(__file__).resolve().parent
sys.path.insert(0, str(HERE))
from session import SEEKERS, WHY_MAX, Session, with_why  # noqa: E402

MODERN = ("2026-07-28",)
LEGACY = ("2025-11-25", "2025-06-18", "2025-03-26", "2024-11-05")
SERVER_INFO = {"name": "malediction-agent-bridge", "title": "Malediction agent bridge", "version": "0.1.0"}
INSTRUCTIONS = (
    "You play one seat of a Malediction game against the player (or the built-in Normal bot in the harness). Read the "
    "handbook once. Then loop: wait_for_turn (it blocks up to 50 s; call it again while it says waiting), decide, "
    'act with a whole activation\'s plan (e.g. ["cast Valorous Command on M2", "move 3.5,-2", "attack E1", '
    '"end"]). act stops early and tells you why when something needs a new choice. At the start, ask the player '
    "once whether they want narration (acknowledging their moves and describing yours, never your hand, bids or "
    "plans); the EVENTS lines give their actions since your last view. A live TTS game starts with start_mod_game. "
    "From round 1 read the deck clock: if your deck runs short first (or both at once "
    "while you are not ahead on mastery), you are the side that must score; the handbook's 'scoreless middle' section "
    "says how to push, and what a waiting position must still do. "
    # S399 (the Deck Workshop)
    "The player may also open the Deck Workshop in TTS (paired the same way, no game): its requests for a deck "
    "analysis and a counter deck arrive through wait_for_turn as WORKSHOP REQUEST; answer with the workshop tool. "
    "After answering, keep calling wait_for_turn: the player may ask for another counter or start a game."
)

TOOLS = [
    {
        "name": "start_game",
        "title": "Start a game (harness)",
        "description": "Start a new headless game: your seat against the bot. For a live TTS game use "
        "start_mod_game instead.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "me": {"type": "string", "enum": ["player1", "player2"]},
                "my_seeker": {"type": "string", "enum": list(SEEKERS)},
                "bot_seeker": {"type": "string", "enum": list(SEEKERS)},
                "seed": {"type": "integer"},
            },
            "additionalProperties": False,
        },
    },
    {
        "name": "start_mod_game",
        "title": "Play Blue in TTS",
        "description": "Play Blue in the player's live TTS game. Returns a 6-digit pairing code: write it in your chat "
        "reply, then call wait_for_turn in the same turn; it waits until the player has typed it.",
        "inputSchema": {"type": "object", "additionalProperties": False},
    },
    {
        "name": "pair",
        "title": "New pairing code",
        "description": "A fresh pairing code for the TTS game (the last one expired, was used, or TTS reloaded).",
        "inputSchema": {"type": "object", "additionalProperties": False},
    },
    {
        "name": "wait_for_turn",
        "title": "Wait for your decision",
        "description": "Block until your seat has a decision (at most timeout_s, 50 at most). Returns the view (the "
        "first one full, later ones only what changed), what happened since, and the options with short codes. "
        "Returns 'waiting' if the opponent is still playing: call again. Play proactively and aggressively: make "
        "something happen every round; hold back only when the risk is really too high or to set up a better attack, "
        "never to wait the opponent out. Low odds are no reason to pass (dice, a new card or an enemy mistake can "
        "turn an attack; waiting turns nothing), and a lead is pressed, not sat on.",
        "inputSchema": {
            "type": "object",
            "properties": {"timeout_s": {"type": "number", "minimum": 1, "maximum": 50}},
            "additionalProperties": False,
        },
    },
    {
        "name": "act",
        "title": "Play a plan",
        "description": "Play an ordered plan for the current activation, or one answer to any other prompt. Steps: "
        "an option code ('3'), 'move X,Z', 'shift X,Z', 'attack E2', 'charge E2', 'cast <card> [on E2 | at X,Z]', "
        "'skill <name> [on] M1', 'place [<card>] near M3', 'end', or {'value': <raw engine answer>} (a granted "
        "action takes the attack / move / charge / shift / skill steps its prompt lists). Runs step by step and stops "
        "early on a refusal (with the reason and the legal options), an unexpected prompt, or a decision the plan "
        "does not cover; in a two-agent game it goes on through the opponent's declined reaction window and stops "
        "when the opponent casts or acts. Returns what happened (rolls, damage, defeats) and the next decision. Play "
        "proactively and aggressively: make something happen every round; hold back only when the risk is really too "
        "high or to set up a better attack, never to wait the opponent out. Low odds are no reason to pass (dice, a "
        "new card or an enemy mistake can turn an attack; waiting turns nothing), and a lead is pressed, not sat on.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "plan": {
                    "type": "array",
                    "items": {"anyOf": [{"type": "string"}, {"type": "object"}]},
                    "description": "the steps, in order",
                }
            },
            "required": ["plan"],
            "additionalProperties": False,
        },
    },
    {
        "name": "state",
        "title": "The board now",
        "description": "Your seat's public view now: detail 'full' (everything; the terrain once a game), 'brief' (what changed), 'terrain' (the terrain list) or 'events' (every line of the last EVENTS block). A 'full' "
        "unchanged since your last one is one line; force true sends it all again.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "detail": {"type": "string", "enum": ["full", "brief", "terrain", "events"]},
                "force": {"type": "boolean"},
            },
            "additionalProperties": False,
        },
    },
    {
        "name": "reach",
        "title": "What a unit can do",
        "description": "For one of your units (default: the active one): each enemy it can attack now, or after a "
        "move (with the spot and the AP it leaves), or why not (engaged, no line of effect, out of range by N, no AP); "
        "which enemies can reach it next activation.",
        "inputSchema": {"type": "object", "properties": {"unit": {"type": "string"}}, "additionalProperties": False},
    },
    {
        "name": "orders",
        "title": "Standing orders",
        "description": "Set your reaction policy (replaces nothing: add lines; 'clear' resets). One order per line: "
        "'absorb never|always|if prevents defeat|if saves N on cost M', 'andravon never|if prevents defeat|if saves N', "
        "'swift <card> vs seeker|carrier|any [M3]' (reaction windows), 'swift <card> if lethal|carrier|seeker|dmg>=N' "
        "(asks you only then, else declines), 'swift <card> when <E5|seeker|carrier|any> "
        "activates [and can attack <M3|seeker|carrier|any>]' (activation-start windows), 'swift <card> at quiet points' "
        "(be asked there; else quiet points are passed), 'reserve N' (echo floor for swifts), 'retaliate always|never [M3]', "
        "'push max|none', 'claim first|second'. Uncovered prompts, game-deciding ones and a decline of a lethal hit "
        "still wake you ('never!' keeps a never order silent).",
        "inputSchema": {"type": "object", "properties": {"text": {"type": "string"}}, "additionalProperties": False},
    },
    {
        "name": "threats",
        "title": "Threats",
        "description": "Per unit, each enemy the reach check says can attack it this round (now / charge / after a "
        "move) with the odds of one attack, and the same for your units against theirs; says what it does not count. "
        "args: optional unit id.",
        "inputSchema": {"type": "object", "properties": {"args": {"type": "string"}}, "additionalProperties": False},
    },
    {
        "name": "odds",
        "title": "Attack odds",
        "description": "args: '<attacker> <target> [with <skill> + <skill>]': hit / graze / crit chances, damage, "
        "this one attack's mean damage and kill chance, retaliation, the mastery at stake; the unit's attack skills "
        "compared.",
        "inputSchema": {"type": "object", "properties": {"args": {"type": "string"}}, "additionalProperties": False},
    },
    {
        "name": "combos",
        "title": "Combos",
        "description": "What the active (or named) unit can add now: castable spells, usable skills, relic and legacy "
        "verbs with text and cost, its best target's odds, and the order to play them. args 'sheet': your Seeker's "
        "sheet again (it is in your first decision reply).",
        "inputSchema": {"type": "object", "properties": {"args": {"type": "string"}}, "additionalProperties": False},
    },
    {
        "name": "husks",
        "title": "Husk race",
        "description": "Per husk: who claims it at the end phase as things stand, who can get there this round and next; where a husk "
        "appears if a relic carrier falls and who is nearest.",
        "inputSchema": {"type": "object", "properties": {"args": {"type": "string"}}, "additionalProperties": False},
    },
    {
        "name": "kill_plan",
        "title": "Kill plan",
        "description": "args: '<enemy unit>': your units that can still attack it this round, best order first, with the "
        "cumulative kill chance, what each needs (a move, a charge, a card) and the enemies that could attack it there.",
        "inputSchema": {"type": "object", "properties": {"args": {"type": "string"}}, "additionalProperties": False},
    },
    {
        "name": "deck",
        "title": "Your deck",
        "description": "Your own remaining deck as a sorted list with counts (the order is never shown); side "
        "'enemy': its standard list's copies still to come, its discard and banish piles, its discard reuse effects.",
        "inputSchema": {
            "type": "object",
            "properties": {"side": {"type": "string", "enum": ["mine", "enemy"]}},
            "additionalProperties": False,
        },
    },
    {
        "name": "rules",
        "title": "Rules lookup",
        "description": "The rules digest: with no topic the section list; a card, skill or relic name returns its "
        "full text; any other word the matching rule sections.",
        "inputSchema": {"type": "object", "properties": {"topic": {"type": "string"}}, "additionalProperties": False},
    },
    {
        "name": "handbook",
        "title": "Playing handbook",
        "description": "The playing briefing and your Seeker's deck guide (read once at the start).",
        "inputSchema": {"type": "object", "properties": {"seeker": {"type": "string"}}, "additionalProperties": False},
    },
    {
        "name": "concede",
        "title": "Concede / stop",
        "description": "End the game now (the harness) and return the session's counters. In a TTS game it only "
        "disconnects (the player can switch Blue to the bot).",
        "inputSchema": {"type": "object", "additionalProperties": False},
    },
    # S399 (the Deck Workshop): the verbs workshop.py's texts name
    {
        "name": "workshop",
        "title": "Deck Workshop",
        "description": "The Deck Workshop (a WORKSHOP REQUEST from wait_for_turn). args: 'guide' (how to do it and the "
        "deck-building knowledge; once per chat), 'request' (the player's deck, the mod's analysis, the candidate "
        "counters), 'pool <seeker>' (a Seeker's card pool), 'cards <name>; <name>' (whole card texts), 'answer "
        "<json>' (or args 'answer' with the JSON object in `answer`): it is checked and says 'accepted' with what the "
        "player now sees, or the problems to fix (three refused answers close the request). Suggestions only, never "
        "orders. Then call wait_for_turn again.",
        "inputSchema": {
            "type": "object",
            "properties": {
                "args": {"type": "string"},
                "answer": {"type": "object", "description": "the answer, when args is 'answer'"},
            },
            "required": ["args"],
            "additionalProperties": False,
        },
    },
]

RESOURCES = [
    {
        "uri": "malediction://handbook",
        "name": "handbook",
        "title": "Playing handbook",
        "mimeType": "text/markdown",
        "file": "HANDBOOK.md",
    },
    {
        "uri": "malediction://decks",
        "name": "decks",
        "title": "Seeker deck guides",
        "mimeType": "text/markdown",
        "file": "DECKS.md",
    },
]

# S183 (battle reports): with the recording switch (`mcp_server.py --record-why`) the act tool takes an optional `why`
# and the handbook gains one sentence asking for it; without the switch the tool list and the handbook are unchanged.
WHY_PROPERTY = {
    "type": "string",
    "maxLength": WHY_MAX,
    "description": "recording runs: your one-line reason for this plan or choice (the recording only; never shown to "
    "the opponent)",
}


# the lookups' descriptions of `threats` and `combos` (the switch on: core.lookups_on, `--lookups`;
# docs/dev/agent_lookups.md); while off the tools are TOOLS as they were
LOOKUP_DESCRIPTIONS = {
    "threats": "Per unit, each enemy the reach check says can attack it this round (now / charge / after a move) "
    "with the odds of one attack, and the same for your units against theirs (args: optional unit id). Added: args "
    "'deck': what the enemy's cards can still do, by effect class (removal without damage, damage without a roll, "
    "forced movement, exhausting a unit, extra attacks and refreshes, cancels a spell, reach after a move, healing, "
    "cards coming back), copies and echo costs; public only. args: one of "
    "your units: first what could punish it this round, then the per-attacker answer.",
    "combos": "No args (or args 'sheet'): a short sheet on how to play your Seeker, when there is one. args: a unit "
    "id: what that unit can add now (castable spells, usable skills, relic and legacy verbs).",
}


# the game plan's and the lessons' tools (docs/dev/agent_game_plan.md): listed only while their switch is on
PLAN_TOOL = {
    "name": "plan",
    "title": "Your game plan",
    # (2026-12-24, the plan rework: docs/dev/agent_game_plan.md) two plans and the round check
    "description": "No args: your setup plan and game plan. 'help': the fields and the rule forms. 'material': both "
    "deck lists with card texts (the enemy's starting list is public), the enemy's cards by effect, the table now "
    "('material mine|enemy|threats|table' for one). 'setup' and then one field per line (bid: max <N>, corner:, r1:; "
    "terrain: and husks: optional) stores your setup plan, at your first decision. 'game' and then one field per line "
    "(win:, targets:, carrier:, echo:, husks:, up to 5 rule: lines, note:) stores your game plan, at your first deploy "
    "decision. The plan never stops a step; a GAME PLAN CHECK shows it again after a big change or two rounds and "
    "waits for no answer. To change it: 'amend <field>: <text>', 'rule <n>: <rule>' or 'rule <n> off', or the same "
    'as the first step of an act: act ["plan amend targets: E2", "1"]. \'skip\' (only '
    "while the game waits for your setup plan at its start) starts the game without one.",
    "inputSchema": {"type": "object", "properties": {"args": {"type": "string"}}, "additionalProperties": False},
}
LESSONS_TOOL = {
    "name": "lessons",
    "title": "Notes from earlier games",
    "description": "No args: the notes measured over earlier games that were shown to you (facts, not orders). args "
    "'more [word]': other notes (with a word: those holding it). 'write <text>' (optional): a short report on what "
    "decided this game, for the offline review, never shown in play. 'help': every form.",
    "inputSchema": {"type": "object", "properties": {"args": {"type": "string"}}, "additionalProperties": False},
}


def tools_for(record_why: bool, switches: dict | None = None) -> list:
    """The tool list as served: TOOLS itself without the switches; with `record_why`, a copy whose act takes `why`;
    with the lookups on, a copy whose threats and combos say what they answer then; with the game plan or the
    lessons on, their tool added. S3: `switches` are the current game's opponent style (Session.style_switches);
    None: the process flags (core.host_switches)."""
    from core import host_switches

    sw = host_switches() if switches is None else switches
    lookups = bool(sw.get("lookups"))
    plan, lessons = bool(sw.get("plan")), bool(sw.get("lessons"))
    # S3 (mstats, as the csd arm's --lookups-seat none): no `threats` / `combos` tool
    no_lookup_cmds = sw.get("sheet") is False
    if not record_why and not lookups and not plan and not lessons and not no_lookup_cmds:
        return TOOLS
    out = []
    for t in TOOLS:
        if no_lookup_cmds and t["name"] in LOOKUP_DESCRIPTIONS:
            continue
        if t["name"] == "act" and record_why:
            t = json.loads(json.dumps(t))
            t["inputSchema"]["properties"]["why"] = dict(WHY_PROPERTY)
        if t["name"] in LOOKUP_DESCRIPTIONS and lookups:
            t = json.loads(json.dumps(t))
            t["description"] = LOOKUP_DESCRIPTIONS[t["name"]]
        out.append(t)
    if plan:
        out.append(dict(PLAN_TOOL))
    if lessons:
        out.append(dict(LESSONS_TOOL))
    return out


def handbook_file_text(text: str, switches: dict | None = None) -> str:
    """HANDBOOK.md as served (a resource, the briefing prompt): with the lookups on, their help appended, and the game
    plan's and the lessons' section while their switch is on (the same as core.handbook_text); with the community mode
    on, its swaps and its block. S3: `switches`, the current game's opponent style (None: the process flags)."""
    from core import (
        LOOKUPS_OFF_DROPS,
        _apply_swaps,
        _drop_live_only,
        community_parts,
        host_switches,
        lookups_help,
        plan_help,
    )

    sw = host_switches() if switches is None else switches
    if sw.get("community"):
        block, swaps = community_parts()
        text = _apply_swaps(text, swaps).rstrip("\n") + "\n\n" + block
    text = _drop_live_only(text, True)  # S292 (H1): the live-only marker lines are never served
    if sw.get("drop_lookups") and not sw.get("lookups"):
        # S3 (mstats, as the csd arm): the passages naming `threats` / `combos` go with the commands (handbook_text)
        text = _apply_swaps(text, LOOKUPS_OFF_DROPS)
    text = text + lookups_help() if sw.get("lookups") else text
    ph = plan_help(bool(sw.get("plan")), bool(sw.get("lessons")))
    return text.rstrip("\n") + "\n" + ph if ph else text


def style_key(switches: dict | None) -> tuple:
    """S3: what of the five switches the agent's tools and handbook follow (None: the process flags)."""
    from core import host_switches

    sw = host_switches() if switches is None else switches
    dk = sw.get("deck")
    return (
        bool(sw.get("plan")),
        bool(sw.get("lessons")),
        bool(sw.get("lookups")),
        sw.get("community") or None,
        dk.get("name") if isinstance(dk, dict) else None,
        # S409: every built counter is named "Built counter": another one is another deck (its cards tell)
        tuple(sorted((dk.get("cards") or {}).items())) if isinstance(dk, dict) and dk.get("counter") else None,
        sw.get("tuned"),
        sw.get("sheet") is not False,
        bool(sw.get("drop_lookups")),
    )


PROMPTS = [
    {
        "name": "briefing",
        "title": "How to play your seat",
        "description": "The turn loop and the handbook, as a starting message.",
    }
]


class Server:
    def __init__(self, out=sys.stdout, record_why: bool = False):
        self.out = out
        self.record_why = bool(record_why)
        self.session = Session(record_why=self.record_why)
        self.tools = tools_for(self.record_why)
        self.legacy_version: str | None = None
        # S3: the switches the agent's tool list and handbook were last told for (style_key)
        self.told_key = style_key(None)

    def send(self, msg: dict) -> None:
        self.out.write(json.dumps(msg, separators=(",", ":")) + "\n")
        self.out.flush()

    def error(self, mid, code: int, message: str, data=None) -> None:
        e = {"code": code, "message": message}
        if data is not None:
            e["data"] = data
        self.send({"jsonrpc": "2.0", "id": mid, "error": e})

    def result(self, mid, res: dict) -> None:
        res = dict(res)
        res.setdefault("resultType", "complete")
        self.send({"jsonrpc": "2.0", "id": mid, "result": res})

    def start_mod_game(self, args: dict) -> str:
        """S-D: the agent's seat (Blue) in a live TTS game, as the CLI's `serve --mod`; the mod's port is fixed."""
        if args:
            raise ValueError("start_mod_game takes no arguments")
        s = self.session
        with s.lock:
            try:
                text = s.start_mod_game()
            except OSError as e:
                raise RuntimeError(
                    f"the TTS link could not listen on 127.0.0.1 ({e}); is another agent bridge running?"
                ) from e
            s._trail("start_mod_game", args, text)
        return text

    def unshown_code(self) -> str | None:
        """Live test 2026-12-07 (Windows): the model called wait_for_turn right after start_mod_game, so the chat
        showed no pairing code and the player could not pair. The first wait_for_turn for a code that has not paired
        yet is answered at once with the code and the instruction to write it in the chat; the next one waits as
        before (a model that wrote the code and then waits in the same turn loses nothing). None = wait normally.
        2026-12-16 (owner): the model no longer ends its turn after the code. It writes the code and waits in the
        same turn, so the player types the code in TTS and never has to come back to the chat to say so."""
        ad = getattr(self.session.core, "adapter", None)
        pairing = getattr(ad, "pairing", None)
        if pairing is None or ad.connected() or not pairing.live():
            return None
        if getattr(self, "_code_bounced", None) == pairing.code:
            return None
        self._code_bounced = pairing.code
        return (
            f"NOT PAIRED YET, and the player may not have been shown the code. PAIRING CODE {pairing.code}: write it "
            "in your chat reply now (the player does not see tool results). They turn the Rules engine on, pick Clash "
            "vs Bot, Hard, and type it in the TTS pairing panel. Then call wait_for_turn again in this same turn: it "
            "waits until the code is typed. Do not ask the player to tell you when they have typed it."
        )

    # ------------------------------------------------------------------ S399: the Deck Workshop
    def _workshop_adapter(self):
        """The TTS link's adapter when it serves the Workshop (an HttpAdapter), else None."""
        ad = getattr(self.session.core, "adapter", None) if self.session.core is not None else None
        return ad if callable(getattr(ad, "workshop_submit", None)) else None

    def workshop_bounce(self, connected_ok: bool = False) -> str | None:
        """A Deck Workshop request the agent has not been told of: the text a wait_for_turn begins with (no game
        connected), or None. With `connected_ok` (a game is connected) the line a reply ends with instead: the news
        never ends a wait of a game, and the game goes first."""
        ad = self._workshop_adapter()
        if ad is None:
            return None
        rid = ad.take_workshop_news(connected_ok=connected_ok)
        if rid is None:
            return None
        if connected_ok and ad.connected():
            return (
                f"NOTICE: WORKSHOP REQUEST {rid} came from the Deck Workshop while a game is connected. The game goes "
                "first: read it (workshop with args 'request') only when no decision of yours is open."
            )
        return (
            f"WORKSHOP REQUEST {rid} (no game is running): the player opened the Deck Workshop and asks for a deck "
            "analysis and a counter deck. Call workshop with args 'guide' once per chat, then 'request', then answer. "
            "After answering, call wait_for_turn again: the player may ask for another counter."
        )

    def workshop(self, args: dict) -> str:
        """The `workshop` tool: guide | request | pool <seeker> | cards <a>; <b> | answer <json> (or `answer`)."""
        import workshop as W

        raw = args.get("args")
        if not isinstance(raw, str):
            raise ValueError("args must be a text: guide, request, pool <seeker>, cards <a>; <b>, answer <json>")
        verb, _, rest = raw.strip().partition(" ")
        verb, rest = verb.lower(), rest.strip()
        ad = self._workshop_adapter()
        if ad is not None and verb in ("guide", "pool", "cards"):
            ad._seen()
        if verb == "guide":
            return W.guide_text()
        if verb == "pool":
            return W.pool_text(rest.lower())
        if verb == "cards":
            return W.cards_text(rest)
        if verb == "request":
            if ad is None:
                return "There is no Workshop request now: the TTS link is not started (start_mod_game pairs it)."
            return W.request_text(ad.workshop_current())
        if verb == "answer":
            answer = args.get("answer") if args.get("answer") is not None else rest
            if answer in ("", None):
                return "send the answer: workshop with args 'answer <json>', or args 'answer' and the object in answer"
            if ad is None:
                return "There is no Workshop request to answer: the TTS link is not started."
            ok, problems, st = ad.workshop_submit(answer)
            return self._workshop_verdict(ok, problems, st)
        return (
            "workshop args: 'guide', 'request', 'pool <seeker>', 'cards <name>; <name>', 'answer <json>' "
            f"(not {raw.strip()[:40]!r})"
        )

    @staticmethod
    def _workshop_verdict(ok: bool, problems: list, st: dict) -> str:
        rid = st.get("req_id")
        if ok:
            ans = st.get("answer") or {}
            seen = []
            a = ans.get("analysis")
            if a:
                seen.append(
                    f"your analysis ({len(a.get('well') or [])} well, {len(a.get('open') or [])} open"
                    + (", a comment" if a.get("comment") else "")
                    + (f", {len(a['swaps'])} swaps" if a.get("swaps") else "")
                    + ")"
                )
            c = ans.get("counter")
            if c:
                seen.append(
                    f"your counter deck {c.get('name')!r} for {c.get('seeker')} ({sum((c.get('cards') or {}).values())}"
                    " cards), built on the candidate it names, with your why-lines"
                    + (
                        f" and {len(c['uses'])} use lines (Hard reads them if the player tests it)"
                        if c.get("uses")
                        else ""
                    )
                )
            return (
                f"accepted: request {rid} is answered. The player now sees "
                + (" and ".join(seen) or "your answer")
                + " in the Deck Workshop (the mod checks the decks again before it uses them). Call wait_for_turn "
                "again: the player may ask for another counter."
            )
        lines = "\n".join(f"- {p}" for p in problems)
        state = st.get("state")
        if state == "refused":
            return (
                f"REFUSED: request {rid} is closed after three refused answers; the player sees the mod's own analysis "
                f"only. The last problems:\n{lines}\nCall wait_for_turn: a new request may come."
            )
        if state == "pending":
            n = st.get("attempts", 0)
            return (
                f"refused (answer {n} of 3 for request {rid}; the player still sees the mod's own analysis). Fix these "
                f"and send workshop answer again:\n{lines}"
            )
        return "not taken:\n" + lines

    def unpaired_status(self, text: str) -> str:
        """A wait that ended with no game yet: the core's status line says "the opponent is playing; call
        wait_for_turn again", which is wrong before the first decision and contradicts the adapter's notice when the
        code has expired. Replaced by a line that fits (2026-12-16)."""
        ad = getattr(self.session.core, "adapter", None)
        if getattr(ad, "pairing", None) is None or ad.connected():
            return text
        generic = "STATUS: waiting (the opponent is playing); call wait_for_turn again (CLI: wait)"
        if generic not in text:
            return text
        if ad.token is not None:
            status = "STATUS: paired, the game has not started; call wait_for_turn again (CLI: wait)"
        elif ad.pairing.live():
            status = "STATUS: waiting for the player to type the pairing code; call wait_for_turn again (CLI: wait)"
        else:
            status = "STATUS: not paired and no live code; do not wait: end your turn and ask the player"
        return text.replace(generic, status)

    def capabilities(self) -> dict:
        # S3: the tool list follows the game's opponent style (notifications/tools/list_changed when it changes)
        return {"tools": {"listChanged": True}, "resources": {}, "prompts": {"listChanged": False}}

    def current_tools(self) -> list:
        """S3: the tool list for the current game's opponent style (the process flags before any /setup). `self.tools`
        stays the list the client was last given (tools/list, style_news)."""
        return tools_for(self.record_why, self.session.style_switches())

    def style_news(self, text: str) -> str:
        """S3: the mod's /setup changed what the agent's tools or handbook follow since it was last told: the client is
        sent notifications/tools/list_changed when the tool list changed, and this reply starts with one NOTICE line
        telling the agent to read the handbook again. Unchanged: `text` as it is."""
        key = style_key(self.session.style_switches())
        if key == self.told_key:
            return text
        self.told_key = key
        before = self.tools
        after = self.tools = self.current_tools()
        old, new = [t["name"] for t in before], [t["name"] for t in after]
        added, gone = [n for n in new if n not in old], [n for n in old if n not in new]
        from core import style_label

        st = self.session.style or {}
        # S409: on the Deck Workshop's built counter the label says so (and where its COUNTER BRIEF is)
        dk = (st.get("switches") or {}).get("deck")
        label = style_label(
            st.get("name"),
            counter=isinstance(dk, dict) and isinstance(dk.get("counter"), dict),
            # S421: Base on a list names that list (never the box deck)
            deck=dk if isinstance(dk, dict) else None,
        )
        what = []
        if added:
            what.append("new tools: " + ", ".join(added))
        if gone:
            what.append("tools gone: " + ", ".join(gone))
        if before != after:
            # (names, or a description: the lookups' threats and combos)
            self.send({"jsonrpc": "2.0", "method": "notifications/tools/list_changed"})
        line = (
            f"NOTICE: the player picked the {label} style for you this game: your handbook changed"
            + (f" ({'; '.join(what)})" if what else "")
            + ". Call handbook again before your next decision."
        )
        return line + "\n" + text

    def handle(self, msg: dict) -> None:
        method, mid = msg.get("method"), msg.get("id")
        params = msg.get("params") or {}
        if method is None:
            return  # a response from the client: none expected
        if mid is None:
            return  # a notification (notifications/initialized, cancelled ...): nothing to do
        meta = params.get("_meta") or {}
        ver = meta.get("io.modelcontextprotocol/protocolVersion")
        if method == "initialize":
            want = params.get("protocolVersion")
            v = want if want in LEGACY else LEGACY[0]
            self.legacy_version = v
            self.send(
                {
                    "jsonrpc": "2.0",
                    "id": mid,
                    "result": {
                        "protocolVersion": v,
                        "capabilities": self.capabilities(),
                        "serverInfo": SERVER_INFO,
                        "instructions": INSTRUCTIONS,
                    },
                }
            )
            return
        if ver is not None and ver not in MODERN:
            self.error(
                mid, -32022, "Unsupported protocol version", {"supported": list(MODERN + LEGACY), "requested": ver}
            )
            return
        if method == "server/discover":
            self.result(
                mid,
                {
                    "supportedVersions": list(MODERN),
                    "capabilities": self.capabilities(),
                    "_meta": {"io.modelcontextprotocol/serverInfo": SERVER_INFO},
                    "instructions": INSTRUCTIONS,
                },
            )
            return
        if method == "ping":
            self.result(mid, {})
            return
        if method == "tools/list":
            self.tools = self.current_tools()
            self.result(mid, {"tools": self.tools})
            return
        if method == "tools/call":
            name, args = params.get("name"), params.get("arguments") or {}
            if name not in {t["name"] for t in self.current_tools()}:
                self.error(mid, -32602, f"Unknown tool: {name}")
                return
            if name == "deck":
                # round 12b: served by core.state's "deck" detail (round 13, ruling 24: "deck enemy")
                name, args = "state", {"detail": "deck enemy" if args.get("side") == "enemy" else "deck"}
            elif name == "state" and "force" in args:
                # round 13: a forced full state is the detail "full!" (session.py passes the detail through)
                args = dict(args)
                args["detail"] = str(args.get("detail") or "full") + ("!" if args.pop("force") is True else "")
            try:
                if name == "start_mod_game":
                    text = self.start_mod_game(args)
                elif name == "pair" and self.session.core is None:
                    text = "no TTS game: call start_mod_game first"
                elif name == "wait_for_turn" and (bounce := self.unshown_code()) is not None:
                    text = bounce
                elif name == "wait_for_turn" and (bounce := self.workshop_bounce()) is not None:
                    # S399: a Workshop request the agent has not been told of: said at once, no wait
                    text = bounce
                elif name == "workshop":
                    text = self.workshop(args)
                else:
                    text = self.session.call("concede" if name == "concede" else name, args)
                    if name == "wait_for_turn":
                        text = self.unpaired_status(text)
                        # S399: a Workshop request that ended this wait (no game) leads the reply; during a game it
                        # ends the reply instead, once
                        if (bounce := self.workshop_bounce()) is not None:
                            text = bounce + "\n\n" + text
                        elif (late := self.workshop_bounce(connected_ok=True)) is not None:
                            text = text + "\n" + late
                text = self.style_news(text)
                self.result(mid, {"content": [{"type": "text", "text": text}], "isError": False})
            except Exception as e:  # a tool execution error the model can read
                traceback.print_exc(file=sys.stderr)
                self.result(mid, {"content": [{"type": "text", "text": f"error: {e}"}], "isError": True})
            return
        if method == "resources/list":
            self.result(mid, {"resources": [{k: v for k, v in r.items() if k != "file"} for r in RESOURCES]})
            return
        if method == "resources/read":
            uri = params.get("uri")
            r = next((x for x in RESOURCES if x["uri"] == uri), None)
            if r is None:
                self.error(mid, -32002, "Resource not found", {"uri": uri})
                return
            text = (HERE / r["file"]).read_text(encoding="utf-8")
            sw = self.session.style_switches()
            if r["file"] == "HANDBOOK.md":
                text = handbook_file_text(text, sw)
            if r["file"] == "DECKS.md":
                # (2026-12-26) the tuned sections of DECKS_TUNED.md in place while their switch is on (the default)
                from core import decks_text

                text = decks_text(
                    None if sw is None else (sw.get("community") or "off"), None if sw is None else sw.get("tuned")
                )
            if self.record_why and r["file"] == "HANDBOOK.md":
                text = with_why(text)
            self.result(mid, {"contents": [{"uri": uri, "mimeType": r["mimeType"], "text": text}]})
            return
        if method == "prompts/list":
            self.result(mid, {"prompts": PROMPTS})
            return
        if method == "prompts/get":
            if params.get("name") != "briefing":
                self.error(mid, -32602, f"Unknown prompt: {params.get('name')}")
                return
            hb = handbook_file_text((HERE / "HANDBOOK.md").read_text(encoding="utf-8"), self.session.style_switches())
            if self.record_why:
                hb = with_why(hb)
            self.result(
                mid,
                {
                    "description": PROMPTS[0]["description"],
                    "messages": [{"role": "user", "content": {"type": "text", "text": INSTRUCTIONS + "\n\n" + hb}}],
                },
            )
            return
        self.error(mid, -32601, f"Method not found: {method}")

    def serve(self, inp=sys.stdin) -> None:
        for line in inp:
            line = line.strip()
            if not line:
                continue
            try:
                msg = json.loads(line)
            except ValueError:
                self.error(None, -32700, "Parse error")
                continue
            if isinstance(msg, list):  # JSON-RPC batches are not part of MCP
                self.error(None, -32600, "Invalid Request: batches are not supported")
                continue
            try:
                self.handle(msg)
            except Exception as e:
                traceback.print_exc(file=sys.stderr)
                if isinstance(msg, dict) and msg.get("id") is not None:
                    self.error(msg.get("id"), -32603, f"Internal error: {e}")
        if self.session.core is not None:
            self.session.core.stop()


def main(argv=None) -> int:
    argv = sys.argv[1:] if argv is None else argv
    sys.stdout.reconfigure(encoding="utf-8", newline="\n")
    sys.stdin.reconfigure(encoding="utf-8")
    if "--strategy" in argv:
        # the per-Seeker layer on (as AGENT_BRIDGE_STRATEGY=1, `cli.py serve --strategy`; off by default since
        # 2026-12-19). `--no-strategy`, the old switch, is accepted and changes nothing.
        os.environ["AGENT_BRIDGE_STRATEGY"] = "1"
    if "--lookups" in argv:
        # the lookups on (as AGENT_BRIDGE_LOOKUPS=1, `cli.py serve --lookups`; off by default)
        os.environ["AGENT_BRIDGE_LOOKUPS"] = "1"
    if "--game-plan" in argv:
        # the game plan on (as AGENT_BRIDGE_GAME_PLAN=1, `cli.py serve --game-plan`; off by default)
        os.environ["AGENT_BRIDGE_GAME_PLAN"] = "1"
    if "--lessons" in argv:
        # the lessons on (as AGENT_BRIDGE_LESSONS=1, `cli.py serve --lessons`; off by default)
        os.environ["AGENT_BRIDGE_LESSONS"] = "1"
    if "--released-guides" in argv:
        # the tuned deck guides off: every Seeker reads its released DECKS.md section (as AGENT_BRIDGE_TUNED_GUIDES=0,
        # `cli.py serve --released-guides`; on by default since 2026-12-26)
        os.environ["AGENT_BRIDGE_TUNED_GUIDES"] = "0"
    for i, x in enumerate(argv):
        # the community advice (as AGENT_BRIDGE_COMMUNITY, `cli.py serve --community general|seeker`; off by default)
        if x == "--community" and i + 1 < len(argv):
            os.environ["AGENT_BRIDGE_COMMUNITY"] = argv[i + 1]
        elif x.startswith("--community="):
            os.environ["AGENT_BRIDGE_COMMUNITY"] = x.split("=", 1)[1]
    for i, x in enumerate(argv):
        # the lessons' local file (as AGENT_BRIDGE_LESSONS_FILE, `cli.py serve --lessons-file PATH`)
        # resolved here, as `serve` does: the server's working folder may change later
        if x == "--lessons-file" and i + 1 < len(argv):
            os.environ["AGENT_BRIDGE_LESSONS_FILE"] = str(Path(argv[i + 1]).resolve())
        elif x.startswith("--lessons-file="):
            os.environ["AGENT_BRIDGE_LESSONS_FILE"] = str(Path(x.split("=", 1)[1]).resolve())
    for i, x in enumerate(argv):
        # the hints' run-time switch (as AGENT_BRIDGE_HINTS_OFF, `cli.py serve --hints-off a,b`)
        if x == "--hints-off" and i + 1 < len(argv):
            os.environ["AGENT_BRIDGE_HINTS_OFF"] = argv[i + 1]
        elif x.startswith("--hints-off="):
            os.environ["AGENT_BRIDGE_HINTS_OFF"] = x.split("=", 1)[1]
    # S183: `--record-why`, the recording switch (battle reports)
    Server(record_why="--record-why" in argv).serve()
    return 0


if __name__ == "__main__":
    sys.exit(main())
