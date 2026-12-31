"""The Deck Workshop's connector side: a Workshop request from the mod becomes text for the chat agent (Claude), the
agent's answer is checked here before the mod sees it, and the operating guide is served from here.

What a caller (the HTTP route and the MCP tool, a later stage) does, and when:

    POST /workshop {req_id, seeker, cards, analysis, candidates[, counter_edits]}
                                                                  -> new_request(body, now)   (ValueError: refuse it)
    the agent asks for the request                                -> request_text(current())
    the agent asks for the guide                                  -> guide_text()
    the agent asks for another Seeker's card pool                 -> pool_text(seeker)
    the agent asks for card texts                                 -> cards_text(names)
    the agent answers                                             -> submit(answer, now) -> (ok, problems, state)
    POST /workshop_result {req_id}                                -> state(req_id)   ("done" carries the mod's reply)
    POST /workshop_cancel {req_id}                                -> cancel(req_id)  (the Workshop closed)

Every function here is pure apart from the one in-memory store (`Store`, a module default `STORE`): no clock (the
caller passes `now`), no network, no file written. The files read (once, cached): data/card_database.json,
data/skill_taxonomy.json, data/card_effect_tags.json (the box decks: each Seeker's Seeker and Legacy cards),
data/seeker_sigils.json, data/seeker_matchups.json, COUNTER_RULES.json, MATCHUPS_COMMUNITY.json, WORKSHOP_GUIDE.md,
DECK_BUILDING.md.

Rules (docs/reference/game_rules.md s2.6 and s18; the same checks as scripts/gen_deck_lists.py check_list, plus the
faction rule that only this module and lua/workshop_build.lua apply):
- a deck holds 30 to 50 cards (an adapted counter: 30 to 40, the Workshop's own bound, plan default 4);
- deck cards only: unit, attachment, channel, swift (never a relic, Seeker, Legacy or terrain card);
- copies per card name by rank: basic 3, elite 2, unique 1;
- a card bearing faction sigils goes in a deck only if the Seeker bears ALL of them (data/seeker_sigils.json: the
  Seekers' sigils, and `_cards` for a card that bears two where the card data records one); a card with no faction
  goes in every deck.

Advice is a suggestion, never an order: nothing here tells the player what to play.
"""

from __future__ import annotations

import difflib
import json
import math
import re
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
CARD_DB_FILE = ROOT / "data" / "card_database.json"
SKILLS_FILE = ROOT / "data" / "skill_taxonomy.json"
BOX_FILE = ROOT / "data" / "card_effect_tags.json"
SIGILS_FILE = ROOT / "data" / "seeker_sigils.json"
MATCHUP_FIGURES_FILE = ROOT / "data" / "seeker_matchups.json"
COUNTER_RULES_FILE = HERE / "COUNTER_RULES.json"
MATCHUP_NOTES_FILE = HERE / "MATCHUPS_COMMUNITY.json"
GUIDE_FILE = HERE / "WORKSHOP_GUIDE.md"
DECK_BUILDING_FILE = HERE / "DECK_BUILDING.md"

# ---------------------------------------------------------------------------------------------------------- limits
DECK_MIN, DECK_MAX = 30, 50
COUNTER_MIN, COUNTER_MAX = 30, 40
COPY_LIMIT = {"basic": 3, "elite": 2, "unique": 1}
DECK_TYPES = ("unit", "attachment", "channel", "swift")
MAX_CHANGED = 10  # copies an adapted counter may differ from its base list (changed_copies)
MAX_REFUSALS = 3  # refused answers before a request is "refused"
TEXT_BUDGET = 24_000  # characters request_text aims to stay under (the player's card texts are never cut)
REPLY_BUDGET = 24 * 1024  # bytes of the mod's reply (answer_for_mod as compact JSON)

LINE_MAX = 90  # one analysis "well" / "open" line, one counter "why" line
LINES_MAX = 2  # "well" and "open" lines each
WHY_MAX = 3  # counter "why" lines
USE_MAX = 140  # S409: one counter "uses" line (when and how to use a card the counter adds)
COMMENT_MAX = 240
SWAPS_MAX = 4

# the request body's bounds (absurd sizes are refused)
REQ_ID_MAX = 64
VM_MAX = 80  # the mod's Lua VM token as kept
NAME_MAX = 80  # a card name or a list name
CARDS_NAMES_MAX = 60  # distinct names in one list
CARDS_TOTAL_MAX = 100  # cards in one list
COPIES_MAX = 50  # copies of one name
CANDIDATES_MAX = 3
SOURCE_MAX = 300
CAND_WHY_MAX = 6  # a candidate's why-lines
CAND_WHY_LEN = 200
ANALYSIS_JSON_MAX = 8000  # the mod's analysis, as compact JSON
# S414: the player's edits of the built counter (counter_edits): at most this many card names a side; what they were
# made on: the agent's earlier counter ("built") or a ready-made list
EDIT_NAMES_MAX = 30
EDIT_KINDS = ("built", "community", "ranked")

# The mod-safe character set for every text the mod will paint (TTS XmlUI rich text): printable ASCII except the
# characters TTS reads as markup or that the mod's font has no use for: < > (rich-text tags), [ ] (TTS colour and
# BBCode tags such as [b] or [ff0000]), { } \ ` | ~ ^ _ @ $. Typographic marks are normalised first (TYPOGRAPHY).
MOD_SAFE = frozenset("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789 .,;:!?'\"-()/+%&=#*")
TYPOGRAPHY = {
    "’": "'",
    "‘": "'",
    "ʼ": "'",
    "′": "'",
    "“": '"',
    "”": '"',
    "–": "-",
    "—": "-",
    "−": "-",
    "…": "...",
    " ": " ",
}

SEEKER_KEYS = (
    "sigrith",
    "auric",
    "thundersteps",
    "ingor",
    "nartak",
    "vorendal",
    "morrida",
    "polinore",
    "londriel",
    "jonru",
    "griza",
    "liena",
)
CANDIDATE_KINDS = ("community", "ranked", "official", "built")
ANSWER_KEYS = {"req", "analysis", "counter"}
ANALYSIS_KEYS = {"well", "open", "comment", "swaps"}
COUNTER_KEYS = {"based_on", "seeker", "cards", "why", "uses"}


# ------------------------------------------------------------------------------------------------------------ data
_CACHE: dict = {}


def _json(path: Path):
    if path not in _CACHE:
        _CACHE[path] = json.loads(path.read_text(encoding="utf-8"))
    return _CACHE[path]


def card_db() -> dict:
    """{name: row} for the supported cards of data/card_database.json (a row marked "unsupported" is left out, as the
    engine's CARD_DB and gen_deck_lists.load_card_db do)."""
    if "db" not in _CACHE:
        rows = _json(CARD_DB_FILE).get("cards") or []
        _CACHE["db"] = {
            r["name"]: r for r in rows if isinstance(r, dict) and r.get("name") and not r.get("unsupported")
        }
    return _CACHE["db"]


def skills() -> dict:
    s = _json(SKILLS_FILE)
    return s if isinstance(s, dict) else {}


def sigils() -> dict:
    """{seeker key: [faction, ...]} from data/seeker_sigils.json."""
    return {k: list(v["sigils"]) for k, v in _json(SIGILS_FILE).items() if not k.startswith("_")}


