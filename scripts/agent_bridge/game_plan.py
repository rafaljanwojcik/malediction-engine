"""The agent's own game plan and its lessons from earlier games (docs/dev/agent_game_plan.md).

Two switches, both OFF by default, so a game with them off is what it was:
- the game plan: AGENT_BRIDGE_GAME_PLAN=1 (`cli.py serve --game-plan`, `mcp_server.py --game-plan`). Since
  2026-12-24 two plans: a SETUP PLAN at the seat's first decision (`plan setup`: corner:, r1:, terrain:, husks:,
  bid:) and a GAME PLAN at its first deploy decision of R1 (`plan game`: win:, targets:, carrier:, echo:, husks:,
  rule: lines, note:), every field checked for things of this game; changed with `plan amend <field>: <text>`, `plan
  rule <n>: <rule>`; the rule lines are parsed by plan_rules.py and checked by core as a step is sent. S296
  (2026-12-25, the owner): nothing of the plan stops, delays or refuses a game action: a broken rule is one reminder
  line, the plan is shown again only on a big change or after two rounds (PlanBook.reshow), `plan keep` is a no-op
  (an older connector's three-part plan, carried, is kept as PlanBook.legacy);
- the lessons: AGENT_BRIDGE_LESSONS=1 (`serve --lessons`). S298 (2026-12-25): the notes come from a store mined offline
  (`serve --notes-file PATH`, notes_view.py), picked by code and shown when the agent plans; the live `lessons write`
  is a game report, never shown. The older shared lessons file (`--lessons-file`, the functions below: add_lesson,
  render_lessons, consolidate_lessons, import_lessons) is no longer read or written by a game; `lessons-import` and
  `mine_lessons.py import-old` read it offline.

This module holds what does not need the game: the plans, their fields' checks, the plan book (versions, amends,
the round check's block), the material's text and the lessons file. core.py wires it to the replies and the record.
"""

from __future__ import annotations

import contextlib
import datetime
import hashlib
import json
import os
import random
import re
import threading
import time
import uuid
from pathlib import Path

HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
CARD_DB_FILE = ROOT / "data" / "card_database.json"
SKILLS_FILE = ROOT / "data" / "skill_taxonomy.json"
LESSONS_FILE = ROOT / "scripts" / "cache" / "agent_lessons.json"

PARTS = ("plan", "combos", "threats")
PART_HEADS = {"plan": "PLAN", "combos": "COMBOS", "threats": "THREATS"}
LESSON_CAP = 600  # characters one `lessons write` takes
LESSONS_SHOWN_CAP = 2500  # characters the whole `lessons` reply holds (older entries left out; the file keeps them)
CARD_TEXT_CAP = 220  # one deck card's line in `plan material` (its whole text: `rules <card>`; Seekers, Legacies whole)
LOCK_WAIT_S = 20.0  # how long a lessons read or write waits for another writer's lock
LOCK_STALE_S = 60.0  # a lock file older than this is a crashed writer's: taken over

START_PREFIX = "GAME PLAN: "
# (2026-12-23) the planning step (docs/dev/agent_game_plan.md "When the agent plans"): with the game plan on, a TTS
# game opens with one decision of the agent's seat of this type, before anyone's first prompt; the table waits while
# the agent plans. It ends when the setup plan is stored (the connector tells the table), or on `plan skip`.
STEP_TYPE = "agent_plan"


STEP_NONE = (
    "plan skip: no planning step is open now (there is one only at the start of a TTS game, before anyone's first "
    "prompt)."
)
LESSONS_PREFIX = "LESSONS: "
START_LESSONS = LESSONS_PREFIX + "`lessons` lists notes from earlier games of this matchup."
# S298: the live `lessons write` is a game report for the offline review, never shown to a playing agent
LESSONS_END_LINE = (
    LESSONS_PREFIX + "optional: `lessons write <text>` stores a short report on what decided this game, for the "
    "offline review (never shown to a playing agent)."
)
# the lines the switches add to a view reply (tests strip them to compare with the switch off)
ADDED_PREFIXES = (START_PREFIX, LESSONS_PREFIX, "GAME PLAN CHECK", "LESSONS (", "ENEMY THREATS")
# single-word card names that are also ordinary words: refused only away from the start of a sentence, where a
# capital letter could be the sentence's own
COMMON_WORDS = {
    "Barter",
    "Unmake",
    "Retribution",
    "Diehard",
    "Shatter",
    "Telekinesis",
    "Duplicate",
    "Reversion",
    "Salvage",
    "Convoke",
    "Lobotomy",
    "Expropriate",
    "Disembody",
}
# a seed number ("seed 3", "seeds 1-10", "_s5" as in a game folder name "b4p_s5"; never "seed:" and prose) and a
# unit code (M3, E12: M or E and 1 to 20, a whole word; not when a proper name follows, as in "the M1 Garand")
SEED_RX = re.compile(r"\bseeds?\s+\d+\b|\b[a-z0-9]+_s\d+\b", re.I)
UNIT_CODE_RX = re.compile(r"(?<![\w'-])[ME](?:1\d|20|[1-9])(?![\w'-])(?:\s+([A-Z][a-z]\w*))?")


def lessons_path() -> Path:
    """The lessons file: AGENT_BRIDGE_LESSONS_FILE (`--lessons-file PATH`), else scripts/cache/agent_lessons.json
    (scripts/cache/ is untracked: this data stays local)."""
    p = os.environ.get("AGENT_BRIDGE_LESSONS_FILE")
    return Path(p) if p else LESSONS_FILE


# ---------------------------------------------------------------------------------------------- the card data
_DB: dict | None = None
_SKILLS: dict | None = None
_NAME_RX: re.Pattern | None = None
_SKILL_RX: re.Pattern | None = None


def _norm(text: str) -> str:
    """A curly apostrophe reads as a straight one (the same length: positions in the text stay). Curly double quotes
    need nothing: any mark before a common word makes it a sentence start (card_names_in)."""
    return str(text or "").replace("’", "'").replace("‘", "'")


def db() -> dict:
    """{card name: card} from data/card_database.json ({} when it cannot be read)."""
    global _DB, _SKILLS
    if _DB is None:
        try:
            cards = json.loads(CARD_DB_FILE.read_text(encoding="utf-8")).get("cards") or []
        except (OSError, ValueError, AttributeError):
            cards = []
        _DB = {str(c["name"]): c for c in cards if isinstance(c, dict) and c.get("name")}
        try:
            sk = json.loads(SKILLS_FILE.read_text(encoding="utf-8"))
        except (OSError, ValueError):
            sk = {}
        _SKILLS = sk if isinstance(sk, dict) else {}
    return _DB


def _bounded(names) -> re.Pattern:
    alts = "|".join(re.escape(_norm(n)) for n in sorted(names, key=len, reverse=True))
    return re.compile(rf"(?<![\w'-])(?:{alts})(?![\w'-])")


def card_names_in(text: str) -> list[str]:
    """The card names of data/card_database.json that `text` holds, exactly (case and spelling as printed; a curly
    apostrophe reads as a straight one), longest first so a name inside a longer one is not counted again. Skill names
    are taken out first (Divine Retribution is a skill, not the card Retribution), and a single-word name that is also
    an ordinary word (COMMON_WORDS) counts only right after a word (a letter, then spaces): after the start of the text
    or a line, a digit, a mark of any kind (".", ")", "#1", ">", a dash, a quote, a comma) it may be the word's own
    capital, and is not counted (a false refusal is worse than a miss)."""
    global _NAME_RX, _SKILL_RX
    cards = db()
    if not cards:
        return []
    if _NAME_RX is None:
        _NAME_RX = _bounded(cards)
        skills = [s for s in (_SKILLS or {}) if s not in cards]
        _SKILL_RX = _bounded(skills) if skills else None
    t = _norm(text)
    if _SKILL_RX is not None:
        t = _SKILL_RX.sub(lambda m: " " * len(m.group(0)), t)
    out = []
    by_norm = {_norm(n): n for n in cards}
    for m in _NAME_RX.finditer(t):
        name = by_norm.get(m.group(0), m.group(0))
        if name in COMMON_WORDS:
            before = t[: m.start()]
            word = before.rstrip(" \t")
            if not word or len(word) == len(before) or not word[-1].isalpha():
                continue
        out.append(name)
    return list(dict.fromkeys(out))


def shared_cards() -> set:
    """The cards no deck list holds and every game may name: relics, terrain, and every Seeker and Legacy (a plan may
    compare with other Seekers) (data/card_database.json types)."""
    return {n for n, c in db().items() if c.get("card_type") in ("relic", "terrain", "seeker", "legacy")}


def foreign_cards(text: str, allowed: set | None) -> list[str]:
    """The cards `text` names that are in neither deck list (`allowed`: both lists, both Seekers and Legacies, the
    relics and terrain). None when a list is unknown (an imported deck): nothing can be proved, nothing is refused."""
    if allowed is None:
        return []
    ok = set(allowed) | shared_cards()
    # S292 (H3, 011_p2 "triggers Retribution" = Divine Retribution, 123_p2 "via Salvage" = Salvage the Flesh): a
    # single-word card that is also an ordinary word, written as the short name of a skill either seat holds (the first
    # or last word of that skill's name), is that skill
    short = held_skill_words(set(allowed))
    return [n for n in card_names_in(text) if n not in ok and not (n in COMMON_WORDS and n in short)]


def held_skill_words(cards: set) -> set:
    """S292 (H3): the first and last words of every skill of several words the given cards print (data/card_database.json
    skills): the short names a skill goes by ("Retribution" for Divine Retribution)."""
    out: set = set()
    for n in cards:
        for s in (db().get(n) or {}).get("skills") or []:
            w = str(s.get("name") if isinstance(s, dict) else s).split()
            if len(w) > 1:
                out |= {w[0], w[-1]}
    return out


def allowed_cards(own: dict | None, enemy: dict | None, extra=()) -> set | None:
    """Every card either seat's list holds, plus `extra` (the two Seekers and Legacies); None when a list is unknown."""
    if not own or not enemy:
        return None
    return set(own) | set(enemy) | {str(x) for x in extra if x}


# the whole lessons text: `lessons help` (the handbook has the short form, help_text). S298: the notes are mined
# offline from earlier games' records (both seats) and picked by code for this game; nothing is written live
LESSONS_HELP = (
    "\n## Notes from earlier games\n"
    "- When you plan, the reply shows a few notes measured over earlier games of both seats (facts to weigh, not "
    "orders), picked for your Seeker, the enemy's and the effects in the two decks. Most notes come at the decision "
    "they concern (the setup bid, terrain, deployment, an activation, a swift window, a relic claim), at most two at "
    "a decision and each at most twice a game, some only while a board condition holds.\n"
    "- `lessons` shows the notes again; `lessons more [word]` lists other notes (with a word: those that hold it).\n"
    "- Optional, after the game: `lessons write <text>` stores a short report for the offline review (never shown "
    "to a playing agent). A relic a note names comes from the shared relic deck: either side may claim it.\n"
)
# fix round (review lifecycle #4: Jonru's live handbook with the lookups, the plan and the lessons on was 29,226
# characters, over the 29,000 cap): the handbook's sections are short; `plan help` and `lessons help` have it all
PLAN_HELP_SHORT = (
    "\n## Your game plan\n"
    "- `plan setup` at your first decision, `plan game` at your first R1 deploy decision. The plan never stops a "
    "step: a broken rule adds one reminder line. A GAME PLAN CHECK shows it again after a big change; "
    "`plan amend <field>: <text>` if you wish. `plan help`: all.\n"
)
LESSONS_HELP_SHORT = (
    "\n## Notes from earlier games\n"
    "- Notes come when you plan and at their decisions; `lessons more [word]` lists others. Relics come from the shared relic "
    "deck. Optional after the game: `lessons write <text>` (a report, never shown). `lessons help`: all.\n"
)


def help_text(plan: bool, lessons: bool) -> str:
    """The handbook's sections while a switch is on (nothing while both are off): "## Your game plan" and "## Lessons
    from earlier games", each short (the full forms: `plan help`, plan_help_full; `lessons help`, LESSONS_HELP). Starts
    with one blank line: core.handbook_text joins it to a handbook whose trailing newlines it strips."""
    out = ""
    if plan:
        out += PLAN_HELP_SHORT
    if lessons:
        out += LESSONS_HELP_SHORT
    return out


def plan_help_full() -> str:
    """`plan help`: every form of both plans, the fields' anchors and caps, the rule forms, the round check and the
    setup bid's facts."""
    rules = " | ".join(RULE_FORMS)
    return "\n".join(
        [
            "PLAN HELP",
            "SETUP PLAN, at your first decision (the board is empty, your hand too; the mulligan comes after "
            "placement). One command, one field a line:",
            "  plan setup",
            "  terrain: <where the tall pieces go> (optional)",
            "  husks: <where the husks go> (optional; the corner is not yours yet: plan husks for either corner)",
            "  bid: <optional: what the corner or initiative is worth to you; the card is picked at the bid, from "
            "your hand then>",
            "  corner: <if you win the bid: zone, initiative or either; why>",
            "  r1: <what your first units do in round 1>",
            f"  Up to {SETUP_CAP} characters, {SETUP_FIELD_CAP} a field.",
            "THE SETUP BID: each seat bids a card from its hand; the winner picks the corner or round-1 initiative and "
            "the other seat gets the other; every bid card is banished (no echo is spent).",
            "GAME PLAN, at your first deploy decision of R1 (terrain, husks, corner and your hand are known):",
            "  plan game",
            "  win: <how you win: a husk, a card, a unit, a number or a round> (required)",
            "  targets: <1 to 3 enemy units or cards: E-codes or names of the enemy list>",
            "  carrier: <1 or 2 of your units or cards that carry relics, or none>",
            "  echo: keep <N> for <a card of yours, or counter>",
            "  husks: <the husk ids you take or deny: husk_2 ...>",
            "  rule: <one rule a line, up to 5; forms below>",
            "  note: <anything else, optional>",
            f"  Caps: win {FIELD_CAPS['win']}, targets {FIELD_CAPS['targets']}, carrier {FIELD_CAPS['carrier']}, "
            f"echo {FIELD_CAPS['echo']}, husks {FIELD_CAPS['husks']}, note {FIELD_CAPS['note']}, rule "
            f"{FIELD_CAPS['rule']} each; {GAME_CAP:,} in all without the rules.",
            "  Refused: a field with no anchor of its kind; a field with more than one sentence that names nothing of "
            "this game (a husk, a card, a unit, a round, a number); a field copied from the handbook, your deck "
            "guide or your sheet; a unit code that names no unit.",
            f"RULE FORMS (who: M<n>, a card of yours, Seeker, carrier(s), all): {rules}",
            "  A rule never stops a step. A step that breaks one is sent, and the reply has one reminder line (once "
            "a rule a round).",
            "GAME PLAN CHECK: the plan is shown again when your mastery lead drops by 10 or more, your Seeker or a "
            "relic carrier is defeated, or the deck clock's verdict flips. Nothing waits for "
            'an answer. To change the plan: "plan amend <field>: <text>", "plan rule <n>: <rule>" or "plan rule <n> '
            f'off", as the plan command or first in an act. At most {AMENDS_PER_ROUND} changes a round. A refused '
            "plan step never stops the act's game steps.",
            "`plan` shows both plans; `plan material [mine|enemy|threats|table]` the deck lists and the table.",
        ]
    )


# ---------------------------------------------------------------------------------------------- the two plans
# (2026-12-24, docs/dev/agent_game_plan.md "Two plans") A SETUP PLAN at the seat's first decision (empty board, empty
# hand) and a GAME PLAN at its first deploy decision of R1; from R2 a round check at the first decision of each round.
# Every field must name things of this game; the rule lines are parsed by plan_rules.py (package R) and checked by
# core before each step is sent.
SETUP_FIELDS = ("terrain", "husks", "bid", "corner", "r1")
# S313 (why6: the plan is written before the hand exists; a number fixed then capped every bid of 24 plan seats):
# the bid is optional free text, no rule is made from it
SETUP_REQUIRED = ("corner", "r1")
SETUP_CAP = 600
SETUP_FIELD_CAP = 160
GAME_FIELDS = ("win", "targets", "carrier", "echo", "husks", "rule", "note")
GAME_REQUIRED = ("win",)
GAME_DECISIONS = ("deploy_order", "deploy_select")  # the seat's first of these in R1 asks for the game plan
FIELD_CAPS = {"win": 200, "targets": 160, "carrier": 80, "echo": 100, "husks": 160, "rule": 90, "note": 160}
GAME_CAP = 1200  # the whole game plan without its rules
RULES_MAX = 5
AMENDS_PER_ROUND = 3
COPY_SHARE = 0.35  # a field with this share of its word 3-grams in the handbook + deck guide + sheet is a copy
COPY_MIN_GRAMS = 5  # a field with fewer 3-grams is too short to call a copy
# S344 (review12 P16 / R38, the owner's rule: r007p2's own "husks:" sentence, naming the enemy Seeker, was refused as
# 38% copied for one reused advice phrase): a field whose every sentence names this game's things (has_anchor) is a
# copy only when this share or more of it is copied
COPY_ANCHORED_SHARE = 0.5
GENERIC_MAX = 1  # sentences a field may hold that name nothing of this game
RULE_FORMS = (
    "keep <N> echo [until R<n>] [while <enemy> stands]",
    "<who> hp >= <N>",
    '<who> no lone charge [<N>"]',
    "<who> out of reach of <enemy|any>",
    "<who> risk below <N>%",
    '<who> within <N>" of <ally>',
    "bid at most <N>",
    "claim with <who>",
)
CORNER_NOTE = "the corner is decided by the setup bid after husk placement: plan husks for either corner"
CORNER_RX = re.compile(r"\b(?:my|our)\s+(?:corner|side)\b", re.I)
CORNER_WORDS_RX = re.compile(r"\b(zone|corner|initiative|either)\b", re.I)
KEEP_RX = re.compile(r"\bkeep\s+(\d+)\b", re.I)
CODE_RX = re.compile(r"(?<![\w'-])([ME](?:1\d|20|[1-9]))(?![\w'-])")
# a husk id: husk_2, and (fix round, review lifecycle #5) "husk 2" / "husk2" as a pilot writes it
HUSK_RX = re.compile(r"(?<![\w-])(husk[ _]?\d+)(?![\w-])", re.I)
# a round: R6; (S296) a range "R4-R5" / "R4–R5" reads as two rounds (the hyphen no longer hides them)
ROUND_RX = re.compile(r"(?<![\w'])R(\d+)(?![\w'])")
# S296: a win by the deck clock names no card or round: "hold until their deck runs out", "mill the deck out"
DECK_END_RX = re.compile(r"\bdeck\b.{0,40}\b(?:runs?|run|ends?|out|empty)\b|\bmill\b|\bdeck (?:end|clock)\b", re.I)
# S313 (P5, g001p2 / g002p1: "reach 40 by R7 before my deck runs out at R9" read as a win that holds to the deck end): a
# deadline ("before ... the deck runs out / deck end / the R9 Refresh") is taken out before deck_end_win reads a win
DEADLINE_RX = re.compile(
    r"\b(?:before|ahead of|prior to)\b[^.;,]{0,40}?\b(?:deck\b[^.;,]{0,40}?\b(?:runs?|run|ends?|end|out|empty|clock)\b"
    r"|refresh\b)",
    re.I,
)
DIGIT_RX = re.compile(r"\d")
SENTENCE_RX = re.compile(r"(?<=[.;!?])\s+|\n+")
SETUP_HEAD_RX = re.compile(r"^\s*(?:plan\s+)?setup\b[ \t]*:?[ \t]*", re.I)
GAME_HEAD_RX = re.compile(r"^\s*(?:plan\s+)?game\b[ \t]*:?[ \t]*", re.I)

