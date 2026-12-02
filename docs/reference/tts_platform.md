# Tabletop Simulator — Platform Reference (Windows)

This document describes how Tabletop Simulator (TTS) works as a program: file formats, data structures, scripting, external communication, and how board game mods are typically built. Use this as reference when exploring or modifying TTS mods.

---

## 1. What TTS Is

TTS is a physics-based sandbox for playing tabletop games. It provides:
- A 3D table with physics simulation (Unity engine)
- Built-in object types: cards, dice, tokens, figurines, boards, bags, decks, etc.
- Custom content import: 3D models, images, PDFs
- Lua scripting for automation and game logic
- Multiplayer networking
- Steam Workshop for sharing mods

TTS does NOT enforce game rules by default. It's a sandbox — players manually move pieces, roll dice, draw cards. Scripting is optional and added by mod authors to automate setup, enforce rules, or add UI.

---

## 2. File System Layout (Windows)

### Key Directories

```
C:\Users\<USER>\Documents\My Games\Tabletop Simulator\
├── Saves\                          # User's saved games
│   ├── TS_Save_0.json              # Save slot files
│   ├── TS_Save_1.json
│   └── ...
├── Mods\
│   ├── Workshop\                   # Downloaded Workshop mods (JSON)
│   │   ├── <workshop_id>.json      # Each mod = one JSON file
│   │   └── ...
│   ├── Images\                     # Cached images (textures, card faces)
│   │   └── httpXXX.jpg/png         # Named by URL hash
│   └── Models\                     # Cached 3D models
│       └── httpXXX.obj             # Named by URL hash
├── Screenshots\
└── Chest\                          # "Saved Objects" — individual objects
    └── *.json
```

### Workshop Mods

- Each subscribed mod is a single `.json` file in `Mods/Workshop/`
- Filename = Steam Workshop ID number (e.g., `2847361052.json`)
- Files can be large (5–50+ MB) due to embedded Lua scripts and object data
- Images and models referenced by URL — actual assets cached separately in `Mods/Images/` and `Mods/Models/`
- When you load a Workshop mod and click "Save" in TTS, it creates a copy in `Saves/` as `TS_Save_N.json` — this is a full snapshot including any changes you made

### Finding a Specific Mod

```python
import os, json, glob

workshop_dir = os.path.expanduser(
    "~/Documents/My Games/Tabletop Simulator/Mods/Workshop"
)

for f in glob.glob(os.path.join(workshop_dir, "*.json")):
    try:
        with open(f, 'r', encoding='utf-8') as fh:
            # Read just the first few KB to check SaveName
            head = fh.read(4096)
            if "Malediction" in head or "malediction" in head:
                print(f"Found: {f} ({os.path.getsize(f) / 1e6:.1f} MB)")
    except:
        pass
```

Also check `Saves/` — if the user opened the mod and saved, the save file is often more informative (has mid-game state).

---

## 3. Save / Mod File Format (JSON)

TTS uses JSON for all save and mod files. The structure is identical for Workshop mods and saved games.

### Top-Level Structure

```json
{
  "SaveName": "My Game",
  "GameMode": "None",
  "Date": "3/15/2026 2:44:18 PM",
  "Table": "Table_Custom",
  "TableURL": "http://...",         // Custom table model (if any)
  "Sky": "Sky_Museum",
  "SkyURL": null,                   // Custom skybox (if any)
  "Note": "Game description...",
  "Rules": "",
  "PlayerTurn": "",                 // Color of player whose turn it is
  "Grid": {
    "Type": 0,                      // 0=none, 1=rectangle, 2=hex, 3=hex2
    "Lines": false,
    "Snapping": false,
    "Offset": false,
    "xSize": 2.0,
    "ySize": 2.0
  },
  "DrawImage": "",
  "ObjectStates": [ ... ],          // *** ALL objects on the table ***
  "LuaScript": "...",               // *** GLOBAL Lua script ***
  "LuaScriptState": "...",          // *** Serialized global Lua state ***
  "XmlUI": "...",                   // Custom XML UI (if any)
  "VersionNumber": "...",
  "SnapPoints": [ ... ],            // Predefined snap positions
  "DecalPallet": [ ... ],
  "TabStates": { ... },             // Notebook tabs
  "MusicPlayer": { ... },
  "Turns": { ... },                 // Turn system configuration
  "Hands": { ... }                  // Hand zone configuration
}
```