def card_sigils(name: str) -> list[str]:
    """The faction sigils a card bears: data/seeker_sigils.json `_cards` for a card that bears two (the card data
    records one faction per card), else the card data's faction; [] for a card with none (or an unknown card)."""
    over = _json(SIGILS_FILE).get("_cards") or {}
    if name in over:
        return list(over[name])
    f = (card_db().get(name) or {}).get("faction")
    return [f] if f else []


def matchup_figures() -> dict:
    return {k: v for k, v in _json(MATCHUP_FIGURES_FILE).items() if not k.startswith("_")}


def counter_rules() -> list:
    return list(_json(COUNTER_RULES_FILE).get("rules") or [])


def matchup_notes() -> list:
    m = _json(MATCHUP_NOTES_FILE)
    return m if isinstance(m, list) else []


def seeker_cards(key: str) -> tuple[str | None, str | None]:
    """(the Seeker card, the Legacy card) of a Seeker key, read from its box deck in data/card_effect_tags.json."""
    if "seekers" not in _CACHE:
        out = {}
        db = card_db()
        for k, box in (_json(BOX_FILE).get("decks") or {}).items():
            s = next((n for n in box if (db.get(n) or {}).get("card_type") == "seeker"), None)
            lg = next((n for n in box if (db.get(n) or {}).get("card_type") == "legacy"), None)
            out[k] = (s, lg)
        _CACHE["seekers"] = out
    return _CACHE["seekers"].get(key, (None, None))


def seeker_label(key: str) -> str:
    s, _ = seeker_cards(key)
    return f"{s} ({key})" if s else key


# ----------------------------------------------------------------------------------------------------- card names
def _fold(name: str) -> str:
    """A name's matching key: typographic apostrophes and quotes made straight, spaces collapsed, case folded."""
    s = str(name)
    for a, b in TYPOGRAPHY.items():
        s = s.replace(a, b)
    return re.sub(r"\s+", " ", s).strip().casefold()


def resolve_name(name) -> str | None:
    """The database spelling of a card name given straight or with curly apostrophes, any case; None when unknown."""
    if not isinstance(name, str):
        return None
    db = card_db()
    if name in db:
        return name
    if "folded" not in _CACHE:
        _CACHE["folded"] = {_fold(n): n for n in db}
    return _CACHE["folded"].get(_fold(name))


def _unknown(name: str) -> str:
    near = difflib.get_close_matches(str(name), sorted(card_db()), n=2, cutoff=0.75)
    hint = f" (did you mean {' or '.join(near)}?)" if near else ""
    return f"unknown card {str(name)!r}: no card of that name in the card data{hint}"


def _count_ok(n) -> bool:
    return isinstance(n, int) and not isinstance(n, bool) and n >= 1


def normalise_cards(cards) -> tuple[dict, list]:
    """({database name: copies}, problems) from a {name: copies} the agent wrote: names resolved (straight or curly
    apostrophes, any case), two spellings of one card added up, every unknown name and bad count named."""
    if not isinstance(cards, dict) or not cards:
        return {}, ["cards must be an object of card name to copies, with at least one card"]
    out: dict = {}
    problems = []
    for raw in sorted(cards, key=str):
        n = cards[raw]
        if not _count_ok(n):
            problems.append(f"{raw}: copies must be a whole number of 1 or more, not {n!r}")
            continue
        name = resolve_name(raw)
        if name is None:
            problems.append(_unknown(raw))
            continue
        out[name] = out.get(name, 0) + n
    return dict(sorted(out.items())), problems


# ---------------------------------------------------------------------------------------------------------- legal
def legal(
    seeker: str, cards: dict, min_size: int = DECK_MIN, max_size: int = DECK_MAX, factions: bool = True
) -> list[str]:
    """Every reason `cards` ({database name: copies}) is not a legal deck for the Seeker `seeker` (a key), in plain
    words; [] when it is legal. Names must already be the database spelling (normalise_cards). `factions` False
    leaves the faction rule out (what gen_deck_lists.check_list checks, for the parity test)."""
    problems: list[str] = []
    sig = sigils().get(seeker)
    if sig is None:
        problems.append(f"unknown Seeker {seeker!r}; the Seekers are {', '.join(SEEKER_KEYS)}")
    if not isinstance(cards, dict) or not cards:
        return problems + ["the deck holds no cards"]
    db = card_db()
    total = 0
    who = seeker_label(seeker)
    for name in sorted(cards, key=str):
        n = cards[name]
        if not _count_ok(n):
            problems.append(f"{name}: copies must be a whole number of 1 or more, not {n!r}")
            continue
        total += n
        row = db.get(name)
        if row is None:
            problems.append(_unknown(name))
            continue
        kind = row.get("card_type")
        if kind not in DECK_TYPES:
            problems.append(f"{name} is a {kind} card, not a deck card (decks hold units, items, channels and swifts)")
            continue
        rank = row.get("rank")
        cap = COPY_LIMIT.get(rank)
        if cap is None:
            problems.append(f"{name} has no rank the copy limits know ({rank})")
        elif n > cap:
            problems.append(f"{name}: {n} copies, {'an' if rank == 'elite' else 'a'} {rank} card allows {cap}")
        need = card_sigils(name)
        if factions and sig is not None and need and not set(need) <= set(sig):
            what = need[0] if len(need) == 1 else " and ".join(need) + " (both sigils)"
            problems.append(f"{name} is {what}; {who} bears {' and '.join(sig)}, so it cannot take it")
    if total < min_size or total > max_size:
        problems.append(f"the deck holds {total} cards; it must hold {min_size} to {max_size}")
    return problems


def changed_copies(base: dict, new: dict) -> int:
    """How many copies `new` changes from `base`: ceil(sum over every name of |copies in new - copies in base| / 2).
    One card swapped for another counts 1; one card added or removed counts 1; three copies of one card replaced by
    three of another count 3."""
    names = set(base) | set(new)
    diff = sum(abs(int(new.get(n, 0)) - int(base.get(n, 0))) for n in names)
    return math.ceil(diff / 2)


# ----------------------------------------------------------------------------------------------------- the request
class Request:
    """One Workshop request, validated: req_id (str), seeker (key), cards ({db name: copies}), analysis (dict),
    candidates ([{seeker, kind, name, title, source, cards, why}]), created (caller's time), attempts, refusals
    (reason lists), status ("pending" | "done" | "refused"), answer (the mod's reply when done), answered; vm (the
    mod's Lua VM token, or None) and body_key. S414: counter_edits (the player's edits of the built counter, see
    _edits_field) or None."""

    def __init__(
        self,
        req_id,
        seeker,
        cards,
        unknown,
        analysis,
        candidates,
        created,
        vm=None,
        body_key=None,
        counter_edits=None,
    ):
        self.req_id = req_id
        self.counter_edits = counter_edits
        self.vm = vm  # the mod's Lua VM token when sent: the request is keyed by (vm, req_id)
        self.body_key = body_key  # the body as canonical JSON (a re-post of the same body is the same request)
        self.seeker = seeker
        self.cards = cards
        self.unknown = unknown  # names of the player's list not in the card data, as given
        self.analysis = analysis
        self.candidates = candidates
        self.created = created
        self.attempts = 0
        self.refusals: list[list[str]] = []
        self.status = "pending"
        self.answer: dict | None = None
        self.answered = None


