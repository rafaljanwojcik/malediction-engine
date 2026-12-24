"""The agent's own game plan and its lessons from earlier games (docs/dev/agent_game_plan.md).

Two switches, both OFF by default, so a game with them off is what it was:
- the game plan: AGENT_BRIDGE_GAME_PLAN=1 (`cli.py serve --game-plan`, `mcp_server.py --game-plan`): the agent writes
  its own plan in three parts (`plan write <part> <text>`), amends it (`plan amend`), reads it back (`plan`) and asks
  for the material a player has at the table (`plan material`);
- the lessons: AGENT_BRIDGE_LESSONS=1 (`serve --lessons [--lessons-file PATH]`): after a game the agent writes a few
  lines on what decided it (`lessons write`), kept per matchup in a local file (scripts/cache/, never in the
  repository) and read back with `lessons`.

This module holds what does not need the game: the parts, the caps, the refusals (a card in neither deck list, a seed
number, a unit code), the material's text and the lessons file. core.py wires it to the replies and the record.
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
# what each part holds, as the owner named them (docs/TODO.md, "The agent's own game plan"); nothing more is said
PART_NAMES = {
    "plan": "the whole game: how and by which round you mean to win, terrain and husk placement, the bid and the "
    "corner, deployment order, the first rounds, which relics and objectives to go for",
    "combos": "your own combos and strong plays for this game",
    "threats": "the weaknesses to guard: your own deck's, and what the enemy can punish",
}
PART_CAP = 2000  # characters a part holds, amends and their "[R<n>] " marks included (three parts: about 6,000)
LESSON_CAP = 600  # characters one `lessons write` takes
LESSONS_SHOWN_CAP = 2500  # characters the whole `lessons` reply holds (older entries left out; the file keeps them)
CARD_TEXT_CAP = 220  # one deck card's line in `plan material` (its whole text: `rules <card>`; Seekers, Legacies whole)
LOCK_WAIT_S = 20.0  # how long a lessons read or write waits for another writer's lock
LOCK_STALE_S = 60.0  # a lock file older than this is a crashed writer's: taken over

START_PREFIX = "GAME PLAN: "
START_LINE = (
    START_PREFIX
    + "write your game plan before your first act (setup is part of it), all three parts: "
    + ", ".join(f"`plan write {p} <text>`" for p in PARTS)
    + "; `plan material` gives what a player sees at the table."
)
# a Core made later in a game (a connector restart): no start block and no stop, this line at most once
LATE_LINE = START_PREFIX + "no game plan is written (`plan write <plan|combos|threats> <text>`)."
# the round block (Plan.shown_text): the whole game plan as `plan` prints it, its head naming the amend command
SHOWN_HEAD = "YOUR GAME PLAN ("
SHOWN_AMEND = "amend: `plan amend <part> <text>`"
FIRST_ACT_STOP = (
    START_PREFIX + "nothing was sent: no game plan is written yet (`plan write <part> <text>`, `plan material`); send "
    "the act again to act without one."
)
# (2026-12-23) the planning step (docs/dev/agent_game_plan.md "When the agent plans"): with the game plan on, a TTS
# game opens with one decision of the agent's seat of this type, before anyone's first prompt; the table waits while
# the agent plans. It ends when the third part is stored (the connector tells the table), or on `plan skip`.
STEP_TYPE = "agent_plan"


def step_line(lessons: bool) -> str:
    """What the planning step's decision says, each time it is shown."""
    first = "`lessons`, then `plan material`" if lessons else "`plan material`"
    return (
        START_PREFIX
        + "the game waits for your game plan: nobody plays until it is stored. Read "
        + first
        + ", then write all three parts: "
        + ", ".join(f"`plan write {p} <text>`" for p in PARTS)
        + "; the game starts once the third is stored (then call wait). `plan skip` starts it without a game plan."
    )


