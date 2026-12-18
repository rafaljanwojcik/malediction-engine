# Mod-side patches

Some bugs live in the per-object Lua scripts embedded inside the Workshop
mod JSON (`Mods/Workshop/3408533548.json`), not in the engine. The engine
can't fix these at runtime — they need a one-off mutation of the mod file.
Subscribing to a Workshop update overwrites the mod file and reintroduces
the bugs, so the patches must be re-applied each time.

To make this self-detecting, `ModIntegrity.check_all()` runs on every
`onLoad` of a development build (not of a release build since 2026-12-07:
the scan took 4.1 s and froze the opening menu; `scripts/make_release.py`
runs the same Lua check on the save it builds and fails on a missing patch)
and scans top-level objects + their `ContainedObjects` for the
known-bad patterns. If any unpatched standee is found, the engine prints
a loud red warning in the TTS chat log with the exact command to run.
It covers `fix_max_health_bump`, `disable_standee_hp_clicks` and
`fix_pack_card_ids`; `fix_card_name_typos` is cosmetic and deliberately
unmonitored. The two macOS fixes, `fix_stray_zero_scale_object` and
`fix_table_render_artifacts`, have no detector yet (`docs/TODO.md`). The two standee behaviour patches are **conditional on the
Rules engine switch** (S95, ruling R-6): with the engine OFF the standees
behave exactly as the author wrote them.

**A Workshop update reverts every patch at once and also replaces our Global
script with the author's** — see the reconcile runbook below, not just the
individual patch sections.

## Active patches

### `fix_max_health_bump.py` — ModifyMaxHealth double-bump (Phase 2H-34; conditional since S95)

**Symptom (engine ON, unpatched).** Equipping a Max-Health relic (e.g.
Everlasting Heart, +5) on most standees lands them at e.g. `22/17` instead of
`17/17`. Current HP bumps by twice the relic's level.

**Cause.** 438 of the mod's 516 standee `RSS_Model` scripts (counts as of
v14.2.2, 2026-09-05) implement `ModifyMaxHealth(params)` with a `maxHealthMod`
counter that also bumps current HP, once in each branch. Two shapes carry it,
the same code with different line endings: 298 with mixed LF / CRLF and 140
all CRLF. The other 78 are a one-liner that only bumps `state.health.max` and
need nothing. The author's accumulator body:

```lua
function ModifyMaxHealth(params)
    if params.amount < 0 then
        if maxHealthMod > (state.health.max * -1) then
            state.health.current = math.max(0, state.health.current + params.amount)
            maxHealthMod = maxHealthMod + params.amount
            SyncHealth()
        end
    else
        state.health.current = math.max(0, state.health.current + params.amount)
        maxHealthMod = maxHealthMod + params.amount
        SyncHealth()
    end
end
```

The engine pairs each `ModifyMaxHealth(+N)` with an explicit `ModifyHealth(+N)`
(the rule "Max Health +N raises both current and max"), so with the engine ON
current moves by `+2N`. With the engine OFF the author's bump is the only one,
and it is how the official mod plays.

**Fix (S95, ruling R-6: "v2").** Each `state.health.current = ...` line inside
`ModifyMaxHealth` is wrapped, keeping the author's statement and indent byte
for byte:

```lua
if not Global.getVar("engineEnabled") then state.health.current =math.max(0,  state.health.current + params.amount); end
```

`engineEnabled` is the Global variable `EngineMode.set_enabled` keeps in step
with the main-menu **Rules engine** switch; an object script reads it through
`Global.getVar`. Engine OFF (unset or false): the author's bump runs and the
official mod is unchanged. Engine ON: the bump is skipped and the engine is the
single source of truth for current HP. The `maxHealthMod` counter and the
negative-branch cap are never touched (they back `SyncHealth`'s displayed max
and the `UI_ModifyMaxHealth` +/- click handler).

