# Stage 2: Malediction Digital Rules Engine

## Objective

Build a complete Malediction rules engine in Lua that runs inside Tabletop Simulator. The engine validates and enforces **all** game rules, manages game state, resolves all 200 card mechanics, and provides clear feedback to the player. This is a full digital port of the game's mechanics onto TTS — a standalone milestone.

The engine operates in hot-seat mode: one human controls both sides, with a "Pass to Player 2" button to switch perspective.

---

## Architecture

### Lua-Primary Design

The entire rules engine runs as Lua inside TTS. Python is used **only** for offline tooling (build scripts, card data generation, scraping).

**Rationale**:
- TTS's TCP External Editor Protocol is designed for developer tooling, not real-time game control. Connections are short-lived with race conditions.
- Swift spell timing windows need sub-action pauses and prompts. In Lua, this is a coroutine yield. Over TCP, it's complex async round-trips.
- State lives where it's used — no synchronization between Python and TTS objects.
- The rules aren't algorithmically complex, just numerous. Lua handles this fine.
- Stage 3 (AI bot) can query the Lua engine's state and legal-actions API from Python via TCP when needed — the clean API boundary enables this.

**Python's role** (offline only):
- `scripts/build_lua.py` — Concatenate Lua modules into single Global script, inject into TTS save
- `scripts/gen_card_db.py` — Convert `data/card_database.json` + `data/skill_taxonomy.json` → Lua table
- `scripts/tts_test_bridge.py` — TCP bridge: push code to TTS, run named tests, capture structured JSON results
- Existing scripts: `scrape_cards.py`, `card_editor.py`, `catalog_objects.py`, `extract_card_samples.py`

### Multi-File Build System

TTS allows only one Global Lua script. Source code lives in multiple files under `lua/` and is assembled by `scripts/build_lua.py`.

```
lua/
  _build_order.txt          -- Ordered list of files to concatenate
  main.lua                  -- onLoad, onSave, onUpdate, TTS event callbacks
  config.lua                -- Constants, GUID registry, scale factors
  state.lua                 -- Game state model
  phases.lua                -- Phase state machine
  actions.lua               -- Action validation and execution
  combat.lua                -- Attack resolution, damage, defeat
  movement.lua              -- Distance, LoS/LoE, pathing
  engagement.lua            -- Engagement tracking
  events.lua                -- Event bus
  effects/
    registry.lua            -- Effect registration and lookup
    stat_mods.lua           -- Tier A: data-driven modifiers
    templates.lua           -- Tier B: pattern-based handlers
    skills.lua              -- Tier C: custom skill handlers
    spells_channel.lua      -- Channel spell handlers
    spells_swift.lua        -- Swift spell handlers + timing windows
    legacies.lua            -- Legacy global effects
    relics.lua              -- Relic ability handlers
  targeting.lua             -- Target selection UI
  ui.lua                    -- Screen-space UI management
  cards.lua                 -- Card database (auto-generated from JSON)
  setup.lua                 -- Game setup (ported from existing mod)
  deploy.lua                -- Deployment rules and zone management
  bidding.lua               -- Initiative and setup bids
  hud_compat.lua            -- Interface with per-model HUD scripts
  test_harness.lua          -- Built-in state consistency checks
```

Build process:
```bash
python scripts/build_lua.py --save "Saves/TS_Save_1.json" --output "Saves/TS_Save_1.json"
```

The build script reads `lua/_build_order.txt`, concatenates files with section markers (`-- ===== module_name.lua =====`), and replaces the `LuaScript` field in the save JSON. Lua 5.2 in TTS has no `require()` — all modules are concatenated into a single flat script. Top-level declarations use global tables (e.g., `State = {}`, `Events = {}`) to avoid name collisions.

### Existing Mod Integration

**Clean rewrite**: The Global script is rewritten from scratch, using the existing code as reference. Per-model scripts are **preserved** and interfaced via `obj.call()`.

| Component | Treatment |
|-----------|-----------|
| Global script (3,115 lines) | Rewritten → new modular engine |
| Per-model HUD scripts (~500 lines × 88 models) | Preserved. Read health/conditions via `obj.call()` |
| Deck spawner scripts (4 × ~340 lines) | Preserved. Hook into deck import to capture card type info |
| Mastery tracker scripts (4 × 257 lines) | Preserved. Engine reads/writes values programmatically |
| XML UI definition | Rewritten → new panels for engine + preserved existing panel structure |

**Key functions ported from existing Global script** (see `mod_extracts/global_script.lua`):
- `setupBasic()` and variants — game mode setup
- `createDeploymentButtons()` / `chooseDeploymentZone()` — deployment zone selection
- `endRound()` — round/echo management
- `showDeckSpawner()` / camera management
- Dialog/tutorial flow
- `confirmPlayAgain()` — game reset

### Hot-Seat Play

Both players controlled by one human. "Pass to Player 2" button:
- Rotates camera to face the other player's side
- Updates UI to show new active player's perspective
- Both hands visible (hot-seat assumption — no hidden information enforcement)

---

## Inputs & References