def _text_field(v, what: str, cap: int, required: bool = True) -> str:
    if v is None and not required:
        return ""
    if not isinstance(v, str) or (required and not v.strip()):
        raise ValueError(f"{what} must be a non-empty text")
    if len(v) > cap:
        raise ValueError(f"{what} is {len(v)} characters; at most {cap}")
    return v.strip()


def _body_cards(cards, what: str) -> tuple[dict, list]:
    """({name: copies}, unknown names) from a request body's list: names resolved where the card data knows them (an
    unknown name is kept as given and reported), counts checked, sizes bounded."""
    if not isinstance(cards, dict) or not cards:
        raise ValueError(f"{what} must be an object of card name to copies, with at least one card")
    if len(cards) > CARDS_NAMES_MAX:
        raise ValueError(f"{what} names {len(cards)} different cards; at most {CARDS_NAMES_MAX}")
    out: dict = {}
    unknown = []
    for raw, n in cards.items():
        if not isinstance(raw, str) or not raw.strip() or len(raw) > NAME_MAX:
            raise ValueError(f"{what}: a card name must be a text of 1 to {NAME_MAX} characters")
        if not _count_ok(n) or n > COPIES_MAX:
            raise ValueError(f"{what}: {raw} copies must be a whole number from 1 to {COPIES_MAX}, not {n!r}")
        name = resolve_name(raw)
        if name is None:
            name = raw.strip()
            unknown.append(name)
        out[name] = out.get(name, 0) + n
    total = sum(out.values())
    if total > CARDS_TOTAL_MAX:
        raise ValueError(f"{what} holds {total} cards; at most {CARDS_TOTAL_MAX}")
    return dict(sorted(out.items())), sorted(unknown)


def _edit_cards(cards, what: str) -> tuple[dict, list]:
    """S414: ({name: copies}, unknown names) of one side of the player's counter edits: as _body_cards (names resolved
    where the card data knows them, an unknown one kept as given and reported, counts checked), but it may be empty
    (an empty Lua table arrives as []) and holds at most EDIT_NAMES_MAX names."""
    if cards is None or cards == [] or cards == {}:
        return {}, []
    if not isinstance(cards, dict):
        raise ValueError(f"{what} must be an object of card name to copies")
    if len(cards) > EDIT_NAMES_MAX:
        raise ValueError(f"{what} names {len(cards)} different cards; at most {EDIT_NAMES_MAX}")
    out: dict = {}
    unknown = []
    for raw, n in cards.items():
        if not isinstance(raw, str) or not raw.strip() or len(raw) > NAME_MAX:
            raise ValueError(f"{what}: a card name must be a text of 1 to {NAME_MAX} characters")
        if not _count_ok(n) or n > COPIES_MAX:
            raise ValueError(f"{what}: {raw} copies must be a whole number from 1 to {COPIES_MAX}, not {n!r}")
        name = resolve_name(raw)
        if name is None:
            name = raw.strip()
            unknown.append(name)
        out[name] = out.get(name, 0) + n
    return dict(sorted(out.items())), sorted(unknown)


def _edits_field(v) -> dict | None:
    """S414: the player's edits of the built counter as the request carries them, or None (none sent, or nothing on
    either side): {seeker (key), from_kind ("built": the agent's earlier counter | "community" | "ranked": a ready-made
    list), from_name (that list's title, may be ""), added {name: copies}, removed {name: copies}, unknown [names]}.
    ValueError for a body the mod would never send."""
    if v is None or v == [] or v == {}:
        return None
    if not isinstance(v, dict):
        raise ValueError("counter_edits must be an object")
    seeker = _seeker_field(v.get("seeker"), "counter_edits seeker")
    kind = v.get("from_kind")
    if kind not in EDIT_KINDS:
        raise ValueError(f"counter_edits from_kind must be one of {', '.join(EDIT_KINDS)}, not {kind!r}")
    name = _text_field(v.get("from_name"), "counter_edits from_name", NAME_MAX, required=False)
    added, ua = _edit_cards(v.get("added"), "counter_edits added")
    removed, ur = _edit_cards(v.get("removed"), "counter_edits removed")
    if not added and not removed:
        return None
    return {
        "seeker": seeker,
        "from_kind": kind,
        "from_name": name,
        "added": added,
        "removed": removed,
        "unknown": sorted(set(ua) | set(ur)),
    }


def _seeker_field(v, what: str) -> str:
    if not isinstance(v, str) or v not in SEEKER_KEYS:
        raise ValueError(f"{what}: unknown Seeker {v!r}; the Seekers are {', '.join(SEEKER_KEYS)}")
    return v


def parse_request(body, now=None) -> Request:
    """A Request from the mod's JSON body (a dict, or its JSON text); ValueError with a plain message when the body
    is not one. Fields other than the named ones are ignored (the Lua side may add a score)."""
    if isinstance(body, str | bytes):
        try:
            body = json.loads(body)
        except ValueError as e:
            raise ValueError(f"the request is not JSON: {e}") from None
    if not isinstance(body, dict):
        raise ValueError("the request must be a JSON object")
    rid = body.get("req_id")
    if isinstance(rid, int) and not isinstance(rid, bool):
        rid = str(rid)
    if not isinstance(rid, str) or not re.fullmatch(r"[A-Za-z0-9_.:-]{1,%d}" % REQ_ID_MAX, rid):
        raise ValueError(f"req_id must be 1 to {REQ_ID_MAX} letters, digits or _ . : -")
    vm = body.get("vm")
    vm = vm[:VM_MAX] if isinstance(vm, str) and vm else None
    body_key = json.dumps(body, sort_keys=True, separators=(",", ":"), default=str)
    seeker = _seeker_field(body.get("seeker"), "seeker")
    cards, unknown = _body_cards(body.get("cards"), "cards")
    analysis = body.get("analysis")
    if analysis is None or analysis == []:  # an empty Lua table encodes as []
        analysis = {}
    if not isinstance(analysis, dict):
        raise ValueError("analysis must be an object")
    if len(json.dumps(analysis, separators=(",", ":"), sort_keys=True, default=str)) > ANALYSIS_JSON_MAX:
        raise ValueError(f"analysis is longer than {ANALYSIS_JSON_MAX} characters as JSON")
    raw_c = body.get("candidates")
    if raw_c is None:
        raw_c = []
    if not isinstance(raw_c, list) or len(raw_c) > CANDIDATES_MAX:
        raise ValueError(f"candidates must be a list of at most {CANDIDATES_MAX}")
    cands = []
    for i, c in enumerate(raw_c, 1):
        what = f"candidate {i}"
        if not isinstance(c, dict):
            raise ValueError(f"{what} must be an object")
        cs = _seeker_field(c.get("seeker"), what)
        if cs == seeker:
            raise ValueError(f"{what}: a counter is never the player's own Seeker ({seeker})")
        kind = c.get("kind")
        if kind not in CANDIDATE_KINDS:
            raise ValueError(f"{what}: kind must be one of {', '.join(CANDIDATE_KINDS)}, not {kind!r}")
        name = _text_field(c.get("name"), f"{what} name", NAME_MAX)
        title = _text_field(c.get("title"), f"{what} title", NAME_MAX, required=False) or name
        source = _text_field(c.get("source"), f"{what} source", SOURCE_MAX, required=False)
        ccards, cunknown = _body_cards(c.get("cards"), f"{what} cards")
        why = c.get("why")
        if why is None:
            why = []
        if isinstance(why, str):
            why = [why]
        if not isinstance(why, list) or len(why) > CAND_WHY_MAX or not all(isinstance(w, str) for w in why):
            raise ValueError(f"{what} why must be a list of at most {CAND_WHY_MAX} texts")
        why = [w.strip()[:CAND_WHY_LEN] for w in why if w.strip()]
        cands.append(
            {
                "seeker": cs,
                "kind": kind,
                "name": name,
                "title": title,
                "source": source,
                "cards": ccards,
                "unknown": cunknown,
                "why": why,
            }
        )
    edits = _edits_field(body.get("counter_edits"))
    return Request(rid, seeker, cards, unknown, analysis, cands, now, vm=vm, body_key=body_key, counter_edits=edits)


