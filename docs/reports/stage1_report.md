# Stage 1 Report: Malediction TTS Mod Analysis

---

## 1. Mod Overview

| Property | Value |
|----------|-------|
| **Mod Source** | Steam Workshop ID `3408533548` |
| **Mod File** | `Mods/Workshop/3408533548.json` (14 MB) |
| **Save File** | `Saves/TS_Save_1.json` (15 MB) — saved during deploy phase, round 1 |
| **Save Name** | "first game" |
| **Game Mode** | Malediction |
| **TTS Version** | v14.2.1 |
| **Date Saved** | 3/28/2026 9:13:40 PM |
| **Top-Level Objects** | 191 |
| **Total Objects (recursive)** | 1,826 |
| **Total Cards (recursive)** | 910 |
| **Global LuaScript** | 3,115 lines (119,632 chars) |
| **LuaScriptState** | 549 chars (JSON — UI panel states + round + tracker GUIDs) |
| **XmlUI** | 543 lines (18,351 chars) |
| **CustomUIAssets** | 10 image assets |
| **Gravity** | 0.5 (reduced from default) |

The save file captures a game in progress: two players (Blue/Red) have imported decks via carde.io, deployed miniatures, and placed terrain. The Blue player (Primal Blood faction, Thundersteps seeker) is positioned in the negative-Z area; the Red player (Legion of the Fallen, Vorendal seeker) in the positive-Z area.

---

## 2. Global Lua Script Analysis

### 2.1 State Variables

```lua
currentRound       -- int, tracks round number (1-based)
dialogBoxVersion   -- string: "intro"|"veteran"|"allegiance"|"nemesis"|"precon"
savedStates        -- table: {player_color: {guid: position}} — unit position snapshots
terrains           -- table: terrain object references
dialogBox          -- int: dialog state counter (0=inactive)
highlight_effect   -- bool
text_updated       -- bool
red_tracker / blue_tracker       -- object refs to active Mastery Trackers
red_tracker_guid / blue_tracker_guid -- GUIDs for persistence recovery
```

### 2.2 Function Catalog (54 functions)

**Lifecycle & Core (7)**

| Function | Purpose |
|----------|---------|
| `onSave()` | Serializes UI state, round, tracker GUIDs to JSON |
| `onLoad(saved_data)` | Restores all state, auto-promotes/seats players, recovers trackers |
| `onUpdate()` | Empty placeholder |
| `onPlayerConnect(player)` | Auto-promotes, assigns available color seat |
| `onObjectEnterZone(zone, object)` | Zone entry detection |
| `onObjectLeaveZone(zone, object)` | Zone exit detection |
| `onPreconSelection(player, value, toggleId)` | Precon deck selection toggle |

**Game Setup (9)**

| Function | Purpose |
|----------|---------|
| `setupBasic()` | 1v1 standard setup — creates trackers, relic deck, husks |
| `setupBasic3()` | 3-player setup variant |
| `setupBasic4()` | 4-player setup variant |
| `setupIntro()` | Tutorial mode with progressive dialog boxes |
| `setupIntroCheck()` | Intro confirmation |
| `setupVeteran()` | Competitive 1v1 mode |
| `setupAllegiance()` | 2v2 team battle (4 players, paired trackers) |
| `setupNemesis()` | 2v1 team battle (3 players, 3 trackers) |
| `setupPrecon()` | Preconstructed deck variant |

**Deployment System (10)**

| Function | Purpose |
|----------|---------|
| `createDeploymentButtons()` | Creates 4 zone selector buttons at battlefield corners (1v1) |
| `createDeploymentButtonsMultiplayer()` | Creates zone buttons for team modes |
| `chooseDeploymentZone(obj, color, alt)` | Core deployment logic (1v1) — repositions zones, cameras, spawners |
| `chooseDeploymentZone_1/2/3/4()` | Button callbacks (4 functions) |
| `chooseDeploymentZoneMulti(obj, color, alt)` | Core deployment logic (teams) |
| `chooseDeploymentZoneMulti_1/2/3/4()` | Multiplayer button callbacks (4 functions) |

**Round Management (1)**

| Function | Purpose |
|----------|---------|
| `endRound()` | Increments `currentRound`, calculates echo gain = `min(currentRound * 2, 10)`, calls tracker's `changeValueRightEcho` |