| Resource | Location | Purpose |
|----------|----------|---------|
| Stage 1 report | `docs/reports/stage1_report.md` | Mod structure, object inventory, code analysis |
| Full game rules | `docs/reference/game_rules.md` | Complete authoritative rules reference |
| Card database | `data/card_database.json` | 184 cards: stats, types, factions, skills, echo costs |
| Skill taxonomy | `data/skill_taxonomy.json` | 110 skills: per-level descriptions, AP costs |
| Card effect overview | `docs/architecture/card_effects_overview.md` | Event bus design, tier classification |
| Tier A mechanics | `docs/architecture/card_effects_tier_a.md` | Data-driven stat mods (~44 mechanics) |
| Tier B mechanics | `docs/architecture/card_effects_tier_b.md` | Pattern-based templates (~46 mechanics) |
| Tier C mechanics | `docs/architecture/card_effects_tier_c.md` | Custom handlers (~56 mechanics) |
| Tier D mechanics | `docs/architecture/card_effects_tier_d.md` | Complex interactions (~69 mechanics) |
| TTS platform reference | `docs/reference/tts_platform.md` | Lua API, TCP protocol, file formats |
| Existing Global script | `mod_extracts/global_script.lua` | Reference for setup/UI porting |
| Model script sample | `mod_extracts/sample_model_script.lua` | Per-model HUD interface reference |
| Tracker script | `mod_extracts/mastery_tracker_script.lua` | Echo/mastery tracker interface |
| Deck spawner script | `mod_extracts/deck_spawner_script.lua` | carde.io integration reference |
| XML UI definition | `mod_extracts/xml_ui.xml` | Existing UI panels reference |

---

## Game Rules Summary

> Full authoritative rules: `docs/reference/game_rules.md`. This section highlights implementation-critical rules only.

### Round Structure

Each round has 4 phases in strict order:

1. **Refresh** (skip round 1): Refresh all exhausted units. Draw 2 cards. Gain echo = min(round × 2, 10). Initiative bid. **Empty deck on draw = instant loss.**
2. **Deploy**: Initiative player picks who deploys first. Each player deploys units + items (paying echo). Standard deploy (within 6" quarter-circle zone) or reinforcement (within 1" of unengaged owned ally from prior round). Items equipped to deploying or unengaged battlefield units.
3. **Action**: Initiative player picks who activates first. Alternate activating one unit each. Exhaust unit → gain 2 AP → spend on actions → declare end. One channel spell per activation (free, between actions). Continue until no refreshed units on either side.
4. **End**: Initiative player picks who claims first relic. Alternate claiming. Check win conditions.

### Actions

| Action | AP | Key Rules |
|--------|:--:|-----------|
| Move | 1 | Up to Speed". Provokes retaliation from engaged enemies. Can't pass through models/obstacles. |
| Attack (melee) | 1 | Target within 1" + LoE. |
| Attack (ranged) | 1 | Target within Range + LoS. Provokes retaliation if engaged. |
| Charge | 2 | Target within 2×Speed, LoS, not already engaged with charger. Provokes retaliation. Move + melee attack. |
| Shift | 2 | Straight LoS line to destination within Speed. No retaliation. Can squeeze through narrow spaces. |

### Combat Resolution

Roll d20 + ACC vs target's DEF:
- **Natural 20**: Critical hit. Damage = power_hit + power_graze. DEF ignored.
- **Total ≥ DEF**: Hit. Damage = power_hit.
- **Total < DEF**: Graze. Damage = power_graze.
- **Natural 1**: Critical graze. Damage = exactly 1. No power modifiers apply.

### Engagement & Retaliation

- Engaged = enemy within 1" with LoE. Mutual.
- Retaliation = free melee attack triggered when engaged enemy moves, charges, or ranged attacks. Resolves BEFORE provoking action. No retaliation chains.

### Defeating Units

- Damage ≥ remaining health → defeated. Card + items to discard. Opponent gains mastery = unit cost + attachment costs.
- Seeker → returns to seeker zone (not discard). Can be replayed.
- Relic carrier → husk at position, relic to bottom of deck, owner loses 10 mastery.

### Win Conditions

- All battlefield relics equipped to your allies → you win.
- 40+ mastery at end of End Phase → highest mastery wins.
- Must draw from empty deck → you lose.

---

## Card Effect System

> Full classification: `docs/architecture/card_effects_overview.md` and `card_effects_tier_a.md` through `card_effects_tier_d.md`.

### Event Bus

Cards register handlers on game events when entering play, deregister when leaving.

Core events (built incrementally — phase annotations show when each is introduced):

| Event | When Fired | Introduced |
|-------|-----------|:----------:|
| `on_phase_change(old, new)` | Phase transitions | 2A |
| `on_deploy(unit, player)` | Unit placed on battlefield | 2D |
| `on_activate(unit)` | Unit begins activation | 2D |
| `on_activation_end(unit)` | Unit ends activation | 2D |
| `on_move_declared(unit)` | Before move resolves | 2D |
| `on_move_resolved(unit)` | After move completes | 2D |
| `on_attack_declared(attacker, defender, type)` | Before attack roll | 2D |
| `on_attack_roll(attacker, defender, roll)` | After d20 rolled | 2F |
| `on_attack_resolved(attacker, defender, result)` | After damage applied | 2D |
| `on_damage_about_to_be_dealt(source, target, amount)` | Before damage applied | 2D |
| `on_damage_dealt(source, target, amount)` | After damage applied | 2D |
| `on_defeat(unit, killer)` | Unit destroyed | 2D |
| `on_engage(unit_a, unit_b)` | Units become engaged | 2D |
| `on_spell_played(spell, caster, targets)` | Spell begins resolution | 2E |
| `on_spell_resolved(spell)` | Spell finishes | 2F |
| `on_card_drawn(card, player)` | Card drawn from deck | 2D |
| `on_card_discarded(card, player)` | Card enters discard | 2F |
| `on_item_equipped(item, unit)` | Attachment/relic equipped | 2D |
| `on_item_destroyed(item, unit)` | Attachment destroyed | 2F |

