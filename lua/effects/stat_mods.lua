-- StatMods: declarative stat modifier pipeline for the Malediction engine.
-- Depends on: Config, State, Events, Movement, Engagement, EffectRegistry.
-- Phase 2D-1: Tier A data-driven skills — no per-card handler code.

StatMods = {}

-- =========================================================
-- Stat modifier definitions
-- =========================================================
-- skill_name -> array of {stat, per_level, condition}
-- per_level=true means modifier = effect.level; otherwise use fixed value.
-- pow_mod is a virtual stat (base=0) applied in Combat.resolve_attack.

StatMods.DEFINITIONS = {
    -- Pure stat mods (always active)
    ["Power"] = {
        { stat = "pow_mod", per_level = true },
    },
    ["Defense"] = {
        { stat = "def", per_level = true },
    },
    ["Speed"] = {
        { stat = "spd", per_level = true },
    },
    ["Accuracy"] = {
        { stat = "acc", per_level = true },
    },
    ["Max Health"] = {
        { stat = "hp", per_level = true },
    },
    ["Range"] = {
        { stat = "rng", per_level = true },
    },

    -- Combat-context stat mods (condition on attack type)
    ["Melee Expert"] = {
        { stat = "pow_mod", per_level = true, condition = "melee_attack" },
    },
    ["Ranged Expert"] = {
        { stat = "pow_mod", per_level = true, condition = "ranged_attack" },
    },
    ["Deadly Shot"] = {
        { stat = "pow_mod", per_level = true, condition = "ranged_half_range" },
    },
    ["Ironclad"] = {
        { stat = "def", per_level = true, condition = "defending_ranged" },
    },

    -- Conditional stat mods (game-state condition)
    ["Ambush"] = {
        { stat = "pow_mod", per_level = true, condition = "target_refreshed" },
    },
    ["Berserk"] = {
        { stat = "pow_mod", per_level = true, condition = "own_half_hp" },
    },
    -- S212 (Mad Jonru stage 2, Abyssal Hybrid): "While this unit's health is
    -- greater than half its HP, it gets +N POW" -- Berserk's complement.
    ["Invigorated"] = {
        { stat = "pow_mod", per_level = true, condition = "own_above_half_hp" },
    },
    ["Swarm"] = {
        { stat = "pow_mod", per_level = true, condition = "target_engaged_ally" },
    },
    ["Spell Strike"] = {
        { stat = "pow_mod", per_level = true, condition = "spell_played_this_activation" },
    },

    -- S75 (P1): counted stat mods -- the value is read live from game state by
    -- a StatMods.AMOUNTS function at every compute (never cached), so it
    -- follows the discard / the attachments as they change.
    -- "+X Accuracy, X = spells in your discard pile" (S211, Mad Jonru stage 0:
    -- the card face prints the Accuracy icon; S75 to S210 read it as +X RNG).
    ["Arcane Precision"] = {
        { stat = "acc", amount = "spells_in_owner_discard" },
    },
    -- "+1 POW for each attachment equipped": POW is pow_mod (R-S52-5 -- once
    -- on a hit, a graze and a crit; never added to both printed pows).
    ["Expertise"] = {
        { stat = "pow_mod", amount = "equipped_attachments" },
    },

    -- S75 (P1): an aura that GRANTS a named skill. "Other allies within 6
    -- inches gain Swarm 1": every other ally of the bearer within 6" (rim to
    -- rim, Movement.is_within) has Swarm 1's modifier applied under the NAME
    -- "Swarm" -- so an ally's own Swarm (or a second aura) folds by G34, the
    -- highest -- and only when Swarm's own condition holds for that ally.
    ["Aura of Swarm"] = {
        {
            stat = "pow_mod",
            aura = { range = 6, target = "other_allies" },
            grants = "Swarm",
            value = 1,
            condition = "target_engaged_ally",
        },
    },
}

-- =========================================================
-- Counted amounts (S75)
-- =========================================================
-- Each function receives (payload, effect) and returns the modifier. The unit
-- whose stat is computed is payload.unit_id (the bearer, for a non-aura def).