# ------------------------------------------------------------------------------------------------------- the store
# (fix round) what the agent is told when no request is open: never sent, or the Workshop closed (/workshop_cancel,
# a game's /hello)
NO_REQUEST_TEXT = "There is no open Workshop request now: none was sent, or the player closed the Deck Workshop."
NO_REQUEST_ANSWER = "there is no open Workshop request to answer: none was sent, or the player closed the Deck Workshop"


class Store:
    """The one current Workshop request (in memory; a newer request replaces the older one)."""

    def __init__(self):
        self.current: Request | None = None

    def new_request(self, body, now=None) -> Request:
        """The mod's request becomes the current one. The same request posted again (the same vm, id and body: the mod
        retries after a stalled callback) keeps the current one, its answer included, and is returned as is."""
        req = parse_request(body, now)
        cur = self.current
        if cur is not None and cur.req_id == req.req_id and cur.vm == req.vm and cur.body_key == req.body_key:
            return cur
        self.current = req
        return req

    def _holds(self, req_id, vm=None) -> bool:
        """Is (vm, req_id) the current request? A vm is compared only where both the request and the caller name one."""
        rid = str(req_id) if isinstance(req_id, int | str) and not isinstance(req_id, bool) else None
        req = self.current
        if req is None or rid != req.req_id:
            return False
        return not (isinstance(vm, str) and vm and req.vm is not None and vm[:VM_MAX] != req.vm)

    def cancel(self, req_id, vm=None) -> bool:
        """The Workshop closed: the request (vm, req_id) is dropped when it is the current one. True when dropped."""
        if not self._holds(req_id, vm):
            return False
        self.current = None
        return True

    def state(self, req_id, vm=None) -> dict:
        """{state: "pending" | "done" | "refused" | "unknown", req_id, ...}: "done" carries `answer` (answer_for_mod)
        and `answered`; "refused" carries `why` (the reasons of each refused answer); "pending" carries `attempts`
        and the last refusal's `why` when there was one; "unknown" a request this store does not hold (never sent,
        replaced by a newer one, cancelled, or another Lua VM's: `vm` given and the request's own differs)."""
        rid = str(req_id) if isinstance(req_id, int | str) and not isinstance(req_id, bool) else None
        req = self.current
        if not self._holds(req_id, vm):
            return {"state": "unknown", "req_id": rid, "why": "no such Workshop request (a newer one replaces it)"}
        out = {"state": req.status, "req_id": req.req_id, "created": req.created, "attempts": req.attempts}
        if req.status == "done":
            out["answer"] = req.answer
            out["answered"] = req.answered
        elif req.status == "refused":
            out["why"] = [p for r in req.refusals for p in r]
        elif req.refusals:
            out["why"] = list(req.refusals[-1])
        return out

    def submit(self, answer, now=None) -> tuple[bool, list, dict]:
        """Check the agent's answer against the current request: (ok, problems, state). A refused answer counts; the
        MAX_REFUSALS-th refusal makes the request "refused". A request that is done or refused takes no answer."""
        req = self.current
        if req is None:
            return False, [NO_REQUEST_ANSWER], {"state": "unknown", "req_id": None}
        if req.status != "pending":
            why = "it is answered already" if req.status == "done" else "it was refused three times"
            return False, [f"request {req.req_id} takes no more answers: {why}"], self.state(req.req_id)
        ok, problems, norm = validate(answer, req)
        if not ok and problems and problems[0].startswith(STALE_PREFIX):
            # an answer to another request does not count against this one
            return False, problems, self.state(req.req_id)
        req.attempts += 1
        reply = None
        if ok:
            # the reply is built first: one it cannot build is a refused answer, never "done" without an answer
            try:
                reply = answer_for_mod(norm)
            except ValueError as e:
                ok, problems = False, [str(e)]
        if ok:
            req.status = "done"
            req.answer = reply
            req.answered = now
        else:
            req.refusals.append(problems)
            if len(req.refusals) >= MAX_REFUSALS:
                req.status = "refused"
        return ok, problems, self.state(req.req_id)


STORE = Store()


def new_request(body, now=None) -> Request:
    """The mod's request becomes the current one (STORE); ValueError with a plain message when the body is bad."""
    return STORE.new_request(body, now)


def current() -> Request | None:
    return STORE.current


def state(req_id, vm=None) -> dict:
    return STORE.state(req_id, vm)


def cancel(req_id, vm=None) -> bool:
    return STORE.cancel(req_id, vm)


def submit(answer, now=None) -> tuple[bool, list, dict]:
    return STORE.submit(answer, now)


# ---------------------------------------------------------------------------------------------- deck measurements
def _card_tags(name: str) -> list:
    import mine_lessons as ML  # noqa: PLC0415 (late: a large module, needed only for tag measures)

    key = ("tags", name)
    if key not in _CACHE:
        db, sk = card_db(), skills()
        _CACHE[key] = sorted(
            set(ML.deck_effect_tags([name], db, sk))
            | set(ML.deck_effect_tags([name], db, sk, getattr(ML, "COMMUNITY_EFFECT_TAGS", {})))
        )
    return _CACHE[key]


def _classes(name: str) -> set:
    import threats as T  # noqa: PLC0415

    return set(T.card_classes(name))


def _deck_tags(cards: dict, seeker: str) -> set:
    import threats as T  # noqa: PLC0415

    return set(T.deck_tags(cards, [x for x in seeker_cards(seeker) if x]))


def measure(sel: dict, cards: dict, seeker: str) -> int:
    """A COUNTER_RULES selector's measure of a list: copies carrying the class / tag / type; 1 or 0 for the deck tags
    swarm and ranged_units (threats.deck_tags)."""
    db = card_db()
    if "type" in sel:
        return sum(n for c, n in cards.items() if (db.get(c) or {}).get("card_type") == sel["type"])
    if "class" in sel:
        return sum(n for c, n in cards.items() if c in db and sel["class"] in _classes(c))
    tag = sel.get("tag")
    if tag in ("swarm", "ranged_units"):
        return 1 if tag in _deck_tags(cards, seeker) else 0
    return sum(n for c, n in cards.items() if c in db and tag in _card_tags(c))


def _meets(sel: dict, v: int) -> bool:
    return ("min" not in sel or v >= sel["min"]) and ("max" not in sel or v <= sel["max"])


