"""
Extract representative card samples from the Malediction TTS save file.

Recursively finds all CardCustom objects (top-level and inside Decks/Bags),
groups them by type, and outputs a structured JSON with full card data for
a representative sample covering all card types.
"""

import json
import os

SAVE_PATH = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "Saves", "TS_Save_1.json")
OUTPUT_PATH = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "data", "card_samples.json")


def extract_card_fields(card, container_path="top-level"):
    """Extract all relevant fields from a card object."""
    custom_deck = card.get("CustomDeck", {})
    image_urls = {}
    for deck_id, deck_def in custom_deck.items():
        image_urls[deck_id] = {
            "FaceURL": deck_def.get("FaceURL", ""),
            "BackURL": deck_def.get("BackURL", ""),
            "NumWidth": deck_def.get("NumWidth"),
            "NumHeight": deck_def.get("NumHeight"),
        }

    return {
        "GUID": card.get("GUID", ""),
        "Name": card.get("Name", ""),
        "Nickname": card.get("Nickname", ""),
        "Description": card.get("Description", ""),
        "GMNotes": card.get("GMNotes", ""),
        "Tags": card.get("Tags", []),
        "CardID": card.get("CardID"),
        "LuaScript": card.get("LuaScript", "")[:500] if card.get("LuaScript") else "",
        "LuaScriptState": card.get("LuaScriptState", "")[:200] if card.get("LuaScriptState") else "",
        "XmlUI": card.get("XmlUI", "")[:200] if card.get("XmlUI") else "",
        "States": list(card.get("States", {}).keys()) if card.get("States") else [],
        "CustomDeck_ImageURLs": image_urls,
        "ContainerPath": container_path,
        "HideWhenFaceDown": card.get("HideWhenFaceDown"),
        "Hands": card.get("Hands"),
    }


def find_all_cards(objects, container_path="top-level"):
    """Recursively find all card objects."""
    cards = []
    for obj in objects:
        name = obj.get("Name", "")
        nickname = obj.get("Nickname", "")

        if name in ("CardCustom", "Card"):
            cards.append(extract_card_fields(obj, container_path))

        # Recurse into containers
        contained = obj.get("ContainedObjects", [])
        if contained:
            child_path = f"{container_path} > {nickname or name} ({obj.get('GUID', '?')})"
            cards.extend(find_all_cards(contained, child_path))

    return cards


def find_model_data(objects, container_path="top-level"):
    """Check Custom_Model objects for stat data in Description/GMNotes."""
    models = []
    for obj in objects:
        name = obj.get("Name", "")
        nickname = obj.get("Nickname", "")

        if name == "Custom_Model" and nickname:
            desc = obj.get("Description", "")
            gm_notes = obj.get("GMNotes", "")
            if desc or gm_notes:
                models.append(
                    {
                        "GUID": obj.get("GUID", ""),
                        "Nickname": nickname,
                        "Description": desc[:300],
                        "GMNotes": gm_notes[:300],
                        "ContainerPath": container_path,
                    }
                )

        contained = obj.get("ContainedObjects", [])
        if contained:
            child_path = f"{container_path} > {nickname or name} ({obj.get('GUID', '?')})"
            models.extend(find_model_data(contained, child_path))

    return models


def categorize_card(card):
    """Categorize a card based on available metadata."""
    desc = card["Description"].lower().strip()
    container = card["ContainerPath"].lower()

    if desc == "seeker":
        return "Seeker"
    elif desc == "terrain":
        return "Terrain"
    elif desc == "legacy":
        return "Legacy"
    elif "relic" in container:
        return "Relic"
    elif (
        "primal" in container
        or "legion" in container
        or "conclave" in container
        or "order" in container
        or "shattered" in container
    ):
        # Inside a faction deck — could be unit, spell, or item
        return "Faction Card (unit/spell/item)"
    elif "intro" in container or "precon" in container:
        return "Precon Card"
    elif card["Nickname"]:
        return "Named Card"
    else:
        return "Unknown"