StatMods.AMOUNTS = {
    ---Channel + swift cards in the discard of the unit's OWNER (its
    ---controller): "your discard pile". Unknown names count 0.
    ---Ruling (S75 F2): under Entrap the Mind this reads the CONTROLLER's
    ---discard -- unit.owner is the current owner, the controlling seat.
    spells_in_owner_discard = function(payload)
        local unit = State.units[payload.unit_id]
        local seat = unit and State.players and State.players[unit.owner]
        if not seat or type(seat.discard) ~= "table" then
            return 0
        end
        local n = 0
        for _, name in ipairs(seat.discard) do
            local card = CARD_DB and CARD_DB[name]
            if card and (card.card_type == "channel" or card.card_type == "swift") then
                n = n + 1
            end
        end
        return n
    end,

    ---Equipped attachments, items AND relics (game_rules section 2.4: a
    ---relic is an attachment subtype). An empty / non-string slot is not one.
    equipped_attachments = function(payload)
        local unit = State.units[payload.unit_id]
        if not unit or type(unit.attachments) ~= "table" then
            return 0
        end
        local n = 0
        for _, name in ipairs(unit.attachments) do
            if type(name) == "string" and name ~= "" then
                n = n + 1
            end
        end
        return n
    end,
}

-- =========================================================
-- Condition evaluators
-- =========================================================
-- Each function receives the on_compute_stat payload:
--   {unit_id, stat_name, base, value, context}
-- context = {attack_type?, attacker_id?, defender_id?}

---Berserk / Invigorated: is the unit at or below half its HP (health <=
---floor(max_health / 2)) or above it? S126: under Spirit Master the condition
---reads the SPIRIT that attacks (skills.lua forwards the master's pow_mod with
---`context.proxy_id`). July 2026 FAQ p32, SPIRIT MASTER + BERSERK: a master
---below half HP on a Spirit above half -- "does that other Spirit gain the
---increase in [POW] from Berserk? A: No."; a master above half on a Spirit
---below half -- "A: Yes." (S212: Invigorated reads the same unit.)
---@param payload table on_compute_stat payload
---@return string|nil "at_or_below" | "above", nil for no unit
function StatMods.half_hp_state(payload)
    local unit = State.units[payload.unit_id]
    local ctx = payload.context
    if ctx and ctx.proxy_id and ctx.attacker_id == payload.unit_id and State.units[ctx.proxy_id] then
        unit = State.units[ctx.proxy_id]
    end
    if not unit then
        return nil
    end
    if unit.health <= math.floor(unit.max_health / 2) then
        return "at_or_below"
    end
    return "above"
end

StatMods.CONDITIONS = {
    melee_attack = function(payload)
        return payload.context
            and payload.context.attack_type == "melee"
            and payload.context.attacker_id == payload.unit_id
    end,

    ranged_attack = function(payload)
        return payload.context
            and payload.context.attack_type == "ranged"
            and payload.context.attacker_id == payload.unit_id
    end,

    ranged_half_range = function(payload)
        if not payload.context or payload.context.attack_type ~= "ranged" then
            return false
        end
        if payload.context.attacker_id ~= payload.unit_id then
            return false
        end
        local attacker = State.units[payload.unit_id]
        local defender_id = payload.context.defender_id
        if not attacker or not defender_id then
            return false
        end
        -- S53: the EFFECTIVE rng (a Range bow on a printed-0 unit counts; a
        -- printed-null rng reads 0). This runs inside on_compute_stat for
        -- pow_mod; the nested fire is for "rng", whose handlers never consult
        -- this condition, so it cannot recurse.
        local rng = Combat.effective_stat(payload.unit_id, "rng")
        if rng <= 0 then
            return false
        end
        return Movement.is_within(payload.unit_id, defender_id, rng / 2)
    end,

    defending_ranged = function(payload)
        return payload.context
            and payload.context.attack_type == "ranged"
            and payload.context.defender_id == payload.unit_id
    end,

    target_refreshed = function(payload)
        if not payload.context or payload.context.attacker_id ~= payload.unit_id then
            return false
        end
        local target_id = payload.context.defender_id
        if not target_id then
            return false
        end
        local target = State.units[target_id]
        return target ~= nil and not target.exhausted
    end,

    own_half_hp = function(payload)
        return StatMods.half_hp_state(payload) == "at_or_below"
    end,

    -- S212: Invigorated, the complement (health > floor(HP / 2)); the same
    -- Spirit Master proxy reading as Berserk's.
    own_above_half_hp = function(payload)
        return StatMods.half_hp_state(payload) == "above"
    end,

    target_engaged_ally = function(payload)
        if not payload.context or payload.context.attacker_id ~= payload.unit_id then
            return false
        end
        local target_id = payload.context.defender_id
        if not target_id then
            return false
        end
        local attacker = State.units[payload.unit_id]
        if not attacker then
            return false
        end
        local engaged = Engagement.get_engaged_enemies(target_id)
        -- R-S53-5 addendum: on a Spirit Master proxy swing the context names
        -- the master as attacker and carries proxy_id; the proxy is the
        -- attacking body, not "another ally", so it is skipped too.
        local proxy_id = payload.context.proxy_id
        for _, eid in ipairs(engaged) do
            if eid ~= payload.unit_id and eid ~= proxy_id then
                local u = State.units[eid]
                if u and u.owner == attacker.owner then
                    return true
                end
            end
        end
        return false
    end,

    -- SS-a (S79 F1): "If YOU played a spell this activation" -- YOU is the
    -- bearer's owner, whichever seat is active (Spells.mark_spell_played).
    spell_played_this_activation = function(payload)
        local act = State.current_activation
        local u = payload and payload.unit_id and State.units[payload.unit_id]
        return act ~= nil
            and u ~= nil
            and type(act.spells_played_by) == "table"
            and act.spells_played_by[u.owner] == true
    end,
}

