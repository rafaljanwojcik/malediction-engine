"""Cross-check data/card_database.json against a second source: the card table of Herald Helper.

    python scripts/crosscheck_cards.py fetch      # download the page once (scripts/cache/heraldhelper.html)
    python scripts/crosscheck_cards.py compare    # offline: report every unsettled difference, exit 1 if any

Our card data came from the official deck builder, which has been wrong (Striga Hunter's Defense and Health were
swapped). Herald Helper (https://www.heraldhelper.com/) has been wrong too (Disgraced Kinship's graze). Neither wins:
the printed card face (the mod's cached card images) is the tiebreaker, and a difference settled that way goes into
SETTLED below with its reason (docs/dev/adding_cards.md, step 0; docs/decisions.md, "the printed card wins").

The page embeds its card table in Next.js chunks, `self.__next_f.push([1,"..."])`: objects with id, name, cardType,
cost, stats and rulesText. Their stat names are mislabelled: `move` is Accuracy, `damage` is "hit/graze" Power,
`range` is Range ("-" is 0), `engagement` is Speed; `defense` and `health` are what they say. A legacy's starting
echo is `stats.startingEcho`.

Compared per card: the cost, each stat, each skill's name and level against their rules text, and a spell's,
legacy's or item's text after a normalisation that drops pure style (3" against "3 inches", 1AP against 1 AP,
SPD / ACC / POW / RNG / HP against the words, bullets, reminder text in brackets). An icon their text read as a
symbol (Rebounding Throw's "+2%") is a note, "their text has an icon here", not a difference.
"""

from __future__ import annotations

import argparse
import difflib
import json
import re
import sys
import urllib.request
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
CARD_DB = ROOT / "data" / "card_database.json"
CACHE = ROOT / "scripts" / "cache" / "heraldhelper.html"
URL = "https://www.heraldhelper.com/"
USER_AGENT = "Mozilla/5.0 (compatible; card-data-crosscheck/1.0)"

# Our name -> theirs, where the two spell a card differently (after the apostrophes are straightened).
ALIASES = {
    "Disciple of Anush-Vah": "Anush-Vah Disciple",
    "Muq'Tovor, Bodybreaker": "Mugq'Tovor, Bodybreaker",
}

# Differences already settled: (card, field) -> why. A field is "cost", a stat name, "skill:<name>" or "text".
SETTLED = {
    ("Disgraced Kinship", "power_graze"): "the printed card says 1; their 2 is wrong",
    ("Revalis Penitent", "skill:Noxious Fumes"): 'their text misspells it "Noxius Fumes"',
    ("Rush of Salvation", "text"): 'their "twice its move" is the card\'s Speed icon read as a word',
    ("Great Shield", "text"): "our text holds only what the skills list (Shield Wall, Defense) does not",
    ("Helm of Wrath", "text"): "our text holds only the condition; Berserk and Resistance are in our skills",
    ("Martyr's Vexillum", "text"): "our text holds only the condition; Protection and Regeneration are in our skills",
    ("Guardian's Aegis", "text"): "our text holds only the aura; Shield Wall and Resistance are in our skills",
    ("Umberland Lantern", "text"): "same rule; their text spells out Flying and Phasing, ours names them",
}

# Their stat field -> ours. "damage" is split into power_hit / power_graze.
STAT_FIELDS = [("accuracy", "move"), ("range", "range"), ("speed", "engagement"), ("defense", "defense"),
               ("health", "health")]  # fmt: skip
STAT_SKILLS = {"max health", "defense", "accuracy", "power", "speed", "range", "health"}
ICON = "<icon>"
ICON_CHARS = "%\u2665\u2605\u2606"  # %, a heart, stars: symbols their reader put for icons
BULLETS = "-\u2666\u25c6\u25c7\u2022*"  # a dash, diamonds, a dot
WORDS = {"spd": "speed", "acc": "accuracy", "pow": "power", "rng": "range", "hp": "health", "def": "defense"}


def straight(s: str) -> str:
    return s.replace("\u2019", "'").replace("\u2018", "'").replace("\u201c", '"').replace("\u201d", '"')


def their_key(name: str) -> str:
    return straight(name).strip().lower()


# ---------------------------------------------------------------------------- fetch and extract


def fetch(out: Path = CACHE, url: str = URL) -> Path:
    req = urllib.request.Request(url, headers={"User-Agent": USER_AGENT})
    with urllib.request.urlopen(req, timeout=60) as r:  # noqa: S310 (a fixed https URL)
        body = r.read()
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_bytes(body)
    return out


CHUNK = re.compile(r'self\.__next_f\.push\(\[1,("(?:[^"\\]|\\.)*")\]\)')


