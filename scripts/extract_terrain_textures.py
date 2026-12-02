"""
Scan Saves/TS_Save_1.json for terrain prefab Custom_Token objects, group by
terrain card name (Nickname) + texture URL, and emit data/terrain_textures.json
with cached-texture filename hints for each variant.

Run:
    python scripts/extract_terrain_textures.py
"""

from __future__ import annotations

import argparse
import json
import os
import re
import urllib.parse
import urllib.request
from collections import OrderedDict

BASE_DIR = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
SAVE_PATH = os.path.join(BASE_DIR, "Saves", "TS_Save_1.json")
DB_PATH = os.path.join(BASE_DIR, "data", "card_database.json")
IMAGES_DIR = os.path.join(BASE_DIR, "Mods", "Images")
OUT_PATH = os.path.join(BASE_DIR, "data", "terrain_textures.json")

# TTS Nicknames don't always exactly match the card_database.json `name` field.
# Map alternate-spelling Nicknames seen in saves to their canonical card name
# so the extract picks them up. Add new entries when the audit shows a known
# terrain set's Nickname missing from the output.
NICKNAME_ALIASES = {
    "Noxious Fleshgarden": "Noxious Fleshgardens",
}


def _strip_scheme(url: str) -> str:
    """Strip the leading scheme (http://, https://) — TTS removes it before encoding."""
    if "://" in url:
        return url.split("://", 1)[1]
    return url


def candidate_filenames(url: str) -> list[str]:
    """
    Generate candidate cached filenames TTS might use for this URL.

    TTS has historically used a couple of schemes for naming the on-disk cache
    in Mods/Images/. We try them in order and let the caller probe disk.
    Order:
      1. URL-encode the scheme-stripped URL via urllib.parse.quote(safe="")
         + ".png" (the algorithm called out in the spec).
      2. Same as (1) but lower-cased.
      3. Strip everything except [a-zA-Z0-9] from the full URL + ".png" — this
         is what the current TTS build (April 2026) actually produces.
      4. Same as (3) lower-cased.
    """
    scheme_stripped = _strip_scheme(url)
    quoted = urllib.parse.quote(scheme_stripped, safe="") + ".png"
    alnum = re.sub(r"[^a-zA-Z0-9]", "", url) + ".png"
    return [quoted, quoted.lower(), alnum, alnum.lower()]


def resolve_cached_filename(url: str) -> tuple[str, str, bool]:
    """
    Return (cached_filename, cached_path, exists).

    Tries each candidate; first one present on disk wins. Otherwise returns
    the first candidate as a best guess with exists=False.
    """
    candidates = candidate_filenames(url)
    for cand in candidates:
        path = os.path.join(IMAGES_DIR, cand)
        if os.path.exists(path):
            return cand, path, True
    # Best guess: the alnum-stripped form, since that's what current TTS uses.
    best_guess = candidates[2] if len(candidates) >= 3 else candidates[0]
    return best_guess, os.path.join(IMAGES_DIR, best_guess), False


def load_terrain_card_names(db_path: str) -> set[str]:
    with open(db_path, encoding="utf-8") as f:
        db = json.load(f)
    cards = db.get("cards", [])
    return {c["name"] for c in cards if c.get("card_type") == "terrain" and c.get("name")}


def walk_save(node, terrain_names: set[str], hits: list[dict]) -> None:
    """
    Recursively walk the save tree and collect terrain prefab info.

    A terrain prefab is a dict with:
      - Name == "Custom_Token"
      - CustomImage.ImageURL set
      - Nickname matching one of the terrain card names.
    """
    if isinstance(node, dict):
        if node.get("Name") == "Custom_Token":
            ci = node.get("CustomImage")
            nick = node.get("Nickname")
            canonical = NICKNAME_ALIASES.get(nick, nick)
            if isinstance(ci, dict) and canonical in terrain_names:
                url = ci.get("ImageURL")
                if url:
                    transform = node.get("Transform") or {}
                    scale = transform.get("scaleX") or transform.get("ScaleX")
                    hits.append(
                        {
                            "card_name": canonical,
                            "url": url,
                            "guid": node.get("GUID"),
                            "scale": scale,
                        }
                    )
        # Recurse into all values; nested ContainedObjects, ChildObjects, etc.
        for v in node.values():
            walk_save(v, terrain_names, hits)
    elif isinstance(node, list):
        for v in node:
            walk_save(v, terrain_names, hits)