**Camera & UI Viewport (6)**

| Function | Purpose |
|----------|---------|
| `showDeckSpawner(player)` | Positions deck importer based on player color and game mode |
| `moveCamera(color, pos, pitch, yaw, distance)` | Pan player camera |
| `moveCameraAll(yaw, distance)` | Pan all players' cameras |
| `resetPlayerCamera()` | Reset to default view |
| `showTooltipThrone()` / `hideTooltipThrone()` | Show/hide condition tooltip |

**Dialog & Text (8)**

| Function | Purpose |
|----------|---------|
| `displayTextGradually(text, elementId, delay)` | Animated character-by-character text reveal |
| `skipDialogBox()` | Skip current dialog |
| `nextDialogBox()` | Advance to next dialog step |
| `learnRules()` | Show rules tutorial |
| `learnTTS()` | Show TTS controls tutorial |
| `hideTooltip()` / `hideSplash()` / `closeMainMenuMenu()` | UI hide helpers |

**Game State Management (6)**

| Function | Purpose |
|----------|---------|
| `playAgain()` | Show play-again confirmation dialog |
| `confirmPlayAgain()` | Execute new game: reset round, destroy cards/models, show main menu |
| `cancelPlayAgain()` | Cancel new game |
| `confirmSoloPlay()` / `cancelSoloPlay()` | Solo intro confirmation |
| `saveMiniState(color, pos, obj)` / `loadMiniState(color, pos, obj)` | Save/restore unit position snapshots |

**Utility (3)**

| Function | Purpose |
|----------|---------|
| `routineColorChange(from, to, objects)` | Recolor batch of objects |
| `updateLoadingBar(x, max, frameSpeed)` | Animate loading bar percentage |
| `tableContains(tbl, val)` | Linear search in table |

### 2.3 Event Handlers

| Handler | Implemented? | Notes |
|---------|-------------|-------|
| `onLoad()` | Yes | Full state restoration, player seating |
| `onSave()` | Yes | UI state + round + tracker GUIDs |
| `onUpdate()` | Yes | Empty body |
| `onPlayerConnect()` | Yes | Auto-promote and seat |
| `onObjectEnterZone()` | Yes | Zone entry tracking |
| `onObjectLeaveZone()` | Yes | Zone exit tracking |
| `onObjectPickUp()` | No | |
| `onObjectDrop()` | No | |
| `onObjectRandomize()` | No | Dice not handled in Global |
| `onPlayerTurnStart()` | No | No turn system |
| `onChat()` | No | |
| `onExternalMessage()` | No | **No external communication** |

### 2.4 State Serialization

`onSave()` serializes a small state object:

```json
{
  "saved_main_menu": "false",
  "saved_round_tracker_panel": "true",
  "saved_tooltip_window": "false",
  "saved_tooltip_text": "You may right click miniatures...",
  "saved_play_again_panel": "true",
  "saved_import_deck_panel": "false",
  "saved_current_round": 1,
  "saved_red_tracker_guid": "83b26e",
  "saved_blue_tracker_guid": "e948b2"
}
```

Only UI visibility states, round number, and tracker GUIDs are persisted. No game logic state (whose turn it is, phase, unit positions, etc.) is serialized by the Global script. Per-model scripts handle their own state.

### 2.5 Key Code Patterns

**Echo gain formula** (in `endRound()`):
```lua
totalEchoGain = math.min(currentRound * 2, 10)
-- Round 1: 2, Round 2: 4, Round 3: 6, Round 4: 8, Round 5+: 10
```

**Deployment zone selection** — creates clickable buttons at 4 corners of the battlefield tile (`0476b1`), repositions scripting zones, cameras, and deck spawners based on which corner a player picks.

**Board cleanup** (`confirmPlayAgain`) — uses the "Eater of Objects" scripting zone to find and `destruct()` all cards, decks, models with description "RSS_Model", terrain, dice, and bags.

---

## 3. Object Inventory

### 3.1 Top-Level Objects by Type