**Starting states.** The patcher matches by structure, reading only the
`ModifyMaxHealth` body (from its definition to the next `function `, so the
identical line in `ModifyHealth` is never touched), and handles each state
idempotently:

| State | What it is | What the patcher does |
|---|---|---|
| v0 | the author's text | wraps both bump lines in place |
| v1 | the pre-S95 patch, which **deleted** both bump lines | re-inserts a guarded bump before each `maxHealthMod = maxHealthMod + params.amount` line that lacks one, with the author's indent and the previous line's line ending |
| v2 | already patched | nothing (0 changes) |

A v0 file and a v1 file end with identical standee scripts. Measured S95 on
copies of the pristine 2026-09-05 mod and the v1 mod: 516 of 516 standee
scripts identical, and the patched v0 with the guards stripped equals the
pristine text. Every distinct patched script passes `luac -p`.

**Command.** From the project root:

```bash
python scripts/fix_max_health_bump.py
python scripts/fix_max_health_bump.py --target path/to/release_save.json   # repeatable
```

Without `--target` it patches `Saves/TS_Save_1.json` and
`Mods/Workshop/3408533548.json`. It prints the count per shape and per
starting state. Measured S95: the mod, from v0 or from v1, 438 standees and
876 lines; the dev save (v1), 414 standees and 828 lines. A second run
reports 0.

**onLoad warning:** yes. `ModIntegrity.check_all()` flags a `ModifyMaxHealth`
body with more `maxHealthMod` accumulators than guarded bumps, so v0, v1 and a
half-applied v2 all ask for a re-patch; v2 and the one-liner are fine.

**After running**, TTS must re-read the patched JSON **from disk** — load the
mod (or the patched save) from the TTS menu. The engine warning will stop
firing once it does.

Why a disk reload specifically (measured 2026-08-02, S20):

- The patchers edit files; TTS already holds the mod parsed in memory.
- **Save & Play cannot help.** It saves the current in-memory state and
  reloads *that*, so it never re-reads the file. This is what
  `tts_test_bridge.py push` uses.
  **Qualified S67 (measured 2026-10-12):** "in-memory state" means the table
  OBJECTS. The Global's script state is NOT carried: a `push` reloads the Global
  with the pushed file's `LuaScriptState` (empty in `TS_Save_1.json`), so a
  sentinel `State.round = 7` reads 1 after the push.
  **Corrected S68 (measured):** Save & Play hands Global `onLoad` an EMPTY string
  whatever the file holds (the pushed `LuaScriptState` is never sent), and in a
  workshop-mod session TTS cannot commit the save, so the OBJECTS reset to the
  pristine mod as well. A mid-game reload is driven by the `onLoad` shim in
  `driving_the_game.md` §4.0.az.
- **The bridge cannot reach most standees.** The External Editor protocol has
  only four editor→TTS messages (0 Get Scripts, 1 Save & Play, 2 Custom
  Message, 3 Execute Lua) and none loads a game. `Get Lua Scripts` returns
  only objects *spawned on the table* — a live probe returned 46 scriptStates
  of which 4 were standees (the Husks). The rest are serialized data inside
  bags, not objects: `getObjectFromGUID("9cd3b2").getData()` showed the
  Miniature Pool holding 132 standees, all 132 unpatched. Their scripts are
  baked in when the engine takes one out to deploy.
- Per-object Save & Play *does* work for whatever is on the table — push
  `{name, guid, script, ui}` entries for those GUIDs (`save_and_play()` in
  the bridge hardcodes a single Global entry, but the protocol takes a list).

*Not verified:* whether a full application quit is required, or whether
re-loading the mod from the TTS menu is enough. Nothing in the scripting API
(261 globals enumerated live) can load a game, so this can only be checked by
hand.

### `fix_card_name_typos.py` — misspelled card/standee Nicknames (Session 7, 2026-06-04)

