# Stage 1: Explore Malediction TTS Mod Structure

## Objective

Analyze the Tabletop Simulator mod for the board game **Malediction** (malediction.gg) and produce a structured report. This analysis will feed two subsequent implementation stages:
- **Stage 2**: A rules engine that validates and enforces game rules during play
- **Stage 3**: An automated bot opponent (Player 2)

You don't need to know the full game rules yet. Focus on understanding **what data exists** and **how the mod is organized** so that later stages can build on concrete knowledge rather than assumptions.

---

## Environment

- **OS**: Windows
- **TTS Mod Source**: Steam Workshop
- **Workshop mods location**: `C:\Users\<USER>\Documents\My Games\Tabletop Simulator\Mods\Workshop\`
- **Saved games location**: `C:\Users\<USER>\Documents\My Games\Tabletop Simulator\Saves\`

Workshop mods are stored as single JSON files named by their Steam Workshop ID. The file may be large (10MB+).

---

## Step 1: Locate the Mod File

Find the Malediction mod JSON in the Workshop folder. Strategies:
- Search filenames or grep file contents for "Malediction" or "malediction"
- Sort by modification date if the user recently opened the mod
- The user can provide the Workshop ID if needed

Also check the Saves folder — if the user has saved a game in progress, that save may contain richer state (deployed units, mid-game positions) which is more informative than a fresh mod file.

---

## Step 2: Parse Top-Level Structure

Load the JSON and examine the top-level keys. TTS save/mod files follow this general shape:

```json
{
  "SaveName": "...",
  "GameMode": "...",
  "ObjectStates": [ ... ],   // All objects on the table
  "LuaScript": "...",         // GLOBAL Lua script (most important)
  "LuaScriptState": "...",   // Serialized global state (often JSON string)
  "XmlUI": "...",             // Custom XML UI (if any)
  "SnapPoints": [ ... ],
  "DecalPallet": [ ... ],
  "TabStates": { ... }
}
```

Record: total object count, whether `LuaScript` is non-empty, whether `LuaScriptState` is non-empty, whether `XmlUI` is non-empty.

---

## Step 3: Extract and Analyze the Global Lua Script

This is the most important artifact. Save it to a separate `.lua` file for readability.

Look for and document:
1. **Global variables and tables** — especially anything that looks like game state (player data, unit registries, phase tracking, counters)
2. **Function names and signatures** — catalog all top-level functions, noting which seem related to: setup, turns/phases, UI/buttons, dice rolling, movement, combat, card management
3. **Event handlers** — TTS has standard callbacks. Note which are implemented:
   - `onLoad()`, `onSave()`
   - `onObjectPickUp()`, `onObjectDrop()`
   - `onObjectEnterZone()`, `onObjectLeaveZone()`
   - `onObjectRandomize()` (dice)
   - `onPlayerTurnStart()`, `onPlayerTurnEnd()`
   - `onChat()`
   - Custom button callbacks (`onClick_*` or similar)
4. **State serialization** — does `onSave()` serialize game state? What format?
5. **External communication** — any use of `WebRequest` or references to external tools

Also check `LuaScriptState` — if non-empty, parse it (it's usually a JSON string) and document its structure.

---

## Step 4: Catalog All Objects

Build a summary of every object in `ObjectStates` (and nested `ContainedObjects`). For each object, record:

| Field | What to capture |
|-------|----------------|
| GUID | Unique ID |
| Name | TTS type (Card, Deck, Custom_Model, Custom_Tile, ScriptingTrigger, etc.) |
| Nickname | Human-readable name |
| Description | First 200 chars (may contain card stats/rules) |
| GMNotes | First 200 chars (may contain metadata) |
| Tags | List of tags |
| Has LuaScript? | Yes/No (and if yes, note its size) |
| Has ContainedObjects? | Count of children |
| Transform | Position (posX, posY, posZ) — useful for understanding table layout |

Group objects by type and look for patterns:
- Are unit cards `Card` objects or `Custom_Tile`?
- Are miniatures `Custom_Model` or `Figurine`?
- How are decks structured? (Single `Deck` object with `ContainedObjects`?)
- Are there `ScriptingTrigger` zones? (Used for deployment zones, areas)
- Are there counter/dial objects? (Echo, mastery, round tracker)
- Are there `Notecard` or `Tablet` objects with rules references?

---

## Step 5: Deep-Dive on Card Data

For a representative sample of cards (pick 5-6 unit cards including at least one Seeker, plus a spell card, an item card, and a relic card if identifiable), extract the FULL content of:
- `Nickname`
- `Description`
- `GMNotes`
- `LuaScript` (if any)
- `Tags`
- Any custom fields (`XmlUI`, `States`, etc.)

The goal: determine **where card stats are stored** and in what format. Possible patterns:
- Stats embedded in `Description` as formatted text (e.g., "ACC: 4 | POW: 3/1 | DEF: 10")
- Stats in `GMNotes` as structured data (JSON, key=value, etc.)
- Stats in a Lua table within the Global script, keyed by card name or GUID
- Stats only on the visual card image with no machine-readable source

This is the single most important finding for Stage 2 and 3. If stats aren't machine-readable, we'll need to create a manual data table.

---

## Step 6: Identify Interactive Elements

Document any objects that serve as UI or interaction points:
- **Buttons**: Objects with `createButton` in their Lua, or XML UI buttons
- **Scripting Zones**: `ScriptingTrigger` objects — record their position and size (these likely define deployment zones, play areas, hand zones)
- **Counters/Dials**: Objects that track echo, mastery, round number
- **Snap Points**: Predefined positions where cards/models snap to
- **Dice**: Type (d20), GUID, any scripting attached
- **Token objects**: Damage tokens, initiative token, husk markers

---

## Step 7: Check TTS External Editor Protocol Compatibility

Determine if the mod is compatible with external control:
- Does the Global script use `onExternalMessage()` or similar?
- Are there any `Wait` or coroutine patterns that might conflict with external commands?
- Is game state accessible via `Global.getTable()` or similar from external Lua execution?

Quick test approach (for the user to try in TTS):
```
-- In TTS chat, type:
/execute print(JSON.encode(Global.getTable('someTableName')))
```

---

## Output: Stage 1 Report

Produce a single markdown file (`docs/reports/stage1_report.md`) with these sections:

### 1. Mod Overview
- File path, file size, TTS version
- Total object count
- Whether Global Lua exists and its approximate line count

### 2. Global Lua Script Analysis
- Key data structures (tables, state variables)
- Function catalog grouped by purpose
- Event handlers present
- State serialization approach
- Relevant code snippets (not the full script — just key patterns)

### 3. Object Inventory
- Summary table of all objects grouped by type
- Notable GUIDs and their purposes

### 4. Card Data Format
- Where stats are stored
- Example of a fully parsed unit card (all stats extracted)
- Example of a spell card
- Example of an attachment card
- Any cards where stats are NOT machine-readable

### 5. Interactive Elements
- Scripting zones (positions, likely purpose)
- Counters and dials
- Buttons and UI elements
- Dice objects

### 6. Architecture Assessment
- Can game state be read programmatically? How?
- Can actions be executed programmatically? How?
- Does the mod enforce any rules already?
- Recommended approach: Python external, Lua embedded, or hybrid — and why
- Key risks or unknowns

### 7. Raw Extracts
Append as separate files or sections:
- Full Global Lua script (saved as `mod_extracts/global_script.lua`)
- Full `LuaScriptState` if non-empty (saved as `mod_extracts/lua_script_state.json`)
- Card data samples (5-6 cards, full field dump)

---

## Approach Notes

- **Don't modify anything.** This stage is read-only exploration.
- **Work from the file system.** Parse the JSON in Python — don't require TTS to be running.
- **Be thorough on card data.** The entire viability of Stages 2 and 3 depends on whether we can programmatically read unit stats. If they're only on card images, flag this prominently.
- **Note anything surprising.** Custom mod authors do creative things. If the mod uses an unusual pattern, document it — it may be important later.