### ObjectState Structure

Every physical object on the table is an entry in `ObjectStates`. Objects can be nested (cards in decks, items in bags).

```json
{
  "Name": "Custom_Model",           // TTS internal type name
  "Transform": {
    "posX": -6.14, "posY": 1.02, "posZ": 0.43,
    "rotX": 0.0,   "rotY": 180.0, "rotZ": 0.0,
    "scaleX": 1.0, "scaleY": 1.0,  "scaleZ": 1.0
  },
  "Nickname": "Sigrith",            // Display name (set by mod author)
  "Description": "Seeker - ...",    // Description text (may contain stats)
  "GMNotes": "",                    // Hidden notes (mod authors use for metadata)
  "AltLookAngle": { "x": 0, "y": 0, "z": 0 },
  "ColorDiffuse": { "r": 1.0, "g": 1.0, "b": 1.0 },
  "Tags": ["Unit", "Seeker"],       // Custom tags (mod authors use for categorization)
  "LayoutGroupSortIndex": 0,
  "Locked": false,                  // Can it be picked up?
  "Grid": true,
  "Snap": true,
  "Autoraise": true,
  "Sticky": true,
  "Tooltip": true,
  "GridProjection": false,
  "HideWhenFaceDown": false,
  "Hands": false,                   // Can it go in a player's hand zone?
  "GUID": "abc123",                 // *** Unique identifier ***
  "LuaScript": "",                  // Per-object Lua script
  "LuaScriptState": "",             // Per-object serialized Lua state
  "XmlUI": "",                      // Per-object XML UI

  // Type-specific fields (varies by Name):
  "CustomMesh": { ... },            // For Custom_Model
  "CustomImage": { ... },           // For Custom_Tile, CardCustom
  "DeckIDs": [ ... ],               // For Deck
  "CustomDeck": { ... },            // For Deck/Card (image definitions)
  "ContainedObjects": [ ... ],      // Nested objects (cards in deck, items in bag)
  "States": { ... }                 // Alternative states (flipped versions, etc.)
}
```

### Common Object Type Names

| Name | Description |
|------|-------------|
| `Custom_Model` | Imported 3D model (miniatures, terrain, custom pieces) |
| `Custom_Tile` | Flat image tile (tokens, markers, boards) |
| `CardCustom` | Single custom card |
| `Card` | Built-in card |
| `Deck` | Collection of cards (has `ContainedObjects`) |
| `DeckCustom` | Custom card deck |
| `Bag` | Container for objects |
| `Infinite_Bag` | Infinite supply of an object |
| `Die_20` | D20 die |
| `Die_6` | D6 die |
| `Die_4`, `Die_8`, `Die_10`, `Die_12` | Other dice |
| `Figurine_Custom` | Custom figurine/standee |
| `ScriptingTrigger` | Invisible zone that detects objects entering/leaving |
| `3DText` | Floating 3D text label |
| `Counter` | Numerical counter (click to increment/decrement) |
| `Notecard` | Text notecard |
| `Tablet` | Web browser tablet |
| `BlockSquare`, `BlockRectangle` | Basic geometric shapes |
| `Checker_*` | Checker pieces (often used as tokens) |
| `Custom_Assetbundle` | Unity asset bundle (complex custom objects) |

### Deck / Card Structure

Cards and decks have a specific structure:

