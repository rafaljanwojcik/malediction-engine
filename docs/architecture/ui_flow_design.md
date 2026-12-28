# UI Flow Design — Malediction Engine

Master document defining every player interaction from game launch to game over.

---

## A. Design Philosophy

1. **Physical-first**: Players interact with TTS objects — picking up cards, clicking standee models, dragging cards to zones. Screen-space UI is reserved for status displays and binary choices only.

2. **Engine as source of truth**: `State` owns all game data. Physical objects are the rendering layer. The Bridge module keeps them in sync.

3. **Minimal screen-space UI**: Only the engine HUD (phase/round/echo/AP), handoff overlay, and binary-choice prompts (Keep/Mulligan, Forfeit, Zone 1/Zone 2) remain as XML panels.

4. **Hot-seat model**: One device, two players. Between turns a handoff overlay blocks the screen and rotates the camera. Hand zones hide each player's cards from the other.

5. **Preserve the original mod's feel**: The main menu, tooltip window, deck importer button, precon selection, and play again dialog remain unchanged — they're part of `mod_extracts/xml_ui.xml` and work well.

---

## B. Game Flow

### B1. Game Launch → Main Menu

| Step | What happens | Engine calls | State changes |
|------|-------------|-------------|---------------|
| TTS loads save/mod | `onLoad()` in `main.lua:9` fires | `State.deserialize()`, `UI.setXml()` appends engine panels | State restored from save |
| Fresh game: main menu shows | XML panel `mainMenu` is `active="true"` | None | `State.current_phase == "setup"`, `State.setup_started == false` |
| Reload in-progress game | `onLoad` checks `State.setup_started` | `UI_Engine.show()`, `UI_Engine.update()` | HUD visible, menu hidden |

**Kept as-is**: `mainMenu` panel from `xml_ui.xml:40-114`. Buttons: "This is my first game", "I'm a beginner", "Standard Game", "Allegiance", "Nemesis".

### B2. Standard Game → Seeker Selection

| Step | Player action | Engine calls | State changes |
|------|--------------|-------------|---------------|
| Click "Standard Game" | `setupVeteran()` → `Setup.start_standard()` | Clones objects (trackers, relics, husks, faction boxes), creates deployment buttons | `seeker_selection = {red=nil, blue=nil}` |
| Seeker panel appears | **Current**: XML panel `seekerPanel` built by `Setup.init_ui()` (`setup.lua:408`) | Panel set `active="true"` | None |
| Player selects seeker | Click button in panel | `Setup.select_seeker(side, key)` (`setup.lua:541`) | `seeker_selection[side] = key` |
| Click "START GAME" | `onConfirmSeekers()` | `Setup.open_decks()` → the Decks screen (`lua/decks_ui.lua`, 2026-12-27); the old `Setup.confirm_seeker_selection()` only for lessons, the tutorial or a `none` seat | none yet |
| Each human half picks a deck and presses READY | `onDecksIcon_<Cap>_<n>`, `onDecksReadyRed` / `onDecksReadyBlue` | `Setup.confirm_decks(choices)` | `State.setup_started = true`, `deck_source` per seat, `State.decks_stage = "loading"` |
| Deck boxes unpack | Async via `Setup.unpack_deck_box()` | Cards, models, terrain positioned; a non-box list replaces the box deck | Physical objects created |
| Click "START THE GAME" (Decks panel) | `onDecksStart()` | `Setup.commit_start_game()` → `Setup.reveal_board()` | `State.decks_stage = "done"`, HUD shown |

**New approach**: Replace the XML seeker panel with `createButton()` calls on the physical deck box objects. Each deck box (already cloned to table by `start_standard()`) gets a "Select for RED" / "Select for BLUE" button. Players click the physical object instead of an abstract panel.

**Rationale**: The seeker deck boxes are already visible physical objects on the table. Adding buttons to them keeps the interaction grounded in the table space. The current XML panel works but is disconnected from the physical objects it references.