# S296 (2026-12-25, the owner: the plan is to improve how the agent plays, never to hinder it): no plan line stops,
# delays or refuses a game action. The start lines invite a plan; nothing waits for one.
SETUP_START_LINE = (
    START_PREFIX + "write your setup plan before your first act, in one command: `plan setup` and one field a line "
    "(corner:, r1:; terrain:, husks:, bid: optional); `plan help` gives the forms. Nothing waits for it."
)
# S313 (why6): at the setup bid, once a game: the bid is decided there, not by the setup plan
BID_STEP_LINE = (
    START_PREFIX + "the setup bid is decided now, from the hand you hold and what the corner or initiative is worth in "
    "this matchup; the bid card is banished, no echo is spent."
)
GAME_START_LINE = (
    START_PREFIX + "optional: a game plan before you deploy, `plan game` and one field a line (win:, targets:, "
    "carrier:, echo:, husks:, rule:, note:); `plan help` gives the forms."
)
GAME_LATE_LINE = START_PREFIX + "no game plan is written (optional: `plan game` and one field a line; `plan help`)."
# Step 12 (the `plan` community mode): the community starting plan (COMMUNITY_PLAN.json, passed in already loaded) seeds
# the game plan. Its fields are taken only while the book holds a seed; with none every reply is what it was.
SEED_FIELDS = ("role", "r1", "r2", "r3", "r4")
SEED_CAPS = {"role": 80, "r1": 200, "r2": 200, "r3": 200, "r4": 200}  # their own caps, outside GAME_CAP
SEED_ROUND_TOP = 4  # r4 is round 4 and later
SEED_HEAD = "COMMUNITY STARTING PLAN (suggestions; yours to change)"
SEED_FROM = "from the community starting plan"
KEPT_FROM_SETUP = "r1 kept from your setup plan"
CHECK_HEAD = "GAME PLAN CHECK ("
# `plan keep` (S296): no round check waits for an answer; the old habit is accepted and changes nothing
NO_CHECK_KEEP = "plan keep: nothing to answer (the plan stays as it is)"
# S296: a refused plan step never drops the act's game steps: they are sent, and this line says so
PLAN_STEP_REFUSED = "(the plan step above was refused; the act's game steps were sent)"
# S296: the re-show's triggers: the mastery lead down by this much since the plan was last shown (or since the
# round's first decision); and (the owner, 2026-12-25) this many full rounds since it was last shown. S318 (fix round
# 7, why7: 102 re-shows produced 7 amendments, 37 of them by the timer with nothing changed): the timer is off (None);
# the plan is shown again on a big change only
RESHOW_LEAD_DROP = 10
RESHOW_ROUNDS = None
# S318 (why7: 10 of 24 plans counted on the deck end; no game of 48 reached it): the deck end is said as a way to win
# only when it is this many rounds away or fewer on the deck clock's actual counts
DECK_END_NEAR = 2
SETUP_STEP_GAME = (
    "plan game: REFUSED, nothing stored: the table's planning step waits for your setup plan (plan setup ...) or "
    "plan skip; the game plan comes at your first deploy decision"
)


def _setup_step_line(lessons: bool) -> str:
    # S298: the notes are shown in the reply itself (notes_view): nothing to read first but the material
    return (
        START_PREFIX
        + "the game waits for your setup plan: nobody plays until it is stored. Read `plan material`, then "
        "write it in one command: `plan setup` and one field a line (corner:, r1:; terrain:, husks:, bid: "
        "optional); the game starts once it is stored (then call wait). `plan skip` starts it without one."
    )


SETUP_STEP_ACT_STOP = (
    START_PREFIX + "nothing was sent: the game starts once your setup plan is stored (`plan setup` ...) or skipped "
    "(`plan skip`); then call wait."
)
SETUP_STEP_DONE_LINE = START_PREFIX + "your setup plan is stored: the game starts now; call wait."


def setup_step_line(lessons: bool) -> str:
    """What the TTS planning step (agent_plan) says while the setup plan is not stored."""
    return _setup_step_line(lessons)


def _rules_module():
    """plan_rules.py (package R), or None while it is not installed."""
    try:
        import plan_rules  # noqa: PLC0415

        return plan_rules
    except ImportError:
        return None


def default_rule_parser():
    """plan_rules.parse, or None while plan_rules.py is not installed."""
    mod = _rules_module()
    return getattr(mod, "parse", None) if mod is not None else None


def _card_facts_module():
    """card_facts.py (package F), or None while it is not installed."""
    try:
        import card_facts  # noqa: PLC0415

        return card_facts
    except ImportError:
        return None


def call_parser(parse, text: str, ctx=None):
    """parse(text), with the deck lists (own_cards, enemy_cards) when the parser takes them (plan_rules.parse does:
    a card name in no list is then refused); a list not known is not passed."""
    import inspect  # noqa: PLC0415

    kw = {}
    try:
        params = inspect.signature(parse).parameters
    except (TypeError, ValueError):
        params = {}
    if ctx is not None:
        if "own_cards" in params and ctx.own_cards is not None:
            kw["own_cards"] = set(ctx.own_cards)
        if "enemy_cards" in params and ctx.enemy_cards is not None:
            kw["enemy_cards"] = set(ctx.enemy_cards)
    return parse(text, **kw)


def _rule_form(rule) -> int | None:
    f = rule.get("form") if isinstance(rule, dict) else getattr(rule, "form", None)
    return f if isinstance(f, int) else None


# ---- the context of a check: what the game knows when a plan is written
class PlanCtx:
    """`ctx` as core passes it ({lists, husks, units, handbook_text, guide_text, sheet_text}, every key optional):
    - lists: {"own": {card: n} | None, "enemy": {card: n} | None, "own_seeker", "own_legacy", "enemy_seeker",
      "enemy_legacy"} (a list None: not known, e.g. an imported enemy deck);
    - husks: the husk ids on the table (["husk_1", ...], or the view's husk rows with "id"), None: not known;
    - units: {code: card} of the units on the table now, None: not known (codes are then not checked);
    - handbook_text, guide_text (the seat's deck guide section: DECKS_TUNED.md or DECKS.md), sheet_text (its COMBOS sheet): the copy check's
      sources;
    - parse_rule: a rule parser in place of plan_rules.parse (tests); v: the version number a write will get."""

    def __init__(self, ctx: dict | None):
        c = ctx if isinstance(ctx, dict) else {}
        lists = c.get("lists") if isinstance(c.get("lists"), dict) else {}
        self.own = lists.get("own") if isinstance(lists.get("own"), dict) else None
        self.enemy = lists.get("enemy") if isinstance(lists.get("enemy"), dict) else None
        self.own_seeker, self.enemy_seeker = lists.get("own_seeker"), lists.get("enemy_seeker")
        extra_own = {str(x) for x in (lists.get("own_seeker"), lists.get("own_legacy")) if x}
        extra_enemy = {str(x) for x in (lists.get("enemy_seeker"), lists.get("enemy_legacy")) if x}
        self.own_cards = (set(self.own) | extra_own) if self.own is not None else None
        self.enemy_cards = (set(self.enemy) | extra_enemy) if self.enemy is not None else None
        self.extra_own, self.extra_enemy = extra_own, extra_enemy
        h = c.get("husks")
        if isinstance(h, list):
            ids = [str(x.get("id")) if isinstance(x, dict) else str(x) for x in h]
            self.husks = {i.lower() for i in ids if i and i != "None"}
        else:
            self.husks = None
        u = c.get("units")
        self.units = {str(k): str(v) for k, v in u.items()} if isinstance(u, dict) else None
        self.sources = "\n".join(str(c.get(k) or "") for k in ("handbook_text", "guide_text", "sheet_text"))
        self._grams: set | None = None
        self.parse_rule = c.get("parse_rule") if callable(c.get("parse_rule")) else None
        self.v = c.get("v")
        # Step 12: the community starting plan's role / r1..r4 (PlanBook._ctx, only while the book holds a seed);
        # None: no seed, the seed fields are no fields
        sf = c.get("seed_fields")
        self.seed_fields = dict(sf) if isinstance(sf, dict) else None
        # the skills either seat's cards print (an anchor: "Onslaught on a wounded unit" is of this game's decks)
        held = set(self.own or {}) | set(self.enemy or {}) | extra_own | extra_enemy
        self.skills = _skill_names_of(held)
        self.short_names = _short_names(extra_own | extra_enemy)
        self._loose: dict = {}

    def loose_names(self, text: str, side: str = "any") -> list[str]:
        """(fix round, review lifecycle #5) the cards of a deck list `text` names as a pilot writes them, any case:
        whole, in the plural ("their Knights of Astaris", "Citadel Crossbowmen"), the part before the name's comma
        ("Polinore"), a Seeker by its own name ("Sigrith", "Jonru", "Nar'Tak"). `side`: "own", "enemy" or "any"; a
        list not known gives nothing here (card_names_in still reads exact names)."""
        cards = set()
        if side in ("own", "any") and self.own_cards is not None:
            cards |= self.own_cards
        if side in ("enemy", "any") and self.enemy_cards is not None:
            cards |= self.enemy_cards
        if side in ("own", "any"):
            cards |= self.extra_own
        if side in ("enemy", "any"):
            cards |= self.extra_enemy
        key = (side, frozenset(cards))
        rx = self._loose.get(key)
        if rx is None:
            rx = self._loose[key] = _loose_rx(cards)
        t = _norm(text).lower()
        return list(dict.fromkeys(name for pat, name in rx if pat.search(t)))

    def source_grams(self) -> set:
        if self._grams is None:
            self._grams = _grams(self.sources)
        return self._grams

    def is_enemy_card(self, name: str) -> bool:
        if self.enemy_cards is None:
            return True  # the list is hidden (an imported deck): any card may be the enemy's
        return name in self.enemy_cards

    def is_own_card(self, name: str) -> bool:
        if self.own_cards is None:
            return True
        return name in self.own_cards


def _skill_names_of(cards: set) -> list:
    out = set()
    for n in cards:
        for s in (db().get(n) or {}).get("skills") or []:
            nm = s.get("name") if isinstance(s, dict) else s
            if nm and len(str(nm)) >= 4:
                out.add(str(nm))
    return sorted(out, key=len, reverse=True)


def _short_names(seekers: set) -> list:
    """The words a Seeker goes by: each capitalised word of 4 letters or more before the name's comma ("Sigrith",
    "Andravos"; "Jonru" of "Mad Jonru, Starving Maw")."""
    out = set()
    for n in seekers:
        if (db().get(n) or {}).get("card_type") != "seeker":
            continue
        for w in _norm(n).split(",")[0].split():
            if len(w) >= 4 and w[0].isupper():
                out.add(w)
    return sorted(out)


def _esc(w: str) -> str:
    """S344 (review12 P16 / R38, r007p2: "Nartak's" named the enemy Seeker but read as nothing of this game): a word's
    inner apostrophe may be left out ("nar'tak" reads "nartak" too)."""
    return "'?".join(re.escape(p) for p in w.split("'"))


def _word_rx(w: str) -> str:
    """One word of a card name, any case, its plural too (knight/knights, crossbowman/crossbowmen)."""
    if w.endswith("man") and len(w) > 4:
        return _esc(w[:-3]) + "m[ae]n"
    if w.endswith("y") and len(w) > 3:
        return _esc(w[:-1]) + "(?:y|ies)"
    return _esc(w) + "(?:e?s)?"


def _loose_rx(cards: set) -> list:
    """[(pattern, card)] for PlanCtx.loose_names, longest names first: the whole name (every word may take its
    plural), the part before a comma when it holds a word of 4 letters or more, and a Seeker's short names."""
    out = []
    for name in sorted(cards, key=len, reverse=True):
        forms = [_norm(name)]
        head = _norm(name).split(",")[0].strip()
        if "," in name and any(len(w) >= 4 for w in head.split()):
            forms.append(head)
        if (db().get(name) or {}).get("card_type") == "seeker":
            forms += _short_names({name})
        for f in dict.fromkeys(forms):
            words = re.findall(r"[a-z0-9']+", f.lower())
            if not words or (len(words) == 1 and len(words[0]) < 4):
                continue
            body = r"[\s,\-]+".join(_word_rx(w) for w in words)
            # S344 (R38): a possessive ("Nar'Tak's melee") is the name too
            out.append((re.compile(rf"(?<![\w'-]){body}(?:'s)?(?![\w'-])"), name))
        words = re.findall(r"[a-z0-9']+", head.lower())
        if (db().get(name) or {}).get("card_type") == "unit" and len(words) > 1:
            # a unit by one word of its name after an article ("the Maulers", "their Knights"): its first or last
            # word of 5 letters or more
            for w in dict.fromkeys((words[0], words[-1])):
                if len(w) >= 5:
                    out.append(
                        (re.compile(rf"(?<![\w'-])(?:the|their|my|our|your|his|her)\s+{_word_rx(w)}(?![\w'-])"), name)
                    )
    return out


def _grams(text: str) -> set:
    w = re.findall(r"[a-z0-9']+", _norm(text).lower())
    return {tuple(w[i : i + 3]) for i in range(len(w) - 2)}


def copied_share(text: str, ctx: PlanCtx) -> float:
    """The share of `text`'s word 3-grams found in the handbook + the seat's deck guide + its sheet (0 for a text of
    fewer than COPY_MIN_GRAMS 3-grams, or with no sources)."""
    g = _grams(text)
    if len(g) < COPY_MIN_GRAMS:
        return 0.0
    src = ctx.source_grams()
    if not src:
        return 0.0
    return len(g & src) / len(g)


def copy_limit(text: str, ctx: PlanCtx) -> float:
    """S344 (R38): the copied share at which `text` is refused: COPY_ANCHORED_SHARE when every sentence of it names
    something of this game (has_anchor), else COPY_SHARE."""
    ss = sentences(text)
    return COPY_ANCHORED_SHARE if ss and all(has_anchor(x, ctx) for x in ss) else COPY_SHARE


def sentences(text: str) -> list[str]:
    """A field's sentences: split after . ; ! ? followed by a space, and at line breaks ("(6.7,-8.8)" stays whole)."""
    return [s.strip() for s in SENTENCE_RX.split(str(text or "")) if s and s.strip(" .;!?\t")]


def _has_word(text: str, words) -> bool:
    t = _norm(text)
    return any(re.search(rf"(?<![\w'-]){re.escape(w)}(?![\w'-])", t) for w in words)


def has_anchor(sentence: str, ctx: PlanCtx) -> bool:
    """A sentence names something of this game: a card name (or a skill either deck prints, or a Seeker's own name),
    a unit code, a husk id, a round, a number."""
    s = _norm(sentence)
    if DIGIT_RX.search(s) or HUSK_RX.search(s) or CODE_RX.search(s):
        return True
    if card_names_in(s) or ctx.loose_names(s):
        return True
    return _has_word(s, ctx.short_names) or _has_word(s, ctx.skills)


def generic_sentences(text: str, ctx: PlanCtx) -> list[str]:
    """The sentences of `text` that name nothing of this game (has_anchor)."""
    return [s for s in sentences(text) if not has_anchor(s, ctx)]


def _clip(text: str, n: int = 80) -> str:
    t = re.sub(r"\s+", " ", str(text or "")).strip()
    return t if len(t) <= n else t[: n - 3].rstrip() + "..."


SEED_SENTENCE_SHARE = 0.5  # a sentence with this share of its word 3-grams in its field's seed text is the seed's


def _words(text: str) -> list:
    return re.findall(r"[a-z0-9']+", _norm(str(text or "")).lower())


def seed_sentence(sentence: str, seed_text: str | None) -> bool:
    """Fix round 3 (R4): `sentence` is one of the seed text's own, as adopted with small edits (a period dropped, a
    word changed, a prefix): SEED_SENTENCE_SHARE of its word 3-grams are in the seed text (a sentence under three words:
    every word is). False with no seed text."""
    if not isinstance(seed_text, str) or not seed_text.strip():
        return False
    w = _words(sentence)
    if not w:
        return False
    if len(w) < 3:
        return set(w) <= set(_words(seed_text))
    g = _grams(sentence)
    return len(g & _grams(seed_text)) / len(g) >= SEED_SENTENCE_SHARE


def text_checks(field: str, text: str, ctx: PlanCtx, seed_text: str | None = None) -> str | None:
    """The two text checks every field but `rule` passes: at most GENERIC_MAX sentences that name nothing of this
    game, and not a copy of the handbook, the deck guide or the sheet. The refusal's text, or None. Fix round 3 (R4):
    with `seed_text` (the field's community seed text) a sentence of the seed's own (seed_sentence) is not counted as
    one that names nothing of this game."""
    gen = [s for s in generic_sentences(text, ctx) if not seed_sentence(s, seed_text)]
    if len(gen) > GENERIC_MAX:
        return (
            f'{field}: "{_clip(gen[GENERIC_MAX])}" names nothing of this game (a husk, a card, a unit, a round); a '
            f"field may hold {GENERIC_MAX} such sentence, this one holds {len(gen)}"
        )
    share = copied_share(text, ctx)
    if share >= copy_limit(text, ctx):
        return (
            f"{field}: {round(share * 100)}% of it is copied from the handbook, your deck guide or your sheet; write "
            "what you will do in this game, in your own words"
        )
    return None


def _codes(text: str) -> list[str]:
    return list(dict.fromkeys(m.group(1) for m in CODE_RX.finditer(_norm(text))))


def _husk_ids(text: str) -> list[str]:
    """The husk ids `text` names, as husk_N ("husk 2", "Husk_2", "husk2" all read husk_2)."""
    return list(dict.fromkeys("husk_" + re.sub(r"\D", "", m.group(1)) for m in HUSK_RX.finditer(_norm(text))))


def _code_check(field: str, text: str, ctx: PlanCtx) -> str | None:
    if ctx.units is None:
        return None
    bad = [c for c in _codes(text) if c not in ctx.units]
    if bad:
        return f"{field}: {', '.join(bad)} names no unit on the table now (codes change: name the card)"
    return None


def _whole_generic(field: str, text: str) -> str:
    return f'{field}: "{_clip(text)}" names nothing of this game (a husk, a card, a unit, a round)'


def _name_spans(t: str, name: str, ctx: PlanCtx) -> list:
    """Where `t` names the card `name`: its exact name (case as printed) and the loose forms PlanCtx.loose_names
    reads (any case), as (start, end) spans."""
    spans = [m.span() for m in re.finditer(rf"(?<![\w'-]){re.escape(_norm(name))}(?![\w'-])", t)]
    low = t.lower()
    for rx in ctx._loose.values():
        for pat, nm in rx:
            if nm == name:
                spans += [m.span() for m in pat.finditer(low)]
    return sorted(set(spans))


SCORE_RX = re.compile(r"(?<![\w-])\d{1,2}\s*[-–:]\s*\d{1,2}(?![\w-])")


def score_only(text: str, ctx: PlanCtx) -> bool:
    """S296: does a win amend only restate the score ("behind 20-23", "Lead 30-20 now.")? A score in it, and with the
    score taken out nothing of this game is left (no husk, card, unit, round, number, deck end)."""
    t = _norm(text)
    if not SCORE_RX.search(t):
        return False
    rest = SCORE_RX.sub(" ", t)
    return not DECK_END_RX.search(rest) and not any(has_anchor(x, ctx) for x in sentences(rest))


def _found_units(t: str, ctx: PlanCtx, names: list, side: str, is_side) -> list:
    """S296: the units a targets / carrier field names, each counted ONCE: its codes of `side` ("E" / "M") and the
    cards of that side, without a card written beside its own code ("E5 Fleshripper", "Ka'Raa (E7)", "Thundersteps
    (M3)") and without a card whose every mention lies inside another card's name ("Umberland" of a Seeker inside
    "Umberland Shade")."""
    codes = [(m.start(1), m.end(1), m.group(1)) for m in CODE_RX.finditer(t) if m.group(1).startswith(side)]
    cards = [n for n in names if is_side(n)]
    ctx.loose_names(t)  # the loose patterns of every side compiled (their spans are read below)
    spans = {n: _name_spans(t, n, ctx) for n in cards}

    def inside(sp, n) -> bool:
        return any(
            o != n and a <= sp[0] and sp[1] <= b and (b - a) > (sp[1] - sp[0]) for o in spans for a, b in spans[o]
        )

    def by_code(sp, n) -> bool:
        # S303 (M16, 099 "E4 Mad Jonru"): words of the card's own name may stand between its code and the part of
        # the name read ("Jonru" of "Mad Jonru, Starving Maw")
        own = set(re.findall(r"[a-z0-9']+", _norm(n).lower()))
        for a, b, _c in codes:
            gap = t[b : sp[0]] if b <= sp[0] else t[sp[1] : a] if sp[1] <= a else None
            if gap is None:
                continue
            if len(gap) <= 3 and re.fullmatch(r"[\s(\[]*", gap):
                return True
            if b <= sp[0] and len(gap) <= 40:
                words = re.findall(r"[A-Za-z0-9']+", gap)
                rest = re.sub(r"[A-Za-z0-9']+", "", gap)
                if words and all(w.lower() in own for w in words) and re.fullmatch(r"[\s(\[]*", rest):
                    return True
        return False

    # S303 (M16, 045 "Griza (M2) ... keep Griza far"): a card that is the card of a code found (the table's units)
    # is that unit, wherever else it is named
    coded = {ctx.units.get(c) for _a, _b, c in codes} if ctx.units else set()
    keep = [
        n
        for n in cards
        if n not in coded and (not spans[n] or not all(inside(sp, n) or by_code(sp, n) for sp in spans[n]))
    ]
    return list(dict.fromkeys([c for _a, _b, c in codes] + keep))


