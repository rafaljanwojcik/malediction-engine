"""Renumber the v14.2.2 Reinforcement Pack cards out of the colliding CardID
ranges: sheet keys 150-177 -> 900-927, CardIDs 15000-17700 -> 90000-92700.

Background (2026-09-05)
-----------------------
The four Reinforcement Pack bags (order 667210, legion 57b675, primal 1e6aa2,
conclave ce7da5) ship 28 new cards whose author-assigned CardIDs collide with
13 existing physical cards' CardIDs (7 seeker-sheet tiles, 6 1x1 cards - e.g.
17600 is also "Price of Devotion", 15000 is also "Thundersteps"). CARD_ID_MAP
is a flat int -> name table consulted CardID-first at 11 lookup sites, and
build_card_id_map.py's dedup silently drops one side of a collision - the
engine would silently play the wrong card. FaceURL discriminates perfectly in
all 13 cases, so this patcher moves the pack cards to a proven-free range
(measured: no CustomDeck key in 900-927 and no CardID in 90000-92799 exists
in either target; the mod already ships keys up to 1701, so the range class
is TTS-safe).

Keyed by FaceURL (survives cards leaving their bags; 6 collisions are with
1x1 nickname cards, so geometry can't target). Per card the rewrite is:
CardID, its CustomDeck key, and - on Deck objects - DeckIDs entries plus
CustomDeck keys. No States/LuaScriptState/XmlUI references to these ids
exist (verified 2026-09-05).

Idempotent by construction: once a CustomDeck entry's key equals the key its
FaceURL maps to, it is skipped. Re-apply after every Workshop mod update
(the update reverts local edits) - see docs/dev/mod_patches.md. MUST run
BEFORE scripts/build_card_id_map.py, whose MANUAL_OVERRIDES map the NEW ids
(90000-92700) to card names.

2026-12-03: the 11 November 2026 update added six more sheets to move (five
re-issued relics and the Mad Jonru deck); see the notes in URL_TO_NEW_KEY.
Not in a file made from an older mod, where this part is a no-op.

Run: python scripts/fix_pack_card_ids.py [--target PATH ...]
Without --target it patches Saves/TS_Save_1.json and
Mods/Workshop/3408533548.json.
"""

from __future__ import annotations

import argparse
import json
import pathlib
import sys

ROOT = pathlib.Path(__file__).resolve().parent.parent

TARGETS = [
    ROOT / "Saves" / "TS_Save_1.json",
    ROOT / "Mods" / "Workshop" / "3408533548.json",
]