def profile(cards: dict) -> dict:
    """Card counts of a list: total, per type, per rank, per cost bucket (1-2, 3, 4-6, 7+; X costs count as 0), unit
    count and mean unit cost."""
    db = card_db()
    out = {"total": 0, "types": {t: 0 for t in DECK_TYPES}, "ranks": {r: 0 for r in COPY_LIMIT}}
    out["cost"] = {"0-2": 0, "3": 0, "4-6": 0, "7+": 0}
    unit_cost = []
    for c, n in cards.items():
        row = db.get(c) or {}
        out["total"] += n
        t = row.get("card_type")
        if t in out["types"]:
            out["types"][t] += n
        if row.get("rank") in out["ranks"]:
            out["ranks"][row["rank"]] += n
        cost = row.get("echo_cost") if isinstance(row.get("echo_cost"), int) else 0
        b = "0-2" if cost <= 2 else "3" if cost == 3 else "4-6" if cost <= 6 else "7+"
        out["cost"][b] += n
        if t == "unit":
            unit_cost += [cost] * n
    out["unit_avg_cost"] = round(sum(unit_cost) / len(unit_cost), 1) if unit_cost else 0
    return out


def _profile_line(cards: dict, seeker: str) -> str:
    p = profile(cards)
    t, r, c = p["types"], p["ranks"], p["cost"]
    tags = ", ".join(sorted(_deck_tags(cards, seeker))) or "none"
    return (
        f"{p['total']} cards: {t['unit']} units, {t['channel']} channels, {t['swift']} swifts, {t['attachment']} items;"
        f" basic {r['basic']}, elite {r['elite']}, unique {r['unique']}; cost 0-2 {c['0-2']}, 3 {c['3']}, 4-6"
        f" {c['4-6']}, 7+ {c['7+']}; mean unit cost {p['unit_avg_cost']}; deck tags: {tags}"
    )


# ------------------------------------------------------------------------------------------------- request text
def _card_line(name: str, n: int | None = None, whole: bool = False) -> str:
    import game_plan  # noqa: PLC0415 (late: the plan module is large)

    return game_plan.card_line(name, n, whole=whole)


CUT = 220  # game_plan.CARD_TEXT_CAP: a candidate card's line in the request


def _compact(cards: dict) -> str:
    return "; ".join(f"{n} {c}" for c, n in sorted(cards.items()))


def _short_line(name: str) -> str:
    row = card_db().get(name) or {}
    cost = row.get("echo_cost")
    return f"{name} ({cost if cost is not None else '?'}, {row.get('rank') or '?'} {row.get('card_type') or '?'})"


def pool_text(seeker: str) -> str:
    """Every deck card the Seeker can take (deck types; no faction, or a faction it bears), one line each with cost,
    rank and type, grouped by faction, sorted by name."""
    if seeker not in sigils():
        return f"unknown Seeker {seeker!r}; the Seekers are {', '.join(SEEKER_KEYS)}"
    sig = sigils()[seeker]
    groups: dict = {f: [] for f in sig}
    groups["No faction"] = []
    for name, row in sorted(card_db().items()):
        if row.get("card_type") not in DECK_TYPES:
            continue
        need = card_sigils(name)
        if not need:
            groups["No faction"].append(name)
        elif set(need) <= set(sig):
            groups[row.get("faction") if row.get("faction") in need else need[0]].append(name)
    n = sum(len(v) for v in groups.values())
    out = [f"CARD POOL of {seeker_label(seeker)}: {n} cards (name (cost, rank type)); the sigils: {', '.join(sig)}"]
    for f, names in groups.items():
        out.append(f"{f} ({len(names)}): " + "; ".join(_short_line(x) for x in names))
    return "\n".join(out)


CARDS_TEXT_MAX = 40


def cards_text(names) -> str:
    """The printed text of up to CARDS_TEXT_MAX cards, one whole line each; an unknown name is said so."""
    if isinstance(names, str):
        names = [x.strip() for x in names.split(";") if x.strip()]
    if not isinstance(names, list) or not names:
        return "name the cards: a list, or one text with the names separated by ;"
    out = []
    for raw in names[:CARDS_TEXT_MAX]:
        nm = resolve_name(raw) if isinstance(raw, str) else None
        out.append(_card_line(nm, whole=True) if nm else _unknown(raw))
    if len(names) > CARDS_TEXT_MAX:
        out.append(f"({len(names) - CARDS_TEXT_MAX} more names left out: at most {CARDS_TEXT_MAX} a call)")
    return "\n".join(out)


def _analysis_lines(a: dict) -> list[str]:
    """The mod's analysis as lines (the contract's fields first, in order; any other field as compact JSON)."""
    if not a:
        return ["(the mod sent no analysis)"]
    out = []
    order = ("total", "types", "ranks", "curve", "unit_avg_cost", "tags", "classes", "notes")
    for k in order:
        if k not in a:
            continue
        v = a[k]
        if k == "classes" and isinstance(v, dict):
            parts = []
            for cl in sorted(v):
                e = v[cl]
                if isinstance(e, dict):
                    cs = e.get("cards")
                    cs = ", ".join(str(x) for x in cs) if isinstance(cs, list) else ""
                    parts.append(f"{cl} {e.get('copies', '?')}" + (f" ({cs})" if cs else ""))
                else:
                    parts.append(f"{cl} {e}")
            out.append("classes (copies carrying each effect class): " + "; ".join(parts))
        elif k == "notes" and isinstance(v, dict):
            for side in ("well", "open"):
                for line in v.get(side) or []:
                    out.append(f"note ({side}): {line}")
        else:
            out.append(f"{k}: {json.dumps(v, separators=(', ', ': '), sort_keys=True, default=str)}")
    for k in sorted(set(a) - set(order)):
        out.append(f"{k}: {json.dumps(a[k], separators=(', ', ': '), sort_keys=True, default=str)}")
    return out


def _figure(own: str, vs: str) -> str | None:
    e = matchup_figures().get(own, {}).get(vs)
    if not e:
        return None
    g = e.get("games") or 0
    rate = e.get("rate_pct")
    rate = rate if rate is not None else (round(100 * e.get("wins", 0) / g) if g else 0)
    hint = "" if g >= 15 else ", a small sample: a hint only"
    return f"{own} against {vs}: {rate}% over {g} games{hint} (Malediction Stats, read {e.get('read', '?')})"


def _notes(own: str, enemy: str, enemy_list: dict, own_list: dict | None) -> list[str]:
    import threats as T  # noqa: PLC0415

    text, _ids = T.matchup_trailer(
        own,
        enemy,
        enemy_list,
        matchup_notes(),
        own_list=own_list,
        enemy_extra=[x for x in seeker_cards(enemy) if x],
        own_extra=[x for x in seeker_cards(own) if x],
    )
    if not text:
        return []
    return [ln for ln in text.split("\n")[1:] if ln.strip()]


def _rules_lines(req: Request) -> list[str]:
    """The counter rules whose `when` the player's list meets, each with every candidate's measure for `counter`. The
    rule texts speak to the player (COUNTER_RULES.json _about): "your" is the player's list, "its" the candidate
    counter deck; {mine} is filled with the player's count and {its} is written N (each candidate's count follows)."""
    out = []
    for r in counter_rules():
        mine = measure(r["when"], req.cards, req.seeker)
        if not _meets(r["when"], mine):
            continue
        marks = []
        for i, c in enumerate(req.candidates, 1):
            its = measure(r["counter"], c["cards"], c["seeker"])
            marks.append(f"candidate {i} {'meets it' if _meets(r['counter'], its) else 'not'} ({its})")
        text = r["text"].replace("{mine}", str(mine)).replace("{its}", "N")
        out.append(f"- {r['id']} (weight {r['weight']}): {text}" + (f" [{'; '.join(marks)}]" if marks else ""))
    return out