def anchor_check(field: str, text: str, ctx: PlanCtx) -> str | None:
    """The field's own anchor (the table in docs/dev/agent_game_plan.md "Fields"), or None when it has one."""
    t = _norm(text)
    names = list(dict.fromkeys(card_names_in(t) + ctx.loose_names(t)))
    nothing = not any(has_anchor(s, ctx) for s in sentences(t))
    if field == "win":
        # S296: no round is required (a score, a deck end or a kill target is a way to win too); a round range
        # ("R4-R5") reads as rounds
        if nothing and not DECK_END_RX.search(t):
            return _whole_generic(field, text)
        return None
    if field == "targets":
        found = _found_units(t, ctx, names, "E", ctx.is_enemy_card)
        if not found:
            return f"{field}: names no enemy unit or card (an E-code, or a card of the enemy list: plan material enemy)"
        if len(found) > 3:
            return f"{field}: names {len(found)} enemy units or cards ({', '.join(found)}); at most 3"
        return None
    if field == "carrier":
        if re.fullmatch(r"\s*none\b.*", t, re.I | re.S):
            return None
        found = _found_units(t, ctx, names, "M", ctx.is_own_card)
        if not found:
            # (a carrier is one of yours: an enemy card names no carrier)
            return f"{field}: names none of your units or cards (an M-code, a card of your list), or write none"
        if len(found) > 2:
            return f"{field}: names {len(found)} of your units or cards ({', '.join(found)}); at most 2"
        return None
    if field == "echo":
        if not KEEP_RX.search(t):
            return f"{field}: write it as keep <N> for <a card of yours, or counter> (keep 3 for Rebounding Throw)"
        if not (names or re.search(r"\bcounter\b", t, re.I)):
            # a card of either deck: echo kept to answer an enemy card is of this game too
            return f"{field}: names no card to keep it for (yours, or the enemy card it answers; or the word counter)"
        return None
    if field == "husks":
        ids = _husk_ids(t)
        if not ids:
            return f"{field}: names no husk id (husk_1 ...; the view's husks list them)"
        if ctx.husks:
            bad = [i for i in ids if i not in ctx.husks]
            if bad:
                return f"{field}: {', '.join(bad)} is no husk on this table (husks: {', '.join(sorted(ctx.husks))})"
        return None
    return None


# ---- parsing a plan's text
def parse_fields(text: str, fields: tuple, multi: tuple = ("rule",)) -> tuple[dict, list, str | None]:
    """`field: text` lines (a line with no field continues the field before it). A text of one line may hold several
    fields one after the other ("win: ... targets: ..."); in a text of several lines a field starts a line (so a
    "terrain:" inside a sentence stays text). A line that starts with a lower-case word and a colon that is no field
    is refused. (fields {name: text}, the `multi` lines in order [(name, text)], the error or None)."""
    alts = "|".join(sorted(fields, key=len, reverse=True))
    t = str(text or "").replace("\r\n", "\n").strip("\n")
    names = ", ".join(fields)
    if "\n" in t:
        rx = re.compile(rf"(?m)^[ \t]*(?:[-*][ \t]+)?({alts})[ \t]*:", re.I)
        for ln in t.split("\n"):
            w = re.match(r"^[ \t]*(?:[-*][ \t]+)?([a-z][a-z0-9_]{1,15})[ \t]*:", ln)
            if w and w.group(1) not in fields:
                return {}, [], f"unknown field {w.group(1)!r} (fields: {names})"
    else:
        rx = re.compile(rf"(?:^|(?<=\s)|(?<=\|))({alts})\s*:", re.I)
    ms = list(rx.finditer(t))
    if not ms:
        bad = re.match(r"\s*([a-z][\w ]{0,20}?)\s*:", t, re.I)
        if bad:
            return {}, [], f"unknown field {bad.group(1)!r} (fields: {names})"
        return {}, [], f"no field found (fields: {names}; one a line, as `win: ...`)"
    lead = t[: ms[0].start()].strip(" \t\n|")
    if lead:
        bad = re.match(r"\s*([a-z][\w ]{0,20}?)\s*:", lead, re.I)
        what = f"unknown field {bad.group(1)!r}" if bad else f"text before the first field ({_clip(lead, 40)!r})"
        return {}, [], f"{what} (fields: {names})"
    out: dict = {}
    lines: list = []
    for i, m in enumerate(ms):
        end = ms[i + 1].start() if i + 1 < len(ms) else len(t)
        name = m.group(1).lower()
        body = re.sub(r"\s+", " ", t[m.end() : end].strip(" \t\n|")).strip()
        if name in multi:
            if body:
                lines.append((name, body))
            continue
        if name in out:
            return {}, [], f"{name}: given twice (one {name}: line)"
        out[name] = body
    return out, lines, None


def parse_fields_lenient(text: str, fields: tuple, multi: tuple = ("rule",)) -> tuple[dict, list, list]:
    """S303 (M2): parse_fields that drops what it cannot read instead of refusing the whole text: a line of an unknown
    field (and the lines that continue it), text before the first field, a field given again (the first stays).
    (fields {name: text}, the `multi` lines in order [(name, text)], the dropped parts' reasons)."""
    alts = "|".join(sorted(fields, key=len, reverse=True))
    t = str(text or "").replace("\r\n", "\n").strip("\n")
    names = ", ".join(fields)
    dropped: list = []
    if "\n" in t:
        # a known field or any lower-case word with a colon starting a line: each starts a part
        rx = re.compile(r"(?m)^[ \t]*(?:[-*][ \t]+)?([a-z][a-z0-9_]{1,15})[ \t]*:", re.I)
        ms = [m for m in rx.finditer(t) if m.group(1).lower() in fields or m.group(1)[0].islower()]
    else:
        rx = re.compile(rf"(?:^|(?<=\s)|(?<=\|))({alts})\s*:", re.I)
        ms = list(rx.finditer(t))
    if not ms:
        if t.strip():
            dropped.append(f"no field found (fields: {names}; one a line, as `win: ...`)")
        return {}, [], dropped
    lead = t[: ms[0].start()].strip(" \t\n|")
    if lead:
        dropped.append(f"text before the first field ({_clip(lead, 40)!r})")
    out: dict = {}
    lines: list = []
    for i, m in enumerate(ms):
        end = ms[i + 1].start() if i + 1 < len(ms) else len(t)
        name = m.group(1).lower()
        body = re.sub(r"\s+", " ", t[m.end() : end].strip(" \t\n|")).strip()
        if name not in fields:
            dropped.append(f"unknown field {m.group(1)!r} (fields: {names})")
            continue
        if name in multi:
            if body:
                lines.append((name, body))
            continue
        if name in out:
            dropped.append(f"{name}: given twice (the first is kept)")
            continue
        out[name] = body
    return out, lines, dropped


def dropped_line(label: str, dropped: list) -> str:
    """S303 (M2): the one line naming what a write left out ("" when nothing). A rule's forms are listed once."""
    if not dropped:
        return ""
    seen_forms = False
    items = []
    for d in dropped:
        if "; forms: " in d:
            if seen_forms:
                d = d.split("; forms: ", 1)[0]
            seen_forms = True
        items.append(d)
    return f"\n{label}: dropped ({len(items)}): " + " | ".join(items)


def _chars(fields: dict) -> int:
    return sum(len(f"{k}: {v}") for k, v in fields.items() if v)


def _main_chars(fields: dict) -> int:
    """The game plan's size against GAME_CAP: the seed fields (Step 12) have caps of their own (SEED_CAPS)."""
    return _chars({k: v for k, v in fields.items() if k not in SEED_FIELDS})


def same_text(a, b) -> bool:
    """Two texts equal but for whitespace and curly quotes (a seed field adopted word for word)."""
    if not isinstance(a, str) or not isinstance(b, str):
        return False
    return re.sub(r"\s+", " ", _norm(a)).strip() == re.sub(r"\s+", " ", _norm(b)).strip()


class SetupPlan:
    """The setup plan: terrain, husks, bid, corner, r1. S313: the bid is optional free text (what the corner is worth);
    no rule is made from it (the card is picked at the bid, from the hand then)."""

    KIND = "setup"

    def __init__(self):
        self.fields: dict = {}
        # S313: no setup rule any more; kept None for the record's shape (to_dict) and older readers
        self.bid_max: int | None = None
        self.rule = None
        self.rule_text: str | None = None
        self.notes: list = []

    def write(self, text: str, ctx: dict | None = None) -> tuple[bool, str]:
        """Checks and stores the setup plan (it replaces any earlier one). S303 (M2): the fields that pass are stored
        and the ones dropped named in one line; refused (nothing changes) only when no field passes. At the table's
        planning step (ctx `at_step`, M17) it is never refused: even an empty plan is stored, with the note."""
        c = PlanCtx(ctx)
        at_step = bool((ctx or {}).get("at_step")) if isinstance(ctx, dict) else False
        label = "plan setup"
        fields, _, dropped = parse_fields_lenient(
            SETUP_HEAD_RX.sub("", str(text or ""), count=1), SETUP_FIELDS, multi=()
        )
        fields = {k: v for k, v in fields.items() if v}

        def drop(f: str, why: str) -> None:
            fields.pop(f, None)
            dropped.append(why)

        for f in list(fields):
            if len(fields[f]) > SETUP_FIELD_CAP:
                drop(f, f"{f}: {len(fields[f])} characters, over {SETUP_FIELD_CAP}")
        for f in ("terrain", "husks", "r1", "corner", "bid"):
            if f in fields and _chars(fields) > SETUP_CAP:
                drop(f, f"{f}: the plan is over {SETUP_CAP} characters with it")
        if "corner" in fields and not CORNER_WORDS_RX.search(fields["corner"]):
            drop("corner", "corner: say what you take if you win the bid: zone, initiative or either (and why)")
        for f in list(fields):
            share = copied_share(fields[f], c)
            if share >= copy_limit(fields[f], c):
                drop(
                    f,
                    f"{f}: {round(share * 100)}% of it is copied from the handbook, your deck guide or your sheet; "
                    "write it in your own words",
                )
        if not fields and not at_step:
            return False, f"{label}: REFUSED, nothing stored: " + (
                " | ".join(dropped) or "no field found (fields: " + ", ".join(SETUP_FIELDS) + ")"
            )
        self.fields, self.bid_max, self.rule, self.rule_text = fields, None, None, None
        self.notes = [CORNER_NOTE] if any(CORNER_RX.search(fields.get(f) or "") for f in ("terrain", "husks")) else []
        n = _chars(fields)
        v = f" as v{c.v}" if c.v else ""
        reply = f"{label}: stored{v} ({n:,} of {SETUP_CAP} characters)"
        miss = [f for f in SETUP_REQUIRED if f not in fields]
        if miss:
            reply += f"; {', '.join(miss)} missing (plan amend <field>: <text> adds it)"
        return True, reply + dropped_line(label, dropped) + "".join("\n" + x for x in self.notes)

    def lines(self) -> list[str]:
        return [f"{f}: {self.fields[f]}" for f in SETUP_FIELDS if self.fields.get(f)]

    def to_dict(self) -> dict:
        return {"fields": dict(self.fields), "bid_max": self.bid_max, "rule": self.rule_text, "notes": list(self.notes)}


class GamePlan:
    """The game plan: win, targets, carrier, echo, husks, up to RULES_MAX rule lines, note. Each field is checked for
    its own anchor and the two text checks; each rule is parsed by plan_rules.parse."""

    KIND = "game"

    def __init__(self):
        self.fields: dict = {}
        self.rules: list = []  # [{"n", "text", "form", "rule"}] (rule: plan_rules.Rule)
        self.dropped: list = []  # S303 (M2): what the last write left out (its reasons)

    @staticmethod
    def check_field(field: str, text: str, ctx: PlanCtx) -> str | None:
        """Why `text` cannot be field `field` (cap, unit codes, anchor, the two text checks), or None."""
        cap = FIELD_CAPS.get(field) or SEED_CAPS.get(field)
        if cap and len(text) > cap:
            return f"{field}: {len(text)} characters, over {cap}"
        # Step 12: a seed field the agent adopts word for word is never refused as a copy or as generic text; fix
        # round 3 (R4): adopted with edits, the seed's own sentences are not counted as generic (the copy check stays)
        seed_text = (ctx.seed_fields or {}).get(field) if field in SEED_FIELDS else None
        adopted = seed_text is not None and same_text(text, seed_text)
        return (
            _code_check(field, text, ctx)
            or anchor_check(field, text, ctx)
            or (text_checks(field, text, ctx, seed_text) if field != "rule" and not adopted else None)
        )

    @staticmethod
    def parse_rule(n: int, text: str, ctx: PlanCtx) -> tuple[dict | None, str | None]:
        """({n, text, form, rule}, None) or (None, the refusal: over the cap, no rule form, not installed)."""
        text = re.sub(r"\s+", " ", str(text or "")).strip()
        if len(text) > FIELD_CAPS["rule"]:
            return None, f"rule {n}: {len(text)} characters, over {FIELD_CAPS['rule']}"
        parse = ctx.parse_rule or default_rule_parser()
        if parse is None:
            return None, f"rule {n}: the plan rules are not installed here"
        r = call_parser(parse, text, ctx)
        if isinstance(r, str) or r is None:
            why = r or f'"{text}" is no rule form; forms: ' + " | ".join(RULE_FORMS)
            return None, f"rule {n}: {why}"
        pr = _rules_module()
        retired = getattr(pr, "RETIRED_FORMS", ()) if pr is not None else ()
        if _rule_form(r) in retired:
            # S318: a retired form (focus <enemy>) is not taken in a new write; a stored plan's still parses
            # (PlanBook.from_dict) and is never checked
            return None, f"rule {n}: " + pr.RETIRED_TEXT.get(_rule_form(r), "this rule form is retired")
        out = {"n": n, "text": text, "form": _rule_form(r), "rule": r}
        if ctx.own_cards is None or ctx.enemy_cards is None:
            # fix round (review rules #7): with a deck list not known every name parses; one no card matches is said
            pr = _rules_module()
            why = pr.unchecked_reason(r, db()) if pr is not None and hasattr(pr, "unchecked_reason") else None
            if why:
                out["unchecked"] = why
        return out, None

    def write(self, text: str, ctx: dict | None = None) -> tuple[bool, str]:
        """Checks and stores the game plan (it replaces any earlier one). S303 (M2): the fields and rules that pass
        are stored, the ones dropped named in one line (a rule kept is numbered in its place among those kept);
        refused (nothing changes) only when nothing passes."""
        c = PlanCtx(ctx)
        label = "plan game"
        no = f"{label}: REFUSED, nothing stored: "
        names = GAME_FIELDS + (SEED_FIELDS if c.seed_fields is not None else ())
        fields, rule_lines, dropped = parse_fields_lenient(GAME_HEAD_RX.sub("", str(text or ""), count=1), names)
        fields = {k: v for k, v in fields.items() if v}
        self.dropped = dropped
        for f in names:
            if f in fields:
                why = self.check_field(f, fields[f], c)
                if why:
                    fields.pop(f)
                    dropped.append(why)
        for f in reversed(GAME_FIELDS):
            if f in fields and _main_chars(fields) > GAME_CAP:
                fields.pop(f)
                dropped.append(f"{f}: the plan is over {GAME_CAP:,} characters without the rules with it")
        if len(rule_lines) > RULES_MAX:
            dropped.append(f"rules {RULES_MAX + 1} to {len(rule_lines)}: at most {RULES_MAX} rules")
            rule_lines = rule_lines[:RULES_MAX]
        rules = []
        for k, (_, body) in enumerate(rule_lines, 1):
            r, why = self.parse_rule(len(rules) + 1, body, c)
            if why:
                dropped.append(f"rule {k}: " + why.split(": ", 1)[-1])
                continue
            rules.append(r)
        if not fields and not rules:
            return False, no + (" | ".join(dropped) or "no field found (fields: " + ", ".join(GAME_FIELDS) + ")")
        self.fields, self.rules = fields, rules
        n = _main_chars(fields)
        v = f" as v{c.v}" if c.v else ""
        reply = f"{label}: stored{v} ({n:,} of {GAME_CAP:,} characters; {rules_said(rules)})" + unchecked_said(rules)
        miss = [f for f in GAME_REQUIRED if f not in fields]
        if miss:
            reply += (
                f"; {', '.join(miss)} missing (win: how you win: a husk, a card, a unit or a number; plan "
                "amend win: <text> adds it)"
            )
        return True, reply + dropped_line(label, dropped)

    def lines(self) -> list[str]:
        return (
            [f"{f}: {self.fields[f]}" for f in GAME_FIELDS if f != "rule" and self.fields.get(f)]
            + [f"{f}: {self.fields[f]}" for f in SEED_FIELDS if self.fields.get(f)]
            + [f"rule {r['n']}: {r['text']}" for r in self.rules]
        )

    def chars(self) -> int:
        return _main_chars(self.fields)

    def to_dict(self) -> dict:
        return {
            "fields": dict(self.fields),
            "rules": [{"n": r["n"], "text": r["text"], "form": r.get("form")} for r in self.rules],
        }


def unchecked_said(rules: list) -> str:
    """The note on rules stored that can never be checked (GamePlan.parse_rule's `unchecked`), or ""."""
    bad = [r for r in rules if r.get("unchecked")]
    return "".join(f"; rule {r['n']} stored, but cannot be checked: {r['unchecked']}" for r in bad)


def rules_said(rules: list) -> str:
    if not rules:
        return "no rules"
    return f"{len(rules)} rule{'s' if len(rules) != 1 else ''}: " + " | ".join(f"{r['n']} {r['text']}" for r in rules)


# ---- Step 12: the community starting plan (the `plan` community mode)
def make_seed(plan: dict | None, seeker_key: str | None) -> dict | None:
    """The seed a PlanBook holds, from COMMUNITY_PLAN.json as loaded (`plan`; None outside the `plan` mode: no seed):
    {seeker, fields {role, r1..r4 that are not null}, timing, round (the Seeker's deploy round or None), carriers, ids
    {field: [advice ids]}, general [{id, rounds [lo, hi], text}]}. A Seeker without an entry gets the general items;
    the general items an entry's `exclude` names are left out for that Seeker (start block and round lines)."""
    if not isinstance(plan, dict):
        return None
    e = plan.get(seeker_key) if seeker_key and seeker_key not in ("about", "general", "plan_swaps") else None
    e = e if isinstance(e, dict) else {}
    out_ids = set(e.get("exclude") or []) if isinstance(e.get("exclude"), list) else set()
    items = [
        g for g in (plan.get("general") or {}).get("items") or [] if isinstance(g, dict) and g.get("id") not in out_ids
    ]
    return {
        "seeker": seeker_key,
        "fields": {f: e[f] for f in SEED_FIELDS if isinstance(e.get(f), str) and e[f].strip()},
        "timing": e.get("seeker_timing") or None,
        "round": e.get("seeker_round") if isinstance(e.get("seeker_round"), int) else None,
        "carriers": e.get("carriers") or None,
        "ids": {k: list(v) for k, v in (e.get("ids") or {}).items() if isinstance(v, list)},
        "general": [
            {"id": g.get("id"), "rounds": list(g.get("rounds") or []), "text": g.get("text")}
            for g in items
            if isinstance(g, dict) and g.get("text") and len(g.get("rounds") or []) == 2
        ],
    }


