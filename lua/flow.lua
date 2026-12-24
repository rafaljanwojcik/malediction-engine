-- Flow: MID-GAME RELOAD RECOVERY (contract G36; register D-21 / audit CA-G4).
--
-- `State.pending_decision` holds closures and is never serialized, so a save
-- written while a prompt was open used to load with NOTHING in the slot -- the
-- HUD painted and nothing to click. This module closes that, in the shape
-- docs/architecture/reload_recovery_design.md lays down (its section 12, the
-- owner's rulings, binds where earlier sections differ):
--
--   * `Flow.capture()` writes a plain-data RECORD of the slot (design section 1)
--     beside `State.serialize()` in onSave -- never inside it, because
--     serialize is also `State.snapshot()` and `State.push_undo()`.
--   * `Flow.load_record()` stores it on load (and latches the bid-settled
--     stamp, R6); `settle_logical` and `rehydrate_after_load` read it.
--   * `Flow.settle_logical()` -- the synchronous State-only half (C-7's split),
--     run in the load frame.
--   * `Flow.rehydrate_after_load()` -- the presentational half, inside onLoad's
--     5-frame block: the zero-health sweep, the per-type B / A* settles, then
--     `Flow.reenter_from_state()`, which DERIVES the step from State (ruling 5)
--     and only lets the record refine it -- so a save with no record (an old
--     save, or one written in a Wait gap) recovers too.
--
-- 🔴 NOTHING HERE RE-RAISES A RECORDED PROMPT. Every re-raise goes through the
-- OWNER's entry function, which rebuilds its context and paints its own
-- affordances from State. The record is read only for: the class, the B
-- settles' `unit_id` / `mover_id` / `card_obj_guid` / die-roll fields, the
-- relic_claim `resume`, the module slots, and the beacon.

Flow = {}

---The record loaded by onLoad and not yet consumed. Non-nil only between
---`Flow.load_record` and the end of `Flow.rehydrate_after_load`; while it is
---set, `Flow.capture` returns it UNCHANGED (design section 3.4: an autosave
---landing inside onLoad's 5-frame window must not overwrite the B info with an
---empty slot).
---@type table|nil
Flow._record = nil

-- =========================================================================
-- The census (design section 2): 98 types (76 + S72 essence_burst, soul_sacrifice
-- + S73 mystic_reverberation + S74 necrophage + S76 penance + S77 sentinel, unleash,
-- command_beast, catalyst, convoke_fallen + S78 salvage_pick, demand_confession_reveal,
-- demand_confession_answer, demand_confession_discard, triumvirate_refresh,
-- choice_of_malady + S79 proactive_swift_window, enforce_balance_discard
-- + S135 arks_vision + S151 action_granted_charge_pick + S200 ability_choice
-- + S204 optional_discard: 98; + 2026-12-23 agent_plan: 99).
-- C 7 / A 16 / A* 19 / B 57.
--   A   re-raise the same step from State through its owner's entry.
--   A*  re-raise the PARENT step, as a cancel would; nothing was spent yet.
--   B   the prompt was mid-resolution; its continuation was a closure. Decline
--       and settle (ruling 2): the lost prompt counts as refused.
--   C   setup; the setup_ready / placement rehydrates own it, Flow is inert.
-- An unknown type is treated as B. spec/s68_reload_recovery_spec.lua fences
-- this table against the raise sites in BOTH directions.
-- =========================================================================

---@type table<string, string>
Flow.CLASS = {
    -- C (7)
    setup_ready = "C",
    -- 2026-12-23: the agent's planning step (agent_link.lua AL.begin_planning),
    -- raised by Phases.start_game before placement; a reload re-raises
    -- setup_ready, whose Start runs Phases.start_game again.
    agent_plan = "C",
    setup_bid_tiebreak_roll = "C", -- raised as `type = ROLL_DECISION_TYPE` (bidding.lua)
    mulligan = "C",
    setup_bid = "C",
    setup_bid_choice = "C",
    deployment_zone_choice = "C",

    -- A (16)
    initiative_bid_challenger = "A",
    deploy_order = "A",
    deploy_select = "A",
    deploy_place = "A",
    deploy_equip_select = "A",
    action_first_activator = "A",
    action_select_unit = "A",
    action_choose_action = "A",
    -- Re-entered from State, not from the record: `free_melee_attack` is
    -- written only for the ACTIVE unit (templates.lua), so whenever it is live
    -- reenter_from_state drives the cleave, whatever the record says (R5). The
    -- retaliator's site (_drain_retaliation_cleave) never carries the flag and
    -- so falls to the menu.
    cleave_attack = "A",
    -- The grant entry is the State; a door-driven grant (Arcane Mirroring,
    -- Relentless Surge, Dreadful Command -- each stamps its entry) is B:
    -- settle_logical marks it skipped and _settle_record announces it (R7).
    action_granted_attack_target = "A",
    action_granted_move = "A",
    action_granted_choose = "A",
    action_granted_ap_choose = "A", -- inside Last Wail's sub-activation: the section 4 policy
    end_phase_claim_order = "A",
    relic_claim = "A", -- a true A through its top-level `resume` (Q10)
    -- S79 (R-28): the quiet-point window. Raised BEFORE anything is spent, at a
    -- point the State fully describes (a live activation, the menu about to be
    -- raised), and its owner's entry is Phases._prompt_action -- which
    -- reenter_from_state already calls for a live activation. So a reload
    -- re-asks the same seat (or, its card gone, raises the menu); no notice.
    proactive_swift_window = "A",

    -- A* (19)
    initiative_bid_holder = "A*",
    deploy_equip_target = "A*", -- Q4: the dropped attachment goes back to the hand
    deploy_swap_source = "A*",
    deploy_swap_target = "A*",
    action_charge_pick_target = "A*", -- Q9: the charger's standee snaps back
    action_granted_charge_pick = "A*", -- S151: the granted charger's standee snaps back (as Q9)
    action_select_skill_target = "A*",
    action_select_skill_position = "A*",
    action_select_skill_discard_spell = "A*",
    action_select_skill_reforge_item = "A*",
    action_select_skill_reforge_target = "A*",
    action_select_skill_necromancy = "A*",
    action_select_skill_call_spellbound = "A*",
    action_select_skill_call_spellbound_mode = "A*",
    action_use_fang = "A*",
    action_use_spelleater = "A*",
    runefold_pick = "A*",
    everkeep_reliquary = "A*",
    action_granted_ap_skill_target = "A*",

    -- B (55 since S135 arks_vision; this line read 54 through S134, 47 through S78
    -- and 41 through S76 -- the header above is the count)
    die_roll = "B", -- Q1: an attack's roll is refunded exactly as its on_refused does
    retaliation_offer = "B",
    knockback_decision = "B", -- Q2: the pre-damage hit is never applied
    pull_decision = "B",
    concurrent_trigger_order = "B",
    concurrent_trigger_side = "B",
    -- S290: raised inside a defeat (before on_unit_defeated, or before Last
    -- Wail's offer); a reload loses it with the rest of that defeat's prompts.
    defeat_effect_order = "B",
    jinx_discard = "B", -- on_unit_defeated: the zero-health sweep (Q5: suppressed)
    -- Q2: raised pre-damage on on_damage_about_to_be_dealt; the hit is never
    -- applied, so the bearer survives un-exhausted (not a §5.1 defeat).
    persist = "B",
    damage_absorb = "B", -- Q2
    overwatch = "B",
    distract = "B", -- Q2
    swift_reaction = "B", -- the window closes; the interrupted action does NOT resume
    echo_of_sarstan = "B",
    spell_immunity = "B",
    relentless_surge = "B",
    -- Q6 (settled S68 against legacies.lua's _register_soul_tethering): the
    -- basic Fallen card is discarded in soul_tethering_SKILL's callback --
    -- the COMMIT, after the last of the three picks is answered
    -- (`Phases._discard_from_hand`, then the physical mirror). Steps 1 and 2
    -- only pick. So a reload during ANY of the three prompts loses nothing but
    -- the offer: the card is still in hand, `_soul_tethering_used` unset.
    soul_tethering = "B",
    soul_tethering_ally = "B",
    soul_tethering_skill = "B",
    soul_tethering_resume = "B", -- queue-only sentinel; never promoted, never rendered
    call_the_fallen = "B",
    liastrum_transmuter = "B",
    deaths_whisper = "B",
    chaotic_impulse = "B",
    hammerhafts_heritage_draw = "B",
    andravons_protection = "B", -- Q2
    calderas_fist = "B", -- Q2
    divine_retribution = "B",
    dreadful_command = "B",
    warding_insight = "B",
    molechs_augury = "B",
    -- S135: Ark's Vision's reveal, a continuation of the look that raised it
    -- (Legacies.fire_cards_peeked). Nothing is revealed until the pick's
    -- callback, so a lost prompt loses only the offer; the effect that looked
    -- is lost with it (its own continuation was a closure too).
    arks_vision = "B",
    last_wail = "B",
    -- S72: raised from the on_spell_resolved drain, so its continuation is a
    -- closure -- B. The spell already resolved and its echo was spent; the
    -- burst counts as skipped (the Dreadful Command reading).
    essence_burst = "B",
    -- S72: the cast-cost prompt. Raised BEFORE anything is spent -- no echo, no
    -- health, the card still in the hand -- so a lost prompt is a lost cast:
    -- _release_spell_drop returns a dragged card and the seat casts again.
    soul_sacrifice = "B",
    -- S77: Liastrum Accumulator's Catalyst offer -- the same cast-cost seam,
    -- raised BEFORE the payment (Spells.pay_cast_cost stage 1), and the
    -- accepted bearers are exhausted only when the cast pays. A lost prompt is
    -- a lost cast with nothing spent: no echo charged, no Accumulator
    -- exhausted, the card back (the soul_sacrifice reading).
    catalyst = "B",
    -- S73: Kar-Mamok's "you may repeat its effects on another unit". Raised
    -- AFTER the spell resolved (its echo spent, its effect landed), so its
    -- continuation is a closure -- B. The replay counts as declined; nothing
    -- of the original spell is undone (the Essence Burst reading).
    mystic_reverberation = "B",
    -- S74: Barrow Defiler's "you may banish a unit from any discard pile",
    -- raised from the on_activation_start drain. Nothing is banished or granted
    -- until the pick's callback commits, so a lost prompt loses only the offer:
    -- the activation goes on without the copy (the menu is re-derived).
    necrophage = "B",
    -- S76: Expiatrine Scourge's "you may deal up to 2 damage to it", raised
    -- immediately before the bearer's attack die (Combat.offer_penance).
    -- Nothing is dealt until the answer's callback, so a lost prompt loses
    -- the offer and -- like a lost die_roll -- the attack it preceded. S76 F2
    -- (PN-7'): the bearer's OWN attack (Actions.perform_attack) carries the
    -- die_roll's settle fields on this context, so the loss settles exactly
    -- as a lost die_roll does (_settle_attack_roll: the attack's AP back,
    -- Undo dropped); every other Penance site reads as a plain abandoned
    -- prompt, again exactly as its own die_roll does.
    penance = "B",
    -- S77 (D-3 batch 3): three offers raised from a drain thunk whose done()
    -- is a closure -- B. Nothing is spent before the answer (Sentinel's /
    -- Unleash's exhaust is paid by the callback), so a lost prompt loses only
    -- the offer; the interrupted attack / activation start is re-derived.
    sentinel = "B",
    unleash = "B",
    command_beast = "B",
    -- S200: the generic labelled-button choice (Stance), raised from the
    -- on_activation_start drain exactly as Command Beast; nothing is applied
    -- before the answer, so a lost prompt loses only the choice and the
    -- activation start is re-derived (the action menu). The notice names the
    -- source (`context.source`, _lost_what).
    ability_choice = "B",
    -- S204: the generic "you may discard a card" (Syphon, Harvest), raised in
    -- the cast-cost seam's first stage BEFORE any payment, as Catalyst: the
    -- accepted discards are made only when the cast pays, so a lost prompt
    -- loses only the cast (nothing spent, nothing discarded). The notice names
    -- what was lost (_lost_what: "spell cast" for a cost offer).
    optional_discard = "B",
    -- S77: Mashr's "when this unit is defeated, you may search your deck for a
    -- Fallen unit ...", raised from the ordered on_unit_defeated drain. Nothing
    -- is searched or moved until the pick's callback registers the successor,
    -- so a lost prompt loses only the offer: the defeat settles through the
    -- reload sweep (which fires no on_unit_defeated) and the kit goes where a
    -- defeat sends it.
    convoke_fallen = "B",
    -- S78 (D-3 batch 4, lua/effects/pack_spells_b.lua): the mid-resolution
    -- prompts of four channel spells, every one raised by a resolver after the
    -- cast was paid, its continuation a closure -- B. The cast's tail record
    -- (Spells.open_cast_tail) still settles the paid card into the discard;
    -- the rest of the effect is lost (whatever already resolved stands:
    -- Salvage's mill, Demand Confession's reveal, Triumvirate's earlier steps).
    salvage_pick = "B",
    demand_confession_reveal = "B",
    demand_confession_answer = "B",
    demand_confession_discard = "B",
    triumvirate_refresh = "B",
    choice_of_malady = "B",
    -- S79 F1 (EB-a): Enforce Balance's per-card discard at the opponent's seat,
    -- raised by the swift's resolver after the cast was paid -- B. The cast's
    -- tail record settles the paid card; the discards not yet made are lost
    -- (the ones already made stand).
    enforce_balance_discard = "B",
    action_select_spell_target = "B", -- the record cannot tell its door; harmless from the menu
    action_select_spell_slot_mode = "B", -- the four slot types ride `type = decision_type`
    action_select_spell_slot_item = "B", -- inside Phases._prompt_spell_slot_choice
    action_select_spell_slot_card_name = "B",
    action_select_spell_slot_number = "B",
    action_select_spell_slot_position = "B",
}

---S141: the `proactive_swift_window` steps raised INSIDE a resolution
---(SpellsSwift.offer_step_swifts: after the attack roll, before Martyr's
---Blessing's heal, between Necromancy's pick and its deploy). Their
---continuation is a closure, so they are B (as a `swift_reaction` is, and as
---every prompt raised from a defeat drain is): a reload loses the offer and the
---rest of the step it interrupted (the attack, the heal, the deploy). The
---quiet point (no step) and the S133 activation-start step keep the type's A.
---@type table<string, string>
Flow.STEP_CLASS = {
    after_attack_roll = "B",
    martyrs_blessing = "B",
    necromancy = "B",
    -- S289 (December 2026 FAQ p25, For Hate's Sake): before an enemy channel resolves; at a charge's declaration
    enemy_channel = "B",
    charge_declared = "B",
}

---The census class of a decision: its type's, refined by a step-class.
---@param ty string|nil
---@param ctx any
---@return string
local function _decision_class(ty, ctx)
    if ty == "proactive_swift_window" and type(ctx) == "table" and Flow.STEP_CLASS[ctx.step] then
        return Flow.STEP_CLASS[ctx.step]
    end
    -- S217: Feverish Study's discard rides jinx_discard, but its debt is saved (players[pk].feverish_discard_owed)
    -- and the refresh re-entry raises it again: A.
    if ty == "jinx_discard" and type(ctx) == "table" and ctx.feverish then
        return "A"
    end
    return (ty and Flow.CLASS[ty]) or "B"
end

-- =========================================================================
-- The copy rule (design section 1)
-- =========================================================================

local MAX_DEPTH = 4

---True for a TTS object: userdata live, a duck-typed table with a `getGUID`
---function in specs.
---@param v any
---@return boolean
local function _is_object(v)
    if type(v) == "userdata" then
        return true
    end
    return type(v) == "table" and type(rawget(v, "getGUID")) == "function"
end

---The object's GUID, or nil when the handle is stale (pcall: the CLR NRE on a
---dead handle is the documented hazard).
---@param v any
---@return string|nil
local function _guid_of(v)
    local ok, g = pcall(function()
        return v.getGUID()
    end)
    if ok and type(g) == "string" and g ~= "" then
        return g
    end
    return nil
end

local _copy_value

---A list element: a TTS object becomes its GUID string (so the list stays
---dense), anything else is copied by the value rules.
---@return any
local function _copy_element(v, path, depth, ancestors, stripped)
    if _is_object(v) then
        return _guid_of(v)
    end
    return _copy_value(v, path, depth, ancestors, stripped)
end

---@param t table
---@param path string
---@param depth integer depth of `t` itself (the context table is 1)
---@param ancestors table<table, boolean>
---@param stripped string[]
---@return table|nil
local function _copy_table(t, path, depth, ancestors, stripped)
    if depth > MAX_DEPTH or ancestors[t] then
        table.insert(stripped, path)
        return nil
    end
    -- Classify the keys first: JSON wants a dense array or a string-keyed
    -- object (contract G9); anything else is dropped whole, never half-copied.
    local n_num, n_str, max_i, bad = 0, 0, 0, false
    for k in pairs(t) do
        if type(k) == "number" and k >= 1 and k == math.floor(k) then
            n_num = n_num + 1
            if k > max_i then
                max_i = k
            end
        elseif type(k) == "string" then
            n_str = n_str + 1
        else
            bad = true
        end
    end
    if bad or (n_num > 0 and n_str > 0) or (n_num > 0 and max_i ~= n_num) then
        table.insert(stripped, path)
        return nil
    end
    ancestors[t] = true
    local out = {}
    if n_num > 0 then
        for i = 1, n_num do
            local v = t[i]
            -- Assigned once from a helper: no bare `local c` inside the loop
            -- (MoonSharp can hand one a stale value -- project memory), and no
            -- `and/or` chain, which would turn a `false` element into a hole.
            local c = _copy_element(v, path .. "[" .. i .. "]", depth, ancestors, stripped)
            if c == nil then
                -- One lost element would leave a hole; drop the list instead.
                ancestors[t] = nil
                table.insert(stripped, path)
                return nil
            end
            out[i] = c
        end
    else
        for k, v in pairs(t) do
            local kp = (path == "") and k or (path .. "." .. k)
            if _is_object(v) then
                local g = _guid_of(v)
                if g then
                    out[k .. "_guid"] = g
                else
                    table.insert(stripped, kp)
                end
            else
                local c = _copy_value(v, kp, depth, ancestors, stripped)
                if c ~= nil then
                    out[k] = c
                end
            end
        end
    end
    ancestors[t] = nil
    return out
end

---@param v any
---@param path string
---@param depth integer depth of the table that holds `v`
---@param ancestors table<table, boolean>
---@param stripped string[]
---@return any
_copy_value = function(v, path, depth, ancestors, stripped)
    local t = type(v)
    if t == "string" or t == "boolean" then
        return v
    end
    if t == "number" then
        if v ~= v or v == math.huge or v == -math.huge then
            table.insert(stripped, path)
            return nil
        end
        return v
    end
    if t == "table" then
        return _copy_table(v, path, depth + 1, ancestors, stripped)
    end
    -- function, thread, userdata reaching here (objects are handled by the
    -- caller): dropped and named.
    table.insert(stripped, path)
    return nil
end

---Deep, JSON-safe copy of a decision context (design section 1):
---  * functions are dropped and their key path is named in `stripped`
---    (die_roll's `on_refused`, which `Combat.roll_die` leaves IN the context
---    as well as on the decision);
---  * a TTS object (userdata, or a table with a `getGUID` function) becomes
---    `<key>_guid` (pcall'd); inside a list it becomes the GUID string itself;
---  * an alias into State (`hand = player.hand`) is copied by value;
---  * recursion stops below depth 4; a CYCLE is dropped (an ancestor check --
---    a table merely referenced twice is copied twice, since aliases copy by
---    value);
---  * only dense arrays and string-keyed objects survive; a sparse or mixed
---    table is dropped whole and named.
---@param ctx any
---@return table|nil copy
---@return string[] stripped key paths that were dropped
function Flow.sanitize(ctx)
    local stripped = {}
    if type(ctx) ~= "table" then
        return nil, stripped
    end
    if _is_object(ctx) then
        local g = _guid_of(ctx)
        return g and { guid = g } or nil, stripped
    end
    return _copy_table(ctx, "", 1, {}, stripped) or {}, stripped
end

-- =========================================================================
-- The record (design section 1)
-- =========================================================================

---Plain-data deep copy for State-shaped tables (the Last Wail parent
---activation is the same shape as `current_activation`, which State.serialize
---deep-copies whole). Functions are skipped; no depth cap.
---@param t any
---@return any
local function _plain_copy(t)
    if type(t) == "function" or type(t) == "userdata" then
        return nil
    end
    if type(t) ~= "table" then
        return t
    end
    local out = {}
    for k, v in pairs(t) do
        out[k] = _plain_copy(v)
    end
    return out
end

---@param s any
---@return string|nil
local function _str(s)
    return type(s) == "string" and s or nil
end

---@param d table a decision (the slot or a queue entry)
---@return table
local function _record_decision(d)
    local ctx = d.context
    local unit_id = d.unit_id
    if unit_id == nil and type(ctx) == "table" then
        unit_id = ctx.unit_id
    end
    local ty = _str(d.type)
    local copy, stripped = Flow.sanitize(ctx)
    return {
        type = ty,
        player_key = _str(d.player_key),
        unit_id = _str(unit_id),
        class = _decision_class(ty, ctx),
        context = copy,
        stripped = (#stripped > 0) and stripped or nil,
    }
end

---@return table
local function _build_record()
    local rec = { v = 1, queue = {}, module = {} }
    local d = State.pending_decision
    if type(d) == "table" then
        rec.pending = _record_decision(d)
        if type(d.resume) == "table" then
            rec.pending.resume = Flow.sanitize(d.resume)
        end
    end
    -- Never re-raised (the queue's revalidates and callbacks are closures;
    -- re-entry re-derives the step). S219 (R7): a mandatory ability_choice
    -- here is made by _settle_record, as a pending one is.
    for _, e in ipairs(State._decision_queue or {}) do
        if type(e) == "table" then
            table.insert(rec.queue, _record_decision(e))
        end
    end
    local m = rec.module
    local saved = Actions and Actions._saved_activation
    if type(saved) == "table" then
        m.saved_activation = _plain_copy(saved)
        -- Last Wail's finish() reads the parent's owner from a closure local;
        -- recover it from State. A parent already dead at save time has no
        -- unit, so the seat that was active is the best witness left.
        local pu = saved.unit_id and State.units[saved.unit_id]
        m.saved_activation_owner = (pu and pu.owner) or _str(State.active_player)
    end
    local drop = Bridge and Bridge._pending_spell_drop
    if type(drop) == "table" and type(drop.guid) == "string" then
        m.pending_spell_drop = {
            guid = drop.guid,
            player_key = _str(drop.player_key),
            card_name = _str(drop.card_name),
        }
    end
    local open = SpellsSwift and SpellsSwift.open_reaction and SpellsSwift.open_reaction()
    if type(open) == "table" then
        -- Minus its context: file-local by design (spells_swift.lua's note
        -- "must never be serialized"). Nothing reads it back on load (the
        -- window closes, ruling 2); recorded for the bot.
        m.open_reaction = { window = _str(open.window), responder = _str(open.responder) }
    end
    if Phases and Phases._move_continuation ~= nil then
        m.move_continuation = true
    end
    -- S73 fix round (the reload hole): the casts whose discard terminal was
    -- still waiting on their on_spell_resolved drain (Spells.open_cast_tail).
    -- Policy "record, then settle": _settle_record runs the State half of each.
    local tails = Spells and Spells.open_cast_tails_record and Spells.open_cast_tails_record()
    if type(tails) == "table" then
        m.open_spell_tails = tails
    end
    -- S224 fix round (F4): the after-cancel steps still queued (Expropriate's replay offer, waiting behind a prompt
    -- such as Warding Insight's): closures cannot ride the save, so the reload says each is lost.
    local steps = Spells and Spells.after_cancel_record and Spells.after_cancel_record()
    if type(steps) == "table" then
        m.after_cancel = steps
    end
    -- Templates' file-local `_overwatch_queue`, through its read accessor
    -- (templates.lua Templates.get_overwatch_queue). Policy "record, then
    -- drop": a fresh VM starts with an empty queue and nothing reads this
    -- back; the queued holders' shots are the overwatch row's recorded loss,
    -- named here for the bot. Absent when nobody is queued.
    local ow = Templates and Templates.get_overwatch_queue and Templates.get_overwatch_queue()
    if type(ow) == "table" and #ow > 0 then
        m.overwatch_queue = {}
        for _, e in ipairs(ow) do
            table.insert(m.overwatch_queue, { holder_id = _str(e.holder_id), mover_id = _str(e.mover_id) })
        end
    end
    return rec
end

---The minimal record (design section 1): the slot's four scalars only.
---@return table
local function _minimal_record()
    local d = State.pending_decision
    local rec = { v = 1 }
    if type(d) == "table" then
        local ty = _str(d.type)
        local unit_id = d.unit_id
        if unit_id == nil and type(d.context) == "table" then
            unit_id = d.context.unit_id
        end
        rec.pending = {
            type = ty,
            player_key = _str(d.player_key),
            unit_id = _str(unit_id),
            class = _decision_class(ty, d.context),
        }
    end
    return rec
end

---The onSave half. Returns the loaded record UNCHANGED while one is waiting to
---be rehydrated (design section 3.4). Otherwise builds it from live state and
---proves it encodes: TTS calls onSave on every autosave, and a table JSON.encode
---rejects (contract G9) must not take the whole save down -- that falls back to
---the minimal record. Never throws; nil only if even the fallback faulted.
---@return table|nil
function Flow.capture()
    if Flow._record ~= nil then
        return Flow._record
    end
    local ok, rec = pcall(_build_record)
    if ok and type(rec) == "table" then
        -- An encoder may reject by returning a non-string instead of throwing
        -- (onSave checks for exactly that too).
        local enc_ok, encoded = pcall(JSON.encode, rec)
        if enc_ok and type(encoded) == "string" then
            return rec
        end
    end
    local ok_min, min = pcall(_minimal_record)
    if ok_min then
        return min
    end
    return nil
end

---True when the save was written inside the initiative bid's reveal pause:
---the bid's settle (banish + set_initiative) had already run, and only the
---REVEAL_PAUSE_SECONDS (3 s since S98) Wait.time (bidding.lua _reveal_and_pause) stood between it and the
---phase advance. Latched by load_record from the S27 `bid_card.banished`
---stamp, because `Bidding.rehydrate_after_load` (later in onLoad) consumes
---those records. Cleared with `_record` (R6, owner ruling D2).
---@type boolean|nil
Flow._bid_settled = nil

---Door-driven grants settle_logical marked skipped, `{ unit_id, door }`, for
---_settle_record to announce (R7, owner ruling D3). Cleared with `_record`.
---@type table[]|nil
Flow._door_skipped = nil

---The onLoad half: store the record, and latch the bid-settled stamp
---(`Flow._bid_settled`) while the bid records are still there to read. Runs
---after State.deserialize and before Bidding.rehydrate_after_load (main.lua).
---@param rec any the decoded `flow` key of the save, or nil
function Flow.load_record(rec)
    Flow._record = (type(rec) == "table") and rec or nil
    Flow._door_skipped = nil
    Flow._bid_settled = nil
    for _, pk in ipairs({ "player1", "player2" }) do
        local pdata = State.players and State.players[pk]
        local bc = pdata and pdata.bid_card
        if type(bc) == "table" and bc.banished == true then
            Flow._bid_settled = true
        end
    end
end

-- =========================================================================
-- The logical settle (design section 3.2 item 3) -- State writes only
-- =========================================================================

---@param rec table|nil
---@return string|nil
local function _class_of(rec)
    local p = type(rec) == "table" and rec.pending or nil
    if type(p) ~= "table" then
        return nil
    end
    return p.class or (p.type and Flow.CLASS[p.type]) or "B"
end

---A grant entry whose prompt was raised by a DOOR rather than by the drain:
---its continuation (`finish_swift`, Relentless Surge's / Dreadful Command's
---`finish`) is a closure, so it is B -- re-driving it through the drain would
---replay a lost tail. Each door STAMPS its entry (R4):
---  * Arcane Mirroring (spells_swift.lua) stamps `mirror`;
---  * Relentless Surge (legacies.lua) stamps `door = "relentless_surge"`, and
---    is the one writer of `max_inches` (which also covers a save written
---    before the stamp existed);
---  * Dreadful Command (legacies.lua) stamps `door = "dreadful_command"`.
---Nothing is inferred from `act._dreadful_command_used`: it also lists an ally
---a LATER drain-driven grant (Battle Cry) targets in the same activation.
---Last Wail's entry lives inside its sub-activation, which ends on its own.
---@param ga table
---@return boolean
local function _is_door_grant(ga)
    return ga.door ~= nil or ga.mirror ~= nil or ga.max_inches ~= nil
end

---@param ga table
---@return string the door's name as the abandon line says it
local function _door_name(ga)
    local door = ga.door or ga.mirror or (ga.max_inches ~= nil and "relentless_surge") or nil
    if door == "dreadful_command" then
        return "Dreadful Command action"
    elseif door == "relentless_surge" then
        return "Relentless Surge move"
    elseif door == "arcane_mirroring" then
        return "Arcane Mirroring"
    elseif door == "command_beast" then
        return "Command Beast move"
    elseif door == "graft" then
        return "Graft action"
    end
    return (tostring(door):gsub("_", " "))
end

---@return boolean
local function _inert()
    local phase = State.current_phase
    return State.game_result ~= nil or phase == "setup" or phase == "game_over"
end

---The synchronous half, run in the load frame (ruling 4 / C-7): State writes
---only -- no objects, no prompts. Idempotent: every write is gated on the
---condition it removes. Inert in setup and once the game is decided (R16), as
---the presentational half is.
---  * `_defeating` is LEFT for the sweep (R1). It is serialized State and the
---    sweep's classifier (a first pass that had started -> reload_settle).
---    Cleared here, an autosave inside onLoad's 5-frame window would write a
---    mid-defeat unit at HP > 0 with no flag, and the next reload would never
---    defeat it. Nothing between the load frame and the sweep calls
---    process_defeat.
---  1. A live Last Wail sub-activation ENDS (design section 4), mirroring its
---     finish(): the parent comes back if its unit lives, else no activation
---     and `last_player` = the parent's seat; the spirit goes to 0 HP so the
---     sweep defeats it (an ordinary defeat: its first pass never started).
---     Without a recorded parent (an old save, or a spirit that died outside
---     anyone's activation): no activation.
---  2. Entrap the Mind's restore listeners (closures, lost with the VM) are
---     re-armed from the serialized owner marker (R2, owner ruling D1); the
---     activation-scoped spell / legacy effect records are rebuilt (S69, D-23),
---     and a pre-S69 Soul Tethering grant without a record is settled.
---  3. `current_activation.is_charging` clears, whatever the record (R12). No
---     re-entry resumes a charge (no type is a "charge-tail" that does), and a
---     stuck flag keeps Brutal Charge's +2 POW / Knockback 5 live on the unit's
---     later attacks (registry.lua). An A record with the flag set is
---     unreachable today (the charge callback clears it; a retaliation cleave
---     on the charger ends the activation).
---  4. Door-driven grants left open are marked `skipped` (see _is_door_grant)
---     and listed in `Flow._door_skipped` for _settle_record's notice (R7).
---  5. `current_activation.skill_series` (a multi-attack skill's series mark)
---     clears: the series is not resumed after a load (S272).
---(`State.end_of_activation_grants` is serialized by State since S68 Q3, so
---nothing restores it here.)
function Flow.settle_logical()
    if _inert() then
        return
    end
    local rec = Flow._record

    local act = State.current_activation
    if type(act) == "table" and act.is_sub_activation then
        local spirit_id = act.unit_id
        local m = type(rec) == "table" and type(rec.module) == "table" and rec.module or {}
        local saved = m.saved_activation
        if type(saved) == "table" and saved.unit_id and State.units[saved.unit_id] then
            State.current_activation = _plain_copy(saved)
        else
            State.current_activation = nil
            if type(saved) == "table" and State.activation_order and _str(m.saved_activation_owner) then
                State.activation_order.last_player = m.saved_activation_owner
            end
        end
        local su = spirit_id and State.units[spirit_id]
        if su then
            su.health = 0
            su._defeating = nil
        end
        if Actions then
            Actions._saved_activation = nil
        end
        if Legacies then
            Legacies._last_wail_active = false
        end
    end

    -- S272: a multi-attack skill's series mark (Actions.skill_series_mark) is cleared only by the series'
    -- callback, a closure lost with the VM; the series is not resumed after a load, so the mark goes. Read
    -- only by the agent view: no play change.
    if type(State.current_activation) == "table" then
        State.current_activation.skill_series = nil
    end

    if Legacies and Legacies.rehydrate_entrap_the_mind then
        Legacies.rehydrate_entrap_the_mind()
    end

    -- S69 (D-23): the activation-scoped spell / legacy effects. Each is a
    -- serialized record (State.activation_spell_effects) whose handlers were
    -- closures and died with the VM; this rebuilds them, or -- with no live
    -- activation, or the target gone -- drops them and runs their abandon hook
    -- (spells.lua Spells.rehydrate_activation_effects). Placement:
    --   * AFTER the Last Wail block above: that block decides what
    --     State.current_activation IS (the parent, or nil), and rehydrate keys
    --     "keep or drop" on exactly that. Before it, a sub-activation in the
    --     slot would keep records whose activation the block then ends.
    --   * BEFORE the zero-HP sweep (Flow.rehydrate_after_load, the 5-frame
    --     block): rehydrate's "target gone" test reads State.units, and the
    --     sweep removes units. A record on a unit the sweep is about to defeat
    --     is rebuilt first, so that defeat runs against the handlers the live
    --     game had (and the activation-end cleanup offs them, as it would have).
    -- Inert where settle_logical is (_inert above), and rightly: setup has no
    -- activation, and a decided game has none either --
    -- State.close_flow_for_game_over (state.lua:1273) nils the activation AND
    -- empties the list, Endgame.declare_winner's only caller of it
    -- (endgame.lua:767) being the only writer of game_result.
    -- Nil-safe: specs that load flow without effects.spells / legacies.
    if Spells and Spells.rehydrate_activation_effects then
        Spells.rehydrate_activation_effects()
    end
    -- Soul Tethering's grant from a save written BEFORE S69 carries no record
    -- (legacies.lua Legacies.rehydrate_soul_tethering); after the records, so
    -- it sees which grants a record already owns.
    if Legacies and Legacies.rehydrate_soul_tethering then
        Legacies.rehydrate_soul_tethering()
    end
    -- S216: a Graft grant the save caught open ends (its lease and its lent passive); the grant itself is a door
    -- grant, skipped and announced below.
    if APSkills and APSkills.graft_settle_after_load then
        APSkills.graft_settle_after_load()
    end

    act = State.current_activation
    if type(act) == "table" then
        if act.is_charging then
            act.is_charging = false
        end
        for _, ga in ipairs(act.granted_actions or {}) do
            -- S216: a Graft ability / passive grant is born `skipped` (it is driven at once, as
            -- Spells._drive_grant_now does); one the save caught open (not `closed`) was lost all the same.
            local open_graft = type(ga) == "table" and type(ga.graft) == "table" and not ga.closed
            if type(ga) == "table" and not ga.consumed and (not ga.skipped or open_graft) and _is_door_grant(ga) then
                ga.skipped = true
                if open_graft then
                    ga.closed = true
                end
                Flow._door_skipped = Flow._door_skipped or {}
                -- The seat now: the sweep may remove the unit before the notice.
                local gu = ga.unit_id and State.units[ga.unit_id]
                table.insert(Flow._door_skipped, { player_key = gu and gu.owner, door = _door_name(ga) })
            end
        end
    end
end

-- =========================================================================
-- Re-entry (design section 3.3)
-- =========================================================================

---@return boolean
local function _slot_busy()
    return State.pending_decision ~= nil or #(State._decision_queue or {}) > 0
end

---@param list table|nil
---@return boolean
local function _has_open_grant(list)
    for _, ga in ipairs(list or {}) do
        if type(ga) == "table" and not ga.consumed and not ga.skipped then
            return true
        end
    end
    return false
end

---Settle-to-activation (design section 5): hand off if the activation is gone
---(the sweep can tear the ACTIVE unit's activation down), else the menu.
---@param owner string|nil
local function _settle_to_activation(owner)
    if not Phases._handoff_if_activation_ended(owner or State.active_player) then
        Phases._prompt_action()
    end
end

---The live activation's next step, short of a cleave: an open grant drains
---first, else settle-to-activation.
---@param owner string|nil
local function _resume_activation(owner)
    local act = State.current_activation
    if act and _has_open_grant(act.granted_actions) then
        Phases._drain_granted_actions(function()
            Phases._prompt_action({ queue = true })
        end)
    else
        _settle_to_activation(owner)
    end
end

---Raise the ONE prompt the State says is next. The record only refines the
---step (a relic_claim resume); the step itself is derived from State, so
---`record == nil` (an old save, a Wait-gap save) works. The bid-settled latch
---(`Flow._bid_settled`, from load_record) refines the refresh step.
---Exactly one prompt: returns at once in setup / game over / with a result, and
---when anything is already pending or queued; every branch calls one owner
---entry, each of which raises one prompt.
---@param record table|nil
function Flow.reenter_from_state(record)
    if _inert() or _slot_busy() then
        return
    end
    local p = type(record) == "table" and type(record.pending) == "table" and record.pending or nil
    local phase = State.current_phase

    if phase == "refresh" then
        -- The refresh's draws are already done (phases.lua's refresh entry), so
        -- the bid is the last step of the phase. A save inside the bid's reveal
        -- pause (R6) already holds the bid's result -- banish lists and
        -- initiative -- so the step left is the advance the pause was waiting
        -- to make; asking again would replay a decided bid. The physical cards
        -- went to the banish piles in Bidding.rehydrate_after_load.
        if Flow._bid_settled then
            Phases.advance()
        elseif Legacies and Legacies.feverish_owed and Legacies.feverish_owed() then
            -- S217: a Feverish Study discard the save still owes comes first, then the bid.
            Legacies.drain_feverish_discards(function()
                Bidding.start_initiative_bid(function()
                    Phases.advance()
                end)
            end)
        else
            Bidding.start_initiative_bid(function()
                Phases.advance()
            end)
        end
    elseif phase == "deploy" then
        local ds = State.deploy_state
        if ds == nil then
            -- NEVER Phases.start_deploy_phase with a deploy_state present: it
            -- wipes `staged`, cards already paid for.
            Phases._prompt_deploy_order()
        elseif ds.sub_phase == "staging" then
            Phases._prompt_deploy_stage(ds.active_deployer)
        elseif ds.sub_phase == "placing" then
            Phases._prompt_deploy_place(ds.active_deployer)
        elseif ds.sub_phase == "item_equip" then
            Phases._prompt_deploy_equip(ds.active_deployer)
        end
    elseif phase == "action" then
        local act = State.current_activation
        if act then
            local au = State.units[act.unit_id]
            local owner = (au and au.owner) or State.active_player
            if act.start_triggers_pending and au and Actions and Actions._activation_start_step then
                -- S289 fix round: saved at the activation-start offer, before the activation-start triggers fired:
                -- the step again (the offer, then the triggers, once), then the activation goes on.
                Actions._activation_start_step(act.unit_id, function()
                    _resume_activation(owner)
                end)
            elseif act.free_melee_attack then
                -- R5: whatever the record (a B prompt lost mid-attack, none at
                -- all). The flag is written only for the active unit
                -- (templates.lua), and left to the menu it would be granted by
                -- the NEXT attack's tail (phases.lua _drain_cleave_attacks).
                Phases._drain_cleave_attacks(act.unit_id, function()
                    _resume_activation(owner)
                end)
            else
                _resume_activation(owner)
            end
        else
            local ao = State.activation_order or {}
            if _has_open_grant(State.end_of_activation_grants) then
                Phases._action_after_activation(State.active_player)
            elseif ao.first_activator == nil and ao.last_player == nil then
                Phases._prompt_first_activator()
            else
                -- The next seat's unit picker, or the phase advance.
                Phases.start_action_phase()
            end
        end
    elseif phase == "end_phase" then
        local r = p and p.type == "relic_claim" and type(p.resume) == "table" and p.resume or nil
        if r and _str(r.current) and _str(r.other) then
            Endgame._claiming_round(r.current, r.other, r.current_passed == true, r.other_passed == true, function()
                Phases.advance()
            end)
        else
            Endgame.process_end_phase(function()
                Phases.advance()
            end)
        end
    end
end

-- =========================================================================
-- The presentational half (design section 3.2 item 5)
-- =========================================================================

local SETTLE_AMBER = { r = 1, g = 0.7, b = 0.4 }

---What the one-line B notice calls a lost prompt. Data, not prose: a type not
---listed reads as "<type words> prompt".
local LOST_WHAT = {
    die_roll = "die roll",
    retaliation_offer = "free-hit offer",
    swift_reaction = "reaction window",
    overwatch = "Overwatch shot",
    concurrent_trigger_order = "trigger order",
    concurrent_trigger_side = "trigger order",
    defeat_effect_order = "effect order",
    action_select_spell_target = "spell cast",
    soul_sacrifice = "spell cast",
    catalyst = "spell cast",
    mystic_reverberation = "spell effect",
    necrophage = "Necrophage banish",
    penance = "Penance offer",
    sentinel = "Sentinel charge offer",
    unleash = "Unleash charge offer",
    command_beast = "Command Beast offer",
    convoke_fallen = "Convoke Fallen search",
    salvage_pick = "Salvage return",
    demand_confession_reveal = "Demand Confession reveal",
    demand_confession_answer = "Demand Confession answer",
    demand_confession_discard = "Demand Confession discard",
    triumvirate_refresh = "Triumvirate Liturgy refresh",
    choice_of_malady = "Choice of Malady choice",
    enforce_balance_discard = "Enforce Balance discard",
    arks_vision = "Ark's Vision reveal",
}

---@param ty string|nil
---@param ctx table|nil the record's sanitized context
---@return string
local function _lost_what(ty, ctx)
    if not ty then
        return "prompt"
    end
    -- S200: the generic choice is named by its source ("Stance choice").
    if ty == "ability_choice" and type(ctx) == "table" and type(ctx.source) == "string" then
        return ctx.source .. " choice"
    end
    -- S204: a cost offer's discard loses the cast; any other is named by its source.
    if ty == "optional_discard" then
        if type(ctx) == "table" and ctx.cast_cost ~= true and type(ctx.source) == "string" then
            return ctx.source .. " discard"
        end
        return "spell cast"
    end
    -- S202 fix round (F6): an ability's damage-order pick (Tremor) on the spell
    -- picker is not a spell cast ("Tremor damage order").
    if
        ty == "action_select_spell_target"
        and type(ctx) == "table"
        and type(ctx.order_pick) == "table"
        and type(ctx.order_pick.source) == "string"
    then
        return ctx.order_pick.source .. " damage order"
    end
    if LOST_WHAT[ty] then
        return LOST_WHAT[ty]
    end
    if ty:find("^action_select_spell_slot_") then
        return "spell cast"
    end
    return ty:gsub("_", " ") .. " prompt"
end

---"Reloaded: Red's <what> was abandoned." -- the seat named ONCE (owned
---prompts name the seat once), from the same State.players[pk].color forward
---mapping the HUD's seat badge uses.
---@param p table
local function _announce_abandoned(p)
    if not printToAll then
        return
    end
    local pdata = p.player_key and State.players and State.players[p.player_key]
    local seat = pdata and pdata.color
    local who = seat and (seat .. "'s ") or "the "
    printToAll("Reloaded: " .. who .. _lost_what(p.type, p.context) .. " was abandoned.", SETTLE_AMBER)
end

---Q1 (REFUND), mirroring the AP and the colour of the engine's OWN refusal of
---the same die (`on_refused` in Actions.perform_attack). The line differs on
---purpose: on_refused says "could not be prompted", this says "lost on reload".
---  * the refund lands only on the recorded attacker's activation (R15:
---    `ctx.attacker_id`; hardening -- perform_attack refuses a non-active
---    attacker today). A record without it (an earlier S68 build) refunds as
---    before;
---  * a paid attack refunds `Config.AP_COST_ATTACK` -- AP back to its
---    pre-attack value -- and drops Undo;
---  * a FREE attack refunds nothing (on_refused's `if not free`);
---  * a CHARGE refunds nothing: on_refused's +1 is undone by the charge's own
---    restore of its pre-grant snapshot (Phases._action_charge_execute), so the
---    engine's refusal leaves the whole charge spent. Owner ruling, S68
---    mid-build; `is_charging` is cleared by settle_logical.
---S76 F2 (PN-7'): the bearer's Penance offer, raised immediately before this
---same die, settles through here too (`what` names the lost prompt).
---@param ctx table
---@param what string|nil "die roll" (default) | "Penance offer"
local function _settle_attack_roll(ctx, what)
    local is_charge = ctx.reason == "charge"
    if printToAll then
        printToAll(
            "[Engine] "
                .. (is_charge and "Charge" or "Attack")
                .. ": "
                .. (what or "die roll")
                .. " lost on reload — "
                .. tostring(ctx.attacker_card)
                .. " does not attack "
                .. tostring(ctx.target_card)
                .. ".",
            SETTLE_AMBER
        )
    end
    local act = State.current_activation
    local same_attacker = act ~= nil and (ctx.attacker_id == nil or act.unit_id == ctx.attacker_id)
    if not is_charge and ctx.free ~= true and same_attacker then
        act.ap = act.ap + Config.AP_COST_ATTACK
    end
    State.clear_undo()
end

---S207 review fix F7: the die of a free attack made inside a cast in flight --
---a Spellbreaker shot or a Bloodboil attack -- lost to a reload. The cast is
---lost as at the offer that raised the attack (the open tail put the card in
---the discard, the echo stays spent); what the attack's seat paid stands (the
---Hunter's exhaust, Bloodboil's discard). Nothing is refunded: a free attack
---spends nothing of the active unit's.
---@param p table the record's pending entry
---@param ctx table its sanitized context
local function _settle_cast_attack_roll(p, ctx)
    local pdata = p.player_key and State.players and State.players[p.player_key]
    local who = (pdata and pdata.color) and (pdata.color .. "'s ") or "the "
    local bloodboil = ctx.reason == "bloodboil"
    local attacker = tostring(ctx.attacker_card or "the unit")
    local target = tostring(ctx.target_card or "its target")
    local paid
    if bloodboil then
        paid = "a card was discarded, but " .. attacker .. " does not attack " .. target
    else
        paid = attacker .. " stays exhausted and does not attack " .. target
        local spent = type(ctx.spent) == "table" and ctx.spent or {}
        if #spent > 0 then
            paid = paid
                .. " ("
                .. table.concat(spent, ", ")
                .. (#spent == 1 and " already attacked and stays exhausted" or " already attacked and stay exhausted")
                .. ")"
        end
    end
    local spell = tostring(ctx.spell or "the spell")
    local pile = "the card is in the discard, its echo stays spent"
    if ctx.door == "recall" then
        pile = "the card is banished (Spell Recall), the AP stays spent"
    end
    local fate
    if ctx.cancelled then
        fate = spell .. " was already cancelled"
    else
        fate = spell .. " was caught mid-cast by the reload and does not resolve (" .. pile .. ")"
    end
    printToAll(
        "Reloaded: "
            .. who
            .. (bloodboil and "Bloodboil attack" or "Spellbreaker attack")
            .. " was abandoned: "
            .. paid
            .. "; "
            .. fate
            .. ".",
        SETTLE_AMBER
    )
end

---S200 fix round (F2): a MANDATORY `ability_choice` (Stance: "choose one")
---lost to a reload is not left unmade: while the activation it was raised for
---is still live, its fallback pick is applied through the source's own path
---(Templates.settle_lost_choice -> Templates.ABILITY_CHOICE_SETTLE[source]) and
---one plain line says so -- "Reloaded: Red's Stance choice was made
---automatically: +2 Accuracy." Returns false when nothing was applied (no
---settle for the source, the activation gone, the pick already armed): the
---caller then reads it as abandoned, as before.
---@param p table the record's pending entry
---@param ctx table its sanitized context
---@return boolean settled
local function _settle_mandatory_choice(p, ctx)
    if not (Templates and Templates.settle_lost_choice) then
        return false
    end
    local label = Templates.settle_lost_choice(ctx)
    if not label then
        return false
    end
    if printToAll then
        local pdata = p.player_key and State.players and State.players[p.player_key]
        local seat = pdata and pdata.color
        local who = seat and (seat .. "'s ") or "the "
        printToAll(
            "Reloaded: " .. who .. _lost_what(p.type, ctx) .. " was made automatically: " .. label .. ".",
            SETTLE_AMBER
        )
    end
    return true
end

---Q9: snap ONE standee to its State position (only the record's unit_id /
---mover_id -- a global snap would fight HudCompat and mid-flight smooth moves).
---@param uid any
local function _snap(uid)
    local u = type(uid) == "string" and State.units[uid] or nil
    if not (u and u.guid and u.position and getObjectFromGUID) then
        return
    end
    local ok, obj = pcall(getObjectFromGUID, u.guid)
    if ok and obj then
        Phases._snap_standee_to(obj, u.position)
    end
end

---The dragged spell card (`Bridge._pending_spell_drop`, recorded because it is
---module state) goes back where the logical state says it is: to the hand via
---the S29 release path while the hand still lists it (every wired path debits
---the hand only after the cast resolves), else to the discard.
---@param m table
local function _release_spell_drop(m)
    local drop = m.pending_spell_drop
    if type(drop) ~= "table" or not _str(drop.guid) then
        return
    end
    local pk = _str(drop.player_key)
    local in_hand = true
    if pk and drop.card_name and State.players[pk] then
        in_hand = false
        for _, name in ipairs(State.players[pk].hand or {}) do
            if name == drop.card_name then
                in_hand = true
                break
            end
        end
    end
    if in_hand then
        Bridge._pending_spell_drop = { guid = drop.guid, player_key = pk, card_name = _str(drop.card_name) }
        pcall(Bridge.release_spell_drop)
    elseif Bridge.move_card_to_discard then
        Bridge._pending_spell_drop = nil
        pcall(Bridge.move_card_to_discard, pk, drop.guid)
    end
end

---R7 (owner ruling D3): one line per door grant settle_logical skipped --
---"Reloaded: Red's Dreadful Command action grant was abandoned." -- the seat
---(the grant unit's owner, read in the load frame) named once. Consumes the list, so it prints once.
local function _announce_door_skips()
    local list = Flow._door_skipped
    Flow._door_skipped = nil
    if type(list) ~= "table" or not printToAll then
        return
    end
    for _, e in ipairs(list) do
        local pdata = e.player_key and State.players and State.players[e.player_key]
        local seat = pdata and pdata.color
        local who = seat and (seat .. "'s ") or "the "
        printToAll("Reloaded: " .. who .. tostring(e.door) .. " grant was abandoned.", SETTLE_AMBER)
    end
end

---The per-type B / A* settles: no prompt is raised here (the ONE raise is
---reenter_from_state's).
---@param rec table|nil
local function _settle_record(rec)
    -- Before the record check: an old save (no record) skips door grants too.
    _announce_door_skips()
    if type(rec) ~= "table" then
        return
    end
    local m = type(rec.module) == "table" and rec.module or {}
    -- S73 fix round (the reload hole): a cast caught inside its
    -- on_spell_resolved drain (a Mystic Reverberation / Essence Burst /
    -- Dreadful Command / Warding Insight prompt, or anything those raised) had
    -- spent its echo and landed its effect, but its discard was the drain's
    -- terminal -- a closure. Settled here, before the dragged card's release
    -- (which then finds the card out of the hand and sends it to the discard),
    -- whatever the pending prompt's class: no class can bring the closure back.
    if Spells and Spells.settle_cast_tails and type(m.open_spell_tails) == "table" then
        local ok_tails, err_tails = pcall(Spells.settle_cast_tails, m.open_spell_tails)
        if not ok_tails and printToAll then
            printToAll(
                "[Flow] reload: settling a spell's discard failed: " .. tostring(err_tails),
                { r = 1, g = 0.3, b = 0.3 }
            )
        end
    end
    if Bridge then
        _release_spell_drop(m)
    end
    -- S224 fix round (F4): an Expropriate replay offer queued but not yet raised is lost with the VM; say so (the spell
    -- stays cancelled in its owner's discard pile).
    for _, e in ipairs(type(m.after_cancel) == "table" and m.after_cancel or {}) do
        if type(e) == "table" and e.kind == "expropriate" and printToAll then
            local pdata = type(e.by) == "string" and State.players and State.players[e.by]
            local who = (pdata and pdata.color) and (pdata.color .. "'s ") or "the "
            printToAll(
                "Reloaded: "
                    .. who
                    .. "Expropriate replay of "
                    .. tostring(e.card or "the spell")
                    .. " was lost: it stays cancelled in its owner's discard pile and is not played again.",
                SETTLE_AMBER
            )
        end
    end
    -- S219 (R7): a MANDATORY ability_choice still waiting in the queue at the save (Salvage the Flesh behind another
    -- prompt) is made the same way as a pending one (the queue is never re-raised, so it used to be dropped). Each
    -- entry once, in queue order, through the source's own settle (Templates.ABILITY_CHOICE_SETTLE: Stance, Salvage).
    for _, q in ipairs(type(rec.queue) == "table" and rec.queue or {}) do
        if type(q) == "table" and q.type == "ability_choice" and type(q.context) == "table" then
            if q.context.mandatory == true then
                pcall(_settle_mandatory_choice, q, q.context)
            end
        end
    end
    local p = type(rec.pending) == "table" and rec.pending or nil
    if not p then
        return
    end
    local cls = _class_of(rec)
    local ctx = type(p.context) == "table" and p.context or {}
    if cls == "B" or cls == "A*" then
        _snap(p.unit_id or ctx.unit_id)
        _snap(ctx.mover_id)
    end
    if p.type == "deploy_equip_target" and _str(ctx.card_obj_guid) and Bridge and Bridge.move_card_to_hand then
        -- Q4. Verified: Bridge.move_card_to_hand(player_key, card_guid)
        -- (bridge.lua). The engine's own cancel uses return_bid_card_to_hand
        -- with the live object, which a record cannot carry.
        pcall(Bridge.move_card_to_hand, p.player_key, ctx.card_obj_guid)
    end
    if cls == "B" then
        if p.type == "die_roll" and ctx.perform_attack == true then
            _settle_attack_roll(ctx)
        elseif p.type == "die_roll" and (ctx.reason == "spellbreaker" or ctx.reason == "bloodboil") and printToAll then
            _settle_cast_attack_roll(p, ctx)
        elseif p.type == "penance" and ctx.perform_attack == true then
            _settle_attack_roll(ctx, LOST_WHAT.penance)
        elseif p.type == "ability_choice" and ctx.mandatory == true and _settle_mandatory_choice(p, ctx) then
            -- S200 fix round (F2): settled and announced in place.
            return
        elseif p.type == "ability_choice" and ctx.source == "Spellbreaker" and printToAll then
            -- S206: the offer sits inside a cast that is played and paid. A
            -- reload loses the cast in flight exactly as at its counter window
            -- (the open tail above put the card in the discard, the echo stays
            -- spent, the spell does not resolve); the Hunters still offered are
            -- not spent. S206 fix round: a re-raised offer names the Hunters
            -- that already attacked (`data.spent`: exhausted, their damage
            -- stands); a recalled spell's record banishes the card (S73 F3).
            local pdata = p.player_key and State.players and State.players[p.player_key]
            local who = (pdata and pdata.color) and (pdata.color .. "'s ") or "the "
            local data = type(ctx.data) == "table" and ctx.data or {}
            local recall = data.door == "recall"
            local pile = recall and "the card is banished (Spell Recall)" or "the card is in the discard"
            local cost = recall and "the AP stays spent" or "its echo stays spent"
            local spent = type(data.spent) == "table" and data.spent or {}
            local hunters = "no unit was exhausted"
            if #spent > 0 then
                local verb = " already attacked and stay exhausted (their damage stands)"
                if #spent == 1 then
                    verb = " already attacked and stays exhausted (its damage stands)"
                end
                hunters = table.concat(spent, ", ") .. verb .. "; the Hunters still offered are not exhausted"
            end
            printToAll(
                "Reloaded: "
                    .. who
                    .. "Spellbreaker offer was abandoned: "
                    .. tostring(data.spell or "the spell")
                    .. " was caught mid-cast by the reload and does not resolve ("
                    .. pile
                    .. ", "
                    .. cost
                    .. "; "
                    .. hunters
                    .. ").",
                SETTLE_AMBER
            )
        elseif p.type == "optional_discard" and ctx.demand == true and printToAll then
            -- S205: Demand Spell's answer sits between an attack's roll and its
            -- damage, so the attack is lost as at every such prompt (class B):
            -- no damage, no discard, the AP stays spent. Said plainly, so the
            -- defender's seat is not read as having chosen anything.
            local pdata = p.player_key and State.players and State.players[p.player_key]
            local who = (pdata and pdata.color) and (pdata.color .. "'s ") or "the "
            printToAll(
                "Reloaded: "
                    .. who
                    .. "answer to Demand Spell was abandoned: "
                    .. tostring(ctx.attacker_card or "the")
                    .. "'s attack on "
                    .. tostring(ctx.target_card or "its target")
                    .. " is lost (no damage dealt; the AP stays spent).",
                SETTLE_AMBER
            )
        elseif
            (
                (p.type == "optional_discard" and ctx.bloodboil == true)
                or (p.type == "ability_choice" and ctx.source == "Bloodboil")
            ) and printToAll
        then
            -- S207: Bloodboil's offer (and its ally pick) sits inside a cast that
            -- is played and paid: the cast in flight is lost as at Spellbreaker's
            -- offer. Says whether a card was discarded and whether the attack was made.
            local pdata = p.player_key and State.players and State.players[p.player_key]
            local who = (pdata and pdata.color) and (pdata.color .. "'s ") or "the "
            local pick = p.type == "ability_choice"
            local data = pick and (type(ctx.data) == "table" and ctx.data or {}) or ctx
            local recall = data.door == "recall"
            local spell = tostring(data.spell or "the spell")
            local what = "no card was discarded and no attack was made"
            if pick then
                what = "a card was discarded, but no attack was made"
            end
            local fate
            if data.cancelled then
                fate = spell .. " was already cancelled"
            else
                fate = spell
                    .. " was caught mid-cast by the reload and does not resolve ("
                    .. (recall and "the card is banished (Spell Recall)" or "the card is in the discard")
                    .. ")"
            end
            printToAll(
                "Reloaded: "
                    .. who
                    .. (pick and "Bloodboil ally pick" or "Bloodboil offer")
                    .. " was abandoned: "
                    .. what
                    .. "; "
                    .. fate
                    .. ".",
                SETTLE_AMBER
            )
        elseif p.type == "ability_choice" and ctx.source == "Expropriate" and printToAll then
            -- S223: the replay offer comes after the cancel: the spell stays cancelled (its card in its owner's
            -- discard pile) and is not played again.
            local pdata = p.player_key and State.players and State.players[p.player_key]
            local who = (pdata and pdata.color) and (pdata.color .. "'s ") or "the "
            local data = type(ctx.data) == "table" and ctx.data or {}
            printToAll(
                "Reloaded: "
                    .. who
                    .. "Expropriate offer was abandoned: "
                    .. tostring(data.spell or "the spell")
                    .. " stays cancelled in its owner's discard pile and is not played again.",
                SETTLE_AMBER
            )
        else
            _announce_abandoned(p)
        end
    end
end

---Finish every defeat a save caught half-done (design section 5.1), in sorted
---id order, classified HERE by the serialized `_defeating` (R1):
---  * flagged (any HP -- a sacrifice is defeated at HP > 0): its first pass had
---    started, so `Combat.process_defeat` with `{ reload_settle = true }` -- no
---    `on_unit_defeated` fire, no enemy_defeated window (Q5: the trigger
---    counts as skipped), no second defeated_allies entry; mastery, discard,
---    husk and the standee return run as normal;
---  * unflagged at <= 0 HP: a LETHAL-STAGE unit (a prompt raised from the
---    on_lethal_damage drain, e.g. the Last Wail offer; a Last Wail spirit
---    sent to 0 HP by settle_logical). Its first pass never started, so it
---    gets an ORDINARY defeat -- exactly what declining the offer live does --
---    and on_unit_defeated / the enemy_defeated window fire. A prompt raised
---    there suspends the chain; `after` runs when it completes, and
---    reenter_from_state's busy-slot guard keeps it to one prompt.
---  * unflagged at any HP carrying `_last_wail_offered` (S268): a unit defeated
---    standing whose Last Wail offer was pending -- the same ordinary defeat.
---    What the lost continuation would have done after it is lost too (Pact of
---    Demise's second defeat, Gift of Flesh's half-mastery / echo split: the
---    ordinary defeat pays the full mastery).
---Kill credit is lost either way (`killer_id = nil`; owner ruling D4: the killer
---is a closure local of the caller). Stated limitation: a save landing while
---the chain is suspended on such a prompt skips this record's B notice; the
---next load still derives re-entry from State.
---@param after function
local function _sweep(after)
    local ids = {}
    for uid, u in pairs(State.units or {}) do
        -- S268: `_last_wail_offered` -- a Last Wail offer (or the spirit's
        -- action) was under way for a unit defeated STANDING (Pact of Demise,
        -- Gift of Flesh): lost with the VM, its defeat is finished here as an
        -- ordinary one, never left on the board (the mark keeps the offer from
        -- being asked again, S68 Q5).
        if
            type(u) == "table"
            and (u._defeating == true or u._last_wail_offered == true or (type(u.health) == "number" and u.health <= 0))
        then
            table.insert(ids, uid)
        end
    end
    table.sort(ids)
    local i = 0
    local step
    step = function()
        i = i + 1
        local uid = ids[i]
        if uid == nil then
            after()
            return
        end
        local u = State.units[uid]
        if not u then
            step()
            return
        end
        -- Read the class, THEN clear: with the flag set, process_defeat
        -- swallows the call and the unit would stay forever.
        local mid = (u._defeating == true)
        u._defeating = nil
        local done = false
        local function next_once()
            if done then
                return
            end
            done = true
            step()
        end
        local ok, err
        if mid then
            -- S209 review fix (F6): a Triumph Over Weakness defeat caught mid-way
            -- loses its replacement (no successor is seeded here): say so.
            if NartakSpells and NartakSpells.reload_settle_notice then
                pcall(NartakSpells.reload_settle_notice, u)
            end
            -- S224: and a Jonru's Mastercraft defeat (its unit stays in the deck).
            if JonruSpells and JonruSpells.reload_settle_notice then
                pcall(JonruSpells.reload_settle_notice, u)
            end
            ok, err = pcall(Combat.process_defeat, uid, nil, next_once, { reload_settle = true })
        else
            ok, err = pcall(Combat.process_defeat, uid, nil, next_once)
        end
        if not ok then
            if printToAll then
                printToAll("[Flow] reload: settling the defeat of " .. tostring(uid) .. " failed: " .. tostring(err), {
                    r = 1,
                    g = 0.3,
                    b = 0.3,
                })
            end
            next_once()
        end
    end
    step()
end

---@param rec table|nil
local function _rehydrate(rec)
    if _inert() then
        return
    end
    _sweep(function()
        -- A defeat emitter that raised after all (design section 3.3: "if it
        -- raised a prompt, stop") owns the slot; reenter's guard steps aside.
        _settle_record(rec)
        Flow.reenter_from_state(rec)
        if not _slot_busy() and not _inert() and printToAll then
            local p = type(rec) == "table" and rec.pending or nil
            printToAll(
                "[Flow] reload: no prompt could be re-raised for "
                    .. tostring(State.current_phase)
                    .. "/"
                    .. tostring(type(p) == "table" and p.type or "none"),
                { r = 1, g = 0.3, b = 0.3 }
            )
        end
    end)
end

---The presentational half, from onLoad's 5-frame block: the sweep, the B / A*
---settles, the one re-raise, the red beacon when nothing could be raised. The
---LAST statement consumes the record -- whatever happened before it -- so a
---second call (TTS rewind, a driver calling onLoad twice) settles nothing again
---and, with a prompt now pending, raises nothing.
function Flow.rehydrate_after_load()
    local rec = Flow._record
    local ok, err = pcall(_rehydrate, rec)
    if not ok and printToAll then
        printToAll("[Flow] reload recovery failed: " .. tostring(err), { r = 1, g = 0.3, b = 0.3 })
    end
    Flow._record = nil
    Flow._bid_settled = nil
    Flow._door_skipped = nil
end
