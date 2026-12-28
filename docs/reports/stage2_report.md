# Stage 2 Report: Malediction Rules Engine

> ⚠️ **STALE ON ARRIVAL, 2026-08-16.** The counts below were regenerated mid-S29 and the session then
> added two more spec files and two more commits, so they describe a state that no longer exists.
> **Measured after the final S29 commit:** 4317 `it()` blocks across 64 `*_spec.lua` files;
> `busted` reports **4356 successes / 0 failures**; `lua/` totals **77319 lines across 36 modules**;
> build output **77,426 lines**. The "By Spec File" table is missing
> `spec/s29_answer_protocol_spec.lua` and `spec/s29_stranded_spell_card_spec.lua`. Treat every figure
> here as indicative and re-measure before quoting it.


> **Factual sections re-measured 2026-08-15.** Sections 1.1, 1.2, 2 and 4 were regenerated against
> `lua/`, `spec/` and a live `busted` run on that date; the previous figures (26 modules, 1,151
> tests, 19,375 built lines, ~1.5 s) were stale by roughly one order of magnitude and the module
> list omitted ten files. Narrative sections (1.3-1.5, 3, 5, 6) are unchanged from the original
> write-up and have **not** been re-verified.

## 1. Architecture Summary

### 1.1 Build Pipeline

Source Lua modules in `lua/` (**36 files**, 76,698 source lines) are concatenated by `scripts/build_lua.py` into a single Global script and injected into TTS JSON files. The build supports both save files and the Workshop mod. The build order is defined in `lua/_build_order.txt` (36 entries). Three of the 36 modules are machine-generated and must never be hand-edited:

| Generated module | Generator | Source data |
|---|---|---|
| `lua/cards.lua` | `scripts/gen_card_db.py` | `data/card_database.json`, `data/skill_taxonomy.json` |
| `lua/card_id_map.lua` | `scripts/build_card_id_map.py` | TTS CardID -> card-name mapping (perceptual hash) |
| `lua/data/card_spawn_db.lua` | `scripts/gen_card_spawn_db.py` | spawn metadata for the `!give` debug helper (since 2026-12-27 also the Decks screen and its deck builder; ships in release builds) |

`lua/card_id_map_overrides.lua` is the hand-maintained companion to `card_id_map.lua` (13 seeker/legacy tiles the hash matcher could not place safely).

```
lua/*.lua  ──→  build_lua.py  ──→  Saves/TS_Save_1.json (LuaScript field)
                              ──→  Mods/Workshop/3408533548.json (with --mod flag)
data/*.json ──→ gen_card_db.py ──→ lua/cards.lua
```

Current built output: **76,805 lines / 3,420,653 chars** in the `LuaScript` field of `Saves/TS_Save_1.json`.

### 1.2 Module Dependency Graph

Build order (36 files), exactly as listed in `lua/_build_order.txt`:

```
config.lua              (no deps — constants, GUIDs)
card_id_map.lua         (generated — CardID → card name)
card_id_map_overrides.lua (hand-maintained CARD_ID_MAP patches)
cards.lua               (generated card database)
state.lua               (no deps — game state model)
events.lua              (no deps — event bus)
effects/registry.lua    (State, Events, CARD_DB)
effects/stat_mods.lua   (Events, CARD_DB)
phases.lua              (Config, State, Events, Bidding*, Endgame*)
bidding.lua             (State, Events, Config, CARD_DB, Combat*)
bridge.lua              (Config, State, Events, Phases; late-binds 11 more at call time)
movement.lua            (Config, State, Events, Engagement)
geometry.lua            (no engine deps — pure math + TTS Physics raycast)
engagement.lua          (Config, State, Movement)
combat.lua              (Config, State, Events, Movement, Engagement, CARD_DB, HudCompat, Endgame*)
effects/templates.lua   (State, Events, Movement, EffectRegistry, Combat, CARD_DB)
effects/resolution.lua  (no deps — resolution stack)
actions.lua             (Config, State, Events, Movement, Engagement, Combat, HudCompat, UI_Engine*)
endgame.lua             (State, Events, Config, Movement, Engagement, EffectRegistry)
effects/spells.lua      (State, Events, Config, Combat, Movement, Actions, EffectRegistry, Phases, CARD_DB)
effects/spells_swift.lua (State, Events, Config, Combat, Actions, Spells, CARD_DB)
effects/legacies.lua    (State, Events, Config, Combat, Phases, EffectRegistry, Spells, CARD_DB)
effects/skills.lua      (State, Events, Config, Combat, Movement, Actions, EffectRegistry, CARD_DB)
effects/active_relics.lua (State, Combat, CARD_DB)
terrain.lua             (State, Events, Config, Movement, EffectRegistry)
placement.lua           (Bridge, Geometry, Terrain, State, Events, Config, Endgame)
data/card_spawn_db.lua  (generated — spawn metadata table)
debug_spawn.lua         (CARD_SPAWN_DB, Bridge, State)
debug_overlay.lua       (Terrain, State, Bridge, DebugSpawn, CARD_DB)
hud_compat.lua          (TTS obj.call interface)
ui.lua                  (State, Events)
setup.lua               (State, Events, Config, CARD_DB)
setup_compat.lua        (Setup, legacy UI bindings)
test_harness.lua        (State, Events, Config, all engine modules)
mod_integrity.lua       (State, TTS getAllObjects — on-load mod-patch detectors)
main.lua                (TTS lifecycle: onLoad, onSave, onUpdate)
```