def select_samples(all_cards):
    """Select a representative sample of cards across all types."""
    by_category = {}
    for card in all_cards:
        cat = categorize_card(card)
        by_category.setdefault(cat, []).append(card)

    samples = []
    sample_nicknames = set()

    def add_samples(category, count):
        available = [
            c for c in by_category.get(category, []) if c["Nickname"] and c["Nickname"] not in sample_nicknames
        ]
        for card in available[:count]:
            card["_sample_category"] = category
            samples.append(card)
            sample_nicknames.add(card["Nickname"])

    # Seekers — get at least 2
    add_samples("Seeker", 3)
    # Terrain
    add_samples("Terrain", 2)
    # Legacy
    add_samples("Legacy", 2)
    # Relics
    add_samples("Relic", 2)
    # Faction cards (these contain units, spells, items — we can't distinguish without stats)
    add_samples("Faction Card (unit/spell/item)", 6)
    # Precon
    add_samples("Precon Card", 2)
    # Named but uncategorized
    add_samples("Named Card", 2)

    return samples, by_category


def main():
    print(f"Loading save file: {SAVE_PATH}")
    with open(SAVE_PATH, encoding="utf-8") as f:
        save = json.load(f)

    objects = save.get("ObjectStates", [])
    print(f"Top-level objects: {len(objects)}")

    # Find all cards
    all_cards = find_all_cards(objects)
    print(f"Total cards found: {len(all_cards)}")

    # Check models for stat data
    all_models = find_model_data(objects)
    models_with_data = [m for m in all_models if m["Description"] or m["GMNotes"]]
    print(f"Custom_Model objects with Description/GMNotes: {len(models_with_data)}")

    # Categorize
    samples, by_category = select_samples(all_cards)

    # Print category summary
    print("\n=== CARD CATEGORIES ===")
    for cat, cards in sorted(by_category.items()):
        named = [c for c in cards if c["Nickname"]]
        print(f"  {cat}: {len(cards)} total, {len(named)} named")
        for c in named[:5]:
            print(f"    - {c['Nickname']} (CardID: {c.get('CardID')}, Container: {c['ContainerPath'][:80]})")
        if len(named) > 5:
            print(f"    ... and {len(named) - 5} more")

    # Print model findings
    print("\n=== CUSTOM_MODEL DESCRIPTION/GMNOTES ===")
    seen = set()
    for m in models_with_data:
        key = m["Nickname"]
        if key not in seen:
            seen.add(key)
            print(f"  {m['Nickname']}: Description='{m['Description'][:80]}', GMNotes='{m['GMNotes'][:80]}'")

    # Print samples
    print(f"\n=== SELECTED SAMPLES ({len(samples)}) ===")
    for s in samples:
        print(f"\n--- {s['_sample_category']}: {s['Nickname']} ---")
        print(f"  GUID: {s['GUID']}")
        print(f"  CardID: {s.get('CardID')}")
        print(f"  Description: '{s['Description']}'")
        print(f"  GMNotes: '{s['GMNotes']}'")
        print(f"  Tags: {s['Tags']}")
        print(f"  LuaScript: {'[empty]' if not s['LuaScript'] else s['LuaScript'][:100]}")
        print(f"  States: {s['States']}")
        print(f"  Container: {s['ContainerPath']}")
        for dk, dv in s.get("CustomDeck_ImageURLs", {}).items():
            print(f"  Image DeckGroup {dk}: Face={dv['FaceURL'][:80]}...")

    # Build output
    output = {
        "summary": {
            "total_cards": len(all_cards),
            "categories": {cat: len(cards) for cat, cards in by_category.items()},
            "models_with_description": len(models_with_data),
            "stats_location": "IMAGE ONLY - no machine-readable stats in JSON fields",
        },
        "card_samples": samples,
        "model_description_samples": models_with_data[:10],
        "all_unique_image_urls": {},
    }

    # Collect all unique image URLs for future OCR reference
    url_set = set()
    for card in all_cards:
        for _dk, dv in card.get("CustomDeck_ImageURLs", {}).items():
            face = dv.get("FaceURL", "")
            if face and face not in url_set:
                url_set.add(face)
                output["all_unique_image_urls"][face] = {
                    "NumWidth": dv.get("NumWidth"),
                    "NumHeight": dv.get("NumHeight"),
                    "sample_card": card["Nickname"] or f"CardID {card.get('CardID')}",
                }

    print(f"\n=== UNIQUE IMAGE URLS: {len(url_set)} ===")

    with open(OUTPUT_PATH, "w", encoding="utf-8") as f:
        json.dump(output, f, indent=2, ensure_ascii=False)
    print(f"\nOutput written to: {OUTPUT_PATH}")


if __name__ == "__main__":
    main()
