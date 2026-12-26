-- SpellsSwift: swift spell resolution and reactive handler registration.
-- Depends on: Config, CARD_DB, State, Events, Combat, Actions, Spells.
-- Phase 2D-3: proactive swifts + reactive swifts (Ward, Shield, Diehard, Disembody).

SpellsSwift = {}

-- =========================================================
-- Swift effect resolvers
-- =========================================================

-- These are registered into Spells' resolver table so play_spell dispatches here.

---Swift effect resolvers.
---
---A resolver returns `true` to declare itself ASYNC — it has taken ownership of
---`resolver_done` and will call it from its own continuation, and the
---dispatcher in `SpellsSwift.resolve_swift_effect` must not. Any other return
---means it finished synchronously and the dispatcher runs the tail.
---`resolver_done` may be nil. As of S28 Stage A every PRODUCTION dispatch does
---supply one — the two dispatch sites below and Spell Recall (A2,
---effects/skills.lua) all route through `resolve_swift_effect` — so the nil
---case is today only reached by a spec that calls a resolver directly, and by
---any future replay driver that reaches past this entry point. Guard every use
---anyway: the async resolvers latch their own terminal rather than trust a
---caller they do not own, and that is cheaper than the silent freeze a nil
---call would cause. (Three opted in at S28 -- see below; six take it today:
---sacrifice_heal, rush_absorb (S72), retribution, arcane_mirroring,
---echo_of_sarstan, price_of_devotion.)
---
---`trigger_context` keeps SLOT 4 — 13 of the 23 resolvers already declare it —
---so `resolver_done` is the FIFTH parameter and none of the 23 needed a
---signature edit to keep working: an unused trailing parameter is a no-op in
---Lua. The three that opted INTO the completion (retribution,
---arcane_mirroring, echo_of_sarstan) added it as that trailing parameter.
---Inserting at slot 4 would have meant rewriting 13 working resolvers instead.
---Proactive casts have no triggering event and pass nil for slot 4.
---
---The annotation below abbreviates the last three parameters -- `pk` is
---`player_key`, `ctx` is `trigger_context`, `done` is `resolver_done` -- only
---because the spelled-out signature is 136 columns and the limit is 120.
---@type table<string, fun(def: table, targets: table, pk: string, ctx?: table, done?: fun()): boolean|nil>
local _swift_resolvers = {}
-- Exposed so other modules can MEMBERSHIP-test an effect (is this a swift?)
-- without re-deriving the list. Same table reference — mutations stay in sync.
--
-- DISJOINT FROM Spells._resolvers ON PURPOSE. Do not merge the two tables: the
-- two dispatchers gate their targets differently and the difference is silent.
--   * A swift's targets are VOID-OR-INTACT and POSITIONAL. _gate_swift_immunity
--     below never hands back _filter_immune_targets's `kept` array; it passes
--     the ORIGINAL array or voids the effect entirely, because every swift
--     resolver reads its slots by index ({source, beneficiary, amount},
--     {absorber, destination}, ...).
--   * The channel walk in Spells.play_spell hands the resolver `kept`, which
--     Spells._filter_immune_targets has COMPACTED — ignored and nil entries are
--     dropped and everything after them shifts down a slot.
-- A swift routed through the compacting walk would therefore keep resolving,
-- silently re-pointed at the wrong targets.
SpellsSwift._swift_resolvers = _swift_resolvers

-- =========================================================
-- Timing predicate (S28 Stage A, task A2)
-- =========================================================

---Timing windows a swift may be played in with NO triggering event.
---
---Every other value that appears as `Spells.DEFINITIONS[*].timing.window`
---names an event some module fires through SpellsSwift.check_timing_window,
---and the spell is offered only as a reaction to it. The full set in the table
---today is: any_time, spell_play, damage_about_to_be_dealt, ally_lethal_damage,
---hit_scored, attack_declared, after_attack_roll, action_resolved,
---enemy_activation_start, first_activator_declared, enemy_defeated.
---
---R28-h (S79 F1, delegated ruling) -- `action_phase_any` IS EMPTY NOW. Its one
---card was Endless Rage ("Refresh an ally", no trigger), which register R-4 /
---S33 modelled as that window's single fire point at activation start, to avoid
---"six chances to stomp the decision slot". The R-28 quiet-point window
---(`SpellsSwift.offer_proactive_window`) IS that machinery now -- offered at
---every quiet point, one slot at a time -- so the R-4 rationale is superseded:
---Endless Rage carries no `timing` (a proactive swift), castable from the
---active player's own menu and offered in the other seat's window. The window
---TYPE is kept (Actions.begin_activation still opens it and the responder
---derivation below still answers it) but no card names it, so it never
---prompts: zero cost. Removing the emitter would re-shape the S33 two-window
---chain for no behavioural gain.
---@type table<string, boolean>
local _PROACTIVE_WINDOWS = {
    any_time = true,
}

---Is this spell playable ONLY as a reaction to a triggering event?
---
---A reaction-only swift has nothing to react to when something replays it out
---of a discard on the caster's own turn, and several of them read or mutate the
---context they were meant to interrupt — Curse of Lethargy and Dreadheart's
---Presence write State.current_activation, so a proactive replay hits the
---CASTER's own activation.
---
---False for a spell with no `timing` table (Brutal Outburst, every channel) and
---false for `any_time` (Death Undone, Drown in Oblivion, Enforce Balance):
---neither is a reaction window. Also false for a name that is not in
---Spells.DEFINITIONS at all — "unknown" is not "reaction-only", and the callers
---have their own not-a-spell rejections.
---@param card_name string|nil Card name as it appears in Spells.DEFINITIONS
---@return boolean
---🔴 S85 fix round 2 (BOT3-ctl-10): how many copies of `card_name` `pk` can
---still CAST -- the copies in hand minus that seat's unresolved frames of that
---card on the resolution stack. A cast card USED to stay listed in hand until
---its tail settled it (post_resolved), so without this a nested window (a
---counter to its counter) offered the SAME physical card again and one card
---could be cast twice -- measured with a single Runefold Ward, at a human seat
---and a bot seat alike. Since S138 a from-hand cast's card is held OUT of the
---hand while it resolves (Spells.hold_cast_card), so the held copies are
---counted back in below and the frame subtraction stays as it was. Every
---offer list (the reaction scan, the quiet-point window) reads this; the bot
---delegates to it.
---@param pk string
---@param card_name string
---@return integer
function SpellsSwift.free_copies(pk, card_name)
    local copies = 0
    local player = State.players and State.players[pk]
    for _, c in ipairs((player and player.hand) or {}) do
        if c == card_name then
            copies = copies + 1
        end
    end
    -- S138: a resolving cast's card is held OUT of the hand now
    -- (Spells.hold_cast_card) while its frame below still spends a copy; count
    -- it back so the arithmetic is the pre-S138 one.
    if Spells and Spells.held_copies then
        copies = copies + Spells.held_copies(pk, card_name)
    end
    for _, f in ipairs((ResolutionStack and ResolutionStack._stack) or {}) do
        -- Only a FROM-HAND frame spends a copy. A pusher whose card did not
        -- come from the hand marks its frame `from_hand = false` (S85 fix
        -- round 3): Spell Recall (a discard), Mystic Reverberation's replay
        -- (no card at all). Absent = from hand: every Spells.play_spell door
        -- (can_play_spell requires the card IN hand -- Spell Plunder,
        -- Rippling Potential and Liastrum Transmuter put it there first) and
        -- both swift doors.
        if
            type(f) == "table"
            and f.from_hand ~= false
            and f.source_id == card_name
            and type(f.context) == "table"
            and f.context.player_key == pk
        then
            copies = copies - 1
        end
    end
    return copies
end

function SpellsSwift.is_reaction_only(card_name)
    if type(card_name) ~= "string" then
        return false
    end
    local def = Spells and Spells.DEFINITIONS and Spells.DEFINITIONS[card_name]
    local window = def and def.timing and def.timing.window
    if not window then
        return false
    end
    return not _PROACTIVE_WINDOWS[window]
end

---Which reaction window is OPEN right now, if any (S32 Stage D).
---
---🔴 WHY THIS EXISTS. `Spells.can_play_spell` had no reaction-only gate, so a
---DRAGGED Curse of Lethargy resolved against `State.current_activation` -- the
---CASTER's own -- and 3 echo bought the caster -1 of their own AP. The obvious
---fix, refusing every reaction-only swift at the proactive door, BREAKS ECHO OF
---SARSTAN: Echo calls can_play_spell directly on the swift it tutored, and the
---cards it exists to fetch are reaction-only swifts from Echo's own window. So
---the gate is window-aware, and this is the state it reads.
---
---🔴 SAVE/RESTORE, NOT SET/CLEAR, because windows NEST. `_play_reactive_swift`
---opens a `spell_play` window against the reaction being played, INSIDE the
---window that offered it -- and Echo of Sarstan's resolver runs downstream of
---that nested window closing. Clearing there would report the outer window shut
---while it is still resolving, which is exactly the moment Echo asks. Same
---discipline `restore_free` already uses for `_free_next_spell`.
---
---File-local with an accessor rather than a field on State: it is transient
---mid-resolution bookkeeping, not game position, and must never be serialized
---into a save.
---@type table|nil { window: string, responder: string, context: table|nil }
local _open_reaction = nil

---@return string|nil window_type the reaction window currently open, or nil
function SpellsSwift.open_reaction_window()
    return _open_reaction and _open_reaction.window or nil
end

---The open window's full record: which window, WHOSE reaction it is, and the
---trigger context it was opened with.
---
---🔴 THE RESPONDER IS PART OF IT BECAUSE THE GATE NEEDS IT. Matching on the
---window NAME alone lets a seat that is not the responder cast a swift from that
---window proactively — the ACTIVE player can drag one while the window is open at
---the OTHER seat, and `Phases._action_spell` casts as `State.active_player`. A
---reaction is the responder's private choice; nobody else's window unlocks it.
---
---🔴 THE CONTEXT IS PART OF IT BECAUSE OF ECHO OF SARSTAN. Echo tutors a swift
---from its OWN window and casts it through the PROACTIVE dispatch, which passes
---`trigger_context = nil` — so a tutored Retribution (which reads
---`trigger_context` and nothing else) charged 3 echo and did nothing. The
---proactive dispatch now hands the open window's context to a reaction-only
---swift that is legal only because that window is open: if the window is what
---makes the cast legal, the window's context is what the cast is about.
---@return table|nil
function SpellsSwift.open_reaction()
    return _open_reaction
end

---De-duplication state for the suppressed-reaction notice. See its one reader
---in `check_timing_window`: the same miss repeated inside one activation prints
---once, a different one prints again.
local _last_notice_text = nil
local _last_notice_activation = nil

-- Prevent damage: register a one-shot on_damage_about_to_be_dealt handler (priority 2)
_swift_resolvers["prevent_damage"] = function(def, targets)
    if not targets[1] then
        return
    end
    local target_id = targets[1]
    if not State.units[target_id] then
        return
    end

    Spells.arm_activation_effect("prevent_damage", { target_id = target_id, prevention = def.prevention_amount })
end

-- S69 (D-23) builder. data = {target_id, prevention}. One-shot: the first
-- damage to the target tears the record down (handler, State record, VM-list
-- entry) by ITS OWN sid. Before S69 two Wards of one amount on one ally shared
-- a source id, so the first one's Events.off also removed the second's handler
-- from the live list. (Both still fired on that same damage, because
-- Events.fire iterates a copy; the shared id bites at rehydrate, where
-- re-building one record would off the other.)
Spells._effect_base_sid["prevent_damage"] = function(d)
    return "spell_prevent:" .. tostring(d.target_id) .. ":" .. tostring(d.prevention)
end
Spells._effect_builders["prevent_damage"] = function(rec)
    local target_id = rec.data.target_id
    local prevention = rec.data.prevention
    Events.on("on_damage_about_to_be_dealt", function(payload)
        if payload.target_id ~= target_id then
            return
        end
        -- S198: Relentless damage "cannot be prevented" -- and the ward is NOT spent on it
        -- (builder's ruling 4): it stays armed for the next damage.
        if payload.relentless then
            return
        end
        -- Reduce damage by up to prevention amount (one-shot)
        local reduced = math.min(payload.amount, prevention)
        payload.amount = payload.amount - reduced
        -- Self-deregister after first use
        Spells.drop_activation_effect(rec.sid)
    end, {
        source_id = rec.sid,
        priority = 2, -- prevention priority
        relentless_beaten = true, -- owner's ruling 2026-12-10 (Combat.relentless_lost)
    })
end

-- Floor health: register handler that caps damage so health can't go below 1
_swift_resolvers["floor_health"] = function(def, targets)
    if not targets[1] then
        return
    end
    local target_id = targets[1]
    if not State.units[target_id] then
        return
    end

    Spells.arm_activation_effect("floor_health", { target_id = target_id, floor = def.floor or 1 })
end

-- S69 (D-23) builder. data = {target_id, floor}
Spells._effect_base_sid["floor_health"] = function(d)
    return "spell_floor:" .. tostring(d.target_id)
end
Spells._effect_builders["floor_health"] = function(rec)
    local target_id = rec.data.target_id
    local floor = rec.data.floor or 1
    Events.on("on_damage_about_to_be_dealt", function(payload)
        if payload.target_id ~= target_id then
            return
        end
        local unit = State.units[target_id]
        if not unit then
            return
        end
        -- Cap damage so health doesn't go below floor
        local max_damage = math.max(0, unit.health - floor)
        if payload.amount > max_damage then
            payload.amount = max_damage
        end
    end, {
        source_id = rec.sid,
        priority = 5, -- floor priority (after all prevention/amplification)
    })
end

-- Sacrifice heal: deal damage to ally A, recover that amount on ally B.
--
-- S34 fix round [0] -- ASYNC ON THE LETHAL PATH (the retribution shape). The
-- amount can equal the source's health -- Stage G's number slot offers exactly
-- that button -- and the old resolver stopped at the health write: the ally
-- sat in State.units at 0 health, activatable and targetable, with no
-- on_unit_defeated, no mastery and no discard move. The defeat is processed
-- through check_defeat + async process_defeat, and the resolver returns true
-- so the swift's tail (discard, on_spell_resolved) waits for the defeat and
-- its windows to complete. If the sacrifice is the ACTIVE unit, the standing
-- active-unit-defeated rule is covered by the cast tails downstream --
-- Phases._action_spell's on_spell_done and the skill tail both run
-- _handoff_if_activation_ended.
_swift_resolvers["sacrifice_heal"] = function(_def, targets, player_key, _trigger_context, resolver_done)
    if not targets[1] or not targets[2] or not targets[3] then
        return
    end
    local source_id = targets[1]
    local beneficiary_id = targets[2]
    local amount = tonumber(targets[3]) or 0

    -- S34 fix round [5] -- "ANOTHER ally recovers health": the walk's slot-2
    -- candidate_filter enforces distinctness for a seat, but every door that
    -- supplies composed targets (Phases._action_spell with a targets array, a
    -- driver, replay, Stage 3's bot) skips the walk -- so the rule must live
    -- here too. Mirrors price_of_devotion's guard below. Before any mutation:
    -- a same-ally payload is a full no-op at full echo, the standard
    -- payload-refusal shape.
    if source_id == beneficiary_id then
        return
    end

    local source_unit = State.units[source_id]
    local beneficiary = State.units[beneficiary_id]
    if not source_unit or not beneficiary then
        return
    end

    -- Validate both are owned allies
    if source_unit.owner ~= player_key or beneficiary.owner ~= player_key then
        return
    end

    -- Cap damage at source's current health
    amount = math.min(amount, source_unit.health)
    if amount <= 0 then
        return
    end

    -- Deal damage to source. RULED, re-affirmed S34 fix round [14] now that
    -- the resolver is seat-reachable: the bare write BYPASSES prevention,
    -- wards and the damage windows (on_damage_about_to_be_dealt,
    -- ally_lethal_damage) on purpose -- the sacrifice is a voluntary COST the
    -- card's own text sets, not dealt damage. The defeat processing below is
    -- not prevention and does not change this.
    local sacrificed_from = source_unit.health
    source_unit.health = math.max(0, source_unit.health - amount)
    -- S194: a health write outside Combat.apply_damage -> its own game-log line
    -- (the spell is public: its cast line came first)
    if GameLog and GameLog.health_lost then
        pcall(GameLog.health_lost, source_id, sacrificed_from, source_unit.health, "Somber Surrender")
    end
    local obj = getObjectFromGUID(source_unit.guid)
    if obj then
        HudCompat.modify_health(obj, -amount)
    end

    -- Recover health on beneficiary. ORDER RULING (S34 fix round [0]): the
    -- heal lands BEFORE the defeat processing -- "recovers health equal to
    -- the damage suffered this way" is simultaneous, and processing the
    -- defeat first would let the sacrifice's own on-defeat reactions
    -- interleave before the printed heal.
    -- S72 S4: a heal FROM A SPELL -- tagged so the cast's record notes it
    -- (Essence Burst). The only `source` readers are the spell-damage
    -- modifiers and Martyr's Vexillum's skill-heal gate; neither sees this.
    Combat.recover_health(beneficiary_id, amount, { source = "spell" })

    if Combat.check_defeat(source_id) then
        -- ONE terminal, one-shot -- the retribution guard, for the same
        -- reason: this continuation is reached from inside the defeat drain's
        -- pcall, where a swallowed throw re-advances the drain and would run
        -- the tail again, and `resolver_done` is documented as possibly nil.
        local tail_ran = false
        local function finish()
            if tail_ran then
                return
            end
            tail_ran = true
            if resolver_done then
                resolver_done()
            end
        end
        Combat.process_defeat(source_id, nil, finish)
        return true
    end
end

-- Return defeated: return a defeated ally from discard to hand
_swift_resolvers["return_defeated"] = function(_def, targets, player_key)
    if not targets[1] then
        return
    end
    local card_name = targets[1]

    -- Check if this ally was defeated this activation
    if not State.current_activation or not State.current_activation.defeated_allies then
        return
    end

    local found = false
    for _, da in ipairs(State.current_activation.defeated_allies) do
        -- S220: not a defeat whose card went to hand (Everlasting Heart): no card of it is in the discard.
        -- S295: nor one Reaper's Edge banished.
        if da.card_name == card_name and da.owner == player_key and not da.to_hand and not da.banished then
            found = true
            break
        end
    end
    if not found then
        return
    end

    -- Find card in player's discard and move to hand
    local discard = State.players[player_key].discard
    for i, c in ipairs(discard) do
        if c == card_name then
            table.remove(discard, i)
            table.insert(State.players[player_key].hand, card_name)
            -- S312 (triage6 L17): the card leaves the face-up discard pile -- public, so said
            if printToAll then
                local p = State.players[player_key]
                printToAll(
                    "[Death Undone] "
                        .. tostring((p and p.color) or player_key)
                        .. " returns "
                        .. tostring(card_name)
                        .. " from its discard pile to its hand.",
                    { r = 0.7, g = 0.85, b = 1 }
                )
            end
            return
        end
    end
end

-- Graze and move (reactive): convert current hit to graze + schedule a free
-- move "at the end of this activation" (Disembody).
_swift_resolvers["graze_and_move"] = function(_def, _targets, _player_key, trigger_context)
    if not trigger_context then
        return
    end
    -- S295: "that hit becomes a graze. If it does, ..." -- a blow already converted (an earlier Disembody in
    -- the same window) does not become a graze again, so no second move is owed.
    if trigger_context.converted_to_graze == true then
        return
    end

    -- Signal the hit_scored window to convert hit to graze
    trigger_context.converted_to_graze = true

    -- Schedule the DEFENDER's free move. S35 Stage A Item 1: the card says
    -- "at the end of this activation", so the entry goes into
    -- State.end_of_activation_grants — a list OUTSIDE current_activation —
    -- NOT into State.current_activation.granted_actions. Two reasons:
    --  * timing: the mid-action drains (Phases._drain_granted_actions'
    --    callers) harvest the activation's own list between the active
    --    player's actions, which would run the defender's move
    --    mid-activation at the defender's seat;
    --  * survival: the activation is nilled at five production sites that
    --    never run Actions.end_activation (combat.lua's active-unit-defeated
    --    teardown among them), and the grant must outlive all of them.
    -- Drained by Phases._drain_end_of_activation_grants from
    -- Phases._action_after_activation. The current_activation guard stays:
    -- the timing window this reacts to only exists inside an activation.
    local target_id = trigger_context.target_id
    if target_id and State.current_activation then
        State.end_of_activation_grants = State.end_of_activation_grants or {}
        table.insert(State.end_of_activation_grants, {
            unit_id = target_id,
            action = "move",
            no_retaliation = true,
            source = "Disembody",
        })
    end
end

-- =========================================================
-- Phase 2F-2: Activation-disruption resolvers
-- =========================================================

-- Curse of Lethargy: reduce activated unit's AP by 1
_swift_resolvers["curse_of_lethargy"] = function(_def, _targets, _player_key, trigger_context)
    if State.current_activation then
        State.current_activation.ap = math.max(0, State.current_activation.ap - 1)
    end
    -- Suppress unused warning — trigger_context passed for consistency
    local _ = trigger_context
end

-- Dreadheart's Presence: activated unit cannot attack this activation
_swift_resolvers["dreadheart_presence"] = function(_def, _targets, _player_key, trigger_context)
    if State.current_activation then
        State.current_activation.cannot_attack = true
    end
    local _ = trigger_context
end

-- Endless Rage: un-exhaust an exhausted ally
_swift_resolvers["endless_rage"] = function(_def, targets, player_key, trigger_context)
    if not targets[1] then
        return
    end
    local ally_id = targets[1]
    local ally = State.units[ally_id]
    if not ally then
        return
    end

    -- Must be owned ally and currently exhausted
    if ally.owner ~= player_key or not ally.exhausted then
        return
    end

    ally.exhausted = false

    local obj = getObjectFromGUID(ally.guid)
    if obj then
        HudCompat.set_activated(obj, false)
    end
    local _ = trigger_context
end

-- Seize the Initiative: swap initiative player, abort the current activation attempt
--
-- CARD_DB text: "As an opponent declares the first player to activate on that
-- round, you gain initiative AND CHOOSE THE FIRST PLAYER TO ACTIVATE INSTEAD."
-- Two clauses, and until S25 Stage C the second one came free: the first
-- activation of a round went to `State.initiative`, so taking the token WAS
-- taking the first activation.
--
-- D5 ended that. `Actions.get_next_activating_player` now reads
-- `State.activation_order.first_activator or State.initiative`
-- (actions.lua:75), and `first_activator` is written on EVERY path out of the
-- D5 prompt -- the callback and the on_refused fallback alike
-- (Phases._prompt_first_activator, phases.lua:342-351) -- so it is non-nil in
-- 100% of real games by the time anyone activates. Writing only
-- `State.initiative` here left the card's headline clause SHADOWED: the seizer
-- paid 3 echo, the token moved, and the opponent activated first anyway.
--
-- WHICH READING: the seizer is handed the first activation directly rather
-- than being re-asked "who goes first?". Two reasons:
--   1. It restores exactly the pre-D5 behaviour -- the shape every existing
--      spec and the card's printed intent were written against.
--   2. "I go first" is the seizer's only self-serving answer: the opponent was
--      already about to activate, so choosing them changes nothing that 3 echo
--      needed to be spent on.
--
-- ⚠️ S33 STAGE C RETIRED THE THIRD REASON, AND IT WAS THE ONE CARRYING THE
-- WEIGHT. It said this window is SYNCHRONOUS -- that `Actions.begin_activation`
-- calls check_timing_window with no on_done and consumes the result inline, so
-- a nested decision raised from here would be clobbered by
-- Phases._action_activate's re-prompt the instant begin_activation returned,
-- and that honouring the literal "choose" would need "an async window plus a
-- CPS-aware _action_activate". Stage C built exactly those two things. The
-- window now suspends, and `Phases._action_activate` receives the seize through
-- a continuation rather than a return value.
--
-- So the literal reading is no longer BLOCKED, merely not taken -- and the two
-- reasons above are why it is still not taken. If it is ever wanted, it is a new
-- decision type raised from Phases once the seize has been delivered, not from
-- this file.
_swift_resolvers["seize_initiative"] = function(_def, _targets, player_key, trigger_context)
    -- S51 CA-36: through the one writer, so on_initiative_changed fires and the
    -- physical token moves to the seizer. Bidding is a sibling module of the
    -- concatenated script, resolved at call time (bidding.lua defines it), so
    -- it is always present in TTS; the guard only keeps "a resolver never
    -- throws" true for a host that did not load it, and says so loudly.
    if Bidding and Bidding.set_initiative then
        Bidding.set_initiative(player_key, "seize")
    elseif printToAll then
        printToAll("[SpellsSwift] Seize the Initiative: Bidding.set_initiative is not loaded", { 1, 0.3, 0.3 })
    end
    -- Guarded: every live path has State.activation_order (State.init builds
    -- it, the round reset rebuilds it), but a resolver must never throw --
    -- it runs inside the swift window's pcall'd callback.
    if State.activation_order then
        State.activation_order.first_activator = player_key
    end
    if trigger_context then
        trigger_context.initiative_seized = true
        trigger_context.new_initiative = player_key
    end
end

-- =========================================================
-- S78 (D-3 batch 4): Landshift
-- =========================================================
--
--   "As a player declares the first player to activate a unit on that round,
--   choose a husk. Place the chosen husk anywhere within 6 inches of its
--   current position ignoring obstacles."
--
-- Delegated rulings (S78):
--   LS-a  a reaction in the existing `first_activator_declared` window, at
--         EITHER seat: the window's printed responder (the non-initiative
--         seat, Seize the Initiative's) is asked first, then the initiative
--         seat is asked for the cards whose timing says `any_seat` -- see
--         `_first_activator_window` at check_timing_window. Once per window
--         per seat through the existing chain re-check.
--   LS-b  any husk on the table; the destination is answered as a FREE
--         position slot (the engine's target marker, Cataclysmic Blast's
--         wiring -- there is no unit standee to drag). "Within 6 inches of its
--         current position" is the CENTRE's travel (centre-to-centre <= 6"),
--         "ignoring obstacles" means no path test -- but a Place needs ROOM
--         (G30): the FINAL spot is Movement.place_point_ok's three clauses for
--         the husk's base (fully on the battlefield, no unit or other husk
--         under it, no tall / short region). The setup-only husk rules
--         (deployment-zone keep-out, 10" between husks) are not applied: they
--         are Placement's, not a Place's.

---A husk's base radius in inches -- the reading Movement.position_blocked_by_model
---takes for a husk (the standee's when bound, the placement constant otherwise).
---@param husk table
---@return number
function SpellsSwift.husk_radius(husk)
    -- S113: the one reading (Endgame.husk_radius); the body below is its
    -- fallback for a load without Endgame.
    if Endgame and Endgame.husk_radius then
        return Endgame.husk_radius(husk)
    end
    if type(husk) == "table" and husk.guid and husk.guid ~= "" and Movement and Movement.base_radius_of then
        return Movement.base_radius_of(husk)
    end
    return (Placement and Placement.HUSK_BASE_RADIUS) or 0.4
end

SpellsSwift.LANDSHIFT_RANGE_INCHES = 6

---Is `dest` a legal Landshift destination for husk `husk_id` (LS-b)? The ONE
---predicate: the position slot's filter and the resolver both ask it, so a bad
---drop re-prompts instead of casting and then refusing.
---@param husk_id any
---@param dest any {x,y,z} or {x=,y=,z=}
---@return boolean ok
---@return string|nil reason
function SpellsSwift.landshift_destination_ok(husk_id, dest)
    local husk = type(husk_id) == "string" and State.husks and State.husks[husk_id] or nil
    if not husk or type(husk.position) ~= "table" then
        return false, "Landshift: that husk is no longer on the battlefield"
    end
    if type(dest) ~= "table" or Movement.finite_xyz(dest) == nil then
        return false, "Landshift: that is not a point on the battlefield"
    end
    local travel = Movement.to_inches(Movement.distance(husk.position, dest))
    if travel > SpellsSwift.LANDSHIFT_RANGE_INCHES + 0.001 then
        return false, "Landshift: that is more than 6 inches from where the husk stands"
    end
    local ok, why = Movement.place_point_ok(husk_id, dest, { radius = SpellsSwift.husk_radius(husk) })
    if not ok then
        return false, "Landshift: no room for the husk there (" .. tostring(why) .. ")"
    end
    return true, nil
end

---The husk pick's options: every husk with a position, in id order (the list
---must not reshuffle between renders), labelled by the nearest unit -- a seat
---reads "the husk by the Knight", not a coordinate.
---@return table[] { value = husk_id, label }
function SpellsSwift.landshift_husk_options()
    local ids = {}
    for hid, h in pairs(State.husks or {}) do
        if type(h) == "table" and type(h.position) == "table" then
            table.insert(ids, hid)
        end
    end
    table.sort(ids)
    local out = {}
    for i, hid in ipairs(ids) do
        local hpos = State.husks[hid].position
        local best_name, best_d = nil, nil
        for _, u in pairs(State.units or {}) do
            if type(u.position) == "table" then
                local d = Movement.to_inches(Movement.distance(hpos, u.position))
                if not best_d or d < best_d then
                    best_name, best_d = u.card_name, d
                end
            end
        end
        local label = "Husk " .. i
        if best_name then
            label = label .. string.format(' (%.1f" from %s)', best_d, tostring(best_name))
        end
        table.insert(out, { value = hid, label = label })
    end
    return out
end

---S78 F1 (F-2): redraw the husk claim halos -- the per-husk rings are drawn
---at the husk's position, and a Landshift moves a husk without the
---`on_husk_spawned` / `on_husk_removed` events the halos otherwise follow.
---Nil-safe and pcall-guarded: a halo fault never undoes the move.
local function _landshift_refresh_halos()
    if Placement and Placement._refresh_contested_halos then
        pcall(Placement._refresh_contested_halos)
    end
end

---Move the husk: the engine record first, then the physical object the way
---Placement.spawn_husk_at moves one (unlock, setPositionSmooth, re-lock a few
---frames later). The husk's own height is kept.
---@param husk_id string
---@param dest table
local function _landshift_move(husk_id, dest)
    local husk = State.husks[husk_id]
    local dx, _, dz = Movement.xyz(dest)
    local hy = husk.position[2] or husk.position.y or 1
    husk.position = { dx, hy, dz }
    if husk.guid and husk.guid ~= "" and getObjectFromGUID then
        pcall(function()
            local obj = getObjectFromGUID(husk.guid)
            if not obj then
                return
            end
            if obj.setLock then
                obj.setLock(false)
            end
            if obj.setPositionSmooth then
                obj.setPositionSmooth({ dx, hy, dz })
            end
            if Wait and Wait.frames and obj.setLock then
                Wait.frames(function()
                    pcall(function()
                        obj.setLock(true)
                    end)
                    _landshift_refresh_halos()
                end, 30)
            elseif obj.setLock then
                obj.setLock(true)
                _landshift_refresh_halos()
            end
        end)
    end
end

_swift_resolvers["landshift"] = function(_def, targets, _player_key)
    local husk_id, dest = targets and targets[1], targets and targets[2]
    local ok, why = SpellsSwift.landshift_destination_ok(husk_id, dest)
    if not ok then
        if printToAll then
            printToAll(tostring(why) .. " -- the husk stays where it is.", { r = 1, g = 0.6, b = 0.3 })
        end
        return
    end
    _landshift_move(husk_id, dest)
    if printToAll then
        printToAll("[Landshift] the husk is placed at its new spot.", { r = 0.75, g = 0.6, b = 1 })
    end
end

-- Landshift's only definition (the S34 data-only stub was deleted from
-- spells.lua at the S78 merge).
if Spells and Spells.DEFINITIONS then
    Spells.DEFINITIONS["Landshift"] = {
        spell_type = "swift",
        echo_cost = 3,
        effect = "landshift",
        timing = { window = "first_activator_declared", any_seat = true },
        target_slots = {
            {
                kind = "card_name",
                prompt = "Landshift -- which husk?",
                options = function()
                    return SpellsSwift.landshift_husk_options()
                end,
            },
            {
                kind = "position",
                free = true,
                prompt = "Landshift -- the husk's new spot (within 6 inches of where it stands)",
                position_filter = function(dest, answers)
                    return SpellsSwift.landshift_destination_ok(answers and answers[1], dest)
                end,
            },
        },
    }
end

-- =========================================================
-- Phase 2F-2: Attack-reaction resolvers
-- =========================================================