# FaceURL -> NEW CustomDeck key (old key + 750; old keys 150-177).
# Extracted from the pristine v14.2.2 mod (pristine .20260905).
URL_TO_NEW_KEY = {
    "https://steamusercontent-a.akamaihd.net/ugc/10762624642284426851/471090EB6B769E5D1C9AF9BA67B810E4A84E30EA/": 900,
    "https://steamusercontent-a.akamaihd.net/ugc/13937269257499039076/C87DE3BA1609D98B3CA0A9FA53A61A941E2C942B/": 901,
    "https://steamusercontent-a.akamaihd.net/ugc/10542502470519908777/83AA93D17677E666E221F053CC152B6C559633A9/": 902,
    "https://steamusercontent-a.akamaihd.net/ugc/10737574045777333389/51AC71351DEA46B150CC8ECC942FE4E78FC6DCAB/": 903,
    "https://steamusercontent-a.akamaihd.net/ugc/16316452429677176686/86D475B9B65F3A759BA622D4845FC35B5ED4883E/": 904,
    "https://steamusercontent-a.akamaihd.net/ugc/16021403150658506695/44A75D6D42D75B4DF9F6B14D33DF006ABEB4C767/": 905,
    "https://steamusercontent-a.akamaihd.net/ugc/13712195140759367807/378DA0F4B158615DABAE7D96591EC3BCDFC874DD/": 906,
    "https://steamusercontent-a.akamaihd.net/ugc/18204314483835724118/35D55E48475C14B2720D614DC81C7F1A75BC7106/": 907,
    "https://steamusercontent-a.akamaihd.net/ugc/12054123905896623345/45682D30F6F646E5EDE187ECEFD47761B2DBC65B/": 908,
    "https://steamusercontent-a.akamaihd.net/ugc/11170280814198724450/D30579D0FDF4D41DF4C281897877E199FBF129DB/": 909,
    "https://steamusercontent-a.akamaihd.net/ugc/10660051327564540421/367D47EEB15DA5A185C5B27659AF73627505645C/": 910,
    "https://steamusercontent-a.akamaihd.net/ugc/11033333513099101587/6DB0DF38DE086E02861DDBC3AC883E63C8E1AD9C/": 911,
    "https://steamusercontent-a.akamaihd.net/ugc/16608989488152006972/73DDFA795947E3C64C091B875E4B9A5BDE6CE5BD/": 912,
    "https://steamusercontent-a.akamaihd.net/ugc/15171645887217952950/048AFC31B6DABC3E50DF8B0B4F7FB63D31CFC6D2/": 913,
    "https://steamusercontent-a.akamaihd.net/ugc/12702150446113405807/6F0D2F370EF9C79281C4469008DF7053AE7A4FF2/": 914,
    "https://steamusercontent-a.akamaihd.net/ugc/9495340938668525026/342F98A28D7520F675C18913B798B492A9E816EE/": 915,
    "https://steamusercontent-a.akamaihd.net/ugc/15270738192567627628/2DDCDE2C05791492E325F511ECE879A3D05A167F/": 916,
    "https://steamusercontent-a.akamaihd.net/ugc/14488613511118679174/A11A74DFDB90F5187F912BC1A61DB066137667B4/": 917,
    "https://steamusercontent-a.akamaihd.net/ugc/17028355090497824238/0C5C3272A713809EEBCA38FCEAA4250EC7348555/": 918,
    "https://steamusercontent-a.akamaihd.net/ugc/17272614517425054510/38C1BEAABB99C002D7B188D469BBB717B7052076/": 919,
    "https://steamusercontent-a.akamaihd.net/ugc/17080206083953366562/406AA42F84C99132319FF5325475A5E63B3C0985/": 920,
    "https://steamusercontent-a.akamaihd.net/ugc/16345776919080764514/9D01CBAE3850F47A468FD1EC0D5A25ADB6D5693A/": 921,
    "https://steamusercontent-a.akamaihd.net/ugc/17462198241892769637/39A0341997328A2E0C99DC9D8B7973F249775877/": 922,
    "https://steamusercontent-a.akamaihd.net/ugc/13741874615008015944/361F6B10EA5D6D04447A7F161876F8BD2D234CB9/": 923,
    "https://steamusercontent-a.akamaihd.net/ugc/16762856364986660427/20052EBDA78162CEDEAF8F7538CA44A5EF817BF8/": 924,
    "https://steamusercontent-a.akamaihd.net/ugc/16165160746662191400/42CBF7AA6D72299A982742562B869F3982F43C21/": 925,
    "https://steamusercontent-a.akamaihd.net/ugc/11560998242618857490/318DCA27C308998B0FED4B6BAC3B15EEF84DD39B/": 926,
    "https://steamusercontent-a.akamaihd.net/ugc/16497692014373762524/1FE7D31E2317355570880D7408B575F717CADDBE/": 927,
    # The 11 November 2026 update (pristine .20261203). Five relics came back on new
    # sheets, keys 150-154: 15000 is also Thundersteps, and lua/card_id_map.lua
    # names none of the five. They go back to the keys they had before (measured
    # free in the new file), so they read as the same relics with no map change.
    "https://steamusercontent-a.akamaihd.net/ugc/11362177550351597993/1C9ED6920DE8621743D3E0D4FEF54A5C3E925157/": 135,  # Tempest Scepter
    "https://steamusercontent-a.akamaihd.net/ugc/18303643330135201891/37754374FC6A5AD248A7EDBC6B566D52073513AE/": 137,  # Veilpiercer
    "https://steamusercontent-a.akamaihd.net/ugc/10066336998752965201/6E91FE36B1D2304F2C5BE45EB0C866ABDFA9DC29/": 138,  # Everlasting Heart
    "https://steamusercontent-a.akamaihd.net/ugc/16922249678423591175/6684226C9A020E6283D69DA812030FB60EFB8AC8/": 141,  # Everkeep Reliquary
    "https://steamusercontent-a.akamaihd.net/ugc/14813938669034911875/6B9CBA4232A5D42FFD35A8A0BB27229827CC9A61/": 145,  # Trapjaw Chain
    # The Mad Jonru seeker deck's 8x4 sheet sits on key 180, which is Londriel's
    # (CardIDs 18000-18031 on both). The engine does not know these cards yet;
    # moved so that none of them reads as a Londriel card.
    "https://steamusercontent-a.akamaihd.net/ugc/18213187699459706227/8CF03623F83440FB07E37AC0229FAF1154CA6E9A/": 928,
}