**Symptom.** A handful of physical cards/standees ship with Nicknames that
don't match the canonical card name: **Muq'Tovar** (should be Muq'Tov**o**r),
**Twinblade Skirmisher** (Twinblade**s**), **Efigy of Chaos** (E**ff**igy),
**Fasrsight Ambusher** (Fa**r**sight). Cosmetic on the table; the *latent*
risk was that their CardIDs mapped to names absent from CARD_DB (deploy →
*"card not found in database"*).

**Cause.** The mod author's Nicknames contain the typos; `build_card_id_map.py`
piped them through verbatim.

**Engine already resolves the typos** (so this patch is COSMETIC only):
- Card path: `NICKNAME_CORRECTIONS` in `scripts/build_card_id_map.py` rewrites
  the map values to the canonical CARD_DB key on regen.
- Standee path: `Bridge.STANDEE_NAME_ALIASES` / `Bridge.standee_name_matches`
  in `lua/bridge.lua` map the misspelled drop name to the staged card name.
  (This pair used to be duplicated file-locally in `lua/main.lua`; that copy
  was deleted — `lua/bridge.lua` is now the only place to add an alias.)
- Guard: `spec/card_data_integrity_spec.lua` fails if any CARD_ID_MAP value is
  not a CARD_DB key (catches future typos).

**Fix (cosmetic).** Rewrite the Nicknames in the save + mod JSON to the
canonical spelling so the table reads correctly.

**Command.** `python scripts/fix_card_name_typos.py` — idempotent; targets both
`Saves/TS_Save_1.json` and `Mods/Workshop/3408533548.json`.

**No onLoad warning is wired** for this one (unlike `fix_max_health_bump`):
because the engine resolves the typos via the alias + map correction, an
unpatched mod still plays correctly — only the displayed name is off.

*Note (2026-08-02):* the mod author fixed **one** of the six `Muq'Tovar`
spellings (the `/Miniature Pool` standee `d3cfbb`). The patcher matches exact
old strings, so it correctly skips the already-fixed copy and rewrites the
remaining 13 Nicknames.

### `disable_standee_hp_clicks.py` — HP-bar click desync (Session 20; conditional since S95)

**Symptom (engine ON, unpatched).** A player clicks the `12/17` text on a
standee's floating HP bar and the number changes. The engine's
`State.units[id].health` does not — and never catches up, because every
engine write is a *delta* (`HudCompat.modify_health`), never an absolute set.
The bar and the rules engine disagree for the rest of the game. With the
engine OFF the click is how the author's mod tracks HP by hand, and it must
keep working.

**Cause.** Each RSS_Model script builds its HUD with a clickable health text:

```lua
[[<Text id=']] .. color .. [[_HealthBar_Text' fontSize='25' height="30" onClick='UI_ModifyHealth' text=']] .. ...
```

`UI_ModifyHealth` calls the model's own `ModifyHealth`, mutating
`state.health.current` behind the engine's back. There are 1032 occurrences
(2 per standee — compact and full HUD — across 516 standees; counts as of
v14.2.2, was 936/468).

**Fix (S95, ruling R-6: "v2").** The attribute becomes
` onClick='UI_ModifyHealthGuarded'`, and right after the
`function UI_ModifyHealth(` definition line (same indent, same line ending)
the script gains:

```lua
function UI_ModifyHealthGuarded(p,alt) if Global.getVar("engineEnabled") then return end UI_ModifyHealth(p,alt) end
```

Engine OFF: the click reaches the author's handler unchanged. Engine ON: it is
ignored. The author's `UI_ModifyHealth(p,alt)` is never edited (two shapes
ship: 512 standees take 1 HP off on a left click, 4 add 1; both stay as they
are), and anything else that calls it is unaffected.

**Starting states**, each idempotent:

| State | What it is | What the patcher does |
|---|---|---|
| v0 | the author's ` onClick='UI_ModifyHealth'` | renames it, adds the wrapper |
| v1 | the pre-S95 patch, which **deleted** the attribute | re-inserts the guarded attribute in the `_HealthBar_Text` element just before ` text='` (where it was deleted from), adds the wrapper |
| v2 | already patched | nothing (0 changes) |