def extract(html: str) -> list[dict]:
    """The card objects embedded in the page's Next.js chunks, one per id."""
    blob = "".join(json.loads(p) for p in CHUNK.findall(html))
    dec = json.JSONDecoder()
    cards: dict[str, dict] = {}
    for m in re.finditer(r'\{"id":"', blob):
        try:
            obj, _ = dec.raw_decode(blob, m.start())
        except ValueError:
            continue
        if isinstance(obj, dict) and "name" in obj and "cardType" in obj:
            cards[obj["id"]] = obj
    return list(cards.values())


# ---------------------------------------------------------------------------- normalisation


def norm_tokens(text: str | None, theirs: bool = False) -> list[str]:
    """The words of a card text with pure style removed. Their icon symbols become ICON."""
    t = straight(text or "")
    t = re.sub(r"\([^)]*\)", " ", t)  # reminder text
    t = re.sub(r"(?m)^\s*[" + BULLETS + r"]\s+", " ", t)  # bullets at a line start
    t = re.sub("[\u2666\u25c6\u25c7\u2022]", " ", t)  # and inline
    t = re.sub(r"(?i)\bthis unit gains:", " ", t)  # an item's lead-in to the skills it grants
    if theirs:
        t = re.sub("[" + ICON_CHARS + "]", " " + ICON + " ", t)
    t = re.sub(r'(\d+|\bX)\s*"', r"\1 inches", t)
    t = re.sub(r"(\d+|\bX)\s*inch(?:es)?\b", r"\1 inches", t, flags=re.I)
    t = re.sub(r"(\d)\s*AP\b", r"\1 ap", t, flags=re.I)
    t = t.lower()
    t = re.sub(r"\bskill\b", " ", t)
    out = []
    for w in re.findall(r"<icon>|[+-]?\d+|[a-z][a-z'-]*", t):
        w = w.strip("'")
        out.append(WORDS.get(w, w))
    return out


def compare_text(ours: str, theirs: str, contained: bool) -> tuple[bool, list[str]]:
    """(differs, icon notes). With `contained`, our words need only appear in theirs in one run (an item's
    or a legacy's text sits beside the skills their text spells out)."""
    a, b = norm_tokens(ours), norm_tokens(theirs, theirs=True)
    notes: list[str] = []
    if contained:
        n = len(a)
        for i in range(len(b) - n + 1):
            window = b[i : i + n]
            if all(x == y or y == ICON for x, y in zip(a, window, strict=True)):
                notes += [f"ours {x!r}" for x, y in zip(a, window, strict=True) if y == ICON and x != y]
                return False, notes
        return True, []
    sm = difflib.SequenceMatcher(a=a, b=b, autojunk=False)
    for op, i1, i2, j1, j2 in sm.get_opcodes():
        if op == "equal":
            continue
        if op == "replace" and b[j1:j2] == [ICON] * (j2 - j1) and i2 - i1 == j2 - j1:
            notes += [f"ours {w!r}" for w in a[i1:i2]]
            continue
        return True, []
    return False, notes


# ---------------------------------------------------------------------------- the comparison


def as_int(v) -> int:
    if v is None or v == "-" or v == "":
        return 0
    try:
        return int(v)
    except (TypeError, ValueError):
        return 0


def skill_problem(name: str, level, rules: str) -> str | None:
    """Why skill `name` at `level` is not in their rules text, or None."""
    rt = " ".join(norm_tokens(rules))
    n = " ".join(norm_tokens(name))
    lv = level if isinstance(level, int) else None
    if n in STAT_SKILLS:
        lv = lv or 1
        if re.search(rf"\+{lv} {re.escape(n)}\b|\b{re.escape(n)} \+?{lv}\b", rt):
            return None
        return f"skill {name} {lv}: not in their text"
    m = re.search(rf"\b{re.escape(n)}\b(?: (\d+)\b)?", rt)
    if not m:
        return f"skill {name}{'' if lv in (None, 1) else ' ' + str(lv)}: not in their text"
    printed = int(m.group(1)) if m.group(1) else None
    if (lv or 1) != (printed or 1):
        return f"skill {name}: level ours {lv or 1}, theirs {printed}"
    return None


