-- HudCompat: interface with per-model HUD scripts via obj.call()
--
-- Per-model scripts (sample_model_script.lua) expose SetInitialState,
-- ModifyHealth, ModifyMaxHealth, ModifyCondition, ModifyAura, ModifyMoveRange.
-- Engine code writes through those and reads from State.units[id].
--
-- Reads ARE possible for diagnostics, contrary to an earlier comment here:
-- `onSave()` and `ui()` are file-scope globals in the model script that close
-- over its file-local `state`, so obj.call("onSave") returns the model's own
-- JSON (conditions + health) and obj.call("ui") returns the freshly-built HUD
-- XML. Used by the live-check driver, not by engine code — State stays the
-- single source of truth at runtime.
-- Do NOT obj.call("SyncCondition" | "HUDSingleConditionBody" | "IsPlayerSuscribed"):
-- TTS passes a single table where they expect positional strings → hard error.
--
-- This module provides a clean API so engine code never calls obj.call() directly.

HudCompat = {}

---@param obj userdata TTS object with a per-model script
---@param amount integer Health change (negative for damage, positive for heal)
function HudCompat.modify_health(obj, amount)
    obj.call("ModifyHealth", { amount = amount })
end

---@param obj userdata TTS object with a per-model script
---@param amount integer Max health change
function HudCompat.modify_max_health(obj, amount)
    obj.call("ModifyMaxHealth", { amount = amount })
end

-- Reset the per-model HP bar to full. The RSS_Model script exposes only
-- ModifyHealth (delta); a single +max delta would be additive and could
-- push current above max (ModifyHealth has no upper clamp). Two-step:
-- large negative first to floor at 0, then +max_health restores exactly
-- to max. Order matters — reversing pushes current well beyond max.
---@param obj userdata TTS object with a per-model script
---@param max_health integer Unit's full health value
function HudCompat.reset_health(obj, max_health)
    obj.call("ModifyHealth", { amount = -9999 })
    obj.call("ModifyHealth", { amount = max_health })
end

---@param obj userdata TTS object with a per-model script
---@param state_tbl table Initial state table {state, health, base, imageScale, referenceCard}
function HudCompat.set_initial_state(obj, state_tbl)
    obj.call("SetInitialState", state_tbl)
end

---@param obj userdata TTS object with a per-model script
---@param name string Condition name ("Aura", "Activated", "Mode")
---@param amount integer Amount to modify (0 toggles for non-stackable)
function HudCompat.modify_condition(obj, name, amount)
    obj.call("ModifyCondition", { name = name, amount = amount })
end

---@param obj userdata TTS object with a per-model script
---@param amount integer Aura value change
function HudCompat.modify_aura(obj, amount)
    obj.call("ModifyAura", { amount = amount })
end

---@param obj userdata TTS object with a per-model script
---@param amount integer Move range change
function HudCompat.modify_move_range(obj, amount)
    obj.call("ModifyMoveRange", { amount = amount })
end

-- =========================================================
-- Absolute health: read the model, converge it onto State
-- =========================================================
--
-- WHY THIS EXISTS. Everything above is a DELTA. Nothing in the engine has
-- ever written a standee an absolute health value or read one back, so every
-- push is fire-and-forget and there is no code path anywhere that can bring a
-- diverged bar back into agreement with State.units[id].health. One lost or
-- one extra delta is therefore PERMANENT, and silent — which is exactly what
-- an S24 live session hit: a deployed unit whose engine health went 18 -> 14
-- while its model still read 18/18, with nothing in the log to say why.
--
-- The engine cannot even see the divergence, and the ways to acquire one are
-- ordinary, not exotic:
--   * unit.guid does not resolve at the instant of the push. Combat's tail
--     (combat.lua, _after_lethal) skips the sync with no trace when
--     getObjectFromGUID comes back nil. Spells._deploy_unit mints a synthetic
--     "guid_<uid>" and Spells._claim_summoned_standee overwrites it with a
--     real standee GUID a frame or two later — so a summon is unresolvable
--     until its claim lands, and stays unresolvable forever if the claim
--     fails. A claim that bound a stale GUID looks identical.
--   * a player clicks the HP bar. The mod ships the bar with
--     onClick='UI_ModifyHealth', so a click mutates the model's own
--     state.health.current behind the engine's back (ModIntegrity check 2).
--   * ModifyMaxHealth double-bump on the 390-of-468 unpatched standee
--     scripts (ModIntegrity check 1).
--   * a claimed standee is a DIFFERENT card's model, or a previous
--     occupant's, and starts from that card's numbers.
--
-- The read makes all of that recoverable. `onSave` is a file-scope global in
-- the model script closing over its own `state`, so obj.call("onSave") hands
-- back that model's JSON synchronously — see this file's header, and note the
-- contrast with UI.getAttribute, which lags a frame
-- (feedback_tts_ui_getattribute_lag) and could not be used for this.