**Fallback**: If button-on-object UX is too constrained (label length, layout), keep the XML panel but simplify it.

### B3. Pre-Game: Mulligan

| Step | Player action | Engine calls | State changes |
|------|--------------|-------------|---------------|
| "Advance Phase" clicked | `onAdvancePhase()` (`ui.lua:596`) | `Setup.populate_decks_from_table()` → `Phases.start_game()` → `Bidding.start_mulligan("player1", ...)` (`bidding.lua:301`) | Deck populated, 7 cards drawn |
| **Current**: card grid dialog | `UI_Decision._show_mulligan(d)` (`ui.lua:436`) shows card names as button text | `State.set_pending_decision({type="mulligan"})` | `State.pending_decision` set |
| Player clicks Keep/Mulligan | `onDecisionBtn1/2()` | `UI_Decision.resolve("keep"/"mulligan")` → `State.resolve_decision()` | Hand kept or returned+reshuffled |
| Player 2's turn | Handoff overlay | Same flow | Same |

**New approach**: Physical cards are dealt to the player's hand zone by `Bridge.draw_cards()`. The player sees their actual cards in their hand zone. The engine HUD shows a simple prompt with two buttons: "Keep Hand" / "Mulligan". No card-grid dialog needed — the player looks at their physical hand.

**Flow**:
```
Phases.start_game()
  → Bidding.start_mulligan("player1", ...)
    → Bidding._mulligan_round(pk, 0, cb)
      → Bridge.draw_cards(pk, 7)          [NEW: physical cards dealt]
      → State.set_pending_decision({type="mulligan"})
        → Bridge.present_decision()       [NEW: HUD prompt]
          → HUD shows "Keep Hand" / "Mulligan (6 cards)" buttons
Player clicks "Mulligan"
  → Bridge.return_hand_to_deck(pk)        [NEW: physical cards return]
  → Bidding._mulligan_round(pk, 1, cb)   [draws 6 this time]
```

### B4. Pre-Game: Setup Bid

| Step | Player action | Engine calls | State changes |
|------|--------------|-------------|---------------|
| After mulligan | Automatic transition | `Bidding.start_setup_bid(cb)` (`bidding.lua:215`) | None |
| **Current**: card grid for P1 | `UI_Decision._show_setup_bid(d)` shows hand as buttons | Decision set for `"setup_bid"` | `State.pending_decision` set |
| P1 selects bid card | Click card button | `UI_Decision.resolve(card_name)` | Card banished from hand |
| Handoff → P2 bids | Handoff overlay → card grid | Same flow | Same |

**New approach**: Player drags a card from their hand zone to a dedicated bidding scripting zone on the table. `onObjectEnterZone` detects the card, matches it to the logical hand via `Bridge.detect_zone_card()`, and resolves the decision.

**Flow**:
```
State.set_pending_decision({type="setup_bid", player_key="player1"})
  → Bridge.present_decision()
    → HUD prompt: "Drag a card to the bidding zone"
    → Bidding zone highlighted (tint/glow)

Player drags card from hand to bidding zone
  → onObjectEnterZone(zone, card_obj)     [TTS callback]
    → Bridge.detect_zone_card(zone_guid, card_obj)
      → card_name = card_obj.getName()
      → Validate card_name in State.players[pk].hand
      → UI_Decision.resolve(card_name)

After both bids:
  → Both bid cards visually moved to banish area
  → Bidding._resolve_bid() compares echo costs
```

### B5. Pre-Game: Bid Winner Choice

| Step | Player action | Engine calls | State changes |
|------|--------------|-------------|---------------|
| Winner determined | Automatic | `Bidding._setup_bid_winner_chooses(winner, cb)` (`bidding.lua:167`) | None |
| Choice prompt | HUD buttons | `State.set_pending_decision({type="setup_bid_choice"})` | `State.pending_decision` set |
| Click "Deployment Zone" or "Initiative" | Button click | `State.resolve_decision("deployment_zone"/"initiative")` | `State.initiative` or deployment zone set |

