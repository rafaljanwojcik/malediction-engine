-- Engagement: track engaged unit pairs, provide retaliation identification.
-- Depends on: Config, State, Movement / Bridge (for the rim distance).
--
-- S123 (owner ruling 2026-11-15): engagement needs LINE OF EFFECT again.
-- July 2026 RB p11: "Nearby enemy units (within 1") and line of effect (LoE)
-- are considered engaged in melee combat." The pair predicate is
-- Movement.is_nearby (distance, then Movement.units_in_loe -- symmetric, from
-- either centre to ANY point of the other base, tall terrain only). Two bases
-- within 1" across a tall wall are not engaged: no free hit, a legal
-- reinforcement anchor, a legal relic claim, no Dire / Draining Presence.
--
-- History: S64 (CA-23, G32) had made engagement distance-only on the January
-- glossary ("Engaged: Within 1" of an enemy"); before S64 it traced LoE
-- between the two CENTRES only, so a corner or a thin post broke engagement.
-- The S123 form keeps S64's any-point-of-the-base reach.
--
-- Cost: the LoE trace runs only for enemy pairs already within 1", once per
-- pair per update. Clear centre line = 1 terrain trace; blocked = up to
-- 2 x (1 + 32 rim samples). No physics ray (Terrain regions only), and the
-- terrain probe cache (Geometry.probe_footprint) is not read on this path.

Engagement = {}
Engagement._engaged_pairs = {}

-- S186 fix round (review M4c): a QUIET section. A query (the agent's view, its option list, the mod's
-- /query) puts units on trial points and recomputes engagement to read it; before this, the last recompute
-- stayed -- e.g. in the deploy phase, where the engine itself recomputes only when the action phase starts,
-- one view rebuilt the pairs from the freshly placed units and fired on_engagement_changed: a query that
-- changed the game. Inside a quiet section Engagement.update fires no event, and quiet_end puts the pairs
-- back as they were at quiet_begin. Nested sections count (a local depth: no new module field).
local quiet_depth = 0

---Open a quiet section; returns the pairs to give back to Engagement.quiet_end.
---@return table
function Engagement.quiet_begin()
    quiet_depth = quiet_depth + 1
    return Engagement._engaged_pairs
end

---S186 cover round (verify m2): close every quiet section left open. Called only where none can be open --
---the outside entry points of the agent's view (the mod's sink and /query, the console bridge, the mirror host),
---before they call in -- so a section a CLR exception cut short (TTS: the exception unwinds past the pcall that
---closes it) silences on_engagement_changed only until the next outside call, not until the next game.
function Engagement.quiet_heal()
    quiet_depth = 0
end

---Close a quiet section opened by Engagement.quiet_begin, putting `saved` (its return) back.
---@param saved table|nil
function Engagement.quiet_end(saved)
    if quiet_depth > 0 then
        quiet_depth = quiet_depth - 1
    end
    if type(saved) == "table" then
        Engagement._engaged_pairs = saved
    end
end

-- =========================================================
-- Internal helpers
-- =========================================================