---Health values the model itself is currently holding.
---
---Diagnostic-grade and non-throwing: any object may be handed in, including
---a Card, a husk, or a stale wrapper whose method fields are gone.
---@param obj userdata TTS object
---@return integer|nil current Model's own state.health.current, nil if unreadable
---@return integer|nil max Model's own state.health.max
function HudCompat.read_health(obj)
    if not obj or not obj.call or not JSON or not JSON.decode then
        return nil
    end
    -- {f()} capture, not a bare assignment: obj.call on an object with no
    -- such function returns ZERO values, which MoonSharp reports as `void` —
    -- a value that survives assignment but errors on tostring() and does not
    -- compare as nil (feedback_moonsharp_zero_return_void). Packing turns it
    -- into an empty table, i.e. an honest nil at [1].
    --
    -- Not spec-provable, and deliberately kept anyway: PUC Lua (busted) hands
    -- back a real nil here, so removing the capture leaves every test green.
    -- Only MoonSharp produces the void sentinel, and only in TTS.
    local ok, packed = pcall(function()
        return { obj.call("onSave") }
    end)
    if not ok or type(packed) ~= "table" then
        return nil
    end
    local raw = packed[1]
    if type(raw) ~= "string" or raw == "" then
        return nil
    end
    local ok_decode, decoded = pcall(JSON.decode, raw)
    if not ok_decode or type(decoded) ~= "table" then
        return nil
    end
    local state = decoded.state
    if type(state) ~= "table" or type(state.health) ~= "table" then
        return nil
    end
    local current, max = state.health.current, state.health.max
    if type(current) ~= "number" or type(max) ~= "number" then
        return nil
    end
    return current, max
end

-- Floor delta for the blind path. Same value reset_health uses and for the
-- same reason: ModifyHealth / ModifyMaxHealth clamp at 0 via math.max, so an
-- arbitrarily large negative lands on exactly 0 from ANY starting value,
-- while a "just big enough" delta only works if you already knew the value —
-- which on this path is precisely what you do not.
local ABSOLUTE_FLOOR_DELTA = -9999