\* = optional dependency (guarded by nil check for backward compatibility)

**Load order is not call order.** All engine modules are globals in one concatenated script, so a
module may call another that loads after it, as long as the call happens at run time rather than at
load time. `bridge.lua` (position 11) is the extreme case: it references `Movement`, `Geometry`,
`Terrain`, `Placement`, `Combat`, `Actions`, `Engagement`, `Endgame`, `EffectRegistry`, `Spells` and
`HudCompat`, all of which load after it.

### 1.3 Event Bus

The `Events` module provides a publish/subscribe system with priority ordering and source-based deregistration.

- **`Events.on(event_name, handler_fn, opts)`** — Subscribe. Options: `source_id` (for targeted removal), `priority` (lower = earlier, default 10).
- **`Events.off(source_id)`** — Remove all handlers registered with a given `source_id`.
- **`Events.fire(event_name, ...)`** — Notify all subscribers in priority order.
- **`Events.fire_pipeline(event_name, payload)`** — Fire handlers that mutate a shared payload table (used for stat computation, damage prevention).
- **`Events.reset()`** — Remove all registered handlers.

Key event channels: `on_phase_change`, `on_unit_deployed`, `on_damage_dealt`, `on_damage_about_to_be_dealt`, `on_unit_defeated`, `on_attack_declared`, `on_attack_resolved`, `on_activation_start`, `on_activation_end`, `on_card_drawn`, `on_card_discarded`, `on_card_banished`, `on_compute_stat`, `on_husk_spawned`, `on_relic_claimed`, `on_game_over`, `on_initiative_changed`, `on_undo`, `on_lethal_damage`.

### 1.4 Decision System

Interactive prompts use `State.set_pending_decision(decision_data)` where `decision_data` includes `type`, `player_key`, `context`, and `callback`. In tests, `State._decision_auto_resolver` is set to a function that returns choices synchronously, enabling full game flow testing without UI.

Decision types: `mulligan`, `setup_bid`, `setup_bid_choice`, `deployment_zone_choice`, `initiative_bid_challenger`, `initiative_bid_holder`, `end_phase_claim_order`, `relic_claim`, spell targeting decisions, AP-skill targeting decisions.

### 1.5 Phase State Machine

```
setup ──→ deploy ──→ action ──→ end_phase ──→ refresh ──┐
            ↑                                            │
            └────────────────────────────────────────────┘
                                                    game_over (terminal)
```

- **Setup**: Pre-game. Mulligan → setup bid → initiative/zone assignment.
- **Deploy**: Players place units from hand into deployment zones.
- **Action**: Alternating activations (initiative player first). Each unit gets 2 AP.
- **End Phase**: Relic claiming (alternating claims from husks), win condition check.
- **Refresh**: Echo gain, unexhaust units, draw 2 cards, initiative bid. Round increments.
- **Game Over**: Terminal state. `State.game_result` holds winner and reason.

Win conditions (priority order):
1. **Empty deck** — immediate loss on failed draw (mid-phase)
2. **Relic dominance** — one player holds all equipped relics with no unclaimed husks
3. **Mastery threshold** — first to 40+; if both, higher wins; if tied, new round

## 2. Module Reference

### Core Infrastructure

#### Config (`config.lua`)
Constants, GUID registry, scale factors, deployment corners.
- `Config.GUIDS` — static object GUIDs
- `Config.PHASES` / `Config.ALL_PHASES` — phase sequence
- `Config.ECHO_FORMULA(round)` — echo gain per refresh
- Game constants: `MASTERY_TO_WIN=40`, `AP_PER_ACTIVATION=2`, `ENGAGEMENT_RANGE=1`, `MAX_MULLIGANS=5`, etc.

#### State (`state.lua`)
Central game state model. Round, phase, players, units, husks, relics, terrain, decisions.
- `State.init()` — initialize default state
- `State.set_pending_decision(data)` / `State.resolve_decision(choice)` — decision system
- `State.serialize()` / `State.deserialize(data)` — TTS save/load
- `State.snapshot()` / `State.restore_snapshot(snap)` — deep copy for testing
- `State.push_undo()` / `State.pop_undo()` / `State.clear_undo()` — single-level undo
- `State.add_test_unit(opts)` / `State.add_test_husk(opts)` — test helpers

#### Events (`events.lua`)
Priority-ordered event bus with source-based deregistration.
- `Events.on(name, handler, opts)` — subscribe (opts: `source_id`, `priority`)
- `Events.off(source_id)` — unsubscribe by source
- `Events.fire(name, ...)` — publish
- `Events.fire_pipeline(name, payload)` — publish with shared mutable payload
- `Events.reset()` — clear all handlers

### Game Flow

#### Phases (`phases.lua`)
Phase state machine: setup → deploy → action → end_phase → refresh cycle.
- `Phases.current()` — current phase name
- `Phases.can_advance()` — check if advance is legal
- `Phases.start_game()` — run pre-game (mulligan → setup bid → deploy)
- `Phases.advance()` — transition to next phase
- `Phases._do_refresh()` — echo gain, unexhaust, draw, initiative bid
- `Phases._draw_card(player_key)` — draw from deck (sets `deck_empty_loss` on empty)
- `Phases._shuffle_deck()`, `_peek_top()`, `_search_deck()`, `_remove_from_deck()`, `_put_on_bottom()`, `_put_on_top()`, `_discard_from_hand()` — deck manipulation helpers