def seed_general(seed: dict | None, rnd: int) -> list:
    """The seed's general items a round line of round `rnd` says, in file order: those whose range STARTS in `rnd`, from
    round 2 (fix round 3, decision 1: a general item is in the start block and at most once more, in the line of the
    first round of its range; an item starting in round 1 is the start block's only)."""
    r = int(rnd)
    return [g for g in (seed or {}).get("general") or [] if r >= 2 and g["rounds"][0] == r]


def _rounds_label(lo: int, hi: int) -> str:
    def one(r):
        return f"R{r}+" if r >= SEED_ROUND_TOP else f"R{r}"

    return one(lo) if lo == hi else f"{one(lo)}-{one(hi)}"


def seed_text_lines(seed: dict | None) -> list:
    """The seed's lines as the start block and `plan` show them: the Seeker's role, rounds, deploy timing and
    carriers, then the general items with their rounds."""
    if seed is None:
        return []
    sf = seed.get("fields") or {}
    out = [SEED_HEAD + ":"]
    for f in SEED_FIELDS:
        if sf.get(f):
            out.append(f"  {f} (R4 and later): {sf[f]}" if f == "r4" else f"  {f}: {sf[f]}")
    if seed.get("timing"):
        out.append(f"  Seeker: {seed['timing']}")
    if seed.get("carriers"):
        out.append(f"  carriers: {seed['carriers']}")
    for g in seed.get("general") or []:
        out.append(f"  any Seeker, {_rounds_label(*g['rounds'])}: {g['text']}")
    return out


def game_start_lines(seed: dict | None) -> list:
    """The lines at the seat's first R1 deploy decision: GAME_START_LINE alone with no seed; with one, the community
    starting plan in its place (it invites a plan; nothing waits for it)."""
    if seed is None:
        return [GAME_START_LINE]
    if seed.get("fields"):
        head = (
            START_PREFIX
            + SEED_HEAD
            + ". Optional: your own game plan, `plan game` and one field a line (win:, targets:, "
            "carrier:, echo:, husks:, rule:, note:; role:, r1: to r4: replace those below); a role or round you leave "
            "out is kept from here; a second `plan game` replaces your whole plan (plan amend <field>: <text> changes "
            "one field). `plan help` gives the forms."
        )
    else:
        # fix round 3 (R27 b): a Seeker with no entry has no role or round to replace
        head = (
            START_PREFIX
            + SEED_HEAD
            + ". Optional: your own game plan, `plan game` and one field a line (win:, targets:, "
            "carrier:, echo:, husks:, rule:, note:); a second `plan game` replaces your whole plan (plan amend "
            "<field>: <text> changes one field). `plan help` gives the forms."
        )
    return [head] + seed_text_lines(seed)[1:]


def seed_ids(seed: dict | None) -> list:
    """The advice ids the start block shows (the trail's record of it)."""
    if seed is None:
        return []
    out = []
    for f in ("role", "r1", "r2", "r3", "r4", "seeker_timing", "carriers"):
        out += (seed.get("ids") or {}).get(f) or []
    return list(dict.fromkeys(out + [g["id"] for g in seed.get("general") or []]))


# ---- the plan book: both plans, their versions, the round check
class PlanBook:
    """One game's plans (core.py keeps it on `self.plan`, carried in PLAN_STATE): the setup plan, the game plan, every
    version, the round check and its snapshot, the rule nudges, the counts. Trail rows (kind `plan`, docs/dev/
    agent_game_plan.md "What is recorded") are queued in `events`; core writes them (drain_events)."""

    def __init__(self, parse_rule=None, seed: dict | None = None):
        self.setup: SetupPlan | None = None
        self.game: GamePlan | None = None
        self.versions: list = []
        self.check: dict = {"round": None, "shown_decision": None, "answered": None}
        self.snap: dict | None = None
        self.nudges: list = []  # {round, n, form, step, overridden}
        self.changes: dict = {}  # round -> field and rule changes made in it
        self.keeps = {"explicit": 0, "implicit": 0}
        self.amends = 0
        self.rules_set = 0
        self.refused = 0
        self.reads = 0
        self.material_reads = 0
        self.stops_said: set = set()  # "setup" / "game": the start line said per plan kind
        # S296: the snapshot the re-show compares with (the last shown, rolled at each round's first decision) and
        # the round of that roll
        self.base: dict | None = None
        self.base_round: int | None = None
        self.legacy: dict | None = None  # an old three-part plan carried from an older connector
        self.events: list = []
        self._parse = parse_rule
        # Step 12 (the `plan` community mode): the community starting plan (make_seed), None outside it; the round
        # whose line (round_line) was said last; the seed fields the game plan's last write took from the seed
        self.seed: dict | None = seed
        self.round_said: int | None = None
        self.seeded: list = []
        self.round_lines = 0

    # -- helpers
    @property
    def v(self) -> int:
        return self.versions[-1]["v"] if self.versions else 0

    def _ctx(self, ctx: dict | None, v: int | None = None) -> dict:
        c = dict(ctx or {})
        if self._parse is not None and not callable(c.get("parse_rule")):
            c["parse_rule"] = self._parse
        if v is not None:
            c["v"] = v
        if self.seed is not None:
            c["seed_fields"] = dict(self.seed.get("fields") or {})
        return c

    def _event(self, event: str, rnd, dno, **args) -> None:
        self.events.append({"event": event, "round": rnd, "decision": dno, **args})

    def drain_events(self) -> list:
        out, self.events = self.events, []
        return out

    def _version(self, kind: str, rnd, dno) -> int:
        plan = self.setup if kind == "setup" else self.game
        d = plan.to_dict() if plan is not None else {}
        v = self.v + 1
        self.versions.append(
            {
                "v": v,
                "kind": kind,
                "round": rnd,
                "decision": dno,
                "fields": d.get("fields", {}),
                "rules": d.get("rules"),
            }
        )
        return v

    def written(self, kind: str | None = None) -> bool:
        if kind == "setup":
            return self.setup is not None
        if kind == "game":
            return self.game is not None
        return self.setup is not None or self.game is not None

    def complete(self) -> bool:
        """The TTS planning step's end: the setup plan is stored."""
        return self.setup is not None

    def rules(self) -> list:
        """Every rule in force: the game plan's rule lines, each {n, text, form, rule, kind}. S313: the setup plan
        makes no rule (its old `bid at most N`, rule 0, is gone)."""
        out = []
        if self.game is not None:
            out += [{**r, "kind": "game"} for r in self.game.rules]
        return out

    # -- writes
    def write_setup(self, text: str, ctx: dict | None, rnd=None, dno=None) -> tuple[bool, str]:
        sp = SetupPlan()
        ok, reply = sp.write(text, self._ctx(ctx, self.v + 1))
        if not ok:
            self.refused += 1
            self._event("refused", rnd, dno, cmd="setup", field=None, why=reply)
            return ok, reply
        self.setup = sp
        v = self._version("setup", rnd, dno)
        self._event("setup_write", rnd, dno, v=v, fields=dict(sp.fields), chars=_chars(sp.fields), notes=sp.notes)
        return ok, reply

    def write_game(self, text: str, ctx: dict | None, rnd=None, dno=None, snap: dict | None = None):
        gp = GamePlan()
        ok, reply = gp.write(text, self._ctx(ctx, self.v + 1))
        if not ok:
            self.refused += 1
            self._event("refused", rnd, dno, cmd="game", field=None, why=reply)
            return ok, reply
        seeded, kept = self._fill_from_seed(gp)
        # S343 (step 12 V20, r008p1: a second `plan game` replaced the whole plan; the texts read as a merge)
        if self.game is not None:
            reply += "; it replaced your earlier game plan whole (plan amend <field>: <text> changes one field)"
        self.game = gp
        v = self._version("game", rnd, dno)
        # fix round (review lifecycle #3): a whole new game plan answers an open round check
        self._answer("game")
        if snap is not None:
            self.snap = snap
        extra = ({"seeded": seeded, **({"kept": kept} if kept else {})}) if self.seed is not None else {}
        self._event(
            "game_write",
            rnd,
            dno,
            v=v,
            fields=dict(gp.fields),
            rules=[{"n": r["n"], "text": r["text"], "form": r.get("form")} for r in gp.rules],
            chars=gp.chars(),
            dropped=list(gp.dropped),
            **extra,
        )
        if seeded:
            reply += f"\n{SEED_FROM}: {', '.join(seeded)} (plan amend <field>: <text> changes one)"
        if kept:
            reply += "\n" + KEPT_FROM_SETUP
        # S303 (M1): a win that counts on the deck end, with the live clock and lead no longer behind it: one line
        line = hold_line(gp.fields.get("win"), snap) if snap is not None else None
        return ok, reply + ("\n" + line if line else "")

    def _fill_from_seed(self, gp: GamePlan) -> tuple[list, list]:
        """Step 12: (the seed fields a game plan leaves out (or that were dropped) taken from the seed, in SEED_FIELDS
        order; the fields kept from the setup plan): ([], []) with no seed. Fix round 3 (R5): r1 left out is the setup
        plan's r1 when it holds one (the agent's own, written before the seed was shown), never the seed's."""
        if self.seed is None:
            return [], []
        sf = self.seed.get("fields") or {}
        kept = []
        setup_r1 = self.setup.fields.get("r1") if self.setup is not None else None
        if setup_r1 and not gp.fields.get("r1"):
            gp.fields["r1"] = setup_r1
            kept.append("r1")
        out = [f for f in SEED_FIELDS if sf.get(f) and not gp.fields.get(f)]
        for f in out:
            gp.fields[f] = sf[f]
        self.seeded = out
        return out, kept

    def _fill_from_seed_fields(self, gp: GamePlan, field: str) -> tuple[list, list]:
        """Fix round 3 (R26): a game plan begun by `plan amend <field>` with none written: the seed's fields but
        `field` (the setup plan's r1 first, R5), as (seeded, kept)."""
        sf = self.seed.get("fields") or {}
        kept = []
        setup_r1 = self.setup.fields.get("r1") if self.setup is not None else None
        if setup_r1 and field != "r1":
            gp.fields["r1"] = setup_r1
            kept.append("r1")
        out = [f for f in SEED_FIELDS if sf.get(f) and f != field and not gp.fields.get(f)]
        for f in out:
            gp.fields[f] = sf[f]
        return out, kept

    def _changes_left(self, rnd) -> bool:
        return self.changes.get(rnd, 0) < AMENDS_PER_ROUND

    def _limit_reply(self, label: str, rnd=None, dno=None) -> str:
        """The change limit (AMENDS_PER_ROUND a round): nothing changes; an open round check is closed as a keep
        (fix round, review lifecycle #2: the reply's "kept" is then true, and the next act is not stopped)."""
        if self.check_open():
            self.keep(rnd, dno, how="limit")
        return f"{label}: {AMENDS_PER_ROUND} changes this round already; the plan is kept as v{self.v}"

    def amend(self, field: str, text: str, ctx: dict | None, rnd=None, dno=None) -> tuple[bool, str]:
        """`plan amend <field>: <text>`: the field replaced whole (the game plan's while it is written, else the
        setup plan's), checked as a write; at most AMENDS_PER_ROUND changes a round."""
        field = str(field or "").strip().lower()
        text = re.sub(r"\s+", " ", str(text or "")).strip()
        label = "plan amend"
        if field == "rule":
            return False, f"{label}: a rule is changed with plan rule <n>: <rule> (or plan rule <n> off)"
        seed_field = self.seed is not None and field in SEED_FIELDS
        fresh = None
        fresh_note = ""
        if seed_field and self.game is None and not (self.setup is not None and field in SETUP_FIELDS):
            # Step 12: a round of the community starting plan changed before any game plan is written: the game plan
            # starts as the seed's fields (no win yet), stored only if the amend passes (r1 with a setup plan and no
            # game plan stays the setup plan's r1, as before)
            fresh = GamePlan()
            fresh_seeded, fresh_kept = self._fill_from_seed_fields(fresh, field)
        game = self.game if self.game is not None else fresh
        target = game if (game is not None and (field in GAME_FIELDS or seed_field)) else None
        if target is None and self.setup is not None and field in SETUP_FIELDS and self.game is None:
            target = self.setup
        if target is None:
            have = GAME_FIELDS if self.game is not None else SETUP_FIELDS if self.setup is not None else ()
            if self.seed is not None and self.game is not None:
                have = GAME_FIELDS + SEED_FIELDS
            if not have:
                return False, f"{label}: no plan is written yet (plan setup ... or plan game ...)"
            return False, f"{label}: {field!r} is no field of your plan (fields: {', '.join(have)})"
        if not self._changes_left(rnd):
            self.refused += 1
            return False, self._limit_reply(label, rnd, dno)
        if not text:
            return False, f"{label}: no text (plan amend {field}: <text>)"
        c = PlanCtx(self._ctx(ctx))
        old = target.fields.get(field)
        if target is game and field == "win" and score_only(text, c):
            # S296: the win field is no score report; an amend that only restates the score is taken (no refusal,
            # no change, no version: the score is in every view)
            return True, f"plan amend win: the score is in every view; your plan stays v{self.v}"
        if target is game:
            why = GamePlan.check_field(field, text, c)
            new_fields = {**target.fields, field: text}
            if not why and _main_chars(new_fields) > GAME_CAP:
                why = f"{_main_chars(new_fields):,} characters without the rules, over {GAME_CAP:,}"
            if why:
                self.refused += 1
                self._event("refused", rnd, dno, cmd="amend", field=field, why=why)
                return False, f"{label}: REFUSED, nothing changed: {why}"
            target.fields = new_fields
            self.game = game
            kind = "game"
            if fresh is not None:
                # fix round 3 (R26): the game plan made from the seed: the fields taken from it named and recorded
                self.seeded = fresh_seeded
                tail = [f"{SEED_FROM}: {', '.join(fresh_seeded)}"] if fresh_seeded else []
                tail += [KEPT_FROM_SETUP] if fresh_kept else []
                fresh_note = "\n" + "; ".join(tail + ["no win yet (plan amend win: <text> adds it)"])
            elif field in self.seeded:
                self.seeded = [f for f in self.seeded if f != field]  # R26: amended, no longer the seed's
        else:
            trial = SetupPlan()
            fields = {**target.fields, field: text}
            body = "\n".join(f"{k}: {v}" for k, v in fields.items() if v)
            ok, reply = trial.write(body, self._ctx(ctx))
            if ok and field not in trial.fields:
                # S303 (M2): the write stores what passes; an amend of one field that does not pass changes nothing
                ok = False
                reply = "nothing stored: " + (reply.split("dropped (", 1)[-1].split("): ", 1)[-1].split("\n")[0])
            if not ok:
                self.refused += 1
                why = reply.split("nothing stored: ", 1)[-1]
                self._event("refused", rnd, dno, cmd="amend", field=field, why=why)
                return False, f"{label}: REFUSED, nothing changed: {why}"
            self.setup = trial
            kind = "setup"
        self.changes[rnd] = self.changes.get(rnd, 0) + 1
        self.amends += 1
        v_from = self.v
        v = self._version(kind, rnd, dno)
        self._answer("amend")
        extra = {"seeded": list(self.seeded)} if self.seed is not None and kind == "game" else {}
        self._event("amend", rnd, dno, v_from=v_from, v_to=v, field=field, old=old, new=text, **extra)
        return True, f"plan amended: v{v} ({field})" + fresh_note

    def set_rule(self, n, text: str, ctx: dict | None, rnd=None, dno=None) -> tuple[bool, str]:
        """`plan rule <n>: <rule>`: rule n replaced (n = one past the last adds one), parsed by plan_rules."""
        label = f"plan rule {n}"
        if self.game is None:
            return False, f"{label}: no game plan is written yet (plan game ...)"
        try:
            n = int(n)
        except (TypeError, ValueError):
            return False, "plan rule: write plan rule <n>: <rule> (n from 1)"
        rules = list(self.game.rules)
        if n < 1 or n > min(len(rules) + 1, RULES_MAX):
            return False, f"{label}: no such place (rules 1 to {min(len(rules) + 1, RULES_MAX)})"
        if not self._changes_left(rnd):
            self.refused += 1
            return False, self._limit_reply(label, rnd, dno)
        r, why = GamePlan.parse_rule(n, text, PlanCtx(self._ctx(ctx)))
        if why:
            self.refused += 1
            self._event("rule_set", rnd, dno, n=n, text=text, form=None, parsed=False)
            return False, f"{label}: REFUSED: " + why.split(": ", 1)[-1]
        if n <= len(rules):
            rules[n - 1] = r
        else:
            rules.append(r)
        self.game.rules = rules
        self.changes[rnd] = self.changes.get(rnd, 0) + 1
        self.rules_set += 1
        v = self._version("game", rnd, dno)
        self._answer("amend")
        self._event("rule_set", rnd, dno, n=n, text=r["text"], form=r.get("form"), parsed=True)
        return True, f"plan amended: v{v} (rule {n})" + unchecked_said([r])

    def rule_off(self, n, rnd=None, dno=None) -> tuple[bool, str]:
        label = f"plan rule {n} off"
        if self.game is None:
            return False, f"{label}: no game plan is written yet"
        try:
            n = int(n)
        except (TypeError, ValueError):
            return False, "plan rule <n> off: n is a number"
        if not 1 <= n <= len(self.game.rules):
            return False, f"{label}: no rule {n}"
        if not self._changes_left(rnd):
            self.refused += 1
            return False, self._limit_reply(label, rnd, dno)
        rules = [r for r in self.game.rules if r["n"] != n]
        for k, r in enumerate(rules, 1):
            r["n"] = k
        self.game.rules = rules
        self.changes[rnd] = self.changes.get(rnd, 0) + 1
        v = self._version("game", rnd, dno)
        self._answer("amend")
        self._event("rule_off", rnd, dno, n=n)
        return True, f"plan amended: v{v} (rule {n} off; the rules after it move up one)"

    # -- the round check
    def check_due(self, rnd) -> bool:
        """A round check is due: a game plan is written, the round is R2 or later and no check was shown in it."""
        return self.game is not None and isinstance(rnd, int) and rnd >= 2 and self.check.get("round") != rnd

    def open_check(self, now: dict, rnd, dno) -> str:
        """Shows the round check: its block (check_block against the last snapshot), the snapshot kept for the next."""
        then = self.snap
        text = check_block(self, now, then)
        self.check = {"round": rnd, "shown_decision": dno, "answered": None}
        self._event("check_shown", rnd, dno, v=self.v, deltas=snap_diff(now, then))
        self.snap = now
        return text

    def check_open(self) -> bool:
        return self.check.get("round") is not None and self.check.get("answered") is None

    def _answer(self, how: str) -> None:
        if self.check_open():
            self.check["answered"] = how

    def keep(self, rnd=None, dno=None, how: str = "explicit") -> str:
        """`plan keep` (explicit) or the change limit reached (limit). Counted and recorded only while a round check
        of a PLAN_STATE carried from before S296 is open; since S296 no check waits for an answer, so `plan keep` is
        a harmless no-op (NO_CHECK_KEEP)."""
        if not self.check_open():
            return NO_CHECK_KEEP
        self.keeps[how] = self.keeps.get(how, 0) + 1
        self._answer("keep" if how == "explicit" else "implicit")
        self._event("keep", rnd, dno, v=self.v, how=how)
        return f"plan kept (v{self.v})"

    def shown_round(self) -> int | None:
        """The round the game plan was last shown (a re-show) or written / changed (its version's round)."""
        rs = [self.check.get("round")] + [x.get("round") for x in self.versions if x.get("kind") == "game"]
        rs = [r for r in rs if isinstance(r, int)]
        return max(rs) if rs else None

    def reshow(self, now: dict, rnd, dno) -> str | None:
        """S296: the plan shown again, in one short block, only when something big changed since it was last shown
        (reshow_changes: the mastery lead down by RESHOW_LEAD_DROP or more, the Seeker or a relic carrier defeated, the
        deck clock's verdict flipped), or once RESHOW_ROUNDS full rounds passed since it was last shown or changed
        (the owner, 2026-12-25; S318: RESHOW_ROUNDS None, the timer off); None otherwise. Never a stop: nothing waits
        for an answer. The baseline rolls at the seat's first decision of each round (a drop within a round counts
        from there; a drop over the round's end is read at the next round's first decision, before the roll)."""
        if self.game is None or not isinstance(rnd, int) or rnd < 2 or not isinstance(now, dict):
            return None
        base = self.base if self.base is not None else self.snap
        changes = reshow_changes(base, now)
        win = self.game.fields.get("win")
        if hold_kind(win, now) == "turned" and not (isinstance(base, dict) and hold_kind(win, base) == "turned"):
            # S303 (M1): the deck clock or the lead turned against a win that counts on the deck end (S313: said by
            # its cause, hold_cause)
            changes.append(("hold", hold_cause(now)))
        last = self.shown_round()
        if not changes and RESHOW_ROUNDS and isinstance(last, int) and rnd - last >= RESHOW_ROUNDS:
            changes = [("rounds", f"{rnd - last} rounds since your plan was last shown")]
        if not changes:
            if self.base_round != rnd:
                self.base, self.base_round = now, rnd
            return None
        text = reshow_block(self, now, changes, dno)
        self.check = {"round": rnd, "shown_decision": dno, "answered": "advisory"}
        self._event("check_shown", rnd, dno, v=self.v, deltas=snap_diff(now, base), trigger=[k for k, _t in changes])
        self.snap = self.base = now
        self.base_round = rnd
        return text

    # -- Step 12: the community starting plan's round line
    def seed_field(self, field: str) -> tuple[str | None, bool]:
        """(the text of seed field `field` in force, whether it is the agent's own): the game plan's when written
        there and not the seed's own text, else the seed's."""
        sf = (self.seed or {}).get("fields") or {}
        own = (self.game.fields.get(field) if self.game is not None else None) or None
        if own is not None:
            return own, not same_text(own, sf.get(field))
        return sf.get(field), False

    def round_text(self, rnd) -> tuple[str | None, list, bool]:
        """(the round's line, the advice ids it carries, whether the Seeker's part is the agent's own text). Fix round
        3 (decision 1): only what is new in round `rnd`: the Seeker's r2 / r3 in their round, r4 once, at round 4
        (labelled R4+), and the general items whose range starts in `rnd` (seed_general). (None, [], False) with no
        seed, in round 1 (the start block's), from round 5, or with nothing new. Marked a community suggestion when it
        holds community text; the amend hint only when it has a Seeker part (R27). Pure (round_line says it once)."""
        if self.seed is None or not isinstance(rnd, int) or rnd < 2:
            return None, [], False
        f = f"r{rnd}"
        text, own = self.seed_field(f)
        parts, ids = [], []
        if text:
            parts.append(text)
            if not own:
                ids += list(((self.seed.get("ids") or {}).get(f)) or [])
        general = seed_general(self.seed, rnd)
        for g in general:
            parts.append(g["text"])
            ids.append(g["id"])
        if not parts:
            return None, [], False
        tail = ["community suggestion"] if (text and not own) or general else []
        if text:
            tail.append(f"plan amend {f}: ... to change it")
        label = f"R{rnd}+" if rnd >= SEED_ROUND_TOP else f"R{rnd}"
        return f"PLAN {label}: " + " ".join(parts) + " (" + "; ".join(tail) + ")", ids, own

    def round_line(self, rnd, dno=None) -> str | None:
        """Step 12: once a round from round 2, the round's line (round_text); never a stop, nothing waits for it.
        None with no seed, in round 1, when said already this round, or with nothing for the round."""
        if self.seed is None or not isinstance(rnd, int) or rnd < 2 or self.round_said == rnd:
            return None
        text, ids, own = self.round_text(rnd)
        if text is None:
            return None
        self.round_said = rnd
        self.round_lines += 1
        self._event("round_line", rnd, dno, ids=ids, own=own, chars=len(text))
        return text

    # -- the rule nudges (core records them; the check block says them)
    def note_nudge(self, rnd, n, form=None, step=None, **facts) -> None:
        self.nudges.append(
            {"round": rnd, "n": n, "form": form, "step": step, "overridden": False, "text": facts.get("text")}
        )
        self._event("rule_nudge", rnd, facts.pop("decision", None), n=n, form=form, step=step, **facts)

    def note_override(
        self, rnd, n, step=None, dno=None, same_step: bool = True, nudge_decision=None, text=None
    ) -> None:
        """A stopped step sent again (or another step at the stop's decision): its nudge marked overridden (the nudge
        of the same rule text when `text` is given: rule numbers move); the trail's rule_override names the decision
        the nudge was shown at (`nudge_decision`)."""
        for x in reversed(self.nudges):
            if x["round"] == rnd and (x.get("text") == text if text is not None and x.get("text") else x["n"] == n):
                x["overridden"] = True
                break
        self._event(
            "rule_override", rnd, dno, n=n, step=step, nudge_decision=nudge_decision, same_step=same_step, text=text
        )

    # -- one `plan ...` form (the command and the act's pseudo-steps)
    def apply(
        self, text: str, ctx: dict | None, rnd=None, dno=None, snap: dict | None = None, in_act: bool = False
    ) -> tuple[bool, str]:
        """One plan form: `plan keep`, `plan amend <field>: <text>`, `plan rule <n>: <rule>`, `plan rule <n> off`,
        `plan setup ...`, `plan game ...` (the leading `plan` optional). (ok, the reply line). `in_act`: an act's
        leading step (`plan help` is no act step; the forms listed are the act's)."""
        t = re.sub(r"^\s*plan\b\s*", "", str(text or ""), flags=re.I)
        low = t.strip().lower()
        if in_act and re.match(r"^help\b", low):
            return False, "plan help: not an act step (send it alone, as the plan command: plan help)"
        if low == "keep":
            if self.game is None and self.setup is None:
                return True, "plan keep: no plan is written yet (nothing to answer)"
            return True, self.keep(rnd, dno)
        m = re.match(r"^\s*amend\s+([a-z0-9]+)\s*:?\s*(.*)$", t, re.I | re.S)
        if m:
            return self.amend(m.group(1), m.group(2), ctx, rnd, dno)
        m = re.match(r"^\s*rule\s+(\d+)\s+off\s*$", t, re.I)
        if m:
            return self.rule_off(m.group(1), rnd, dno)
        m = re.match(r"^\s*rule\s+(\d+)\s*:?\s*(.*)$", t, re.I | re.S)
        if m:
            return self.set_rule(m.group(1), m.group(2), ctx, rnd, dno)
        if re.match(r"^\s*setup\b", t, re.I):
            return self.write_setup(t, ctx, rnd, dno)
        if re.match(r"^\s*game\b", t, re.I):
            return self.write_game(t, ctx, rnd, dno, snap=snap)
        forms = (
            "plan setup ... | plan game ... | plan amend <field>: <text> | plan rule <n>: <rule> | plan rule <n> off"
        )
        if in_act:
            return False, f"plan: no such act step (an act's plan steps: {forms})"
        return False, f"plan: forms: {forms} | plan help"

    # -- reading
    def text(self) -> str:
        """`plan`: both plans as stored, the version, the rules."""
        seed_lines = seed_text_lines(self.seed) if self.seed is not None and self.game is None else []
        if not self.written() and not self.legacy:
            return "\n".join(
                [
                    "No plan written yet: `plan setup` (at your first decision) and `plan game` (at your first deploy "
                    "decision), one field a line; `plan help` gives the forms."
                ]
                + seed_lines
            )
        out = [f"YOUR PLAN (v{self.v}):"]
        if self.setup is not None:
            out.append("SETUP PLAN: " + " | ".join(self.setup.lines()))
        if self.game is not None:
            out.append("GAME PLAN:")
            out += ["  " + ln for ln in self.game.lines()]
        elif self.setup is not None:
            out.append("GAME PLAN: not written (plan game ... at your first deploy decision of R1)")
        if self.legacy:
            out.append("AN EARLIER PLAN (an older connector's three parts):")
            out += [f"  {PART_HEADS.get(p, p.upper())}: {b}" for p, b in self.legacy.items() if b]
        return "\n".join(out + seed_lines)

    def summary(self) -> dict:
        """summary.game_plan (docs/dev/agent_game_plan.md "What is recorded")."""
        at = {
            k: next(({"round": x["round"], "decision": x["decision"]} for x in self.versions if x["kind"] == k), None)
            for k in ("setup", "game")
        }
        by_form: dict = {}
        over: dict = {}
        for x in self.nudges:
            k = str(x.get("form"))
            by_form[k] = by_form.get(k, 0) + 1
            if x.get("overridden"):
                over[k] = over.get(k, 0) + 1
        return {
            "versions": len(self.versions),
            "setup_at": at["setup"],
            "game_at": at["game"],
            "keeps": dict(self.keeps),
            "amends": self.amends,
            "rules_set": self.rules_set,
            "nudges": {"by_form": by_form},
            "overrides": {"by_form": over},
            "refused": self.refused,
            "reads": self.reads,
            "material_reads": self.material_reads,
            **({"community": {"seeded": list(self.seeded), "round_lines": self.round_lines}} if self.seed else {}),
        }

    def to_dict(self) -> dict:
        """The book as plain data (spec shape: setup, game, versions, check, snap)."""
        return {
            "setup": self.setup.to_dict() if self.setup is not None else None,
            "game": self.game.to_dict() if self.game is not None else None,
            "versions": [dict(x) for x in self.versions],
            "check": dict(self.check),
            "snap": self.snap,
            "base": self.base,
            "base_round": self.base_round,
            "legacy": self.legacy,
            **(
                {
                    "seed": self.seed,
                    "round_said": self.round_said,
                    "seeded": list(self.seeded),
                    "round_lines": self.round_lines,
                }
                if self.seed is not None
                else {}
            ),
        }

    @classmethod
    def from_dict(cls, d: dict, parse_rule=None) -> PlanBook:
        """A book from to_dict's data (the rules parsed again: a rule that no longer parses is left out)."""
        b = cls(parse_rule)
        if not isinstance(d, dict):
            return b
        parse = parse_rule or default_rule_parser()
        s = d.get("setup")
        if isinstance(s, dict):
            b.setup = SetupPlan()
            b.setup.fields = dict(s.get("fields") or {})
            b.setup.notes = list(s.get("notes") or [])  # S313: an older record's `bid at most N` is not restored
        g = d.get("game")
        if isinstance(g, dict):
            b.game = GamePlan()
            b.game.fields = dict(g.get("fields") or {})
            for x in g.get("rules") or []:
                r = parse(x.get("text")) if parse else None
                if r is not None and not isinstance(r, str):
                    b.game.rules.append(
                        {"n": len(b.game.rules) + 1, "text": x.get("text"), "form": _rule_form(r), "rule": r}
                    )
        b.versions = [dict(x) for x in d.get("versions") or [] if isinstance(x, dict)]
        if isinstance(d.get("check"), dict):
            b.check = {**b.check, **d["check"]}
        b.snap = d.get("snap") if isinstance(d.get("snap"), dict) else None
        b.base = d.get("base") if isinstance(d.get("base"), dict) else None
        b.base_round = d.get("base_round") if isinstance(d.get("base_round"), int) else None
        b.legacy = d.get("legacy") if isinstance(d.get("legacy"), dict) else None
        if isinstance(d.get("seed"), dict):
            b.seed = d["seed"]
            b.round_said = d.get("round_said") if isinstance(d.get("round_said"), int) else None
            b.seeded = list(d.get("seeded") or [])
            b.round_lines = d.get("round_lines") if isinstance(d.get("round_lines"), int) else 0
        return b

    @classmethod
    def adopt(cls, obj, parse_rule=None) -> PlanBook:
        """What a re-paired connector carries in PLAN_STATE, as a book: a PlanBook as it is; to_dict's data; an older
        connector's three-part Plan (its parts kept as `legacy`, version 0, shown by `plan`; nothing is checked);
        anything else a new book."""
        if isinstance(obj, PlanBook):
            return obj
        if isinstance(obj, dict) and ("versions" in obj or "setup" in obj or "game" in obj):
            return cls.from_dict(obj, parse_rule)
        b = cls(parse_rule)
        parts = getattr(obj, "parts", None)
        if isinstance(parts, dict) and any(parts.values()):
            b.legacy = {p: parts[p] for p in PARTS if parts.get(p)}
            w = getattr(obj, "written_at", None) or {}
            b.versions.append(
                {
                    "v": 0,
                    "kind": "legacy",
                    "round": w.get("round"),
                    "decision": w.get("decision"),
                    "fields": b.legacy,
                    "rules": None,
                }
            )
            b.reads = getattr(obj, "reads", 0) or 0
            b.material_reads = getattr(obj, "material_reads", 0) or 0
        return b