---Make the model's HP bar read exactly `current`/`max`.
---
---Idempotent: a model that already agrees is not written at all, so this is
---safe to call at every bind point and in a board-wide resync without
---flickering the bar.
---
---Two paths, and the difference is observability, not correctness:
---  * READABLE — compute the exact corrective deltas. Minimum churn, and the
---    caller learns whether anything actually had to change.
---  * BLIND (read failed: no script, no onSave, a variant that does not
---    serialize health) — floor-and-restore, the idiom reset_health already
---    proves live. It needs no read and lands on target from any starting
---    value. MAX first: on the 390-of-468 unpatched scripts a max write also
---    moves current, so the current pair has to be the one that lands.
---
---The re-read after a max correction is load-bearing for the same reason.
---Computing both deltas from a single read overshoots current by exactly the
---max delta on an unpatched script (12/12 -> target 14/18 would land 20/18).
---Pinned by spec/hud_compat_spec.lua's UNPATCHED case.
---
---CAVEAT, and it is why EffectRegistry._sync_max_health does NOT call this:
---the MAX comparison is only sound on the 78 standees whose ModifyMaxHealth
---writes `state.health.max`. The other 390 keep the displayed max in a
---file-scope `maxHealthMod` that onSave does not serialize, so read_health
---reports the printed base max no matter what the bar says — and this function
---then re-issues the same max delta on every call. Use
---apply_max_health_delta when the caller knows the delta (see its header).
---A read that could see maxHealthMod (obj.getVar) would close this; unverified
---in TTS as of S24.
---
---Guarded terminal (G1). Runs from deploy/claim bind points that sit inside
---decision callbacks; a throw there aborts a game action mid-flight, and
---losing the visual is strictly better. Same posture as set_activated.
---@param obj userdata TTS object with a per-model script
---@param current integer Engine-truth current health
---@param max integer Engine-truth max health
---@return boolean ok False when the object was unusable or TTS faulted
---@return boolean changed True when the model actually had to be written
function HudCompat.set_health(obj, current, max)
    -- Values, not just presence. A caller that passes nil (an un-mapped stat,
    -- a unit table read before it was populated) must fail loudly-in-return
    -- rather than write math.max(0, nil) into a standee.
    if not obj or type(current) ~= "number" or type(max) ~= "number" then
        return false, false
    end
    current = math.max(0, current)
    max = math.max(0, max)

    local changed = false
    local ok = pcall(function()
        local model_current, model_max = HudCompat.read_health(obj)
        if model_current then
            if max ~= model_max then
                HudCompat.modify_max_health(obj, max - model_max)
                changed = true
                local after = HudCompat.read_health(obj)
                model_current = after or model_current
            end
            if current ~= model_current then
                HudCompat.modify_health(obj, current - model_current)
                changed = true
            end
            return
        end
        HudCompat.modify_max_health(obj, ABSOLUTE_FLOOR_DELTA)
        HudCompat.modify_max_health(obj, max)
        HudCompat.modify_health(obj, ABSOLUTE_FLOOR_DELTA)
        HudCompat.modify_health(obj, current)
        changed = true
    end)
    return ok, changed
end

---Re-assert every unit's HP bar from State, and report what it found.
---
---The repair half of the API: State is the single source of truth at runtime,
---so any bar that disagrees is wrong by definition and this walks the board
---putting them right. Mirrors resync_activated_labels — same per-unit pcall
---so one dead wrapper cannot stop the rest of the board.
---
---It is also the MEASUREMENT this module was missing. `unresolved` is the
---count of units with no reachable HP bar; those are exactly the units whose
---damage pushes have been going nowhere, and until now nothing anywhere in the
---engine could name them. Run it from the test bridge after a live sequence to
---find out whether a suspect bar is a lost push (drifted > 0, now repaired) or
---a lost BINDING (unresolved > 0, which no HUD fix can repair — the unit needs
---a real standee GUID).
---
---RESOLVING IS NOT THE TEST — ANSWERING onSave IS. A unit can be bound to an
---object that is not a model at all: Bridge.place_unit binds
---`guid = standee_guid or entry.card_guid or ("guid_" .. uid)`, so a deploy
---with no standee dropped leaves unit.guid pointing at the CARD, and a card
---resolves like anything else. Handing that to set_health took the BLIND
---path, which cannot verify anything and therefore reports changed = true
---unconditionally — so the unit was counted synced + drifted on every run,
---forever, and four no-op deltas were pushed at an object with no health bar.
---A triage run then read "1 bar had drifted and has been repaired" when the
---truth was "1 unit has no model at all", inverting the one question this
---function exists to answer. Stage D's own place_unit gate already refuses to
---touch a card in that case; this is the other half of the same item.
---
---So the probe is the gate: read first, and only units that answer are
---candidates for repair. set_health keeps its blind path for the callers that
---KNOW they hold a model (the deploy/claim bind points) — a diagnostic sweep
---is not one of them.
---@return integer synced Units whose model was reachable and is now correct
---@return integer drifted Of those, how many actually had to be corrected
---@return integer unresolved Units with no readable HP bar: no object, no
---  model script, or a wrapper that faulted
function HudCompat.resync_health()
    if not (State and State.units and getObjectFromGUID) then
        return 0, 0, 0
    end
    local synced, drifted, unresolved = 0, 0, 0
    for _, unit in pairs(State.units) do
        if unit and unit.guid and type(unit.health) == "number" and type(unit.max_health) == "number" then
            local got, obj = pcall(getObjectFromGUID, unit.guid)
            local readable = false
            if got and obj then
                -- read_health guards itself, but it reaches obj.call through a
                -- field access that a genuinely stale wrapper can fault on.
                local ok_read, model_current = pcall(HudCompat.read_health, obj)
                readable = ok_read and model_current ~= nil
            end
            if readable then
                local ok, changed = HudCompat.set_health(obj, unit.health, unit.max_health)
                if ok then
                    synced = synced + 1
                    if changed then
                        drifted = drifted + 1
                    end
                else
                    unresolved = unresolved + 1
                end
            else
                unresolved = unresolved + 1
            end
        end
    end
    return synced, drifted, unresolved