def download_texture(url: str, dest_path: str) -> bool:
    """Fetch the texture URL and save to dest_path. Returns True on success."""
    try:
        req = urllib.request.Request(url, headers={"User-Agent": "Mozilla/5.0"})
        with urllib.request.urlopen(req, timeout=30) as resp:
            data = resp.read()
        os.makedirs(os.path.dirname(dest_path), exist_ok=True)
        with open(dest_path, "wb") as f:
            f.write(data)
        return True
    except Exception as e:
        print(f"  download failed: {e}")
        return False


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument(
        "--download-missing",
        action="store_true",
        help="HTTP-fetch any texture URL whose cached file is missing on disk and store "
        "it under Mods/Images/ with the alphanumeric-stripped filename TTS uses.",
    )
    args = parser.parse_args()

    if not os.path.exists(SAVE_PATH):
        raise SystemExit(f"Save file not found: {SAVE_PATH}")
    if not os.path.exists(DB_PATH):
        raise SystemExit(f"Card database not found: {DB_PATH}")

    terrain_names = load_terrain_card_names(DB_PATH)
    print(f"Loaded {len(terrain_names)} terrain card name(s) from card_database.json")

    with open(SAVE_PATH, encoding="utf-8") as f:
        save_data = json.load(f)

    hits: list[dict] = []
    walk_save(save_data, terrain_names, hits)
    print(f"Found {len(hits)} terrain prefab placements in save")

    # Group by (card_name, url). Preserve first-seen ordering.
    grouped: OrderedDict[str, OrderedDict[str, dict]] = OrderedDict()
    for hit in hits:
        cname = hit["card_name"]
        url = hit["url"]
        by_url = grouped.setdefault(cname, OrderedDict())
        if url not in by_url:
            cached_filename, _cached_path, exists = resolve_cached_filename(url)
            by_url[url] = {
                "texture_url": url,
                "cached_filename": cached_filename,
                "exists": exists,
                "scale": hit.get("scale"),
                "guids": [],
            }
        if hit.get("guid") and hit["guid"] not in by_url[url]["guids"]:
            by_url[url]["guids"].append(hit["guid"])

    # Optionally download missing textures so the editor can author against
    # them without first opening the bag in TTS to populate the cache.
    if args.download_missing:
        for cname, by_url in grouped.items():
            for url, info in by_url.items():
                if info["exists"]:
                    continue
                print(f"Downloading {cname} variant {url[:80]}...")
                if download_texture(url, os.path.join(IMAGES_DIR, info["cached_filename"])):
                    info["exists"] = True

    # Flatten into the schema described in the spec.
    output: OrderedDict[str, list[dict]] = OrderedDict()
    n_cards = 0
    n_variants = 0
    n_cached = 0
    for cname, by_url in grouped.items():
        variants = list(by_url.values())
        if not variants:
            continue
        n_cards += 1
        n_variants += len(variants)
        n_cached += sum(1 for v in variants if v["exists"])
        output[cname] = variants

    os.makedirs(os.path.dirname(OUT_PATH), exist_ok=True)
    with open(OUT_PATH, "w", encoding="utf-8") as f:
        json.dump(output, f, indent=2, ensure_ascii=False)

    print(
        f"{n_cards} terrain cards with variants discovered, "
        f"{n_variants} total variants, "
        f"{n_cached} with cached textures present on disk"
    )
    print(f"Wrote {OUT_PATH}")


if __name__ == "__main__":
    main()