def _is_plan_step(s) -> bool:
    return isinstance(s, str) and re.match(r"^\s*plan\s+\S", s, re.I) is not None


def _field_item(s, fields: tuple) -> bool:
    """An act item that is one field of a plan ("win: ...", "- rule: ..."): its first word is one of `fields`, then a
    colon."""
    if not isinstance(s, str):
        return False
    alts = "|".join(sorted(fields, key=len, reverse=True))
    return re.match(rf"^\s*(?:[-*]\s+)?(?:{alts})\s*:", s, re.I) is not None


def split_plan_steps(steps, seed: bool = False) -> tuple[list, list]:
    """An act's plan pseudo-steps ("plan keep", "plan amend ...", "plan rule ...") wherever they stand, and its game
    steps in their order (S303, B1: a plan step after a game step no longer stops the act or drops what follows).
    S310 (triage5, g022p1: act ["plan game", "win: ...", "rule: ..."] was refused "no field found" and its fields
    sent to the game as steps): the items right after a "plan game" / "plan setup" step that are fields of that plan
    are joined into it, one a line, as a plan step of one string reads them; the first item that is no such field
    ends the plan step (a game answer is never joined). Fix round 3 (R1): with `seed` (the book holds a community
    starting plan) role: and r1: to r4: are fields of a "plan game" step too; without it the split is what it was."""
    game_fields = GAME_FIELDS + (SEED_FIELDS if seed else ())
    steps = list(steps or [])
    plan, game = [], []
    fields: tuple | None = None
    for s in steps:
        if fields and _field_item(s, fields):
            plan[-1] = plan[-1].rstrip() + "\n" + s.strip()
            continue
        fields = None
        if _is_plan_step(s):
            plan.append(s)
            if re.match(r"^\s*plan\s+game\b", s, re.I):
                fields = game_fields
            elif re.match(r"^\s*plan\s+setup\b", s, re.I):
                fields = SETUP_FIELDS
        else:
            game.append(s)
    return plan, game


# ---- the snapshot and the round check's block
def snapshot(view: dict | None, deck_short: dict | None = None) -> dict:
    """The facts a round check compares (spec 2.2): {round, enemy: {code: card}, own: {code: card}, carriers: [own
    codes carrying a relic], lead (your mastery minus the enemy's), echo_me, echo_opp, deck_short: {me, opp} (the deck
    clock's short rounds, from the view's `clock` unless given)}."""
    v = view if isinstance(view, dict) else {}
    me, op = v.get("me") or {}, v.get("opp") or {}
    enemy, own, carriers, seeker = {}, {}, [], []
    for u in v.get("units") or []:
        if not isinstance(u, dict) or not u.get("id"):
            continue
        code = str(u["id"])
        mine = bool(u.get("mine")) or code.startswith("M")
        (own if mine else enemy)[code] = str(u.get("card") or "?")
        if mine and u.get("carrier"):
            carriers.append(code)
        if mine and u.get("seeker"):
            seeker.append(code)
    if deck_short is None:
        ck = v.get("clock") if isinstance(v.get("clock"), dict) else {}
        deck_short = (
            {
                "me": (ck.get("me") or {}).get("short_round"),
                "opp": (ck.get("opp") or {}).get("short_round"),
            }
            if ck
            else None
        )
    m, o = me.get("mastery"), op.get("mastery")
    return {
        "round": v.get("round"),
        "enemy": enemy,
        "own": own,
        "carriers": carriers,
        "seeker": seeker,
        "lead": (m or 0) - (o or 0) if (m is not None or o is not None) else None,
        "echo_me": me.get("echo"),
        "echo_opp": op.get("echo"),
        "deck_short": deck_short,
    }


def snap_diff(now: dict | None, then: dict | None) -> dict:
    """What changed between two snapshots (the trail's check_shown deltas)."""
    now, then = now or {}, then or {}
    en, et = now.get("enemy") or {}, then.get("enemy") or {}
    on, ot = now.get("own") or {}, then.get("own") or {}
    return {
        "enemy_new": {k: v for k, v in en.items() if k not in et},
        "enemy_gone": {k: v for k, v in et.items() if k not in en},
        "own_new": {k: v for k, v in on.items() if k not in ot},
        "own_lost": {k: v for k, v in ot.items() if k not in on},
        "lead": [then.get("lead"), now.get("lead")],
        "echo": [now.get("echo_me"), now.get("echo_opp")],
        "deck_short": [then.get("deck_short"), now.get("deck_short")],
    }


def _is_unit_card(name: str) -> bool:
    return (db().get(name) or {}).get("card_type") in ("unit", "seeker")


def resolve_names(text: str, now: dict | None, then: dict | None = None) -> str:
    """`text` with each unit card's name followed by its current codes ("Sigrith Andravos (E4)"), or "(gone)" when
    no unit of it is on the table now but one was at the last check; a unit code no longer on the table
    "E1 (gone)". Other cards and names not seen yet are left as they are."""
    now, then = now or {}, then or {}
    units_now = {**(now.get("enemy") or {}), **(now.get("own") or {})}
    units_then = {**(then.get("enemy") or {}), **(then.get("own") or {})}
    t = _norm(text)
    names = set(card_names_in(t))
    inserts: list = []
    seen: set = set()
    if names and _NAME_RX is not None:
        by_norm = {_norm(n): n for n in db()}
        for m in _NAME_RX.finditer(t):
            name = by_norm.get(m.group(0), m.group(0))
            if name not in names or name in seen or not _is_unit_card(name):
                continue
            seen.add(name)
            after = t[m.end() : m.end() + 6]
            if re.match(r"\s*\((?:[ME]\d|gone)", after):
                continue
            codes = sorted((c for c, card in units_now.items() if card == name), key=_code_order)
            if codes:
                inserts.append((m.end(), f" ({', '.join(codes)})"))
            elif name in units_then.values():
                inserts.append((m.end(), " (gone)"))
    for m in CODE_RX.finditer(t):
        if units_now and m.group(1) not in units_now:
            inserts.append((m.end(), " (gone)"))
    out = t
    for pos, ins in sorted(inserts, reverse=True):
        out = out[:pos] + ins + out[pos:]
    return out


def _code_order(c: str):
    return (c[0], int(c[1:]) if c[1:].isdigit() else 99)


def _signed(x) -> str:
    return f"{x:+d}" if isinstance(x, int) else str(x)


def _clock_text(ds: dict | None) -> str | None:
    if not isinstance(ds, dict) or (ds.get("me") is None and ds.get("opp") is None):
        return None
    a, b = ds.get("me"), ds.get("opp")
    if a == b:
        return f"both short at the R{a} Refresh"
    return f"you short at the R{a} Refresh, the enemy at R{b}"


def _clock_verdict(ds) -> str | None:
    """Who runs short of cards first by a snapshot's deck_short: "you", "the enemy", "both", or None (not known)."""
    if not isinstance(ds, dict):
        return None
    a, b = ds.get("me"), ds.get("opp")
    if not isinstance(a, int) and not isinstance(b, int):
        return None
    if isinstance(a, int) and isinstance(b, int):
        return "both" if a == b else ("you" if a < b else "the enemy")
    return "you" if isinstance(a, int) else "the enemy"


def reshow_changes(then: dict | None, now: dict | None) -> list:
    """S296: what changed enough since `then` to show the plan again, as [(trigger, text)]: "lead" (the mastery lead
    down by RESHOW_LEAD_DROP or more), "seeker" / "carrier" (the seat's Seeker or a relic carrier of `then` gone from
    the board), "clock" (the deck clock's verdict changed from one known value to another). [] with no `then`."""
    if not isinstance(then, dict) or not isinstance(now, dict):
        return []
    out = []
    a, b = then.get("lead"), now.get("lead")
    if isinstance(a, int | float) and isinstance(b, int | float) and a - b >= RESHOW_LEAD_DROP:
        out.append(("lead", f"mastery lead {_signed(a)} -> {_signed(b)}"))
    own_now, own_then = now.get("own") or {}, then.get("own") or {}
    for c in then.get("seeker") or []:
        if c not in own_now:
            out.append(("seeker", f"your Seeker {c} ({own_then.get(c, '?')}) defeated"))
    for c in then.get("carriers") or []:
        if c not in own_now and c not in (then.get("seeker") or []):
            # S313 (L31, g003p2: a carrier banished by its own Deadly Bargain was called "defeated")
            out.append(("carrier", f"carrier {c} ({own_then.get(c, '?')}) gone (defeated or removed)"))
    v0, v1 = _clock_verdict(then.get("deck_short")), _clock_verdict(now.get("deck_short"))
    if v0 is not None and v1 is not None and v0 != v1:
        who = "you both run short together" if v1 == "both" else f"{v1} now run{'s' if v1 != 'you' else ''} short first"
        out.append(("clock", f"deck clock: {who} (was: {v0} first)" if v0 != "both" else f"deck clock: {who}"))
    return out