def _patch_object(node: dict) -> tuple[int, int]:
    """Rewrite one object's CustomDeck/CardID/DeckIDs in place.

    Returns (keys_rewritten, ids_rewritten).
    """
    cd = node.get("CustomDeck")
    if not isinstance(cd, dict):
        return (0, 0)
    key_moves: dict[int, int] = {}  # old int key -> new int key
    for k, sheet in list(cd.items()):
        if not isinstance(sheet, dict):
            continue
        new_key = URL_TO_NEW_KEY.get(sheet.get("FaceURL", ""))
        if new_key is None:
            continue
        old_key = int(k)
        if old_key == new_key:
            continue
        key_moves[old_key] = new_key
    if not key_moves:
        return (0, 0)
    for old_key, new_key in key_moves.items():
        cd[str(new_key)] = cd.pop(str(old_key))
    ids = 0
    cid = node.get("CardID")
    if isinstance(cid, int) and cid // 100 in key_moves:
        node["CardID"] = key_moves[cid // 100] * 100 + cid % 100
        ids += 1
    deck_ids = node.get("DeckIDs")
    if isinstance(deck_ids, list):
        for i, di in enumerate(deck_ids):
            if isinstance(di, int) and di // 100 in key_moves:
                deck_ids[i] = key_moves[di // 100] * 100 + di % 100
                ids += 1
    return (len(key_moves), ids)


def walk(node) -> tuple[int, int]:
    keys = ids = 0
    if isinstance(node, dict):
        k, i = _patch_object(node)
        keys += k
        ids += i
        for v in node.values():
            if isinstance(v, dict | list):
                k, i = walk(v)
                keys += k
                ids += i
    elif isinstance(node, list):
        for item in node:
            k, i = walk(item)
            keys += k
            ids += i
    return (keys, ids)


def patch_file(path: pathlib.Path) -> bool:
    if not path.exists():
        print(f"  SKIP (not found): {path}")
        return False
    with path.open("r", encoding="utf-8") as f:
        data = json.load(f)
    keys, ids = walk(data)
    if keys == 0 and ids == 0:
        print(f"  {path.name}: already renumbered (0 changes)")
        return True
    with path.open("w", encoding="utf-8") as f:
        json.dump(data, f, indent=2, ensure_ascii=False)
    print(f"  {path.name}: moved {keys} CustomDeck key(s), rewrote {ids} CardID/DeckIDs entr(ies)")
    return True


def main(argv: list[str] | None = None) -> int:
    parser = argparse.ArgumentParser(description=__doc__.splitlines()[0])
    parser.add_argument(
        "--target",
        action="append",
        type=pathlib.Path,
        help="a save or mod JSON to patch (repeatable); default: the dev save and the Workshop mod",
    )
    args = parser.parse_args(argv)
    targets = args.target or TARGETS
    print(
        "Renumbering colliding cards (packs to sheets 900-927, November 2026 relics back to 135-145, Mad Jonru to 928):"
    )
    any_hit = False
    for path in targets:
        if patch_file(path):
            any_hit = True
    if not any_hit:
        print("No target files found.")
        return 1
    print("Done. Now run: python scripts/build_card_id_map.py (MANUAL_OVERRIDES use the new ids).")
    return 0


if __name__ == "__main__":
    sys.exit(main())