```json
// A Deck object
{
  "Name": "DeckCustom",
  "DeckIDs": [100, 101, 102, 200, 201],  // Card IDs in order
  "CustomDeck": {
    "1": {                                 // Deck group "1" (cards 100-199)
      "FaceURL": "http://...front.jpg",    // Sprite sheet URL for fronts
      "BackURL": "http://...back.jpg",     // Back image URL
      "NumWidth": 10,                      // Columns in sprite sheet
      "NumHeight": 7,                      // Rows in sprite sheet
      "BackIsHidden": true,
      "UniqueBack": false
    },
    "2": {                                 // Deck group "2" (cards 200-299)
      "FaceURL": "http://...front2.jpg",
      "BackURL": "http://...back2.jpg",
      "NumWidth": 10,
      "NumHeight": 7
    }
  },
  "ContainedObjects": [
    {
      "Name": "Card",
      "CardID": 100,                       // References CustomDeck group + position
      "Nickname": "Tarok Beast",
      "Description": "Cost: 2\nACC: 2...", // May contain card stats
      "GMNotes": "",
      "Tags": ["Unit", "Basic"],
      "GUID": "def456",
      "CustomDeck": { "1": { ... } }       // Same deck definition, for the card
    },
    // ... more cards
  ]
}
```

**Card ID encoding**: CardID `317` means deck group `3`, card index `17` (row×NumWidth + column in the sprite sheet). The first two digits (or `CardID / 100`) map to `CustomDeck` keys.

### Scripting Zones

`ScriptingTrigger` objects are invisible volumes used to detect when objects enter/leave an area. Commonly used for:
- Deployment zones
- Hand areas
- Play areas
- Scoring zones

```json
{
  "Name": "ScriptingTrigger",
  "Transform": {
    "posX": 0, "posY": 2, "posZ": 0,
    "scaleX": 10, "scaleY": 5, "scaleZ": 10  // Volume size
  },
  "GUID": "zone01",
  "Nickname": "Deploy Zone P1"
}
```

### States (Object Variants)

Objects can have multiple states (e.g., exhausted/refreshed card). The `States` field maps state IDs to alternate ObjectState definitions:

```json
{
  "Name": "Custom_Tile",
  "Nickname": "Token",
  "States": {
    "2": {
      "Name": "Custom_Tile",
      "Nickname": "Token (flipped)",
      "CustomImage": { "ImageURL": "http://...flipped.png" }
    }
  }
}
```

State switching in Lua: `obj.setState(2)` / `obj.getStateId()`

---

## 4. TTS Coordinate System

TTS uses Unity's coordinate system:
- **X**: left/right (horizontal)
- **Y**: up/down (vertical — height above table)
- **Z**: forward/back (horizontal)

The table surface is approximately at Y = 1.0 (varies by table type). Objects sitting on the table have Y positions slightly above this.

