# UI Bridge Design — Physical-Logical Synchronization

Architecture for keeping physical TTS objects and the engine's logical `State` in sync.

---

## A. Core Principle

`State` is the source of truth for all game data. Physical TTS objects are the rendering layer.

**Direction of authority**:
- **Engine → Physical** (primary): The engine decides what happens; Bridge creates/moves/removes physical objects to match.
- **Physical → Engine** (input): Player interactions with physical objects (dragging cards, clicking models) are detected and translated into engine calls.

Bridge operations are **atomic**: a single Bridge call updates both State and physical objects together. No intermediate state where one is updated but not the other.

---

## B. Bridge Module API

```lua
Bridge = {}
```

### Card Operations

#### `Bridge.draw_card(player_key) → card_name`

Draw the top card from a player's deck and place it in their hand zone.

| Layer | Action |
|-------|--------|
| Logical | `table.remove(State.players[pk].deck, 1)` → `table.insert(State.players[pk].hand, card_name)` |
| Physical | `deck_obj.takeObject({position = hand_zone_position, flip = true})` |

**Deck object discovery**: Find the physical Deck object by position (Red at z < -5, Blue at z > 5) — same logic as `Setup.populate_decks_from_table()` (`setup.lua:562`). Cache the reference after first lookup.

**Edge case**: When the physical deck has 1 card left, `takeObject()` returns the last Card (not a Deck). Track the deck type transition.

**Empty deck**: If `#State.players[pk].deck == 0`, trigger `State.players[pk].deck_empty_loss = true` and call `Endgame.check_immediate_loss()` — same as `Phases._draw_card()` (`phases.lua:159`).

#### `Bridge.draw_cards(player_key, count)`

Draw multiple cards. Calls `Bridge.draw_card()` in a loop with `Wait.frames()` spacing (1-2 frames between draws) to avoid TTS object collisions.

#### `Bridge.return_hand_to_deck(player_key)`

Return all cards from the player's hand zone to their deck.

| Layer | Action |
|-------|--------|
| Logical | Move all entries from `State.players[pk].hand` back to `State.players[pk].deck` |
| Physical | `Player[color].getHandObjects()` → for each card, `deck_obj.putObject(card)` |

**Timing**: Physical `putObject()` is async. Use `Wait.frames()` to ensure objects are returned before shuffling.

#### `Bridge.shuffle_deck(player_key)`

Shuffle the player's deck.

| Layer | Action |
|-------|--------|
| Logical | Fisher-Yates shuffle on `State.players[pk].deck` (same as `Phases._shuffle_deck()`) |
| Physical | `deck_obj.shuffle()` |

**Desync accepted**: Both logical and physical decks are independently randomized. Card order between the two may diverge, which is fine — `draw_card` pops from logical deck and takes from physical deck, maintaining 1:1 card correspondence by name.

#### `Bridge.play_card_to_zone(player_key, card_name, zone_type)`

Move a card from hand to a destination zone (discard, banish, deployed).

| Layer | Action |
|-------|--------|
| Logical | Remove from `State.players[pk].hand`, insert to target array |
| Physical | Find card in `Player[color].getHandObjects()` by name match → move to zone position |

**zone_type values**: `"discard"`, `"banish"`, `"deployed"`, `"seeker_zone"`

### Unit Operations

#### `Bridge.deploy_unit(player_key, card_name, position) → unit_id`

Deploy a unit card from hand: create standee and State entry.

| Layer | Action |
|-------|--------|
| Logical | Create `State.units[unit_id]` with card stats from `CARD_DB`, position, owner. Remove card from hand. |
| Physical | Move card from hand to deployed-cards area. Clone standee from `Config.GUIDS.miniature_pool` → position on battlefield. |

**Standee lookup**: The model pool bag (`Config.GUIDS.miniature_pool = "9cd3b2"`) contains model clones. Alternatively, if models were already unpacked by `Setup.unpack_deck_box()`, find the matching model in the player's model grid by name and move it to the battlefield position.