# an act sent while the planning step is up: nothing is sent
STEP_ACT_STOP = (
    START_PREFIX + "nothing was sent: the game starts once your game plan is stored (all three parts, `plan write "
    "<part> <text>`) or skipped (`plan skip`); then call wait."
)
# the planning step shown again while the game plan is already stored (a reconnect): the table is told again
STEP_DONE_LINE = START_PREFIX + "your game plan is stored: the game starts now; call wait."
STEP_NONE = (
    "plan skip: no planning step is open now (there is one only at the start of a TTS game, before anyone's first "
    "prompt)."
)
LESSONS_PREFIX = "LESSONS: "
START_LESSONS = LESSONS_PREFIX + "`lessons` lists notes from earlier games of this matchup."
LESSONS_END_LINE = (
    LESSONS_PREFIX + "write a few lines on what decided this game, by effects and situations (no seed numbers or "
    f"unit codes): `lessons write <text>` (up to {LESSON_CAP} characters; a second write replaces the first)."
)
# the lines the switches add to a view reply (tests strip them to compare with the switch off)
# (the round block's head only: its part lines follow it)
ADDED_PREFIXES = (START_PREFIX, LESSONS_PREFIX, SHOWN_HEAD)
# the shapes of our own sheets (`combos`, docs/dev/agent_lookups_combos.md; the threats by effect class,
# docs/dev/agent_lookups.md), named and nothing more: the agent's parts are free text, nothing is checked
SHEET_SHAPES = (
    "Our sheets' fields: combos: How it wins; plays, each with Do, Needs, Fails; Watch. threats: one line per effect "
    "class: the class, its cards with copies. Free text is accepted too; nothing is checked."
)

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


# ---------------------------------------------------------------------------------------------- the plan
class Plan:
    """The three parts of the agent's plan, each replaceable (`write`) and amendable (`amend`) on its own."""

    def __init__(self):
        self.parts: dict = {}
        self.written_at: dict | None = None  # {round, decision} of the first write that stored a part
        self.writes = 0
        self.amends = 0
        self.reads = 0  # the agent's own `plan` calls
        self.shown = 0  # the round blocks shown (Plan.shown_text), not reads
        self.material_reads = 0
        self.refused = 0

    def written(self) -> bool:
        return any(self.parts.values())

    def complete(self) -> bool:
        """(2026-12-23) all three parts written: the table's planning step ends."""
        return all(self.parts.get(p) for p in PARTS)

    def _check(self, label: str, part: str, new: str, own: str, allowed: set | None) -> str | None:
        """Why `new` (the part as it would be stored) is refused, or None. Only `own` (the agent's own words of this
        call, before any "[R<n>] " mark) is read for card names: what is stored already passed."""
        if len(new) > PART_CAP:
            return (
                f"{label}: REFUSED, nothing stored: the part would be {len(new):,} characters, over its cap of "
                f"{PART_CAP:,} (write it shorter, or `plan write {part}` to replace it)"
            )
        bad = foreign_cards(own, allowed)
        if bad:
            return (
                f"{label}: REFUSED, nothing stored: {', '.join(bad)} "
                + ("is a card" if len(bad) == 1 else "are cards")
                + " in neither deck list (`plan material` lists both); if you mean the words, write them in lower case"
            )
        return None

    def write(self, part: str, text: str, rnd, dno, allowed: set | None) -> tuple[bool, str]:
        text = str(text or "").strip()
        if not text:
            return False, f"plan write {part}: no text (`plan write {part} <text>`)"
        why = self._check(f"plan write {part}", part, text, text, allowed)
        if why:
            self.refused += 1
            return False, why
        self.parts[part] = text
        self.writes += 1
        if self.written_at is None:
            self.written_at = {"round": rnd, "decision": dno}
        return True, f"plan write {part}: stored ({len(text):,} of {PART_CAP:,} characters); `plan` shows all three"

    def amend(self, part: str, text: str, rnd, dno, allowed: set | None) -> tuple[bool, str]:
        text = str(text or "").strip()
        if not text:
            return False, f"plan amend {part}: no text (`plan amend {part} <text>`)"
        line = f"[R{rnd if rnd is not None else '?'}] {text}"
        old = self.parts.get(part) or ""
        new = (old + "\n" + line) if old else line
        why = self._check(f"plan amend {part}", part, new, text, allowed)
        if why:
            self.refused += 1
            return False, why
        self.parts[part] = new
        self.amends += 1
        if self.written_at is None:
            self.written_at = {"round": rnd, "decision": dno}
        return True, f"plan amend {part}: amended ({len(new):,} of {PART_CAP:,} characters)"

    def text(self, part: str | None = None) -> str:
        if not self.written():
            return empty_text()
        names = [part] if part else list(PARTS)
        out = []
        if not part:
            w = self.written_at or {}
            out.append(
                f"YOUR GAME PLAN (first written at decision #{w.get('decision')}, R{w.get('round')}; "
                f"{self.amends} amend{'s' if self.amends != 1 else ''}):"
            )
        for p in names:
            body = self.parts.get(p)
            out.append(f"{PART_HEADS[p]}: " + (body if body else f"(not written: `plan write {p} <text>`)"))
        return "\n".join(out)

    def shown_text(self) -> str:
        """The round block: the text `plan` prints (all three parts, amend lines included), its head naming the amend
        command. Only while something is written (core.py shows it then)."""
        head, _, rest = self.text().partition("\n")
        return f"{head[:-2]}; {SHOWN_AMEND}):\n{rest}"

    def chars(self) -> dict:
        return {p: len(self.parts.get(p) or "") for p in PARTS}

    def summary(self) -> dict:
        w = self.written_at or {}
        return {
            "written": self.written(),
            "written_at_decision": w.get("decision"),
            "written_at_round": w.get("round"),
            "chars": self.chars(),
            "writes": self.writes,
            "amends": self.amends,
            "reads": self.reads,
            "shown": self.shown,
            "material_reads": self.material_reads,
            "refused": self.refused,
        }