**Kept as-is**: Binary button choice works well. `onDecisionBtn1/2()` (`ui.lua:561-580`). No card selection involved.

### B6. Pre-Game: Deployment Zone Choice

| Step | Player action | Engine calls | State changes |
|------|--------------|-------------|---------------|
| Zone chooser prompted | Automatic after bid | `State.set_pending_decision({type="deployment_zone_choice"})` | None |
| **Kept as-is**: Physical buttons on battlefield | `createButton()` on battlefield corners (`setup.lua:297`) | `Setup.choose_deployment_zone(zone_id, color)` | `State.deployment_zone`, `State.deployment_player` |

Already physical-first. No changes needed.

### B7. Deploy Phase

| Step | Player action | Engine calls | State changes |
|------|--------------|-------------|---------------|
| Phase entered | HUD shows "DEPLOY" | `Phases.advance()` → `on_phase_change` | `State.current_phase = "deploy"` |
| Player selects unit card from hand | Player holds/hovers card | Bridge identifies card | None yet |
| Echo validation | Automatic | `Actions.deduct_echo(pk, cost)` (`actions.lua`) | `State.players[pk].echo -= cost` |
| Position selection | Click on battlefield tile within deployment zone | `createButton()` grid or `onObjectDropped` | Position captured |
| Standee placed | Automatic after position chosen | `Bridge.deploy_unit(pk, card_name, pos)` | `State.units[new_id]` created, card moved to deployed area |