end

---Move the model's max health by an engine-known DELTA, then converge its
---current onto engine truth.
---
---WHY NOT set_health. set_health decides the max correction by comparing
---engine max against the max the MODEL reports, and on 390 of the mod's 468
---standees that number is not the one on the bar. Those scripts never write
---`state.health.max` at all (the assignment is commented out); they accumulate
---a file-scope `maxHealthMod` and SyncHealth renders
---`current .. "/" .. (state.health.max + maxHealthMod)`. onSave serializes
---`state` only, so maxHealthMod is invisible to read_health — the engine can
---read the model's CURRENT back, never its displayed MAX.
---
---A caller that knows the delta does not need to. This applies the delta the
---engine already computed, then re-reads and converges current, which is the
---only number the read can be trusted for. Correct on all three shipped
---variants, in both directions — pinned by spec/effects/registry_spec.lua's
---"_sync_max_health model convergence".
---
---MAX FIRST, ALWAYS. On the 390 the max write also moves current, so the
---current correction has to be the one that lands. The old decrease path wrote
---current first "so the next ModifyMaxHealth doesn't strand current above the
---new cap" — there is no cap: every shipped ModifyHealth body is
---`math.max(0, current + amount)`, a floor and nothing else.
---
---Guarded terminal (G1). Runs from equip/unequip, which are reached from
---decision callbacks, and the engine-side numbers are already committed by the
---time it is called — a throw here would abort a game action over a visual.
---@param obj userdata TTS object with a per-model script
---@param max_delta integer Engine-known change in max health
---@param current integer Engine-truth current health AFTER the change
---@param blind_current_delta integer|nil Delta to apply if the model cannot be
---  read back (no onSave): the best a caller can do without a reference point
---@return boolean ok False when the object was unusable or TTS faulted
function HudCompat.apply_max_health_delta(obj, max_delta, current, blind_current_delta)
    if not obj or type(max_delta) ~= "number" or type(current) ~= "number" then
        return false
    end
    current = math.max(0, current)
    return (
        pcall(function()
            if max_delta ~= 0 then
                HudCompat.modify_max_health(obj, max_delta)
            end
            local model_current = HudCompat.read_health(obj)
            if model_current then
                if current ~= model_current then
                    HudCompat.modify_health(obj, current - model_current)
                end
                return
            end
            if type(blind_current_delta) == "number" and blind_current_delta ~= 0 then
                HudCompat.modify_health(obj, blind_current_delta)
            end
        end)
    )
end

-- =========================================================
-- Engine-painted "ACTIVATED" marker
-- =========================================================
--
-- WHY THE ENGINE PAINTS IT. The per-model RSS_Model script used to render an
-- "Activated" flag icon in its floating HUD. Measured across all 468 standee
-- scripts in the Workshop mod (2026-08-06): 394 no longer emit that icon from
-- HUDConditions(color) — the full-HUD path, and the only mode the engine ever
-- drives. Compact_HUDConditions still emits it on all 468, but only renders
-- when state.conditions.Mode ~= 0, which the engine never sets. The one
-- exhaust signal surviving on all 468 is RefreshBaseColor()'s ~45% white wash
-- of the base colour: a tint, not a label.
--
-- Patching the mod was rejected — a Workshop update reverts every mod-side
-- patch, and 394 standee scripts is a permanent maintenance burden. So the
-- marker is drawn from Global with obj.createButton, the only engine-side way
-- to put text on an object. The model's UI XML is off limits: it belongs to
-- the model script (which drives it with self.UI.setAttributes), and writing
-- it from here would clobber the mod's own HUD.