def _edits_lines(req: Request) -> list[str]:
    """S414: the player's edits of the counter the Workshop showed, for the agent building the next one (it decides
    whether to keep them); [] when the request carries none."""
    e = req.counter_edits
    if not e:
        return []
    if e["from_kind"] == "built":
        base = "your earlier counter" + (f' (built from "{e["from_name"]}")' if e["from_name"] else "")
    else:
        kind = "Malediction Stats" if e["from_kind"] == "community" else "top-ranked"
        base = f"the {kind} list" + (f' "{e["from_name"]}"' if e["from_name"] else "")
    out = [
        "",
        f"THE PLAYER EDITED THE COUNTER SHOWN ({seeker_label(e['seeker'])}, edited from {base}):",
        "  Added by the player: " + (_compact(e["added"]) if e["added"] else "nothing"),
        "  Removed by the player: " + (_compact(e["removed"]) if e["removed"] else "nothing"),
    ]
    if e["unknown"]:
        out.append("  Not in the card data: " + ", ".join(e["unknown"]))
    out.append(
        "  If you adapt a counter: keep these edits where they fit your plan, drop them where they weaken it, and say"
        " which in `why` (guide section 4)."
    )
    return out


ANSWER_FORMAT = """ANSWER FORMAT (one JSON object; the guide has a worked example; `workshop answer <json>`):
{"req": "<this request's id>",
 "analysis": {"well": ["<= 2 lines, each <= 90 characters"], "open": ["<= 2 lines"], "comment": "<= 240 characters",
              "swaps": [{"out": ["<card in the player's list>", n], "in": ["<card>", n]}]  (<= 4; the result must be a
              legal deck for the player's Seeker)},
 "counter": {"based_on": <candidate number 1-3, or its name>, "seeker": "<that candidate's Seeker key>",
             "cards": {"<card>": n, ...}  (30 to 40 cards, legal for that Seeker, at most 10 copies changed from the
             candidate's list), "why": ["<= 3 lines, each <= 90 characters"],
             "uses": {"<card>": "<= 140 characters"}  (one line for EVERY card the counter adds, i.e. holds more
             copies of than the candidate's list, and for no other card: when and how to use it against this
             player's deck, written as a suggestion for the agent who PLAYS the counter (Hard reads these lines in
             the test game, beside the card's text): the opponent in the third person ("their"), consistent with the
             card's text and naming its real condition (targets, range, terrain, timing))}}
Either part may be left out. Text: plain ASCII letters, digits, spaces and . , ; : ! ? ' " - ( ) / + % & = # *"""


def _sections(req: Request, pool: bool, texts: bool) -> list[str]:
    lab = seeker_label(req.seeker)
    s, lg = seeker_cards(req.seeker)
    out = [
        f"DECK WORKSHOP REQUEST {req.req_id}",
        "TASK (suggestions for the player, never orders; facts only from this text, the guide and the card data):",
        "1. Analyse the player's deck below: up to 2 things it does well, up to 2 open points, one comment.",
        "2. Optionally suggest up to 4 swaps in the player's list that close an open point (the result must be legal).",
        "3. Optionally adapt ONE candidate counter deck to this player's list: keep its core and combos, change flex",
        f"   slots aimed at the open points, at most {MAX_CHANGED} copies changed, {COUNTER_MIN} to {COUNTER_MAX} cards;",
        "   for each card you add, one `uses` line on when and how to use it against this deck (Hard reads them when",
        "   it plays the counter in the test game, and is reminded of a card's line when the card comes into its hand).",
        '   Write each `uses` line for that agent: the opponent as "they" / "their", consistent with the card\'s text',
        "   below, naming its real condition (its targets, range, terrain piece or husk, timing).",
        "4. Use exact card names. Never invent a card or a rule. Answer in the format at the end.",
        "",
        f"THE PLAYER'S DECK: {lab}, Legacy {lg or '?'}; {sum(req.cards.values())} cards, sorted by name, whole texts:",
    ]
    for nm in (s, lg):
        if nm:
            out.append("  " + _card_line(nm, whole=True))
    for c in sorted(req.cards, key=str.lower):
        out.append("  " + (_card_line(c, req.cards[c], whole=True) if c in card_db() else f"{req.cards[c]}x {c}"))
    if req.unknown:
        out.append("  Not in the card data (an imported name?): " + ", ".join(req.unknown))
    out.append("  Counts: " + _profile_line({c: n for c, n in req.cards.items() if c in card_db()}, req.seeker))
    probs = legal(req.seeker, req.cards)
    out.append("  Legality: " + ("legal." if not probs else "NOT legal as sent: " + "; ".join(probs)))
    out += ["", "THE MOD'S OWN ANALYSIS (computed in the game from the same list):"]
    out += ["  " + x for x in _analysis_lines(req.analysis)]
    out += ["", f"CANDIDATE COUNTER DECKS ({len(req.candidates)}, best first by the mod's score):"]
    if not req.candidates:
        out.append("  none sent: give the analysis only (leave `counter` out).")
    for i, c in enumerate(req.candidates, 1):
        cs, clg = seeker_cards(c["seeker"])
        out.append(
            f"Candidate {i}: {seeker_label(c['seeker'])}, Legacy {clg or '?'}; {c['kind']} list {c['name']!r}"
            + (f" (\"{c['title']}\")" if c["title"] != c["name"] else "")
        )
        if c["source"]:
            out.append(f"  Source: {c['source']}")
        for w in c["why"]:
            out.append(f"  Why: {w}")
        out.append("  Counts: " + _profile_line({k: n for k, n in c["cards"].items() if k in card_db()}, c["seeker"]))
        if i == 1 and texts:
            out.append(
                f"  List, sorted by name (texts cut at {CUT} characters; `workshop cards <name>` gives one whole):"
            )
            out += ["    " + _card_line(k, c["cards"][k]) for k in sorted(c["cards"], key=str.lower) if k in card_db()]
            rest = {k: n for k, n in c["cards"].items() if k not in card_db()}
            if rest:
                out.append("    Not in the card data: " + _compact(rest))
        else:
            out.append("  List: " + _compact(c["cards"]))
        probs = legal(c["seeker"], c["cards"])
        if probs:
            out.append("  Legality: NOT legal as sent: " + "; ".join(probs))
        fig = [x for x in (_figure(c["seeker"], req.seeker), _figure(req.seeker, c["seeker"])) if x]
        out.append("  Recorded Seeker results: " + ("; ".join(fig) if fig else "none in the data for this pairing"))
        notes = _notes(c["seeker"], req.seeker, req.cards, c["cards"])
        if notes:
            out.append(f"  Community notes for {c['seeker']} against {req.seeker}:")
            out += ["    " + n for n in notes]
        notes = _notes(req.seeker, c["seeker"], c["cards"], req.cards)
        if notes:
            out.append(f"  Community notes for {req.seeker} against {c['seeker']}:")
            out += ["    " + n for n in notes]
    out += _edits_lines(req)
    rules = _rules_lines(req)
    out += [
        "",
        'COUNTER RULES THE PLAYER\'S LIST MEETS (from COUNTER_RULES.json; each text is written for the player: "your"'
        " = the PLAYER'S list, \"its\" = the CANDIDATE counter deck; N = the candidate's count, given per candidate):",
    ]
    out += rules or ["  none of the rules matches this list"]
    if req.candidates:
        top = req.candidates[0]["seeker"]
        out.append("")
        if pool:
            out.append(pool_text(top))
        else:
            out.append(f"CARD POOL of {seeker_label(top)}: left out to keep this text short.")
        others = sorted({c["seeker"] for c in req.candidates[1:]} - {top})
        out.append(
            "For another Seeker's pool ask `workshop pool <seeker>`"
            + (f" ({', '.join(others)} are the other candidates)" if others else "")
            + "; for card texts `workshop cards <name>; <name>`."
        )
    out += ["", ANSWER_FORMAT]
    return out