**unit_id generation**: `player_key .. ":" .. card_name .. ":" .. sequential_counter` — ensures uniqueness for duplicate units.

#### `Bridge.defeat_unit(unit_id, killer_id)`

Remove a defeated unit from the battlefield.

| Layer | Action |
|-------|--------|
| Logical | `Combat.process_defeat(unit_id, killer_id)` — handles mastery, attachments, husk spawning, discard. Already fully implemented. |
| Physical | Remove standee from battlefield (move off-table or destroy). Move unit card from deployed area to discard pile. Handle attachment card transfers. Spawn husk token if relic carrier. |

### Detection Operations

#### `Bridge.detect_zone_card(zone_guid, card_obj) → card_name, player_key`

When a card enters a scripting zone, identify it and match to a player's hand.

| Step | Action |
|------|--------|
| 1 | Read `card_obj.getName()` or `card_obj.getNickname()` |
| 2 | Normalize: trim whitespace, case-insensitive compare against `CARD_DB` keys |
| 3 | Search `State.players.player1.hand` and `.player2.hand` for first match |
| 4 | Return `card_name, player_key` or `nil` if not found |

**Duplicate handling**: If a player has two copies of the same card in hand and one physical copy enters the zone, match the first occurrence in the logical array. The second copy remains in hand.

#### `Bridge.find_unit_by_guid(guid) → unit_id`

Look up a unit_id from a physical object's GUID.

```lua
for uid, unit in pairs(State.units) do
    if unit.guid == guid then return uid end
end
return nil
```

#### `Bridge.find_unit_by_click(obj) → unit_id`

When a player clicks a model, resolve it to a unit_id. Wrapper around `find_unit_by_guid(obj.getGUID())`.

---

## C. Card Identity Matching

Physical cards are matched to logical card names via TTS object metadata.

### Primary Match: `getName()` / `getNickname()`

Cards imported via the deck importer have their name set to the card name from the deckbuilder. `obj.getName()` returns the card's Name field; `obj.getNickname()` returns the Nickname field (shown on hover).

The deck importer (`deck_spawner_script.lua`) sets card names from the carde.io deck code. These names should match `CARD_DB` keys exactly.

⚠️ **Measured S45: the mod's OWN cards carry empty Nicknames, so this is the fallback, not the primary match.** Every relic card in the Workshop mod answers `""` to `getName()` (in practice so does every card in the mod's own decks); the identity lives in `getData().CardID`, mapped to a `CARD_DB` key by `Config.map_card_id(CardID, CustomDeck)`. The engine's two resolvers are therefore **CardID-first** — `_resolve_card_obj_name(card_obj)` for a live object and `_deck_row_name(card_info)` for one `ContainedObjects` row, both file-local in `bridge.lua` — and each falls back to `getName()` / `getNickname()` afterwards, which is what a Deck-Importer card needs. `Bridge.discover_relic_display` matched by `getName()` alone until S45 and so found zero cards in every game since it shipped: audit row `CA-57` in `stage2_completeness_audit.md`.

### Normalization

```lua
local function normalize_card_name(raw)
    -- Trim whitespace
    local name = raw:match("^%s*(.-)%s*$")
    -- CARD_DB keys use exact case from card_database.json
    return name
end
```

If direct match fails, try case-insensitive lookup:
```lua
for db_name, _ in pairs(CARD_DB) do
    if db_name:lower() == name:lower() then
        return db_name
    end
end
```

### Cards from Deck Boxes vs Deck Importer

Seeker deck boxes (`Setup.unpack_deck_box()`) extract cards with their original TTS names. Deck importer cards come from the carde.io API. Both should produce names matching `CARD_DB` keys, but edge cases may exist with punctuation or special characters (e.g., `In'Gor, the Spiritbound` vs `In'Gor the Spiritbound`).

**Strategy**: Log mismatches during `Bridge.detect_zone_card()` with `printToAll("[Bridge] Unrecognized card: ...")` so they can be fixed in `CARD_DB` or via a normalization map.

---

## D. Deck Synchronization