def empty_text() -> str:
    """`plan` while nothing is written: the command, the cap, where the parts are named, our sheets' fields."""
    return (
        f"No game plan written yet: `plan write <plan|combos|threats> <text>` (each part up to {PART_CAP:,} "
        'characters; the parts are named in the handbook\'s "Your game plan"). ' + SHEET_SHAPES
    )


def help_text(plan: bool, lessons: bool) -> str:
    """The handbook's sections while a switch is on (nothing while both are off): "## Your game plan" and
    "## Lessons from earlier games", each on its own. Starts with one blank line: core.handbook_text joins it to a
    handbook whose trailing newlines it strips."""
    out = ""
    if plan:
        out += (
            "\n## Your game plan\n"
            "- `plan write <part> <text>` stores a part, replacing it; `plan amend <part> <text>` adds a line marked "
            "with the round; `plan` shows all three parts, `plan <part>` one. The parts: "
            + "; ".join(f"`{p}` ({PART_NAMES[p]})" for p in PARTS)
            + f". Each part holds up to {PART_CAP:,} characters, the round marks included. A card named in a part "
            "must be in one of the two deck lists (Seekers, Legacies, relics and terrain may always be named).\n"
            f"- {SHEET_SHAPES}\n"
            "- `plan material`: both deck lists with card texts (the enemy's starting list is public: never its order "
            "or hand), the enemy's cards by effect, your Seeker's sheet when there is one, and the table as the game "
            "shows it now; `plan material mine|enemy|threats|sheet|table` gives one part.\n"
            "- In a TTS game the table waits for your plan at the start: your first decision is `agent_plan`, and "
            "nobody plays until all three parts are stored (the game then starts by itself: call wait). An act there "
            "sends nothing; `plan skip` starts the game without a plan.\n"
        )
    if lessons:
        out += (
            "\n## Lessons from earlier games\n"
            "- `lessons`: notes from earlier games of this matchup. After the game (or a concede), `lessons write "
            f"<text>` stores a few lines on what decided it, by effects and situations (up to {LESSON_CAP} "
            "characters; no seed numbers or unit codes; a second write in the same game replaces the first). Notes of "
            "your two decks come first; a note from another deck is marked. When the notes outgrow what `lessons` "
            "shows, the write's reply asks once for `lessons consolidate <text>` (a few notes, one per line). A relic a "
            "note names comes from the shared relic deck: either side may claim it.\n"
        )
    return out