def compare(ours_cards: list[dict], theirs_cards: list[dict], settled: dict | None = None) -> dict:
    """{ unsettled: [(card, field, what)], settled: [(card, field, why)], stale: [(card, field)] (a SETTLED entry
    that no longer differs), notes: [(card, note)], missing_theirs: [...], missing_ours: [...] }"""
    settled = SETTLED if settled is None else settled
    theirs = {their_key(c["name"]): c for c in theirs_cards}
    out: dict = {"unsettled": [], "settled": [], "stale": [], "notes": [], "missing_theirs": [], "missing_ours": []}
    seen: set[str] = set()
    compared: set[str] = set()  # our names of the cards both sides hold

    def report(card: str, field: str, what: str) -> None:
        why = settled.get((card, field))
        if why:
            out["settled"].append((card, field, why))
        else:
            out["unsettled"].append((card, field, what))

    for c in ours_cards:
        if not isinstance(c, dict) or c.get("card_type") == "terrain":
            continue
        name = c["name"]
        key = their_key(ALIASES.get(name, name))
        t = theirs.get(key)
        if not t:
            out["missing_theirs"].append(name)
            continue
        seen.add(key)
        compared.add(name)
        ctype = c.get("card_type")
        tstats = t.get("stats") or {}
        # the cost: a legacy's is its starting echo
        their_cost = tstats.get("startingEcho") if ctype == "legacy" else t.get("cost")
        if c.get("echo_cost") is not None and their_cost is not None and c["echo_cost"] != their_cost:
            report(name, "cost", f"ours {c['echo_cost']}, theirs {their_cost}")
        s = c.get("stats")
        if s and ctype in ("unit", "seeker"):
            hit, _, graze = str(tstats.get("damage", "")).partition("/")
            pairs = [(ours, tstats.get(f)) for ours, f in STAT_FIELDS] + [("power_hit", hit), ("power_graze", graze)]
            for field, tv in pairs:
                ov = as_int(s.get(field))
                if ov != as_int(tv):
                    report(name, field, f"ours {ov}, theirs {as_int(tv)}")
        rules = t.get("rulesText") or ""
        for sk in c.get("skills") or []:
            why = skill_problem(sk["name"], sk.get("level"), rules)
            if why:
                report(name, "skill:" + sk["name"], why)
        if c.get("ability_text"):
            differs, notes = compare_text(c["ability_text"], rules, contained=bool(c.get("skills")))
            if differs:
                report(name, "text", f"ours: {one_line(c['ability_text'])} | theirs: {one_line(rules)}")
            for n in notes:
                out["notes"].append((name, f"their text has an icon here ({n})"))
    out["missing_ours"] = sorted(
        c["name"] for k, c in theirs.items() if k not in seen and c.get("cardType") != "Terrain"
    )
    used = {(card, field) for card, field, _ in out["settled"]}
    out["stale"] = sorted(k for k in settled if k not in used and k[0] in compared)
    return out


def one_line(s: str) -> str:
    return " ".join(straight(s).split())


def failed(res: dict) -> bool:
    return bool(res["unsettled"] or res["stale"] or res["missing_theirs"] or res["missing_ours"])


def render(res: dict, n_ours: int, n_theirs: int, db_name: str = "card_database.json") -> str:
    lines = [f"Cross-check: {n_ours} cards in {db_name}, {n_theirs} in Herald Helper's table."]
    for title, key in (("Ours, not in theirs", "missing_theirs"), ("Theirs, not in ours", "missing_ours")):
        if res[key]:
            lines.append(f"{title}: {', '.join(res[key])}")
    lines.append(f"Settled differences (SETTLED in this script): {len(res['settled'])}")
    for card, field in res["stale"]:
        lines.append(f"STALE: SETTLED names {card} [{field}], which no longer differs: remove the entry")
    for card, note in res["notes"]:
        lines.append(f"Note: {card}: {note}")
    if res["unsettled"]:
        lines.append(f"UNSETTLED differences: {len(res['unsettled'])} (check the printed card face):")
        for card, field, what in res["unsettled"]:
            lines.append(f"- {card} [{field}]: {what}")
    else:
        lines.append("No unsettled differences.")
    return "\n".join(lines)


def run_compare(html_path: Path = CACHE, db_path: Path = CARD_DB) -> tuple[int, str]:
    if not html_path.is_file():
        return 2, f"{html_path} is missing: run `python scripts/crosscheck_cards.py fetch` first."
    theirs = extract(html_path.read_text(encoding="utf-8"))
    if not theirs:
        return 2, f"{html_path}: no card table found in the page (did the site change?)"
    ours = json.loads(db_path.read_text(encoding="utf-8"))["cards"]
    res = compare(ours, theirs)
    return (1 if failed(res) else 0), render(res, len(ours), len(theirs), db_path.name)


def main(argv: list[str] | None = None) -> int:
    ap = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    sub = ap.add_subparsers(dest="cmd", required=True)
    f = sub.add_parser("fetch", help=f"download {URL} into {CACHE.relative_to(ROOT)}")
    f.add_argument("--out", type=Path, default=CACHE)
    c = sub.add_parser("compare", help="compare the saved page with data/card_database.json (offline)")
    c.add_argument("--html", type=Path, default=CACHE)
    c.add_argument("--db", type=Path, default=CARD_DB)
    args = ap.parse_args(argv)
    if hasattr(sys.stdout, "reconfigure"):
        sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    if args.cmd == "fetch":
        print(f"wrote {fetch(args.out)}")
        return 0
    code, text = run_compare(args.html, args.db)
    print(text)
    return code


if __name__ == "__main__":
    sys.exit(main())