def request_text(req: Request) -> str:
    """What the agent reads for a request. Deterministic (same request, same text). Kept under TEXT_BUDGET: when the
    whole text is longer, the top candidate's card pool is left out (the agent can ask for it); the player's card
    texts are never cut. When the whole text is longer, the top candidate's card texts go first (its list stays, by
    name), then its card pool (the agent can ask for both)."""
    if req is None:
        return NO_REQUEST_TEXT
    for pool, texts in ((True, True), (True, False), (False, False)):
        text = "\n".join(_sections(req, pool=pool, texts=texts))
        if len(text) <= TEXT_BUDGET:
            break
    return text


# ------------------------------------------------------------------------------------------------------ validation
STALE_PREFIX = "this answer is for request"


def _safe_text(v, what: str, cap: int, problems: list) -> str | None:
    if not isinstance(v, str):
        problems.append(f"{what} must be a text")
        return None
    s = v
    for a, b in TYPOGRAPHY.items():
        s = s.replace(a, b)
    s = re.sub(r"\s+", " ", s).strip()
    if not s:
        problems.append(f"{what} is empty")
        return None
    bad = sorted({ch for ch in s if ch not in MOD_SAFE})
    if bad:
        shown = " ".join(repr(ch) for ch in bad)
        problems.append(f"{what} holds characters the mod cannot show: {shown}; use plain letters and punctuation")
    if len(s) > cap:
        problems.append(f"{what} is {len(s)} characters; at most {cap}")
    return s


def _lines(v, what: str, most: int, cap: int, problems: list) -> list:
    if v is None:
        return []
    if isinstance(v, str):
        v = [v]
    if not isinstance(v, list):
        problems.append(f"{what} must be a list of texts")
        return []
    if len(v) > most:
        problems.append(f"{what} has {len(v)} lines; at most {most}")
    out = []
    for i, x in enumerate(v[:most], 1):
        s = _safe_text(x, f"{what} line {i}", cap, problems)
        if s is not None:
            out.append(s)
    return out


def _pair(v, what: str, problems: list):
    """[card, n] (or {card, n}) -> (database name, n) or None."""
    if isinstance(v, dict):
        v = [v.get("card"), v.get("n")]
    if not isinstance(v, list | tuple) or len(v) != 2:
        problems.append(f"{what} must be [card name, copies]")
        return None
    name, n = v
    if not _count_ok(n):
        problems.append(f"{what}: copies must be a whole number of 1 or more, not {n!r}")
        return None
    real = resolve_name(name)
    if real is None:
        problems.append(f"{what}: " + _unknown(name))
        return None
    return real, n


def _check_analysis(a, req: Request, problems: list) -> dict | None:
    if not isinstance(a, dict):
        problems.append("analysis must be an object")
        return None
    extra = sorted(set(a) - ANALYSIS_KEYS)
    if extra:
        problems.append(f"analysis has unknown fields {', '.join(extra)}; the fields are well, open, comment, swaps")
    out = {
        "well": _lines(a.get("well"), "analysis well", LINES_MAX, LINE_MAX, problems),
        "open": _lines(a.get("open"), "analysis open", LINES_MAX, LINE_MAX, problems),
        "comment": "",
        "swaps": [],
    }
    if a.get("comment") is not None:
        out["comment"] = _safe_text(a.get("comment"), "analysis comment", COMMENT_MAX, problems) or ""
    swaps = a.get("swaps")
    if swaps is None:
        swaps = []
    if not isinstance(swaps, list):
        problems.append("analysis swaps must be a list")
        swaps = []
    if len(swaps) > SWAPS_MAX:
        problems.append(f"analysis swaps has {len(swaps)} swaps; at most {SWAPS_MAX}")
    deck = dict(req.cards)
    swap_ok = True
    for i, s in enumerate(swaps[:SWAPS_MAX], 1):
        what = f"swap {i}"
        if not isinstance(s, dict) or set(s) != {"out", "in"}:
            problems.append(f"{what} must be an object with exactly out and in")
            swap_ok = False
            continue
        o = _pair(s["out"], f"{what} out", problems)
        n = _pair(s["in"], f"{what} in", problems)
        if o is None or n is None:
            swap_ok = False
            continue
        if o[0] == n[0]:
            problems.append(f"{what} takes out and puts in the same card ({o[0]})")
            swap_ok = False
            continue
        have = deck.get(o[0], 0)
        if have < o[1]:
            problems.append(
                f"{what} takes out {o[1]} {o[0]}, but the player's list holds {have}"
                + (" after the swaps before it" if have != req.cards.get(o[0], 0) else "")
            )
            swap_ok = False
            continue
        deck[o[0]] = have - o[1]
        if not deck[o[0]]:
            del deck[o[0]]
        deck[n[0]] = deck.get(n[0], 0) + n[1]
        out["swaps"].append({"out": [o[0], o[1]], "in": [n[0], n[1]]})
    if swap_ok and out["swaps"]:
        for p in legal(req.seeker, deck):
            problems.append(f"after the swaps the player's deck is not legal: {p}")
    out["deck"] = dict(sorted(deck.items())) if out["swaps"] else None
    if not (out["well"] or out["open"] or out["comment"] or out["swaps"]):
        problems.append("analysis is empty: write at least one line, a comment or a swap, or leave analysis out")
    return out


def _candidate_of(based_on, req: Request, problems: list):
    n = len(req.candidates)
    if not n:
        problems.append("this request has no candidate counter decks: leave counter out")
        return None
    if isinstance(based_on, int) and not isinstance(based_on, bool):
        if 1 <= based_on <= n:
            return based_on
        problems.append(f"based_on {based_on}: the candidates are numbered 1 to {n}")
        return None
    if isinstance(based_on, str) and based_on.strip():
        f = _fold(based_on)
        for i, c in enumerate(req.candidates, 1):
            if f in (_fold(c["name"]), _fold(c["title"])):
                return i
        if f.isdigit():
            return _candidate_of(int(f), req, problems)
        names = ", ".join(f"{i} {c['name']!r}" for i, c in enumerate(req.candidates, 1))
        problems.append(f"based_on {based_on!r} names no candidate; the candidates are {names}")
        return None
    problems.append("based_on must be the candidate's number (1 to 3) or its name")
    return None