---Create a canonical pair key (sorted so order doesn't matter).
---@param id_a string
---@param id_b string
---@return string
local function _pair_key(id_a, id_b)
    if id_a < id_b then
        return id_a .. "|" .. id_b
    end
    return id_b .. "|" .. id_a
end

-- =========================================================
-- Core engagement calculation
-- =========================================================

---Recalculate all engaged pairs from current unit positions.
---Two units are engaged when: they are enemies, within engagement range
---(rim-to-rim) AND in line of effect -- Movement.is_nearby (S123).
---Fires on_engagement_changed event if pairs changed.
function Engagement.update()
    local old_pairs = Engagement._engaged_pairs
    local new_pairs = {}

    local unit_ids = {}
    for uid, _ in pairs(State.units) do
        table.insert(unit_ids, uid)
    end
    table.sort(unit_ids)

    for i = 1, #unit_ids do
        for j = i + 1, #unit_ids do
            local id_a = unit_ids[i]
            local id_b = unit_ids[j]
            local ua = State.units[id_a]
            local ub = State.units[id_b]

            -- Must be enemies
            if ua.owner ~= ub.owner then
                -- Rim-to-rim engagement range so larger bases engage at the
                -- edge of their model, not from the pin, plus line of effect
                -- (S123): Movement.is_nearby. A spec that stubs Movement
                -- without it keeps the bare distance reading.
                local engaged
                if Movement.is_nearby then
                    engaged = Movement.is_nearby(id_a, id_b)
                elseif Bridge and Bridge.within_rim then
                    engaged = Bridge.within_rim(id_a, id_b, Config.ENGAGEMENT_RANGE)
                else
                    engaged = Movement.distance(ua.position, ub.position) <= Movement.to_tts(Config.ENGAGEMENT_RANGE)
                end
                if engaged then
                    local key = _pair_key(id_a, id_b)
                    new_pairs[key] = { id_a, id_b }
                end
            end
        end
    end

    -- Detect changes
    local added = {}
    local removed = {}
    for key, pair in pairs(new_pairs) do
        if not old_pairs[key] then
            table.insert(added, pair)
        end
    end
    for key, pair in pairs(old_pairs) do
        if not new_pairs[key] then
            table.insert(removed, pair)
        end
    end

    Engagement._engaged_pairs = new_pairs

    -- Fire event if anything changed (never inside a quiet section: a query's recompute is no game event)
    if quiet_depth == 0 and (#added > 0 or #removed > 0) then
        Events.fire("on_engagement_changed", { added = added, removed = removed })
    end
end

-- =========================================================
-- Queries
-- =========================================================

---Check if a unit is engaged with any enemy.
---@param unit_id string
---@return boolean
function Engagement.is_engaged(unit_id)
    for _, pair in pairs(Engagement._engaged_pairs) do
        if pair[1] == unit_id or pair[2] == unit_id then
            return true
        end
    end
    return false
end

---Check if two specific units are engaged with each other.
---@param unit_id1 string
---@param unit_id2 string
---@return boolean
function Engagement.is_engaged_with(unit_id1, unit_id2)
    local key = _pair_key(unit_id1, unit_id2)
    return Engagement._engaged_pairs[key] ~= nil
end

---Get all units engaged with a given unit.
---@param unit_id string
---@return string[] Array of unit IDs
function Engagement.get_engaged_enemies(unit_id)
    local enemies = {}
    for _, pair in pairs(Engagement._engaged_pairs) do
        if pair[1] == unit_id then
            table.insert(enemies, pair[2])
        elseif pair[2] == unit_id then
            table.insert(enemies, pair[1])
        end
    end
    table.sort(enemies)
    return enemies
end

-- =========================================================
-- Retaliation identification
-- =========================================================

--- Action types that provoke retaliation from engaged enemies.
--- `skill` (S52 CA-25): an APSkills.DEFINITIONS entry with
--- `provokes_retaliation` (Heal / Curse / Pray / Teleport / Reforge /
--- Necromancy / Call Spellbound) -- game_rules §6.6 "specific ability/action
--- that states it provokes retaliation". Before S52 it was missing here, so
--- APSkills.use_skill / use_skill_from_grant asked and always got `{}`.
local _retaliation_actions = {
    move = true,
    charge = true,
    ranged_attack = true,
    skill = true,
}

---Get units that can retaliate against an acting unit.
---@param acting_unit_id string The unit performing the action
---@param action_type string "move", "charge", "ranged_attack", "skill" provoke;
---  anything else ("shift", "forced_movement", ...) returns {}
---@return string[] retaliators Array of unit IDs that can retaliate
function Engagement.get_retaliators(acting_unit_id, action_type)
    if not _retaliation_actions[action_type] then
        return {}
    end

    -- Nimble: "This unit can move without provoking retaliation."
    -- S139 (owner, 2026-11-16): a charge's first part is movement, so Nimble
    -- covers it too ("It doesnt take free hit, charge first part is still
    -- movement"); overrides R-S52-3. Ranged attacks and provoking skills
    -- still provoke.
    if
        (action_type == "move" or action_type == "charge")
        and EffectRegistry
        and EffectRegistry.has_skill(acting_unit_id, "Nimble")
    then
        return {}
    end

    -- Boots of Celerity ability_text: no retaliation on any action.
    -- The relic grants Dash skill; we check for an "NoRetaliation" flag
    -- OR check the unit has the relic equipped. For now, implemented as
    -- a registered "NoRetaliation" synthetic skill (set during relic equip).
    -- Fallback: check unit attachments for Boots of Celerity.
    if EffectRegistry and EffectRegistry.has_skill(acting_unit_id, "NoRetaliation") then
        return {}
    end
    local unit = State.units[acting_unit_id]
    if unit and unit.attachments then
        for _, att_name in ipairs(unit.attachments) do
            if att_name == "Boots of Celerity" then
                return {}
            end
        end
    end

    -- S52 CA-27: a free hit IS a melee attack (§6.3 / §6.6), so only an engaged
    -- enemy that could melee the acting unit is offered one. Engaged units are
    -- always within reach, so the terms of validate_melee_attack that bite here
    -- are Ranged Only, a null melee stat (§5: a null stat "cannot declare
    -- actions using that stat") and line of effect. Since S123 an enemy across
    -- a tall wall is not engaged at all; the melee check's own LoE term (from
    -- the RETALIATOR's centre) still bites on the rare pair whose only clear
    -- line runs the other way (units_in_loe is symmetric).
    -- Guarded so this file still loads in specs that do not require
    -- combat.lua. NOT applied inside
    -- Combat.resolve_retaliation: a ranged Counterattack / Riposte resolves
    -- there too (effects/templates.lua) and must keep its reach.
    local engaged = Engagement.get_engaged_enemies(acting_unit_id)
    -- S257 (owner, 2026-12-16): a unit controlled through Entrap the Mind
    -- draws no free hit from its real owner's units (S259: the shared
    -- State.is_real_owner_unit_of_controlled, also Overwatch / Counterattack).
    if unit and unit._entrapped_true_owner ~= nil then
        local kept = {}
        for _, rid in ipairs(engaged) do
            if not State.is_real_owner_unit_of_controlled(rid, unit) then
                table.insert(kept, rid)
            end
        end
        engaged = kept
    end
    if not (Combat and Combat.validate_melee_attack) then
        return engaged
    end
    local eligible = {}
    for _, rid in ipairs(engaged) do
        if Combat.validate_melee_attack(rid, acting_unit_id).valid then
            table.insert(eligible, rid)
        end
    end
    return eligible
end

---Check retaliation for an action, returning retaliators and proceed flag.
---@param acting_unit_id string
---@param action_type string
---@return table {retaliators=string[], has_retaliators=bool}
function Engagement.check_retaliation(acting_unit_id, action_type)
    local retaliators = Engagement.get_retaliators(acting_unit_id, action_type)
    return {
        retaliators = retaliators,
        has_retaliators = #retaliators > 0,
    }
end

-- =========================================================
-- Reset (for testing)
-- =========================================================

---Clear all engagement state.
function Engagement.reset()
    quiet_depth = 0
    Engagement._engaged_pairs = {}
end