def reshow_block(book: PlanBook, now: dict, changes: list, dno=None) -> str:
    """S296: the short block that shows the plan again: what changed, the game plan's fields (names resolved to
    codes) and its rules, and that `plan amend` is there. Nothing waits for an answer. Step 12 (fix round 3, R7): the
    round's line of the community starting plan when it was not said this round yet, through round_line (its trail
    row, `dno` its decision, and its count); never twice in a round."""
    rnd = now.get("round")
    out = [
        f"{CHECK_HEAD}R{rnd}, plan v{book.v}): " + "; ".join(t for _k, t in changes) + ". If your plan no longer "
        "fits: plan amend <field>: <text> (optional; nothing waits for it)."
    ]
    g = book.game
    f = g.fields if g is not None else {}
    then = book.snap
    for k in ("win", "targets", "carrier", "echo", "husks"):
        if f.get(k):
            out.append(f"  {k}: " + resolve_names(f[k], now, then))
    if g is not None and g.rules:
        out.append("  rules: " + " | ".join(f"{r['n']} " + resolve_names(r["text"], now, then) for r in g.rules))
    line = hold_line(f.get("win"), now)
    if line:
        out.append("  " + line)
    rl = book.round_line(rnd, dno) if book.seed is not None else None
    if rl:
        out.append("  " + rl)  # Step 12: the round's line of the community starting plan
    return "\n".join(out)


# S303 (M1): a win that counts on the deck end ("Jonru's deck runs short at the R9 Refresh, so lead and hold to R9"),
# or a hold / wait until a Refresh
HOLD_RX = re.compile(r"\b(?:hold|holding|wait|waiting|stall|stalling|outlast|deny)\b", re.I)
REFRESH_RX = re.compile(r"\brefresh\b", re.I)


def deck_end_win(win) -> bool:
    """Does a win field count on the deck end (the deck clock): it names the deck running out, or a hold until a
    Refresh? S313 (P5): a deadline ("reach 40 before my deck runs out", "before the R9 Refresh") is a race, not a
    deck-end win: it is taken out first (DEADLINE_RX)."""
    if not isinstance(win, str) or not win.strip():
        return False
    win = DEADLINE_RX.sub(" ", win)
    return bool(DECK_END_RX.search(win) or (HOLD_RX.search(win) and REFRESH_RX.search(win)))


def hold_cause(snap: dict | None) -> str:
    """S313 (P1, g000p1 / g003p2: "the deck end no longer works for your win" while the enemy ran short first and the
    deck end then won the game): why a deck-end win's hold line turned on, by its cause (the rules: a seat whose deck
    runs short first loses at that Refresh; both short: mastery decides)."""
    ds = (snap or {}).get("deck_short") if isinstance(snap, dict) else None
    verdict = _clock_verdict(ds)
    if verdict == "you":
        return "the deck end no longer works for your win"
    if verdict == "both":
        return "you both run short at the same Refresh: mastery decides it"
    if verdict == "the enemy":
        if not deck_end_near(snap):
            # S318: far off, the deck end is not said as a way to win
            return f"behind on mastery, and the deck end is {_deck_end_away(snap)}"
        return "behind on mastery: the deck end still wins for you, but holding alone no longer fits"
    return "behind on mastery"


def hold_line(win, snap: dict | None) -> str | None:
    """S303 (M1): one line of live facts when the plan's win counts on the deck end and the deck clock no longer
    favours holding (the seat runs short first or with the enemy, or it is behind on mastery), else None. Facts,
    not an order. `snap`: a snapshot (its deck_short and lead). S313 (P1): the enemy short first and the seat behind:
    the deck end still wins (rules: the seat that must draw from an empty deck loses, whatever the mastery); only an
    End Phase at the win total and ahead comes before it, so holding alone no longer fits."""
    if not deck_end_win(win) or not isinstance(snap, dict):
        return None
    ds, lead = snap.get("deck_short"), snap.get("lead")
    verdict = _clock_verdict(ds)
    behind = isinstance(lead, int | float) and lead < 0
    a, b = (ds or {}).get("me"), (ds or {}).get("opp")
    if verdict == "the enemy" and not deck_end_near(snap):
        # S318 (why7: 10 of 24 plans counted on the enemy decking out; no game of 48 reached it): far off, the deck
        # end is not said as a way to win; the line says how far it is and what ends a game before it
        return (
            f"GAME PLAN: your win counts on the deck end, but it is {_deck_end_away(snap)} (the enemy short at the "
            f"R{b} Refresh); until then a game ends at an End Phase where a seat has the win total and leads"
            + (f"; you are behind by {_num_text(-lead)} on mastery" if behind else "")
        )
    if verdict is None and not behind:
        return None
    if verdict == "the enemy" and not behind:
        return None
    bits = []
    if verdict == "you":
        bits.append(f"you run short first (you at the R{a} Refresh, the enemy at R{b})" if b else "you run short first")
    elif verdict == "both":
        bits.append(f"you both run short at the R{a} Refresh")
    elif verdict == "the enemy":
        bits.append(f"the enemy runs short first (R{b})")
    if verdict == "the enemy" and behind:
        return (
            f"GAME PLAN: your win counts on the deck end; the enemy runs short first (R{b}): that Refresh wins for you "
            "whatever the mastery, unless the enemy reaches the win total and leads at an End Phase before it; you are "
            f"behind by {_num_text(-lead)} on mastery, so holding alone no longer fits"
        )
    if behind:
        bits.append(f"you are behind by {_num_text(-lead)} on mastery")
    return "GAME PLAN: your win counts on the deck end; the deck clock no longer favours holding: " + ", ".join(bits)


def hold_kind(win, snap: dict | None) -> str | None:
    """S318: which hold_line a snapshot gives, as one word (None: no line; "far": the deck end is far off; "turned":
    the clock or the lead no longer favours holding). A re-show is due when it turns to "turned" (not on "far": the far
    line is said with the plan, never as a change)."""
    line = hold_line(win, snap)
    if not line:
        return None
    return "far" if "but it is" in line and "behind by" not in line else "turned"


def _deck_end_away(snap: dict) -> str:
    """S318: "6 rounds away" (the enemy's short Refresh less the round), or "not near" when either is not known."""
    b, rnd = ((snap or {}).get("deck_short") or {}).get("opp"), (snap or {}).get("round")
    return f"{b - rnd} rounds away" if isinstance(b, int) and isinstance(rnd, int) else "not near"


def deck_end_near(snap: dict | None) -> bool:
    """S318: is the first Refresh a deck runs short at (the deck clock's actual counts) DECK_END_NEAR rounds away or
    fewer? False when the clock or the round is not known."""
    if not isinstance(snap, dict):
        return False
    ds, rnd = snap.get("deck_short"), snap.get("round")
    shorts = (
        [x for x in ((ds or {}).get("me"), (ds or {}).get("opp")) if isinstance(x, int)] if isinstance(ds, dict) else []
    )
    return bool(shorts) and isinstance(rnd, int) and min(shorts) - rnd <= DECK_END_NEAR


def _num_text(x) -> str:
    return str(int(x)) if isinstance(x, float) and x.is_integer() else str(x)


def check_block(book: PlanBook, now: dict | None, then: dict | None) -> str:
    """The round check's text (spec 2.2): the head with the version and the answer forms; the game plan's fields with
    the names resolved to current codes; the rules; SINCE the last check: enemy units new and gone, own units lost,
    the mastery lead, echo, the deck clock, the rule nudges of the rounds since."""
    now = now or {}
    rnd = now.get("round")
    out = [
        f'{CHECK_HEAD}R{rnd}, plan v{book.v}; put "plan keep" first in your next act, or "plan amend <field>: <text>" '
        '/ "plan rule <n>: <rule>" / "plan rule <n> off"):'
    ]
    g = book.game
    f = g.fields if g is not None else {}
    for k in ("win", "targets"):
        if f.get(k):
            out.append(f"  {k}: " + resolve_names(f[k], now, then))
    mid = [f"{k}: " + resolve_names(f[k], now, then) for k in ("carrier", "echo", "husks") if f.get(k)]
    if mid:
        out.append("  " + " | ".join(mid))
    if f.get("note"):
        out.append("  note: " + f["note"])
    if g is not None and g.rules:
        out.append("  rules: " + " | ".join(f"{r['n']} " + resolve_names(r["text"], now, then) for r in g.rules))
    if then:
        d = snap_diff(now, then)
        carriers = set(then.get("carriers") or [])

        def units(xs: dict, tag_carrier: bool = False) -> str:
            if not xs:
                return "none"
            return ", ".join(
                f"{c} {xs[c]}" + (" (carrier)" if tag_carrier and c in carriers else "")
                for c in sorted(xs, key=_code_order)
            )

        bits = [
            f"enemy new: {units(d['enemy_new'])}",
            f"enemy gone: {units(d['enemy_gone'])}",
            f"you lost: {units(d['own_lost'], True)}",
        ]
        lead = (
            f"mastery lead {_signed(now.get('lead'))} (R{then.get('round')} {_signed(then.get('lead'))})"
            if now.get("lead") is not None
            else None
        )
        echo = (
            f"echo you {now.get('echo_me')}, enemy {now.get('echo_opp')}"
            if now.get("echo_me") is not None or now.get("echo_opp") is not None
            else None
        )
        ck = _clock_text(now.get("deck_short"))
        if ck:
            was = _clock_text(then.get("deck_short"))
            ck = "deck clock: " + ck + (" (unchanged)" if was == ck else f" (was: {was})" if was else "")
        line2 = [x for x in (lead, echo, ck) if x]
        out.append(f"SINCE R{then.get('round')}: " + "; ".join(bits) + ";")
        if line2:
            out.append("  " + "; ".join(line2))
        lo, hi = then.get("round"), rnd
        nud = [
            x
            for x in book.nudges
            if isinstance(lo, int) and isinstance(hi, int) and isinstance(x.get("round"), int) and lo <= x["round"] < hi
        ]
        if nud:
            rounds = sorted({x["round"] for x in nud})
            out.append(
                f"  rule nudges in {', '.join(f'R{r}' for r in rounds)}: "
                + "; ".join(
                    f"rule {x['n']} at '{x.get('step')}'" + (" (sent again: overridden)" if x.get("overridden") else "")
                    for x in nud
                )
            )
    return "\n".join(out)


# ---------------------------------------------------------------------------------------------- the material
SHEET_MOVED = "YOUR SEEKER'S SHEET: it is in your first decision reply of the game; `combos sheet` shows it again."


def _skill_text(name: str, level=None) -> str:
    db()
    lv = ((_SKILLS or {}).get(str(name)) or {}).get("levels") or {}
    if not isinstance(lv, dict) or not lv:
        return ""
    if level is not None and str(level) in lv:
        return str(lv[str(level)])
    return str(lv[sorted(lv, key=lambda k: int(k) if str(k).isdigit() else 99)[0]])


def _cut(text: str, n: int) -> str:
    t = re.sub(r"\s+", " ", str(text or "")).strip()
    if len(t) <= n:
        return t
    cut = t[: n - 3].rsplit(" ", 1)[0]
    return cut + "..."


STAT_KEYS = (("accuracy", "ACC"), ("power_hit", "POW"), ("range", "RNG"), ("speed", "SPD"), ("defense", "DEF"))


def card_line(name: str, n: int | None = None, whole: bool = False) -> str:
    """One card as `plan material` lists it: copies, name, type, subtypes, rank, cost, a unit's stats, its printed text
    and skills (cut at CARD_TEXT_CAP characters, `rules <card>` gives it whole; `whole`: never cut)."""
    c = db().get(name)
    head = (f"{n}x " if n and n > 1 else "") + name
    if not c:
        return head + " (not in the card data)"
    meta = [str(c.get("card_type") or "?")]
    subs = c.get("subtypes")
    if isinstance(subs, list) and subs:
        meta.append("/".join(str(s) for s in subs))
    if c.get("rank"):
        meta.append(str(c["rank"]))
    if c.get("echo_cost") is not None:
        meta.append(f"{c['echo_cost']} echo")
    st = c.get("stats") or {}
    if st:
        parts = [("HP", st.get("health"))] + [(lab, st.get(k)) for k, lab in STAT_KEYS]
        if st.get("power_hit") is not None and st.get("power_graze") is not None:
            parts[2] = ("POW", f"{st['power_hit']}/{st['power_graze']}")
        meta.append(" ".join(f"{lab} {x}" for lab, x in parts if x is not None))
    body = []
    if c.get("ability_text"):
        body.append(str(c["ability_text"]))
    for s in c.get("skills") or []:
        if isinstance(s, dict) and s.get("name"):
            lv = s.get("level")
            nm = f"{s['name']}" + (f" {lv}" if lv and lv != 1 else "")
            t = _skill_text(s["name"], lv)
            body.append(f"{nm}: {t}" if t else nm)
    text = re.sub(r"\s+", " ", " | ".join(body)).strip()
    line = f"{head} ({', '.join(meta)})" + (f": {text}" if text else "")
    if len(line) > CARD_TEXT_CAP and not whole:
        line = _cut(line, CARD_TEXT_CAP) + " (`rules`)"
    return line


def list_lines(cards: dict) -> list[str]:
    """A deck list {card: copies} as lines, sorted by name (the order of the deck is never shown)."""
    return ["  " + card_line(k, cards[k]) for k in sorted(cards, key=str.lower)]


def material_text(
    *,
    own: dict | None,
    own_seeker: str | None,
    own_legacy: str | None,
    own_note: str,
    enemy: dict | None,
    enemy_seeker: str | None,
    enemy_legacy: str | None,
    enemy_why: str | None,
    threats_text: str | None,
    sheet: str | None,
    lessons: bool,
    part: str | None = None,
    table: str | None = None,
) -> str:
    """`plan material` (`part`: mine / enemy / threats / table, or all): what a player has when they sit down. The
    Seeker's sheet is not in it (2026-12-24: it is in the seat's first decision reply); the `sheet` argument is
    taken and ignored (an older caller), part `sheet` says where the sheet is. The Seekers' and Legacies' lines are
    whole; a deck card's line is cut at CARD_TEXT_CAP."""
    out: list = []
    if part in (None, "mine"):
        n = sum(own.values()) if own else 0
        out.append(
            f"YOUR DECK: {own_seeker or '?'} with {own_legacy or '?'}"
            + (f"; {n} cards ({own_note}), sorted by name:" if own else f"; your list is not known here ({own_note})")
        )
        for nm in (own_seeker, own_legacy):
            if nm and nm in db():
                out.append("  " + card_line(nm, whole=True))
        if own:
            out += list_lines(own)
    if part in (None, "enemy"):
        n = sum(enemy.values()) if enemy else 0
        out.append(
            f"THE ENEMY'S DECK: {enemy_seeker or '?'} with {enemy_legacy or '?'}"
            + (
                f"; its {n}-card starting list (public; never its order, its hand or a face-down card), sorted by "
                "name:"
                if enemy
                else f"; its list is not known ({enemy_why or 'an imported deck'}); its Seeker and Legacy only"
            )
        )
        for nm in (enemy_seeker, enemy_legacy):
            if nm and nm in db():
                out.append("  " + card_line(nm, whole=True))
        if enemy:
            out += list_lines(enemy)
    if part in (None, "threats") and threats_text:
        out.append(str(threats_text))
    if part == "sheet":
        # (2026-12-24) the sheet left the material: it is in the seat's first decision reply, and `combos` shows it
        out.append(SHEET_MOVED)
    if part in (None, "table") and table:
        out.append(table)
    if part is None:
        out.append(
            "Write: `plan setup ...` (your first decision) and `plan game ...` (your first deploy decision); `plan help`"
            " gives the forms."
        )
    return "\n".join(out)


def cards_by_effect(threats_mod, enemy: dict, legacy: dict | None, lookups: bool) -> str | None:
    """The enemy's starting list by threats.py's effect classes: per class the cards with their printed copies (no
    card text: the list above holds it), then its Legacy when a class holds one; the empty classes in one line."""
    deck = {"piles": True, "standard": True, "reuse": []}
    deck["cards"] = [{"card": k, "n": n, "left": n} for k, n in sorted(enemy.items())]
    sr = threats_mod.sources(deck, {"opp": {"legacy": legacy}} if isinstance(legacy, dict) else {})
    out = [
        "ITS CARDS BY EFFECT (its starting list, printed copies; the texts are above"
        + ("; `threats deck` counts what is left during the game" if lookups else "")
        + "):"
    ]
    empty = []
    for key, label in threats_mod.CLASSES:
        names, seen = [], set()
        for s in sorted(sr["classes"].get(key) or [], key=lambda s: (s.get("kind") != "deck", s.get("card"))):
            card = str(s.get("card"))
            if card in seen:
                continue
            seen.add(card)
            if s.get("kind") == "deck":
                names.append(f"{card} x{enemy.get(card, s.get('left') or 0)}")
            elif s.get("kind") == "legacy":
                names.append(f"its Legacy's {card}")
            elif s.get("kind") == "seeker":
                names.append(f"its Seeker ({card})")
        if names:
            out.append(f"- {label}: " + ", ".join(names))
        else:
            empty.append(label)
    if empty:
        out.append("- none for: " + ", ".join(empty))
    amp = sorted({str(s.get("card")) for s in sr.get("amp") or [] if s.get("kind") == "deck"})
    if amp:
        out.append("- spell damage raised by: " + ", ".join(f"{c} x{enemy.get(c, 0)}" for c in amp))
    return "\n".join(out)


def table_text(v: dict | None) -> str | None:
    """What the table shows now, from the seat's view: the round and phase, the mastery to win, echo, deck and hand
    sizes, the initiative, the terrain pieces and husks placed. None without a view."""
    if not isinstance(v, dict) or not v:
        return None
    me, op = v.get("me") or {}, v.get("opp") or {}
    ini = v.get("initiative")
    ini_t = "you" if ini and ini == me.get("seat") else ("the enemy" if ini and ini == op.get("seat") else "?")
    ter = [str(t.get("name")) for t in v.get("terrain") or [] if isinstance(t, dict)]
    husks = v.get("husks") or []
    return (
        f"THE TABLE NOW (R{v.get('round')} {v.get('phase')}): mastery to win {v.get('win_at')}; echo you "
        f"{me.get('echo')}, enemy {op.get('echo')}; deck you {me.get('deck')}, enemy {op.get('deck')}; hand you "
        f"{len(me.get('hand') or [])}, enemy {op.get('hand_size')}; initiative {ini_t}; terrain placed: "
        + (", ".join(ter) if ter else "none")
        + f"; husks placed: {len(husks) if isinstance(husks, list) else '?'}."
    )


# ---------------------------------------------------------------------------------------------- the lessons
def clean_text(text: str) -> str:
    """A lesson's text as stored and shown: every run of whitespace or control characters one space (a lesson can
    never make a line of its own in a reply)."""
    return re.sub(r"[\s\x00-\x1f\x7f-\x9f\u2028\u2029]+", " ", str(text or "")).strip()


def _first_words() -> set:
    """The first word of every card name (a unit code followed by one of them is still a unit code: "M3 Griza")."""
    return {_norm(n).split()[0].rstrip(",") for n in db() if n.split()}