def _check_counter(c, req: Request, problems: list) -> dict | None:
    if not isinstance(c, dict):
        problems.append("counter must be an object")
        return None
    extra = sorted(set(c) - COUNTER_KEYS)
    if extra:
        problems.append(
            f"counter has unknown fields {', '.join(extra)}; the fields are based_on, seeker, cards, why, uses"
        )
    idx = _candidate_of(c.get("based_on"), req, problems)
    base = req.candidates[idx - 1] if idx else None
    seeker = c.get("seeker")
    if not isinstance(seeker, str) or seeker not in SEEKER_KEYS:
        problems.append(f"counter seeker: unknown Seeker {seeker!r}; the Seekers are {', '.join(SEEKER_KEYS)}")
        seeker = None
    elif seeker == req.seeker:
        problems.append(f"counter seeker {seeker} is the player's own Seeker; a counter is another Seeker")
    elif base and seeker != base["seeker"]:
        problems.append(f"counter seeker {seeker} differs from candidate {idx}'s Seeker {base['seeker']}")
    cards, cprobs = normalise_cards(c.get("cards"))
    problems += ["counter: " + p for p in cprobs]
    why = _lines(c.get("why"), "counter why", WHY_MAX, LINE_MAX, problems)
    lprobs = legal(seeker, cards, COUNTER_MIN, COUNTER_MAX) if seeker and cards and not cprobs else []
    problems += ["counter: " + p for p in lprobs]
    if base and cards and not cprobs:
        n = changed_copies(base["cards"], cards)
        if n > MAX_CHANGED:
            problems.append(
                f"counter changes {n} copies from candidate {idx}'s list; at most {MAX_CHANGED}"
                " (count: half the sum of every card's copy difference, rounded up)"
            )
    # (the uses are held to the cards added once the list itself is legal: its own problems come first)
    whole = bool(seeker and cards and not cprobs and not lprobs)
    uses = _check_uses(c.get("uses"), base["cards"] if base else None, cards if whole else None, problems)
    return {
        "based_on": idx,
        "name": base["name"] if base else None,
        "kind": base["kind"] if base else None,
        "seeker": seeker,
        "cards": cards,
        "why": why,
        "uses": uses,
        "changed": changed_copies(base["cards"], cards) if base and cards else None,
    }


def added_cards(base: dict, new: dict) -> dict:
    """S409: the cards `new` ADDS to `base`: {card: copies added} for every card it holds more copies of."""
    return {n: k - int(base.get(n, 0)) for n, k in sorted(new.items()) if int(k) > int(base.get(n, 0))}


def _check_uses(v, base: dict | None, cards: dict | None, problems: list) -> dict:
    """S409 (owner, 2026-12-29: the counter's changes must be used in the game): the counter's `uses`, {card: line}
    (database names, safe text of at most USE_MAX characters). Every card the counter adds to its base list needs one
    line; a line for a card it does not add is refused too (the line would remind Hard of a card the building agent
    did not choose for this deck). A counter that adds nothing needs none. Held to the cards added only once the base
    is known and the list is legal (`cards` None otherwise: its own problems are said first)."""
    if v is None or v == []:
        v = {}
    if not isinstance(v, dict):
        problems.append('counter uses must be an object of card name to one line: {"<card>": "<line>"}')
        return {}
    out: dict = {}
    for raw, line in v.items():
        real = resolve_name(raw) if isinstance(raw, str) else None
        if real is None:
            problems.append("counter uses: " + _unknown(raw if isinstance(raw, str) else repr(raw)))
            continue
        s = _safe_text(line, f"counter uses line for {real}", USE_MAX, problems)
        if s is not None:
            out[real] = s
    if base is None or cards is None:
        return out
    added = added_cards(base, cards)
    missing = [n for n in added if n not in out]
    if missing:
        problems.append(
            "counter uses: write one line (when and how to use it against this player's deck) for every card the "
            "counter adds; missing for " + ", ".join(missing)
        )
    extra = sorted(n for n in out if n not in added)
    if extra:
        problems.append(
            "counter uses names cards the counter does not add to the candidate's list: "
            + ", ".join(extra)
            + " (a use line goes only with a card whose copies are higher than in the candidate's list)"
        )
    return dict(sorted(out.items()))


def validate(answer, req: Request) -> tuple[bool, list, dict | None]:
    """(ok, problems, normalised) for the agent's answer to `req`. `answer`: a dict or its JSON text. Every problem
    is a plain sentence the agent can act on; normalised (None unless ok) holds the database spellings, the texts
    with typographic marks made plain, based_on as the candidate's number, and the swapped player deck."""
    problems: list[str] = []
    if req is None:
        return False, ["there is no Workshop request to answer"], None
    if isinstance(answer, str | bytes):
        try:
            answer = json.loads(answer)
        except ValueError as e:
            return False, [f"the answer is not JSON: {e}"], None
    if not isinstance(answer, dict):
        return False, ["the answer must be a JSON object with req and analysis and/or counter"], None
    rid = answer.get("req")
    if isinstance(rid, int) and not isinstance(rid, bool):
        rid = str(rid)
    if rid != req.req_id:
        return False, [f"{STALE_PREFIX} {rid!r}, but the current request is {req.req_id!r}: answer that one"], None
    extra = sorted(set(answer) - ANSWER_KEYS)
    if extra:
        problems.append(f"the answer has unknown fields {', '.join(extra)}; the fields are req, analysis, counter")
    if answer.get("analysis") is None and answer.get("counter") is None:
        problems.append("the answer holds neither analysis nor counter")
    norm = {"req": req.req_id, "analysis": None, "counter": None}
    if answer.get("analysis") is not None:
        norm["analysis"] = _check_analysis(answer["analysis"], req, problems)
    if answer.get("counter") is not None:
        norm["counter"] = _check_counter(answer["counter"], req, problems)
    if problems:
        return False, problems, None
    return True, [], norm


# ---------------------------------------------------------------------------------------------- the mod's reply
def answer_for_mod(norm: dict) -> dict:
    """The compact reply the mod receives for a valid answer (validate's normalised form):
    {req_id, analysis: {well: [..], open: [..], comment, swaps: [{out_card, out_n, in_card, in_n}]} or absent,
     counter: {seeker, based_on, name, kind, cards: {name: n}, why: [..], uses: {card: line}} or absent}. Compact JSON
    <= REPLY_BUDGET. S409: `name` and `kind` are the base candidate's list (the connector's name for it), `uses` the
    building agent's line for each card the counter adds ({} when it adds none)."""
    out: dict = {"req_id": norm["req"]}
    a = norm.get("analysis")
    if a:
        out["analysis"] = {
            "well": list(a["well"]),
            "open": list(a["open"]),
            "comment": a["comment"],
            "swaps": [
                {"out_card": s["out"][0], "out_n": s["out"][1], "in_card": s["in"][0], "in_n": s["in"][1]}
                for s in a["swaps"]
            ],
        }
    c = norm.get("counter")
    if c:
        out["counter"] = {
            "seeker": c["seeker"],
            "based_on": c["based_on"],
            "name": c["name"],
            "kind": c["kind"],
            "cards": dict(sorted(c["cards"].items())),
            "why": list(c["why"]),
            "uses": dict(c.get("uses") or {}),
        }
    size = len(json.dumps(out, separators=(",", ":")).encode("utf-8"))
    if size > REPLY_BUDGET:
        raise ValueError(f"the reply is {size} bytes; at most {REPLY_BUDGET}")
    return out


# --------------------------------------------------------------------------------------------------------- guide
def guide_text() -> str:
    """WORKSHOP_GUIDE.md (how to do the task) followed by DECK_BUILDING.md (the deck-building knowledge)."""
    return (
        GUIDE_FILE.read_text(encoding="utf-8").rstrip() + "\n\n---\n\n" + DECK_BUILDING_FILE.read_text(encoding="utf-8")
    )