| Type | Count | Scripted | Notes |
|------|-------|----------|-------|
| Custom_Model | 88 | 83 | Miniatures (units + husks) + deploy zone markers + board |
| CardCustom | 24 | 0 | Card objects on the table (seekers, legacy, terrain, deck cards) |
| Custom_Token | 14 | 6 | Mastery trackers, initiative tokens, terrain tokens |
| Custom_Model_Bag | 14 | 14 | 10 seeker deck bags + 4 faction bags |
| Bag | 13 | 0 | Terrain bags, precon bags, miniature pool |
| Custom_Assetbundle | 9 | 9 | Table, board cabinets, extensions |
| Die_20 | 6 | 4 | D20 dice |
| Custom_Tile | 5 | 5 | Battlefield tile + 4 deck spawners |
| Deck | 4 | 0 | 2x Relics, Primal Deck, Legion Deck |
| Custom_PDF | 4 | 0 | Rulebook PDFs |
| HandTrigger | 4 | 0 | Player hand zones |
| ScriptingTrigger | 4 | 0 | Play area and cleanup zones |
| Infinite_Bag | 2 | 0 | Wound token dispensers (1-wound, 5-wound) |

### 3.2 Notable GUIDs

| GUID | Object | Purpose |
|------|--------|---------|
| `0476b1` | Custom_Tile "Battlefield" | Main play surface — deployment buttons attach here |
| `fa3e78` | ScriptingTrigger (unnamed) | Main gameplay zone (30x6x30) |
| `eeff9e` | ScriptingTrigger "Eater of Objects" | Cleanup zone (115x6x60) |
| `87675a` | ScriptingTrigger (unnamed) | Bottom/Red player area (28x5x5 at z=-18) |
| `c475ba` | ScriptingTrigger (unnamed) | Top/Blue player area (28x5x5 at z=18) |
| `83b26e` | Custom_Token "Mastery Tracker (Red)" | Active Red tracker (echo + mastery) |
| `e948b2` | Custom_Token "Mastery Tracker (Blue)" | Active Blue tracker (echo + mastery) |
| `827dd4` | Custom_Tile "Deck Spawner (Blue)" | Blue player's carde.io deck importer |
| `ebd5b8` | Custom_Tile "Deck Spawner (Red)" | Red player's carde.io deck importer |
| `9cd3b2` | Bag "Miniature Pool" | Contains 132 model templates for deck spawning |
| `05485f` | Deck "Relics" | Full 15-card relic deck (in storage area) |
| `d45407` | Deck "Relics" | Active 11-card relic deck (in play — 4 drawn to display) |
| `4aa23f` | Custom_Token "Initiative" | Initiative marker (on active battlefield) |

### 3.3 Spatial Layout

Objects cluster in distinct zones:
- **Active battlefield**: x ∈ [-15, 15], z ∈ [-15, 15] — units, husks, terrain, cards in play
- **Blue player area**: z ≈ 13-28, cards face z=180° — hand zone, deck, seeker/legacy
- **Red player area**: z ≈ -13 to -28, cards face z=0° — hand zone, deck
- **Storage area**: x ≈ 140-190 — unused dice, deck spawners, PDFs
- **Faction/seeker bags**: x ≈ 150-180 — precon bags, seeker bags, faction model bags
- **Terrain bags**: x ≈ 170 — terrain piece bags

---

## 4. Card Data Format

### 4.1 Critical Finding: Stats Are Image-Only

**Card stats (ACC, POW, RNG, SPD, DEF, HP, cost, abilities) exist ONLY on card face images.** There is no machine-readable stat data anywhere in the JSON.

| Field | Content Found |
|-------|---------------|
| **Nickname** | Card name (e.g., "Thundersteps", "Tarok Beast") — present on named cards |
| **Description** | Type label only: "Seeker", "Terrain", "Legacy", or empty |
| **GMNotes** | Empty on all 910 cards |
| **Tags** | Empty on all 910 cards |
| **LuaScript** | Empty on all 910 cards |
| **LuaScriptState** | Empty on all 910 cards |
| **States** | Empty on all 910 cards |

Card images are hosted on Steam CDN:
```
https://steamusercontent-a.akamaihd.net/ugc/<id>/<hash>/
```

There are **162 unique face image URLs** across all cards. Each URL is a single-card sprite sheet (NumWidth=1, NumHeight=1 in almost all cases).

### 4.2 Model Description Fields

All Custom_Model miniatures set `Description = "RSS_Model"` via their scripts (in `onLoad`). GMNotes is empty on all models. No stat data is stored on the model objects either.

