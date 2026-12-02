"""
build_card_id_map.py
====================

Offline extractor that produces lua/card_id_map.lua — a table mapping
integer TTS CardIDs to human-readable card names.

Approach:
  1. Walk Mods/Workshop/3408533548.json and collect every Card-type
     object's CardID along with its CustomDeck sprite-sheet entry
     (FaceURL, NumWidth, NumHeight).
  2. Also collect any non-empty Nickname as a direct name — those
     don't need image matching.
  3. For the rest, download each unique sprite sheet, crop the tile
     indexed by (CardID mod 100), and compute a perceptual hash (phash).
  4. Download each card's reference image from data/card_database.json
     (image_url field) and compute its phash.
  5. For each unmatched CardID, pick the reference with the smallest
     Hamming distance to the cropped tile's phash and emit
     CARD_ID_MAP[card_id] = reference_name.
  6. Write lua/card_id_map.lua.

Run from project root:
    uv run python scripts/build_card_id_map.py
Options:
    --dry-run     print stats, do not write lua/card_id_map.lua
    --verbose     print per-card match details
    --max-distance N  reject matches with Hamming distance > N (default 40)
    --refresh     ignore the auto_match.json cache and redo nickname +
                  phash matching from scratch.

MANUAL_OVERRIDES (below) lets us hand-map CardIDs whose tile art is too
distant from any reference image for the perceptual-hash matcher. The
script is fail-loud: if any CardID in the mod JSON remains unmapped
after auto-match + overrides, it exits with a non-zero status and
prints the sheet/tile coordinates needed to identify each tile.

Cache:
    scripts/cache/auto_match.json — caches the (nickname + phash-matched)
    portion of the work, keyed by sha1 of the mod JSON and the card
    database. Lets the script rerun in well under a second when only
    MANUAL_OVERRIDES has changed. Pass --refresh to bust it.
"""

from __future__ import annotations

import argparse
import hashlib
import json
import sys
import time
from collections.abc import Iterator
from dataclasses import dataclass, field
from pathlib import Path

import imagehash
import requests
from PIL import Image

PROJECT_ROOT = Path(__file__).resolve().parent.parent
MOD_JSON = PROJECT_ROOT / "Mods" / "Workshop" / "3408533548.json"
CARD_DB = PROJECT_ROOT / "data" / "card_database.json"
OUT_LUA = PROJECT_ROOT / "lua" / "card_id_map.lua"
CACHE_DIR = PROJECT_ROOT / "scripts" / "cache"
# JSON sidecar holding the auto-match step's result so iterating on
# MANUAL_OVERRIDES doesn't redo the (expensive) phash work. Invalidated
# automatically if MOD_JSON or CARD_DB changes (sha1 of each is stored).
AUTOMATCH_CACHE = CACHE_DIR / "auto_match.json"

# Manual CardID → canonical card name overrides for cards the perceptual-
# hash matcher can't resolve against card_database.json references. Used
# when image variance (re-grade, crop, alt art) pushes the Hamming distance
# above --max-distance, but visual identification confirms the card.
#
# UPKEEP: When this script exits with "unmapped CardIDs remain", inspect
# the sheet/tile coordinates it prints, identify each card, and add it
# here. The name MUST match a "name" field in data/card_database.json
# exactly (the script verifies this and refuses to write the map if not).
# Known mod-authored Nickname typos. The mod ships a handful of physical
# cards/standees whose Nickname is misspelled relative to the canonical
# card_database.json name (e.g. "Muq'Tovar" vs "Muq'Tovor"). build_card_id_map
# pipes Nicknames through verbatim, so without correction those CardIDs map to
# a name absent from CARD_DB and the unit can't be deployed ("card not found in
# database"). Keyed by the misspelled Nickname so it fixes every CardID sharing
# the typo at once and survives CardID renumbering. Targets are validated
# against card_database.json (fail-loud) before the map is written.
NICKNAME_CORRECTIONS: dict[str, str] = {
    "Muq'Tovar, Bodybreaker": "Muq'Tovor, Bodybreaker",
    "Twinblade Skirmisher": "Twinblades Skirmisher",
    "Efigy of Chaos": "Effigy of Chaos",
    "Fasrsight Ambusher": "Farsight Ambusher",
}