**New approach**: The deploy phase uses a hybrid flow:
1. Player picks a card from their physical hand (or clicks a "Deploy" HUD action)
2. Engine validates echo cost
3. If valid, the battlefield shows `createButton()` markers at legal deployment positions (within the player's deployment zone, within reinforcement range of existing allies)
4. Player clicks a position marker
5. Bridge atomically: moves card from hand zone to deployed-cards area, spawns standee at position, creates `State.units` entry

### B8. Action Phase

| Step | Player action | Engine calls | State changes |
|------|--------------|-------------|---------------|
| Phase entered | HUD shows "ACTION" | `Phases.advance()` | `State.current_phase = "action"`, activation order reset |
| Activate a unit | Click on own non-exhausted standee model | `Actions.begin_activation(unit_id)` (`actions.lua:123`) | `State.current_activation` set, unit exhausted |
| AP display | HUD shows unit name + AP counter | `UI_Engine.update()` | None |
| Move | Click destination on battlefield | `Actions.execute_move(unit_id, dest)` | `State.units[id].position` updated, AP spent |
| Attack (melee) | Click enemy standee within range | `Combat.resolve_attack(...)` | Damage applied, AP spent |
| Attack (ranged) | Click enemy standee in LoS | `Combat.resolve_attack(...)` | Same |
| Cast spell | Select card from hand → targets | `Spells.play_spell(pk, card_name, targets)` | Echo spent, spell resolved, card to discard |
| Opponent's swift (S79) | Before each action menu, the NON-active seat sees a SWIFT SPELL prompt + card panel; click a card (or drop it) or Pass | `SpellsSwift.offer_proactive_window` from `Phases._prompt_action` → `Spells.play_spell` | The other seat's echo spent; the active unit's AP and spell flags untouched; then the menu |
| End activation | Click "End Activation" HUD button | `Actions.end_activation()` (`actions.lua:199`) | Activation cleared, next player determined |
| All units activated | Automatic detection | `Actions._check_action_phase_end()` | `on_action_phase_complete` fires |

**Key interactions**:
- **Unit selection**: Player clicks a standee model → `onObjectClick` or per-model HUD button. Bridge looks up `unit_id` by GUID from `State.units`.
- **Movement**: After selecting a unit, legal move destinations are highlighted (within SPD range, respecting terrain/engagement). Player clicks destination.
- **Attack targets**: Valid targets highlighted after player indicates attack intent (HUD button or context). LoS/LoE checked per `Movement.check_los()`.
- **Spell casting**: Player selects a card from hand zone. If it's a channel/swift spell, target selection begins. Physical card moves from hand to discard after resolution.

### B9. Card Play During Action Phase

Covered in detail in `docs/architecture/ui_card_flows.md`. Summary:

| Card Type | Trigger | Destination |
|-----------|---------|-------------|
| Channel spell | Hand → cast during activation (1/activation) | Hand → discard |
| Swift spell (proactive) | Hand → cast during activation (S79: the opponent too, from the quiet-point window) | Hand → discard |
| Swift spell (reactive) | Timing window prompt | Hand → discard |
| Attachment (item) | Hand → equip during deploy phase | Deployed cards area |

### B10. Initiative Bid (Per-Round, During Refresh)

| Step | Player action | Engine calls | State changes |
|------|--------------|-------------|---------------|
| Refresh phase | Automatic | `Phases._do_refresh()` (`phases.lua:112`) | Echo gained, units unexhausted, cards drawn |
| Challenger prompted | **New**: HUD prompt + bid zone | `Bidding.start_initiative_bid(cb)` (`bidding.lua:68`) → `State.set_pending_decision({type="initiative_bid_challenger"})` | None |
| Challenger bids or passes | Drag card to zone or click "Pass" | `State.resolve_decision(card/"pass")` | Card banished if bid |
| Holder responds | Drag card to zone or click "Forfeit" | `State.resolve_decision(card/"forfeit")` | Initiative may transfer |

Same bidding-zone approach as setup bid (B4).

### B11. End Phase / Relic Claiming

| Step | Player action | Engine calls | State changes |
|------|--------------|-------------|---------------|
| End phase entered | `Phases.advance()` | `Endgame.process_end_phase(cb)` (`endgame.lua:390`) | None |
| Claim order choice | Initiative player decides | `State.set_pending_decision({type="end_phase_claim_order"})` | None |
| Valid claims found | Automatic scan | `Endgame._find_valid_claims(pk)` | None |
| Player claims relic | Select unit near husk → select relic from display | `Endgame.claim_relic(unit_id, husk_id, source)` (`endgame.lua:205`) | Relic equipped, husk removed, mastery +10 |
| Win check | After each claim | `Endgame.check_win_conditions()` | May trigger game over |

**New approach**:
1. Valid claim pairs (unit near husk, not engaged, no enemy near husk) are highlighted
2. Player clicks an eligible unit, then clicks the relic from the physical relic display
3. Bridge moves the relic card from display to the unit's deployed-cards area
4. Husk token removed from battlefield

### B12. Game Over

| Step | What happens | Engine calls | State changes |
|------|-------------|-------------|---------------|
| Win condition met | `Endgame.declare_winner(winner, reason)` (`endgame.lua:359`) | `Events.fire("on_game_over")` | `State.current_phase = "game_over"`, `State.game_result` set |
| Announcement | `printToAll` + HUD updates | `UI_Engine.update()` shows "GAME OVER" | None |
| Play Again | Existing `playAgainPanel` button | `confirmPlayAgain()` | Full reset |

**Kept as-is**: `playAgainPanel` and `playAgainConfirm` from `xml_ui.xml:335-400`.

---

## C. Physical Table Zones

| Zone | Purpose | Detection Method | Source |
|------|---------|-----------------|--------|
| Red Hand Zone | P1's hidden cards | TTS built-in hand zone | `Config.GUIDS.red_hand_zone = "73058e"` |
| Blue Hand Zone | P2's hidden cards | TTS built-in hand zone | `Config.GUIDS.blue_hand_zone = "0c1644"` |
| Bidding Zone (P1) | Card placement for setup/initiative bids | `onObjectEnterZone` scripting zone | **New** — create near Red side |
| Bidding Zone (P2) | Card placement for setup/initiative bids | `onObjectEnterZone` scripting zone | **New** — create near Blue side |
| Deployed Cards (P1) | Face-up unit/item cards for active units | Bridge tracking by position | Near Red side, `z ~ -13` area |
| Deployed Cards (P2) | Face-up unit/item cards for active units | Bridge tracking by position | Near Blue side, `z ~ +13` area |
| Discard (P1) | Defeated unit cards, played spells | Visual stacking | Near Red side |
| Discard (P2) | Defeated unit cards, played spells | Visual stacking | Near Blue side |
| Banish (P1) | Bid cards, banished cards | Visual stacking | Near Red side |
| Banish (P2) | Bid cards, banished cards | Visual stacking | Near Blue side |
| Seeker Area (P1) | Seeker + Legacy face-up cards | Already placed by `unpack_deck_box()` | `{23, 0.96, -13}` / `{20, 0.96, -13}` |
| Seeker Area (P2) | Seeker + Legacy face-up cards | Already placed by `unpack_deck_box()` | `{-23, 0.96, 13}` / `{-20, 0.96, 13}` |
| Relic Display | 4 face-up relics from deck | Already spawned by `start_standard()` | Near relic deck at `{-17, 1.05, -7}` |
| Battlefield | 30×30 play area with deployment zones | `Config.GUIDS.battlefield = "0476b1"` | Center of table |
| Main Zone | Scripting zone covering battlefield | `Config.GUIDS.main_zone = "fa3e78"` | Covers battlefield |
| Deck (P1) | Face-down card deck | Physical Deck object | `{17, 1.05, -13}` |
| Deck (P2) | Face-down card deck | Physical Deck object | `{-17, 1.05, 13}` |

### New Zones Needed

**Bidding zones** (2 scripting zones):
- P1 bidding: scripting zone near `{10, 1, -18}` — visible to Red player, away from deck/hand
- P2 bidding: scripting zone near `{-10, 1, 18}` — visible to Blue player

These need to be created once during `Setup.start_standard()` via `spawnObject({type="ScriptingTrigger"})`. Their GUIDs will be stored in `Config.GUIDS.bid_zone_p1` / `bid_zone_p2` at runtime.

**Discard/Banish zones** (4 zones):
- Visual only — cards stacked at known positions. No scripting zone needed; Bridge tracks logical state.

---

## D. Screen-Space UI — What Stays

| Element | Source | Purpose | Changes |
|---------|--------|---------|---------|
| Engine HUD | `ENGINE_XML` in `ui.lua:15-144` | Phase, round, echo, mastery, AP, buttons | Keep. Add deploy/action context prompts. |
| Handoff Overlay | `decisionHandoff` in `ui.lua:313-332` | Hot-seat player switch blocker | Keep as-is |
| Main Menu | `mainMenu` in `xml_ui.xml:40-114` | Game mode selection | Keep as-is |
| Tooltip Window | `tooltipWindow` in `xml_ui.xml:254-308` | Card/skill descriptions | Keep as-is |
| Round Tracker | `roundTrackerPanel` in `xml_ui.xml:118-152` | Round display + end round button | Keep (overlaps with HUD round, but user may expect it) |
| Deck Importer | `deckSpawnerPanel` in `xml_ui.xml:310-333` | Deck import button | Keep as-is |
| Play Again | `playAgainPanel` + `playAgainConfirm` in `xml_ui.xml:335-400` | Reset game | Keep as-is |
| Precon Selection | `preconSelectionScreen` in `xml_ui.xml:207-251` | Beginner deck selection | Keep as-is |
| Loading Screen | `loading` in `xml_ui.xml:512-543` | Loading indicator | Keep as-is |
| Tutorial Buttons | `tutorialbuttons` in `xml_ui.xml:450-486` | Learn rules / TTS help | Keep as-is |
| Binary Decision Buttons | `decisionBtn1/2` in `ui.lua:300-308` | Keep/Mulligan, Zone 1/2, Pass/Forfeit | Keep — extract into HUD prompt area |

### HUD Prompt Extension

Add a collapsible prompt area below the engine HUD buttons for contextual instructions:

```
┌─────────────────────────────────────────┐
│ Round: 3    Phase: ACTION    P1 Turn    │  ← existing top bar
│ P1 Echo: 8 Mastery: 12  P2 Echo: 6 ... │  ← existing player info
│ Thundersteps | AP: 2/2                  │  ← existing activation bar
│ [Advance Phase] [End Activ] [Pass to P2]│  ← existing buttons
├─────────────────────────────────────────┤
│ ▶ Drag a card to the bidding zone       │  ← NEW: context prompt
│ [Keep Hand]  [Mulligan (6 cards)]       │  ← NEW: inline buttons
└─────────────────────────────────────────┘
```

This replaces the full-screen `decisionDialog` for all decisions that don't require card grids.

---

## E. What Gets Removed

| Element | Location | Reason |
|---------|----------|--------|
| `DECISION_XML` card grid | `ui.lua:243-311` | Replaced by physical card interaction |
| `_show_card_grid()` | `ui.lua:397-421` | No longer needed |
| `_show_mulligan()` card grid | `ui.lua:436-447` | Player looks at physical hand instead |
| `_show_setup_bid()` card grid | `ui.lua:449-464` | Bidding zone replaces card selection |
| `_show_initiative_bid_*()` card grids | `ui.lua:482-500` | Bidding zone replaces card selection |
| `onDecisionCard1-7` callbacks | `ui.lua:519-558` | No card grid = no card callbacks |
| `_decision_cards` tracking | `ui.lua:241` | No card grid state needed |
| `decisionDialog` panel | `ui.lua:243-311` | Entire panel removed |
| Seeker panel XML generation | `setup.lua:408-536` | Replaced by buttons on physical deck boxes |

### What Gets Kept From UI_Decision

| Element | Location | Reason |
|---------|----------|--------|
| `UI_Decision.show()` dispatch | `ui.lua:343-357` | Refactored to route to HUD prompts or physical interactions |
| `UI_Decision.resolve()` | `ui.lua:367-371` | Core resolution path unchanged |
| `onDecisionBtn1/2` | `ui.lua:561-580` | Binary buttons still used for keep/mulligan, zone choice, forfeit |
| `onHandoffReady` | `ui.lua:583-589` | Hot-seat handoff still needed |
| `decisionHandoff` overlay | `ui.lua:313-332` | Privacy screen between players |
| `DECISION_BTN_CHOICES` | `ui.lua:507-513` | Button-to-choice mapping still used |

---

## F. Implementation Priority

### Phase 2H-2: Bridge Foundation
1. `Bridge` module with `draw_card`, `return_hand_to_deck`, `shuffle_deck`
2. Wire `Phases._draw_card` and `Phases._shuffle_deck` to Bridge
3. Test with mulligan flow (physical cards appear in hand zone)

### Phase 2H-3: Bidding Zones
1. Create bidding scripting zones in `Setup.start_standard()`
2. `onObjectEnterZone` handler for bid detection
3. `Bridge.detect_zone_card()` matching
4. Wire setup bid and initiative bid through Bridge

### Phase 2H-4: HUD Prompt System
1. Replace `decisionDialog` with HUD prompt panel
2. Binary buttons for keep/mulligan, zone choice, forfeit
3. Contextual text prompt for bidding

### Phase 2H-5: Deploy Phase UI
1. Card selection from hand (click detection)
2. Echo validation + position selection on battlefield
3. `Bridge.deploy_unit()` atomic operation

### Phase 2H-6: Action Phase UI
1. Unit selection by clicking standees
2. Movement/attack target highlighting
3. Spell casting from hand
4. Integration with per-model HUD scripts

### Phase 2H-7: End Phase UI
1. Relic claiming flow
2. Husk interaction
3. Win announcement