def check_lesson(text: str, allowed: set | None) -> str | None:
    """The reason a lesson is refused, or None: over its cap, a seed number, a unit code, a card in neither list."""
    t = clean_text(text)
    if not t:
        return "no text (`lessons write <text>`)"
    if len(t) > LESSON_CAP:
        return f"{len(t):,} characters, over the cap of {LESSON_CAP} (write it shorter)"
    m = SEED_RX.search(t)
    if m:
        return f"it names a seed ({m.group(0)!r}): write what decided the game by effects and situations"
    for m in UNIT_CODE_RX.finditer(t):
        nxt = m.group(1)
        if nxt and nxt not in _first_words():
            continue  # a proper name follows ("the M1 Garand"): not a unit code
        code = m.group(0).split()[0]
        return f"it names a unit code ({code}): codes change every game; name the card or the effect"
    bad = foreign_cards(t, allowed)
    if bad:
        return (
            f"{', '.join(bad)} "
            + ("is a card" if len(bad) == 1 else "are cards")
            + " in neither deck list; if you mean the words, write them in lower case"
        )
    refusals, _ = card_check(t)
    if refusals:
        return str(refusals[0])
    return None


# the card fact check (card_facts.check, package F): None reads card_facts.py when it is installed; a test sets its
# own function here
CARD_CHECK = None


def card_check(text: str) -> tuple[list, int]:
    """(the card facts `text` gets wrong, how many it checked): card_facts.check, or ([], 0) while card_facts.py is
    not installed (nothing is refused then)."""
    fn = CARD_CHECK
    if fn is None:
        mod = _card_facts_module()
        fn = getattr(mod, "check", None) if mod is not None else None
    if fn is None:
        return [], 0
    try:
        refusals, n = fn(str(text or ""))
    except Exception:  # noqa: BLE001 (a broken checker never blocks a note)
        return [], 0
    return list(refusals or []), int(n or 0)


def lesson_checked(text: str) -> int:
    """How many card facts of a lesson were checked (stored on the entry as `checked`)."""
    return card_check(clean_text(text))[1]


def checked_line(n: int) -> str:
    """The write's reply line on the card facts (spec 2.6)."""
    return f"checked {n} card fact{'s' if n != 1 else ''}; the rest is not checkable here"


def matchup_key(mine: str, enemy: str) -> str:
    """The key a note was stored under before 2026-12-24 (one per side): still read, never written."""
    return f"{mine}_vs_{enemy}"


def pair_key(a: str, b: str) -> str:
    """(2026-12-24) the key of a matchup's notes from both sides: the two Seeker keys sorted, joined by "~"."""
    return "~".join(sorted((str(a), str(b))))


def read_keys(mine: str, enemy: str) -> list[str]:
    """The keys a matchup is read from: the pair key, then both legacy keys (a mirror has one)."""
    return list(dict.fromkeys([pair_key(mine, enemy), matchup_key(mine, enemy), matchup_key(enemy, mine)]))


def side_of(e: dict) -> str | None:
    """The Seeker key of the side that wrote a note: its `side`, else its `my_seeker` (a legacy note)."""
    if not isinstance(e, dict):
        return None
    s = e.get("side") or e.get("my_seeker")
    return str(s) if s else None


def _framed(e: dict, mine: str | None) -> dict:
    """A note as seen from `mine`'s side, for the deck comparisons: a note of the other side has its two decks
    swapped (its my_deck is this seat's enemy's)."""
    s = side_of(e)
    if not isinstance(e, dict) or mine is None or s is None or s == mine:
        return e
    return {**e, "my_deck": e.get("enemy_deck"), "enemy_deck": e.get("my_deck")}


# ---------------------------------------------------------------------------------------------- the decks of a note
# Each note records a short fingerprint of both decks of its game ({"hash", "cards"}, or None when that list was not
# known: an imported enemy deck, a connector started after setup, a note from before decks were recorded or imported).
# `lessons` then shows the notes of the same two Seekers in a fixed order, no query of any kind (the owner: it must not
# grow into a search database): first those of the same two decks, then the rest, each of those marked.
FP_HEX = 10  # hex digits of the fingerprint's hash (sha256 of the sorted "name<TAB>copies" lines)
MARK_OTHER = "(another deck: weigh it against the cards in play)"
MARK_UNRECORDED = "(deck not recorded)"
MARK_NOW_UNKNOWN = "(this game's deck is not known: weigh it against the cards in play)"


def deck_fingerprint(cards: dict | None) -> dict | None:
    """A deck list {card: copies} as {"hash": 10 hex digits, "cards": copies in all}: the same whatever the order; the
    Seeker and Legacy cards are left out (a standard list holds them, the game keeps them apart from the deck). None
    for no list, and for a list with a count that is not a whole number (a bool, a float, a text)."""
    if not isinstance(cards, dict) or any(type(n) is not int for n in cards.values()):
        return None
    known = db()
    rows = sorted(
        (str(k), n)
        for k, n in cards.items()
        if n > 0 and (known.get(str(k)) or {}).get("card_type") not in ("seeker", "legacy")
    )
    if not rows:
        return None
    blob = "\n".join(f"{k}\t{n}" for k, n in rows).encode("utf-8")
    return {"hash": hashlib.sha256(blob).hexdigest()[:FP_HEX], "cards": sum(n for _, n in rows)}


def _deck(e: dict, side: str) -> dict | None:
    """An entry's fingerprint of one side ("my_deck" / "enemy_deck"), or None when it has none of the right shape."""
    d = e.get(side) if isinstance(e, dict) else None
    if isinstance(d, dict) and isinstance(d.get("hash"), str) and type(d.get("cards")) is int:
        return {"hash": d["hash"], "cards": d["cards"]}
    return None


def deck_group(e: dict, my_deck: dict | None, enemy_deck: dict | None) -> tuple[int, str | None]:
    """(1, None) for a note of the same two decks as this game's (both known on both sides and equal); else (2, its
    mark): another deck when a side known on both differs, else not recorded when the note lacks a side, else this
    game's deck not known."""
    now = (deck_fingerprint_shape(my_deck), deck_fingerprint_shape(enemy_deck))
    then = (_deck(e, "my_deck"), _deck(e, "enemy_deck"))
    if all(now) and now == then:
        return 1, None
    if any(a is not None and b is not None and a != b for a, b in zip(now, then, strict=True)):
        return 2, MARK_OTHER
    if not all(then):
        return 2, MARK_UNRECORDED
    return 2, MARK_NOW_UNKNOWN


def in_ask(e: dict, my_deck: dict | None, enemy_deck: dict | None) -> bool:
    """A note a consolidation may merge (it never mixes decks): on each side the note records no deck, or this game's
    deck (known). So: this game's group 1, and the notes with a side not recorded where the other side, if recorded,
    is this game's. A note recorded with another deck, or with a deck where this game's is not known, is never in."""
    now = (deck_fingerprint_shape(my_deck), deck_fingerprint_shape(enemy_deck))
    then = (_deck(e, "my_deck"), _deck(e, "enemy_deck"))
    return all(t is None or t == n for n, t in zip(now, then, strict=True))  # t == n: n is known


def deck_fingerprint_shape(d) -> dict | None:
    """A fingerprint as given (this game's), checked like a stored one."""
    return _deck({"x": d}, "x")


def shared_decks(rows: list) -> tuple[dict | None, dict | None]:
    """Each side's fingerprint when every one of `rows` recorded the same one on that side, else None for that side
    (a consolidated note keeps a deck only when all the notes it merges shared it)."""
    out = []
    for side in ("my_deck", "enemy_deck"):
        ds = [_deck(e, side) for e in rows]
        out.append(ds[0] if ds and all(d == ds[0] for d in ds) else None)
    return out[0], out[1]


# ---------------------------------------------------------------------------------------------- the lessons file
# Several connectors (two seats in one host, or several hosts) may read and write one file at once: every read and
# write holds a lock file (<file>.lock, made with O_EXCL: the same on Windows and macOS) and each writer writes its own
# temp file, then replaces the file; a replace or read refused by another process's open handle is tried again.
_THREAD_LOCK = threading.Lock()


class LessonsBusy(Exception):
    """The lock could not be taken in LOCK_WAIT_S."""


@contextlib.contextmanager
def _file_lock(p: Path):
    lock = p.with_name(p.name + ".lock")
    lock.parent.mkdir(parents=True, exist_ok=True)
    t_end = time.monotonic() + LOCK_WAIT_S
    if not _THREAD_LOCK.acquire(timeout=LOCK_WAIT_S):
        raise LessonsBusy()
    try:
        while True:
            try:
                fd = os.open(str(lock), os.O_CREAT | os.O_EXCL | os.O_WRONLY)
                break
            except FileExistsError:
                try:
                    if time.time() - lock.stat().st_mtime > LOCK_STALE_S:
                        lock.unlink()  # a crashed writer's lock
                        continue
                except OSError:
                    pass
            except PermissionError:
                pass  # Windows: the lock file is being deleted by its holder
            if time.monotonic() > t_end:
                raise LessonsBusy()
            time.sleep(0.01 + random.random() * 0.02)
        try:
            os.write(fd, str(os.getpid()).encode())
            os.close(fd)
            yield
        finally:
            for _ in range(200):
                try:
                    lock.unlink()
                    break
                except FileNotFoundError:
                    break
                except PermissionError:
                    time.sleep(0.01)
    finally:
        _THREAD_LOCK.release()


def _temp_path(p: Path) -> Path:
    """A temp file of this writer's own (process, thread, a random part): two writers never share one."""
    return p.with_name(f"{p.name}.{os.getpid()}.{threading.get_ident()}.{uuid.uuid4().hex[:8]}.tmp")


def _retry(fn, tries: int = 100):
    """fn(), tried again while another process's handle refuses it (PermissionError on Windows)."""
    for i in range(tries):
        try:
            return fn()
        except PermissionError:
            if i == tries - 1:
                raise
            time.sleep(0.01 + random.random() * 0.02)
    return None


def _read(p: Path) -> dict:
    """The file as read (no lock): {"matchups": {}} when missing, with "broken" when it is not lessons JSON."""
    try:
        data = json.loads(_retry(lambda: p.read_text(encoding="utf-8")))
    except FileNotFoundError:
        return {"matchups": {}}
    except (OSError, ValueError):
        return {"matchups": {}, "broken": True}
    if not isinstance(data, dict) or not isinstance(data.get("matchups"), dict):
        return {"matchups": {}, "broken": True}
    return data


def _shape_ok(data: dict) -> bool:
    """Every matchup a list of entries, every entry an object with a text, and the archive (when there is one) a list
    of objects: the file can be written back."""
    arch = data.get("archive", [])
    return (
        isinstance(arch, list)
        and all(isinstance(a, dict) for a in arch)
        and all(
            isinstance(rows, list) and all(isinstance(e, dict) and isinstance(e.get("text"), str) for e in rows)
            for rows in (data.get("matchups") or {}).values()
        )
    )


def _write_back(p: Path, data: dict) -> None:
    """The whole file written to this writer's own temp file, then put in place (held by the caller's lock)."""
    tmp = _temp_path(p)
    try:
        tmp.write_text(json.dumps(data, indent=1, ensure_ascii=False) + "\n", encoding="utf-8", newline="\n")
        _retry(lambda: os.replace(tmp, p))
    finally:
        with contextlib.suppress(OSError):
            tmp.unlink()


def load_lessons(path: Path | None = None) -> dict:
    """The lessons file: {"about", "matchups": {"<mine>_vs_<enemy>": [entry]}}; an empty one when it is missing, with
    "broken" when it cannot be read as lessons (a broken file is never overwritten: add_lesson refuses), with "busy"
    when another writer held it too long. Read under the file's lock."""
    p = Path(path) if path else lessons_path()
    try:
        with _file_lock(p):
            return _read(p)
    except LessonsBusy:
        return {"matchups": {}, "busy": True}
    except OSError:
        return _read(p)  # the lock cannot be made (a read-only folder): the file as it is


FILE_ABOUT = (
    "The agent's lessons per matchup (docs/dev/agent_game_plan.md). Local data: never in the repository. Keys: "
    "<seeker>~<seeker> (both sides of a matchup, sorted; older files: <mine>_vs_<enemy>, still read). Each entry: "
    "date, seekers, side (the writer's Seeker), opponent (agent or human), result, score, round, text, source, "
    "checked (card facts checked), the two decks' fingerprints (my_deck, enemy_deck: a hash and the card count, or "
    "null when not known); a consolidated note also games, results, by_side, sides, sources. archive: notes "
    "replaced by a consolidation, never shown."
)


def add_lesson(entry: dict, path: Path | None = None, replace: dict | None = None) -> str | None:
    """Adds `entry` under its matchup (in place of `replace`, this game's earlier entry, when it is still there);
    None when stored and read back from the file, else why not (the file is broken, busy or cannot be written)."""
    p = Path(path) if path else lessons_path()
    key = pair_key(entry["my_seeker"], entry["enemy_seeker"])
    try:
        with _file_lock(p):
            data = _read(p)
            if data.get("broken") or not _shape_ok(data):
                return f"the lessons file {p.name} cannot be read as lessons; it is left as it is"
            data["about"] = FILE_ABOUT
            if replace is not None:
                for k in read_keys(entry["my_seeker"], entry["enemy_seeker"]):
                    old = data["matchups"].get(k)
                    if isinstance(old, list) and replace in old:
                        old.remove(replace)
                        break
            rows = data["matchups"].setdefault(key, [])
            rows.append(entry)
            _write_back(p, data)
            back = _read(p)
            if entry not in (back.get("matchups") or {}).get(key, []):
                return "the lessons file did not keep the entry; nothing stored"
    except LessonsBusy:
        return "the lessons file is busy (another connector is writing it); nothing stored, try again"
    except OSError as e:
        return f"the lessons file cannot be written ({type(e).__name__})"
    return None


def make_entry(
    text: str,
    mine: str,
    enemy: str,
    *,
    result=None,
    score=None,
    rnd=None,
    source="game",
    my_deck: dict | None = None,
    enemy_deck: dict | None = None,
    side: str | None = None,
    opponent: str | None = None,
    checked: int | None = None,
) -> dict:
    """One note as stored; `my_deck` / `enemy_deck`: the two decks' fingerprints (deck_fingerprint), None when not
    known (always both keys in a new note; a note of an older file has neither and reads as not recorded). `side`:
    the writer's Seeker key (default `mine`); `opponent`: "agent" (a two-seat game) or "human" (a mod game), None
    when not said; `checked`: the card facts checked (card_check), None when not counted."""
    return {
        "date": datetime.date.today().isoformat(),
        "my_seeker": mine,
        "enemy_seeker": enemy,
        "side": side or mine,
        "opponent": opponent,
        "result": result,
        "score": score,
        "round": rnd,
        "text": clean_text(text),
        "source": source,
        "checked": checked,
        "my_deck": deck_fingerprint_shape(my_deck),
        "enemy_deck": deck_fingerprint_shape(enemy_deck),
    }


RELIC_MARK = "(relic: only if claimed)"
VS_AGENT = "(vs an agent)"
BID_NOTE_RX = re.compile(r"\bsetup[- ]bids?\b|\bbid\w*\b[^.;:]*\bcorner|\bcorner\b[^.;:]*\bbid", re.I)
# S298: the hardcoded setup-bid fact is gone: the bid's measured fact is a note of the mined store, shown at the bid


def relic_marked(text: str) -> str:
    """`text` with each relic it names (card_type relic) followed once by RELIC_MARK (the stored text is unchanged:
    the mark is made when a note is shown)."""
    t = _norm(text)
    relics = [n for n in card_names_in(t) if (db().get(n) or {}).get("card_type") == "relic"]
    for n in relics:
        m = re.search(rf"(?<![\w'-]){re.escape(_norm(n))}(?![\w'-])", t)
        if m and not t[m.end() :].lstrip().startswith("(relic"):
            t = t[: m.end()] + " " + RELIC_MARK + t[m.end() :]
    return t


def _wl(r: dict) -> str:
    """{"win", "loss", "draw", "unknown"} as "W-L" (with "-D" when there are draws, ", N unknown" when some are)."""
    s = f"{r.get('win', 0)}-{r.get('loss', 0)}" + (f"-{r['draw']}" if r.get("draw") else "")
    return s + (f", {r['unknown']} unknown" if r.get("unknown") else "")


def provenance(e: dict, mine: str | None = None) -> str | None:
    """A consolidated note's head part: "consolidated: 4 games, 0-4, auric side" (games and results per side as
    stored), "consolidated: results not recorded" for one stored before the counts; None for a game note."""
    if e.get("source") != "consolidated":
        return None
    games, by_side = e.get("games"), e.get("by_side")
    if type(games) is not int:
        return "consolidated: results not recorded"
    head = f"consolidated: {games} game{'s' if games != 1 else ''}"
    if isinstance(by_side, dict) and by_side:
        parts = [f"{_wl(r)}, {s} side" for s, r in sorted(by_side.items()) if isinstance(r, dict)]
        head += ", " + "; ".join(parts)
    elif isinstance(e.get("results"), dict):
        head += ", " + _wl(e["results"])
    if e.get("unrecorded"):
        head += f"; +{e['unrecorded']} older notes without results"
    return head


def _entry_line(
    e: dict, mark: str | None = None, mine: str | None = None, live: bool = False, number: int | None = None
) -> str:
    """One note's line: `- [<whose side>, date, result score, R<n> | consolidated: ...] (deck mark) text`, the relics
    marked; with `mine` the side is said ("your side" / "<seeker> side"); `live`: a note of a game against an agent
    is marked (vs an agent); `number`: the ask's "[n]"."""
    head = []
    s = side_of(e)
    if mine is not None and s:
        head.append("your side" if s == mine else f"{s} side")
    head.append(str(e.get("date") or "?"))
    prov = provenance(e, mine)
    if prov:
        head.append(prov)
    else:
        if e.get("result"):
            head.append(str(e["result"]) + (f" {e['score']}" if e.get("score") else ""))
        if e.get("round") is not None:
            head.append(f"R{e['round']}")
    # one line whatever the file holds; a text starting like a line of its own ("- [", "[") loses those marks
    text = relic_marked(re.sub(r"^[\s\-\[\]*>#]+", "", clean_text(e.get("text"))))
    marks = " ".join(x for x in (mark, VS_AGENT if live and e.get("opponent") == "agent" else None) if x)
    lead = f"- [{number}] " if number is not None else "- "
    return clean_text(f"{lead}[{', '.join(head)}] " + (f"{marks} " if marks else "") + text)


def _valid_rows(rows) -> list[tuple[int, dict]]:
    """(index in the stored list, entry) of every entry of the right shape (rows of another shape are skipped)."""
    if not isinstance(rows, list):
        return []
    return [(i, e) for i, e in enumerate(rows) if isinstance(e, dict) and isinstance(e.get("text"), str)]


def _newest_first(pairs: list, mine: str | None = None) -> list:
    """By date, and within a date the later entry in the file first. With `mine` (both sides' notes pooled), the
    notes of one date alternate between the two sides, newest of each first, `mine`'s side first."""
    if mine is None:
        return sorted(pairs, key=lambda ie: (str(ie[1].get("date") or ""), ie[0]), reverse=True)
    rank: dict = {}
    seen: dict = {}
    for i, e in sorted(pairs, key=lambda ie: (str(ie[1].get("date") or ""), ie[0]), reverse=True):
        k = (str(e.get("date") or ""), side_of(e))
        seen[k] = seen.get(k, 0) + 1
        rank[i] = seen[k]  # 1: the newest of its side on that date
    return sorted(
        pairs,
        key=lambda ie: (str(ie[1].get("date") or ""), -rank[ie[0]], side_of(ie[1]) in (mine, None), ie[0]),
        reverse=True,
    )


def _side_counts(entries: list, mine: str) -> tuple[int, int]:
    ours = sum(1 for e in entries if side_of(e) in (mine, None))
    return ours, len(entries) - ours


def _lessons_head(mine: str, enemy: str, same: int, other: int, ours: int | None = None, theirs: int = 0) -> str:
    sides = ""
    if ours is not None:
        n = ours + theirs
        sides = (
            f"both sides of this matchup; {n} note{'s' if n != 1 else ''}: {ours} from your side ({mine}), {theirs} "
            f"from the {enemy} side; "
        )
    return (
        f"LESSONS for {mine} vs {enemy} ({sides}{same} with these two decks, then {other} with another or unrecorded "
        "deck; newest first in each; notes from earlier games, to weigh, not orders):"
    )