**Handler priority** (when multiple handlers respond to same event):
1. Replacement effects (Persist, Disembody) — may cancel event
2. Prevention effects (Resistance, Protection, Ward spells) — reduce/prevent
3. Triggered effects (Cleave, Death Throes, Energy Drain) — react
4. Cleanup effects (remove temporary buffs) — always last

Within same priority, active player's effects resolve first.

### Mechanic Complexity Tiers

| Tier | % | Strategy | Per-card code? | Reference |
|------|:-:|----------|:--------------:|-----------|
| A | 40% | Stat modifier tables + boolean flags | No | `tier_a.md` |
| B | 25% | ~5 parameterized handler templates | No | `tier_b.md` |
| C | 20% | Per-card handler functions (5-30 lines each) | Yes | `tier_c.md` |
| D | 15% | Substantial custom code + multi-step UI | Yes | `tier_d.md` |

### Targeting Subsystem

Reusable flow for player-interactive effects:
1. `request_target(filter, prompt)` — e.g., `{type="ally", range=6, condition="not_engaged"}`
2. Valid targets highlighted (color tint or spawned indicators)
3. Player clicks valid target → callback with selection
4. Invalid clicks show error, don't advance

Variant: point-on-battlefield selection (for AoE spells, Teleport destination).
Variant: card zone browsing (show matching cards from deck/discard, let player pick N).

### Swift Spell Timing

Interrupt points in the action flow where swifts may be played:

1. Attack declared → Shifting Winds window
2. Spell declared → counter-spell window (Neutralizing Ward, Runefold Ward)
3. Attack rolled → Brewing Fate, Fortune's Favor window
4. Hit determined → Disembody window
5. Damage about to be dealt → Ward of Valcaris, Shield of Andravos, Retribution window
6. Action resolved → Arcane Mirroring window
7. Unit defeated → Back for More window

The engine checks if the player has a relevant swift in hand with enough echo. If so, prompt. If not, skip the window silently.

---

## Implementation Phases

Each phase is a **checkpoint**. After completing a phase, the implementer **prompts the user to confirm** whether to continue or stop for manual testing. The user may stop, test, provide corrections, and resume in a later session.

### Progress Tracking (CRITICAL)

Each phase **MUST** produce a progress document at `docs/progress/phase_2X.md` recording:
- What was implemented (files created/modified, functions added)
- What was deferred or descoped and why
- Issues encountered and how they were resolved
- Test results (each exit criteria item: pass/fail with notes)
- Decisions made that affect later phases
- Known limitations

**Subsequent phases MUST read ALL prior progress documents before starting.** This is how cross-session and cross-conversation continuity is maintained. Do not rely on conversation context — rely on the progress documents.

---

### Phase 2A: Build Pipeline & Core State

**Goal**: Establish the development workflow and basic game loop. Load the mod, advance through phases manually, see the state tracked.

**Entry criteria**: Branch exists, all reference docs available.

**Deliverables**:
- `scripts/build_lua.py` — Reads `lua/_build_order.txt`, concatenates Lua files, injects into TTS save JSON
- `scripts/gen_card_db.py` — Converts `data/card_database.json` + `data/skill_taxonomy.json` → `lua/cards.lua`
- Initial Lua modules:
  - `main.lua` — TTS lifecycle (onLoad, onSave, onUpdate, event callbacks)
  - `config.lua` — GUIDs for static objects (battlefield, zones, trackers), scale factor, constants
  - `state.lua` — Game state: players, round, phase, echo, mastery, unit registry, card zones (hand/deck/discard/banish/seeker), initiative
  - `phases.lua` — Phase state machine: Refresh → Deploy → Action → End with UI buttons to advance
  - `ui.lua` — Screen-space XML UI: phase indicator, round, active player, echo, mastery, AP (when applicable), advance-phase buttons, pass-to-player button
  - `setup.lua` — Ported from existing: main menu, game mode selection, deck spawner activation, deployment zone selection, camera management, play-again flow
  - `cards.lua` — Card database as Lua tables (auto-generated)
  - `hud_compat.lua` — Read/write per-model health and conditions via `obj.call()`
  - `test_harness.lua` — TestRunner module (named test registry, assertion helpers, state consistency checks), `runTests()`/`listTests()` globals, debug button
  - Test state helpers in `state.lua`: `State.snapshot()`, `State.restore_snapshot()`, `State.reset_to_test_state()`, `State.add_test_unit()`
- `scripts/tts_test_bridge.py` — Python TCP bridge: push script to TTS, run tests, capture structured JSON results. Replaces previously-planned `test_engine.py`
- Refresh phase automation: refresh all units (rotate upright), draw 2 cards from deck, gain echo
- Hot-seat "Pass to Player 2" button

**Exit criteria**:
- [ ] Build script produces valid TTS save with working mod
- [ ] Existing flow works: main menu → deck import → deployment zones → round tracker
- [ ] Phase transitions: Refresh → Deploy → Action → End → next round's Refresh
- [ ] Echo auto-increments correctly each round (min(round×2, 10))
- [ ] Card drawing works in refresh phase (2 cards from deck)
- [ ] "Pass to Player 2" switches camera perspective
- [ ] Per-model HUD still functions (health +/- buttons, condition toggles)
- [ ] Card database accessible: `CARD_DB["Tarok Beast"].stats.accuracy == 2`
- [ ] State persists across save/load (onSave/onLoad round-trip)
- [ ] TestRunner: `register()` and `run()` work — register a test, run it, get JSON result
- [ ] `tts_test_bridge.py run_test all` returns structured JSON with pass/fail from TTS
- [ ] `tts_test_bridge.py push_and_test` pushes built script, reloads TTS, runs tests
- [ ] `State.snapshot()` / `State.restore_snapshot()` round-trips correctly
- [ ] busted specs for `state.lua` pass offline