MANUAL_OVERRIDES: dict[int, str] = {
    # Sheet 179 (Grieza set): 14 tiles where phash distance to the reference
    # exceeded the matcher threshold. Visually identified against the
    # downloaded sheet image — see docs/dev/debug_spawn.md for the rationale.
    17900: "Somber Surrender",
    17903: "Tear of Gold",
    17904: "Tear of Gold",
    17905: "Tear of Gold",
    17906: "Umberland Lantern",
    17907: "Umberland Lantern",
    17909: "Rush of Salvation",
    17910: "Rush of Salvation",
    17914: "Pact of Demise",
    17915: "Somber Surrender",
    17924: "Griza, Lingering Wound",
    17929: "Revalis Penitent",
    17930: "Revalis Penitent",
    17931: "Epher, the Setting Sun",
    # v14.2.2 Reinforcement Packs (2026-09-05). The author shipped these on
    # sheets 150-177 / CardIDs 15000-17700, 13 of which collide with existing
    # physical cards; scripts/fix_pack_card_ids.py renumbers them to sheets
    # 900-927 / CardIDs 90000-92700 (run it BEFORE this script). Identified
    # by vision against the 28 face sheets; names match data/card_database.json.
    90000: "Liastrum Accumulator",
    90100: "Thaumite Mercenary",
    90200: "Athan, Prime Decimator",
    90300: "Salvage",
    90400: "Crackling Trap",
    90500: "Liastrum Decimation",
    90600: "Expiatrine Scourge",
    90700: "Oskarite Blade",
    90800: "Myrkosian Magnifier",
    90900: "Avakran Flute",
    91000: "Mashr",
    91100: "Masarin Deathsinger",
    91200: "Champion of Drav",
    91300: "Horrific Archery",
    91400: "Soul Mimicry",
    91500: "Choice of Malady",
    91600: "Discordant Voice",
    91700: "Gilded Sentries",
    91800: "Siro, Hand of Law",
    91900: "Twisted Charity",
    92000: "Demand Confession",
    92100: "Triumvirate Liturgy",
    92200: "Murder of Shriekers",
    92300: "Behemoth Khuyakine",
    92400: "Irynia and Aratan",
    92500: "Raptor's Lift",
    92600: "Landshift",
    92700: "Ymirian Rage",
}


def _cache_path_for_url(url: str, suffix: str) -> Path:
    h = hashlib.sha1(url.encode("utf-8")).hexdigest()[:16]
    return CACHE_DIR / f"{h}{suffix}"


def download_image(url: str, *, retries: int = 3) -> Path:
    """Download a URL into CACHE_DIR, returning the local path. Cached."""
    dest = _cache_path_for_url(url, ".jpg")
    if dest.exists() and dest.stat().st_size > 0:
        return dest
    last_err: Exception | None = None
    for attempt in range(retries):
        try:
            r = requests.get(url, timeout=30, headers={"User-Agent": "malediction-extractor/1.0"})
            r.raise_for_status()
            dest.write_bytes(r.content)
            return dest
        except Exception as e:  # catches network/HTTP/parse errors uniformly
            last_err = e
            time.sleep(1.5 * (attempt + 1))
    raise RuntimeError(f"failed to download {url}: {last_err}")


def crop_tile(sheet_path: Path, num_width: int, num_height: int, tile_index: int) -> Image.Image:
    """Return the tile_index-th tile from a sprite sheet (row-major, 0-indexed)."""
    sheet = Image.open(sheet_path).convert("RGB")
    tile_w = sheet.width // num_width
    tile_h = sheet.height // num_height
    row = tile_index // num_width
    col = tile_index % num_width
    left = col * tile_w
    upper = row * tile_h
    return sheet.crop((left, upper, left + tile_w, upper + tile_h))


def phash_of(img: Image.Image) -> imagehash.ImageHash:
    return imagehash.phash(img, hash_size=16)  # 256-bit hash for finer discrimination


def hash_all_tiles(cards: list[CardInfo], *, verbose: bool = False) -> dict[int, imagehash.ImageHash]:
    """Download each unique sprite sheet once, hash every referenced tile.

    Returns {card_id: phash} covering only anonymous cards (named ones
    don't need image matching).
    """
    unnamed = [c for c in cards if not c.nickname and c.face_url]
    # Group by sheet URL so each sheet downloads exactly once
    by_sheet: dict[str, list[CardInfo]] = {}
    for c in unnamed:
        by_sheet.setdefault(c.face_url, []).append(c)

    result: dict[int, imagehash.ImageHash] = {}
    for url, group in sorted(by_sheet.items()):
        try:
            sheet_path = download_image(url)
        except Exception as e:
            print(f"  WARN: skipping sheet {url}: {e}", file=sys.stderr)
            continue
        nw = group[0].num_width
        nh = group[0].num_height
        if verbose:
            print(f"  sheet {url[-32:]} -> {len(group)} cards ({nw}x{nh})")
        for c in group:
            tile = crop_tile(sheet_path, nw, nh, c.tile_index)
            result[c.card_id] = phash_of(tile)
    return result