# ---------------------------------------------------------------------------------------------- the material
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
    """`plan material` (`part`: mine / enemy / threats / sheet / table, or all): what a player has when they sit
    down. The Seekers' and Legacies' lines are whole; a deck card's line is cut at CARD_TEXT_CAP."""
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
    if part in (None, "sheet"):
        # S292 (G11: "none written" read as "no per-Seeker material"): the deck guide is in the handbook
        out.append(
            sheet
            if sheet
            else "YOUR SEEKER'S SHEET: no combos sheet for this Seeker yet; its deck guide is in `handbook` (the "
            "Seeker's section)."
        )
    if part in (None, "table") and table:
        out.append(table)
    if part is None:
        out.append(
            "Write: `plan write <plan|combos|threats> <text>`"
            + ("; earlier games of this matchup: `lessons`." if lessons else ".")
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
    return None


def matchup_key(mine: str, enemy: str) -> str:
    return f"{mine}_vs_{enemy}"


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
    "The agent's lessons per matchup (docs/dev/agent_game_plan.md). Local data: never in the repository. Each entry: "
    "date, seekers, result, score, round, text, source, and the two decks' fingerprints (my_deck, enemy_deck: a hash "
    "and the card count, or null when not known). archive: notes replaced by a consolidation, never shown."
)


def add_lesson(entry: dict, path: Path | None = None, replace: dict | None = None) -> str | None:
    """Adds `entry` under its matchup (in place of `replace`, this game's earlier entry, when it is still there);
    None when stored and read back from the file, else why not (the file is broken, busy or cannot be written)."""
    p = Path(path) if path else lessons_path()
    key = matchup_key(entry["my_seeker"], entry["enemy_seeker"])
    try:
        with _file_lock(p):
            data = _read(p)
            if data.get("broken") or not _shape_ok(data):
                return f"the lessons file {p.name} cannot be read as lessons; it is left as it is"
            data["about"] = FILE_ABOUT
            rows = data["matchups"].setdefault(key, [])
            if replace is not None and replace in rows:
                rows.remove(replace)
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
) -> dict:
    """One note as stored; `my_deck` / `enemy_deck`: the two decks' fingerprints (deck_fingerprint), None when not
    known (always both keys in a new note; a note of an older file has neither and reads as not recorded)."""
    return {
        "date": datetime.date.today().isoformat(),
        "my_seeker": mine,
        "enemy_seeker": enemy,
        "result": result,
        "score": score,
        "round": rnd,
        "text": clean_text(text),
        "source": source,
        "my_deck": deck_fingerprint_shape(my_deck),
        "enemy_deck": deck_fingerprint_shape(enemy_deck),
    }


def _entry_line(e: dict, mark: str | None = None) -> str:
    head = [str(e.get("date") or "?")]
    if e.get("result"):
        head.append(str(e["result"]) + (f" {e['score']}" if e.get("score") else ""))
    if e.get("round") is not None:
        head.append(f"R{e['round']}")
    # one line whatever the file holds; a text starting like a line of its own ("- [", "[") loses those marks
    text = re.sub(r"^[\s\-\[\]*>#]+", "", clean_text(e.get("text")))
    return clean_text(f"- [{', '.join(head)}] " + (f"{mark} " if mark else "") + text)


def _valid_rows(rows) -> list[tuple[int, dict]]:
    """(index in the stored list, entry) of every entry of the right shape (rows of another shape are skipped)."""
    if not isinstance(rows, list):
        return []
    return [(i, e) for i, e in enumerate(rows) if isinstance(e, dict) and isinstance(e.get("text"), str)]


def _newest_first(pairs: list) -> list:
    """By date, and within a date the later entry in the file first."""
    return sorted(pairs, key=lambda ie: (str(ie[1].get("date") or ""), ie[0]), reverse=True)


