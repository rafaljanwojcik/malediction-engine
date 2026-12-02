"""
Two-phase card scraper for Malediction cards from malediction.gg.

Phase 1 (download): Downloads all card pages to _card_pages/ directory.
Phase 2 (parse):    Parses local HTML files into card_database.json.

Usage:
    python scripts/scrape_cards.py download   # Phase 1: download HTML pages
    python scripts/scrape_cards.py parse      # Phase 2: parse local HTML into JSON
    python scripts/scrape_cards.py            # Both phases
"""

import html as html_module
import json
import os
import re
import sys
import time
import urllib.request

BASE_DIR = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CONTENT_LIBRARY = os.path.join(BASE_DIR, "Malediction - Content Library.html")
PAGES_DIR = os.path.join(BASE_DIR, "_card_pages")
OUTPUT_FILE = os.path.join(BASE_DIR, "data", "card_database.json")
DELAY_SECONDS = 1.0


def extract_slugs_from_library(library_html):
    """Extract card info from saved content library HTML."""
    cards = []
    pattern = re.compile(
        r"<a[^>]*"
        r'href="https://malediction\.gg/card/([^/"]+)/"[^>]*'
        r'data-full-art="([^"]*)"[^>]*'
        r'data-resource-name="([^"]*)"',
        re.DOTALL,
    )
    pattern2 = re.compile(
        r"<a[^>]*"
        r'data-full-art="([^"]*)"[^>]*'
        r'data-resource-name="([^"]*)"[^>]*'
        r'data-resource-page-url="https://malediction\.gg/card/([^/"]+)/"',
        re.DOTALL,
    )

    for m in pattern.finditer(library_html):
        cards.append(
            {
                "slug": m.group(1),
                "image_url": m.group(2),
                "name": html_module.unescape(m.group(3)),
            }
        )

    if not cards:
        for m in pattern2.finditer(library_html):
            cards.append(
                {
                    "slug": m.group(3),
                    "image_url": m.group(1),
                    "name": html_module.unescape(m.group(2)),
                }
            )

    seen = set()
    unique = []
    for c in cards:
        if c["slug"] not in seen:
            seen.add(c["slug"])
            unique.append(c)
    return unique


# ── Phase 1: Download ──────────────────────────────────────────────


def download_all(card_list):
    """Download all card pages to local directory. Skips already downloaded."""
    os.makedirs(PAGES_DIR, exist_ok=True)

    downloaded = 0
    skipped = 0
    errors = []

    for i, card_info in enumerate(card_list):
        slug = card_info["slug"]
        filepath = os.path.join(PAGES_DIR, f"{slug}.html")

        if os.path.exists(filepath):
            skipped += 1
            continue

        print(f"[{i + 1}/{len(card_list)}] Downloading {card_info['name']}...")
        try:
            url = f"https://malediction.gg/card/{slug}/"
            req = urllib.request.Request(url, headers={"User-Agent": "Mozilla/5.0"})
            with urllib.request.urlopen(req, timeout=20) as resp:
                html = resp.read().decode("utf-8")
            with open(filepath, "w", encoding="utf-8") as f:
                f.write(html)
            downloaded += 1
        except Exception as e:
            print(f"  ERROR: {e}")
            errors.append(f"{slug}: {e}")

        time.sleep(DELAY_SECONDS)

    print(f"\nDownload complete: {downloaded} new, {skipped} already cached, {len(errors)} errors")
    if errors:
        for e in errors:
            print(f"  - {e}")


# ── Phase 2: Parse ─────────────────────────────────────────────────


def clean_text(text):
    """Remove HTML tags, unescape entities, normalize whitespace."""
    text = re.sub(r"<[^>]+>", "", text)
    text = html_module.unescape(text)
    text = re.sub(r"\s+", " ", text).strip()
    return text


def extract_chips_between(heading, text):
    """Extract compChipLabel spans between a heading and the next heading."""
    heading_pattern = re.compile(rf'<p class="ttl-5 ark d-on-surface-cl">\s*{heading}\s*</p>', re.DOTALL)
    m = heading_pattern.search(text)
    if not m:
        return []
    start = m.end()
    next_heading = re.search(r'<p class="ttl-5 ark d-on-surface-cl">', text[start:])
    end = start + next_heading.start() if next_heading else len(text)
    region = text[start:end]
    chips = re.findall(r'<span class="compChipLabel tx-sml xs-letter-spc">(.*?)</span>', region)
    return [clean_text(c) for c in chips]


