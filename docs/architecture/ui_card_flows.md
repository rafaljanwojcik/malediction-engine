# Card Play Flows — Per-Card-Type Interactions

Detailed UI flow for each of the 8 card types in Malediction.

---

## Overview

212 unique cards across 8 types (184 base + 28 v14.2.2 Reinforcement Pack cards, S34 — the
12 pack spells were gated `unimplemented` until S78, when all twelve were built — G44).
Each type has a distinct play flow: when it can be played, what validation occurs, where the
physical card goes, and what events fire.

| Type | Count | Play Timing | Physical Destination |
|------|-------|-------------|---------------------|
| Unit | 66 | Deploy phase | Deployed cards area → standee on battlefield |
| Seeker | 10 | Game start | Seeker area (face-up) → standee on battlefield |
| Legacy | 10 | Game start | Seeker area (face-up, passive) |
| Channel | 60 | Action phase (during activation, 1/activation) | Hand → discard |
| Swift | 27 | Action phase (proactive or reactive) | Hand → discard |
| Attachment | 20 | Deploy phase (items) | Hand → deployed cards (attached to unit) |
| Relic | 15 | End phase (claim from display/deck) | Relic display → deployed cards (attached to unit) |
| Terrain | 4 | Game start | Placed on battlefield (face-up tile) |

---

## 1. Unit Cards

**When**: Deploy phase. Player deploys units from hand onto the battlefield.

### Trigger
Player selects a unit card from their hand zone and indicates a deployment position.

### Validation
1. **Phase check**: `State.current_phase == "deploy"`
2. **Echo cost**: `CARD_DB[card_name].echo_cost` ≤ `State.players[pk].echo`
3. **Deployment zone**: Target position within player's deployment zone (corner defined by `Config.DEPLOYMENT_CORNERS` and `Config.DEPLOYMENT_ZONE_RADIUS = 6`)
4. **Reinforcement**: Position within `Config.REINFORCEMENT_RANGE = 1` of an existing allied unit (except first deployment)

### Physical Actions
1. Card moves from hand zone to deployed-cards area (face-up near player side)
2. Standee model placed at chosen position on battlefield
3. HUD text: echo counter updates

### Logical Actions
```lua
Actions.deduct_echo(player_key, CARD_DB[card_name].echo_cost)
-- Create State.units entry:
State.units[unit_id] = {
    guid = standee.getGUID(),
    card_name = card_name,
    owner = player_key,
    position = pos,
    health = CARD_DB[card_name].stats.hp,
    max_health = CARD_DB[card_name].stats.hp,
    stats = CARD_DB[card_name].stats,
    skills = CARD_DB[card_name].skills,
    exhausted = false,
    deployed_this_round = true,
    attachments = {},
    conditions = {},
}
-- Remove from hand:
-- table.remove(State.players[pk].hand, index)
```

### Events Fired
- `Events.fire("on_unit_deployed", {unit_id, card_name, owner, position})`
- `Events.fire("on_echo_spent", {player_key, amount})` (via `Actions.deduct_echo()`)