### Existing Foundation

`Setup.populate_decks_from_table()` (`setup.lua:562-584`) already reads physical deck contents into `State.players.*.deck`:

```lua
local cards = obj.getObjects()
for _, card_info in ipairs(cards) do
    table.insert(State.players[player_key].deck, card_info.nickname)
end
```

This runs once before `Phases.start_game()`. After this point, Bridge maintains sync.

### Draw Sync Pattern

```
Logical:  State.players.p1.deck = ["CardA", "CardB", "CardC", ...]
Physical: Deck object with 3 cards (CardA on top)

Bridge.draw_card("player1"):
  Logical:  remove deck[1] = "CardA" → insert into hand
  Physical: deck_obj.takeObject() → card goes to hand zone

Result:
  Logical deck:  ["CardB", "CardC", ...]
  Physical deck: 2 cards (CardB on top)
  Logical hand:  [..., "CardA"]
  Physical hand: [..., CardA object]
```

### Shuffle Desync

After `Bridge.shuffle_deck()`, logical and physical deck orders will differ (both independently random). This is acceptable because:
1. `draw_card` always takes from the TOP of the physical deck AND removes index 1 from logical deck
2. The card drawn physically may not match the card removed logically by name
3. This is fine for gameplay — both are random draws from the same card pool
4. If exact sync is needed (e.g., for the deck search in `Echo of Sarstan`), Bridge can re-read the physical deck via `deck_obj.getObjects()` to resync

### Mulligan Return Pattern

```
Bridge.return_hand_to_deck("player1"):
  1. Read hand zone: Player["Red"].getHandObjects() → [obj1, obj2, ...]
  2. For each: deck_obj.putObject(obj)
  3. Wait.frames(fn, 3):
       Clear State.players.p1.hand = {}
       Merge names back to State.players.p1.deck
  4. Bridge.shuffle_deck("player1")
```

---

## E. Hand Zone Integration

### Zone Configuration

```lua
Config.GUIDS.red_hand_zone = "73058e"
Config.GUIDS.blue_hand_zone = "0c1644"
```

TTS hand zones automatically:
- Fan cards out for the owning player
- Hide card faces from other players
- Support drag-and-drop (player can drag cards out)

### Reading Hand Contents

```lua
local hand_objects = Player["Red"].getHandObjects()
for _, obj in ipairs(hand_objects) do
    local name = obj.getName()
    -- match to State.players.player1.hand
end
```

### Bidding Interaction

For bidding (setup bid, initiative bid), the player drags a card OUT of their hand zone and drops it on the bidding scripting zone. The detection flow:

```
onObjectEnterZone(zone, obj)
  → if zone.getGUID() == Config.GUIDS.bid_zone_p1 then
       Bridge.detect_zone_card(zone_guid, obj)
       → card_name, player_key
       → UI_Decision.resolve(card_name)
```

The `onObjectLeaveZone` callback (if card is dragged back) can cancel/reset.

### Card Ownership Validation

When a card enters a zone, verify it belongs to the expected player:
```lua
local card_name, player_key = Bridge.detect_zone_card(zone_guid, obj)
if player_key ~= expected_player then
    -- Wrong player's card — return it to their hand
    return
end
```

---

## F. Hot-Seat Considerations

### Handoff Flow

The handoff overlay (`decisionHandoff` in `ui.lua:313-332`) blocks the screen with "Pass device to Player 2" / "Don't peek at the other player's hand!" and an "I'm Ready" button.

**When it triggers**:
- Before P2's setup bid (already implemented in `UI_Decision._show_setup_bid()`)
- Before P2's mulligan (new — add handoff before P2 mulligan round)
- Before P2's initiative bid (new — add handoff before P2 response)

### Camera Rotation

`onPassToPlayer()` (`ui.lua:628-653`) rotates the camera:
```lua
local yaw = State.active_player == "player1"
    and Config.CAMERA.yaw_player1   -- 0
    or  Config.CAMERA.yaw_player2   -- 180
Player[color].lookAt({position={0,0,0}, pitch=55, yaw=yaw, distance=55})
```