---Click function bound to the marker button.
---
---Deliberately NOT one of onUnitActivateClick / onUnitTargetClick /
---onSpellTargetClick / onClaimUnitClick / onRelicDisplayClick:
---Bridge.clear_unit_buttons (bridge.lua:4882) removes exactly those five by
---name and runs on every target re-paint, so a marker sharing a name with any
---of them would be swept away by ordinary target-button teardown. Pinned by
---spec/hud_compat_spec.lua's "Bridge.clear_unit_buttons sweeps the Activate
---plate but leaves the marker standing", which drives the real function.
---
---The global itself is a no-op in main.lua next to the other TTS click
---callbacks — TTS needs the bound function to exist before it will attach a
---button, even for a button that is really just a label.
HudCompat.ACTIVATED_LABEL_CLICK_FN = "onActivatedLabelClick"

-- Marker geometry. `position` is in the object's LOCAL space.
--   * y = 2.9 — the engine's own unit plates (Activate / Target / Claim /
--     Select) all sit at y = 2 (bridge.lua:4140). An exhausted enemy is still
--     a legal Target, so both can be on one standee at once; the marker goes a
--     clear step above them. It floats over empty air above the model's head
--     rather than over its body, so it never intercepts the click that picks
--     the standee up.
--   * 700 x 180 at font_size 100 — the action plates are 800 x 300 at
--     font_size 150 for an 8-glyph label, i.e. roughly 0.67 * glyphs *
--     font_size of width. "ACTIVATED" is 9 glyphs → ~600 needed, so 700 fits
--     with margin while staying visibly smaller than an action plate: it reads
--     as a tag, not as a control.
--   * Dark plate + amber text stays legible over either player's base colour,
--     which the model's own RefreshBaseColor() has already washed ~45% white.
local ACTIVATED_LABEL = {
    label = "ACTIVATED",
    position = { 0, 2.9, 0 },
    width = 700,
    height = 180,
    font_size = 100,
    color = { 0.12, 0.12, 0.14, 0.85 },
    font_color = { 1, 0.78, 0.25 },
    tooltip = "This unit has already activated this round",
}

-- S193 (6.3): the same plate on the unit that is still mid-activation. Its
-- 10 glyphs need ~670 of width at font_size 100, so it is a little wider.
local ACTIVATING_LABEL = {
    label = "ACTIVATING",
    width = 780,
    tooltip = "This unit is activating now",
}

---S193 (5.1): what this module last painted on each standee, by GUID:
---"activating", "activated", or false (known clear). A MISSING entry means
---unknown (never touched since the last load or resync), which sweeps.
---
---WHY. On a round-ending End Activation the marker is cleared twice in ONE
---frame: Actions.end_activation, then Phases._do_refresh. TTS removes a button
---at the end of the frame, so the second clear's getButtons still listed the
---first clear's button and its removeButton named an index that was already
---gone: "<removeButton>: Could not find matching button index" in the log on
---every round end (TTS logs it; it does not throw, so the pcall never hid it).
---A standee known to be clear is now left alone, and a repaint of the same
---kind is skipped, so the buttons are touched only when the marker changes.
---resync_activated_labels forgets everything first and sweeps every standee.
HudCompat._labelled = {}