### Destination
- **Physical card**: Deployed cards area (face-up, near player's side)
- **Standee**: Battlefield at chosen position
- **State**: `State.units[unit_id]`, card removed from `State.players[pk].hand`

---

## 2. Seeker Cards

**When**: Game start. One seeker per player, selected during the seeker selection phase.

### Trigger
Player selects a seeker on the seeker panel, then a deck on the Decks screen (2026-12-27); the Decks confirm (`Setup.confirm_decks`; on the old path `Setup.confirm_seeker_selection()`) unpacks the deck box, and the seeker card is placed face-up.

### Validation
1. **Selection**: Player must select one seeker (a custom deck is imported on the Decks screen; its Seeker replaces the one picked)
2. **Uniqueness**: Both players may select the same seeker (each gets their own copy)

### Physical Actions
1. Seeker card extracted from deck box → placed at seeker position (`{23, 0.96, -13}` for Red, `{-23, 0.96, 13}` for Blue)
2. Seeker model extracted → placed in model grid (moved to battlefield on deploy)

### Logical Actions
The seeker card enters `State.players[pk].seeker_zone` once the game starts. The seeker's unit entry in `State.units` is created when deployed (seekers deploy like units but are always the first deployment).

### Events Fired
- `Events.fire("on_unit_deployed", ...)` when seeker standee is placed on battlefield

### Destination
- **Physical card**: Seeker area (face-up, visible reference)
- **Standee**: Deployed to battlefield during deploy phase
- **State**: `State.players[pk].seeker_zone`, then `State.units[seeker_id]` on deploy

---

## 3. Legacy Cards

**When**: Game start. Passive effect active for the entire game.

### Trigger
Legacy card is extracted from the seeker's deck box during `Setup.unpack_deck_box()` (`setup.lua:591`). Placed face-up next to the seeker card.

### Validation
None — legacy is automatically applied based on seeker selection.

### Physical Actions
1. Legacy card extracted from deck box → placed at legacy position (`{20, 0.96, -13}` for Red, `{-20, 0.96, 13}` for Blue)
2. No standee — legacy is a passive global effect

### Logical Actions
```lua
EffectRegistry.register_legacy(player_key, legacy_name)
-- Routes to legacy-specific handlers:
--   Undying Will → _register_undying_will(): Fallen allies gain Persist 1
--   Fevered Surge → _register_fevered_surge(): non-Seeker allies gain Spell Strike 1
--   Brutal Charge → _register_brutal_charge(): +2 POW on charge, Knockback 5
--   Others → Legacies.register() in effects/legacies.lua
```
See `EffectRegistry.register_legacy()` at `effects/registry.lua:636`.

### Events Fired
- Legacy registration fires `Events.on()` subscriptions (not events themselves)
- Those subscriptions fire later when their conditions are met (e.g., `on_unit_deployed` for Undying Will)

### Destination
- **Physical card**: Seeker area (face-up, permanent reference)
- **State**: `State._legacy_effects[pk]`, event handlers registered

---

## 4. Channel Spells

**When**: Action phase, during a unit's activation. Costs 0 AP but limited to 1 channel per activation.

### Trigger
Player selects a channel spell card from their hand zone while a unit activation is in progress.

### Validation
1. **Phase check**: `State.current_phase == "action"`
2. **Activation active**: `State.current_activation ~= nil`
3. **Channel limit**: `State.current_activation.channel_played == false`
4. **Echo cost**: `Spells.get_echo_cost(pk, card_name)` ≤ `State.players[pk].echo`
5. **Can play**: `Spells.can_play_spell(pk, card_name)` (`effects/spells.lua`)
6. **Spell Focus**: If unit has Spell Focus, `channels_played_from_hand` limit checked

### Physical Actions
1. Card lifted from hand zone
2. Target selection (varies by spell — see target types below)
3. Visual effects (TTS doesn't have particle effects, but `printToAll` announces)
4. Card moves to discard pile

### Logical Actions
```lua
Spells.play_spell(player_key, card_name, targets)
-- Inside play_spell:
--   1. Deduct echo: Actions.deduct_echo(pk, cost)
--   2. Set flags: activation.channel_played = true, activation.spell_played = true
--   3. Fire: Events.fire("on_spell_played", {pk, card_name, "channel", targets})
--   4. Counter-spell window: SpellsSwift.check_timing_window("spell_play", context)
--   5. Resolve effect via spell definition resolver
--   6. Fire: Events.fire("on_spell_resolved", {pk, card_name, ...})
--   7. Move card: hand → discard
--   8. Fire: Events.fire("on_card_discarded", {pk, card_name, source="spell_played"})
```
See `Spells.play_spell` as wrapped by `SpellsSwift._register_resolvers()` at `effects/spells_swift.lua:941`.

### Target Types (Channel)
- **Single enemy unit**: Click enemy standee (e.g., damage spells)
- **Single ally unit**: Click own standee (e.g., buff spells)
- **Area/zone**: Click position on battlefield (e.g., AoE)
- **No target**: Automatic (e.g., self-buff)
- **Multiple targets**: Sequential selection (e.g., "choose up to 3 units")

### Events Fired
- `on_spell_played` (before resolution)
- `on_spell_resolved` (after resolution)
- `on_card_discarded` (card to discard pile)
- `on_echo_spent` (via echo deduction)
- Spell-specific events (e.g., `on_damage_dealt` for damage spells)

### Destination
- **Physical card**: Hand zone → discard pile
- **State**: `State.players[pk].hand` → `State.players[pk].discard`

---

## 5. Swift Spells

Swift spells come in two flavors: proactive (played during own activation) and reactive (played in response to opponent's action).

### 5a. Proactive Swifts

**When**: Action phase, during any activation — the active player's own, or (S79, R-28) the opponent's. No channel limit (can play multiple swifts). Costs echo.

### Trigger
The active player selects a swift spell card from their hand while their activation is in progress.

**The opponent's quiet-point window (S79, contract G45).** Before each of the active player's action menus
(`Phases._prompt_action`), the NON-active seat is offered `proactive_swift_window`: the HUD prompt (that seat's
badge, "SWIFT SPELL — during <unit>'s activation, you may cast a swift spell (N available)", a Pass button) and the
SWIFT SPELL card panel listing its castable proactive swifts — plus Consume Carcass / Ravenous Swarm while their
Quicken holds for it. Clicking a card (or dropping it on the table) walks its targets at that seat and casts it
through `Spells.play_spell`; the same seat is then asked again, and a Pass raises the active player's menu. A Pass
holds until the game state changes. Not offered to a bot, with that seat's swift prompts off, in a sub-activation,
inside a reaction window, or after the game ends. While it is up, a dragged standee snaps back and the active
seat's own card drop is homed ("Wait — the opponent may cast a swift first.").

**Enforce Balance's discard (S79, EB-a).** The OPPONENT picks each card it discards, one prompt per card
(`enforce_balance_discard`, a card-pick panel of its hand; btn1 Auto takes the first sorted name). The physical card
moves to its discard. "Your hand" excludes the Enforce Balance being cast.

### Validation
Same as channel spells except no `channel_played` check. `Spells.can_play_spell()` handles the swift-specific validation.

### Physical/Logical Actions
Same flow as channel spells. The card goes hand → discard. Swift resolvers are in `_swift_resolvers` table in `effects/spells_swift.lua`.

### 5b. Reactive Swifts

**When**: During an opponent's action, at specific timing windows. The game pauses to ask the responding player if they want to play a reactive swift.

### Trigger
A timing window opens (e.g., "spell_play", "attack_declared", "damage_about_to_be_dealt"). `SpellsSwift.check_timing_window()` (`spells_swift.lua:784`) scans the responding player's hand for playable reactive swifts.

### Timing Windows

| Window | When it fires | Responding player | Example swifts |
|--------|--------------|-------------------|----------------|
| `spell_play` | After any spell is played | Opponent of caster | Counter Spell, Reversion |
| `attack_declared` | When attack is declared | Target unit's owner | Shifting Winds (redirect) |
| `after_attack_roll` | After die roll | Target unit's owner | Brewing Fate (±3 ACC), Fortune's Favor |
| `hit_scored` | When hit connects | Target unit's owner | Disembody (convert hit→graze + free move) |
| `damage_about_to_be_dealt` | Before damage applied | Target unit's owner | Ward, Shield (prevent damage) |
| `ally_lethal_damage` | When ally would die | Same player | Price of Devotion (sacrifice to save) |
| `enemy_activation_start` | When enemy activates | Opponent | Curse of Lethargy (-1 AP), Dreadheart's Presence (no attacks) |
| `action_resolved` | After an enemy's PAID 1-AP attack, move or 1-AP skill (S57: three emitters, honest `ap_cost`) | Opponent | Arcane Mirroring (the ally mirrors the kind of action: a granted attack at the caster's pick, a granted move, or a LENT ability — `docs/architecture/engine_contracts.md` G25) |
| `first_activator_declared` | First activation of round | Non-initiative player, then (S78, any-seat pass) the initiative player | Seize the Initiative; Landshift (either seat) |
| `enemy_defeated` | When enemy unit dies | Opponent of dead unit's owner | Back for More (deploy from discard) — ✅ **live since S32** |

⚠️ **This table is the INTENT, not the status.** A window only reaches a seat if its emitter
passes a continuation: `check_timing_window`'s §52 guard short-circuits any bare two-argument
call, so those windows resolve in specs (which install an auto-resolver) and **nowhere else**.
As of S32 exactly three are live — `damage_about_to_be_dealt`, `spell_play` and
`enemy_defeated`. The other eight are bare and are S33's work; the per-window register is in
[answer_protocol.md](answer_protocol.md) §5.

### UI Flow for Reactive Swifts
```
1. Timing window fires
2. SpellsSwift.check_timing_window() finds playable swifts in responder's hand
3. State.set_pending_decision({type="swift_reaction", ...})
4. Bridge presents: HUD prompt listing available swifts + "Pass" button
5. Player either:
   a. Selects a swift → targets selected → swift resolves inline
   b. Clicks "Pass" → window closes, action continues
6. After resolution, same window re-checks (player may have more swifts)
```

### Events Fired
Same as proactive swifts, plus `reactive = true` flag in event data.

### Destination
- **Physical card**: Hand zone → discard pile
- **State**: `State.players[pk].hand` → `State.players[pk].discard`

---

## 6. Attachment Cards (Items)

**When**: Deploy phase. Items are equipped to units during deployment.

### Trigger
Player selects an attachment card from their hand and targets an allied unit on the battlefield.

### Validation
1. **Phase check**: Deploy phase (items can also be equipped during specific game effects)
2. **Echo cost**: `CARD_DB[card_name].echo_cost` ≤ `State.players[pk].echo`
3. **Target validation**: Target unit exists, owned by player, not Clumsy
4. **Slot check**: Unit has open item slot (1 by default, 2 with Man-at-Arms). `EffectRegistry.equip_attachment()` (`effects/registry.lua:220`) handles all validation.

### Physical Actions
1. Card lifted from hand zone
2. Player clicks target unit (standee on battlefield)
3. Card moves to deployed-cards area near the unit's card
4. Echo counter updates

### Logical Actions
```lua
Actions.deduct_echo(player_key, CARD_DB[card_name].echo_cost)
EffectRegistry.equip_attachment(unit_id, card_name)
-- equip_attachment handles:
--   Clumsy check
--   Slot limit check (item vs relic slots)
--   Add to unit.attachments[]
--   Merge skills from card to unit.skills[]
--   Register effects (stat mods, templates, event handlers)
--   Special cards: Great Shield (upgrade Shield Wall), Umberland Lantern (type change + skills)
--   Fire on_item_equipped event
```

### Events Fired
- `on_item_equipped` (`effects/registry.lua:402`) — for items only, not relics
- `on_echo_spent`
- Skill registration may trigger `on_compute_stat` hooks

### Destination
- **Physical card**: Hand zone → deployed-cards area (near unit card)
- **State**: `State.players[pk].hand` → `State.units[uid].attachments[]`

---

## 7. Relic Cards

**When**: End phase. Claimed from the relic display (or deck) by units adjacent to husks.

### Trigger
During end phase relic claiming (`Endgame.process_end_phase()`), a player's unit is near a husk, unengaged, no enemies near husk. Player chooses a relic from the display or draws from deck.

### Validation
`Endgame.can_claim_relic(unit_id, husk_id)` (`endgame.lua:135`):
1. Unit exists and alive
2. Husk exists and active
3. Unit within `Config.HUSK_CLAIM_RANGE = 1` of husk
4. Unit not engaged
5. No enemy units near husk
6. Unit doesn't already carry a relic
7. Unit not Clumsy

### Physical Actions
1. Player clicks eligible unit (highlighted near husk)
2. Player selects relic from physical relic display (4 face-up cards near center table)
3. Relic card moves from display to deployed-cards area (near unit card)
4. Husk token removed from battlefield
5. New relic drawn from deck to refill display (if source was display)

### Logical Actions
```lua
Endgame.claim_relic(unit_id, husk_id, {type="display", relic_name=relic_name})
-- claim_relic handles:
--   Remove relic from State.relic_display
--   EffectRegistry.equip_attachment(unit_id, relic_name) — relic slot
--   Endgame.refill_display() — draw from State.relic_deck
--   Endgame.remove_husk(husk_id)
--   State.players[owner].mastery += Config.RELIC_CLAIM_MASTERY_BONUS (10)
--   Events.fire("on_relic_claimed", {...})
```

### Events Fired
- `on_relic_claimed` (`endgame.lua:256`)
- `on_husk_removed` (via `Endgame.remove_husk()`)
- Relic skill registration events (via `EffectRegistry.equip_attachment()`)

### Destination
- **Physical card**: Relic display → deployed-cards area (attached to unit)
- **State**: `State.relic_display` → `State.units[uid].attachments[]`

---

## 8. Terrain Cards

**When**: Game start. Placed on the battlefield as physical tiles.

### Trigger
Terrain cards are extracted from seeker deck boxes during `Setup.unpack_deck_box()`. They're placed at fixed positions on the battlefield.

### Validation
None — terrain placement is part of setup, not a player decision (in standard mode).

### Physical Actions
1. Terrain card extracted from deck box
2. Placed at terrain position: `{17, 0.96, -2}` (Red side) or `{17, 0.96, 2}` (Blue side)
3. Card represents a terrain tile on the battlefield

### Logical Actions
```lua
-- Terrain pieces are registered in State.terrain_pieces during setup
-- Each terrain has a type (from CARD_DB), position, and radius
-- (Config.TERRAIN_RADIUS: large=8.5, medium=6.5, small=3.5)
-- Movement.check_terrain_effects() uses this for movement/LoS modifiers
```

### Events Fired
None during placement. Terrain interacts passively:
- `Movement.check_los()` / `Movement.check_loe()` — LoS/LoE blocking
- Terrain hazard damage during movement (via `on_move_resolved` handlers)

### Destination
- **Physical card**: Placed on battlefield as a tile
- **State**: `State.terrain_pieces[]`

---

## Card Flow Summary Diagram

```
                    ┌─────────────┐
                    │  HAND ZONE  │
                    └──────┬──────┘
                           │
            ┌──────────────┼──────────────┐
            ▼              ▼              ▼
      ┌──────────┐  ┌──────────┐  ┌──────────┐
      │   UNIT   │  │  SPELL   │  │   ITEM   │
      │  Deploy  │  │  Channel │  │  Deploy  │
      └────┬─────┘  │  Swift   │  └────┬─────┘
           │        └────┬─────┘       │
           ▼             ▼             ▼
    ┌────────────┐ ┌──────────┐ ┌────────────┐
    │ DEPLOYED   │ │ DISCARD  │ │ DEPLOYED   │
    │ CARDS AREA │ │  PILE    │ │ (attached) │
    │ + standee  │ └──────────┘ └────────────┘
    │ on board   │
    └────┬───────┘
         │ (on defeat)
         ▼
    ┌──────────┐
    │ DISCARD  │
    │  PILE    │
    └──────────┘


    ┌───────────────┐        ┌──────────────┐
    │ RELIC DISPLAY │───────►│  DEPLOYED    │
    │ (4 face-up)   │ claim  │  (attached)  │
    └───────────────┘        └──────────────┘
           ▲
           │ refill
    ┌──────┴────────┐
    │  RELIC DECK   │
    │  (face-down)  │
    └───────────────┘


    ┌───────────────┐        ┌──────────────┐
    │  DECK BOX     │───────►│ SEEKER AREA  │  (seeker + legacy)
    │  (setup)      │        └──────────────┘
    └───────┬───────┘
            │
            ▼
    ┌───────────────┐
    │  BATTLEFIELD  │  (terrain tiles)
    └───────────────┘
```

---

## Bid Card Flow (Special)

Cards used for bidding have a unique flow that bypasses normal play:

```
HAND ZONE
    │ (player drags card to bidding zone)
    ▼
BIDDING ZONE (scripting zone)
    │ (onObjectEnterZone detects card)
    │ (Bridge.detect_zone_card matches to hand)
    ▼
BANISH PILE
    │ (Bidding._banish_card removes from hand, adds to banish)
    ▼
State.players[pk].banish[]
```

Both setup bids and initiative bids follow this flow. The bid card is permanently banished — not discarded. Physical card moves from the bidding zone to the banish pile area.

---

## Echo Cost Reference

For quick reference, echo costs by card type:

| Type | Echo Cost Range | Source |
|------|----------------|--------|
| Unit (basic) | 2–4 | `CARD_DB[name].echo_cost` |
| Unit (elite) | 4–7 | `CARD_DB[name].echo_cost` |
| Unit (champion) | 7–10 | `CARD_DB[name].echo_cost` |
| Channel (basic) | 1–3 | `CARD_DB[name].echo_cost` |
| Channel (elite) | 3–5 | `CARD_DB[name].echo_cost` |
| Channel (champion) | 5–8 | `CARD_DB[name].echo_cost` |
| Swift | 1–6 | `CARD_DB[name].echo_cost` |
| Attachment | 1–4 | `CARD_DB[name].echo_cost` |
| Seeker | N/A (starting unit) | `CARD_DB[name].echo_cost` = starting echo |
| Legacy | N/A (passive) | `CARD_DB[name].echo_cost` = starting echo granted |
| Relic | N/A (claimed) | No echo cost — claimed from husks |
| Terrain | N/A (setup) | No echo cost |
