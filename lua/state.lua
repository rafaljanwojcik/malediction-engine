-- State: game state model for the Malediction engine.
-- Central data store for round, phase, players, units, cards.
-- Provides serialization for TTS save/load and snapshot/restore for testing.

State = {}

-- =========================================================
-- Internal helpers
-- =========================================================

---Deep copy a table. Skips metatables and functions.
---@param t any
---@return any
local function deep_copy(t)
    if type(t) ~= "table" then
        return t
    end
    local copy = {}
    for k, v in pairs(t) do
        copy[k] = deep_copy(v)
    end
    return copy
end

-- Counter for generating unique test unit IDs
local _test_unit_counter = 0

-- =========================================================
-- Initialization
-- =========================================================

---Initialize default game state.
function State.init()
    -- S258: the attack-window depth (Actions, not saved) starts at 0 in a new game and after a load.
    if Actions and Actions.reset_attack_window_depth then
        Actions.reset_attack_window_depth()
    end
    State.current_phase = "setup"
    State.setup_started = false
    -- S351: the Decks screen's flow (lua/decks_ui.lua). nil: not in it (the old flow, or not confirmed yet);
    -- "loading": the decks are confirmed (Setup.confirm_decks) and Start has not been pressed, so a reload brings
    -- the Decks panel back at its Start state instead of the HUD; "done": Start was pressed
    -- (Setup.reveal_board). Saved. Each seat's `deck_source` (below, inside State.players) says what it plays.
    State.decks_stage = nil
    State.round = 1
    State.active_player = "player1"
    State.initiative = "player1"
    -- S51 CA-36 (F1): "somebody HOLDS initiative". The "player1" above is a
    -- seed, not a holder -- nobody holds initiative until the setup bid
    -- (game_rules §3.7), whose stake it is. `Bidding.set_initiative` sets this
    -- on every write; the HUD [INIT] marker (`UI_Engine.update`) and the
    -- Initiative token re-sync (`Bridge.sync_initiative_token`) read it.
    -- Serialized. Fenced like the field itself:
    -- spec/s51_initiative_write_fence_spec.lua.
    State.initiative_assigned = false
    -- S66 (G8): the dead `initiative_player` field is GONE -- it had no writer
    -- (S35 MG-4 reset it to nil here so a stray value could not shadow the
    -- real holder) and its one reader, Placement's `_initiative_turn()`, now
    -- reads `State.initiative` alone. Fenced by
    -- spec/s66_g3_concurrent_triggers_spec.lua A11.
    State.players = {
        player1 = {
            echo = 0,
            mastery = 0,
            color = "Red",
            hand = {},
            deck = {},
            discard = {},
            banish = {},
            seeker_zone = {},
            legacy_card = nil,
            -- S351: what the seat plays, written by Setup.confirm_decks (the Decks screen): { kind = "official" |
            -- "community" | "custom", name, seeker, cards = { [name] = copies } } (cards nil for a custom deck: a
            -- private list, and State.players ships to the agent's mirror). nil in the old flow. Saved with the
            -- seat; a new game drops it with the whole table (State.init).
            deck_source = nil,
            -- S32: this seat wants to be asked about reactive swifts. Read
            -- through State.swift_prompts_on, never directly -- the convention
            -- is `~= false`, so a save written before this field existed reads
            -- as ON rather than silencing a returning player's reactions.
            swift_prompts = true,
        },
        player2 = {
            echo = 0,
            mastery = 0,
            color = "Blue",
            hand = {},
            deck = {},
            discard = {},
            banish = {},
            seeker_zone = {},
            legacy_card = nil,
            deck_source = nil,
            swift_prompts = true,
        },
    }
    State.units = {}
    State.relic_display = {}
    State.husks = {}
    -- S35 (MG-1): the ONE husk-id generator's counter, reset here beside the
    -- table it names into. Three separate counters used to mint `husk_N` ids
    -- into State.husks (placement's, endgame's, add_test_husk's) and init()
    -- reset none of them, so a defeat-spawn re-issued an id placement had
    -- already used and silently overwrote a live husk. Every generator now
    -- draws from here: Placement.confirm_pending, Placement.auto_place_husks,
    -- Endgame._next_husk_id, State.add_test_husk. Deliberately NOT serialized
    -- (it is derivable from State.husks, and a save must not carry engine
    -- bookkeeping) -- which is why Endgame.spawn_husk also re-generates on a
    -- collision, for the reload case where this is 0 and husks are restored.
    State._husk_counter = 0
    State.relic_deck = {}
    State.game_result = nil
    State.terrain_pieces = {}
    -- S99: the encoded `terrain_pieces` of the last save, { pieces, json }
    -- (State.encode_save). Session memory: never serialized.
    -- S222: the unit being taken off the table right now (State.end_activation_if_active).
    State._leaving_unit_id = nil
    State._save_terrain_cache = nil
    State.current_activation = nil
    -- S35 Stage A Item 1: grants that must OUTLIVE the activation that
    -- created them (today: Disembody's end-of-activation move). Deliberately
    -- outside current_activation so the production sites that nil the
    -- activation without running Actions.end_activation cannot drop them;
    -- drained by Phases._drain_end_of_activation_grants. The writer
    -- (graze_and_move) lazy-inits too; this reset is for reload/spec
    -- hygiene. SERIALIZED since S68 (D-21 / G36, ruling Q3): it is game
    -- position -- plain data, Disembody's owed move -- not a prompt, so a
    -- save/load mid-grant keeps the move owed (State.serialize below).
    State.end_of_activation_grants = {}
    -- S69 (D-23): the activation-scoped spell effects ("during this
    -- activation" buffs, wards, latches) as plain records {kind, sid, data}.
    -- Their Events handlers are closures and die with the VM; this list is
    -- what Spells.rehydrate_activation_effects rebuilds them from after a
    -- load. Written only through Spells.arm_activation_effect; emptied with
    -- Spells._activation_effects at activation end (Spells._register_cleanup)
    -- and by Spells.reset. SERIALIZED -- and therefore inside push_undo's
    -- snapshot too, which is safe: see State.serialize.
    State.activation_spell_effects = {}
    State.activation_order = {
        last_player = nil,
        -- D5 (game_rules.md:148): who the initiative holder chose to activate
        -- first this round, written by Phases._prompt_first_activator and read
        -- by Actions.get_next_activating_player's `last_player == nil` branch.
        -- nil means "nobody has been asked yet", and the pre-D5 default (the
        -- initiative player) applies.
        --
        -- No serialization work needed: State.serialize deep-copies
        -- activation_order wholesale, so the field rides along -- pinned by
        -- spec/state_spec.lua rather than assumed.
        first_activator = nil,
        player1_done = false,
        player2_done = false,
    }
    State.pending_decision = nil
    State._decision_queue = {}
    -- Item 2 / Item 3: reset the drain latch and the same-pass promotion
    -- guard so a session-start (or test) reset can never inherit either
    -- stuck true/non-nil from a prior game -- see _drain_decision_queue's
    -- doc block for why they can, in principle, still get stuck.
    State._draining_decision_queue = false
    State._decision_drain_promoted = nil
    -- Re-audit Item 6: reset alongside the latch/marker above, for the same
    -- reason -- a fresh game must not inherit a prior session's pass id
    -- (harmless either way since it only needs to be monotonic WITHIN a
    -- session, but resetting it keeps test assertions on its exact value
    -- meaningful).
    State._drain_pass_id = 0
    State._last_decision_drain_error = nil
    -- 2026-08-10: reset the inline auto-resolution depth and the give-up
    -- signal for the same reason as the latch above -- a fresh game (this
    -- runs on every onLoad) must not inherit either. The depth also heals
    -- itself on a resolver change (see _auto_resolve_owner); this is the
    -- coarse reset, and the only thing that clears a give-up the engine
    -- itself never clears.
    State._auto_resolve_depth = 0
    State._decision_gave_up = nil
    State._decision_gave_up_reason = nil
    State._decision_gave_up_count = 0
    -- S81 F-2: monotonic count of resolve_decision calls (see the field's
    -- doc block). Reset with the give-up count: a fresh game starts at 0.
    State._decision_resolve_count = 0
    -- S92 (RP-10): the attention signal, reset with the give-up signal (a fresh
    -- game starts clean). The `on_attention` push hook is NOT reset: it is a session
    -- hook, like State.bot_players.
    State._attention_count = 0
    State._attention_last = nil
    State._attention_log = {}
    -- S92 fix round: a hint still showing from the previous game is REPAINTED
    -- away here, not left on screen until the next HUD update.
    local had_hint = State._attention_hint ~= nil
    State._attention_hint = nil
    if had_hint and UI and UI.setAttribute and UI_Engine and UI_Engine.hint_text then
        pcall(function()
            UI.setAttribute("engineHintText", "text", UI_Engine.hint_text())
        end)
    end
    State._noting_attention = false
    -- S48 (G11): the once-per-game latch for the "decision refused: game over"
    -- beacon that set_pending_decision / enqueue_decision print the FIRST time
    -- a raise arrives after State.game_result is set. Reset here (a new game
    -- clears game_result on the line above this block) and by
    -- TestRunner.clear_decision_residue.
    State._game_over_refusal_beaconed = nil
    State._legacy_effects = { player1 = {}, player2 = {} }
    State.deployment_zone = nil
    State.deploy_state = nil

    -- Undo system (session-only, not serialized)
    State.undo_snapshot = nil
    State.undo_available = false
    State.undo_mover = nil
    State.undo_grant = nil

    -- Player-driven setup placement state machine (terrain → husks).
    State.placement = {
        stage = "terrain_size_large",
        turn = 1,
        pending_drop = nil,
        skip_request = { p1 = false, p2 = false },
    }
    State.terrain_trays = { player1 = {}, player2 = {} }
    State.husk_tray = {}

    -- Relic display physical mapping. Discovered at setup by
    -- Bridge.discover_relic_display: `relic_display_guids` maps relic name
    -- → TTS Card GUID for the four face-up display cards; slots holds the
    -- fixed table positions used to physically refill an empty slot after
    -- claim. Both populated lazily; missing entries leave the engine flow
    -- working without physical movement.
    State.relic_display_guids = {}
    State.relic_display_slots = {}

    -- Hot-seat mode: auto-switch the single human between Red and Blue when
    -- turns hand off. Deliberately the PRE-DETECTION default, not a verdict:
    -- State.init() runs before anything has looked at the seat map (and runs
    -- again on every onLoad), and hot seat is the safe guess -- it leaves
    -- every prompt visible to everyone, whereas a wrong `false` hides a
    -- prompt from the only human at the table. Bridge.refresh_hot_seat()
    -- recomputes this from the live seat map on the load path (main.lua
    -- onLoad) and at game start (Setup.commit_start_game).
    State.hot_seat = true
    -- S193 R-S1 (sticky online): set by Bridge.refresh_hot_seat once a game in
    -- progress has had two seated humans; from then on the table stays online
    -- for that game (a seat that empties waits for its human). Saved with the
    -- game; cleared HERE, so a new game, Play Again and the manual hand-over
    -- (all through State.init) start unlocked. A bot seat lifts it without
    -- clearing it (Bridge.online_locked).
    State.online_locked = false

    -- S193 (item 6.13): the game log, one { round, phase, text } per resolved
    -- event (lua/game_log.lua). Emptied HERE, so a new game and Play Again
    -- start a new log. NOT in State.serialize (push_undo's snapshot: a line
    -- logged after it would make every Undo dirty); main.lua's onSave carries
    -- it beside State (GameLog.save / GameLog.load).
    State.game_log = {}

    -- S35 RP-9: which seats a bot is driving, pk -> true. Cleared here because
    -- a fresh VM (onLoad) has no session yet; the in-VM new-game reset
    -- (`Setup.reset_for_new_game`, S49 CA-5) carries the roster ACROSS this
    -- call, since who drives a seat is a property of the session, not of the
    -- game. See State.is_bot for why this is a roster and NOT State.hot_seat.
    State.bot_players = {}
    -- S152 (stage 2 S-B): which bot seats are REMOTE (a chat agent decides
    -- for them), pk -> true. A session property beside the roster, with the
    -- same life: cleared here, carried by Setup.reset_for_new_game, never
    -- serialized (Bot.save_fields carries it beside State). See State.is_remote.
    State.remote_players = {}

    -- 🔴 INCREMENTED, NEVER ASSIGNED A CONSTANT, and that is the whole
    -- mechanism -- see State.epoch_guard. `State._game_epoch = 0` here would
    -- read as correct, pass a shape check, and be completely inert: a closure
    -- scheduled by game 1 holds 0, game 2's init writes 0, the guard compares
    -- equal and every deferred tail from the abandoned game runs against the
    -- fresh one. `spec/s35_new_game_reset_spec.lua` pins exactly that mutation.
    --
    -- The `or 0` is for the very first init(), where the field does not exist
    -- yet; from then on this is a monotonic counter that never resets, which is
    -- also why it is NOT serialized (a reload starts a fresh VM, and every
    -- closure that could have held an old value died with the previous one).
    State._game_epoch = (State._game_epoch or 0) + 1
end

---Wrap a callback so it runs only while the game that scheduled it is still the
---game being played.
---
---THE BUG CLASS THIS EXISTS FOR. `Setup.reset_for_new_game` made
---`Setup.start_standard` re-runnable inside one VM for the first time, and
---neither it nor `Setup.confirm_seeker_selection` was written to be re-entrant.
---Three tails were measured completing INTO the reset state:
---  * `start_standard`'s relic take is deferred five frames and reads the module
---    upvalue `relic_deck_obj` at CALL time. Driven for real -- start_standard →
---    confirmPlayAgain → start_standard → elapse frames -- `takeObject` fired
---    EIGHT times, so game 2's face-up relic display got eight cards where §3.4
---    says four.
---  * `confirm_seeker_selection` activates `playAgainPanel` BEFORE it schedules
---    the per-seat bag unpack, so PLAY AGAIN is on screen for the entire
---    multi-second unpack. Those callbacks write `legacy_card`, `echo`,
---    `seeker_card` and `Bridge._card_owners`, then raise a live `setup_ready`
---    whose callback is `Setup.commit_start_game()` -- landing in an engine that
---    reset seconds earlier and is showing the main menu. No race needed.
---  * `Bidding._reveal_and_pause` schedules its flow continuation through a
---    1.5 s `Wait.time`, and `playAgainConfirm` is a modal that stays open until
---    Yes/No -- so a player can leave it open and press Yes during the pause.
---
---THE PATTERN IT GENERALISES. `Combat._on_die_settled` is the one async tail
---that was already safe, and it is safe because its deferred body re-reads
---`Combat._roll_waiters[owner]`, which the reset clears. That is a per-feature
---version of this: re-check, at RUN time, that the thing you were scheduled for
---still exists. The epoch is the same check with nothing to re-read.
---
---WHAT IT IS NOT FOR: presentation -- guarding those would be noise that hides
---which tails actually carry flow. ⚠️ Since S46 the reset DESTROYS the previous
---game's pieces (`Setup.teardown_previous_game`), so a presentation tail that
---still holds a HANDLE to one of them must read `isDestroyed()` first: on a
---destroyed handle only `isDestroyed()` / `getGUID()` are safe, and any other
---method is a CLR NullReferenceException that bypasses pcall (measured S46).
---A tail that re-resolves by GUID (`getObjectFromGUID` -> nil) needs nothing.
---
---TWO SHAPES, ONE MECHANISM. `State.epoch_gate()` captures the epoch and hands
---back a predicate -- use it when a chain of NESTED callbacks must all answer to
---the same capture, or when the body is too large to wrap without reindenting
---it. `State.epoch_guard(fn)` is the wrapper form, for a callback handed
---straight to `Wait.*` or a `callback_function`.
---@generic F: function
---@param fn F
---@return F guarded Same signature; a no-op returning nothing once the epoch moves
function State.epoch_guard(fn)
    local same_game = State.epoch_gate()
    return function(...)
        if not same_game() then
            return
        end
        return fn(...)
    end
end

---Capture the current game epoch; the returned predicate answers "is the game
---that captured me still the game being played?". See `State.epoch_guard` for
---the bug class and for when to use which shape.
---@return fun(): boolean same_game
function State.epoch_gate()
    local epoch = State._game_epoch
    return function()
        return State._game_epoch == epoch
    end
end

-- =========================================================
-- Activation bookkeeping
-- =========================================================

---S222 second fix pass (D3): is `unit_id` leaving play right now? True only inside
---State.end_activation_if_active's abandon of the activation's records -- the one
---place every removal route (a defeat, Gift of Flesh, Decree of Valcaris, Deadly
---Bargain, a return to hand, the Everlasting Heart) passes before it drops the unit.
---@param unit_id any
---@return boolean
function State.is_leaving_play(unit_id)
    return unit_id ~= nil and State._leaving_unit_id == unit_id
end

---End the activation of a unit that is being removed from play, when that unit
---is the one currently activated.
---
---🔴 THIS IS **THE** TEARDOWN FOR EVERY REGISTRY-BYPASSING REMOVAL IN THE
---ENGINE, and it lives here -- in `state.lua`, which every module can reach at
---CALL time regardless of concatenation order (this is a table-field call, so the
---build order is irrelevant; `state.lua` is in fact fifth in
---`lua/_build_order.txt`, behind config, the two card-id maps and cards). It is
---not a spells helper, not a combat helper, and there is no second copy of it
---anywhere:
---`spec/s45_teardown_fence_spec.lua` scans every `.lua` under `lua/` and demands
---a call to this function within 12 lines above every `State.units[x] = nil`,
---with no exemption list, and demands that nobody writes the block out inline
---again.
---
---🔴 IT IS A CLASS, NOT AN INCIDENT, AND IT HAS BITTEN FOUR TIMES.
---`Combat.process_defeat`'s own defeat window (`_after_defeat_window`, a local
---closure -- combat.lua:~1443, NOT `_finalize_defeat`, which is a different
---closure that merely calls it) tears the activation down when the unit it is
---killing IS the active unit, and every removal that deliberately does NOT route
---through `Combat.process_defeat` therefore has to do it itself. Each of the four
---was found the same way -- live, as a frozen table, after the feature that made
---the site reachable shipped:
---
--- * `Spells._return_unit_to_hand` -- the S29 review BLOCKER, the moment
---   Demanifest gained a filter that paints the caster's own active unit;
--- * Gift of Flesh -- S44 fix round 1, "choose an ally you own" admits the
---   active unit;
--- * Deadly Bargain -- S44 fix round 3, same clause, and a BANISH rather than a
---   defeat, which is why nobody thought to look;
--- * Decree of Valcaris -- S45 Stage A, and it was ALREADY SHIPPING when S44
---   closed the other three. Its slot-1 filter is `owned_allies` plus
---   `card_type_exclude = "seeker"` and nothing else, so it paints the active
---   unit exactly as Gift of Flesh's does.
---
---S44 rounds 1 and 2 each added another copy of the same six lines; round 3
---extracted a file-local helper that only `effects/spells.lua` could reach, so
---`combat.lua` (two sites) and `effects/legacies.lua` (one) still carried their
---own spellings -- and they had already drifted (see the `unit` note below).
---S45 promoted it here and fenced it.
---
---WHAT IT DOES: gated on the removed unit being the ACTIVE one, record
---`last_player` for the seat, then clear the slot. Without it
---`State.current_activation` stays truthy while `State.units[unit_id]` is nil --
---so `Phases._handoff_if_activation_ended` sees a live activation and refuses to
---hand off, and `Phases._prompt_action` early-returns on a unit that is gone: no
---prompt, no queue entry, no error, and neither seat able to act.
---
---`last_player` is recorded HERE because `Actions.end_activation`'s own
---bookkeeping would read a nil unit by the time it ran.
---
---⚠️ `unit` GATES `last_player` ONLY -- the slot is cleared either way, and so
---is the case where there is no `State.activation_order` at all. combat.lua's
---Cleave fallback used to hoist BOTH tests into its outer condition, which meant
---a nil `activation_order` would have left the slot set -- the freeze, via the one
---path that existed to prevent it. LATENT, not an incident anyone hit: nothing in
---`lua/` ever assigns nil to `State.activation_order` (`State.init`,
---`Actions`, `Phases` all build a table, and `State.deserialize` only overwrites
---it from a truthy field), and the hoisted `and u` was always true there because
---the enclosing `if State.units[target_id]` guarantees it. Dropping the hoist is
---still right -- a force-clean that can strand the slot is self-defeating -- and it
---is pinned in `spec/s45_teardown_fence_spec.lua`. Do not go looking for the
---incident report.
---
---CALL IT BEFORE `State.units[unit_id] = nil`, matching combat.lua's order.
---Nothing in it reads `State.units`, so the order is a convention rather than a
---requirement -- but keeping all seven sites identical is the point of having one
---function, and the fence's window is written for that order.
---
---S69 ADJ-7: none of these routes fires on_activation_end, so ending a
---(non-sub) activation here also drops its activation-scoped spell records
---(`Spells.abandon_activation_effects`) and hands Entrap the Mind's control
---back (`Legacies.restore_entrap_on_abandon`), both runtime-guarded.
---@param unit_id string|nil the unit being removed
---@param unit table|nil that unit (reads `owner` only)
function State.end_activation_if_active(unit_id, unit)
    if State.current_activation and State.current_activation.unit_id == unit_id then
        if State.activation_order and unit then
            State.activation_order.last_player = unit.owner
        end
        local was_sub = State.current_activation.is_sub_activation -- before the nil
        State.current_activation = nil
        -- `was_sub`: a Last Wail spirit dying inside its own sub-activation
        -- nils the SUB here, and Last Wail's finish() puts the live parent
        -- back -- whose records must survive. (The pair above stays within
        -- spec/s45_teardown_fence_spec.lua's six-line window: keep comments
        -- out of it.)
        if not was_sub then
            -- S69 ADJ-7: this route never fires on_activation_end, so the
            -- activation-scoped spell records (Forced March, Ward, a Soul
            -- Tethering copy, a Reversion return) used to stay live into the
            -- NEXT activation. Drop them the way a reload in the gap does --
            -- records only: the full cleanup's ResolutionStack.clear_stranded
            -- must not run here, as this is reached from inside resolvers.
            -- Runtime-guarded: state.lua loads before spells.lua, and specs
            -- load State without Spells / Legacies.
            if Spells and Spells.abandon_activation_effects then
                -- S222 second fix pass (D3): every caller removes `unit_id` from play right after this call, so
                -- an abandon handler must not give that unit anything back (Lobotomy's restore: no re-register,
                -- no line). State.is_leaving_play(unit_id) answers it for the abandon's duration only.
                State._leaving_unit_id = unit_id
                local ok, err = pcall(Spells.abandon_activation_effects)
                State._leaving_unit_id = nil
                if not ok then
                    error(err, 0)
                end
            end
            -- Entrap the Mind's control returns with the activation's end on
            -- every route (owner ruling, S69 fix round; legacies.lua).
            if Legacies and Legacies.restore_entrap_on_abandon then
                Legacies.restore_entrap_on_abandon()
            end
        end
    end
end

-- =========================================================
-- Hot-seat mode
-- =========================================================

---Set hot-seat mode. Pure setter by design: seat DETECTION lives in
---Bridge.detect_hot_seat because it touches Player / getSeatedPlayers, and
---state.lua stays free of TTS calls.
---
---Normalizes anything that is not an explicit `false` to `true`. Every
---consumer of this flag in lua/ui.lua tests the exact literal
---`State.hot_seat == false`, so a nil stored here would read as hot seat at
---the visibility layer while reading as online play at
---Bridge.switch_seat_for_player's `if not State.hot_seat` guard -- the two
---halves would disagree, and no prompt would reach a seat. Normalizing on
---the way in makes that shape unrepresentable.
---@param is_hot boolean|nil true (or nil/unknown) = hot seat, false = online play
---@return boolean stored The value actually stored on State
function State.set_hot_seat(is_hot)
    State.hot_seat = (is_hot ~= false)
    return State.hot_seat
end

---Is this seat played by a bot? (S35, RP-9 — Stage 3's first engine hook.)
---
---🔴 **`State.hot_seat` IS NOT THE BOT FLAG**, and the two must never be
---conflated -- an older plan proposed exactly that, and the register keeps the
---correction because the two readings are opposites: hot seat means ONE human
---moving between both seats, which is the configuration a bot game least
---resembles.
---
---What this exists for: `Bridge.switch_seat_for_player` relocates the single
---human to whichever seat a decision is routed to, and `State._on_pending_decision`
---calls it for EVERY decision carrying a `player_key`. That is right while both
---seats are human. The moment one seat is a bot it drags the human's camera into
---the bot's seat on the bot's own prompts -- and seating you AS that player
---**shows you that player's hand**, so it leaks the bot's hand as a side effect
---of a camera move. The guard lives in `switch_seat_for_player` rather than at
---the three call sites, so a future caller inherits it.
---
---Deliberately a per-seat ROSTER rather than a single "bot mode" boolean: bot vs
---bot and human vs bot are both wanted, and the difference is which seats are in
---the table. Cleared by `State.init` on load (a fresh VM has no session),
---PRESERVED by `Setup.reset_for_new_game` (S49 CA-5: a bot marks the roster
---once per session and it must survive game 2's reset, or RP-9 returns) and
---absent from `State.serialize`, because who is driving a seat is a property of
---the session, not of the saved game.
---@param player_key string|nil
---@return boolean
function State.is_bot(player_key)
    if not player_key then
        return false
    end
    return State.bot_players[player_key] == true
end

---S152 (stage 2 S-B, owner decision 1): is this seat REMOTE -- a bot seat
---whose CHOICES a chat agent makes? A remote seat stays on the bot roster, so
---every PHYSICAL gate (`State.is_bot`: dice rolled for it, standees and cards
---carried, drops, the seat-click and camera guards) treats it as the bot's;
---only the reads that make a silent CHOICE ask `State.bot_picks` instead and
---raise the human seat's prompt, which the bot loop hands to the agent
---(Bot.remote_sink). Nothing answers a remote seat's prompt automatically.
---@param player_key string|nil
---@return boolean
function State.is_remote(player_key)
    if not player_key or type(State.remote_players) ~= "table" then
        return false
    end
    -- S152 fix round (A): only a bot seat can be remote. A flag left behind by
    -- a seat handed back to a human reads false, never the contradictory cell.
    return State.remote_players[player_key] == true and State.is_bot(player_key)
end

---Owner's rule (2026-12-27): a bot or the agent never reveals the board for a human. The seat that owns the
---setup_ready decision (Start the Game): Red, unless Red is a bot seat (the agent's included) and Blue is not, when
---it is Blue. So in a game with a human seat the decision is a human's and the bot loop (Bot.owns reads
---`player_key`) leaves it alone; only a game with no human seat (bot against bot, the soak) has a bot press Start.
---Every setup_ready raise (setup.lua, main.lua's reload) asks this. A driver's State.resolve_decision still answers.
---@return string player_key "player1" | "player2"
function State.setup_ready_owner()
    if State.is_bot("player1") and not State.is_bot("player2") then
        return "player2"
    end
    return "player1"
end

---S160 (round 13, delegated ruling 26): does `player_key` OWN `unit` -- the
---"you own" of a card text? July 2026 FAQ ENTRAP THE MIND: "Does the enemy
---become an ally I own while I control it? A: No, just an ally." The engine
---models control as `owner` = the controller plus `_entrapped_true_owner` =
---the real owner, so `unit.owner == pk` alone reads a controlled enemy as
---owned by its controller. A table or a unit id; false for nil.
---@param unit table|string|nil
---@param player_key string|nil
---@return boolean
function State.owns(unit, player_key)
    if type(unit) == "string" then
        unit = State.units and State.units[unit]
    end
    if type(unit) ~= "table" or player_key == nil or unit.owner ~= player_key then
        return false
    end
    return unit._entrapped_true_owner == nil or unit._entrapped_true_owner == player_key
end

---S259 (owner, 2026-12-17): is `a` a unit of the REAL owner of `b` while Entrap
---the Mind controls `b` (`b.owner` the controller, `b._entrapped_true_owner`
---the real owner)? Such a unit makes no reaction attack on `b`: no engagement
---free hit (S257, Engagement.get_retaliators), no Overwatch shot, no
---Counterattack or Riposte (effects/templates.lua). False when `b` is not
---controlled away from its owner. Tables or unit ids; false for nil.
---@param a table|string|nil
---@param b table|string|nil
---@return boolean
function State.is_real_owner_unit_of_controlled(a, b)
    if type(a) == "string" then
        a = State.units and State.units[a]
    end
    if type(b) == "string" then
        b = State.units and State.units[b]
    end
    if type(a) ~= "table" or type(b) ~= "table" then
        return false
    end
    local true_owner = b._entrapped_true_owner
    if true_owner == nil or true_owner == b.owner then
        return false
    end
    return a.owner == true_owner
end

---S152: does the BOT choose for this seat, silently where the engine lets a
---bot (a bot seat that is not remote)? Every CHOICE read of the audit
---(docs/progress/phase_4b.md) reads this; physical reads keep State.is_bot.
---@param player_key string|nil
---@return boolean
function State.bot_picks(player_key)
    return State.is_bot(player_key) and not State.is_remote(player_key)
end

---S92 (ruling M5-ctl-10): is the bot LOOP driving the bot seats right now?
---Written only through State.set_bot_driving (Bot.start / Bot.stop), so the
---engine never reads `Bot.*`. A session property like the roster: never
---serialized, and NOT reset by State.init (the loop outlives a game boundary).
State._bot_driving = false

---Bot.start / Bot.stop: the loop is (not) driving the bot seats.
---@param on boolean
function State.set_bot_driving(on)
    State._bot_driving = (on == true)
end

---S92 (M5-ctl-3 / -10): will a prompt raised at this BOT seat be answered?
---True only for a roster-marked bot seat while the bot loop drives it.
---S152: never for a REMOTE seat -- the bot's own hooks (essence target,
---enforce discard, trigger order, `Spells.bot_may_ask`) gate on this, and
---none of them may choose for the agent.
---@param player_key string|nil
---@return boolean
function State.bot_answers(player_key)
    return State.bot_picks(player_key) and State._bot_driving == true
end

---S92 (M5-ctl-10): a roster-marked bot seat that NOTHING answers (the loop is
---not running). Every lifted "may" gate gives such a seat the old behaviour --
---the automatic decline / skip -- so an undriven bot never stalls the game.
---S152: never a REMOTE seat (owner decision 3: nothing answers for the agent,
---not even a decline; the prompt waits).
---@param player_key string|nil
---@return boolean
function State.bot_undriven(player_key)
    return State.bot_picks(player_key) and State._bot_driving ~= true
end

---S216 (leftover L3): can `owner` take a card into its banish pile (a seat with a player record)? A caller that
---takes the card out of a pile before State.banish_cards asks this first, so an unknown owner loses no card.
---@param owner any
---@return boolean
function State.can_banish_to(owner)
    return type(owner) == "string" and type(State.players) == "table" and type(State.players[owner]) == "table"
end

---S215 fix round (Mad Jonru stages 3-5, review B1): THE ONE WRITER that adds cards to a banish pile. It puts each
---card on `owner`'s banish pile and reports the banish through the seam (Spells.note_banished: Echoing, Salvage the
---Flesh, the game log, the harness counters), one event for all the cards. Every engine banish goes through here;
---spec/s213_jonru_banish_seam_spec.lua BS11 fails on any other write to a banish pile (docs/dev/adding_cards.md,
---"Banishing a card"). `opts.report = false` adds the cards without a report, for the two sites BS11 names: the
---bid (a cost, never in the action phase; it fires its own `on_card_banished`) and Choice of Brutality (reported
---only once the physical take confirms the banish). The physical move stays the caller's (after this call: the
---Bridge stacks the card by `#banish`).
---@param by string|nil the seat whose effect banished
---@param owner string the seat whose banish pile takes the cards
---@param cards string|string[]
---@param opts table|nil `{ from, source, defeated, settle, unit_id, report }` (see Spells.note_banished)
---@return table|false|nil ev the seam's event (nil: nothing banished, or no report; false: `owner` is no seat, so
---  nothing was written -- S216, a caller that took the card out first must put it back, or ask
---  State.can_banish_to before taking it)
function State.banish_cards(by, owner, cards, opts)
    opts = type(opts) == "table" and opts or {}
    if not State.can_banish_to(owner) then
        return false
    end
    local pdata = State.players[owner]
    local list = {}
    if type(cards) == "string" then
        list[1] = cards
    elseif type(cards) == "table" then
        for _, c in ipairs(cards) do
            if type(c) == "string" then
                list[#list + 1] = c
            end
        end
    end
    if #list == 0 then
        return nil
    end
    if type(pdata.banish) ~= "table" then
        pdata.banish = {}
    end
    for _, c in ipairs(list) do
        table.insert(pdata.banish, c)
    end
    if opts.report == false or not (Spells and Spells.note_banished) then
        return nil
    end
    return Spells.note_banished(by, list, {
        owner = owner,
        from = opts.from,
        source = opts.source,
        defeated = opts.defeated,
        settle = opts.settle,
        unit_id = opts.unit_id,
    })
end

---Does this seat want to be asked about reactive swifts? (S32 Stage C.)
---
---🔴 `~= false`, NOT `== true`, AND THAT IS THE WHOLE POINT OF THE ACCESSOR.
---The field rides on `State.players[pk]`, which `State.serialize` deep-copies
---wholesale -- so it needs no serializer work, and equally it is simply ABSENT
---from every save written before S32. Testing for truth would read those as OFF
---and silence a returning player's reactions with no way for them to know why.
---Every reader goes through here so the convention lives in exactly one place.
---
---An unknown seat reads as ON for the same reason: the failure mode of a wrong
---ON is one extra prompt, and of a wrong OFF is a card that silently never
---works again.
---@param player_key string|nil
---@return boolean
function State.swift_prompts_on(player_key)
    -- S152: a remote seat is always asked (the agent's standing orders
    -- decline); the toggle is a human preference at the table.
    if State.is_remote(player_key) then
        return true
    end
    local player = player_key and State.players and State.players[player_key]
    if not player then
        return true
    end
    return player.swift_prompts ~= false
end

-- =========================================================
-- Decision system (interactive passives)
-- =========================================================

-- Test hook: set to a function(decision_data) -> choice to auto-resolve decisions.
State._decision_auto_resolver = nil

-- UI hook: called with decision_data when a pending decision is set (and not auto-resolved).
State._on_pending_decision = nil

-- Shared decision queue (Task B1). Given a module-load default here (not
-- just inside State.init()) so State.resolve_decision's unconditional
-- `#State._decision_queue` dereference can never see a nil field, even if
-- something calls into the decision system before State.init() has run.
-- State.init() still resets this on every game reset -- see below.
State._decision_queue = {}

-- Re-entrancy latch for State._drain_decision_queue. Mirrors the "applied" /
-- "finalized" one-shot guards in lua/combat.lua (_apply_after_continuations,
-- process_defeat's _finalize_defeat): resolving a decision (or a revalidate
-- callback with side effects) can re-enter the drain from inside itself, and
-- without this latch that re-entrant call would pop/promote a second queue
-- entry before the outer call has finished dealing with the first.
--
-- A State field (not a module-local) so it is resettable: State.init() and
-- TestRunner.clear_decision_residue() both clear it. That matters because
-- the latch can, in principle, still be left true by anything that escapes
-- _drain_decision_queue without going through its normal release points --
-- see the doc block on _drain_decision_queue for how that exposure is
-- minimized, not eliminated.
State._draining_decision_queue = false

-- Marks whether a top-level drain pass (including any passes nested
-- synchronously inside it -- see _drain_decision_queue) is currently in
-- flight. nil when idle. Re-audit Item 6: used to be the promoted-entries
-- table itself (`{}` while a pass is active); now just a plain true/nil
-- flag -- which entries were promoted THIS pass is tracked on the entries
-- themselves instead (entry._drain_pass_id, compared against
-- State._drain_pass_id below), so nothing accumulates here and a pass that
-- never reaches its own cleanup can only ever leave this flag stuck, not a
-- permanently growing reference. Reset in State.init() and
-- TestRunner.clear_decision_residue() for the same reason the latch is.
State._decision_drain_promoted = nil

-- Monotonic counter identifying the current (or most recently completed)
-- drain pass. Re-audit Item 6: bumped once by the OWNING pass (see
-- _drain_decision_queue's `owns_pass` branch) and stamped onto each entry
-- promoted during that pass (entry._drain_pass_id); an entry whose stamp
-- matches this value has already been promoted THIS pass. Never reset
-- except by State.init() / TestRunner.clear_decision_residue() (same
-- points that reset the latch and the flag above) -- it does not need to
-- reset more often than that: it only needs to keep moving forward, and a
-- stale stamp from a past pass can never coincide with a live one.
State._drain_pass_id = 0

-- =========================================================
-- Bounded inline auto-resolution (2026-08-10)
-- =========================================================

---Hard ceiling on how deep State._decision_auto_resolver may resolve
---decisions INLINE, one nested inside another, before this file stops
---resolving and gives up.
---
---WHY A CEILING AT ALL. The auto-resolver branches below (here and in
---State.enqueue_decision) call the decision's callback SYNCHRONOUSLY, on the
---caller's own stack. A callback that rejects the answer and re-raises its
---own prompt therefore recurses without bound: raise -> resolve -> reject ->
---raise. phases.lua's MAX_UNRECOGNISED_REPROMPTS bounds one callsite of one
---callback -- the UNRECOGNISED branch -- and every RECOGNISED-but-rejected
---answer that re-prompts sits outside it: phases.lua's `undo` branch
---(re-prompts unconditionally), a rejected `end`, the Frenzied gate, both
---Single Minded gates. Measured on the shipped tree by feeding a resolver the
---recognised verb "undo": 193 answers, 193 chat lines to every seat, and the
---resulting "C stack overflow" swallowed into
---State._last_decision_drain_error. Not theoretical -- lua/test_harness.lua
---installs a resolver at ~20 sites, so any in-TTS scenario whose answer the
---engine rejects hits this.
---
---WHY 24 -- measured, not chosen by taste. Instrumenting BOTH auto-resolver
---branches with a depth counter and running the whole busted suite (3795
---tests) puts the deepest LEGITIMATE inline nesting at **6**: the setup chain
---setup_bid -> setup_bid_choice -> deployment_zone_choice, with
---action_select_unit chains reaching 5. A reaction inside a reaction inside a
---defeat drain is normal here, and the in-TTS harness drives longer real
---sequences than any spec, so the cap must clear that ceiling by a wide
---margin rather than hug it: 24 is 4x the measured maximum, well past the
---worst plausible live chain (a defeat cascade three units deep, each level
---raising Persist / Protection / Distract, is low teens), and still an order
---of magnitude under the ~193 that actually overflowed. Tightening this is a
---behavior change -- the "legitimate 20-deep nested chain" spec in
---spec/state_spec.lua is the guard-rail that fails if it goes too low.
---Since S52 (CA-26), each retaliator nests TWO inline levels under the
---auto-resolver without Combat._die_override (retaliation_offer, then
---die_roll), so an N-retaliator move chain runs about 2N+4 deep.
local MAX_AUTO_RESOLVE_DEPTH = 24

---The resolver function that owns the inline stack currently in flight; nil
---whenever the depth is zero (set and cleared together with it).
---
---A module-local rather than a State field ON PURPOSE, unlike the drain latch
---next door: its only job is an identity comparison, and it is what makes the
---depth counter SELF-HEALING, so nothing external ever needs to reset it.
---Only a CLR NullReferenceException can skip the decrement below (it bypasses
---pcall entirely -- the same caveat that forced the latch to be released
---early, see _drain_decision_queue), but the cost of a stranded counter here
---is worse than a stranded latch: inline auto-resolution would be dead for
---the rest of the session, i.e. every later in-TTS scenario would give up
---immediately. Each of test_harness.lua's ~20 sites installs a FRESH closure,
---so "the counter is non-zero but the resolver is not the one that ran it up"
---means the old stack is gone, and the next scenario heals it -- without
---TestRunner.clear_decision_residue needing to know this counter exists.
---Verified safe against the measurement above: across 3795 tests the resolver
---identity never changed while the depth was greater than zero, so this can
---never reset a live stack.
local _auto_resolve_owner = nil

---One-shot latch for the give-up beacon, so a runaway produces ONE line
---rather than one per level. Cleared whenever the depth returns to zero, so
---the next top-level pass can beacon again; a linear runaway trips it exactly
---once, and a fan-out shape (a callback raising several decisions at the cap)
---still only prints once per top-level pass.
local _auto_resolve_beaconed = false

---Current inline auto-resolution depth. A State field, like the drain latch,
---so State.init() can reset it (see _auto_resolve_owner for why it also heals
---itself). Never serialized -- see State.note_decision_gave_up.
State._auto_resolve_depth = 0

---Give-up signal (2026-08-10). Non-nil means some decision flow reached a
---terminal state that engine contract G1 otherwise forbids: nothing is queued
---and the decision's callback will never run. The bail-out below is one such
---site; phases.lua's _unrecognised_answer give-up is the other, and should route
---through State.note_decision_gave_up too.
---
---⚠️ S33 WIDENED THIS BY ONE REASON AND NARROWED THE WORDING TO MATCH. The
---clause used to read "no prompt is up (State.pending_decision == nil)", which
---the new `"clobbered"` reason cannot satisfy by construction: a clobber happens
---precisely because ANOTHER decision has taken the slot, so something IS on
---screen -- just not this one. What the three fields have always actually meant,
---and still mean, is "THIS decision is over and its callback will never run".
---
---The `"clobbered"` reason is deliberately narrow for the same reason the
---wording had to change: it fires ONLY for an entry that set
---`refuse_on_clobber` and carried no `on_refused` to call, i.e. one that asked
---to be told and could not be. Ordinary displacement -- including the ~61 plain
---raisers, several of which clobber on purpose -- stays silent, because a
---poller reading a fault on a healthy turn is worse than no signal at all.
---
---This exists because a printToAll beacon is not a programmatic signal. The
---Stage 3 bot is by far the most likely thing to trigger a give-up (it
---composes its own answers, so it can send a recognised-but-rejected verb
---forever), and chat is the one channel it cannot read. `_decision_gave_up`
---names the decision type, `_decision_gave_up_reason` says which give-up it
---was, and `_decision_gave_up_count` is monotonic so a poller can spot a NEW
---give-up without having to clear the flag (readers may clear it; nothing in
---the engine does).
---
---SERIALIZATION-SAFE by construction: all three are plain scalars (string /
---string / number), and they are deliberately absent from State.serialize's
---whitelist -- exactly like State._last_decision_drain_error, they describe
---the ENGINE's health, not the game position, so they must not ride into a
---save or be rewound by an undo/snapshot restore.
State._decision_gave_up = nil
State._decision_gave_up_reason = nil
State._decision_gave_up_count = 0

---S81 F-2: how many times State.resolve_decision has resolved a decision, a
---monotonic engine-health counter like `_decision_gave_up_count` (and, like it,
---never serialized). The Stage 3 bot's watchdog reads it to tell "the engine
---refused my answer and asked again" (no OTHER decision was answered between my
---answer and the new prompt) from "a different prompt of the same type" (two
---swift windows of one attack, three retaliators) -- without it the two look
---identical, and the bot gave the second prompt a worse answer and froze on the
---third.
State._decision_resolve_count = 0

---S92 (RP-10): THE ATTENTION SIGNAL -- "the table and State disagree, and the
---engine could not fix it". Modelled on the give-up signal below: every chat
---line that tells a human to repair the table ("move it by hand") also raises
---this, so a bot and the HUD can see what was until now a bare printToAll.
---
---  * `_attention_count` -- monotonic, so a poller spots a NEW attention without
---    clearing anything (readers may; nothing in the engine does);
---  * `_attention_last` -- the latest info table:
---    `{ source, card, seat, class, believed, count }`, where `class` is one of
---    `State.ATTENTION_CLASSES` ("retry_failed": a physical move retried and
---    still missed; "desync": State and the table disagree and nothing retries;
---    "gave_up": a decision flow gave up, see note_decision_gave_up) and
---    `believed` is one short sentence of what State believes;
---  * `_attention_log` -- the last `State.ATTENTION_LOG_MAX` infos, oldest first;
---  * `_attention_hint` -- `{ text, count }` while the HUD hint line is showing
---    it (UI_Engine.show_attention), nil otherwise.
---
---ENGINE HEALTH, NOT GAME POSITION: all four are absent from State.serialize's
---whitelist (which is also the undo snapshot), exactly like the give-up fields,
---and State.init resets them. `State.on_attention` is the push hook (a
---function(info), nil-safe, pcall'd); it is a SESSION property like
---`State.bot_players`, so State.init deliberately leaves it installed.
State.ATTENTION_CLASSES = { retry_failed = true, desync = true, gave_up = true }
State.ATTENTION_LOG_MAX = 10
State._attention_count = 0
State._attention_last = nil
State._attention_log = {}
State._attention_hint = nil
State.on_attention = nil

---Raise the attention signal. Writes the fields above, then (outside the
---re-entrancy latch) calls `State.on_attention` and `UI_Engine.show_attention`.
---The caller keeps printing its own chat line: chat stays the human record.
---
---MUST NOT THROW: the callers sit on physical-mirror tails, decision callbacks
---and give-up paths that G1 forbids to throw. Re-entrancy is bounded the way
---note_decision_gave_up bounds it: a nested call still WRITES the fields (the
---count must not lie), only the hook and the HUD are suppressed.
---@param info table|nil { source, card, seat, class, believed, hud }
---  `hud = false` keeps the HUD hint line out of it (a give-up whose decision
---  was displaced by a LIVE prompt must not cover that prompt's hint)
---@return integer count the new `_attention_count`
function State.note_attention(info)
    info = type(info) == "table" and info or {}
    local function str(v)
        if v == nil then
            return nil
        end
        return tostring(v)
    end
    local class = str(info.class)
    if not (class and State.ATTENTION_CLASSES[class]) then
        class = "desync"
    end
    State._attention_count = (State._attention_count or 0) + 1
    local rec = {
        source = str(info.source) or "engine",
        card = str(info.card),
        seat = str(info.seat),
        class = class,
        believed = str(info.believed),
        count = State._attention_count,
    }
    State._attention_last = rec
    if type(State._attention_log) ~= "table" then
        State._attention_log = {}
    end
    table.insert(State._attention_log, rec)
    while #State._attention_log > (State.ATTENTION_LOG_MAX or 10) do
        table.remove(State._attention_log, 1)
    end
    if State._noting_attention then
        return rec.count
    end
    State._noting_attention = true
    if type(State.on_attention) == "function" then
        pcall(State.on_attention, rec)
    end
    if info.hud ~= false and UI_Engine and UI_Engine.show_attention then
        pcall(UI_Engine.show_attention, rec)
    end
    State._noting_attention = false
    return rec.count
end

---Record that a decision flow has GIVEN UP: nothing is on screen, nothing is
---queued, and the callback will never run. Sets the three fields above and
---fires `on_decision_gave_up` for push consumers.
---
---MUST NOT THROW: every caller is on a NEVER-THROWS path (see
---set_pending_decision / resolve_decision), and Events.fire runs its handlers
---BARE (lua/events.lua) -- so one bad listener would otherwise propagate out
---through the very functions G1 forbids to throw. Events is feature-detected
---because state.lua is concatenated ahead of events.lua and a spec may load
---this module alone.
---@param decision_type any The decision type that will never resolve
---@param reason string A short machine-readable tag, e.g. "auto_resolve_depth"
function State.note_decision_gave_up(decision_type, reason)
    State._decision_gave_up = tostring(decision_type)
    State._decision_gave_up_reason = tostring(reason)
    State._decision_gave_up_count = (State._decision_gave_up_count or 0) + 1

    -- S92 (RP-10): every give-up is also an attention ("gave_up"): no prompt is
    -- up and the flow wants a human. Raised for every reason, including the
    -- two re-raise lines (phases.lua _give_up_terminal, the recursion cap
    -- below), which is why it lives here and not at their call sites.
    -- S92 fix round: the sentence is PER REASON and does not repeat the type
    -- (that is `card`). "clobbered" is the one give-up with a prompt still up
    -- (another decision took the slot), so it says so and stays off the HUD.
    local why = State._decision_gave_up_reason
    local GAVE_UP_TEXT = {
        clobbered = "another prompt took its place; its answer will never run",
        auto_resolve_depth = "an answer kept being rejected; no prompt is up",
        unrecognised_answer_streak = "unrecognised answers; no prompt is up",
        callback_threw = "its answer threw; no prompt is up",
    }
    State.note_attention({
        source = "decision",
        card = State._decision_gave_up,
        class = "gave_up",
        believed = GAVE_UP_TEXT[why] or ("gave up (" .. why .. "); no prompt is up"),
        hud = why ~= "clobbered",
    })

    -- 🔴 RE-ENTRANCY BOUND (S33 mutation round). The event below reaches
    -- arbitrary effect code, and a handler that raises its own decision
    -- re-enters `State.set_pending_decision`, which can displace another
    -- opted-in entry and call straight back into here.
    --
    -- MEASURED on the tree that shipped without this latch: a handler raising an
    -- alarming decision each time re-entered **190 times** before the probe's
    -- own counter cut it off. Nothing threw and nothing printed -- the `pcall`
    -- below returns ok, so the engine simply spins.
    --
    -- ⚠️ THE COMMENT AT THE CALL SITE USED TO CLAIM THIS WAS ALREADY CLOSED --
    -- "with the alarm effectively never firing on the ordinary path, that loop
    -- has no fuel." Half true and the wrong half: narrowing the alarm to
    -- opted-in entries removed the fuel from the ORDINARY path, and the path
    -- that remains is precisely the one the alarm exists for. A bound has to
    -- live here, because the handler is not ours.
    --
    -- THE FIELDS ARE STILL WRITTEN on a re-entrant call -- only the EVENT is
    -- suppressed. Losing the count would make the one channel a poller can read
    -- lie about how many flows were abandoned, which is the opposite of this
    -- field's purpose.
    if State._noting_gave_up then
        return
    end
    State._noting_gave_up = true
    if Events and Events.fire then
        pcall(Events.fire, "on_decision_gave_up", {
            type = State._decision_gave_up,
            reason = State._decision_gave_up_reason,
            count = State._decision_gave_up_count,
        })
    end
    State._noting_gave_up = false
end

---Claim one level of inline auto-resolution depth.
---
---Returns false when the cap has been reached, meaning: do NOT call the
---resolver, do NOT call the callback, just return. The caller has not yet
---assigned State.pending_decision at that point, so the give-up leaves the
---nil-slot/empty-queue shape described on State._decision_gave_up. That IS
---the trade-off -- a bounded, legible stop beats an unbounded recursion whose
---only evidence is a swallowed C stack overflow -- and it is why the signal
---above exists.
---
---Deliberately does NOT fire decision_data.on_refused. on_refused's job is to
---call the raiser's done(), which for every defer-pattern raiser can re-enter
---this same path -- at the cap, so it would immediately give up again, and
---the runaway this function exists to stop would simply resume through the
---refusal channel instead.
---@param decision_type any Used only for the beacon / the give-up signal
---@return boolean claimed false = capped, bail out
local function _auto_resolve_enter(decision_type)
    local depth = State._auto_resolve_depth or 0
    if depth > 0 and _auto_resolve_owner ~= State._decision_auto_resolver then
        -- The stack this counter is describing belonged to a resolver that is
        -- no longer installed, so it cannot still be running: heal (see
        -- _auto_resolve_owner).
        depth = 0
    end
    if depth <= 0 then
        depth = 0
        _auto_resolve_owner = State._decision_auto_resolver
        _auto_resolve_beaconed = false
    end
    if depth >= MAX_AUTO_RESOLVE_DEPTH then
        if not _auto_resolve_beaconed then
            _auto_resolve_beaconed = true
            if printToAll then
                printToAll(
                    "[decision] auto-resolve recursion cap hit at depth "
                        .. tostring(MAX_AUTO_RESOLVE_DEPTH)
                        .. " on "
                        .. tostring(decision_type)
                        .. " -- an answer is being rejected and the same prompt re-raised, without converging."
                        .. " Stopped resolving inline: no prompt is up and nothing is queued."
                        .. " State._decision_gave_up names the type; fix whatever is answering, then raise it"
                        .. " again by hand.",
                    { r = 1, g = 0.3, b = 0.3 }
                )
            end
            State._last_decision_drain_error = "auto-resolve recursion cap ("
                .. tostring(MAX_AUTO_RESOLVE_DEPTH)
                .. ") hit on "
                .. tostring(decision_type)
            State.note_decision_gave_up(decision_type, "auto_resolve_depth")
        end
        return false
    end
    State._auto_resolve_depth = depth + 1
    return true
end

---Release one level of inline auto-resolution depth. Always paired with a
---_auto_resolve_enter that returned true, and placed so that no plain Lua
---throw can skip it (the resolver/callback run inside their own pcall).
local function _auto_resolve_exit()
    local depth = (State._auto_resolve_depth or 1) - 1
    if depth <= 0 then
        depth = 0
        _auto_resolve_owner = nil
        _auto_resolve_beaconed = false
    end
    State._auto_resolve_depth = depth
end

---S48 (G11): the raise-side gate shared by `set_pending_decision` and
---`enqueue_decision`. Refuses silently -- no `on_refused`, no slot write, no
---auto-resolver call -- once `State.game_result` is set, and prints ONE amber
---beacon per game the first time it fires (latched on
---`State._game_over_refusal_beaconed`, cleared by `State.init` and by
---`TestRunner.clear_decision_residue`).
---
---No production raise happens after a result today: both `declare_winner`
---call sites in `Endgame.process_end_phase` / `_claiming_round` precede their
---prompts, and the PLAY AGAIN trio raises nothing. The gate is the contract,
---not a patch for a known caller -- a bot that answers decisions directly is
---the caller that would otherwise loop.
---@param decision_type any
---@return boolean refused
local function _refuse_if_game_over(decision_type)
    if not State.game_result then
        return false
    end
    if not State._game_over_refusal_beaconed then
        State._game_over_refusal_beaconed = true
        if printToAll then
            printToAll(
                "[State] decision " .. tostring(decision_type) .. " refused: game over",
                { r = 1, g = 0.8, b = 0.4 }
            )
        end
    end
    return true
end

---Set a pending decision (prompt for player input).
---If _decision_auto_resolver is set, immediately resolves synchronously.
---
---Task B1 rescue rule: this function keeps its pre-existing CLOBBER
---semantics for plain decision_data (the displaced decision is simply
---dropped) -- that is deliberate at ~61 existing raise sites (e.g.
---phases.lua's Everkeep yield, _resume_after_move's documented
---clobber-as-desired). One behavior change: if the decision being
---displaced was itself promoted from State._decision_queue (its `_queued`
---flag is true) AND it opted in via `displaced.rescue_on_clobber = true`,
---it is re-validated (its `revalidate`, if any, runs again -- a reaction
---that went stale while it was on-screen must not resurface) and, if still
---valid, pushed back onto the HEAD of the queue instead of being dropped,
---so it resumes once the displacer resolves (see State.resolve_decision).
---Fix round 1 (2026-08-04 Phase C Task 5 review, finding 1): a second
---behavior change, for the case above's opposite outcome. A `_queued` entry
---that is dropped rather than rescued (never opted in, or opted in and went
---stale) now still gets its `displaced.on_refused` called, one-shot guarded
---exactly like every other refusal site in this file -- previously this was
---the one drop path that skipped on_refused entirely, which stranded a
---promoted-then-displaced G2-shaped raiser (State.enqueue_decision;
---Relentless Surge, legacies.lua:142, is the concrete case) with no chance
---to chain back when a second, unrelated raiser on the same event (Soul
---Tethering, legacies.lua:1875) clobbered it with a bare
---State.set_pending_decision call before it ever resolved.
---Fix round 2 (2026-08-04 Phase C Task 5 review, finding 1): displaced.
---on_refused is fired AFTER State._on_pending_decision has rendered
---decision_data, not before. Firing it first (fix round 1's shape) let a
---reentrant on_refused (e.g. Relentless Surge's finish() -> Phases.
---_prompt_action() -> another promotion) silently take the slot before
---decision_data was ever rendered; this function's own hook call then ran
---anyway with the now-stale `decision_data` closure, painting its UI over
---whatever the reentrant call had just correctly rendered while State.
---pending_decision was left pointing at the reentrant decision -- the
---on-screen prompt and the slotted decision disagreed. See the doc comment
---directly above the (now deferred) on_refused call site for the full
---trace.
---rescue_on_clobber is OPT-IN (Item 4): the default for a `_queued` entry
---that does NOT set it is still the pre-existing drop. A rescued entry has
---NO ordering barrier -- it can resurface at an arbitrary later
---resolve_decision, possibly mid-way through an unrelated decision or the
---opposing player's activation, because the shared queue has no equivalent
---of e.g. Phases._resume_after_move's resumes_flow barrier. Nothing here
---queues anything new -- only State.enqueue_decision does that -- so this
---cannot start rescuing entries that were never in the queue.
---
---NEVER THROWS (2026-08-03 re-audit Item 2): this is the raise path for
---State.enqueue_decision's queue promotion (_drain_decision_queue calls it
---already pcall'd, see Item 1 below) AND for ~61 direct call sites, several
---of which are continuations running INSIDE combat.lua's three advance-on-
---failure drains (each pcalls its own continuation and moves on regardless
----- e.g. Persist raises here from effects/templates.lua:~856, Protection /
---damage_absorb from ~921). A plain Lua error escaping State._on_pending_
---decision (UI_Decision.show indexing a missing context field,
---Bridge.switch_seat_for_player) used to propagate out of this function,
---out of the continuation, and across the drain's pcall -- which advances
---to the NEXT continuation immediately. The still-pending decision (its
---assignment above already ran) then gets answered normally later, and its
---callback fires done() a SECOND time: the exact double-application shape
---that made process_defeat's one-shot guards necessary (S19). Any hook
---failure is now caught here, beaconed, recorded on
---State._last_decision_drain_error, and the decision cleared (not left
---stuck unrendered -- same reasoning as Item 1) instead of re-thrown. A CLR
---NullReferenceException from stale TTS userdata still bypasses pcall
---entirely (phase_2h.md:693) -- that remains unavoidable and out of scope.
---
---Contract for raisers whose decision mutates state BEFORE prompting
---(2026-08-03 re-audit Item 7): if State._on_pending_decision reports this
---decision as unrenderable (no matching UI_Decision.show branch --
---main.lua's hook treats a `false` return as a refusal) the slot is cleared
---for you, but decision_data.callback is simply dropped. A raiser that did
---something irreversible first (e.g. last_wail restoring 1 HP and calling
---Actions.begin_sub_activation, effects/legacies.lua:1620-1625) needs a
---chance to undo it. Set `decision_data.on_refused = function(d) ... end`
---. The slot is cleared BEFORE on_refused runs (2026-08-03 Item 1c), so a
---State.resolve_decision nested inside its own done() cascade cannot
---re-target this decision -- that ghost-resolve was a real double-done()
---path. Do not write an on_refused that expects to read or re-target
---State.pending_decision. Fire-and-forget raisers can ignore this entirely.
---
---S33 Stage A1 -- `decision_data.refuse_on_clobber`: OPT IN and this raise's
---`on_refused` also covers DISPLACEMENT, not just an unrenderable prompt. Until
---S33 the displacement chain-back was gated on `_queued`, a stamp only
---State.enqueue_decision writes, so a decision raised HERE and then clobbered by
---an unrelated raiser was dropped with nothing printed and nobody told -- which
---for a CPS raiser means its continuation never runs and the flow it interrupted
---stalls forever. Set it on any raise whose completion is the only thing that
---chains back into an owning flow; leave it off (the default, and what every one
---of the ~61 existing plain raisers keeps) wherever losing an unwired prompt is
---the preferred outcome, as it deliberately is for phases.lua's
---_resume_after_move and the Everkeep yield.
---@param decision_data table {type, unit_id, context, callback, refuse_on_clobber?}
---
---S48 (G11): refused silently once `State.game_result` is set -- see
---`_refuse_if_game_over` above.
function State.set_pending_decision(decision_data)
    -- 2026-08-03 second re-audit Item 4: refuse a non-table decision_data
    -- up front, the same way State.enqueue_decision already does. Before
    -- this guard, a primitive stored here as-is sat in the slot until
    -- ANYTHING tried to clear or resolve it (clear_pending_decision /
    -- resolve_decision both index it and threw), with no hook and nothing
    -- recorded -- and the junk permanently parked the queue behind it.
    if type(decision_data) ~= "table" then
        if printToAll then
            printToAll(
                "[decision] refused a non-table set_pending_decision call: " .. tostring(decision_data),
                { r = 1, g = 0.4, b = 0.4 }
            )
        end
        State._last_decision_drain_error = "set_pending_decision: non-table decision_data ("
            .. tostring(decision_data)
            .. ")"
        return
    end
    -- S48 (G11): the game has ended -- nothing is raised, nothing is resolved.
    -- Bare return: no caller reads a return value from this function.
    if _refuse_if_game_over(decision_data.type) then
        return
    end
    -- A raise starts a NEW life for this decision table. _resolved / _refused
    -- are per-life terminal flags, so clear them here rather than only where a
    -- life ends: every refusal branch clears the slot BEFORE setting _refused
    -- (Item 1c ordering), so a clear-site reset can never remove the flag it is
    -- about to set, and the flag would ride out on the table. Decision-table
    -- reuse is a supported path (see the clobber-DROP branch and the re-queue
    -- specs), and a stale flag silently swallows the next life's callback
    -- (_refused) or suppresses its on_refused (_resolved) -- reopening the very
    -- stall on_refused exists to prevent. Cleared before the hook fires, so the
    -- inline-resolve-then-throw guard still sees a _resolved set by THIS life.
    decision_data._resolved = nil
    decision_data._refused = nil
    if State._decision_auto_resolver then
        -- 2026-08-10: bound the INLINE recursion this branch opens up. See
        -- MAX_AUTO_RESOLVE_DEPTH -- a callback that rejects the answer and
        -- re-raises its own prompt otherwise recurses until MoonSharp's C
        -- stack gives out, 193 chat lines later.
        if not _auto_resolve_enter(decision_data.type) then
            return
        end
        -- 2026-08-03 second re-audit Item 5: wrap the resolver call, the
        -- _queued clear and the callback in one pcall, mirroring
        -- State.enqueue_decision's already-hardened auto-resolver branch
        -- (~line 443). Before this fix, a throwing auto-resolver or
        -- callback here propagated straight out of a function whose doc
        -- block asserts "NEVER THROWS", with nothing recorded. Reachable
        -- only while the _decision_auto_resolver test hook is set (i.e. in
        -- specs) -- see the doc block below for why hardening (rather than
        -- a documented exemption) was chosen.
        local ok, err = pcall(function()
            local choice = State._decision_auto_resolver(decision_data)
            -- Item 5 (first audit): this entry may already have been
            -- popped and marked _queued = true by _drain_decision_queue's
            -- promote step just before calling in here. This branch
            -- resolves it right now and returns WITHOUT going through
            -- State.resolve_decision (the branch that normally clears
            -- _queued) -- so the flag must be cleared here too, or a later
            -- reuse of this same table could be mistaken for a still-
            -- queued entry and spuriously rescued.
            decision_data._queued = nil
            decision_data.callback(choice)
        end)
        -- Outside the pcall, so no plain Lua throw from the resolver or the
        -- callback can strand the counter.
        _auto_resolve_exit()
        if not ok then
            if printToAll then
                printToAll("[decision] auto-resolver path failed: " .. tostring(err), { r = 1, g = 0.4, b = 0.4 })
            end
            State._last_decision_drain_error = err
        end
        return
    end
    local displaced = State.pending_decision
    State.pending_decision = decision_data
    -- Fix round 2 (2026-08-04 Phase C Task 5 review, finding 1): whether the
    -- DROP branch below owes displaced.on_refused a call, computed here but
    -- deliberately NOT fired until AFTER decision_data has had its own
    -- chance to render (see the comment below the hook call). Hoisted to
    -- function scope so it survives past the closing `end` of the
    -- `if displaced and displaced._queued` block.
    local should_refuse_displaced = false
    -- S33 Stage A1: whether this drop owes the ENGINE-HEALTH signal, computed
    -- alongside the refusal for the same reason and fired at the same place.
    local should_note_gave_up = false
    if displaced and displaced._queued then
        local rescued = false
        if displaced.rescue_on_clobber then
            local ok, still_valid = pcall(function()
                return (not displaced.revalidate) or displaced.revalidate(displaced)
            end)
            if ok and still_valid then
                table.insert(State._decision_queue, 1, displaced)
                rescued = true
            elseif not ok and printToAll then
                printToAll("[decision rescue revalidate failed] " .. tostring(still_valid), { r = 1, g = 0.4, b = 0.4 })
            end
        end
        if not rescued then
            -- Fix round 1 (2026-08-04 Phase C Task 5 review, finding 1):
            -- capture whether this drop owes an on_refused call BEFORE the
            -- flag-clearing below wipes _resolved / _refused -- those two
            -- are exactly the one-shot guard every other refusal site in
            -- this file (the hook-throw branch a few lines down,
            -- _drain_decision_queue's own promote-hook-failure branch, and
            -- main.lua's "no UI branch rendered this" branch) checks before
            -- firing on_refused. Until this fix, THIS was the one drop path
            -- that never even looked at on_refused: a `_queued` entry
            -- promoted via State.enqueue_decision (e.g. Relentless Surge,
            -- effects/legacies.lua) that gets displaced by an unrelated bare
            -- State.set_pending_decision call (at the time, Soul Tethering on
            -- the very same on_activation_start event; it has since been
            -- converted to State.enqueue_decision, and since S71 both run as
            -- on_activation_start drain thunks on the production arm)
            -- before it ever resolves was simply discarded -- its raiser's
            -- chain-back (done() / finish()) never ran, freezing whatever
            -- flow was waiting on it with no error printed. See the matching
            -- specs a few lines above and
            -- spec/effects/legacies_spec.lua's "Relentless Surge" describe
            -- block for the real-handler reproduction.
            should_refuse_displaced = displaced.on_refused and not displaced._resolved and not displaced._refused
            -- Dropped (either it never opted in, or it went stale on the
            -- way back in): clear _queued so this table can't be mistaken
            -- for still-queued if it gets reused later (Item 5).
            displaced._queued = nil
            -- 2026-08-03 third re-audit Item 3: also clear the same-pass
            -- promotion stamp, the THIRD clear site (clear_pending_decision
            -- and resolve_decision were already fixed; this DROP branch was
            -- not) -- this entry is leaving the slot for good via a
            -- perfectly ordinary path (a plain displacing set_pending_
            -- decision raised over a live queued entry that either never
            -- opted into rescue_on_clobber, or did and went stale). Without
            -- this, a later re-queue of the SAME table within a still-open
            -- pass (State._decision_drain_promoted / State._drain_pass_id
            -- not yet reset) is misread as "already promoted this pass" by
            -- the drain's guard and silently, permanently dropped. Do NOT
            -- add this to the `rescued` branch above -- the stamp surviving
            -- there is exactly what stops the 51x rescue-loop (see
            -- _drain_decision_queue's doc block and the regression pin in
            -- spec/state_spec.lua).
            displaced._drain_pass_id = nil
            -- 2026-08-04 sweep Item 3: same reuse reasoning as _queued /
            -- _drain_pass_id above -- this entry is leaving the slot for
            -- good, so a stale _resolved / _refused from THIS life must not
            -- survive to suppress a legitimate on_refused or callback on a
            -- later reuse of the same table (see clear_pending_decision's
            -- matching fix).
            displaced._resolved = nil
            displaced._refused = nil
            -- Fix round 2 (2026-08-04 Phase C Task 5 review, finding 1): the
            -- actual firing moved to AFTER the hook call below -- see the
            -- comment there for why. Only the flag-clearing above stays here.
            -- Same narrowing as the branch below: a queued entry dropped on a
            -- clobber is the DOCUMENTED default for anything that did not opt
            -- into `rescue_on_clobber`, not an engine fault.
            should_note_gave_up = displaced.refuse_on_clobber and not should_refuse_displaced
        end
    elseif displaced and displaced ~= decision_data then
        -- 🔴 S33 STAGE A1 -- THE CLOBBER PATH FOR AN ENTRY THAT WAS NEVER QUEUED.
        --
        -- The branch above is the only one that ever looked at `on_refused`, and
        -- it gates on `_queued` -- a stamp ONLY State.enqueue_decision writes. So
        -- a decision raised with a plain State.set_pending_decision and then
        -- DISPLACED by an unrelated raiser chained back to nobody, silently: its
        -- caller's continuation never ran, nothing printed. Every one of the
        -- eleven reaction windows inherits that exposure, because
        -- SpellsSwift.check_timing_window raises its swift_reaction exactly that
        -- way -- which is why closing it is one change to all eleven and belongs
        -- with the emitter work rather than in any single emitter.
        --
        -- 🔴 AN EXPLICIT OPT-IN, NOT A WIDENING OF THE GATE TO "anything carrying
        -- on_refused". That widening was the obvious shape and it is the wrong
        -- one: ~61 plain raisers already exist, and several clobber ON PURPOSE
        -- (phases.lua's _resume_after_move, the Everkeep yield), where losing an
        -- unwired reaction is the documented, preferred outcome. An opt-in
        -- changes none of them by construction -- the flag appears on exactly one
        -- raise in the whole engine today.
        --
        -- SYMMETRIC WITH `rescue_on_clobber`, deliberately: same trigger (this
        -- entry was live and something displaced it), same opt-in discipline,
        -- opposite answer. `rescue_on_clobber` says "put me back on the queue";
        -- `refuse_on_clobber` says "I will never be re-shown, so tell my raiser
        -- now". A queued entry can ask for either; a plain raise can only ask
        -- for the second, because there is no queue entry to restore.
        --
        -- `displaced ~= decision_data` guards the degenerate re-slot of the SAME
        -- table, which would otherwise refuse the decision this call just set.
        if displaced.refuse_on_clobber then
            should_refuse_displaced = displaced.on_refused and not displaced._resolved and not displaced._refused
            -- 🔴 S33 REVIEW FIX -- THE ALARM IS OPT-IN TOO, and narrowing it was
            -- the review's call rather than mine. The first cut set this for
            -- EVERY displacement, on the reasoning that a dropped decision is a
            -- dropped decision whether or not somebody meant it. Two lenses
            -- refuted that against the field's own contract: `_decision_gave_up`
            -- means "nothing is on screen, nothing is queued, the callback will
            -- never run", and after a clobber a prompt IS on screen -- so firing
            -- it on the ~61 ordinary raisers, several of which clobber
            -- deliberately, hands a polling bot (the one consumer that cannot
            -- read a chat line) a false fault on a perfectly healthy turn.
            --
            -- What is left is the single genuine anomaly: an entry that ASKED to
            -- be told on a clobber and cannot be, because it carries no
            -- `on_refused` to call. That raiser wanted a chain-back and will
            -- never get one, which is exactly what the field is for.
            --
            -- ⚠️ NARROWING IT DOES **NOT** CLOSE THE RE-ENTRANCY, and this comment
            -- claimed it did until the S33 mutation round measured otherwise:
            -- 190 re-entries on the shipped tree. Narrowing removed the fuel from
            -- the ORDINARY path only; the path that remains is the one the alarm
            -- exists for. The bound lives in `State.note_decision_gave_up`.
            should_note_gave_up = not should_refuse_displaced
        end
    end
    if State._on_pending_decision then
        local ok, err = pcall(State._on_pending_decision, decision_data)
        if not ok then
            if printToAll then
                printToAll("[pending-decision hook failed] " .. tostring(err), { r = 1, g = 0.4, b = 0.4 })
            end
            State._last_decision_drain_error = err
            -- 2026-08-03 third re-audit Item 1c: clear the slot (identity-
            -- guarded -- a hook that recovers by clearing pending_decision
            -- itself and promoting something else before throwing must not
            -- have ITS promotion clobbered here) BEFORE invoking on_refused,
            -- not after. Ordering matters: on_refused's whole job is to call
            -- a raiser's done(), which for every defer-pattern raiser here
            -- (Persist, Protection, Distract, Vexillum, Knockback, Pull)
            -- advances a continuation drain that may synchronously reach
            -- ANOTHER State.resolve_decision call before returning. With the
            -- old refuse-then-clear ordering, this decision was STILL
            -- State.pending_decision while on_refused ran -- so that nested
            -- resolve_decision would resolve THIS SAME unrenderable "ghost"
            -- decision a second time (finding decision_data still slotted,
            -- clearing it, and firing decision_data.callback) on top of
            -- on_refused's own done() -- the exact double-done() shape this
            -- whole mechanism exists to forbid. Clearing first means that
            -- nested resolve_decision finds nothing pending and no-ops.
            if State.pending_decision == decision_data then
                State.clear_pending_decision()
            end
            -- 2026-08-03 third re-audit Item 1b: on_refused and callback are
            -- meant to be mutually exclusive (a decision is either refused
            -- or resolved, never both) -- but a hook can resolve
            -- decision_data INLINE before throwing on its way back out
            -- (UI_Decision._show_die_roll's forced-override path calls
            -- Combat.await_player_roll's callback synchronously, which calls
            -- State.resolve_decision, from inside this very pcall). Without
            -- this one-shot guard on_refused would ALSO fire for a decision
            -- whose callback already ran -- done() twice. State.
            -- resolve_decision sets decision_data._resolved before invoking
            -- the callback; this branch (and the drain's mirror branch
            -- below, and main.lua's) sets decision_data._refused before
            -- invoking on_refused, so the two are mutually exclusive AND
            -- each fires at most once even under re-entry.
            if decision_data.on_refused and not decision_data._resolved and not decision_data._refused then
                decision_data._refused = true
                local ok_refuse, err_refuse = pcall(decision_data.on_refused, decision_data)
                if not ok_refuse and printToAll then
                    printToAll("[on_refused failed] " .. tostring(err_refuse), { r = 1, g = 0.4, b = 0.4 })
                end
            end
            -- 2026-08-03 second re-audit Item 2, THIRD re-audit Item 4:
            -- unconditional -- _drain_decision_queue() early-returns
            -- whenever pending_decision is non-nil, so calling it even when
            -- the identity guard above did NOT fire (a hook that recovered
            -- by promoting its own replacement) is always safe. Nesting this
            -- inside that guard (the pre-Item-4 shape) was itself a bug: a
            -- hook that cleared pending_decision ITSELF and then threw left
            -- the guard condition false, so the re-drain never ran and a
            -- queued entry behind it was stranded even though the slot was,
            -- in fact, empty.
            State._drain_decision_queue()
        end
    end
    -- Fix round 2 (2026-08-04 Phase C Task 5 review, finding 1): fire
    -- displaced's on_refused ONLY AFTER decision_data has been given its
    -- chance to render via the hook above -- not before, which is what the
    -- pre-fix-round-2 code did (the on_refused call used to sit inside the
    -- `if not rescued then` block above, i.e. BEFORE this point).
    --
    -- Root cause of the finding: on_refused is a raiser's chain-back, and
    -- for a G2-shaped raiser (Relentless Surge, legacies.lua:142) that chain-
    -- back is `finish()`, which can synchronously call Phases._prompt_action
    -- () -> another State.set_pending_decision / State.enqueue_decision
    -- promotion. That reentrant call sees State.pending_decision still
    -- holding decision_data (assigned above, before on_refused ever ran)
    -- and displaces IT too, painting its own decision correctly via ITS OWN
    -- hook call before returning. Firing on_refused before this function's
    -- own hook call meant that hook call still ran afterward with the STALE
    -- `decision_data` closure -- re-rendering (and re-seating) A on top of
    -- whatever the reentrant call had just correctly rendered for B, while
    -- State.pending_decision was left holding B. The player would see A on
    -- screen while every click actually resolved B, and A's callback/done()
    -- would never run (see spec/state_spec.lua's "Fix round 2" reproduction).
    --
    -- Rendering decision_data FIRST (the hook call above) and only THEN
    -- giving displaced.on_refused a chance to reenter fixes this
    -- structurally: whichever call is the LAST to touch State.pending_
    -- decision is also the last to invoke the hook, so the on-screen prompt
    -- and the slotted decision can never disagree. A reentrant on_refused
    -- that clobbers decision_data before it renders is not a new problem --
    -- decision_data is subject to the exact same plain-clobber semantics
    -- every other bare set_pending_decision call site already accepts (see
    -- this function's own top-level doc block); nothing here needs to widen
    -- the on_refused contract to cover decision_data as well.
    if should_refuse_displaced then
        displaced._refused = true
        local ok_refuse, err_refuse = pcall(displaced.on_refused, displaced)
        if not ok_refuse and printToAll then
            printToAll("[on_refused failed] " .. tostring(err_refuse), { r = 1, g = 0.4, b = 0.4 })
        end
    end
    -- 🔴 S33 STAGE A1 -- THE SIGNAL FIRES ONLY WHEN NOBODY IS TOLD, and that
    -- boundary is state.lua's own definition of the field rather than a
    -- preference: State.note_decision_gave_up means "nothing is on screen,
    -- nothing is queued, and the callback will never run". A displaced entry
    -- whose `on_refused` just ran HAS been told -- its raiser's flow continues
    -- -- and phases.lua declines to raise the flag in exactly that situation at
    -- both of its own give-up sites, for exactly this reason: a flow that
    -- continues must not hand a poller (Stage 3's bot, the one consumer that
    -- cannot read the chat line) a false engine-health alarm. Rescued entries
    -- are silent for the stronger reason that they are back on the queue.
    --
    -- What is left is the honest case, and until now it was INVISIBLE: an entry
    -- dropped from the slot with no chain-back of any kind. That set includes
    -- the DELIBERATE clobber sites, and it should -- they do genuinely abandon a
    -- decision, and this field records what happened rather than whether
    -- somebody meant it.
    --
    -- LAST, AFTER THE RENDER HOOK AND AFTER on_refused, for the fix-round-2
    -- reason directly above: `note_decision_gave_up` fires `on_decision_gave_up`
    -- through Events, a handler is arbitrary effect code, and a handler that
    -- raises its own decision would displace `decision_data` before it had
    -- rendered. Whichever call is last to touch State.pending_decision must also
    -- be the last to invoke the hook.
    if should_note_gave_up and State.note_decision_gave_up then
        State.note_decision_gave_up(displaced.type, "clobbered")
    end
end

---Clear State.pending_decision without resolving it (Item 5).
---Use this anywhere the pending decision is being abandoned WITHOUT going
---through State.resolve_decision -- e.g. a UI "close without choosing"
---path, or test teardown. A bare `State.pending_decision = nil` leaves a
---stale `_queued = true` on the outgoing entry if it came from the queue,
---which can cause a LATER displacement to spuriously "rescue" a decision
---that already left the system for good.
---
---2026-08-03 second re-audit Item 4: guarded on `type(decision) == "table"`
----- a non-table value reaching the slot (pre-Item-4, set_pending_decision
---stored it as-is; junk seeded directly by a test or another bypass can
---still do this) used to throw indexing `decision._queued` here, escaping
---whichever NEVER-THROWS caller (set_pending_decision's own hook-throw
---branch, or the drain's promote step) invoked this as their "safe" cleanup.
---
---2026-08-03 second re-audit Item 3: also clears `decision._drain_pass_id`
----- the same-pass promotion guard's stamp -- for the SAME reason `_queued`
---is cleared: this decision has left the slot for good, so a later re-queue
---of the SAME table object must be treated as a brand new promotion, not
---mistaken for "already promoted this pass" if a leaked `State._decision_
---drain_promoted` marker (see `_drain_decision_queue`'s doc block) has
---frozen `State._drain_pass_id`. Deliberately NOT cleared on the
---rescue_on_clobber re-insert path inside set_pending_decision (that path
---goes through neither this function nor State.resolve_decision) -- the
---stamp surviving THAT path is exactly what stops a rescue cycle from
---re-promoting the same entry over and over within one still-open pass
---(see the 51x-promotion regression pin in spec/state_spec.lua).
function State.clear_pending_decision()
    local decision = State.pending_decision
    if type(decision) == "table" then
        decision._queued = nil
        decision._drain_pass_id = nil
        -- 2026-08-04 sweep Item 3: _resolved / _refused are the same kind of
        -- per-life bookkeeping as _queued / _drain_pass_id above -- clear
        -- them here too, for the identical reuse reason. Left stale, a
        -- later life of this SAME table could have its legitimate
        -- on_refused (stale _resolved) or its legitimate callback (stale
        -- _refused) silently suppressed by a flag left over from THIS life.
        decision._resolved = nil
        decision._refused = nil
    end
    State.pending_decision = nil
end

-- S74: the one-shot latch for close_flow_for_game_over's abandon pass. A
-- module local, not a State field: it never outlives the call.
local _closing_game_over_effects = false

---S48 (G11): close the decision channel and the activation bookkeeping once
---the game has ended. Called by `Endgame.declare_winner` BEFORE `on_game_over`
---fires, so the overlay listener's `UI_Engine.update()` paints a clean HUD.
---
---What it clears, and why each:
--- * `current_activation` / `end_of_activation_grants` -- the HUD's End / Undo
---   / skill / relic buttons act on the live activation, and
---   `_action_after_activation`'s grants drain would otherwise raise a prompt.
--- * the slot (through `clear_pending_decision`, so the outgoing table's
---   per-life flags go with it) and the queue -- DROPPED SILENTLY, no
---   `on_refused`: the entries describe a game nobody is playing any more, and
---   `on_refused` exists to advance a blocked continuation, which is exactly
---   what must NOT happen now.
--- * the undo snapshot -- it belongs to an activation that is over.
---
---What it deliberately does NOT touch:
--- * the drain latch (`_draining_decision_queue`) and the same-pass marker
---   (`_decision_drain_promoted`) -- an outer `_drain_decision_queue` frame may
---   own them (`owns_pass`); the emptied queue makes its loop exit on its own.
--- * `State.end_activation_if_active` -- it needs a unit id and writes hand-off
---   bookkeeping (`activation_order`) for a turn that will never be taken.
---
---The raise-side half of G11 is the `State.game_result` gate at the top of
---`set_pending_decision` and `enqueue_decision`.
function State.close_flow_for_game_over()
    State.current_activation = nil
    State.end_of_activation_grants = {}
    -- S69: the records describe an activation that is over. S74 (review lens 1
    -- MINOR 2): drop them through `Spells.abandon_activation_effects`, as every
    -- other no-on_activation_end route does -- emptying the list bare skipped
    -- the abandon hooks, so a Necrophage or Soul Tethering copy stayed in
    -- unit.skills for good (serialized: it survived a save too). Its handlers
    -- go off with it. Protected and re-entrancy guarded (a module-local flag,
    -- reset after each pass): a throwing hook, or a hook that
    -- ends the game again, must not stop the flow closing. Runtime-guarded:
    -- state.lua loads before spells.lua.
    if not _closing_game_over_effects and Spells and Spells.abandon_activation_effects then
        _closing_game_over_effects = true
        local ok, err = pcall(Spells.abandon_activation_effects)
        _closing_game_over_effects = false
        if not ok and printToAll then
            printToAll("[State] game over: abandoning activation effects failed: " .. tostring(err), { 1, 0.5, 0.5 })
        end
    end
    -- S74: the other half of the no-on_activation_end teardown
    -- (State.end_activation_if_active): Entrap the Mind's control goes back.
    -- Protected for the same reason; idempotent by its own marker.
    if Legacies and Legacies.restore_entrap_on_abandon then
        local ok, err = pcall(Legacies.restore_entrap_on_abandon)
        if not ok and printToAll then
            printToAll("[State] game over: restoring Entrap the Mind failed: " .. tostring(err), { 1, 0.5, 0.5 })
        end
    end
    State.activation_spell_effects = {}
    State.clear_pending_decision()
    State._decision_queue = {}
    State.clear_undo()
end

---Resolve a pending decision with the given choice.
---After the callback runs, attempts to drain the queue -- a no-op unless
---the callback left State.pending_decision nil AND the queue is non-empty,
---which is exactly the "rescued entry resumes after the displacer resolves"
---case (Task B1). Harmless for every pre-existing call site: none of them
---populate State._decision_queue, so the drain attempt is always an
---immediate no-op until Phase C wires an effect onto the queue.
---
---NEVER THROWS (Item 1, extended by 2026-08-03 re-audit Item 4): the real
---callers of this function are bare, un-pcall'd event handlers (Events.fire,
---lua/events.lua:96-101) and advance-on-failure continuation drains
---(combat.lua's three continuation drains each pcall their own continuation
---and advance regardless). A failure inside the queue drain -- OR inside
---decision.callback itself, or a nil callback -- is recorded on
---State._last_decision_drain_error (and beaconed via printToAll) instead of
---being raised, so it stays visible without stranding whatever process is
---mid-flight above this call. Re-audit Item 4: decision.callback used to run
---bare, so a throwing (or missing) callback escaped straight out of this
---function AND skipped the trailing drain below -- with pending_decision
---already nil'd above, nothing later would ever re-trigger that drain, so a
---queued entry behind the failed callback was stranded with no path to ever
---promote. Both are now covered by the same pcall.
---@param choice any The player's choice
function State.resolve_decision(choice)
    local decision = State.pending_decision
    if not decision then
        return
    end
    State.pending_decision = nil
    State._decision_resolve_count = (State._decision_resolve_count or 0) + 1
    -- 2026-08-03 second re-audit Item 4: a non-table slot (junk seeded by
    -- some path other than set_pending_decision, which now refuses it up
    -- front) used to throw indexing `decision._queued` below, escaping this
    -- NEVER-THROWS function's real callers (bare event handlers,
    -- combat.lua's advance-on-failure drains). Recorded and drained instead
    -- of thrown, same as every other failure mode this function guards.
    if type(decision) ~= "table" then
        if printToAll then
            printToAll(
                "[decision callback failed] non-table pending_decision (" .. tostring(decision) .. ")",
                { r = 1, g = 0.4, b = 0.4 }
            )
        end
        State._last_decision_drain_error = "resolve_decision: non-table pending_decision (" .. tostring(decision) .. ")"
        State._drain_decision_queue()
        return
    end
    -- 2026-08-03 third re-audit Item 1b: a decision already marked
    -- _refused (its on_refused already ran and called done() on its own,
    -- e.g. from set_pending_decision's or the drain's hook-throw branch)
    -- must never reach its callback here -- that would be a SECOND done()
    -- for the exact same decision, the mutual-exclusion invariant every
    -- defer-pattern raiser's on_refused comment depends on. Every refusal
    -- site now clears the slot BEFORE calling on_refused (Item 1c), so this
    -- is a defense-in-depth guard, not the primary protection -- but it
    -- stays cheap and correct if anything else ever re-slots the same
    -- table. Still drains onward so a queued entry behind it is not
    -- stranded.
    if decision._refused then
        decision._queued = nil
        decision._drain_pass_id = nil
        State._drain_decision_queue()
        return
    end
    -- This decision has left the queue's control for good (it is being
    -- resolved right now); clear the flag so reusing this same entry table
    -- in a later plain State.set_pending_decision raise can never be
    -- mistaken for a still-queued entry and spuriously rescued.
    decision._queued = nil
    -- 2026-08-03 second re-audit Item 3: clear the same-pass promotion
    -- stamp too -- see clear_pending_decision's doc block (the two share
    -- the exact same reasoning; this is the resolve-path clear site).
    decision._drain_pass_id = nil
    -- 2026-08-03 third re-audit Item 1a: mark resolved BEFORE the callback
    -- runs. This is what lets a refusal site downstream (main.lua's hook,
    -- or set_pending_decision's / the drain's own hook-throw branches) tell
    -- "did this decision's callback already fire" when the SAME decision
    -- table is inspected again later in the same call stack -- the concrete
    -- case is UI_Decision._show_die_roll, whose handler can resolve the
    -- decision INLINE (via Combat.await_player_roll's forced-override test
    -- path) and then have a LATER statement in that same handler throw on
    -- the way back out. Without this flag the throw's refusal branch has no
    -- way to know the callback already ran, and fires on_refused too --
    -- exactly the double-done() this whole mechanism exists to forbid.
    decision._resolved = true
    if rawget(_G, "Cues") and Cues.die_read then
        pcall(Cues.die_read, decision, choice)
    end -- S264: a d20 read
    local ok, err = pcall(decision.callback, choice)
    if not ok then
        if printToAll then
            printToAll("[decision callback failed] " .. tostring(err), { r = 1, g = 0.4, b = 0.4 })
        end
        State._last_decision_drain_error = err
        -- S35 (B-2): a callback that threw did NOT finish, so whatever flow it
        -- was supposed to chain back into is over -- exactly what
        -- State._decision_gave_up means. Until this line the only trace was
        -- the chat beacon above and _last_decision_drain_error, a
        -- last-writer-wins string with no counter; the Stage 3 bot cannot read
        -- chat, and cannot tell a stale error from a new one.
        --
        -- ONE LINE, ~67 DECISION TYPES. The three pre-existing give-up sites
        -- (the auto-resolve depth cap here, phases.lua's unrecognised-answer
        -- streak, the refuse_on_clobber drop) between them cover 5 types,
        -- because two of them live behind file-local helpers in phases.lua.
        -- This site is the only one that sees EVERY decision's callback.
        --
        -- Safe on this NEVER-THROWS path: note_decision_gave_up assigns three
        -- scalars and pcalls its own Events.fire, and it holds a re-entrancy
        -- latch of its own (State._noting_gave_up).
        State.note_decision_gave_up(decision.type, "callback_threw")
    end
    -- S244: a running lesson advances on the answer it expects. Inert otherwise.
    local lesson = rawget(_G, "Lesson")
    if lesson and lesson.on and lesson.notify then
        pcall(lesson.notify, "decision_resolved", {
            type = decision.type,
            player_key = decision.player_key,
            context = decision.context,
            choice = choice,
        })
    end
    State._drain_decision_queue()
end

-- =========================================================
-- Decision queue (Task B1): shared engine-level queue backing the single
-- State.pending_decision slot. Several reactive effects can fire off one
-- event (e.g. three Seeker Legacy on_unit_defeated handlers, then Death
-- Throes' continuation drain raising Persist/Protection); without a queue,
-- each set_pending_decision call silently clobbers the last, so the earlier
-- prompts are lost. This section builds the QUEUE MECHANISM ONLY -- no
-- existing effect is routed onto it yet (that is Phase C, alongside each
-- prompt's UI). Nothing here changes observable behavior for any of the
-- ~61 existing set_pending_decision call sites.
-- =========================================================

---Enqueue a decision to be shown once no other decision is pending (and, if
---one IS pending, once the queue works its way to this entry).
---
---If State._decision_auto_resolver is set (the test hook), this resolves
---INLINE exactly as State.set_pending_decision does and NEVER touches the
---queue -- so every existing spec that drives decisions via the auto
---resolver is unchanged by construction. `entry.revalidate`, if present, is
---still honored in that path (a stale entry is dropped without invoking the
---resolver or the callback).
---@param entry table Decision data ({type, unit_id, context, callback}), plus
---  entry.revalidate? fun(entry: table): boolean -- checked immediately
---  before promotion, AND AGAIN if the entry is later displaced and
---  considered for rescue (Item 4); returning false silently drops the
---  entry (its preconditions no longer hold). May mutate entry.context to
---  recompute data (e.g. re-peek the top deck card). A nil revalidate means
---  "always valid".
---  entry.rescue_on_clobber? boolean -- OPT-IN (Item 4). If this entry is
---  live (promoted to State.pending_decision) and gets displaced by a plain
---  State.set_pending_decision call before it resolves, setting this to
---  true pushes it back onto the HEAD of the queue instead of dropping it
---  (the default for every entry that does not set this flag). A rescued
---  entry has NO ordering barrier: it can resurface at an arbitrary later
---  resolve_decision, possibly mid-way through an unrelated decision or the
---  opposing player's activation. Only set this for an effect that
---  genuinely wants deferral -- the pre-existing drop is deliberate for
---  everything else (see phases.lua's _resume_after_move doc block: losing
---  an unwired reaction beats stranding the turn on a decision the player
---  cannot see or click).
---  entry.on_refused? fun(entry: table) -- OPT-IN (2026-08-03 re-audit Item
---  7; extended by fix round 1, 2026-08-04). Fires (one-shot, pcall'd) in
---  TWO situations, both meaning "this decision will never resolve": (1)
---  State._on_pending_decision reports it unrenderable once promoted (no
---  matching UI branch; main.lua's hook treats a `false` return from
---  UI_Decision.show as a refusal), or (2) it was already promoted to
---  State.pending_decision (its `_queued` flag is true) and gets displaced
---  by ANOTHER raiser's plain State.set_pending_decision call before it
---  resolves AND it did not opt into (or went stale under)
---  `rescue_on_clobber`. Without on_refused a raiser is normally just
---  dropped -- fine for a fire-and-forget effect, but NOT for one whose
---  completion is the only thing that chains back into an owning flow (e.g.
---  Relentless Surge's finish(), which is what unblocks Phases._prompt_action()
---  -- legacies.lua:142; or Last Wail's finish(), which is what resumes the
---  on_lethal_damage drain it deferred -- legacies.lua's _register_last_wail.
---  Last Wail's own confirm prompt asks BEFORE mutating anything -- health=1
---  and begin_sub_activation only happen once the player answers Yes, in the
---  callback, never here -- so a refusal of the CONFIRM prompt itself has
---  nothing to undo; on_refused only needs to call done()).
---  Set on_refused to undo the mutation / run the chain-back. The slot is
---  cleared BEFORE on_refused runs in both cases (2026-08-03 Item 1c; fix
---  round 1 mirrors this for case (2)), so it must not expect to read or
---  re-target State.pending_decision. See set_pending_decision's doc block
---  and main.lua's refusal branch.
---
---  entry.yield_to_queue? boolean -- OPT-IN (S44 fix round 2). "Promote me
---  LAST." State._drain_decision_queue promotes the first entry that does NOT
---  carry this flag, and only falls back to the head when every remaining entry
---  does. It is a standing yield, not a one-shot: the entry keeps its place in
---  the queue and keeps losing to anything enqueued after it, for as long as
---  anything else is there.
---
---  WHY IT EXISTS, MEASURED IN TTS. `State.resolve_decision` clears the slot
---  BEFORE running the callback, this function appends to the TAIL, and the
---  drain pops the HEAD. So a MULTI-STEP queued raiser -- one that enqueues its
---  next step from the previous step's callback, which Soul Tethering does
---  (effects/legacies.lua's `prompt_ally`) -- finds the queue holding
---  [somebody else's entry, my step 2] and watches FIFO promote the other
---  entry, derailing its chain mid-way. `run_test all` reported it as
---  "step 2 of 3 is up | expected soul_tethering_ally | actual
---  action_choose_action" across three s24ui scenarios, while the one that
---  declines at step 1 (and so never enqueues a step 2) passed -- the signature
---  of an ordering bug, not a Soul Tethering bug.
---
---  🔴 EXACTLY ONE RAISE SITE SETS IT, and the restriction is the point:
---  `Phases._action_activate`'s guard, when it queues the action menu behind a
---  QUEUE-PROMOTED `on_activation_start` raiser
---  (`Phases._prompt_action({ queue = true, yield = true })`). That menu is
---  raised at the START of a flow that has not begun, on behalf of a raiser that
---  may own a whole chain of prompts, so it has no claim on the queue's order.
---  The S43 action tails raise their queue-mode menus at the END of a flow
---  (`_action_spell`, `_action_skill`, `_action_attack`, the charge tail, the
---  Reforge picker, Fang, Runefold, `_resume_after_move`) where FIFO is already
---  correct: everything they could be queued behind was raised before them and
---  genuinely should go first. Those MUST NOT set it -- a tail that yields would
---  keep losing to every reaction the rest of the turn raises, which is the
---  round-late offer this whole mechanism was built to stop.
---
---  Pairs with `Phases._flow_serial`: a yielded menu that the chain's final
---  chain-back has made stale is EVICTED at that bump, so a finished chain
---  leaves the queue empty; a single-step raiser that owes no chain-back
---  (Hammerhaft's "may draw") leaves the menu as the only entry, and the
---  all-yield fallback promotes it.
---
---MUST NOT THROW (2026-08-03 re-audit Item 5): a non-table `entry` (or nil)
---is refused up front with a beacon rather than throwing at the unconditional
---`entry._queued = true` write below -- one of the failure modes this
---function's contract explicitly commits to. The auto-resolver branch above
---is likewise pcall'd: `entry.revalidate` and `entry.callback` are effect
---code, exactly as throw-prone as the same calls made by
---State._drain_decision_queue's promote step.
---
---SYNCHRONOUS-PROMOTION CONTRACT (2026-08-03 re-audit Item 3): when
---State.pending_decision is nil at call time (the common case -- no other
---decision on screen), this entry promotes IMMEDIATELY, INLINE, before this
---function returns -- there is no deferred/next-tick step. If you call this
---from a flow that ALREADY owns the prompt slot for its own purposes (e.g.
---an on_activation_start handler on the SYNC arm -- a bare
---Actions.begin_activation or a direct fire -- before the
---action_choose_action prompt is raised; since S71 the production arm drains
---the fire's queued thunks first, and a thunk that enqueues chains back
---through its done(), not into the owning flow; or an on_move_resolved
---handler, before Phases._resume_after_move has re-entered
---Phases._prompt_action) that synchronous promotion silently pre-empts
---whatever prompt the owning flow was about to raise -- and, because nothing
---else in the queue mechanism calls back into that flow, the flow just falls
---through and never prompts anything again (current_activation set, unit
---exhausted, no action prompt -- the UI freezes). The queue does NOT make
---this automatically safe. The entry's OWN callback must chain back into the
---owning flow when it resolves, exactly as _resume_after_move's
---`resumes_flow = true` raisers do (Phases._yield_after_move,
---phases.lua:~424) -- see _action_activate's guard (phases.lua:~310) for the
---twin contract on the plain-set_pending_decision side, and do NOT try to
---patch this by making _action_activate (or any other owning flow) queue-
---aware instead; that was tried and reverted (see that guard's comment for
---why).
function State.enqueue_decision(entry)
    -- Re-audit Item 5: refuse a non-table entry before the unconditional
    -- `entry._queued = true` write below throws straight out of this
    -- function with nothing queued and nothing recorded.
    if type(entry) ~= "table" then
        if printToAll then
            printToAll("[decision queue] refused a non-table entry: " .. tostring(entry), { r = 1, g = 0.4, b = 0.4 })
        end
        State._last_decision_drain_error = "enqueue_decision: non-table entry (" .. tostring(entry) .. ")"
        return
    end
    -- S48 (G11): same gate as set_pending_decision, BEFORE the auto-resolver
    -- branch so a spec's resolver is never handed a post-game entry either.
    if _refuse_if_game_over(entry.type) then
        return
    end
    if State._decision_auto_resolver then
        -- 2026-08-10: same bound as set_pending_decision's branch, sharing the
        -- SAME counter -- a recursion that alternates between the two (a
        -- callback that enqueues, whose callback sets, ...) is one recursion,
        -- and bounding only one of the two branches would close one member of
        -- the class rather than the class.
        if not _auto_resolve_enter(entry.type) then
            return
        end
        -- Re-audit Item 5: entry.revalidate / entry.callback are effect
        -- code, not infrastructure -- exactly as throw-prone as the same
        -- calls made from _drain_decision_queue's own pcall'd promote step,
        -- so this path gets the same protection.
        local ok, err = pcall(function()
            if entry.revalidate and not entry.revalidate(entry) then
                return
            end
            local choice = State._decision_auto_resolver(entry)
            entry.callback(choice)
        end)
        -- Outside the pcall -- see the matching call in set_pending_decision.
        _auto_resolve_exit()
        if not ok then
            if printToAll then
                printToAll("[decision queue] auto-resolver path failed: " .. tostring(err), { r = 1, g = 0.4, b = 0.4 })
            end
            State._last_decision_drain_error = err
        end
        return
    end
    entry._queued = true
    table.insert(State._decision_queue, entry)
    State._drain_decision_queue()
end

---Promote queued decisions to State.pending_decision while none is live.
---Drops (does not show) any entry whose revalidate returns false.
---
---NEVER THROWS (Item 1) -- see State.resolve_decision's doc block for why.
---A failure is recorded on State._last_decision_drain_error (and beaconed
---via printToAll) instead of being raised.
---
---Re-entrancy (Item 2 / Item 3): guarded by a latch, State._draining_
---decision_queue, but that latch is held ONLY around the pop + revalidate
---step for each entry -- it is released BEFORE the call that promotes the
---entry (State.set_pending_decision), because that call's UI hook
---(State._on_pending_decision, wired at main.lua:95) touches live TTS
---userdata and can throw a CLR NullReferenceException that BYPASSES pcall
---entirely (phase_2h.md:693). Holding the latch across that call would mean
---such a throw strands it true forever, with no recovery (this happened:
---see the Item 2 fix history). Once the latch is released, what still
---protects against a double-promote is State.set_pending_decision itself
---assigning State.pending_decision BEFORE firing the hook -- a re-entrant
---_drain_decision_queue call started from inside the hook sees a non-nil
---pending_decision and no-ops, latch or no latch, UNLESS the hook itself
---clears pending_decision and recurses (no real hook does this; see the
---"documented tradeoff" spec in spec/state_spec.lua). The latch is still
---load-bearing for the revalidate step, where pending_decision can
---legitimately be nil mid-evaluation (see the "re-entrancy via revalidate"
---spec) -- and it is resettable (a State field, cleared by State.init() and
---TestRunner.clear_decision_residue()) as defense in depth in case
---something else escapes without releasing it.
---
---Same-pass promotion guard (Item 3, re-keyed by 2026-08-03 re-audit Item
---6): a rescued entry (Item 4, rescue_on_clobber) can bring the SAME entry
---back through this drain before the current pass (including everything
---nested synchronously inside it -- e.g. a displacer that resolves inline,
---such as UI_Decision._show_die_roll's forced-override path) has finished.
---Proven by probe: without a guard, that shape promoted the same entry 51
---times in one call and hung the TTS client (a flat `while` cycle, not
---runaway recursion -- stack depth does not grow between cycles).
---
---Originally this recorded every entry promoted this pass in
---State._decision_drain_promoted, a table keyed by entry identity. Re-audit
---Item 6: that table is the SAME kind of state that Item 1's fix has to
---defend the latch against -- if the throw-prone promote call below hits a
---CLR NRE (bypasses pcall entirely, same caveat as everywhere else in this
---file), the `owns_pass` cleanup at the bottom of this function never runs,
---and the table survives as a permanent, ever-growing "ghost" for the rest
---of the session: proven by probe, seeding a ghost table then re-queuing the
---SAME entry silently dropped it, permanently, with no recovery short of
---State.init(). Swapping the table for a monotonic counter
---(State._drain_pass_id, bumped once by the OWNING pass, never reset except
---by State.init() / TestRunner.clear_decision_residue() -- the same places
---the latch is reset) and stamping `entry._drain_pass_id` at promote time
---instead removes the accumulation: nothing lives on State beyond a single
---number, entries carry their own tiny stamp, and a leaked "pass active"
---marker (State._decision_drain_promoted, now a plain true/nil flag, not a
---table) can only ever affect entries that literally reuse a table object
---stamped during that SAME still-open pass -- it can never misattribute a
---fresh entry, and it can never grow.
---
---Each entry's revalidate + promote step runs in its OWN pcall (not one
---pcall around the whole loop): a throwing entry is logged and dropped, but
---the loop keeps going so later entries are never stranded behind it -- the
---exact "reaction silently lost" failure this queue exists to prevent.
function State._drain_decision_queue()
    if State._draining_decision_queue then
        return
    end
    if State.pending_decision ~= nil then
        return
    end
    local owns_pass = State._decision_drain_promoted == nil
    if owns_pass then
        State._decision_drain_promoted = true
        State._drain_pass_id = (State._drain_pass_id or 0) + 1
    end
    local pass_id = State._drain_pass_id
    local first_failure = nil
    while State.pending_decision == nil and #State._decision_queue > 0 do
        State._draining_decision_queue = true
        -- 🔴 S44 fix round 2. `yield_to_queue` -- the ONE departure from plain
        -- FIFO in this loop: promote the first entry that does NOT carry the
        -- flag, and fall back to the head only when every remaining entry does.
        -- See State.enqueue_decision's doc block for the flag's contract and the
        -- measured failure that produced it (a multi-step queued raiser whose
        -- step 2 is enqueued from step 1's callback loses to anything already
        -- sitting in the queue, because enqueue appends to the TAIL and this
        -- loop pops the HEAD).
        --
        -- A non-table entry counts as NOT yielding, deliberately: it must still
        -- be picked and consumed by the per-entry pcall below, which is what
        -- spec/state_spec.lua pins. Skipping it on the grounds that it has no
        -- field to read would park junk in the queue forever.
        local pick = 1
        for i = 1, #State._decision_queue do
            local candidate = State._decision_queue[i]
            if type(candidate) ~= "table" or not candidate.yield_to_queue then
                pick = i
                break
            end
        end
        local entry = table.remove(State._decision_queue, pick)
        local should_promote = false
        local ok, err = pcall(function()
            -- Item 2(a): clearing _queued must happen INSIDE this pcall --
            -- a non-table queue entry throws right here, and that must be
            -- caught like any other per-entry failure rather than escaping
            -- with the latch still held.
            entry._queued = nil
            if entry._drain_pass_id == pass_id then
                -- Item 3 / re-audit Item 6: already promoted once this pass
                -- (stamped with the SAME pass id). Drop rather than loop
                -- forever; see the doc block above.
                if printToAll then
                    printToAll(
                        "[decision queue] dropped an entry already promoted this pass (rescue-loop guard): "
                            .. tostring(entry.type),
                        { r = 1, g = 0.7, b = 0.2 }
                    )
                end
                return
            end
            if (not entry.revalidate) or entry.revalidate(entry) then
                should_promote = true
            end
        end)
        if ok and should_promote then
            entry._queued = true
            entry._drain_pass_id = pass_id
            -- Release the latch BEFORE the throw-prone call -- see the doc
            -- block above. Still pcall'd (its own, SEPARATE pcall from the
            -- revalidate one above): a plain Lua error from the hook is
            -- catchable and must not escape (Item 1 -- this is the same
            -- `_drain_decision_queue` that State.resolve_decision calls
            -- unconditionally). Only a CLR NRE bypasses pcall entirely; the
            -- latch being already false is what protects against THAT case
            -- specifically. set_pending_decision itself now also pcalls its
            -- own hook call (re-audit Item 2), so a plain-Lua hook failure
            -- no longer even reaches this pcall as a thrown error -- this
            -- stays as defense in depth for whatever might still escape it.
            State._draining_decision_queue = false
            local ok2, err2 = pcall(State.set_pending_decision, entry)
            if not ok2 then
                if printToAll then
                    printToAll("[decision queue drain failed] " .. tostring(err2), { r = 1, g = 0.4, b = 0.4 })
                end
                first_failure = first_failure or err2
                -- Re-audit Item 1: set_pending_decision assigns
                -- State.pending_decision BEFORE firing the hook, so a
                -- failure caught here (ok2 == false) can still leave THIS
                -- unrenderable entry stuck in the slot -- the while-loop
                -- condition above (`State.pending_decision == nil`) would
                -- then never see nil again, and every remaining queued entry
                -- is silently parked behind an invisible prompt forever.
                -- Clear it (mirrors main.lua's refusal handling: "the hook
                -- could not render this: clear and continue") so the next
                -- loop iteration promotes the next entry instead. Guarded on
                -- identity, same reasoning as set_pending_decision's own
                -- Item 2 guard: don't clobber a DIFFERENT decision that
                -- ended up promoted in the meantime. No explicit re-drain
                -- call needed here (unlike set_pending_decision's own
                -- branch) -- this clear happens INSIDE the while loop below,
                -- which already rechecks `pending_decision == nil` on its
                -- next iteration.
                --
                -- 2026-08-03 third re-audit Item 1c: clear BEFORE firing
                -- on_refused (moved up from below entry.on_refused, mirrors
                -- set_pending_decision's own hook-throw branch) -- same
                -- ghost-decision hazard: on_refused's done() can
                -- synchronously reach another State.resolve_decision before
                -- returning, and that call must not find this unrenderable
                -- entry still occupying the slot.
                if State.pending_decision == entry then
                    State.clear_pending_decision()
                end
                -- 2026-08-03 second re-audit Item 1 (Part A, second of two
                -- failure paths): same on_refused contract as set_pending_
                -- decision's own hook-throw branch -- give the raiser a
                -- chance to undo a pre-prompt mutation before the entry is
                -- dropped. 2026-08-03 third re-audit Item 1b: one-shot
                -- guarded against entry._resolved / entry._refused, mirroring
                -- set_pending_decision's own branch -- see its comment for
                -- why (a hook can resolve `entry` inline before throwing).
                if entry.on_refused and not entry._resolved and not entry._refused then
                    entry._refused = true
                    local ok_refuse, err_refuse = pcall(entry.on_refused, entry)
                    if not ok_refuse and printToAll then
                        printToAll("[on_refused failed] " .. tostring(err_refuse), { r = 1, g = 0.4, b = 0.4 })
                    end
                end
            end
        else
            State._draining_decision_queue = false
            if not ok then
                if printToAll then
                    printToAll("[decision queue drain failed] " .. tostring(err), { r = 1, g = 0.4, b = 0.4 })
                end
                first_failure = first_failure or err
            end
        end
    end
    State._draining_decision_queue = false
    if owns_pass then
        State._decision_drain_promoted = nil
    end
    if first_failure then
        State._last_decision_drain_error = first_failure
    end
end

-- =========================================================
-- Serialization (for TTS onSave / onLoad)
-- =========================================================

---S93 (live soak): a copy of the terrain pieces WITHOUT terrain.lua's
---`_blob_footprints` runtime cache. That cache is a mixed table (`_of` plus
---1..n), which TTS's JSON.encode refuses ("cannot access field
---noKeyConversion of userdata<LuaObject>"), so onSave threw on every autosave
---once a unit had entered a Hazardous piece. The cache rebuilds on demand.
---@return table
local function _serializable_terrain_pieces()
    local out = deep_copy(State.terrain_pieces)
    if type(out) == "table" then
        for _, entry in pairs(out) do
            if type(entry) == "table" then
                entry._blob_footprints = nil
            end
        end
    end
    return out
end

---Deep equality of two plain (JSON-safe) values: same keys, same leaves.
---@param a any
---@param b any
---@return boolean
function State._deep_equal(a, b)
    if a == b then
        return true
    end
    if type(a) ~= "table" or type(b) ~= "table" then
        return false
    end
    local n = 0
    for k, v in pairs(a) do
        n = n + 1
        if not State._deep_equal(v, b[k]) then
            return false
        end
    end
    for _ in pairs(b) do
        n = n - 1
    end
    return n == 0
end

---JSON-encode a save table (what `State.serialize` returns, plus onSave's own
---fields). The text decodes to exactly what `JSON.encode(data)` decodes to.
---
---S99, measured live: TTS calls onSave about every 10 s and one save froze the
---game for 0.215 s. 0.095 s of that was encoding `terrain_pieces` -- the
---terrain outlines, 32 378 of the save's 40 467 characters -- which do not
---change once terrain is placed. They are encoded once; a later save whose
---pieces are deep-equal to those (0.025 s to compare) gets that text spliced
---into the encoding of the rest. ANY difference, however deep, encodes them
---again, so the save always says what the state says.
---
---Nothing is assumed about the encoder: unless its text for the rest is a
---compact object ("{...}") and for the pieces an array or object, the whole
---table is encoded the plain way, in one call, last. A throw is not caught
---(onSave has its own fallback). `data` is left as it was found.
---@param data table
---@return string
function State.encode_save(data)
    local pieces = data.terrain_pieces
    if type(pieces) ~= "table" or next(pieces) == nil then
        return JSON.encode(data)
    end
    local cache = State._save_terrain_cache
    local pieces_json
    if cache and State._deep_equal(pieces, cache.pieces) then
        pieces_json = cache.json
    else
        pieces_json = JSON.encode(pieces)
        local first = type(pieces_json) == "string" and pieces_json:sub(1, 1) or ""
        if first ~= "[" and first ~= "{" then
            State._save_terrain_cache = nil
            return JSON.encode(data)
        end
        State._save_terrain_cache = { pieces = pieces, json = pieces_json }
    end
    data.terrain_pieces = nil
    local ok, rest = pcall(JSON.encode, data)
    data.terrain_pieces = pieces
    if not ok then
        error(rest, 0)
    end
    if type(rest) ~= "string" or rest:sub(1, 1) ~= "{" or rest:sub(-1) ~= "}" then
        return JSON.encode(data)
    end
    if rest:find("^{%s*}$") then
        return '{"terrain_pieces":' .. pieces_json .. "}"
    end
    return '{"terrain_pieces":' .. pieces_json .. "," .. rest:sub(2)
end

---Return a table safe for JSON.encode (no functions, no TTS object refs).
---@return table
function State.serialize()
    return {
        current_phase = State.current_phase,
        setup_started = State.setup_started,
        decks_stage = State.decks_stage,
        round = State.round,
        active_player = State.active_player,
        initiative = State.initiative,
        initiative_assigned = State.initiative_assigned,
        players = deep_copy(State.players),
        units = deep_copy(State.units),
        relic_display = deep_copy(State.relic_display),
        husks = deep_copy(State.husks),
        relic_deck = deep_copy(State.relic_deck),
        game_result = deep_copy(State.game_result),
        terrain_pieces = _serializable_terrain_pieces(),
        current_activation = deep_copy(State.current_activation),
        activation_order = deep_copy(State.activation_order),
        _legacy_effects = deep_copy(State._legacy_effects),
        deployment_zone = deep_copy(State.deployment_zone),
        deploy_state = deep_copy(State.deploy_state),
        placement = deep_copy(State.placement),
        terrain_trays = deep_copy(State.terrain_trays),
        husk_tray = deep_copy(State.husk_tray),
        relic_display_guids = deep_copy(State.relic_display_guids),
        relic_display_slots = deep_copy(State.relic_display_slots),
        -- S68 (D-21 / G36, ruling Q3): game position, not a prompt. Safe in the
        -- undo snapshot too (this function IS push_undo's): the only writer
        -- (Disembody, spells_swift.lua graze_and_move) runs in the hit_scored
        -- window, after the attack's clear_undo, so no live move snapshot can
        -- see the list change.
        end_of_activation_grants = deep_copy(State.end_of_activation_grants),
        -- S69 (D-23): plain records, rebuilt into handlers by
        -- Spells.rehydrate_activation_effects after a load. In the undo
        -- snapshot as well (this function IS push_undo's), and that is safe:
        -- State.undo_is_clean denies any difference outside a move's
        -- footprint, so an arm (or a one-shot firing) after the snapshot
        -- makes the snapshot dirty and pop_undo never runs on a list that
        -- disagrees with the live handlers. Pre-S69 every arming site already
        -- dirtied the snapshot anyway (a discard, echo, or damage).
        activation_spell_effects = deep_copy(State.activation_spell_effects),
        hot_seat = State.hot_seat,
        online_locked = State.online_locked,
    }
end

---S182: the stock serialize (State._undo_direct_foreign honours a replaced one).
State._stock_serialize = State.serialize

---Restore state from deserialized saved data.
---@param data table|nil Previously serialized state
function State.deserialize(data)
    if not data then
        return
    end
    State.current_phase = data.current_phase or State.current_phase
    State.setup_started = data.setup_started or false
    -- S351: an old save has no key: not in the Decks flow
    State.decks_stage = (data.decks_stage == "loading" or data.decks_stage == "done") and data.decks_stage or nil
    State.round = data.round or State.round
    State.active_player = data.active_player or State.active_player
    State.initiative = data.initiative or State.initiative
    -- S51 F1. A save from before the flag existed has no key: infer it from
    -- the phase -- past "setup" the setup bid has necessarily resolved, so
    -- somebody holds initiative; inside "setup" assume nobody does yet (the
    -- token stays on its neutral home, the HUD unmarked, until the bid).
    if data.initiative_assigned ~= nil then
        State.initiative_assigned = data.initiative_assigned == true
    else
        State.initiative_assigned = data.current_phase ~= nil and data.current_phase ~= "setup"
    end
    if data.players then
        State.players = deep_copy(data.players)
    end
    if data.units then
        State.units = deep_copy(data.units)
    end
    if data.relic_display then
        State.relic_display = deep_copy(data.relic_display)
    end
    if data.husks then
        State.husks = deep_copy(data.husks)
    end
    if data.relic_deck then
        State.relic_deck = deep_copy(data.relic_deck)
    end
    if data.game_result ~= nil then
        State.game_result = deep_copy(data.game_result)
    end
    if data.terrain_pieces then
        State.terrain_pieces = deep_copy(data.terrain_pieces)
    end
    if data.current_activation ~= nil then
        State.current_activation = deep_copy(data.current_activation)
    end
    if data.activation_order then
        State.activation_order = deep_copy(data.activation_order)
    end
    if data._legacy_effects then
        State._legacy_effects = deep_copy(data._legacy_effects)
    end
    if data.deployment_zone ~= nil then
        State.deployment_zone = deep_copy(data.deployment_zone)
    end
    if data.deploy_state ~= nil then
        State.deploy_state = deep_copy(data.deploy_state)
    end
    if data.placement ~= nil then
        State.placement = deep_copy(data.placement)
    end
    if data.terrain_trays ~= nil then
        State.terrain_trays = deep_copy(data.terrain_trays)
    end
    if data.husk_tray ~= nil then
        State.husk_tray = deep_copy(data.husk_tray)
    end
    if data.relic_display_guids ~= nil then
        State.relic_display_guids = deep_copy(data.relic_display_guids)
    end
    if data.relic_display_slots ~= nil then
        State.relic_display_slots = deep_copy(data.relic_display_slots)
    end
    -- S68 Q3. An old save has no key: keep what State.init left ({}).
    if type(data.end_of_activation_grants) == "table" then
        State.end_of_activation_grants = deep_copy(data.end_of_activation_grants)
    end
    -- S69 (D-23). An old save has no key: keep what State.init left ({}).
    if type(data.activation_spell_effects) == "table" then
        State.activation_spell_effects = deep_copy(data.activation_spell_effects)
    end
    if data.hot_seat ~= nil then
        State.hot_seat = data.hot_seat
    end
    -- S193 R-S1. An old save has no key: keep what State.init left (false).
    if data.online_locked ~= nil then
        State.online_locked = data.online_locked == true
    end
end

---Restore everything in `data` EXCEPT the fields that describe WHO IS AT THE
---TABLE rather than the game position: `hot_seat`, and each seat's
---`swift_prompts`.
---
---hot_seat describes WHO IS AT THE TABLE, not the game position, so it has no
---business in an undo/snapshot restore. The bug this exists for: two humans
---seated -> hot_seat = false -> a player acts, push_undo snapshots false ->
---the second human leaves -> the seat callback correctly recomputes true ->
---the remaining human presses Undo -> the snapshot's stale `false` lands with
---one seat occupied, with no recompute and no repaint behind it.
---Bridge.switch_seat_for_player then early-returns (`if not State.hot_seat`)
---for the rest of the session, so the single human is never relocated between
---seats and simply cannot see the other hand zone -- it presents as "my hand
---is empty", not as an error.
---
---🔴 `swift_prompts` JOINED IT IN S32, and the bug is the same shape one level
---down. It is a per-seat UI PREFERENCE, and it rides inside `State.players`,
---which an undo restores WHOLESALE. Measured by the S32 review: P2 switches
---reaction prompts on while P1's attack is still undoable, P1 presses Undo, and
---P2's setting is silently reverted **by their opponent's action** with only the
---HUD label as a signal. The mirror is worse -- a seat that asked not to be
---interrupted is switched back ON and interrupted again. Neither player did
---anything wrong and nothing prints.
---
---Applied at the READ side (here) rather than by stripping the fields at
---snapshot time, so the guarantee "an undo/snapshot restore never changes who is
---at the table" holds no matter which table is handed in -- including a plain
---State.serialize() result. A genuine save/load is a different path (main.lua's
---onLoad calls State.deserialize directly, then re-derives hot_seat from the live
---seat map) and keeps restoring both -- which is what makes the setting survive a
---reload, as it should.
---@param data table|nil
local function _deserialize_keeping_hot_seat(data)
    local seated_now = State.hot_seat
    -- S193 R-S1: the online lock is about who sat at the table too; an undo
    -- or snapshot restore never changes it.
    local locked_now = State.online_locked
    local prompts_now = {}
    for _, pk in ipairs({ "player1", "player2" }) do
        prompts_now[pk] = State.players and State.players[pk] and State.players[pk].swift_prompts
    end
    State.deserialize(data)
    State.hot_seat = seated_now
    State.online_locked = locked_now
    for _, pk in ipairs({ "player1", "player2" }) do
        if State.players and State.players[pk] then
            State.players[pk].swift_prompts = prompts_now[pk]
        end
    end
end

-- =========================================================
-- Test helpers (used by TestRunner for state isolation)
-- =========================================================

---Deep copy of entire state for test isolation.
---@return table snapshot
function State.snapshot()
    return State.serialize()
end

---Overwrite state from a snapshot.
---
---hot_seat is deliberately EXCLUDED (see _deserialize_keeping_hot_seat): a
---snapshot restore rewinds the game position, and who is sitting at the
---table is not part of the game position.
---@param snap table Previously created snapshot
function State.restore_snapshot(snap)
    _deserialize_keeping_hot_seat(snap)
end

-- =========================================================
-- Undo system (single-level, session-only)
-- =========================================================

---Save current state as an undo snapshot. Overwrites any previous snapshot.
---
---S50 CA-10 (ruling R-S50-1): ONLY A MOVE IS UNDOABLE, so the only caller is
---`Phases._action_move` (spec/s50_undo_footprint_spec.lua fences that). It
---records the MOVER alongside the snapshot -- in `State.undo_mover`, which is
---session bookkeeping and deliberately NOT serialized -- because the mover's
---position is the one unit field `State.undo_is_clean` lets differ. A bare
---`push_undo()` records no mover, so no unit's position is in the footprint.
---
---S191 (owner, 2026-12-03: "only the move part can be retracted, card usage
---stays"): the second caller is `Phases._push_granted_move_undo`, for a human
---seat's GRANTED move (called from `Phases._prompt_granted_move` with
---`opts.undoable`), pushed when the move is answered -- after
---the granting card or ability was paid -- with `grant_index`, the grant's
---index in `current_activation.granted_actions`. That entry's `consumed` flag
---joins the footprint (the move consumes it), and `State.undo_grant` tells
---the Undo answer to re-open the grant instead of the plain menu.
---@param mover_id string|nil the unit whose move this snapshot precedes
---@param grant_index number|nil the granted move's entry (nil: the basic move)
function State.push_undo(mover_id, grant_index)
    State.undo_snapshot = State.serialize()
    State.undo_mover = mover_id
    State.undo_grant = grant_index
    State.undo_available = true
end

-- A move's own footprint: the `current_activation` keys a move (or a Shift
-- riding on its snapshot) writes. MEASURED (S50 Stage 2) by diffing
-- State.serialize() around the real Phases._action_move -- plain AP move, Dash,
-- Hit and Run, Single Minded, a second move, Dash + Shift -- and nothing else
-- appeared. Do not widen this by guessing: an unknown path fails SAFE (no Undo).
local _UNDO_ACTIVATION_FOOTPRINT = {
    ap = true,
    dash_used = true,
    free_move = true,
    sm_free_used = true,
    sm_choice = true,
    -- NOT measured from a move -- allowed by the session owner's ruling (S50
    -- V8): an Everkeep Reliquary PASS keeps the move's Undo. A Pass changes ONLY
    -- this flag; a PICK also changes units.<id>.attachments, relic_display and
    -- the deck, which stay denied -- so allowing the flag cannot admit a pick.
    -- Undo rewinds the flag with the move, so the prompt simply re-asks.
    everkeep_used = true,
    -- S79 F1 (R28-f): the quiet-point window's Pass memo. The Everkeep reading:
    -- a Pass at the opponent's window writes ONLY this field, so it must not
    -- cost the active player the move's Undo. Phases' Undo branch clears it
    -- after a successful Undo, so the window re-asks at the rewound state.
    _quiet_pass_fp = true,
}

---Is the difference at `segs` (a root-relative key path) inside a move's
---footprint? Matches the allowed path itself or anything BELOW it -- never a
---parent, so a removed mover / a nil activation is foreign.
---@param segs table
---@return boolean
local function _undo_path_allowed(segs)
    local root = segs[1]
    if root == "hot_seat" or root == "online_locked" then
        -- pop_undo keeps the live value, so it cannot make the restore lie.
        return true
    end
    if root == "players" then
        -- Same: a per-seat UI preference pop_undo keeps live.
        return #segs >= 3 and segs[3] == "swift_prompts"
    end
    if root == "units" then
        return State.undo_mover ~= nil and #segs >= 3 and segs[2] == State.undo_mover and segs[3] == "position"
    end
    if root == "current_activation" then
        if #segs >= 2 and _UNDO_ACTIVATION_FOOTPRINT[segs[2]] == true then
            return true
        end
        -- S191: a granted move's own grant entry, its `consumed` flag only.
        return State.undo_grant ~= nil
            and #segs == 4
            and segs[2] == "granted_actions"
            and segs[3] == State.undo_grant
            and segs[4] == "consumed"
    end
    return false
end

---Keys of `a` and `b`, unioned and sorted by their string form, so the FIRST
---offending path a refusal names is deterministic.
---@param a table
---@param b table
---@return table
local function _undo_union_keys(a, b)
    local seen, keys = {}, {}
    for _, t in ipairs({ a, b }) do
        for k in pairs(t) do
            if not seen[k] then
                seen[k] = true
                keys[#keys + 1] = k
            end
        end
    end
    table.sort(keys, function(x, y)
        local sx, sy = tostring(x), tostring(y)
        if sx == sy then
            return type(x) < type(y)
        end
        return sx < sy
    end)
    return keys
end

---Fast pass: does `a` differ from `b` anywhere outside the footprint? The
---same `segs` semantics as `_undo_first_foreign`, but UNSORTED (plain pairs
---over `a`, then over the keys only `b` has), so the common clean case after a
---plain move pays no per-level table.sort (S50 V6). Only a dirty result pays
---for the sorted walk that names the deterministic first path.
---@param a any
---@param b any
---@param segs table
---@return boolean
local function _undo_has_foreign(a, b, segs)
    if #segs > 0 and _undo_path_allowed(segs) then
        return false
    end
    if type(a) == "table" and type(b) == "table" then
        for k, va in pairs(a) do
            segs[#segs + 1] = k
            local hit = _undo_has_foreign(va, b[k], segs)
            segs[#segs] = nil
            if hit then
                return true
            end
        end
        for k, vb in pairs(b) do
            if a[k] == nil then
                segs[#segs + 1] = k
                local hit = _undo_has_foreign(nil, vb, segs)
                segs[#segs] = nil
                if hit then
                    return true
                end
            end
        end
        return false
    end
    return a ~= b
end

---First path at or below `segs` where `a` and `b` differ outside the
---footprint, or nil.
---@param a any
---@param b any
---@param segs table
---@return table|nil
local function _undo_first_foreign(a, b, segs)
    if #segs > 0 and _undo_path_allowed(segs) then
        return nil
    end
    if type(a) == "table" and type(b) == "table" then
        for _, k in ipairs(_undo_union_keys(a, b)) do
            segs[#segs + 1] = k
            local hit = _undo_first_foreign(a[k], b[k], segs)
            if hit then
                return hit
            end
            segs[#segs] = nil
        end
        return nil
    end
    if a ~= b then
        return segs
    end
    return nil
end

-- =========================================================
-- S182 speed fix: the undo check without State.serialize on the clean path
-- =========================================================
-- State.undo_is_clean's fast pass compared the snapshot with a fresh
-- State.serialize() -- a deep copy of the whole game state per call, only to
-- be walked once and dropped. The same walk is run here on the LIVE tables,
-- in the shape State.serialize gives them (UNDO_ROOTS below: each root key, a
-- scalar read as is or a table deep_copy would copy; terrain_pieces without
-- each entry's _blob_footprints, as _serializable_terrain_pieces drops it).
-- Exact because a deep_copy of a plain acyclic table has the same keys (pairs)
-- and the same leaves, so every `b[k]`, `pairs(b)` and `a ~= b` of the walk
-- reads the same values on the live table as on its copy. Where that could
-- fail the walk gives up and the old path runs: a live table with a metatable
-- (deep_copy reads it through pairs into a plain copy; the live one would be
-- read through its __index), a live table met again on its own path (a cycle:
-- deep_copy never returns), a replaced State.serialize. Only "clean" is
-- answered here; a foreign difference (rare: the snapshot is then dropped) runs
-- the old serialize-and-name path for its reason.
-- At depth 5 and below _undo_path_allowed is always false where the walk
-- reaches (every allowed path is depth <= 4 -- S191's granted move's
-- current_activation.granted_actions.<i>.consumed is the one at 4 -- and the
-- walk never enters one), so it is not asked there.
State.UNDO_DIRECT = true
do
    -- State.serialize's root keys, in its own order: 1 = read as is, 2 = deep_copy'd, 3 = terrain
    local UNDO_ROOTS = {
        { "current_phase", 1 },
        { "setup_started", 1 },
        { "decks_stage", 1 },
        { "round", 1 },
        { "active_player", 1 },
        { "initiative", 1 },
        { "initiative_assigned", 1 },
        { "players", 2 },
        { "units", 2 },
        { "relic_display", 2 },
        { "husks", 2 },
        { "relic_deck", 2 },
        { "game_result", 2 },
        { "terrain_pieces", 3 },
        { "current_activation", 2 },
        { "activation_order", 2 },
        { "_legacy_effects", 2 },
        { "deployment_zone", 2 },
        { "deploy_state", 2 },
        { "placement", 2 },
        { "terrain_trays", 2 },
        { "husk_tray", 2 },
        { "relic_display_guids", 2 },
        { "relic_display_slots", 2 },
        { "end_of_activation_grants", 2 },
        { "activation_spell_effects", 2 },
        { "hot_seat", 1 },
        { "online_locked", 1 },
    }

    ---The root list (for the spec that holds it to State.serialize's source).
    function State._undo_roots()
        local out = {}
        for i, r in ipairs(UNDO_ROOTS) do
            out[i] = { r[1], r[2] }
        end
        return out
    end

    local GIVE_UP = {}

    -- Would deep_copy return on `t` (and give a copy with t's own pairs)? No metatable, no cycle, anywhere in it.
    -- Asked of the live parts the walk does not compare (an allowed subtree, a dropped _blob_footprints), which the
    -- old path deep-copied all the same.
    local function copyable(t, onpath)
        if type(t) ~= "table" then
            return true
        end
        if getmetatable(t) ~= nil or onpath[t] then
            return false
        end
        onpath[t] = true
        for _, v in pairs(t) do
            if not copyable(v, onpath) then
                onpath[t] = nil
                return false
            end
        end
        onpath[t] = nil
        return true
    end

    -- _undo_has_foreign(a, b, segs) with b LIVE: true / false, or GIVE_UP
    -- `blobless`: b is a terrain entry (its _blob_footprints is not in the copy)
    local function walk(a, b, segs, onpath, blobless)
        local depth = #segs
        if depth > 0 and depth < 5 and _undo_path_allowed(segs) then
            if not copyable(b, onpath) then
                return GIVE_UP
            end
            return false
        end
        if type(b) == "table" then
            if getmetatable(b) ~= nil or onpath[b] then
                return GIVE_UP
            end
        end
        if type(a) == "table" and type(b) == "table" then
            onpath[b] = true
            local in_terrain = depth == 1 and segs[1] == "terrain_pieces"
            for k, va in pairs(a) do
                local vb = b[k]
                if blobless and k == "_blob_footprints" then
                    if not copyable(vb, onpath) then
                        onpath[b] = nil
                        return GIVE_UP
                    end
                    vb = nil
                end
                segs[depth + 1] = k
                local hit = walk(va, vb, segs, onpath, in_terrain and type(vb) == "table")
                segs[depth + 1] = nil
                if hit ~= false then
                    onpath[b] = nil
                    return hit
                end
            end
            for k, vb in pairs(b) do
                if blobless and k == "_blob_footprints" then
                    if not copyable(vb, onpath) then
                        onpath[b] = nil
                        return GIVE_UP
                    end
                elseif a[k] == nil then
                    segs[depth + 1] = k
                    local hit = walk(nil, vb, segs, onpath, false)
                    segs[depth + 1] = nil
                    if hit ~= false then
                        onpath[b] = nil
                        return hit
                    end
                end
            end
            onpath[b] = nil
            return false
        end
        if type(b) == "table" then
            -- a is not a table: the copy of b is a table, so they differ (only "clean" is answered here, and a
            -- difference sends the call to the old path, which deep-copies b as before)
            return true
        end
        return a ~= b
    end

    ---State.undo_is_clean's fast pass on the live state: false = clean (no
    ---foreign difference), true = a foreign difference, nil = cannot say here
    ---(the old path decides).
    ---@param snap table the undo snapshot
    ---@return boolean|nil
    function State._undo_direct_foreign(snap)
        if State.serialize ~= State._stock_serialize or type(snap) ~= "table" then
            return nil
        end
        -- the root as State.serialize builds it, with the live tables in place of their copies
        local root = {}
        for _, r in ipairs(UNDO_ROOTS) do
            root[r[1]] = State[r[1]]
        end
        local hit = walk(snap, root, {}, {}, false)
        if hit == GIVE_UP then
            return nil
        end
        return hit
    end
end

---S50 CA-10 (ruling R-S50-1): is the undo snapshot still undoable? True only
---while the live state differs from it by a MOVE's own footprint -- the
---recorded mover's `position`, the activation's AP / free-move / move-commit
---fields -- plus the two fields pop_undo keeps live (`hot_seat`, each seat's
---`swift_prompts`). Everything else is DENIED BY DEFAULT: a free hit, a hazard
---tick, a swift, a relic ability, a charge -- anything Undo would rewind
---logically while the table (cards, HP bars, tokens) stayed put.
---
---The ONE predicate behind both choke points: `Phases._prompt_action` (drops a
---dirty snapshot so "Undo Last" is not offered) and `Actions.undo_last_action`
---(refuses a scripted / stale-button undo). NEVER THROWS -- a fault reads as
---not-clean, with a reason.
---@return boolean clean
---@return string|nil why the first offending path (dot-joined, root-relative), or a reason
function State.undo_is_clean()
    if type(State.undo_snapshot) ~= "table" then
        return false, "no undo snapshot"
    end
    local ok, hit = pcall(function()
        -- S182: the clean case answered on the live tables (State._undo_direct_foreign); otherwise as before
        if State.UNDO_DIRECT and State._undo_direct_foreign(State.undo_snapshot) == false then
            return nil
        end
        local live = State.serialize()
        -- Unsorted fast pass first; the sorted walk only names the path.
        if not _undo_has_foreign(State.undo_snapshot, live, {}) then
            return nil
        end
        return _undo_first_foreign(State.undo_snapshot, live, {})
    end)
    if not ok then
        return false, "undo footprint check failed: " .. tostring(hit)
    end
    if hit == nil then
        return true, nil
    end
    local parts = {}
    for i, k in ipairs(hit) do
        parts[i] = tostring(k)
    end
    return false, table.concat(parts, ".")
end

---Restore state from the undo snapshot and clear it.
---
---hot_seat is deliberately EXCLUDED (see _deserialize_keeping_hot_seat):
---undo rewinds the game position, not the seat map.
---@return boolean success True if snapshot existed and was restored
function State.pop_undo()
    if not State.undo_snapshot then
        return false
    end
    _deserialize_keeping_hot_seat(State.undo_snapshot)
    -- S276 fix round (B-2; owner ruling 2026-12-21, "the Last Wail action is an action, not an activation"): an
    -- Undo inside a Last Wail action restores the sub-activation record as a COPY, while the activation it happens in
    -- (Actions._saved_activation) stays live: point the copy's shared counts back at that record's tables
    -- (Actions.begin_sub_activation shares Protection's uses, Stone's Dominance's latches and, for the Spirit's own
    -- activation, skill_usage).
    local act = State.current_activation
    local saved = rawget(_G, "Actions") and Actions._saved_activation
    if type(act) == "table" and act.is_sub_activation and type(saved) == "table" and saved ~= act then
        if Actions.share_with_outer then
            Actions.share_with_outer(act, saved)
        end
    end
    State.undo_snapshot = nil
    State.undo_mover = nil
    State.undo_grant = nil
    State.undo_available = false
    return true
end

---Clear the undo snapshot without restoring.
function State.clear_undo()
    State.undo_snapshot = nil
    State.undo_mover = nil
    State.undo_grant = nil
    State.undo_available = false
end

---Set up a minimal valid state for testing.
function State.reset_to_test_state()
    State.init()
    State.current_phase = "action"
end

---Add a unit to state for testing.
---@param opts table Unit options: unit_id, guid, card_name, owner, position, health, max_health, etc.
---@return string unit_id
function State.add_test_unit(opts)
    opts = opts or {}
    _test_unit_counter = _test_unit_counter + 1
    local unit_id = opts.unit_id or ("test_unit_" .. _test_unit_counter)
    local max_health = opts.max_health or 5
    State.units[unit_id] = {
        guid = opts.guid or ("guid_" .. unit_id),
        card_name = opts.card_name or "Test Unit",
        owner = opts.owner or "player1",
        position = opts.position or { 0, 1, 0 },
        exhausted = opts.exhausted or false,
        health = opts.health or max_health,
        max_health = max_health,
        conditions = opts.conditions or {},
        attachments = opts.attachments or {},
        deployed_this_round = opts.deployed_this_round or false,
        stats = opts.stats or { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 3, hp = max_health },
        skills = opts.skills or {},
        -- S59 (CA-18): an explicit base radius is an OVERRIDE read first by
        -- Movement.base_radius_of. Absent, the radius comes from the standee
        -- (Bridge.get_base_radius) or the 0.75" fallback. This key used to be
        -- dropped here, so the one spec that set it was silently reading the
        -- default.
        base_radius = opts.base_radius,
    }
    return unit_id
end

---Mint the next free husk id. **THE ONE GENERATOR** (S35, MG-1).
---
---Three separate counters used to write into this one `husk_N` namespace --
---`Placement.confirm_pending`, `Placement.auto_place_husks` and
---`Endgame._next_husk_id`, plus a third in `add_test_husk` -- and none of them
---was reset by `State.init`. Because a relic can only be claimed FROM a husk,
---and claiming deletes that entry, every defeat-spawn is preceded by a removal:
---the endgame counter then re-minted a live id and `State.husks` silently lost
---an entry, with its standee orphaned on the table but out of the in-use set
---(so the NEXT spawn re-picked a model already on the battlefield).
---`Endgame.get_active_husks` undercounted, and that count is exactly what the
---relic-dominance win gate and the end-phase short-circuit read -- so the
---branch that DECIDES WHO WINS fired one or more claims early.
---
---The collision loop is belt-and-braces on top of the shared counter: the
---counter alone is enough for one game, but `State.init` resets it while a
---restored save brings its husks back, so a reload can land the counter behind
---the ids that already exist. Terminates by construction -- it only counts up,
---and `State.husks` is finite.
---@return string husk_id
function State.next_husk_id()
    State._husk_counter = (State._husk_counter or 0) + 1
    local husk_id = "husk_" .. State._husk_counter
    while State.husks[husk_id] do
        State._husk_counter = State._husk_counter + 1
        husk_id = "husk_" .. State._husk_counter
    end
    return husk_id
end

---Add a husk to state for testing.
---
---Draws its generated ids from `State.next_husk_id` -- the ONE husk-id counter
---(S35, MG-1). An explicit `opts.husk_id` still overwrites
---whatever is there, which is what the ~40 specs passing `husk_id = "h1"`
---rely on; only the GENERATED path is collision-checked.
---@param opts table Husk options: husk_id, position, relic_name
---@return string husk_id
function State.add_test_husk(opts)
    opts = opts or {}
    local husk_id = opts.husk_id or State.next_husk_id()
    State.husks[husk_id] = {
        guid = opts.guid,
        position = opts.position or { 0, 1, 0 },
        relic_name = opts.relic_name or "Test Relic",
        active = true,
    }
    return husk_id
end