### 4.3 Card Categories Found

| Category | Count | Named | Notes |
|----------|-------|-------|-------|
| Seeker | 6 | 6 | Sigrith, Thundersteps, Polinore, Vorendal, + duplicates in precon bags |
| Legacy | 6 | 6 | Andravon, Storm's Eye, Runefold Gauntlet, Heartlock |
| Terrain | 6 | 6 | Astarian Pathways, Noxious Fleshgardens, Starcast Halls, Deathshroud Mire |
| Relic | 26 | 0 | All unnamed in JSON — names are only on the card images |
| Faction Cards (unit/spell/item) | 515 | 180 | Inside faction bags — cannot distinguish types from JSON alone |
| Precon Cards | 13 | 13 | Inside intro bags |
| Unknown | 334 | 0 | Unnamed cards, likely deck contents |

### 4.4 Sample Card: Seeker (Thundersteps)

```json
{
  "GUID": "6a5165",
  "Name": "CardCustom",
  "Nickname": "Thundersteps",
  "Description": "Seeker",
  "GMNotes": "",
  "Tags": [],
  "CardID": 10500,
  "LuaScript": "",
  "States": [],
  "CustomDeck_ImageURLs": {
    "105": {
      "FaceURL": "https://steamusercontent-a.akamaihd.net/ugc/61457201436736304/FB28EE61...",
      "BackURL": "https://steamusercontent-a.akamaihd.net/ugc/61457201436463003/F51A6CDA...",
      "NumWidth": 1,
      "NumHeight": 1
    }
  }
}
```

### 4.5 Sample Card: Faction Card (Tarok Beast — Unit)

```json
{
  "GUID": "dedd99",
  "Name": "CardCustom",
  "Nickname": "Tarok Beast",
  "Description": "",
  "GMNotes": "",
  "Tags": [],
  "CardID": 10900,
  "LuaScript": "",
  "CustomDeck_ImageURLs": {
    "109": {
      "FaceURL": "https://steamusercontent-a.akamaihd.net/ugc/61457201436737414/C8B9AFEA...",
      "NumWidth": 1,
      "NumHeight": 1
    }
  },
  "ContainerPath": "top-level > Primal Bag Intro (826b33) > Primal Intro Deck (21bded)"
}
```

### 4.6 Sample Card: Faction Card (Adrenaline Rush — likely Spell)

```json
{
  "GUID": "75cfe4",
  "Name": "CardCustom",
  "Nickname": "Adrenaline Rush",
  "Description": "",
  "GMNotes": "",
  "Tags": [],
  "CardID": 12400,
  "LuaScript": "",
  "ContainerPath": "top-level > Primal Bag Intro (826b33) > Primal Intro Deck (21bded)"
}
```

Note: There is no way to distinguish unit cards from spell cards from item cards in the JSON data. The deck spawner script uses card type IDs from the carde.io API (e.g., `67781c20520ad5a766f92f0c` = Unit, `67781c20520ad5a766f92f0e` = Spell), but this information is not stored in the save file — it's only available at import time.

### 4.7 Sample Card: Terrain (Noxious Fleshgardens)

```json
{
  "GUID": "17e2f7",
  "Name": "CardCustom",
  "Nickname": "Noxious Fleshgardens",
  "Description": "Terrain",
  "GMNotes": "",
  "Tags": [],
  "CardID": 16000
}
```

### 4.8 Sample Card: Relic (unnamed)

Relic cards are inside the Relic deck objects (GUIDs `05485f` and `d45407`) but have **no Nickname** set in the JSON. Their names exist only on the card face images.

### 4.9 Card Database from malediction.gg (Added Post-Stage-1)

The card stats problem was solved by scraping the official website. All 184 unique cards were downloaded from `https://malediction.gg/content-library/` and parsed into `data/card_database.json`.

**Data captured per card:**