-- =========================================================
-- Handler creation
-- =========================================================

---Record a NAMED stat modifier on an on_compute_stat payload (S66 / G1).
---
---game_rules.md section 5: "If altered by 2+ abilities with the same name,
---only the highest modifier applies"; section 13: same-name ability stat
---alterations take the highest, different names add, "add all positives
---first, then subtract negatives". Per name the payload keeps the largest
---positive and the most negative value (`payload.named[name] = {pos, neg}`)
---and folds the CHANGE into `payload.value` on every call, so the value is
---right at every pipeline step: a priority-4 replace (Spirit Master) still
---has the last word, a priority-50 add (Brewing Fate) still lands on top,
---and nothing has to be registered, reset or rehydrated. The order of
---positives and negatives is immaterial (no step clamps), so the two slots
---keep the rule literal without changing the sum.
---@param payload table on_compute_stat payload
---@param name string the ability name (skill / aura / spell / terrain skill)
---@param value number signed modifier
function StatMods.contribute(payload, name, value)
    payload.named = payload.named or {}
    local slot = payload.named[name]
    if not slot then
        slot = { pos = 0, neg = 0 }
        payload.named[name] = slot
    end
    local before = slot.pos + slot.neg
    if value > 0 and value > slot.pos then
        slot.pos = value
    elseif value < 0 and value < slot.neg then
        slot.neg = value
    end
    payload.value = payload.value + (slot.pos + slot.neg) - before
end

local _capture_seq = 0

---S143 fix round: `Combat.effective_stat` that also returns the payload's
---`named` slots (StatMods.contribute) -- what each NAMED ability added. A
---last-priority listener keyed to this one read (a fresh context table)
---captures them; nested reads of other stats / units are not matched.
---@param unit_id string
---@param stat_name string
---@param context table|nil
---@return number value
---@return table named name -> {pos, neg} (empty when nothing named applied)
function StatMods.effective_named(unit_id, stat_name, context)
    _capture_seq = _capture_seq + 1
    local sid = "statmods_capture:" .. _capture_seq
    local ctx = {}
    for k, v in pairs(context or {}) do
        ctx[k] = v
    end
    local named = nil
    Events.on("on_compute_stat", function(payload)
        if payload.context == ctx and payload.unit_id == unit_id and payload.stat_name == stat_name then
            named = payload.named
        end
    end, { source_id = sid, priority = 1000 })
    local ok, value = pcall(Combat.effective_stat, unit_id, stat_name, ctx)
    Events.off(sid)
    if not ok then
        error(value, 0)
    end
    local copy = {}
    for name, slot in pairs(named or {}) do
        copy[name] = { pos = slot.pos, neg = slot.neg }
    end
    return value, copy
end