@dataclass
class ReferenceCard:
    name: str
    image_url: str
    phash: imagehash.ImageHash = field(default=None)  # type: ignore[assignment]


def load_references(card_db_path: Path, *, verbose: bool = False) -> list[ReferenceCard]:
    """Load every card entry from data/card_database.json, download its
    reference image, compute phash. Entries without image_url are skipped.
    """
    with card_db_path.open("r", encoding="utf-8") as f:
        db = json.load(f)
    refs: list[ReferenceCard] = []
    for entry in db.get("cards", []):
        url = entry.get("image_url")
        name = entry.get("name")
        if not url or not name:
            continue
        try:
            path = download_image(url)
            img = Image.open(path).convert("RGB")
        except Exception as e:
            print(f"  WARN: skipping reference {name}: {e}", file=sys.stderr)
            continue
        refs.append(ReferenceCard(name=name, image_url=url, phash=phash_of(img)))
        if verbose:
            print(f"    ref {name}")
    return refs


def match_hashes(
    phys: dict[int, imagehash.ImageHash],
    refs: list[ReferenceCard],
    *,
    max_distance: int,
    verbose: bool = False,
) -> tuple[dict[int, str], list[int]]:
    """For each physical CardID, find the reference with the smallest
    Hamming distance. Returns (card_id -> name, unmatched card_ids).
    """
    matched: dict[int, str] = {}
    unmatched: list[int] = []
    for cid, h in sorted(phys.items()):
        best = None
        best_dist = None
        for r in refs:
            d = h - r.phash
            if best_dist is None or d < best_dist:
                best_dist = d
                best = r
        if best is not None and best_dist is not None and best_dist <= max_distance:
            matched[cid] = best.name
            if verbose:
                print(f"    {cid} -> {best.name} (dist={best_dist})")
        else:
            unmatched.append(cid)
            if verbose:
                print(f"    {cid} -> UNMATCHED (best dist={best_dist})")
    return matched, unmatched


def write_lua_map(final: dict[int, str], out_path: Path) -> None:
    """Write final map as a Lua global table. Sorted by CardID."""
    lines: list[str] = []
    lines.append("-- GENERATED by scripts/build_card_id_map.py — do not edit by hand.")
    lines.append("-- Maps TTS CardID integers to canonical card names.")
    lines.append("-- Regenerate by running: uv run python scripts/build_card_id_map.py")
    lines.append("")
    lines.append("CARD_ID_MAP = {")
    for cid in sorted(final):
        name = final[cid].replace("\\", "\\\\").replace('"', '\\"')
        lines.append(f'    [{cid}] = "{name}",')
    lines.append("}")
    lines.append("")
    # newline="\n" so a Windows run emits LF (stylua config requires Unix
    # endings); the default would translate to CRLF and fail pre-commit.
    out_path.write_text("\n".join(lines), encoding="utf-8", newline="\n")


@dataclass
class CardInfo:
    card_id: int
    nickname: str
    face_url: str
    num_width: int
    num_height: int
    sheet_id: int  # card_id // 100
    tile_index: int  # card_id % 100


def _walk(obj) -> Iterator[dict]:
    """Yield every dict node in a nested JSON structure."""
    if isinstance(obj, dict):
        yield obj
        for v in obj.values():
            yield from _walk(v)
    elif isinstance(obj, list):
        for v in obj:
            yield from _walk(v)


def collect_card_infos(mod_json_path: Path) -> list[CardInfo]:
    """Walk the mod JSON and return one CardInfo per unique CardID.

    If the same CardID appears in multiple places, the first one wins,
    except that a non-empty Nickname is always preferred over an empty one.
    """
    with mod_json_path.open("r", encoding="utf-8") as f:
        data = json.load(f)

    by_id: dict[int, CardInfo] = {}
    for node in _walk(data):
        if node.get("Name") not in ("Card", "CardCustom"):
            continue
        cid = node.get("CardID")
        custom = node.get("CustomDeck")
        if not isinstance(cid, int) or not isinstance(custom, dict) or not custom:
            continue
        # CustomDeck is {"<sheet_id>": {FaceURL, NumWidth, NumHeight, ...}}
        sheet_id = cid // 100
        sheet_key = str(sheet_id)
        entry = custom.get(sheet_key)
        if entry is None:
            # CardID may reference a different sheet key format; try the sole key
            if len(custom) == 1:
                entry = next(iter(custom.values()))
            else:
                continue
        face = entry.get("FaceURL") or ""
        nw = int(entry.get("NumWidth") or 1)
        nh = int(entry.get("NumHeight") or 1)
        info = CardInfo(
            card_id=cid,
            nickname=(node.get("Nickname") or "").strip(),
            face_url=face,
            num_width=nw,
            num_height=nh,
            sheet_id=sheet_id,
            tile_index=cid % 100,
        )
        existing = by_id.get(cid)
        if existing is None:
            by_id[cid] = info
        elif not existing.nickname and info.nickname:
            by_id[cid] = info  # prefer named variant
    return sorted(by_id.values(), key=lambda c: c.card_id)


