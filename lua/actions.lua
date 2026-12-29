-- Actions: activation lifecycle, AP tracking, alternating activations,
-- attack orchestration, and echo deduction for the Malediction engine.
-- Depends on: Config, State, Events, Movement, Engagement, Combat, HudCompat, UI_Engine.

Actions = {}

-- =========================================================
-- Alternating activation helpers
-- =========================================================

---Check if a player has any refreshed (non-exhausted) units.
---@param player_key string "player1"|"player2"
---@return boolean
function Actions._has_refreshed_units(player_key)
    for _, unit in pairs(State.units) do
        if unit.owner == player_key and not unit.exhausted then
            return true
        end
    end
    return false
end

---Update player-done flags based on remaining refreshed units.
---
---S51 CA-33: DERIVED from live state on every call, in both directions -- not
---a one-way latch. A unit un-exhausted mid-phase (Endless Rage) re-opens its
---seat; under the old latch the seat stayed done, `get_next_activating_player`
---never offered it again and the phase could end with that unit unused. The
---flags are read only here (`get_next_activating_player`,
---`_check_action_phase_end`), both of which call this first.
function Actions._update_player_done()
    State.activation_order.player1_done = not Actions._has_refreshed_units("player1")
    State.activation_order.player2_done = not Actions._has_refreshed_units("player2")
end