def _lessons_head(mine: str, enemy: str, same: int, other: int) -> str:
    return (
        f"LESSONS for {mine} vs {enemy} ({same} with these two decks, then {other} with another or unrecorded deck; "
        "newest first in each; notes from earlier games, to weigh, not orders):"
    )


def _lessons_footer(k: int) -> str:
    # not "older": the groups put a newer note of another deck after an older one of these decks
    return f"(+{k} lesson{'s' if k != 1 else ''} not shown: the cap is {LESSONS_SHOWN_CAP:,} characters)"


def render_lessons(
    mine: str, enemy: str, rows, my_deck: dict | None = None, enemy_deck: dict | None = None
) -> tuple[str, dict]:
    """`lessons` over one matchup's stored rows, in the fixed order: the notes of this game's two decks, newest first,
    then every other (another deck, or one not recorded: each line marked), newest first; the whole reply at most
    LESSONS_SHOWN_CAP characters: it stops at the first entry that does not fit and counts those left out (never
    deleted from the file). (text, {"same": [index], "other": [index], "left", "in_file"}): the indices are the shown
    entries' places in the stored list, for the record. Room for the footer is held only when something is left out."""
    pairs = _valid_rows(rows)
    info: dict = {"same": [], "other": [], "left": 0, "in_file": len(pairs)}
    if not pairs:
        return f"LESSONS: none stored yet for {mine} vs {enemy}.", info
    groups: dict = {1: [], 2: []}
    for i, e in _newest_first(pairs):
        g, mark = deck_group(e, my_deck, enemy_deck)
        groups[g].append((g, i, _entry_line(e, mark)))
    order = groups[1] + groups[2]
    # room for the footer is held only when something is left out: notes that fit whole are shown whole
    whole = len(_lessons_head(mine, enemy, len(groups[1]), len(groups[2]))) + sum(1 + len(ln) for _, _, ln in order)
    reserve = 0 if whole <= LESSONS_SHOWN_CAP else len(_lessons_footer(len(order))) + 1
    lines: list = []
    size = 0
    for g, i, ln in order:
        a, b = len(info["same"]) + (g == 1), len(info["other"]) + (g == 2)
        if len(_lessons_head(mine, enemy, a, b)) + size + 1 + len(ln) + reserve > LESSONS_SHOWN_CAP:
            break
        lines.append(ln)
        size += 1 + len(ln)
        info["same" if g == 1 else "other"].append(i)
    info["left"] = len(order) - len(lines)
    out = [_lessons_head(mine, enemy, len(info["same"]), len(info["other"])), *lines]
    if info["left"]:
        out.append(_lessons_footer(info["left"]))
    return "\n".join(out), info


def matchup_rows(mine: str, enemy: str, path: Path | None = None) -> tuple[list | None, str | None]:
    """(the matchup's stored rows, None) or (None, the reply when the file is busy or broken)."""
    data = load_lessons(path)
    if data.get("busy"):
        return None, "lessons: the lessons file is busy (another connector is writing it); try again"
    if data.get("broken"):
        return None, "lessons: the lessons file cannot be read"
    rows = (data.get("matchups") or {}).get(matchup_key(mine, enemy))
    return (rows if isinstance(rows, list) else []), None


def lessons_view(
    mine: str | None,
    enemy: str | None,
    path: Path | None = None,
    my_deck: dict | None = None,
    enemy_deck: dict | None = None,
) -> tuple[str, dict | None]:
    """`lessons` (render_lessons over the file's rows of this matchup only; another Seeker pair's notes are never
    shown, nor the archive): (text, what was shown, or None when nothing was read)."""
    if not mine or not enemy:
        return "lessons: the two Seekers are not known yet; call wait first", None
    rows, why = matchup_rows(mine, enemy, path)
    if rows is None:
        return str(why), None
    return render_lessons(mine, enemy, rows, my_deck, enemy_deck)


def lessons_text(
    mine: str | None,
    enemy: str | None,
    path: Path | None = None,
    my_deck: dict | None = None,
    enemy_deck: dict | None = None,
) -> str:
    """`lessons`: lessons_view's text."""
    return lessons_view(mine, enemy, path, my_deck, enemy_deck)[0]