---

### Phase 2B: Movement & Spatial Rules

**Goal**: Units move correctly on the battlefield. Engagement and retaliation triggers work.

**Entry criteria**: Phase 2A complete. Progress doc reviewed.

**Deliverables**:
- Coordinate system calibration: determine TTS-units-to-game-inches ratio using battlefield tile (`0476b1`) dimensions vs. 30" game board
- Distance functions: `distance(pos1, pos2)`, `is_nearby(u1, u2)` (within 1"), `is_within(unit, target, range)`
- LoS: raycast from unit center to target edge, blocked by tall obstacles + other units (use `Physics.cast`)
- LoE: blocked by tall obstacles only
- Move action: validate distance ≤ Speed, blocked by obstacles for non-Flying units
- Charge action: validate target within 2×Speed, LoS exists, target not already engaged with charger
- Shift action: validate straight LoS line from origin to destination, distance ≤ Speed
- Engagement tracking: maintain engaged pairs list, update on unit position changes
- Retaliation trigger: prompt when move/charge/ranged attack declared while engaged ("Units X, Y can retaliate. Proceed?")
- Deployment zone validation: within 6" quarter-circle from selected corner
- Reinforcement deployment: within 1" of unengaged owned ally that was on battlefield before this deploy phase

**Exit criteria**:
- [ ] Move respects Speed limit (rejects moves beyond Speed)
- [ ] Move blocked by tall obstacles for non-Flying units
- [ ] Charge validates 2×Speed range and LoS to target
- [ ] Shift validates straight LoS line to destination
- [ ] Engagement detected when units within 1" with LoE
- [ ] Retaliation prompt on move from engaged position
- [ ] Deploy only within correct zone; reinforcement validates proximity
- [ ] Distance calculation matches expected game-inch values

---

### Phase 2C: Combat Resolution

**Goal**: Full attack sequence works. Units fight, take damage, get defeated. AP and activations enforced.

**Entry criteria**: Phase 2B complete. Progress doc reviewed.

**Deliverables**:
- Melee attack: validate target within 1" (or Reach range) + LoE
- Ranged attack: validate target within Range + LoS; provokes retaliation if attacker engaged
- Dice integration: roll existing d20 via `die.randomize()`, read result via `Wait.condition(fn, || die.resting)`
- Combat math: d20 + ACC vs DEF → crit hit / hit / graze / crit graze → damage
- Damage application: update model health via `obj.call('ModifyHealth', {amount = -N})`
- AP tracking: 2 AP on activation, deducted per action, displayed in UI
- Activation flow: click refreshed unit → exhaust (rotate) → UI shows AP → spend → declare end
- Alternating activations: enforce A-B-A-B, skip player with no refreshed units, end action phase when both done
- Unit defeat: damage ≥ remaining health → remove model, card to discard, mastery to opponent
- Seeker defeat: return to seeker zone instead of discard
- Husk on relic-carrier defeat: spawn husk at position, return relic to deck bottom, owner -10 mastery
- Echo deduction: deduct on deploy and spell play (basic channel slot tracking — "was a channel played this activation?" — actual spell effects come in Phase 2D+)
- `effective_stat(unit, stat_name, context)` — returns base stat for now, but structured so Phase 2D can layer modifiers

**Exit criteria**:
- [ ] Melee attack: target within 1", roll d20, resolve damage correctly
- [ ] Ranged attack: LoS check, range check, resolve damage
- [ ] Crit hit (nat 20) deals power_hit + power_graze
- [ ] Crit graze (nat 1) deals exactly 1
- [ ] AP: 2 per activation, costs enforced, can't act at 0 AP
- [ ] Alternating activations enforced (can't activate twice in a row)
- [ ] Defeated unit removed, mastery awarded
- [ ] Seeker returns to seeker zone on defeat
- [ ] Husk spawned on relic-carrier defeat
- [ ] Echo deducted for deploy and spell play

---

### Phase 2D: Event Bus & Tier A/B Effects

**Goal**: Card effect system online. ~65% of all mechanics work (data-driven + template-based).

**Entry criteria**: Phase 2C complete. Progress doc reviewed.

**Deliverables**:
- Event bus: `Events.register(event, source_id, handler_fn, priority)`, `Events.deregister(source_id)`, `Events.fire(event, ...)`
- Handler priority ordering and lifecycle (register on enter play, deregister on leave)
- `effective_stat()` now iterates active modifiers from skills, attachments, auras, conditions
- **Tier A — all ~44 mechanics** (see `tier_a.md`):
  - Pure stat mods: Power, Defense, Speed, Accuracy, Max Health, Range
  - Combat-context: Melee Expert, Ranged Expert, Deadly Shot, Ironclad
  - Conditional: Ambush, Berserk, Swarm, Shielded, Spell Strike
  - Movement: Flying (already in 2B), Nimble (no retaliation), Reach (3" melee), Boosting
  - Restrictions: Clumsy, Ranged Only, Reload, Man-at-Arms, Rally
  - LoS: Pinpoint, Obscuring, Veilpiercer
  - Relic passives: Boots of Celerity, Guardian's Aegis, Helm of Wrath
  - 14 attachment skill grants (merge skills on equip)
- **Tier B — all ~46 mechanics** (see `tier_b.md`):
  - Aura template: Aura of Fear, Aura of Fortitude, Inspire, Shield Wall, Bestow Regeneration, Noxious Fumes
  - On-activate: Regeneration, Decaying, Dash, Single Minded
  - On-defeat: Death Throes, Jinx, Martyr's Blessing
  - On-attack-resolved: Cleave, Hit and Run, Energy Drain, Devastate, Rend, Counterattack, Riposte, Recoil
  - Engagement: Dire, Draining Presence
  - Simple spells: Twin Flames, Healing Light, Valorous Command, Ward of Valcaris, Dark Bindings, Liastrum Stride, etc.
  - Terrain: Arcane, Boosting, Concealing, Hazardous, Obscuring

**Exit criteria**:
- [ ] Stat modifiers applied correctly (unit with Power attachment hits harder)
- [ ] Conditional modifiers work (Ambush only vs refreshed, Berserk only below half HP)
- [ ] Nimble prevents retaliation; Reach extends melee to 3"
- [ ] Reload limits ranged attacks to 1 per activation
- [ ] Auras affect nearby units (Aura of Fear -2 ACC to enemies within 6")
- [ ] Regeneration heals on activate; Decaying damages on activate
- [ ] Death Throes: AoE damage on defeat
- [ ] Cleave: free melee attack on nearby melee defeat
- [ ] Simple spells resolve (Healing Light heals, Twin Flames damages, Valorous Command grants attack)
- [ ] Terrain skills apply (Hazardous deals damage, Arcane reduces spell cost)
- [ ] Attachments grant skills to equipped unit, removed on unequip

---

### Phase 2E: Targeting Subsystem & Tier C Effects

**Goal**: Player-interactive card effects work. AP skills, moderate spells, unique passives.

**Entry criteria**: Phase 2D complete. Progress doc reviewed.

**Deliverables**:
- Targeting subsystem:
  - Unit target selection: highlight valid targets (color tint), click to select, reject invalid
  - Point-on-battlefield selection (for AoE centers, Teleport destinations)
  - Card zone browsing UI: show cards from deck/discard matching a filter, let player pick
  - Yes/No prompt system (for Persist, Protection, Overwatch, etc.)
- **Tier C — all ~56 mechanics** (see `tier_c.md`):
  - Simple target AP skills: Heal, Battle Cry, Curse, Pray, Spell Focus, Wild Strike
  - Multi-attack AP skills: Onslaught, Sweep, Smite, Overwhelm, Bombardment
  - Utility AP skills: Teleport, Reforge, Necromancy, Spell Recall, Call Spellbound, Spirit Master, Swap Spellbound
  - Unique passives: Dual Spell, Empower Spell, Empower Healing, Spell Immunity, Persist, Protection, Overwatch, Distract, Frenzied, Undying Will (legacy), Fevered Surge (legacy)
  - Moderate channel spells (~20): Adrenaline Rush, Unstoppable Rush, Telekinesis, Cataclysmic Blast, Convoke, Hunter's Sense, Rewrite Destiny, Shatter, etc.
  - Custom relic abilities: Fang of the Damned, Spelleater Mask, Reaper's Edge, Trapjaw Chain
  - Special attachments: Great Shield, Umberland Lantern
- Full channel spell flow: timing enforcement during activation, echo cost, targeting, resolution

**Exit criteria**:
- [ ] Targeting UI highlights valid targets, rejects invalid clicks
- [ ] Heal: select ally, recover health, once per ally per activation, 1 AP
- [ ] Onslaught: 3 sequential melee attacks with individual targeting
- [ ] Protection: prompt to absorb damage for nearby ally
- [ ] Overwatch: prompt when enemy moves within range (if unit refreshed)
- [ ] Persist: prompt to survive lethal by exhausting
- [ ] Telekinesis: select unit, select destination within 5"
- [ ] Convoke: browse deck for basic unit, add to hand, shuffle
- [ ] Frenzied: must activate before non-Frenzied allies
- [ ] Card browsing UI functional for deck/discard search effects

---

### Phase 2F: Swift Spells & Tier D Effects

**Goal**: All card mechanics implemented. Every card in the game works.

**Entry criteria**: Phase 2E complete. Progress doc reviewed.

**Deliverables**:
- Swift timing window system:
  - Interrupt points in attack/spell/activation flows (see Swift Timing section above)
  - Check hand for playable swifts at each point; prompt only when relevant
  - Swift resolution interrupts current flow, then resumes via coroutine
- Resolution stack: LIFO for nested effects (swift during attack during activation)
- **Tier D — all ~69 mechanics** (see `tier_d.md`):
  - Counter-spells: Neutralizing Ward, Runefold Ward, Reversion
  - Attack-reaction swifts: Brewing Fate, Fortune's Favor, Shifting Winds, Disembody, Retribution, Arcane Mirroring
  - Damage-response swifts: Ward of Valcaris (full version), Shield of Andravos, Resonant Guard, Price of Devotion, Rush of Salvation, Diehard
  - Activation-disruption swifts: Curse of Lethargy, Dreadheart's Presence, Endless Rage, Seize the Initiative
  - Economy/hand swifts: Drown in Oblivion, Enforce Balance, Death Undone, Echo of Sarstan
  - Complex deployment spells: Answer the Call, Dimension Breach, Duplicate, Decree of Valcaris, Deadly Bargain, Back for More, Consume Carcass, Ravenous Swarm
  - Multi-step spells: Entrap the Mind, Rippling Potential, Rites of Healing, Choice of Brutality, Dilemma of Fate, Mind Harvest, Pact of Demise, Spell Plunder, Death's Call, Demanifest
  - Legacy global effects: all 20 legacy skills
  - Complex relics: Tempest Scepter, Everkeep Reliquary, Martyr's Vexillum, Everlasting Heart
  - Deck manipulation: Barter, Call to Arms, Gift of Flesh
- Chain/loop detection for cascading legacy effects (Chaotic Impulse → spell → Molech's Augury → etc.)
- Solo-mode opponent choices: for Dilemma of Fate and similar "opponent decides" spells, the human player chooses for both sides (hot-seat assumption)

**Exit criteria**:
- [ ] Swift prompts appear at correct timing (only when relevant swift + enough echo)
- [ ] Counter-spells cancel spells before resolution
- [ ] Brewing Fate modifies roll after seeing d20 result
- [ ] Entrap the Mind: temporarily control enemy unit (spend up to 2 AP)
- [ ] Legacy effects apply globally to all owned units
- [ ] Resolution stack handles nested effects without corruption
- [ ] No infinite loops from chained effects
- [ ] All 184 cards have functional mechanics (or graceful fallback with warning log)

---

### Phase 2G: End Game, Win Conditions & Hardening

**Goal**: Complete, polished game from setup through victory. Final deliverable.

**Entry criteria**: Phase 2F complete. Progress doc reviewed.

**Deliverables**:
- Relic claiming flow (end phase):
  - Initiative player picks who claims first
  - Alternating claims
  - Validate: unit nearby husk (1"), not engaged, no enemies nearby husk (1")
  - Choose from relic display (faceup) or draw from deck
  - Replace drawn display card from deck
  - Attach relic to claiming unit (max 1 relic per unit)
  - Owner gains 10 mastery, remove husk
- Win condition detection and announcement:
  - All relics equipped to one player's allies → winner
  - 40+ mastery at end of End Phase → compare → winner
  - Empty deck on draw → loser
- Initiative bid flow:
  - Challenger (player without initiative) bids facedown card
  - Initiative holder may counter-bid or forfeit
  - Higher echo cost wins; ties go to challenger
  - Bid cards banished
- Setup bid flow (game start):
  - Simultaneous bid → winner chooses deployment zone OR initiative → loser gets the other
  - Tie → die roll decides
- Mulligan flow (game start):
  - Draw 7 → may mulligan (reshuffle, draw 7-N, N = mulligan count, max 5)
- Undo support: revert last pre-dice action (cancel move, undo target selection)
- Graceful unknown-effect fallback: log warning (`"[SkillName] not implemented — skipping"`), continue game
- Edge cases: empty deck during draw, all units defeated, simultaneous win conditions
- Performance: verify no lag with 10+ units per side (aura scans, event handlers)
- **`docs/reports/stage2_report.md`**: Architecture summary, API reference, card coverage, known limitations, Stage 3 interface recommendations

**Exit criteria**:
- [ ] Complete game playable: setup → deploy → action → end → rounds → victory
- [ ] Relic claiming works: approach husk, claim relic, gain mastery
- [ ] All win conditions detected and announced
- [ ] Initiative bidding works each round
- [ ] Setup bid and mulligan work at game start
- [ ] Undo reverts last action (pre-dice only)
- [ ] No crashes or hangs in normal play
- [ ] Performance acceptable with full warbands
- [ ] Stage 2 report complete

---

### Phase 2H: UI Polish & Feedback

**Goal**: Address UI/UX issues discovered during manual playtesting. Improve setup flow, add missing features, and make the engine usable as a Workshop mod.

**Entry criteria**: Phase 2G complete. Engine functionally complete.

**Deliverables**:
- Build pipeline mod support: `--mod` flag injects into Workshop mod alongside save
- Draggable engine HUD banner (no longer hardcoded to top of screen)
- Seeker deck selection UI:
  - Panel shows after clicking "Standard Game" with all 10 seekers organized by faction
  - Independent Red/Blue column selection with visual feedback
  - "Skip" option to use Deck Importer instead
  - Automatic deck box unpacking (cards, models, terrain positioned correctly)
- Save/load correctness:
  - `State.setup_started` flag prevents duplicate object cloning on reload
  - Proper HUD/menu state restoration
- Feedback-driven improvements from manual testing. **Bounded** as of 2026-08-16 (S30): this
  bullet is no longer open-ended -- see **Phase 2 closure** below for the exit criterion it
  now answers to.

**Exit criteria**:
- [ ] Build pipeline supports both save and mod targets
- [ ] Engine HUD is draggable
- [ ] Seeker selection UI works for both players
- [ ] Deck boxes unpack correctly (cards, models, terrain in right positions)
- [ ] Save/load does not duplicate objects or break UI state
- [ ] All busted tests pass
- [ ] No luacheck warnings

---

### Phase 2 closure

**Why this section exists.** Phase 2H's last deliverable read *"Ongoing: additional feedback-driven
improvements as manual testing continues"* with no exit criterion attached. Phases 2I-2P
(sessions S22-S29, eight progress documents) are all execution of that one open-ended bullet.
Everything else in this spec -- 2A through 2H -- is measurably built. Nothing could cross a finish
line that was never drawn, which is the structural reason the project felt like it was spinning on
carry-overs. This draws it.

**Phase 2 is done when all three hold:**

1. **Everything documented is implemented.** No card, skill, legacy or relic in the reference
   layer has absent or no-op engine code. "A resolver exists" is not the bar; "the seat can
   deliver the printed effect" is.
2. **A game runs end-to-end to victory.** Setup -> deploy -> action -> end -> rounds -> a win
   condition detected and announced, driven through the mod's own startup chain and captured.
   (This is Phase 2G's own exit criterion, which has never been demonstrated in one run.)
3. **Every card is covered in the engine with at least one working example.**

**The defer rule (adopted 2026-08-16, applies without asking).** A defect is deferred to the
post-close interactions session **only** if it needs **(i)** two or more specific cards/mechanics
to coincide, or **(ii)** a rare lifecycle sequence (reload mid-flow, equip -> unequip -> re-equip,
a summon dying then respawning) -- **and** cannot be reached by ordinary play of a single card.
Everything else is fixed in the session that finds it.

**Explicitly out of scope for the close**, in this order after it:

- **Corner-case interactions between multiple cards/mechanics** -- one session, immediately after
  Phase 2 closes.
- **Undo semantics** -- explicit user decision, 2026-08-16 (S30). *Movement undo works and is
  accepted as-is; everything else about undo waits.* The direction when it is revisited: **only basic
  actions that resolved without any additional effect should be undoable** -- not spells, and not an
  action that triggered a sequence of further effects. That is a rules change, not a repair (five
  sites push an undo snapshot; the question is which may survive an effect firing), which is why it
  sits here rather than inside the close.
  ⚠️ This item does **not** satisfy the defer rule above -- it is one card and ordinary play. It is
  deferred by decision, not by rule, so a later session should not "correct" it back into scope.
- **UI polish and deep-rule refinement** -- after that, before Stage 3.

**Exit criteria (Phase 2)**:
- [ ] Zero cards with absent or no-op engine code
- [ ] 75/75 spells deliver their printed effect from a seat
- [x] **All 9 of 9 doors walk `target_slots`** -- **met 2026-08-17 (S32)**. The nine-door register
      with sites and status is [`answer_protocol.md`](../architecture/answer_protocol.md) §5 -- check
      this criterion against that table, not against a count in prose. (This line said "all **six**"
      until 2026-08-17: six was S30's number and nobody re-counted when S31 added the two nested
      doors and found the ninth. It then said "1-8 of 9" for one session.)
- [x] **All 11 timing windows reach a seat.** ✅ **MET IN S33** -- the eight bare two-argument
      emitters were converted (four in `Actions.perform_attack`, three in `Actions.begin_activation`,
      `ally_lethal_damage` in `Combat.apply_damage`), each dual-armed so bare callers keep the EXACT
      two-argument call. The table with sites and status is
      [`answer_protocol.md`](../architecture/answer_protocol.md) §5 -- check this criterion against
      that table, not against a count in prose. Seven windows were driven live in a real game and
      three headline captures taken; `action_resolved` is spec-only so far (`phase_2t.md` §4).
      ⚠️ **MEETING IT DID NOT MAKE ALL ELEVEN CARDS DELIVER**, and the two criteria must not be
      conflated: opening a window makes its cards OFFERABLE, and a card whose def cannot collect the
      targets its resolver reads then charges echo for nothing.
      ✅ **Both halves are now closed.** `SpellsSwift.SUPPRESSED_REACTIONS` was emptied in S34
      (Rush of Salvation via the anchored `position` kind, Fortune's Favor via `roll`), and
      **`action_resolved` — the last window never opened at a table — was driven live in S35**:
      Arcane Mirroring offered at the responder's seat off a 1-AP attack, played, and the mirrored
      attack resolved for real damage.
- [x] **One complete game driven setup -> victory, captured** -- **met 2026-09-05 (S34)**: nine
      rounds from `setupVeteran` to `game_over` through the real decisions, player1 /
      relic_dominance 44-0, endgame screen captured (`s34_victory.png`). Zero engine defects found
      by the full game; three driver traps recorded in `driving_the_game.md` §8.9.
- [x] **The deferred-interactions register is written down, not implied** -- **met 2026-09-06
      (S35)**: [`deferred_interactions.md`](../architecture/deferred_interactions.md). Rows had been
      scattered across `game_sequence.md` §2, `answer_protocol.md` §§6-9, `verification_spells.md`,
      `driving_the_game.md` §7, a dozen progress logs, and -- for six rows -- **only in code
      comments**. The register also carries the eleven source contradictions found while writing it.

---

## Testing Strategy

### Two-Tier Architecture

| Tier | Tool | Speed | Requires TTS? |
|------|------|-------|:-------------:|
| Offline | busted + `spec/tts_mock.lua` | ~1s | No |
| In-TTS | `scripts/tts_test_bridge.py` via TCP | ~5-15s | Yes |

Development iterates on **Tier 1 first** (fast offline tests), then validates with **Tier 2** (in-TTS integration). Both tiers run during regression.

### Autonomous Development Cycle (Per Rule)

1. Write rule logic + busted spec + in-module TestRunner tests (always together)
2. Format (stylua) + lint (luacheck) + run busted → iterate until passing
3. Build into TTS save → push via bridge → run all tests → iterate on failures
4. Full regression (busted + in-TTS) before moving to next rule
5. Max retries: 5 (offline), 3 (TTS). Escalate to human if exhausted.

### Built-in TestRunner (Phase 2A+)

`lua/test_harness.lua` provides a named test registry with assertion helpers:

```lua
TestRunner.register("combat.melee_hit", function(ctx)
    -- setup, act, assert with ctx.assert_eq / ctx.assert_true / etc.
end, {tags = {"combat"}, description = "Melee hit deals power_hit damage"})
```

Tests are co-located in the same Lua module they test. Run via TCP:
```python
bridge.execute_lua('return runTests("all")', return_id="test_results")
bridge.execute_lua('return runTests("@combat")', return_id="test_results")
```

Or in-game via a debug button on the battlefield tile.

### Python Bridge (`scripts/tts_test_bridge.py`)

Replaces the previously-planned `test_engine.py`. CLI commands:
```bash
python scripts/tts_test_bridge.py run_test all           # run all in-TTS tests
python scripts/tts_test_bridge.py run_test @combat        # run by tag
python scripts/tts_test_bridge.py push_and_test --script <built_lua> --test all
```

Returns structured JSON to stdout. Exit code 0 = all pass, 1 = failures, 2 = infra error.

### Manual Testing (every phase)

After each phase, the user loads the modified save in TTS and plays through scenarios. The progress document lists specific scenarios verified. Automated tests supplement but don't replace manual verification for visual/UI/physics behaviors.

### Per-Phase Scenarios

Each phase's exit criteria checkboxes serve as the test plan. Walk through each in TTS before marking the phase complete.

---

## Session & Progress Management

### Starting a Session

1. Read `docs/specs/stage2_spec.md` (this document)
2. Read `CLAUDE.md` for project context
3. Read **all** `docs/progress/phase_*.md` files that exist
4. Understand what's been built, what remains, and what issues were resolved
5. Continue the current phase or start the next

### Ending a Phase

After completing a phase:
1. Update the phase progress doc to `Status: Complete`
2. Fill in all test results
3. **Prompt the user**:
   > "Phase 2X is complete. [Summary of what works now]. Do you want to proceed to Phase 2Y, or stop here to test on your own?"
4. **Wait for user confirmation** before starting the next phase

### Ending a Session Mid-Phase

If a session ends before a phase is complete:
1. Update the progress doc with current status (`Status: In Progress`)
2. Document what was done and what remains
3. The next session reads this and continues

### Progress Document Format

Location: `docs/progress/phase_2X.md`

```markdown
# Phase 2X: [Name] — Progress

## Status: [Not Started | In Progress | Complete]

## Implemented
- `lua/module.lua`: [what was added/changed]
- ...

## Deferred
- [item]: [reason, which phase will handle it]

## Issues & Resolutions
- [issue description]: [how it was resolved]

## Decisions
- [decision]: [rationale] — affects Phase 2Y because [reason]

## Test Results
- [ ] [exit criteria item]: [pass/fail] — [notes]

## Known Limitations
- [limitation that later phases or users should be aware of]
```

---

## UX Considerations

- **Clear error messages**: "Cannot charge: target is already engaged with this unit" — always explain WHY an action is invalid
- **Action highlighting**: Show which units can be activated. On unit selection, show available actions.
- **Phase/state always visible**: Current phase, round, active player, AP remaining, echo, mastery — always on screen
- **Don't be annoying**: Picking up a model to look at it should NOT trigger validation. Only validate on declared actions.
- **Undo pre-dice**: Allow reverting movement, target selection, action choice. No undo after dice roll or card draw.
- **Graceful degradation**: Unknown skills log a warning but never block gameplay.
- **Minimal visual clutter**: Engine UI should complement, not overwhelm, the existing board aesthetic.

---

## Output

1. **Lua source code** — `lua/` directory with modular engine source
2. **Build system** — `scripts/build_lua.py`, `scripts/gen_card_db.py`
3. **Test suite** — `scripts/tts_test_bridge.py`, `lua/test_harness.lua`, `spec/*_spec.lua`
4. **Progress docs** — `docs/progress/phase_2a.md` through `phase_2h.md`
5. **Final report** — `docs/reports/stage2_report.md`

---

## Technical Notes

- **Player**: Rafal is an ML engineer comfortable with Python, Lua, and system-level debugging.
- **Lua 5.2**: TTS sandboxed subset. No `require()`, no file I/O, no `os` library. All modules concatenated by build script.
- **Card data complete**: `data/card_database.json` (184 cards) and `data/skill_taxonomy.json` (110 skills) have all data needed. No remaining gaps.
- **GUID instability**: Spawned objects (cards from deck spawner, models) get non-deterministic GUIDs. The engine discovers objects at runtime via zones and tags. Static GUIDs (battlefield tile `0476b1`, scripting zones, trackers) are stored in `config.lua`.
- **Per-model interface**: Use `obj.call('ModifyHealth', {amount = -N})` to modify health. Do not edit per-model scripts.
- **Two-digit tracker hack**: Echo/mastery trackers store tens and ones digits separately. Read: `left * 10 + right`. Write: set both digits.
- **Event bus from day one**: `effective_stat()` is introduced in Phase 2C (returning base stats) and populated with modifiers in Phase 2D. This avoids retrofitting.
- **UX is the gating factor**: The Lua for mechanics is straightforward. Budget time for targeting UI, swift timing prompts, and card browsing interfaces.
- **Incremental card support**: The engine handles unknown skills gracefully (log + skip). Earlier phases ship with partial support.
- **Legacy skills are global**: Registered at game start (legacy reveal), not on unit deployment. Affect all owned units/spells.
- **No Co-Authored-By lines** in git commits for this project.
