# Mid-game reload recovery: design (audit G4 / register D-21)

**Status: BUILT S68 — contract G36** (`docs/architecture/engine_contracts.md`; build record `docs/progress/phase_2bd.md`). S67 design; the owner's rulings 1-5 are recorded in `docs/progress/phase_2bc.md` section 1 and repeated in section 12 below. **S68 corrections, from the build and its review:** §1 premise 6 holds only for a defeat that had STARTED — a lethal-stage prompt (Last Wail's offer) has no first pass, so the sweep gives that unit an ORDINARY defeat, and `_defeating` can be set above 0 HP (the sweep selects `_defeating or health <= 0` and `settle_logical` no longer clears the flag); the Persist row is Q2 (raised pre-damage: the hit is never applied, the bearer survives); a save in the initiative bid's reveal pause does NOT recover by replay (the bid would be re-asked) — `load_record` latches the saved banished stamp and re-entry calls `Phases.advance()`; `settle_logical` also re-arms Entrap the Mind's restore from `_entrapped_true_owner` (ruling D1); door-driven grants are stamped at their doors (`door = …`) and announced when abandoned; and the §8 driver below cannot work (see §8).
Author: the S67 design agent (opus, read-only), adjudicated by the session owner (section 12). Every `file:line` below was read on 2026-10-12 against tree `e73569a`.

## What the briefing got wrong (most consequential first)

1. **Re-push does NOT reload in-memory state.** The session owner measured it: a bridge Save & Play hands `onLoad` the
   *pushed file's* `LuaScriptState` (empty in `Saves/TS_Save_1.json`), not the live `onSave()` output. So
   `docs/dev/mod_patches.md:78-80` ("saves the current in-memory state and reloads *that*") is **wrong for the bridge
   path**, and CLAUDE.md / `driving_the_game.md:57` are right. Two consequences. A re-push is not a reload test, so
   §8 needs a purpose-built driver. And "a re-push double-settles the record" cannot happen on the bridge path (§3.4).
2. **76 decision types, not ~74, and a `type = "` grep misses 5 of them.** `setup_bid_tiebreak_roll` is raised as
   `type = ROLL_DECISION_TYPE` (`bidding.lua:752`, `:816`). The four slot types `action_select_spell_slot_{mode,item,card_name,number}`
   are raised as `type = decision_type` inside `Phases._prompt_spell_slot_choice` (`phases.lua:8926`, `:8937`; callers
   `:7343 :7405 :7742 :8580`). `soul_tethering_resume` (`legacies.lua:5175`) is raised but has **no renderer**: it is a
   queue-only sentinel. Measured: 83 direct raise call sites, 75 types with a `d.type ==` arm in `ui.lua`, plus that
   sentinel. The §7 fence has to scan the helpers, not only literals.
3. **The attack's AP is spent at `actions.lua:724`** (`Actions.spend_ap` in `perform_attack`, before validation), not
   at `:877`, which is a comment. And the in-engine refusal of that same `die_roll` **refunds** the AP
   (`on_refused`, `actions.lua:1482-1499`). Ruling 2 ("abandoned, AP spent, no refunds") therefore makes a reload
   strictly harsher than the engine's own refusal of the identical prompt. That is binding, but it is recorded as a
   deliberate divergence (Q1).
4. **Contexts are less JSON-safe than one alias suggests.** `die_roll`'s context carries a function (`on_refused`, read
   back at `combat.lua:599`, supplied at `actions.lua:1482`). `deploy_equip_target` carries **userdata** `card_obj`
   (`phases.lua:12002`). `swift_reaction` carries the emitter's live `trigger_context` (`spells_swift.lua:2881`).
   `mulligan` and `jinx_discard` carry live aliases `hand = player.hand` (`bidding.lua:1121`, `templates.lua:625`).
5. **`unit._defeating` IS serialized**, because it is written onto the unit inside `State.units`
   (`combat.lua:1768`). A save written mid-defeat comes back with a unit at <=0 HP that every later
   `process_defeat` swallows (`combat.lua:1762-1767`). That is a permanent freeze no re-raise can fix. The settle must
   clear the flag (§5.1).
6. **Defeat-trigger prompts come BEFORE the defeat's writes.** `Events.fire_ordered("on_unit_defeated")`
   (`combat.lua:2232`) drains its continuations, and only after that does `_finalize_defeat` run (the enemy_defeated
   window, mastery, discard, `State.units[id] = nil`). Before the prompt, only `_defeating` and the `defeated_allies`
   append (`combat.lua:1768`, `:1785-1791`) have been written.
7. **The only sub-activation is Last Wail.** `begin_sub_activation` has one caller, `legacies.lua:6039`. Entrap the
   Mind hides grants with `skipped` (`actions.lua:2170-2171`) and opens no sub-activation.
8. **`_prompt_action` raises nothing when the activation has ended** (`phases.lua:1685`). A B settle that calls it
   bare can leave the board with nothing to click. Settle through `_handoff_if_activation_ended` first
   (`phases.lua:1544`).
9. **Spell-registered effects die with the VM and nothing re-registers them.** These are channel buffs
   (`Spells._activation_effects`, `spells.lua:8`, `:3690-3706`) and frailty (`:3720`). They are `Events.on`
   handlers. `EffectRegistry.rehydrate_after_load` re-registers unit skills and legacies only (`registry.lua`, the
   function at `:747`). So a reload mid-activation loses them **even with no prompt pending**. It is outside G4's
   prompt scope but has the same root cause (Q8).
10. Smaller drift:
    - `main.lua:200-203` is a comment. The proof that the walk does no work before its last slot is the contract
      comment at `phases.lua:6492-6497`.
    - C-7 is a register row (`deferred_interactions.md:142`). Its text lives in `engine_contracts.md` G2 (`:86-95`).
    - `engine_contracts.md` **G4 is "UI conventions"** (`:108`), so the audit row "G4" collides with a contract name.
      Cite this work as **D-21 / CA-G4**.

---

## 1. The record

**Name and shape.** It is one top-level key, `flow`, in the onSave JSON, beside the `State.serialize()` fields:

```lua
flow = {
  v = 1,
  pending = {            -- State.pending_decision at save time, or nil
    type = "die_roll", player_key = "player1", unit_id = "u3",   -- unit_id: d.unit_id or d.context.unit_id
    class = "B",                                                  -- Flow.CLASS[type]; unknown type -> "B"
    context = { ... },   -- Flow.sanitize(d.context), see the copy rule
    resume = { ... },    -- OPTIONAL plain data the raiser chose to publish (only relic_claim in v1)
    stripped = { "on_refused" },                                  -- keys the sanitizer dropped (diagnostic)
  },
  queue = { { type, player_key, unit_id, class, context }, ... },  -- informational only; never re-raised
  module = {
    saved_activation = { ... },                           -- deep copy of Actions._saved_activation (Last Wail parent)
    saved_activation_owner = "player2",
    pending_spell_drop = { guid, player_key, card_name }, -- Bridge._pending_spell_drop (bridge.lua:7993)
    open_reaction = { window = "hit_scored", responder = "player2" },  -- SpellsSwift._open_reaction minus context
    overwatch_queue = { { holder_id, mover_id }, ... },   -- Templates._overwatch_queue (templates.lua:1364)
    move_continuation = true,                             -- presence only; the closure is lost
  },
}
```