# ---------------------------------------------------------------------------------------------- consolidation
# A consolidation never mixes decks. The notes it may merge (in_ask): this game's two decks, and notes with a deck not
# recorded. When a `lessons write` leaves those notes over what `lessons` shows, its reply asks once for `lessons
# consolidate <text>`, showing the newest ASK_SHOW_MAX of them: at most CONSOLIDATE_MAX notes, one per line, each
# passing a written note's checks, together fitting what `lessons` shows. They replace the notes the ask showed; those
# go to the file's "archive" (never shown, never deleted); every other note (another deck's, an older one the ask did
# not show, one another connector added since) is kept.
CONSOLIDATE_MAX = 6  # notes a consolidation holds (six of about 350 characters fill the shown cap)
ASK_SHOW_MAX = 15  # notes one ask shows (and a consolidation replaces); older ones wait for a later game's ask
ASK_LINE_MAX = 700  # one note's line in the ask at most (a stored note is at most 600 characters plus its head)
ASK_MAX_CHARS = 11_500  # the whole ask at most: its head and ASK_SHOW_MAX lines of ASK_LINE_MAX
CONSOLIDATE_ASK_HEAD = "LESSONS: this matchup's notes no longer fit in what `lessons` shows"


def _ask_rows(rows, my_deck: dict | None, enemy_deck: dict | None) -> list:
    """The stored rows a consolidation may merge (in_ask), as (index, entry), newest first."""
    return [(i, e) for i, e in _newest_first(_valid_rows(rows)) if in_ask(e, my_deck, enemy_deck)]


def ask_needed(mine: str, enemy: str, rows, my_deck: dict | None = None, enemy_deck: dict | None = None) -> bool:
    """The notes a consolidation may merge (in_ask), shown as `lessons` would show them alone, leave some out."""
    mergeable = [e for _, e in _ask_rows(rows, my_deck, enemy_deck)]
    return render_lessons(mine, enemy, mergeable, my_deck, enemy_deck)[1]["left"] > 0


def ask_text(mine: str, enemy: str, rows, my_deck: dict | None = None, enemy_deck: dict | None = None) -> tuple:
    """The ask added to the write's reply: (text, the entries it shows: the newest ASK_SHOW_MAX of the notes a
    consolidation may merge, each with its deck mark; how many older ones it leaves for a later consolidation)."""
    pairs = _ask_rows(rows, my_deck, enemy_deck)
    shown, left = pairs[:ASK_SHOW_MAX], max(0, len(pairs) - ASK_SHOW_MAX)
    lines = [_entry_line(e, deck_group(e, my_deck, enemy_deck)[1]) for _, e in shown]
    lines = [ln if len(ln) <= ASK_LINE_MAX else ln[: ASK_LINE_MAX - 3] + "..." for ln in lines]
    head = (
        f"{CONSOLIDATE_ASK_HEAD} ({LESSONS_SHOWN_CAP:,} characters; the last in this order are left out). Rewrite "
        f"them once, now: `lessons consolidate <text>`, at most {CONSOLIDATE_MAX} notes, one per line, each by effect "
        "and situation; where notes disagree, keep both sides; never name a seed or a game. Each note up to "
        f"{LESSON_CAP} characters, all of them together within what `lessons` shows. They replace the notes below, "
        "which are kept in the file's archive (never shown); notes of another deck are not among them and stay. If "
        "you do not, nothing breaks: the last in this order stay unshown. "
        + (
            f"{left} older note{'s' if left != 1 else ''} of these decks stay for a later consolidation. "
            if left
            else ""
        )
        + f"The {len(lines)} newest notes of {mine} vs {enemy} with these decks or none recorded, newest first:"
    )
    return "\n".join([head, *lines]), [e for _, e in shown], left


def split_consolidated(text: str) -> list[str]:
    """The notes of a `lessons consolidate` text: one per line; a leading "- ", "* ", "1." or "1)" is dropped, empty
    lines skipped."""
    out = []
    for ln in str(text or "").splitlines():
        t = re.sub(r"^\s*(?:[-*]|\d+[.)])\s+", "", ln)
        t = clean_text(t)
        if t:
            out.append(t)
    return out


