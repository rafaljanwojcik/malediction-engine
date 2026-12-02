"""
Catalog all objects in the Malediction TTS save file.

Produces a complete inventory of all objects (top-level and nested),
grouped by type, with details on scripting zones, interactive elements,
dice, counters, tokens, and containers.
"""

import json
import os

SAVE_PATH = os.path.join(os.path.dirname(os.path.dirname(os.path.abspath(__file__))), "Saves", "TS_Save_1.json")


def get_lua_line_count(script):
    if not script:
        return 0
    return len(script.strip().split("\n"))


def extract_object_info(obj, depth=0, container_path="top-level"):
    """Extract key info from an object."""
    lua = obj.get("LuaScript", "")
    transform = obj.get("Transform", {})
    contained = obj.get("ContainedObjects", [])

    info = {
        "GUID": obj.get("GUID", ""),
        "Name": obj.get("Name", ""),
        "Nickname": obj.get("Nickname", ""),
        "Description": (obj.get("Description", "") or "")[:150],
        "GMNotes": (obj.get("GMNotes", "") or "")[:150],
        "Tags": obj.get("Tags", []),
        "HasLuaScript": "Yes" if lua else "No",
        "LuaLineCount": get_lua_line_count(lua),
        "ContainedObjectsCount": len(contained),
        "Position": {
            "x": round(transform.get("posX", 0), 2),
            "y": round(transform.get("posY", 0), 2),
            "z": round(transform.get("posZ", 0), 2),
        },
        "Scale": {
            "x": round(transform.get("scaleX", 1), 2),
            "y": round(transform.get("scaleY", 1), 2),
            "z": round(transform.get("scaleZ", 1), 2),
        },
        "Locked": obj.get("Locked", False),
        "Depth": depth,
        "ContainerPath": container_path,
    }
    return info


def catalog_recursive(objects, depth=0, container_path="top-level"):
    """Recursively catalog all objects."""
    results = []
    for obj in objects:
        info = extract_object_info(obj, depth, container_path)
        results.append(info)

        contained = obj.get("ContainedObjects", [])
        if contained:
            nickname = obj.get("Nickname", "") or obj.get("Name", "")
            child_path = f"{container_path} > {nickname} ({obj.get('GUID', '?')})"
            results.extend(catalog_recursive(contained, depth + 1, child_path))

    return results