**Where it is written.** The writer is a new `Flow.capture()`, called from `main.lua:onSave` (`:577`, today
`return JSON.encode(State.serialize())`):

`data = State.serialize(); ok, flow = pcall(Flow.capture); if ok and flow then data.flow = flow end; return JSON.encode(data)`.

It is **not** in `State.serialize()` (ruling 3). That function is also `State.snapshot()` (`state.lua:1937-1939`) and
`State.push_undo()` (`:1965`), so anything added there would ride into the undo stack and the test-runner snapshots.
`State.deserialize` ignores unknown keys (`state.lua:1810-1918`), so old saves and new ones load in both directions.
`Flow.capture` must also `pcall(JSON.encode, flow)` on its own and, if that fails, fall back to the **minimal record**
`{ v, pending = { type, player_key, unit_id, class } }`. A sparse or mixed table that `JSON.encode` rejects
(contract G9) must not take down the whole save. TTS calls `onSave` on every autosave.

**Where it is read.** `onLoad` decodes `data.flow` right after `State.deserialize(data)` (`main.lua:145`) and passes
it to `Flow.load_record(data.flow)`, which stores it in a module local `Flow._record`. Nothing else is read yet (§3).

**The context copy rule (`Flow.sanitize`).** This is a deep copy with these rules:
- **Functions are dropped** and their key is appended to `stripped`. Example: die_roll's `on_refused`.
- **Userdata, and any table with a `getGUID` function** (TTS objects are userdata live and duck-typed tables in specs),
  becomes `<key>_guid = obj.getGUID()` in a pcall. Example: `card_obj` becomes `card_obj_guid`.
- **Aliases into State** (`hand = player.hand`) are copied by value. They are JSON-safe and stale-by-design. No settle
  reads them, and State itself already carries the truth.
- Recursion stops at depth 4. Tables already visited are dropped (cycle guard). Arrays must be dense, otherwise they are
  dropped and recorded in `stripped`.
- Only string and number keys and scalar leaves (string, number, boolean) are kept.

The rule is defensive because **no settle or re-entry reads the recorded context to rebuild a prompt**. Re-entry
rebuilds from State through the owner's step (ruling 5). The record context is only read:
- by the B settles, which read just `unit_id`, `mover_id`, `target_id` and `card_obj_guid`;
- by the bot (§9);
- by the diagnostics beacon.

**Deliberately NOT recorded:**
- the closures: `callback`, `on_refused`, `revalidate`;
- `_serial` (`phases.lua:1815`). `Phases._flow_serial` restarts at 0 in a fresh VM, and no restored entry exists to
  fail its check;
- the per-life flags `_queued`, `_drain_pass_id`, `_resolved`, `_refused`;
- the routing flags `rescue_on_clobber`, `refuse_on_clobber`, `yield_to_queue` and `resumes_flow`;
- the undo snapshot (already unsaved), `Combat._roll_waiters`, `_die_override`, the re-prompt streaks, all `UI_Decision`
  locals, and the Bridge button and overlay tables.

## 2. The census (76 types; C 6 / A 15 / A* 18 / B 37 — *78 since S72: `essence_burst` and `soul_sacrifice`, both B; B 39; 79 since S73: `mystic_reverberation`, B; B 40; 80 since S74: `necrophage`, B; B 41; 81 since S76: `penance`, B; B 42; 86 since S77: `sentinel`, `unleash`, `command_beast`, `catalyst`, `convoke_fallen`, all B; B 47; 92 since S78: `salvage_pick`, `demand_confession_reveal`, `demand_confession_answer`, `demand_confession_discard`, `triumvirate_refresh`, `choice_of_malady`, all B; B 53; 94 since S79: `proactive_swift_window` A (A 16), `enforce_balance_discard` B; **C 6 / A 16 / A\* 18 / B 54***)

**The classes:**
- **A**: the same step is re-raised by calling its owner's entry function from State.
- **A\***: the parent step is re-raised, as a cancel would. Nothing has been spent yet.
- **B**: the prompt was mid-resolution and its continuation is a closure. Decline and settle (ruling 2).
- **C**: setup, already handled. Flow does nothing.

"Settle-to-activation" (S2A) means `_handoff_if_activation_ended(owner) or _prompt_action()`, run after the
zero-health sweep (§5). Every B row ends in S2A unless it says otherwise.