def _file_sha1(path: Path) -> str:
    h = hashlib.sha1()
    with path.open("rb") as f:
        for chunk in iter(lambda: f.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()


def main() -> int:
    ap = argparse.ArgumentParser(description="Build lua/card_id_map.lua")
    ap.add_argument("--dry-run", action="store_true")
    ap.add_argument("--verbose", action="store_true")
    ap.add_argument(
        "--max-distance",
        type=int,
        default=40,
        help="reject phash matches with Hamming distance > N (default 40, "
        "matches the threshold the current card_id_map.lua was generated with)",
    )
    ap.add_argument(
        "--refresh",
        action="store_true",
        help="ignore auto_match.json cache and redo nickname + phash matching",
    )
    args = ap.parse_args()

    if not MOD_JSON.exists():
        print(f"ERROR: mod JSON not found at {MOD_JSON}", file=sys.stderr)
        return 1
    if not CARD_DB.exists():
        print(f"ERROR: card database not found at {CARD_DB}", file=sys.stderr)
        return 1
    CACHE_DIR.mkdir(parents=True, exist_ok=True)

    print(f"[card-id-map] mod JSON : {MOD_JSON}")
    print(f"[card-id-map] card DB  : {CARD_DB}")
    print(f"[card-id-map] output   : {OUT_LUA}")
    print(f"[card-id-map] cache    : {CACHE_DIR}")

    cards = collect_card_infos(MOD_JSON)
    print(f"[card-id-map] collected {len(cards)} unique CardIDs from mod JSON")
    named = [c for c in cards if c.nickname]
    unnamed = [c for c in cards if not c.nickname]
    print(f"[card-id-map]   with nickname: {len(named)}")
    print(f"[card-id-map]   anonymous   : {len(unnamed)}")

    if args.verbose:
        for c in cards[:10]:
            print(f"    {c.card_id}: nick={c.nickname!r} sheet={c.sheet_id} tile={c.tile_index}")

    # Check the auto-match cache: if the set of (CardID + sheet/tile coords)
    # is unchanged AND the card-DB content is unchanged, the phash work
    # would produce the same result, so skip it. We key on the extracted
    # CardInfo list rather than the raw mod-JSON sha so `build_lua.py --mod`
    # (which mutates the JSON's embedded script string but never the card
    # geometry) doesn't gratuitously bust the cache.
    cards_key = hashlib.sha1(
        json.dumps(
            [(c.card_id, c.face_url, c.num_width, c.num_height, c.nickname) for c in cards],
            ensure_ascii=False,
            sort_keys=True,
        ).encode("utf-8")
    ).hexdigest()
    db_sha = _file_sha1(CARD_DB)
    cache_data: dict | None = None
    if AUTOMATCH_CACHE.exists() and not args.refresh:
        try:
            with AUTOMATCH_CACHE.open("r", encoding="utf-8") as f:
                cached = json.load(f)
            if cached.get("cards_key") == cards_key and cached.get("db_sha") == db_sha:
                cache_data = cached
        except Exception as e:
            print(f"[card-id-map] WARN: ignoring stale auto-match cache ({e})", file=sys.stderr)

    if cache_data is not None:
        print(f"[card-id-map] using cached auto-match ({AUTOMATCH_CACHE.name}); pass --refresh to redo")
        nickname_map = {int(k): v for k, v in cache_data["nickname"].items()}
        image_matched = {int(k): v for k, v in cache_data["image_matched"].items()}
        print(f"[card-id-map]   from cache: {len(nickname_map)} nickname, {len(image_matched)} image-matched")
    else:
        print("[card-id-map] hashing physical sprite-sheet tiles ...")
        phys_hashes = hash_all_tiles(cards, verbose=args.verbose)
        print(f"[card-id-map]   hashed {len(phys_hashes)} tiles")

        print("[card-id-map] loading reference images from card database ...")
        refs = load_references(CARD_DB, verbose=args.verbose)
        print(f"[card-id-map]   loaded {len(refs)} references")

        print("[card-id-map] matching physical tiles against references ...")
        image_matched, unmatched = match_hashes(phys_hashes, refs, max_distance=args.max_distance, verbose=args.verbose)
        print(f"[card-id-map]   matched   : {len(image_matched)}")
        print(f"[card-id-map]   unmatched : {len(unmatched)}")

        nickname_map = {c.card_id: c.nickname for c in cards if c.nickname}

        # Persist the auto-match results so override-only re-runs are fast.
        AUTOMATCH_CACHE.write_text(
            json.dumps(
                {
                    "cards_key": cards_key,
                    "db_sha": db_sha,
                    "nickname": {str(k): v for k, v in nickname_map.items()},
                    "image_matched": {str(k): v for k, v in image_matched.items()},
                },
                ensure_ascii=False,
                indent=2,
                sort_keys=True,
            ),
            encoding="utf-8",
        )
        print(f"[card-id-map] wrote auto-match cache {AUTOMATCH_CACHE}")

    # Load db names once for correction + override validation.
    with CARD_DB.open("r", encoding="utf-8") as f:
        db_names = {c["name"] for c in json.load(f).get("cards", []) if c.get("name")}

    # Correct known mod-authored Nickname typos before merging so misspelled
    # physical cards/standees resolve to their canonical CARD_DB name.
    bad_corrections = sorted({v for v in NICKNAME_CORRECTIONS.values() if v not in db_names})
    if bad_corrections:
        print(
            "[card-id-map] ERROR: NICKNAME_CORRECTIONS targets not in card_database.json:",
            file=sys.stderr,
        )
        for nm in bad_corrections:
            print(f"    {nm!r}", file=sys.stderr)
        return 1
    corrected = 0
    for cid, name in list(nickname_map.items()):
        fixed = NICKNAME_CORRECTIONS.get(name)
        if fixed and fixed != name:
            nickname_map[cid] = fixed
            corrected += 1
    if corrected:
        print(f"[card-id-map]   nickname typos corrected: {corrected}")

    # Merge nickname-based direct names with image-matched names
    final: dict[int, str] = dict(nickname_map)
    for cid, name in image_matched.items():
        final.setdefault(cid, name)
    print(f"[card-id-map]   final map : {len(final)} entries")

    # Apply manual overrides (manual wins over auto-match if both exist, with a warning)
    applied, conflicts, bad_names = 0, [], []
    for cid, name in MANUAL_OVERRIDES.items():
        if name not in db_names:
            bad_names.append((cid, name))
            continue
        if cid in final and final[cid] != name:
            conflicts.append((cid, final[cid], name))
        final[cid] = name
        applied += 1
    if bad_names:
        print(
            "[card-id-map] ERROR: MANUAL_OVERRIDES references names not in card_database.json:",
            file=sys.stderr,
        )
        for cid, name in bad_names:
            print(f"    [{cid}] = {name!r}", file=sys.stderr)
        return 1
    if conflicts:
        print(
            f"[card-id-map] WARN: {len(conflicts)} overrides differed from auto-match (manual wins):",
            file=sys.stderr,
        )
        for cid, auto, manual in conflicts:
            print(f"    [{cid}] auto={auto!r} -> manual={manual!r}", file=sys.stderr)
    print(f"[card-id-map]   manual overrides applied: {applied}")

    # Fail-loud: any mod CardID still unmapped is a hard error
    all_mod_cids = {c.card_id for c in cards}
    still_unmapped = sorted(all_mod_cids - final.keys())
    if still_unmapped:
        by_id = {c.card_id: c for c in cards}
        print(
            f"\n[card-id-map] ERROR: {len(still_unmapped)} CardIDs in the mod JSON are unmapped.",
            file=sys.stderr,
        )
        print(
            "[card-id-map] Identify each tile (face URL + tile_index within the sheet) and add to MANUAL_OVERRIDES:",
            file=sys.stderr,
        )
        for cid in still_unmapped:
            c = by_id[cid]
            print(
                f'    {cid}: "<name>",  # sheet {c.sheet_id}, tile {c.tile_index}, face={c.face_url}',
                file=sys.stderr,
            )
        return 2

    if args.dry_run:
        print("[card-id-map] --dry-run set, not writing lua/card_id_map.lua")
        return 0

    write_lua_map(final, OUT_LUA)
    print(f"[card-id-map] wrote {OUT_LUA}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