---S143 fix round: add a figure computed for ANOTHER unit (Spirit Master's
---master) onto `payload`, folding its named part by name with what is already
---on the payload -- game_rules.md section 5: "If altered by 2+ abilities with
---the same name, only the highest modifier applies". The unnamed remainder
---(the base and any raw add) is added as is; each name then counts once, at
---its highest positive and its most negative.
---@param payload table on_compute_stat payload
---@param value number the other figure
---@param named table|nil its `named` slots (StatMods.effective_named)
function StatMods.fold_named(payload, value, named)
    local named_sum = 0
    for _, slot in pairs(named or {}) do
        named_sum = named_sum + slot.pos + slot.neg
    end
    payload.value = payload.value + (value - named_sum)
    for name, slot in pairs(named or {}) do
        if slot.pos > 0 then
            StatMods.contribute(payload, name, slot.pos)
        end
        if slot.neg < 0 then
            StatMods.contribute(payload, name, slot.neg)
        end
    end
end

---Does an aura borne by `source_id` reach `unit_id`? (S75.) Mirrors
---Templates._target_matches + the stat_aura range test, kept local so the
---stat path does not depend on effects/templates.lua being loaded.
---  other_allies: same owner, not the bearer itself.
---Then `Movement.is_within` (rim to rim) at `aura.range` inches.
---@param source_id string the aura's bearer
---@param unit_id string the unit whose stat is being computed
---@param aura table {range: number, target: "other_allies"}
---@return boolean
function StatMods._aura_reaches(source_id, unit_id, aura)
    if unit_id == source_id then
        return false
    end
    local unit = State.units[unit_id]
    local source = State.units[source_id]
    if not unit or not source then
        return false
    end
    if aura.target == "other_allies" then
        if unit.owner ~= source.owner then
            return false
        end
    else
        return false
    end
    return Movement.is_within(source_id, unit_id, aura.range) == true
end

---Create an on_compute_stat handler for a registered effect.
---Returns nil if the skill has no stat mod definitions.
---@param effect table {source_id, unit_id, skill_name, level, owner}
---@return function|nil handler
function StatMods.create_handler(effect)
    local defs = StatMods.DEFINITIONS[effect.skill_name]
    if not defs then
        return nil
    end

    return function(payload)
        for _, def in ipairs(defs) do
            -- Whose stat this def modifies: the bearer, or (an aura) a unit
            -- the aura reaches. The bearer is never its own aura's recipient.
            local applies
            if def.aura then
                applies = StatMods._aura_reaches(effect.unit_id, payload.unit_id, def.aura)
                -- S222: an aura that GRANTS an ability (Aura of Swarm's Swarm) grants none to a unit under Lobotomy;
                -- a plain stat aura is the bearer's ability acting on it, and still applies.
                if
                    applies
                    and def.grants
                    and EffectRegistry
                    and EffectRegistry.abilities_lost
                    and EffectRegistry.abilities_lost(payload.unit_id)
                then
                    applies = false
                end
            else
                applies = payload.unit_id == effect.unit_id
            end
            if applies and payload.stat_name == def.stat then
                -- Evaluate condition; skip this modifier if condition fails
                local condition_met = true
                if def.condition then
                    local check = StatMods.CONDITIONS[def.condition]
                    if not check or not check(payload) then
                        condition_met = false
                    end
                end
                if condition_met then
                    local value
                    if def.amount then
                        value = StatMods.AMOUNTS[def.amount](payload, effect)
                    else
                        value = def.per_level and effect.level or (def.value or 0)
                    end
                    -- S66 (G1): by NAME -- a second entry of the same skill
                    -- (printed + item, item + relic) applies once, the highest.
                    -- An aura that grants a skill contributes under the
                    -- GRANTED name (G34), so it folds with the recipient's own.
                    StatMods.contribute(payload, def.grants or effect.skill_name, value)
                end
            end
        end
    end
end

-- =========================================================
-- Integration with EffectRegistry
-- =========================================================

---Called by EffectRegistry.register() to auto-create stat mod handlers.
---@param effect table Effect entry from the registry
function StatMods.register_effect(effect)
    local handler = StatMods.create_handler(effect)
    if handler then
        Events.on("on_compute_stat", handler, {
            source_id = effect.source_id,
            owner = effect.owner,
            priority = 3,
        })
    end
end