def check_consolidated(notes: list, allowed: set | None, mine: str, enemy: str) -> str | None:
    """Why a consolidation is refused, or None: no note, more than CONSOLIDATE_MAX, a note a `lessons write` would
    refuse (check_lesson), or all of them not fitting what `lessons` shows (each line counted with the longest deck
    mark, so they fit whatever this game's decks)."""
    if not notes:
        return "no text (`lessons consolidate <text>`: one note per line)"
    if len(notes) > CONSOLIDATE_MAX:
        return f"{len(notes)} notes: at most {CONSOLIDATE_MAX}, one per line"
    for k, t in enumerate(notes, 1):
        why = check_lesson(t, allowed)
        if why:
            # a whole consolidation typed on one line reads as one note over the cap
            return f"note {k}: {why}" + (
                "; `lessons consolidate` takes one note per line" if "over the cap" in why else ""
            )
    mark = max((MARK_OTHER, MARK_UNRECORDED, MARK_NOW_UNKNOWN), key=len)
    entries = [make_entry(t, mine, enemy, source="consolidated") for t in notes]
    need = len(_lessons_head(mine, enemy, 0, len(notes))) + sum(1 + len(_entry_line(e, mark)) for e in entries)
    if need > LESSONS_SHOWN_CAP:
        return (
            f"together they take {need:,} characters as `lessons` shows them, more than its {LESSONS_SHOWN_CAP:,}: "
            "does not fit (write them shorter)"
        )
    return None


def consolidate_lessons(mine: str, enemy: str, texts: list, replace: list, path: Path | None = None) -> str | None:
    """Replaces `replace` (the notes the ask showed) among the matchup's notes with `texts` (source "consolidated",
    dated today, each side's deck kept only when every replaced note recorded the same one); the replaced notes are
    appended to the file's "archive" with the day and the matchup. A note not in `replace` (another connector's, added
    since) is kept. Refused, nothing changed, when a note of `replace` is no longer there (another connector
    consolidated or replaced it meanwhile). None when stored and read back, else why not. Under the file's lock, as
    add_lesson."""
    p = Path(path) if path else lessons_path()
    key = matchup_key(mine, enemy)
    today = datetime.date.today().isoformat()
    try:
        with _file_lock(p):
            data = _read(p)
            if data.get("broken") or not _shape_ok(data):
                return f"the lessons file {p.name} cannot be read as lessons; it is left as it is"
            rows = data["matchups"].get(key) or []
            kept = list(rows)
            for r in replace:  # one stored copy per shown row: two identical notes shown once replace one of them
                if r not in kept:
                    return "the notes changed since they were shown (another connector consolidated or replaced them)"
                kept.remove(r)
            my_deck, enemy_deck = shared_decks(replace)
            # stored last line first: within one day the later entry is shown first, so they read in the agent's order
            new = [
                make_entry(t, mine, enemy, source="consolidated", my_deck=my_deck, enemy_deck=enemy_deck)
                for t in reversed(texts)
            ]
            data["about"] = FILE_ABOUT
            data["matchups"][key] = kept + new
            archive = data.setdefault("archive", [])
            archive.extend({**r, "archived": today, "matchup": key} for r in replace)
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
    """Adds the lesson texts of file `src` under the matchup, each with the same checks a game's `lessons write`
    makes; a text already stored for the matchup, or archived from it by a consolidation, is skipped (a second run adds
    nothing, and a merged note never comes back): [(text, None when stored, else why not)]."""
    rows = []
    key = matchup_key(mine, enemy)
    data = load_lessons(path)
    archived = [a for a in data.get("archive") or [] if isinstance(a, dict) and a.get("matchup") == key]
    stored = {
        clean_text(e.get("text"))
        for e in [*((data.get("matchups") or {}).get(key) or []), *archived]
        if isinstance(e, dict)
    }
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
