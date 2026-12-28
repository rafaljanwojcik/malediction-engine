# Debug spawn helper (`!give`)

Debug-only chat command for content-verification sweeps. Spawns any
attachment, channel, unit, or swift card from `CARD_DB` directly into
the speaker's hand zone. Used when a card can't naturally reach a precon
hand (most attachments, units the precon doesn't draft) or never can
(seeker-drafted spells).

## Syntax

```
!give <scope> <name>
```

`<scope>` must be `attachment`, `channel`, `swift`, or `unit` — and must
match the target card's `CARD_DB.card_type`. The scope check is what
makes typos in card names safe.

`<name>` is matched case-insensitively as a substring of `CARD_DB` keys.
Unique substring → card is spawned. Ambiguous → candidate list is
printed. Miss → "no card matching" is printed.

## Examples

```
!give attachment Amulet of Vigor
!give channel Adrenaline Rush
!give swift Liastrum Stride
!give unit Akhenzan Shieldmage
!give unit Epher, the Setting Sun
!give attachment amulet              -- substring match
!give swift Amulet of Vigor          -- rejected: scope mismatch
```

The speaker's seat (Red → player1, Blue → player2) determines whose
hand receives the card. Targeting another seat is not supported. Units
spawn into the player's hand (not onto the board) — drag them out and
place them like any other unit card. Intentional for sweep workflow:
the engine treats units in hand the same as channels/swifts, and the
manual drop step lets the user choose terrain/positioning.

## How it works

`scripts/gen_card_spawn_db.py` walks `Mods/Workshop/3408533548.json`
once and emits `lua/data/card_spawn_db.lua` — a name-keyed table of
`{card_id, sheet_id, sheet_key, face_url, back_url, num_width,
num_height}` for the in-scope cards. Regenerate after any mod update.

The `!give` command (`lua/debug_spawn.lua`) is a debug module, stripped from release builds; the spawn DB is
not: since 2026-12-27 the Decks screen paints its card walls from it and `lua/deck_build.lua` builds the
Malediction Stats and custom decks from it, so `lua/data/card_spawn_db.lua` ships in every build.

Regenerate:

```
python scripts/gen_card_spawn_db.py
python scripts/build_lua.py --mod
```

At runtime `DebugSpawn.give` builds a `spawnObjectData` payload from
the entry, spawns the card 2" above the hand-zone center face-up, and
in the spawn callback appends the card name to
`State.players[pk].hand` and records ownership in `Bridge._card_owners`.

Why not `Bridge.resync_hand_from_physical`? It has a known TTS-only
gate bug (`type(_G.Player) ~= "table"` always fails in TTS — Player is
userdata). The discard path was fixed separately; resync was not
because fixing it broke `phases.refresh_full`. See `docs/log.md` for
context. We know what we just spawned, so we mutate `hand` directly.

## Limits

- Scope is hard-locked to `attachment | channel | swift | unit`.
  Terrain, relics, legacies, and seekers don't go through this helper.
- Speaker-only — no `to <player>` form.
- 193 entries (2026-12-08: 24 attachments + 64 channels + 29 swifts + 76
  units, every supported in-scope card the mod holds). Cards missing from
  the mod JSON, unmapped by both `card_id_map.lua` and
  `lua/card_id_map_overrides.lua`, or still marked `"unsupported"` in
  `data/card_database.json` are not spawnable; regenerate the spawn DB after
  any mod, card-id-map or card-support change (each Seeker-deck stage that
  unmarks a card). `spec/debug_spawn_spec.lua` G3 checks the output against
  `CARD_ID_MAP` and `CARD_DB`.
- The Seeker decks of November 2026 (Nar'Tak, Mad Jonru) are named only in
  `lua/card_id_map_overrides.lua` (their bags ship their own sheets). Until
  2026-12-08 the generator read `card_id_map.lua` alone, so `!give` did not
  know a single Nar'Tak card. It now reads the overrides on top, as the build
  does. Mad Jonru's ids (92800-92831) exist only in a mod JSON that
  `scripts/fix_pack_card_ids.py` has patched.
- The generator's `MOD_JSON` assumes the checkout sits inside the Tabletop
  Simulator folder. From another checkout, set it before calling:
  `python -c "import sys; sys.path.insert(0, 'scripts'); from pathlib import Path; import gen_card_spawn_db as g; g.MOD_JSON = Path(r'<TTS>/Mods/Workshop/3408533548.json'); g.write_lua(g.build_entries(), g.OUT_LUA)"`.

## `card_id_map.lua` gaps and manual overrides

`gen_card_spawn_db.py` joins `card_database.json` (the canonical card
list) against `card_id_map.lua` (CardID → name) — so any card without a
mapping is silently absent from `CARD_SPAWN_DB`. `build_card_id_map.py`
is now **fail-loud**: if any CardID in the mod JSON ends up unmapped
after nickname + perceptual-hash match, the script exits non-zero and
prints the sheet/tile coordinates needed to identify each tile.

Add the missing entries to `MANUAL_OVERRIDES` at the top of
`scripts/build_card_id_map.py`. The script validates each override name
against `card_database.json` and refuses to write the map if any name
is unknown. Iterating is fast: the (expensive) phash work is cached in
`scripts/cache/auto_match.json` and reused while only `MANUAL_OVERRIDES`
changes — typically sub-second. Pass `--refresh` to invalidate the
cache (e.g. after a Workshop mod update that adds sheets).