**Scale**: 1 TTS unit does NOT always equal 1 inch. The scale depends on how the mod author set things up. To determine the scale for a specific mod, measure a known distance (e.g., find two objects that should be 30" apart based on game rules and compare their position difference).

**Rotation**: In degrees. `rotY` = 0/180 typically means facing one player or the other. Cards are face-up when `rotZ` ≈ 0, face-down when `rotZ` ≈ 180.

---

## 5. Lua Scripting in TTS

### Overview

- TTS uses **Lua 5.2** (sandboxed subset)
- Two script types: **Global Script** (one per game) and **Object Scripts** (per object)
- Scripts execute in TTS's Unity runtime, not in a standalone Lua interpreter
- Object scripts have access to `self` (reference to the object they're attached to)
- Both script types can call the same API functions

### Script Storage

- Global script: top-level `"LuaScript"` field in the save JSON
- Object scripts: `"LuaScript"` field inside each ObjectState
- Scripts are plain Lua source code stored as a string (with `\n` for newlines, `\"` for quotes)

### Key Event Callbacks

```lua
-- Called when a save is loaded (primary setup function)
function onLoad(save_state)
    -- save_state = string from onSave() (empty string if none)
    if save_state ~= "" then
        local data = JSON.decode(save_state)
        -- restore state from previous save
    end
end

-- Called when the game is saved — return a string to persist state
function onSave()
    local data = { round = 3, scores = {10, 5} }
    return JSON.encode(data)
end

-- Object interaction events
function onObjectPickUp(player_color, object) end
function onObjectDrop(player_color, object) end
function onObjectEnterZone(zone, object) end
function onObjectLeaveZone(zone, object) end
function onObjectDestroy(object) end
function onObjectSpawn(object) end

-- Dice
function onObjectRandomize(object, player_color) end

-- Player actions
function onPlayerTurnStart(player_color_start, player_color_previous) end
function onPlayerTurnEnd(player_color_end, player_color_next) end
function onPlayerChangeColor(player_color) end
function onChat(message, player) end

-- Scripting buttons (keyboard hotkeys 1-10)
function onScriptingButtonDown(index, player_color) end
function onScriptingButtonUp(index, player_color) end

-- Update loop (called every frame — use sparingly)
function update() end
```

### Core API Functions

#### Finding Objects

```lua
-- Get object by its GUID
local obj = getObjectFromGUID("abc123")

-- Get all objects on the table
local all = getObjects()

-- Get objects with a specific tag
local units = getObjectsWithTag("Unit")

-- Objects inside a scripting zone
local zone = getObjectFromGUID("zone01")
local inside = zone.getObjects()
```

#### Object Properties

```lua
obj.getGUID()                    -- "abc123"
obj.getName()                    -- TTS type: "Custom_Model", "Card", etc.
obj.name                         -- same as getName()
obj.getPosition()                -- {x=1.0, y=1.5, z=-3.0}
obj.getRotation()                -- {x=0, y=180, z=0}
obj.getScale()                   -- {x=1, y=1, z=1}
obj.setPosition({x, y, z})
obj.setPositionSmooth({x, y, z}) -- Animated movement
obj.setRotation({x, y, z})
obj.setRotationSmooth({x, y, z})

-- User-visible fields
obj.setName("New Name")          -- Nickname
obj.setDescription("text")
obj.setGMNotes("hidden data")
obj.getDescription()
obj.getGMNotes()

-- Tags
obj.getTags()                    -- {"Unit", "Seeker"}
obj.hasTag("Unit")               -- true/false
obj.addTag("NewTag")
obj.removeTag("OldTag")

-- State
obj.getLock()                     -- is it locked?
obj.setLock(true)
obj.resting                      -- is physics settled?
obj.held_by_color                -- player holding it (nil if not held)
obj.is_face_down                 -- for cards

-- Custom variables (per-object Lua state)
obj.setVar("health", 10)
obj.getVar("health")             -- 10

-- Call a function defined in the object's Lua script
obj.call("myFunction", {arg1 = "value"})

-- Get/set the full data representation
obj.getData()                    -- returns ObjectState table
obj.getJSON()                    -- returns JSON string
```

#### Deck and Card Operations

```lua
-- Draw from a deck
local card = deck.takeObject({
    position = {x, y, z},
    top = true,                   -- take from top
    smooth = true,                -- animate
    callback_function = function(obj)
        print("Drew: " .. obj.getName())
    end
})

-- Put card into deck
deck.putObject(card)

-- Shuffle
deck.shuffle()

-- Get count of cards in deck
deck.getQuantity()

-- Search deck contents (without removing)
local objects = deck.getObjects()
for _, entry in ipairs(objects) do
    print(entry.nickname, entry.guid)
end
```

#### Dice

```lua
die.randomize()                   -- Roll the die
die.getValue()                    -- Read face value (after settling)
-- Note: die.getValue() returns the face value immediately.
-- Use onObjectRandomize() callback or Wait.condition() to wait for it to settle.

-- Wait for die to stop moving, then read value
die.randomize()
Wait.condition(
    function() print("Rolled: " .. die.getValue()) end,
    function() return die.resting end
)
```

#### Spawning Objects

```lua
-- Spawn a built-in object
local obj = spawnObject({
    type = "Die_20",
    position = {0, 3, 0},
    rotation = {0, 0, 0},
    scale = {1, 1, 1},
    sound = true,
    callback_function = function(spawned)
        print("Spawned: " .. spawned.getGUID())
    end
})

-- Spawn from data (clone-like)
local data = someObject.getData()
data.Transform.posX = 5
spawnObjectData({
    data = data,
    callback_function = function(obj) end
})
```

#### UI Buttons (3D World Space)

```lua
-- Create a clickable button on an object
obj.createButton({
    click_function = "onButtonClick",  -- name of global/object function
    function_owner = self,             -- or Global
    label = "Roll",
    position = {0, 0.5, 0},           -- relative to object
    rotation = {0, 0, 0},
    width = 800,
    height = 400,
    font_size = 200,
    color = {1, 1, 1},
    font_color = {0, 0, 0},
    tooltip = "Click to roll"
})

-- Callback receives: object clicked, player color, alt_click boolean
function onButtonClick(obj, player_color, alt_click)
    print(player_color .. " clicked the button")
end

-- Remove all buttons
obj.clearButtons()
```

#### XML UI (Screen Space)

TTS supports screen-space XML UI for more complex interfaces:

```lua
-- Set global UI
UI.setXml([[
<Panel position="0 0 0" width="300" height="200">
  <Text>Round: 1</Text>
  <Button onClick="nextRound">Next Round</Button>
</Panel>
]])

-- Update a specific element
UI.setAttribute("roundText", "text", "Round: 3")
```

XML UI is stored in the `"XmlUI"` field of the save file (global or per-object).

#### Timers and Coroutines

```lua
-- Wait for a condition
Wait.condition(
    function() print("Done!") end,    -- execute when true
    function() return someCondition end -- condition to check
)

-- Wait for time
Wait.time(function() print("2 seconds later") end, 2)

-- Wait for frames
Wait.frames(function() print("10 frames later") end, 10)

-- Coroutines (for sequential async logic)
function startSequence()
    startLuaCoroutine(self, "myCoroutine")
end

function myCoroutine()
    -- Do step 1
    coroutine.yield(0)  -- yield, resume next frame
    -- Do step 2
    Wait.time(function() resumeAfterDelay = true end, 1)
    while not resumeAfterDelay do coroutine.yield(0) end
    -- Do step 3
    return 1  -- must return 1 to signal completion
end
```

#### JSON Utility

```lua
-- TTS provides a global JSON class
local str = JSON.encode({key = "value", num = 42})
local tbl = JSON.decode(str)

-- Used extensively in onSave/onLoad for state persistence
function onSave()
    return JSON.encode(gameState)
end

function onLoad(save_state)
    if save_state ~= "" then
        gameState = JSON.decode(save_state)
    end
end
```

#### Messaging

```lua
-- Print to all players' chat
printToAll("Hello everyone!", {1, 1, 1})  -- white text

-- Print to specific player
printToColor("Secret message", "Blue")

-- Print to host's console only (debug)
print("Debug: " .. tostring(someVar))

-- Broadcast message (larger text, center of screen)
broadcastToAll("Game Over!", {1, 0, 0})
broadcastToColor("Your turn!", "Red")
```

#### Distance and Measurement

```lua
-- No built-in distance function — calculate manually
function distance(pos1, pos2)
    local dx = pos1.x - pos2.x
    local dz = pos1.z - pos2.z
    return math.sqrt(dx*dx + dz*dz)
end

-- Physics raycast (for LoS checking)
local hits = Physics.cast({
    origin = {0, 3, 0},
    direction = {1, 0, 0},
    type = 1,         -- 1 = ray
    max_distance = 50
})
for _, hit in ipairs(hits) do
    print("Hit: " .. hit.hit_object.getName())
end
```

---

## 6. External Editor Protocol (TCP)

TTS exposes a TCP interface for external tools. This is the mechanism an external Python script would use to control TTS.

### Architecture

```
External Tool (Python)                 TTS
     │                                  │
     │── TCP connect to port 39999 ──►  │  (TTS listens)
     │   Send JSON messages             │
     │                                  │
     │◄── TCP connect to port 39998 ──  │  (Tool listens)
     │   Receive JSON messages          │
     │                                  │
```

- **Port 39999**: TTS listens. Send messages here.
- **Port 39998**: Your tool listens. TTS sends responses/events here.
- Connections are **short-lived** — TTS closes after each message.
- Ports only open when a game is loaded in TTS.

### Message Types: Tool → TTS (port 39999)

**Get Lua Scripts** (messageID 0):
```json
{"messageID": 0}
```
Response (sent to port 39998): all scripts in the game.

**Save & Play** (messageID 1):
```json
{
  "messageID": 1,
  "scriptStates": [
    {"name": "Global", "guid": "-1", "script": "...", "ui": "..."},
    {"name": "Some Object", "guid": "abc123", "script": "..."}
  ]
}
```
Uploads scripts and reloads the game (like pressing Save & Play in the editor).

**Execute Lua** (messageID 3):
```json
{
  "messageID": 3,
  "guid": "-1",
  "script": "return JSON.encode(getObjects())",
  "returnID": "42"
}
```
- `guid`: `-1` for Global, or an object's GUID to run in that object's context
- `script`: Lua code to execute
- `returnID`: optional ID to match the response
- **This is the primary mechanism for external control** — you can execute arbitrary Lua

**Custom Message** (messageID 4):
```json
{
  "messageID": 4,
  "customMessage": {"action": "botTurn", "data": "..."}
}
```
Received by Lua via `onExternalMessage(data)` callback.

### Message Types: TTS → Tool (port 39998)

| messageID | Content | When |
|-----------|---------|------|
| 0 | Object script opened in editor | User right-clicks → Scripting Editor |
| 1 | All scripts (scriptStates array) | Game loaded, or response to Get Scripts |
| 2 | `{"message": "..."}` | `print()` output |
| 3 | `{"error": "...", "guid": "...", "errorMessagePrefix": "..."}` | Lua error |
| 4 | `{"customMessage": {...}}` | `sendExternalMessage()` from Lua |
| 5 | `{"returnID": "42", "returnValue": ...}` | Return value from Execute Lua |
| 6 | Game saved notification | Auto-save or manual save |
| 7 | `{"guid": "..."}` | New object created |

### Python TCP Client Example

```python
import socket
import json
import threading
import time

class TTSConnection:
    """Simple TTS External Editor Protocol client."""
    
    TTS_LISTEN_PORT = 39999    # Send messages here
    EDITOR_LISTEN_PORT = 39998  # Receive messages here
    
    def __init__(self):
        self.responses = []
        self._listener = None
    
    def start_listener(self):
        """Start listening for TTS responses on port 39998."""
        self._listener = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        self._listener.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
        self._listener.bind(('localhost', self.EDITOR_LISTEN_PORT))
        self._listener.listen(5)
        
        def accept_loop():
            while True:
                try:
                    conn, _ = self._listener.accept()
                    data = conn.recv(1048576).decode('utf-8')
                    if data:
                        msg = json.loads(data)
                        self.responses.append(msg)
                    conn.close()
                except:
                    break
        
        thread = threading.Thread(target=accept_loop, daemon=True)
        thread.start()
    
    def send(self, message: dict):
        """Send a JSON message to TTS on port 39999."""
        sock = socket.socket(socket.AF_INET, socket.SOCK_STREAM)
        sock.connect(('localhost', self.TTS_LISTEN_PORT))
        sock.sendall(json.dumps(message).encode('utf-8'))
        sock.close()
    
    def execute_lua(self, script: str, guid: str = "-1", return_id: str = None):
        """Execute Lua code in TTS. guid=-1 for Global script."""
        msg = {"messageID": 3, "guid": guid, "script": script}
        if return_id:
            msg["returnID"] = return_id
        self.send(msg)
    
    def get_scripts(self):
        """Request all Lua scripts from TTS."""
        self.send({"messageID": 0})
    
    def save_and_play(self, script_states: list):
        """Upload scripts and reload (Save & Play)."""
        self.send({"messageID": 1, "scriptStates": script_states})


# Usage:
tts = TTSConnection()
tts.start_listener()

# Execute Lua and get return value
tts.execute_lua(
    'return JSON.encode({round=3, phase="action"})',
    return_id="get_state"
)
time.sleep(0.5)  # Wait for response
for r in tts.responses:
    if r.get("messageID") == 5:  # Return message
        print("State:", r["returnValue"])
```

### Important Caveats

1. **Connections close after each message.** You must reconnect for each send.
2. **Responses come on a DIFFERENT port** (39998) than where you sent (39999). You need a listener.
3. **Race conditions**: If Lua code does `print()` AND returns a value, both messages arrive on separate connections. The order is not guaranteed.
4. **Port must be available**: TTS only opens port 39999 when a game is loaded. If another tool (Atom, VS Code plugin) is using port 39998, your listener will fail.
5. **Script execution context**: `guid="-1"` runs in Global context. Using an object's GUID runs in that object's script context (with `self` available). The object must have a non-empty script for this to work.

---

## 7. How Board Game Mods Are Typically Built

### Common Patterns

**Minimal mods** (most common):
- 3D models + card images imported as Custom objects
- Little or no Lua scripting
- Players do everything manually
- Setup may be partially automated (deck shuffle, initial placement)

**Scripted mods** (what we're likely dealing with):
- Global Lua script manages game flow
- State stored in Lua tables, serialized via `onSave()`/`onLoad()`
- Buttons on objects or XML UI for player interaction
- Scripting zones define areas (deployment, play zones, hands)
- Dice rolls captured and resolved automatically
- Card data may be in Lua tables, in `Description`/`GMNotes` fields, or only on card images

**Fully automated mods** (rare):
- Complete rules enforcement
- Turn management
- AI opponents
- These are unusual due to the engineering effort required

### Where Card Data Lives (Patterns to Look For)

1. **In the Global Lua script** as a lookup table:
```lua
CARD_DATA = {
    ["Tarok Beast"] = {cost=2, acc=2, pow="3/1", rng=0, spd=5, def=10, hp=8},
    ["Sigrith"] = {cost=12, acc=4, pow="4/2", rng=0, spd=6, def=12, hp=15},
}
```

2. **In the `Description` field** of each card object:
```
"Description": "Cost: 2 | ACC: 2 | POW: 3/1 | RNG: 0 | SPD: 5 | DEF: 10 | HP: 8"
```

3. **In `GMNotes`** as structured data (JSON, CSV, or key=value):
```
"GMNotes": "{\"cost\":2,\"accuracy\":2,\"power_hit\":3,\"power_graze\":1}"
```

4. **Only on the card image** — no machine-readable data. This is the worst case. You'd need to manually create a data file.

5. **In `LuaScriptState`** — serialized JSON blob that the Global script restores on load:
```
"LuaScriptState": "{\"cards\":{\"abc123\":{\"cost\":2,...}},\"round\":1,...}"
```

### Common Mod Architecture

```
Global Script
├── onLoad()          — Setup: find objects, restore state, create UI
├── onSave()          — Serialize game state to JSON string
├── Game state tables — Round, phase, player data, unit registries
├── Phase functions   — refreshPhase(), deployPhase(), actionPhase(), endPhase()
├── Action handlers   — onMoveClick(), onAttackClick(), onDiceRolled()
├── UI management     — Update displays, show/hide buttons
└── Utility functions — Distance calc, LoS check, damage resolution

Object Scripts (optional, per-unit or per-card)
├── Stat tracking     — Health, buffs, equipped items
├── Button callbacks  — Unit-specific actions
└── Visual feedback   — Highlight, status indicators
```

---

## 8. Modifying Workshop Mods

### The Problem

You **cannot directly edit** a Workshop mod's scripts from within TTS. You must:

1. Load the Workshop mod in TTS
2. Save it locally (Games → Save Game) — creates a file in `Saves/`
3. Now you can edit the local save's scripts:
   - **In-game editor**: Host menu → Modding → Scripting
   - **External editor**: Use Atom/VS Code with TTS plugin (connects via TCP)
   - **File editing**: Directly edit the JSON save file (modify `LuaScript` field)

### Injecting Scripts via JSON

You can modify a saved game's JSON directly:

```python
import json

with open("TS_Save_0.json", "r", encoding="utf-8") as f:
    save = json.load(f)

# Modify the global script
save["LuaScript"] = open("my_global_script.lua").read()

# Or add script to a specific object
for obj in save["ObjectStates"]:
    if obj.get("Nickname") == "Game Controller":
        obj["LuaScript"] = open("controller_script.lua").read()

with open("TS_Save_0.json", "w", encoding="utf-8") as f:
    json.dump(save, f)
```

Then load the modified save in TTS.

### Injecting Scripts via TCP (Runtime)

While TTS is running with a game loaded, send a Save & Play message:

```python
tts.save_and_play([
    {
        "name": "Global",
        "guid": "-1",
        "script": open("my_script.lua").read()
    }
])
```

This replaces the Global script and reloads the game. Existing object scripts are preserved unless you include them in the message.

---

## 9. Useful Patterns for Bot Development

### Reading Full Game State from External Python

```lua
-- Lua snippet to execute via TCP, returns serialized game state
function getFullState()
    local state = {}
    state.objects = {}
    for _, obj in ipairs(getObjects()) do
        table.insert(state.objects, {
            guid = obj.getGUID(),
            name = obj.getName(),
            nickname = obj.nick_name or "",
            position = obj.getPosition(),
            rotation = obj.getRotation(),
            tags = obj.getTags(),
            description = obj.getDescription(),
            gm_notes = obj.getGMNotes(),
            locked = obj.getLock(),
            resting = obj.resting
        })
    end
    return JSON.encode(state)
end
return getFullState()
```

### Moving a Model Programmatically

```lua
-- Smooth animated movement
local unit = getObjectFromGUID("abc123")
unit.setPositionSmooth({x = 5, y = 1.5, z = -3}, false, true)
-- Args: position, collide (bool), fast (bool)
```

### Creating In-Game Buttons for Bot Control

```lua
-- Create a "Bot Turn" button on a control object
controlObj.createButton({
    click_function = "onBotTurn",
    function_owner = Global,
    label = "Bot\nTurn",
    position = {0, 0.3, 0},
    width = 600,
    height = 400,
    font_size = 150,
    color = {0.2, 0.2, 0.2},
    font_color = {1, 1, 1}
})

function onBotTurn(obj, player_color, alt_click)
    -- Trigger bot logic here, or send external message
    sendExternalMessage({action = "bot_turn"})
end
```

### Rolling Dice and Reading Results

```lua
local die = getObjectFromGUID("die_guid")
die.randomize()
Wait.condition(
    function()
        local value = die.getValue()
        print("Rolled: " .. value)
        -- Continue with combat resolution
    end,
    function() return die.resting end,
    5  -- timeout in seconds
)
```

---

## 10. Key Gotchas

1. **Objects in bags/decks don't exist.** A card inside a deck is NOT a scene object — you can't `getObjectFromGUID()` it. It only exists as data in `ContainedObjects`. It becomes a real object when drawn/taken out.

2. **Physics takes time.** After moving an object, it takes frames to settle. Use `Wait.condition(fn, || obj.resting)` before reading positions.

3. **GUID persistence.** GUIDs survive save/load but can change if objects are destroyed and re-created. Don't hardcode GUIDs across sessions without verification.

4. **Script reload = state loss.** When you Save & Play (upload new scripts), `onLoad()` is called fresh. Any runtime state not serialized in `onSave()` is lost.

5. **Lua string escaping in JSON.** When the Lua script is stored in JSON, all quotes and newlines are escaped: `\"` and `\n`. When editing the JSON directly, be careful with escaping.

6. **Face-down cards.** `HideWhenFaceDown = true` means `Description` and `Nickname` are hidden from players when `rotZ ≈ 180`. This doesn't affect scripting access.

7. **Custom models vs. cards.** In miniature-game mods, units are often `Custom_Model` (3D model on table) with a separate `Card`/`Custom_Tile` (stat card) near the player. These two objects represent the same unit but are physically separate. The mod's script usually tracks the association.

8. **No built-in turn system enforcement.** TTS has a `Turns` system (`Turns.enable`, `Turns.order`) but it only highlights whose turn it is — it doesn't prevent other players from acting. Enforcement requires scripting.