def _lessons_footer(k: int) -> str:
    # not "older": the groups put a newer note of another deck after an older one of these decks
    return f"(+{k} lesson{'s' if k != 1 else ''} not shown: the cap is {LESSONS_SHOWN_CAP:,} characters)"


def _hidden_footer(k: int) -> str:
    return f"(+{k} not shown: a card fact in {'them' if k != 1 else 'it'} is wrong)"


def render_lessons(
    mine: str,
    enemy: str,
    rows,
    my_deck: dict | None = None,
    enemy_deck: dict | None = None,
    live: bool = False,
) -> tuple[str, dict]:
    """`lessons` over a matchup's stored rows from both sides (matchup_rows), in the fixed order: the notes of this
    game's two decks (each note's decks read from its writer's side), newest first, then every other (another deck,
    or one not recorded: each line marked), newest first. Each line says whose side wrote it; relics are marked; a
    note whose card facts are wrong (card_check) is left out, counted in a footer. A FACT line follows when a shown
    note names the setup bid. The whole reply at most LESSONS_SHOWN_CAP characters: it stops at the first entry that
    does not fit and counts those left out (never deleted from the file). (text, {"pair", "same": [index], "other":
    [index], "left", "hidden", "in_file", "sides": {seeker: shown}, "shown": [{date, side, source}]}): the indices are
    the shown entries' places in `rows`. Room for the footers is held only when something is left out."""
    pairs = _valid_rows(rows)
    info: dict = {
        "pair": pair_key(mine, enemy),
        "same": [],
        "other": [],
        "left": 0,
        "hidden": 0,
        "in_file": len(pairs),
        "sides": {},
        "shown": [],
    }
    if not pairs:
        return f"LESSONS: none stored yet for {mine} vs {enemy}.", info
    groups: dict = {1: [], 2: []}
    for i, e in _newest_first(pairs, mine):
        if card_check(e.get("text"))[0]:
            info["hidden"] += 1
            continue
        g, mark = deck_group(_framed(e, mine), my_deck, enemy_deck)
        groups[g].append((g, i, e, _entry_line(e, mark, mine, live)))
    hidden = [_hidden_footer(info["hidden"])] if info["hidden"] else []

    def size_of(lines: list, entries: list) -> int:
        a = sum(1 for g, *_ in entries if g == 1)
        ours, theirs = _side_counts([e for _, _, e, _ in entries], mine)
        head = _lessons_head(mine, enemy, a, len(entries) - a, ours, theirs)
        return len(head) + sum(1 + len(x) for x in [*lines, *hidden])

    order = groups[1] + groups[2]
    whole = size_of([ln for *_, ln in order], order)
    if whole > LESSONS_SHOWN_CAP:
        # fix round (review content #5): the cap cuts this matchup: within each group, consolidated notes before
        # single-game notes, the seat's own side first (a seat keeps its own side's consolidated notes)
        def rank(row):
            _g, _i, e, _ln = row
            return (e.get("source") != "consolidated", side_of(e) not in (mine, None))

        order = sorted(groups[1], key=rank) + sorted(groups[2], key=rank)
    reserve = 0 if whole <= LESSONS_SHOWN_CAP else len(_lessons_footer(len(order))) + 1
    kept: list = []
    for row in order:
        trial = [*kept, row]
        if size_of([r[3] for r in trial], trial) + reserve > LESSONS_SHOWN_CAP:
            break
        kept.append(row)
    for g, i, e, _ in kept:
        info["same" if g == 1 else "other"].append(i)
        s = side_of(e) or "?"
        info["sides"][s] = info["sides"].get(s, 0) + 1
        info["shown"].append({"date": e.get("date"), "side": side_of(e), "source": e.get("source")})
    info["left"] = len(order) - len(kept)
    ours, theirs = _side_counts([e for _, _, e, _ in kept], mine)
    out = [_lessons_head(mine, enemy, len(info["same"]), len(info["other"]), ours, theirs), *[r[3] for r in kept]]
    if info["left"]:
        out.append(_lessons_footer(info["left"]))
    out += hidden
    return "\n".join(out), info


def pooled_rows(data: dict, mine: str, enemy: str) -> list:
    """A matchup's notes from both sides: both legacy keys' rows (older, first), then the pair key's."""
    m = data.get("matchups") or {}
    keys = read_keys(mine, enemy)
    out: list = []
    for k in [*keys[1:], keys[0]]:
        rows = m.get(k)
        if isinstance(rows, list):
            out += rows
    return out


def matchup_rows(mine: str, enemy: str, path: Path | None = None) -> tuple[list | None, str | None]:
    """(the matchup's stored rows from both sides, pooled_rows; None) or (None, the reply when the file is busy or
    broken)."""
    data = load_lessons(path)
    if data.get("busy"):
        return None, "lessons: the lessons file is busy (another connector is writing it); try again"
    if data.get("broken"):
        return None, "lessons: the lessons file cannot be read"
    return pooled_rows(data, mine, enemy), None


def lessons_view(
    mine: str | None,
    enemy: str | None,
    path: Path | None = None,
    my_deck: dict | None = None,
    enemy_deck: dict | None = None,
    live: bool = False,
) -> tuple[str, dict | None]:
    """`lessons` (render_lessons over both sides' rows of this matchup; another Seeker pair's notes are never shown,
    nor the archive): (text, what was shown, or None when nothing was read). `live`: a mod game (notes from games
    against an agent are marked)."""
    if not mine or not enemy:
        return "lessons: the two Seekers are not known yet; call wait first", None
    rows, why = matchup_rows(mine, enemy, path)
    if rows is None:
        return str(why), None
    return render_lessons(mine, enemy, rows, my_deck, enemy_deck, live)


def lessons_text(
    mine: str | None,
    enemy: str | None,
    path: Path | None = None,
    my_deck: dict | None = None,
    enemy_deck: dict | None = None,
    live: bool = False,
) -> str:
    """`lessons`: lessons_view's text."""
    return lessons_view(mine, enemy, path, my_deck, enemy_deck, live)[0]


# ---------------------------------------------------------------------------------------------- consolidation
# A consolidation never mixes decks. The notes it may merge (in_ask, each note's decks read from its writer's side):
# this game's two decks, and notes with a deck not recorded. When a `lessons write` leaves those notes over what
# `lessons` shows, its reply asks once for `lessons consolidate <text>`, showing the newest ASK_SHOW_MAX of them,
# numbered [1]..[15] with their side and result: at most CONSOLIDATE_MAX notes, one per line, each ending with the
# numbers of the notes it comes from ([1,3]), each passing a written note's checks, together fitting what `lessons`
# shows. They replace the notes the ask showed; those go to the file's "archive" (never shown, never deleted); every
# other note (another deck's, an older one the ask did not show, one another connector added since) is kept. A
# consolidated note records its games, results (per side), sides and sources.
CONSOLIDATE_MAX = 6  # notes a consolidation holds (six of about 350 characters fill the shown cap)
ASK_SHOW_MAX = 15  # notes one ask shows (and a consolidation replaces); older ones wait for a later game's ask
ASK_LINE_MAX = 700  # one note's line in the ask at most (a stored note is at most 600 characters plus its head)
ASK_MAX_CHARS = 11_500  # the whole ask at most: its head and ASK_SHOW_MAX lines of ASK_LINE_MAX
CONSOLIDATE_ASK_HEAD = "LESSONS: this matchup's notes no longer fit in what `lessons` shows"
SOURCES_RX = re.compile(r"\s*\[\s*(\d+(?:\s*,\s*\d+)*)\s*\]\s*[.;]?\s*$")
# the longest head part a consolidated note can be shown with (for the fit check)
PROV_ROOM = len("consolidated: 99 games, 99-99-9, 9 unknown, thundersteps side; 99-99-9, 9 unknown, thundersteps side")


def _ask_rows(rows, my_deck: dict | None, enemy_deck: dict | None, mine: str | None = None) -> list:
    """The stored rows a consolidation may merge (in_ask, from `mine`'s side), as (index, entry), newest first. A note
    `lessons` hides (a card fact in it is wrong: card_check) is not among them (fix round, review content #3: carried
    into a consolidation it would refuse the whole consolidation)."""
    return [
        (i, e)
        for i, e in _newest_first(_valid_rows(rows), mine)
        if in_ask(_framed(e, mine), my_deck, enemy_deck) and not card_check(e.get("text"))[0]
    ]


def ask_needed(mine: str, enemy: str, rows, my_deck: dict | None = None, enemy_deck: dict | None = None) -> bool:
    """The notes a consolidation may merge (in_ask), shown as `lessons` would show them alone, leave some out."""
    mergeable = [e for _, e in _ask_rows(rows, my_deck, enemy_deck, mine)]
    return render_lessons(mine, enemy, mergeable, my_deck, enemy_deck)[1]["left"] > 0


def ask_text(mine: str, enemy: str, rows, my_deck: dict | None = None, enemy_deck: dict | None = None) -> tuple:
    """The ask added to the write's reply: (text, the entries it shows: the newest ASK_SHOW_MAX of the notes a
    consolidation may merge, numbered [1].. with their side and result, each with its deck mark; how many older ones
    it leaves for a later consolidation)."""
    pairs = _ask_rows(rows, my_deck, enemy_deck, mine)
    shown, left = pairs[:ASK_SHOW_MAX], max(0, len(pairs) - ASK_SHOW_MAX)
    lines = [
        _entry_line(e, deck_group(_framed(e, mine), my_deck, enemy_deck)[1], mine, number=k)
        for k, (_, e) in enumerate(shown, 1)
    ]
    lines = [ln if len(ln) <= ASK_LINE_MAX else ln[: ASK_LINE_MAX - 3] + "..." for ln in lines]
    head = (
        f"{CONSOLIDATE_ASK_HEAD} ({LESSONS_SHOWN_CAP:,} characters; the last in this order are left out). Rewrite "
        f"them once, now: `lessons consolidate <text>`, at most {CONSOLIDATE_MAX} notes, one per line, each by effect "
        "and situation, each ending with the numbers of the notes it comes from, as [1,3]; where notes disagree, keep "
        f"both sides; never name a seed or a game. Each note up to {LESSON_CAP} characters, all of them together "
        "within what `lessons` shows. They replace the notes below, which are kept in the file's archive (never "
        "shown); notes of another deck are not among them and stay. If you do not, nothing breaks: the last in this "
        "order stay unshown. "
        + (
            f"{left} older note{'s' if left != 1 else ''} of these decks stay for a later consolidation. "
            if left
            else ""
        )
        + f"The {len(lines)} newest notes of {mine} vs {enemy} (both sides) with these decks or none recorded, "
        "newest first:"
    )
    return "\n".join([head, *lines]), [e for _, e in shown], left


def split_consolidated(text: str) -> list[str]:
    """The notes of a `lessons consolidate` text: one per line; a leading "- ", "* ", "1." or "1)" is dropped, empty
    lines skipped (each note keeps its closing sources, "[1,3]": parse_sources reads them)."""
    out = []
    for ln in str(text or "").splitlines():
        t = re.sub(r"^\s*(?:[-*]|\d+[.)])\s+", "", ln)
        t = clean_text(t)
        if t:
            out.append(t)
    return out


def parse_sources(note: str) -> tuple[str, list[int] | None]:
    """(the note without its closing "[1,3]", the source numbers) or (the note, None) when it has none."""
    m = SOURCES_RX.search(str(note or ""))
    if not m:
        return clean_text(note), None
    nums = list(dict.fromkeys(int(x) for x in re.findall(r"\d+", m.group(1))))
    return clean_text(note[: m.start()]), nums


def check_consolidated(
    notes: list, allowed: set | None, mine: str, enemy: str, shown: list | None = None
) -> str | None:
    """Why a consolidation is refused, or None: no note, more than CONSOLIDATE_MAX, a note without its sources
    ("[1,3]" at its end) or naming a number the ask did not show (`shown`: the ask's notes; None: only 1 and up are
    checked), a note a `lessons write` would refuse (check_lesson), or all of them not fitting what `lessons` shows
    (each line counted with the longest marks)."""
    if not notes:
        return "no text (`lessons consolidate <text>`: one note per line)"
    if len(notes) > CONSOLIDATE_MAX:
        return f"{len(notes)} notes: at most {CONSOLIDATE_MAX}, one per line"
    texts = []
    for k, t in enumerate(notes, 1):
        body, src = parse_sources(t)
        if not src:
            if len(clean_text(t)) > LESSON_CAP:
                return f"note {k}: {check_lesson(t, allowed)}; `lessons consolidate` takes one note per line"
            return (
                f"note {k}: it does not end with the numbers of the notes it comes from, as [1,3] (the ask numbers "
                "them)"
            )
        top = len(shown) if shown is not None else None
        bad = [n for n in src if n < 1 or (top is not None and n > top)]
        if bad:
            return f"note {k}: [{', '.join(map(str, bad))}] names a number the ask did not show (1 to {top or '?'})"
        why = check_lesson(body, allowed)
        if why:
            # a whole consolidation typed on one line reads as one note over the cap
            return f"note {k}: {why}" + (
                "; `lessons consolidate` takes one note per line" if "over the cap" in why else ""
            )
        texts.append(body)
    mark = max((MARK_OTHER, MARK_UNRECORDED, MARK_NOW_UNKNOWN), key=len)
    entries = [make_entry(t, mine, enemy, source="consolidated") for t in texts]
    room = len(f"{enemy} side, ") + PROV_ROOM + len(VS_AGENT) + 1
    need = len(_lessons_head(mine, enemy, 0, len(texts), 0, len(texts))) + sum(
        1 + len(_entry_line(e, mark)) + room + _relic_room(e["text"]) for e in entries
    )
    if need > LESSONS_SHOWN_CAP:
        return (
            f"together they take {need:,} characters as `lessons` shows them, more than its {LESSONS_SHOWN_CAP:,}: "
            "does not fit (write them shorter)"
        )
    return None


def _relic_room(text: str) -> int:
    return len(relic_marked(text)) - len(_norm(text))


RESULT_KEYS = ("win", "loss", "draw", "unknown")


def _result_key(r) -> str:
    r = str(r or "").lower()
    return r if r in ("win", "loss", "draw") else "unknown"


def tally(sources: list) -> dict:
    """What a consolidated note records of the notes it merges: games (a game note 1, a consolidated note its own
    games), results and by_side {seeker: results} (each from its writer's side), sides {seeker: games}, sources
    [{date, side, result}], unrecorded (consolidated notes stored before the counts: their games are not known)."""
    results = dict.fromkeys(RESULT_KEYS, 0)
    by_side: dict = {}
    sides: dict = {}
    games = 0
    unrecorded = 0
    for e in sources:
        s = side_of(e) or "?"
        if e.get("source") == "consolidated":
            g = e.get("games")
            if type(g) is not int:
                unrecorded += 1
                continue
            games += g
            sides[s] = sides.get(s, 0) + g
            bs = e.get("by_side") if isinstance(e.get("by_side"), dict) else {s: e.get("results") or {}}
            for side, res in bs.items():
                tgt = by_side.setdefault(side, dict.fromkeys(RESULT_KEYS, 0))
                for k in RESULT_KEYS:
                    n = (res or {}).get(k, 0)
                    n = n if type(n) is int else 0
                    tgt[k] += n
                    results[k] += n
            unrecorded += int(e.get("unrecorded") or 0)
            continue
        games += 1
        sides[s] = sides.get(s, 0) + 1
        k = _result_key(e.get("result"))
        results[k] += 1
        by_side.setdefault(s, dict.fromkeys(RESULT_KEYS, 0))[k] += 1
    return {
        "games": games,
        "results": results,
        "by_side": by_side,
        "sides": sides,
        "sources": [{"date": e.get("date"), "side": side_of(e), "result": e.get("result")} for e in sources],
        "unrecorded": unrecorded,
    }


def consolidate_lessons(
    mine: str, enemy: str, texts: list, replace: list, path: Path | None = None, opponent: str | None = None
) -> str | None:
    """Replaces `replace` (the notes the ask showed, in its order) among the matchup's notes (any of its keys) with
    `texts` (each ending with its sources, "[1,3]": indices into `replace`), stored under the pair key: source
    "consolidated", dated today, side `mine`, with games / results / by_side / sides / sources summed over its sources
    (tally), each side's deck kept only when every replaced note recorded the same one (from `mine`'s side). The
    replaced notes are appended to the file's "archive" with the day and the key they were under. A note not in
    `replace` (another connector's, added since) is kept. Refused, nothing changed, when a note of `replace` is no
    longer there, or a text has no sources. None when stored and read back, else why not. Under the file's lock, as
    add_lesson."""
    p = Path(path) if path else lessons_path()
    key = pair_key(mine, enemy)
    today = datetime.date.today().isoformat()
    parsed = [parse_sources(t) for t in texts]
    if any(src is None for _, src in parsed):
        return "a note does not end with the numbers of the notes it comes from, as [1,3]"
    if any(n < 1 or n > len(replace) for _, src in parsed for n in src):
        return "a note names a number the ask did not show"
    try:
        with _file_lock(p):
            data = _read(p)
            if data.get("broken") or not _shape_ok(data):
                return f"the lessons file {p.name} cannot be read as lessons; it is left as it is"
            keys = read_keys(mine, enemy)
            kept = {k: list(data["matchups"].get(k) or []) for k in keys}
            came_from = []
            for r in replace:  # one stored copy per shown row: two identical notes shown once replace one of them
                k = next((k for k in keys if r in kept[k]), None)
                if k is None:
                    return "the notes changed since they were shown (another connector consolidated or replaced them)"
                kept[k].remove(r)
                came_from.append(k)
            my_deck, enemy_deck = shared_decks([_framed(r, mine) for r in replace])
            # stored last line first: within one day the later entry is shown first, so they read in the agent's order
            new = []
            for body, src in reversed(parsed):
                e = make_entry(
                    body,
                    mine,
                    enemy,
                    source="consolidated",
                    my_deck=my_deck,
                    enemy_deck=enemy_deck,
                    opponent=opponent,
                    checked=lesson_checked(body),
                )
                e.update(tally([replace[n - 1] for n in src]))
                new.append(e)
            data["about"] = FILE_ABOUT
            for k in keys:
                if k in data["matchups"] or kept[k]:
                    data["matchups"][k] = kept[k]
            data["matchups"][key] = kept[key] + new
            archive = data.setdefault("archive", [])
            archive.extend({**r, "archived": today, "matchup": k} for r, k in zip(replace, came_from, strict=True))
            _write_back(p, data)
            back = _read(p)
            live = (back.get("matchups") or {}).get(key) or []
            if not all(e in live for e in new) or len(back.get("archive") or []) != len(archive):
                return "the lessons file did not keep the consolidation; nothing stored"
    except LessonsBusy:
        return "the lessons file is busy (another connector is writing it); nothing stored, try again"
    except OSError as e:
        return f"the lessons file cannot be written ({type(e).__name__})"
    return None


def split_lessons(text: str) -> list[str]:
    """Lesson texts from a file written outside a game: entries apart by a blank line; a leading "- " is dropped."""
    out = []
    for block in re.split(r"\n\s*\n", str(text or "")):
        t = clean_text(block)
        t = re.sub(r"^[-*]\s+", "", t)
        if t:
            out.append(t)
    return out


ALREADY_STORED = "already stored for this matchup"


def import_lessons(src: Path, mine: str, enemy: str, path: Path | None = None, allowed: set | None = None) -> list:
    """Adds the lesson texts of file `src` under the matchup (its pair key, side `mine`), each with the same checks a
    game's `lessons write` makes; a text already stored for the matchup (either side, any key), or archived from it
    by a consolidation, is skipped (a second run adds
    nothing, and a merged note never comes back): [(text, None when stored, else why not)]."""
    rows = []
    keys = set(read_keys(mine, enemy))
    data = load_lessons(path)
    archived = [a for a in data.get("archive") or [] if isinstance(a, dict) and a.get("matchup") in keys]
    stored = {clean_text(e.get("text")) for e in [*pooled_rows(data, mine, enemy), *archived] if isinstance(e, dict)}
    for t in split_lessons(Path(src).read_text(encoding="utf-8-sig")):
        if t in stored:
            rows.append((t, ALREADY_STORED))
            continue
        why = check_lesson(t, allowed)
        if why is None:
            why = add_lesson(make_entry(t, mine, enemy, source="import"), path)
            if why is None:
                stored.add(t)
        rows.append((t, why))
    return rows