This should also fire during Bridge-managed handoffs (mulligan transition, bid transition).

### Hand Zone Visibility

TTS hand zones inherently hide cards from non-owning players. In hot-seat mode:
- When it's Player 1's turn, they're seated as "Red" — they see their hand zone cards
- On handoff, camera rotates 180° — Player 2 now sees their Blue hand zone
- Neither player can see the other's cards as long as they don't peek before the handoff completes

**Important**: Both players' physical hand objects exist simultaneously. The hand zones handle visibility. No need to hide/show cards programmatically.

### Active Player Tracking

The Bridge needs to know whose turn it is for input validation:
- `State.active_player` — whose turn in the current phase
- `State.pending_decision.player_key` — who needs to make the current decision
- `State.current_activation.unit_id → unit.owner` — who is activating during action phase

All zone drop events and model click events should validate against the expected player before processing.

---

## G. Event Wiring

### TTS Callbacks Used by Bridge

| Callback | Purpose | Implementation |
|----------|---------|----------------|
| `onObjectEnterZone(zone, obj)` | Detect card entering bidding zone | Check zone GUID, call `Bridge.detect_zone_card()` |
| `onObjectPickUp(color, obj)` | Track card being dragged from hand | Optional — for cancel/undo of card plays |
| `onObjectDrop(color, obj)` | Card dropped on table (not in zone) | Return to hand if invalid drop location |
| `onObjectClick(obj, color, alt_click)` | **Not used** — too easy to trigger accidentally | Use model HUD buttons instead |

### Per-Model HUD Integration

Per-model scripts (~500 lines each) already have HUD buttons. The engine communicates with them via `obj.call()`:

```lua
-- Existing interface (don't change model scripts)
obj.call("ModifyHealth", {amount = -N})
obj.call("SetActivated", {activated = true})
```

For action phase interaction, the model scripts could call back to Global:
```lua
-- In model script (hypothetical, not yet implemented)
function onActivateClicked()
    Global.call("onModelActivate", {guid = self.getGUID()})
end
```

But modifying per-model scripts is out of scope (constraint from CLAUDE.md). Instead, use `createButton()` on model objects from Global:
```lua
obj.createButton({
    click_function = "onUnitClicked",
    function_owner = Global,
    label = "▶",
    position = {0, 2, 0},  -- above model
    width = 100, height = 100,
})
```

### Events Fired by Bridge

Bridge operations fire existing engine events — no new event types needed:

| Bridge Operation | Events Fired |
|-----------------|-------------|
| `Bridge.draw_card()` | (none — draw is internal) |
| `Bridge.play_card_to_zone()` | `on_card_discarded` / `on_card_banished` (if applicable) |
| `Bridge.deploy_unit()` | `on_unit_deployed` (via existing deploy code) |
| `Bridge.defeat_unit()` | `on_unit_defeated` (via `Combat.process_defeat()`) |
| `Bridge.detect_zone_card()` | (none — detection is input, not state change) |

---

## H. Error Recovery

### Physical-Logical Desync

If physical objects get out of sync with State (player manually moves cards, TTS glitch):

1. **Detection**: Bridge operations check that physical objects exist where expected. Log mismatches.
2. **Soft recovery**: `Bridge.resync_hand(player_key)` — re-read `Player[color].getHandObjects()` and rebuild `State.players[pk].hand` from physical state.
3. **Full resync**: `Bridge.resync_all()` — re-read all zones and rebuild all card arrays. Expensive but corrective.

### Missing Physical Objects

If a physical card or model is accidentally deleted:
- Bridge logs a warning: `"[Bridge] Physical object missing for card: X"`
- Logical state remains valid — game continues
- Player can use the deck importer or undo to recover

### Race Conditions

TTS object operations are async. Bridge uses `Wait.frames()` (typically 2-5 frames) between dependent operations:
- Draw card → wait → read hand zone
- Return cards to deck → wait → shuffle
- Deploy unit → wait → create button on model