def main():
    print(f"Loading: {SAVE_PATH}")
    with open(SAVE_PATH, encoding="utf-8") as f:
        save = json.load(f)

    objects = save.get("ObjectStates", [])

    # Top-level summary
    print(f"\n{'=' * 80}")
    print("TOP-LEVEL STRUCTURE")
    print(f"{'=' * 80}")
    print(f"SaveName: {save.get('SaveName', 'N/A')}")
    print(f"GameMode: {save.get('GameMode', 'N/A')}")
    print(f"VersionNumber: {save.get('VersionNumber', 'N/A')}")
    print(f"Date: {save.get('Date', 'N/A')}")
    print(f"Top-level ObjectStates: {len(objects)}")
    print(f"Global LuaScript: {get_lua_line_count(save.get('LuaScript', ''))} lines")
    print(f"LuaScriptState: {len(save.get('LuaScriptState', ''))} chars")
    print(f"XmlUI: {get_lua_line_count(save.get('XmlUI', ''))} lines")
    print(f"SnapPoints: {len(save.get('SnapPoints', []))}")
    print(f"CustomUIAssets: {len(save.get('CustomUIAssets', []))}")
    print(f"DecalPallet: {len(save.get('DecalPallet', []))}")

    # Catalog all objects
    all_objects = catalog_recursive(objects)
    top_level = [o for o in all_objects if o["Depth"] == 0]
    nested = [o for o in all_objects if o["Depth"] > 0]

    print(f"\nTotal objects (recursive): {len(all_objects)}")
    print(f"  Top-level: {len(top_level)}")
    print(f"  Nested: {len(nested)}")

    # Group by type
    print(f"\n{'=' * 80}")
    print("OBJECTS GROUPED BY TYPE (TOP-LEVEL)")
    print(f"{'=' * 80}")

    by_type = {}
    for obj in top_level:
        by_type.setdefault(obj["Name"], []).append(obj)

    for obj_type, objs in sorted(by_type.items(), key=lambda x: -len(x[1])):
        scripted = sum(1 for o in objs if o["HasLuaScript"] == "Yes")
        print(f"\n  {obj_type}: {len(objs)} objects ({scripted} scripted)")
        for o in objs:
            nickname = o["Nickname"] or "(unnamed)"
            lua_info = f", Lua: {o['LuaLineCount']}L" if o["HasLuaScript"] == "Yes" else ""
            contained = f", Contains: {o['ContainedObjectsCount']}" if o["ContainedObjectsCount"] else ""
            tags = f", Tags: {o['Tags']}" if o["Tags"] else ""
            pos = o["Position"]
            print(f"    [{o['GUID']}] {nickname} @ ({pos['x']}, {pos['y']}, {pos['z']}){lua_info}{contained}{tags}")

    # Scripting Zones
    print(f"\n{'=' * 80}")
    print("SCRIPTING TRIGGER ZONES")
    print(f"{'=' * 80}")
    zones = [o for o in all_objects if o["Name"] == "ScriptingTrigger"]
    for z in zones:
        pos = z["Position"]
        scale = z["Scale"]
        print(
            f"  [{z['GUID']}] '{z['Nickname']}' @ ({pos['x']}, {pos['y']}, {pos['z']}) scale ({scale['x']}, {scale['y']}, {scale['z']})"
        )

    # Hand Zones
    print(f"\n{'=' * 80}")
    print("HAND TRIGGER ZONES")
    print(f"{'=' * 80}")
    hands = [o for o in all_objects if o["Name"] == "HandTrigger"]
    for h in hands:
        pos = h["Position"]
        scale = h["Scale"]
        print(
            f"  [{h['GUID']}] '{h['Nickname']}' @ ({pos['x']}, {pos['y']}, {pos['z']}) scale ({scale['x']}, {scale['y']}, {scale['z']})"
        )

    # Dice
    print(f"\n{'=' * 80}")
    print("DICE")
    print(f"{'=' * 80}")
    dice = [o for o in all_objects if o["Name"].startswith("Die_")]
    for d in dice:
        pos = d["Position"]
        lua_info = f", Lua: {d['LuaLineCount']}L" if d["HasLuaScript"] == "Yes" else ""
        print(f"  [{d['GUID']}] {d['Name']} '{d['Nickname']}' @ ({pos['x']}, {pos['y']}, {pos['z']}){lua_info}")

    # Tokens
    print(f"\n{'=' * 80}")
    print("CUSTOM TOKENS")
    print(f"{'=' * 80}")
    tokens = [o for o in all_objects if o["Name"] == "Custom_Token"]
    for t in tokens:
        pos = t["Position"]
        lua_info = f", Lua: {t['LuaLineCount']}L" if t["HasLuaScript"] == "Yes" else ""
        print(f"  [{t['GUID']}] '{t['Nickname']}' @ ({pos['x']}, {pos['y']}, {pos['z']}){lua_info}")

    # Containers (Bags, Decks)
    print(f"\n{'=' * 80}")
    print("CONTAINERS (BAGS & DECKS)")
    print(f"{'=' * 80}")
    containers = [o for o in top_level if o["ContainedObjectsCount"] > 0]
    for c in sorted(containers, key=lambda x: -x["ContainedObjectsCount"]):
        print(f"  [{c['GUID']}] {c['Name']} '{c['Nickname']}' — {c['ContainedObjectsCount']} children")

    # Scripted objects summary
    print(f"\n{'=' * 80}")
    print("SCRIPTED OBJECTS SUMMARY")
    print(f"{'=' * 80}")
    scripted = [o for o in all_objects if o["HasLuaScript"] == "Yes"]
    by_type_scripted = {}
    for o in scripted:
        by_type_scripted.setdefault(o["Name"], []).append(o)

    for obj_type, objs in sorted(by_type_scripted.items(), key=lambda x: -len(x[1])):
        line_counts = [o["LuaLineCount"] for o in objs]
        print(
            f"  {obj_type}: {len(objs)} scripted, lines: min={min(line_counts)}, max={max(line_counts)}, avg={sum(line_counts) // len(line_counts)}"
        )

    # Notable GUIDs
    print(f"\n{'=' * 80}")
    print("NOTABLE GUIDS")
    print(f"{'=' * 80}")
    notable = {}
    for o in all_objects:
        if o["Nickname"] and o["Depth"] == 0:
            notable[o["GUID"]] = f"{o['Name']}: {o['Nickname']}"
    for guid, desc in sorted(notable.items(), key=lambda x: x[1]):
        print(f"  {guid} — {desc}")


if __name__ == "__main__":
    main()