**Command.** `python scripts/disable_standee_hp_clicks.py`, with the same
`--target PATH` option (repeatable) and the same default targets
(`Saves/TS_Save_1.json` and `Mods/Workshop/3408533548.json`). Measured S95:
the mod, from v0 or from v1, 516 standees and 1548 changes (1032 attributes
plus 516 wrappers); the dev save (v1), 529 standees and 1587 changes. A second
run reports 0, and v0 and v1 copies end identical.

**onLoad warning:** yes. `ModIntegrity.check_all()` flags the author's
attribute (v0), a `_HealthBar_Text` element with no `onClick` at all (v1), or
the guarded attribute without its wrapper function (a half-applied v2). It
never keys on the bare `UI_ModifyHealth` name, which every state defines.

### `fix_pack_card_ids.py` — Reinforcement Pack CardID collisions (S34, 2026-09-05)

**Symptom.** A Reinforcement Pack card resolves as a completely different card
— e.g. the pack's Landshift (author CardID 17600) reads as "Price of
Devotion", the Liastrum Accumulator triple (15000) as "Thundersteps". Nothing
errors; the engine just plays the wrong card.

**Cause.** v14.2.2's four pack bags ship 28 new cards on CustomDeck sheets
150–177 / CardIDs 15000–17700. Thirteen of those CardIDs already belong to
existing physical cards (7 seeker-sheet tiles, 6 1×1 cards). `CARD_ID_MAP` is
a flat int→name table consulted CardID-first at 11 lookup sites, and
`build_card_id_map.py`'s dedup silently drops one side of a collision.

**Fix.** Renumber every pack card to sheets 900–927 / CardIDs 90000–92700
(measured free in both targets; the mod already ships keys up to 1701, so the
range class is TTS-safe). Keyed by **FaceURL** — the only safe discriminator,
since existing cards legitimately use keys 150–180 and the colliding 1×1
cards can't be targeted by geometry. Per card the rewrite is: `CardID`, its
`CustomDeck` key, and on parent Decks the `DeckIDs` entries plus `CustomDeck`
keys (the verified-complete blast radius — no States/LuaScriptState/XmlUI
references exist). `MANUAL_OVERRIDES` in `build_card_id_map.py` then maps the
NEW ids to names, so the renumber **must run before** the map generator.

**The 11 November 2026 update (added 2026-12-03).** The same patcher now moves six more sheets:
- **Five relics re-issued on new sheets** (keys 150–154): Tempest Scepter, Veilpiercer, Everkeep Reliquary,
  Everlasting Heart, Trapjaw Chain. Their texts are unchanged (read from the card images against
  `data/card_database.json`). 15000 is also Thundersteps and `CARD_ID_MAP` names none of the five, so they go
  back to the keys they had (135, 137, 141, 138, 145; measured free in the new file) and need no map change.
- **The Mad Jonru deck's 8×4 sheet** (key 180, which is Londriel's; CardIDs 18000–18031 on both) goes to 928.
  The engine does not know these cards yet; the move only stops them reading as Londriel's.

`ModIntegrity` checks all six by FaceURL against the one key each may sit on. Measured on the new file: 127 keys
moved, 186 ids rewritten, 0 colliding CardIDs afterwards; a second run changes nothing. In a file made from an
older mod this part is a no-op. The Nar'Tak deck's cards (18100–19700) collide with nothing and stay.

**Command.** `python scripts/fix_pack_card_ids.py` — idempotent (keyed by
FaceURL→target-key equality); targets both `Saves/TS_Save_1.json` and
`Mods/Workshop/3408533548.json`.

**onLoad warning:** yes. `ModIntegrity.check_all()` flags any of the 28 pack
FaceURLs sitting on a CustomDeck key below 900.