---Owner fix 2026-12-08: the standees whose marker is held off because an
---engine click button (Activate / Target / Melee / Ranged / Claim, painted by
---Bridge's unit-button painters) sits on them, by the same key as
---HudCompat._labelled. The marker floats at y = 2.9 straight above those
---buttons (y = 2) at the same x and z, so from a top-down camera it covered
---them: a click on the middle of a Target landed on the do-nothing marker.
---While a key is here every paint is recorded in HudCompat._label_wanted
---instead of drawn; HudCompat.show_label paints the last one recorded.
HudCompat._label_hidden = {}

---The paint each held-off standee would carry now: { activated, activating }
---(set_activated's own arguments, so `activating` nil still decides from
---State.current_activation at the time it is finally painted).
HudCompat._label_wanted = {}

---S193 review R-RG2: forget every tracked marker (a new game, the manual
---hand-over: Setup.reset_logical_state). Every standee then reads unknown, so
---its next paint sweeps it first.
function HudCompat.reset_labels()
    HudCompat._labelled = {}
    HudCompat._label_hidden = {}
    HudCompat._label_wanted = {}
end

---The tracker key for a standee: its GUID, or the object itself when it has
---no getGUID (spec stand-ins). Never raises.
---@param obj userdata|table
---@return any key
local function _label_key(obj)
    if obj.getGUID then
        local ok, guid = pcall(obj.getGUID)
        if ok and guid then
            return guid
        end
    end
    return obj
end

---Is `obj` the standee of the unit in State.current_activation?
---@param key any _label_key(obj)
---@return boolean
local function _is_current_activation(key)
    local act = State and State.current_activation
    local unit = act and act.unit_id and State.units and State.units[act.unit_id]
    return (unit ~= nil and unit.guid ~= nil and unit.guid == key)
end

---Remove every marker this module has painted on `obj`.
---
---DESCENDING index order is mandatory: removeButton renumbers the buttons that
---follow the removed one, so an ascending loop skips whichever entry slides
---into the freed slot. Bridge.clear_unit_buttons loops `#buttons, 1, -1` for
---exactly this reason (bridge.lua:4889).
---
---Runs before a paint whenever the standee may carry a marker (S193: not when
---HudCompat._labelled knows it is clear). set_activated is called repeatedly with the same
---value — Phases._do_refresh clears every unit each round, and a claimed
---standee may be a defeated unit's model — so without this a "true" paint
---would stack a second label each time. That is the createButton mirror of the
---ModifyCondition overflow trap documented below.
---@param obj userdata TTS object
local function _remove_activated_labels(obj)
    -- Nil-checked, not type-checked: a stale userdata wrapper is truthy but
    -- hands back nil method fields (the CLR NRE that bypasses pcall when the
    -- method is called directly — see bridge.lua's discovery paths).
    if not obj.getButtons or not obj.removeButton then
        return
    end
    local buttons = obj.getButtons()
    if not buttons then
        return
    end
    for i = #buttons, 1, -1 do
        local b = buttons[i]
        if b and b.click_function == HudCompat.ACTIVATED_LABEL_CLICK_FN then
            obj.removeButton(b.index)
        end
    end
end

---Paint (or clear) the engine's activated marker on one standee.
---
---Guarded end to end and never raises. set_activated runs from inside
---continuation drains (Combat.process_defeat) and from decision callbacks,
---where a throw would abort the game action mid-flight; house style is
---_sync_claimed_standee_hud (effects/skills.lua:1455) — pcall the whole block
---and treat failure as "the model keeps whatever it had".
---
---S193: the buttons are touched only when the marker CHANGES (see
---HudCompat._labelled), and the unit being activated wears ACTIVATING.
---@param obj userdata TTS object
---@param activated boolean Whether to show the marker
---@param activating boolean|nil true/false names the plate; nil decides from
---  State.current_activation (the begin path paints before it opens one, so
---  it must say true itself)
---@return boolean ok False when a TTS call faulted (diagnostics / tests)
function HudCompat._paint_activated_label(obj, activated, activating)
    if not obj then
        return false
    end
    local ok = pcall(function()
        local key = _label_key(obj)
        -- Owner fix 2026-12-08: held off under an engine click button --
        -- remember the paint, draw nothing (HudCompat.show_label draws it).
        if HudCompat._label_hidden[key] then
            HudCompat._label_wanted[key] = { activated = activated and true or false, activating = activating }
            return
        end
        local want = false
        if activated then
            if activating == nil then
                activating = _is_current_activation(key)
            end
            want = activating and "activating" or "activated"
        end
        local had = HudCompat._labelled[key]
        if had == want then
            return
        end
        -- Unknown (nil) or a marker of ours: sweep. Known clear: nothing to
        -- remove, and reading getButtons in the frame of an earlier removal is
        -- exactly what raised 5.1.
        if had ~= false then
            _remove_activated_labels(obj)
        end
        HudCompat._labelled[key] = false
        if not want or not obj.createButton then
            return
        end
        local plate = (want == "activating") and ACTIVATING_LABEL or ACTIVATED_LABEL
        obj.createButton({
            click_function = HudCompat.ACTIVATED_LABEL_CLICK_FN,
            function_owner = Global,
            label = plate.label,
            position = ACTIVATED_LABEL.position,
            -- S99 F2: turned for the seat that reads it (bridge.lua).
            rotation = (Bridge and Bridge.button_facing) and Bridge.button_facing(obj) or { 0, 0, 0 },
            width = plate.width or ACTIVATED_LABEL.width,
            height = ACTIVATED_LABEL.height,
            font_size = ACTIVATED_LABEL.font_size,
            color = ACTIVATED_LABEL.color,
            font_color = ACTIVATED_LABEL.font_color,
            tooltip = plate.tooltip,
        })
        HudCompat._labelled[key] = want
    end)
    return ok
end

---The paint a standee carries now, as set_activated arguments: what this
---module last drew on it, or -- unknown (never painted since a load) -- the
---unit's State (`exhausted`, the plate decided from State.current_activation),
---which is what resync_activated_labels would paint.
---@param key any _label_key(obj)
---@return table { activated, activating }
local function _label_now(key)
    local had = HudCompat._labelled[key]
    if had == "activating" then
        return { activated = true, activating = true }
    elseif had == "activated" then
        return { activated = true, activating = false }
    elseif had == false then
        return { activated = false }
    end
    for _, unit in pairs((State and State.units) or {}) do
        if unit and unit.guid ~= nil and unit.guid == key then
            return { activated = unit.exhausted and true or false, activating = nil }
        end
    end
    return { activated = false }
end

---Owner fix 2026-12-08: hold the marker off `obj` while an engine click
---button is on it (Bridge's unit-button painters call this after painting
---one). The marker is taken off now; every later paint is recorded instead of
---drawn until HudCompat.show_label. A standee already held off is left alone
---(no button read: a repaint of the same prompt touches nothing). Never raises.
---@param obj userdata|table
---@return boolean ok
function HudCompat.hide_label(obj)
    if not obj then
        return false
    end
    return pcall(function()
        local key = _label_key(obj)
        if HudCompat._label_hidden[key] then
            return
        end
        local now = _label_now(key)
        HudCompat._paint_activated_label(obj, false, false)
        HudCompat._label_hidden[key] = true
        HudCompat._label_wanted[key] = now
    end)
end

---Owner fix 2026-12-08: the click buttons are off `obj` again -- paint the
---marker it would carry now (the last paint recorded while it was held off).
---A standee that was not held off is left alone. Never raises.
---@param obj userdata|table
---@return boolean ok
function HudCompat.show_label(obj)
    if not obj then
        return false
    end
    return pcall(function()
        local key = _label_key(obj)
        if not HudCompat._label_hidden[key] then
            return
        end
        local w = HudCompat._label_wanted[key] or { activated = false }
        HudCompat._label_hidden[key] = nil
        HudCompat._label_wanted[key] = nil
        HudCompat._paint_activated_label(obj, w.activated, w.activating)
    end)
end

---Owner fix 2026-12-08: forget a held-off standee whose object is gone (no
---paint: there is nothing to draw on).
---@param key any a standee GUID
function HudCompat.forget_label(key)
    if key ~= nil then
        HudCompat._label_hidden[key] = nil
        HudCompat._label_wanted[key] = nil
    end
end

-- Set the model's Activated flag to an ABSOLUTE value, idempotently, and
-- paint the engine's own marker to match.
--
-- ModifyCondition is a delta API with two traps (both verified live against
-- the Workshop model script on 2026-08-03):
--   * amount == 0 is the TOGGLE branch (v = max(0, 1 - v)), so the obvious
--     "amount = 0 means off" turns a clear model ON.
--   * amount == 1 on a model already at 1 overflows to 2, and the model's
--     Activated branch forces anything that isn't exactly 1 back to 0 — the
--     standee then renders un-activated while the engine holds exhausted=true.
-- A large negative first is safe: it is clamped at 0 by max(0, v + amount) and
-- never reaches the toggle branch, so both directions are idempotent.
---Returns whether BOTH halves landed — the engine marker and the mod-side flag.
---Nothing in the engine has to read it, and most callers don't, but swallowing a
---fault silently is how an exhausted unit ends up rendering as ready with no
---trace at all. resync_activated_labels counts only full successes so its
---return value stays a real diagnostic rather than a loop counter.
---@param obj userdata TTS object with a per-model script
---@param activated boolean Whether the unit is activated (exhausted)
---@param activating boolean|nil S193 (6.3): true when this unit is the one
---  being activated (ACTIVATING plate); nil decides from State.current_activation
---@return boolean ok True only if the marker AND the mod-side flag were written
function HudCompat.set_activated(obj, activated, activating)
    -- Marker first, and independently guarded. Ordering is what gets both
    -- halves through a partial failure: a faulting createButton cannot cost us
    -- the mod-side flag below (the pcall swallows it and execution continues),
    -- and an obj.call that throws on a stale wrapper cannot cost us the marker,
    -- because by then it is already painted. Both halves are pinned by
    -- spec/hud_compat_spec.lua — moving this line below the obj.calls turns the
    -- second one red.
    --
    -- The ModifyCondition pair is guarded HERE rather than at the call sites,
    -- because only 4 of the 14 sites pcall this function: actions.lua:311,
    -- effects/skills.lua:1459, effects/spells.lua's Spells._release_unit_model,
    -- and resync_activated_labels below. The other ten call it straight —
    -- actions.lua:161, combat.lua:1023, phases.lua:5271,
    -- effects/templates.lua:1104/1441/1737, effects/spells.lua:834/901,
    -- effects/spells_swift.lua:218, effects/skills.lua:852 — and the bare ones
    -- are the dangerous ones: combat.lua:1023 runs inside process_defeat, which
    -- is async and reached from a continuations drain; templates.lua:1104/1737
    -- run inside Persist / Distract decision callbacks; phases.lua:5271 is the
    -- round-refresh loop, where one dead wrapper would stop every LATER unit
    -- from being refreshed. Those are the "a throw here freezes the turn" shapes
    -- this engine has already been bitten by. This is a guarded terminal (G1):
    -- set_activated has no return contract and no caller reads a result, so
    -- swallowing is safe and losing the visual is strictly better than
    -- propagating into whatever was mid-flight.
    --
    -- Caveat worth keeping: a CLR NRE raised by genuinely stale userdata can
    -- bypass Lua pcall entirely (see the project memory note). This covers the
    -- ordinary-error case, not that one. Cache GUIDs, not userdata.
    local painted = HudCompat._paint_activated_label(obj, activated and true or false, activating)

    local flagged = pcall(function()
        obj.call("ModifyCondition", { name = "Activated", amount = -99 })
        if activated then
            obj.call("ModifyCondition", { name = "Activated", amount = 1 })
        end
    end)

    return painted and flagged
end

---Re-assert every unit's activated marker from State after a load.
---
---Buttons created with obj.createButton are saved with the OBJECT, while
---`exhausted` comes back from Global's saved_data via State.deserialize — two
---independent restore paths that can disagree. A save written by a build
---predating this marker restores exhausted units with no label at all; a
---Global re-push re-runs onLoad against a saved_data string that may be older
---than what is on the table; a mod re-download replaces the models outright.
---Nothing else on the load path re-paints, so a stale label would sit on a
---refreshed unit — claiming it has activated — until its next activation.
---
---Drives the full set_activated funnel rather than the label alone: the
---mod-side Activated flag is stale in exactly the same situations, and
---re-asserting it is idempotent by construction (see above). Per-unit pcall,
---so one dead wrapper cannot stop the rest of the board from re-syncing.
---@return integer count Units whose marker was re-asserted (diagnostics / tests)
function HudCompat.resync_activated_labels()
    if not (State and State.units and getObjectFromGUID) then
        return 0
    end
    -- S193 (5.1): rebuild from the table, not from memory. After a load the
    -- saved standees carry whatever buttons they were saved with, so every
    -- standee is swept once here.
    HudCompat._labelled = {}
    local count = 0
    for _, unit in pairs(State.units) do
        if unit and unit.guid then
            local ok, obj = pcall(getObjectFromGUID, unit.guid)
            if ok and obj then
                -- Count only a FULL re-assert. set_activated guards its own
                -- mod-side write, so the pcall alone would now succeed even for
                -- a standee whose obj.call is dead — turning this counter into
                -- "units visited" instead of "units re-synced".
                local called, resynced = pcall(HudCompat.set_activated, obj, unit.exhausted and true or false)
                if called and resynced then
                    count = count + 1
                end
            end
        end
    end
    return count
end