#### Bidding (`bidding.lua`)
Initiative bidding, setup bidding, and mulligan flows.
- `Bidding.start_initiative_bid(callback)` — challenger vs holder card bid
- `Bidding.start_setup_bid(callback)` — simultaneous bid for zone/initiative choice
- `Bidding.start_mulligan(player_key, callback)` — draw-and-keep with up to 5 redraw rounds
- `Bidding._resolve_bid(card_a, card_b)` — compare echo costs
- `Bidding._banish_card(player_key, card_name)` — remove from hand to banish pile

#### Setup (`setup.lua`)
Game setup: seeker selection, deck unpacking, deployment zone selection, camera.
- `Setup.start_standard()` — initialize standard game setup and show seeker selection
- `Setup.init_ui()` — build and append seeker selection panel XML
- `Setup.select_seeker(player_side, key)` — handle seeker selection for red/blue
- `Setup.confirm_seeker_selection()` — validate, unpack selected deck boxes, show HUD (since 2026-12-27 only on the old path; the engine's Clash flow goes through the Decks screen and `Setup.confirm_decks`)
- `Setup.unpack_deck_box(guid, color, callback)` — clone and extract deck box contents
- `Setup.place_models(models, color)` — arrange miniatures in a grid
- `Setup.show_deck_spawner(color)` — reveal deck spawner for player
- `Setup.create_deployment_buttons()` — spawn zone selection UI
- `Setup.choose_deployment_zone(zone_id, color)` — assign deployment zone
- `Setup.reset_camera(color)` — set camera for player

### Spatial

#### Movement (`movement.lua`)
Distance calculation, LoS/LoE, move/charge/shift validation, deployment, force movement.
- `Movement.distance(pos1, pos2)` — Euclidean distance in game inches
- `Movement.is_nearby(u1, u2)` / `Movement.is_within(u1, u2, range)` — proximity checks
- `Movement.has_los(origin, target, exclude, opts)` / `Movement.has_loe(origin, target, exclude)` — line of sight/effect
- `Movement.validate_move(unit_id, dest)` / `validate_charge(unit_id, target)` / `validate_shift(unit_id, dest)` — move validation
- `Movement.is_in_deployment_zone(pos, zone_id)` / `validate_deployment(pos, zone_id)` / `validate_reinforcement(pos, owner, placed_radius)` (rim-to-rim since S58) — deployment
- `Movement.force_push(unit_id, away_from, dist)` / `force_pull(unit_id, toward, dist)` / `teleport_unit(unit_id, dest)` — forced movement

#### Geometry (`geometry.lua`)
Pure footprint/polygon math for terrain and placement — footprint construction, point/circle containment, polygon offset and min-distance, segment intersection, OBB and bitmap-derived hulls. 886 lines. **No engine dependencies** — the only external global it touches is TTS `Physics` (raycast). (`lua/geometry.lua:2` still says "depends only on Movement for unit conversion"; that comment is stale, the file contains no `Movement` reference.)
- `Geometry.make_footprint(polygons, origin, rotation_y)` / `transform_footprint(fp, pos, rot)` — build and re-anchor
- `Geometry.point_in_footprint(p, fp)` / `circle_overlaps_footprint(c, r, fp)` / `circle_inside_footprint(c, r, fp)` — containment/overlap
- `Geometry.polygon_signed_area(poly)` / `polygon_is_simple(poly)` / `offset_polygon(poly, delta)` — polygon ops
- `Geometry.polygon_min_distance(fp_a, fp_b)` / `segment_intersects_footprint(a, b, fp)` / `footprint_inside_rect(fp, rect)` — spatial queries
- `Geometry.obb_footprint(center, size, rotation_y)` / `unrotated_extents(fp, rotation_y)` — box footprints

#### Engagement (`engagement.lua`)
Tracks which units are engaged in melee. O(n^2) proximity scan.
- `Engagement.update()` — rebuild engagement pairs from unit positions
- `Engagement.is_engaged(unit_id)` / `is_engaged_with(u1, u2)` — query engagement
- `Engagement.get_engaged_enemies(unit_id)` — list of engaged enemy IDs
- `Engagement.get_retaliators(unit_id, action)` / `check_retaliation(unit_id, action)` — retaliation checks
- `Engagement.reset()` — clear engagement state

#### Terrain (`terrain.lua`)
Terrain pieces with skills (Obscuring, Hazardous, Concealing, Boosting).
- `Terrain.register_terrain(opts)` — register terrain piece with skills
- `Terrain.is_on_terrain(unit_id, entry)` / `get_terrain_at(unit_id)` / `get_terrain_with_skill(unit_id, skill)` — terrain queries
- `Terrain.check_obscuring(origin_id, target_id)` — LoS blocking check
- `Terrain.can_deploy_on_concealing(unit_id, pos)` — concealing deployment check
- `Terrain.reset()` — clear terrain state

### Combat & Actions

#### Combat (`combat.lua`)
Attack validation, resolution, damage application, defeat processing.
- `Combat.parse_pow(pow_string)` — parse "X/Y" POW string
- `Combat.effective_stat(unit_id, stat, ctx)` — stat value with modifier pipeline
- `Combat.validate_melee_attack(att, def)` / `validate_ranged_attack(att, def)` — attack validation
- `Combat.resolve_attack(att, def, type, die)` — compute result (crit_hit/hit/graze/crit_graze)
- `Combat.roll_die(player_key, callback)` — async d20 roll (test override via `_die_override`)
- `Combat.apply_damage(target, amount, ctx)` — damage with prevention pipeline
- `Combat.recover_health(unit_id, amount, ctx)` — healing
- `Combat.check_defeat(unit_id)` / `process_defeat(unit_id, killer_id)` — defeat handling (mastery, husk spawn, card disposition)
- `Combat.resolve_retaliation(retaliator, target, callback)` — retaliation attack
- `Combat.reset()` — clear test overrides

#### Actions (`actions.lua`)
Activation lifecycle, AP tracking, alternating activations, attack/move orchestration.
- `Actions.get_next_activating_player()` — determine whose turn it is
- `Actions.can_activate(unit_id)` / `begin_activation(unit_id)` / `end_activation()` — activation lifecycle
- `Actions.undo_last_action()` — revert pre-dice action
- `Actions.get_current_ap()` / `has_ap(n)` / `spend_ap(n)` — AP management
- `Actions.perform_attack(att, def, type, callback)` — full attack flow (retaliation, dice, damage, defeat)
- `Actions.deduct_echo(player_key, amount)` — echo spending
- `Actions.has_free_move()` / `use_free_move()` / `has_free_melee_attack()` / `use_free_melee_attack()` — granted actions
- `Actions.execute_granted_attack()` / `execute_granted_move()` / `execute_granted_ap_action()` — spell/skill-granted actions
- `Actions.use_fang()` / `use_spelleater()` — special unit abilities
- `Actions.begin_sub_activation()` / `end_sub_activation()` — nested activations
- `Actions.reset()` — clear activation state

### Effect System

#### EffectRegistry (`effects/registry.lua`)
Central registry for all unit effects (skills, attachments, legacies).
- `EffectRegistry.register(opts)` / `deregister(source_id)` / `deregister_unit(unit_id)` — effect lifecycle
- `EffectRegistry.get_effects(unit_id)` / `has_skill(unit_id, skill)` — query effects
- `EffectRegistry.register_unit_skills(unit_id)` — auto-register all skills from unit data
- `EffectRegistry.equip_attachment(unit_id, name)` / `unequip_attachment(unit_id, name)` / `transfer_attachments(from, to)` — attachment management
- `EffectRegistry.register_legacy(player_key, name)` — legacy card activation
- `EffectRegistry.reset()` — clear all effects

#### StatMods (`effects/stat_mods.lua`)
Data-driven stat modifier system (Tier A effects).
- `StatMods.create_handler(effect)` — create `on_compute_stat` handler from effect definition
- `StatMods.register_effect(effect)` — register stat modifier via event bus

#### Templates (`effects/templates.lua`)
Pattern-based aura, trigger, and passive effects (Tier B).
- `Templates.register_effect(effect)` — register template-based effect (auras, triggers, passives)
- `Templates.reset()` — clear template state

#### ResolutionStack (`effects/resolution.lua`)
Tracks nested effect resolution to prevent infinite loops.
- `ResolutionStack.push(entry)` / `pop()` / `peek()` / `depth()` — stack operations
- `ResolutionStack.is_resolving(type_str)` — check if a type is currently resolving
- `ResolutionStack.reset()` — clear stack

#### APSkills (`effects/skills.lua`)
AP-cost activated skills (Tier C) — 20+ skills with targeting and effects.
- `APSkills.can_use_skill(unit_id, skill)` — validation
- `APSkills.is_valid_target(unit_id, skill, target)` — target validation
- `APSkills.use_skill(unit_id, skill, targets, callback)` — execute skill
- `APSkills.get_available_skills(unit_id)` — list usable skills
- `APSkills.reset()` — clear skill state

#### Spells (`effects/spells.lua`)
Channel spell system — 49 channel spells with echo costs, targeting, and resolution.
- `Spells.get_echo_cost(player_key, card)` / `can_play_spell(player_key, card)` — validation
- `Spells.play_spell(player_key, card, targets)` — execute spell (echo deduction, hand removal, resolution)
- `Spells.is_valid_target()` / `passes_rank_filter()` / `passes_faction_filter()` / `check_spell_immunity()` — targeting
- `Spells._deploy_unit()` / `_return_unit_to_hand()` — unit manipulation helpers
- `Spells.has_granted_action()` / `consume_granted_action()` — spell-granted action tracking
- `Spells.reset()` — clear spell state

#### SpellsSwift (`effects/spells_swift.lua`)
Reactive swift spell system — 26 swift spells triggered by game events.
- `SpellsSwift.check_timing_window(window_type, context)` — check and resolve swift spells for a timing window
- `SpellsSwift.reset()` — clear swift state

Timing windows: `attack_declared`, `after_attack_roll`, `hit_scored`, `damage_about_to_be_dealt`, `ally_lethal_damage`, `enemy_defeated`, `first_activator_declared`, `action_resolved`.

#### Legacies (`effects/legacies.lua`)
21 legacy-skill handlers — persistent player-level effects. Keyed by **skill** name, not card name (`Legacies.register(player_key, skill_name)`), so this is a different count from the 10 cards of `card_type = legacy` in §3.
- `Legacies.register(player_key, skill_name)` — activate a legacy skill
- `Legacies.get_runefold_spells()` / `play_runefold_spell()` — Runefold Acquisition special
- `Legacies.resolve_entrap_the_mind()` — Entrap the Mind special
- `Legacies.reset()` — clear legacy state

**21 individual legacy handlers** (`Legacies._register_*`, counted in `lua/effects/legacies.lua`, 5,241 lines): Cursed Resolve, Essence Burst, Relentless Surge, Call the Fallen, Hammerhaft's Heritage, Liastrum Transmuter, Death's Whisper, Everlasting Heart, Andravon's Protection, Caldera's Fist, Divine Retribution, Dreadful Command, Warding Insight, Ark's Vision, Runefold Acquisition, Molech's Augury, Chaotic Impulse, Soul Tethering, Martyr's Vexillum, Tempest Scepter, Last Wail. **Everkeep Reliquary is no longer one of them** — Phase 2H-37 reclassified it from an `on_activation_start` auto-fire into an active relic (`effects/active_relics.lua`), because the auto-prompt clobbered itself against `action_choose_action` and never reached the seat.

Also public: `Legacies.can_play_runefold(player_key, card_name)`, `Legacies.get_available_actions(unit_id)`.

#### ActiveRelics (`effects/active_relics.lua`)
Enumerates the active-relic buttons currently usable by the activated unit; surfaced by `Phases._prompt_action` through the `engineActiveRelics` HUD panel. Covers Fang of the Damned (melee + ranged buttons, each gated on a valid target existing), Spelleater Mask (gated on a channel/swift in hand), and Everkeep Reliquary (gated on a relic in `State.relic_display`).
- `ActiveRelics.get_available(unit_id)` — button descriptors for the unit
- `ActiveRelics.reset()` — clear state

### Endgame

#### Endgame (`endgame.lua`)
Husk tracking, relic claiming, end phase orchestration, win conditions.
- `Endgame.spawn_husk(pos, relic_name)` / `remove_husk(id)` / `get_active_husks()` — husk lifecycle
- `Endgame.init_relic_deck(names)` / `draw_from_relic_deck()` / `refill_display()` — relic deck management
- `Endgame.can_claim_relic(unit_id, husk_id)` / `claim_relic(unit_id, husk_id, source)` — claim validation and execution
- `Endgame.check_win_conditions()` / `check_immediate_loss()` / `declare_winner(winner, reason)` — win condition detection
- `Endgame.process_end_phase(callback)` — orchestrate alternating claim rounds and win check

### Physical Layer

#### Bridge (`bridge.lua`)
Connects logical state operations to physical TTS objects, so card and unit movements update both the `State` tables and the visible Deck/Card/standee objects. 7,496 lines, 93 public functions — the largest module in the engine. Its header comment claims `Config, State, Events, Phases`; in practice it also calls `Movement` (28 sites), `EffectRegistry` (19), `Placement` (14), `Spells` (12), `Combat` (10), `Terrain`, `HudCompat`, `Actions`, `Engagement`, `Geometry` and `Endgame` — all of which load after it (see 1.2).
- **Deck/hand**: `draw_card()` / `draw_cards()` / `shuffle_deck()` / `move_deck_top_to_bottom()` / `take_deck_card_to_hand()` / `return_hand_to_deck()` / `discard_hand_card_by_name()`
- **Card routing**: `move_card_to_discard()` / `move_card_to_banish()` / `move_card_to_attachment_slot()` / `move_card_to_seeker_zone()` / `move_card_to_hand()` / `take_card_to_deployed_area()`
- **Standees**: `claim_standee_for_card()` / `take_standee_from_pool()` / `release_claimed_standee()` / `return_standee_to_origin()` / `standee_name_matches()`
- **Deployment**: `get_deployable_cards()` / `stage_unit()` / `validate_placement()` / `clamp_to_deployment_zone()` / `clamp_to_no_overlap()` / `place_unit()` / `deploy_unit()` / `move_unit()` / `ambush_deploy_ok()`
- **Bidding**: `spawn_bid_zones()` / `store_bid_card()` / `peek_bid_card()` / `reveal_bid_cards()` / `conceal_bid_card()` / `banish_bid_card()` / `return_bid_card_to_hand()`
- **Overlays and buttons**: `show_movement_range()` / `show_deployment_zones()` / `show_reinforcement_anchors()` / `show_placement_keepout_zones()` / `show_activate_buttons()` / `show_attack_target_buttons()` / `show_spell_target_buttons()` / `show_claim_buttons()` / `show_relic_display_buttons()` / `clear_unit_buttons()`
- **Relics**: `discover_relic_display()` / `attach_relic_to_unit()` / `move_relic_to_display_slot()` / `refill_relic_display_slot()` / `return_relic_to_deck()` / `draw_relic_to_unit()`
- **Seats and dice**: `detect_hot_seat()` / `refresh_hot_seat()` / `switch_seat_for_player()` / `get_player_die()`
- **Spatial helpers**: `get_base_radius()` / `rim_distance_inches()` / `within_rim()` / `corner_arc_points()` / `autocorrect_tolerance()`

#### Placement (`placement.lua`)
Setup-phase state machine for physical terrain and husk placement — drop validation, legal-position projection, keep-out hatching, tray capture/return. 2,483 lines. Depends on `Bridge` (27 call sites), `State`, `Config`, `Events`, `Geometry`, `Terrain` and `Endgame` — its header comment omits `Bridge` and `Endgame`.
- `Placement.start()` / `complete()` / `reset()` / `activate()` — lifecycle
- `Placement.drops_open()` — the drop-readiness predicate (not `stage ~= "done"`)
- `Placement.on_drop_terrain()` / `on_drop_husk()` / `confirm_pending()` / `cancel_pending()` / `request_skip()` — drop handling
- `Placement.validate_terrain_placement()` / `validate_husk_placement()` / `project_terrain_to_legal()` / `project_husk_to_legal()` / `check_size_order()` — legality
- `Placement.capture_terrain_tray()` / `capture_husk_tray()` / `compute_terrain_tray_slots()` / `discover_terrain_bags()` / `discover_husks()` / `return_husk_to_tray()` — tray management
- `Placement.auto_place_husks()` / `spawn_husk_at()` / `build_keepout_hatch()` / `rehydrate_after_reload()` — placement and reload recovery

### Presentation

#### HudCompat (`hud_compat.lua`)
Interface layer for per-model HUD scripts (88 existing model scripts, ~500 lines each).
- `HudCompat.modify_health(obj, amount)` / `modify_max_health(obj, amount)` — HP sync
- `HudCompat.set_initial_state(obj, state)` — initialize HUD
- `HudCompat.modify_condition(obj, name, amount)` / `modify_aura(obj, amount)` / `modify_move_range(obj, amount)` — status sync
- `HudCompat.set_activated(obj, activated)` — activation visual

All calls go through `obj.call()` to the per-model Lua scripts. Model scripts are preserved unchanged.

#### UI_Engine (`ui.lua`)
Screen-space UI management for game state display.
- `UI_Engine.init()` / `show()` / `hide()` / `update()` — UI lifecycle

### Data & Testing

#### Cards (`cards.lua`)
Auto-generated card database (`CARD_DB` table). 184 cards with stats, types, factions, skills, echo costs, ability text.

#### CardIdMap (`card_id_map.lua`, `card_id_map_overrides.lua`)
`CARD_ID_MAP` — generated TTS `CardID` integer to canonical card name (480 lines), plus 13 hand-maintained overrides for seeker and seeker-legacy tiles whose perceptual-hash match exceeded the safe Hamming threshold of 16.

#### CardSpawnDb (`data/card_spawn_db.lua`)
Generated `CARD_SPAWN_DB` — spawn metadata (card/sheet IDs, face and back URLs, sheet dimensions) for every attachment, channel, swift and unit card. 1,312 lines. Consumed by `DebugSpawn` (and since 2026-12-27 by `DecksUI` / `DeckBuild`, so it is no longer debug-only).

#### DebugSpawn (`debug_spawn.lua`)
Spawns a physical card into a player's hand zone for any entry in `CARD_SPAWN_DB`, so content-verification sweeps can reach cards a precon hand never draws. Driven from chat via `!give <scope> <name>`.
- `DebugSpawn.find(query)` — case-insensitive substring match; returns nil plus a candidate list on ambiguity
- `DebugSpawn.give(card_name, player_key)` — spawn into hand

#### DebugOverlay (`debug_overlay.lua`)
Chat-command-driven visualizers for engine state; currently terrain sub-region polygons (red = tall, yellow = short) so authors can check that editor-drawn polygons land on the printed obstacle art.
- `DebugOverlay.show_terrain_regions()` / `hide_terrain_regions()` / `toggle_terrain_regions()`
- `DebugOverlay.scan_and_register_terrain()` — register terrain from table objects
- `DebugOverlay.handle_chat(message, player)` — dispatch for `!give` and the region commands

#### ModIntegrity (`mod_integrity.lua`)
On-load detectors that warn when the mod is missing a required out-of-band patch. A Workshop re-download reverts every mod-side patch at once, so each silently-regressing patch needs a detector here. Both current checks (the `ModifyMaxHealth` double-bump, and standee HP click handlers) share one `getAllObjects()` walk.
- `ModIntegrity.check_all()` — run all detectors and print warnings

#### TestRunner (`test_harness.lua`)
In-TTS test framework with TCP bridge integration.
- `TestRunner.register(name, fn)` — register a test
- `TestRunner.run(pattern)` — run matching tests
- `TestRunner.run_all()` — run all registered tests

#### Main (`main.lua`)
TTS lifecycle callbacks: `onLoad`, `onSave`, `onUpdate`, `onObjectPickUp`, `onObjectDrop`, button click handlers.

## 3. Card Coverage

**184/184 cards implemented** across all 8 types and 4 factions plus neutrals.

### By Card Type

| Type | Count | Implementation |
|------|:-----:|----------------|
| Unit | 54 | Skills via StatMods/Templates/APSkills; no per-card code for most |
| Channel | 49 | Individual resolvers in `effects/spells.lua` |
| Swift | 26 | Reactive resolvers in `effects/spells_swift.lua` |
| Attachment | 16 | Skills registered via `EffectRegistry.equip_attachment()` |
| Relic | 15 | Skills + claiming via `Endgame` module |
| Legacy | 10 | Individual handlers in `effects/legacies.lua` |
| Seeker | 10 | Skills via StatMods/Templates/APSkills |
| Terrain | 4 | Registered via `Terrain.register_terrain()` |

### By Implementation Tier

| Tier | % | Description | Approach |
|------|:-:|-------------|----------|
| A | ~40% | Data-driven stat mods, passives | `StatMods.register_effect()` — no per-card code |
| B | ~25% | Pattern-based auras, triggers | `Templates.register_effect()` — declarative templates |
| C | ~20% | Custom handlers, AP-cost skills | `APSkills` individual skill handlers |
| D | ~15% | Complex spells, swift timing, legacies | `Spells`, `SpellsSwift`, `Legacies` — per-card resolvers |

### Skill Taxonomy

110 skills defined in `data/skill_taxonomy.json` with per-level descriptions and AP costs. Skills are referenced by name in card data and dispatched through `EffectRegistry.register_unit_skills()`.

## 4. Test Coverage

**4,258 `it()` blocks across 62 spec files in `spec/`.** A full `busted` run on 2026-08-15 reported
**4,297 successes / 0 failures / 0 errors / 0 pending in 11.36 s**.

These are two different measures and are deliberately reported separately:

| Number | What it counts | How measured |
|---|---|---|
| 4,258 | `it()` blocks written in the source | `grep -cE '^\s*it\s*\('` summed over `spec/**/*_spec.lua` |
| 4,297 | test cases busted actually ran and passed | the `successes` field of the busted summary line |

The runtime figure is the larger of the two because 15 `it()` source lines sit inside `for` loops
(e.g. `spec/main_spec.lua:1638`, `spec/effects/spells_spec.lua:5992`,
`spec/effects/spells_swift_cps_spec.lua:144`) and each expands into more than one test at run time.
No attempt has been made to reconcile the two to a single number.

`spec/` totals 106,415 lines. Build output: **76,805 lines / 3,420,653 chars** of `LuaScript`
(source: 76,698 lines across 36 modules).

### By Spec File

| Spec File | `it()` blocks | Area |
|-----------|:-----:|------|
| `spec/bridge_spec.lua` | 454 | Physical bridge: decks, cards, standees, overlays, buttons |
| `spec/phases_spec.lua` | 372 | Phase transitions, refresh, deck helpers |
| `spec/ui_spec.lua` | 372 | Engine HUD panels and prompts |
| `spec/effects/legacies_spec.lua` | 278 | Legacy handlers |
| `spec/effects/spells_spec.lua` | 229 | Channel spells |
| `spec/effects/skills_spec.lua` | 217 | AP-cost skills |
| `spec/effects/templates_spec.lua` | 181 | Template effects (auras, triggers, passives) |
| `spec/placement_spec.lua` | 148 | Terrain/husk placement state machine |
| `spec/effects/registry_spec.lua` | 139 | Effect registration, attachments |
| `spec/movement_spec.lua` | 139 | Movement, LoS/LoE, deployment |
| `spec/state_spec.lua` | 138 | State model, serialization, snapshots |
| `spec/effects/spells_swift_spec.lua` | 127 | Swift spells |
| `spec/actions_spec.lua` | 121 | Activation, AP, attack flow |
| `spec/combat_spec.lua` | 116 | Combat resolution, damage, defeat |
| `spec/action_ui_spec.lua` | 111 | Action-phase prompt wiring |
| `spec/bidding_spec.lua` | 100 | Initiative/setup bid, mulligan |
| `spec/terrain_spec.lua` | 86 | Terrain skills |
| `spec/endgame_spec.lua` | 72 | Husks, relics, win conditions |
| `spec/s28_ambush_deploy_spec.lua` | 71 | S28: Ambush deploy on Concealing terrain |
| `spec/main_spec.lua` | 69 | TTS lifecycle and click handlers |
| `spec/test_harness_spec.lua` | 66 | In-TTS test framework |
| `spec/events_spec.lua` | 56 | Event bus |
| `spec/hud_compat_spec.lua` | 55 | Per-model HUD compatibility |
| `spec/s28_runefold_spec.lua` | 41 | S28: Runefold Acquisition reaching a seat |
| `spec/setup_spec.lua` | 36 | Game setup |
| `spec/s28_predamage_window_spec.lua` | 29 | S28: pre-damage timing window |
| `spec/geometry_spec.lua` | 28 | Footprint and polygon math |
| `spec/s28_immunity_dedup_spec.lua` | 26 | S28: immunity-walk dedup |
| `spec/effects/stat_mods_spec.lua` | 23 | Stat modifier system |
| `spec/engagement_spec.lua` | 22 | Engagement tracking |
| `spec/config_spec.lua` | 21 | Constants, echo formula |
| `spec/endgame_ui_spec.lua` | 20 | End-phase prompts |
| `spec/s28_echo_picker_spec.lua` | 20 | S28: echo picker |
| `spec/s28_papercuts_spec.lua` | 18 | S28: assorted papercut fixes |
| `spec/cards_spec.lua` | 17 | Card database integrity |
| `spec/s28_attachment_reflow_spec.lua` | 17 | S28: attachment card reflow |
| `spec/undo_spec.lua` | 17 | Undo system |
| `spec/effects/s28_spell_recall_spec.lua` | 14 | S28: spell recall |
| `spec/setup_order_spec.lua` | 14 | Setup step ordering |
| `spec/effects/s28_swift_contract_spec.lua` | 13 | S28: swift resolver completion contract |
| `spec/edge_cases_spec.lua` | 12 | Edge cases, simultaneous loss |
| `spec/effects/active_relics_spec.lua` | 12 | Active-relic button enumeration |
| `spec/setup_deck_scan_spec.lua` | 12 | Deck-box scanning |
| `spec/debug_spawn_spec.lua` | 11 | !give debug spawner |
| `spec/effects/spells_swift_cps_spec.lua` | 11 | Counter-spell chain resolution |
| `spec/mod_integrity_spec.lua` | 11 | Mod-patch detectors |
| `spec/s28_attachment_guids_spec.lua` | 11 | S28: attachment GUID tracking |
| `spec/s28_echo_sarstan_spec.lua` | 10 | S28: Sarstan echo interaction |
| `spec/regression_retaliation_cleave_spec.lua` | 9 | Regression: retaliation + Cleave |
| `spec/bridge_deck_resolution_spec.lua` | 8 | Deck-object resolution |
| `spec/integration_spec.lua` | 8 | End-to-end game flows |
| `spec/phases_discard_picker_spec.lua` | 8 | Discard picker prompt |
| `spec/s28_card_stranding_spec.lua` | 8 | S28: card stranding |
| `spec/effects/resolution_spec.lua` | 6 | Resolution stack |
| `spec/effects/validation_spec.lua` | 6 | Card validation pass |
| `spec/regression_everkeep_activation_flow_spec.lua` | 6 | Regression: Everkeep activation flow |
| `spec/phases_position_picker_spec.lua` | 5 | Position picker prompt |
| `spec/card_data_integrity_spec.lua` | 4 | Card data integrity |
| `spec/card_id_map_spec.lua` | 2 | CardID -> name map |
| `spec/regression_carrier_killed_by_counterattack_spec.lua` | 2 | Regression: relic carrier killed by counterattack |
| `spec/setup_multi_deck_spec.lua` | 2 | Multi-deck setup |
| `spec/performance_spec.lua` | 1 | 10v10 three-round smoke test |

### Additional Test Infrastructure

- **TTS mock layer** (`spec/tts_mock.lua`): TTS API stubs (object creation, GUIDs, `Wait`, `UI`, etc.) for offline testing. It is the only non-spec `.lua` file in `spec/`.
- **In-TTS test harness** (`lua/test_harness.lua`): TCP bridge for pushing code to TTS and running tests against the live mod.
- **Pre-commit hooks**: StyLua (formatting) + Luacheck (linting) run on every commit.

## 5. Known Limitations

1. **Hot-seat only** — Both players controlled from the same TTS client. No network multiplayer enforcement (no hidden information protection beyond TTS hand zones).

2. **Single-level undo** — Only the most recent pre-dice action within the current activation can be undone. Undo does not restore event bus handler state, so it's intentionally limited to before randomness is introduced.

3. **TTS API mocked in tests** — Physical object positioning, model spawning, and HUD updates are stubbed in busted tests. Full physical correctness requires in-TTS testing.

4. **Alternative game modes not implemented** — Only the Standard game mode is supported. Demo, Allegiance, and Nemesis modes from the rulebook are not included.

5. **No AI opponent** — Planned for Stage 3. The engine provides all the interfaces an AI would need (see Section 6).

6. **Performance untested at scale** — The 10v10 smoke test passes in ~1.5s offline, but TTS runtime with physical objects may differ. No profiling of the actual TTS environment has been done.

7. **Terrain LoS uses simplified geometry** — Terrain obscuring uses 2D center-to-center ray-circle intersection. Complex terrain shapes (non-circular) are approximated.

## 6. Stage 3 Interface Recommendations

The engine is designed to support an AI bot through four integration points:

### 6.1 State Query API

The bot reads game state through `State` directly:
- `State.current_phase` — what phase we're in
- `State.units` — all units with positions, stats, health, skills, attachments
- `State.players[pk].hand` / `.deck` / `.echo` / `.mastery` — player resources
- `State.husks` / `State.relic_display` / `State.relic_deck` — relic state
- `State.initiative` / `State.round` — game progression

### 6.2 Legal Action Enumeration

Suggested new functions for Stage 3:

```lua
-- All legal moves for a unit (filtered by validate_move/charge/shift)
Bot.legal_moves(unit_id) → {{type="move", dest={x,y,z}}, {type="charge", target_id=...}, ...}

-- All legal attacks
Bot.legal_attacks(unit_id) → {{target_id=..., attack_type="melee"|"ranged"}, ...}

-- All playable spells
Bot.legal_spells(player_key) → {{card_name=..., valid_targets={...}}, ...}

-- All usable AP skills
Bot.legal_skills(unit_id) → {{skill_name=..., valid_targets={...}}, ...}

-- Activatable units
Bot.activatable_units(player_key) → {unit_id, ...}
```

These wrap existing validation functions (`Combat.validate_melee_attack`, `Movement.validate_move`, `Spells.can_play_spell`, `APSkills.can_use_skill`, `Actions.can_activate`).

### 6.3 Action Execution API

The bot takes actions through existing engine functions:
- `Actions.begin_activation(unit_id)` → `Actions.perform_attack(...)` → `Actions.end_activation()`
- `Spells.play_spell(player_key, card_name, targets)`
- `Movement.execute_move()` (via `Actions` wrapper)

### 6.4 Decision System Integration

The bot responds to prompts by setting `State._decision_auto_resolver`:
```lua
State._decision_auto_resolver = function(data)
    if data.type == "mulligan" then return bot:decide_mulligan(data) end
    if data.type == "initiative_bid_challenger" then return bot:decide_bid(data) end
    -- etc.
end
```

This is identical to how tests drive the game — the bot is just another resolver.

### 6.5 Suggested Additions

- `Bot.evaluate_state(player_key)` — heuristic game score (mastery, unit value, relic control, echo advantage)
- `Bot.simulate_attack(att, def, type)` — expected damage without executing
- Structured state snapshots (`State.snapshot()` already exists) for move-tree search