def parse_card_page(page_html, card_info):
    """Parse a single card page HTML into structured data."""
    card = {
        "name": card_info["name"],
        "slug": card_info["slug"],
        "image_url": card_info["image_url"],
    }

    # Fallback image from page
    if not card["image_url"]:
        img_match = re.search(r'<img class="cardMedia[^"]*" src="([^"]+)"', page_html)
        if img_match:
            card["image_url"] = img_match.group(1)

    # Extract display section
    start = page_html.find('id="LoggedResourceDisplayContainer"')
    end = page_html.find('id="SectionFloatingMenu"')
    if start < 0:
        start = 0
    if end < 0:
        end = len(page_html)
    section = page_html[start:end]

    # Clean section (remove SVG/script/style noise)
    section_clean = re.sub(r"<svg[^>]*>.*?</svg>", "", section, flags=re.DOTALL)
    section_clean = re.sub(r"<script[^>]*>.*?</script>", "", section_clean, flags=re.DOTALL)
    section_clean = re.sub(r"<style[^>]*>.*?</style>", "", section_clean, flags=re.DOTALL)

    # --- Faction ---
    faction_match = re.search(
        r'<p class="ttl-5 ark d-on-surface-cl">\s*Faction\s*</p>.*?'
        r'<p class="tx-nav d-on-surface-cl">\s*(.*?)\s*</p>',
        section_clean,
        re.DOTALL,
    )
    if faction_match:
        card["faction"] = clean_text(faction_match.group(1))

    # --- Stats ---
    stats = {}
    stat_map = {
        "statusAttack": "accuracy",
        "statusPowerHit": "power_hit",
        "statusPowerGraze": "power_graze",
        "statusRange": "range",
        "statusMovement": "speed",
        "statusDefense": "defense",
        "statusHealth": "health",
    }
    for css_class, stat_name in stat_map.items():
        m = re.search(rf'class="[^"]*{css_class}[^"]*">\s*(\d+)\s*<', section)
        if m:
            stats[stat_name] = int(m.group(1))
    if stats:
        card["stats"] = stats

    # --- Skills & Specifications ---
    skills = extract_chips_between("Skills", section_clean)
    specs = extract_chips_between("Specifications", section_clean)

    if skills:
        card["skills"] = skills
    if specs:
        card["specifications"] = specs

    # --- Card type classification ---
    specs_lower = [s.lower() for s in specs]

    if "seeker" in specs_lower:
        card["card_type"] = "seeker"
    elif "terrain" in specs_lower:
        card["card_type"] = "terrain"
    elif "spell" in specs_lower:
        if "swift" in specs_lower:
            card["card_type"] = "swift"
        elif "channel" in specs_lower:
            card["card_type"] = "channel"
        else:
            card["card_type"] = "spell"
    elif "attachment" in specs_lower:
        if "relic" in specs_lower:
            card["card_type"] = "relic"
        else:
            card["card_type"] = "attachment"
    elif "unit" in specs_lower:
        card["card_type"] = "unit"
    elif "legacy" in specs_lower:
        card["card_type"] = "legacy"
    else:
        card["card_type"] = "unknown"

    # --- Rank ---
    for rank in ["Basic", "Elite", "Legendary"]:
        if rank in specs:
            card["rank"] = rank.lower()
            break

    # --- Subtypes (non-classification specs) ---
    classification_words = {
        "unit",
        "seeker",
        "spell",
        "swift",
        "channel",
        "terrain",
        "attachment",
        "item",
        "relic",
        "legacy",
        "basic",
        "elite",
        "legendary",
    }
    subtypes = [s for s in specs if s.lower() not in classification_words]
    if subtypes:
        card["subtypes"] = subtypes

    return card


def parse_all(card_list):
    """Parse all downloaded card pages into card_database.json."""
    cards = []
    errors = []

    for card_info in card_list:
        slug = card_info["slug"]
        filepath = os.path.join(PAGES_DIR, f"{slug}.html")

        if not os.path.exists(filepath):
            errors.append(f"{slug}: HTML file missing")
            continue

        try:
            with open(filepath, encoding="utf-8") as f:
                page_html = f.read()
            card_data = parse_card_page(page_html, card_info)
            cards.append(card_data)
        except Exception as e:
            errors.append(f"{slug}: {e}")

    # Save
    output = {
        "version": "1.0",
        "source": "https://malediction.gg/content-library/",
        "scraped_at": time.strftime("%Y-%m-%d %H:%M:%S"),
        "total_cards": len(cards),
        "note": "Stats (accuracy, power, range, speed, defense, health) only present on unit/seeker cards. "
        "Full ability text and echo cost are on card images only - not available in HTML. "
        "Skills listed here are keyword names only.",
        "cards": cards,
    }

    with open(OUTPUT_FILE, "w", encoding="utf-8") as f:
        json.dump(output, f, indent=2, ensure_ascii=False)

    # Summary
    print(f"Parsed {len(cards)} cards -> {OUTPUT_FILE}")
    if errors:
        print(f"\n{len(errors)} errors:")
        for e in errors:
            print(f"  - {e}")

    type_counts = {}
    for c in cards:
        ct = c.get("card_type", "unknown")
        type_counts[ct] = type_counts.get(ct, 0) + 1
    print("\nCard type breakdown:")
    for ct, count in sorted(type_counts.items()):
        print(f"  {ct}: {count}")


def main():
    if not os.path.exists(CONTENT_LIBRARY):
        print(f"Error: {CONTENT_LIBRARY} not found.")
        sys.exit(1)

    with open(CONTENT_LIBRARY, encoding="utf-8") as f:
        library_html = f.read()

    card_list = extract_slugs_from_library(library_html)
    print(f"Found {len(card_list)} cards in content library")

    mode = sys.argv[1] if len(sys.argv) > 1 else "both"

    if mode in ("download", "both"):
        download_all(card_list)

    if mode in ("parse", "both"):
        parse_all(card_list)


if __name__ == "__main__":
    main()