| type | raise site | owner | cls | re-entry / settle | lost on reload (B) / notes |
|---|---|---|---|---|---|
| setup_ready | setup.lua:1944, :2661; main.lua:371 | Setup | C | existing synthetic raise `main.lua:370-381` | phase setup: Flow returns immediately |
| setup_bid_tiebreak_roll | bidding.lua:816 (`roll_off` :789; callers :840, placement.lua:1407) | Bidding/Placement | C | `Placement.rehydrate_after_reload` (placement.lua:1556) or setup_ready | the bid tie-break restarts from setup_ready |
| mulligan | bidding.lua:1121 | Bidding | C | setup_ready -> `Phases.start_game` (:571) | context aliases `player.hand` |
| setup_bid | bidding.lua:941, :963 | Bidding | C | same | |
| setup_bid_choice | bidding.lua:849 | Bidding | C | same | |
| deployment_zone_choice | bidding.lua:881 | Bidding | C | same | |
| initiative_bid_challenger | bidding.lua:527 | Bidding | A | phase refresh -> `Bidding.start_initiative_bid(function() Phases.advance() end)` (:516; the production caller is phases.lua:12775) | refresh's draws are already done (phases.lua:12750-12772), so the bid is the last step |
| initiative_bid_holder | bidding.lua:582 | Bidding | A* | same entry (challenger step). `Bidding.rehydrate_after_load` (main.lua:194) has already returned the face-down card to hand | the challenger re-picks their card |
| deploy_order | phases.lua:10902 | Phases | A | phase deploy and `deploy_state == nil` -> `_prompt_deploy_order()` (:10887) | **never** call `start_deploy_phase` (:10929) with a deploy_state present: it wipes `staged` |
| deploy_select | :10959 | Phases | A | `sub_phase == "staging"` -> `_prompt_deploy_stage(active_deployer)` (:10952) | |
| deploy_place | :11048 | Phases | A | `"placing"` -> `_prompt_deploy_place(pk)` (:11031) | |
| deploy_equip_select | :11883 (queue), :11917 | Phases | A | `"item_equip"` -> `_prompt_deploy_equip(pk)` (:11774) | |
| deploy_equip_target | :12002 | Phases | A* | return `card_obj_guid` to hand (Q4), then `_prompt_deploy_equip(pk)` | the dropped attachment goes back to hand |
| deploy_swap_source | :12250 | Phases | A* | `_prompt_deploy_equip(pk)` | |
| deploy_swap_target | :12311 | Phases | A* | `_prompt_deploy_equip(pk)` | the source pick |
| action_first_activator | :1044 | Phases | A | action phase, `first_activator == nil`, `last_player == nil`, no activation -> `_prompt_first_activator()` (:1011) | the reset that makes this predicate exact is at phases.lua:783-793 |
| action_select_unit | :1147 (queue), :1237 | Phases | A | no activation -> `Phases.start_action_phase()` (:1063) | |
| action_choose_action | :1805 (queue), :1899 | Phases | A | activation live -> `_prompt_action()` (:1629) | `_action_mode` reverts to nil |
| action_granted_charge_pick | phases.lua `_run_granted_ap_action` (S151) | Phases | A* | snap the granted charger's standee back (`ctx.unit_id`); the grant's own A entry re-raises its prompt | nothing spent: the door runs after the pick |
| action_charge_pick_target | :2768 | Phases | A* | snap the standee to `State.units[uid].position` (`_snap_standee_to` :513), clear `is_charging`, then `_prompt_action` | charge AP not yet spent (the drag only) |
| action_select_skill_target | :3990 | Phases | A* | `_prompt_action` | skill AP is spent in `APSkills.use_skill` (skills.lua:2496), after the pick |
| action_select_skill_position | :4078 | Phases | A* | `_prompt_action` | the free-position marker is swept at main.lua:210 |
| action_select_skill_discard_spell | :4352 | Phases | A* | `_prompt_action` | |
| action_select_skill_reforge_item | :4849 | Phases | A* | `_prompt_action` | |
| action_select_skill_reforge_target | :4926 | Phases | A* | `_prompt_action` | the item pick |
| action_select_skill_necromancy | :5281 | Phases | A* | `_prompt_action` | |
| action_select_skill_call_spellbound | :5383 | Phases | A* | `_prompt_action` | |
| action_select_skill_call_spellbound_mode | :5448 | Phases | A* | `_prompt_action` | the card pick |
| action_use_fang | :5520 | Phases | A* | `_prompt_action` | raised from the menu's relic button (ui.lua:6498) |
| action_use_spelleater | :5673 | Phases | A* | `_prompt_action` | ui.lua:6500 |
| runefold_pick | :5752 | Phases | A* | `_prompt_action` | ui.lua:6563 |
| everkeep_reliquary | :5901 | Phases | A* | `_prompt_action` | ui.lua:6502 |
| cleave_attack | :9175 (A), :9329 (B) | Phases | A | active attacker, `free_melee_attack` live -> `_drain_cleave_attacks(uid, S2A)` (:9126). The retaliator site (`_drain_retaliation_cleave` :9289) is B | B site: the retaliator's free attack is lost |
| action_granted_attack_target | :9822 | Phases | A | an open grant in `current_activation.granted_actions` -> `_drain_granted_actions(function() _prompt_action({queue=true}) end)` (:9424) | the grant entry is State |
| action_granted_move | :9940 | Phases | A | as above. If the open grant is in `end_of_activation_grants` -> `_action_after_activation(active_player)` (:6043). If raised from a swift (spells_swift.lua:958) or Relentless Surge (legacies.lua:334) -> B | B: the move is lost |
| action_granted_choose | :10072 | Phases | A | `_drain_granted_actions` as above | |
| action_granted_ap_choose | :10269 | Phases | A | `_drain_granted_actions` as above. If `is_sub_activation` -> Last Wail policy (§4) | |
| action_granted_ap_skill_target | :10566 | Phases | A* | the parent grant via `_drain_granted_actions` | |
| end_phase_claim_order | endgame.lua:888 | Endgame | A | phase end_phase -> `Endgame.process_end_phase(function() Phases.advance() end)` (:799) | nothing is written before the prompt (:799-898) |
| relic_claim | endgame.lua:962 | Endgame | A | with `resume = {current, other, current_passed, other_passed}` -> `Endgame._claiming_round(...)` (:914). Without it -> `process_end_phase` | without resume: claim order re-asked. Claims already made are in State |
| proactive_swift_window | spells_swift.lua:4414 (`offer_proactive_window`, from `Phases._prompt_action` phases.lua:1780) | SpellsSwift | A | a live activation -> `_prompt_action` (reenter_from_state already calls it), which re-asks the same seat, or raises the menu if the card is gone | raised before anything is spent; nothing lost; no notice (S79) |
| die_roll | combat.lua:594 (`roll_die` :576; 18 callers) | Combat | B | S2A | the attack, spell or skill roll is abandoned; AP, echo and cards already spent stay spent; Undo is gone. **Inside a cast (S73 F3): the paid card is settled to its pile** (the cast's tail record is open from payment) |
| retaliation_offer | combat.lua:2544 | Combat | B | S2A | the free hit or retaliation is skipped; the pre-attack variant (actions.lua:850-866) abandons the attack too |
| knockback_decision | ui.lua:5694 (registry.lua:2397 `on_attack_hit_pre_damage`) | UI/Registry | B | S2A | the push **and that hit's damage** (pre-damage hook) |
| pull_decision | ui.lua:5762 | UI | B | S2A | the pull and the rest of its resolution |
| concurrent_trigger_order | events.lua:339 | Events | B | the family of the emitting event (on_unit_defeated -> §5.1; on_attack_resolved -> S2A; **S71: on_activation_start -> the activation stands, the menu is re-raised by the general settle**) | every handler on that emission; no default order is replayed. **S71 (D-22):** on `on_activation_start` the later thunks are lost too — Regeneration's heal, Noxious Fumes / Dire / Decaying damage, the Hazardous tick (claimed at fire time, never re-offered) — where before S71 they had all landed inline before any prompt; a seat can dodge a Fumes hit by reloading at the side prompt (recorded, accepted: the G36 settle rule) |
| concurrent_trigger_side | events.lua:371 | Events | B | same | same |
| jinx_discard | templates.lua:625 (on_unit_defeated) | Templates | B | §5.1 | the opponent keeps the card |
| persist | templates.lua:1157 | Templates | B | S2A — **corrected S68 (ADJ-1): raised pre-damage, so Q2 applies — the hit is never applied and the bearer survives** | Persist is not offered, and the hit is lost. **Inside a cast (S73 F3): the paid card is settled to its pile** (the cast's tail record is open from payment) |
| damage_absorb | templates.lua:1281 (Protection), legacies.lua:5519 (Vexillum) | Templates/Legacies | B | S2A | **the damage is never applied** (the pre-damage pipeline is suspended; Q2). **Inside a cast (S73 F3): the paid card is settled to its pile** (the cast's tail record is open from payment) |
| overwatch | templates.lua:1452 (on_move_resolved) | Templates | B | drop `overwatch_queue`; `_move_continuation` is lost; S2A | the queued holders' shots, and the move's owed tail (a charge's bundled attack, the rest of a granted drain, Trample Through) |
| distract | templates.lua:1811 | Templates | B | S2A | as damage_absorb, including the cast's settle |
| swift_reaction | spells_swift.lua:2881 | SpellsSwift | B | the window closes (`_open_reaction` is nil in a fresh VM); S2A | the card stays in hand and no echo is spent, **but unlike a decline the interrupted action does not resume**. In a counter window, the spell being countered (already paid) is settled to its pile (S73 F3) |
| echo_of_sarstan | spells_swift.lua:1380 | SpellsSwift | B | S2A | the tutor, and the outer swift's tail |
| spell_immunity | spells.lua ~10645 (`Spells.check_spell_immunity`) | Spells | B | S2A | the cast's remainder. Its echo is spent and its card is settled to the pile resolution would have reached: the discard, the banish for Spell Recall / Runefold, the owner's banish for a Spell Plunder's stolen card (S73 F3: every cast's tail is open from payment; before, the card stayed in hand, paid, and a recalled card was in NO pile) |
| relentless_surge | legacies.lua:260 (on_activation_start) | Legacies | B | S2A, which is exactly decline's `finish()` -> `_prompt_action` (S71: on the async arm the chain-back is the start drain's `done`; the settle re-raises the menu) | none beyond the offer — **S71: plus every start-drain thunk ordered after it** (see concurrent_trigger_order) |
| soul_tethering | legacies.lua:5370 | Legacies | B | S2A | the tether offer; `act._soul_tethering_used` is in State; **S71: plus the start-drain thunks after it** |
| soul_tethering_ally | legacies.lua:5318 | Legacies | B | S2A | the card already discarded? the build session confirms (Q6); S71: as above |
| soul_tethering_skill | legacies.lua:5201 | Legacies | B | S2A | same; S71: as above |
| soul_tethering_resume | legacies.lua:5175 | Legacies | B | dropped (it is never promoted; queue sentinel) | none |
| call_the_fallen | legacies.lua:431 (on_unit_defeated) | Legacies | B | §5.1 | the return from the discard |
| liastrum_transmuter | legacies.lua:937 (on_unit_defeated) | Legacies | B | §5.1 | the discounted cast |
| deaths_whisper | legacies.lua:1230 (on_unit_defeated) | Legacies | B | §5.1 | the top-card offer |
| chaotic_impulse | legacies.lua:4477 (on_unit_defeated) | Legacies | B | §5.1 | the reveal-cast |
| hammerhafts_heritage_draw | legacies.lua:700 (on_item_equipped) | Legacies | B | re-enter the phase (deploy -> deploy step; action -> S2A) | the draw (the item is already equipped) |
| andravons_protection | legacies.lua:2168 (on_damage_about_to_be_dealt) | Legacies | B | S2A | as damage_absorb |
| calderas_fist | legacies.lua:2424 (same) | Legacies | B | S2A | as damage_absorb |
| divine_retribution | legacies.lua:2717 (on_damage_prevented) | Legacies | B | S2A | the retaliation |
| dreadful_command | legacies.lua:2981 (on_spell_resolved) | Legacies | B | S2A | the command (the spell has already resolved) |
| warding_insight | legacies.lua:3153 (on_spell_resolved) | Legacies | B | S2A | the draw or choice |
| mystic_reverberation | mystic_reverberation.lua:524 (on_spell_resolved) | MysticReverberation | B | S2A; the cast's pending-discard record settles the card into its pile (S73) | the repeat ("spell effect"; the spell has already resolved) |
| necrophage | necrophage.lua (on_activation_start) | Necrophage | B | S2A; nothing banished, nothing granted | the banish and copy ("Necrophage banish"); a later trigger queued behind it in the start drain is lost unannounced (the G36 drain class) |
| penance | combat.lua (Combat.offer_penance, before every attack's d20) | Combat | B | the bearer's own attack settles like its die (`settle`); other sites abandon | the extra damage (S76) |
| sentinel | templates.lua (on_attack_outcome continuation) | Templates | B | S2A | the reactive charge (S77) |
| unleash | templates.lua (on_activation_start continuation) | Templates | B | S2A | the reactive charge (S77) |
| command_beast | templates.lua (on_activation_start continuation) | Templates | B | S2A; a granted move stamped `door = "command_beast"` is abandoned | the move (S77) |
| ability_choice | templates.lua (Templates.ability_choice; Stance's on_activation_start continuation) | Templates | B | S2A; the notice names `context.source` ("Stance choice"). A `context.mandatory` prompt (Stance) whose activation is still live is SETTLED, not lost: `_settle_record` -> `Templates.settle_lost_choice` applies the fallback through the source's own path (`ABILITY_CHOICE_SETTLE.Stance` -> `apply_stance`, at `context.data.level`) and prints "Reloaded: Red's Stance choice was made automatically: +2 Accuracy." (S200 fix round) | a non-mandatory choice; a mandatory one only when its activation is gone or the pick is already armed (then "... was abandoned.") (S200) |
| catalyst | spells.lua (Spells.offer_catalyst, stage 1 of pay_cast_cost) | Spells | B | raised before anything is spent; the cast is lost | the discount and the cast (S77) |
| convoke_fallen | convoke.lua (on_unit_defeated continuation) | ConvokeFallen | B | the defeat settles through the reload sweep (no on_unit_defeated) | the search and deploy (S77) |
| salvage_pick | pack_spells_b.lua (resolver, after the mill) | PackSpellsB | B | declines; the mill stands, the paid card settles via the cast tail | the return (S78) |
| demand_confession_reveal | pack_spells_b.lua (caster) | PackSpellsB | B | declines; the paid card settles via the cast tail | the rest of the spell (S78) |
| demand_confession_answer | pack_spells_b.lua (the OPPONENT's seat) | PackSpellsB | B | declines; the reveal stands | the rest of the spell (S78) |
| demand_confession_discard | pack_spells_b.lua (caster) | PackSpellsB | B | declines | the discard (S78) |
| triumvirate_refresh | pack_spells_b.lua | PackSpellsB | B | declines; earlier steps stand | the refresh and later steps (S78) |
| choice_of_malady | pack_spells_b.lua (the target's owner) | PackSpellsB | B | declines | the choice and its effect (S78) |
| enforce_balance_discard | spells_swift.lua:2374 (the resolver, at the OPPONENT's seat, after payment) | SpellsSwift | B | declines; the cast's tail record settles the paid card | the discards not yet made (those made stand) (S79) |
| molechs_augury | legacies.lua:4053 (on_spell_played_from_discard) | Legacies | B | S2A | the augury and the cast's tail |
| last_wail | legacies.lua:5979 (on_lethal_damage) | Legacies | B | §5.1 (the spirit is defeated) | the sub-activation is never offered |
| action_select_spell_target | phases.lua:4628 (recall), :6300; doors: phases.lua:3567/6343/6380/7232, legacies.lua:1093/4905, spells.lua:6995/7148, spells_swift.lua:1269/3305 | Phases | B | release `pending_spell_drop`; S2A | **from the menu door nothing is lost** (it reads like A\*); from a window or legacy door, the door's wrapper card is settled to its pile and its free-cast flags restored (S73 F2: a nested picker reads as the live cancel — Rippling Potential's / Echo's cards stay in hand, a Spell Plunder's stolen card is banished unplayed) |
| action_select_spell_slot_mode | phases.lua:7343 via :8937 | Phases | B | same as above | the walk does no engine work until the last slot (phases.lua:6492-6497) |
| action_select_spell_slot_item | :7405 via :8937 | Phases | B | same | |
| action_select_spell_slot_card_name | :7742 via :8937 | Phases | B | same | |
| action_select_spell_slot_number | :8580 via :8937 | Phases | B | same | |
| action_select_spell_slot_position | :8056, :8252 | Phases | B | same; the marker is swept at main.lua:210 | |

The `die_roll` that a slot walk raises (`phases.lua:8444`) is the `die_roll` type above, and the walk settle covers it.

**Where I overrode the briefing's guesses, and why:**
- `cleave_attack` (active) is **A**, not A\*. The right lives in State (`free_melee_attack`), and declining would also
  have to consume the flag (`Actions.use_free_melee_attack`). Otherwise a stale flag survives into the next attack.
- `action_granted_*` are **A**. The open grant is the State entry itself.
- `relic_claim` becomes a true **A** if its raise publishes `resume`. Without it, re-entry falls back to the claim-order
  step.
- `action_charge_pick_target` is **A\*** (the charge is not committed; the snap-back is presentational).
- `action_select_spell_target` is **B**, because the record cannot tell its door. Its settle is still harmless from
  the menu.

## 3. The algorithm

### 3.1 Owner and entry

The owner is a **new `lua/flow.lua`**, placed in `_build_order.txt` after `phases.lua`, `endgame.lua` and
`effects/legacies.lua` and before `main.lua`. It holds `Flow.CLASS` (the census as data), `Flow.sanitize`,
`Flow.capture`, `Flow.load_record`, `Flow.settle_logical`, `Flow.rehydrate_after_load` and `Flow.reenter_from_state`.
I chose a new module over `state.lua`: the re-entry calls Phases, Endgame and Bidding, and `state.lua` is first in the
build order and must not depend on them. `Flow` is a new global, so it needs a `.luacheckrc` whitelist entry.

### 3.2 Order within `onLoad`

1. `State.init()` (`:119`) → `State.deserialize` (`:145`) → **`Flow.load_record(data.flow)`**. This only stores the
   record.
2. Existing synchronous rehydrates: `Bridge.refresh_hot_seat` (`:164`), `EffectRegistry.rehydrate_after_load` (`:172`;
   it must precede any re-entry because legacies and skills listen), `Terrain.rehydrate_after_load` (`:182`),
   `Bidding.rehydrate_after_load` (`:194`), `Phases.destroy_orphan_target_markers` (`:210`).
3. **`Flow.settle_logical()`**, synchronous, right after `:210`. This is ruling 4 / C-7: the logical settle runs in the
   load frame. It is pure State writes, with no objects and no prompts:
   - clear `_defeating` on every unit at health <= 0;
   - end a live Last Wail sub-activation (§4);
   - clear `current_activation.is_charging` when the record is class B or A\* and is not a charge-tail type;
   - mark the grants that a B-class granted prompt (swift or legacy door) leaves open as `skipped`;
   - restore `end_of_activation_grants` if that is carried in the record (Q3).
4. The hook is wired (`:432`).
5. Inside the existing main `Wait.frames(…, 5)` block (`:309-382`), **after** `Placement.rehydrate_after_reload`
   (`:363-365`) and the synthetic `setup_ready` (`:370-381`): **`Flow.rehydrate_after_load()`**. This is the
   presentational half:
   - the zero-health sweep (`process_defeat` moves cards and standees, so it needs the per-model scripts' onLoad);
   - `Bridge.release_spell_drop` after re-seeding `Bridge._pending_spell_drop` from the record;
   - the standee snap-backs;
   - **the one re-raise**.

   That gate already excludes `phase == "setup" and not setup_started`. Flow also returns immediately for any setup
   phase (class C).

### 3.3 Deciding the step (`Flow.reenter_from_state(record)`)

The record only *refines* the step. The step itself is **derived from State**, so a save written in a `Wait` gap, with
nothing pending (`bidding.lua:214`, `combat.lua:698`), also recovers.

```
if State.game_result or phase == "game_over" or phase == "setup" then return end
if State.pending_decision or #State._decision_queue > 0 then return end      -- exactly-one-prompt guard
B families first:   zero-health sweep (§5.1). If it raised a prompt, stop (its own tail re-enters).
phase "refresh"   -> Bidding.start_initiative_bid(function() Phases.advance() end)
phase "deploy"    -> deploy_state == nil      -> _prompt_deploy_order()
                     sub_phase "staging"      -> _prompt_deploy_stage(ds.active_deployer)
                     sub_phase "placing"      -> _prompt_deploy_place(ds.active_deployer)
                     sub_phase "item_equip"   -> _prompt_deploy_equip(ds.active_deployer)
phase "action"    -> current_activation:
                       record.type == "cleave_attack" (A) and free_melee_attack -> _drain_cleave_attacks(uid, S2A)
                       an open, unskipped granted_actions entry               -> _drain_granted_actions(menu)
                       else                                                   -> _prompt_action()
                     no activation:
                       an open end_of_activation_grants entry -> _action_after_activation(State.active_player)
                       first_activator == nil and last_player == nil -> _prompt_first_activator()
                       else -> Phases.start_action_phase()   -- next seat's picker, or advance
phase "end_phase" -> record.pending.resume (relic_claim) -> Endgame._claiming_round(cur, other, cp, op, advance)
                     else -> Endgame.process_end_phase(function() Phases.advance() end)
```

After the call, `Flow` reads `State.pending_decision`. If it is nil and the queue is empty, it prints a red beacon:
`[Flow] reload: no prompt could be re-raised for <phase>/<record type>`. That reports the freeze class aloud instead
of reproducing it silently.

**Exactly one prompt, and no double raise with setup:**
- Flow never runs in phase setup, where `setup_ready` and placement own the slot.
- Flow returns early if anything is pending or queued.
- Every owner entry above raises one prompt.
- The zero-health sweep may raise defeat-trigger prompts *only if* Q5 is answered "re-run". Under the ruling it
  suppresses them, so it raises none.

### 3.4 Idempotence

- **The record is consumed.** `Flow.rehydrate_after_load` sets `Flow._record = nil` as its last statement. Until it
  has run, `Flow.capture()` returns the **loaded record unchanged**. This closes the C-7 hole of a save landing inside
  the 5-frame window: an autosave there would otherwise write `pending = nil` and lose the B info. After that point,
  capture describes the live slot, which is now the re-raised prompt.
- **Every settle is State-idempotent:**
  - the sweep finds no unit at <=0 HP after its first run;
  - `_defeating` clear-then-process is guarded by the unit's removal;
  - `release_spell_drop` nils its holder (`bridge.lua:8023-8024`);
  - the sub-activation end is gated on `is_sub_activation`.
- **Dependence on the measured re-push fact.** Because a bridge re-push does **not** hand `onLoad` the in-memory
  record, the only same-VM double feed is the cheap driver calling `onLoad(json)` twice, or TTS rewind. Both are
  covered by the consumption rule and by the State-idempotent settles. Had re-push preserved memory, this section would
  also have to treat every `push` mid-game as a reload. It does not, so nothing in the design depends on that branch.
  Loading the *same save file twice* is two independent VMs, and settling twice there is correct.

## 4. Module-level state

| state | policy | why / loss |
|---|---|---|
| `Phases._flow_serial` (`phases.lua:848`) | drop | starts at 0; no queue entry is ever restored, so no `_serial` can mismatch |
| `Phases._action_mode` (`:808`) | drop (nil) | always set together with a picker, which re-enters as A\* or B; "charge"/"shift" mode is re-chosen from the menu |
| `Phases._pending_position_*` (`:174-181`) | drop | their prompts are A\* or B; the markers are swept (`main.lua:210`) |
| `Phases._move_continuation` (`:974`) | record presence only | the closure is lost; Overwatch row |
| `Phases._undo_note`, the re-prompt streaks (`:98`, `:146`) | drop | Undo is not saved at all |
| `Actions._saved_activation` (`actions.lua:3027`) | **record** (deep copy plus parent owner) | **Policy: a reload inside Last Wail's sub-activation ENDS it**, mirroring `finish()` (`legacies.lua:6060-6110`): restore the parent if its unit is alive; otherwise `current_activation = nil` and `activation_order.last_player = <parent owner>`; the spirit's health goes to 0, so the sweep defeats it. Without the record (an old save): `current_activation = nil`, hand-off. Loss: the spirit's remaining sub-activation AP |
| `Legacies._last_wail_active` (`legacies.lua:5905`) | drop | already re-initialised to false at module load |
| `State.end_of_activation_grants` (`state.lua:100-108`) | **scope in** (Q3: recommend `State.serialize`) | Disembody's owed move is plain data (`spells_swift.lua:382-389`); it is game position, not a prompt |
| `Bridge._pending_spell_drop` (`bridge.lua:7957`) | **record** | plain `{guid, player_key, card_name}`; the settle re-seeds it and calls `Bridge.release_spell_drop()` (`:8022`) so the dragged card goes back to hand |
| `SpellsSwift._open_reaction` (`spells_swift.lua:131`) | record `{window, responder}` (diagnostic and bot) | file-local by design ("must never be serialized into a save", `:127-129`); nil in a fresh VM means the window is closed, which is the ruling |
| `Templates._overwatch_queue` (`templates.lua:1364`) | record, then drop | loss: the queued holders' shots |
| `Combat._roll_waiters` (`combat.lua:608`) | drop | `die_roll` is B |
| `Spells._activation_effects` (`spells.lua:8`) | out of scope (Q8) — **S69: now backed by the serialized `State.activation_spell_effects` (G37)** | the Events handlers die with the VM |
| UI locals (`_relic_claim_sub_step` `ui.lua:1927`, `_card_pick_state` `:1988`) | drop | reset by the renderers on show (§6) |
| physical target markers | already swept | `Phases.destroy_orphan_target_markers` (`main.lua:210`) |

## 5. Settle functions for class B

The common tail is **S2A**: `if not Phases._handoff_if_activation_ended(owner) then Phases._prompt_action() end`. Here
`owner` is the active unit's owner, or `State.active_player`.

`_handoff_if_activation_ended` (`phases.lua:1544`) calls `_action_after_activation`. That function also drains
`end_of_activation_grants` (`:6093`), so Disembody's owed move survives. Outside the action phase, B settles fall
through to §3.3 instead (`hammerhafts` in deploy).

**5.1 The zero-health sweep (defeat, lethal and death-trigger families).** Rows: persist, last_wail, jinx_discard,
call_the_fallen, liastrum_transmuter, deaths_whisper, chaotic_impulse, and the concurrent prompts on on_unit_defeated.

- **What has been written before the prompt:** health <= 0 (`combat.lua:1062`), `_defeating = true` (`:1768`), and the
  `defeated_allies` append (`:1785-1791`). Mastery, discard, relic and husk work, the standee return and the removal
  all come after (`:2232` drains, then `_finalize_defeat`).
- **Settle:** for each unit with `health <= 0`, in sorted id order:
  1. clear `_defeating` (done in `settle_logical`);
  2. call `Combat.process_defeat(uid, nil, done)` with a new option **`{ reload_settle = true }`**. The option skips
     `Events.fire_ordered("on_unit_defeated")` (so no trigger prompt, which is ruling 2's "skipped") and the
     `enemy_defeated` swift window. It runs `_after_defeat_window` normally;
  3. guard against a second `defeated_allies` append.
- **Losses:**
  - kill credit, because `killer_id = nil`. That affects Reaper's Edge banish (`combat.lua:1794-1800`) and anything
    keyed on `killer_owner`;
  - every on_unit_defeated reaction.
- **What the player sees:** the unit is gone, its card is in the discard, mastery is paid, and then the S2A menu or
  hand-off.
- Widening `process_defeat` is new code at an emitter (memory: *Converting an Emitter Is New Code*). It needs a spec
  per suppressed branch. Q5 offers the alternative.

**5.2 Attack mid-roll (`die_roll` from `perform_attack`).** The AP was spent at `actions.lua:724`, and any
attack_declared swift is burned. Settle: S2A, with no refund (ruling 2). The player sees the action menu with AP one
lower and no Undo. The dice tray is not touched.

**5.3 The retaliation offer and free hits** (`combat.lua:2544`, G16). The free hit is skipped and the attack it
precedes is abandoned (S2A). The player sees the active unit's menu.

**5.4 Swift window.** `_open_reaction` is gone with the VM, so the window is closed. The owning flow's continuation is
the `check_timing_window(…, fn)` closure passed by the emitter (one of 11 windows, e.g. `actions.lua:1394`,
`combat.lua:1125`), and **it is not resumed**. Settle: §5.1 if any unit is at <=0 HP (ally_lethal_damage), else S2A.
Difference from a decline: a decline resumes the interrupted action; a reload abandons it.

**5.5 The slot walk.** No engine work happens before the last slot (`phases.lua:6492-6497`). Settle: re-seed and
release `pending_spell_drop`, then S2A. From the menu the player is back where they started, card in hand, nothing
spent. From a reaction or legacy door, that door's tail is lost.

**5.6 Damage-pipeline prompts.** Rows: damage_absorb, distract, andravons_protection, calderas_fist, knockback. The
pipeline is suspended *before* damage. Settle: S2A, and **no damage is applied** (Q2). The player sees the target
undamaged and the attacker's menu.

**5.7 Concurrent-trigger prompts** (`events.lua:339`, `:371`). The queued handler work is **dropped, not replayed in
default order**. Replaying it would need the handler closures. Settle by the emitting event: on_unit_defeated → §5.1;
on_attack_resolved (`actions.lua:1092`, `:1776`, `:2715`) → S2A.

**5.8 Last Wail.** Covered by §4 (the sub-activation ends) and §5.1 (the spirit is defeated). The player sees the
parent unit's menu, or the hand-off if the parent died.

## 6. The UI half

A re-raise renders through `State._on_pending_decision` (`main.lua:432-493`) with nothing new, because every A and A\*
re-entry calls the **owner's** raise function. That function rebuilds the context from State and paints its own
affordances:
- `_prompt_activate` paints the activate buttons (`phases.lua:1119-1120`);
- `_prompt_action` paints the attack targets (`:1709`);
- `_prompt_deploy_place` shows the anchors (`:11045-11046`);
- `_drain_cleave_attacks` paints the cleave targets (`:9172-9173`).

Renderers that read module state:
- **relic claim sub-step.** `_show_relic_claim_prompt` resets `_relic_claim_sub_step` and `_selection` itself
  (`ui.lua:6153-6154`). Nothing to set.
- **card-pick state** (`ui.lua:1988`). Written by the renderer on show (`:2655`, `:2765`). Nothing to set.
- **position marker** (`Phases._pending_position_spell` and siblings). Read by `main.lua:1045-1148` drop handlers, but
  only for B and A\* prompts, which are never re-raised. Nothing to set.
- **seat badge and toast.** `onLoad` already resets them (`:297-300`), so the re-raised prompt's first render paints
  the right seat.

New UI: one chat line when a B settle ran, e.g. `"Reloaded: Red's attack roll was abandoned (AP spent)."`. Built from
the record's `type` and the census "lost" column, and **owned prompts name the seat once** (memory rule).

## 7. Spec plan (busted; new `spec/s67_reload_recovery_spec.lua` unless the build session numbers it later)

Each round-trip example does: seed, then `local saved = onSave()`, then `State.init()`, then `onLoad(saved)`. The mock
runs `Wait.frames` immediately (`spec/tts_mock.lua:265`). It then asserts `State.pending_decision.type` and
`#State._decision_queue == 0`.
- **A:**
  - action phase with a live activation → `action_choose_action`;
  - deploy `sub_phase = "placing"` with staged entries → `deploy_place`, and `staged` intact (fence against
    `start_deploy_phase`);
  - refresh → `initiative_bid_challenger`.
- **A\*:** `action_select_skill_target` pending → `action_choose_action`; `deploy_swap_target` → `deploy_equip_select`.
- **B:**
  - attack `die_roll` pending (raised for real through `perform_attack` with the auto-resolver off) →
    `action_choose_action`, `ap` = pre-attack − 1;
  - `call_the_fallen` pending → the victim is removed, the opponent's mastery is paid, `_defeating` cleared, no
    `call_the_fallen` queued;
  - Last Wail mid-sub-activation → the parent is restored and the spirit is defeated.
- **C:** existing `main_spec.lua:102-130` stays green, and Flow is inert in setup.
- **Census fence:** a source scan in the style of `s37_render_coverage_spec.lua`. It collects every `type = "<lit>"`
  inside `set_pending_decision`/`enqueue_decision` calls in `lua/*.lua` and `lua/effects/*.lua`, **plus** the
  `ROLL_DECISION_TYPE` constant and every literal passed as `_prompt_spell_slot_choice`'s 2nd argument. It asserts
  that set equals `Flow.CLASS`'s keys, in both directions.
- **Context fence:** a spy wrapper on `State.set_pending_decision` / `enqueue_decision` installed for the whole spec
  file. It drives one raise per family and asserts that `Flow.sanitize(d.context)` round-trips through `JSON.encode`
  and contains no function, userdata or `getGUID` table. Plus named examples for the four known offenders (die_roll
  `on_refused`, `card_obj`, `trigger_context`, `hand`).
  *Limit:* a spy only sees the raises the spec drives. The static half is a scan for `context = {` blocks naming
  `_obj`, `function(` or `callback`. That scan is advisory (Q7).
- **Idempotence:** `onLoad(saved)` twice in one VM. The second run raises the same single prompt; mastery is paid once;
  the discard grows once.
- **Undo and snapshot carry no flow:** `State.push_undo()` and `State.snapshot()` while a decision is pending; assert no
  `flow` key and no `pending_decision`. Also assert `onSave()`'s JSON *has* `flow`.
- **Capture before rehydrate:** `onSave()` called between `onLoad` and the frames block returns the loaded record.
  Stub `Wait.frames` to defer.
- **Mutations to run in the build session** (on a full repo copy, never `--lpath`):
  - drop the `_defeating` clear;
  - drop the pending guard;
  - swap `start_action_phase` for `_prompt_action` in the no-activation branch;
  - drop record consumption;
  - write `is_sub_activation` to a wrong value.

## 8. Live plan (the build session)

**🔴 S68: the faithful driver below CANNOT work, measured.** A bridge Save & Play hands Global `onLoad` `saved_data == ""` ALWAYS — with the on-disk `LuaScriptState` empty or holding a live `onSave()` (a hooked `onLoad` read type string, length 0) — and `tts_test_bridge._load_script` never reads `LuaScriptState` anyway. And in a WORKSHOP-MOD session TTS prints "cannot commit save changes to a workshop mod" and reloads the pristine objects. The S68 driver was instead: Save & Play of the built script with an appended `onLoad` shim that substitutes the captured `onSave()` string when `saved_data` is empty (fresh VM, the real `onLoad` and 5-frame block; the world is the pristine mod). It validates the re-raise and the HUD; it cannot validate affordances painted on standees (`docs/dev/driving_the_game.md` §4.0.az). A true save → load needs a human.

**Driver: faithful, primary (S67 text, superseded).** This depends on the owner's measurement and is chosen because of it.
1. Drive the real game to the target point (Step 0 startup chain, then real play).
2. Run `exec "return onSave()"` and keep the string.
3. Copy `Saves/TS_Save_1.json` to a scratch save, set its `LuaScriptState` to that string, and `push --script <copy>`.

This is a true TTS reload with that state, including the per-model `onLoad` ordering. **Plain `push` is not a reload
test**: it reloads the pristine on-disk state.

**Driver: cheap.** This is the busted-equivalent and covers the engine only. After step 2, `push` (pristine), then
`exec "onLoad(<captured json>)"`. It skips the object-side restore (standee positions, HP bars as saved), so it cannot
validate §6's painted affordances or the snap-backs.

**Three drives**, each with a **BEFORE** capture (today's build: the HUD is painted and nothing is clickable) and an
**AFTER** capture (the new build):
1. **The action menu.** A Red activation with 2 AP. Reload. Expected: `action_choose_action` for Red, attack targets
   painted. Capture the HUD crop and the board.
2. **A deploy step.** Blue mid-`placing` with 2 staged cards. Reload. Expected: `deploy_place` for Blue, anchors shown,
   both staged cards still listed.
3. **A die roll mid-attack.** Red declares a melee attack and stops at `die_roll`. Reload. Expected: the chat line
   "attack roll abandoned (AP spent)", Red's menu with AP − 1, no die prompt.

Optional fourth drive, if time allows: a Call the Fallen prompt after a defeat (the sweep: discard, mastery, standee
returned).

A still frame cannot settle whether the reload chat line is *noticed* (stated limitation).

## 9. Bot delta (Stage 3) — for `driving_the_game.md`'s register

- After any `onLoad`, a bot re-derives its step from State plus `State.pending_decision`. It must never assume its
  pre-reload intent survived. `flow.pending.class`, saved alongside, is what it reads to learn **what it lost**:
  - **A**: the same question again;
  - **A\***: an earlier question, nothing spent;
  - **B**: the action was abandoned and resources are spent.
- Losses to expect under B:
  - an attack's AP and its burned swift;
  - a skipped Persist, Protection or defeat trigger;
  - an un-applied pre-damage hit;
  - a closed reaction window that does not resume the opponent's action;
  - Last Wail's remaining AP;
  - kill credit (`killer_id = nil`).
- Driver-vs-bot delta: the test driver can capture `onSave()` by exec and inject it; a bot cannot reload at all. For
  the bot, reload recovery only matters as *robustness to a human host's reload*. It should poll for the pending slot
  after `onLoad`, not re-issue its last answer. `State.hot_seat` is still not the bot flag (memory).

## 10. Open questions (each with a recommendation)

1. **Q1: the refund divergence.** Ruling 2 says no refund, but the engine's own refusal of the same `die_roll` refunds
   (`actions.lua:1482-1499`). *Recommend:* keep the ruling, print the loss in the chat line, and record it in G36 as
   intentional.
2. **Q2: suspended pre-damage pipelines.** The damage is never applied. Should the settle apply `context.damage` to
   `context.target_id`? *Recommend:* no. Replaying damage re-enters lethal, Persist and every damage listener (new
   emitter path). Abandoning matches "attack abandoned".
3. **Q3: `end_of_activation_grants`.** Put it in `State.serialize` (game position, plain data, written only after
   `clear_undo` in the hit_scored window, so the undo footprint is unaffected), or in `flow.module`?
   *Recommend:* `State.serialize`, plus its `deserialize` line. Also amend C-8 (`deferred_interactions.md:143`).
4. **Q4: the deploy_equip_target return.** Recovering the dropped attachment needs `Bridge.move_card_to_hand(pk, guid)`
   from `card_obj_guid`. *Recommend:* yes. Otherwise the card lies on the table while the hand lists it.
5. **Q5: the defeat-trigger alternative.** Instead of suppressing on_unit_defeated, re-run `process_defeat` fully, so
   the player is *re-asked* the trigger (more faithful, but not "skipped"). *Recommend:* follow ruling 2 (suppress)
   unless the owner prefers re-asking. Re-asking needs no new `process_defeat` option, so it is smaller code. Owner's
   call.
6. **Q6: the Soul Tethering sub-steps.** Whether `soul_tethering_ally` / `_skill` are raised *after* the card discard
   (an unrecoverable loss) was not determined. *Recommend:* the build session reads `legacies.lua:5201-5420` and adds a
   line to the census.
7. **Q7: the static context scan.** Should it be a hard fence or advisory? *Recommend:* advisory (print), plus the hard
   spy-based fence. A hard static scan over 83 sites would be mostly false positives.
8. **Q8: spell-registered effects.** These are channel buffs and frailty, lost on any mid-activation reload (briefing
   error 9). *Recommend:* open a new register row (D-23), out of G4's scope, and do not widen this build.
9. **Q9: the standee snap on B and A\*.** Only the charge picker is known to leave a standee off its State position.
   Should the settle snap *every* bound standee to State? *Recommend:* only the record's `unit_id` / `mover_id`. A
   global snap would fight `HudCompat` and a mid-flight `setPositionSmooth`.
10. **Q10: `relic_claim` `resume`.** Should the raise at `endgame.lua:962` publish
    `resume = {current, other, current_passed, other_passed}`? *Recommend:* yes, 4 lines. Otherwise a reload
    mid-claim re-asks the claim order.

## 11. Size estimate and staging

| file | change | ~lines |
|---|---|---|
| `lua/flow.lua` (new) | `CLASS` table (76), sanitize, capture/load, `settle_logical`, sweep, `reenter_from_state`, chat line | 350-450 |
| `lua/main.lua` | `onSave` wrapper, `load_record`, two calls | 20 |
| `lua/combat.lua` | `process_defeat` `reload_settle` option (or none, under Q5 = re-run) | 25 |
| `lua/endgame.lua` | `relic_claim` `resume` | 5 |
| `lua/state.lua` | `end_of_activation_grants` in serialize/deserialize (Q3) | 4 |
| `lua/_build_order.txt`, `.luacheckrc` | add `flow.lua` / `Flow` | 2 |
| `spec/s67_reload_recovery_spec.lua` (new) | §7 | 450-600 |
| `lua/test_harness.lua` | three `s67r.*` in-TTS scenarios (the cheap driver in a scenario) | 150 |
| docs | G36 in `engine_contracts.md`, D-21 closed, C-8 amended, driving §, bot delta | ~150 |

**Stages by file conflict:**
- **S1** (`state.lua`, `combat.lua`, `endgame.lua`): the three small owner changes. Their spec examples go in the new
  spec file's first block.
- **S2** (`flow.lua` and its spec): this can start in parallel with S1 against the documented S1 signatures.
- **S3** (`main.lua`, `_build_order.txt`, `.luacheckrc`): the wiring. It starts after S2.
- **S4** (`test_harness.lua`): the splice. It is serial after S3 because the harness is shared with any other builder.

Then the separate review workflow (lenses plus the cross-item drift reviewer), the fix round, the independent verifier
(mutations on a full copy including `mod_extracts/`), and finally §8 live.

## 12. Session adjudication (S67 owner, 2026-10-12) — rulings that bind the build session

Verified against source before ruling: `Actions.spend_ap` at `actions.lua:724` precedes the roll; the `die_roll`
`on_refused` at `actions.lua:1482-1499` refunds `Config.AP_COST_ATTACK`; `unit._defeating` is written on the unit at
`combat.lua:1768` and swallows re-entry at `:1762-1767`; `ROLL_DECISION_TYPE` (`bidding.lua:752`) and
`type = decision_type` (`phases.lua:8938`) are the five grep-invisible raises.

The owner's rulings as given in plan mode: (1) G4 is Stage 2, built later from this draft; (2) class B default =
decline and settle — a lost prompt counts as refused, the window closes unanswered, the legacy trigger is skipped, the
engine settles to the owner's action menu or the hand-off; (3) the record is written by an `onSave` wrapper, never by
`State.serialize`; (4) C-7's logical / presentational split; (5) re-enter the owner's step from State, never a closure.

| Q | Ruling | Why | Cost if wrong |
|---|---|---|---|
| Q1 refund | **Refund the attack's AP on the mid-roll settle**, exactly as the engine's own refusal of that `die_roll` does (`actions.lua:1495`): paid attack `+AP_COST_ATTACK`, charge 0 and free attack 0 (a refused charge ends at A−2 too). The line is refusal-shaped ("lost on reload"). | The owner chose "decline and settle" as the option described as *matching today's `on_refused` semantics*. **CONFIRMED by the owner in S68 plan mode.** | one `ap + Config.AP_COST_ATTACK` line, reversible |
| Q2 | No damage applied on a suspended pre-damage pipeline. | Replaying damage re-enters the pipeline (lethal, Persist, every listener) from a new emitter path. | a hit lost on reload; recorded loss |
| Q3 | `State.end_of_activation_grants` goes into `State.serialize` / `deserialize`; amend register row C-8. | It is game position, plain data, written after `clear_undo`. | undo footprint spec must be re-measured (`spec/s50_undo_footprint_spec.lua`) |
| Q4 | Yes: `Bridge.move_card_to_hand(pk, card_obj_guid)` on the `deploy_equip_target` settle. | The hand lists the card; the table must agree. | a stray physical card |
| Q5 | **Suppress** (`{ reload_settle = true }` on `Combat.process_defeat`, skipping `on_unit_defeated` and the `enemy_defeated` window), with one spec per suppressed branch. | Ruling 2 says "skipped", and re-asking would make the reload a second chance at a trigger the player may have been in the middle of declining. | ~25 lines at an emitter (memory: converting an emitter is new code) |
| Q6 | **Settled S68:** the card is discarded only in `soul_tethering_skill`'s callback after the third pick, so a reload at any Soul Tethering prompt loses only the offer. | read by the S2 builder | — |
| Q7 | Advisory static scan + the hard spy-based fence. | 83 sites, mostly false positives for a static scan | — |
| Q8 | New register row **D-23**: spell-registered effects (channel buffs `Spells._activation_effects`, frailty) are lost on ANY mid-activation reload; out of D-21's scope. | same root cause, different fix (a registry for spell effects) | a reload mid-activation silently drops buffs until D-23 — **RESOLVED S69: D-23 closed, contract G37** (`phase_2be.md`) |
| Q9 | Snap only the record's `unit_id` / `mover_id` standees. | a global snap fights HudCompat and mid-flight smooth moves | one off-position standee |
| Q10 | Yes: `relic_claim` publishes `resume = { current, other, current_passed, other_passed }`. | 4 lines; otherwise a reload mid-claim re-asks the order | — |

Naming: this work is cited as **D-21 / CA-G4** (contract G4 in `engine_contracts.md` is "UI conventions"); the built
contract will be **G36**. The reload DRIVER for the build session is the faithful one (§8): capture `onSave()` by exec,
write it into a COPY of the save JSON's `LuaScriptState`, push the copy — measured S67: a bare bridge push resets the
Global's script state to the pushed file's (empty) state.