**Save-side caveat.** TS_Save_1.json predates v14.2.2 and did not contain the
four pack bags at all; S34 ported them from the patched mod into the save's
root ObjectStates (parked at x=190, the author's storage spot). A future save
rebuilt from the mod inherits them automatically.

### `fix_stray_zero_scale_object.py` — clicks reach nothing on macOS (2026-12-05)

**Symptom.** On a Mac, left-click picks up nothing: no card, husk, terrain piece or die. It happens in the
official mod as well as ours. Windows is fine.

**Cause.** One top-level object in the author's file: GUID `655050`, a `Custom_Model` with no script, unlocked,
scale (0, 1, 0), mesh `components/arcs/round0.obj`, collider `utility/null_COL.obj`, at (-47.18, 0.96, 8.20). It is
an RSS-library aura ring left behind on the table. Live auras carry a script that switches their collider off and
follows their model (the four templates at x = -151 have it and are left alone); this one has none, so nothing
switches its collider off or ever destroys it. Being unlocked, the physics engine simulates it, and with zero
width it cannot: on the Mac its position becomes NaN. A NaN body in the physics scene makes every ray cast miss,
including the one under the mouse.

**Measured** (2026-12-05, macOS on an Apple M4, TTS on Unity 6000.3.10f1, the fanmade mod in a live game):

- Both autosaves of the session hold `655050` at position NaN.
- `Physics.cast` straight down onto a husk, a card, a die, the Relics deck and a PDF: 0 hits each. After
  `destruct()` on `655050`: 2 hits each (the object and the board under it).
- A copy spawned from the same data: NaN within 4 s, and the casts are back to 0 hits; destructing the copy
  restores 2.
- The same copy with `Locked = true` keeps its position and the casts keep 2 hits.
- Loaded from the Workshop list after the patch: husks, terrain and cards drag again (owner).
- With the patched file the terrain keep-out outlines on the Mac show the pieces' real shapes again, not rounded
  rectangles (owner). A footprint probe by ray cast misses while the NaN body is there and falls back to the
  bounding box.
- The GUID occurs once in the mod file (its own entry) and nowhere in `lua/`, `scripts/` or `mod_extracts/`.

Why Windows plays with it is not measured.

**Fix.** Remove the entry, but only while it still matches (Name `Custom_Model`, no `LuaScript`, `scaleX` and
`scaleZ` 0). An entry with that GUID that no longer matches stays, with a warning.

**Command.** `python scripts/fix_stray_zero_scale_object.py [--target PATH ...]`, default targets as above.
Idempotent: a second run reports "already removed".

**onLoad warning:** no (see the TODO).

### `fix_table_render_artifacts.py` — table parts drawn over the mat on macOS (2026-12-05)

**Symptom.** On a Mac: dark bands across the battlefield mat that flicker as the camera moves; a light strip with a
hard edge along the mat's far side; and, zoomed in, dark bars and a thin line across the mat's far corners, the
Mastery tracker and terrain pieces beside them.

**Cause.** The author's table is Unity asset bundles parked at y = -42 under our mat and the black Board. Some of
their parts draw over what is in front of them: the `Legs` of The Kraken Table (`0b2ed0`) make the bands; the
centre Board Cabinet (`3dcbdd`, and `b1ab11`, its mirrored half under the near edge) makes the rest, its
`Cabinet_Board_Mat` the strip, its `Metal` one bar and the thin line, its `Cabinet_Board_In` the other bar. The mat
image itself is opaque (99.98% of its pixels at full alpha, none below 75%). Why these parts skip the depth test on
the Mac is not measured; a bundle built only for Windows, whose shaders the Mac replaces, would explain it.

**Measured** (same session; screenshots from one camera, single renderers switched off from Lua and restored from
a snapshot; after a fresh load each bundle's root renderer `Custom_Assetbundle(Clone)` is off and stays off):

- Bands: mat pixel rows at 66-69 against 102 elsewhere. With `Legs` hidden the rows level at 83-88; hiding any
  other part of the table leaves them. `castShadows = false` on every renderer of the nine bundles changes
  nothing, so the bands are the mesh itself, not its shadow.
- Strip: 73 against 63 below it. Hiding `Cabinet_Board_Mat` on `3dcbdd` levels it at 62-63; every other part
  leaves it.
- Bars (camera zoomed on each far corner of the mat): hiding the Kraken Table, the two Extend pieces or the Board
  leaves them; hiding the four side cabinets leaves them; hiding the centre pair clears them. Within the centre
  pair, `Metal` alone removes one bar and the thin line, `Cabinet_Board_In` alone the other bar.
- The patched scripts set on the three objects and the objects reloaded: `Legs` and the three centre-cabinet parts
  off, the side cabinets and the table's frame (`Table`, `Trim`, `Cabinet Slots`) on; both far corners and the mat
  clean in the screenshots.

Not measured: the cabinets' second state ("Board Cabinet (Drawn)", its own bundle and script), and how the table
looks on Windows without these parts.

**Fix.** One line is added to each of the three objects' `onLoad`, after the `function onLoad()` line with the
author's indent and line ending, ending in `-- fix_table_render_artifacts`. It waits up to 60 s for the bundle to
load and switches the named parts' `MeshRenderer`s off. The author's lines are kept byte for byte. It is not
conditional on the engine switch: it changes how the table is drawn, not a rule. Lua cannot tell a Mac from
Windows, so Windows loses these parts too; all of them sit under the mat and the Board. Objects are matched by
GUID, Name and Nickname; one that no longer matches, or has no `function onLoad()` line, stays with a warning.

**Command.** `python scripts/fix_table_render_artifacts.py [--target PATH ...]`, default targets as above.
Idempotent: a script that already has the line is skipped.

**onLoad warning:** no (see the TODO).

### `fix_aura_script_write.py` — Tabletop Simulator 2.0 stops the game's script (2026-12-15)

**Symptom.** On Tabletop Simulator 2.0 (v20.0, 15 December 2026), choosing a game mode stops the Global script:
"1 potentially unsafe script stopped. This script tried to install or copy code that could edit other scripts in
turn." Nothing works after that (no setup, no buttons); the external editor port closes. It happens in the
author's unmodified mod as well as ours. "Allow (Unsafe)" only covers the current table session.

**Cause.** Every standee and husk script (580 scripts, 625 places; 45 scripts define `showAura` twice) spawns its
aura ring in `showAura()` and installs a small follower script on it with `b.setLuaScript([[ ... ]])`. Game setup
clones the husks, so the Global script copies code that can write scripts, which 2.0 refuses.

**Measured** (2026-12-15, TTS v20.0.6, Windows):

- The author's pristine file: the Lua environment is gone after `setupVeteran`. Our build: the same at
  `setupVsBot`.
- A copy with every nested `setLuaScript` call removed and nothing else changed: the author's setup runs and the
  script stays alive.
- The patched copy: the author's setup runs; 8 models on the table, 8 rings, 0 rings with a script, no Lua error
  events; a husk moved by 3" has its ring on it again within 4 s (distance 0.000).

**Fix.** The ring carries no script. The model does the follower's work:

- `AuraFollowTick()` runs first in the model's own `onUpdate`, every third frame as the follower did, and moves
  the ring to `AuraParent` (nil means the model itself);
- `AuraFollowObject` / `AuraResetFollow` set `AuraParent` instead of writing the follower's `parent` variable;
- the spawn callback switches the ring's collider off (again once the custom mesh has loaded), and marks the ring:
  description `RSS_Aura`, GM notes = the model's GUID;
- `AuraSweepOld()` runs before each `showAura()` call and removes a ring this model left in a save (the follower
  used to remove itself on load; a ring without a script cannot).

**Leftover rings (2026-12-18).** The author's file holds four rings off the table (x = -151) that still carry
the old follower script. From the 2.0 build of 2026-12-18 their `onLoad` reports "could not get field 'set' of a
nil value" (the collider is not there yet while the model loads). The patcher adds a nil check to those scripts
and prints the count ("leftover rings given a nil check 4"); the rings still remove themselves on load.

**Command.** `python scripts/fix_aura_script_write.py [--target PATH ...]`, default targets as above. Idempotent:
a second run reports 0 patched.

**onLoad warning:** yes (`ModIntegrity`, a script with `function showAura()` and `setLuaScript(`).

**Not ours to fix.** The author's Workshop item needs the same change from the author. Players can stay on
v14.2.2 through Steam's "legacy" branch until then.

## After a Workshop update — full reconcile runbook

A Workshop re-download replaces `Mods/Workshop/3408533548.json` wholesale. That
reverts **every** mod-side patch *and* replaces our injected Global script with
the author's. Run these in order from the project root:

```bash
# 0. Keep a pristine copy BEFORE patching — no patcher makes a backup, and
#    Mods/ is not tracked by git, so this is the only way to diff the next
#    update against the author's unmodified file.
cp "Mods/Workshop/3408533548.json" "Mods/Workshop/3408533548.json.pristine.$(date +%Y%m%d)"

# 1. Re-apply every mod-side patch (each is idempotent; each hits save + mod).
python scripts/fix_max_health_bump.py
python scripts/disable_standee_hp_clicks.py
python scripts/fix_card_name_typos.py
python scripts/fix_pack_card_ids.py
python scripts/fix_stray_zero_scale_object.py
python scripts/fix_table_render_artifacts.py
python scripts/fix_aura_script_write.py

# 2. Restore the save/mod XmlUI invariant (build_lua.py never touches XmlUI).
python scripts/sync_save_xmlui.py

# 3. Regenerate mod-derived Lua ONLY if card data actually changed — their
#    outputs are compiled into the Global, so they must precede the build.
#    Skip when CardIDs/Descriptions are byte-identical (usually the case).
#    ORDER: build_card_id_map.py must run AFTER fix_pack_card_ids.py — its
#    MANUAL_OVERRIDES map the renumbered pack ids (90000-92700).
# python scripts/build_card_id_map.py && python scripts/gen_card_db.py && python scripts/gen_card_spawn_db.py

# 4. Rebuild — MANDATORY. Until this runs the mod ships the author's Global
#    and none of the engine exists.
python scripts/build_lua.py --mod
```

Then diff the author's new file against the previous pristine copy to catch
changes the patches don't cover — new/renamed XML callbacks in particular. Any
`onClick=` name in the mod's `XmlUI` that has no global function in `lua/` is a
silent no-op at best; add a stub to `lua/setup_compat.lua` (see `setupDominion`,
added for the 2026-08-02 update's "Dominion (Free-For-All)" button).

## When to re-run

- After subscribing/re-subscribing to the Workshop mod (Workshop pushes
  may overwrite the local cache) — use the runbook above, not just one patcher.
- After any out-of-band edit to `Mods/Workshop/3408533548.json` that
  reseats the buggy `ModifyMaxHealth` bodies.
- Any time the on-load chat log shows the
  `[Malediction] WARNING — mod patch missing.` banner.

## Adding a new patch

If a future bug requires the same "edit mod JSON out-of-band" pattern:

1. Add a new script under `scripts/` (mirror the structure of
   `fix_max_health_bump.py`: idempotent regex replacement, targets both
   `Saves/TS_Save_1.json` and `Mods/Workshop/3408533548.json`, prints a
   summary).
2. Add a detector to `lua/mod_integrity.lua` — a predicate over a single
   script string, a new flag + sample in the `ModIntegrity._scan_standees()`
   results table (it shares one `getAllObjects() / getData() /
   ContainedObjects` walk across all checks), and a `report{...}` block in
   `ModIntegrity.check_all()` naming the script the user must run.
   Watch for false positives: match the exact bytes the patcher removes, not
   a nearby name that survives patching.
3. Append a section here documenting cause, fix, and command, and add the
   command to the reconcile runbook above.