---Get which player should activate next.
---@return string|nil player_key, or nil if action phase should end
function Actions.get_next_activating_player()
    Actions._update_player_done()
    local order = State.activation_order

    -- If both players are done, action phase should end
    if order.player1_done and order.player2_done then
        return nil
    end

    -- If one player is done, the other continues
    if order.player1_done then
        return "player2"
    end
    if order.player2_done then
        return "player1"
    end

    -- Alternate: opposite of who went last
    if order.last_player == "player1" then
        return "player2"
    end
    if order.last_player == "player2" then
        return "player1"
    end

    -- First activation of the round: whoever the initiative holder CHOSE
    -- (D5, game_rules.md:148 -- "Initiative player chooses who activates first
    -- (or defers)"). Written by Phases._prompt_first_activator when that prompt
    -- resolves, and cleared with the rest of activation_order on every round's
    -- entry to the action phase.
    --
    -- nil on every path that never raised the prompt -- a direct
    -- start_action_phase call, a refused prompt, a spec -- and the pre-D5
    -- default (the initiative player) still applies there.
    --
    -- Deliberately NOT expressed as a last_player pre-write: begin_activation
    -- gates the Seize the Initiative swift window on `last_player == nil`
    -- (:144 below), so pre-writing it would force the same order while
    -- silently closing that window for the whole game. See the doc block on
    -- Phases._prompt_first_activator.
    return order.first_activator or State.initiative
end

---Check if action phase should end (both players done).
function Actions._check_action_phase_end()
    Actions._update_player_done()
    if State.activation_order.player1_done and State.activation_order.player2_done then
        Events.fire("on_action_phase_complete")
    end
end

-- =========================================================
-- Activation lifecycle
-- =========================================================

---Check whether a unit can be activated.
---@param unit_id string
---@return table {valid=bool, reason=string|nil}
function Actions.can_activate(unit_id)
    if State.current_phase ~= "action" then
        return { valid = false, reason = "not in action phase" }
    end

    if State.current_activation ~= nil then
        return { valid = false, reason = "activation already in progress" }
    end

    local unit = State.units[unit_id]
    if not unit then
        return { valid = false, reason = "unit not found" }
    end

    if unit.exhausted then
        return { valid = false, reason = "unit is exhausted" }
    end

    -- Check alternating activations
    local next_player = Actions.get_next_activating_player()
    if next_player == nil then
        return { valid = false, reason = "action phase is complete" }
    end
    if unit.owner ~= next_player then
        return { valid = false, reason = "not this player's turn to activate" }
    end

    -- Phase 2E: Frenzied constraint — Frenzied allies must activate first
    if EffectRegistry and not EffectRegistry.has_skill(unit_id, "Frenzied") then
        for uid, u in pairs(State.units) do
            if uid ~= unit_id and u.owner == unit.owner and not u.exhausted then
                if EffectRegistry.has_skill(uid, "Frenzied") then
                    return { valid = false, reason = "Frenzied allies must activate first" }
                end
            end
        end
    end

    return { valid = true }
end

---Forward declaration (S33 Stage C): the committing half of
---`Actions.begin_activation`, defined immediately after it. Assigned rather
---than declared with `function` so the name resolves as an upvalue.
---@type fun(unit_id: string, async_ok: boolean, on_windows_closed: fun())
local _begin_activation_commit

---Begin a unit activation: exhaust, set AP, fire event.
---
---🔴 S33 STAGE C -- HYBRID, AND THIS ONE IS A CONTRACT CHANGE RATHER THAN AN
---ADDED ARGUMENT. The three timing windows in here were bare two-argument
---emitters, so §52 short-circuited them and their four cards -- Seize the
---Initiative, Curse of Lethargy, Dreadheart's Presence, Endless Rage -- had
---never prompted at a table. Converting them means this function can no longer
---always answer inline, and its answer is READ INLINE by its caller: a seize
---comes back as `{valid=false, seized=true, new_initiative=...}`.
---
---DUAL-ARMED ON `on_done ~= nil`, which is what makes that survivable. The bare
---`test_harness.lua` callers (sixteen at S71), every spec that reads the
---return, and any future caller that just wants the refusal keep the
---synchronous shape byte for byte (their windows stay bare and, since S71,
---their on_activation_start fire seeds no continuations table, so every
---handler acts inline and nothing can suspend under them). Only a caller that
---supplies a continuation can be suspended -- and there is exactly one in
---production, `Phases._action_activate`.
---@param unit_id string
---@param on_done? fun(result: table) Optional continuation. When supplied, the
---  result is delivered through it EXACTLY once.
---@return table|nil {valid=bool, reason=string|nil} when sync.
---
---⚠️ ON THE ASYNC ARM THE RETURN IS NOT RELIABLY NIL, and saying otherwise would
---be the kind of contract a caller quietly depends on. `deliver` writes
---`sync_result` before it calls `on_done`, so a window that resolves INLINE --
---no card available, the §52 guard, the per-seat toggle, or a test hook that
---answers immediately -- returns the same table it just delivered. It is nil
---only when something genuinely suspended. A CPS caller must read its answer
---from the continuation and ignore the return entirely; that is what
---`Phases._action_activate` does.
function Actions.begin_activation(unit_id, on_done)
    local async_ok = on_done ~= nil
    local sync_result = nil
    -- One-shot for the same reason every converted emitter in the engine has
    -- one: a window resumes us from inside State.resolve_decision's pcall, so a
    -- throw downstream is swallowed and its raiser re-advanced.
    local delivered = false
    local function deliver(result)
        if delivered then
            return
        end
        delivered = true
        sync_result = result
        if on_done then
            on_done(result)
        end
    end

    local check = Actions.can_activate(unit_id)
    if not check.valid then
        deliver(check)
        return sync_result
    end

    ---The tail: everything after both activation-start windows have closed.
    ---
    ---@param refusal? table S33 review fix. The committing half can now bail out
    ---  -- the declaring unit may have been removed while the
    ---  `first_activator_declared` window was open -- and when it does, the
    ---  caller must be told rather than handed a cheerful `{valid = true}` for
    ---  an activation that never happened.
    local tail_ran = false
    local function _after_activation_start_windows(refusal)
        if tail_ran then
            return
        end
        tail_ran = true

        if refusal then
            deliver(refusal)
            return
        end

        if UI_Engine and UI_Engine.update then
            UI_Engine.update()
        end

        deliver({ valid = true })
    end

    ---Everything from the exhaust onward -- i.e. everything the
    ---`first_activator_declared` window sits in front of, and must be able to
    ---cancel outright.
    local activated_ran = false
    local function _after_first_activator(first_ctx)
        if activated_ran then
            return
        end
        activated_ran = true

        if first_ctx and first_ctx.initiative_seized then
            deliver({ valid = false, seized = true, new_initiative = first_ctx.new_initiative })
            return
        end

        _begin_activation_commit(unit_id, async_ok, _after_activation_start_windows)
    end

    -- Phase 2F-2: first_activator_declared window (before any state mutation)
    --
    -- ⚠️ "BEFORE ANY STATE MUTATION" IS NOW LOAD-BEARING RATHER THAN TIDY. The
    -- responder answers this one in a later frame, so between the offer and the
    -- answer the declaring unit must still be unexhausted and
    -- State.current_activation must still be nil -- otherwise a seize would
    -- leave the loser's unit spent and an activation half-built for a turn that
    -- never happened.
    if State.activation_order.last_player == nil and SpellsSwift and SpellsSwift.check_timing_window then
        local first_ctx = { unit_id = unit_id }
        if async_ok then
            SpellsSwift.check_timing_window("first_activator_declared", first_ctx, function()
                _after_first_activator(first_ctx)
            end)
            return sync_result
        end
        SpellsSwift.check_timing_window("first_activator_declared", first_ctx)
        _after_first_activator(first_ctx)
        return sync_result
    end

    _after_first_activator(nil)
    return sync_result
end

---The committing half of `Actions.begin_activation`: exhaust, build
---State.current_activation, fire on_activation_start, then open the two
---activation-start windows and hand off to the tail.
---
---Split out in S33 Stage C so the `first_activator_declared` window above has
---something to suspend. Lifted out rather than nested (the way Stage B's three
---`perform_attack` windows are) because this one has to sit BELOW the public
---function that suspends into it: `Actions.begin_activation` is the documented
---entry point and reads better with its own dual arm intact. File-local and
---forward-declared, so the name never reaches _G.
---@param unit_id string
---@param async_ok boolean the caller supplied a continuation, so a window may suspend
---@param on_windows_closed fun() the tail
_begin_activation_commit = function(unit_id, async_ok, on_windows_closed)
    -- 🔴 S33 REVIEW FIX -- RE-CHECK ACROSS THE SUSPENSION. `Actions.can_activate`
    -- ran BEFORE the `first_activator_declared` window; this runs AFTER it, on
    -- the far side of a player decision. The reaction's own resolution chain can
    -- remove the declaring unit -- an `on_spell_played` / `on_card_discarded` /
    -- `on_spell_resolved` handler, the nested `spell_play` counter window, or a
    -- resolver that defeats it -- and a bare `unit.exhausted = true` on a nil
    -- unit throws inside `State.resolve_decision`'s pcall, which re-advances
    -- nothing: the activation freezes with no prompt and one chat line.
    --
    -- Unreachable before Stage C, because the window was a bare two-argument
    -- call that never suspended. Converting it is what made the gap reachable.
    local unit = State.units[unit_id]
    if not unit then
        on_windows_closed({ valid = false, reason = "unit no longer exists" })
        return
    end
    unit.exhausted = true

    -- HUD highlight (activation indicator). Visual rotate-to-exhausted is
    -- deferred to Actions.end_activation per tabletop convention: a unit
    -- that is *currently being activated* should still be upright; the
    -- side-flip means "done for this round".
    local obj = getObjectFromGUID(unit.guid)
    if obj then
        -- S193 6.3: this is the unit starting its activation (current_activation is set just below)
        HudCompat.set_activated(obj, true, true)
    end

    -- S258: no attack window is open at an activation's start; a stuck count is dropped here.
    Actions.reset_attack_window_depth()
    State.current_activation = {
        unit_id = unit_id,
        ap = Config.AP_PER_ACTIVATION,
        channel_played = false,
        ranged_attacks = 0,
        spell_played = false,
        -- Phase 2D-2: trigger tracking
        melee_hits = {},
        dash_available = false,
        dash_used = false,
        single_minded = false,
        sm_choice = nil,
        sm_free_used = false,
        free_melee_attack = false,
        free_move = false,
        -- Phase 2D-3: spell + terrain tracking
        hits_scored_against = {},
        granted_actions = {},
        defeated_allies = {},
        hazardous_applied = {},
        -- Phase 2E-1: AP-cost skill + passive tracking
        skill_usage = {},
        spell_focus_active = false,
        channels_played_from_hand = 0,
        -- Phase 2E-3: interactive passive + legacy tracking
        protection_uses = {},
        fang_used = false,
        spelleater_used = false,
        everkeep_used = false,
        is_charging = false,
        -- Frenzied compulsion: set true on a successful charge (persists for
        -- the rest of the activation, unlike the transient is_charging flag).
        charged_this_activation = false,
        -- Frenzied compulsion: snapshot of "this unit must charge before
        -- doing anything else", computed below once the table exists.
        frenzied_must_charge = false,
        -- Phase 2F-3: quicken tracking
        unit_discarded_this_activation = false,
    }

    -- Frenzied compulsion (SKILL_DB["Frenzied"] clause 2): "during its
    -- activation, if this unit is not engaged, it must charge an enemy if
    -- able." A charge costs the whole activation budget (AP_COST_CHARGE ==
    -- AP_PER_ACTIVATION), so the obligation can only be honored as the unit's
    -- FIRST action — any other AP spend would leave it unable to charge.
    -- We therefore snapshot the obligation here, at activation start (when AP
    -- is full), and enforce it by blocking every non-charge AP action until
    -- the charge happens (see Actions.frenzied_charge_required + the guards in
    -- Phases). Snapshotting (not re-evaluating each action) is deliberate: a
    -- unit out of charge reach at activation start is free to act normally.
    State.current_activation.frenzied_must_charge = (
        EffectRegistry
        and EffectRegistry.has_skill(unit_id, "Frenzied")
        and Engagement
        and not Engagement.is_engaged(unit_id)
        and Movement
        and Movement.can_charge_any
        and Movement.can_charge_any(unit_id)
    )
            and true
        or false

    -- Phase 2F-2: enemy_activation_start + action_phase_any windows
    --
    -- 🔴 S33 STAGE C -- TWO SEQUENTIAL WINDOWS, NOT TWO PARALLEL ONES, and the
    -- nesting is the whole point. There is ONE pending-decision slot; firing
    -- both with continuations side by side would raise the second on top of the
    -- first and the responder would see only one of them, having been charged
    -- for neither. So window 1's continuation OPENS window 2, and window 2's
    -- continuation runs the tail.
    --
    -- 🔴 AND THEY FIRE **BEFORE** `on_activation_start`, WHICH IS AN S33 FIX
    -- FOUND BY DRIVING THE LIVE GAME AND BY NOTHING ELSE.
    --
    -- `on_activation_start` handlers may raise their OWN prompt -- Relentless
    -- Surge enqueues one (effects/legacies.lua), Everkeep Reliquary raises a
    -- swap. With the windows below that fire, the reaction prompt painted
    -- straight over the legacy prompt; the legacy prompt's chain-back is
    -- `finish()`, which calls `Phases._prompt_action()`, which then painted over
    -- the reaction. BOTH were lost. Measured in a real game, round 2:
    --
    --     enemy_activation_start | pd_before=relentless_surge
    --     action_phase_any       | pd_before=action_choose_action
    --     State._decision_gave_up = action_choose_action / "clobbered"
    --
    -- The responder was holding Curse of Lethargy and never saw the window; the
    -- seat that raised Relentless Surge never got to answer it either. Stage A1
    -- is the only reason this was a lost prompt rather than a frozen activation.
    --
    -- ⚠️ IT IS A NEW COLLISION, NOT A PRE-EXISTING ONE. Before Stage C these two
    -- windows were bare two-argument calls that §52 short-circuited, so they
    -- raised nothing and could not collide with anything. Converting them is what
    -- made the contention reachable -- "unreachable made reachable is new code".
    --
    -- Ordering them FIRST is also the better reading of the rules: the window is
    -- a reaction to the activation being DECLARED, so it resolves before the
    -- activating unit's own start-of-activation triggers. Curse of Lethargy's
    -- -1 AP and Dreadheart's `cannot_attack` then apply to an activation that has
    -- not yet done anything, and `Phases._action_activate`'s existing
    -- "a handler may have raised its own prompt -- do not clobber it" guard is
    -- sufficient again, because by the time the fire runs the slot is free.
    --
    -- (S71: the "chain-back is `finish()` -> `Phases._prompt_action()`" shape
    -- above is now the SYNC arm's only. On the async arm Relentless Surge and
    -- Soul Tethering queue a thunk whose chain-back is the drain's done(), and
    -- the menu comes from the tail once. Everkeep Reliquary never raised here
    -- -- it is an active relic, not an on_activation_start handler.)
    --
    -- ⚠️ `action_phase_any` HAS EXACTLY ONE FIRE POINT, and Endless Rage's
    -- printed text says "any time during the action phase". Ruled in S33: accept
    -- the single point (once per enemy activation start) rather than sprinkling
    -- fire points through the action handlers, and record the divergence in the
    -- deferred-interactions register. A window that fires from six places is six
    -- chances to stomp the decision slot, and the card's own effect -- un-exhaust
    -- an ally -- is not timing-sensitive within an activation.
    --
    -- 🔴 S71 (register D-22, game_rules section 14.4) -- THE FIRE IS ORDERED
    -- AND DRAINED ON THE ASYNC ARM. The owned priority-3 handlers QUEUE their
    -- work (Regeneration, Decaying, Noxious Fumes / Dire, Bestow Regeneration,
    -- Martyr's Vexillum, and Relentless Surge / Soul Tethering, whose prompt
    -- chains back through the thunk's done()); Events.fire_ordered offers the
    -- order of two or more of them, the unowned Hazardous tick queues after
    -- the block, and the drain runs BEFORE the tail -- so the action menu is
    -- raised once, by Phases._action_activate's continuation, after every
    -- trigger has resolved, and the damage goes through the 4-arg
    -- Combat.apply_damage (Protection, the Vexillum absorb and the
    -- damage_about_to_be_dealt window can answer it). The SYNC arm seeds no
    -- table, exactly as Combat.apply_damage does: fire_ordered is then a plain
    -- Events.fire and every handler acts inline, as before.
    local function _fire_activation_start()
        Actions._fire_activation_start(unit_id, async_ok, on_windows_closed)
    end

    if SpellsSwift and SpellsSwift.check_timing_window then
        if async_ok then
            SpellsSwift.check_timing_window("enemy_activation_start", { unit_id = unit_id }, function()
                SpellsSwift.check_timing_window("action_phase_any", { unit_id = unit_id }, function()
                    -- S133: Brutal Outburst may be played BEFORE the
                    -- activation-start triggers (FAQ BRUTAL OUTBURST: "Can you
                    -- play this spell before resolving effects that trigger
                    -- when you activate a unit (such as the Regeneration
                    -- ability)? A: Yes."). S289 fix round: the offer and the
                    -- fire are one step (Actions._activation_start_step), which
                    -- a reload at the offer re-enters.
                    Actions._activation_start_step(unit_id, on_windows_closed)
                end)
            end)
            return
        end
        SpellsSwift.check_timing_window("enemy_activation_start", { unit_id = unit_id })
        SpellsSwift.check_timing_window("action_phase_any", { unit_id = unit_id })
    end

    _fire_activation_start()
end

---The `on_activation_start` fire of an activation (the one fire site; S71: ordered, and drained on the async arm).
---@param unit_id string
---@param async_ok boolean seed a continuations table and drain it (else every handler acts inline)
---@param on_windows_closed fun() runs once the triggers resolved
function Actions._fire_activation_start(unit_id, async_ok, on_windows_closed)
    local payload = { unit_id = unit_id, continuations = async_ok and {} or nil }
    -- Check-games item 4 (planeval14 000 p1: "3 damage when its next activation starts" read at the Relentless Surge
    -- prompt, whose activation had started): the Hazardous slots this fire claims (terrain.lua: the tick is queued
    -- at the fire, unowned, after every owned trigger) are kept with the drain while it runs, so a reader can say the
    -- tick is still to land (Actions._start_drain). Bookkeeping only: nothing reads it to decide play.
    local act = State.current_activation
    local before = {}
    for k in pairs(type(act) == "table" and act.hazardous_applied or {}) do
        before[k] = true
    end
    Events.fire_ordered("on_activation_start", payload)
    if payload.continuations then
        local claimed = {}
        for k in pairs(type(act) == "table" and act.hazardous_applied or {}) do
            if not before[k] then
                claimed[k] = true
            end
        end
        local mark = { act = act, unit_id = unit_id, hazard_keys = claimed }
        Actions._start_drain = mark
        local tail = on_windows_closed
        on_windows_closed = function(...)
            if Actions._start_drain == mark then
                Actions._start_drain = nil
            end
            return tail(...)
        end
        Events.drain_continuations(payload.continuations, on_windows_closed, "on_activation_start")
        return
    end
    on_windows_closed()
end

---S289 fix round (review item 4): the activation-start step of the async arm -- the activation-start swift offer
---(SpellsSwift.offer_activation_start_swifts), then `on_activation_start`, ordered and drained, then `on_done`.
---`State.current_activation.start_triggers_pending` marks the step until the fire: the offer is a Flow class A
---prompt, so a save and reload at it re-enters here (Flow.reenter_from_state) and the triggers (Regeneration,
---Decaying, ...) fire exactly once -- the flag is cleared at the fire, so a reload later in the drain fires nothing
---again. An offer whose cast removed the activating unit fires no trigger of it.
---@param unit_id string the activating unit
---@param on_done fun()
function Actions._activation_start_step(unit_id, on_done)
    local function mark(v)
        local act = State.current_activation
        if act and act.unit_id == unit_id then
            act.start_triggers_pending = v
        end
    end
    local function fire()
        mark(nil)
        Actions._fire_activation_start(unit_id, true, on_done)
    end
    local unit = State.units[unit_id]
    if not (unit and SpellsSwift and SpellsSwift.offer_activation_start_swifts) then
        fire()
        return
    end
    mark(true)
    SpellsSwift.offer_activation_start_swifts(unit.owner, unit_id, function()
        if not State.units[unit_id] then
            mark(nil)
            on_done()
            return
        end
        fire()
    end)
end

---S292 fix round (ring E1): the line every door prints when it refuses an
---attack under Dreadheart's Presence. Same words as Phases.CANNOT_ATTACK_REASON.
Actions.CANNOT_ATTACK_REASON = "Dreadheart's Presence: this unit cannot attack this activation"

---S292 fix round (ring E1): Dreadheart's Presence -- "Choose an enemy that is
---being activated. During this activation that enemy cannot perform attacks."
---True when `unit_id` is the unit of the live activation and that activation
---carries `cannot_attack`. A Last Wail action in the unit's own activation
---carries the flag too (Actions.share_with_outer). Read by the granted-attack
---doors, the granted prompts, the spell slots whose chosen ally performs an
---attack, retaliation and free hits (Combat.resolve_retaliation), the free
---attacks (Actions._resolve_free_attack) and Divine Retribution's offer (owner
---answer C, 2026-12-24).
---S292 second fix round (review C1): while ANOTHER unit's Last Wail action is
---current (Actions.begin_sub_activation: S276, "an action, not an activation",
---so it happens DURING the banned unit's activation), the banned activation is
---the one the sub-activation saved (Actions._saved_activation), and the ban
---follows it. It ends with that activation (the flag is on its record) and is
---never read from a saved record once no sub-activation is current.
---@param unit_id string|nil
---@return boolean
function Actions.attack_banned(unit_id)
    if unit_id == nil then
        return false
    end
    local act = State.current_activation
    if type(act) ~= "table" then
        return false
    end
    if act.cannot_attack and act.unit_id == unit_id then
        return true
    end
    local outer = act.is_sub_activation and Actions._saved_activation or nil
    if type(outer) == "table" and outer.cannot_attack and outer.unit_id == unit_id then
        return true
    end
    return false
end

---Is `unit_id` currently compelled by Frenzied to charge before doing
---anything else this activation? The single source of truth for the
---compulsion: used both to block other AP actions (proactively, in the Phases
---action handlers) and to refuse ending the activation (backstop, below).
---
---Driven by the `frenzied_must_charge` snapshot taken at begin_activation, so
---that simply moving around in charge range cannot wriggle out of it. The
---dynamic terms (charged / AP affordable / a charge still completable) are a
---soft-lock guard: if the obligation can no longer be discharged — already
---charged, AP gone, or no completable target remains — the unit stops being
---compelled and may act/end freely. A charge costs Config.AP_COST_CHARGE; the
---cost is flat (no free-move discount), so `ap >= AP_COST_CHARGE` matches the
---real charge flow exactly. S309: engagement is re-read too (the card's "if
---this unit is not engaged"), so a unit engaged mid-activation is free.
---@param unit_id string
---@return boolean
function Actions.frenzied_charge_required(unit_id)
    local act = State.current_activation
    if not act or act.unit_id ~= unit_id then
        return false
    end
    if not act.frenzied_must_charge or act.charged_this_activation then
        return false
    end
    -- S292 (ring C4): Frenzied's "must charge an enemy IF ABLE" -- under
    -- Dreadheart's Presence ("cannot perform attacks") no charge can be made
    -- (Phases.action_gate_refusal refuses it), so nothing compels one; without
    -- this the unit could neither charge nor end its activation.
    if act.cannot_attack then
        return false
    end
    -- S309 (triage5 g016p1): the card's "if this unit is not engaged" is re-read before every action, not only at
    -- activation start: a unit that became engaged during its activation (a channel, a shift, a pull, Trample
    -- Through) owes no charge and may act or end freely.
    if Engagement and Engagement.is_engaged and Engagement.is_engaged(unit_id) then
        return false
    end
    local charge_cost = Config.AP_COST_CHARGE or 2
    if (act.ap or 0) < charge_cost then
        return false
    end
    if not (Movement and Movement.can_charge_any and Movement.can_charge_any(unit_id)) then
        return false
    end
    return true
end

---End the current activation. Unspent AP is lost.
---@return table {valid=bool, reason=string|nil}
function Actions.end_activation()
    if not State.current_activation then
        return { valid = false, reason = "no active activation" }
    end

    -- Frenzied charge compulsion (SKILL_DB["Frenzied"] clause 2) backstop:
    -- refuse to end while the unit is still compelled to charge. The same
    -- predicate proactively blocks other AP actions (see the Phases handlers),
    -- so in normal play the unit reaches here either having charged or having
    -- never spent AP — but this backstop catches a direct "End" click. The
    -- existing reject-and-reprompt path (phases.lua ~402) consumes `reason`
    -- verbatim, so no new UI panel is needed.
    if Actions.frenzied_charge_required(State.current_activation.unit_id) then
        return { valid = false, reason = "Frenzied: must charge an enemy" }
    end

    -- Clear undo on activation end
    State.clear_undo()

    local unit_id = State.current_activation.unit_id
    State.current_activation = nil
    -- S179 fix round (P-A): a dragged unit model no resolver claimed does
    -- not outlive the activation that cast it.
    if Spells and Spells.settle_open_unit_handoff then
        Spells.settle_open_unit_handoff()
    end

    -- Record who activated last (for alternating)
    local unit = State.units[unit_id]
    if unit then
        State.activation_order.last_player = unit.owner
    end

    -- Clear the activation visual; do NOT physically tip the standee onto
    -- its side. unit.exhausted still gates re-activation engine-side, and
    -- the HUD compat indicator marks "this unit has activated" without
    -- physically reorienting the model.
    if unit then
        local obj = getObjectFromGUID(unit.guid)
        if obj then
            pcall(function()
                HudCompat.set_activated(obj, false)
            end)
        end
    end

    Events.fire("on_activation_end", { unit_id = unit_id })

    if UI_Engine and UI_Engine.update then
        UI_Engine.update()
    end

    -- Check if action phase should end
    Actions._check_action_phase_end()

    return { valid = true }
end

-- =========================================================
-- Undo
-- =========================================================

---Undo the last move within the current activation.
---
---S50 CA-10 (ruling R-S50-1): only a MOVE is undoable, and only while nothing
---else has happened since. `Phases._prompt_action` already drops a dirty
---snapshot before it offers "Undo Last"; this is the second choke point, for a
---scripted answer or a stale button. A snapshot that has left the move's
---footprint is refused, NOTHING is restored, no standee moves, `on_undo` does
---not fire, and the dead snapshot is dropped. The refusal's `reason` is a
---player-readable line (`_action_execute` prints it to every seat); the
---offending serialized path rides separately in `path`, for bots and debugging.
---S191: `regrant = true` when the undone move was a granted move (the grant is
---open again in the restored activation; the caller re-raises its prompt).
---@return table {valid=bool, reason=string|nil, path=string|nil, regrant=boolean|nil}
function Actions.undo_last_action()
    if not State.undo_available then
        return { valid = false, reason = "no action to undo" }
    end

    local clean, why = State.undo_is_clean()
    if not clean then
        State.clear_undo()
        return {
            valid = false,
            reason = "Only a move can be undone, and something else has happened since.",
            path = why,
        }
    end

    -- S191: a granted move's take-back re-opens its grant (read before the pop
    -- clears it). The caller re-raises the grant's prompt.
    local regrant = State.undo_grant ~= nil
    local ok = State.pop_undo()
    if not ok then
        return { valid = false, reason = "no action to undo" }
    end

    -- Sync TTS standees to the restored positions so a undone move physically
    -- snaps the model back. Cheap to iterate even when the undo only changed
    -- one unit; idempotent for everything else.
    for _, unit in pairs(State.units) do
        if unit.guid and unit.position then
            local obj = getObjectFromGUID(unit.guid)
            if obj then
                pcall(function()
                    obj.setPositionSmooth(unit.position)
                end)
            end
        end
    end

    -- Rebuild engagement from restored positions
    if Engagement and Engagement.update then
        Engagement.update()
    end

    if Bridge and Bridge._render_overlays then
        Bridge._render_overlays()
    end

    Events.fire("on_undo", {})

    return { valid = true, regrant = regrant or nil }
end

-- =========================================================
-- AP management
-- =========================================================

---Get current AP (0 if no activation).
---@return number
function Actions.get_current_ap()
    if State.current_activation then
        return State.current_activation.ap
    end
    return 0
end

---Check if enough AP is available.
---@param amount number
---@return boolean
function Actions.has_ap(amount)
    return State.current_activation ~= nil and State.current_activation.ap >= amount
end

---Spend AP from the current activation.
---@param amount number
---@return boolean success
---@return string|nil reason
function Actions.spend_ap(amount)
    if not State.current_activation then
        return false, "no active activation"
    end
    if State.current_activation.ap < amount then
        return false, "insufficient AP"
    end
    State.current_activation.ap = State.current_activation.ap - amount
    if UI_Engine and UI_Engine.update then
        UI_Engine.update()
    end
    return true
end

-- =========================================================
-- Attack orchestration
-- =========================================================

---S289: an attack's Devastate / Rend (Templates.attack_riders), or 0 when Templates is not loaded (a spec that loads
---part of the engine).
---@return number extra
local function _attack_riders(attacker_id, target_id, attack_type, result)
    if Templates and Templates.attack_riders then
        return Templates.attack_riders(attacker_id, target_id, attack_type, result)
    end
    return 0
end

---S292 second fix round (review A2): the figure a Rush of Salvation absorber's line names. When Distract converted
---the hit before Knockback's push (`attack._distract_pre.converted_by`, Templates.distract_before_push), the
---converting carrier's damage-step continuation turns the absorbed damage into the critical graze, so the line names
---that figure (Templates.distract_damage), not the scored one. Otherwise `damage`.
---@param attack table|nil the attack's resolve_attack result
---@param damage number the figure the absorber is dealt
---@return number
function Actions.absorb_figure(attack, damage)
    local pre = type(attack) == "table" and attack._distract_pre or nil
    if type(pre) == "table" and pre.converted_by and (tonumber(damage) or 0) > 0 then
        if Templates and Templates.distract_damage then
            return Templates.distract_damage(attack)
        end
    end
    return damage
end

---Fire `on_attack_hit_pre_damage` for an attack event and drain any
---continuations subscribers attach to it before applying damage. Used by
---all attack paths (main, granted, fang) so a Knockback push can resolve
---before Combat.apply_damage runs. Continuations are `function(done)` and
---must call done() exactly once when their async work finishes — mirrors
---the post-damage continuations pattern in `_post_damage`.
---@param event table Mutable event payload with .continuations array
---@param after_drain function Called once all continuations have finished
local function _fire_pre_damage(event, after_drain)
    Events.fire("on_attack_hit_pre_damage", event)
    local conts = event.continuations or {}
    local function drain(i)
        if i > #conts then
            after_drain()
            return
        end
        local ok, err = pcall(conts[i], function()
            drain(i + 1)
        end)
        if not ok then
            if printToAll then
                printToAll(
                    "[on_attack_hit_pre_damage continuation #" .. i .. " failed] " .. tostring(err),
                    { r = 1, g = 0.4, b = 0.4 }
                )
            end
            drain(i + 1)
        end
    end
    drain(1)
end
-- S113: exported for the skill attacks (effects/skills.lua
-- _apply_skill_attack_damage), which fired on_attack_resolved but never this
-- window -- so Knockback ("whenever this unit scores a hit") never pushed on a
-- Wild Strike / Smite / Onslaught / Sweep / Overwhelm / Bombardment hit.
Actions.fire_pre_damage = _fire_pre_damage

-- =========================================================
-- S71 / register D-22: the shared on_attack_resolved drain
-- =========================================================
-- perform_attack, the free attack and Fang were converted in S66 and keep
-- their own inline drains. These three helpers are for the eight emitters that
-- were still firing on_attack_resolved bare (the granted-AP attack below and
-- the seven skill-attack resolvers in effects/skills.lua): each of them seeds
-- `retaliators` / `continuations`, calls Actions.note_hit, fires through
-- Events.fire_ordered with Actions.attack_resolved_opts, and runs its old tail
-- as drain_attack_resolved's `on_done`.

---Count a hit for the per-activation trackers that perform_attack has always
---kept: `melee_hits[target]` (Rend's "second melee hit") on a melee hit, and
---`hits_scored_against[target]` (Liastrum Discharge) on any hit. A graze, a
---crit graze, or no live activation (or a missing table) counts nothing.
---Call it AFTER the hit's damage: Rend (Templates.attack_riders, at the damage
---site since S289) reads the hits BEFORE this one, so the hit it pays on is the
---second.
---
---Rend reads "THIS unit scores a second melee hit", so the melee count is PER
---ATTACKER: the activated unit's hits keep the historical `melee_hits[target]`
---shape (every reader and fixture before S71 assumed the attacker was the
---activated unit, because only perform_attack counted and it refuses any
---other unit); a hit by anyone else -- an ally attacking through a granted AP
---action, Spirit Master's proxy -- goes to `melee_hits_by[attacker][target]`,
---so a granted ally's first hit never reads as the activated unit's second and
---vice versa. `hits_scored_against` stays shared on purpose: Liastrum
---Discharge asks whether a hit was scored against the target this activation,
---by anyone.
---@param attacker_id string
---@param target_id string
---@param attack_type string "melee"|"ranged"
---@param result table the resolve_attack result (its result_type is read)
function Actions.note_hit(attacker_id, target_id, attack_type, result)
    local ca = State.current_activation
    if not ca or result == nil or type(result) ~= "table" then
        return
    end
    local rt = result.result_type
    if rt ~= "hit" and rt ~= "crit_hit" then
        return
    end
    if attack_type == "melee" and ca.melee_hits then
        if attacker_id == ca.unit_id then
            ca.melee_hits[target_id] = (ca.melee_hits[target_id] or 0) + 1
        else
            ca.melee_hits_by = ca.melee_hits_by or {}
            local mine = ca.melee_hits_by[attacker_id] or {}
            ca.melee_hits_by[attacker_id] = mine
            mine[target_id] = (mine[target_id] or 0) + 1
        end
    end
    if ca.hits_scored_against then
        ca.hits_scored_against[target_id] = (ca.hits_scored_against[target_id] or 0) + 1
    end
end

---S272 (b3a_s10: a Distract prompt on the first of three Onslaught attacks read "0 more attacks after this one"):
---where a multi-attack skill (Onslaught, Sweep: effects/skills.lua _skill_attack_series) is in its series. The
---targets are chosen up front, so attack `index` of `total` and the targets are facts. Written on the activation
---record that is live when the attack starts (`State.current_activation`, saved with it by State.serialize) as
---`skill_series = { unit_id, skill, index, total, targets }`; a reader matches `unit_id` to the attacker. Read by
---nothing in the engine or the bot: it changes no play. Returns the record written to (nil when there is none),
---for Actions.skill_series_clear.
---@param unit_id string the attacker
---@param skill string the skill's name ("Onslaught", "Sweep")
---@param index integer this attack's place in the series (1-based)
---@param targets table the series' targets, in order
---@param most integer the skill's most attacks
---@return table|nil rec
function Actions.skill_series_mark(unit_id, skill, index, targets, most)
    local rec = State.current_activation
    if type(rec) ~= "table" then
        return nil
    end
    local list = {}
    for i = 1, math.min(tonumber(most) or 0, type(targets) == "table" and #targets or 0) do
        list[i] = targets[i]
    end
    rec.skill_series = { unit_id = unit_id, skill = skill, index = index, total = #list, targets = list }
    return rec
end

---S272: the series' terminal: drop the mark from the record it was written to (when it is still this unit's).
---@param rec table|nil Actions.skill_series_mark's record
---@param unit_id string
function Actions.skill_series_clear(rec, unit_id)
    if type(rec) == "table" and type(rec.skill_series) == "table" and rec.skill_series.unit_id == unit_id then
        rec.skill_series = nil
    end
end

---How many melee hits `attacker_id` has scored against `target_id` this
---activation (the reader half of Actions.note_hit's per-attacker split).
---@param attacker_id string
---@param target_id string
---@return integer
function Actions.melee_hits_by(attacker_id, target_id)
    local ca = State.current_activation
    if not ca then
        return 0
    end
    if attacker_id == ca.unit_id then
        return ca.melee_hits and ca.melee_hits[target_id] or 0
    end
    local mine = ca.melee_hits_by and ca.melee_hits_by[attacker_id]
    return mine and mine[target_id] or 0
end

---The `opts` for an ordered on_attack_resolved fire: a captured
---retaliator becomes a thunk that swings at the attacker -- unless the attacker
---is already gone (its own Recoil ordered first can kill it before a merged
---retaliation's turn), in which case it just advances. The
---perform_attack / Fang thunk.
---@param attacker_id string
---@return table
function Actions.attack_resolved_opts(attacker_id)
    return {
        -- S75 F2: on_attack_outcome rides the same ordered fire.
        also = Combat.OUTCOME_ALSO,
        retaliate = function(rid)
            return function(done)
                if not State.units[attacker_id] then
                    done()
                    return
                end
                Combat.resolve_retaliation(rid, attacker_id, function()
                    done()
                end, "retaliation")
            end
        end,
    }
end

---Drain an on_attack_resolved payload the Fang way, then run `on_done`
---EXACTLY ONCE: the retaliators first (sequentially; the rest are skipped once
---the attacker is gone), then the continuations (pcall'd, advance on failure,
---beaconed). Both lists are LIVE -- `#list` is re-read on every step, because
---the section 14.4 order step splices the chosen order into `continuations`
---while the drain is running.
---
---The one-shot latch is load-bearing (Fang's `_finish`): a continuation that
---chains forward inline runs `on_done` from INSIDE its pcall, so a throw
---anywhere downstream of the caller's tail is swallowed and the drain
---re-advances -- without the latch, the caller's callback would run twice.
---@param attack_event table the payload that was fired
---@param attacker_id string
---@param on_done fun()
function Actions.drain_attack_resolved(attack_event, attacker_id, on_done)
    local finished = false
    local function finish()
        if finished then
            return
        end
        finished = true
        on_done()
    end

    local rets = attack_event.retaliators or {}
    local conts = attack_event.continuations or {}

    local function drain_continuations(index)
        if index > #conts then
            finish()
            return
        end
        local ok, err = pcall(conts[index], function()
            drain_continuations(index + 1)
        end)
        if not ok then
            if printToAll then
                printToAll(
                    "[on_attack_resolved continuation #" .. index .. " failed] " .. tostring(err),
                    { r = 1, g = 0.4, b = 0.4 }
                )
            end
            drain_continuations(index + 1)
        end
    end

    local function drain_retaliators(index)
        if index > #rets or not State.units[attacker_id] then
            drain_continuations(1)
            return
        end
        Combat.resolve_retaliation(rets[index], attacker_id, function()
            drain_retaliators(index + 1)
        end, "retaliation")
    end

    drain_retaliators(1)
end

---Is a SWIFT resolving? -- the gate the three `action_resolved` emitters
---(perform_attack here; _action_move's tail and _action_skill's callback in
---phases.lua) use so a mirrored action cannot re-open the window it answers.
---S73 (A1's trap): a `spell_replay` frame (Spells.replay_effect -- Mystic
---Reverberation repeating a spell) of a swift CARD counts too, read off the
---frame's `source_id` (the card name) in CARD_DB -- Brutal Outburst is a swift
---card whose resolver sits in the channel table, so the card type, not the
---resolver table, is the truth. A replay of a channel does not count, exactly
---as a channel cast's `spell` frame never did.
---⚠️ THE REPLAY ARM IS LATENT / DEFENSIVE (S73 F1's D7, revB-cover D7): no
---spell resolver reaches any of the three emitters -- each needs the ACTIVE
---unit's own paid 1-AP action, and a mirrored action goes through the granted
---doors, which never raise the window (fenced: spec/s73_f1_fixes_spec.lua D7).
---It is read (spec/s73_f2_fixes_spec.lua E-G13 pins the real frame's
---`source_id`), but no reachable outcome depends on it today.
---@return boolean
function Actions.is_resolving_swift()
    if not ResolutionStack then
        return false
    end
    if ResolutionStack.is_resolving("swift") then
        return true
    end
    for _, entry in ipairs(ResolutionStack._stack or {}) do
        if entry.type == "spell_replay" then
            local card = CARD_DB and entry.source_id and CARD_DB[entry.source_id]
            if card and card.card_type == "swift" then
                return true
            end
        end
    end
    return false
end

---S133: offer the Everkeep Reliquary claim to each unit of `unit_ids` that
---bears it, in order, inside an attack. CARD_DB "Everkeep Reliquary": "At any
---time during the action phase, this unit may claim and equip a relic from the
---relic display. If it does, return the Everkeep Reliquary to the bottom of
---the relic deck." July 2026 FAQ, EVERKEEP RELIQUARY: "Q: Can I use this
---relic's ability to claim another relic while resolving an attack? A: Yes."
---The existing `everkeep_reliquary` decision (Phases._prompt_relic_swap with
---`{ on_done, step = "attack" }`); nothing is raised when the display is empty
---or no unit bears it. `on_finished` runs EXACTLY once.
---@param unit_ids string[]
---@param on_finished fun()
function Actions.everkeep_attack_offers(unit_ids, on_finished)
    local fired = false
    local function done()
        if fired then
            return
        end
        fired = true
        on_finished()
    end
    if not (Phases and Phases._prompt_relic_swap) then
        done()
        return
    end
    local i = 0
    local function step()
        i = i + 1
        local uid = unit_ids[i]
        if uid == nil then
            done()
            return
        end
        local unit = State.units[uid]
        local bears = false
        for _, att in ipairs((unit and unit.attachments) or {}) do
            if att == "Everkeep Reliquary" then
                bears = true
            end
        end
        if not bears or not State.relic_display or #State.relic_display == 0 then
            step()
            return
        end
        Phases._prompt_relic_swap(uid, "Everkeep Reliquary", { on_done = step, step = "attack" })
    end
    step()
end

-- S392 (check games item 5): Reload -- "This unit can perform only one ranged attack per activation." (SKILL_DB);
-- July / December 2026 FAQ, RELOAD: "Can a unit with this ability perform a ranged attack during another unit's
-- activation? (Such as gaining an attack by playing the Valorous Command spell). A: Yes." The limit is the Reload
-- unit's OWN ranged attacks in the activation in progress. The active unit's count stays `ranged_attacks` (as
-- before; the bot reads it); any other unit's is `ranged_by[unit_id]`. Counted at the doors a unit performs a ranged
-- attack through: the basic attack (perform_attack), a granted attack and a granted-AP attack. The free attacks
-- (Overwatch, the Fang's, a reactive charge's, Tempest Scepter's path attacks: December 2026 FAQ TEMPEST SCEPTER +
-- RELOAD) are neither counted nor gated, as before.

---The ranged attacks `unit_id` has performed in the activation in progress (0 outside one).
---@param unit_id string
---@return number
function Actions.ranged_attacks_of(unit_id)
    local act = State.current_activation
    if type(act) ~= "table" then
        return 0
    end
    if act.unit_id == unit_id then
        return act.ranged_attacks or 0
    end
    return (type(act.ranged_by) == "table" and act.ranged_by[unit_id]) or 0
end

---Count one ranged attack of `unit_id` in the activation in progress (`n`: -1 takes one back; default 1).
---@param unit_id string
---@param n number|nil
function Actions.note_ranged_attack(unit_id, n)
    local act = State.current_activation
    if type(act) ~= "table" then
        return
    end
    n = n or 1
    if act.unit_id == unit_id then
        act.ranged_attacks = math.max(0, (act.ranged_attacks or 0) + n)
        return
    end
    act.ranged_by = act.ranged_by or {}
    act.ranged_by[unit_id] = math.max(0, (act.ranged_by[unit_id] or 0) + n)
end

---Has Reload unit `unit_id` performed its one ranged attack of this activation? false for a unit without Reload.
---@param unit_id string
---@return boolean
function Actions.reload_spent(unit_id)
    if not (EffectRegistry and EffectRegistry.has_skill and EffectRegistry.has_skill(unit_id, "Reload")) then
        return false
    end
    return Actions.ranged_attacks_of(unit_id) >= 1
end

Actions.RELOAD_REASON = "Reload: only one ranged attack per activation"

---Perform a full attack action (async due to dice rolling).
---@param attacker_id string Must be the currently activated unit
---@param target_id string
---@param attack_type string "melee"|"ranged"
---@param callback function Called with (result_table) on completion
---@param opts table|nil { free = boolean } — when free, skip the AP spend
---  (Single Minded free attack). On a valid attack the SM free is consumed
---  and the activation commits to attack-kind.
function Actions.perform_attack(attacker_id, target_id, attack_type, callback, opts)
    -- 🔴 S33 STAGE B -- COMPUTED BEFORE THE NORMALISATION ON THE NEXT LINE, and
    -- the order is the whole of the dual arm. `callback = callback or
    -- function() end` makes every caller look async one statement later, so a
    -- flag read after it would hand a continuation to all four timing windows
    -- below even for a caller with no tail to suspend -- exactly the split the
    -- bare/CPS distinction exists to keep. Same discipline as
    -- `Combat.apply_damage`'s `async_ok = on_complete ~= nil`.
    local async_ok = callback ~= nil
    callback = callback or function() end
    opts = opts or {}
    local free = opts.free == true

    -- Must be the activated unit
    if not State.current_activation or State.current_activation.unit_id ~= attacker_id then
        callback({ valid = false, reason = "unit is not activated" })
        return
    end

    -- S57 / CA-39: what THIS attack costs the unit, read for the
    -- `action_resolved` window's `ap_cost` (it used to be hard-coded 1). A
    -- free attack (Single Minded, Cleave) spends nothing; the attack half of
    -- a charge is part of one 2-AP action (phases.lua _action_charge_execute
    -- spends AP_COST_CHARGE up front and grants 1 back so the spend below
    -- succeeds). Snapshotted HERE, before the async gaps: `is_charging` is
    -- cleared by the charge's own callbacks, which run after the window.
    local action_ap_cost = Config.AP_COST_ATTACK
    if free then
        action_ap_cost = 0
    elseif State.current_activation.is_charging then
        action_ap_cost = Config.AP_COST_CHARGE
    end

    -- Phase 2F-2: Dreadheart's Presence blocks attacks
    if State.current_activation.cannot_attack then
        callback({ valid = false, reason = "cannot attack this activation" })
        return
    end

    -- S50 W9 (1): an unknown attack_type is refused BEFORE the undo snapshot
    -- and the AP spend. It used to be refused after both, and only the
    -- invalid-TARGET branch below refunds -- so 'bogus' cost the attack's AP.
    -- Scalar-safe label: a bot composes it (same rule as the V16 door).
    if attack_type ~= "melee" and attack_type ~= "ranged" then
        callback({ valid = false, reason = "unknown attack type: " .. Actions._scalar_label(attack_type) })
        return
    end

    -- S50 CA-10 (ruling R-S50-1): an attack no longer pushes an undo snapshot
    -- -- only a move is undoable (`State.push_undo` has one call site,
    -- `Phases._action_move`). The roll clears whatever a prior move left, and
    -- every early refusal below leaves that move's snapshot exactly as it was.

    -- Spend AP (skipped for a Single Minded free attack — it costs 0 AP)
    if not free then
        local ok, reason = Actions.spend_ap(Config.AP_COST_ATTACK)
        if not ok then
            callback({ valid = false, reason = reason })
            return
        end
    end

    -- Validate attack (attack_type is melee|ranged -- refused above otherwise)
    local validation
    if attack_type == "melee" then
        validation = Combat.validate_melee_attack(attacker_id, target_id)
    else
        validation = Combat.validate_ranged_attack(attacker_id, target_id)
    end

    if not validation.valid then
        -- Refund AP since attack was invalid (no spend happened on a free attack)
        if not free then
            State.current_activation.ap = State.current_activation.ap + Config.AP_COST_ATTACK
        end
        callback({ valid = false, reason = validation.reason })
        return
    end

    -- Reload: max 1 ranged attack per activation (S392: the attacker's own count, its granted shots included)
    if attack_type == "ranged" and EffectRegistry and EffectRegistry.has_skill(attacker_id, "Reload") then
        if Actions.reload_spent(attacker_id) then
            if not free then
                State.current_activation.ap = State.current_activation.ap + Config.AP_COST_ATTACK
            end
            callback({ valid = false, reason = Actions.RELOAD_REASON })
            return
        end
    end

    -- A valid free attack consumes its grant. Two free sources exist, kept
    -- distinct so a Cleave free attack never corrupts SM state (and vice versa):
    --   * Cleave (opts.cleave): consume the one-shot free_melee_attack flag.
    --   * Single Minded: consume the SM free + commit the activation to
    --     attack-kind (the unit may no longer plain-move).
    -- Done only after validation + the Reload gate pass, so an invalid attempt
    -- leaves the grant intact (Cleave) / the unit uncommitted (SM).
    if free and State.current_activation then
        if opts.cleave then
            State.current_activation.free_melee_attack = false
            -- S201: the grant's label (Rushdown) is spent with it, so a Cleave
            -- this attack earns is offered as Cleave.
            State.current_activation.free_melee_source = nil
        elseif State.current_activation.single_minded then
            State.current_activation.sm_free_used = true
            State.current_activation.sm_choice = "attack"
        end
    elseif
        State.current_activation
        and State.current_activation.sm_choice == nil
        and Phases
        and Phases.single_minded_restricts
        and Phases.single_minded_restricts(State.current_activation)
    then
        -- S295 (g102p1): a PAID attack commits a Single Minded activation to attack-kind too ("either move or
        -- attack actions"). The free attack above always commits; a unit that gained Single Minded mid-activation
        -- has no free attack today, so without this its first attack never latched and a move stayed open.
        State.current_activation.sm_choice = "attack"
    end

    -- Track ranged attacks for Reload
    if attack_type == "ranged" then
        State.current_activation.ranged_attacks = (State.current_activation.ranged_attacks or 0) + 1
    end

    -- Fire attack declared event
    Events.fire("on_attack_declared", {
        attacker_id = attacker_id,
        target_id = target_id,
        attack_type = attack_type,
    })

    -- Phase 2F-2: attack_declared swift window (Shifting Winds, Rush of Salvation)
    --
    -- 🔴 S33 STAGE B -- CONVERTED. This was a BARE two-argument call, so
    -- check_timing_window's §52 guard short-circuited it in every real game and
    -- the window had never once prompted at a table. Both its cards -- Shifting
    -- Winds and Rush of Salvation -- were dead from a seat for that reason
    -- alone, not because of anything in their own resolvers.
    --
    -- ⚠️ THE ANSWER ARRIVES BY MUTATING THE CONTEXT, so the READ moves into the
    -- continuation. `new_target_id` is written by the resolver during the
    -- responder's answer, which now lands in a later frame -- and it drives a
    -- reassignment of the `target_id` UPVALUE that every closure built below
    -- reads (the retaliation scan, the roll callback, the damage tail, the
    -- defeat check). Those closures are all constructed INSIDE
    -- `_attack_after_declared`, i.e. strictly after the reassignment, which is
    -- what makes the redirect total rather than partial.
    --
    -- S55 / R-S55-1: ONLY Shifting Winds travels through `new_target_id` now.
    -- Rush of Salvation answers with `damage_absorber_id` + `absorb_for_id`
    -- instead, read into the `damage_absorber_id` upvalue below: the attack
    -- stays against the declared defender (DEF, reactions, chat, Knockback,
    -- hit tracking) and only the DAMAGE is reassigned, at the damage site.
    -- `absorber_defeated` is set there (the absorber's defeat is processed
    -- before the overflow lands); `defeated_nearby` records whether any unit
    -- this attack killed was within 1" of the attacker when it fell (Cleave).
    local damage_absorber_id
    local absorber_defeated = false
    local defeated_nearby = false
    -- S126: the attack damage's source_context (ATTACK_CTX below), where a
    -- Protection absorber's defeat nearby the attacker is recorded (FAQ p35).
    local attack_source_ctx = nil
    -- S126: the DECLARED target when Shifting Winds redirected the attack, for
    -- Tempest Scepter's line (FAQ p33, SHIFTING WINDS + TEMPEST SCEPTER).
    local redirected_from = nil
    local function _attack_after_declared()
        -- 🔴 S33 REVIEW FIX -- THE ATTACKER, TOO. This body now runs a frame
        -- later, on the far side of a player decision, and the sibling TARGET
        -- check further down ("target no longer exists") was already written for
        -- exactly this hazard while the attacker was left bare: the roll call
        -- dereferences `attacker.owner`, and the label guard above it
        -- (`attacker and attacker.card_name or "attacker"`) protects the STRING
        -- and nothing else. A reaction that defeats the attacker -- a
        -- counter-window kill, any on_spell_resolved handler -- therefore threw inside
        -- `State.resolve_decision`'s pcall, which re-advances nothing: no
        -- callback, no prompt, frozen turn.
        --
        -- Cancels rather than refuses: AP has been spent and an attack_declared
        -- swift may already be burned, so `Phases._action_attack` must take its
        -- cancel path, and the undo snapshot must not survive to rewind either.
        if not State.units[attacker_id] then
            State.clear_undo()
            callback({ valid = true, cancelled = true, reason = "attacker no longer exists" })
            return
        end

        -- Handle retaliation for ranged attacks while engaged. Refresh engaged
        -- pairs first: nothing else keeps _engaged_pairs in sync on the deploy
        -- → action handoff, so the first ranged attack of the round would see
        -- an empty set and silently skip retaliation.
        local retaliators = {}
        if attack_type == "ranged" then
            if Engagement and Engagement.update then
                Engagement.update()
            end
            local ret_check = Engagement.check_retaliation(attacker_id, "ranged_attack")
            retaliators = ret_check.retaliators
        end

        -- Resolve retaliations sequentially, then continue with attack
        local function resolve_retaliations(index, after_fn)
            if index > #retaliators then
                after_fn()
                return
            end
            -- Pre-attack retaliators are engaged enemies provoked by a ranged
            -- attack while engaged (game_rules §6.4) — engagement mechanic, not
            -- a skill. Tag as free_hit so the prompt + chat distinguish from
            -- skill-driven Counterattack / Riposte (which fire post-hit below).
            Combat.resolve_retaliation(retaliators[index], attacker_id, function()
                -- Check if attacker survived (unit removed from State.units on defeat)
                if not State.units[attacker_id] then
                    callback({ valid = true, cancelled = true, reason = "attacker defeated by retaliation" })
                    return
                end
                resolve_retaliations(index + 1, after_fn)
            end, "free_hit")
        end

        resolve_retaliations(1, function()
            -- Check if target still exists (might have been killed by other effects)
            if not State.units[target_id] then
                -- Item 3 (code review follow-up): this cancel leaves
                -- State.current_activation LIVE (only the target died, not the
                -- attacker), so Phases._action_attack re-prompts directly
                -- instead of routing through Phases._action_after_activation —
                -- the funnel that normally clears undo never runs here. By this
                -- point AP has been spent, an attack_declared swift card may
                -- have been burned, and ranged-while-engaged retaliation damage
                -- has already been applied, so the snapshot must not survive.
                State.clear_undo()
                callback({ valid = true, cancelled = true, reason = "target no longer exists" })
                return
            end

            -- Combat.roll_die is theatrical: it raises a `die_roll` pending
            -- decision and the UI waits for the physical d20 to settle before
            -- resolving with the captured value. Combat._die_override still
            -- short-circuits the prompt for deterministic tests.
            local attacker = State.units[attacker_id]
            local attacker_card = attacker and attacker.card_name or "attacker"
            local target_unit = State.units[target_id]
            local target_card = (target_unit and target_unit.card_name) or target_id

            local is_charge = State.current_activation and State.current_activation.is_charging
            local roll_reason = is_charge and "charge" or "attack"
            -- S76: Penance -- the offer runs immediately before the d20
            -- (PN-1), after the declaration, the attack_declared window and
            -- the free hits above, so it names the final defender. S76 F2
            -- (PN-7'): the die_roll's settle fields ride the offer, so a
            -- reload at the offer refunds exactly as a reload at the die.
            Combat.offer_penance(attacker_id, target_id, attack_type, function()
                Combat.roll_die(attacker.owner, function(die_value)
                    -- Point of no return: dice rolled, undo no longer valid
                    State.clear_undo()

                    -- Phase 2F-2: after_attack_roll window (Brewing Fate, Fortune's Favor)
                    --
                    -- 🔴 S33 STAGE B -- CONVERTED. Bare until now; neither card had ever
                    -- prompted at a table.
                    --
                    -- ⚠️ TWO context mutations are read here, not one, and BOTH reads
                    -- had to move into the continuation: `new_die_value` (Fortune's
                    -- Favor) substitutes the roll outright, and `acc_modifier` (Brewing
                    -- Fate) installs a one-shot on_compute_stat handler that
                    -- `Combat.resolve_attack` then reads. With the answer arriving in a
                    -- later frame, a registration left outside the continuation would
                    -- fire against a roll already resolved, and the `Events.off` in the
                    -- tail would deregister a handler that was never installed.
                    --
                    -- `acc_handler_id` stays declared HERE, in the roll callback's
                    -- scope, rather than inside the continuation: it is written by the
                    -- continuation and read by the deregistration further down, and
                    -- those are the same frame only when nobody reacted.
                    local acc_handler_id
                    local function _attack_after_roll_window()
                        local result = Combat.resolve_attack(attacker_id, target_id, attack_type, die_value)

                        -- S35 Item 3: on_attack_result — the sync result-mutation seam.
                        -- Fired between classification and EVERYTHING that reads the
                        -- result (the chat line below, the hit_scored window keyed off
                        -- result_type, melee-hit tracking, damage application), so a
                        -- subscriber that upgrades the result in place (Thunderous
                        -- Devastation: graze→hit / hit→crit) is seen by all of them —
                        -- the same point the engine itself mutates results for
                        -- Disembody (_after_hit_window's graze recalc below).
                        -- The seam keeps result MUTATION out of Combat.resolve_attack
                        -- -- which is NOT pure (its on_compute_stat reads spend
                        -- one-shot latches such as Rites of Might's bonus_damage).
                        --
                        -- SYNC-ONLY, by contract: no continuations channel. Handlers
                        -- mutate `payload.result` and return; anything async belongs
                        -- on on_attack_resolved. Retaliation rolls do NOT fire this
                        -- — Combat.resolve_retaliation owns its pipeline — matching
                        -- the accepted after_attack_roll scope ruling (R3.4). THREE
                        -- other fire sites, one per attack pipeline that is still
                        -- "an ally's attack" (CS-2 ruling, S35 fix round):
                        -- _resolve_free_attack, execute_granted_ap_action's attack
                        -- arm, and use_fang's free attack.
                        --
                        -- S57 / CA-39 (R-S57-1 §2): R3.4's "mirrored" exclusion is
                        -- SUPERSEDED. Arcane Mirroring's mirrored attack used to be
                        -- a forced copy of the enemy's swing with its own pipeline;
                        -- it is now the ALLY's own granted attack through
                        -- _resolve_free_attack, so CS-2 applies and it fires this
                        -- (a Thunderous Devastation buff on the mirroring ally is
                        -- consumed by its mirrored attack). Recorded in G25 for the
                        -- owner to confirm.
                        Events.fire("on_attack_result", {
                            attacker_id = attacker_id,
                            target_id = target_id,
                            attack_type = attack_type,
                            result = result,
                        })

                        -- Chat log so both players see the outcome without reading state.
                        if printToAll then
                            local color = (State.players[attacker.owner] and State.players[attacker.owner].color)
                                or attacker.owner
                            local tint = { r = 0.85, g = 0.85, b = 0.85 }
                            if result.result_type == "crit_hit" then
                                tint = { r = 0.3, g = 1, b = 0.3 }
                            elseif result.result_type == "hit" then
                                tint = { r = 0.6, g = 1, b = 0.6 }
                            elseif result.result_type == "graze" then
                                tint = { r = 1, g = 0.9, b = 0.5 }
                            elseif result.result_type == "crit_graze" then
                                tint = { r = 1, g = 0.5, b = 0.5 }
                            end
                            printToAll(
                                string.format(
                                    "%s %s vs %s — d20=%s + acc=%s = %s vs def=%s → %s, damage=%s",
                                    color,
                                    tostring(attacker_card),
                                    tostring(target_card),
                                    tostring(result.die_value),
                                    tostring(result.acc),
                                    tostring(result.total),
                                    tostring(result.def),
                                    tostring(result.result_type),
                                    tostring(result.damage)
                                )
                                    .. (
                                        Combat.damage_note
                                            and Combat.damage_note(attacker_id, result.result_type, result.damage)
                                        or ""
                                    ),
                                tint
                            )
                        end

                        -- Deregister temporary ACC handler
                        if acc_handler_id then
                            Events.off(acc_handler_id)
                        end

                        -- Phase 2F-2: hit_scored window (Disembody)
                        --
                        -- 🔴 S33 STAGE B -- CONVERTED. Bare until now; Disembody had never
                        -- prompted at a table.
                        --
                        -- ⚠️ THE `else` PATH MUST STILL REACH THE TAIL, and there are two of
                        -- them: SpellsSwift absent, and a result that is not a hit. A miss,
                        -- a graze and a crit-graze all skip the window and must still land
                        -- their damage -- which is why the tail is a named closure called on
                        -- every path rather than code that happens to follow the `if`.
                        --
                        -- ⚠️ `converted_to_graze` IS READ INSIDE THE CONTINUATION. Disembody
                        -- answers by mutating the context, and the recalculation it drives
                        -- (pow_graze + pow_mod) has to happen before the damage is applied
                        -- -- which is now on the far side of a player decision.
                        local function _attack_after_hit_window()
                            -- Async damage: pass on_complete so any absorb-prompt continuations
                            -- (Vexillum, Protection) resolve BEFORE we check defeat / fire
                            -- on_attack_resolved / set the next pending decision. Without this
                            -- the absorb prompt is overwritten by the next action prompt and
                            -- the player never sees it.
                            local function _post_damage()
                                -- The post-defeat tail (hit tracking, on_attack_resolved + its
                                -- retaliator/continuation drains, the attack callback) waits for
                                -- the defeat to fully resolve: a Death-Throes target opening a
                                -- neighbor's Persist prompt must finish before on_attack_resolved
                                -- (→ Cleave) opens its own prompt, or the single decision slot is
                                -- stomped. When nothing defers, the tail runs inline (unchanged).
                                local function _after_defeat(defeated)
                                    -- Track melee hits per target (Rend) and all hits scored
                                    -- against targets (Liastrum Discharge), before
                                    -- on_attack_resolved. S71: the one shared copy.
                                    Actions.note_hit(attacker_id, target_id, attack_type, result)

                                    -- Event data is a mutable table: post-hit triggers that need
                                    -- to resolve asynchronously (Counterattack, Riposte) append
                                    -- their retaliator unit_id to `retaliators`, and we drain that
                                    -- list below before calling the attack's callback. Since S66
                                    -- the owned triggers that matter for order (Recoil / Pull /
                                    -- the on-defeat legacies; S289: Devastate / Rend are part of
                                    -- the attack's damage, no longer triggers here) QUEUE onto
                                    -- `continuations` too, and since S71 so does Energy Drain (a
                                    -- heal); only Cleave / Hit and Run (a flag, no order stake)
                                    -- still act inline during the fire.
                                    --
                                    -- `continuations` carries async sub-flows (Tempest Scepter's
                                    -- per-path-unit die rolls, etc.). Each entry is a `function(done)`
                                    -- that does its async work and calls `done()` when finished;
                                    -- they drain sequentially after the retaliators, before the
                                    -- attack's callback.
                                    --
                                    -- S55 / R-S55-1: `defeated` is "this attack killed
                                    -- something" -- the defender OR a Rush of Salvation
                                    -- absorber. Its readers: Cleave / Hit and Run
                                    -- (templates.lua `defeat_melee_nearby` / `defeat_any`
                                    -- -- a kill is a kill) and Pull (which wants "the
                                    -- DEFENDER died" and reads `defender_defeated` first).
                                    -- `defender_defeated` / `absorber_defeated` /
                                    -- `damage_absorber_id` let any subscriber tell which;
                                    -- `defeated_nearby` is Cleave's "nearby" clause,
                                    -- measured before the body left the board. `target_id`
                                    -- stays the DEFENDER: that is the unit the attack was
                                    -- resolved against, whatever bled.
                                    local attack_event = {
                                        attacker_id = attacker_id,
                                        target_id = target_id,
                                        attack_type = attack_type,
                                        result = result,
                                        defeated = defeated.any,
                                        defender_defeated = defeated.defender,
                                        absorber_defeated = defeated.absorber,
                                        defeated_nearby = defeated_nearby,
                                        damage_absorber_id = damage_absorber_id,
                                        -- S126: a Protection absorber this attack's
                                        -- damage defeated nearby the attacker (FAQ p35
                                        -- CLEAVE + PROTECTION; read by Cleave only).
                                        protection_defeated_nearby = (
                                            attack_source_ctx and attack_source_ctx.protection_defeated_nearby
                                        )
                                                == true
                                            or nil,
                                        -- S126: the declared target of a redirected
                                        -- attack (Tempest Scepter reads it).
                                        redirected_from = redirected_from,
                                        retaliators = {},
                                        continuations = {},
                                    }
                                    -- S66 (G3, section 14.4): the ORDERED fire. With two or
                                    -- more owned triggers (the attacker's Recoil / Pull, the
                                    -- defender's Counterattack / Riposte,
                                    -- a legacy) the initiative seat chooses which side
                                    -- resolves first and each seat orders its own; the
                                    -- captured retaliators then run in that order as
                                    -- continuations instead of always first. One trigger:
                                    -- the lists below are exactly what the handlers queued.
                                    Combat.stamp_attack_outcome(attack_event)
                                    Events.fire_ordered("on_attack_resolved", attack_event, {
                                        also = Combat.OUTCOME_ALSO,
                                        retaliate = function(rid)
                                            return function(done)
                                                if not State.units[attacker_id] then
                                                    done()
                                                    return
                                                end
                                                Combat.resolve_retaliation(rid, attacker_id, function()
                                                    done()
                                                end, "retaliation")
                                            end
                                        end,
                                    })

                                    -- Phase 2F-2: action_resolved window (Arcane Mirroring)
                                    --
                                    -- 🔴 S33 STAGE B -- CONVERTED. Bare until now, so §52
                                    -- short-circuited it and Arcane Mirroring had never prompted
                                    -- at a table. That is also what made the ownership defect
                                    -- recorded at `_swift_resolvers["arcane_mirroring"]`
                                    -- unreachable in production; converting this caller is
                                    -- exactly the change that makes it reachable, which is why
                                    -- Stage A2 landed first.
                                    --
                                    -- ⚠️ THE `else` PATH MUST STILL REACH THE TAIL. This window
                                    -- is skipped entirely while a swift is already resolving.
                                    -- When it is skipped, nothing suspends, so the tail runs
                                    -- inline exactly as before.
                                    --
                                    -- S57 corrected what the guard is FOR. This block used to say
                                    -- "Arcane Mirroring's own mirrored attack is the reachable
                                    -- case" -- it never was: this function refuses any unit that
                                    -- is not the activated one (above), so a mirrored attack by
                                    -- the opponent's ally cannot enter it; the mirror resolves
                                    -- through the granted-attack doors instead. The guard is
                                    -- defence in depth with NO KNOWN ROUTE: perform_attack's
                                    -- three callers (_action_attack, the charge, the Cleave
                                    -- door) are all seat-driven and no swift resolver reaches
                                    -- them. It is mirrored by the move and skill emitters in
                                    -- phases.lua (_action_move's tail, _action_skill's
                                    -- callback) so the three 1-AP emitters agree.
                                    --
                                    -- `ap_cost` is the REAL spend (`action_ap_cost`, snapshotted
                                    -- at entry): 0 for a free attack, AP_COST_CHARGE for the
                                    -- attack half of a charge, else 1. Arcane Mirroring's filter
                                    -- (`ap_cost == 1`) is what withholds the card on the other
                                    -- two -- "by spending 1 AP" is the card's own trigger.
                                    local function _attack_after_action_resolved()
                                        local post_hit_retaliators = attack_event.retaliators or {}
                                        local function resolve_counter_retaliations(index, after_fn)
                                            if index > #post_hit_retaliators or not State.units[attacker_id] then
                                                after_fn()
                                                return
                                            end
                                            -- Post-hit retaliators come from the on_attack_resolved
                                            -- pipeline, populated by skill effects (Counterattack,
                                            -- Riposte, etc.) — keep the "retaliation" label.
                                            Combat.resolve_retaliation(
                                                post_hit_retaliators[index],
                                                attacker_id,
                                                function()
                                                    resolve_counter_retaliations(index + 1, after_fn)
                                                end,
                                                "retaliation"
                                            )
                                        end

                                        local continuations = attack_event.continuations or {}
                                        local function resolve_continuations(index, after_fn)
                                            if index > #continuations then
                                                after_fn()
                                                return
                                            end
                                            local cok, cerr = pcall(continuations[index], function()
                                                resolve_continuations(index + 1, after_fn)
                                            end)
                                            if not cok then
                                                if printToAll then
                                                    printToAll(
                                                        "[on_attack_resolved continuation #"
                                                            .. index
                                                            .. " failed] "
                                                            .. tostring(cerr),
                                                        { r = 1, g = 0.4, b = 0.4 }
                                                    )
                                                end
                                                resolve_continuations(index + 1, after_fn)
                                            end
                                        end

                                        -- S71 (review C-1): ONE-SHOT, the free attack's / Fang's
                                        -- `_finish`. A continuation that chains forward inline
                                        -- runs this terminal from inside its own pcall, so a throw
                                        -- anywhere downstream of callback() (the action prompt, the
                                        -- hand-off) is swallowed and the drain re-advances into the
                                        -- terminal a second time. Latent until S71 queued Energy
                                        -- Drain into this drain (measured: calls = 2 on a basic
                                        -- attack by an Energy Drain bearer with a throwing tail).
                                        local tail_done = false
                                        resolve_counter_retaliations(1, function()
                                            resolve_continuations(1, function()
                                                if tail_done then
                                                    return
                                                end
                                                tail_done = true
                                                result.valid = true
                                                result.defeated = defeated.any
                                                callback(result)
                                            end)
                                        end)
                                    end

                                    local action_resolved_ran = false
                                    local function _after_action_resolved_window()
                                        if action_resolved_ran then
                                            return
                                        end
                                        action_resolved_ran = true
                                        _attack_after_action_resolved()
                                    end

                                    if
                                        SpellsSwift
                                        and SpellsSwift.check_timing_window
                                        and not Actions.is_resolving_swift()
                                    then
                                        local resolved_ctx = {
                                            actor_id = attacker_id,
                                            action_type = "attack",
                                            attack_type = attack_type,
                                            target_id = target_id,
                                            result = result,
                                            ap_cost = action_ap_cost,
                                        }
                                        if async_ok then
                                            SpellsSwift.check_timing_window("action_resolved", resolved_ctx, function()
                                                -- Nothing to read back: this window's card acts
                                                -- through its own resolver (an ally repeats the
                                                -- action) rather than by mutating the context.
                                                _after_action_resolved_window()
                                            end)
                                            return
                                        end
                                        SpellsSwift.check_timing_window("action_resolved", resolved_ctx)
                                    end

                                    _after_action_resolved_window()
                                end

                                -- S55 / R-S55-1: the defender's defeat, as before. A Rush of
                                -- Salvation absorber that died was already processed inside
                                -- `_apply_attack_damage` (BEFORE the overflow landed --
                                -- see there), and `absorber_defeated` carries that here.
                                -- `defeated_nearby` is read by Cleave's trigger ("defeats
                                -- a NEARBY enemy"): measured before the body is removed.
                                local defeated =
                                    { any = absorber_defeated, defender = false, absorber = absorber_defeated }
                                if Combat.check_defeat(target_id) then
                                    defeated.any = true
                                    defeated.defender = true
                                    if Movement.is_within(attacker_id, target_id, Config.ENGAGEMENT_RANGE) then
                                        defeated_nearby = true
                                    end
                                    Combat.process_defeat(target_id, attacker_id, function()
                                        _after_defeat(defeated)
                                    end)
                                else
                                    _after_defeat(defeated)
                                end
                            end

                            -- S55 / R-S55-1: the damage site. Without an absorber this is
                            -- the unchanged single apply. With one, the RAW figure is split
                            -- as Protection / Vexillum split theirs (R-S55-1a) and BOTH
                            -- portions go through Combat.apply_damage (R-S55-1b): the
                            -- absorber's own prevention (Resistance, Shielded, its
                            -- damage_about_to_be_dealt swifts) meets `absorb`, the
                            -- defender's meets `overflow` only. Neither portion can be
                            -- absorbed AGAIN -- game_rules §514/§526: "absorbed damage
                            -- cannot be absorbed again; all damage from one instance
                            -- goes to one absorber" -- which is what the `absorbed`
                            -- marker in source_context tells the Protection / Vexillum
                            -- handlers. 4-arg on both so each side's prompts drain
                            -- before the tail.
                            --
                            -- THE ABSORBER'S DEFEAT IS PROCESSED BEFORE THE OVERFLOW LANDS
                            -- (S55 review #5/#3). Were both applies run first, a dead
                            -- absorber would sit at 0 HP on the board while the defender
                            -- bled: its Protection would be offered for the overflow
                            -- (absorb = min(n, 0), a burned use, a second
                            -- on_lethal_damage), and -- worse -- its Death Throes would
                            -- then meet a defender ALREADY at 0 HP from the overflow,
                            -- "kill" it with killer = absorber, and the attack's own kill
                            -- would read defender_defeated = false. Ordered this way the
                            -- AoE meets a live defender and the overflow kill is the
                            -- attacker's. An absorber that is gone by now (R-S55-1c)
                            -- drops back to the single apply on the defender.
                            --
                            -- One-shot: this is `_fire_pre_damage`'s after_drain, reached
                            -- inside that drain's pcall whenever a pre-damage continuation
                            -- resolves inline; a throw further down re-advances the drain
                            -- and would re-enter here (the S19 double-application shape).
                            local ATTACK_CTX = {
                                source = "attack",
                                source_unit_id = attacker_id,
                                -- S126: + attack_type, for Caldera's Fist's recompute
                                -- of a destroyed item's POW (FAQ p25).
                                source_context = {
                                    attack_result = result.result_type,
                                    attack = result,
                                    attack_type = attack_type,
                                },
                            }
                            attack_source_ctx = ATTACK_CTX.source_context
                            local damage_applied = false
                            local function _apply_attack_damage()
                                if damage_applied then
                                    return
                                end
                                damage_applied = true
                                -- S289 (December 2026 FAQ, ATTACK p12): Devastate / Rend are part of
                                -- this attack's damage (Templates.attack_riders).
                                result.damage = (result.damage or 0)
                                    + _attack_riders(attacker_id, target_id, attack_type, result)
                                local absorber = damage_absorber_id and State.units[damage_absorber_id]
                                -- S198: a Relentless attacker's damage "cannot be ... absorbed".
                                if absorber and Combat.is_relentless(attacker_id, target_id) then
                                    absorber = nil
                                end
                                -- S276 (owner, 2026-12-21): a graze the defender's Phasing prevents is
                                -- not damage "that would be dealt": the runner absorbs nothing, and the
                                -- defender's own Phasing meets it below.
                                if absorber and Combat.phasing_prevents_attack(attacker_id, target_id, ATTACK_CTX) then
                                    absorber = nil
                                end
                                if not absorber or result.damage <= 0 then
                                    damage_absorber_id = nil
                                    Combat.apply_damage(target_id, result.damage, ATTACK_CTX, _post_damage)
                                    return
                                end
                                -- S126: the WHOLE figure is absorbed, nothing overflows.
                                -- July 2026 FAQ p22, RUSH OF SALVATION: "Q: If I play this
                                -- spell, can the unit absorb more damage than its health?
                                -- A: Yes." (overrides R-S55-1a's up-to-health split for
                                -- this card; Protection keeps its printed "Damage
                                -- exceeding this unit's health is dealt to the original
                                -- target".) `overflow` stays 0, so the overflow arm below
                                -- is never taken.
                                local absorb = result.damage
                                local overflow = 0
                                if printToAll then
                                    local defender_unit = State.units[target_id]
                                    local defender_card =
                                        tostring((defender_unit and defender_unit.card_name) or target_id)
                                    local owner = State.players[absorber.owner]
                                    local line = string.format(
                                        -- S279 (faults7 #27): words only
                                        "%s %s absorbs %d damage for %s (Rush of Salvation; the figure before its own "
                                            .. "reductions, such as Resistance)",
                                        tostring((owner and owner.color) or absorber.owner),
                                        tostring(absorber.card_name or damage_absorber_id),
                                        Actions.absorb_figure(result, absorb),
                                        defender_card
                                    )
                                    if overflow > 0 then
                                        line = line .. string.format("; %d overflows to %s", overflow, defender_card)
                                    end
                                    printToAll(line, { r = 0.6, g = 0.85, b = 1 })
                                end
                                -- Overflow carries the marker too (§526's one-absorber rule).
                                ATTACK_CTX.source_context.absorbed = true
                                local function _then_overflow()
                                    if overflow > 0 then
                                        Combat.apply_damage(target_id, overflow, ATTACK_CTX, _post_damage)
                                    else
                                        _post_damage()
                                    end
                                end
                                Combat.apply_damage(damage_absorber_id, absorb, {
                                    source = "attack",
                                    source_unit_id = attacker_id,
                                    -- S261: + attack_type (Caldera's Fist's recompute, FAQ p25), as the defender's hit
                                    source_context = {
                                        attack_result = result.result_type,
                                        attack = result,
                                        attack_type = attack_type,
                                        absorbed = true,
                                        absorbed_for = target_id,
                                    },
                                }, function()
                                    if Combat.check_defeat(damage_absorber_id) then
                                        absorber_defeated = true
                                        if
                                            Movement.is_within(attacker_id, damage_absorber_id, Config.ENGAGEMENT_RANGE)
                                        then
                                            defeated_nearby = true
                                        end
                                        -- process_defeat delivers on_complete exactly once
                                        -- (its `finalized` / `after_window_ran` latches);
                                        -- no extra latch is needed here.
                                        Combat.process_defeat(damage_absorber_id, attacker_id, _then_overflow)
                                    else
                                        _then_overflow()
                                    end
                                end)
                            end

                            -- Pre-damage window: on-hit effects that must resolve BEFORE
                            -- damage applies (Knockback's "push before damage" rule, per
                            -- game_rules.md:522). Continuations let async subscribers (UI
                            -- prompts) suspend the attack until they resolve.
                            local pre_damage_event = {
                                attacker_id = attacker_id,
                                target_id = target_id,
                                attack_type = attack_type,
                                result = result,
                                continuations = {},
                            }
                            _fire_pre_damage(pre_damage_event, _apply_attack_damage)
                        end

                        local hit_window_ran = false
                        local function _after_hit_window(hit_ctx)
                            if hit_window_ran then
                                return
                            end
                            hit_window_ran = true

                            -- Convert hit to graze: recalculate damage
                            if hit_ctx and hit_ctx.converted_to_graze then
                                result.result_type = "graze"
                                result.converted_to_graze = true
                                local ctx =
                                    { attack_type = attack_type, attacker_id = attacker_id, defender_id = target_id }
                                local pow_graze = Combat.effective_stat(attacker_id, "pow_graze", ctx)
                                local pow_mod = Combat.effective_stat(attacker_id, "pow_mod", ctx)
                                -- S53: re-add the named bonus resolve_attack already
                                -- read (Rites of Might); a re-read would find the
                                -- one-shot spent and drop it.
                                result.damage = pow_graze + pow_mod + (result.bonus_damage or 0)
                            end

                            _attack_after_hit_window()
                        end

                        local hit_rt = result.result_type
                        if
                            SpellsSwift
                            and SpellsSwift.check_timing_window
                            and (hit_rt == "hit" or hit_rt == "crit_hit")
                        then
                            local hit_ctx = {
                                attacker_id = attacker_id,
                                target_id = target_id,
                                attack_type = attack_type,
                                result = result,
                            }
                            -- S258: through the attack-window door (the depth stop)
                            if async_ok then
                                Actions.open_attack_window("hit_scored", hit_ctx, function()
                                    _after_hit_window(hit_ctx)
                                end)
                                return
                            end
                            Actions.open_attack_window("hit_scored", hit_ctx)
                            _after_hit_window(hit_ctx)
                            return
                        end

                        _after_hit_window(nil)
                    end

                    local roll_window_ran = false
                    local function _after_roll_window(roll_ctx)
                        if roll_window_ran then
                            return
                        end
                        roll_window_ran = true

                        if roll_ctx then
                            -- Apply die substitution
                            if roll_ctx.new_die_value then
                                die_value = roll_ctx.new_die_value
                            end

                            -- Apply temporary ACC modifier via one-shot on_compute_stat handler
                            if roll_ctx.acc_modifier and roll_ctx.acc_modifier ~= 0 then
                                local mod = roll_ctx.acc_modifier
                                acc_handler_id = "swift_acc_mod:" .. tostring(mod)
                                -- (S178 round 3: a named handler the agent bridge's mirror registers again)
                                Events.on_recipe("on_compute_stat", "stat_add", { attacker_id, "acc", mod }, {
                                    source_id = acc_handler_id,
                                    priority = 50,
                                })
                            end
                        end

                        -- S141: July 2026 FAQ p17, BRUTAL OUTBURST: "Q: Can I play
                        -- this card after seeing my attack roll result? A: Yes."
                        -- CARD_DB: "Deal 2 damage to a unit. During this activation,
                        -- it gets +3 ACC". The ATTACKER's seat ("my attack roll") is
                        -- offered it here: the die is final (the defender's
                        -- after_attack_roll reactions have answered) and nothing is
                        -- scored yet, so a +3 ACC on the attacker is read by THIS
                        -- roll's Combat.resolve_attack. Its 2 damage may remove the
                        -- attacker or the target: the attack then ends as the other
                        -- mid-attack removals do (cancelled, AP spent; Undo was
                        -- already dropped when the die was rolled, above). Every
                        -- attack through this function gets the offer -- the
                        -- unit's own attacks, Cleave, Single Minded, charges.
                        -- S146 (owner ruling 2026-11-17): the granted attacks
                        -- (_resolve_free_attack, execute_granted_ap_action,
                        -- use_fang), retaliation and Overwatch get it too, through
                        -- Combat.after_roll_offer in their own pipelines.
                        local function _score_roll()
                            if not State.units[attacker_id] or not State.units[target_id] then
                                -- A Brewing Fate modifier installed above must not
                                -- outlive the cancelled roll.
                                if acc_handler_id then
                                    Events.off(acc_handler_id)
                                end
                                callback({
                                    valid = true,
                                    cancelled = true,
                                    reason = State.units[attacker_id] and "target no longer exists"
                                        or "attacker no longer exists",
                                })
                                return
                            end
                            _attack_after_roll_window()
                        end
                        if async_ok and SpellsSwift and SpellsSwift.offer_step_swifts and attacker then
                            SpellsSwift.offer_step_swifts({
                                step = "after_attack_roll",
                                seats = { attacker.owner },
                                names = SpellsSwift.STEP_SWIFTS.after_attack_roll,
                                unit_id = attacker_id,
                                activation_unit_id = attacker_id,
                                -- S292 fix round (A30): the known roll (die_value, roll_total,
                                -- target_def, roll_result), additive; the HUD reads none of it.
                                context = (function()
                                    local c = { target_id = target_id }
                                    Combat.add_roll_facts(
                                        attacker_id,
                                        target_id,
                                        { attack_type = attack_type, die_value = die_value },
                                        c
                                    )
                                    return c
                                end)(),
                            }, _score_roll)
                            return
                        end
                        _attack_after_roll_window()
                    end

                    if SpellsSwift and SpellsSwift.check_timing_window then
                        local roll_ctx = {
                            attacker_id = attacker_id,
                            target_id = target_id,
                            attack_type = attack_type,
                            die_value = die_value,
                        }
                        if async_ok then
                            Actions.open_attack_window("after_attack_roll", roll_ctx, function()
                                _after_roll_window(roll_ctx)
                            end)
                            return
                        end
                        Actions.open_attack_window("after_attack_roll", roll_ctx)
                        _after_roll_window(roll_ctx)
                        return
                    end

                    _after_roll_window(nil)
                end, {
                    reason = roll_reason,
                    -- S68 (D-21 / G36, Q1): plain data that says "this is
                    -- perform_attack's own roll, and whether it was paid". A
                    -- reload strips on_refused (a closure) from the record, and
                    -- the settle reads these two to refund as on_refused would.
                    -- `attacker_id` (R15): the refund lands only on this
                    -- attacker's activation.
                    perform_attack = true,
                    free = free,
                    attacker_id = attacker_id,
                    attack_type = attack_type,
                    attacker_card = attacker_card,
                    target_card = target_card,
                    -- S24 Stage 2: the main attack path had no on_refused at all. The
                    -- ONLY route to `callback` -- and through it to
                    -- Phases._action_attack's re-prompt / _action_after_activation
                    -- handoff (:941-961) and Phases._action_charge_drag's AP-grant
                    -- restore (:1214-1238) -- is the die callback above. A prompt that
                    -- cannot be rendered is a refusal, not a throw: State.
                    -- set_pending_decision clears the slot, finds no on_refused and
                    -- returns, so the player answers "attack", no roll ever appears,
                    -- and the turn freezes with NOTHING printed (G1).
                    --
                    -- Refund the AP exactly as the two validation-failure branches
                    -- above do (:495-502, :505-513) -- no roll happened, so no attack
                    -- happened. (The charge path bumps AP before calling and restores
                    -- it absolutely on `not result.valid`, so the refund cannot
                    -- double up.) Undo is dropped for the same reason the sibling
                    -- post-retaliation cancel drops it (:591-602): on_attack_declared
                    -- has already fired, an attack_declared swift card may already be
                    -- burned, and ranged-while-engaged retaliation damage may already
                    -- have landed, so the snapshot pushed at :473 must not survive to
                    -- rewind them.
                    on_refused = function()
                        if printToAll then
                            printToAll(
                                "[Engine] "
                                    .. (is_charge and "Charge" or "Attack")
                                    .. ": die roll could not be prompted — "
                                    .. tostring(attacker_card)
                                    .. " does not attack "
                                    .. tostring(target_card)
                                    .. ".",
                                { r = 1, g = 0.7, b = 0.4 }
                            )
                        end
                        if not free and State.current_activation then
                            State.current_activation.ap = State.current_activation.ap + Config.AP_COST_ATTACK
                        end
                        State.clear_undo()
                        callback({ valid = false, reason = "die roll prompt could not be rendered" })
                    end,
                })
            end, function()
                -- S76 PN-3: the bearer's own Penance defeated it -- no die, no
                -- attack. The retaliation-kill cancel shape (above): AP was
                -- spent and the attack declared, so nothing is refunded, and
                -- the defeat already tore the activation down.
                State.clear_undo()
                callback({ valid = true, cancelled = true, reason = "attacker defeated by Penance" })
            end, {
                perform_attack = true,
                free = free,
                reason = roll_reason,
                attacker_id = attacker_id,
                attacker_card = attacker_card,
            })
        end)
    end

    local declared_ran = false
    local function _after_redirects(attack_ctx, final_target)
        if final_target and State.units[final_target] then
            redirected_from = target_id
            target_id = final_target
        end

        -- S55 / R-S55-1c: the absorb is for THE defender the ally ran to. It is
        -- kept only while that is still the attack's (post-Winds) target and the
        -- absorber still stands; a mismatch is dropped with one line so the seat
        -- that paid 3 echo can see why nothing was absorbed.
        if attack_ctx and attack_ctx.damage_absorber_id and State.units[attack_ctx.damage_absorber_id] then
            if attack_ctx.absorb_for_id == target_id then
                damage_absorber_id = attack_ctx.damage_absorber_id
            elseif printToAll then
                local function name_of(id)
                    local u = State.units[id]
                    return tostring((u and u.card_name) or id)
                end
                printToAll(
                    "[Engine] Rush of Salvation: "
                        .. name_of(attack_ctx.damage_absorber_id)
                        .. " ran to absorb for "
                        .. name_of(attack_ctx.absorb_for_id)
                        .. ", but the attack now targets "
                        .. name_of(target_id)
                        .. " — nothing absorbed.",
                    { r = 1, g = 0.7, b = 0.4 }
                )
            end
        end

        -- S133: an Everkeep Reliquary bearer in this attack may claim a relic
        -- (FAQ EVERKEEP RELIQUARY: "Can I use this relic's ability to claim
        -- another relic while resolving an attack? A: Yes."), offered once,
        -- here: the target is final and nothing is rolled yet.
        if async_ok and Actions.everkeep_attack_offers then
            Actions.everkeep_attack_offers({ attacker_id, target_id }, _attack_after_declared)
            return
        end
        _attack_after_declared()
    end
    local function _after_attack_declared(attack_ctx)
        if declared_ran then
            return
        end
        declared_ran = true
        -- S289 (December 2026 FAQ p30): a redirect's declaration opens the window
        -- again for the new target (Actions.follow_redirects); the attack goes on
        -- against the last one.
        if not attack_ctx then
            _after_redirects(nil, nil)
            return
        end
        Actions.follow_redirects(attack_ctx, async_ok and true or false, function(final_target)
            _after_redirects(attack_ctx, final_target)
        end)
    end

    if SpellsSwift and SpellsSwift.check_timing_window then
        local attack_ctx = {
            attacker_id = attacker_id,
            target_id = target_id,
            attack_type = attack_type,
        }
        if async_ok then
            Actions.open_attack_window("attack_declared", attack_ctx, function()
                -- The {responded, cancelled} result is dropped deliberately:
                -- "cancelled" is a counter-spell concept and no swift in this
                -- window cancels the attack. The ones that change it do so
                -- through `new_target_id` (Shifting Winds) or
                -- `damage_absorber_id` (Rush of Salvation, S55), which the
                -- continuation reads.
                _after_attack_declared(attack_ctx)
            end)
            return
        end
        Actions.open_attack_window("attack_declared", attack_ctx)
        _after_attack_declared(attack_ctx)
        return
    end

    _after_attack_declared(nil)
end

-- =========================================================
-- Echo deduction
-- =========================================================

---Deduct echo from a player.
---@param player_key string "player1"|"player2"
---@param amount number
---@return boolean success
---@return string|nil reason
function Actions.deduct_echo(player_key, amount)
    local player = State.players[player_key]
    if not player then
        return false, "invalid player"
    end
    if player.echo < amount then
        return false, "insufficient echo"
    end
    player.echo = player.echo - amount
    if UI_Engine and UI_Engine.update then
        UI_Engine.update()
    end
    Events.fire("on_echo_spent", { player_key = player_key, amount = amount })
    return true
end

-- =========================================================
-- Free action queries (Dash, Single Minded, Cleave, Hit and Run)
-- =========================================================

---Check if a free move is available (Dash, Hit and Run, or Single Minded).
---Single Minded grants a free move only while uncommitted (sm_choice ~= "attack")
---and the free hasn't been spent (sm_free_used). The free is committed to
---move-kind on consume (see use_free_move).
---@return boolean
function Actions.has_free_move()
    if not State.current_activation then
        return false
    end
    local act = State.current_activation
    return (act.dash_available and not act.dash_used)
        or act.free_move
        or (act.single_minded and not act.sm_free_used and act.sm_choice ~= "attack")
end

---Consume a free move grant.
---@return boolean success
function Actions.use_free_move()
    if not State.current_activation then
        return false
    end
    local act = State.current_activation
    if act.free_move then
        act.free_move = false
        return true
    end
    if act.dash_available and not act.dash_used then
        act.dash_used = true
        return true
    end
    -- Single Minded: consuming the free move commits the activation to
    -- move-kind (the unit may no longer attack/charge this activation).
    if act.single_minded and not act.sm_free_used and act.sm_choice ~= "attack" then
        act.sm_free_used = true
        act.sm_choice = "move"
        return true
    end
    return false
end

---Check if a Single Minded free attack is available.
---Available only while uncommitted (sm_choice ~= "move") and the free hasn't
---been spent. The free is committed to attack-kind on consume (in
---perform_attack with opts.free).
---@param unit_id string
---@return boolean
function Actions.sm_free_attack_available(unit_id)
    local act = State.current_activation
    if not act or act.unit_id ~= unit_id then
        return false
    end
    return act.single_minded and not act.sm_free_used and act.sm_choice ~= "move"
end

---Check if a free melee attack is available (Cleave).
---@return boolean
function Actions.has_free_melee_attack()
    if not State.current_activation then
        return false
    end
    return State.current_activation.free_melee_attack == true
end

---Consume a free melee attack grant.
---@return boolean success
function Actions.use_free_melee_attack()
    if not State.current_activation then
        return false
    end
    -- S201: the grant's label (Rushdown) goes with it.
    State.current_activation.free_melee_source = nil
    if State.current_activation.free_melee_attack then
        State.current_activation.free_melee_attack = false
        return true
    end
    return false
end

-- =========================================================
-- Granted action execution (Phase 2E)
-- =========================================================

---S76 F2 (ruling SA-a, ONE mechanism): game_rules section 6.3 step 3 -- a
---RANGED attack performed by an engaged unit provokes each engaged enemy's free
---hit before the roll. Every skill attack (effects/skills.lua), the granted-AP
---attack and Fang's free attack route through here; the basic attack keeps its
---own arm in perform_attack (the same Engagement.check_retaliation
---"ranged_attack" read, kind "free_hit"), entangled with its declaration
---window. `after()` runs once every free hit resolved
---with the attacker still standing and (when `target_id` is given) the target
---still there; otherwise `callback` gets the cancel -- valid (the attack was
---declared, nothing is refunded), `cancelled`. A melee attack calls `after()`
---at once. NOT the reactive free attacks (Actions._resolve_free_attack: Cleave,
---Overwatch, the reactive charge) -- ruling SA-b, s76_f2_spec. S138 (owner
---ruling): the spell- and skill-granted and mirrored attacks
---(Actions.execute_granted_attack) DO route through here now. S125 / S206: an
---engaged holder's ranged Overwatch shot and a Spellbreaker Hunter's ranged
---attack do too (effects/templates.lua), after their declared window. S259
---(owner, 2026-12-17): so does a spell's own ranged attack (effects/spells.lua
---`_spell_attack`: Rebounding Throw), after its declared window; a thrower the
---free hits defeat makes no throw.
---@param unit_id string the attacker
---@param attack_type string "melee"|"ranged"
---@param target_id string|nil the defender the attack will roll against
---@param after fun()
---@param callback fun(result: table)
---@param dead_reason string|nil the cancel reason when the attacker falls
function Actions.ranged_free_hits_then(unit_id, attack_type, target_id, after, callback, dead_reason)
    if attack_type ~= "ranged" then
        after()
        return
    end
    if Engagement and Engagement.update then
        Engagement.update()
    end
    local rets = Engagement.check_retaliation(unit_id, "ranged_attack").retaliators or {}
    local function step(i)
        if i > #rets then
            if target_id ~= nil and not State.units[target_id] then
                callback({ valid = true, cancelled = true, reason = "target no longer exists" })
                return
            end
            after()
            return
        end
        Combat.resolve_retaliation(rets[i], unit_id, function()
            if not State.units[unit_id] then
                callback({
                    valid = true,
                    cancelled = true,
                    reason = dead_reason or "attacker defeated by retaliation",
                })
                return
            end
            step(i + 1)
        end, "free_hit")
    end
    step(1)
end

-- =========================================================
-- S160 (round 13, review10a T2): the attack reaction windows, for every attack
-- =========================================================
--
-- The three windows `Actions.perform_attack` opens -- `attack_declared`
-- (Shifting Winds, Rush of Salvation), `after_attack_roll` (Brewing Fate,
-- Fortune's Favor) and `hit_scored` (Disembody) -- for the attacks that do not
-- go through it: a retaliation and an engagement free hit
-- (Combat.resolve_retaliation), a free attack (Actions._resolve_free_attack:
-- Battle Cry, Valorous Command, Dreadful Command, Arcane Mirroring, Overwatch,
-- the reactive charge, a retaliating unit's Cleave), a granted-AP attack
-- (Adrenaline / Unstoppable Rush, Last Wail, Entrap the Mind, a granted
-- charge's attack) and Fang of the Damned's free attack.
--
-- The text: Disembody "As a hit is scored against an ally"; Brewing Fate and
-- Fortune's Favor "After a player makes an attack roll"; Rush of Salvation "As
-- an opponent declares an attack against an ally"; Shifting Winds "As an
-- opponent declares the target of a RANGED attack". None names an attack
-- kind, and game_rules.md 6.6 / the Retaliation Sequence: a retaliation is "a
-- reactive melee attack" ("3. Perform melee attack against the provoking
-- unit"); 7.2: a swift "can be played at any time during the Action phase,
-- including during an opponent's activation". So delegated rulings RC-e (S77:
-- "a free attack opens no swift reaction window") and R-5's "retaliation rolls
-- open no window at all" (deferred_interactions.md) are overridden by the card
-- text (rule authority: card text > delegated rulings).
--
-- Each helper opens its window through SpellsSwift.check_timing_window with a
-- continuation (never the bare two-argument form, whose §52 guard would
-- short-circuit it) and calls `on_done` exactly once; with no castable swift
-- in the responder's hand the window delivers inline, so an attack nobody
-- reacts to runs exactly as before. The responder is the target's owner
-- (SpellsSwift's derivation for all three windows, R-5's scope half).

-- S258: a nesting stop for the attack windows (a safety net, owner's worry about
-- endless reaction loops). `_attack_window_depth` counts the attack windows OPEN
-- right now: +1 when a window opens, -1 when it delivers (before the attack's
-- continuation runs) or throws. A window that waits on a prompt stays counted
-- until it is answered. So the depth is how many attack windows are nested, each
-- inside a reaction answered in the one before (Rush of Salvation's move ->
-- a free hit -> its windows). The three windows of one attack follow each other
-- and never add up. Not saved; State.init (new game, load) and the start of an
-- activation zero it. Past the cap the window is not opened: the attack goes on
-- as if nobody reacted, and one line is printed per outermost chain.
Actions.ATTACK_WINDOW_MAX_DEPTH = 8
Actions._attack_window_depth = 0
local _depth_epoch = 0
local _depth_said = false

---Zero the attack-window depth (new game, load, activation start). Windows
---still open from before do not decrement afterwards. The Divine Retribution
---chain stop (Legacies) is zeroed with it.
function Actions.reset_attack_window_depth()
    Actions._attack_window_depth = 0
    _depth_epoch = _depth_epoch + 1
    _depth_said = false
    if Legacies and Legacies.reset_divine_retribution_chain then
        Legacies.reset_divine_retribution_chain()
    end
end

---The single door for the three attack windows (attack_declared,
---after_attack_roll, hit_scored). As SpellsSwift.check_timing_window, with the
---depth stop. With `on_done` it delivers through it; without, it returns the
---window's sync result.
---@param window_type string
---@param ctx table
---@param on_done fun(result: table)|nil
---@return table|nil
function Actions.open_attack_window(window_type, ctx, on_done)
    -- S258 review: both `attack_declared` cards are "As an opponent declares"
    -- (Rush of Salvation, Shifting Winds), so an attack on the attacker's own
    -- side (a Tempest Scepter path ally, a redirect onto its own unit) opens no
    -- declared window. The controller counts: Entrap the Mind's unit "is an
    -- ally while using its actions and abilities" (`owner` is the controller).
    -- The roll and hit windows stay open (Brewing Fate, Disembody: "an ally").
    -- S289 (December 2026 FAQ p30): a REDIRECTED declaration (`ctx.redirected`) is
    -- answered by the new target's owner whoever it is -- the declaration was made
    -- by the seat that played Shifting Winds (Actions.follow_redirects).
    if window_type == "attack_declared" and type(ctx) == "table" and not ctx.redirected then
        local a = State.units[ctx.attacker_id]
        local t = State.units[ctx.target_id]
        if a and t and a.owner ~= nil and a.owner == t.owner then
            local none = { responded = false }
            if on_done then
                on_done(none)
            end
            return none
        end
    end
    local depth = Actions._attack_window_depth or 0
    local cap = Actions.ATTACK_WINDOW_MAX_DEPTH or 8
    if depth >= cap then
        if not _depth_said then
            _depth_said = true
            if printToAll then
                printToAll(
                    "Reaction chain too deep ("
                        .. tostring(depth + 1)
                        .. "): no further reactions are offered for this attack.",
                    { r = 1, g = 0.7, b = 0.4 }
                )
            end
        end
        local none = { responded = false }
        if on_done then
            on_done(none)
        end
        return none
    end
    Actions._attack_window_depth = depth + 1
    local epoch = _depth_epoch
    local open = true
    local function close()
        if not open then
            return
        end
        open = false
        if epoch == _depth_epoch then
            Actions._attack_window_depth = math.max(0, (Actions._attack_window_depth or 1) - 1)
            -- the outermost window closed: the next chain may say it again
            if Actions._attack_window_depth == 0 then
                _depth_said = false
            end
        end
    end
    if on_done then
        local ok, err = pcall(SpellsSwift.check_timing_window, window_type, ctx, function(result)
            close()
            on_done(result)
        end)
        if not ok then
            close()
            error(err, 0)
        end
        return nil
    end
    local ok, r = pcall(SpellsSwift.check_timing_window, window_type, ctx)
    close()
    if not ok then
        error(r, 0)
    end
    return r
end

---One window, delivered once.
---@param window_type string
---@param ctx table
---@param on_done fun()
local function _attack_window(window_type, ctx, on_done)
    local ran = false
    local function go()
        if ran then
            return
        end
        ran = true
        on_done()
    end
    if SpellsSwift and SpellsSwift.check_timing_window then
        Actions.open_attack_window(window_type, ctx, go)
        return
    end
    go()
end

---S289 (December 2026 FAQ p30, SHIFTING WINDS: "After a ranged attack is
---redirected through Shifting Winds, can I play another Shifting Winds in
---response to the declaration of the attack's new target? A: Yes."; owner: the
---new target's owner may play it, measured from the new target, the card's
---normal condition). After an `attack_declared` window whose answer redirected
---the attack (`ctx.new_target_id`), the declaration of the new target opens the
---window again for it (`redirected = true`: the new target's owner answers, the
---same-owner gate does not apply, and only Shifting Winds is offered --
---SpellsSwift.check_timing_window), again after each further redirect.
---`on_done(target_id)`: the attack's final target (`ctx.new_target_id`'s when no
---redirect landed, nil when none). With `async` false the windows are opened
---synchronously (the sync attack path), and `on_done` runs before the return.
---@param ctx table the first window's context
---@param async boolean
---@param on_done fun(target_id: string|nil)
function Actions.follow_redirects(ctx, async, on_done)
    local first = ctx and ctx.new_target_id
    if not (first and State.units[first]) then
        on_done(nil)
        return
    end
    local seen = { [ctx.target_id or ""] = true }
    local function step(cur)
        seen[cur] = true
        local rctx = {
            attacker_id = ctx.attacker_id,
            target_id = cur,
            attack_type = ctx.attack_type,
            redirected = true,
        }
        local function after()
            local nxt = rctx.new_target_id
            if nxt and State.units[nxt] and not seen[nxt] then
                step(nxt)
                return
            end
            -- (a redirect back onto a unit this attack already named ends the chain there)
            on_done((nxt and State.units[nxt]) and nxt or cur)
        end
        if async then
            _attack_window("attack_declared", rctx, after)
        else
            if SpellsSwift and SpellsSwift.check_timing_window then
                Actions.open_attack_window("attack_declared", rctx)
            end
            after()
        end
    end
    step(first)
end

---The `attack_declared` window. `on_done(target_id, absorber_id)`: the
---defender after a Shifting Winds redirect (July 2026 FAQ p23: the new target
---need not be in range or LoS; the attack goes on against it), and a Rush of
---Salvation absorber still standing that ran for that defender (or nil).
---@param attacker_id string
---@param target_id string
---@param attack_type string
---@param on_done fun(target_id: string, absorber_id: string|nil)
function Actions.attack_declared_then(attacker_id, target_id, attack_type, on_done)
    local ctx = { attacker_id = attacker_id, target_id = target_id, attack_type = attack_type }
    _attack_window("attack_declared", ctx, function()
        -- S289: a redirect's declaration opens the window again (Actions.follow_redirects)
        Actions.follow_redirects(ctx, true, function(redirected)
            Actions._attack_declared_settle(ctx, target_id, redirected, on_done)
        end)
    end)
end

---S289: the end of Actions.attack_declared_then, after the redirects (if any) were answered.
---@param ctx table the first window's context
---@param target_id string the declared target
---@param redirected string|nil the final target of the redirects
---@param on_done fun(target_id: string, absorber_id: string|nil)
function Actions._attack_declared_settle(ctx, target_id, redirected, on_done)
    do
        local tid = redirected or target_id
        local absorber = nil
        if ctx.damage_absorber_id and State.units[ctx.damage_absorber_id] then
            if ctx.absorb_for_id == tid then
                absorber = ctx.damage_absorber_id
            elseif printToAll then
                printToAll(
                    "[Engine] Rush of Salvation: the attack now targets another unit -- nothing absorbed.",
                    { r = 1, g = 0.7, b = 0.4 }
                )
            end
        end
        on_done(tid, absorber)
    end
end

---The `after_attack_roll` window. `on_done(die_value, acc_bonus)`: Fortune's
---Favor's substituted die and Brewing Fate's ACC change, read by the
---pipeline's Combat.resolve_attack (`opts.acc_bonus`).
---@param attacker_id string
---@param target_id string
---@param attack_type string
---@param die_value number
---@param on_done fun(die_value: number, acc_bonus: number)
function Actions.after_attack_roll_then(attacker_id, target_id, attack_type, die_value, on_done)
    local ctx = { attacker_id = attacker_id, target_id = target_id, attack_type = attack_type, die_value = die_value }
    _attack_window("after_attack_roll", ctx, function()
        on_done(tonumber(ctx.new_die_value) or die_value, tonumber(ctx.acc_modifier) or 0)
    end)
end

---The roll callback for an attack outside perform_attack, in perform_attack's
---order: the defender's `after_attack_roll` window, then the attacker's
---after-roll swift step (Combat.after_roll_offer, S146), then `on_roll`. A
---reaction that removes either unit runs `gone(reason)` instead.
---@param attacker_id string
---@param target_id string
---@param attack_type string
---@param kind string the attack kind the HUD names
---@param on_roll fun(die_value: number, acc_bonus: number)
---@param gone fun(reason: string)
---@return fun(die_value: number)
function Actions.roll_windows_then(attacker_id, target_id, attack_type, kind, on_roll, gone)
    return function(die_value)
        -- The die is rolled: the point of no return (Combat.after_roll_offer's
        -- own first step), before the defender is asked anything.
        if State.clear_undo then
            State.clear_undo()
        end
        Actions.after_attack_roll_then(attacker_id, target_id, attack_type, die_value, function(die, acc_bonus)
            if not State.units[attacker_id] then
                gone("attacker no longer exists")
                return
            end
            if not State.units[target_id] then
                gone("target no longer exists")
                return
            end
            Combat.after_roll_offer(attacker_id, target_id, kind, function()
                on_roll(die, acc_bonus)
            end, gone, { attack_type = attack_type, die_value = die, acc_bonus = acc_bonus })
        end)
    end
end

---The `hit_scored` window, for a hit or a critical hit only. Disembody's
---answer turns the hit into a graze "for all purposes" (FAQ p4): the result
---is changed in place and its damage recomputed as perform_attack's
---_after_hit_window does (graze POW + POW modifiers + named bonus damage).
---@param attacker_id string
---@param target_id string
---@param attack_type string
---@param result table Combat.resolve_attack's result (mutated)
---@param stat_ctx table|nil the stat context (`retaliation = true` for one)
---@param on_done fun()
---@param extras table|nil S258 review: damage the caller adds after this window, for readers of the window
---  (the agent view): `extra_damage` on every result (Smite's +5), `hit_extra` on a hit only (Wild Strike's +2)
function Actions.hit_scored_then(attacker_id, target_id, attack_type, result, stat_ctx, on_done, extras)
    local rt = type(result) == "table" and result.result_type or nil
    if rt ~= "hit" and rt ~= "crit_hit" then
        on_done()
        return
    end
    local ctx = { attacker_id = attacker_id, target_id = target_id, attack_type = attack_type, result = result }
    if type(extras) == "table" then
        ctx.extra_damage = tonumber(extras.extra_damage)
        ctx.hit_extra = tonumber(extras.hit_extra)
    end
    _attack_window("hit_scored", ctx, function()
        if ctx.converted_to_graze and State.units[attacker_id] then
            result.result_type = "graze"
            result.converted_to_graze = true
            local sctx = { attack_type = attack_type, attacker_id = attacker_id, defender_id = target_id }
            if type(stat_ctx) == "table" and stat_ctx.retaliation then
                sctx.retaliation = true
            end
            local pow_graze = Combat.effective_stat(attacker_id, "pow_graze", sctx)
            local pow_mod = Combat.effective_stat(attacker_id, "pow_mod", sctx)
            result.damage = pow_graze + pow_mod + (result.bonus_damage or 0)
        end
        on_done()
    end)
end

---Deal an attack's damage with a Rush of Salvation absorber honoured: as
---perform_attack's damage site (S126, July 2026 FAQ p22 RUSH OF SALVATION:
---the absorber takes the WHOLE figure, nothing overflows), the absorber's
---defeat processed before the tail; without one, the plain apply.
---`on_done(absorber_defeated, absorber_nearby, absorbed_by)`: `absorber_nearby`
---(S160 fix round, review MINOR-2) is whether the defeated absorber stood
---within 1" of the attacker when it fell -- measured BEFORE process_defeat
---removes the body, as perform_attack measures its `defeated_nearby`
---(Cleave's "nearby"); `absorbed_by` is the absorber when it took the damage
---(perform_attack's `damage_absorber_id`), else nil.
---@param attacker_id string
---@param target_id string
---@param absorber_id string|nil
---@param result table
---@param ctx table the attack damage context (source "attack")
---@param on_done fun(absorber_defeated: boolean, absorber_nearby: boolean, absorbed_by: string|nil)
function Actions.apply_attack_damage(attacker_id, target_id, absorber_id, result, ctx, on_done)
    local absorber = absorber_id and State.units[absorber_id]
    -- S198: a Relentless attacker's damage "cannot be ... absorbed" (Rush of Salvation).
    if absorber and Combat.is_relentless(attacker_id, target_id) then
        absorber = nil
    end
    -- S276 (owner, 2026-12-21): a graze the defender's Phasing prevents is not damage "that would be dealt".
    if absorber and Combat.phasing_prevents_attack(attacker_id, target_id, ctx) then
        absorber = nil
    end
    if not absorber or (result.damage or 0) <= 0 then
        Combat.apply_damage(target_id, result.damage, ctx, function()
            on_done(false, false)
        end)
        return
    end
    if printToAll then
        local defender = State.units[target_id]
        local owner = State.players[absorber.owner]
        printToAll(
            string.format(
                -- S279 (faults7 #27): words only
                "%s %s absorbs %d damage for %s (Rush of Salvation; the figure before its own "
                    .. "reductions, such as Resistance)",
                tostring((owner and owner.color) or absorber.owner),
                tostring(absorber.card_name or absorber_id),
                Actions.absorb_figure(ctx and ctx.source_context and ctx.source_context.attack, result.damage),
                tostring((defender and defender.card_name) or target_id)
            ),
            { r = 0.6, g = 0.85, b = 1 }
        )
    end
    local sc = {}
    for k, v in pairs(type(ctx) == "table" and type(ctx.source_context) == "table" and ctx.source_context or {}) do
        sc[k] = v
    end
    sc.absorbed = true
    sc.absorbed_for = target_id
    Combat.apply_damage(absorber_id, result.damage, {
        source = "attack",
        source_unit_id = attacker_id,
        source_context = sc,
    }, function()
        if State.units[absorber_id] and Combat.check_defeat(absorber_id) then
            local nearby = State.units[attacker_id] ~= nil
                and Movement.is_within(attacker_id, absorber_id, Config.ENGAGEMENT_RANGE)
            Combat.process_defeat(absorber_id, attacker_id, function()
                on_done(true, nearby == true, absorber_id)
            end)
        else
            on_done(false, false, absorber_id)
        end
    end)
end

---S160 fix round (review MINOR-2): the `on_attack_resolved` defeat fields of an
---attack outside perform_attack, in perform_attack's shape (its `defeated`
---table, :1545): `any` -- this attack killed something (the defender or a Rush
---of Salvation absorber; Cleave / Hit and Run read it as `defeated`);
---`defender` -- the DEFENDER died (Pull reads `defender_defeated`); `absorber`;
---`nearby` -- a unit it killed stood within 1" of the attacker when it fell
---(Cleave's "nearby", `defeated_nearby`), measured before the body is removed.
---Checks the defender, runs its defeat, then `after(defeated)`.
---@param attacker_id string
---@param target_id string
---@param absorber_defeated boolean|nil
---@param absorber_nearby boolean|nil
---@param after fun(defeated: table)
function Actions.attack_defeat_then(attacker_id, target_id, absorber_defeated, absorber_nearby, after)
    local defeated = {
        any = absorber_defeated == true,
        defender = false,
        absorber = absorber_defeated == true,
        nearby = absorber_nearby == true,
    }
    if State.units[target_id] and Combat.check_defeat(target_id) then
        defeated.any = true
        defeated.defender = true
        if State.units[attacker_id] and Movement.is_within(attacker_id, target_id, Config.ENGAGEMENT_RANGE) then
            defeated.nearby = true
        end
        Combat.process_defeat(target_id, attacker_id, function()
            after(defeated)
        end)
        return
    end
    after(defeated)
end

---Stamp `defeated` (Actions.attack_defeat_then) onto an on_attack_resolved event.
---@param ev table
---@param defeated table
---@param absorber_id string|nil
function Actions.stamp_defeat_fields(ev, defeated, absorber_id)
    ev.defeated = defeated.any
    ev.defender_defeated = defeated.defender
    ev.absorber_defeated = defeated.absorber
    ev.defeated_nearby = defeated.nearby
    ev.damage_absorber_id = absorber_id
end

---Resolve a 0-AP free attack: validate → roll → resolve → pre-damage → apply
---damage → defeat → on_attack_resolved(granted=true) → callback(result with
---.valid/.defeated). Does NOT consume a granted-action grant. S145: it IS
---answered by the defender's Counterattack / Riposte (their text names no
---attack kind; FAQ p15 ANDRAVON), drained before the callback exactly as
---`opts.provokes` (S77, the reactive charge) always was. This is the
---shared core of execute_granted_attack and is also driven by Cleave on a
---retaliation kill (Phases._drain_retaliation_cleave) for a non-active unit.
---@param unit_id string The unit performing the attack
---@param target_id string
---@param attack_type string "melee"|"ranged"
---@param opts table|nil Options. `opts.roll` is a table of Combat.roll_die
---context fields (reason / attack_type / attacker_card / target_card) merged
---over the defaults below, so a caller can label the die prompt (Overwatch
---rolls read "overwatch", not "granted_attack"). Any omitted field — or a nil
---opts — keeps the default. `opts.provokes = true` (S77, the reactive charge's
---bundled attack) is accepted and, since S145, redundant: every free attack
---seeds `retaliators` and drains them.
---@param callback function|nil Called with (result_table)
function Actions._resolve_free_attack(unit_id, target_id, attack_type, opts, callback)
    callback = callback or function() end
    local roll_opts = (opts and opts.roll) or {}

    -- S292 fix round (ring C, owner 2026-12-24: "follow the texts"): Dreadheart's
    -- Presence -- the banned unit performs no attack of any kind this activation:
    -- a Cleave attack, a reactive charge's attack, an Overwatch shot, any free
    -- attack. The backstop for every free attack (their offers do not reach it
    -- in play); refused before the die, nothing spent here.
    if Actions.attack_banned(unit_id) then
        callback({ valid = false, reason = Actions.CANNOT_ATTACK_REASON })
        return
    end

    -- Validate attack
    local validation
    if attack_type == "melee" then
        validation = Combat.validate_melee_attack(unit_id, target_id)
    elseif attack_type == "ranged" then
        validation = Combat.validate_ranged_attack(unit_id, target_id)
    else
        callback({ valid = false, reason = "unknown attack type: " .. tostring(attack_type) })
        return
    end

    -- S160: a target a Shifting Winds redirect chose need not be in range or
    -- line of sight (July 2026 FAQ p23: "the attack would still be performed
    -- against the new target ... A: Yes").
    local redirected = type(opts) == "table" and type(opts.declared) == "table" and opts.declared.redirected == true
    if not validation.valid and not redirected then
        callback({ valid = false, reason = validation.reason })
        return
    end

    -- S160 (T2): the `attack_declared` window (Shifting Winds, Rush of
    -- Salvation) -- unless the caller opened it before its ranged free hits
    -- (`opts.declared = { absorber_id }`: execute_granted_attack; rules 6.3:
    -- the target is declared, then the engaged enemies retaliate; Overwatch,
    -- Spellbreaker).
    local function _after_declared(absorber_id)
        if not State.units[unit_id] then
            callback({ valid = true, cancelled = true, reason = "attacker no longer exists" })
            return
        end
        if not State.units[target_id] then
            callback({ valid = true, cancelled = true, reason = "target no longer exists" })
            return
        end
        -- Roll die and resolve (no AP cost)
        local unit = State.units[unit_id]
        local target_unit = State.units[target_id]
        -- S76: Penance, immediately before the d20 (PN-1 / PN-4).
        -- S146 R1 (owner ruling): Brutal Outburst after this roll too (the
        -- attacker's seat), before it is scored; the HUD names the kind.
        local roll_kind = "free attack"
        if roll_opts.reason == "overwatch" then
            roll_kind = "Overwatch attack"
        elseif roll_opts.reason == "spellbreaker" then
            roll_kind = "Spellbreaker attack"
        elseif roll_opts.reason == "bloodboil" then
            roll_kind = "Bloodboil attack"
        elseif roll_opts.reason == "charge" then
            roll_kind = "charge attack"
        end
        Actions._free_attack_roll(unit_id, target_id, attack_type, opts, callback, {
            unit = unit,
            target_unit = target_unit,
            roll_kind = roll_kind,
            roll_opts = roll_opts,
            absorber_id = absorber_id,
        })
    end
    if type(opts) == "table" and type(opts.declared) == "table" then
        _after_declared(opts.declared.absorber_id)
        return
    end
    -- S257 (owner, 2026-12-16: "any attack is an attack"): no caller skips the
    -- window any more; the `undeclared` option is gone.
    Actions.attack_declared_then(unit_id, target_id, attack_type, function(tid, absorber_id)
        target_id = tid
        _after_declared(absorber_id)
    end)
end

---S160: the rest of Actions._resolve_free_attack once its target is declared
---(split out so the `attack_declared` window can suspend before it).
---@param unit_id string
---@param target_id string
---@param attack_type string
---@param opts table|nil
---@param callback function
---@param k table { unit, target_unit, roll_kind, roll_opts, absorber_id }
function Actions._free_attack_roll(unit_id, target_id, attack_type, opts, callback, k)
    local unit, target_unit, roll_kind, roll_opts = k.unit, k.target_unit, k.roll_kind, k.roll_opts
    local _ = opts
    Combat.offer_penance(unit_id, target_id, attack_type, function()
        Combat.roll_die(
            unit.owner,
            Actions.roll_windows_then(unit_id, target_id, attack_type, roll_kind, function(die_value, acc_bonus)
                -- Point of no return: dice rolled, undo no longer valid. Mirrors
                -- Actions.perform_attack's roll-time clear_undo (its "Point of no
                -- return" comment inside the roll callback). Without it a free attack resolves
                -- inside the *other* player's still-live undo window — an Overwatch
                -- shot lands, _resume_after_move falls through to _prompt_action, and
                -- the mover's "Undo Last" rewinds both the damage and the holder's
                -- exhaust. Same exposure for execute_granted_attack and the
                -- retaliation-Cleave drain, which share this helper.
                State.clear_undo()

                local result = Combat.resolve_attack(
                    unit_id,
                    target_id,
                    attack_type,
                    die_value,
                    (acc_bonus ~= 0) and { acc_bonus = acc_bonus } or nil
                )

                -- S35 Item 3: on_attack_result — a granted attack is still "an ally's
                -- attack", so the sync result-mutation seam fires here too. SYNC-ONLY:
                -- handlers mutate `result` in place, no continuations. Contract and
                -- scope (retaliation excluded, R3.4; the mirrored clause superseded by
                -- R-S57-1 -- a mirrored attack IS this helper now) documented at the
                -- perform_attack fire site (_attack_after_roll_window).
                Events.fire("on_attack_result", {
                    attacker_id = unit_id,
                    target_id = target_id,
                    attack_type = attack_type,
                    result = result,
                })
                -- S110: the result line, after the mutation seam as perform_attack
                -- prints its own (play-test: the die rolled, no outcome in chat).
                Combat.announce_attack(unit_id, target_id, result, "free attack")

                local pre_event = {
                    attacker_id = unit_id,
                    target_id = target_id,
                    attack_type = attack_type,
                    result = result,
                    granted = true,
                    continuations = {},
                }
                -- Thread the on_attack_resolved tail through process_defeat's
                -- on_complete so a Death-Throes target opening a neighbor's Persist
                -- prompt resolves before the next prompt is raised. Inline when
                -- nothing defers.
                local function _after_defeat(defeated)
                    -- `continuations` carries async on_attack_resolved sub-flows
                    -- (Tempest Scepter's per-path die rolls, Pull's prompt, Recoil's
                    -- pipeline damage), drained before the caller's
                    -- callback exactly as Actions.perform_attack does (:762, :794-812).
                    -- Without the table every deferred subscriber takes its inline
                    -- fallback, which raises a prompt one statement before the callback
                    -- overwrites it (Overwatch's _resume_after_move → _prompt_action).
                    -- S145: `retaliators` is seeded below for every free attack (a
                    -- Counterattack / Riposte answers it -- the text names no kind).
                    -- S71 (review C-3): a free attack's hit counts for Rend ("this
                    -- unit scores a second melee hit") and Liastrum Discharge too.
                    Actions.note_hit(unit_id, target_id, attack_type, result)
                    -- S160 fix round (MINOR-2): `defeated` is the
                    -- Actions.attack_defeat_then table (any / defender /
                    -- absorber / nearby), stamped as perform_attack does.
                    local attack_event = {
                        attacker_id = unit_id,
                        target_id = target_id,
                        attack_type = attack_type,
                        result = result,
                        granted = true,
                        -- S292 fix round (ring D): the free attack's kind (`opts.source`:
                        -- "reactive_charge", "cleave_retaliation", ...), so the Cleave
                        -- trigger leaves alone the two that drive their own Cleave.
                        free_source = (type(opts) == "table" and type(opts.source) == "string") and opts.source or nil,
                        continuations = {},
                    }
                    Actions.stamp_defeat_fields(attack_event, defeated, defeated.absorbed_by)

                    -- One-shot: the continuation drain below pcalls each entry, so a
                    -- throw after a continuation already chained forward would
                    -- otherwise re-advance the chain and call back twice.
                    local finished = false
                    local function _finish()
                        if finished then
                            return
                        end
                        finished = true
                        result.valid = true
                        result.defeated = defeated.any
                        callback(result)
                    end

                    -- S77 (ruling RC-a): `opts.provokes` -- the reactive charge's
                    -- bundled melee attack PROVOKES, so the defender's Counterattack
                    -- / Riposte retaliates: the granted-AP attack's shape (seeded
                    -- retaliators, the retaliate thunk, the Fang drain). S160 (T2):
                    -- ruling RC-e ("no swift REACTION window opens") is overridden
                    -- by the card texts -- the three attack windows open here too
                    -- (Actions.attack_declared_then / roll_windows_then /
                    -- hit_scored_then); S146's after-roll proactive step stays.
                    -- NAMING: the option is `provokes` (it provokes a retaliation);
                    -- engine_contracts G42's "provoke" is the same idea spelled as
                    -- the contract row's verb -- no second option exists.
                    --
                    -- S145: EVERY free attack now takes that shape. SKILL_DB
                    -- "Counterattack": "Whenever a hit is scored against this unit,
                    -- it may retaliate after the damage resolves."; "Riposte":
                    -- "Whenever a graze is scored against this unit, it may
                    -- retaliate after the damage resolves." Neither names an attack
                    -- kind, and July 2026 FAQ p15 ANDRAVON: the attack granted by
                    -- Divine Retribution against "a unit with the Counterattack
                    -- and/or Riposte abilities would trigger that unit's respective
                    -- ability? A: Yes." So a granted attack (Battle Cry, Valorous
                    -- Command, Dreadful Command, Arcane Mirroring), an Overwatch
                    -- shot and a retaliating unit's Cleave free attack are
                    -- answered as a paid attack is (the active unit's Cleave
                    -- goes through perform_attack and always was). The
                    -- older ruling R-13 ("a free attack ... provokes none",
                    -- deferred_interactions.md) is overridden by that text. The
                    -- answer is a Combat.resolve_retaliation (kind "retaliation":
                    -- the retaliation_offer "may", the reach re-check), which fires
                    -- on_retaliation_resolved, never on_attack_resolved -- so it
                    -- cannot be answered in turn (game_rules 6.6 "Cannot trigger
                    -- further retaliations"). The swing runs after this attack's
                    -- damage and defeat (we are past _post_damage), and the template
                    -- queues no bearer the hit defeated. `opts.provokes` is kept as
                    -- an accepted, now redundant, flag (the reactive charge).
                    attack_event.retaliators = {}
                    Combat.stamp_attack_outcome(attack_event)
                    Events.fire_ordered("on_attack_resolved", attack_event, Actions.attack_resolved_opts(unit_id))
                    Actions.drain_attack_resolved(attack_event, unit_id, _finish)
                end

                -- One-shot guard. With the 4-arg (async) apply_damage below, this tail
                -- runs INSIDE Combat.apply_damage's continuation-drain pcall whenever a
                -- reactive skill calls done() inline (Persist on non-lethal damage,
                -- effects/templates.lua:837). A throw anywhere downstream —
                -- process_defeat's heavy Bridge/Endgame calls, an on_attack_resolved
                -- subscriber, the caller's own callback — is swallowed by that pcall and
                -- the drain re-advances, replaying everything. Mirrors
                -- Combat.process_defeat's `finalized` (combat.lua:708) and
                -- Combat.resolve_retaliation's `tail_ran` (:1049).
                local tail_ran = false
                local function _post_damage(absorber_defeated, absorber_nearby, absorbed_by)
                    if tail_ran then
                        return
                    end
                    tail_ran = true
                    -- S160: a Rush of Salvation absorber this attack killed is
                    -- "a kill" (perform_attack's `defeated.any`) -- but NOT the
                    -- defender's death (S160 fix round, MINOR-2: Pull reads
                    -- `defender_defeated`, Cleave `defeated_nearby`).
                    Actions.attack_defeat_then(unit_id, target_id, absorber_defeated, absorber_nearby, function(d)
                        d.absorbed_by = absorbed_by
                        _after_defeat(d)
                    end)
                end

                -- S160 (T2): the `hit_scored` window (Disembody) before the
                -- pre-damage step, as perform_attack orders it.
                Actions.hit_scored_then(unit_id, target_id, attack_type, result, nil, function()
                    _fire_pre_damage(pre_event, function()
                        -- 4-arg (async) apply_damage, exactly as Actions.perform_attack
                        -- threads _post_damage. The 3-arg form leaves payload.continuations
                        -- nil, which makes Persist (effects/templates.lua:810) and
                        -- Protection (:868) early-return — no reactive save could ever fire
                        -- against a free attack. S160: a Rush of Salvation absorber
                        -- takes the damage (Actions.apply_attack_damage).
                        -- S289: Devastate / Rend are part of the attack's damage (Templates.attack_riders).
                        result.damage = (result.damage or 0) + _attack_riders(unit_id, target_id, attack_type, result)
                        Actions.apply_attack_damage(unit_id, target_id, k.absorber_id, result, {
                            source = "attack",
                            source_unit_id = unit_id,
                            -- S261: + attack_type (Caldera's Fist's recompute, FAQ p25),
                            -- as perform_attack passes it
                            source_context = {
                                attack_result = result.result_type,
                                attack = result,
                                attack_type = attack_type,
                            },
                        }, _post_damage)
                    end)
                end)
            end, function(reason)
                -- S146 R1: the Outburst removed the attacker or the target -- the
                -- attack was declared and rolled, so valid and cancelled.
                callback({ valid = true, cancelled = true, reason = reason })
            end),
            {
                reason = roll_opts.reason or "granted_attack",
                attack_type = roll_opts.attack_type or attack_type,
                attacker_card = roll_opts.attacker_card or (unit and unit.card_name or unit_id),
                target_card = roll_opts.target_card or (target_unit and target_unit.card_name or target_id),
                -- S207 review fix F7: a free attack made inside a cast in flight
                -- (Spellbreaker, Bloodboil) names the cast, so a reload at this die
                -- says what is lost and what stands (flow.lua's class-B notice).
                spell = roll_opts.spell,
                door = roll_opts.door,
                cancelled = roll_opts.cancelled,
                spent = roll_opts.spent,
                -- S24 Stage 2: `callback` is this helper's only terminal and lives
                -- solely inside the die callback above, so a refusal here stranded
                -- every caller. Two concrete freezes, both pinned in
                -- spec/actions_spec.lua:
                --
                --  * Retaliation-Cleave: perform_attack -> Combat.resolve_retaliation
                --    -> kill -> Phases._drain_retaliation_cleave (phases.lua:2807)
                --    -> here. That drain's after_fn is combat.lua's `_finish`
                --    (on_retaliation_resolved + the resolve_retaliation callback) and
                --    is reachable ONLY from this callback -- so a refused prompt left
                --    resolve_retaliations never advancing and
                --    Phases._action_after_activation never firing: turn frozen, mid
                --    enemy activation, nothing printed.
                --  * Overwatch (effects/templates.lua, the `overwatch_pow:` handler
                --    ~1455): the same stall, PLUS the
                --    holder's temporary "+2 pow_mod" on_compute_stat handler
                --    is torn down by `Events.off(pow_source)` INSIDE this callback --
                --    so the leak is fixed by reaching the callback, which is exactly
                --    what this does.
                --
                -- A TABLE, never nil: Phases._drain_retaliation_cleave's callback
                -- reads `result.defeated`, and execute_granted_attack's callers read
                -- `.valid`. Nothing is refunded here -- this helper consumes nothing;
                -- its callers (execute_granted_attack's grant, Overwatch's exhaust)
                -- own what they spent, and `State.clear_undo()` above has not run.
                on_refused = function()
                    if printToAll then
                        printToAll(
                            "[Engine] Free attack ("
                                .. tostring(roll_opts.reason or "granted_attack")
                                .. "): die roll could not be prompted — "
                                .. tostring((unit and unit.card_name) or unit_id)
                                .. " does not attack "
                                .. tostring((target_unit and target_unit.card_name) or target_id)
                                .. ".",
                            { r = 1, g = 0.7, b = 0.4 }
                        )
                    end
                    callback({ valid = false, reason = "die roll prompt could not be rendered" })
                end,
            }
        )
    end, function()
        -- S76 PN-3: the bearer's own Penance defeated it -- no die, no attack.
        -- Fang's self-defeat shape; nothing to refund (this helper spends
        -- nothing).
        callback({ valid = true, cancelled = true, self_defeated = true, reason = "attacker defeated by Penance" })
    end)
end

---Execute a granted attack for a non-activating unit.
---The attack costs 0 AP. A melee one provokes no retaliation; a RANGED one by
---an engaged unit provokes the engaged enemies' free hits first (S138).
---@param unit_id string The unit performing the attack
---@param target_id string
---@param attack_type string "melee"|"ranged"
---@param callback function|nil Called with (result_table)
---@param opts table|nil S57: forwarded to _resolve_free_attack (`opts.roll`
---labels the die prompt -- Arcane Mirroring's mirrored attack rolls as
---"ARCANE MIRRORING", not "GRANTED ATTACK"). nil keeps every other caller's
---default.
function Actions.execute_granted_attack(unit_id, target_id, attack_type, callback, opts)
    callback = callback or function() end

    -- S292 fix round (ring E1): Dreadheart's Presence -- the banned active
    -- unit's own granted attack (Valorous Command, For Hate's Sake cast on it)
    -- is refused HERE, before the grant is consumed. The granted prompts never
    -- offer it (Phases._prompt_granted_attack / _prompt_granted_choice skip).
    if Actions.attack_banned(unit_id) then
        callback({ valid = false, reason = Actions.CANNOT_ATTACK_REASON })
        return
    end

    -- S50 W9 (2): validate BEFORE the grant is consumed. The shared core below
    -- validates too, but only after consume_granted_action had already burned
    -- the grant -- so an unreachable target or a bogus attack_type cost the
    -- whole granted attack. A refusal here leaves the grant exactly as it was;
    -- the CALLER decides whether to re-prompt or decline it.
    if attack_type ~= "melee" and attack_type ~= "ranged" then
        callback({ valid = false, reason = "unknown attack type: " .. Actions._scalar_label(attack_type) })
        return
    end
    local pre
    if attack_type == "melee" then
        pre = Combat.validate_melee_attack(unit_id, target_id)
    else
        pre = Combat.validate_ranged_attack(unit_id, target_id)
    end
    if not pre.valid then
        callback({ valid = false, reason = pre.reason })
        return
    end
    -- S392 (check games item 5): Reload is the unit's own one ranged attack per activation, a granted one included;
    -- refused before the grant is consumed (it stays open for a melee answer)
    if attack_type == "ranged" and Actions.reload_spent(unit_id) then
        callback({ valid = false, reason = Actions.RELOAD_REASON })
        return
    end

    -- Consume the grant, then delegate to the shared free-attack core.
    local ga = Spells.consume_granted_action(unit_id, "attack")
    if not ga then
        callback({ valid = false, reason = "no granted attack available" })
        return
    end
    if attack_type == "ranged" then
        Actions.note_ranged_attack(unit_id) -- S392: declared from here on
    end

    -- S138 (owner ruling 2026-11-16, round 7 U-15; FAQ p11 "Can units make
    -- ranged attacks while engaged? A: Yes, provoking retaliation."): a
    -- granted RANGED attack by an engaged unit provokes exactly as the shot
    -- does in its own activation -- each engaged enemy's free hit before the
    -- roll, through the ONE mechanism the granted-AP attack uses (S76 SA-a).
    -- A free hit that kills the attacker or the target cancels: valid,
    -- cancelled, the grant stays spent (it was declared). A melee grant calls
    -- straight through, unchanged. _resolve_free_attack itself (Cleave,
    -- Overwatch, the reactive charge) is untouched (SA-b).
    -- S138 fix round: past the consume, a refusal (a free hit pushed the
    -- shooter out of range or sight, say) is final -- the door's callers only
    -- re-prompt while the grant is still open -- so it says so here.
    -- S160 (T2): the target is declared (the `attack_declared` window: Shifting
    -- Winds, Rush of Salvation) BEFORE the engaged enemies' free hits, rules
    -- 6.3's order; the core is told it was (`opts.declared`).
    Actions.attack_declared_then(unit_id, target_id, attack_type, function(tid, absorber_id)
        local redirected = tid ~= target_id
        target_id = tid
        local core_opts = {}
        for key, v in pairs(type(opts) == "table" and opts or {}) do
            core_opts[key] = v
        end
        core_opts.declared = { absorber_id = absorber_id, redirected = redirected }
        -- Nar'Tak stage 15 fix round: the grant's name, read by nothing in the engine (the headless harness's use
        -- counters label the free attack with it, scripts/bot_match/usage.lua).
        core_opts.grant_source = core_opts.grant_source or ga.source or ga.label
        Actions.ranged_free_hits_then(unit_id, attack_type, target_id, function()
            Actions._resolve_free_attack(unit_id, target_id, attack_type, core_opts, function(result)
                if type(result) == "table" and result.valid == false and printToAll then
                    printToAll(
                        "Granted attack refused: "
                            .. Actions._scalar_label(result.reason)
                            .. " -- the granted attack is spent.",
                        { r = 1, g = 0.7, b = 0.4 }
                    )
                end
                callback(result)
            end)
        end, callback)
    end)
end

---S80 (CA-15, CP-i): smooth-move a standee along a witness path
---(Bridge.move_standee_along); without Bridge, the old straight move.
---@param guid string|nil
---@param dest table
---@param path table|nil
local function _smooth_standee(guid, dest, path)
    if Bridge and Bridge.move_standee_along then
        Bridge.move_standee_along(guid, dest, path)
        return
    end
    local obj = getObjectFromGUID(guid)
    if obj then
        obj.setPositionSmooth(dest)
    end
end

---Execute a granted move for a non-activating unit.
---@param unit_id string
---@param destination table {x, y, z}
---@param callback function|nil
function Actions.execute_granted_move(unit_id, destination, callback)
    callback = callback or function() end

    -- Consume the grant
    local ga = Spells.consume_granted_action(unit_id, "move")
    if not ga then
        callback({ valid = false, reason = "no granted move available" })
        return
    end

    -- S80 (CA-15, CP-j): the grant's cap ("moves up to N", ga.max_inches) bounds
    -- the PATH here too -- min(cap, effective SPD), the bound the door
    -- (Phases._granted_destination) checked -- so a bot calling this directly
    -- is held to it and the payload's witness is the cap-bounded one.
    local validation = Movement.validate_move(unit_id, destination, Movement.grant_move_opts(unit_id, ga.max_inches))
    if not validation.valid then
        callback({ valid = false, reason = validation.reason })
        return
    end

    -- Handle retaliation if not exempt
    local retaliators = {}
    if not ga.no_retaliation then
        local ret_check = Engagement.check_retaliation(unit_id, "move")
        retaliators = ret_check.retaliators
    end

    local function resolve_retaliations(index, after_fn)
        if index > #retaliators then
            after_fn()
            return
        end
        -- Granted-move retaliation = engagement-leaving free hit.
        Combat.resolve_retaliation(retaliators[index], unit_id, function()
            if not State.units[unit_id] then
                callback({ valid = true, cancelled = true, reason = "unit defeated by retaliation" })
                return
            end
            resolve_retaliations(index + 1, after_fn)
        end, "free_hit")
    end

    -- S63 review (lens A): the point BEFORE the free hits, so a Knockback
    -- push by a retaliator is seen (ruling R-S52-1, as _action_move and the
    -- charge already do: a pushed mover's move is INTERRUPTED -- the validated
    -- chord no longer starts where the unit stands).
    local pre_retaliation = Movement.copy_xyz(State.units[unit_id].position)

    resolve_retaliations(1, function()
        local unit = State.units[unit_id]
        if not unit then
            callback({ valid = true, cancelled = true, reason = "unit no longer exists" })
            return
        end

        -- S63 (CA-22): the point BEFORE the write, copied, so the Hazardous
        -- handler can judge where the base went (`origin` + `traversal =
        -- "base"`; since S80 the witness `path` below, curved or the chord).
        local origin = Movement.copy_xyz(unit.position)
        local cx, _, cz = Movement.xyz(unit.position)
        local was_force_moved = pre_retaliation
            and cx
            and (math.abs(cx - pre_retaliation[1]) > 0.001 or math.abs(cz - pre_retaliation[3]) > 0.001)
        local traversal = "base"
        if was_force_moved then
            -- The push emitted its own event for its slide; the granted move
            -- ends at the push spot as a hop (the grant stays consumed).
            traversal = "none"
            destination = Movement.copy_xyz(unit.position)
            origin = Movement.copy_xyz(pre_retaliation)
            if printToAll then
                local who = tostring(unit.card_name or unit_id)
                printToAll(
                    "Granted move interrupted: " .. who .. " was pushed by the free hit",
                    { r = 1, g = 0.7, b = 0.4 }
                )
            end
        else
            unit.position = destination
        end

        -- S80 (CP-i): the standee follows the witness path; a push-interrupted
        -- move (traversal "none") snaps straight to the push spot as before.
        _smooth_standee(unit.guid, destination, (traversal == "base") and validation.path or nil)

        -- S24 Stage 5: offer the `continuations` queue. A handler that needs to
        -- resolve ASYNCHRONOUSLY — today only the Hazardous move tick
        -- (terrain.lua) — defers onto it instead of resolving inline, and this
        -- emitter promises to drain it BEFORE its own tail. Without the queue
        -- the tick runs the 3-arg Combat.apply_damage, which never seeds
        -- payload.continuations, so Persist / Protection / Distract
        -- short-circuit and a lethal terrain tick kills with no reactive save.
        --
        -- THIS is the site where Persist genuinely becomes reachable: the mover
        -- is NOT the activating unit (that one was exhausted at begin_activation
        -- :153 and could never pay Persist's cost), so a granted move onto a
        -- hazard is a refreshed unit taking lethal damage.
        local payload = {
            unit_id = unit_id,
            origin = origin,
            destination = destination,
            granted = true,
            traversal = traversal,
            -- S80 (CA-15, CP-g): the validated path the base went along.
            path = (traversal == "base") and validation.path or nil,
            continuations = {},
        }

        -- The tail = everything this emitter used to run straight after the
        -- fire. ONE-SHOT (S19 shape): Events.drain_continuations is
        -- advance-on-failure, so the tail is reached from INSIDE its pcall
        -- whenever a continuation resolves inline; a throw anywhere below is
        -- swallowed and re-advances the drain. Running it twice would call the
        -- granted-action drain's `callback` twice — double prompt, double
        -- handoff. Mirrors combat.lua's `applied` (:435) / `tail_ran` (:493) /
        -- `finalized` (:797).
        local tail_ran = false
        local function tail()
            if tail_ran then
                return
            end
            tail_ran = true

            -- A granted move is a non-forced move, so an Overwatch holder can react
            -- to it. That reaction raises a `resumes_flow` decision on the HOLDER's
            -- seat, and State.pending_decision is a single slot: returning to the
            -- caller here lets the granted-action drain re-prompt the granter and
            -- destroy the reaction prompt in the same synchronous stack (visibly —
            -- the decision carries player_key, so the seat hot-swaps to the holder
            -- and straight back). Yield instead; Phases._resume_after_move pops this
            -- continuation when the reaction chain ends.
            --
            -- Still needed after the drain: a continuation can itself end on a
            -- raiser that owns the slot (a Death Throes chain that force-moves a
            -- third unit past an Overwatch holder), so this is a NESTED yield,
            -- not a duplicate of the one below.
            local function finish()
                callback({ valid = true })
            end
            if Phases and Phases._yield_keep_outer and Phases._yield_keep_outer(finish) then
                return
            end
            finish()
        end

        -- Also one-shot: this closure is handed to Phases._move_continuation,
        -- and re-running it would re-run every queued continuation (double
        -- damage), which the terminal guard inside drain_continuations cannot
        -- catch — that one only protects `on_done`.
        local drained = false
        local function drain_then_tail()
            if drained then
                return
            end
            drained = true
            Events.drain_continuations(payload.continuations, tail, "on_move_resolved")
        end

        -- Overwatch raises INLINE during this fire (resumes_flow); Hazardous
        -- defers onto the queue. Draining immediately would put a Persist prompt
        -- over the live Overwatch prompt — the same single-slot clobber one
        -- layer up — so the DRAIN, not the bare tail, is what yields.
        Events.fire("on_move_resolved", payload)
        -- Hoisted OUT of the deferred tail and back to immediately after the
        -- fire, where it ran before S24 Stage 5. Engagement.update() is a pure
        -- recompute of adjacency from positions and the move has already
        -- happened, so it is correct here -- and deferring it left
        -- Engagement.is_engaged STALE for the entire duration of an Overwatch
        -- prompt, which the HUD reads (bridge.lua:1598, :2273, phases.lua).
        -- The tail was supposed to move VERBATIM; this restores that.
        if Engagement and Engagement.update then
            Engagement.update()
        end

        if Phases and Phases._yield_keep_outer and Phases._yield_keep_outer(drain_then_tail) then
            return
        end
        drain_then_tail()
    end)
end

-- =========================================================
-- Granted AP action execution (Phase 2E-2)
-- =========================================================

---Scalar-safe label for a value a bot composed: a string / number / boolean /
---nil is tostring'd, anything else is named by its TYPE ("<table>"). Never
---tostring a non-scalar -- a stale TTS handle NREs through pcall (the rule
---phases.lua's file-local _safe_scalar follows).
---@param v any
---@return string
function Actions._scalar_label(v)
    local t = type(v)
    if t == "string" or t == "number" or t == "boolean" or t == "nil" then
        return tostring(v)
    end
    return "<" .. t .. ">"
end

---S151: the granted action ATTACK, shared by the attack arm of
---Actions.execute_granted_ap_action and the granted CHARGE's bundled attack
---(rules 6.4 step 5: a granted charge is an action, so its attack is the
---granted action attack, not the reactive charge's free attack). From the
---ranged free hits to the callback: Penance, the die, resolve_attack, the
---damage, the defeat and on_attack_resolved (granted = true). Moved here
---verbatim from the attack arm (S151); `label` names it in the result line
---and the roll window ("granted attack" / "granted charge"), `refund` runs
---only when the die cannot be prompted (no roll, no attack).
---@param unit_id string
---@param target_id string
---@param attack_type string "melee"|"ranged"
---@param refund function
---@param callback function
---@param label string
local function _granted_action_attack_declared(unit_id, target_id, attack_type, refund, callback, label, absorber_id)
    local unit = State.units[unit_id]
    local target_unit = State.units[target_id]
    -- S76 F2 (SA-a, one mechanism): a ranged granted attack by an engaged
    -- unit provokes the engaged enemies' free hits first, as the basic
    -- attack does. A free hit that kills the attacker or the target
    -- cancels it; the grant stays spent (the attack was declared).
    Actions.ranged_free_hits_then(unit_id, attack_type, target_id, function()
        -- S76: Penance, immediately before the d20 (PN-1 / PN-4).
        Combat.offer_penance(unit_id, target_id, attack_type, function()
            -- S146 R1: Brutal Outburst after this roll (the attacker's seat).
            -- S160 (T2): after the defender's `after_attack_roll` window.
            Combat.roll_die(
                unit.owner,
                Actions.roll_windows_then(unit_id, target_id, attack_type, label, function(die_value, acc_bonus)
                    local result = Combat.resolve_attack(
                        unit_id,
                        target_id,
                        attack_type,
                        die_value,
                        (acc_bonus ~= 0) and { acc_bonus = acc_bonus } or nil
                    )

                    -- S35 fix round CS-2 (RULED): a granted-AP attack (Adrenaline
                    -- Rush / Unstoppable Rush / Last Wail) is still "an ally's
                    -- attack", so the sync result-mutation seam fires here too.
                    -- Contract and scope documented at the perform_attack fire site
                    -- (_attack_after_roll_window).
                    Events.fire("on_attack_result", {
                        attacker_id = unit_id,
                        target_id = target_id,
                        attack_type = attack_type,
                        result = result,
                    })
                    -- S110: the result line (see _resolve_free_attack).
                    Combat.announce_attack(unit_id, target_id, result, label)

                    local pre_event = {
                        attacker_id = unit_id,
                        target_id = target_id,
                        attack_type = attack_type,
                        result = result,
                        granted = true,
                        continuations = {},
                    }
                    -- S160 (T2): the `hit_scored` window (Disembody).
                    Actions.hit_scored_then(unit_id, target_id, attack_type, result, nil, function()
                        _fire_pre_damage(pre_event, function()
                            local function _after_defeat(defeated)
                                -- S71 / D-22: the Fang shape -- seeded lists, the ordered
                                -- fire, retaliators then continuations drained, one-shot tail.
                                Actions.note_hit(unit_id, target_id, attack_type, result)
                                local ev = {
                                    attacker_id = unit_id,
                                    target_id = target_id,
                                    attack_type = attack_type,
                                    result = result,
                                    granted = true,
                                    retaliators = {},
                                    continuations = {},
                                }
                                -- S160 fix round (MINOR-2): perform_attack's defeat fields.
                                Actions.stamp_defeat_fields(ev, defeated, defeated.absorbed_by)
                                Combat.stamp_attack_outcome(ev)
                                Events.fire_ordered("on_attack_resolved", ev, Actions.attack_resolved_opts(unit_id))
                                Actions.drain_attack_resolved(ev, unit_id, function()
                                    result.valid = true
                                    result.defeated = defeated.any
                                    callback(result)
                                end)
                            end

                            -- Everything after the damage lands must be threaded as
                            -- apply_damage's `on_complete`, NOT run beside a 3-arg call.
                            -- apply_damage seeds its `continuations` table only when an
                            -- on_complete is supplied (`async_ok = on_complete ~= nil`,
                            -- combat.lua:397), and that table is the channel the
                            -- defer-pattern reactive skills suspend on. With the 3-arg
                            -- form the defender's Persist / Protection had nowhere to
                            -- defer to and SILENTLY never fired — no error, no prompt.
                            --
                            -- Found live 2026-08-05: Last Wail's parting attack (which
                            -- routes here) did not trigger Persist, while the normal
                            -- attack path (perform_attack, :844) and the free-attack path
                            -- (_resolve_free_attack, :1156) both did — those two already
                            -- pass a 4th argument. S21 converted _resolve_free_attack for
                            -- exactly this reason and missed this third call site, so
                            -- Adrenaline Rush / Unstoppable Rush granted attacks were
                            -- affected too, not just Last Wail.
                            local function _post_damage(absorber_defeated, absorber_nearby, absorbed_by)
                                -- S160 fix round (MINOR-2): an absorber's death is a
                                -- kill, not the defender's (Actions.attack_defeat_then).
                                Actions.attack_defeat_then(
                                    unit_id,
                                    target_id,
                                    absorber_defeated,
                                    absorber_nearby,
                                    function(d)
                                        d.absorbed_by = absorbed_by
                                        _after_defeat(d)
                                    end
                                )
                            end

                            -- S160: a Rush of Salvation absorber takes the damage.
                            -- S289: Devastate / Rend are part of the attack's damage (Templates.attack_riders).
                            result.damage = (result.damage or 0)
                                + _attack_riders(unit_id, target_id, attack_type, result)
                            Actions.apply_attack_damage(unit_id, target_id, absorber_id, result, {
                                source = "attack",
                                source_unit_id = unit_id,
                                -- S261: + attack_type (Caldera's Fist's recompute, FAQ p25),
                                -- as perform_attack passes it
                                source_context = {
                                    attack_result = result.result_type,
                                    attack = result,
                                    attack_type = attack_type,
                                },
                            }, _post_damage)
                        end)
                    end)
                end, function(reason)
                    -- S146 R1: removed by the Outburst -- declared and rolled:
                    -- valid, cancelled, the grant stays spent.
                    callback({ valid = true, cancelled = true, reason = reason })
                end),
                {
                    reason = "granted_attack",
                    attack_type = attack_type,
                    attacker_card = unit and unit.card_name or unit_id,
                    target_card = target_unit and target_unit.card_name or target_id,
                    -- Fix round 1, Finding 2 (Phase C Task 6 / Last Wail): this die
                    -- roll can now be reached from inside an advance-on-failure
                    -- drain (Last Wail's parting-shot attack). Combat.roll_die
                    -- already threads context.on_refused for exactly this (see its
                    -- own doc comment, combat.lua:263-269) but no caller had set it
                    -- here yet. No roll happened, so no attack happened -- refund
                    -- the grant (mirrors every other failure branch above) and let
                    -- the caller's own callback decide what happens next, same as a
                    -- validation failure.
                    --
                    -- S24 Stage 2 (idiom): the caller
                    -- (Phases._drain_granted_free_actions, phases.lua:3349) signs the
                    -- callback `function(_result)` and discards the reason, so
                    -- without a printToAll here the grant simply evaporated on
                    -- screen. One player-visible line, emitted by the refusal itself.
                    on_refused = function()
                        if printToAll then
                            printToAll(
                                "[Engine] Granted attack: die roll could not be prompted — "
                                    .. tostring((unit and unit.card_name) or unit_id)
                                    .. " does not attack "
                                    .. tostring((target_unit and target_unit.card_name) or target_id)
                                    .. " (the grant is returned).",
                                { r = 1, g = 0.7, b = 0.4 }
                            )
                        end
                        refund()
                        callback({ valid = false, reason = "die roll prompt could not be rendered" })
                    end,
                }
            )
        end, function()
            -- S76 PN-3: the bearer's own Penance defeated it -- no die, no
            -- attack. The grant is spent (the attack was declared); the
            -- defeat already tore the activation down.
            callback({
                valid = true,
                cancelled = true,
                self_defeated = true,
                reason = "attacker defeated by Penance",
            })
        end)
    end, callback)
end

---S160 (T2): the granted action attack opens the `attack_declared` window
---first (Shifting Winds' redirect, Rush of Salvation's absorber), then runs
---as before against the declared defender (_granted_action_attack_declared).
---A reaction that removes either unit cancels it (the grant stays spent: the
---attack was declared).
---@param unit_id string
---@param target_id string
---@param attack_type string
---@param refund function
---@param callback function
---@param label string
local function _granted_action_attack(unit_id, target_id, attack_type, refund, callback, label)
    Actions.attack_declared_then(unit_id, target_id, attack_type, function(tid, absorber_id)
        if not State.units[unit_id] then
            callback({ valid = true, cancelled = true, reason = "attacker no longer exists" })
            return
        end
        if not State.units[tid] then
            callback({ valid = true, cancelled = true, reason = "target no longer exists" })
            return
        end
        _granted_action_attack_declared(unit_id, tid, attack_type, refund, callback, label, absorber_id)
    end)
end

---S151 (owner ruling 2026-11-20, game_rules.md 6.7): may the grant `ga` be
---spent on a charge / a shift by `unit_id`? The ONE check the offer
---(Phases._run_granted_ap_action) and this door share. The flag is the
---grant's own text (`allow_charge` / `allow_shift`: Unstoppable Rush, Last
---Wail, Entrap the Mind only); a Single Minded unit never charges or shifts
---(FAQ July 2026, SINGLE MINDED: "such as a charge or a shift? A: No."); a
---unit with no SPD cannot do either. NOT the budget: each caller checks its
---own cost against the budget (the door's shared `cost > ga.ap_budget` gate).
---Pure; never throws.
---@param unit_id string
---@param ga table the grant entry
---@param kind string "charge" | "shift"
---@return string|nil why nil when allowed
function Actions.granted_move_action_refusal(unit_id, ga, kind)
    local unit = State.units[unit_id]
    if not unit then
        return "unit no longer exists"
    end
    if type(ga) ~= "table" then
        return "no grant"
    end
    local single_minded = EffectRegistry
        and EffectRegistry.has_skill
        and EffectRegistry.has_skill(unit_id, "Single Minded")
    if kind == "charge" then
        if ga.allow_charge ~= true then
            return "this grant does not allow a charge"
        end
        if single_minded then
            return "Single Minded: cannot charge"
        end
    elseif kind == "shift" then
        if ga.allow_shift ~= true then
            return "this grant does not allow a shift"
        end
        if single_minded then
            return "Single Minded: cannot shift"
        end
    else
        return "unsupported sub-action: " .. Actions._scalar_label(kind)
    end
    if not (unit.stats and type(unit.stats.spd) == "number") then
        return "null speed stat"
    end
    return nil
end

---S151: the granted CHARGE, after the door's debit. The reactive charge's
---movement half (Phases._charge_landing, Phases._charge_announce_landing,
---Phases._charge_run: the engaged enemies' free hits, the move and its
---on_move_resolved drain), with the granted action attack as its bundled
---attack. The charger is marked in Phases._reactive_chargers for the charge
---(Phases.is_charging, Brutal Charge). A NON-active ally touches none of the
---activation's charge flags; when the grant names the ACTIVE unit itself (the
---"allies" filter allows it) the charge sets `charged_this_activation` (review
---E2: it is that unit's charge this activation, Frenzied discharged). A landing refused before the
---free hits is refunded (`refund`) and answered `{ valid = false }`; once the
---free hits are declared the grant stays spent, and a charge that ends
---without its attack (charger killed / pushed, a party gone, the attack
---refused after the move) answers `{ valid = true, cancelled = true }`.
---`callback` runs exactly once.
---@param unit_id string
---@param target_id string
---@param destination table|nil the human's drop; nil = the engine landing
---@param refund function
---@param callback function
function Actions._granted_charge(unit_id, target_id, destination, refund, callback)
    local finished = false
    local function finish(result)
        if finished then
            return
        end
        finished = true
        Phases._reactive_chargers[unit_id] = nil
        if UI_Engine and UI_Engine.update then
            pcall(UI_Engine.update)
        end
        callback(result)
    end
    local function refuse(why)
        refund()
        finished = true
        callback({ valid = false, reason = why })
    end
    if not (State.units[unit_id] and target_id and State.units[target_id]) then
        refuse("charge target is gone")
        return
    end
    if Engagement and Engagement.update then
        Engagement.update()
    end
    local check = Movement.validate_charge(unit_id, target_id)
    if not check.valid then
        -- S193 (item 4.2): a line-of-sight refusal names its blocker.
        refuse(Movement.charge_refusal_text(check) or "invalid charge")
        return
    end
    local dest = destination
    if dest == nil then
        -- S255: straight in, else round the side, as an ordinary charge.
        local found = { Movement.charge_door_landing_any(unit_id, target_id) }
        local why = found[3]
        dest = found[1]
        if not dest then
            refuse(why or "no legal landing point")
            return
        end
    end
    local land = Phases._charge_landing(unit_id, target_id, dest)
    if not land.valid then
        refuse(land.reason or "illegal landing point")
        return
    end
    Phases._charge_announce_landing(unit_id, land)
    local function name_of(id)
        local u = State.units[id]
        return tostring((u and u.card_name) or id)
    end
    if printToAll then
        printToAll(
            name_of(unit_id) .. " charges " .. name_of(target_id) .. " (granted charge).",
            { r = 0.8, g = 0.85, b = 1 }
        )
    end
    Phases._reactive_chargers[unit_id] = true
    -- Review E2 (coordinator ruling for the owner, 2026-11-20): the "allies"
    -- filter lets a grant name the caster's own ACTIVE unit, and a charge it
    -- makes through the grant counts as its charge this activation -- the
    -- Frenzied obligation is discharged exactly as _action_charge_execute does
    -- (and the move's undo snapshot is dirtied the same way, R-S50-1). Its AP
    -- and `is_charging` are left alone: the grant paid, and Phases.is_charging
    -- already reads the mark above. Single Minded never reaches here
    -- (Actions.granted_move_action_refusal). A non-active ally touches nothing
    -- of the activation.
    local act_now = State.current_activation
    if act_now and act_now.unit_id == unit_id then
        act_now.charged_this_activation = true
    end
    -- S289 (December 2026 FAQ p25): the granted charge is declared; For Hate's
    -- Sake may answer it, and a charge it makes impossible ends without being
    -- performed (the grant stays spent, as for a charger a free hit stops).
    Phases.charge_declared_window(unit_id, target_id, land, function(outcome, arg)
        if outcome == "dead" then
            finish({ valid = true, cancelled = true, reason = "charger defeated" })
            return
        end
        if outcome == "impossible" then
            finish({ valid = true, cancelled = true, reason = "charge impossible: " .. tostring(arg) })
            return
        end
        Actions._granted_charge_run(unit_id, target_id, arg, finish)
    end)
end

---S289: the granted charge's run (split out of Actions._granted_charge so the
---`charge_declared` step can sit between the declaration and the run).
---@param unit_id string
---@param target_id string
---@param land table Phases._charge_landing's valid result
---@param finish function the charge's one-shot terminal
function Actions._granted_charge_run(unit_id, target_id, land, finish)
    Phases._charge_run(unit_id, target_id, land.dest, {
        -- Not the activation's own action: the nested-safe yield that owns its
        -- hand-off (the reactive charge's; Phases._charge_run), and the
        -- granted flow, not this charge, owns Phases._action_mode.
        reactive = true,
        -- S246: the dodge route the landing was accepted on (nil = straight).
        path = land.path,
        trace = land.trace,
        dead = function()
            finish({ valid = true, cancelled = true, reason = "charger defeated by a free hit" })
        end,
        interrupted = function()
            finish({ valid = true, cancelled = true, reason = "charge interrupted" })
        end,
        aborted = function()
            finish({ valid = true, cancelled = true, reason = "charger or target no longer exists" })
        end,
        attack = function(on_result)
            local pre = Combat.validate_melee_attack(unit_id, target_id)
            if not pre.valid then
                on_result({ valid = false, reason = pre.reason })
                return
            end
            -- No refund past the move: the charge was performed.
            _granted_action_attack(unit_id, target_id, "melee", function() end, on_result, "granted charge")
        end,
        after_attack = function(result)
            if type(result) ~= "table" then
                result = { valid = false, reason = "no result" }
            end
            if result.valid == false then
                if printToAll then
                    printToAll(
                        "Granted charge attack failed: " .. Actions._scalar_label(result.reason),
                        { r = 1, g = 0.7, b = 0.4 }
                    )
                end
                -- The charge itself happened (the grant stays spent): not a
                -- refusal the prompt may re-raise on.
                finish({ valid = true, cancelled = true, reason = result.reason })
                return
            end
            finish(result)
        end,
    })
end

---S151: the granted SHIFT, after the door's debit. The active shift's movement
---half (Phases._shift_run: the SPD clamp, the edge pull, the overlap nudge,
---Movement.validate_shift, the straight-line move, the shift-line terrain
---crossing, on_move_resolved). No retaliation (rules 6.5). A refused shift
---snaps the standee back, is refunded and answers `{ valid = false }`.
---@param unit_id string
---@param destination table
---@param refund function
---@param callback function
function Actions._granted_shift(unit_id, destination, refund, callback)
    Phases._shift_run(unit_id, destination, {
        granted = true,
        label = "Granted shift",
        refused = function(why)
            refund()
            callback({ valid = false, reason = why })
        end,
        yield = function(fn)
            return Phases._yield_nested(fn)
        end,
        done = function()
            if printToAll then
                local u = State.units[unit_id]
                printToAll(
                    tostring((u and u.card_name) or unit_id) .. " shifts (granted shift).",
                    { r = 0.8, g = 0.85, b = 1 }
                )
            end
            -- The granted move's tail yield (Actions.execute_granted_move),
            -- through the same nested-safe, hand-off-owning wrapper the
            -- granted charge uses: this shift may run inside another
            -- emitter's stashed continuation (a Last Wail off an Overwatch shot).
            local function finish()
                callback({ valid = true })
            end
            if Phases._yield_nested(finish) then
                return
            end
            finish()
        end,
    })
end

---Execute a granted AP action (from Adrenaline Rush / Unstoppable Rush).
---The unit gets a sub-activation with a limited AP budget.
---@param unit_id string The unit performing the action
---The grant scan skips `consumed` AND `closed` entries (S50 V13: `closed` is
---set by the flow's closers; `skipped` is deliberately not filtered -- Entrap).
---The PRE-DISPATCH refusals (an unsupported sub-action, an attack_type other
---than nil / "melee" / "ranged" (S50 V16), a move whose destination is not a
---finite position (V10, W5), a skill refused by APSkills.grant_refusal or one
---the unit lacks, a target-needing skill whose composed targets fail its own
---picker's rules (W2), a cost over the budget) happen BEFORE the debit and
---leave the grant untouched (S50 CA-11 (b)+(c): these used to burn a paid grant
---with no refund; a malformed destination used to THROW after the debit).
---DISPATCH-TIME rejections (an invalid attack target or move destination, a
---skill resolver's refusal) happen AFTER it and are refunded by refund_grant()
---/ use_skill_from_grant's wrapper -- do not remove those refunds.
---@param sub_action string "attack"|"move"|"skill"
---@param params table {target_id?, destination?, attack_type?, skill_name?, targets?}
---@param callback function|nil
function Actions.execute_granted_ap_action(unit_id, sub_action, params, callback)
    callback = callback or function() end
    params = params or {}

    -- Find and consume the grant
    if not State.current_activation or not State.current_activation.granted_actions then
        callback({ valid = false, reason = "no active activation" })
        return
    end

    -- S50 V13: `closed` is a FILTER, not a refusal of the first match. It is
    -- set by Phases._run_granted_ap_action at every point the FLOW closes a
    -- grant (end_granted, on_refused, a bounded give-up, step()'s terminal), so
    -- a direct door call can no longer spend a grant the flow already ended.
    -- `skipped` is deliberately NOT checked: Entrap (legacies.lua,
    -- resolve_entrap_the_mind) sets it on an OPEN grant to hide it from the
    -- drain while still driving it through this door.
    local ga
    for _, entry in ipairs(State.current_activation.granted_actions) do
        if entry.unit_id == unit_id and entry.action == "ap_action" and not entry.consumed and not entry.closed then
            ga = entry
            break
        end
    end
    if not ga then
        callback({ valid = false, reason = "no granted AP action available" })
        return
    end
    -- S209 (For Hate's Sake): an attack, or a charge against `charge_target_id`
    -- (the active enemy) -- nothing else, refused before the debit.
    if ga.attack_or_charge then
        if sub_action ~= "attack" and sub_action ~= "charge" then
            callback({ valid = false, reason = "this grant is an attack or a charge only" })
            return
        end
        if sub_action == "charge" and ga.charge_target_id ~= nil and params.target_id ~= ga.charge_target_id then
            callback({ valid = false, reason = "the charge must be against the active enemy" })
            return
        end
    end

    -- Check AP cost of sub-action. attack / move / skill / charge / shift
    -- have a handler below; anything else is refused HERE, before the debit
    -- (S50 CA-11 (b)). S151: charge and shift are refused here too when the
    -- grant's own text does not allow them (Actions.granted_move_action_refusal:
    -- the flag, Single Minded, SPD) or their answer is malformed, and they
    -- cost their 2 AP against the shared budget gate below -- so Entrap the
    -- Mind's balance holds one only as its first action.
    -- S292 fix round (ring E1): Dreadheart's Presence -- the banned active unit
    -- (or its own Last Wail action, which carries the flag) performs no attack
    -- through a granted AP action: no attack, no charge (its attack half), no
    -- skill in which it performs an attack (APSkills.SELF_ATTACK_EFFECTS).
    -- Refused before the debit; the granted prompt does not offer them.
    if Actions.attack_banned(unit_id) then
        local banned_skill = false
        if sub_action == "skill" then
            local sdef = APSkills and APSkills.DEFINITIONS and APSkills.DEFINITIONS[params.skill_name]
            banned_skill = type(sdef) == "table"
                and APSkills.SELF_ATTACK_EFFECTS ~= nil
                and APSkills.SELF_ATTACK_EFFECTS[sdef.effect] == true
        end
        if sub_action == "attack" or sub_action == "charge" or banned_skill then
            callback({ valid = false, reason = Actions.CANNOT_ATTACK_REASON })
            return
        end
    end

    local cost
    local skill_targets = params.targets
    local skill_target_check = nil
    if sub_action == "attack" then
        -- S50 V16: only "melee" / "ranged" (nil defaults to melee below). Any
        -- other value used to take the ranged path and be passed through
        -- literally to resolve_attack and every event payload. Refused HERE,
        -- before the debit; same "unknown attack type" vocabulary as
        -- Actions.perform_attack. Scalar-only rendering: a bot composes it.
        local at = params.attack_type
        if at ~= nil and at ~= "melee" and at ~= "ranged" then
            callback({ valid = false, reason = "unknown attack type: " .. Actions._scalar_label(at) })
            return
        end
        cost = Config.AP_COST_ATTACK
    elseif sub_action == "move" then
        -- S50 fix round (V10): Movement.distance does arithmetic on the
        -- destination's coordinates, so a malformed one used to THROW after the
        -- debit -- grant burned, callback never run. Refuse it HERE. Same
        -- shape rule as movement.lua's _get_xyz (keyed when `.x` is set, else
        -- array): production's drag handler sends an {x, y, z} array and
        -- Movement accepts {x=, y=, z=} too, so both pass.
        -- S50 W5: through Movement.finite_xyz, so a NaN / +-inf coordinate is
        -- refused too (type(NaN) == "number", and NaN passes every `>` test
        -- downstream -- the ally used to move to {nan, 1, nan}).
        if Movement.finite_xyz(params.destination) == nil then
            callback({ valid = false, reason = "move needs a destination position {x, y, z}" })
            return
        end
        cost = Config.AP_COST_MOVE
    elseif sub_action == "skill" then
        -- Refused before the debit (S50 CA-11 (c)): use_skill_from_grant
        -- rejects an unknown / unowned skill BEFORE installing its refund
        -- wrapper, and never checked the grant exclusion at all. The budget
        -- term is left to the gate below (math.huge here), so an over-budget
        -- skill keeps its existing reason.
        if not (APSkills and APSkills.grant_refusal) then
            callback({ valid = false, reason = "skills unavailable" })
            return
        end
        -- A bot composes skill_name: name a non-scalar by its TYPE, never
        -- tostring it (a stale TTS handle NREs through pcall -- phases.lua's
        -- _safe_scalar rule, which is file-local there).
        local sn = params.skill_name
        local skill_label = Actions._scalar_label(sn)
        local skill_def = APSkills.DEFINITIONS[sn]
        local why = APSkills.grant_refusal(skill_def, math.huge, ga)
        if why then
            callback({ valid = false, reason = skill_label .. ": " .. why })
            return
        end
        -- S57 / CA-39: a grant may LEND one skill (Arcane Mirroring, R-S57-1
        -- §3) -- `ga.lent_skill = { name, level }` satisfies this gate for
        -- that name only; APSkills.use_skill_from_grant reads the level from
        -- the same field. Every other grant keeps the has_skill rule.
        local lent = ga.lent_skill
        local is_lent = type(lent) == "table" and lent.name == sn
        -- S222 fix round (R3): Lobotomy -- no ability, a lent one included.
        if EffectRegistry and EffectRegistry.abilities_lost and EffectRegistry.abilities_lost(unit_id) then
            callback({ valid = false, reason = skill_label .. ": " .. EffectRegistry.LOBOTOMY_REASON })
            return
        end
        if not is_lent and not EffectRegistry.has_skill(unit_id, sn) then
            callback({ valid = false, reason = "unit lacks skill: " .. skill_label })
            return
        end
        -- S50 W2 (3): a target-needing skill's composed targets are checked
        -- against the SAME rules its picker paints and answers by
        -- (Phases._get_valid_skill_targets + Phases._skill_answer_refusal,
        -- with the definition's multi_target bounds) BEFORE the debit -- but
        -- AFTER the budget gate below, so an over-budget skill keeps its
        -- existing "exceeds AP budget" reason. The granted picker already ran
        -- this check, so a seat never fails it here; a direct door call (a
        -- bot) used to heal an enemy 30in away. Phases is looked up at CALL
        -- time (actions.lua is concatenated before phases.lua) and the check
        -- fails CLOSED when it is missing. Returns false after refusing.
        skill_target_check = function()
            local P = Phases
            if not (P and P._skill_needs_target) then
                callback({ valid = false, reason = skill_label .. ": target check unavailable" })
                return false
            end
            if not P._skill_needs_target(skill_def) then
                return true
            end
            -- S288: Spell Recall in an Entrap the Mind grant (grant_refusal let it through): its targets are a
            -- spell and a discard owner (plus the recalled spell's own answers), not units; the resolver checks
            -- them (the card in that discard, its rank, not reaction-only), as on the action menu's door.
            if skill_def.target_filter == "discard_spell" then
                return true
            end
            -- S405: Teleport in a Last Wail grant (grant_refusal let it through): its one target is a point, judged
            -- by the position picker's own read (Phases._skill_position_status), the point it settles forwarded.
            if skill_def.target_filter == "position" then
                local t = type(params.targets) == "table" and params.targets[1] or nil
                local okp, status, dest, why_p = false, nil, nil, nil
                if P._skill_position_status then
                    okp, status, dest, why_p = pcall(P._skill_position_status, unit_id, sn, t)
                end
                if not okp or status ~= "ok" or type(dest) ~= "table" then
                    callback({
                        valid = false,
                        reason = skill_label .. ": " .. tostring((okp and why_p) or "not a legal point"),
                    })
                    return false
                end
                skill_targets = { dest }
                return true
            end
            if not (P._get_valid_skill_targets and P._skill_answer_refusal) then
                callback({ valid = false, reason = skill_label .. ": target check unavailable" })
                return false
            end
            local ok_vt, vt = pcall(P._get_valid_skill_targets, unit_id, sn, skill_def)
            if not ok_vt or type(vt) ~= "table" then
                vt = {}
            end
            local mt = skill_def.multi_target
            local picked, why_t = P._skill_answer_refusal({
                valid_targets = vt,
                max_targets = mt and mt.max or 1,
                min_targets = mt and mt.min or 1,
                distinct = mt and mt.distinct or false,
            }, { targets = params.targets })
            if why_t or not picked then
                callback({ valid = false, reason = skill_label .. ": " .. (why_t or "needs a target") })
                return false
            end
            -- Forward exactly what was checked (W3 makes this a dense copy);
            -- never write it back into the caller's params.
            skill_targets = picked
            return true
        end
        cost = skill_def.ap_cost
    elseif sub_action == "charge" then
        local why = Actions.granted_move_action_refusal(unit_id, ga, "charge")
        if why then
            callback({ valid = false, reason = why })
            return
        end
        local tid = params.target_id
        if type(tid) ~= "string" or not State.units[tid] then
            callback({ valid = false, reason = "charge needs a target: " .. Actions._scalar_label(tid) })
            return
        end
        -- nil = the engine's landing (Movement.charge_landing_point); a
        -- given destination must be a finite position (the move arm's rule).
        if params.destination ~= nil and Movement.finite_xyz(params.destination) == nil then
            callback({ valid = false, reason = "charge destination is not a position {x, y, z}" })
            return
        end
        cost = Config.AP_COST_CHARGE
    elseif sub_action == "shift" then
        local why = Actions.granted_move_action_refusal(unit_id, ga, "shift")
        if why then
            callback({ valid = false, reason = why })
            return
        end
        if Movement.finite_xyz(params.destination) == nil then
            callback({ valid = false, reason = "shift needs a destination position {x, y, z}" })
            return
        end
        cost = Config.AP_COST_SHIFT
    else
        callback({ valid = false, reason = "unsupported sub-action: " .. tostring(sub_action) })
        return
    end

    if cost > ga.ap_budget then
        callback({ valid = false, reason = "sub-action cost exceeds AP budget" })
        return
    end
    if skill_target_check and not skill_target_check() then
        return
    end

    -- The grant is a SINGLE action/ability whose cost must fit the budget
    -- (Adrenaline Rush "costs 1AP", Unstoppable Rush "costs up to 2AP", Last
    -- Wail "an action that costs up to 2 AP") — NOT a balance to spend across
    -- several sub-actions. Debit (so the cap check above is meaningful) and mark
    -- consumed after this one action. S86 (owner ruling): an entry flagged
    -- `ap_balance` (Entrap the Mind, "use up to 2 AP to perform actions") IS a
    -- balance -- consumed only once it reaches 0, so _run_granted_ap_action's
    -- loop re-prompts for the rest. The failure branches below call
    -- refund_grant() to undo both, so a rejected sub-action still leaves the
    -- grant usable for a retry. (Skills self-refund inside
    -- APSkills.use_skill_from_grant, so the skill branch must NOT refund here.)
    ga.ap_budget = ga.ap_budget - cost
    ga.consumed = not ga.ap_balance or ga.ap_budget <= 0

    local function refund_grant()
        ga.ap_budget = ga.ap_budget + cost
        ga.consumed = false
    end

    -- Delegate to appropriate handler
    if sub_action == "attack" then
        local attack_type = params.attack_type or "melee"
        local validation
        if attack_type == "melee" then
            validation = Combat.validate_melee_attack(unit_id, params.target_id)
        else
            validation = Combat.validate_ranged_attack(unit_id, params.target_id)
        end

        if not validation.valid then
            refund_grant()
            callback({ valid = false, reason = validation.reason })
            return
        end
        -- S392 (check games item 5): Reload counts the unit's granted-AP shots too
        if attack_type == "ranged" and Actions.reload_spent(unit_id) then
            refund_grant()
            callback({ valid = false, reason = Actions.RELOAD_REASON })
            return
        end
        local refund_attack = refund_grant
        if attack_type == "ranged" then
            Actions.note_ranged_attack(unit_id)
            local counted_in = State.current_activation
            -- a refund (no die could be rolled: no attack) takes the count back too
            refund_attack = function()
                refund_grant()
                if State.current_activation == counted_in then
                    Actions.note_ranged_attack(unit_id, -1)
                end
            end
        end

        _granted_action_attack(unit_id, params.target_id, attack_type, refund_attack, callback, "granted attack")
    elseif sub_action == "move" then
        -- S80 (CP-j): the same bound as Actions.execute_granted_move -- the
        -- grant's cap if it carries one (none does today), else SPD.
        local validation =
            Movement.validate_move(unit_id, params.destination, Movement.grant_move_opts(unit_id, ga.max_inches))
        if not validation.valid then
            refund_grant()
            callback({ valid = false, reason = validation.reason })
            return
        end

        -- S85 (ruling BOT3-ctl-2): a granted-AP move is a PAID action (S71
        -- D-22, deferred_interactions R-13), so leaving an engagement provokes
        -- the free hits exactly as Actions.execute_granted_move does --
        -- honouring the grant's no_retaliation (none carries one today). The
        -- grant stays debited and consumed through the hits (it was spent);
        -- a mover the hits defeat does not move, and `callback` runs ONCE.
        local retaliators = {}
        if not ga.no_retaliation then
            local ret_check = Engagement.check_retaliation(unit_id, "move")
            retaliators = (ret_check and ret_check.retaliators) or {}
        end
        local done_once = false
        local function finish_once(result)
            if done_once then
                return
            end
            done_once = true
            callback(result)
        end
        local pre_retaliation = Movement.copy_xyz(State.units[unit_id].position)

        local function resolve_retaliations(index, after_fn)
            if index > #retaliators then
                after_fn()
                return
            end
            Combat.resolve_retaliation(retaliators[index], unit_id, function()
                if not State.units[unit_id] then
                    finish_once({ valid = true, cancelled = true, reason = "unit defeated by retaliation" })
                    return
                end
                resolve_retaliations(index + 1, after_fn)
            end, "free_hit")
        end

        resolve_retaliations(1, function()
            Actions._granted_ap_move_tail(unit_id, params.destination, validation, pre_retaliation, finish_once)
        end)
    elseif sub_action == "skill" then
        -- The cost calc + budget gate + debit above already handled the skill
        -- AP. use_skill_from_grant owns refund-on-failure + the
        -- resolver/retaliation chain (it never debits, and never touches
        -- current_activation.ap).
        APSkills.use_skill_from_grant(unit_id, params.skill_name, skill_targets or {}, ga, callback)
    elseif sub_action == "charge" then
        -- S151: refunded on a refused landing, spent once the free hits run.
        Actions._granted_charge(unit_id, params.target_id, params.destination, refund_grant, callback)
    elseif sub_action == "shift" then
        -- S151: refunded on a refused shift (stacking, an obstacle on the
        -- line, out of SPD); no retaliation (rules 6.5).
        Actions._granted_shift(unit_id, params.destination, refund_grant, callback)
    end
    -- (No else: an unsupported sub_action was refused before the debit.)
end

---S85 (BOT3-ctl-2): the granted-AP move after its free hits -- the write, the
---standee, on_move_resolved and the drained tail, unchanged from before the
---hits were added except for the push-interrupt (a retaliator's Knockback
---ends the move at the push spot, as execute_granted_move does).
---@param unit_id string
---@param destination table
---@param validation table validate_move's result
---@param pre_retaliation table|nil the mover's position before the free hits
---@param callback function called once
function Actions._granted_ap_move_tail(unit_id, destination, validation, pre_retaliation, callback)
    do
        local unit = State.units[unit_id]
        if not unit then
            callback({ valid = true, cancelled = true, reason = "unit no longer exists" })
            return
        end
        -- S63 (CA-22): the point BEFORE the write, copied (see execute_granted_move).
        local origin = Movement.copy_xyz(unit.position)
        local cx, _, cz = Movement.xyz(unit.position)
        local traversal = "base"
        if
            pre_retaliation
            and cx
            and (math.abs(cx - pre_retaliation[1]) > 0.001 or math.abs(cz - pre_retaliation[3]) > 0.001)
        then
            traversal = "none"
            destination = Movement.copy_xyz(unit.position)
            origin = Movement.copy_xyz(pre_retaliation)
            if printToAll then
                local who = tostring(unit.card_name or unit_id)
                printToAll(
                    "Granted move interrupted: " .. who .. " was pushed by the free hit",
                    { r = 1, g = 0.7, b = 0.4 }
                )
            end
        else
            unit.position = destination
        end
        local params = { destination = destination }
        -- S80 (CP-i): the standee follows the witness path.
        _smooth_standee(unit.guid, params.destination, (traversal == "base") and validation.path or nil)
        -- Same dual-mode contract as Actions.execute_granted_move above: offer
        -- the queue, drain it before the tail. The mover here is likewise NOT
        -- the activating unit (Adrenaline Rush / Unstoppable Rush hand the
        -- sub-activation to an ally), so a lethal Hazardous tick on the
        -- destination is a reaction Persist / Protection can actually answer.
        local payload = {
            unit_id = unit_id,
            origin = origin,
            destination = params.destination,
            granted = true,
            traversal = traversal,
            -- S80 (CA-15, CP-g): the validated path the base went along.
            path = (traversal == "base") and validation.path or nil,
            continuations = {},
        }

        -- ONE-SHOT tail, for the same advance-on-failure reason spelled out at
        -- execute_granted_move: reached from inside drain_continuations' pcall,
        -- and `callback` here resumes the granted-action drain.
        local tail_ran = false
        local function tail()
            if tail_ran then
                return
            end
            tail_ran = true

            -- Same reaction yield as Actions.execute_granted_move above: the
            -- sub-activation's step() loop would otherwise re-prompt over the
            -- holder's Overwatch decision one statement after it was raised.
            -- Nested: a continuation's own chain can end on a fresh raiser.
            local function finish()
                callback({ valid = true })
            end
            if Phases and Phases._yield_keep_outer and Phases._yield_keep_outer(finish) then
                return
            end
            finish()
        end

        local drained = false
        local function drain_then_tail()
            if drained then
                return
            end
            drained = true
            Events.drain_continuations(payload.continuations, tail, "on_move_resolved")
        end

        -- The drain yields (not the tail): Overwatch raised inline during the
        -- fire owns the slot first, the deferred hazard tick prompts after.
        Events.fire("on_move_resolved", payload)
        -- Hoisted OUT of the deferred tail and back to immediately after the
        -- fire, where it ran before S24 Stage 5. Engagement.update() is a pure
        -- recompute of adjacency from positions and the move has already
        -- happened, so it is correct here -- and deferring it left
        -- Engagement.is_engaged STALE for the entire duration of an Overwatch
        -- prompt, which the HUD reads (bridge.lua:1598, :2273, phases.lua).
        -- The tail was supposed to move VERBATIM; this restores that.
        if Engagement and Engagement.update then
            Engagement.update()
        end

        if Phases and Phases._yield_keep_outer and Phases._yield_keep_outer(drain_then_tail) then
            return
        end
        drain_then_tail()
    end
end

-- =========================================================
-- Relic abilities (Phase 2E-3)
-- =========================================================

---Use Fang of the Damned: 0 AP, once per activation.
---Suffer 3 self-damage, free attack (melee OR ranged — card text says
---"a free attack" with no type specified), recover 5 on hit. The caller
---picks the attack_type, which is validated and resolved via the matching
---Combat path.
---@param unit_id string
---@param target_id string
---@param attack_type string "melee" or "ranged"
---@param callback function|nil
function Actions.use_fang(unit_id, target_id, attack_type, callback)
    callback = callback or function() end

    if attack_type ~= "melee" and attack_type ~= "ranged" then
        callback({ valid = false, reason = "attack_type must be 'melee' or 'ranged'" })
        return
    end
    if not State.current_activation or State.current_activation.unit_id ~= unit_id then
        callback({ valid = false, reason = "unit is not activated" })
        return
    end
    if State.current_activation.fang_used then
        callback({ valid = false, reason = "Fang already used this activation" })
        return
    end
    -- S292 (ring C4): Dreadheart's Presence -- the Fang's free attack is an
    -- attack. Refused before the 3 self-damage. Read through Actions.attack_banned (the other doors' rule: it holds
    -- inside the unit's own Last Wail action from the saved activation too).
    if Actions.attack_banned(unit_id) then
        callback({ valid = false, reason = Actions.CANNOT_ATTACK_REASON })
        return
    end
    -- Fang of the Damned is a relic NAME, not a skill — walk attachments
    -- (same namespace fix as Veilpiercer in 2H-35 and Reaper's Edge in 2H-32).
    local fang_unit = State.units[unit_id]
    local has_fang = false
    if fang_unit and fang_unit.attachments then
        for _, att in ipairs(fang_unit.attachments) do
            if att == "Fang of the Damned" then
                has_fang = true
                break
            end
        end
    end
    if not has_fang then
        callback({ valid = false, reason = "unit does not have Fang of the Damned" })
        return
    end

    -- Refuse when current health is at or below the 3 self-damage cost. The
    -- HUD button gates this too (ActiveRelics.get_available) but engine-side
    -- defense-in-depth prevents bypassing via stale decisions or scripting.
    if (fang_unit.health or 0) <= 3 then
        callback({ valid = false, reason = "insufficient health (need > 3 to absorb self-damage)" })
        return
    end

    -- S50 W9 (4): validate the target BEFORE anything is committed. It used to
    -- be validated only inside _free_attack below -- after fang_used, the 3
    -- self-damage and clear_undo -- so an unreachable or non-existent target
    -- cost the once-per-activation use and 3 health for nothing. The seat only
    -- clicks painted targets; this refuses composed ones with nothing spent.
    -- The post-damage check in _free_attack stays for a target the
    -- self-damage's own reactions remove.
    local pre
    if attack_type == "melee" then
        pre = Combat.validate_melee_attack(unit_id, target_id)
    else
        pre = Combat.validate_ranged_attack(unit_id, target_id)
    end
    if not pre.valid then
        if printToAll then
            printToAll(
                "[Engine] Fang of the Damned: attack not possible — "
                    .. Actions._scalar_label(pre.reason)
                    .. " (nothing was spent).",
                { r = 1, g = 0.7, b = 0.4 }
            )
        end
        callback({ valid = false, reason = pre.reason })
        return
    end

    State.current_activation.fang_used = true

    -- Point of no return: self-damage is about to apply. Mirrors
    -- Actions.perform_attack's roll-time clear_undo (the "Point of no return"
    -- comment inside its Combat.roll_die callback) and the one inside
    -- Actions._resolve_free_attack's roll callback — once this fires, undo can
    -- no longer rewind Fang's self-damage, the follow-up attack's damage, or
    -- fang_used (S22).
    State.clear_undo()

    ---The rest of Fang: validate the requested attack, roll, resolve. Split
    ---out of the straight-line function body because the 3 self-damage above
    ---now goes through the ASYNC (4-arg) Combat.apply_damage and may end in
    ---the bearer's own defeat — so everything downstream has to be reachable
    ---as a continuation, not as code that simply follows the damage call.
    local function _free_attack()
        -- Free attack of the requested type
        local validation
        if attack_type == "melee" then
            validation = Combat.validate_melee_attack(unit_id, target_id)
        else
            validation = Combat.validate_ranged_attack(unit_id, target_id)
        end
        if not validation.valid then
            -- S24 Stage 2 (review finding 4): this is a LOSS, not a no-op --
            -- the 3 self-damage and fang_used are already committed and
            -- clear_undo has fired, so "nothing happened" is exactly the
            -- wrong impression. The only caller
            -- (Phases._prompt_relic_attack_target, phases.lua:~2218) signs
            -- `function(_result)` and discards this reason, so it has to be
            -- surfaced here -- same rule as the on_refused beacon below, and
            -- for the same reason (that caller is shared with the success
            -- path, so printing there would double up).
            if printToAll then
                printToAll(
                    "[Engine] Fang of the Damned: attack not possible — "
                        .. tostring(validation.reason or "unknown")
                        .. " (the 3 self-damage has already applied).",
                    { r = 1, g = 0.7, b = 0.4 }
                )
            end
            callback({ valid = true, attack_failed = true, reason = validation.reason })
            return
        end

        local unit = State.units[unit_id]
        local target_unit = State.units[target_id]
        -- S257 (owner, 2026-12-16: "any attack is an attack"): Fang's free
        -- attack opens the `attack_declared` window (Shifting Winds, Rush of
        -- Salvation) like any attack, before the free hits below (rules 6.3).
        -- Overrules delegated ruling 30. A redirect is attacked even out of
        -- range (FAQ p23), so it is not re-validated.
        local absorber_id = nil
        -- S76 F2 (SA-a, one mechanism): Fang's ranged free attack by an engaged
        -- bearer provokes the engaged enemies' free hits first (after Fang's
        -- own 3, before Penance). A free hit that kills the bearer or the
        -- target cancels it; Fang's cost stays paid.
        Actions.attack_declared_then(unit_id, target_id, attack_type, function(tid, abs)
            if not State.units[unit_id] then
                callback({ valid = true, cancelled = true, reason = "attacker no longer exists" })
                return
            end
            if not State.units[tid] then
                callback({ valid = true, cancelled = true, reason = "target no longer exists" })
                return
            end
            target_id = tid
            target_unit = State.units[tid]
            absorber_id = abs
            Actions.ranged_free_hits_then(unit_id, attack_type, target_id, function()
                -- S76: Penance, immediately before the d20 (PN-1 / PN-4) -- after
                -- Fang's own 3 (a paid cost) and the re-validation above.
                Combat.offer_penance(unit_id, target_id, attack_type, function()
                    -- S146 R1: Brutal Outburst after this roll (the bearer's seat).
                    -- S160 (T2): after the defender's `after_attack_roll` window.
                    Combat.roll_die(
                        unit.owner,
                        Actions.roll_windows_then(
                            unit_id,
                            target_id,
                            attack_type,
                            "free attack",
                            function(die_value, acc_bonus)
                                local result = Combat.resolve_attack(
                                    unit_id,
                                    target_id,
                                    attack_type,
                                    die_value,
                                    (acc_bonus ~= 0) and { acc_bonus = acc_bonus } or nil
                                )

                                -- S35 fix round CS-2 (RULED): Fang's free attack is still "an
                                -- ally's attack", so the sync result-mutation seam fires here
                                -- too. Contract and scope documented at the perform_attack fire
                                -- site (_attack_after_roll_window). Note the recover-5-on-hit
                                -- below reads the (possibly upgraded) result_type.
                                Events.fire("on_attack_result", {
                                    attacker_id = unit_id,
                                    target_id = target_id,
                                    attack_type = attack_type,
                                    result = result,
                                })

                                local pre_event = {
                                    attacker_id = unit_id,
                                    target_id = target_id,
                                    attack_type = attack_type,
                                    result = result,
                                    continuations = {},
                                }

                                -- Thread the Fang on_attack_resolved tail through process_defeat's
                                -- on_complete so a Death-Throes target opening a neighbor's Persist
                                -- prompt resolves before Counterattack / Cleave raise theirs. Inline
                                -- when nothing defers.
                                local function _after_defeat(defeated)
                                    -- Recover 5 on hit
                                    local rt = result.result_type
                                    if (rt == "hit" or rt == "crit_hit") and State.units[unit_id] then
                                        Combat.recover_health(unit_id, 5)
                                    end

                                    -- Phase 2H-37: route through the standard post-hit retaliation drain
                                    -- that Phases._action_attack uses, so Counterattack / Riposte fire
                                    -- against a Fang attacker the same way they do against a regular
                                    -- attack. on_attack_resolved is sync but Combat.resolve_retaliation
                                    -- awaits a physical die — drain sequentially before continuing.
                                    -- `continuations` carries async sub-flows (e.g. Tempest Scepter's
                                    -- per-path-unit dice) so they don't fight retaliators for the single
                                    -- pending_decision slot.
                                    -- S71 (review C-3): a Fang hit counts for Rend / Liastrum Discharge.
                                    Actions.note_hit(unit_id, target_id, attack_type, result)
                                    local attack_event = {
                                        attacker_id = unit_id,
                                        target_id = target_id,
                                        attack_type = attack_type,
                                        result = result,
                                        retaliators = {},
                                        continuations = {},
                                    }
                                    -- S160 fix round (MINOR-2): perform_attack's defeat
                                    -- fields (S257: a Rush absorber again possible).
                                    Actions.stamp_defeat_fields(attack_event, defeated, defeated.absorbed_by)
                                    -- S66 (G3): ordered, with the Fang bearer's retaliators merged
                                    -- into the chosen order (the perform_attack shape).
                                    Combat.stamp_attack_outcome(attack_event)
                                    Events.fire_ordered("on_attack_resolved", attack_event, {
                                        also = Combat.OUTCOME_ALSO,
                                        retaliate = function(rid)
                                            return function(done)
                                                if not State.units[unit_id] then
                                                    done()
                                                    return
                                                end
                                                Combat.resolve_retaliation(rid, unit_id, function()
                                                    done()
                                                end, "retaliation")
                                            end
                                        end,
                                    })

                                    local post_hit_retaliators = attack_event.retaliators or {}
                                    local function resolve_counter_retaliations(index, after_fn)
                                        if index > #post_hit_retaliators or not State.units[unit_id] then
                                            after_fn()
                                            return
                                        end
                                        -- Fang post-hit retaliators are skill-driven (Counterattack /
                                        -- Riposte etc., same path as a normal attack's post-hit chain).
                                        Combat.resolve_retaliation(post_hit_retaliators[index], unit_id, function()
                                            resolve_counter_retaliations(index + 1, after_fn)
                                        end, "retaliation")
                                    end

                                    local continuations = attack_event.continuations or {}
                                    local function resolve_continuations(index, after_fn)
                                        if index > #continuations then
                                            after_fn()
                                            return
                                        end
                                        local ok, err = pcall(continuations[index], function()
                                            resolve_continuations(index + 1, after_fn)
                                        end)
                                        if not ok then
                                            if printToAll then
                                                printToAll(
                                                    "[on_attack_resolved continuation #"
                                                        .. index
                                                        .. " failed] "
                                                        .. tostring(err),
                                                    { r = 1, g = 0.4, b = 0.4 }
                                                )
                                            end
                                            resolve_continuations(index + 1, after_fn)
                                        end
                                    end

                                    -- One-shot, mirroring _resolve_free_attack's `_finish`
                                    -- (:1094-1102). resolve_continuations above is an
                                    -- advance-on-failure drain: it pcalls each entry and, on
                                    -- failure, calls resolve_continuations(index + 1, after_fn)
                                    -- again. A continuation that chains forward INLINE (calls
                                    -- done() immediately, as Tempest Scepter / Pull / Recoil
                                    -- all do) therefore runs this terminal from
                                    -- inside that pcall -- so a throw anywhere downstream of
                                    -- callback() (UI_Engine.update, Phases._prompt_action,
                                    -- Phases._action_after_activation) is swallowed and the drain
                                    -- re-advances, calling back a SECOND time. When the bearer also
                                    -- died (a retaliation kill, or the self-cost path below) that
                                    -- double-fires _action_after_activation -> two activations
                                    -- handed out, or a double Phases.advance().
                                    --
                                    -- The `tail_ran` guard on _post_damage does NOT cover this:
                                    -- the re-advance happens in Fang's OWN continuation drain,
                                    -- downstream of _post_damage, not in apply_damage's.
                                    local finished = false
                                    local function _finish()
                                        if finished then
                                            return
                                        end
                                        finished = true
                                        result.valid = true
                                        result.defeated = defeated.any
                                        callback(result)
                                    end

                                    resolve_counter_retaliations(1, function()
                                        resolve_continuations(1, _finish)
                                    end)
                                end

                                -- Everything after the damage lands must be threaded as
                                -- apply_damage's `on_complete`, NOT run beside a 3-arg call.
                                -- apply_damage seeds its `continuations` table only when an
                                -- on_complete is supplied (`async_ok = on_complete ~= nil`,
                                -- combat.lua:397), and that table is the channel the defer-pattern
                                -- reactive skills (Persist / Protection / Distract) suspend on.
                                -- With the 3-arg form the defender had nowhere to defer to and the
                                -- prompt SILENTLY never rendered — no error, indistinguishable
                                -- from the defender declining.
                                --
                                -- THIRD instance of this exact bug: S21 converted
                                -- _resolve_free_attack (:1156) and S23 converted
                                -- execute_granted_ap_action (:1513); Fang's attack was missed by
                                -- both sweeps, so no reactive save could ever fire against it.
                                -- `source_context.attack_result` was already being passed, so
                                -- Distract (which keys off it) becomes reachable here too.
                                --
                                -- One-shot guard: with the 4-arg form this tail runs INSIDE
                                -- apply_damage's continuation-drain pcall whenever a reactive
                                -- skill calls done() inline (Persist on non-lethal damage,
                                -- effects/templates.lua:837). A throw anywhere downstream —
                                -- process_defeat, an on_attack_resolved subscriber, the caller's
                                -- own callback — is swallowed by that pcall and the drain
                                -- re-advances, replaying everything. Mirrors _resolve_free_attack's
                                -- `tail_ran` (:1135), Combat.process_defeat's `finalized` and
                                -- Combat.apply_damage's own `applied` / `tail_ran`.
                                local tail_ran = false
                                local function _post_damage(absorber_defeated, absorber_nearby, absorbed_by)
                                    if tail_ran then
                                        return
                                    end
                                    tail_ran = true
                                    Actions.attack_defeat_then(
                                        unit_id,
                                        target_id,
                                        absorber_defeated,
                                        absorber_nearby,
                                        function(d)
                                            d.absorbed_by = absorbed_by
                                            _after_defeat(d)
                                        end
                                    )
                                end

                                -- S99 F3: Fang's free attack had no chat line.
                                if Combat.announce_attack then
                                    Combat.announce_attack(unit_id, target_id, result, "Fang of the Damned")
                                end
                                -- S160 (T2): the `hit_scored` window (Disembody), then the
                                -- damage (a Rush of Salvation absorber takes it).
                                Actions.hit_scored_then(unit_id, target_id, attack_type, result, nil, function()
                                    _fire_pre_damage(pre_event, function()
                                        -- S289: Devastate / Rend are part of the attack's damage.
                                        result.damage = (result.damage or 0)
                                            + _attack_riders(unit_id, target_id, attack_type, result)
                                        Actions.apply_attack_damage(unit_id, target_id, absorber_id, result, {
                                            source = "attack",
                                            source_unit_id = unit_id,
                                            -- S261: + attack_type (Caldera's Fist's recompute, FAQ p25),
                                            -- as perform_attack passes it
                                            source_context = {
                                                attack_result = result.result_type,
                                                attack = result,
                                                attack_type = attack_type,
                                            },
                                        }, _post_damage)
                                    end)
                                end)
                            end,
                            function(reason)
                                -- S146 R1: removed by the Outburst -- Fang's cost stays paid.
                                callback({ valid = true, cancelled = true, reason = reason })
                            end
                        ),
                        {
                            reason = "fang_of_the_damned",
                            attack_type = attack_type,
                            attacker_card = unit and unit.card_name or unit_id,
                            target_card = target_unit and target_unit.card_name or target_id,
                            -- The terminal here is `callback` and nothing else: if this die
                            -- prompt cannot be rendered, a refusal with no on_refused strands
                            -- the player's activation forever with no error on screen (same
                            -- shape as execute_granted_ap_action's, actions.lua:1539).
                            -- Fang is NOT rewindable at this point — clear_undo and the 3
                            -- self-damage have both already fired — so this reports the
                            -- failure honestly instead of pretending nothing happened. There
                            -- is nothing to refund: the cost is spent and fang_used stays set.
                            --
                            -- S24 Stage 2 (idiom + review finding 4): the reason built here
                            -- was the ONLY record of the loss and its only caller
                            -- (Phases._prompt_relic_attack_target, phases.lua:~2218) signs
                            -- `function(_result)` and throws it away -- the bearer took 3
                            -- self-damage and nothing else ever happened, silently. Print it
                            -- HERE rather than at the caller: the caller is shared with the
                            -- success path, so surfacing it there would double-print against
                            -- every other refusal beacon in this file.
                            on_refused = function()
                                if printToAll then
                                    printToAll(
                                        "[Engine] Fang of the Damned: die roll could not be prompted — "
                                            .. tostring((unit and unit.card_name) or unit_id)
                                            .. " does not attack "
                                            .. tostring((target_unit and target_unit.card_name) or target_id)
                                            .. " (the 3 self-damage has already applied).",
                                        { r = 1, g = 0.7, b = 0.4 }
                                    )
                                end
                                callback({
                                    valid = false,
                                    reason = "die roll prompt could not be rendered"
                                        .. " (Fang's self-damage has already applied)",
                                })
                            end,
                        }
                    )
                end, function()
                    -- S76 PN-3: the bearer's own Penance defeated it -- Fang's own
                    -- self-defeat terminal (below), no die, no attack.
                    callback({ valid = true, self_defeated = true })
                end)
            end, callback)
        end)
    end

    -- Suffer 3 self-damage.
    --
    -- BARE (2-arg) DELIBERATELY — this is a paid cost, not dealt damage.
    --
    -- S24 Stage 1 first converted this to the async 4-arg form, reasoning that
    -- the bearer's own Persist is unreachable by design (it is the activating
    -- unit, and begin_activation exhausts at activation START, actions.lua:153)
    -- but an ALLY's Protection is not. The Stage 1 review then found that
    -- opening `payload.continuations` here also opens **Martyr's Vexillum**,
    -- which has NO exhausted guard (effects/legacies.lua:2227: "a passive relic
    -- trigger, not a reaction tied to the bearer's action economy") and no
    -- per-activation cap. Net effect: any Vexillum ally within 3" negates
    -- Fang's printed cost entirely, for free, every single activation — absorb
    -- the 3, take the free attack, recover 5 on a hit. A cost you can dodge at
    -- no cost is not a cost, so that is not shippable.
    --
    -- Reverted to bare, which is also what it always was. Whether a printed
    -- cost should be absorbable AT ALL (i.e. whether ally Protection — which
    -- does pay an exhaust — ought to be able to soak it) is a RULES call for
    -- the game's owner, not an engine decision; it is recorded as an open
    -- question in docs/progress/phase_2k.md. Bare is the option that cannot
    -- create a degenerate loop while that question is open.
    --
    -- The genuine bug found here is fixed below and is independent of the
    -- channel: Combat.apply_damage only zeroes health, it NEVER removes the
    -- unit, so the original `if not State.units[unit_id]` check could never be
    -- true and Fang's self-defeat branch was dead code. The >3 health gate
    -- above makes lethality unlikely but NOT impossible — an
    -- on_damage_about_to_be_dealt handler may amplify the 3.
    Combat.apply_damage(unit_id, 3)

    if State.units[unit_id] and Combat.check_defeat(unit_id) then
        -- 3-arg process_defeat: this opens on_unit_defeated's continuations so
        -- a Death Throes off the bearer's own death can still serialize its
        -- victims' Persist prompts. That channel is about the AoE's victims,
        -- not about negating Fang's cost, so it carries none of the degeneracy
        -- above. Killer is nil — a self-kill must not credit the bearer's own
        -- owner with a defeat.
        Combat.process_defeat(unit_id, nil, function()
            callback({ valid = true, self_defeated = true })
        end)
        return
    end

    _free_attack()
end

---Use Spelleater Mask: 0 AP, once per activation.
---Discard a spell from hand, recover 5 health.
---@param unit_id string
---@param spell_name string Card to discard from hand
---@param callback function|nil
function Actions.use_spelleater(unit_id, spell_name, callback)
    callback = callback or function() end

    if not State.current_activation or State.current_activation.unit_id ~= unit_id then
        callback({ valid = false, reason = "unit is not activated" })
        return
    end
    if State.current_activation.spelleater_used then
        callback({ valid = false, reason = "Spelleater Mask already used this activation" })
        return
    end
    -- Spelleater Mask is a relic NAME, not a skill (the relic grants
    -- "Spell Immunity" as its skill; the active ability is keyed off the
    -- attachment itself). Walk attachments — same namespace fix as
    -- Veilpiercer (2H-35) / Reaper's Edge (2H-32) / Fang (2H-36).
    local sm_unit = State.units[unit_id]
    local has_mask = false
    if sm_unit and sm_unit.attachments then
        for _, att in ipairs(sm_unit.attachments) do
            if att == "Spelleater Mask" then
                has_mask = true
                break
            end
        end
    end
    if not has_mask then
        callback({ valid = false, reason = "unit does not have Spelleater Mask" })
        return
    end

    -- Validate spell in hand
    local unit = State.units[unit_id]
    if not unit then
        callback({ valid = false, reason = "unit not found" })
        return
    end

    local card = CARD_DB and CARD_DB[spell_name]
    if not card or (card.card_type ~= "channel" and card.card_type ~= "swift") then
        callback({ valid = false, reason = "card is not a spell" })
        return
    end

    local discarded = Phases._discard_from_hand(unit.owner, spell_name)
    if not discarded then
        callback({ valid = false, reason = "spell not in hand" })
        return
    end

    -- Physically move the discarded card from the player's hand zone to the
    -- discard pile. The logical hand was updated by _discard_from_hand, but
    -- the TTS card object also needs to move — the spell-drop GUID capture
    -- pathway (Bridge.capture_spell_drop) doesn't apply here because there's
    -- no drag/drop; the discard is HUD-initiated.
    --
    -- 🔴 GUARDED, AND THE BARE CALL WAS A REAL HOLE (S42). This ran unwrapped,
    -- AHEAD of the `spelleater_used` latch, the heal and the callback — and it
    -- touches live TTS userdata, which is the one thing in this engine that
    -- faults for reasons no caller controls (a stale wrapper, a card someone
    -- picked up mid-resolution). A throw here left the spell already gone from
    -- the logical hand, the relic NOT marked used, no heal, and the HUD waiting
    -- on a callback that never came. Every legacies.lua bridge call on a path to
    -- a terminal is wrapped for exactly this reason (`guarded_bridge_call`,
    -- legacies.lua:47); actions.lua has no such helper, so the shape is spelled
    -- out inline — pcall, one amber beacon naming the site, and the state writes
    -- below reached UNCONDITIONALLY.
    --
    -- S92 (RP-10): through `Bridge.discard_hand_card_with_retry`, which never
    -- throws, READS the return (a `false` used to be silent), retries a card the
    -- hand zone has not re-read yet, and raises `State.note_attention` with an
    -- honest chat line when it cannot follow. The bare-pcall arm is only for a
    -- Bridge double that predates the helper.
    if Bridge and Bridge.discard_hand_card_with_retry then
        Bridge.discard_hand_card_with_retry(unit.owner, spell_name, "Spelleater")
    elseif Bridge and Bridge.discard_hand_card_by_name then
        local ok_mirror, mirror_err = pcall(Bridge.discard_hand_card_by_name, unit.owner, spell_name)
        if not ok_mirror then
            if printToAll then
                printToAll(
                    "[Spelleater] the physical discard of "
                        .. tostring(spell_name)
                        .. " failed ("
                        .. tostring(mirror_err)
                        .. ") -- check the discard pile and move it there by hand if it is not.",
                    { 1, 0.5, 0.5 }
                )
            end
            State.note_attention({
                source = "Spelleater",
                card = spell_name,
                seat = unit.owner,
                class = "desync",
                believed = "in the discard pile, not in the hand",
            })
        end
    end

    State.current_activation.spelleater_used = true
    Combat.recover_health(unit_id, 5)

    callback({ valid = true })
end

-- =========================================================
-- Sub-activation (Phase 2F-4: Last Wail, Entrap the Mind)
-- =========================================================

Actions._saved_activation = nil

---Begin a sub-activation for a unit with limited AP.
---Saves current activation, creates a new limited one.
---@param unit_id string The unit to give a sub-activation
---@param ap_budget number How many AP the sub-activation gets
---@param opts table|nil {controlled_by=string, treat_as_ally=bool}
---@return boolean success
function Actions.begin_sub_activation(unit_id, ap_budget, opts)
    opts = opts or {}
    if not State.units[unit_id] then
        return false
    end
    -- Save current activation
    local outer = State.current_activation
    Actions._saved_activation = outer
    State.current_activation = {
        unit_id = unit_id,
        ap = ap_budget,
        channel_played = false,
        ranged_attacks = 0,
        spell_played = false,
        melee_hits = {},
        dash_available = false,
        dash_used = false,
        single_minded = false,
        sm_choice = nil,
        sm_free_used = false,
        free_melee_attack = false,
        free_move = false,
        hits_scored_against = {},
        granted_actions = {},
        defeated_allies = {},
        hazardous_applied = {},
        skill_usage = {},
        spell_focus_active = false,
        channels_played_from_hand = 0,
        protection_uses = {},
        fang_used = false,
        spelleater_used = false,
        everkeep_used = false,
        is_charging = false,
        unit_discarded_this_activation = false,
        -- Sub-activation metadata
        is_sub_activation = true,
        controlled_by = opts.controlled_by,
        treat_as_ally = opts.treat_as_ally or false,
    }
    if type(outer) == "table" then
        Actions.share_with_outer(State.current_activation, outer)
    end
    return true
end

---S276 (owner ruling 2026-12-21): "the Last Wail action is an action, not an activation" -- Last Wail is
---Actions.begin_sub_activation's only caller. The sub-activation record `sub` is fresh for the acting unit's own
---state (its AP, its flags), but the per-activation counts are those of the activation `outer` it happens in,
---shared by reference:
---  * Protection's uses ("Once per activation", per protector) and Stone's Dominance's latches (per seat);
---  * `skill_usage` only when `outer` is the SAME unit's activation (the Spirit dying in its own activation:
---    S276 fix round, B-4). It is keyed by skill name only and belongs to the acting unit, so for another unit's
---    activation sharing it would let that unit's Curse or Pray use up the Spirit's own once-per-activation skill.
---  * Dreadheart's Presence's `cannot_attack`, copied under the same SAME-unit condition (S292 fix round, E1).
---Also called by State.pop_undo: an Undo inside the Last Wail action restores `sub` as a copy (S276 fix round,
---B-2). Without an outer activation (a Last Wail outside any activation) nothing is shared.
---@param sub table the sub-activation record
---@param outer table the activation it happens in (Actions._saved_activation)
function Actions.share_with_outer(sub, outer)
    if type(sub) ~= "table" or type(outer) ~= "table" then
        return
    end
    outer.protection_uses = outer.protection_uses or {}
    outer.stones_dominance = outer.stones_dominance or {}
    sub.protection_uses = outer.protection_uses
    sub.stones_dominance = outer.stones_dominance
    if outer.unit_id ~= nil and outer.unit_id == sub.unit_id then
        outer.skill_usage = outer.skill_usage or {}
        sub.skill_usage = outer.skill_usage
        -- S292 fix round (ring E1): Dreadheart's Presence -- "During this
        -- activation that enemy cannot perform attacks." The Spirit's Last
        -- Wail action in its OWN activation happens during that activation
        -- (S276: an action, not an activation), so the ban holds there too.
        if outer.cannot_attack then
            sub.cannot_attack = true
        end
    end
end

---End the current sub-activation, restoring the saved activation.
---@return boolean success
function Actions.end_sub_activation()
    if not Actions._saved_activation then
        return false
    end
    State.current_activation = Actions._saved_activation
    Actions._saved_activation = nil
    return true
end

-- =========================================================
-- Reset (for testing)
-- =========================================================

function Actions.reset()
    Actions.reset_attack_window_depth()
    State.current_activation = nil
    Actions._saved_activation = nil
    Actions._start_drain = nil
    State.activation_order = {
        last_player = nil,
        -- D5: the initiative holder's "who activates first" answer. Listed
        -- explicitly, like last_player, so this literal reads as the full
        -- shape of the table rather than leaving a field to be inferred.
        first_activator = nil,
        player1_done = false,
        player2_done = false,
    }
end