| Field | Available On | Example |
|-------|-------------|---------|
| Name, slug, image URL | All 184 cards | "Tarok Beast", `tarok-beast`, `https://malediction.gg/wp-content/uploads/...` |
| Faction | 139 cards (units, seekers, legacies, spells) | "Primal Blood", "Order of the Shattered Throne" |
| Combat stats (ACC, POW hit/graze, RNG, SPD, DEF, HP) | 64 cards (all units + seekers) | `{accuracy: 2, power_hit: 3, power_graze: 1, range: 0, speed: 10, defense: 11, health: 10}` |
| Skill keywords | 97 cards | "Clumsy", "Swarm", "Heal", "Protection" |
| Specifications (subtype, card type, rank) | All 184 cards | `["Beast", "Unit", "Basic"]` |
| Derived card_type | All 184 cards | "unit", "seeker", "channel", "swift", "terrain", "attachment", "relic", "legacy" |

**Card type breakdown:**

| Type | Count |
|------|-------|
| Unit | 54 |
| Channel spell | 49 |
| Swift spell | 26 |
| Attachment (item) | 16 |
| Relic | 15 |
| Legacy | 10 |
| Seeker | 10 |
| Terrain | 4 |

**87 unique skill keywords** were extracted (e.g., Cleave, Flying, Heal, Protection, Swarm). These can be cross-referenced with the ability glossary in `docs/reference/game_rules.md`.

**4 factions** identified: Order of the Shattered Throne (34), Legion of the Fallen (36), Primal Blood (34), Conclave of the Spheres (35), plus 45 neutral cards.

**Still not available from the website (image-only):**
- Echo cost per card
- Full ability text descriptions (what each spell/skill does beyond keyword name)
- Flavor text on cards

The scraper is at `scripts/scrape_cards.py` (two-phase: `download` saves HTML to `_card_pages/`, `parse` processes local files). Raw HTML pages are cached in `_card_pages/` for re-parsing without re-downloading.

### 4.10 Remaining Gaps for Stage 2

The card database now covers stats, types, factions, skills, and ranks for all 184 cards. The main remaining gap is **echo cost**, which is needed for deployment validation and spell casting. Options:
1. Manual entry (only ~64 unit/seeker cards + ~75 spell cards need costs)
2. OCR from card images (all 184 image URLs are in the database)

---

## 5. Interactive Elements

### 5.1 Scripting Zones

| GUID | Nickname | Position | Scale | Likely Purpose |
|------|----------|----------|-------|----------------|
| `fa3e78` | (unnamed) | (0, 3, 0) | 30×6×30 | Main gameplay area — used for object tracking |
| `87675a` | (unnamed) | (0, 2.5, -18) | 28×5×5 | Red/bottom player card area |
| `c475ba` | (unnamed) | (0, 2.5, 18) | 28×5×5 | Blue/top player card area |
| `eeff9e` | Eater of Objects | (0, 3, 0) | 115×6×60 | Cleanup zone — `confirmPlayAgain()` destroys objects inside |

### 5.2 Hand Zones

| GUID | Position | Scale | Purpose |
|------|----------|-------|---------|
| `73058e` | (0, 5, -28) | 15×7×6 | Red player hand (negative Z) |
| `0c1644` | (0, 5, 28) | 15×7×6 | Blue player hand (positive Z) |
| `715964` | (-175, 5, -10) | 1×1×1 | Storage area hand (minimal) |
| `54181e` | (-175, 5, 10) | 1×1×1 | Storage area hand (minimal) |

### 5.3 Dice

6 Die_20 objects exist:
- 2 on the active battlefield (`e64259` at (3.9, 1.47, -7.73), `330bfd` at (-3.97, 1.37, 18.19)) — these are the "in play" dice
- 4 in storage area (x=145) with 20-line scripts that appear to handle custom die face images

The Global script does **not** capture dice roll results. Dice rolling is fully manual.

### 5.4 Mastery Trackers

4 tracker tokens exist (Red, Blue, White, Pink). Each has a 257-line Lua script implementing a **two-digit counter** with 4 clickable buttons:

| Button | Function | Range |
|--------|----------|-------|
| Left Echo digit | `changeValueLeftEcho()` | 0-9, wraps |
| Right Echo digit | `changeValueRightEcho()` | 0-9, carries to left |
| Left Mastery digit | `changeValueLeftMastery()` | 0-9, wraps |
| Right Mastery digit | `changeValueRightMastery()` | 0-9, carries to left |

The Global script's `endRound()` calls `tracker.call('changeValueRightEcho', ...)` to increment Echo. Mastery updates are manual (players click the tracker).