-- Shifting Winds: redirect a ranged attack to a different unit within 6" of original target
_swift_resolvers["redirect_ranged"] = function(_def, targets, _player_key, trigger_context)
    if not targets[1] or not trigger_context then
        return
    end
    local new_target_id = targets[1]
    local original_target_id = trigger_context.target_id
    if not State.units[new_target_id] or not State.units[original_target_id] then
        return
    end

    -- Must be different from original target
    if new_target_id == original_target_id then
        return
    end

    -- New target must be within 6" of original target
    -- is_within takes game INCHES and converts internally (movement.lua:236);
    -- wrapping the argument in to_tts double-converted it. Latent only while
    -- Config.SCALE_FACTOR == 1.
    if not Movement.is_within(original_target_id, new_target_id, 6) then
        return
    end

    -- S126: no range / LoS clause (July 2026 FAQ p23, SHIFTING WINDS: "Does
    -- the new target of the attack have to be within range and LoS from the
    -- attacker? A: No."); the attacker itself is legal ("Can I redirect the
    -- attack to the attacker? A: Yes."). Overrides R-S54-2.
    if not (trigger_context.attacker_id and State.units[trigger_context.attacker_id]) then
        return
    end

    trigger_context.new_target_id = new_target_id
end

-- Rush of Salvation: move an ally to absorb the DAMAGE of an attack.
--
-- S55 / R-S55-1 (owner ruling 2026-10-04): NOT a retarget. The card reads "it
-- absorbs the damage that would be dealt to the defender", so the attack is
-- resolved against the declared defender exactly as declared -- roll vs the
-- defender's DEF, the defender's on-hit reactions, Knockback on the defender,
-- hit tracking keyed to the defender -- and only the damage is reassigned.
-- The resolver therefore answers with `damage_absorber_id` (who bleeds) plus
-- `absorb_for_id` (the defender it ran to), which Actions.perform_attack's
-- damage site reads; `new_target_id` is Shifting Winds' alone from here on.
-- Until S55 this wrote `new_target_id = absorber_id`, so the roll was made
-- against the absorber's DEF and its Counterattack / Riposte fired instead of
-- the defender's.
--
-- S72 A2: ASYNC once the run fires -- it returns true and owns `resolver_done`
-- (Overwatch may answer the run; see the fire below). Every refusal BEFORE the
-- run still returns nothing, so the dispatcher runs the tail itself.
_swift_resolvers["rush_absorb"] = function(_def, targets, player_key, trigger_context, resolver_done)
    if not targets[1] or not trigger_context then
        return
    end
    local absorber_id = targets[1]
    local destination = targets[2]
    -- S55 fix round #8: the CURRENT defender -- after a Shifting Winds answer in
    -- the same window the context carries `new_target_id`, and that is the
    -- unit the ally runs to and absorbs for (mirrors both def filters).
    local defender_id = trigger_context.new_target_id or trigger_context.target_id
    local absorber = State.units[absorber_id]
    if not absorber or not State.units[defender_id] then
        return
    end

    -- Must be owned ally
    if absorber.owner ~= player_key then
        return
    end

    -- "ANOTHER ally may perform a move": the defender cannot absorb its own
    -- attack. Restated from slot 1's candidate_filter per the resolver-side
    -- convention (trial_of_stone's _side_ok) -- S34 fix round [17]: without
    -- it a scripted caller dispatching {defender_id, dest} gave the defender
    -- a free 2xSPD move and a self-redirect. Unreachable from a seat (the
    -- walk's filter refuses the pair), reachable by any driver or bot.
    if absorber_id == defender_id then
        return
    end

    -- S35 5b: "If it DOES [move], it absorbs" -- no destination, no move, and
    -- therefore NO absorb. The old `if destination then` wrap skipped the
    -- move but still fell through to the context write, so a scripted
    -- one-target cast (door 9's full-targets slice, a driver, the bot) bought
    -- a free absorb with no run. Refused here, BEFORE any mutation.
    if not destination then
        return
    end

    -- UNIT BUG (S24 Stage 3): `spd` is in game INCHES but Movement.distance
    -- returns TTS units, so this compared the two directly. It only agrees
    -- while Config.SCALE_FACTOR == 1; any rescale silently changes how far
    -- the absorber may run. Same class as the Martyr's Vexillum mismatch
    -- fixed in legacies.lua this stage.
    local effective_spd = Combat.effective_stat(absorber_id, "spd")
    local max_distance = Movement.to_tts(effective_spd * 2)
    local dist = Movement.distance(absorber.position, destination)
    if dist > max_distance then
        return
    end

    -- Must finish NEARBY the defender -- rim-to-rim (G6).
    --
    -- This was centre-to-centre against a raw 1", which made the card
    -- UNPLAYABLE AT EVERY LEGAL PLACEMENT: base radius is 0.75", so two
    -- standees that are physically TOUCHING already sit 1.5" apart
    -- centre-to-centre. The whole admissible band (centre <= 1") lay inside
    -- base overlap, i.e. inside positions the board cannot even hold. Every
    -- legal drop silently `return`ed -- no redirect, no message, echo spent.
    --
    -- The spec missed it for the same reason the faction fixtures missed
    -- the subtype bug: it used a destination 0.3" from the defender, which
    -- is near-total base overlap rather than a placement a player could
    -- make. Invented geometry, same class as invented card shapes.
    --
    -- One side is a proposed POSITION (the absorber has not moved yet), so
    -- Movement.is_within / Bridge.within_rim -- which take two unit IDs --
    -- cannot express it. Movement.is_within_position (A7) is the primitive
    -- for that shape.
    --
    -- TWO-SIDED: the position is where the ABSORBER's base will stand, so
    -- both radii come off -- the defender's from the unit_id argument, the
    -- absorber's via `extra_radius`. Omitting extra_radius would shrink the
    -- admissible band by ~0.75" and put the card most of the way back to
    -- being unplayable. (is_within_position reads the rim only when Bridge
    -- is loaded; production always has it, and this file's spec requires it.)
    local absorber_radius = Movement.base_radius_of(absorber)
    if not Movement.is_within_position(defender_id, destination, Config.ENGAGEMENT_RANGE, absorber_radius) then
        return
    end

    -- S35 4c: "perform a MOVE with twice its SPD" -- the run is a real move,
    -- so validate it as one. Movement.validate_move composes the clauses the
    -- two checks above cannot see: the LoE tall-terrain path, the model/husk
    -- AND region swept-base path (S60 CA-16), the destination-overlap check
    -- (regions for everyone, models too for a flyer -- S60 CA-19), the
    -- battlefield-bounds clause (S61 CA-1), and the Flying bypass of the PATH.
    -- `max_inches` replaces only the SPD bound. The 2xSPD clause above binds
    -- the CHORD (in TTS units, without validate_move's epsilon); since S80
    -- (CA-15) a blocked chord may be answered by a curve, and it is
    -- validate_move's `max_inches` that bounds the curve's length -- the
    -- binding check for a curved run. Mirrored clause-for-clause in the
    -- def's position_filter, which refuses the same drop with a reason
    -- string instead of this silent pre-mutation return.
    local mv = Movement.validate_move(absorber_id, destination, { max_inches = effective_spd * 2 })
    if not mv.valid then
        return
    end

    -- S63 (CA-22, review lens C): this run fired no on_move_resolved at all,
    -- so an absorber that ran across (or onto) a Hazardous piece took nothing.
    local run_origin = Movement.copy_xyz(absorber.position)
    absorber.position = destination
    -- S80 (CP-i): the standee follows the validated run, curved or the chord.
    if Bridge and Bridge.move_standee_along then
        Bridge.move_standee_along(absorber.guid, destination, mv.path)
    else
        local obj = getObjectFromGUID(absorber.guid)
        if obj then
            obj.setPositionSmooth(destination)
        end
    end

    -- S34 fix round [18], matching the sibling movers (trample_through,
    -- amblis_transposition): the engagement cache must reflect the
    -- post-move board DURING the attack's resolution window, not from the
    -- next unrelated update onward.
    if Engagement and Engagement.update then
        Engagement.update()
    end

    -- The run is a real move ("perform a move with twice its SPD"): the base
    -- swept its path (`traversal = "base"`) -- the witness `path` below, which
    -- is the chord unless the chord was blocked (S80).
    --
    -- S72 A2 (register S-20, the deferred half): ASYNC, and Overwatch answers
    -- the run. Until S72 this fired a bare payload with `reactions = false` and
    -- claimed "SYNC shape -- this resolver cannot wait". Both halves were false:
    -- a swift resolver that returns `true` owns `resolver_done`
    -- (SpellsSwift.resolve_swift_effect), and the swift_reaction slot is already
    -- empty here (State.resolve_decision clears it before the callback). The real
    -- hazard of a sync resolver was the attack chain running on underneath an
    -- Overwatch prompt: Combat.roll_die's plain die_roll raise displaced it, and
    -- its on_refused resumed a SECOND flow via Phases._resume_after_move ->
    -- _prompt_action in the middle of the attack. So the run now takes the
    -- Trample Through shape (effects/spells.lua):
    --   * `continuations` -- the Hazardous tick QUEUES (terrain.lua
    --     queue_hazard_tick) and goes through the 4-arg apply_damage;
    --   * Overwatch raises INLINE during the fire (enqueued, `resumes_flow`), so
    --     the yield stashes `drain_then_tail` -- the tick lands after the
    --     Overwatch chain, never over its prompt -- and
    --     Phases._resume_after_move pops it when the chain ends;
    --   * the yield is taken only while an activation exists AT FIRE TIME: with
    --     none, _resume_after_move would hand the seat off instead of running
    --     the stash. (Written when the attack_declared window opened only inside
    --     Actions.perform_attack. Since S160 it opens for retaliations and
    --     granted attacks too; a declared attack outside any activation -- a
    --     retaliation in the end phase -- is still not known to be reachable,
    --     so the no-activation arm stays the direct-call / driver shape;)
    --   * the stash OWNS THE HAND-OFF (`owns_handoff`, review lens A's B-1): the
    --     activation can end INSIDE the Overwatch chain -- the shot kills a Death
    --     Throes absorber whose AoE kills the attacker -- and a dropped stash
    --     left the swift mid-resolution (echo spent, the card in hand, a leaked
    --     frame, the window open into the next activation). With the mark,
    --     _resume_after_move runs drain_then_tail even then; resolver_done's
    --     chain finds no attacker, cancels the attack and hands off from
    --     _action_attack's own tail -- exactly once.
    -- The ATTACKER cannot hold Overwatch against the run (the active unit is
    -- exhausted from activation start); a second enemy within 6" can.
    local payload = {
        unit_id = absorber_id,
        origin = run_origin,
        destination = Movement.copy_xyz(destination),
        traversal = "base",
        -- S80 (CA-15, CP-g): the validated run, curved when the chord was blocked.
        path = mv.path,
        swift = "Rush of Salvation",
        continuations = {},
    }

    -- One-shot as defence in depth: the drain's own terminal already latches
    -- (events.lua drain_continuations) and the dispatcher's resolver_done is
    -- `once`, so no shipped path calls this twice (review lens C, Stage A,
    -- m06 proved the latch equivalent). The absorb is armed HERE, after the drain: its one
    -- reader is Actions.perform_attack's _after_attack_declared, which runs
    -- only after resolver_done (the window's continuation), so nothing reads it
    -- during the Overwatch shot or the crossing tick. A lethal tick or a lethal
    -- Overwatch shot leaves nobody to absorb: the attack lands on the defender
    -- as if the card had not been played.
    local tail_ran = false
    local function tail()
        if tail_ran then
            return
        end
        tail_ran = true
        if State.units[absorber_id] then
            trigger_context.damage_absorber_id = absorber_id
            trigger_context.absorb_for_id = defender_id
        end
        if resolver_done then
            resolver_done()
        end
    end
    -- Also one-shot: handed to Phases._move_continuation, and re-running it
    -- would re-run every queued continuation (a second crossing tick).
    local drained = false
    local function drain_then_tail()
        if drained then
            return
        end
        drained = true
        Events.drain_continuations(payload.continuations, tail, "on_move_resolved")
    end

    Events.fire("on_move_resolved", payload)
    -- S160 (T2): the attack this answers can be an attack inside a MOVE's
    -- Overwatch chain (the mover's Counterattack against the holder, a granted
    -- attack driven out of turn, and since S257 -- owner, 2026-12-16: "any
    -- attack is an attack" -- the shot itself and a free hit), whose mover's
    -- continuation already sits in the one slot: Phases._yield_nested puts
    -- that outer stash back when this one pops (with the slot empty it is
    -- exactly the old _yield_after_move(..., { owns_handoff = true })). The
    -- fix round dropped an `elseif Phases._yield_after_move` arm kept only for
    -- a source count (spec/s72_rush_overwatch_spec.lua R9): no spec or build
    -- loads this file with a Phases that has _yield_after_move but not
    -- _yield_nested. Fenced by behaviour: spec/s160_round13_engine_spec.lua F1e.
    local yielded = false
    if State.current_activation and Phases and Phases._yield_nested then
        yielded = Phases._yield_nested(drain_then_tail)
    end
    if yielded then
        return true
    end
    drain_then_tail()
    return true
end

-- Brewing Fate: modify ACC by ±3 after attack roll
_swift_resolvers["brewing_fate"] = function(_def, targets, _player_key, trigger_context)
    if not targets[1] or not trigger_context then
        return
    end
    local choice = targets[1]
    if choice == "plus" then
        trigger_context.acc_modifier = (trigger_context.acc_modifier or 0) + 3
    elseif choice == "minus" then
        trigger_context.acc_modifier = (trigger_context.acc_modifier or 0) - 3
    end
end

-- Fortune's Favor: substitute die value after attack roll.
--
-- S34 Stage G -- POSITIONALLY HONEST, matching the def's roll-then-offer
-- slots: targets[1] is the rolled EXTRA die (the roll slot's answer),
-- targets[2] the choice ("original" / "new"). The pre-G shape read targets[1]
-- as "the value the player chose", which no walk could ever have composed.
--
-- Payload-authority (answer_protocol.md §9): the walk's roll branch stashes
-- the engine's own copy of the extra die on trigger_context.extra_die_value,
-- and it outranks the positional answer -- which a driver (or Stage 3's bot)
-- can fabricate. tonumber(targets[1]) is the driver fallback.
_swift_resolvers["fortunes_favor"] = function(_def, targets, _player_key, trigger_context)
    if not trigger_context then
        return
    end
    -- S34 fix round [3] -- consume the stash ON THE WAY IN, before the choice
    -- gate: it lives on the window's SHARED roll_ctx, and door 9's chain
    -- re-check skips the walk when a scripted slice supplies targets, so a
    -- stash this cast left behind would silently replace the die a second
    -- cast's slice names. (A walk CANCELLED after rolling still leaves its
    -- stash -- the resolver never runs on that path -- but a re-walked cast
    -- re-stashes, so only a scripted slice could ever meet it, and this
    -- clear covers every resolved cast including an "original" pick.)
    local stashed = trigger_context.extra_die_value
    trigger_context.extra_die_value = nil
    local choice = targets and targets[2]
    if choice ~= "new" then
        return -- "original" (or absent) = keep the standing result; substitute NOTHING
    end
    local rolled = stashed or tonumber(targets and targets[1])
    if rolled then
        trigger_context.new_die_value = rolled
    end
end

-- Retribution: reflect attack damage back to attacker.
--
-- S28 Stage A3 -- ASYNC. The reflection used to run through a BARE three-arg
-- Combat.apply_damage, which leaves `continuations` unseeded, and every
-- interactive reaction on that pipeline (Persist, Protection, Martyr's
-- Vexillum) refuses to queue onto a channel nobody will drain. So the
-- attacker's own bodyguard silently never got the prompt. (It is not the only
-- bare caller left in the engine -- 48 call sites, several of them splash and
-- aura damage where bare is correct -- but it IS one that a player is meant to
-- be able to answer.)
--
-- BARE apply_damage, NOT _apply_skill_attack_damage. That helper (skills.lua)
-- is for skill ATTACKS: it clears the undo snapshot and tags the damage
-- `source = "attack"` with a `source_context.attack_result`. Neither is right
-- here. Retribution is a reflection, not a swing -- there is no roll to
-- commit and no undo to burn (the responder is not even the active player) --
-- and the `source = "spell"` tag is load-bearing: this window's own timing
-- filter is `ctx.source == "attack"`, so tagging the reflection as an attack
-- would re-open the window on the attacker's owner and two Retributions would
-- volley the hit back and forth. It is the splash/area shape, not the
-- skill-attack shape.
--
-- ⚠️ DISTRACT IS STILL UNREACHABLE FROM HERE, BY DESIGN, and that is not a
-- gap this change should close. _create_distract_handler (templates.lua)
-- requires `payload.source_context.attack_result` to be "hit"/"crit_hit", and
-- the field is omitted precisely because setting it means calling this an
-- attack. Reflected damage is not a hit that Distract could have spoiled.
--
-- Three-arg process_defeat: apply_damage only zeroes HP, and process_defeat is
-- itself async (an on-defeat prompt can suspend it), so the swift's tail has
-- to hang off its completion rather than off the statement after it.
_swift_resolvers["retribution"] = function(_def, _targets, player_key, trigger_context, resolver_done)
    if not trigger_context or not trigger_context.amount then
        return
    end
    local source_unit_id = trigger_context.source_unit_id
    if not source_unit_id or not State.units[source_unit_id] then
        return
    end

    -- ONE terminal, one-shot. `resolve_swift_effect` already wraps the tail in
    -- `once(...)`, but `resolver_done` is documented as possibly nil (a replay
    -- driven by something that is not this dispatcher), and this continuation
    -- is reached from inside the damage drain's pcall -- where a swallowed
    -- throw re-advances the drain and would run the tail again. Guard locally
    -- rather than trusting a caller we do not control.
    local tail_ran = false
    local function finish()
        if tail_ran then
            return
        end
        tail_ran = true
        if resolver_done then
            resolver_done()
        end
    end

    -- S193 (online test, item 4.3): say what is being reflected, BEFORE the
    -- damage pipeline -- a prevention reaction may now hold it on the other
    -- seat's choice, and this line is what tells both seats where it stands.
    -- A resolved fact (the card is spent), so public.
    if printToAll then
        local back_to = State.units[source_unit_id]
        pcall(
            printToAll,
            "Retribution: "
                .. tostring(trigger_context.amount)
                .. " damage back to "
                .. tostring((back_to and back_to.card_name) or source_unit_id),
            { r = 0.75, g = 0.85, b = 1 }
        )
    end
    -- S193 (item 6.13): the same fact in the game log
    if GameLog and GameLog.add then
        local back_to = State.units[source_unit_id]
        pcall(
            GameLog.add,
            "Retribution: "
                .. tostring(trigger_context.amount)
                .. " damage back to "
                .. tostring((back_to and back_to.card_name) or source_unit_id)
        )
    end

    -- Deal same damage back to attacker (source="spell" to prevent recursion)
    -- S166 F1: the caster rides the payload, so the attacker's Empower Spell ("a spell YOU play") does not raise it
    Combat.apply_damage(source_unit_id, trigger_context.amount, {
        source = "spell",
        source_context = { caster = player_key },
    }, function()
        if State.units[source_unit_id] and Combat.check_defeat(source_unit_id) then
            Combat.process_defeat(source_unit_id, nil, finish)
        else
            finish()
        end
    end)

    return true
end

-- Arcane Mirroring: an ally repeats the same 1-AP action or ability.
--
-- S57 / CA-39 (owner rulings R-S57-1, contract G25): the printed text. The
-- resolver is a DISPATCHER over the granted-action prompts -- a mirrored
-- attack is the caster's pick among the ally's legal targets of the same
-- type (it used to be forced at the actor, and resolved here through
-- Combat.roll_die / resolve_attack directly: no on_attack_result, no
-- pre-damage window); a mirrored move is a granted move (leaving-engagement
-- free hits and Overwatch apply); a mirrored ability is LENT to the ally at
-- the level the enemy used (a `provokes_retaliation` skill provokes). S138
-- (owner ruling, FAQ p11): a mirrored RANGED attack by an engaged ally now
-- provokes the §6.6 free hits first, as every granted attack does
-- (Actions.execute_granted_attack -> Actions.ranged_free_hits_then); the gap
-- G25 recorded is closed. The three 1-AP emitters that
-- open the window are perform_attack (actions.lua), _action_move's tail and
-- _action_skill's callback (phases.lua); none of the granted doors the
-- mirror resolves through raise `action_resolved`, so a mirror can never
-- trigger a mirror.
--
-- S28 Stage A4 -- ASYNC, and it was never filed. Everything this card did
-- lived inside Combat.roll_die's callback; the resolver returned nothing, so
-- under A1's contract the dispatcher ran the caller's tail the instant
-- roll_die parked -- the swift reached the discard and fired
-- on_spell_resolved while the die prompt the attack depends on was still on
-- screen. Same defect and same repair as Echo of Sarstan below; only Echo had
-- ever been written down. The shape survives the S57 rewrite: the prompt is
-- now a granted prompt rather than the die, and ownership is the same.
--
-- The EARLY RETURNS below stay synchronous on purpose (they return nothing,
-- not `true`): no prompt has been raised on those paths, so the dispatcher's
-- own tail is exactly right and claiming ownership would strand the caster.
-- Ownership is claimed only by a `return true` reached once a granted prompt
-- helper has been handed the swift's terminal.
--
-- ⚠️ KNOWN COST OF OWNERSHIP, MEASURED S28 A4, NOT FIXED HERE. Taking
-- resolver_done means a THROW anywhere inside the prompt's callback chain
-- (S28: the die callback; since S57: the granted prompt's callback and the
-- doors it drives) -- swallowed by the enclosing State.resolve_decision /
-- set_pending_decision pcall -- leaves
-- the swift with no terminal at all: the card never leaves hand and the
-- resolution stack stays pushed. On the SYNC arm of check_timing_window that
-- is worse than a freeze, because _play_reactive_swift then returns nil, the
-- window reads nil as "not cancelled" and runs its chain re-check, which finds
-- the still-in-hand card and offers it AGAIN. Measured with a deliberately
-- throwing die callback: 7 offers, 6 of them charged (30 echo -> 12), card
-- never discarded; the same probe against the pre-ownership shape gave 1 offer
-- and a clean discard.
--
-- ✅ REPAIRED IN S33 STAGE A2, and the prediction this paragraph used to end on
-- came true in the same session. It said the defect was "unreachable in
-- production TODAY -- this card's window, action_resolved, is a bare two-arg
-- caller" and "becomes reachable the moment that caller is converted". Stage B
-- converted it. Stage A2 landed first for exactly that reason: a nil return from
-- `_play_reactive_swift` now means SUSPENDED rather than "declined", so the
-- chain re-check no longer re-offers a card whose resolver is still running. Ten
-- offers and 20 echo on a fresh probe before the fix; one and one after. Echo of
-- Sarstan below has the freeze half but not the re-offer half: its window,
-- damage_about_to_be_dealt, got a continuation in A3, and on the async arm the
-- chain re-check is reached only from `deliver`, i.e. after the swift is done.
_swift_resolvers["arcane_mirroring"] = function(_def, targets, player_key, trigger_context, resolver_done)
    if not targets[1] or not trigger_context then
        return
    end
    local ally_id = targets[1]
    local ally = State.units[ally_id]
    if not ally or ally.owner ~= player_key then
        return
    end
    -- The slot's own predicate, asked again at resolution (the board can have
    -- changed between the offer and the pick); and the grant needs a live
    -- activation to live in.
    if not Spells.mirror_candidate_ok(ally_id, trigger_context) then
        return
    end
    local act = State.current_activation
    if not act then
        return
    end

    -- S57 / CA-39: the mirror is a GRANTED action on the caster's seat, driven
    -- to completion here. One entry, tagged, pushed onto the ACTOR's activation
    -- (the only list `Spells.consume_granted_action` / the ap_action door read)
    -- and consumed or skipped by the prompt helper before this resolver
    -- completes -- so the active seat's own drain (which runs only at its spell
    -- / skill tails, after this window closes) never finds it. Relentless Surge
    -- (effects/legacies.lua) is the precedent for driving a granted prompt
    -- directly with the swift's terminal as its `continue`. The `skipped =
    -- true` on the ap_action entry hides it from that drain the way Entrap
    -- the Mind's does -- but Entrap routes through _run_granted_ap_action,
    -- whose closers set `closed`; the mirror does not, so
    -- Phases._prompt_mirrored_skill closes the entry itself on every exit
    -- (the ap_action door filters on `closed`, not `skipped`).
    --
    -- The swift's ONE terminal, one-shot. Every exit of the three helpers --
    -- the executed action's callback, Decline, an exhausted re-prompt bound,
    -- a prompt that could not be rendered (on_refused), the ally dying to a
    -- free hit mid-move -- calls `continue` exactly once by their own G1
    -- contract; the latch is for the re-entry the drains open up (a throw
    -- downstream of an inline continuation is swallowed and the drain
    -- re-advances), same reason as every other owned terminal in this file.
    local swift_done_ran = false
    local function finish_swift()
        if swift_done_ran then
            return
        end
        swift_done_ran = true
        -- Review round 1: the granted prompts re-point the movement-range
        -- ring at the ALLY, and the only thing that normally puts it back is
        -- the granted drain's terminal -- which this path never reaches. Same
        -- restore Relentless Surge and Dreadful Command (effects/legacies.lua)
        -- do when they drive a granted prompt directly. pcall'd: it reaches
        -- live TTS userdata and sits between the terminal and resolver_done.
        if State.current_activation and State.current_activation.unit_id and Bridge and Bridge.show_movement_range then
            pcall(Bridge.show_movement_range, State.current_activation.unit_id)
        end
        if resolver_done then
            resolver_done()
        end
    end

    act.granted_actions = act.granted_actions or {}
    local kind = trigger_context.action_type

    if kind == "attack" then
        -- The caster picks any legal target of the SAME attack type (R-S57-1
        -- §2); `attack_type` on the entry narrows _prompt_granted_attack's
        -- painted list to that type. Resolves through execute_granted_attack
        -- -> _resolve_free_attack: the die prompt on the caster's seat,
        -- on_attack_result, the pre-damage window, apply_damage's reactive
        -- continuations, process_defeat, on_attack_resolved{granted = true}.
        local entry = {
            unit_id = ally_id,
            action = "attack",
            attack_type = trigger_context.attack_type,
            mirror = "arcane_mirroring",
            -- The HUD title of the target prompt and the die prompt's reason
            -- (review round 1: both used to read GRANTED ATTACK).
            label = "ARCANE MIRRORING",
            roll_reason = "arcane_mirroring",
        }
        table.insert(act.granted_actions, entry)
        Phases._prompt_granted_attack(entry, finish_swift)
        return true
    elseif kind == "move" then
        -- A granted move, verbatim Relentless Surge: the ally's range ring,
        -- the drag, SPD clamp + validation, leaving-engagement free hits and
        -- Overwatch all apply exactly as they do to every granted move.
        local entry = { unit_id = ally_id, action = "move", mirror = "arcane_mirroring", label = "ARCANE MIRRORING" }
        table.insert(act.granted_actions, entry)
        Phases._prompt_granted_move(entry, finish_swift)
        return true
    elseif kind == "skill" then
        -- LENT (R-S57-1 §3): `lent_skill` is honoured by the two has_skill
        -- gates on the granted-skill path (Actions.execute_granted_ap_action,
        -- APSkills.use_skill_from_grant) for THIS name only, at the level the
        -- enemy used. `skipped = true` keeps the active seat's drain off the
        -- entry (the ap_action door deliberately ignores `skipped`).
        local def = APSkills and APSkills.DEFINITIONS and APSkills.DEFINITIONS[trigger_context.skill_name]
        if not def then
            -- Unreachable: mirror_candidate_ok above already refused an
            -- unknown skill. Kept as the nil-guard for `def.ap_cost` below.
            return
        end
        local entry = {
            unit_id = ally_id,
            action = "ap_action",
            ap_budget = def.ap_cost or 1,
            skipped = true,
            mirror = "arcane_mirroring",
            label = "ARCANE MIRRORING",
            lent_skill = { name = trigger_context.skill_name, level = trigger_context.level or 1 },
        }
        table.insert(act.granted_actions, entry)
        Phases._prompt_mirrored_skill(entry, def, finish_swift)
        return true
    end
    return
end

-- Echo of Sarstan: search deck for basic/elite spell, add to hand, play free.
--
-- S28 Stage A4 -- ASYNC, and the scoping is the SAME fix, not a second one.
-- The nested free cast used to be a three-argument Spells.play_spell with the
-- tail on the next statement, so the free-cast flag was torn down while the
-- free cast was still resolving and the dispatcher discarded the card on top
-- of a live prompt. Fixing that alone would have been a REGRESSION: a 3-arg
-- play_spell short-circuits its own counter-spell window (check_timing_window's
-- §52 guard), and threading the tail through the callback opens that window for
-- real -- so the BLANKET `true` this used to write, which Spells.get_echo_cost
-- reads as "free for everybody", would have priced the OPPONENT's counter-swift
-- at 0 echo. Hence the caster-scoped string form, which get_echo_cost documents
-- and which both channel-side delegating effects (Spell Plunder, Rippling
-- Potential, effects/spells.lua) already use for precisely this reason.
--
-- S28 Stage A5 -- and the SEARCH IS THE PLAYER'S. Until A5 the only way to name
-- a card was `targets[1]`, and from a real seat that is ALWAYS nil (the
-- swift-reaction panel's slot click resolves `{ card_name = <the swift> }` and
-- nothing else -- ui.lua, _on_swift_reaction_slot_click; A3's known gap). So
-- every live Echo fell into the `matches[1]` fallback and cast whichever legal
-- spell happened to sit nearest the top of the deck. `targets[1]` is kept as
-- the SCRIPTED path -- a bot, a spec, a future replay driver -- and the prompt
-- is raised only when nobody named a card.
_swift_resolvers["echo_of_sarstan"] = function(def, targets, player_key, trigger_context, resolver_done)
    local _ = trigger_context
    -- The window Echo itself is standing in. Read off its OWN definition
    -- rather than off `trigger_context`, which is nil on a replayed cast
    -- (Spell Recall, a spec, a bot) while the timing table never is.
    local own_window = def and def.timing and def.timing.window

    -- Search deck for basic or elite spells (channel or swift). DE-DUPED BY
    -- NAME, same rule and same reason as Phases._valid_call_spellbound_cards:
    -- two copies of one spell are interchangeable, and collapsing them frees
    -- picker slots for genuinely different choices. It cannot change what is
    -- reachable -- _remove_from_deck takes the first copy by name either way.
    --
    -- S28 Wave 1 fix 3, clause 1 -- A REACTION NEEDS ITS OWN TRIGGER. The
    -- filter used to test card_type and rank only, so it offered every
    -- reaction swift in the deck no matter which window it belonged to.
    -- Measured from a seat: picking Curse of Lethargy (`enemy_activation_start`)
    -- wrote its debuff onto whatever activation was current -- which during a
    -- defensive Echo can be the CASTER's own -- costing them 1 AP on top of
    -- the 3 echo. Same class as the exclusion Spell Recall carries (task A2).
    --
    -- NOT Spell Recall's rule, though, and the difference is the whole point:
    -- Spell Recall replays a spell on the caster's own turn with nothing
    -- happening, so `SpellsSwift.is_reaction_only` alone is the right test
    -- there. Echo fires INSIDE a `damage_about_to_be_dealt` window, so a swift
    -- from that same window has a live trigger to answer -- a Ward of Valcaris
    -- tutored here registers its prevention before combat.lua fires the damage
    -- pipeline one statement later, which is precisely what the card is for.
    -- Excluding reaction-only swifts wholesale would delete the four cards
    -- Echo exists to fetch and leave a picker of channels it cannot cast.
    local found = Phases._search_deck(player_key, function(card_name)
        local card = CARD_DB and CARD_DB[card_name]
        if not card then
            return false
        end
        if card.card_type ~= "channel" and card.card_type ~= "swift" then
            return false
        end
        if SpellsSwift.is_reaction_only(card_name) then
            local sdef = Spells.DEFINITIONS[card_name]
            local window = sdef and sdef.timing and sdef.timing.window
            if window ~= own_window then
                return false
            end
        end
        local rank = card.rank
        return rank == "basic" or rank == "elite"
    end)
    local seen = {}
    local matches = {}
    for _, name in ipairs(found) do
        if not seen[name] then
            seen[name] = true
            table.insert(matches, name)
        end
    end

    if #matches == 0 then
        -- SYNCHRONOUS: nothing was raised, so the dispatcher still owns the
        -- tail. Do not turn this into `return true` -- see A4's mutation note
        -- on Arcane Mirroring's early returns.
        return
    end

    -- ONE terminal for every asynchronous exit below, latched. Reached from
    -- inside a decision drain's pcall (G7), where a throw downstream is
    -- swallowed and the raiser re-advances; and reachable twice over from the
    -- decision itself, since state.lua can fire `callback` or `on_refused` but
    -- never both.
    local finish_ran = false
    local function finish_swift()
        if finish_ran then
            return
        end
        finish_ran = true
        if resolver_done then
            resolver_done()
        end
    end

    ---Play `chosen` for free.
    ---
    ---Split out of reveal_and_cast (S37) so the whole cast half can be DEFERRED
    ---behind the physical take's completion callback without re-indenting a
    ---hundred lines. Nothing in this body changed; only when it runs did.
    ---@param chosen string A card name already validated against `matches`
    local function cast_for_free(chosen)
        -- Play the spell for free.
        --
        -- SAVE/RESTORE, not set/clear. Free casts nest (an outer Spell Plunder or
        -- Rippling Potential replay can be the reason this activation exists at
        -- all, and both write the same field), so writing `false` afterwards
        -- silently cancelled whatever was already in flight. Stash and hand back.
        --
        -- S28 Wave 1 fix 3: the flag now goes up BEFORE the legality check and
        -- stays up across the target pick, so every exit below has to hand it
        -- back -- hence the latched `restore_free` rather than one line in one
        -- callback. It has to go up first because Spells.can_play_spell prices
        -- the card through Spells.get_echo_cost: checked with the flag down, a
        -- caster short of echo would be told "insufficient echo" for a cast
        -- that is free. The CASTER-SCOPED string form (not a blanket `true`)
        -- is what keeps an opponent's counter-swift priced normally while the
        -- flag is up, which is also why holding it across the pick is safe.
        local activation = State.current_activation
        local saved_free = nil
        local saved_grant = nil
        local restored = false
        -- S266 (OWNER RULING 2026-12-18, triage #6): "Play the revealed spell
        -- without spending echo" -- the revealed spell is played ANYWAY,
        -- including a CHANNEL during the enemy's activation. Done with the
        -- engine's one-cast extra-channel grant (RB p14 "Extra Channels": "...
        -- disregarding the restrictions of when you could normally play a
        -- Channel spell. In this case, the spell does not count toward the
        -- limit of one Channel per activation." -- Spells.extra_channel_holds,
        -- Chaotic Impulse's door). For THIS source only: the payment spends the
        -- grant, and `restore_free` hands back whatever stood before.
        local chosen_card = CARD_DB and CARD_DB[chosen]
        local grant_channel = chosen_card ~= nil and chosen_card.card_type == "channel"
        -- S73 F2 (revB-rules MAJOR-2): the grants this door scopes, as plain
        -- data for a reload inside the nested cast (Spells.open_nested_cast).
        local nested_rec = nil
        local function restore_free()
            if restored then
                return
            end
            restored = true
            Spells.close_cast_tail(nested_rec)
            -- The activation is captured so the restore can only ever write
            -- back to the activation this resolver actually mutated: by the
            -- time a suspended cast completes, State.current_activation may be
            -- a different table (or nil) entirely. Same shape as
            -- spell_plunder / rippling_potential.
            if activation and State.current_activation == activation then
                activation._free_next_spell = saved_free
                if grant_channel then
                    activation._extra_channel_for = saved_grant
                end
            end
        end
        if activation then
            saved_free = activation._free_next_spell
            activation._free_next_spell = player_key
            local saved_rec = { _free_next_spell = saved_free }
            local keys = { "_free_next_spell" }
            if grant_channel then
                saved_grant = activation._extra_channel_for
                activation._extra_channel_for = player_key
                saved_rec._extra_channel_for = saved_grant
                table.insert(keys, "_extra_channel_for")
            end
            nested_rec = Spells.open_nested_cast(activation, player_key, saved_rec, nil, keys)
        end

        -- S28 Wave 1 fix 3, clause 3 -- SAY SO WHEN IT CANNOT BE CAST.
        -- Since S266 a CHANNEL is no longer refused here for timing: the
        -- extra-channel grant above lifts the owner's-activation gate and the
        -- one-channel limit for this one cast (owner ruling 2026-12-18). What
        -- still refuses is everything else Spells.can_play_spell checks (Speak
        -- no Evil, an unimplemented def ...). The card still delivers its first
        -- half ("search... reveal it. Add it to your hand." is printed BEFORE
        -- "Play the revealed spell"), so a card refused here stays in hand, and
        -- the line below says so. Checked HERE rather than left to play_spell's
        -- own check so that an uncastable card never raises a target picker for
        -- nothing.
        local check = Spells.can_play_spell(player_key, chosen)
        if not check.valid then
            restore_free()
            printToAll(
                "[Echo of Sarstan] "
                    .. chosen
                    .. " cannot be played right now ("
                    .. tostring(check.reason or "unknown")
                    .. ") -- it stays in hand.",
                { r = 1, g = 0.7, b = 0.4 }
            )
            finish_swift()
            return
        end

        -- IDENTITY: the tail is the `callback` closure of THIS play_spell call and
        -- of nothing else, which is what makes it impossible for a different spell
        -- to satisfy Echo's wait. The obvious alternative -- listening on the
        -- `on_spell_resolved` EVENT -- is the wrong one and worth naming: that
        -- channel fires for every spell every player resolves, including the
        -- counter-swift the opponent may cast INTO this very window and any nested
        -- cast the free spell makes, and the first of those to land would restore
        -- the flag and complete the swift while Echo's own free cast was still
        -- parked.
        --
        -- One-shot (G7) via finish_swift, which is also the picker's refusal and
        -- decline terminal -- one latch across all of them so the swift can only
        -- ever complete once however it got here.
        local function cast(spell_targets)
            Spells.play_spell(player_key, chosen, spell_targets, function()
                restore_free()
                finish_swift()
            end)
        end

        local chosen_def = Spells.DEFINITIONS[chosen]

        -- The SCRIPTED target slot: a bot, a spec or a replay driver that
        -- already named where the tutored spell goes is answered without a
        -- prompt, exactly as `targets[1]` short-circuits the card picker.
        --
        -- S30 fix round F9. This was `cast({ targets[2] })` unconditionally --
        -- ONE scalar wrapped in a one-element array. For a def with
        -- `target_slots` that array is short by every slot after the first, so
        -- a driver resolving Echo with { "Shatter", "e1", "Scout's Boots" } got
        -- 2 damage and the item KEPT, while a human answering the same card got
        -- both slots: the same card obeying two rules depending on WHO answered.
        -- A slotted def's answers array is FLAT and positional -- exactly what
        -- _walk_target_slots composes -- so forwarding every scripted answer is
        -- the same array the seat path produces. Scoped to `target_slots`: the
        -- one-slot sugar path keeps its historic single-scalar behaviour byte
        -- for byte.
        --
        -- ⚠️ STILL DIVERGENT, DELIBERATELY UNFIXED (booked for the bot delta
        -- register): a driver that supplies FEWER answers than the def has slots
        -- -- { "Shatter", "e1" } for a two-slot Shatter -- still casts short
        -- rather than being prompted for the rest. Pre-seeding the walk with a
        -- partial answer set is NOT a clean change: the walk's answers array is
        -- flat while a slot's arity is variable (`max_targets` may be a FUNCTION
        -- of the earlier answers -- Rites of Healing's ally count is 1 or 3
        -- depending on its mode slot), so a flat prefill cannot be split across
        -- slots unambiguously. Fixing it properly means a per-slot answer
        -- envelope, which is a protocol change, not a fix-round edit.
        if targets[2] then
            if chosen_def and chosen_def.target_slots then
                local scripted = {}
                for i = 2, #targets do
                    table.insert(scripted, targets[i])
                end
                cast(scripted)
                return
            end
            cast({ targets[2] })
            return
        end

        -- S28 Wave 1 fix 3, clause 2 -- ASK WHERE IT LANDS. `spell_targets` was
        -- `targets[2] and {targets[2]} or {}`, and from a seat `targets[2]` is
        -- ALWAYS nil (the swift-reaction panel sends `{ card_name = ... }` and
        -- nothing else). So a tutored Ward of Valcaris was cast at an EMPTY
        -- target list, its resolver returned on `not targets[1]`, and the card
        -- went from deck to discard having done nothing. Same repair, same
        -- picker and same opts shape as Chaotic Impulse's play branch
        -- (effects/legacies.lua) -- including on_refused, without which a
        -- render failure on the target picker strands finish_swift forever.
        --
        -- One set of continuations, whichever picker consumes them.
        --
        -- 🔴 Echo of Sarstan is itself DRAGGABLE, so this picker nests inside an
        -- outer cast whose Bridge.capture_spell_drop is legitimately still
        -- armed. Supplying our own on_cancel is what keeps the walk (and the
        -- single-slot picker) off its DEFAULT abort branch, which would call
        -- Bridge.release_spell_drop and fly the OUTER card home mid-cast — the
        -- reported stranded-card bug with the sign flipped.
        local pick_opts = {
            on_targets = function(picked)
                cast(picked)
            end,
            on_cancel = function()
                -- Cancelled, or nothing legal to point it at. The search
                -- half has already happened and is printed text, so the
                -- card stays in hand; only the cast is abandoned.
                restore_free()
                printToAll(
                    "[Echo of Sarstan] " .. chosen .. " was not cast -- it stays in hand.",
                    { r = 1, g = 0.7, b = 0.4 }
                )
                finish_swift()
            end,
            on_refused = function()
                restore_free()
                finish_swift()
            end,
        }

        -- S30 A2e: prefer the ordered multi-slot spec over the one-slot sugar,
        -- matching Phases._action_spell. A tutored Shatter used to walk no slots
        -- and silently keep the target's item.
        if chosen_def and chosen_def.target_slots then
            Phases._walk_target_slots(player_key, chosen, chosen_def, pick_opts)
            return
        end
        if chosen_def and chosen_def.target_filter then
            Phases._prompt_spell_target(player_key, chosen, chosen_def, pick_opts)
            return
        end

        cast({})
    end

    ---Reveal `chosen`, put it in hand, mirror the take onto the PHYSICAL deck,
    ---and cast it free once that take has actually landed.
    ---
    ---🔴 S37 / CA-44: THE TAKE HAS TO COMPLETE BEFORE THE CAST. This used to be
    ---a logical remove plus `Phases._shuffle_deck` -- a logical-only
    ---Fisher-Yates that left the physical card sitting in the deck box while the
    ---engine handed it to the player, and left the two decks in different
    ---orders besides. A later `Bridge.shuffle_deck` then RE-MINTS the card from
    ---the physical deck while it is still in hand (measured live 2026-09-07: a
    ---3-copy card became 4).
    ---
    ---Echo is the one tutor that cannot simply fire the mirror and walk away,
    ---because it PLAYS the card on the next line. On a failed take the mirror's
    ---own `repair()` has already put the card back in the deck and pulled it out
    ---of hand, so casting it would play a card the player does not hold -- hence
    ---the report, and hence the cast living inside the callback.
    ---@param chosen string A card name already validated against `matches`
    local function reveal_and_cast(chosen)
        local removed = Phases._remove_from_deck(player_key, chosen)
        if not removed then
            -- The deck changed under the prompt (a mid-flight shuffle-in, a
            -- concurrent search). Nothing has been mutated yet, so the only
            -- obligation left is the tail.
            finish_swift()
            return
        end
        table.insert(State.players[player_key].hand, chosen)

        -- The mirror shuffles for us, inside the take's own callback, so the
        -- Phases._shuffle_deck that used to sit here would be redundant work
        -- whose result the resync discards.
        Phases.mirror_deck_takes_to_hand(player_key, { chosen }, function(took)
            if not took then
                -- 🔴 AND THE REVEAL HAS NOT BEEN PRINTED YET, DELIBERATELY. The
                -- pick came out of hidden information, and on this path the card
                -- never reaches the player: the mirror's own repair() has already
                -- put it back in the deck and pulled it out of hand. Announcing
                -- it here would tell the opponent the exact contents of a card
                -- the caster never got -- a hidden-information leak caused
                -- purely by an engine fault. So the beacon lives in the success
                -- branch below, not ahead of the take.
                --
                -- This is also the worst of Echo's three failure outcomes -- the
                -- other two (nothing to find; found but uncastable) at least keep
                -- what they found -- and the only one caused by the engine rather
                -- than by a game fact, so it says what it cost.
                printToAll(
                    "[Echo of Sarstan] "
                        .. player_key
                        .. "'s search could not be completed -- the card stays in the deck, nothing is cast, "
                        .. "and the echo for Echo of Sarstan is spent.",
                    { r = 1, g = 0.7, b = 0.4 }
                )
                finish_swift()
                return
            end
            -- "...and REVEAL it" is printed text, and the pick came out of hidden
            -- information: without a beacon the opponent has no way to know what
            -- was taken. Same shape as Call Spellbound's reveal line.
            printToAll(
                "[Echo of Sarstan] " .. player_key .. " reveals " .. chosen .. ".",
                { r = 0.6, g = 0.9, b = 0.7 }
            )
            -- 🔴 GUARDED, AND THE GUARD IS LOAD-BEARING. This callback runs
            -- INSIDE Phases.mirror_deck_takes_to_hand's own `pcall` around the
            -- take (phases.lua), so a throw out of the cast is SWALLOWED there
            -- rather than reaching the drain -- and `finish_swift` would never
            -- run, leaving the resolution stack pushed, the Echo card stuck in
            -- hand and on_spell_resolved silent. That is the freeze G1 exists to
            -- prevent, and it is a hazard the pre-S37 inline cast did not have
            -- (its throw propagated). Completing the swift is the correct answer
            -- to a broken cast: the search half already happened and is printed.
            -- S138 fix round: the free cast holds its card out of the hand
            -- (Spells.hold_cast_card) and its door scopes `_free_next_spell`
            -- under a nested record; a throw strands both, so the catch closes
            -- every tail the cast opened -- the card back in hand, the flag put
            -- back -- as Runefold's catch does (Spells.drop_cast_tails_after).
            local tails_before = #Spells._open_tails
            local ok_cast, cast_err = pcall(cast_for_free, chosen)
            if not ok_cast then
                Spells.drop_cast_tails_after(tails_before)
                printToAll(
                    "[Echo of Sarstan] the free cast of " .. chosen .. " failed: " .. tostring(cast_err),
                    { r = 1, g = 0.5, b = 0.5 }
                )
                finish_swift()
            end
        end)
    end

    -- The SCRIPTED path: a caller that already named a legal card is answered
    -- without a prompt. Keeps the bot/spec/replay drivers working, and keeps
    -- every pre-A5 spec's `targets = { <card>, <target> }` shape meaningful.
    if targets[1] then
        for _, m in ipairs(matches) do
            if m == targets[1] then
                reveal_and_cast(targets[1])
                return true
            end
        end
    end

    -- ASK. G4: the shared, PAGINATING card-pick panel (UI_Decision.
    -- _show_card_pick_panel + CARD_PICK_TYPES via ui.lua's
    -- _show_echo_of_sarstan), never the discard picker -- that one truncates at
    -- six, and a constructed deck can hold more than six distinct basic/elite
    -- spells, so truncating here would make a legal choice unofferable.
    --
    -- The decision type is the EFFECT name, matching every other effect-raised
    -- picker in the engine (call_the_fallen, liastrum_transmuter,
    -- relentless_surge, dreadful_command, soul_tethering).
    State.set_pending_decision({
        type = "echo_of_sarstan",
        player_key = player_key,
        context = {
            card_name = "Echo of Sarstan",
            matches = matches,
        },
        -- G1 / A1: this resolver OWNS resolver_done from here down, so a prompt
        -- that cannot be rendered must still complete the swift -- otherwise
        -- the resolution stack stays pushed, the Echo card never leaves hand
        -- and on_spell_resolved never fires. A silent freeze, which is exactly
        -- what on_refused exists to prevent (a blocked continuation is advanced
        -- EXACTLY once, docs/architecture/engine_contracts.md). Nothing has
        -- been mutated at this point, so there is no residue to unwind.
        on_refused = function()
            finish_swift()
        end,
        callback = function(choice)
            local card_name = type(choice) == "table" and choice.card_name or nil
            local valid = false
            if card_name then
                for _, m in ipairs(matches) do
                    if m == card_name then
                        valid = true
                        break
                    end
                end
            end
            if not valid then
                -- DECLINE (btn1 sends the bare string "decline"), or a payload
                -- naming something that was never offered. Nothing has been
                -- removed from the deck, revealed into hand or spent: the whole
                -- search is upstream of the first mutation, deliberately, so
                -- backing out costs the player nothing beyond the echo the
                -- DISPATCHER already charged for Echo of Sarstan itself -- which
                -- is outside this resolver's reach (see _play_reactive_swift's
                -- deduction) and is equally unrefundable on the #matches == 0
                -- path above.
                printToAll("[Echo of Sarstan] " .. player_key .. " declines the search.", { r = 1, g = 0.7, b = 0.4 })
                finish_swift()
                return
            end
            reveal_and_cast(card_name)
        end,
    })

    return true
end

-- Back for More: deploy Fallen unit from discard at enemy's position, equip enemy's relic
_swift_resolvers["back_for_more"] = function(_def, targets, player_key, trigger_context)
    local card_name = targets and targets[1]
    if not card_name then
        return
    end

    -- Validate Fallen unit in own discard. "Fallen" is a SUBTYPE, never a
    -- faction (G5): the previous `string.find(card.faction, "Fallen")`
    -- matched the FACTION "Legion of the Fallen", so any Legion unit in the
    -- discard could be redeployed by this spell.
    local card = CARD_DB and CARD_DB[card_name]
    if not card or (card.card_type ~= "unit" and card.card_type ~= "seeker") then
        return
    end
    if not EffectRegistry.card_has_subtype(card, "Fallen") then
        return
    end

    -- S126: the unit's echo is SPENT. July 2026 FAQ p16, BACK FOR MORE: "Q: Do
    -- I still have to spend echo to play the unit? A: Yes." Checked before any
    -- mutation; a seat that cannot pay plays nothing (the slot's card_filter
    -- already hid such a unit from a seat). The deploy below stays `free`: the
    -- payment is this line, the Dimension Breach shape.
    local unit_cost = card.echo_cost or 0
    if (State.players[player_key].echo or 0) < unit_cost then
        if printToAll then
            printToAll(
                "[Back for More] " .. tostring(card_name) .. " costs " .. tostring(unit_cost) .. " echo -- not enough.",
                { r = 1, g = 0.7, b = 0.4 }
            )
        end
        return
    end

    -- Remove from discard
    local discard = State.players[player_key].discard
    local found = false
    for i, c in ipairs(discard) do
        if c == card_name then
            table.remove(discard, i)
            found = true
            break
        end
    end
    if not found then
        return
    end
    State.players[player_key].echo = State.players[player_key].echo - unit_cost -- S126 (FAQ p16)

    -- Deploy at enemy position (from trigger context)
    local position = trigger_context and trigger_context.position or { 0, 1, 0 }
    -- S62 (register B-17): the defeated enemy's point is legal for ITS base;
    -- the summoned base (headless radius -- no standee yet) may be wider, so
    -- the deploy point is the nearest point fully on the battlefield (§14.5
    -- Place: "the owner places it at the nearest valid point" -- there is no
    -- seat pick to re-ask here). Models and husks at that point are not
    -- judged (the enemy just vacated it; a wider base could still clip a
    -- neighbour -- recorded).
    if Movement and Movement.nearest_in_bounds then
        position = Movement.nearest_in_bounds(position, Spells._unclaimed_base_radius())
    end
    -- card_source = "discard": the removal above was the LOGICAL discard
    -- list; the physical card is still lying on the discard pile.
    --
    -- 🔴 S51 / CA-45: THE PHYSICAL RELIC DOCK WAITS FOR THE CARD BIND. A merged
    -- discard pile is a Deck object, so the summoned card comes out through
    -- takeObject and `unit.card_guid` is written on a LATER frame. Docking
    -- straight after `_deploy_unit` returned found no anchor card and left the
    -- relic on the dead unit's dock. So the engine transfer below stays
    -- synchronous (relic counting for the win check must never wait on a
    -- frame) and only `Bridge.attach_relic_to_unit` is queued until
    -- `on_card_bound` has answered. A loose card or a hand take binds
    -- synchronously -- `on_card_bound` then fires INSIDE `_deploy_unit`, before
    -- anything is queued, and a queued dock runs at once.
    local new_id = nil
    local bind = { done = false, queued = {} }
    local function dock(relic_guid, att_name)
        local unit = new_id and State.units[new_id]
        if not unit then
            -- The new unit left play while the take was in flight. Its own
            -- defeat ran the relic branch over the binding the equip wrote,
            -- so there is nothing left here to move.
            return
        end
        -- S51 fix round (F4): the relic must STILL be this unit's. Something
        -- may have taken it off during the take window (an unequip, a second
        -- transfer); docking then would drag a card the unit no longer carries
        -- under its card and re-stamp `relic_card_guid` onto it. Held = the
        -- name is in `attachments` at an index whose bound card is this relic
        -- or unbound.
        local still_held = false
        for i, n in ipairs(unit.attachments or {}) do
            if n == att_name then
                local bound = unit.attachment_guids and unit.attachment_guids[i]
                if bound == nil or bound == "" or bound == relic_guid then
                    still_held = true
                    break
                end
            end
        end
        if not still_held then
            return
        end
        -- Called on success AND on failure: the bridge's engine-side half
        -- (relic_card_guid, the positional binding) is independent of
        -- physical-move success by its own contract, and on a failed bind its
        -- no-card guard prints the one amber "move it manually" line.
        if Bridge and Bridge.attach_relic_to_unit then
            Bridge.attach_relic_to_unit(relic_guid, new_id)
        end
    end
    -- Success or failure is not branched on here: `dock` behaves correctly
    -- for both (see its comment), and what matters is only that the bind has
    -- RESOLVED, so the dock can no longer race it.
    local function on_card_bound()
        if bind.done then
            return
        end
        bind.done = true
        local queued = bind.queued
        bind.queued = {}
        for _, entry in ipairs(queued) do
            dock(entry.guid, entry.name)
        end
    end
    local function dock_when_bound(relic_guid, att_name)
        if bind.done then
            dock(relic_guid, att_name)
        else
            table.insert(bind.queued, { guid = relic_guid, name = att_name })
        end
    end
    new_id = Spells._deploy_unit(player_key, card_name, position, {
        free = true,
        card_source = "discard",
        on_card_bound = on_card_bound,
    })

    -- 🔴 S32 Stage B: THE RELIC IS TRANSFERRED, NOT COPIED.
    --
    -- This ran as a bare two-arg `equip_attachment(new_id, att_name)` and left
    -- the relic ON THE DYING UNIT as well. That was inert only because the
    -- `enemy_defeated` emitter was bare and this resolver could never run; the
    -- moment it does, `_after_defeat_window` (combat.lua) reaches its relic
    -- branch one statement later, finds the relic still in `unit.attachments`,
    -- spawns a HUSK for it, pushes its name to the bottom of `State.relic_deck`
    -- and physically returns the card. The relic then exists twice -- once on
    -- the new bearer, once claimable out of the deck -- which also breaks the
    -- relic-dominance win check.
    --
    -- RULED BY THE SESSION OWNER 2026-08-17: a relic that is TAKEN was never
    -- DROPPED, so §11's Losing Relics sequence does not run at all. Taking the
    -- name off `unit.attachments` here is the whole implementation of that
    -- ruling -- no husk, no deck return, no -10 to the owner, and the relic's
    -- echo cost is not part of the killer's mastery award, because every one of
    -- those reads `unit.attachments` downstream of this window.
    --
    -- 🔴 EQUIP FIRST, UNEQUIP ONLY ON SUCCESS -- the S31 Call to Arms shape.
    -- `equip_attachment` genuinely refuses (Clumsy, no free slot), and a caller
    -- that discards that return has taken the relic off the dying unit and given
    -- it to nobody -- with the defeat sequence no longer sending it anywhere
    -- either, the card is DESTROYED. In that order the failure is inert: nothing
    -- moved, and the ordinary husk-and-deck sequence runs exactly as it would
    -- have without this card.
    --
    -- THE INDEX IS RE-READ FROM THE LIVE LIST each time rather than taken from
    -- `trigger_context.attachments`. That table is the array `unit.attachments`
    -- pointed at when the window opened; `unequip_attachment` REPLACES the
    -- unit's array rather than mutating it, so iteration here stays stable while
    -- the live positions shift underneath -- and the GUID lookup is positional.
    if new_id and trigger_context and trigger_context.attachments then
        local dead_id = trigger_context.unit_id
        for _, att_name in ipairs(trigger_context.attachments) do
            local att_data = CARD_DB and CARD_DB[att_name]
            if att_data and att_data.card_type == "relic" then
                local dead_unit = dead_id and State.units[dead_id]
                local live_index = nil
                for i, n in ipairs((dead_unit and dead_unit.attachments) or {}) do
                    if n == att_name then
                        live_index = i
                        break
                    end
                end
                -- 🔴 THE LIVE LIST IS THE AUTHORITY, AND A MISSING INDEX MEANS
                -- SKIP — not "equip anyway". Found by the S32 review round, and
                -- it was a blocker rather than a tidy-up.
                --
                -- `check_timing_window` re-checks the SAME window after a
                -- reaction resolves, with the SAME `context` — and
                -- `trigger_context.attachments` is the array `unit.attachments`
                -- pointed at when the window opened. `unequip_attachment`
                -- REPLACES that array rather than mutating it, so the stale list
                -- still names a relic that has already left. A second copy of
                -- Back for More (two of an elite card is a legal deck) therefore
                -- found `live_index == nil`, fell back to `unit.relic_card_guid`
                -- (which nothing clears), equipped the relic onto a SECOND unit,
                -- and skipped the unequip because only the unequip was guarded on
                -- the index. Measured: two units holding one relic, one physical
                -- card docked twice, and `Endgame.check_win_conditions` — which
                -- counts relics by walking `unit.attachments` over State.units —
                -- seeing 2 where 1 exists. That decides who WINS.
                if dead_unit and live_index then
                    -- The binding, read BEFORE anything moves. Binding first and
                    -- the legacy `relic_card_guid` field second, which is the
                    -- precedence combat.lua's own relic branch uses and for the
                    -- same reason: the field is written in exactly one place
                    -- while the binding is what the relic-moving paths maintain.
                    local relic_guid = nil
                    if EffectRegistry.attachment_guid then
                        relic_guid = EffectRegistry.attachment_guid(dead_unit, live_index)
                    end
                    if relic_guid == "" then
                        relic_guid = nil
                    end
                    if not relic_guid then
                        relic_guid = dead_unit.relic_card_guid
                    end
                    if relic_guid == "" then
                        relic_guid = nil
                    end

                    -- S43 / CA-50: `transfer` on BOTH calls. The relic moves
                    -- from the dying bearer to the new one and is neither played
                    -- nor destroyed -- the equip is the receiving half and the
                    -- unequip below it, guarded by `if equipped then`, is the
                    -- GIVING half of that same move. It is not a rollback:
                    -- nothing is being undone, the relic is taken off the dead
                    -- bearer precisely because the new one has just accepted it.
                    -- (The S43 census said `rollback` here; S43 fix round 1
                    -- corrected it to match what the code does.)
                    --
                    -- Both reasons are INERT at runtime -- a relic is gated out
                    -- inside both emitters -- and are passed so Stage D's
                    -- source-scan fence can demand the right word at EVERY call
                    -- site, not merely some word.
                    local equipped, reason =
                        EffectRegistry.equip_attachment(new_id, att_name, relic_guid, { reason = "transfer" })
                    if equipped then
                        EffectRegistry.unequip_attachment_at(dead_id, live_index, att_name, { reason = "transfer" })
                        -- S126: July 2026 FAQ p16, BACK FOR MORE: "Q: Does
                        -- equipping a relic with this spell grant mastery? A:
                        -- Yes." -- the relic-claim award (RB: +10). The defeated
                        -- owner's side of the S32 "taken, never dropped" ruling
                        -- is unchanged (the FAQ does not answer it).
                        local me = State.players[player_key]
                        if me then
                            me.mastery = (me.mastery or 0) + Config.RELIC_CLAIM_MASTERY_BONUS
                            if printToAll then
                                printToAll(
                                    "[Back for More] "
                                        .. tostring(card_name)
                                        .. " equips "
                                        .. tostring(att_name)
                                        .. ": +"
                                        .. tostring(Config.RELIC_CLAIM_MASTERY_BONUS)
                                        .. " mastery.",
                                    { 1, 0.85, 0.3 }
                                )
                            end
                        end
                        -- Slide the physical card under the new bearer. Without
                        -- this the engine says the relic moved while the card is
                        -- still parked on a dock whose unit is about to leave the
                        -- table -- and nothing downstream will move it, because
                        -- the branch that would have is the one this transfer
                        -- just switched off. S51 / CA-45: queued behind the
                        -- summoned card's bind (see `dock_when_bound` above).
                        if relic_guid and Bridge and Bridge.attach_relic_to_unit then
                            dock_when_bound(relic_guid, att_name)
                        else
                            -- 🔴 SAY IT, because switching off the defeat's relic
                            -- branch also switched off the only place that used
                            -- to. An UNBOUND relic -- no `attachment_guids` entry
                            -- and no `relic_card_guid` -- is reachable: the
                            -- Everkeep Reliquary swap leaves both absent when the
                            -- display card's GUID was never discovered, and every
                            -- relic equipped before the S27 binding existed is in
                            -- that state. `_after_defeat_window` prints a loud
                            -- "return it to the deck by hand" for exactly this
                            -- case; with the transfer taken, that branch no longer
                            -- runs, and the card would sit on a dead unit's dock
                            -- for the rest of the game with nothing said. Found by
                            -- the S32 review: Back for More turned a DIAGNOSED
                            -- strand into a silent one.
                            if printToAll then
                                printToAll(
                                    "[Back for More] "
                                        .. tostring(att_name)
                                        .. " moved to "
                                        .. tostring(card_name)
                                        .. " in the engine, but no card GUID was recorded for it -- "
                                        .. "the physical relic is still on the defeated unit's dock. "
                                        .. "Move it by hand.",
                                    { r = 1, g = 0.7, b = 0.3 }
                                )
                            end
                            -- S92 (RP-10): raised as a desync, NOT scanned
                            -- (ruling: see the s92 report -- the defeated
                            -- unit's dock anchor is not captured on this path
                            -- and a relic is GUID-moved everywhere else).
                            if State.note_attention then
                                State.note_attention({
                                    source = "Back for More",
                                    card = att_name,
                                    seat = player_key,
                                    class = "desync",
                                    believed = "equipped to "
                                        .. tostring(card_name)
                                        .. "; its card is on the dead unit's dock",
                                })
                            end
                        end
                    elseif printToAll then
                        printToAll(
                            "[Back for More] "
                                .. tostring(card_name)
                                .. " cannot take "
                                .. tostring(att_name)
                                .. " ("
                                .. tostring(reason or "unknown")
                                .. ") -- the relic drops as usual.",
                            { r = 1, g = 0.7, b = 0.4 }
                        )
                    end
                end
            end
        end
    end
end

-- Counter spell: cancellation handled by check_timing_window returning {cancelled=true}
_swift_resolvers["counter_spell"] = function() end

-- Reversion: cancel + return cancelled spell to hand at activation end
_swift_resolvers["reversion"] = function(_def, targets)
    local cancelled_card_name = targets and targets[1]
    local cancelled_card_owner = targets and targets[2]
    if not cancelled_card_name or not cancelled_card_owner then
        return
    end

    Spells.arm_activation_effect("reversion", { card_name = cancelled_card_name, owner = cancelled_card_owner })
end

-- S69 (D-23) builder. data = {card_name, owner} -- no target_id, so a
-- rehydrate never drops it for a missing unit. An on_activation_end handler
-- (priority 3, before the Spells cleanup at 4) that returns the card and then
-- tears ITSELF down (record, handler, VM-list entry). Pre-S69 it was never in
-- Spells._activation_effects; it is listed now so Spells.reset and a
-- rehydrate treat it like every other record. The cleanup cannot pre-empt it:
-- it runs later in the same pass, and Events.fire iterates a sorted copy, so
-- even an Events.off from an earlier handler would not stop this one.
Spells._effect_base_sid["reversion"] = function(d)
    return "reversion_return:" .. tostring(d.card_name)
end
---Move the cancelled spell from its owner's discard back to hand (once; a
---card no longer in discard, or an unknown seat, is a no-op).
---S318 (triage7 M26): `held` -- the cast door already took the card out of the
---discard (Spells.hold_reverted_card: it was never "placed in the discard
---pile"); it goes straight to the hand.
---@param owner string
---@param card_name string
---@param held boolean|nil
local function _reversion_return(owner, card_name, held)
    local p = State.players[owner]
    if not p or type(p.discard) ~= "table" then
        return
    end
    if held and type(p.hand) == "table" then
        table.insert(p.hand, card_name)
        if printToAll then
            printToAll(
                tostring(card_name) .. " returns to " .. tostring(p.color or owner) .. "'s hand (Reversion)",
                { r = 1, g = 0.8, b = 0.4 }
            )
        end
        return
    end
    for i, c in ipairs(p.discard) do
        if c == card_name then
            table.remove(p.discard, i)
            table.insert(p.hand, card_name)
            -- S279 (faults7 #13): the return was silent; words only
            if printToAll then
                printToAll(
                    tostring(card_name) .. " returns to " .. tostring(p.color or owner) .. "'s hand (Reversion)",
                    { r = 1, g = 0.8, b = 0.4 }
                )
            end
            break
        end
    end
end

Spells._effect_builders["reversion"] = function(rec)
    local cancelled_card_name = rec.data.card_name
    local cancelled_card_owner = rec.data.owner
    Events.on("on_activation_end", function()
        _reversion_return(cancelled_card_owner, cancelled_card_name, rec.data.held)
        Spells.drop_activation_effect(rec.sid)
    end, {
        source_id = rec.sid,
        priority = 3, -- before Spells cleanup at 4
    })
end

-- S69 ADJ-6: the record DROPPED without its handler running -- the
-- activation ended without on_activation_end (State.end_activation_if_active
-- -> Spells.abandon_activation_effects), or a reload with no live activation.
-- "At the end of this activation" has still happened, so the card returns
-- now. The caller has already Events.off'd and forgotten the sid and empties
-- the list, so this does NOT call drop_activation_effect.
Spells._effect_abandon["reversion"] = function(rec)
    local d = rec.data or {}
    _reversion_return(d.owner, d.card_name, d.held)
end

-- Resonant Guard: prevent X damage (X = spell card count in discard), gain X echo
_swift_resolvers["resonant_guard"] = function(_def, targets, player_key)
    if not targets[1] then
        return
    end
    local target_id = targets[1]
    if not State.units[target_id] then
        return
    end

    -- Count spell cards (channel + swift) in player's discard
    local spell_count = 0
    for _, c in ipairs(State.players[player_key].discard) do
        local card = CARD_DB and CARD_DB[c]
        if card and (card.card_type == "channel" or card.card_type == "swift") then
            spell_count = spell_count + 1
        end
    end

    if spell_count <= 0 then
        return
    end

    -- Register one-shot prevention handler
    Spells.arm_activation_effect("resonant_guard", { target_id = target_id, spell_count = spell_count })

    -- Gain echo equal to spell count. A PLAYER-level clause: a Mystic
    -- Reverberation replay repeats only the prevention on the substitute (S73
    -- F2, owner ruling -- the replay is not a cast; Spells.is_replaying).
    if not (Spells.is_replaying and Spells.is_replaying()) then
        State.players[player_key].echo = State.players[player_key].echo + spell_count
        -- S312 (triage6 L2b): the gain is public; say it ("<seat> gains N echo", the echo-gain line's shape)
        if printToAll then
            local p = State.players[player_key]
            printToAll(
                "[Resonant Guard] "
                    .. tostring((p and p.color) or player_key)
                    .. " gains "
                    .. tostring(spell_count)
                    .. " echo (X = "
                    .. tostring(spell_count)
                    .. " spell cards in the discard pile).",
                { r = 0.7, g = 0.85, b = 1 }
            )
        end
    end
end

-- S69 (D-23) builder. data = {target_id, spell_count} -- X fixed at cast time.
-- One-shot, like prevent_damage. The echo gain is State already and is not
-- re-applied by a rehydrate.
Spells._effect_base_sid["resonant_guard"] = function(d)
    return "resonant_guard:" .. tostring(d.target_id) .. ":" .. tostring(d.spell_count)
end
Spells._effect_builders["resonant_guard"] = function(rec)
    local target_id = rec.data.target_id
    local spell_count = rec.data.spell_count
    Events.on("on_damage_about_to_be_dealt", function(payload)
        if payload.target_id ~= target_id then
            return
        end
        -- S198: not spent on Relentless damage (a ward, as prevent_damage above).
        if payload.relentless then
            return
        end
        local reduced = math.min(payload.amount, spell_count)
        payload.amount = payload.amount - reduced
        Spells.drop_activation_effect(rec.sid)
    end, {
        source_id = rec.sid,
        priority = 2,
        relentless_beaten = true, -- owner's ruling 2026-12-10 (Combat.relentless_lost)
    })
end

-- Price of Devotion: sacrifice one ally to save another from lethal damage + heal 5
-- Price of Devotion. Printed: "As an ally would suffer lethal damage, choose
-- another ally within 6 inches to be defeated. Prevent the damage that would be
-- dealt to the original target, and it recovers 5 health."
--
-- 🔴 S33 STAGE D -- IT NOW PREVENTS, WHICH IS WHAT THE CARD SAYS. Its window,
-- `ally_lethal_damage`, used to fire three lines AFTER `cur.health` was written,
-- so there was nothing left to prevent and the resolver simulated it by
-- restoring the captured pre-damage health. Stage D hoisted the fire above the
-- write, and `combat.lua`'s latch now skips the write entirely when this flag is
-- set -- reusing the same `on_damage_prevented` teardown the fully-prevented
-- branch above it already uses, rather than inventing a second notion of
-- "prevented" that handlers would have to learn separately.
--
-- ⚠️ THE HEALTH RESTORE IS KEPT, AND CALLING IT "DEAD" WAS WRONG TWICE OVER.
-- An earlier draft said "IS NOT DEAD CODE", the S33 review said it WAS dead, and
-- the S33 mutation round settled it: DELETING the line is green, but replacing
-- it with a bogus constant turns two specs red -- so it EXECUTES on every
-- resolution and merely happens to write the value that is already there.
-- "Unreached" and "has no observable effect on the shipped path" are different
-- claims, and only the second one was ever true. That distinction is exactly
-- what hid the payload-trust problem the clamp below now closes.
--
-- It stays for one reason only, and it is a fence rather than a feature: this
-- resolver cannot see which arm invoked it, and a future emitter that fires the
-- window AFTER writing health (which is what combat.lua itself did until S33
-- Stage D moved the fire) would otherwise leave the "saved" ally on 5 health
-- instead of its own. Restoring first and recovering second makes the outcome
-- identical either way. No test can distinguish the two paths today, which is
-- exactly what makes the honest label worth writing down.
-- S35 STAGE A — ASYNC ON THE DEFEAT (the sacrifice_heal/retribution template).
-- The old resolver defeated the sacrifice with a BARE 2-arg `process_defeat`,
-- so `async_ok` was false: no continuations channel for an on-defeat handler
-- to defer through, and the `enemy_defeated` window fired as the
-- fire-and-forget 2-arg call the §52 guard short-circuits — Back for More
-- could never respond to a sacrifice. The swift's tail also ran underneath
-- the still-unwinding defeat. Now the resolver owns `resolver_done`, hands
-- `finish` to `process_defeat` and returns true; an active-unit sacrifice no
-- longer strands either — combat.lua's activation teardown runs inside the
-- defeat, and the cast tails' `_handoff_if_activation_ended` catches the nil.
--
-- ORDER RULING (session owner, S35 Stage A — writes-first / defeat-last,
-- matching the S34 sacrifice_heal ruling above): prevention flag + restore +
-- recover 5 all land BEFORE the sacrifice's defeat is processed. The printed
-- sentence order ("…to be defeated. Prevent… recovers 5") is about choosing
-- the cost, not about sequencing reactions — and defeat-first is measurably
-- wrong here: a Death Throes sacrifice would splash the saved ally at its
-- UNWRITTEN pre-restore health (killing it outright at the margin), or have
-- the splash erased by a restore that rewinds past it. Writes-first means the
-- splash lands on top of the healed value — the physically ordered outcome.
_swift_resolvers["price_of_devotion"] = function(_def, targets, player_key, trigger_context, resolver_done)
    local saved_unit_id = targets and targets[1]
    local sacrifice_unit_id = targets and targets[2]
    local pre_damage_health = targets and targets[3]
    if not saved_unit_id or not sacrifice_unit_id then
        return
    end

    local saved = State.units[saved_unit_id]
    local sacrifice = State.units[sacrifice_unit_id]
    if not saved or not sacrifice then
        return
    end

    -- S198: Relentless damage "cannot be prevented" ("Prevent the damage..."). The window does not
    -- offer the card (SpellsSwift.relentless_blocks); a scripted answer is refused here, before any
    -- write, so no ally is sacrificed for nothing.
    if type(trigger_context) == "table" and trigger_context.relentless then
        return
    end

    -- Both must be owned by the player
    if saved.owner ~= player_key or sacrifice.owner ~= player_key then
        return
    end

    -- Must be different units
    if saved_unit_id == sacrifice_unit_id then
        return
    end

    -- Sacrifice must be within 6" of saved unit
    -- See the note at the Shifting Winds check above: is_within takes inches,
    -- so to_tts here double-converted the range.
    if not Movement.is_within(saved_unit_id, sacrifice_unit_id, 6) then
        return
    end

    -- Prevent the damage (the card's own words). Read by combat.lua's
    -- `_after_lethal_window` latch, which owns the health write.
    if trigger_context then
        trigger_context.damage_prevented = true
    end

    -- NO health restore here (S72, review lens A MAJOR-1). The lethal damage
    -- is never written while this window is open -- combat.lua's
    -- `_after_lethal_window` latch owns the write and `damage_prevented` above
    -- suppresses it -- so the saved unit is ALREADY at its pre-damage value when
    -- this resolver runs. The write this block used to make (S33 made it read
    -- the engine's `pre_damage_health` instead of the decision payload's
    -- `targets[3]`, so a scripted answer could not set an ally's health) was a
    -- no-op in every ordinary case and harmful in exactly one: a change made
    -- DURING the window -- Griza's own Soul Sacrifice payment when she is the
    -- saved ally -- was rewound, and she cast the card for free. The slot's
    -- number (`pre_damage_health`) stays a display value only; nothing reads it
    -- as a target.
    local _ = pre_damage_health

    -- S126: the sacrifice's defeat FIRST, the heal after it. July 2026 FAQ p32,
    -- PRICE OF DEVOTION + DEATH THROES: "Follow-up Question: Does Death Throes
    -- trigger before or after the first unit recovers health? A: Before."
    -- (overrides the S35 Stage A order ruling "recover 5 ... BEFORE the
    -- sacrifice's defeat", the doc block above). The same FAQ entry: "would
    -- Price of Devotion also prevent the damage from Death Throes ...? A: No."
    -- -- so a Death Throes splash can still defeat the saved ally first, and
    -- then there is nobody to heal. The heal is a spell heal (S72 S4).
    -- (Defeat processing, then the heal -- see above.)
    -- ONE terminal, one-shot — the sacrifice_heal/retribution guard, for the
    -- same reason: this continuation is reached from inside the defeat drain's
    -- pcall, where a swallowed throw re-advances the drain and would run the
    -- tail again, and `resolver_done` is documented as possibly nil.
    local tail_ran = false
    local function finish()
        if tail_ran then
            return
        end
        tail_ran = true
        if resolver_done then
            resolver_done()
        end
    end
    Combat.process_defeat(sacrifice_unit_id, nil, function()
        if State.units[saved_unit_id] then
            Combat.recover_health(saved_unit_id, 5, { source = "spell" })
        end
        finish()
    end)
    return true
end

-- Drown in Oblivion: random discard from opponent's hand; if spell type, opponent loses 2 echo
_swift_resolvers["drown_in_oblivion"] = function(_def, _targets, player_key)
    local opponent = (player_key == "player1") and "player2" or "player1"
    local opp_hand = State.players[opponent].hand

    if #opp_hand == 0 then
        return
    end

    -- Random discard
    local idx = math.random(1, #opp_hand)
    local discarded = table.remove(opp_hand, idx)
    table.insert(State.players[opponent].discard, discarded)

    Events.fire("on_card_discarded", {
        player_key = opponent,
        card_name = discarded,
        source = "drown_in_oblivion",
    })

    -- If discarded card is a spell type, opponent loses 2 echo
    local card = CARD_DB and CARD_DB[discarded]
    if card and (card.card_type == "channel" or card.card_type == "swift") then
        State.players[opponent].echo = math.max(0, State.players[opponent].echo - 2)
    end
end

-- Enforce Balance: discard from opponent until their hand ≤ player's hand
--
-- S79 F1 (delegated ruling EB-a): "An opponent MUST DISCARD one card at a time
-- until they have the same number of cards in hand as you." The opponent
-- discards -- so the OPPONENT chooses which card, one `enforce_balance_discard`
-- prompt per card at their seat. Contrast Drown in Oblivion, whose text says
-- "discard a RANDOM card"; this one does not, and until S79 F1 the resolver
-- discarded randomly (and moved no physical card at all). Mandatory: Auto,
-- junk, a refused render or a name no longer held takes the first sorted card;
-- a bot opponent is never prompted (since S93 a driven bot's hook,
-- SpellsSwift.bot_enforce_discard, names the card, else the first sorted),
-- and neither is a hand
-- holding one distinct name (no choice) or a caller with no completion (a spec
-- driving the resolver bare): both take the first sorted. The count is read
-- live at every step.
--
-- EB-b (S79): "you" is the caster's hand WITHOUT the card being cast -- it
-- was played, so it is no longer in hand by the rules (game_rules 7.3). One
-- copy is left out when present; until S79 the opponent kept one card more.
-- S138: the cast door now takes that copy out of the hand itself while it
-- resolves (Spells.hold_cast_card), so caster_count leaves nothing else out.
-- S93 (Stage 3 M6, ruling M6-ctl-2): a BOT opponent's discard asks the bot's
-- hook, `fun(player_key, names: string[], remaining: number): string|nil`,
-- installed by bot.lua (nil-safe: this file never reads Bot). Asked only for a
-- seat the bot loop answers (State.bot_answers); an undriven bot seat, an
-- absent / throwing hook or a name not in `names` keeps the first sorted.
SpellsSwift.bot_enforce_discard = nil

---The bot opponent's discard, or nil for "keep the first sorted".
---@param player_key string
---@param names string[] the distinct names in hand, sorted
---@param remaining number cards still to discard
---@return string|nil
function SpellsSwift._bot_enforce_pick(player_key, names, remaining)
    if not (State.bot_answers and State.bot_answers(player_key)) then
        return nil
    end
    if type(SpellsSwift.bot_enforce_discard) ~= "function" then
        return nil
    end
    local ok, pick = pcall(SpellsSwift.bot_enforce_discard, player_key, names, remaining)
    if not ok then
        return nil
    end
    for _, n in ipairs(names) do
        if n == pick then
            return n
        end
    end
    return nil
end

_swift_resolvers["enforce_balance"] = function(_def, _targets, player_key, _trigger_context, resolver_done)
    local opponent = (player_key == "player1") and "player2" or "player1"
    if not (State.players[player_key] and State.players[opponent]) then
        return
    end
    local finished = false
    local function finish()
        if finished then
            return
        end
        finished = true
        if resolver_done then
            resolver_done()
        end
    end
    local function names_in_hand()
        local seen, out = {}, {}
        for _, c in ipairs(State.players[opponent].hand) do
            if not seen[c] then
                seen[c] = true
                table.insert(out, c)
            end
        end
        table.sort(out)
        return out
    end
    local function discard_one(name)
        local hand = State.players[opponent].hand
        for i, c in ipairs(hand) do
            if c == name then
                table.remove(hand, i)
                table.insert(State.players[opponent].discard, c)
                Events.fire("on_card_discarded", {
                    player_key = opponent,
                    card_name = c,
                    source = "enforce_balance",
                })
                if Bridge and Bridge.discard_hand_card_by_name then
                    pcall(Bridge.discard_hand_card_by_name, opponent, c)
                end
                return true
            end
        end
        return false
    end
    local function caster_count()
        local n = #State.players[player_key].hand
        -- S138: the cast copy is already out of the hand while it resolves
        -- (Spells.hold_cast_card) -- leave nothing else out. The subtraction
        -- below stays for a resolver driven bare, with no cast door.
        if Spells.held_copies and Spells.held_copies(player_key, "Enforce Balance") > 0 then
            return n
        end
        for _, c in ipairs(State.players[player_key].hand) do
            if c == "Enforce Balance" then
                return n - 1
            end
        end
        return n
    end
    local step
    step = function()
        if #State.players[opponent].hand <= caster_count() then
            finish()
            return
        end
        local names = names_in_hand()
        local function take(choice)
            local fresh = names_in_hand()
            local ok = false
            for _, n in ipairs(fresh) do
                if n == choice then
                    ok = true
                    break
                end
            end
            if not ok then
                choice = fresh[1]
            end
            if not choice or not discard_one(choice) then
                finish()
                return
            end
            step()
        end
        -- S152: a REMOTE opponent is asked like a human (State.bot_picks).
        if #names <= 1 or not resolver_done or (State.bot_picks and State.bot_picks(opponent)) then
            -- S93 (M6-ctl-2): a driven bot opponent's hook, else the first sorted.
            local pick = nil
            if #names > 1 and State.bot_picks and State.bot_picks(opponent) then
                pick = SpellsSwift._bot_enforce_pick(opponent, names, #State.players[opponent].hand - caster_count())
            end
            take(pick or names[1])
            return
        end
        local entries = {}
        for _, n in ipairs(names) do
            table.insert(entries, { name = n, label = n })
        end
        State.set_pending_decision({
            type = "enforce_balance_discard",
            player_key = opponent,
            -- The cast's only chain back: a displacing raise must still settle it.
            refuse_on_clobber = true,
            context = {
                card_name = "Enforce Balance",
                remaining = #State.players[opponent].hand - caster_count(),
                entries = entries,
            },
            on_refused = function()
                take(names[1])
            end,
            callback = function(choice)
                take(type(choice) == "table" and choice.card_name or nil)
            end,
        })
    end
    step()
    return true
end

-- =========================================================
-- Reactive swift timing framework
-- =========================================================

-- Phase 2H-48: continuation-passing across nested timing windows.
-- Every CPS boundary wraps its continuation in once() so that the
-- synchronous test path (where set_pending_decision fires the callback
-- inline via _decision_auto_resolver) cannot double-fire the outer
-- continuation if a re-entrant inner call also resolves synchronously.
local function once(fn)
    local fired = false
    return function(...)
        if fired then
            return
        end
        fired = true
        return fn(...)
    end
end

-- =========================================================
-- Spell Immunity gate for swift spells (S25 Stage E, gap 7)
-- =========================================================

---Swift effects whose targets belong to a NESTED Spells.play_spell rather than
---to the swift itself. Echo of Sarstan searches the deck, puts a spell in hand
---and casts it with `targets[2]`; that nested cast reaches the gate under the
---name of the spell actually resolving, so walking the same targets here would
---ask the defender TWICE and title the first prompt after the wrapper. Same
---rule and same reason as Spells.DELEGATING_TARGET_EFFECTS on the channel
---side -- kept local because that table is keyed by channel effect names and
---lives in a file this one does not own.
---@type table<string, boolean>
local _DELEGATING_SWIFT_EFFECTS = {
    echo_of_sarstan = true, -- [1] card name searched out of the deck, [2] the replayed spell's target
}

---Run the Spell Immunity walk over a swift's targets, then dispatch.
---
---VOID-OR-INTACT, never compacted. Every one of the 23 swift resolvers reads
---its targets POSITIONALLY -- {source, beneficiary, amount}, {absorber,
---destination}, {saved, sacrifice, pre_damage_health}, {choice_string} -- and
---not one of them iterates a variable-length victim list. Handing back
---_filter_immune_targets's COMPACTED `kept` array would shift every slot after
---an ignorer and silently re-point the effect at the wrong thing, so this gate
---never passes `kept`: it either hands the resolver the ORIGINAL array
---untouched, or, if anybody ignored, voids the effect entirely (on_ready(nil))
---exactly as Spells.ANCHOR_TARGET_EFFECTS does on the channel side.
---
---That is also the rule. "Must ignore the ENTIRE effect (including being a
---reference point)" (game_rules.md:530), and a multi-slot swift's other slots
---ARE reference points: an ignoring sacrifice cannot be sacrificed, so the
---ally it would have saved is not saved either. The neighbouring clause,
---"multi-target spells continue for other targets", has no swift it can apply
---to -- no swift damages or heals a list.
---
---SYNCHRONOUS unless a target actually has the skill: _filter_immune_targets
---suspends only when it raises a prompt, so a swift cast with no immune target
---still completes inside this call and the callers that read
---Spells.play_spell's RETURN VALUE (rather than passing a callback) are
---unchanged. Only a genuinely immune target takes the nil-return branch.
---
---🔴 NOT FOLDABLE INTO `Spells.gate_channel_immunity`, and S28 Stage F looked.
---That gate's flat-list branch hands the resolver `_filter_immune_targets`'s
---COMPACTED `kept` array, which is the one thing this function exists to never
---do: every swift resolver reads its slots BY INDEX, so an ignorer in slot 1
---would silently promote slot 2 into its place -- sacrifice_heal would damage
---the beneficiary and try to heal the amount. Nor is the channel gate's ANCHOR
---branch a substitute: membership there is keyed by CHANNEL effect names, and
---adding all 23 swift effects to `Spells.ANCHOR_TARGET_EFFECTS` would make the
---"anchor" concept mean two different things in one table. Void-or-intact is
---the swift rule, unconditionally, and it is only one branch.
---
---The shared part -- the chat line -- is `Spells._announce_ignorers`, and that
---is shared. `_gate_aoe_victims` (effects/spells.lua) carries the same warning
---for its own, different, reason.
---S133: swift effects that act on an ATTACK, whose attacker is asked too.
---July 2026 FAQ, SPELL IMMUNITY + SHIFTING WINDS: "Q: Can Shifting Winds
---redirect an attack performed by a unit with Spell Immunity? A: No, unless
---the unit with Spell Immunity allows it." SPELL IMMUNITY + BREWING FATE: "Q:
---Can Brewing Fate modify an attack performed by a unit with Spell Immunity?
---A: No, unless the unit with Spell Immunity allows it." SPELL IMMUNITY +
---DISEMBODY: "Q: If an enemy with the Spell Immunity ability scores a hit
---against an ally, can I play the Disembody spell to make that hit become a
---graze? A: No, unless the unit with Spell Immunity allows it." The attacker
---is no target of these cards, so the target walk never asked it; the window's
---`attacker_id` is walked FIRST (the same `spell_immunity` prompt, "allow" =
---the spell resolves), and an ignoring attacker voids the swift.
---@type table<string, boolean>
local _ATTACKER_IMMUNE_EFFECTS = {
    redirect_ranged = true, -- Shifting Winds
    brewing_fate = true, -- Brewing Fate
    graze_and_move = true, -- Disembody
    -- S164 (agent bridge round 15, review12b B2): "deal that same amount of damage back to the attacker" -- the
    -- attacker is no target of Retribution, and Spell Immunity reads "Whenever a spell would affect this unit, it
    -- may ignore that spell" (FAQ SPELL IMMUNITY: "Is the unit with Spell Immunity still affected? A: No, unless
    -- they choose to be affected"). The window's attacker is `source_unit_id` (combat.lua damage_suffered).
    retribution = true,
    -- S164: "Choose an enemy that is being activated. That enemy loses 1 AP." / "... cannot perform attacks": the
    -- activating enemy is affected without a target slot (the resolvers write State.current_activation)
    curse_of_lethargy = true,
    dreadheart_presence = true,
    -- S208: "Choose an enemy that is being activated. During this activation, that enemy cannot use action
    -- abilities and spells cannot be played." Ignored by the enemy, the whole spell is ignored (no ban).
    speak_no_evil = true,
    -- S235 (owner ruling 2026-12-10, "Why wouldn't they?"): Fortune's Favor's extra die changes the roll of an attack
    -- performed by the attacker, as Brewing Fate's ACC change does (FAQ SPELL IMMUNITY + BREWING FATE).
    fortunes_favor = true,
}

---S235 (owner ruling 2026-12-10): no-target swifts that also affect the attack's DEFENDER (the window's
---`target_id`), asked after the attacker. Disembody: "treat that hit as a graze ... that ally may perform a move" --
---the caster's own ally is affected too, so its Spell Immunity is offered even though the caster is its owner.
---@type table<string, boolean>
local _DEFENDER_IMMUNE_EFFECTS = {
    graze_and_move = true, -- Disembody
}

---S164: the unit a no-target swift of `_ATTACKER_IMMUNE_EFFECTS` affects, from its window's context.
---@param def table
---@param trigger_context table|nil
---@return string|nil
local function _affected_unit(def, trigger_context)
    local tc = type(trigger_context) == "table" and trigger_context or {}
    if def.effect == "retribution" then
        return tc.source_unit_id or tc.attacker_id
    end
    if def.effect == "curse_of_lethargy" or def.effect == "dreadheart_presence" or def.effect == "speak_no_evil" then
        local act = State.current_activation
        return (act and act.unit_id) or tc.unit_id
    end
    return tc.attacker_id
end
SpellsSwift._affected_unit = _affected_unit

---@param def table Spell definition; read for `effect` only
---@param spell_name string Card name -- what the prompt is titled with
---@param targets table Raw positional target array
---@param on_ready fun(dispatch_targets: table|nil) nil = voided; runs EXACTLY once
---@param trigger_context table|nil S133: the window's context (its `attacker_id`)
local function _gate_swift_immunity(def, spell_name, targets, on_ready, trigger_context)
    if not (Spells and Spells._filter_immune_targets) or (def and _DELEGATING_SWIFT_EFFECTS[def.effect]) then
        on_ready(targets)
        return
    end
    -- One-shot. _filter_immune_targets already answers exactly once, but this
    -- continuation is reached from INSIDE State.resolve_decision's pcall, where
    -- a throw further downstream is swallowed and the raiser re-advanced --
    -- the same re-entry that makes combat.lua's `tail_ran` guards necessary.
    local ran = false
    local function walk_targets()
        Spells._filter_immune_targets(targets, spell_name, function(_kept, ignored)
            if ran then
                return
            end
            ran = true
            if #ignored > 0 then
                Spells._announce_ignorers(ignored, spell_name)
                on_ready(nil)
                return
            end
            on_ready(targets)
        end)
    end
    -- S133: the attacker first (see _ATTACKER_IMMUNE_EFFECTS). A Shifting Winds
    -- redirect onto the attacker itself (FAQ p23: "Can I redirect the attack to
    -- the attacker? A: Yes.") is already in `targets`, so it is asked once.
    -- S235: then the defender, for `_DEFENDER_IMMUNE_EFFECTS` (Disembody's ally). Each unit once: one already in
    -- `targets`, or named twice, is not asked again here.
    local extra = {}
    local function add_extra(uid)
        if type(uid) ~= "string" or not State.units[uid] then
            return
        end
        for _, t in ipairs(targets or {}) do
            if t == uid then
                return
            end
        end
        for _, e in ipairs(extra) do
            if e == uid then
                return
            end
        end
        extra[#extra + 1] = uid
    end
    if def and _ATTACKER_IMMUNE_EFFECTS[def.effect] then
        add_extra(_affected_unit(def, trigger_context))
    end
    if def and _DEFENDER_IMMUNE_EFFECTS[def.effect] and type(trigger_context) == "table" then
        add_extra(trigger_context.target_id)
    end
    if #extra == 0 or not Spells.check_spell_immunity then
        walk_targets()
        return
    end
    local i = 0
    local function ask_next()
        i = i + 1
        local uid = extra[i]
        if uid == nil then
            walk_targets()
            return
        end
        local asked = false
        Spells.check_spell_immunity(uid, spell_name, function(immune)
            if asked or ran then
                return
            end
            asked = true
            if immune then
                ran = true
                Spells._announce_ignorers({ uid }, spell_name)
                on_ready(nil)
                return
            end
            ask_next()
        end)
    end
    ask_next()
end

-- Exported for the replay callers that dispatch a swift WITHOUT going through
-- Spells.play_spell -- today that is effects/skills.lua's Spell Recall (S28
-- Stage A, task A2). They must not use the channel walk in Spells.play_spell's
-- `finish`: it hands back _filter_immune_targets's COMPACTED `kept`, and a
-- swift resolver reads its slots by index (see the disjointness note on
-- _swift_resolvers above). Reusing this is also how the fifth transcription of
-- the walk was avoided. S28 Stage F then folded the two channel-side copies into
-- Spells.gate_channel_immunity and left this one standing on purpose -- the
-- reason is at the head of _gate_swift_immunity above.
SpellsSwift.gate_swift_immunity = _gate_swift_immunity

-- =========================================================
-- The ONE swift dispatch point (S28 Stage A)
-- =========================================================

---Dispatch a swift effect and run the caller's tail exactly once.
---
---Both swift dispatchers -- the reactive emitter in _play_reactive_swift and
---the proactive branch of the Spells.play_spell override -- route through here.
---Before S28 they each called `_swift_resolvers[def.effect]` inline and ran
---`close_out()` on the next statement, so a resolver that suspended on player
---input had its caller's tail run underneath it: the card reached the discard
---and on_spell_resolved fired while the resolver was still parked on a prompt.
---There was no completion channel at all.
---
---`on_complete` is one-shot. A resolver that both returns `true` AND calls
---`resolver_done` -- or one whose downstream throw is swallowed by
---State.resolve_decision's pcall and re-advances the raiser -- must not
---double-pop the resolution stack or double-discard the card. Same guard class
---as combat.lua's `tail_ran` latches (docs/architecture/engine_contracts.md).
---
---A MISSING resolver still completes. "No resolver" is a content gap, not a
---reason to strand the caster mid-cast with the card stuck in hand and the
---resolution stack still pushed.
---@param def table Spell definition; read for `effect` only
---@param card_name string Card name -- used only for the diagnostic message
---@param targets table Positional target array, already gated for immunity
---@param player_key string Caster (proactive) or responder (reactive)
---@param trigger_context table|nil Triggering event context; nil on proactive casts
---@param on_complete fun() The caller's tail; runs EXACTLY once
function SpellsSwift.resolve_swift_effect(def, card_name, targets, player_key, trigger_context, on_complete)
    -- 🔴 S32 STAGE D: WHILE A REACTION-ONLY SWIFT IS RESOLVING, ITS OWN WINDOW
    -- IS BY DEFINITION OPEN.
    --
    -- `check_timing_window` already holds the window open across the prompt,
    -- which covers the seat answering it. This covers the OTHER asker, and it is
    -- the one that matters: Echo of Sarstan calls `Spells.can_play_spell` from
    -- inside its own resolver on the swift it just tutored, and that swift
    -- belongs to Echo's window by Echo's own deck filter. Setting it HERE rather
    -- than only at the window means every legitimate dispatch is covered --
    -- Spell Recall's replay, a spec driving this dispatcher directly, and Stage
    -- 3's bot -- instead of only the one path that happens to go through the
    -- prompt. It opens no new door: nothing reaches this function without a
    -- dispatch decision having already been made.
    --
    -- Save/restore, and RESTORED FROM `resolver_done`, not one statement after
    -- the call: an async resolver (one that returns true) is still resolving
    -- when this function returns, and Echo is exactly such a resolver.
    local reaction_window = def and def.timing and def.timing.window
    if reaction_window and not SpellsSwift.is_reaction_only(card_name) then
        reaction_window = nil
    end
    local saved_open_reaction = _open_reaction
    if reaction_window then
        _open_reaction = {
            window = reaction_window,
            responder = player_key,
            -- Carried so a nested proactive cast out of this resolver (Echo of
            -- Sarstan is the one) can be handed the trigger it is answering.
            -- Falls back to the enclosing window's context when this dispatch
            -- had none of its own, which is exactly the Echo case.
            context = trigger_context or (saved_open_reaction and saved_open_reaction.context),
        }
    end
    local resolver_done = once(function()
        if reaction_window then
            _open_reaction = saved_open_reaction
        end
        if on_complete then
            on_complete()
        end
    end)

    local resolver = def and _swift_resolvers[def.effect]
    if not resolver then
        printToAll(
            "[Engine] No swift resolver for: " .. card_name .. " (effect: " .. tostring(def and def.effect) .. ")",
            "Orange"
        )
        resolver_done()
        return
    end

    local is_async = resolver(def, targets, player_key, trigger_context, resolver_done)
    if is_async ~= true then
        resolver_done()
    end
end

---S295 (g055p2 / g049p1): the price of a swift played IN RESPONSE in a reaction window. A scoped free cast
---(Runefold Acquisition, Liastrum Transmuter, Spell Plunder, Rippling Potential, Echo of Sarstan ...) holds
---`_free_next_spell = <caster>` across its nested Spells.play_spell, and that includes the live counter window the
---nested cast opens -- so the caster's OWN counter-counter (Runefold Ward against the opponent's Neutralizing Ward)
---was priced, offered and charged at 0. The flag names the free card's caster, never a reaction it answers with:
---it is lowered for this read and handed back unconditionally (as Legacies' discounted_cost does).
---@param responder string
---@param card_name string
---@return number
function SpellsSwift.reaction_cost(responder, card_name)
    local act = State.current_activation
    local saved_free = act and act._free_next_spell
    if act then
        act._free_next_spell = nil
    end
    local ok, cost = pcall(Spells.get_echo_cost, responder, card_name)
    if act then
        act._free_next_spell = saved_free
    end
    if not ok then
        error(cost, 0)
    end
    return cost
end

---Play a reactive swift inline (bypasses Spells.play_spell to avoid re-entrant wrapper).
---Hybrid API: if on_done is nil, returns {cancelled=boolean} synchronously
---(legacy callers); if on_done is provided, the result is delivered via
---on_done({cancelled=boolean}) exactly once.
---@param responder string Player key of the responding player
---@param card_name string Swift spell name
---@param targets table Target list for the resolver
---@param trigger_context table Context from the triggering event
---@param on_done? fun(result: table) Continuation; receives {cancelled=boolean}
---@return table|nil {cancelled=boolean} when sync, nil when suspended
local function _play_reactive_swift(responder, card_name, targets, trigger_context, on_done)
    local sync_result = nil
    local function deliver(result)
        sync_result = result
        if on_done then
            on_done(result)
        end
    end

    local def = Spells.DEFINITIONS[card_name]
    if not def then
        deliver({ cancelled = false })
        return sync_result
    end
    -- S276: the responder's walk held in front of a die roll or a deck look (check_timing_window's pick_opts).
    local held_walk = Phases and Phases.has_deferred_walk and Phases.has_deferred_walk(targets)

    -- Pay the cost (S72, RP-11): echo, or Soul Sacrifice's health -- the one
    -- seam all three casting paths share (Spells.pay_cast_cost). It answers
    -- synchronously unless it raises `soul_sacrifice`, which it does only for a
    -- CPS caller (`on_done`); everything after the payment waits in `proceed`.
    -- A shortfall is delivered exactly as the old deduct_echo failure was.
    local cost = SpellsSwift.reaction_cost(responder, card_name)

    local function proceed()
        -- S276 fix round (A-B1): paid -- the held record no longer reads as a cast being paid for.
        if held_walk then
            Phases.mark_deferred_paid(targets)
        end
        -- Set activation flags (reactive swifts don't set channel_played).
        -- R28-c (S79): only for the activation's OWN seat -- a reaction the
        -- other seat plays is not "a spell you played this activation" for
        -- the active unit's Spell Strike (Spells.caster_owns_activation).
        if State.current_activation and Spells.caster_owns_activation(responder) then
            State.current_activation.spell_played = true
        end
        -- SS-a (S79 F1): the per-seat record, unconditionally.
        Spells.mark_spell_played(responder)
        -- S113 (play-test K): say it when a reaction answers a SPELL (the
        -- spell_play window: a counter). It is decided off the HUD (a bot's
        -- silently, BOT3-ctl-8), and nothing printed that it was played -- a
        -- countered Entrap the Mind read as "spent, did nothing". Scoped to the
        -- spell windows on purpose: the damage wards keep S85 BOT3-ctl-9's "no
        -- line names the bot's card" (their effect is visible on the damage).
        -- S199 fix round (F8): why the price paid was raised (nil without Disruptor).
        local cost_note = Spells.disruptor_note(responder, card_name, cost)
        if printToAll and type(trigger_context) == "table" and type(trigger_context.card_name) == "string" then
            local seat = (Bridge and Bridge.seat_word and Bridge.seat_word(responder)) or tostring(responder)
            printToAll(
                seat
                    .. " plays "
                    .. tostring(card_name)
                    .. " in response to "
                    .. trigger_context.card_name
                    .. (cost_note and (" (" .. cost_note .. ")") or "")
                    .. ".",
                { r = 0.75, g = 0.85, b = 1 }
            )
        end
        -- S74 (register S-21): a Focus seat's reactive swift spends the
        -- discount it was priced with -- after the payment, as the channel door.
        Spells.consume_spell_focus(responder)

        -- Fire spell played event
        Events.fire("on_spell_played", {
            player_key = responder,
            card_name = card_name,
            card_type = "swift",
            targets = targets,
            reactive = true,
            cost_note = cost_note,
        })

        -- Push onto resolution stack. S72 S1: the frame is the per-cast record.
        local frame = {
            type = "swift",
            source_id = card_name,
            context = Spells.cast_frame_context(responder, card_name, cost, { trigger = trigger_context }),
        }
        ResolutionStack.push(frame)

        -- S73 F3 (owner ruling: the pre-resolution reload hole): the swift is
        -- PAID, so its tail record opens here -- before its own (nested)
        -- counter window, the Spell Immunity walk and the resolver -- and
        -- `close_out` REUSES it. Only the card's pile is settled on a reload;
        -- the interrupted action's resume is untouched.
        local tail = Spells.open_cast_tail({
            player_key = responder,
            card_name = card_name,
            from_hand = true,
            pile = "discard",
            pile_owner = responder,
            source = "reactive_swift",
        })
        -- S138 (owner ruling, round 7 U-13): out of the hand while it resolves.
        Spells.hold_cast_card(tail)

        local function after_counter(counter_result)
            local spell_cancelled = counter_result and counter_result.cancelled or false

            local triggering_cancelled = false

            -- Fire spell resolved ASYNC (S24 Stage 8 remediation).
            --
            -- Warding Insight listens on on_spell_resolved and defers onto
            -- data.continuations. A BARE fire returns immediately, so the tail
            -- below moved the card and delivered the result one statement after the
            -- prompt went up -- and the caller's own tail then clobbered the prompt.
            -- Warding Insight's trigger set (_PREVENTION_EFFECTS) is entirely
            -- swift-typed, so THIS emitter and the proactive one below are the only
            -- ones that can ever reach it: converting spells.lua's channel emitter
            -- did nothing for it, because SpellsSwift monkey-patches
            -- Spells.play_spell and diverts every swift away from that path.
            local tail_ran = false
            -- S73 fix round: this terminal's plain-data record is `tail`, open
            -- since the swift was paid (S73 F3, above).
            local function post_resolved()
                if tail_ran then
                    return
                end
                tail_ran = true
                Spells.close_cast_tail(tail)

                -- Move card from hand to discard (S138: Spells.take_cast_card)
                Spells.take_cast_card(tail, responder, card_name)
                table.insert(State.players[responder].discard, card_name)
                Events.fire("on_card_discarded", {
                    player_key = responder,
                    card_name = card_name,
                    source = "reactive_swift",
                    -- S236 (owner's ruling): a cancelled (countered) swift's card is discarded (Cursed Resolve pays)
                    cancelled = spell_cancelled and true or nil,
                })
                -- S318 (triage7 M26): a Reversion-cancelled card leaves the discard again at once
                if spell_cancelled then
                    Spells.hold_reverted_card(card_name)
                end

                -- S223: Expropriate cancels the triggering spell only "if you do" (the banish happened): its resolver
                -- marks the window's context (JonruSpells), read here after it ran.
                local cancels = triggering_cancelled
                if
                    not cancels
                    and type(trigger_context) == "table"
                    and type(trigger_context._expropriated) == "table"
                    and trigger_context._expropriated.by == responder
                then
                    cancels = true
                end
                -- S223: this swift itself cancelled (by Expropriate): its after-cancel step (which refuses a
                -- reaction's replay, and says so) runs before the window hears the result.
                if spell_cancelled and Spells.after_cancel_here(responder, card_name) then
                    Spells.run_after_cancel(responder, card_name, responder, function()
                        deliver({ cancelled = cancels })
                    end)
                    return
                end
                deliver({ cancelled = cancels })
            end

            -- S73: what the resolver was actually handed; nil until dispatch.
            local dispatched = nil
            local function close_out()
                -- Pop from resolution stack
                ResolutionStack.pop()

                -- S72 S3: the printed cost and the healed ids, off this cast's frame.
                --
                -- S73 (the replay seam): `cancelled` -- until now this emitter
                -- carried NO such key, so a countered reactive swift and one
                -- voided by Spell Immunity both read as resolved to every
                -- listener that gates on it. Of the three that do, only Warding
                -- Insight could actually fire on one (S73 review: Essence Burst
                -- needs a heal, which a never-dispatched swift cannot record,
                -- and no swift effect is in Dreadful Command's damage set). It
                -- is true when the counter window cancelled this swift OR the
                -- immunity gate voided it -- in both cases the resolver never
                -- ran (`dispatched` is still nil). ⚠️ THIS EMITTER ONLY: the
                -- channel door, the proactive swift and Spell Recall keep
                -- `cancelled` = countered (owner ruling, S73 fix round) and
                -- report a void as `dispatched_targets = {}`. Plus `effect`,
                -- `dispatched_targets` ({} when nothing was dispatched), the
                -- `trigger_context` the resolver was handed, and `affected`.
                Events.fire_async("on_spell_resolved", {
                    player_key = responder,
                    card_name = card_name,
                    card_type = "swift",
                    targets = targets,
                    reactive = true,
                    spell_cost = frame.context.printed_cost,
                    healed_ids = Spells.healed_ids_of(frame),
                    cancelled = dispatched == nil,
                    effect = def.effect,
                    dispatched_targets = dispatched or {},
                    trigger_context = trigger_context,
                    affected = Spells.affected_of(frame),
                }, post_resolved)
            end

            if spell_cancelled then
                -- S276: a held walk is never asked for a cancelled swift.
                if held_walk then
                    Phases.drop_deferred_walk(targets)
                end
                close_out()
                return
            end

            -- Spell Immunity (S25 Stage E, gap 7). Sits where the channel path puts
            -- it: AFTER the counter window (a countered swift must never prompt
            -- anybody) and BEFORE the resolver. The resolution stack deliberately
            -- stays pushed across the prompt -- the swift is still resolving --
            -- which is what spells.lua does too, popping inside resolver_done,
            -- downstream of its own gate.
            -- S133: the window's context rides along (its attacker is asked for
            -- Shifting Winds / Brewing Fate / Disembody).
            -- S276 (owner ruling 2026-12-21, pay before looking): a held walk (a
            -- die roll, a look at the deck top -- Fortune's Favor's extra die) is
            -- asked now, after the payment and the nested counter window; its
            -- answers land in `targets` in place before the gate reads them.
            local function gate_and_resolve()
                _gate_swift_immunity(def, card_name, targets, function(dispatch_targets)
                    if not dispatch_targets then
                        close_out()
                        return
                    end

                    -- Counter-spell and reversion effects cancel the triggering spell.
                    -- Inside the non-voided branch on purpose: a swift that was
                    -- ignored did not happen, so it cannot have cancelled anything.
                    -- Unreachable today (both carry {card_name, player_key} targets,
                    -- neither of which is a unit id, so neither can ever be voided)
                    -- -- but the ordering is the part that has to stay true.
                    --
                    -- S28 Stage A moved this AHEAD of the dispatch. close_out is now
                    -- the resolver's completion, and for a SYNCHRONOUS resolver that
                    -- fires inside resolve_swift_effect -- so a flag still set after
                    -- the call would be written one statement after post_resolved had
                    -- already read it into deliver({cancelled = ...}).
                    if def.effect == "counter_spell" or def.effect == "reversion" then
                        triggering_cancelled = true
                    end

                    dispatched = Spells._copy_targets(dispatch_targets)
                    SpellsSwift.resolve_swift_effect(
                        def,
                        card_name,
                        dispatch_targets,
                        responder,
                        trigger_context,
                        close_out
                    )
                end, trigger_context)
            end
            if
                held_walk
                and Phases.resume_deferred_walk(targets, function()
                    Spells.fire_targets_declared({
                        player_key = responder,
                        card_name = card_name,
                        card_type = "swift",
                        targets = targets,
                        reactive = true,
                    })
                    gate_and_resolve()
                end)
            then
                return
            end
            gate_and_resolve()
        end

        -- Nested counter-spell window: opponent can counter this reactive swift.
        local function open_counter_window()
            if on_done then
                SpellsSwift.check_timing_window("spell_play", {
                    player_key = responder,
                    card_name = card_name,
                    card_type = "swift",
                    -- S289 (December 2026 FAQ pp27-29): no targets in the counter window (Spells.play_spell).
                }, once(after_counter))
            else
                local counter_result = SpellsSwift.check_timing_window("spell_play", {
                    player_key = responder,
                    card_name = card_name,
                    card_type = "swift",
                })
                after_counter(counter_result)
            end
        end

        -- S206: the spell-played reactions (Spellbreaker) answer first; a
        -- cancel skips the nested counter window (the swift is cancelled).
        Spells.spell_played_reactions({
            player_key = responder,
            card_name = card_name,
            card_type = "swift",
            targets = targets,
            door = "reactive",
            cost = cost,
            async = on_done ~= nil,
            trigger_context = trigger_context,
        }, function(reaction)
            if reaction.cancelled then
                after_counter({ cancelled = true })
                return
            end
            open_counter_window()
        end)
    end

    Spells.pay_cast_cost(responder, card_name, cost, on_done ~= nil, function(ok, reason, charged)
        if not ok then
            if held_walk then
                Phases.drop_deferred_walk(targets)
            end
            deliver({ cancelled = false, reason = reason })
            return
        end
        -- S77: the price after any Catalyst the responder accepted; `proceed`
        -- builds the frame from this upvalue.
        cost = charged or cost
        proceed()
    end, nil, Spells.hand_reserved(responder, card_name, targets))

    return sync_result
end

---S276 fix round: the reactive door, reachable from specs (its payment-failure arm drops a held walk's record).
SpellsSwift._play_reactive_swift = _play_reactive_swift

---The targets a reaction window fills in FOR the responder when the answer
---named none -- the whole of door 9's synthesis, in one pure function.
---
---🔴 ONE PREDICATE, TWO CALLERS, AND THAT IS THE POINT. `check_timing_window`'s
---answer callback uses it to build the array it hands `_play_reactive_swift`;
---the availability scan in the SAME function uses it to decide whether a swift
---is live enough to offer at all (S32 Stage C). A scan that disagreed with the
---callback would offer a card and then find nothing for it to do -- the Barter
---rule (docs/architecture/answer_protocol.md §8 ruling 1) one level down.
---
---⚠️ PURE BY CONTRACT. It reads `context` and `def` and writes nothing. The scan
---calls it once per candidate per window on top of the callback's single call,
---so anything that counted, spent or mutated in here would do it repeatedly --
---the same requirement `candidate_filter` carries in phases.lua, and for the
---same reason.
---
---THE SECOND RETURN is what keeps the two arms distinguishable at the call
---site: the damage arm is a DEFAULT (a scripted answer beats it) while the
---counter arm is an OVERRIDE (it beats a scripted answer, which is what this
---window has always done -- the cancelled card and its owner are facts of the
---trigger, not a choice). `#targets` cannot tell them apart, and the counter
---arm's array can legitimately hold a nil when an emitter omitted a field,
---where `#` is not even well defined.
---@param window_type string
---@param context table|nil the triggering event's context
---@param def table|nil the chosen swift's definition
---@return table targets positional array, possibly empty
---@return string|nil arm "damage_ward", "counter", or nil when neither rule fired
local function _default_reaction_targets(window_type, context, def)
    context = context or {}
    -- S28 Wave 1 fix 1 -- the blocker. Before this, clicking Ward of
    -- Valcaris / Shield of Andravos / Diehard / Resonant Guard in a
    -- live game charged 3-4 echo, discarded the card and prevented
    -- NOTHING, because every one of those resolvers returns early on
    -- `not targets[1]`. Measured on a copy: 20 HP ally, 5 inbound, all
    -- four landed the ally on 15.
    --
    -- `context.target_id` is not a guess, it is the only answer:
    --   * check_timing_window DERIVES the responder for this window as
    --     `State.units[context.target_id].owner` (above), so the
    --     defaulted unit is an ALLY of the responder by construction --
    --     there is no cross-owner leak to gate against;
    --   * all three resolvers register a one-shot handler keyed on
    --     `payload.target_id == targets[1]`, and combat.lua fires the
    --     pipeline with exactly that `target_id` one statement after
    --     this window closes. Any other value registers a handler that
    --     can never match, so there is no second meaningful choice a
    --     sub-prompt could have offered.
    --
    -- SCOPED THREE WAYS, and each one matters:
    --   * to `damage_about_to_be_dealt` only. `ally_lethal_damage` is
    --     still a bare 2-arg emitter (combat.lua) so the branch would
    --     be dead code, and its one card (price_of_devotion) reads TWO
    --     slots {saved, sacrifice} -- a one-element default would be
    --     wrong the day that emitter converts.
    --   * to a spell that declares `target_filter = "allies"`. The
    --     briefing for this fix asserted that every card in this window
    --     does; it is true of the four wards and FALSE of the other
    --     two. Retribution and Echo of Sarstan declare no target_filter
    --     at all -- they read `trigger_context`, not a target -- and
    --     handing Retribution a target it does not have would push the
    --     damaged ally through _gate_swift_immunity, so a Spell-Immune
    --     ALLY could void a reflection that never touched it. (The
    --     sibling filter `owned_allies` would qualify on the same
    --     reasoning; no card in this window uses it, so it is left out
    --     rather than shipped as an untested branch.)
    --   * to the empty case. A scripted caller -- a bot, a spec, a
    --     replay driver -- that names its own targets keeps them.
    --
    -- ⚠️ BEHAVIOUR CHANGE, DELIBERATE. With a real unit id in `targets`,
    -- _gate_swift_immunity (above) now walks that unit, so a
    -- Spell-Immune ally VOIDS ITS OWN WARD -- and the echo is already
    -- spent, because the deduction in _play_reactive_swift sits above
    -- the gate. That is rules-correct: game_rules.md:530 says an
    -- ignoring unit ignores the ENTIRE effect, and says nothing about
    -- the caster's intent. Pinned by spec so it cannot be "fixed" by
    -- accident.
    if window_type == "damage_about_to_be_dealt" and context.target_id and def and def.target_filter == "allies" then
        return { context.target_id }, "damage_ward"
    end

    -- Build targets for counter-spell / reversion effects.
    --
    -- 🔴 THE `def` GUARD (S31 fix round) is why this arm takes a def at all.
    -- `def` is nil for any answer that is not an envelope naming a swift, and
    -- the bare string "pass" is exactly such an answer:
    -- DECISION_BTN_CHOICES.swift_reaction is `{ nil, "pass" }`, so "pass" is a
    -- LEGAL answer SHAPE for this type even though onDecisionBtn2 special-cases
    -- the seat's Pass into a nil. MEASURED: `State.resolve_decision("pass")` in
    -- a spell_play window threw `attempt to index a nil value` out of the
    -- decision callback -- unreachable by clicking, reachable by a driver, a
    -- replay or Stage 3's bot.
    --
    -- ⚠️ WHAT THE GUARD BUYS AND WHAT IT DOES NOT. It stops the throw; the
    -- answer then falls through to `_play_reactive_swift`, which looks up the
    -- same nil name, finds no def and delivers `{ cancelled = false }` -- so the
    -- window closes having done nothing, which is what "pass" should do. It is
    -- still reported to the caller as `responded = true` rather than
    -- `responded = false`, because that shape is decided further down and is
    -- the same for every unrecognised envelope.
    if window_type == "spell_play" and def and (def.effect == "counter_spell" or def.effect == "reversion") then
        -- S215 fix round: the card's OWNER, not its caster (Reversion: "return it to its owner's hand"). A spell
        -- played out of another seat's pile (Spell Plunder, Reclaim Spell) is that seat's card.
        local owner = context.player_key
        if type(context.card_owner) == "string" then
            -- S312: a door that knows the card's pile seat says so (Spell Recall "from any discard pile")
            owner = context.card_owner
        elseif Spells and Spells.cast_card_owner then
            owner = Spells.cast_card_owner(context.player_key, context.card_name) or owner
        end
        return { context.card_name, owner }, "counter"
    end

    return {}, nil
end

-- Exported so the availability scan and the specs call the SAME predicate the
-- answer callback does. Not a second implementation: literally this one.
SpellsSwift._default_reaction_targets = _default_reaction_targets

---🔴 S33 STAGE A4 -- THE SUPPRESSION REGISTER: which slot kinds
---`Phases._walk_target_slots` can actually walk today.
---
---WHY IT HAS TO EXIST AT ALL. `Phases._slot_has_candidates` FALLS OPEN for a
---kind it does not recognise, and that asymmetry is right for its own purpose
---(a wrong `false` makes a card in hand silently unofferable; a wrong `true`
---costs one picker that declines itself). But it stops being right the moment an
---emitter converts: an unbuilt kind then reaches a real seat, is offered, and
---the walk aborts on "Unsupported target slot kind" AFTER the responder has
---committed -- the "charges and lies" class this whole protocol exists to
---remove, arriving through the one predicate written to prevent it.
---
---⚠️ A NAMED LIST IN ONE PLACE, NOT SCATTERED GUARDS, and that is the whole
---design. Stages G and H shrink this table as they land, and a card comes back
---by DELETING one entry -- so "which cards are held back, and by what" is a
---single readable fact rather than an archaeology exercise across three files.
---A def whose every slot kind is present here is unaffected; the register can
---only ever suppress.
---
---KEEP IN SYNC WITH `Phases._walk_target_slots`' own `slot.kind` branches. The
---walk is the authority; this is the mirror the scan reads, exactly as
---`_slot_has_candidates` is the mirror it reads for candidacy.
---@type table<string, boolean>
SpellsSwift.BUILT_SLOT_KINDS = {
    unit = true,
    mode = true,
    item = true,
    card_name = true,
    -- S33 Stage I. The engine fills it from the trigger context and never
    -- prompts, so it is walkable by construction.
    context = true,
    -- S34 Stage H. The anchored position slot: answered by dragging the
    -- anchor unit's standee through main.lua's drop door.
    position = true,
    -- S34 Stage G. The mid-walk die roll, raised on the Combat.roll_die
    -- seam: never declines, so walkable by construction.
    roll = true,
    -- S34 Stage G. An integer from [min..max] on the shared pick panel.
    number = true,
}

---🔴 S33 -- THE SUPPRESSION REGISTER, AND IT IS THE OTHER HALF OF
---`BUILT_SLOT_KINDS`.
---
---That table catches a def whose SLOTS name a kind the walk cannot walk. This
---one catches the shape it cannot see: a def with NO slots at all whose resolver
---nevertheless reads `targets`. `is_reaction_live`'s last line calls such a def
---"trivially live" -- true for the four that read only `trigger_context`
---(Curse of Lethargy, Dreadheart's Presence, Seize the Initiative, Disembody),
---and catastrophically wrong for one that needs an answer nobody can give it.
---
---🔴 WHY IT EXISTS AT ALL: S33 CONVERTED THE EMITTERS. Before that, these cards
---sat behind bare two-argument windows that never prompted, so a card with no
---way to collect its targets was merely INERT. Converting the emitters made every
---one of them reachable, and an inert card that is now offered is a card that
---charges echo, reaches the discard, and does nothing -- strictly worse than
---before. MEASURED live with Price of Devotion: 2 echo spent at the exact moment
---an ally would die, the card discarded, the ally dead anyway, the sacrifice
---untouched.
---
---⚠️ A NAMED LIST WITH REASONS, IN ONE PLACE, AND REMOVAL IS THE WHOLE POINT.
---A card leaves this table by being given the slots it needs -- one line deleted,
---nothing else. "Which cards are held back, and by what" is meant to be a single
---readable fact rather than an archaeology exercise.
---@type table<string, string>
SpellsSwift.SUPPRESSED_REACTIONS = {
    -- EMPTY as of S34 Stage G: Fortune's Favor -- the last entry -- got its
    -- roll-then-offer slots (the `roll` kind rolls mid-walk on the
    -- Combat.roll_die seam, and the mode offer is a pure function of the
    -- answers). The TABLE stays: it is the mechanism, and the one place a
    -- future unofferable card gets named. Two fences pin the empty set
    -- (spec/s34_roll_number_defs_spec.lua, spec/s34_position_defs_spec.lua),
    -- so an addition here must announce itself.
}

---S198 (Nar'Tak stage 1): the reactive swift effects Relentless beats -- their text prevents or
---absorbs the damage, which "cannot be prevented, absorbed, or reduced". Builder's rulings 1 and 4
---(docs/decisions.md): such a card is not offered against Relentless damage. Diehard
---(`floor_health`: "health cannot be reduced below 1") is not here: it floors HEALTH, as Persist does.
SpellsSwift.RELENTLESS_BEATEN = {
    prevent_damage = true, -- Ward of Valcaris, Shield of Andravos: "Prevent up to N damage"
    resonant_guard = true, -- "Prevent up to X damage"
    price_of_devotion = true, -- "Prevent the damage that would be dealt"
    rush_absorb = true, -- Rush of Salvation: "it absorbs the damage"
}

---S198: is `def` a card Relentless beats, answering a trigger whose damage is Relentless? The two
---damage windows Combat.apply_damage opens carry `relentless`; Rush of Salvation's window
---(`attack_declared`) comes before any damage, so the declared attacker is asked directly.
---@param def table|nil a Spells.DEFINITIONS entry
---@param context table|nil the window's trigger context
---@return boolean
function SpellsSwift.relentless_blocks(def, context)
    if type(def) ~= "table" or not SpellsSwift.RELENTLESS_BEATEN[def.effect] or type(context) ~= "table" then
        return false
    end
    if context.relentless == true then
        return true
    end
    if def.effect == "rush_absorb" and Combat and Combat.is_relentless then
        return Combat.is_relentless(context.attacker_id, context.target_id)
    end
    return false
end

---Is this swift LIVE in this window -- could answering it actually do anything?
---
---🔴 S32 STAGE C. The availability scan tested timing and echo and nothing else,
---so a swift whose picker would open empty was still offered: the responder
---interrupts the game, clicks it, and the walk aborts with "No cards to name for
---X". It spends no echo (the walk sits above the deduction) but it is a dead
---offer at an interrupt, which is worse than a dead offer on your own turn.
---
---🔴 THE ORDER OF THE THREE TESTS IS THE WHOLE DESIGN, and getting it wrong is
---the trap. `_default_reaction_targets` comes FIRST, because the four wards
---declare `target_filter = "allies"` and then take their target from
---`context.target_id` -- so a scan that evaluated the FILTER would be asking a
---different question from the one the answer callback answers. One predicate on
---both sides or the card is offered and then unplayable.
---
---A def with neither shape (Curse of Lethargy, Retribution, Seize the
---Initiative -- they read `trigger_context` and nothing else) is trivially live.
---@param card_name string
---@param window_type string
---@param context table|nil the triggering event's context
---@param responder string the seat that would answer
---@return boolean
function SpellsSwift.is_reaction_live(card_name, window_type, context, responder)
    local def = Spells and Spells.DEFINITIONS and Spells.DEFINITIONS[card_name]
    if not def then
        return true
    end

    -- 🔴 S33 -- THE SUPPRESSION REGISTER, CHECKED FIRST because it is a statement
    -- about the ENGINE rather than about the board: no arrangement of units makes
    -- a card live whose answers the walk has no way to collect. See
    -- SpellsSwift.SUPPRESSED_REACTIONS.
    if SpellsSwift.SUPPRESSED_REACTIONS[card_name] then
        return false
    end

    -- S198: a card whose whole point Relentless beats is not offered against it (ruling 4).
    if SpellsSwift.relentless_blocks(def, context) then
        return false
    end

    -- S292 (ring A23): a def's own `offer_check(context, responder)` -- the
    -- question the slot-1 probe below cannot ask, because a later required slot
    -- depends on slot 1's answer (Price of Devotion's "another ally within 6
    -- inches" of the dying ally). Only Price of Devotion carries one; every
    -- other card is unchanged. A check that throws falls open, as the probes do.
    if type(def.offer_check) == "function" then
        local ok_check, live = pcall(def.offer_check, context, responder)
        if ok_check and live == false then
            return false
        end
    end

    -- 1. The window fills this card's target in itself.
    local _, arm = _default_reaction_targets(window_type, context, def)
    if arm ~= nil then
        return true
    end

    -- 2. A slot list: probe SLOT ONE, which is all that is computable before any
    --    answer exists. Phases owns the probe so it sits beside the walk whose
    --    behaviour it has to match.
    if def.target_slots then
        -- 🔴 EVERY SLOT IS CHECKED FOR `answered_by`, not just slot 1 -- because
        -- door 9's refusal walks every slot, and a scan that stopped at the first
        -- would offer a card the callback then refuses out loud. That is the
        -- dead-offer-at-an-interrupt this whole predicate exists to prevent, let
        -- back in through a hole in itself. Fence-level today (no shipped
        -- reaction def carries the field) -- and the refusal loop was written for
        -- a def that does not exist yet, so the scan has to be too.
        for _, slot in ipairs(def.target_slots) do
            if slot.answered_by ~= nil and slot.answered_by ~= "caster" then
                return false
            end
            -- 🔴 S33 STAGE A4 -- THE SUPPRESSION REGISTER, and it is checked on
            -- EVERY slot for the same reason `answered_by` is: the walk visits
            -- them all, so an unbuilt kind in slot 3 is just as fatal as one in
            -- slot 1 -- and strictly worse, because the responder has by then
            -- answered two prompts before the walk aborts on it.
            --
            -- ⚠️ THIS IS THE ONE PLACE `_slot_has_candidates`' fall-open rule is
            -- deliberately inverted, and the inversion is the point: an
            -- unrecognised kind is not "a question we cannot answer yet", it is
            -- "a question the walk will refuse". See SpellsSwift.BUILT_SLOT_KINDS.
            if not SpellsSwift.BUILT_SLOT_KINDS[slot.kind] then
                return false
            end
        end
        if not (Phases and Phases._slot_has_candidates) then
            return true
        end
        local slot = def.target_slots[1]
        if slot == nil then
            return true
        end
        -- S33 Stage F: `context` is the fourth argument, so the probe evaluates
        -- the slot's predicate against the SAME trigger the walk will.
        local ok, answerable = pcall(Phases._slot_has_candidates, responder, def, slot, context)
        if not ok then
            return true
        end
        return answerable and true or false
    end

    -- 3. The one-slot sugar.
    if def.target_filter then
        local ok, candidates = pcall(Phases._get_valid_spell_targets, responder, def, context)
        if not ok then
            return true
        end
        return #candidates > 0
    end

    return true
end

---S290: the availability scan of a timing window (moved verbatim out of
---_check_timing_window_once): the swifts in `responder`'s hand this window
---would list, one entry per free copy. Reads `_open_reaction` through the
---defs' own predicates, so the caller has the window marked open around it.
---@param window_type string
---@param context table|nil
---@param responder string
---@return string[]
function SpellsSwift._scan_window_hand(window_type, context, responder)
    -- Scan responder's hand for playable swifts matching this window
    -- (S78: on the any-seat pass, only the cards whose timing says so; and
    -- once a Seize has voided the declaration, no any-seat card at all -- the
    -- chain re-check recomputes the responder from the NEW initiative, and
    -- Landshift is offered again at the re-declaration, not at a void one).
    local any_seat_pass = type(context) == "table"
        and (context._fad_pass == "any_seat" or context._eas_pass == "any_seat" or context._aar_pass == "any_seat")
    local seized = type(context) == "table" and context.initiative_seized == true
    local available = {}
    -- BOT3-ctl-10 (S85 fix round 4): ONE ENTRY PER FREE COPY. The list has
    -- always carried one entry per copy in hand; a copy in flight is not one.
    local listed = {}
    for _, c in ipairs(State.players[responder].hand) do
        local card = CARD_DB and CARD_DB[c]
        if card and card.card_type == "swift" and (listed[c] or 0) < SpellsSwift.free_copies(responder, c) then
            local def = Spells.DEFINITIONS[c]
            if
                def
                and def.timing
                and def.timing.window == window_type
                and (not any_seat_pass or def.timing.any_seat == true)
                and not (seized and def.timing.any_seat == true)
                -- S289 (December 2026 FAQ p30): a redirected declaration
                -- (Actions.follow_redirects) offers Shifting Winds only.
                and not (type(context) == "table" and context.redirected and def.effect ~= "redirect_ranged")
            then
                -- Check filter if present.
                --
                -- 🔴 PCALL'D, AND S33 STAGE A3 IS WHY IT HAD TO BECOME SO. An
                -- author's `timing.filter` is arbitrary code, and this scan now
                -- runs INSIDE the open-window span (A3 hoisted `_open_reaction`
                -- above it so the scan and the walk read the same window). A
                -- throw here used to unwind before that assignment; now it would
                -- unwind past `deliver`, leaving `_open_reaction` SET for the
                -- rest of the game -- which keeps the proactive cast door
                -- unlocked for that window forever, exactly the state
                -- `Spells.can_play_spell`'s reaction-only gate exists to close.
                --
                -- A throw is treated as "does not pass", which is the same
                -- direction `can_play_spell` takes for a throwing filter: the
                -- safe answer for a gate is to refuse.
                local passes_filter = true
                if def.timing.filter then
                    local ok_filter, verdict = pcall(def.timing.filter, context)
                    passes_filter = ok_filter and verdict and true or false
                end
                -- Check echo cost
                local cost = SpellsSwift.reaction_cost(responder, c)
                -- S32 Stage C: and then that it could actually DO something.
                -- Last of the three, because it is the only one that reads the
                -- board -- there is no point probing a pile for a card the seat
                -- cannot afford or whose window this is not.
                -- S72 (E4): affordable in echo, OR payable by the active Soul
                -- Sacrifice bearer -- the same reading Spells.can_play_spell takes.
                -- S77: or within reach of the responder's Catalyst bearers --
                -- the one reading, Spells.cast_cost_affordable (S204: Syphon
                -- and Harvest too, read for this card).
                local affordable = State.players[responder].echo >= cost
                if not affordable and Spells.cast_cost_affordable then
                    affordable = Spells.cast_cost_affordable(responder, cost, c)
                elseif not affordable and Spells.soul_sacrifice_unit then
                    affordable = Spells.soul_sacrifice_unit(responder, cost) ~= nil
                end
                if
                    passes_filter
                    and affordable
                    and SpellsSwift.is_reaction_live(c, window_type, context, responder)
                then
                    listed[c] = (listed[c] or 0) + 1
                    table.insert(available, c)
                end
            end
        end
    end
    return available
end

---S290 (December 2026 FAQ p51, DEATH THROES + BACK FOR MORE): would the
---`window_type` window, opened now for `responder` with `context`, offer
---`card_name` -- the window's own scan (SpellsSwift._scan_window_hand) under
---the same early exits that close a window without a prompt (the resolution
---depth cap, Speak no Evil, a human seat with its reaction prompts off)? A
---prediction asked before the window opens: the window is marked open for the
---scan and restored after it, as the window itself does.
---@param card_name string
---@param window_type string
---@param context table
---@param responder string
---@return boolean
function SpellsSwift.offers_reaction(card_name, window_type, context, responder)
    if type(responder) ~= "string" or not (State.players and State.players[responder]) then
        return false
    end
    if ResolutionStack.depth() >= ResolutionStack.MAX_DEPTH then
        return false
    end
    if Spells.spell_ban and Spells.spell_ban() then
        return false
    end
    local is_bot = State.is_bot and State.is_bot(responder) or false
    if is_bot and State.is_remote and State.is_remote(responder) then
        is_bot = false
    end
    if not is_bot and State.swift_prompts_on and not State.swift_prompts_on(responder) then
        return false
    end
    local saved = _open_reaction
    _open_reaction = { window = window_type, responder = responder, context = context }
    local ok, available = pcall(SpellsSwift._scan_window_hand, window_type, context, responder)
    _open_reaction = saved
    if not ok or type(available) ~= "table" then
        return false
    end
    for _, c in ipairs(available) do
        if c == card_name then
            return true
        end
    end
    return false
end

---Check a timing window: scan for playable reactive swifts, prompt, resolve.
---Hybrid API:
---  * If on_done is nil: returns {responded=bool, cancelled=bool} synchronously.
---    Live callers without a continuation fall into the §52 guard (no UI yet).
---  * If on_done is a function: returns nil. The result is delivered via
---    on_done({responded=bool, cancelled=bool}) exactly once, even when
---    set_pending_decision suspends pending player input.
---@param window_type string Timing window identifier
---@param context table Event context (player_key, target_id, card_type, etc.)
---@param on_done? fun(result: table) Optional continuation
---@return table|nil {responded=bool, cancelled=bool} when sync, nil when suspended
local function _check_timing_window_once(window_type, context, on_done)
    local sync_result = nil
    -- S32 Stage D. Latched so `deliver` restores AT MOST ONCE and only when this
    -- invocation actually opened the window: every early exit above the prompt
    -- (depth cap, no responder, nothing available, the §52 guard, the per-seat
    -- toggle) delivers without ever having set it, and an unconditional restore
    -- there would write nil over an OUTER window that is still open.
    local saved_open_reaction = nil
    local window_opened = false
    -- 🔴 S32 FIX ROUND: `deliver` IS ONE-SHOT, so this function's documented
    -- promise -- "the result is delivered via on_done EXACTLY ONCE" -- is now
    -- enforced rather than merely asserted. It matters because the recovery
    -- below can reach `deliver` on a path where the ordinary terminal has
    -- already run: a resolver that completes and THEN throws in its tail.
    local delivered = false
    local function deliver(result)
        if delivered then
            return
        end
        delivered = true
        if window_opened then
            window_opened = false
            _open_reaction = saved_open_reaction
        end
        sync_result = result
        if on_done then
            on_done(result)
        end
    end

    -- Depth check
    if ResolutionStack.depth() >= ResolutionStack.MAX_DEPTH then
        deliver({ responded = false })
        return sync_result
    end

    -- S208: Speak no Evil -- "spells cannot be played" this activation: no
    -- reaction swift either, so the window closes before it scans a hand (and
    -- never raises a prompt whose every card would then refuse itself).
    if Spells.spell_ban and Spells.spell_ban() then
        deliver({ responded = false })
        return sync_result
    end

    -- Determine responding player
    local responder
    if window_type == "spell_play" then
        -- Opponent of the spell caster
        responder = (context.player_key == "player1") and "player2" or "player1"
    elseif
        window_type == "damage_about_to_be_dealt"
        or window_type == "ally_lethal_damage"
        or window_type == "damage_suffered" -- S126 (Retribution, FAQ p22)
    then
        -- Owner of the target unit
        local unit = State.units[context.target_id]
        if not unit then
            deliver({ responded = false })
            return sync_result
        end
        responder = unit.owner
    elseif window_type == "attack_declared" or window_type == "after_attack_roll" or window_type == "hit_scored" then
        -- Target unit's owner
        local unit = State.units[context.target_id]
        -- S257: the after_attack_roll second pass asks the OTHER seat (the printed responder's opponent), for
        -- `timing.any_seat` cards only. Same-owner attacks (a Shifting Winds redirect) included.
        local other_seat = nil
        if window_type == "after_attack_roll" and type(context) == "table" and context._aar_pass == "any_seat" then
            other_seat = context._aar_seat
            if not other_seat then
                deliver({ responded = false })
                return sync_result
            end
        end
        if not unit then
            deliver({ responded = false })
            return sync_result
        end
        responder = other_seat or unit.owner
    elseif window_type == "action_resolved" then
        -- Opponent of the actor
        local unit = State.units[context.actor_id]
        if not unit then
            deliver({ responded = false })
            return sync_result
        end
        responder = (unit.owner == "player1") and "player2" or "player1"
    elseif window_type == "enemy_activation_start" then
        -- Opponent of the activating unit
        local unit = State.units[context.unit_id]
        if not unit then
            deliver({ responded = false })
            return sync_result
        end
        responder = (unit.owner == "player1") and "player2" or "player1"
        -- S222 (Lobotomy): the second pass `_activation_start_window` opens asks
        -- the ACTIVATING unit's owner, for `timing.any_seat` cards only.
        if type(context) == "table" and context._eas_pass == "any_seat" then
            responder = unit.owner
        end
    elseif window_type == "action_phase_any" then
        -- Non-active player (opponent of currently activating unit)
        if State.current_activation then
            local unit = State.units[State.current_activation.unit_id]
            if not unit then
                deliver({ responded = false })
                return sync_result
            end
            responder = (unit.owner == "player1") and "player2" or "player1"
        else
            deliver({ responded = false })
            return sync_result
        end
    elseif window_type == "first_activator_declared" then
        -- Non-initiative player
        if not State.initiative then
            deliver({ responded = false })
            return sync_result
        end
        responder = (State.initiative == "player1") and "player2" or "player1"
        -- S78 (LS-a): the second pass `_first_activator_window` opens asks
        -- the INITIATIVE seat, for `timing.any_seat` cards only (the scan).
        if type(context) == "table" and context._fad_pass == "any_seat" then
            responder = State.initiative
        end
    elseif window_type == "enemy_defeated" then
        -- Opponent of the defeated unit's owner
        responder = (context.owner == "player1") and "player2" or "player1"
    else
        deliver({ responded = false })
        return sync_result
    end

    -- 🔴 S33 STAGE A3 -- THE WINDOW IS MARKED OPEN *ABOVE* THE AVAILABILITY SCAN,
    -- AND `SpellsSwift.open_reaction()` LOOKING LIKE THE SEAM IS THE TRAP.
    --
    -- Until S33 this assignment sat fifty lines down, immediately before the
    -- prompt -- so `_open_reaction` was still nil while the scan below ran. That
    -- matters the moment a def's own predicate wants to read the trigger: a
    -- `candidate_filter` written as "within 6 inches of `ctx.target_id`"
    -- (Shifting Winds), or "could perform the kind of action `ctx` describes"
    -- (Arcane Mirroring, `Spells.mirror_candidate_ok`; until S57 it read "can
    -- validly attack `ctx.actor_id`"), would have seen NO window during the
    -- scan and the real window
    -- during the walk that follows -- the two sides answering the same question
    -- differently, which is precisely the failure `is_reaction_live` exists to
    -- prevent. A card offered by a scan that said "yes" and then refused by a
    -- picker that says "no valid targets" has interrupted the game for nothing.
    --
    -- SAFE BECAUSE EVERY EXIT BELOW GOES THROUGH `deliver`, which restores the
    -- saved value under the `window_opened` latch: nothing available, the §52
    -- guard, the per-seat toggle, the prompt's own refusal and every terminal on
    -- the far side of an answer. The span this widens by is the scan itself, and
    -- the only code that reads the flag -- `Spells.can_play_spell`'s
    -- reaction-only gate and the proactive dispatch's context inheritance -- is
    -- not reachable from inside a scan that only evaluates predicates.
    saved_open_reaction = _open_reaction
    window_opened = true
    _open_reaction = { window = window_type, responder = responder, context = context }

    -- Scan responder's hand for playable swifts matching this window (S290:
    -- the scan is SpellsSwift._scan_window_hand, shared with
    -- SpellsSwift.offers_reaction so a prediction and the window agree).
    local available = SpellsSwift._scan_window_hand(window_type, context, responder)

    if #available == 0 then
        deliver({ responded = false })
        return sync_result
    end

    -- Phase 2H-46 freeze guard, scoped in 2H-48 to legacy sync callsites.
    -- The original problem: swift_reaction was raised as a pending_decision
    -- but UI_Decision.show had no handler for it, so live callers got a
    -- dangling decision and a frozen HUD. As of 2H-48 the engine accepts
    -- a continuation (on_done); CPS-aware callers no longer hit the guard,
    -- which is now retained only for legacy callsites that still consume
    -- the return value synchronously. Those callsites stay UI-less until
    -- 2H-50+ converts them.
    if on_done == nil and not State._decision_auto_resolver then
        deliver({ responded = false })
        return sync_result
    end

    -- 🔴 S32 STAGE C: THE PER-SEAT PROMPT SWITCH, and it sits HERE for a reason.
    --
    -- BELOW the §52 guard, so a window that was never going to prompt anybody
    -- does not report a missed opportunity; and below the availability scan, so
    -- the notice can name what was actually missed rather than saying "you might
    -- have had something".
    --
    -- ⚠️ ONLY THE TOGGLE RAISES THE NOTICE, never the liveness rule above.
    -- Deliberate narrowing of the ruling: "you were holding a card with no legal
    -- target" is not a lost opportunity, and a line about it at every window
    -- would be noise the seat learns to ignore.
    --
    -- 🔴 `Bridge.whisper`, NOT a bare `broadcastToColor`, AND THE DIFFERENCE IS A
    -- MEASURED FREEZE. The message names a card in the responder's hand, so the
    -- public chat would hand the opponent hidden information as the price of a
    -- convenience setting -- but TTS's `broadcastToColor` THROWS when nobody is
    -- seated at the colour, which in hot seat is the usual state of the seat
    -- that is not currently acting. Driven live in S32, that throw unwound
    -- `Combat.process_defeat` from inside `_finalize_defeat` (outside the
    -- continuation drain's pcall) and left the victim on the board at 0 HP with
    -- nothing pending. `Bridge.whisper` resolves the seat, falls back to the
    -- public chat in hot seat only -- where one human plays both sides and there
    -- is no hidden information between them -- and swallows its own failures.
    -- S85 fix round 1 (BOT3-ctl-9): the per-seat Reactions toggle is a HUMAN
    -- preference. A bot seat is never governed by it -- and never gets the
    -- notice below, which names cards in its hand and falls back to the
    -- public chat for an unseated colour (hot seat).
    local responder_is_bot = State.is_bot and State.is_bot(responder) or false
    -- S152: a REMOTE responder is prompted like a human (the agent answers the
    -- swift_reaction decision); its seat counts as prompts-on. (S158: the
    -- headless console marks its piloted seats remote too, so the old
    -- source-line hook on the line above is gone.)
    if responder_is_bot and State.is_remote and State.is_remote(responder) then
        responder_is_bot = false
    end
    if not responder_is_bot and not State.swift_prompts_on(responder) then
        -- ⚠️ ONE NOTICE PER IDENTICAL MISS, NOT ONE PER WINDOW (S32 review).
        -- `Combat.apply_damage_seq` drives one `apply_damage` per target, and
        -- each opens `damage_about_to_be_dealt` -- so an AoE over three of the
        -- responder's units produced three identical lines, each enumerating
        -- their hand by name, in the PUBLIC chat during the opponent's turn (the
        -- hot-seat fallback). The whole point of the opt-out is to stop
        -- interrupting a seat that asked to be left alone; one chat line per
        -- prompt, longer than the prompt, is not that.
        --
        -- Keyed on the message itself plus the activation it happened in, so a
        -- genuinely new miss -- a different window, a different card set, or the
        -- same one next activation -- still prints. Cleared in SpellsSwift.reset.
        local notice = "Reaction prompts are OFF for your seat: you could have played "
            .. table.concat(available, " / ")
            .. ". Turn them back on with the Reactions button on the engine HUD."
        -- Keyed on the RESPONDER too: without it one seat's notice swallowed the
        -- other's, so a window that suppressed both in the same activation told
        -- only the first.
        local notice_key = tostring(responder) .. "|" .. notice
        if _last_notice_text ~= notice_key or _last_notice_activation ~= State.current_activation then
            _last_notice_text = notice_key
            _last_notice_activation = State.current_activation
            Bridge.whisper(responder, notice, { r = 1, g = 0.7, b = 0.4 })
        end
        deliver({ responded = false })
        return sync_result
    end

    -- S32 Stage D: the window is now OPEN, and stays open until this
    -- invocation's `deliver` runs -- which is after the chosen swift has fully
    -- resolved, not merely after the prompt is answered. That span is exactly
    -- what `Spells.can_play_spell` needs: Echo of Sarstan asks from inside its
    -- own resolver, deep inside it.
    -- (The window was marked open above the availability scan -- S33 Stage A3.
    -- The span it stays open for is unchanged: `deliver` still closes it.)

    -- S85 fix round 1 (BOT3-ctl-8): the window's ANSWER, shared by the prompt's
    -- callback and the bot seat's silent branch below -- one implementation of
    -- the was_offered screen, the window defaults, door 9 and the chain re-check.
    -- `once`: only one of the two paths can ever reach it.
    local answer = once(function(choice)
        if not choice then
            deliver({ responded = false })
            return
        end
        local chosen_swift = choice.card_name
        local chosen_targets = choice.targets

        -- 🔴 S31 consolidation. An answer that NAMES NO SWIFT closes the
        -- window as a decline, here, rather than falling through.
        --
        -- The nil-guard added downstream stopped the throw and left a worse
        -- shape behind: measured, a driver answering the bare string "pass"
        -- got 24 re-raises and `done count = 0` -- the auto-resolver
        -- recursion cap, i.e. a bounded LIVELOCK, with the caller's
        -- continuation never firing at all. A caught throw traded for a
        -- continuation that never fires is not a fix.
        --
        -- Reachable because `DECISION_BTN_CHOICES.swift_reaction` is
        -- `{ nil, "pass" }`, so "pass" is a legal answer SHAPE for this
        -- type even though onDecisionBtn2 special-cases the seat's Pass
        -- into a nil. Indexing a string in Lua yields nil rather than
        -- throwing, so `("pass").card_name` is nil and lands here. A seat
        -- cannot reach it; a driver, a replay and Stage 3's bot all can.
        --
        -- Byte-identical to the `if not choice` arm above, and for the same
        -- reason: no reaction was offered, so the window must report that
        -- and let its caller continue.
        if not chosen_swift then
            deliver({ responded = false })
            return
        end

        -- 🔴 KNOWN GAP, FOUND IN S28 A3. From a real seat `chosen_targets`
        -- is ALWAYS nil: the swift-reaction panel's slot click resolves
        -- `{ card_name = card_name }` and nothing else (ui.lua,
        -- _on_swift_reaction_slot_click) -- a HUD button cannot fill
        -- choice.targets. This is the same class as Chaotic Impulse's
        -- finding (e) (effects/legacies.lua), which was fixed by routing
        -- the play branch through Phases._prompt_spell_target.
        --
        -- So every reactive swift whose resolver reads `targets[1]` and
        -- has no target_slots no-ops from the seat. Counted against the
        -- resolvers above, that was ELEVEN of them once -- and as of S34
        -- Stage G the "left open" list is EMPTY: every card this comment
        -- ever named is live from a seat. S28 Wave 1 closed the FOUR in
        -- the damage window (they want only a DEFAULT, and get it below);
        -- the rest left by gaining target_slots the walk fifty lines down
        -- fills from the def -- price_of_devotion, redirect_ranged
        -- (Shifting Winds), arcane_mirroring and endless_rage in S33
        -- Stage F, `back_for_more` in S32 (its `enemy_defeated` emitter
        -- was converted the same session), `brewing_fate` in S33 Stage F
        -- (a two-option `mode` slot), and in S34 `rush_absorb` (Rush of
        -- Salvation -- the anchored position pair) and `fortunes_favor`
        -- (the roll-then-offer pair; its SUPPRESSED_REACTIONS line, the
        -- register's last, was deleted the same stage).
        -- The ones a bare card click is enough for read only
        -- `trigger_context`: retribution, graze_and_move (Disembody),
        -- curse_of_lethargy, seize_initiative -- plus echo_of_sarstan,
        -- which RAISES ITS OWN card-pick prompt when targets[1] is absent
        -- (S28 A5; before that it silently auto-picked the first match),
        -- and counter_spell / reversion, whose targets are synthesised
        -- below.
        --
        -- What the GAP still means today: a future reactive swift whose
        -- resolver reads `targets[1]` must ship WITH target_slots (or a
        -- window default here), because the HUD slot click alone will
        -- never fill them.
        -- 🔴 S32 FIX ROUND -- THE WHOLE ANSWER IS PCALL'D, and it is not
        -- belt-and-braces. This callback runs inside `State.resolve_decision`,
        -- which pcalls it and RE-ADVANCES NOTHING, so any throw between here
        -- and `deliver` ends the flow permanently AND leaves
        -- `_open_reaction_window` set -- which keeps the proactive cast door
        -- unlocked for that window for the rest of the game.
        --
        -- The throwing surface is wide and unguarded on BOTH sides of the
        -- picker: `Phases._walk_target_slots` and `Phases._prompt_spell_target`
        -- above it, and below it `Spells._deploy_unit` fires
        -- `on_unit_deployed` through `Events.fire` (which does not pcall its
        -- handlers), `equip_attachment` invokes `Legacies._handlers[relic]`
        -- bare, and `Bridge.attach_relic_to_unit` touches live TTS userdata
        -- where a CLR NRE bypasses pcall entirely.
        --
        -- MEASURED under Stage B's converted emitter: with
        -- `Spells._deploy_unit` made to throw, `Combat.process_defeat`'s
        -- `on_complete` never ran, the victim stayed in `State.units` at 0 HP
        -- with `_defeating = true` (so every later defeat of it is swallowed
        -- by the re-entry guard), no mastery, no discard, no husk, and NO
        -- pending decision. One chat line and a dead turn.
        --
        -- ⚠️ THE RECOVERY REPORTS `responded = true`, deliberately: the
        -- reaction may well have been played and its echo spent, so `deliver`
        -- here is the caller being RELEASED, not a claim that nothing
        -- happened. It bounds the blast radius; it does not repair whatever
        -- threw. `deliver` is one-shot, so a recovery after the ordinary
        -- terminal already ran is a no-op.
        --
        -- ✅ THE CLOBBER PATH IS COVERED AS OF S33 STAGE A1, and this note
        -- used to say the opposite: "the prompt is raised with
        -- `State.set_pending_decision`, whose displacement branch chains back
        -- only for `_queued` entries, so a swift_reaction CLOBBERED by an
        -- unrelated raiser still strands its caller." That was the last
        -- stranding path S32 left open. The raise below now sets
        -- `refuse_on_clobber`, so a displaced window delivers
        -- `{ responded = false }` and its emitter resumes. Measured in a live
        -- game: an `on_activation_start` legacy prompt and this window
        -- displaced each other, and A1 is the only reason the activation
        -- continued rather than freezing.
        -- 🔴 THE ANSWER MUST NAME A CARD THIS WINDOW ACTUALLY OFFERED.
        --
        -- Found by the S32 review, and it is a widening THIS SESSION
        -- introduced. Before door 9 walked, an out-of-window name still cost
        -- echo and still reached the discard, but its resolver returned early
        -- on `not targets[1]` and nothing happened. Door 9 takes the target
        -- shape off whatever def the name resolves to and casts it FOR REAL.
        --
        -- MEASURED: an `enemy_defeated` window offering only Back for More,
        -- answered `{ card_name = "Ward of Valcaris" }` for a card that was
        -- not in the responder's hand at all, raised a target picker titled
        -- "Ward of Valcaris", charged 3 echo, inserted the card into the
        -- discard FROM NOWHERE, and registered a damage-prevention handler
        -- from a window that card does not belong to.
        --
        -- Not reachable from a seat -- the panel maps slot indices onto
        -- `available_swifts` -- and squarely reachable by a driver, a replay
        -- and Stage 3's bot, which is this project's stated bar (the sibling
        -- "pass" fix was taken on exactly that reasoning). `available` is the
        -- list this window computed and painted; nothing else is an answer.
        local was_offered = false
        for _, offered_name in ipairs(available) do
            if offered_name == chosen_swift then
                was_offered = true
                break
            end
        end
        if not was_offered then
            if printToAll then
                printToAll(
                    "[swift reaction] " .. tostring(chosen_swift) .. " was not offered in this window -- ignoring it.",
                    { r = 1, g = 0.7, b = 0.4 }
                )
            end
            deliver({ responded = false })
            return
        end

        local answered_ok, answer_err = pcall(function()
            local targets = chosen_targets or {}

            local chosen_def = Spells.DEFINITIONS[chosen_swift]

            -- The two windows that already reach a seat fill their own targets
            -- in. Both rules live in `_default_reaction_targets` now, together
            -- with the notes that earned them, because S32 Stage C's
            -- availability scan has to apply exactly the same test.
            --
            -- The `arm` is what keeps the two apart. `damage_ward` is a DEFAULT
            -- and only fills an EMPTY answer, so a scripted caller -- a bot, a
            -- spec, a replay driver -- that named its own targets keeps them.
            -- `counter` is an OVERRIDE and always wins, which is what this
            -- window has always done: the cancelled card and its owner are
            -- facts of the trigger, not a choice anybody makes.
            local defaults, arm = _default_reaction_targets(window_type, context, chosen_def)
            if arm == "counter" then
                targets = defaults
            elseif arm == "damage_ward" and #targets == 0 then
                targets = defaults
            end

            local function after_chain(chain)
                local final = { responded = true, cancelled = false }
                if chain and chain.cancelled then
                    final.cancelled = true
                end
                deliver(final)
            end

            local function after_reactive(result)
                local cancelled = result and result.cancelled or false
                if cancelled then
                    deliver({ responded = true, cancelled = true })
                    return
                end
                -- Chain re-check: same window, may surface another swift.
                if on_done then
                    SpellsSwift.check_timing_window(window_type, context, once(after_chain))
                else
                    local chain = SpellsSwift.check_timing_window(window_type, context)
                    after_chain(chain)
                end
            end

            -- 🔴 PCALL'D SEPARATELY FROM THE CALLBACK ABOVE, AND BOTH ARE
            -- REQUIRED — MEASURED. The callback's own pcall returns the moment
            -- the walk SUSPENDS on a picker, so it covers only the throws that
            -- happen while the prompt is being raised. Everything after the
            -- seat answers that picker runs in a DIFFERENT frame, inside
            -- `State.resolve_decision`'s pcall for the picker's own decision —
            -- which re-advances nothing. That is where the resolver lives, and
            -- the resolver is the wide surface: `Spells._deploy_unit` fires
            -- `on_unit_deployed` through `Events.fire` (no pcall on handlers),
            -- `equip_attachment` invokes `Legacies._handlers[relic]` bare, and
            -- `Bridge.attach_relic_to_unit` touches live TTS userdata where a
            -- CLR NRE bypasses pcall entirely. With only the outer pcall, a
            -- throw here left `done = 0` and the defeat frozen.
            local function dispatch(final_targets)
                -- S138 fix round: the swift is held out of the hand while it
                -- resolves; a throw caught below returns it (and closes every
                -- tail the dispatch opened -- Spells.drop_cast_tails_after).
                local tails_before = #Spells._open_tails
                local dispatched_ok, dispatch_err = pcall(function()
                    if on_done then
                        _play_reactive_swift(responder, chosen_swift, final_targets, context, once(after_reactive))
                    else
                        local result = _play_reactive_swift(responder, chosen_swift, final_targets, context)
                        -- 🔴 S33 STAGE A2 -- A NIL RETURN MEANS SUSPENDED, NOT
                        -- "DECLINED", AND THE DIFFERENCE WAS MEASURED IN ECHO.
                        --
                        -- `_play_reactive_swift` returns the value its own
                        -- `deliver` stored, so nil means deliver never ran --
                        -- i.e. the resolver claimed ownership (`resolver_done`)
                        -- and has not finished. Feeding that nil to
                        -- `after_reactive` read it as `cancelled = false` and
                        -- ran the CHAIN RE-CHECK, which re-scanned the
                        -- responder's hand -- where the card still sits,
                        -- because it only reaches the discard once the
                        -- resolver completes. So the same card was offered
                        -- again, and charged again, once per depth level.
                        --
                        -- MEASURED on a resolver that takes ownership and
                        -- never calls back: TEN offers and 20 echo for one
                        -- reaction. Recorded independently at
                        -- `_swift_resolvers["arcane_mirroring"]` above, whose
                        -- die callback throwing produces exactly this shape:
                        -- 7 offers, 6 of them charged, 30 echo -> 12, card
                        -- never discarded. That was harmless only for as long
                        -- as `action_resolved` was a bare two-arg emitter; the
                        -- repair belongs HERE rather than in that resolver
                        -- because every resolver that can take ownership has
                        -- the same exposure.
                        --
                        -- ⚠️ `responded = true` IS THE HONEST ANSWER. Echo has
                        -- been spent and the reaction is underway; this
                        -- releases our caller rather than claiming nothing
                        -- happened. The resolver owns the terminal from here,
                        -- and if it never reaches one the flow stalls -- which
                        -- is the pre-existing freeze, not something this
                        -- introduces. What it stops is the strictly worse
                        -- outcome of billing the seat for the freeze.
                        if result == nil then
                            deliver({ responded = true })
                            return
                        end
                        after_reactive(result)
                    end
                end)
                if not dispatched_ok then
                    Spells.drop_cast_tails_after(tails_before)
                    if printToAll then
                        printToAll(
                            "[swift reaction] "
                                .. tostring(chosen_swift)
                                .. " failed mid-resolution: "
                                .. tostring(dispatch_err)
                                .. " -- the interrupted action continues.",
                            { r = 1, g = 0.4, b = 0.4 }
                        )
                    end
                    deliver({ responded = true })
                end
            end

            -- 🔴 S32 STAGE A -- CAST DOOR 9. Route the reaction through the
            -- chosen swift's OWN target shape when nothing has filled it in.
            --
            -- HERE, AND NOT INSIDE `_play_reactive_swift`. That function's FIRST
            -- statement after the def lookup is the echo deduction, so walking
            -- below it would charge the responder before the picker opened and a
            -- cancelled pick would cost 2-4 echo for nothing. Walking above it
            -- keeps the protocol's contract 1 -- collect every answer, commit
            -- once -- true at this door too.
            --
            -- THE SHORT-CIRCUIT IS THE SAME ONE DOORS 7 AND 8 USE. A scripted
            -- slice (`choice.targets` from a bot, a replay driver or a spec) and
            -- a window default (`arm`) both pass through untouched; only the
            -- genuinely empty case reaches a picker. `not chosen_def` keeps the
            -- unrecognised-envelope path byte for byte: it still falls into
            -- `_play_reactive_swift`, which finds no def and closes the window.
            if arm ~= nil or #targets > 0 or not chosen_def then
                dispatch(targets)
                return
            end

            -- 🔴 OUR OWN `on_cancel`, NOT THE WALK'S DEFAULT. The walk's default
            -- abort calls `Bridge.release_spell_drop()` and
            -- `Phases._prompt_action()`, and both are wrong at this door: the
            -- responder never dragged anything (a reaction is answered off a HUD
            -- panel, so the only captured drop belongs to the INTERRUPTED
            -- player's cast and flying it home mid-resolution is the stranded-
            -- card bug with the sign flipped), and the responder is not the
            -- active player, so re-raising the action menu would paint it at the
            -- wrong seat. Per the S32 ruling it delivers `{ responded = false }`:
            -- the card stays in hand, no echo is spent, and the interrupted
            -- action resumes exactly as it would on a Pass.
            --
            -- ⚠️ `on_refused` IS BELT-AND-BRACES, NOT LOAD-BEARING, and an earlier
            -- draft of this comment claimed otherwise — corrected by the S32
            -- review round, which MEASURED it: deleting the whole `on_refused`
            -- key leaves the suite at 4758/0 and a simulated render fault on the
            -- slot picker still delivers exactly one `{ responded = false }` with
            -- no echo spent. The walk's `abort_refused` prefers `opts.on_refused`
            -- and otherwise falls through to `abort(nil)` — which prefers
            -- `opts.on_cancel` over its own default branch. With our `on_cancel`
            -- supplied the walk's defaults are already unreachable on the refusal
            -- path. It is kept because a refusal and a cancellation differ at
            -- five of the other cast doors and an author who later changes
            -- `on_cancel` here should not silently change the refusal too.
            local pick_opts = {
                -- 🔴 S33 STAGE F -- THE TRIGGER CONTEXT GOES DOWN THE WALK.
                -- Door 9's whole job is to collect a reaction's answers, and
                -- four of the cards behind it write their filter in terms of
                -- the event that opened the window ("within 6 inches of the
                -- ORIGINAL TARGET"). Without this the walk would paint a
                -- picker over a different candidate set from the one
                -- `is_reaction_live` used to decide whether to offer the card
                -- at all -- the two-sides-disagreeing failure again, arriving
                -- through the door rather than through the scan.
                trigger_context = context,
                -- S273 fix round (F5): a slot that commits the cast by showing a
                -- hidden hand (reveal_hidden; answered_by is refused below by
                -- name) is refused before the echo is spent. S276 (owner ruling
                -- 2026-12-21, pay before looking): a die roll or a look at the
                -- responder's own deck top is held instead, and
                -- _play_reactive_swift resumes it once the swift is paid and its
                -- nested counter window has let it resolve (Fortune's Favor).
                no_resume = function(slot)
                    return type(slot) ~= "table" or slot.reveal_hidden == true or slot.answered_by ~= nil
                end,
                on_targets = function(picked)
                    dispatch(picked or {})
                end,
                on_cancel = function()
                    deliver({ responded = false })
                end,
                on_refused = function()
                    deliver({ responded = false })
                end,
            }

            if chosen_def.target_slots then
                -- 🔴 `answered_by` IS REFUSED ON A REACTION SLOT, BY NAME. The
                -- "opponent" a slot can be routed to is defined relative to the
                -- CASTER, and at this door the caster is a responder whose whole
                -- choice is private -- the actor whose action is being
                -- interrupted is not the person that field means, and there is
                -- no second seat with standing to answer. Refused loudly rather
                -- than dropped, for the same reason `Phases._walk_target_slots`
                -- refuses it on a unit slot (S31 review F2): silently ignoring an
                -- authored field raises the prompt at a seat the author did not
                -- name, and `_prompt_owner_ok` then rejects every click.
                for idx, slot in ipairs(chosen_def.target_slots) do
                    if slot.answered_by ~= nil and slot.answered_by ~= "caster" then
                        -- Guarded like its two siblings above. Bare, a nil
                        -- `printToAll` would throw into the callback's own
                        -- pcall and the window would report `responded = true`
                        -- instead of the refusal's `false` -- a different
                        -- answer for a missing chat function.
                        if printToAll then
                            printToAll(
                                "Target slot "
                                    .. idx
                                    .. " of "
                                    .. tostring(chosen_swift)
                                    .. " is a reaction slot and cannot be answered by another seat",
                                { r = 1, g = 0.4, b = 0.4 }
                            )
                        end
                        deliver({ responded = false })
                        return
                    end
                end
                Phases._walk_target_slots(responder, chosen_swift, chosen_def, pick_opts)
                return
            end

            -- ⚠️ NOTE, NOT A DEFECT, and it constrains any FUTURE window.
            -- `Phases._prompt_spell_target` paints its answer buttons on real
            -- standees and they resolve through `onSpellTargetClick`, which
            -- gates on `State.current_phase == "action"` (main.lua). Every
            -- window in the emitter table fires during the action phase, so no
            -- unit slot is unreachable today -- but a window opened outside it
            -- (an end-phase or upkeep reaction) would need that gate widened
            -- before a unit slot behind it could be answered at all.
            --
            -- ⚠️ AND THIS ARM IS CURRENTLY DEAD FOR EVERY SHIPPED CARD (measured
            -- by the S32 review). Of the reaction-only swifts, the only one
            -- carrying a target shape is Back for More, and its shape is a
            -- `target_slots` list; the four wards declare `target_filter =
            -- "allies"` but always short-circuit on `arm == "damage_ward"`,
            -- because `context.target_id` is what their window derives the
            -- responder FROM and is therefore always present. Disembody was the
            -- one card that could have reached here, and Stage A deleted its
            -- vestigial filter. The arm is exercised only by a synthetic probe in
            -- spec/s32_door9_spec.lua — kept because it is the one-slot sugar the
            -- protocol guarantees at every other door, and the first migrated
            -- reaction swift that uses sugar instead of slots lands on it.
            if chosen_def.target_filter then
                Phases._prompt_spell_target(responder, chosen_swift, chosen_def, pick_opts)
                return
            end

            -- A shapeless reaction (Curse of Lethargy, Retribution, Seize the
            -- Initiative read `trigger_context` and nothing else): cast it at
            -- the array this door has always handed it.
            dispatch(targets)
        end)
        if not answered_ok then
            if printToAll then
                printToAll(
                    "[swift reaction] "
                        .. tostring(chosen_swift)
                        .. " failed mid-resolution: "
                        .. tostring(answer_err)
                        .. " -- the interrupted action continues.",
                    { r = 1, g = 0.4, b = 0.4 }
                )
            end
            deliver({ responded = true })
        end
    end)

    -- 🔴 S85 fix round 1 (BOT3-ctl-8, extending the owner's "decide silently"
    -- of 2026-11-03 to every reaction window): a BOT responder is never
    -- PROMPTED. The nil-safe hook bot.lua registers is asked in this frame; nil,
    -- a fault or a non-string is "not responded" at once -- no decision, no
    -- "thinking" paint, no pace delay, so the human cannot tell a bot holding
    -- a live reaction from one holding nothing. A name runs `answer` directly
    -- (its own was_offered screen still applies). A throw out of `answer`
    -- releases the caller, as State.resolve_decision's pcall plus the
    -- answered_ok recovery do on the prompt path; `deliver` is one-shot. No
    -- hook (partial load): the prompt below is raised exactly as before.
    if responder_is_bot and type(SpellsSwift.bot_reaction_chooser) == "function" then
        local ok_choice, name = pcall(SpellsSwift.bot_reaction_chooser, responder, {
            window_type = window_type,
            trigger_context = context,
            available_swifts = available,
        })
        if not ok_choice or type(name) ~= "string" then
            deliver({ responded = false })
            return sync_result
        end
        local ok_answer = pcall(answer, { card_name = name })
        if not ok_answer then
            deliver({ responded = true })
        end
        return sync_result
    end

    -- Prompt the responding player for a decision.
    State.set_pending_decision({
        type = "swift_reaction",
        player_key = responder,
        -- 🔴 S33 STAGE A1 -- THE ONE RAISE THE OPT-IN EXISTS FOR. `on_refused`
        -- below covers a prompt that could not be RENDERED; without this flag it
        -- did NOT cover DISPLACEMENT, because state.lua gated the clobber
        -- chain-back on `_queued`, a stamp only State.enqueue_decision writes. A
        -- swift_reaction clobbered by an unrelated raiser therefore stranded
        -- whichever emitter opened the window -- and since every one of the
        -- eleven windows raises through this single call, that exposure was
        -- inherited by all of them at once, which is why the fix is here and not
        -- in any emitter. With the flag set, a clobber delivers
        -- `{ responded = false }` exactly as a decline does: the interrupted
        -- action resumes, the card stays in hand, no echo is spent.
        refuse_on_clobber = true,
        context = {
            window_type = window_type,
            trigger_context = context,
            available_swifts = available,
        },
        -- 2026-08-04 Phase C Task 4 fix round 1, finding 2 (G1): once a
        -- caller passes on_done (above), this window is a genuine live
        -- decision -- if that caller is itself a continuation under an
        -- advance-on-failure drain (e.g. Liastrum Transmuter's
        -- Spells.play_spell(..., on_done) call, legacies.lua), a render
        -- failure here must not strand that caller's on_done forever.
        -- Treat a refusal the same as a decline: no reaction offered.
        on_refused = function()
            deliver({ responded = false })
        end,
        callback = answer,
    })

    return sync_result
end

---S78 (LS-a): `first_activator_declared` asks BOTH seats. Landshift is
---castable "as a player declares the first player to activate" by either
---player, but the window has one printed responder (the non-initiative seat --
---Seize the Initiative's). So the window runs twice on the SAME context: the
---printed pass exactly as before, then -- unless that pass seized the
---initiative or was cancelled -- an any-seat pass at the initiative seat that
---scans only the cards whose `timing.any_seat` is true (Seize is never offered
---there). A pass with nothing to offer delivers at once with no prompt, so a
---table with no Landshift in hand sees exactly the pre-S78 window.
---
---`context._fad_pass` marks which pass is running; the chain re-check inside a
---pass re-enters the public function with the mark set and so stays in that
---pass. Cleared on the way out.
---
---Ruling LS-c (S78 F1, the session owner): a Landshift cast in pass 2 (by the
---initiative seat) gives the non-initiative seat NO re-response -- the printed
---pass is not re-run after it. Once per window per seat: each seat is asked in
---its own pass only (the chain re-check inside a pass stays in that pass).
---@param context table the declaration's context (Actions.begin_activation's `first_ctx`)
---@param on_done fun(result: table)|nil
---@return table|nil
local function _first_activator_window(context, on_done)
    local function combine(r1, r2)
        return {
            responded = ((r1 and r1.responded) or (r2 and r2.responded)) and true or false,
            cancelled = (r2 and r2.cancelled) and true or false,
        }
    end
    local function second_pass_wanted(r1)
        return not (r1 and r1.cancelled) and not context.initiative_seized and State.initiative ~= nil
    end
    context._fad_pass = "printed"
    if on_done then
        local combined = nil
        _check_timing_window_once("first_activator_declared", context, function(r1)
            if not second_pass_wanted(r1) then
                context._fad_pass = nil
                combined = r1
                on_done(r1)
                return
            end
            context._fad_pass = "any_seat"
            _check_timing_window_once("first_activator_declared", context, function(r2)
                context._fad_pass = nil
                combined = combine(r1, r2)
                on_done(combined)
            end)
        end)
        return combined
    end
    local r1 = _check_timing_window_once("first_activator_declared", context)
    if r1 == nil or not second_pass_wanted(r1) then
        -- nil: the printed pass is still resolving (a resolver took
        -- ownership); the legacy sync arm cannot wait for it, so no second pass.
        context._fad_pass = nil
        return r1
    end
    context._fad_pass = "any_seat"
    local r2 = _check_timing_window_once("first_activator_declared", context)
    context._fad_pass = nil
    return combine(r1, r2)
end

---Check a timing window: scan for playable reactive swifts, prompt, resolve.
---See `_check_timing_window_once` for the hybrid sync / continuation API; this
---front door only routes `first_activator_declared` through its two-seat
---wrapper (S78).
---@param window_type string Timing window identifier
---@param context table Event context (player_key, target_id, card_type, etc.)
---@param on_done? fun(result: table) Optional continuation
---@return table|nil {responded=bool, cancelled=bool} when sync, nil when suspended
function SpellsSwift.check_timing_window(window_type, context, on_done)
    if window_type == "first_activator_declared" and type(context) == "table" and context._fad_pass == nil then
        return _first_activator_window(context, on_done)
    end
    if window_type == "enemy_activation_start" and type(context) == "table" and context._eas_pass == nil then
        return SpellsSwift._activation_start_window(context, on_done)
    end
    if window_type == "after_attack_roll" and type(context) == "table" and context._aar_pass == nil then
        return SpellsSwift._after_roll_window(context, on_done)
    end
    return _check_timing_window_once(window_type, context, on_done)
end

---S257 (owner ruling 2026-12-16): `after_attack_roll` asks BOTH seats. Brewing Fate and Fortune's Favor say "After
---a player makes an attack roll", so the attacker's seat may play them on its own roll. The window runs twice on the
---SAME context, `_activation_start_window`'s shape: the printed pass at the defender's owner exactly as before, then,
---unless that pass was cancelled or either unit is gone, a second pass at the OTHER seat (the printed responder's
---opponent; the attacker's owner unless a redirect made a same-owner attack) that scans only the cards whose
---`timing.any_seat` is true. `context._aar_seat` names that seat. A pass with nothing to offer delivers
---at once with no prompt. Once per window per seat (S78's ruling LS-c): the defender's pass is not re-run after an
---attacker's cast. Every attack pipeline opens this window through here (Actions.perform_attack and
---Actions.after_attack_roll_then: retaliations, free hits, granted attacks, Fang). `context._aar_pass` marks the pass;
---the chain re-check inside a pass stays in that pass; cleared on the way out.
---@param context table { attacker_id, target_id, attack_type, die_value }
---@param on_done fun(result: table)|nil
---@return table|nil
function SpellsSwift._after_roll_window(context, on_done)
    local function combine(r1, r2)
        return {
            responded = ((r1 and r1.responded) or (r2 and r2.responded)) and true or false,
            cancelled = ((r1 and r1.cancelled) or (r2 and r2.cancelled)) and true or false,
        }
    end
    -- The printed pass asks the defender's owner; the second pass asks the other seat.
    local tgt0 = State.units[context.target_id]
    local printed_seat = tgt0 and tgt0.owner or nil
    local other_seat = nil
    if printed_seat == "player1" then
        other_seat = "player2"
    elseif printed_seat == "player2" then
        other_seat = "player1"
    end
    local function second_pass_wanted(r1)
        if r1 and r1.cancelled then
            return false
        end
        return other_seat ~= nil and State.units[context.attacker_id] ~= nil and State.units[context.target_id] ~= nil
    end
    local function clear()
        context._aar_pass = nil
        context._aar_seat = nil
    end
    context._aar_pass = "printed"
    if on_done then
        local combined = nil
        local handed_back = false
        local function hand_back(result)
            if handed_back then
                return
            end
            handed_back = true
            clear()
            combined = result
            on_done(result)
        end
        _check_timing_window_once("after_attack_roll", context, function(r1)
            if not second_pass_wanted(r1) then
                hand_back(r1)
                return
            end
            -- The second pass may run after the printed pass's prompt, outside any caller's pcall:
            -- a throw in the PASS's own work is logged and the roll goes on with the printed pass's
            -- result, once. S258: only the pass is protected. A result it delivers inline is held
            -- and handed back after the pcall, so a throw in the caller's continuation (resolve,
            -- damage, callbacks) reaches the caller as it did before S257.
            local inside = true
            local held = nil
            local ok, err = pcall(function()
                context._aar_pass = "any_seat"
                context._aar_seat = other_seat
                _check_timing_window_once("after_attack_roll", context, function(r2)
                    if inside then
                        held = { r2 }
                        return
                    end
                    hand_back(combine(r1, r2))
                end)
            end)
            inside = false
            if not ok then
                if printToAll then
                    printToAll("[after_attack_roll] second pass failed: " .. tostring(err), { r = 1, g = 0.4, b = 0.4 })
                end
                if held then
                    hand_back(combine(r1, held[1]))
                else
                    hand_back(r1)
                end
                return
            end
            if held then
                hand_back(combine(r1, held[1]))
            end
        end)
        return combined
    end
    local r1 = _check_timing_window_once("after_attack_roll", context)
    if r1 == nil or not second_pass_wanted(r1) then
        clear()
        return r1
    end
    context._aar_pass = "any_seat"
    context._aar_seat = other_seat
    local r2 = _check_timing_window_once("after_attack_roll", context)
    clear()
    return combine(r1, r2)
end

---S222 (Lobotomy): `enemy_activation_start` asks BOTH seats. Lobotomy is
---castable "as a player chooses a unit to activate but before that unit is
---activated" by either player, but the window has one printed responder (the
---activating unit's opponent -- Curse of Lethargy's, Speak no Evil's). So the
---window runs twice on the SAME context, `_first_activator_window`'s shape:
---the printed pass exactly as before, then -- unless that pass was cancelled
---or the activating unit is gone -- an any-seat pass at the activating unit's
---owner that scans only the cards whose `timing.any_seat` is true. A pass with
---nothing to offer delivers at once with no prompt, so a table with no
---Lobotomy in hand sees exactly the pre-S222 window. Once per window per
---seat: the printed pass is not re-run after an any-seat cast (S78's ruling
---LS-c, the same shape). `context._eas_pass` marks the pass; cleared on the way out.
---@param context table { unit_id }
---@param on_done fun(result: table)|nil
---@return table|nil
function SpellsSwift._activation_start_window(context, on_done)
    local function combine(r1, r2)
        return {
            responded = ((r1 and r1.responded) or (r2 and r2.responded)) and true or false,
            cancelled = ((r1 and r1.cancelled) or (r2 and r2.cancelled)) and true or false,
        }
    end
    local function second_pass_wanted(r1)
        return not (r1 and r1.cancelled) and State.units[context.unit_id] ~= nil
    end
    context._eas_pass = "printed"
    if on_done then
        local combined = nil
        _check_timing_window_once("enemy_activation_start", context, function(r1)
            if not second_pass_wanted(r1) then
                context._eas_pass = nil
                combined = r1
                on_done(r1)
                return
            end
            context._eas_pass = "any_seat"
            _check_timing_window_once("enemy_activation_start", context, function(r2)
                context._eas_pass = nil
                combined = combine(r1, r2)
                on_done(combined)
            end)
        end)
        return combined
    end
    local r1 = _check_timing_window_once("enemy_activation_start", context)
    if r1 == nil or not second_pass_wanted(r1) then
        context._eas_pass = nil
        return r1
    end
    context._eas_pass = "any_seat"
    local r2 = _check_timing_window_once("enemy_activation_start", context)
    context._eas_pass = nil
    return combine(r1, r2)
end

---A proactive swift's cast once its cost is paid (S72): the activation flags,
---on_spell_played, the frame push, the counter-spell window, the resolver and
---the tail -- moved verbatim out of the `Spells.play_spell` wrapper below so the
---payment can suspend on the `soul_sacrifice` prompt before any of it.
---@return table|nil the cast's synchronous result, nil when suspended
local function _proactive_swift_after_payment(player_key, card_name, targets, callback, card, def, cost)
    -- Set activation flags (swifts don't set channel_played). Guarded (S72
    -- review lens A MINOR-3): this runs on the far side of the soul_sacrifice
    -- prompt; no seat path ends the activation while it is up, a driver can.
    local act = State.current_activation
    -- S125: an extra-channel grant (Spells.extra_channel_holds) is spent by
    -- this cast's payment, as the channel door spends it.
    local extra = Spells.extra_channel_holds and Spells.extra_channel_holds(player_key)
    if extra then
        act._extra_channel_for = nil
    end
    -- R28-c (S79): the activation owner's flags only -- a swift the NON-active
    -- seat casts through the R-28 quiet-point window (or Echo of Sarstan's
    -- tutored cast) marks nothing on the active unit's activation.
    if act and Spells.caster_owns_activation(player_key) then
        -- QK-a (S79): a quickened channel does not count toward the limit.
        if card.card_type == "channel" and not extra and not Spells.quicken_holds(player_key, def) then
            act.channel_played = true
        end
        act.spell_played = true
    end
    -- SS-a (S79 F1): the per-seat record, unconditionally.
    Spells.mark_spell_played(player_key)
    -- S209 review fix (F1): a channel played here counts for For Hate's Sake's
    -- Quicken, as at the channel door. No channel reaches this door today (s79
    -- QK4'); a swift is never marked (mark_channel_played reads the card type).
    Spells.mark_channel_played(player_key, card.card_type)
    -- S74 (register S-21): the proactive swift spends the Spell Focus discount
    -- it was priced with, after the payment -- exactly as the channel door.
    Spells.consume_spell_focus(player_key)

    -- S199 fix round (F8): why the price paid was raised (nil without Disruptor),
    -- read at payment; the cast line says it when the swift resolves.
    local cost_note = Spells.disruptor_note(player_key, card_name, cost)

    -- S273 fix round (F5): a held walk (Phases.slot_commits_cast). S276 (owner
    -- ruling 2026-12-21): it is resumed after the spell-played reactions and the
    -- counter window let the swift resolve (`after_window`, below), and
    -- `on_spell_played` fires here, at payment, as for every cast.
    local held_walk = Phases and Phases.has_deferred_walk and Phases.has_deferred_walk(targets)
    -- S276 fix round (A-B1): paid -- the held record no longer reads as a cast being paid for.
    if held_walk then
        Phases.mark_deferred_paid(targets)
    end

    -- Fire spell played event
    Events.fire("on_spell_played", {
        player_key = player_key,
        card_name = card_name,
        card_type = card.card_type,
        targets = targets,
        cost_note = cost_note,
    })

    -- Phase 2F: counter-spell window for proactive swifts.
    -- S72 S1: the frame is the per-cast record.
    local frame = {
        type = "spell",
        source_id = card_name,
        context = Spells.cast_frame_context(player_key, card_name, cost, { cost_note = cost_note }),
    }
    ResolutionStack.push(frame)

    local sync_result = nil
    -- S73: what the resolver was actually handed (targets, trigger context).
    local dispatched = nil
    local dispatched_context = nil
    -- Playtest fix (B): the cast line was said at dispatch (Spells.announce_cast)
    local announced = false
    -- S73 F3 (owner ruling: the pre-resolution reload hole): the cast is
    -- PAID, so its tail record opens here -- before the counter window, the
    -- Spell Immunity walk and the resolver, any of which can raise a prompt --
    -- and `close_out` REUSES it (the channel door's shape; F2 opened it at
    -- dispatch for the delegating effects only).
    local early_tail = Spells.open_cast_tail({
        player_key = player_key,
        card_name = card_name,
        from_hand = true,
        pile = "discard",
        pile_owner = player_key,
        source = "spell_played",
    })
    -- S138 (owner ruling, round 7 U-13): out of the hand while it resolves.
    Spells.hold_cast_card(early_tail)
    local function finish(swift_counter_cancelled)
        local function close_out()
            ResolutionStack.pop()

            -- Fire spell resolved ASYNC -- same reasoning as the reactive
            -- emitter above: Warding Insight's whole trigger set is
            -- swift-typed, so a bare fire here loses the prompt.
            local tail_ran = false
            -- S73 fix round: this terminal's plain-data record (the reload hole).
            local tail = nil
            local function post_resolved()
                if tail_ran then
                    return
                end
                tail_ran = true
                Spells.close_cast_tail(tail)

                -- Move card from hand to discard (S138: Spells.take_cast_card)
                Spells.take_cast_card(tail, player_key, card_name)
                table.insert(State.players[player_key].discard, card_name)
                Events.fire("on_card_discarded", {
                    player_key = player_key,
                    card_name = card_name,
                    source = "spell_played",
                    -- S236 (owner's ruling): a cancelled spell's card is discarded (Cursed Resolve pays)
                    cancelled = swift_counter_cancelled and true or nil,
                })
                -- S318 (triage7 M26): a Reversion-cancelled card leaves the discard again at once
                if swift_counter_cancelled then
                    Spells.hold_reverted_card(card_name)
                end

                -- 🔴 REPORT CANCELLATION, exactly as the channel path does.
                -- S28 Wave 3 made `Spells.play_spell` carry `cancelled` so
                -- Runefold Acquisition can honour its printed text ("After
                -- RESOLVING its effects, banish that spell") and leave a
                -- countered spell in the discard. But SpellsSwift MONKEY-PATCHES
                -- play_spell, so a swift never reaches that emitter -- and 20
                -- Runefold-eligible elite swifts were still being banished after
                -- being countered. Verified end to end by the Wave 3 independent
                -- verifier (Seize the Initiative recalled, answered with a
                -- counter: discard 0, banish 1, physical mirror fired).
                -- `swift_counter_cancelled` is already in scope here; it was
                -- simply not being passed on.
                sync_result = { valid = true, cancelled = swift_counter_cancelled and true or false }
                -- S223: the cancelled card is in its caster's discard -- Expropriate's replay
                -- (Spells.run_after_cancel).
                if swift_counter_cancelled and Spells.after_cancel_here(player_key, card_name) then
                    local res = sync_result
                    Spells.run_after_cancel(player_key, card_name, player_key, function()
                        if callback then
                            callback(res)
                        end
                    end)
                    return
                end
                if callback then
                    callback(sync_result)
                end
            end

            -- S72 S3: the printed cost and the healed ids, off this cast's frame.
            -- S73 (the replay seam): `effect`, the targets as dispatched ({}
            -- when nothing was -- countered, or voided by Spell Immunity), the
            -- trigger context the resolver was handed (an inherited reaction
            -- window's, else nil) and `affected`.
            --
            -- ⚠️ `cancelled` HERE MEANS COUNTERED ONLY (S73 fix round, owner
            -- ruling: the meaning is kept) -- the channel door's reading. A
            -- swift voided by Spell Immunity reports `cancelled = false` with
            -- `dispatched_targets = {}` and an empty `affected`. Only the
            -- REACTIVE emitter above folds the void into `cancelled`.
            tail = early_tail
            Events.fire_async("on_spell_resolved", {
                player_key = player_key,
                card_name = card_name,
                card_type = card.card_type,
                targets = targets,
                cancelled = swift_counter_cancelled,
                spell_cost = frame.context.printed_cost,
                healed_ids = Spells.healed_ids_of(frame),
                effect = def and def.effect or nil,
                dispatched_targets = dispatched or {},
                trigger_context = dispatched_context,
                affected = Spells.affected_of(frame),
                cost_note = frame.context.cost_note,
                announced = announced or nil,
            }, post_resolved)
        end

        -- Resolve swift effect (unless countered)
        if swift_counter_cancelled then
            close_out()
            return
        end

        -- Spell Immunity (S25 Stage E, gap 7). Until now this branch --
        -- everything the _swift_resolvers membership test diverts away
        -- from Spells.play_spell -- never reached
        -- Spells._filter_immune_targets at all, so no swift spell had
        -- ever offered a Spell-Immune target the prompt.
        --
        -- The gate is synchronous unless a target actually has the
        -- skill (see _gate_swift_immunity), so `sync_result` is still
        -- assigned before `return sync_result` below on every cast that
        -- raises no prompt -- the return contract legacy callers rely
        -- on. An immune target takes the documented nil-return branch,
        -- the same one the counter-spell window has always had.
        -- S133: the gate reads the same inherited window context the dispatch
        -- below computes (its attacker is asked for the attack swifts).
        local gate_reaction = SpellsSwift.open_reaction and SpellsSwift.open_reaction()
        local gate_context = nil
        if
            gate_reaction
            and def.timing
            and def.timing.window == gate_reaction.window
            and gate_reaction.responder == player_key
        then
            gate_context = gate_reaction.context
        end
        _gate_swift_immunity(def, card_name, targets, function(dispatch_targets)
            if not dispatch_targets then
                close_out()
                return
            end
            -- Slot 4 is nil: a proactive cast has no triggering event.
            -- Unchanged from before S28 -- this site always called the
            -- resolver with 3 args, so trigger_context was already nil
            -- here -- and every one of the 13 resolvers that reads it
            -- guards on it being absent.
            -- 🔴 THE OPEN WINDOW'S TRIGGER CONTEXT, NOT A BARE NIL.
            --
            -- This is the PROACTIVE swift dispatch, and it passed nil
            -- unconditionally. Since S32 Stage D a reaction-only swift
            -- reaches it in exactly one situation: its own window is open
            -- and this caster is its responder — which is Echo of
            -- Sarstan's whole clause, since Echo tutors a swift from its
            -- own window and casts it free through here.
            --
            -- MEASURED before the fix: Echo tutoring **Retribution** —
            -- legal, same window, basic rank — cast it with
            -- `trigger_context = nil`, and `_swift_resolvers["retribution"]`
            -- reads `trigger_context` and NOTHING ELSE. Three echo for the
            -- Echo, the card revealed and moved, and no reflection: a
            -- "charges and lies" card produced by the one door the gate
            -- deliberately leaves open. If the window is what makes the
            -- cast legal, the window's context is what the cast is about.
            local open_reaction = SpellsSwift.open_reaction and SpellsSwift.open_reaction()
            local inherited_context = nil
            if
                open_reaction
                and def.timing
                and def.timing.window == open_reaction.window
                and open_reaction.responder == player_key
            then
                inherited_context = open_reaction.context
            end
            dispatched = Spells._copy_targets(dispatch_targets)
            dispatched_context = inherited_context
            if Spells.announce_cast then
                announced = Spells.announce_cast({
                    player_key = player_key,
                    card_name = card_name,
                    targets = targets,
                    dispatched_targets = dispatched,
                    cost_note = frame.context.cost_note,
                })
            end
            SpellsSwift.resolve_swift_effect(def, card_name, dispatch_targets, player_key, inherited_context, close_out)
        end, gate_context)
    end

    local counter_context = {
        player_key = player_key,
        card_name = card_name,
        card_type = card.card_type,
        -- S289 (December 2026 FAQ pp27-29): no targets in the counter window (Spells.play_spell).
    }

    -- S276 (owner ruling 2026-12-21): after the reactions and the counter
    -- window. A held walk is resumed only for a swift that goes on to resolve;
    -- a cancelled one asks nobody, shows nothing and rolls nothing (its record
    -- is dropped, the cost stays spent), as at the channel door.
    local window_done = false
    local function after_window(cancelled)
        if window_done then
            return
        end
        window_done = true
        if held_walk then
            if cancelled then
                Phases.drop_deferred_walk(targets)
            elseif
                Phases.resume_deferred_walk(targets, function()
                    Spells.fire_targets_declared({
                        player_key = player_key,
                        card_name = card_name,
                        card_type = card.card_type,
                        targets = targets,
                    })
                    finish(false)
                end)
            then
                return
            end
        end
        finish(cancelled)
    end

    local function open_counter_window()
        if callback then
            SpellsSwift.check_timing_window(
                "spell_play",
                counter_context,
                once(function(counter_res)
                    after_window(counter_res and counter_res.cancelled or false)
                end)
            )
        else
            local counter_res = SpellsSwift.check_timing_window("spell_play", counter_context)
            after_window(counter_res and counter_res.cancelled or false)
        end
    end

    -- S206: the spell-played reactions (Spellbreaker) answer first; a cancel
    -- skips the counter window and settles the swift as a cancelled one.
    local function ask_reactions()
        Spells.spell_played_reactions({
            player_key = player_key,
            card_name = card_name,
            card_type = card.card_type,
            targets = targets,
            door = "proactive",
            cost = cost,
            async = callback ~= nil,
        }, function(reaction)
            if reaction.cancelled then
                after_window(true)
                return
            end
            open_counter_window()
        end)
    end

    -- S273 / S276: payment -> on_spell_played -> reactions -> counter window ->
    -- (not cancelled) a held walk's remaining slots -> Spell Immunity -> resolver.
    ask_reactions()

    return sync_result
end

-- =========================================================
-- S79 (register R-28): the quiet-point window for the NON-active seat
-- =========================================================
--
-- game_rules.md section 7.2: a swift "can be played at any time during the
-- Action phase, including during an opponent's activation". Until S79 a
-- PROACTIVE swift reached the engine only through the active player's own
-- menu / card drop, so the other seat could never play one on the opponent's
-- turn. Delegated rulings (S79, the session owner):
--
--   R28-a  A window at every QUIET POINT of an activation -- each time the
--          active player's `action_choose_action` menu is about to be raised
--          (Phases._prompt_action, the one raiser: the first menu after the
--          "whenever you activate" triggers and every re-raise after an
--          action or a spell). Offered to the NON-active seat: its proactive
--          swifts (`SpellsSwift.proactive_window_swifts`). It answers by
--          casting one -- after which the SAME seat is asked again at the same
--          quiet point (the swift chain re-check's shape) -- or by passing,
--          which raises the menu exactly as before. NO prompt at all when the
--          seat holds nothing castable, has its reaction prompts off
--          (`State.swift_prompts_on`; no "you could have" notice -- the seat can
--          still cast on its own turn, so a miss here is not lost), or is a bot
--          seat (a bot is never PROMPTED here: it is asked silently through
--          SpellsSwift.bot_proactive_chooser, BOT3-w / BOT3-ctl-8. The old
--          "never asked" convention of Necrophage / Mystic Reverberation /
--          Sentinel was lifted in S92, M5-ctl-3, for a driven bot). Nothing
--          opens inside a declared-but-unresolved step (R-9): the window also
--          stays shut while a resolution frame or a reaction window is open,
--          and inside a sub-activation (Last Wail, Entrap the Mind).
--   R28-b  NO window between activations (`action_select_unit`). A cast
--          "between activations" is equivalent to one at the next quiet
--          point: the opponent's at the next activation's first menu (this
--          window, raised before any action of it), the active player's from
--          their own menu. Nothing can happen between the two moments that a
--          swift could have answered, so the extra door would add a prompt per
--          hand-off for no reachable difference.
--   R28-c  The cast spends nothing of the ACTIVE unit's: no AP (no AP is ever
--          charged for a spell), no `channel_played` / `spell_played`
--          (Spells.caster_owns_activation gates both cast doors), no Spell
--          Focus of the active unit's owner (Spells.spell_focus_applies is
--          already seat-keyed). Soul Sacrifice is never offered -- its bearer
--          must be the CASTER's active unit (Spells.soul_sacrifice_unit), so it
--          reads nil for this seat by construction. Catalyst works per its
--          rules (a bearer the caster owns within 6" of the active unit) --
--          the payment is `Spells.pay_cast_cost` through Spells.play_spell, so
--          no separate Spells.offer_catalyst call is owed (G43), and no printed
--          cost is read here (G44).
--   R28-d  While the window is up its owner may also DROP the card
--          (main.lua `_handle_proactive_window_card_drop`), owner-checked
--          against the window's seat and screened against `available_swifts`.
--   R28-e  The per-card audit: the proactive swifts are Brutal Outburst,
--          Somber Surrender, Endless Rage (no `timing`; Endless Rage since S79
--          F1, R28-h) and Death Undone, Drown in Oblivion, Enforce Balance
--          (`timing.window = "any_time"`), plus the two QUICKENED channels
--          while their Quicken holds for the caster (R28-g: Consume Carcass,
--          Ravenous Swarm). Every one reads literally for a caster who is not
--          active -- "this activation" is the activation in progress, "you" /
--          "an ally" / "an opponent" are the caster's own -- so none is refused
--          at this door (`PROACTIVE_WINDOW_REFUSED` is the mechanism, empty).
--          R-28's own list named seven unquickened CHANNELS (Answer the Call,
--          Deadly Bargain, Decree of Valcaris, Forced March, Nature's Wrath,
--          Second Wind, Shatter): such a channel is the active seat's only
--          (can_play_spell's "not your unit's activation"), and section 7.2's
--          "any time" is a swift's rule, so none of them is offered here.

---Proactive swifts this door REFUSES by name, with the reason (R28-e). A card
---whose text plainly assumes its caster is the active player would be listed
---here; none of the six does. Kept as the one place such a card is named.
---@type table<string, string>
SpellsSwift.PROACTIVE_WINDOW_REFUSED = {}

---The swifts `pk` could cast RIGHT NOW at a quiet point of the opponent's
---activation (R28-a): in hand, a swift, not reaction-only (no `timing`, or
---`any_time`), not refused by R28-e, legal by `Spells.can_play_spell` (phase,
---activation, echo / Catalyst affordability -- it has no owner check for a
---swift, so no widening was needed), and LIVE: the same predicate the reaction
---windows use (`SpellsSwift.is_reaction_live`), so a card is never offered
---whose picker would open empty. One entry per name.
---
---R28-g (S79 F1): plus a QUICKENED channel -- Consume Carcass, Ravenous Swarm
---("can be played at any time you could play a swift") -- while its Quicken
---holds for THIS seat (`Spells.quicken_holds`, owner-correct). The same two
---screens apply; can_play_spell's owner check is skipped exactly when the
---Quicken holds.
---@param pk string
---@return string[]
function SpellsSwift.proactive_window_swifts(pk)
    local out = {}
    local player = State.players and State.players[pk]
    if not player then
        return out
    end
    local seen = {}
    for _, c in ipairs(player.hand or {}) do
        local card = CARD_DB and CARD_DB[c]
        local def = Spells.DEFINITIONS and Spells.DEFINITIONS[c]
        if
            not seen[c]
            and card
            and (card.card_type == "swift" or (card.card_type == "channel" and Spells.quicken_holds(pk, def)))
            and def
            and not SpellsSwift.is_reaction_only(c)
            and SpellsSwift.PROACTIVE_WINDOW_REFUSED[c] == nil
            and SpellsSwift.free_copies(pk, c) > 0
        then
            seen[c] = true
            local ok_check, check = pcall(Spells.can_play_spell, pk, c)
            if
                ok_check
                and type(check) == "table"
                and check.valid
                and SpellsSwift.is_reaction_live(c, "proactive_window", nil, pk)
            then
                table.insert(out, c)
            end
        end
    end
    return out
end

---Cast `card_name` for `pk` from the window (R28-a / R28-c): walk its own
---target shape at the CASTER's seat, then `Spells.play_spell` -- the ordinary
---proactive cast door, so the counter window opens at the active seat, Spell
---Immunity walks, Catalyst is offered and the card is discarded by the caster.
---`on_done(true)` once a cast has resolved (countered counts: the card was
---played); `on_done(false)` when nothing was spent -- a cancelled pick, an
---empty pick, a refused render, or a refused cast -- and then a card DROPPED
---into the window (R28-d) is flown home.
---@param pk string
---@param card_name string
---@param on_done fun(cast: boolean)
local function _proactive_window_cast(pk, card_name, on_done)
    local finished = false
    local function finish(cast)
        if finished then
            return
        end
        finished = true
        on_done(cast)
    end
    local def = Spells.DEFINITIONS[card_name]
    local function dropped()
        local drop = Bridge and Bridge._pending_spell_drop
        return type(drop) == "table" and drop.player_key == pk and drop.card_name == card_name
    end
    local function release()
        if dropped() and Bridge.release_spell_drop then
            Bridge.release_spell_drop()
        end
    end
    local function cancel()
        release()
        finish(false)
    end
    local function cast(targets)
        -- Read before the cast: the on_spell_resolved listener consumes the
        -- capture of a dragged card as the cast resolves.
        local was_dragged = dropped()
        Spells.play_spell(pk, card_name, targets or {}, function(result)
            if type(result) == "table" and result.valid == false then
                if printToAll then
                    if result.reason == "cancelled" then
                        -- S193 (R-H2): never cast, the card stays hidden.
                        Spells.tell_seat(pk, tostring(card_name) .. ": cast cancelled", { r = 0.8, g = 0.8, b = 0.8 })
                    else
                        -- S199 fix round (F8): with the Disruptor note when it raised the price
                        printToAll("Spell failed: " .. Spells.refusal_words(result), { r = 1, g = 0.4, b = 0.4 })
                    end
                end
                cancel()
                return
            end
            -- A HUD click has no captured physical card: the logical card is
            -- in the discard now, so move the physical one out of the hand by
            -- name -- the reactive swift's mirror (Bridge's reactive listener).
            if not was_dragged and Bridge and Bridge.discard_hand_card_by_name then
                pcall(Bridge.discard_hand_card_by_name, pk, card_name)
            end
            finish(true)
        end)
    end
    local pick_opts = {
        on_targets = function(picked)
            -- S273 fix round (F5): a walk held in front of a slot that commits
            -- the cast (Phases.slot_commits_cast) hands over its answers so far,
            -- possibly none; both paid stages (the channel door's and
            -- _proactive_swift_after_payment) resume it. Not an empty pick.
            if (not picked or #picked == 0) and not Phases.has_deferred_walk(picked) then
                cancel()
                return
            end
            cast(picked)
        end,
        on_cancel = cancel,
        on_refused = cancel,
    }
    if def and def.target_slots then
        Phases._walk_target_slots(pk, card_name, def, pick_opts)
    elseif def and def.target_filter then
        Phases._prompt_spell_target(pk, card_name, def, pick_opts)
    else
        cast({})
    end
end
-- Exported for its spec only (S193 review R-H2: spec/s193_f4_hidden_card_lines_spec.lua).
SpellsSwift._proactive_window_cast = _proactive_window_cast

---R28-f (S79 F1, delegated ruling): A PASS HOLDS UNTIL THE GAME STATE CHANGES.
---The plain-data fingerprint of everything a quiet point could differ by: the
---active unit and its AP, the free move / free attack flags, both seats' echo,
---hand and discard sizes, the unit count, and the sum of health and positions.
---A Pass (or a cancelled window cast -- nothing spent) stores it on the
---activation (`act._quiet_pass_fp`, serialized with it); the window is skipped
---while the live fingerprint still equals it. So a re-raise with nothing
---resolved -- the active player cancelling their own picker, a refused drag, a
---junk answer, a refused Undo / End, a reload of a passed menu -- does not
---re-ask; a resolved action or spell, or an Undo that actually moved
---something, does.
---@return string|nil
function SpellsSwift.quiet_point_fingerprint()
    local act = State.current_activation
    if not act then
        return nil
    end
    local parts = {
        tostring(act.unit_id),
        tostring(act.ap),
        tostring(act.free_move == true),
        tostring(act.free_melee_attack == true),
        tostring(act.dash_available == true),
        tostring(act.dash_used == true),
        tostring(act.sm_free_used == true),
    }
    for _, pk in ipairs({ "player1", "player2" }) do
        local p = State.players and State.players[pk] or {}
        table.insert(parts, tostring(p.echo) .. "/" .. #(p.hand or {}) .. "/" .. #(p.discard or {}))
    end
    local n, hp, pos = 0, 0, 0
    for _, u in pairs(State.units or {}) do
        n = n + 1
        hp = hp + (tonumber(u.health) or 0)
        local p = u.position
        if type(p) == "table" then
            pos = pos + (tonumber(p[1] or p.x) or 0) + (tonumber(p[2] or p.y) or 0) + (tonumber(p[3] or p.z) or 0)
        end
    end
    table.insert(parts, string.format("%d/%d/%.3f", n, hp, pos))
    return table.concat(parts, "|")
end

---R28-a: offer the quiet-point window to the NON-active seat, if it is owed.
---Returns true when the window was raised -- the caller (Phases._prompt_action)
---must then NOT raise its menu: `hooks.on_pass()` raises it (a Pass, a junk
---answer, a cancelled or refused cast, a refused render), `hooks.on_cast()`
---runs after a resolved cast (Phases re-enters the quiet point, which asks the
---same seat again). False -- zero cost, nothing raised -- for every gate in
---the R28-a block above.
---
---S85 (BOT3-w): a BOT seat is never prompted. After the same gates (EXCEPT the
---per-seat Reactions toggle, a human preference -- S85 fix round 1, BOT3-ctl-9)
---the registered `SpellsSwift.bot_proactive_chooser(seat, { active_pk,
---unit_id, available_swifts })` is asked synchronously: nil, a fault or an
---unoffered name -> false with nothing raised or written; an offered name ->
---`_proactive_window_cast` at the bot seat and true. The chooser may return a
---second value, `fin(cast)`, called once the cast settles (or is refused) so
---the bot can drop the plan it armed for the walk.
---@param active_pk string the active unit's owner
---@param unit_id string the active unit
---@param hooks table { on_pass: fun(), on_cast: fun() }
---@return boolean raised
function SpellsSwift.offer_proactive_window(active_pk, unit_id, hooks)
    if State.game_result or (active_pk ~= "player1" and active_pk ~= "player2") then
        return false
    end
    local seat = (active_pk == "player1") and "player2" or "player1"
    -- S85 (BOT3-w, owner ruling 2026-11-03: "decide silently"). A bot seat is
    -- never PROMPTED; it is asked through the hook bot.lua registers
    -- (`SpellsSwift.bot_proactive_chooser`), nil-safe so this module never
    -- requires Bot. No hook -> false, exactly the pre-S85 early return.
    -- S152: a REMOTE seat is prompted like a human (State.bot_picks).
    local bot_seat = State.bot_picks and State.bot_picks(seat) or false
    local chooser = SpellsSwift.bot_proactive_chooser
    if bot_seat and type(chooser) ~= "function" then
        return false
    end
    if not bot_seat and not State.swift_prompts_on(seat) then
        return false
    end
    local act = State.current_activation
    if not act or act.is_sub_activation or act.unit_id ~= unit_id then
        return false
    end
    -- R-9: no window inside a declared-but-unresolved step.
    if (ResolutionStack and ResolutionStack.depth and ResolutionStack.depth() > 0) or _open_reaction ~= nil then
        return false
    end
    -- R28-f: the seat passed at this very state already.
    if act._quiet_pass_fp ~= nil and act._quiet_pass_fp == SpellsSwift.quiet_point_fingerprint() then
        return false
    end
    local available = SpellsSwift.proactive_window_swifts(seat)
    if #available == 0 then
        return false
    end
    -- R28-f: a Pass records the state it was given at.
    local function record_pass()
        local live = State.current_activation
        if live then
            live._quiet_pass_fp = SpellsSwift.quiet_point_fingerprint()
        end
    end
    if bot_seat then
        -- BOT3-w: synchronous, and SILENT when it declines -- no prompt, no
        -- "thinking" banner, no chat line, no fingerprint written: the human
        -- cannot tell a bot holding nothing from a bot holding a swift it
        -- chose not to cast. A faulting chooser is a decline (pcall'd, quiet).
        local ok_choice, name, fin = pcall(chooser, seat, {
            active_pk = active_pk,
            unit_id = unit_id,
            available_swifts = available,
        })
        local function settle(cast)
            if type(fin) == "function" then
                pcall(fin, cast)
                fin = nil
            end
        end
        if not ok_choice or type(name) ~= "string" then
            return false
        end
        local offered = false
        for _, n in ipairs(available) do
            if n == name then
                offered = true
                break
            end
        end
        if not offered then
            settle(false)
            return false
        end
        -- Only an actual cast is shown: the window's own cast path, walked at
        -- the bot's seat (its slot prompts are the bot's to answer), exactly
        -- as a human's answer to the window would take.
        if Bridge and Bridge.clear_unit_buttons then
            Bridge.clear_unit_buttons()
        end
        -- S85 fix round 1 (MINOR-5): a local pcall plus a latch, so the active
        -- player's menu is raised EXACTLY ONCE. Once either hook has run, the
        -- menu is (or will be) raised by it, so a throw after that reports
        -- true -- Phases must not raise a second one; a throw before it reports
        -- false and Phases raises the menu itself. Beaconed either way.
        local hooked = false
        -- S138 fix round: a throw out of the cast strands its held card
        -- (Spells.hold_cast_card); the catch returns it.
        local tails_before = #Spells._open_tails
        local ok_cast, cast_err = pcall(_proactive_window_cast, seat, name, function(cast)
            settle(cast)
            hooked = true
            if cast then
                hooks.on_cast()
            else
                record_pass()
                hooks.on_pass()
            end
        end)
        if not ok_cast then
            Spells.drop_cast_tails_after(tails_before)
            settle(false)
            if printToAll then
                printToAll(
                    "[swift] the bot's quiet-point cast failed: " .. tostring(cast_err),
                    { r = 1, g = 0.4, b = 0.4 }
                )
            end
            return hooked
        end
        return true
    end
    if Bridge and Bridge.clear_unit_buttons then
        Bridge.clear_unit_buttons()
    end
    local answered = false
    local function pass()
        if answered then
            return
        end
        answered = true
        record_pass()
        hooks.on_pass()
    end
    State.set_pending_decision({
        type = "proactive_swift_window",
        player_key = seat,
        context = {
            unit_id = unit_id,
            available_swifts = available,
        },
        -- A render that could not be painted is a Pass: the menu follows.
        on_refused = pass,
        callback = function(choice)
            local name = type(choice) == "table" and choice.card_name or nil
            if name == nil then
                pass()
                return
            end
            local offered = false
            for _, n in ipairs(available) do
                if n == name then
                    offered = true
                    break
                end
            end
            if not offered then
                -- Public chat: the card was in a hidden hand, so it is not named.
                if printToAll then
                    printToAll(
                        "[swift] that card was not offered in this window -- ignoring it.",
                        { r = 1, g = 0.7, b = 0.4 }
                    )
                end
                pass()
                return
            end
            answered = true
            _proactive_window_cast(seat, name, function(cast)
                if cast then
                    hooks.on_cast()
                else
                    -- Nothing was spent: a cancelled cast is a Pass, so the
                    -- seat is not asked again here (no ask-cancel loop).
                    record_pass()
                    hooks.on_pass()
                end
            end)
        end,
    })
    return true
end

---S133: swifts offered at the activation-start step, BEFORE the "whenever you
---activate" triggers. July 2026 FAQ, BRUTAL OUTBURST: "Q: Can you play this
---spell before resolving effects that trigger when you activate a unit (such as
---the Regeneration ability)? A: Yes." The entry names this card only.
---@type table<string, boolean>
SpellsSwift.ACTIVATION_START_SWIFTS = { ["Brutal Outburst"] = true }

---S289 fix round: would the `on_activation_start` handler `h` act on `unit_id`'s activation (the gate its body runs
---first)? Read for the sources whose gate is known; every other handler counts as acting (never skip wrongly).
---Inline flags and latches (Dash / Single Minded's set_flag, an aura's AP cap, Runefold Acquisition's mark, Stone's
---Dominance's latch) carry no order stake (S71: they stay inline, never a queued trigger) and do not count.
---@param h table an Events handler entry
---@param unit_id string
---@param unit table
---@return boolean
local function _activation_start_handler_acts(h, unit_id, unit)
    local sid = h.source_id
    if type(sid) ~= "string" then
        return true
    end
    -- the observers (the game log, the agent's journal) act on nothing
    if
        (GameLog and sid == GameLog.SOURCE)
        or (AgentView and AgentView.JOURNAL_SOURCE and sid == AgentView.JOURNAL_SOURCE)
    then
        return false
    end
    local eff = EffectRegistry and EffectRegistry._effects and EffectRegistry._effects[sid]
    local def = eff and Templates and Templates.DEFINITIONS and Templates.DEFINITIONS[eff.skill_name]
    if type(def) == "table" then
        local lvl = tonumber(eff.level) or 0
        if def.type == "on_activate" then
            return eff.unit_id == unit_id
                and lvl > 0
                and (def.effect == "recover_health" or def.effect == "self_damage")
        elseif def.type == "on_activate_aura" then
            if def.effect == "cap_ap" or lvl <= 0 then
                return false
            end
            if not Templates.on_activate_aura_reaches then
                return true
            end
            local ok, reaches = pcall(Templates.on_activate_aura_reaches, eff, def, unit_id)
            return (not ok) or reaches == true
        elseif def.type == "unleash" then
            local bearer = State.units[eff.unit_id]
            return eff.unit_id ~= unit_id and bearer ~= nil and bearer.owner == unit.owner
        elseif def.type == "command_beast" or def.type == "stance" then
            return eff.unit_id == unit_id
        end
        return true
    end
    local function seat_of(prefix)
        if sid:sub(1, #prefix) == prefix then
            return sid:sub(#prefix + 1)
        end
        return nil
    end
    if seat_of("legacy:runefold_acquisition_start:") or h.description == "Stone's Dominance (latch)" then
        return false
    end
    local pk = seat_of("legacy:relentless_surge:")
    if pk then
        local p = State.players[pk]
        return unit.owner == pk and p ~= nil and #(p.hand or {}) > 0
    end
    pk = seat_of("legacy:soul_tethering:")
    if pk then
        return unit.owner == pk
    end
    pk = seat_of("skill:Necrophage:")
    if pk then
        return unit.owner == pk and EffectRegistry.has_skill(unit_id, "Necrophage") and true or false
    end
    local guid = sid:match("^terrain:(.+):hazardous_activate$")
    if guid and Terrain and Terrain.is_on_terrain then
        for _, entry in ipairs(State.terrain_pieces or {}) do
            if type(entry) == "table" and entry.guid == guid then
                local ok, on = pcall(Terrain.is_on_terrain, unit_id, entry)
                if ok and not on then
                    return false
                end
                return not EffectRegistry.has_skill(unit_id, "Flying")
            end
        end
        return true
    end
    return true
end

---S289 fix round (review item 4): will at least one activation-start effect apply when `unit_id` activates now -- the
---unit's own (Regeneration, Decaying), another unit's (Noxious Fumes, Dire, Bestow Regeneration, Unleash), a legacy's
---(Relentless Surge, Soul Tethering), terrain's (Hazardous)? Walks the `on_activation_start` handlers; one whose gate
---is not known counts (SpellsSwift's offer is then raised: never skipped wrongly). Pure read.
---@param unit_id string
---@return boolean
function SpellsSwift.activation_start_effects_apply(unit_id)
    local unit = State.units[unit_id]
    if not unit then
        return false
    end
    for _, h in ipairs((Events._handlers and Events._handlers["on_activation_start"]) or {}) do
        if _activation_start_handler_acts(h, unit_id, unit) then
            return true
        end
    end
    return false
end

---S133: offer `SpellsSwift.ACTIVATION_START_SWIFTS` to each HUMAN seat holding
---a castable one -- the ACTIVE seat first, then the other -- through the
---existing `proactive_swift_window` decision (context.step =
---"activation_start"), once per seat; a cast or a Pass moves on. Called by
---Actions' activation commit (async arm) after the two activation-start
---reaction windows and before `on_activation_start` fires. A bot seat is not
---asked here (no chooser hook for this step). `on_done` runs EXACTLY once.
---S289 (December 2026 FAQ p51, SOUL SACRIFICE + REGENERATION: "When a unit with
---Soul Sacrifice and Regeneration is activated, can I use Soul Sacrifice to
---play a Swift spell before resolving Regeneration? A: Yes."; owner: offer ALL
---of the active player's proactive swifts): the ACTIVE seat is offered every
---proactive swift it could cast now (SpellsSwift.proactive_window_swifts); the
---other seat keeps ACTIVATION_START_SWIFTS (Brutal Outburst).
---S289 fix round (review item 4): the active seat is offered only when at least
---one activation-start effect will apply to this activation
---(SpellsSwift.activation_start_effects_apply); with none the order cannot
---matter, and the same swifts are castable from the action menu a moment later.
---@param active_pk string
---@param unit_id string the activating unit
---@param on_done fun()
function SpellsSwift.offer_activation_start_swifts(active_pk, unit_id, on_done)
    if State.game_result or (active_pk ~= "player1" and active_pk ~= "player2") then
        on_done()
        return
    end
    local applies = SpellsSwift.activation_start_effects_apply(unit_id)
    SpellsSwift.offer_step_swifts({
        step = "activation_start",
        seats = { active_pk, (active_pk == "player1") and "player2" or "player1" },
        names = SpellsSwift.ACTIVATION_START_SWIFTS,
        -- S289: the active seat, every proactive swift (`true`: no name filter) -- when an activation-start effect
        -- applies; else nothing (the seat is skipped)
        names_for = function(seat)
            if seat == active_pk then
                return applies and true or {}
            end
            return SpellsSwift.ACTIVATION_START_SWIFTS
        end,
        unit_id = unit_id,
        activation_unit_id = unit_id,
    }, on_done)
end

---S141: the named swifts offered at a step INSIDE a resolution, where the
---rulebook lets a swift in ("Swift spells and abilities can interrupt any step
---of any resolution sequence -- declared before resolved", game_rules 7.3) and
---a July 2026 FAQ answer names the card. Each entry is the set of names offered
---at that step and the reason (the FAQ text).
---  * after_attack_roll -- FAQ p17, BRUTAL OUTBURST: "Q: Can I play this card
---    after seeing my attack roll result? A: Yes." Offered to the ATTACKER's
---    seat ("my attack roll") after the roll and the after_attack_roll
---    reactions (both seats' since S257), before the result is scored
---    (Actions.perform_attack; S146: every attack roll through
---    Combat.after_roll_offer -- retaliations, free hits, Overwatch, the
---    granted attacks, Fang).
---  * martyrs_blessing -- FAQ p34, MARTYR'S BLESSING + BRUTAL OUTBURST: "Can
---    the opponent play Brutal Outburst to defeat Unit A before that unit is
---    healed from Martyr's Blessing? A: Yes." Offered to the defeated unit's
---    opponent inside the heal's drain thunk (templates.lua aoe_heal); S146:
---    also while a spell resolves (`while_spell_resolves`).
---  * necromancy -- FAQ p36, CONSUME CARCASS + NECROMANCY: "can I use my
---    Consume Carcass spell with Quicken to remove the unit card from the
---    discard pile that was targeted by Necromancy, thus banishing the target
---    and having Necromancy bring nothing to the battlefield? A: Yes." Offered
---    to the Necromancy user's opponent between the pick and the deploy
---    (effects/skills.lua necromancy resolver), while its Quicken holds.
---  * enemy_channel -- S289, December 2026 FAQ p25, FOR HATE'S SAKE: "Can I
---    play and resolve For Hate's Sake before resolving the enemy Channel spell
---    that triggered it? A: Yes." Offered to the caster's opponent after an
---    enemy channel's counter window, before the channel resolves
---    (Spells.play_spell's channel door), while its Quicken holds.
---  * charge_declared -- S289, same page: "If an enemy declares a charge and For
---    Hate's Sake makes that charge impossible to perform, does the enemy's
---    charge end without being performed? A: Yes." Offered to the charger's
---    opponent once a charge is declared, before its free hits and its move
---    (Phases.charge_declared_window); the charge is then checked again.
---Narrow by design: each FAQ answer names one card, and the engine's
---quiet-point door (R-28 / R-9) keeps every other proactive swift out of a
---declared-but-unresolved step.
---@type table<string, table<string, boolean>>
SpellsSwift.STEP_SWIFTS = {
    after_attack_roll = { ["Brutal Outburst"] = true },
    martyrs_blessing = { ["Brutal Outburst"] = true },
    necromancy = { ["Consume Carcass"] = true },
    enemy_channel = { ["For Hate's Sake"] = true },
    charge_declared = { ["For Hate's Sake"] = true },
}

---S133 / S141: offer `spec.names` (a set) to each seat of `spec.seats` in turn
---through the existing `proactive_swift_window` decision (context.step =
---`spec.step`), once per seat; a cast or a Pass moves on. A seat is SKIPPED
---(silently: no prompt, no notice) when it is a bot seat (a bot is never
---prompted; no chooser hook prices these steps, so it declines), has its
---Reactions toggle off, or holds nothing castable from the set
---(`SpellsSwift.proactive_window_swifts`: in hand, a free copy, legal, echo,
---Quicken, a live target) -- so the game never pauses for nothing. Also skipped
---with no activation (or, given `spec.activation_unit_id`, another unit's), a
---decided game, or inside a reaction window / a resolving spell (R-9: no swift
---is cast inside another one's resolution here). `on_done` runs EXACTLY once.
---`spec` = { step, seats (string[]), names (set), names_for? (S289: fun(seat) ->
---a set, or `true` for every castable proactive swift), unit_id?, activation_unit_id?,
---context? (extra plain fields for the decision context),
---while_spell_resolves? (S146 R2: the offer opens inside a resolving spell too;
---the reaction-window half of R-9 still holds) }.
---@param spec table
---@param on_done fun()
function SpellsSwift.offer_step_swifts(spec, on_done)
    local fired = false
    local function done()
        if fired then
            return
        end
        fired = true
        on_done()
    end
    if State.game_result then
        done()
        return
    end
    local seats = spec.seats or {}
    local i = 0
    local function next_seat()
        i = i + 1
        local seat = seats[i]
        if not seat then
            done()
            return
        end
        local act = State.current_activation
        if
            State.game_result
            or not act
            or (spec.activation_unit_id ~= nil and act.unit_id ~= spec.activation_unit_id)
            or (seat ~= "player1" and seat ~= "player2")
            -- S152: a remote seat is offered like a human (State.bot_picks)
            or (State.bot_picks and State.bot_picks(seat))
            or not State.swift_prompts_on(seat)
            -- R-9. The two overlap: a reaction resolves inside its own frame,
            -- so a unit it defeats trips both (S141 FX6 needs both gone; FX5,
            -- a unit defeated by a channel, only the depth guard).
            or _open_reaction ~= nil
            -- S146 R2: `spec.while_spell_resolves` lifts the depth half for
            -- ONE offer (Martyr's Blessing, FAQ p34); every other step keeps it.
            or (
                not spec.while_spell_resolves
                and ResolutionStack
                and ResolutionStack.depth
                and ResolutionStack.depth() > 0
            )
        then
            next_seat()
            return
        end
        local available = {}
        local names = spec.names
        if spec.names_for then
            names = spec.names_for(seat)
        end
        for _, name in ipairs(SpellsSwift.proactive_window_swifts(seat)) do
            if names == true or (type(names) == "table" and names[name]) then
                table.insert(available, name)
            end
        end
        if #available == 0 then
            next_seat()
            return
        end
        local answered = false
        local function move_on()
            if answered then
                return
            end
            answered = true
            next_seat()
        end
        local context = { unit_id = spec.unit_id or act.unit_id, available_swifts = available, step = spec.step }
        for k, v in pairs(spec.context or {}) do
            if context[k] == nil then
                context[k] = v
            end
        end
        State.set_pending_decision({
            type = "proactive_swift_window",
            player_key = seat,
            context = context,
            on_refused = move_on,
            -- S141: a prompt displaced by an unrelated raise moves on too, so the
            -- resolution it interrupted is never stranded.
            refuse_on_clobber = true,
            callback = function(choice)
                if answered then
                    return
                end
                local name = type(choice) == "table" and choice.card_name or nil
                local offered = false
                for _, n in ipairs(available) do
                    if n == name then
                        offered = true
                    end
                end
                if not offered then
                    move_on()
                    return
                end
                answered = true
                -- One-shot: a cast that finishes (or is refused, cancelled,
                -- countered) moves on exactly once.
                local moved = false
                -- A throw out of the cast strands its held card (the S138
                -- quiet-point catch): the catch returns it.
                local tails_before = #Spells._open_tails
                local ok_cast, cast_err = pcall(_proactive_window_cast, seat, name, function()
                    if moved then
                        return
                    end
                    moved = true
                    next_seat()
                end)
                if not ok_cast then
                    Spells.drop_cast_tails_after(tails_before)
                    if printToAll then
                        printToAll("[swift] " .. tostring(spec.step) .. ": the cast failed: " .. tostring(cast_err), {
                            r = 1,
                            g = 0.4,
                            b = 0.4,
                        })
                    end
                    if not moved then
                        moved = true
                        next_seat()
                    end
                end
            end,
        })
    end
    next_seat()
end

-- =========================================================
-- Registration: hook swift resolvers into Spells module
-- =========================================================

---Register all swift resolvers into the Spells resolver dispatch.
---Called during module load and after reset.
function SpellsSwift._register_resolvers()
    -- Inject swift resolvers into Spells' play_spell dispatch
    -- play_spell checks DEFINITIONS.effect and calls the matching resolver
    -- We need to add our resolvers to the same dispatch table
    -- Since _resolvers is local in spells.lua, we override play_spell behavior
    -- by wrapping it.

    -- Store the original play_spell
    if not SpellsSwift._original_play_spell then
        SpellsSwift._original_play_spell = Spells.play_spell
    end

    -- Wrap play_spell to handle swift-specific effects.
    -- Phase 2H-48: optional trailing `callback` enables CPS over the
    -- counter-spell window. Legacy callers can still ignore the return
    -- value or rely on it being delivered synchronously when no async
    -- decision suspends the chain (auto-resolver or no available swifts).
    Spells.play_spell = function(player_key, card_name, targets, callback)
        targets = targets or {}

        local check = Spells.can_play_spell(player_key, card_name)
        if not check.valid then
            -- S273 fix round (F6): a refused cast's held walk is never resumed.
            if Phases and Phases.drop_deferred_walk then
                Phases.drop_deferred_walk(targets)
            end
            if callback then
                callback(check)
            end
            return check
        end

        local card = CARD_DB[card_name]
        local def = Spells.DEFINITIONS[card_name]

        -- Check if this is a swift with a swift resolver
        local swift_resolver = def and _swift_resolvers[def.effect]

        if swift_resolver then
            -- Pay the cost (S72, RP-11): the shared seam, Spells.pay_cast_cost.
            -- A `soul_sacrifice` prompt (CPS callers only) suspends BEFORE the
            -- activation flags, on_spell_played and the frame push, which all
            -- live in `_proactive_swift_after_payment` now; nil is returned, the
            -- documented "suspended" result.
            local cost = Spells.get_echo_cost(player_key, card_name)
            local result = nil
            Spells.pay_cast_cost(player_key, card_name, cost, callback ~= nil, function(ok, reason, charged)
                if not ok then
                    -- S273 fix round (F6): see the refusal above.
                    if Phases and Phases.drop_deferred_walk then
                        Phases.drop_deferred_walk(targets)
                    end
                    result = { valid = false, reason = reason }
                    if callback then
                        callback(result)
                    end
                    return
                end
                -- S77: `charged` is the price after any accepted Catalyst.
                result =
                    _proactive_swift_after_payment(player_key, card_name, targets, callback, card, def, charged or cost)
            end, nil, Spells.hand_reserved(player_key, card_name, targets))
            return result
        end

        -- Fall through to original play_spell for channel resolvers.
        return SpellsSwift._original_play_spell(player_key, card_name, targets, callback)
    end
end

-- Initialize on module load
SpellsSwift._register_resolvers()

-- =========================================================
-- Reset (for testing)
-- =========================================================

---Forget any reaction window left open, and the notice de-dupe that rides with
---it. The PRODUCTION half of `SpellsSwift.reset()` below.
---
---Split out for `Setup.reset_for_new_game`, which must clear this at a game
---boundary but must NOT do the other three things `reset()` does: unwrapping and
---re-wrapping `Spells.play_spell`, and calling `ResolutionStack.reset()` -- which
---carries an explicit "do not add a silent production caller here" (resolution.
---lua:61). The loud production equivalent is `ResolutionStack.clear_stranded`,
---and that is what the game reset calls instead.
function SpellsSwift.clear_open_reaction()
    _open_reaction = nil
    _last_notice_text = nil
    _last_notice_activation = nil
end

function SpellsSwift.reset()
    -- S32 Stage D: a window left open by an interrupted resolution would keep
    -- the proactive gate unlocked for that window forever. Cleared here for the
    -- same reason State.init clears the decision-drain latches.
    SpellsSwift.clear_open_reaction()
    -- Restore original play_spell and re-register
    if SpellsSwift._original_play_spell then
        Spells.play_spell = SpellsSwift._original_play_spell
    end
    SpellsSwift._original_play_spell = nil
    SpellsSwift._register_resolvers()
    ResolutionStack.reset()
end