State is persisted in per-object `onSave()`:
```json
{
  "saved_count_left_echo": 0,
  "saved_count_right_echo": 0,
  "saved_count_left_mastery": 0,
  "saved_count_right_mastery": 0
}
```

### 5.5 Deck Spawners (carde.io Integration)

4 deck spawners (Blue, Red, White, Pink), each with 319-347 line scripts. Key behavior:
- Player enters a deck hash/code in the UI
- Script calls `WebRequest.get("https://op-api.carde.io/api/v1/decks/<code>?formatResponse=tts&lookup=hash")`
- API returns card data with: `name`, `imageUrl`, `cardType` (ID array)
- Script spawns cards as `Card` objects with custom face/back images
- Units are matched by name to models in the Miniature Pool (`9cd3b2`) and cloned

Card type IDs from carde.io API:
- `67781c20520ad5a766f92f0c` — Unit
- `67781c20520ad5a766f92f0e` — Spell
- `67781c20520ad5a766f92f0f` — Equipment/Item
- `67781c20520ad5a766f92f0d` — Legacy
- `67781c20520ad5a766f92f10` — Terrain

### 5.6 Deployment Buttons

Created dynamically by `createDeploymentButtons()` on the Battlefield tile (`0476b1`):
- 4 buttons at corners: positions `(-0.85, 0.1, 0.85)`, `(0.85, 0.1, 0.85)`, `(-0.85, 0.1, -0.85)`, `(0.85, 0.1, -0.85)`
- Size: 80×80, font size 36
- Click callbacks: `chooseDeploymentZone_1/2/3/4()`
- Team mode has separate `chooseDeploymentZoneMulti_1/2/3/4()` callbacks

### 5.7 XML UI Panels

The XmlUI defines these screen-space panels:

| Panel ID | Purpose |
|----------|---------|
| `mainMenu` | Game mode selection (Intro, Veteran, Allegiance, Nemesis, Precon) |
| `roundTrackerPanel` | Displays current round number |
| `tooltipWindow` | Context-sensitive tooltip text |
| `playAgainPanel` | End-of-game "Play Again" button |
| `playAgainConfirm` | Confirmation dialog for new game |
| `deckSpawnerPanel` | Deck import UI (carde.io hash input) |
| `instructions` | Tutorial instructions overlay |
| `skipButton` | Skip dialog button |
| `loading` | Loading bar overlay |

### 5.8 Per-Model HUD System

Each miniature (Custom_Model with `RSS_Class = 'Model'`) runs a 434-513 line script providing:
- **Per-player rotating HUD**: Health bar + condition icons that face each player independently
- **Health tracking**: `state.health.current` / `state.health.max` with clickable +/- buttons
- **Condition system**: Aura (stackable), Activated (toggle), Mode (cycles 0/1)
- **Visual aura**: Spawned child Custom_Model that follows the unit
- **Two display modes**: Full (large health bar) and Compact
- **State persistence**: Full JSON serialization of health, conditions, base size, image scale

---

## 6. Architecture Assessment

### 6.1 Can Game State Be Read Programmatically?

**Yes.** Multiple mechanisms:

1. **Global `LuaScriptState`**: Contains round number and tracker GUIDs (limited).
2. **Per-model `LuaScriptState`**: Each miniature serializes health, conditions, and base config via `onSave()`. Accessible via `obj.getVar()` at runtime or from the JSON.
3. **Object positions**: All objects have Transform data. Unit positions on the battlefield are directly readable.
4. **Tracker values**: Echo and Mastery are stored in per-tracker Lua state (left/right digit pairs).
5. **Scripting zones**: `zone.getObjects()` returns all objects inside a zone at runtime.

### 6.2 Can Actions Be Executed Programmatically?

**Yes**, via the TTS External Editor Protocol (TCP):

- **Port 39999**: TTS listens for messages. Send `messageID: 3` to execute arbitrary Lua.
- **Port 39998**: Your tool listens for responses.
- Can move models: `obj.setPositionSmooth({x, y, z})`
- Can roll dice: `die.randomize()` + `Wait.condition()` for result
- Can modify health: `obj.call('ModifyHealth', {amount = -3})`
- Can update trackers: `tracker.call('changeValueRightEcho', ...)`
- Can draw cards, create buttons, manipulate any object

### 6.3 Does the Mod Enforce Any Rules?

**Almost none.** The mod is a sandbox with:
- Setup automation (place husks, create trackers, position zones)
- Echo gain calculation on round end (`min(round * 2, 10)`)
- UI flow (main menu → mode select → deck import → deployment zone selection)
- Per-unit health/condition tracking and HUD display

**NOT enforced**: Turn order, phase transitions, movement validation, attack/combat resolution, engagement rules, LoS/LoE, card play restrictions, AP tracking, retaliation triggers, relic claiming, victory conditions.

### 6.4 Recommended Approach for Stage 2

**Hybrid: Python external + Lua embedded.**

- **Python** (external process): Rules engine, card database, AI logic, game state modeling. Communicates with TTS via TCP External Editor Protocol (ports 39998/39999).
- **Lua** (embedded in TTS): Board state reading, physical actions (move models, roll dice, draw cards), UI updates, event callbacks. Thin integration layer — not the rules engine itself.

**Rationale**:
1. Python is better for complex rules logic, data modeling, and AI algorithms.
2. Lua in TTS is limited (no file I/O, sandboxed, hard to debug) — keep it thin.
3. The TCP protocol supports executing arbitrary Lua from Python, so Python can orchestrate everything.
4. Card stats database is naturally a Python/JSON artifact.
5. The existing Lua scripts (Global + per-model) can be preserved with minimal modification.

### 6.5 Key Risks and Unknowns

1. **~~No machine-readable card stats~~** *(Resolved)* — Card stats were scraped from malediction.gg into `data/card_database.json` (184 cards, 64 with full combat stats). Remaining gap: echo cost per card is not on the website and must be sourced separately (manual entry, OCR, or carde.io API interception).

2. **Per-model scripts are complex** — 88 Custom_Model objects each run ~500 lines of Lua handling HUD, health, conditions, and visual effects. Modifying them risks breaking the HUD system. Best to add new functionality via the Global script or new objects, and communicate with models via `obj.call()`.

3. **No existing turn/phase infrastructure** — The Global script has no concept of "whose turn is it" or "what phase are we in." This must be built from scratch.

4. **Two-digit counter hack** — Echo and Mastery are tracked as separate digits (tens, ones) on the tracker tokens. Reading the actual value requires computing `left * 10 + right`. Programmatic updates must account for this encoding.

5. **Object GUID stability** — GUIDs are stable across save/load but can change if objects are destroyed and re-created (e.g., during `confirmPlayAgain()`). The deck spawner creates new card and model objects each time, so their GUIDs are non-deterministic.

6. **No `onExternalMessage` handler** — The Global script doesn't implement `onExternalMessage()`, so custom message passing (messageID 4) won't work out of the box. However, `Execute Lua` (messageID 3) can run arbitrary code, which is more flexible.

7. **Deck spawner coupling** — The carde.io deck spawner is the only way to get cards into the game. It receives card type information (unit/spell/equipment/legacy/terrain) from the API but discards it after spawning. This type information could be captured and stored for Stage 2.

---

## 7. Raw Extracts

The following files have been extracted and saved:

| File | Size | Description |
|------|------|-------------|
| `mod_extracts/global_script.lua` | 3,115 lines | Complete Global Lua script |
| `mod_extracts/sample_model_script.lua` | ~513 lines | Representative per-model script (unit miniature) |
| `mod_extracts/deck_spawner_script.lua` | 346 lines | Deck Spawner (Blue) — carde.io API integration |
| `mod_extracts/mastery_tracker_script.lua` | 257 lines | Mastery/Echo tracker token script |
| `mod_extracts/lua_script_state.json` | 549 chars | Global serialized state |
| `mod_extracts/xml_ui.xml` | 543 lines | Complete XML UI definition |
| `data/card_samples.json` | — | Full card data dump with 17 samples + all 162 unique image URLs |
| `data/card_database.json` | — | **Complete card database**: 184 cards with stats, types, factions, skills, ranks |
| `scripts/extract_card_samples.py` | — | Python script used for card extraction |
| `scripts/catalog_objects.py` | — | Python script used for object cataloging |
| `scripts/scrape_cards.py` | — | Two-phase scraper: downloads card pages from malediction.gg, parses into JSON |
| `_card_pages/` | — | Cached HTML files (184 card pages) for offline re-parsing |
