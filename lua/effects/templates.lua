-- Templates: event-driven effect templates for Tier B mechanics.
-- Depends on: Config, State, Events, Movement, Engagement, Combat, EffectRegistry.
-- Phase 2D-2: auras, on-activate triggers, on-defeat triggers, on-attack-resolved triggers,
-- damage reduction pipeline, engagement effects.

Templates = {}

-- =========================================================
-- Helpers
-- =========================================================

---Check if unit_id matches target_type relative to source_id.
---@param unit_id string The unit being checked
---@param source_id string The effect source unit
---@param target_type string "enemies"|"other_allies"|"all_allies"|"all"
---@return boolean
function Templates._target_matches(unit_id, source_id, target_type)
    if target_type == "all" then
        return true
    end

    local unit = State.units[unit_id]
    local source = State.units[source_id]
    if not unit or not source then
        return false
    end

    if target_type == "enemies" then
        return unit.owner ~= source.owner
    elseif target_type == "other_allies" then
        return unit.owner == source.owner and unit_id ~= source_id
    elseif target_type == "all_allies" then
        return unit.owner == source.owner
    end

    return false
end

---Get all unit IDs within range of source that match target_type.
---@param source_id string
---@param range_inches number
---@param target_type string
---@return string[]
function Templates._units_within(source_id, range_inches, target_type)
    local result = {}
    local source = State.units[source_id]
    if not source then
        return result
    end
    for uid, _ in pairs(State.units) do
        if Templates._target_matches(uid, source_id, target_type) then
            if Movement.is_within(source_id, uid, range_inches) then
                table.insert(result, uid)
            end
        end
    end
    table.sort(result)
    return result
end

-- =========================================================
-- Definitions
-- =========================================================

Templates.DEFINITIONS = {
    -- ===== Damage reduction (on_damage_about_to_be_dealt pipeline, priority 2) =====
    ["Resistance"] = {
        type = "damage_reduction",
        per_level = true,
    },
    ["Shielded"] = {
        type = "damage_reduction",
        per_level = true,
        condition = "own_refreshed",
    },

    -- ===== Stat auras (on_compute_stat pipeline, priority 3) =====
    -- S211 (Mad Jonru stage 1): the level is the penalty (Vorendal prints 2,
    -- Tormented Head 3); `negate` turns the per-level value into a minus.
    ["Aura of Fear"] = {
        type = "stat_aura",
        range = 6,
        target = "enemies",
        stat = "acc",
        per_level = true,
        negate = true,
    },
    ["Aura of Fortitude"] = {
        type = "stat_aura",
        range = 6,
        target = "other_allies",
        stat = "def",
        per_level = true,
    },
    ["Inspire"] = {
        type = "stat_aura",
        range = 6,
        target = "other_allies",
        stat = "acc",
        per_level = true,
    },
    ["Shield Wall"] = {
        type = "stat_aura",
        range = 1,
        target = "other_allies",
        stat = "def",
        per_level = true,
    },

    -- ===== On-activate triggers (on_activation_start, priority 3) =====
    ["Regeneration"] = {
        type = "on_activate",
        effect = "recover_health",
    },
    ["Decaying"] = {
        type = "on_activate",
        effect = "self_damage",
    },
    ["Dash"] = {
        type = "on_activate",
        effect = "set_flag",
        flag = "dash_available",
    },
    ["Single Minded"] = {
        type = "on_activate",
        effect = "set_flag",
        flag = "single_minded",
    },

    -- ===== On-activate auras (on_activation_start, affect nearby/engaged units) =====
    ["Bestow Regeneration"] = {
        type = "on_activate_aura",
        range = 6,
        target = "other_allies",
        effect = "recover_health",
    },
    ["Noxious Fumes"] = {
        type = "on_activate_aura",
        range = 6,
        target = "enemies",
        effect = "deal_damage",
    },
    ["Dire"] = {
        type = "on_activate_aura",
        check = "engaged",
        target = "enemies",
        effect = "deal_damage",
    },
    ["Draining Presence"] = {
        type = "on_activate_aura",
        check = "engaged",
        target = "enemies",
        effect = "cap_ap",
        cap = 1,
    },
    -- S212 (Mad Jonru stage 2, Corpseleech): "Whenever an enemy engaged with
    -- this unit activates, its owner discards the top N cards of their deck. If
    -- a spell was discarded this way, they lose N echo." Dire's gate; the
    -- discard is Templates.mill; the level is both numbers.
    ["Mind Drain"] = {
        type = "on_activate_aura",
        check = "engaged",
        target = "enemies",
        effect = "mind_drain",
    },

    -- ===== On-defeat triggers (on_unit_defeated, priority 3) =====
    ["Death Throes"] = {
        type = "on_defeat",
        effect = "aoe_damage",
        range = 3,
        target = "all",
    },
    ["Jinx"] = {
        type = "on_defeat",
        effect = "opponent_discard",
    },
    -- S213 (Jonru's Collector): "During the action phase, whenever this unit is defeated or banished, you gain N
    -- echo." The defeat half here; the banish half is the banish seam's (Templates.echoing_on_banished).
    ["Echoing"] = {
        type = "on_defeat",
        effect = "gain_echo",
    },
    ["Martyr's Blessing"] = {
        type = "on_defeat",
        effect = "aoe_heal",
        range = 3,
        target = "allies",
        value = 5,
    },

    -- ===== On-attack-resolved triggers (on_attack_resolved, priority 3) =====
    ["Cleave"] = {
        type = "on_attack_resolved",
        perspective = "attacker",
        trigger = "defeat_melee_nearby",
        effect = "free_melee_attack",
    },
    ["Hit and Run"] = {
        type = "on_attack_resolved",
        perspective = "attacker",
        trigger = "defeat_any",
        effect = "free_move",
    },
    ["Energy Drain"] = {
        type = "on_attack_resolved",
        perspective = "attacker",
        trigger = "hit_deals_damage",
        effect = "recover_health",
    },
    -- S289 (December 2026 FAQ, ATTACK p12: "Is extra damage added directly to an attack considered part of that
    -- attack's damage? A: Yes."; owner: Devastate and Rend are): the extra damage is folded into the attack's own
    -- damage at its damage site (Templates.attack_riders), not dealt after it as a second damage. Nothing registers.
    ["Devastate"] = {
        type = "attack_rider",
        perspective = "attacker",
    },
    ["Rend"] = {
        type = "attack_rider",
        perspective = "attacker",
    },
    ["Counterattack"] = {
        type = "on_attack_resolved",
        perspective = "defender",
        trigger = "hit_against",
        effect = "retaliate",
    },
    ["Riposte"] = {
        type = "on_attack_resolved",
        perspective = "defender",
        trigger = "graze_against",
        effect = "retaliate",
    },
    ["Recoil"] = {
        type = "on_attack_resolved",
        perspective = "attacker",
        trigger = "always",
        effect = "self_damage",
        damage = 1,
    },
    -- S211 (Mad Jonru stage 1, Tormented Head): "Whenever a graze is scored
    -- against this unit, the attacker's owner discards the top N cards from
    -- their deck." On on_attack_outcome (every attack resolution: the bearer's
    -- enemy's own attack, a retaliation, the card attacks), defender side,
    -- `graze_against`'s test (a critical graze is not a graze). The level is N.
    ["Unnerve"] = { type = "unnerve" },

    -- ===== Guardian's Aegis synthetic aura =====
    ["_GuardiansAegis_ResistAura"] = {
        type = "damage_reduction_aura",
        range = 1,
        target = "other_allies",
        reduction = 1,
    },

    -- Phasing: prevents damage from a normal graze scored against the bearer.
    ["Phasing"] = {
        type = "graze_immunity",
    },

    -- ===== Phase 2E: Empower passives =====
    ["Empower Spell"] = {
        type = "empower_damage",
    },
    ["Empower Healing"] = {
        type = "empower_healing",
    },

    -- Witchcraft: during the bearer's activation, spells the owner plays deal
    -- +1 damage to any unit they hit, +1 more while the bearer is at <= half HP.
    ["Witchcraft"] = {
        type = "witchcraft",
    },

    -- ===== Phase 2E-3: Interactive passives =====
    -- Persist: exhaust to survive otherwise-lethal damage at 1 HP (cannot
    -- exhaust an already-exhausted unit). Reachable only when an enemy attacks
    -- the bearer while it is still refreshed — a unit only takes retaliation /
    -- free-hit damage as the active unit, which begin_activation has already
    -- exhausted. Stage 1 wires this attack path; spell / aura / terrain / AoE /
    -- legacy damage is staged for later.
    ["Persist"] = {
        type = "interactive_persist",
    },
    -- S103: "absorb damage that would be dealt to a NEARBY ally" -- nearby is
    -- 1", rim to rim (game_rules.md "Nearby"). It was 6. Martyr's Vexillum's
    -- printed "within 3 inches" is its own handler (legacies.lua), not this.
    ["Protection"] = {
        type = "interactive_protection",
        range = 1,
        per_level = true,
    },
    -- No `range`: since S96 the trigger band is "nearby (1") or within the
    -- holder's effective RNG", computed by `_overwatch_in_band`. The old
    -- `range = 6` had no reader left and was removed so nothing reads it.
    ["Overwatch"] = {
        type = "interactive_overwatch",
    },
    -- S206 (Nar'Tak stage 9): installs nothing. It is asked by the spell-played
    -- reaction seam (Spells.spell_played_reactions -> Templates.spellbreaker_offer),
    -- which finds its bearers through EffectRegistry.has_skill, as Spell Immunity.
    -- The band is Overwatch's (nearby or within RNG); the +N POW is the level.
    ["Spellbreaker"] = {
        type = "spellbreaker",
    },
    -- S103: "this unit or a NEARBY ally" -- 1", rim to rim. The handler used
    -- to measure a literal 6 and ignore this field; it now reads it.
    ["Distract"] = {
        type = "interactive_distract",
        range = 1,
    },
    ["Spell Immunity"] = {
        type = "interactive_spell_immunity",
    },

    -- ===== Phase 2H-32: relic-granted skills =====
    ["Essence Binder"] = {
        type = "essence_binder",
    },
    -- S215 (Epitaph Librarian): Essence Binder's gate; the offer is Spells.reclaim_spell_offer
    ["Reclaim Spell"] = { type = "reclaim_spell" },

    -- ===== Phase 2H-44: ranged-hit triggered pull =====
    ["Pull"] = { type = "interactive_pull" },

    -- ===== S75: five printed skills that had zero engine code =====
    -- Clean Strike installs NO handler: the conversion is a read in
    -- Combat.resolve_attack (Combat.has_clean_strike), at classification.
    ["Clean Strike"] = { type = "clean_strike" },
    -- "Whenever this unit defeats an enemy" (on_unit_defeated, the KILLER's
    -- perspective -- the `on_defeat` type above is the DYING unit's).
    ["Reap"] = { type = "on_kill", effect = "score_mastery" },
    ["Triumphant"] = { type = "on_kill", effect = "recover_per_nearby", range = 6 },
    -- S214 (Experiment 2, Alekia): Templates.transmuter_offer
    ["Transmuter"] = { type = "on_kill", effect = "transmuter" },
    ["Mockery"] = { type = "mockery", range = 6 },
    ["Repelled"] = { type = "repelled" },

    -- ===== S76: Penance (Expiatrine Scourge) =====
    -- The OFFER is Combat.offer_penance, called before the d20 at every attack
    -- site the bearer performs; this effect is the bonus half -- it reads the
    -- amount the bearer suffered into the named bonus_damage channel.
    ["Penance"] = { type = "penance" },

    -- ===== S77 (D-3 batch 3): reactive charges + a commanded move =====
    -- Sentinel / Unleash perform a REACTIVE charge (Phases.reactive_charge,
    -- ruling RC-a); Command Beast hands a Beast ally a granted move.
    ["Sentinel"] = { type = "sentinel" },
    ["Unleash"] = { type = "unleash" },
    ["Command Beast"] = { type = "command_beast", range = 6 },

    -- ===== S200 (Nar'Tak stage 3): Stance N (Knight of the Takras) =====
    -- "Whenever this unit activates, choose one for it to get until the end of
    -- the activation: +N Accuracy. +N Speed." An `ability_choice` prompt on the
    -- on_activation_start drain; the buff is the damage_and_buff record.
    ["Stance"] = { type = "stance" },
}

-- =========================================================
-- Card-specific overrides and extras
-- =========================================================

---Condition overrides for specific card+skill combos.
Templates.CARD_SKILL_OVERRIDES = {
    ["Helm of Wrath"] = {
        ["Resistance"] = { condition = "own_half_hp" },
    },
}

---Extra synthetic skills registered when a card is equipped.
Templates.EQUIP_EXTRAS = {
    ["Guardian's Aegis"] = {
        { skill_name = "_GuardiansAegis_ResistAura", level = 1 },
    },
}

-- =========================================================
-- Condition evaluators (for damage reduction)
-- =========================================================

Templates.CONDITIONS = {
    own_refreshed = function(effect)
        local unit = State.units[effect.unit_id]
        return unit ~= nil and not unit.exhausted
    end,
    own_half_hp = function(effect)
        local unit = State.units[effect.unit_id]
        if not unit then
            return false
        end
        return unit.health <= math.floor(unit.max_health / 2)
    end,
}

-- =========================================================
-- Handler factories
-- =========================================================

---Create a damage reduction handler for on_damage_about_to_be_dealt pipeline.
---@param effect table Effect entry
---@param def table Definition entry
---@return function
local function _create_damage_reduction_handler(effect, def)
    return function(payload)
        if payload.target_id ~= effect.unit_id then
            return
        end
        -- S198: Relentless damage "cannot be ... reduced" (Resistance / Shielded: "suffers N fewer").
        if payload.relentless then
            return
        end
        -- Check condition
        if def.condition or effect.condition then
            local cond_name = effect.condition or def.condition
            local check = Templates.CONDITIONS[cond_name]
            if not check or not check(effect) then
                return
            end
        end
        local reduction = def.per_level and effect.level or (def.value or 0)
        payload.amount = payload.amount - reduction
        -- S126: how much the TARGET's own reductions took off, so a Protection
        -- absorb can take the unreduced figure (July 2026 FAQ p34, PROTECTION +
        -- RESISTANCE: "If a unit with Protection absorbs damage from a unit with
        -- Resistance, does it absorb the already reduced damage? A: No.").
        payload.reduced_by = (payload.reduced_by or 0) + reduction
        -- S125: a REDUCTION, not a prevention (RB p27 "Reduce"): Divine
        -- Retribution reads it (FAQ July 2026 ANDRAVON: "Does Divine Retribution
        -- trigger if the damage is fully reduced (such as by Resistance)? A: No.").
        if reduction > 0 then
            payload.reduced = true
        end
    end
end

---Create a graze-immunity handler (Phasing): fully prevents damage from a
---normal graze scored against the bearer. Critical grazes (nat 1, fixed 1
---damage) are NOT prevented — they are a distinct critical result.
---@param effect table Effect entry
---@return function
local function _create_graze_immunity_handler(effect)
    return function(payload)
        if payload.target_id ~= effect.unit_id then
            return
        end
        -- S198: Relentless damage "cannot be prevented" (Phasing: "it prevents the damage").
        if payload.relentless then
            return
        end
        local sc = payload.source_context
        if sc and sc.attack_result == "graze" then
            -- S113: the attack line prints the ROLLED damage ("damage=1");
            -- say that Phasing took it, or the chat reads 1 while 0 lands.
            local was = tonumber(payload.amount) or 0
            payload.amount = 0
            if was > 0 and printToAll then
                local u = State.units and State.units[effect.unit_id]
                printToAll(
                    "[Phasing] "
                        .. tostring((u and u.card_name) or effect.unit_id)
                        .. " prevents the graze damage ("
                        .. was
                        .. " -> 0).",
                    { r = 0.8, g = 0.8, b = 1 }
                )
            end
        end
    end
end

---S312: the LIVE level of a templated skill on `uid`, or 0 -- the registry's primary entry
---(EffectRegistry.primary_source: one instance of a name applies, the highest whose condition passes) and, as its
---handler re-checks it, that entry's condition (its own, else the definition's). Bot._defence's `_live_level`.
---@param uid string
---@param name string
---@return number
function Templates.live_skill_level(uid, name)
    if not (EffectRegistry and EffectRegistry.primary_source and EffectRegistry._effects) then
        return 0
    end
    local sid = EffectRegistry.primary_source(uid, name)
    local eff = sid and EffectRegistry._effects[sid]
    if not eff then
        return 0
    end
    local def = Templates.DEFINITIONS[name]
    local cond = eff.condition or (def and def.condition)
    if cond then
        local check = Templates.CONDITIONS[cond]
        if not check or not check(eff) then
            return 0
        end
    end
    return eff.level or 1
end

---Create a damage reduction aura handler (e.g., Guardian's Aegis).
---@param effect table Effect entry
---@param def table Definition entry
---@return function
local function _create_damage_reduction_aura_handler(effect, def)
    return function(payload)
        -- S198: Relentless damage "cannot be ... reduced" (the Aegis aura is Resistance 1).
        if payload.relentless then
            return
        end
        -- Check if target is near the aura source and matches filter
        if not Templates._target_matches(payload.target_id, effect.unit_id, def.target) then
            return
        end
        if not Movement.is_within(effect.unit_id, payload.target_id, def.range) then
            return
        end
        -- S312 (triage6 R3a): the aura IS Resistance 1 ("Resistance 1 skill is active for this unit and all nearby
        -- allies"), and game_rules.md section 13: "If a unit has the same ability twice ...: only the instance with
        -- the highest modifier applies." So it adds nothing to an ally whose own Resistance is live at the same level
        -- or higher, and a second Aegis reaching the same ally adds nothing to the first (one flag per damage).
        if Templates.live_skill_level(payload.target_id, "Resistance") >= (def.reduction or 0) then
            return
        end
        if payload._s312_resist_aura then
            return
        end
        payload._s312_resist_aura = true
        payload.amount = payload.amount - def.reduction
        payload.reduced_by = (payload.reduced_by or 0) + (def.reduction or 0) -- S126, see above
        -- S125: a reduction (Divine Retribution reads it; see the handler above).
        if (def.reduction or 0) > 0 then
            payload.reduced = true
        end
    end
end

---Create a stat aura handler for on_compute_stat pipeline.
---@param effect table Effect entry
---@param def table Definition entry
---@return function
local function _create_stat_aura_handler(effect, def)
    return function(payload)
        if payload.stat_name ~= def.stat then
            return
        end
        -- Check if the unit whose stat is computed is near the aura source
        if not Templates._target_matches(payload.unit_id, effect.unit_id, def.target) then
            return
        end
        if not Movement.is_within(effect.unit_id, payload.unit_id, def.range) then
            return
        end
        local mod = def.per_level and effect.level or (def.value or 0)
        if def.negate then
            mod = -mod
        end
        -- S66 (G1): by NAME -- two emitters' Inspire on one recipient apply
        -- once, the highest (owner ruling); two Aura of Fear give one -2, an
        -- Aura of Fear 2 beside an Aura of Fear 3 one -3 (S211).
        StatMods.contribute(payload, effect.skill_name, mod)
    end
end

---Create an on-activate handler (self effects on activation start).
---@param effect table Effect entry
---@param def table Definition entry
---@return function
---ONE Regeneration per unit (player report, 2026-12-11: Regeneration 3 from a
---relic and Regeneration 2 from a Revalis Penitent in range healed 5).
---Bestow Regeneration N gives the ally "Regeneration N", and a unit that has
---the same ability twice uses only the instance with the highest modifier
---(game_rules.md, Replacing / Stacking Abilities). This names the one
---instance that heals `unit_id` when it activates.
---@param unit_id string
---@return number level 0 when the unit has none
---@return string|nil own_source the winning effect's source_id when the unit's OWN Regeneration wins
---@return string|nil bestower the winning Bestow Regeneration bearer's unit id otherwise
local function _regeneration_winner(unit_id)
    local level, own_source, bestower = 0, nil, nil
    -- Martyr's Vexillum: the Regeneration the RELIC grants is off with no other
    -- ally within 3" of its bearer (Legacies.vexillum_regen_off), so it is not a
    -- candidate then. The unit's other Regeneration (printed, another item's, a
    -- Bestow Regeneration in range) still counts.
    local vex_off = Legacies and Legacies.vexillum_regen_off and Legacies.vexillum_regen_off(unit_id) or false
    for _, sid in ipairs((EffectRegistry._by_unit and EffectRegistry._by_unit[unit_id]) or {}) do
        local eff = EffectRegistry._effects and EffectRegistry._effects[sid]
        if vex_off and eff and Legacies.is_vexillum_source(eff.source_id) then
            eff = nil
        end
        if eff and eff.skill_name == "Regeneration" and (eff.level or 0) > level then
            level, own_source = eff.level, eff.source_id
        end
    end
    local range = Templates.DEFINITIONS["Bestow Regeneration"].range
    local ids = {}
    for oid in pairs(State.units or {}) do
        ids[#ids + 1] = oid
    end
    table.sort(ids) -- pairs() order is not stable; a tie goes to the same bearer on every machine
    for _, oid in ipairs(ids) do
        local lvl = oid ~= unit_id and EffectRegistry.has_skill(oid, "Bestow Regeneration") or false
        if
            lvl
            and lvl > level
            and Templates._target_matches(unit_id, oid, "other_allies")
            and Movement.is_within
            and Movement.is_within(oid, unit_id, range)
        then
            level, own_source, bestower = lvl, nil, oid
        end
    end
    return level, own_source, bestower
end

local function _create_on_activate_handler(effect, def)
    return function(data)
        if data.unit_id ~= effect.unit_id then
            return
        end
        if effect.skill_name == "Regeneration" then
            local _, own_source = _regeneration_winner(effect.unit_id)
            if own_source ~= effect.source_id then
                return
            end
        end

        -- S71 (register D-22, game_rules section 14.4): when the emitter
        -- seeds a continuations table (Actions.begin_activation's async arm)
        -- the heal / the self-damage QUEUE as one thunk, so
        -- Events.fire_ordered captures them as triggers and offers their
        -- order (Regeneration + Decaying on a 1-HP unit, Regeneration vs an
        -- enemy's Noxious Fumes). A level-0 effect queues nothing: a queued
        -- thunk IS a trigger and would raise a pointless order prompt. No
        -- table (a bare begin_activation, a direct fire): inline as before.
        -- The flags stay inline -- they carry no order stake.
        local bid = effect.unit_id
        local lvl = effect.level
        local queue = type(data.continuations) == "table" and lvl ~= nil and lvl > 0
        if def.effect == "recover_health" then
            local ctx = { source = "skill", skill_name = effect.skill_name }
            if queue then
                -- recover_health returns on a missing unit: a bearer killed
                -- earlier in the drain makes this a no-op
                table.insert(data.continuations, function(done)
                    Combat.recover_health(bid, lvl, ctx)
                    done()
                end)
            else
                Combat.recover_health(bid, lvl, ctx)
            end
        elseif def.effect == "self_damage" then
            if queue then
                -- Recoil's async arm: the 4-arg apply_damage lets Protection
                -- / the Vexillum absorb / the damage window answer it, and
                -- done is threaded through the defeat
                table.insert(data.continuations, function(done)
                    Combat.apply_damage(bid, lvl, { skill_name = effect.skill_name }, function()
                        if State.units[bid] and Combat.check_defeat(bid) then
                            Combat.process_defeat(bid, nil, done) -- self-inflicted; opponent scores via mastery rule
                        else
                            done()
                        end
                    end)
                end)
            else
                Combat.apply_damage(bid, lvl, { skill_name = effect.skill_name })
                if State.units[bid] and Combat.check_defeat(bid) then
                    Combat.process_defeat(bid, nil) -- self-inflicted; opponent scores via mastery rule
                end
            end
        elseif def.effect == "set_flag" then
            if State.current_activation and State.current_activation.unit_id == effect.unit_id then
                State.current_activation[def.flag] = true
            end
        end
    end
end

---S289 fix round: does the on-activate aura `effect` (definition `def`) reach `unit_id` activating now -- both units
---on the battlefield, the target filter, engaged (with the source's LoE) or in range, and for Bestow Regeneration the
---winning bestower? The gate of the aura's handler, read alone by SpellsSwift.activation_start_effects_apply.
---@param effect table
---@param def table
---@param unit_id string the activating unit
---@return boolean
function Templates.on_activate_aura_reaches(effect, def, unit_id)
    -- unit_id is the unit that just activated
    -- effect.unit_id is the aura source
    local activating = State.units[unit_id]
    local source = State.units[effect.unit_id]
    if not activating or not source then
        return false
    end

    -- Check target filter
    if not Templates._target_matches(unit_id, effect.unit_id, def.target) then
        return false
    end

    -- Check proximity: engaged or range-based
    if def.check == "engaged" then
        if not Engagement.is_engaged_with(unit_id, effect.unit_id) then
            return false
        end
        -- S64 (G32): §8 says abilities require LoE. Since S123 engagement
        -- itself carries LoE (Movement.is_nearby, symmetric), so a solid
        -- wall already breaks the pair; this one-way trace (from the AURA
        -- SOURCE's centre) is kept as the ability's own LoE term. A corner
        -- or a thin pillar does not block (LoE to ANY point of the
        -- activating unit's base). Guarded: templates_spec loads Movement
        -- partially.
        if Movement.has_loe_to_base then
            local loe = Movement.has_loe_to_base(
                source.position,
                activating.position,
                Movement.base_radius_of(activating),
                { source.guid, activating.guid }
            )
            if not loe.clear then
                return false
            end
        end
    else
        if not Movement.is_within(effect.unit_id, unit_id, def.range) then
            return false
        end
    end

    if effect.skill_name == "Bestow Regeneration" then
        local _, _, bestower = _regeneration_winner(unit_id)
        if bestower ~= effect.unit_id then
            return false
        end
    end
    return true
end

---Create an on-activate aura handler (affects activating unit if near source).
---@param effect table Effect entry
---@param def table Definition entry
---@return function
local function _create_on_activate_aura_handler(effect, def)
    return function(data)
        -- data.unit_id is the unit that just activated
        -- effect.unit_id is the aura source
        if not Templates.on_activate_aura_reaches(effect, def, data.unit_id) then
            return
        end
        local activating = State.units[data.unit_id]

        -- Apply effect. S71 (register D-22): every gate ran at FIRE time
        -- (Templates.on_activate_aura_reaches); with a continuations table the
        -- heal / the damage QUEUE as one thunk so Events.fire_ordered can offer
        -- their order (two Noxious Fumes emitters apply per emitter -- G34 --
        -- and each is its own trigger). The killer stays the aura source; the
        -- damage context stays nil. A level-0 effect queues nothing (see the
        -- self handler). cap_ap stays inline: a flag-like clamp with no order
        -- stake.
        local tid = data.unit_id
        local src = effect.unit_id
        local amt = effect.level
        local queue = type(data.continuations) == "table" and amt ~= nil and amt > 0
        -- S198 F3: Dire / Noxious Fumes are the aura source's own ability, so their damage is
        -- dealt by it; `dealt_by` is read only by Relentless (Combat.apply_damage).
        -- S272 (triage #2): `skill_name` (Dire, Noxious Fumes) names it for the logs; still no `source`.
        local dmg_ctx = { dealt_by = src, skill_name = effect.skill_name }
        if def.effect == "recover_health" then
            if queue then
                -- Death Throes' reading: the trigger fired when the
                -- activation was declared, so a source killed earlier in the
                -- drain does not cancel the heal; recover_health no-ops on a
                -- missing target
                table.insert(data.continuations, function(done)
                    Combat.recover_health(tid, amt)
                    done()
                end)
            else
                Combat.recover_health(tid, amt)
            end
        elseif def.effect == "deal_damage" then
            if queue then
                table.insert(data.continuations, function(done)
                    if not State.units[tid] then
                        done()
                        return
                    end
                    Combat.apply_damage(tid, amt, dmg_ctx, function()
                        if State.units[tid] and Combat.check_defeat(tid) then
                            Combat.process_defeat(tid, src, done)
                        else
                            done()
                        end
                    end)
                end)
            else
                Combat.apply_damage(tid, amt, dmg_ctx)
                if State.units[tid] and Combat.check_defeat(tid) then
                    Combat.process_defeat(tid, src)
                end
            end
        elseif def.effect == "cap_ap" then
            if State.current_activation and State.current_activation.unit_id == data.unit_id then
                State.current_activation.ap = math.min(State.current_activation.ap, def.cap)
            end
        elseif def.effect == "mind_drain" then
            -- S212: the activating unit's owner (its controller) mills N; one
            -- or more spells (channel / swift cards) among the cards that left
            -- costs N echo once, floored at 0. One trigger per Corpseleech
            -- (FAQ Dire / Noxious Fumes: each emitter applies).
            local pk = activating.owner
            local function drain(done)
                Templates.mill(pk, amt, "Mind Drain", function(names)
                    local spell = false
                    for _, n in ipairs(names or {}) do
                        local c = CARD_DB and CARD_DB[n]
                        if c and (c.card_type == "channel" or c.card_type == "swift") then
                            spell = true
                        end
                    end
                    local p = State.players[pk]
                    -- Playtest fix: at 0 echo nothing is lost, and nothing is said about echo (the mill's own
                    -- line stays); it used to read "loses 0 echo (0 -> 0)".
                    if spell and p and (p.echo or 0) > 0 then
                        local before = p.echo or 0
                        p.echo = math.max(0, before - amt)
                        local seat = (GameLog and GameLog.seat and GameLog.seat(pk)) or tostring(pk)
                        if printToAll then
                            printToAll(
                                string.format(
                                    "[Mind Drain] a spell was discarded: %s loses %d echo (%d -> %d).",
                                    seat,
                                    before - p.echo,
                                    before,
                                    p.echo
                                ),
                                { r = 0.85, g = 0.6, b = 1 }
                            )
                        end
                        -- S219 (L2): the echo loss's game-log line
                        if GameLog and GameLog.note then
                            GameLog.note(
                                string.format(
                                    "Mind Drain: %s loses %d echo (a spell was discarded)",
                                    seat,
                                    before - p.echo
                                )
                            )
                        end
                        if UI_Engine and UI_Engine.update then
                            pcall(UI_Engine.update)
                        end
                    end
                    if done then
                        done()
                    end
                end)
            end
            if queue then
                table.insert(data.continuations, drain)
            else
                drain(nil)
            end
        end
    end
end

-- =========================================================
-- Jinx ("When this unit is defeated, each opponent discards a card.")
-- =========================================================

---Discard one card from a player's hand: logical removal, the physical card
---move, the on_card_discarded event, and the chat announcement.
---
---`card_name` is what the opponent PICKED. It falls back to the LAST card in
---hand when the pick is absent or is no longer held (a refused prompt, or a
---stale click after the hand changed underneath it): the card text names no
---chooser AND grants no "may", so a refusal still costs a card -- it just
---stops being a choice.
---@param player_key string Player doing the discarding
---@param card_name string|nil The picked card; nil falls back to the last card
---@return string|nil discarded The card that actually left the hand
local function _jinx_discard(player_key, card_name)
    local player = State.players[player_key]
    local hand = player and player.hand
    if not hand or #hand == 0 then
        return nil
    end
    local idx = #hand
    if card_name then
        for i = 1, #hand do
            if hand[i] == card_name then
                idx = i
                break
            end
        end
    end
    local card = table.remove(hand, idx)
    table.insert(player.discard, card)
    -- Move the PHYSICAL card too. The on_card_discarded event below has a
    -- single listener (Bridge._on_card_discarded_reactive_swift) and it
    -- returns unless source == "reactive_swift", so firing the event alone
    -- left the real card sitting in the opponent's hand zone (observed live:
    -- logical 0 / physical 1). Call the Bridge directly rather than widening
    -- that listener's gate — the other eight on_card_discarded emitters have
    -- already moved their card by the time they fire.
    if Bridge and Bridge.discard_hand_card_by_name then
        Bridge.discard_hand_card_by_name(player_key, card)
    end
    Events.fire("on_card_discarded", {
        player_key = player_key,
        card_name = card,
        source = "Jinx",
    })
    -- Announced, like every other discard in this engine: the opponent picks
    -- in private (the panel is visibility-restricted to their seat) but WHAT
    -- they discarded is public information once it hits the discard pile.
    if printToAll then
        printToAll("Jinx: " .. tostring(player_key) .. " discards " .. tostring(card) .. ".", {
            r = 0.85,
            g = 0.6,
            b = 1,
        })
    end
    return card
end

---Ask `opponent` which card to discard for a defeated Jinx bearer, then chain
---back into whatever suspended on it.
---
---G2 shape — State.enqueue_decision, NOT a plain State.set_pending_decision.
---This runs as a continuation on Combat.process_defeat's on_unit_defeated
---drain, which is ADVANCE-ON-FAILURE: it moves forward only when a
---continuation calls its `done`. state.lua fires on_refused for ENQUEUED
---entries only (`_queued`, stamped by enqueue_decision alone), so a
---plain-raised prompt that gets displaced is dropped with NO chain-back —
---done() never runs and the defeat never finalizes, silently. Same hole as
---Andravon's Protection / Martyr's Vexillum (effects/legacies.lua).
---
---rescue_on_clobber is decided by the CALLER (`defer_on_clobber`), because the
---two defeat pipelines want opposite answers:
---  * ASYNC caller (process_defeat got an on_complete, so `done` really is a
---    drain continuation): NO rescue. The defeat is suspended behind this
---    prompt, so a rescued entry would hold _finalize_defeat open until some
---    arbitrary later resolve_decision, with no ordering barrier — it could
---    resurface mid-way through an unrelated decision, on the other player's
---    activation, with a half-dead unit still on the board. Being displaced
---    there means "you did not answer in time": drop-and-refuse (which still
---    discards — the effect is mandatory) is the right reading.
---  * SYNC caller (2-arg process_defeat, `done` is a no-op): RESCUE. Nothing
---    at all is suspended behind this prompt, and the caller's tail is
---    guaranteed to raise over it the moment we return (see the sync branch in
---    _create_on_defeat_handler for the proof), so without rescue this prompt
---    could never be answered — it would be raised and immediately self-refuse
---    into the hand[#hand] fallback. Deferral costs nothing but ordering here.
---@param opponent string Player key of the player doing the discarding
---@param source_label string Card name of the defeated bearer, for the prompt
---@param done function Drain continuation — advanced exactly once
---@param defer_on_clobber boolean|nil Opt into rescue_on_clobber (SYNC callers
---  only — see above; the async path must leave this nil)
local function _prompt_jinx_discard(opponent, source_label, done, defer_on_clobber)
    -- ONE terminal, one-shot on a plain boolean flipped BEFORE the work (the
    -- shape effects/legacies.lua's _one_shot records). Two things ride on it:
    -- a `done` called twice re-advances process_defeat's drain, running the
    -- next continuation AND _finalize_defeat a second time; and the discard
    -- itself is inside the guard, so a refusal that somehow also resolved
    -- could not cost the opponent two cards.
    local finished = false
    local function finish_with(card_name)
        if finished then
            return
        end
        finished = true
        -- G1: the terminal runs no matter what the discard does. A throw in
        -- the physical mirror or in an on_card_discarded listener must not
        -- strand the drain.
        local ok, err = pcall(_jinx_discard, opponent, card_name)
        if not ok and printToAll then
            printToAll("[Jinx] discard failed for " .. tostring(opponent) .. ": " .. tostring(err), {
                r = 1,
                g = 0.4,
                b = 0.4,
            })
        end
        done()
    end

    local player = State.players[opponent]
    if not player or not player.hand or #player.hand == 0 then
        -- Nothing to discard. Not a refusal and not a stall — an empty hand
        -- simply satisfies the effect, so advance without prompting.
        finish_with(nil)
        return
    end

    State.enqueue_decision({
        type = "jinx_discard",
        player_key = opponent,
        context = {
            source_label = source_label,
            -- Live ALIAS of the hand, the shape Andravon's Protection passes:
            -- the UI reads it at render time, after any decision queued ahead
            -- of this one has had its chance to change it.
            hand = player.hand,
        },
        -- See the doc block: opt-in, and only for the SYNC caller. `or nil`
        -- keeps the field absent rather than `false` on the async path, so the
        -- entry's shape matches every other non-rescuing queue entry.
        rescue_on_clobber = defer_on_clobber or nil,
        revalidate = function(entry)
            local h = State.players[opponent] and State.players[opponent].hand
            if not h or #h == 0 then
                -- G1: the drain's silent-drop path does NOT complete for us.
                finish_with(nil)
                return false
            end
            entry.context.hand = h
            return true
        end,
        -- MANDATORY, so this is NOT "skip the discard": a refused or
        -- unrenderable prompt still costs a card (the last one — the
        -- pre-choice behaviour), it just stops being a choice.
        on_refused = function()
            finish_with(nil)
        end,
        callback = function(choice)
            finish_with(type(choice) == "table" and choice.card_name or nil)
        end,
    })
end

---Create an on-defeat handler.
---@param effect table Effect entry
---@param def table Definition entry
---@return function
local function _create_on_defeat_handler(effect, def)
    return function(data)
        if data.unit_id ~= effect.unit_id then
            return
        end

        local defeated_unit = State.units[data.unit_id]
        if not defeated_unit then
            return
        end

        if def.effect == "aoe_damage" then
            -- Find all units within range (rim-to-rim, the tabletop convention)
            -- and deal damage. data.unit_id is still in State.units here (the
            -- on_unit_defeated event fires before removal), so is_within can
            -- measure from the dying unit's base. Collect targets up-front,
            -- before any damage moves a base or a survive-prompt suspends the
            -- flow.
            local targets = {}
            for uid in pairs(State.units) do
                if uid ~= data.unit_id and Movement.is_within(data.unit_id, uid, def.range) then
                    table.insert(targets, uid)
                end
            end
            table.sort(targets)
            local killer = effect.unit_id
            local lvl = effect.level
            if data.continuations then
                -- Async defeat (process_defeat ran with an on_complete): route
                -- the AoE through apply_damage_seq so every target's damage seeds
                -- its own continuations table — a neighbor's Persist / Protection
                -- can fire, and the survive-prompts are raised one at a time
                -- (single State.pending_decision slot). apply_damage_seq runs the
                -- per-target defeat check + recursion itself; the whole AoE is one
                -- continuation on the defeat, so the dying unit is finalized only
                -- after every neighbor has resolved.
                table.insert(data.continuations, function(done)
                    Combat.apply_damage_seq(targets, lvl, {
                        source = "death_throes",
                        source_unit_id = data.unit_id,
                    }, killer, done)
                end)
            else
                -- Sync fallback: 2-arg process_defeat (no on_complete), or Gift
                -- of Flesh's direct on_unit_defeated fire. Bare loop — Persist /
                -- Protection cannot fire here, behavior unchanged from pre-async.
                -- S198 F2: `dealt_by` (read only by Relentless) -- the dying unit deals it, as the
                -- async arm's `source_unit_id` says; no other reader of this arm changes.
                for _, tid in ipairs(targets) do
                    Combat.apply_damage(tid, lvl, { dealt_by = data.unit_id })
                    if State.units[tid] and Combat.check_defeat(tid) then
                        Combat.process_defeat(tid, killer)
                    end
                end
            end
        elseif def.effect == "aoe_heal" then
            -- Find matching allies within range (rim-to-rim) and heal
            local targets = {}
            for uid, u in pairs(State.units) do
                if
                    uid ~= data.unit_id
                    and u.owner == defeated_unit.owner
                    and Movement.is_within(data.unit_id, uid, def.range)
                then
                    table.insert(targets, uid)
                end
            end
            table.sort(targets)
            local heal_amount = def.value or effect.level
            -- S358 (step 13 M45): the heal names its cause, as the other skill heals do (Regeneration's
            -- `{ source = "skill", skill_name }`), and its dying bearer, so the game log and the agent view do not
            -- read it as an unexplained (or the enemy's) heal. Empower Healing reads no source; nothing else changes.
            local heal_ctx = { source = "skill", skill_name = effect.skill_name, source_unit_id = data.unit_id }
            if type(data.continuations) == "table" then
                -- S71 (register D-22, section 14.4): Martyr's Blessing QUEUES
                -- on an async defeat so it can be ordered against Death Throes
                -- / Jinx / the killer's legacies. Targets were collected above,
                -- at FIRE time, while the dying unit is still measurable (same
                -- reason as Death Throes); the heal is one thunk. A target
                -- defeated earlier in the drain is skipped by recover_health.
                --
                -- S141: July 2026 FAQ p34, MARTYR'S BLESSING + BRUTAL OUTBURST:
                -- "Unit A has 2 health. Unit B has Martyr's Blessing. They are
                -- both allies to each other. Unit B is defeated. Can the
                -- opponent play Brutal Outburst to defeat Unit A before that
                -- unit is healed from Martyr's Blessing? A: Yes." The opponent
                -- of the defeated unit's owner is offered it here, before the
                -- heal (SpellsSwift.offer_step_swifts; nobody to heal, nothing
                -- to answer).
                local opponent = (defeated_unit.owner == "player1") and "player2" or "player1"
                table.insert(data.continuations, function(done)
                    local healed = false
                    local function heal()
                        if healed then
                            return
                        end
                        healed = true
                        for _, tid in ipairs(targets) do
                            Combat.recover_health(tid, heal_amount, heal_ctx)
                        end
                        done()
                    end
                    if #targets == 0 or not (SpellsSwift and SpellsSwift.offer_step_swifts) then
                        heal()
                        return
                    end
                    -- S146 R2 (owner ruling 2026-11-17): the FAQ answer is
                    -- unconditional and game_rules 7.2 lets a swift "interrupt
                    -- any step of any resolution sequence", so the offer opens
                    -- when the unit died to a resolving spell too (the cast
                    -- nests inside it). Only this offer; not inside a reaction
                    -- window (R-9's other half, unchanged).
                    SpellsSwift.offer_step_swifts({
                        step = "martyrs_blessing",
                        seats = { opponent },
                        names = SpellsSwift.STEP_SWIFTS.martyrs_blessing,
                        context = { source_unit_id = data.unit_id },
                        while_spell_resolves = true,
                    }, heal)
                end)
            else
                -- Sync fallback: 2-arg process_defeat / a direct fire.
                for _, tid in ipairs(targets) do
                    Combat.recover_health(tid, heal_amount, heal_ctx)
                end
            end
        elseif def.effect == "opponent_discard" then
            -- "When this unit is defeated, each opponent discards a card."
            -- The text names no chooser, so the OPPONENT picks, from their own
            -- hand — the same reading every other unqualified discard in the
            -- game already gets (Relentless Surge, Andravon's Protection). It
            -- used to remove hand[#hand] with no prompt at all: not random,
            -- not chosen, just whatever the array happened to end with.
            local opponent = (defeated_unit.owner == "player1") and "player2" or "player1"
            local source_label = defeated_unit.card_name or data.unit_id
            if data.continuations then
                -- Async defeat: hold the drain open until the opponent has
                -- answered, so the prompt is not raised and then immediately
                -- buried by whatever _finalize_defeat's tail puts on screen.
                table.insert(data.continuations, function(done)
                    _prompt_jinx_discard(opponent, source_label, done)
                end)
            else
                -- Sync fallback: 2-arg process_defeat (no on_complete). There
                -- is no drain to hold open -- and, the part that matters, there
                -- is nothing holding the CALLER open either. Every reachable
                -- 2-arg site returns into a tail that immediately raises its
                -- own prompt with a plain State.set_pending_decision, and a
                -- plain raise DISPLACES a promoted queue entry. The proven
                -- case: a Hazardous-terrain kill at activation start
                -- (terrain.lua:589-593) returns through _finalize_defeat, which
                -- nils State.current_activation, into Phases._action_activate's
                -- "the activation vanished" branch (phases.lua:297-303) -- and
                -- that branch runs AHEAD of the `if State.pending_decision then
                -- return` guard at phases.lua:368, so it walks straight into
                -- _prompt_activate -> set_pending_decision.
                --
                -- Without rescue_on_clobber that displacement drops this entry
                -- through on_refused -> finish_with(nil) -> hand[#hand]: the
                -- opponent watches the pick panel appear and vanish in the same
                -- tick, never gets to answer, and the engine silently takes the
                -- last card -- precisely the behaviour Jinx was rewritten to
                -- remove. So the sync branch opts IN: displaced, the entry goes
                -- back to the HEAD of State._decision_queue and is promoted
                -- again the moment the displacer resolves. Deferral is safe
                -- here and ONLY here -- with no continuations table there is no
                -- suspended defeat behind the prompt, so a later resurface
                -- costs ordering and nothing else.
                _prompt_jinx_discard(opponent, source_label, function() end, true)
            end
        elseif def.effect == "gain_echo" then
            -- S213 Echoing: the defeat half, action phase only, to the defeated unit's owner (its controller).
            if State.current_phase ~= "action" then
                return
            end
            local pk = defeated_unit.owner
            local lvl = effect.level or 1
            local name = defeated_unit.card_name or data.unit_id
            if type(data.continuations) == "table" then
                -- queued like Essence Binder's echo (section 14.4: ordered against the owner's other triggers)
                table.insert(data.continuations, function(done)
                    Templates.echoing_gain(pk, lvl, name, "defeated")
                    done()
                end)
            else
                Templates.echoing_gain(pk, lvl, name, "defeated")
            end
        end
    end
end

---S289 (December 2026 FAQ, ATTACK p12: "Is extra damage added directly to an attack considered part of that attack's
---damage? A: Yes."; owner: Devastate and Rend are part of the attack's damage -- a defeated attacker's is not dealt,
---Resistance / Shielded reduce the total once, one instance for wards and Protection). The extra damage of the attack
---`result` of `attacker_id` on `target_id`, read at its damage site, once the result is final (after the hit window's
---conversions: Disembody, Distract, Thunderous Devastation): Devastate N on a critical hit ("This unit deals N extra
---damage on critical hits"); Rend N on the attacker's SECOND melee hit on that enemy this activation ("Whenever this
---unit scores a second melee hit against the same enemy during an activation, it deals N extra damage" -- the hit
---counter, Actions.melee_hits_by, still reads the hits before this one: it counts a hit after its damage; once per
---attacker and enemy per activation, `rend_paid`). Read by the attack paths that paid them before S289 (they fired
---`on_attack_resolved`): the attack action, the free and granted attacks, Fang of the Damned and the skill attacks;
---not by a retaliation, Divine Retribution's attack, a Tempest Scepter path attack or a spell's attack. Returns the
---extra the FIRST time it is read for `result` (the caller adds it to the damage), 0 after; `result.rider_damage` keeps
---it and `result.riders` names the parts, for the logs. Says one line per rider.
---@param attacker_id string
---@param target_id string
---@param attack_type string
---@param result table the resolve_attack result
---@return number extra
function Templates.attack_riders(attacker_id, target_id, attack_type, result)
    if type(result) ~= "table" or result._riders_read then
        return 0
    end
    result._riders_read = true
    return Templates._riders(attacker_id, target_id, attack_type, result, true)
end

---S292 second fix round (review A1): the extra damage Templates.attack_riders WILL add to `result` at its damage site,
---read now without consuming anything: no `_riders_read`, no Rend latch (`rend_paid`), no line. 0 once the riders
---were read (they are in the damage figure already) and for an attack whose path reads none (a retaliation).
---@param attacker_id string
---@param target_id string
---@param attack_type string
---@param result table the resolve_attack result
---@return number extra
function Templates.peek_attack_riders(attacker_id, target_id, attack_type, result)
    if type(result) ~= "table" or result._riders_read then
        return 0
    end
    return Templates._riders(attacker_id, target_id, attack_type, result, false)
end

---The body of Templates.attack_riders; `commit` latches Rend and says the lines (the read), else nothing is written.
---@return number extra
function Templates._riders(attacker_id, target_id, attack_type, result, commit)
    -- (an attacker already defeated deals none of this attack's damage -- Combat.attacker_fallen -- so says nothing;
    -- S289 fix round: one removed WITHOUT being defeated still deals its attack's damage, these riders included)
    local au = State.units[attacker_id]
    if au then
        if (tonumber(au.health) or 1) <= 0 or au._defeating then
            return 0
        end
    elseif not (Combat and Combat._defeated_card) or Combat._defeated_card[attacker_id] then
        return 0
    end
    local extra = 0
    local parts = {}
    local rt = result.result_type
    -- the levels Combat.resolve_attack read with the attack's other numbers (`rider_levels`); a result built
    -- elsewhere reads the attacker's now
    local levels = result.rider_levels
    local function lvl(name)
        if type(levels) == "table" then
            return tonumber(levels[name]) or 0
        end
        if not au then
            return 0
        end
        local v = EffectRegistry and EffectRegistry.has_skill and EffectRegistry.has_skill(attacker_id, name)
        return tonumber(v) or 0
    end
    local dv = (rt == "crit_hit") and lvl("Devastate") or 0
    if dv > 0 then
        extra = extra + dv
        parts[#parts + 1] = { name = "Devastate", amount = dv }
    end
    local ca = State.current_activation
    local rd = (attack_type == "melee" and (rt == "hit" or rt == "crit_hit") and ca) and lvl("Rend") or 0
    if rd > 0 then
        local hits = 0
        if Actions and Actions.melee_hits_by then
            hits = tonumber(Actions.melee_hits_by(attacker_id, target_id)) or 0
        elseif ca.melee_hits then
            hits = tonumber(ca.melee_hits[target_id]) or 0
        end
        if commit then
            ca.rend_paid = ca.rend_paid or {}
        end
        local paid = (ca.rend_paid and ca.rend_paid[attacker_id]) or {}
        if hits == 1 and not paid[target_id] then
            if commit then
                ca.rend_paid[attacker_id] = paid
                paid[target_id] = true
            end
            extra = extra + rd
            parts[#parts + 1] = { name = "Rend", amount = rd }
        end
    end
    if extra <= 0 then
        return 0
    end
    if not commit then
        return extra
    end
    result.rider_damage = extra
    result.riders = parts
    local u = State.units[attacker_id]
    for _, p in ipairs(parts) do
        local line = string.format(
            "%s's %s adds %d damage to the attack.",
            tostring(u and u.card_name or attacker_id),
            p.name,
            p.amount
        )
        if printToAll then
            printToAll(line, { r = 1, g = 0.85, b = 0.6 })
        end
        if GameLog and GameLog.note then
            pcall(GameLog.note, line)
        end
    end
    return extra
end

---S213 Echoing: seat `pk` gains `n` echo because `card` was `how` ("defeated" or "banished").
---@param pk string
---@param n integer
---@param card string
---@param how string
function Templates.echoing_gain(pk, n, card, how)
    local p = State.players and State.players[pk]
    if not p or type(n) ~= "number" or n <= 0 then
        return
    end
    p.echo = (p.echo or 0) + n
    local line = "Echoing: "
        .. tostring(card)
        .. " was "
        .. tostring(how)
        .. " -- "
        .. tostring(pk)
        .. " gains "
        .. n
        .. " echo."
    if printToAll then
        printToAll(line, { r = 0.6, g = 0.8, b = 1 })
    end
    -- S215 fix round: the game log's line (the Echo change itself is the log's own next line)
    if GameLog and GameLog.note then
        local seat = (GameLog.seat and GameLog.seat(pk)) or tostring(pk)
        GameLog.note(
            "Echoing: " .. tostring(card) .. " was " .. tostring(how) .. " -- " .. seat .. " gains " .. n .. " Echo"
        )
    end
    if UI_Engine and UI_Engine.update then
        UI_Engine.update()
    end
end

---The printed level of `skill` on `card_name`'s CARD_DB row, or nil.
---@param card_name string
---@param skill string
---@return integer|nil
function Templates.card_skill_level(card_name, skill)
    local card = CARD_DB and CARD_DB[card_name]
    for _, s in ipairs((card and card.skills) or {}) do
        local sn = type(s) == "table" and s.name or s
        if sn == skill then
            return type(s) == "table" and (s.level or 1) or 1
        end
    end
    return nil
end

---S213 Echoing: the banish half, called by the banish seam (Spells.note_banished) for every banish event. A card
---whose printed skills include Echoing N, banished in the action phase from any zone, gives its owner (the pile's
---seat) N echo. Not for a defeat that banishes (Reaper's Edge: the defeat half paid; ruling 14, 2 once). A reload's
---settle pays like a live banish (S215 fix round): a settle runs only for a terminal the save caught before it ran,
---so the banish it completes was never reported and nothing was paid (today only spell cards are ever settled).
---@param ev table the seam's event
function Templates.echoing_on_banished(ev)
    if type(ev) ~= "table" or ev.phase ~= "action" or ev.defeated then
        return
    end
    for _, card in ipairs(ev.cards or {}) do
        local lvl = Templates.card_skill_level(card, "Echoing")
        if lvl then
            Templates.echoing_gain(ev.owner, lvl, card, "banished")
        end
    end
end

-- =========================================================
-- On-attack-resolved trigger conditions
-- =========================================================

local _attack_trigger_checks = {
    defeat_melee_nearby = function(data, effect)
        -- Defeated enemy with melee, and the defeated enemy was nearby (within 1")
        -- S126: or a PROTECTION absorber this attack's damage defeated, nearby
        -- the attacker. July 2026 FAQ p35, CLEAVE + PROTECTION: "If a unit with
        -- Cleave attacks an enemy, and another enemy that is nearby the attacker
        -- is defeated as a result of using Protection to absorb the damage, does
        -- the attacker gain a free melee attack from its Cleave ability? A: Yes."
        -- (one not nearby: "A: No."). Cleave only -- `defeated` is unchanged.
        if data.protection_defeated_nearby == true and data.attack_type == "melee" then
            return data.attacker_id == effect.unit_id
        end
        if not data.defeated then
            return false
        end
        if data.attack_type ~= "melee" then
            return false
        end
        if data.attacker_id ~= effect.unit_id then
            return false
        end
        -- S55 review #4: the "nearby" clause was never checked. The body is
        -- off the board by the time this fires, so Actions.perform_attack
        -- measures it before removal and sends `defeated_nearby`; a Rush of
        -- Salvation absorber killed on the far side of the defender is a
        -- melee kill that is NOT nearby. Emitters that do not send the key
        -- (free / granted / fang attacks, direct-fire specs) keep the old
        -- reading.
        if data.defeated_nearby == false then
            return false
        end
        return true
    end,

    defeat_any = function(data, effect)
        return data.defeated and data.attacker_id == effect.unit_id
    end,

    hit_deals_damage = function(data, effect)
        if data.attacker_id ~= effect.unit_id then
            return false
        end
        local rt = data.result and data.result.result_type
        if not (rt == "hit" or rt == "crit_hit") then
            return false
        end
        -- S295 (Energy Drain: "scores a hit that DEALS damage"): the damage the attack actually dealt
        -- (`dealt_to`, booked by Combat.note_attack_dealt after reductions and preventions, an absorber's share
        -- included -- the rulings at decisions.md on Stone's Dominance / Thunderous Devastation), not the rolled
        -- figure. A fully prevented hit deals nothing. Nothing booked for the defender (an emitter that never
        -- reached the damage step): the rolled damage, as before.
        local dealt = nil
        if type(data.result.dealt_to) == "table" and data.target_id ~= nil then
            dealt = tonumber(data.result.dealt_to[data.target_id])
        end
        if dealt == nil then
            dealt = tonumber(data.result.damage) or 0
        end
        return dealt > 0
    end,

    hit_against = function(data, effect)
        if data.target_id ~= effect.unit_id then
            return false
        end
        local rt = data.result and data.result.result_type
        return rt == "hit" or rt == "crit_hit"
    end,

    graze_against = function(data, effect)
        if data.target_id ~= effect.unit_id then
            return false
        end
        local rt = data.result and data.result.result_type
        return rt == "graze"
    end,

    always = function(data, effect)
        return data.attacker_id == effect.unit_id
    end,
}

---Can `defender_id`'s triggered retaliation (Counterattack / Riposte) reach
---`attacker_id`? A retaliation is a MELEE attack (July 2026 RB p13 / p27), so:
---the attacker within the defender's melee reach (Combat.retaliation_range,
---rim-to-rim and in LoE via Movement.is_within), the defender has printed melee
---stats (S52 CA-27: Shriekers / Totem / Penitent cannot perform it), and it is
---not Ranged Only (S121: "This unit cannot perform melee attacks of any kind.").
---Split out in S125 so Divine Retribution's attack (legacies.lua) asks the
---same question the on_attack_resolved template asks.
---S259 (owner, 2026-12-17): and the defender is not a unit of the real owner of
---an attacker Entrap the Mind controls -- the real owner's units do not
---Counterattack or Riposte their own unit. Every Counterattack / Riposte answer
---asks here (the template below, Templates.answer_card_attack, Divine
---Retribution's counter step, the agent view's exposure read).
---@param defender_id string
---@param attacker_id string
---@return boolean
function Templates.retaliation_reaches(defender_id, attacker_id)
    if not (State.units[defender_id] and State.units[attacker_id]) then
        return false
    end
    if State.is_real_owner_unit_of_controlled(defender_id, attacker_id) then
        return false
    end
    local range = Combat.retaliation_range(defender_id)
    return Movement.is_within(attacker_id, defender_id, range)
        and not (Combat.has_melee_stats and not Combat.has_melee_stats(defender_id))
        and not (EffectRegistry and EffectRegistry.has_skill(defender_id, "Ranged Only"))
end

---S146 R3 (owner ruling 2026-11-17): Counterattack / Riposte answer the attacks
---the cards Trial of Stone, Rebounding Throw and Tempest Scepter make. SKILL_DB
---"Counterattack": "Whenever a hit is scored against this unit, it may
---retaliate after the damage resolves."; "Riposte": "Whenever a graze is scored
---against this unit, it may retaliate after the damage resolves." Those paths
---fire no on_attack_resolved (converting them is unruled), so this asks the
---same question the on_attack_resolved template asks -- the same trigger checks
---(`hit_against` / `graze_against`: a critical graze is neither), the same
---reach (Templates.retaliation_reaches) -- and swings through the same
---Combat.resolve_retaliation (kind "retaliation": the offer's "may", the
---resolve-time reach re-check; it fires no on_attack_resolved, so the answer
---is never answered in turn). Call it after the attack's damage and defeat have
---resolved; a defender the attack defeated, or one whose own defeat is
---resolving, does not answer. Only an ENEMY of the attacker answers (standing
---behaviour: a retaliation answers engaged enemies, RB p13; the attacks these
---cards make at an ally were never answered). `done` runs once.
---@param attacker_id string
---@param defender_id string
---@param result table|nil the attack's Combat.resolve_attack result
---@return string|nil name "Counterattack" / "Riposte", or nil when the defender does not answer
function Templates.card_attack_answer(attacker_id, defender_id, result)
    local attacker = State.units[attacker_id]
    local defender = State.units[defender_id]
    -- `defender._defeating` and the `result` type check are DEFENSIVE ONLY: every
    -- caller runs this after the attack's process_defeat has finished (the unit
    -- is then gone from State.units), so no input reaches either today.
    if not (attacker and defender) or defender._defeating or type(result) ~= "table" then
        return nil
    end
    if attacker.owner == defender.owner then
        return nil
    end
    local data = { target_id = defender_id, attacker_id = attacker_id, result = result }
    local effect = { unit_id = defender_id }
    local answer = nil
    for _, name in ipairs({ "Counterattack", "Riposte" }) do
        local def = Templates.DEFINITIONS[name]
        local check = def and _attack_trigger_checks[def.trigger]
        if not answer and check and EffectRegistry.has_skill(defender_id, name) and check(data, effect) then
            answer = name
        end
    end
    if not answer or not Templates.retaliation_reaches(defender_id, attacker_id) then
        return nil
    end
    return answer
end

---S126 / S292 third fix round: did the absorb that took `absorber_id` to 0 defeat it nearby the damage's source unit?
---July 2026 FAQ p35, CLEAVE + PROTECTION: "If a unit with Cleave attacks an enemy, and another enemy that is not
---nearby the attacker is defeated as a result of using Protection to absorb the damage, does the attacker gain a free
---melee attack from its Cleave ability? A: No. Follow-up Question: ... another enemy that is nearby the attacker ...
---A: Yes." Measured before the body leaves. The one rule the Protection absorb applies to an attack
---(`source_context.protection_defeated_nearby`) and to a Trial of Stone swing (`swing_note`).
---@param payload table the on_damage_about_to_be_dealt payload
---@param absorber_id string
---@return boolean
function Templates.absorber_fell_nearby(payload, absorber_id)
    local absorber = State.units[absorber_id]
    local src = payload and payload.source_unit_id
    return absorber ~= nil
        and (absorber.health or 0) <= 0
        and src ~= nil
        and State.units[src] ~= nil
        and Movement.is_within(src, absorber_id, Config.ENGAGEMENT_RANGE)
end

---Templates.card_attack_answer's answer, swung (S292 third fix round: the check split out, so Trial of Stone can
---tell whether the answer is triggered before it orders it with the swinger's Cleave).
---@param attacker_id string
---@param defender_id string
---@param result table|nil the attack's Combat.resolve_attack result
---@param done fun()
function Templates.answer_card_attack(attacker_id, defender_id, result, done)
    if not Templates.card_attack_answer(attacker_id, defender_id, result) then
        done()
        return
    end
    Combat.resolve_retaliation(defender_id, attacker_id, function()
        done()
    end, "retaliation")
end

---S132: offer Hit and Run's free move to the bearer's owner NOW, through the
---ordinary `action_granted_move` decision. The grant is recorded on the live
---activation's `granted_actions` or, with no activation live (a defeat that
---ended it, e.g. Dire killing the activating enemy), on
---State.end_of_activation_grants -- the two lists execute_granted_move consumes
---from. `done` runs once the move is made or declined. A bearer that is gone
---offers nothing.
---@param bid string the Hit and Run bearer
---@param done fun()
function Templates.offer_hit_and_run(bid, done)
    if not (State.units[bid] and Phases and Phases._prompt_granted_move) then
        done()
        return
    end
    local entry = { unit_id = bid, action = "move", source = "Hit and Run", label = "Hit and Run" }
    local act = State.current_activation
    if act then
        act.granted_actions = act.granted_actions or {}
        table.insert(act.granted_actions, entry)
    else
        State.end_of_activation_grants = State.end_of_activation_grants or {}
        table.insert(State.end_of_activation_grants, entry)
    end
    Phases._prompt_granted_move(entry, function()
        done()
    end)
end

---S132: Hit and Run's on_unit_defeated half. SKILL_DB: "Whenever this unit
---defeats an enemy, it may perform a free move." July 2026 FAQ p27, HIT AND
---RUN: "Can a unit trigger this ability even if it is not its activation?
---(Such as playing the Adrenaline Rush spell) A: Yes." / "Can abilities (such
---as Dire) trigger this ability? A: Yes." A defeat whose killer is the bearer
---and whose unit is an enemy grants one move:
---  * the damage of an attack BY the bearer that fires on_attack_resolved (the
---    lethal context carries `source_context.attack`, not a retaliation): the
---    move is counted on that attack's result (`_hr_kills`) and offered in its
---    on_attack_resolved drain, where it is ordered with Cleave (FAQ p35
---    CLEAVE + HIT AND RUN);
---  * any other defeat (Dire, a splash, a retaliation, Devastate's extra
---    damage, a Protection absorb): offered right after the unit has left play
---    (`payload.after_removal`). The sync arm (no after_removal) offers nothing.
---@param effect table the Hit and Run effect entry
---@return function
local function _create_hit_and_run_defeat_handler(effect)
    return function(data)
        local bid = effect.unit_id
        if data.killer_id ~= bid or not State.units[bid] then
            return
        end
        if data.owner == State.units[bid].owner then
            return
        end
        local lc = data.lethal_context
        local sc = type(lc) == "table" and lc.source_context or nil
        if
            type(lc) == "table"
            and lc.source == "attack"
            and lc.source_unit_id == bid
            and type(sc) == "table"
            and type(sc.attack) == "table"
            and not sc.retaliation
            -- S176: the Divine Retribution attack is attack damage but fires no on_attack_resolved
            and not sc.no_attack_resolved
        then
            sc.attack._hr_kills = sc.attack._hr_kills or {}
            sc.attack._hr_kills[bid] = (sc.attack._hr_kills[bid] or 0) + 1
            return
        end
        if type(data.after_removal) == "table" then
            table.insert(data.after_removal, function(done)
                Templates.offer_hit_and_run(bid, done)
            end)
        end
    end
end

---Recoil-style self damage on `bid` (the async arm): the 4-arg apply_damage, then its defeat, then `done` once.
---Self-inflicted; the opponent scores through the mastery rule. `done` is threaded through the defeat so a
---Death-Throes self-kill's area damage resolves before the caller goes on.
---@param bid string the unit that suffers it
---@param dmg number
---@param skill_name string|nil
---@param done fun()
function Templates.self_damage_then(bid, dmg, skill_name, done)
    if not State.units[bid] then
        done()
        return
    end
    Combat.apply_damage(bid, dmg, { skill_name = skill_name }, function()
        if State.units[bid] and Combat.check_defeat(bid) then
            Combat.process_defeat(bid, nil, done)
        else
            done()
        end
    end)
end

---S288 (December 2026 FAQ p50, TEMPEST SCEPTER + RECOIL): "Q: Does each individual ranged attack performed through
---Tempest Scepter trigger Recoil? A: Yes." A Tempest Scepter path attack fires no on_attack_resolved (it would
---re-trigger the Scepter), so the bearer's Recoil ("Whenever this unit resolves an attack, it suffers 1 damage",
---the template's `damage`) is applied here, by the path drain, after that path attack's outcome. Only the Scepter's
---extra attacks call this: Trial of Stone, Rebounding Throw, Divine Retribution's attack and retaliations are
---unchanged (not named by the entry).
---@param attacker_id string the Scepter's bearer
---@param done fun()
function Templates.tempest_recoil_then(attacker_id, done)
    local lvl = State.units[attacker_id] and EffectRegistry and EffectRegistry.has_skill(attacker_id, "Recoil")
    if not lvl then
        done()
        return
    end
    local def = Templates.DEFINITIONS and Templates.DEFINITIONS["Recoil"]
    Templates.self_damage_then(attacker_id, (def and def.damage) or 1, "Recoil", done)
end

---Create an on-attack-resolved handler.
---@param effect table Effect entry
---@param def table Definition entry
---@return function
local function _create_on_attack_resolved_handler(effect, def)
    return function(data)
        -- Check trigger condition
        local check = _attack_trigger_checks[def.trigger]
        if not check or not check(data, effect) then
            return
        end

        -- Apply effect. Cleave and Hit and Run QUEUE (S132 / S130): each is a
        -- section 14.4 trigger of this ordered fire, ordered with the
        -- attacker's other triggers and the defender's side.
        if def.effect == "free_melee_attack" then
            -- S132: Cleave is a TRIGGER of this ordered fire, not a flag drained
            -- after the attack. July 2026 FAQ p27, CLEAVE: "When a unit with this
            -- ability defeats an enemy, can they perform their free attack at any
            -- future point of that activation? A: No. The unit must perform their
            -- free attack action immediately after defeating said enemy." FAQ p35,
            -- CLEAVE + HIT AND RUN: "... can I choose the order in which both
            -- abilities would resolve? A: Yes." FAQ p35, CLEAVE + PROTECTION +
            -- COUNTERATTACK: "If a unit with Cleave attacks and hits an enemy with
            -- Counterattack, and a second enemy that is nearby the attacker is
            -- defeated as a result of using Protection to absorb the damage from
            -- the hit, therefore triggering both Cleave and Counterattack, which
            -- of these abilities resolve first? A: The player with initiative
            -- chooses." (rulebook 14.4: different owners -> the initiative player
            -- chooses which player resolves all their effects first.) The thunk
            -- raises the existing `cleave_attack` decision through
            -- Phases._drain_cleave_attacks and its done() runs once the free
            -- attack (and its own chain) is over. Only the ACTIVE unit's Cleave
            -- (Actions.perform_attack refuses any other); a plain fire (no
            -- continuations table) keeps the flag.
            local bid = effect.unit_id
            local act = State.current_activation
            if
                type(data.continuations) == "table"
                and Phases
                and Phases._drain_cleave_attacks
                and act
                and act.unit_id == bid
            then
                table.insert(data.continuations, function(done)
                    local a = State.current_activation
                    if not (State.units[bid] and a and a.unit_id == bid) then
                        done()
                        return
                    end
                    a.free_melee_attack = true
                    -- The free attack is not part of a charge whose attack it
                    -- follows (Brutal Charge's +2 / Knockback, the "charge" roll):
                    -- the charge flag is lowered for it and restored after.
                    local was_charging = a.is_charging
                    a.is_charging = false
                    Phases._drain_cleave_attacks(bid, function()
                        if State.current_activation == a then
                            a.is_charging = was_charging
                        end
                        done()
                    end, { in_drain = true })
                end)
            elseif
                type(data.continuations) == "table"
                and data.free_source ~= "reactive_charge"
                and data.free_source ~= "cleave_retaliation"
                and Phases
                and Phases._drain_retaliation_cleave
                and not (act and act.unit_id == bid)
            then
                -- S292 fix round (ring D, owner 2026-12-24: "follow the texts"):
                -- no text limits Cleave to an attack kind, so ANY kill by a melee
                -- attack of a non-active Cleave bearer is answered here -- a
                -- granted attack, an Overwatch shot made in melee, a Spellbreaker
                -- or Bloodboil attack (every attack that fires on_attack_resolved;
                -- Trial of Stone, Rebounding Throw, Divine Retribution's attack and
                -- the Tempest Scepter path attacks fire none, combat.lua's
                -- on_attack_outcome note; a Trial of Stone swing's Cleave is
                -- driven by its resolver, spells.lua _spell_swing_cleave, S292
                -- second fix round D2). The reactive charge's attack and
                -- Cleave's own chain drive their own Cleave (`free_source`), so
                -- each kill is answered once. Retaliations fire
                -- on_retaliation_resolved and keep their own path (combat.lua).
                -- S292 (owner ruling 2026-12-24, F.md F14): Cleave has no
                -- activation limit ("Whenever this unit defeats a nearby enemy
                -- with a melee attack"), so a kill by a NON-active unit's attack
                -- -- a granted attack (Adrenaline Rush, Valorous Command, Battle
                -- Cry, Dreadful Command; this branch keys on the bearer not being
                -- the active unit, not on the attack's kind) -- is answered through
                -- the path a retaliation kill already uses (no activation grant
                -- flag; the prompt is the attacker's seat). The reactive charge
                -- and Cleave's own chain drive their own Cleave; the other free
                -- attacks (Overwatch, Spellbreaker, Bloodboil) are unchanged.
                -- Divine Retribution's
                -- attack fires no on_attack_resolved, so it still gives none
                -- (owner, 2026-12-17).
                table.insert(data.continuations, function(done)
                    if not State.units[bid] then
                        done()
                        return
                    end
                    -- S292 fix round (ring E2): no retaliation took place; the line says "Cleave".
                    Phases._drain_retaliation_cleave(bid, done, { not_retaliation = true })
                end)
            elseif act and act.unit_id == bid then
                -- S201: one boolean, shared with Rushdown's extra attack (banked
                -- with `free_melee_source` in Phases._action_charge_execute's
                -- after_attack). A Rushdown bank after this unlabelled flag
                -- would relabel it and the unit would get one attack, not two.
                -- Unreachable today: the charge attack goes through
                -- Actions.perform_attack, whose fire carries continuations.
                act.free_melee_attack = true
            end
            Events.fire("on_free_action_granted", {
                unit_id = effect.unit_id,
                action = "melee_attack",
                source = "Cleave",
            })
        elseif def.effect == "free_move" then
            -- S130 (item C, partial): Hit and Run, "Whenever this unit defeats
            -- an enemy, it may perform a free move." (SKILL_DB). July 2026 FAQ
            -- p27, HIT AND RUN: "Can a unit trigger this ability even if it is
            -- not its activation? ... A: Yes."; FAQ p34, ONSLAUGHT + HIT AND
            -- RUN: "... can they perform a move from Hit and Run before
            -- performing their next Onslaught attack? A: Yes." So the move is
            -- offered AT the defeat (a queued trigger, one per defeat, for any
            -- attacker with the skill, active or not), never banked as the
            -- activation's `free_move` flag. A plain fire (no continuations
            -- table: a direct-fire harness) keeps the old flag.
            -- S132: the move no longer needs a live activation (FAQ p27 "even if
            -- it is not its activation ... A: Yes."), and it is offered once PER
            -- DEFEAT this attack's damage made (`result._hr_kills`, counted by
            -- the bearer's on_unit_defeated handler, Templates.hit_and_run_on_defeat;
            -- absent -- a direct fire -- reads as one).
            local bid = effect.unit_id
            if type(data.continuations) == "table" and Phases and Phases._prompt_granted_move then
                local n = 1
                local kills = type(data.result) == "table" and data.result._hr_kills or nil
                if type(kills) == "table" and kills[bid] then
                    n = math.max(1, kills[bid])
                    kills[bid] = nil
                end
                for _ = 1, n do
                    table.insert(data.continuations, function(done)
                        Templates.offer_hit_and_run(bid, done)
                    end)
                end
            elseif State.current_activation and State.current_activation.unit_id == effect.unit_id then
                State.current_activation.free_move = true
            end
            Events.fire("on_free_action_granted", {
                unit_id = effect.unit_id,
                action = "move",
                source = "Hit and Run",
            })
        elseif def.effect == "recover_health" then
            -- Energy Drain. S71 (register D-22, game_rules section 14.4): the
            -- gate (hit_deals_damage) ran above at fire time; the heal itself
            -- QUEUES when the emitter seeds a continuations table, so
            -- Events.fire_ordered can capture it as a trigger and offer its
            -- order against the bearer's other triggers (Recoil: at full HP
            -- heal-first wastes the heal, at 1 HP Recoil-first kills the
            -- bearer). recover_health returns on a missing unit, so a bearer
            -- defeated earlier in the drain makes this thunk a no-op. A plain
            -- fire (no table) heals inline as before.
            local bid = effect.unit_id
            local lvl = effect.level
            -- S312 (triage6 L14): the heal's game-log line names its cause (GameLog.cause reads skill_name; Empower
            -- Healing reads only a spell source, so nothing else changes)
            local hctx = { skill_name = effect.skill_name }
            if type(data.continuations) == "table" then
                table.insert(data.continuations, function(done)
                    Combat.recover_health(bid, lvl, hctx)
                    done()
                end)
            else
                Combat.recover_health(bid, lvl, hctx)
            end
        elseif def.effect == "retaliate" then
            -- Defender retaliates against attacker. Events.fire is sync
            -- but Combat.resolve_retaliation is async (awaits the
            -- retaliator's physical die). If we called resolve_retaliation
            -- here, Events.fire would return before the die rolled, the
            -- attack callback would run, and the attacker's turn would
            -- hand off to the next player while the retaliation die sat
            -- orphaned. Instead: append this unit to data.retaliators;
            -- Actions.perform_attack drains that list sequentially (with
            -- callbacks) AFTER Events.fire returns, before calling the
            -- attacker's continuation.
            --
            -- Reach gate. S121: a retaliation is a MELEE attack -- July 2026
            -- rulebook p13 "Retaliation is a melee attack that is performed as
            -- a reaction to certain actions performed by engaged enemies."; RB
            -- p27 "Retaliation: A reactive melee attack." So the reach is the
            -- defender's MELEE reach (1", Reach as printed), never its RNG
            -- (the January "ranged defender uses its rng" clause has no July
            -- source -- Combat.retaliation_range).
            --
            -- S75 F2: the formula is Combat.retaliation_range, shared with the
            -- resolution-time re-check in Combat.resolve_retaliation (a push
            -- the section 14.4 order ran first can take the attacker out of
            -- this reach before the retaliation resolves).
            if State.units[effect.unit_id] and State.units[data.attacker_id] then
                if Templates.retaliation_reaches(effect.unit_id, data.attacker_id) then
                    data.retaliators = data.retaliators or {}
                    table.insert(data.retaliators, effect.unit_id)
                elseif Templates.pull_may_bring_in(effect, data) then
                    -- S288 (December 2026 FAQ p52, PULL + COUNTERATTACK): out of reach at the hit, but this
                    -- attack's Pull may bring it in: the Pull's own continuation offers the retaliation once the
                    -- pull is made (Templates.pull_counterattacks_then; Combat.resolve_retaliation re-checks reach).
                    data.pull_counterattackers = data.pull_counterattackers or {}
                    table.insert(data.pull_counterattackers, effect.unit_id)
                end
            end
        elseif def.effect == "self_damage" then
            -- Recoil-style self damage on the attacker. Usually the bearer is the
            -- active (exhausted) attacker, so its own Persist cannot fire — but route
            -- through the continuations queue anyway for pipeline consistency (and the
            -- rare free-attack-by-an-unexhausted-bearer case). Bare fallback when no
            -- continuations table is present.
            local dmg = def.damage or 1
            local bid = effect.unit_id
            if data.continuations then
                table.insert(data.continuations, function(done)
                    Templates.self_damage_then(bid, dmg, effect.skill_name, done)
                end)
            else
                Combat.apply_damage(bid, dmg, { skill_name = effect.skill_name })
                if State.units[bid] and Combat.check_defeat(bid) then
                    Combat.process_defeat(bid, nil)
                end
            end
        end
    end
end

-- =========================================================
-- S75: Reap / Triumphant (on_kill), Mockery, Repelled
-- =========================================================

local function _copy_pos(p)
    if type(p) ~= "table" then
        return nil
    end
    local out = {}
    for k, v in pairs(p) do
        out[k] = v
    end
    return out
end

local function _card_label(uid)
    local u = State.units[uid]
    return (u and u.card_name) or tostring(uid)
end

---Did this defeat payload make `effect`'s bearer the killer of an ENEMY?
---`killer_owner` is captured by process_defeat at entry (the killer may be
---gone by the time a handler runs); the bearer's current owner is the
---fallback for an emitter that does not send it.
local function _killed_an_enemy(data, effect)
    if not data or data.killer_id ~= effect.unit_id then
        return false
    end
    local killer_owner = data.killer_owner
    if not killer_owner then
        local bearer = State.units[effect.unit_id]
        killer_owner = bearer and bearer.owner
    end
    return killer_owner ~= nil and data.owner ~= nil and data.owner ~= killer_owner, killer_owner
end

---Triumphant's count: every OTHER unit on the battlefield, friend or foe,
---rim-to-rim within `range` of the bearer -- never the defeated unit (it is
---still in State.units for the length of its defeat drain). A unit another
---trigger of the same drain defeated has been finalized (removed) before the
---next thunk runs, so it is simply absent. Ruling TR-a (S75 F2): a unit whose
---OWN defeat is still unwinding (`_defeating`, set at process_defeat entry --
---present in State.units but leaving) is not counted either.
local function _triumphant_count(bearer_id, victim_id, range)
    local n = 0
    for uid, u in pairs(State.units) do
        if uid ~= bearer_id and uid ~= victim_id and not u._defeating and Movement.is_within(bearer_id, uid, range) then
            n = n + 1
        end
    end
    return n
end

---Reap ("you score N extra mastery") and Triumphant ("it recovers health
---equal to the number of other units within 6 inches"), both "whenever this
---unit defeats an enemy". Keyed on the engine's killer attribution
---(Combat.process_defeat's killer_id): an attack, a retaliation / free hit, a
---skill attack, Death Throes' splash credited to its dying source.
---
---Reap pays INLINE at the fire (mastery carries no order stake). Triumphant
---QUEUES when the defeat drains (section 14.4 / G35: a Death Throes splash
---earlier in the same drain can remove a unit it would count) and counts at
---RUN time; it queues nothing when it would count nobody at fire time (a
---no-op must not raise an order prompt).
---@param effect table
---@param def table
---@return function
local function _create_on_kill_handler(effect, def)
    return function(data)
        local is_enemy, killer_owner = _killed_an_enemy(data, effect)
        if not is_enemy then
            return
        end
        if def.effect == "score_mastery" then
            -- Ruling (S75 F2): under Entrap the Mind the controlling seat is paid
            -- -- killer_owner is the bearer's CURRENT owner, the controller.
            local player = State.players[killer_owner]
            if not player then
                return
            end
            local amount = effect.level or 1
            player.mastery = (player.mastery or 0) + amount
            if printToAll then
                printToAll(
                    string.format(
                        "Reap: %s defeated %s -- +%d mastery",
                        _card_label(effect.unit_id),
                        tostring(data.card_name or data.unit_id),
                        amount
                    ),
                    { r = 0.8, g = 0.6, b = 1 }
                )
            end
            if UI_Engine and UI_Engine.update then
                UI_Engine.update()
            end
        elseif def.effect == "recover_per_nearby" then
            -- A bearer no longer on the battlefield counts nobody
            -- (Movement.is_within is false for a missing unit), so the gate
            -- below and the run-time count both read 0 for it.
            local bid = effect.unit_id
            local victim = data.unit_id
            local range = def.range or 6
            if _triumphant_count(bid, victim, range) <= 0 then
                return
            end
            local function heal()
                local n = _triumphant_count(bid, victim, range)
                if n > 0 then
                    Combat.recover_health(bid, n)
                end
            end
            if type(data.continuations) == "table" then
                table.insert(data.continuations, function(done)
                    heal()
                    done()
                end)
            else
                heal()
            end
        elseif def.effect == "transmuter" then
            -- S214 (Alekia): the offer is raised from the defeat's drain (queued, so the defeat finishes first);
            -- killer_owner is the seat that controls the bearer.
            local bid = effect.unit_id
            local act = State.current_activation
            if Templates.transmuter_used(act, bid) then
                return
            end
            if type(data.continuations) == "table" then
                table.insert(data.continuations, function(done)
                    Templates.transmuter_offer(bid, killer_owner, act)
                    done()
                end)
            else
                Templates.transmuter_offer(bid, killer_owner, act)
            end
        end
    end
end

---S214 Transmuter: has `bid`'s Transmuter drawn in activation record `act` already (once per activation)? A
---declined draw does not use it up (builder's ruling, Stone's Dominance's reading). Outside any activation (`act`
---nil) there is no latch.
---@param act table|nil
---@param bid string
---@return boolean
function Templates.transmuter_used(act, bid)
    return type(act) == "table" and type(act.transmuter) == "table" and act.transmuter[bid] == true
end

---S214 Transmuter: "you may draw a card. If you do, you may play an extra channel this activation." Raised for the
---seat `pk` that controls the bearer `bid`, once its kill's defeat has drained. No offer on an empty deck, nor for an
---undriven bot seat. Accepted: one card drawn (Phases.draw_card), the latch set on `act`, and -- when `act` is an
---activation of a unit `pk` controls -- the extra channel granted (`act.transmuter_channel_for = pk`, read by
---Spells.transmuter_extra_holds; it lifts the one-channel limit only, ruling 8). Both ride the activation record. A
---reload at the offer loses it (ability_choice is Flow class B).
---@param bid string
---@param pk string|nil
---@param act table|nil the activation the kill happened in
function Templates.transmuter_offer(bid, pk, act)
    local p = pk and State.players and State.players[pk]
    if not p or Templates.transmuter_used(act, bid) then
        return
    end
    local u = State.units[bid]
    local card = (u and u.card_name) or "Transmuter"
    if #(p.deck or {}) == 0 then
        if printToAll then
            printToAll(
                "[Transmuter] "
                    .. ((GameLog and GameLog.seat and GameLog.seat(pk)) or tostring(pk))
                    .. "'s deck is empty -- no card to draw.",
                { r = 1, g = 0.8, b = 0.4 }
            )
        end
        return
    end
    if State.bot_undriven and State.bot_undriven(pk) then
        return
    end
    local own = false
    if type(act) == "table" then
        local au = State.units[act.unit_id]
        own = (au and au.owner == pk) or (act.owner == pk) or false
    end
    local text = card .. " defeated an enemy: you may draw a card."
    if own then
        text = text .. " If you do, you may play an extra channel this activation."
    else
        text = text .. " (Not your activation: no extra channel.)"
    end
    Templates.ability_choice({
        player_key = pk,
        unit_id = bid,
        source = "Transmuter",
        card_name = card,
        title = "Transmuter: draw a card?",
        text = text,
        options = {
            { key = "draw", label = "Draw a card" },
            { key = "decline", label = "Decline", decline = true },
        },
        default = "decline",
        data = { extra_channel = own },
        rescue_on_clobber = true,
        live = function()
            local pl = State.players[pk]
            return not Templates.transmuter_used(act, bid) and pl ~= nil and #(pl.deck or {}) > 0
        end,
        on_choice = function(key)
            if key ~= "draw" or Templates.transmuter_used(act, bid) then
                return
            end
            local pl = State.players[pk]
            if not pl or #(pl.deck or {}) == 0 then
                return
            end
            if type(act) == "table" then
                act.transmuter = act.transmuter or {}
                act.transmuter[bid] = true
            end
            Phases.draw_card(pk)
            local granted = own and State.current_activation == act
            if granted then
                act.transmuter_channel_for = pk
            end
            -- S219 (L2): the seat's name, and a game-log line; never the drawn card's name (a hand is hidden).
            local seat = (GameLog and GameLog.seat and GameLog.seat(pk)) or tostring(pk)
            local tail = granted and " and may play an extra channel this activation" or ""
            if printToAll then
                printToAll("Transmuter: " .. seat .. " draws a card" .. tail .. ".", { r = 0.6, g = 0.8, b = 1 })
            end
            if GameLog and GameLog.note then
                GameLog.note("Transmuter: " .. seat .. " draws a card" .. tail)
            end
            if UI_Engine and UI_Engine.update then
                UI_Engine.update()
            end
        end,
    })
end

---Mockery: "Whenever an enemy within 6 inches resolves a graze, its owner
---loses 2 echo. If it's a critical graze, you also draw a card." Graze OR
---critical graze, on any attack the enemy resolves -- on_attack_outcome
---(S75 F2), which fires at every resolution: its own attack, a retaliation /
---free hit, Trial of Stone, Rebounding Throw, Divine Retribution, Tempest
---Scepter's path attacks. A hit Distract turned into a critical graze
---(`distracted`) counts as a critical graze: the echo loss AND the draw
---(ruling m3; result_type is left as scored).
---Measured bearer-to-attacker, rim-to-rim, when the attack resolves; the
---bearer must still be on the battlefield (a graze that defeated it has
---removed it). INLINE: an echo loss floored at 0 and a draw carry no order
---stake. The amount is the printed level (Mockery 2).
---@param effect table
---@param def table
---@return function
local function _create_mockery_handler(effect, def)
    return function(data)
        if type(data) ~= "table" then
            return
        end
        local attacker_id = data.attacker_id
        local rt = data.result_type
        if rt == nil and type(data.result) == "table" then
            rt = data.result.result_type
        end
        local crit = rt == "crit_graze" or data.distracted == true
        if rt ~= "graze" and not crit then
            return
        end
        local bearer = State.units[effect.unit_id]
        local attacker = attacker_id and State.units[attacker_id]
        if not bearer or not attacker or attacker.owner == bearer.owner then
            return
        end
        local range = def.range or 6
        if not Movement.is_within(effect.unit_id, attacker_id, range) then
            return
        end
        local loser = State.players[attacker.owner]
        local amount = effect.level or 1
        local lost = 0
        if loser then
            local before = loser.echo or 0
            loser.echo = math.max(0, before - amount)
            lost = before - loser.echo
        end
        if printToAll then
            printToAll(
                string.format(
                    'Mockery: %s grazed within %s" of %s -- its owner loses %d echo%s',
                    _card_label(attacker_id),
                    tostring(range),
                    _card_label(effect.unit_id),
                    lost,
                    crit and "; a critical graze, so a card is drawn" or ""
                ),
                { r = 0.8, g = 0.6, b = 1 }
            )
        end
        if crit and Phases and Phases.draw_card then
            Phases.draw_card(bearer.owner)
        end
        if UI_Engine and UI_Engine.update then
            UI_Engine.update()
        end
    end
end

---S211 (Mad Jonru): `pk` discards the top `n` cards of their deck -- min(n,
---#deck), top first (deck[1]) -- to their discard pile. A discard is not a
---draw: a short or empty deck discards what it has and is never a loss
---(Salvage's SV-a). The logical move is made at once; the physical cards follow
---through Phases.mirror_deck_takes_no_shuffle (a failed take is repaired to the
---deck top and is not reported). on_card_discarded fires per card that left,
---with `source`, and one chat line names them. `on_done(names)` runs exactly
---once with the cards that left (an empty list for an empty deck).
---@param pk string
---@param n number
---@param source string the ability (the event's `source`, the chat label)
---@param on_done fun(names: string[])|nil
---@return string[] milled the cards taken off the deck now
function Templates.mill(pk, n, source, on_done)
    local reported = false
    local function finish(names)
        if reported then
            return
        end
        reported = true
        if on_done then
            on_done(names)
        end
    end
    local p = State.players and State.players[pk]
    local milled = {}
    if not p or type(p.deck) ~= "table" then
        finish({})
        return milled
    end
    p.discard = p.discard or {}
    local count = math.min(tonumber(n) or 0, #p.deck)
    for _ = 1, count do
        local c = table.remove(p.deck, 1)
        table.insert(p.discard, c)
        milled[#milled + 1] = c
    end
    if #milled == 0 then
        finish({})
        return milled
    end
    local function after(results)
        local names = {}
        for i, c in ipairs(milled) do
            local r = type(results) == "table" and results[i] or nil
            if r == nil or r.ok then
                names[#names + 1] = c
                pcall(Events.fire, "on_card_discarded", { player_key = pk, card_name = c, source = source })
            end
        end
        -- S219 (L2): the seat's name (GameLog.seat), never its key; and a game-log line (the cards are public: they go
        -- to the discard face up).
        local seat = (GameLog and GameLog.seat and GameLog.seat(pk)) or tostring(pk)
        local what = (#names == 1) and "card" or (#names .. " cards")
        if #names > 0 and printToAll then
            printToAll(
                string.format(
                    "[%s] %s discards the top %s of their deck: %s.",
                    tostring(source),
                    seat,
                    what,
                    table.concat(names, ", ")
                ),
                { r = 0.85, g = 0.6, b = 1 }
            )
        end
        if #names > 0 and GameLog and GameLog.note then
            GameLog.note(
                string.format(
                    "%s: %s discards the top %s of their deck (%s)",
                    tostring(source),
                    seat,
                    what,
                    table.concat(names, ", ")
                )
            )
        end
        finish(names)
    end
    local takes = {}
    for _, c in ipairs(milled) do
        takes[#takes + 1] = { name = c, dest = "discard" }
    end
    if not (Phases and Phases.mirror_deck_takes_no_shuffle) then
        after(nil)
        return milled
    end
    local ok = pcall(Phases.mirror_deck_takes_no_shuffle, pk, takes, function(results)
        local ok_body = pcall(after, results)
        if not ok_body then
            finish(milled)
        end
    end)
    if not ok then
        finish(milled)
    end
    if UI_Engine and UI_Engine.update then
        pcall(UI_Engine.update)
    end
    return milled
end

---S211: Unnerve N on the bearer `effect.unit_id`: a graze scored against it
---(on_attack_outcome, `result_type == "graze"`: a hit, a critical hit and a
---critical graze are not; a graze whose damage is prevented still is) makes
---the attacker's owner (read when the attack resolves) discard the top N cards
---of their deck. Queued on the ordered fire's continuations when there is one
---(a section 14.4 trigger of the bearer's seat), inline otherwise.
---
---A LETHAL graze (owner's ruling 2026-12-08: the card has no "after the damage
---resolves" clause, unlike Riposte) still discards. Every attack path fires
---on_attack_outcome only after the damage AND the defeat, and the defeat's
---removal deregisters the bearer's handlers (Combat.process_defeat ->
---EffectRegistry.deregister_unit), so the outcome half never sees a bearer the
---graze killed. The defeat half (`_create_unnerve_defeat_handler`) answers that
---case on on_unit_defeated, which fires while the bearer and its handlers are
---still in play. Each half marks the attack's result table
---(`_unnerve_done[bearer]`), so one graze discards once whichever half sees it.
---@param effect table
---@param data table the payload whose continuations (if any) take the discard
---@param attack table|nil the resolve_attack result (marked once per bearer)
---@param attacker_id string|nil
local function _unnerve_fire(effect, data, attack, attacker_id)
    if type(attack) == "table" then
        attack._unnerve_done = attack._unnerve_done or {}
        if attack._unnerve_done[effect.unit_id] then
            return
        end
    end
    local attacker = attacker_id and State.units[attacker_id]
    local pk = attacker and attacker.owner
    if not pk or not State.units[effect.unit_id] then
        return
    end
    if type(attack) == "table" then
        attack._unnerve_done[effect.unit_id] = true
    end
    local n = effect.level or 2
    if type(data.continuations) == "table" then
        table.insert(data.continuations, function(done)
            Templates.mill(pk, n, "Unnerve", function()
                done()
            end)
        end)
    else
        Templates.mill(pk, n, "Unnerve")
    end
end

---@param effect table
---@return function
local function _create_unnerve_handler(effect)
    return function(data)
        if type(data) ~= "table" or data.target_id ~= effect.unit_id then
            return
        end
        local rt = data.result_type
        if rt == nil and type(data.result) == "table" then
            rt = data.result.result_type
        end
        if rt ~= "graze" then
            return
        end
        _unnerve_fire(effect, data, data.result, data.attacker_id)
    end
end

---The defeat half of Unnerve: the bearer defeated by the damage of an attack
---that scored a graze against it. The lethal damage context names the attack
---(`source_context.attack` on every attack path, the retaliation's included;
---`dealt_for` on Trial of Stone's swings) and its attacker (`source_unit_id`).
---@param effect table
---@return function
local function _create_unnerve_defeat_handler(effect)
    return function(data)
        if type(data) ~= "table" or data.unit_id ~= effect.unit_id then
            return
        end
        local lc = data.lethal_context
        if type(lc) ~= "table" then
            return
        end
        local sc = type(lc.source_context) == "table" and lc.source_context or nil
        local attack = (sc and type(sc.attack) == "table" and sc.attack) or lc.dealt_for
        if type(attack) ~= "table" or attack.result_type ~= "graze" then
            return
        end
        _unnerve_fire(effect, data, attack, lc.source_unit_id)
    end
end

---Repelled: "Whenever this unit resolves a ranged attack, push it N inches
---away from the defender." THIS unit's own ranged attacks only
---(on_attack_outcome, attack_type "ranged", `retaliation` false -- S75 F2: on
---every path, Rebounding Throw and Tempest Scepter's path attacks included);
---a retaliation is a separate resolution and never pushes. Every result pushes.
---The full printed distance through the forced-push primitive (G30: stops on
---contact), QUEUED when the emitter drains so section 14.4 orders it against
---the attack's other triggers (Athan's own Recoil, a Counterattack).
---
---A defender DEFEATED by the attack has left State.units before
---on_attack_resolved fires, so the bearer's own kills are remembered at
---on_unit_defeated (the body is still there) and the push is measured from
---that last position. Returns the two handlers.
---@param effect table
---@return function on_defeat, function on_resolved
local function _create_repelled_handlers(effect)
    local last_kill_pos = {}
    local function on_defeat(data)
        if not data or data.killer_id ~= effect.unit_id then
            return
        end
        local victim = State.units[data.unit_id]
        if victim then
            last_kill_pos[data.unit_id] = _copy_pos(victim.position)
        end
    end
    local function on_resolved(data)
        if
            not data
            or data.attacker_id ~= effect.unit_id
            or data.attack_type ~= "ranged"
            or data.retaliation == true
        then
            return
        end
        local defender = State.units[data.target_id]
        local from = (defender and _copy_pos(defender.position)) or last_kill_pos[data.target_id]
        last_kill_pos = {}
        if not from then
            return
        end
        local bid = effect.unit_id
        local inches = effect.level or 1
        -- force_push refuses a unit no longer on the battlefield (a Recoil
        -- ordered first can have killed the bearer).
        -- S205: its own push (Heavy on the bearer does not stop it).
        local function push(conts)
            local b = State.units[bid]
            Movement.force_push(bid, from, inches, { by = b and b.owner, continuations = conts })
        end
        if type(data.continuations) == "table" then
            table.insert(data.continuations, function(done)
                -- S268: the push's queue is drained before done(), so a lethal
                -- Hazardous landing's defeat (Last Wail's offer included)
                -- completes before the attack's drain goes on.
                local conts = {}
                push(conts)
                Events.drain_continuations(conts, done, "on_move_resolved")
            end)
        else
            push(nil)
        end
    end
    return on_defeat, on_resolved
end

-- =========================================================
-- S77 (D-3 batch 3): Sentinel, Unleash, Command Beast
-- =========================================================

---Pay a reactive charge's cost (ruling RC-d): the bearer is exhausted -- it
---will not activate this round. The Overwatch shape (logical flag + HUD mark).
---@param uid string
local function _exhaust_bearer(uid)
    local u = State.units[uid]
    if not u then
        return
    end
    u.exhausted = true
    local obj = u.guid and getObjectFromGUID and getObjectFromGUID(u.guid)
    if obj and HudCompat and HudCompat.set_activated then
        pcall(HudCompat.set_activated, obj, true)
    end
end

---S77 F1 (rules-lens MINOR): picker labels that tell same-named units apart.
---Each entry is `{ label = card name, name = unit id }`; wherever a card name
---appears more than once its label gains the unit's rim-to-rim distance from
---`from_id`, one decimal (`Boneclaw Raider (6.5")`). A unique name keeps its
---plain label. The answer is the `name` (the unit id), never the label.
---@param from_id string the unit the distance is measured from (the bearer)
---@param out table[] entries, edited in place
---@return table[] out
local function _disambiguate_labels(from_id, out)
    local seen = {}
    for _, e in ipairs(out) do
        seen[e.label] = (seen[e.label] or 0) + 1
    end
    for _, e in ipairs(out) do
        if seen[e.label] > 1 then
            local u = State.units[e.name]
            local rim = u
                and Movement.rim_distance_position
                and Movement.rim_distance_position(from_id, u.position, Movement.base_radius_of(u))
            if type(rim) == "number" then
                e.label = string.format('%s (%.1f")', e.label, rim)
            end
        end
    end
    return out
end

---A one-shot wrapper of a drain thunk's done(): every exit funnels through it.
---@param done fun()
---@return fun()
local function _once(done)
    local fired = false
    return function()
        if fired then
            return
        end
        fired = true
        done()
    end
end

---Sentinel: "Whenever an enemy resolves an attack, you may exhaust this unit.
---If you do, it performs a charge against that enemy if able." (Gilded
---Sentries, S77.) Rulings SE-a / RC-a..d:
---  * on_attack_outcome (G41) whose attacker is an enemy of the bearer's
---    CURRENT owner, `retaliation ~= true` (a reactive swing opens no reactive
---    chain -- the SA-b precedent);
---  * QUEUED on the emitter's `continuations` (owned priority 3, so G35 orders
---    it with Recoil / Repelled / a Counterattack). A plain fire -- the four
---    paths with no on_attack_resolved (Trial of Stone, Rebounding Throw,
---    Divine Retribution, Tempest Scepter's path attacks) -- has no queue and
---    is NOT offered: a prompt raised inline there would be clobbered;
---  * offered only when the bearer is on the table, refreshed and not the
---    active unit, AND the charge is valid now (Phases.reactive_charge_able);
---    S92 (M5-ctl-3): a bot seat is asked like any seat;
---  * Yes exhausts, then Phases.reactive_charge against the attacker; the
---    charge re-validates and says one line if it became invalid. The charge's
---    attack is a FREE attack (ruling RC-e): it provokes a Counterattack but
---    opens no swift window -- see Phases.reactive_charge.
---@param effect table
---@return function
local function _create_sentinel_handler(effect)
    return function(data)
        if type(data) ~= "table" or data.retaliation == true then
            return
        end
        if type(data.continuations) ~= "table" then
            return
        end
        local bid = effect.unit_id
        local attacker_id = data.attacker_id
        local bearer = State.units[bid]
        local attacker = attacker_id and State.units[attacker_id]
        if not bearer or not attacker or not attacker.owner or attacker.owner == bearer.owner then
            return
        end
        if not Phases.reactive_charge_ready(bid) or not Phases.reactive_charge_able(bid, attacker_id) then
            return
        end
        local pk = bearer.owner
        -- M5-ctl-3 (S92): a bot seat is asked like any seat (Bot.SPECIFIC.sentinel);
        -- M5-ctl-10: an undriven bot seat declines, as before S92.
        if State.bot_undriven and State.bot_undriven(pk) then
            return
        end

        local function offer_live()
            local b = State.units[bid]
            local a = State.units[attacker_id]
            return b ~= nil
                and a ~= nil
                and b.owner == pk
                and a.owner ~= pk
                and Phases.reactive_charge_ready(bid)
                and Phases.reactive_charge_able(bid, attacker_id)
        end

        table.insert(data.continuations, function(done)
            local fin = _once(done)
            if not offer_live() then
                fin()
                return
            end
            State.enqueue_decision({
                type = "sentinel",
                player_key = pk,
                unit_id = bid,
                context = {
                    unit_id = bid,
                    card_name = bearer.card_name,
                    target_id = attacker_id,
                    target_card = attacker.card_name,
                },
                revalidate = function(_entry)
                    if not offer_live() then
                        fin()
                        return false
                    end
                    return true
                end,
                on_refused = function()
                    fin()
                end,
                callback = function(choice)
                    if not (type(choice) == "table" and choice.charge == true) then
                        fin()
                        return
                    end
                    if not Phases.reactive_charge_ready(bid) then
                        fin()
                        return
                    end
                    _exhaust_bearer(bid)
                    Phases.reactive_charge(bid, attacker_id, function()
                        fin()
                    end, { label = "Sentinel" })
                end,
            })
        end)
    end
end

---Unleash: "Whenever an ally activates nearby this unit, you may exhaust this
---unit. If you do, it may perform a charge if able." (Discordant Voice, S77.)
---Ruling UN-a: another unit the bearer's CURRENT owner owns starts its
---activation rim-to-rim within 1" (nearby, Movement.is_within) of the bearer.
---Queued on the on_activation_start drain (owned priority 3 -- the Necrophage
---shape) with the other activation-start triggers. Offered only when the
---bearer is refreshed and not active and some enemy has an engine-computed
---landing (Phases.reactive_charge_targets -- the one "if able" predicate).
---ONE prompt: pick the charge target (that IS the "yes"), or Decline. The
---bare SYNC arm (a begin_activation with no continuation -- no production
---caller) is not offered.
---@param effect table
---@return function
local function _create_unleash_handler(effect)
    return function(data)
        if type(data) ~= "table" or type(data.continuations) ~= "table" then
            return
        end
        local bid = effect.unit_id
        local aid = data.unit_id
        if not aid or aid == bid then
            return
        end
        local bearer = State.units[bid]
        local ally = State.units[aid]
        if not bearer or not ally or ally.owner ~= bearer.owner then
            return
        end
        local act = State.current_activation
        if not act or act.unit_id ~= aid then
            return
        end
        if not Movement.is_within(bid, aid, Config.MELEE_RANGE or 1) then
            return
        end
        -- S77 F1: "if able" is ONE predicate, the landing the charge will use
        -- (Phases.reactive_charge_targets: validate_charge + the engine-computed
        -- landing). Movement.can_charge_any also gated here and could only ever
        -- DISAGREE wrongly: it tests the melee-reach stop alone, so a flyer whose
        -- reach stop ends on a model (while its base-contact landing is legal)
        -- read "not able" and was never offered (s77_f1_spec G5).
        if not Phases.reactive_charge_ready(bid) then
            return
        end
        if #Phases.reactive_charge_targets(bid) == 0 then
            return
        end
        local pk = bearer.owner
        -- M5-ctl-3 (S92): a bot seat is asked like any seat (Bot.SPECIFIC.unleash);
        -- M5-ctl-10: an undriven bot seat declines, as before S92.
        if State.bot_undriven and State.bot_undriven(pk) then
            return
        end

        local function entries()
            local out = {}
            if State.units[bid] and State.units[bid].owner == pk and Phases.reactive_charge_ready(bid) then
                for _, t in ipairs(Phases.reactive_charge_targets(bid)) do
                    local tu = State.units[t.target_id]
                    out[#out + 1] = { label = tostring(tu and tu.card_name or t.target_id), name = t.target_id }
                end
            end
            return _disambiguate_labels(bid, out)
        end

        table.insert(data.continuations, function(done)
            local fin = _once(done)
            local list = entries()
            if #list == 0 then
                fin()
                return
            end
            State.enqueue_decision({
                type = "unleash",
                player_key = pk,
                unit_id = bid,
                context = {
                    unit_id = bid,
                    card_name = bearer.card_name,
                    entries = list,
                },
                revalidate = function(entry)
                    local now = entries()
                    if #now == 0 then
                        fin()
                        return false
                    end
                    entry.context.entries = now
                    return true
                end,
                on_refused = function()
                    fin()
                end,
                callback = function(choice)
                    local want = type(choice) == "table" and choice.card_name or nil
                    local offered = false
                    for _, e in ipairs(entries()) do
                        if e.name == want then
                            offered = true
                            break
                        end
                    end
                    if not offered then
                        fin()
                        return
                    end
                    _exhaust_bearer(bid)
                    Phases.reactive_charge(bid, want, function()
                        fin()
                    end, { label = "Unleash" })
                end,
            })
        end)
    end
end

---Command Beast candidates for the bearer `bid` (ruling CB-a): every OTHER unit
---its current owner owns whose card carries subtype "Beast" (G5), of rank basic
---or elite, rim-to-rim within `range`, and with a numeric SPD (a stationary unit
---could not move). Sorted by id. Exhausted or ready does not matter. A repeated
---card name is labelled with its rim distance (S77 F1, _disambiguate_labels).
---@param bid string
---@param range number
---@return table[] { label, name }
function Templates.command_beast_entries(bid, range)
    local out = {}
    local bearer = State.units[bid]
    if not bearer then
        return out
    end
    local ids = {}
    for uid, u in pairs(State.units) do
        if uid ~= bid and u.owner == bearer.owner and u.position then
            ids[#ids + 1] = uid
        end
    end
    table.sort(ids)
    for _, uid in ipairs(ids) do
        local u = State.units[uid]
        local card = CARD_DB and CARD_DB[u.card_name]
        local rank = card and card.rank
        if
            (rank == "basic" or rank == "elite")
            and EffectRegistry.card_has_subtype(u.card_name, "Beast")
            and u.stats
            and type(u.stats.spd) == "number"
            and Movement.is_within(bid, uid, range)
        then
            out[#out + 1] = { label = tostring(u.card_name or uid), name = uid }
        end
    end
    return _disambiguate_labels(bid, out)
end

---Command Beast: "Whenever this unit activates, a basic or elite Beast ally you
---own within 6 inches may perform a move." (Irynia and Aratan, S77.) Ruling
---CB-a: at the bearer's activation start its owner may pick ONE candidate
---(Templates.command_beast_entries) or Decline; the pick performs a move through
---the existing granted-move path (Phases._prompt_granted_move ->
---Actions.execute_granted_move: free hits, Overwatch, Hazardous), stamped
---`door = "command_beast"` (a reload abandons it, flow.lua). Moving does not
---exhaust it. Queued on the on_activation_start drain (owned priority 3); the
---bare SYNC arm is not offered.
---@param effect table
---@param def table
---@return function
local function _create_command_beast_handler(effect, def)
    local range = def.range or 6
    return function(data)
        if type(data) ~= "table" or type(data.continuations) ~= "table" then
            return
        end
        local bid = effect.unit_id
        if data.unit_id ~= bid then
            return
        end
        local bearer = State.units[bid]
        local act = State.current_activation
        if not bearer or not act or act.unit_id ~= bid then
            return
        end
        if #Templates.command_beast_entries(bid, range) == 0 then
            return
        end
        local pk = bearer.owner
        -- M5-ctl-3 (S92): a bot seat is asked like any seat (Bot.SPECIFIC.command_beast);
        -- M5-ctl-10: an undriven bot seat declines, as before S92.
        if State.bot_undriven and State.bot_undriven(pk) then
            return
        end

        local function live()
            local a = State.current_activation
            return a == act and State.units[bid] ~= nil
        end

        table.insert(data.continuations, function(done)
            local fin = _once(done)
            if not live() then
                fin()
                return
            end
            local list = Templates.command_beast_entries(bid, range)
            if #list == 0 then
                fin()
                return
            end
            State.enqueue_decision({
                type = "command_beast",
                player_key = pk,
                unit_id = bid,
                context = {
                    unit_id = bid,
                    card_name = bearer.card_name,
                    entries = list,
                },
                revalidate = function(entry)
                    if not live() then
                        fin()
                        return false
                    end
                    local now = Templates.command_beast_entries(bid, range)
                    if #now == 0 then
                        fin()
                        return false
                    end
                    entry.context.entries = now
                    return true
                end,
                on_refused = function()
                    fin()
                end,
                callback = function(choice)
                    local want = type(choice) == "table" and choice.card_name or nil
                    local offered = false
                    for _, e in ipairs(Templates.command_beast_entries(bid, range)) do
                        if e.name == want then
                            offered = true
                            break
                        end
                    end
                    if not offered or not live() then
                        fin()
                        return
                    end
                    local a = State.current_activation
                    a.granted_actions = a.granted_actions or {}
                    local ga = { unit_id = want, action = "move", door = "command_beast" }
                    table.insert(a.granted_actions, ga)
                    -- S191: undoable from the menu, as Relentless Surge (owner,
                    -- 2026-12-03); the take-back re-opens this entry via the drain.
                    Phases._prompt_granted_move(ga, fin, nil, { undoable = true })
                end,
            })
        end)
    end
end

-- =========================================================
-- S200: the generic `ability_choice` prompt, and Stance
-- =========================================================

---An answer's text, trimmed and lower-cased (a non-string is returned as is).
---@param s any
---@return any
local function _choice_norm(s)
    if type(s) ~= "string" then
        return s
    end
    local t = s:gsub("^%s+", ""):gsub("%s+$", "")
    return t:lower()
end

---The option key an `ability_choice` answer names, or nil when it names none of
---`options`. Accepted: the bare key (the bot, the agent, a script), a table
---carrying it as `key`, `card_name` (a card-pick slot click) or `value`, and an
---option's label (the bot's first-option fallback sends a label). S200 fix
---round (F4b): matched trimmed and case-insensitively, for the key and the label.
---@param options table[] { key, label, tooltip?, decline? }
---@param choice any
---@return string|nil
function Templates.ability_choice_key(options, choice)
    local want = choice
    if type(choice) == "table" then
        want = choice.key or choice.card_name or choice.value
    end
    if want == nil then
        return nil
    end
    want = _choice_norm(want)
    for _, o in ipairs(type(options) == "table" and options or {}) do
        if type(o) == "table" and o.key ~= nil and (_choice_norm(o.key) == want or _choice_norm(o.label) == want) then
            return o.key
        end
    end
    return nil
end

---The key an `ability_choice` falls back to (`{auto = true}`, on_refused, the
---Continue fault exit, a mandatory prompt lost to a reload): `default` when it
---names an option, else the option flagged `decline = true`, else the first.
---@param options table[]
---@param default any
---@return string|nil
function Templates.ability_choice_fallback(options, default)
    local first, decline = nil, nil
    for _, o in ipairs(type(options) == "table" and options or {}) do
        if type(o) == "table" and o.key ~= nil then
            if o.key == default then
                return o.key
            end
            first = first or o.key
            if o.decline == true and decline == nil then
                decline = o.key
            end
        end
    end
    return decline or first
end

---How many answers naming no option in a row an `ability_choice` refuses (each
---re-raises the prompt with a chat line) before it takes its fallback. The
---same bound as phases.lua's MAX_UNRECOGNISED_REPROMPTS, for the same reason:
---a sender re-sending a rejected answer (an inline auto-resolver, a
---deterministic bot) must end somewhere, never loop or stall.
Templates.ABILITY_CHOICE_MAX_REFUSALS = 3

---Raise the generic `ability_choice` prompt: labelled buttons, one per option
---(2 to 4), at `o.player_key` -- which may be the seat that is NOT active
---(owner-routed like every owned prompt). The answer is the option's key,
---matched trimmed and case-insensitively against key and label.
---S200 fix round (F4): an option flagged `decline = true` (a "may" the seat can
---refuse) is listed LAST. The FALLBACK (Templates.ability_choice_fallback:
---`o.default`, else the decline option, else the first) is what `{auto =
---true}` (the bot's generic answer, the Continue fault exit), an unrenderable
---prompt (on_refused) and -- for a `mandatory` source -- a reload resolve to.
---An answer that names NO option is REFUSED: the prompt is raised again at
---the head of the queue with a chat line naming the valid answers; after
---Templates.ABILITY_CHOICE_MAX_REFUSALS such answers in a row it takes the
---fallback (never a stall, never a loop). `o.on_choice(key)` runs EXACTLY
---ONCE, with nil only when `o.live` says the moment has passed (the prompt is
---then withdrawn). A prompt lost across a reload never calls back (Flow class
---B); a `mandatory` one is settled by Flow through Templates.settle_lost_choice.
---@param o table { player_key, unit_id, source, card_name?, title?, text?,
---  options = { {key, label, tooltip?, decline?} }, default? = key,
---  mandatory? = bool, data? = plain table (rides in the context, e.g. a
---  level), live? = fn() -> bool, rescue_on_clobber? = bool (S207),
---  on_choice = fn(key|nil) }
function Templates.ability_choice(o)
    local called = false
    local function finish(key)
        if called then
            return
        end
        called = true
        o.on_choice(key)
    end
    local options, declines = {}, {}
    for _, opt in ipairs(o.options or {}) do
        local row = { key = opt.key, label = opt.label, tooltip = opt.tooltip }
        if opt.decline == true then
            row.decline = true
            declines[#declines + 1] = row
        else
            options[#options + 1] = row
        end
    end
    for _, row in ipairs(declines) do
        options[#options + 1] = row
    end
    local fallback = Templates.ability_choice_fallback(options, o.default)
    local refusals = 0
    local function valid_answers()
        local parts = {}
        for _, opt in ipairs(options) do
            parts[#parts + 1] = tostring(opt.key) .. " (" .. tostring(opt.label or opt.key) .. ")"
        end
        return table.concat(parts, ", ")
    end
    -- The raised entry, kept so a refusal can raise a FRESH copy of it (a
    -- decision table is not re-queued: the queue's per-pass guards key on it).
    local raised = nil
    local function remember(entry)
        raised = entry
        return entry
    end
    ---A refused answer: the prompt again, where it stood -- at the HEAD of the
    ---queue (the slot is empty: resolve_decision cleared it before the
    ---callback), so nothing queued behind it (the action menu) jumps ahead.
    ---With the inline auto-resolver the plain enqueue resolves at once,
    ---bounded by `refusals`.
    local function reraise()
        local again = {}
        for k, v in pairs(raised) do
            if type(k) ~= "string" or k:sub(1, 1) ~= "_" then
                again[k] = v
            end
        end
        raised = again
        if not State._decision_auto_resolver and type(State._decision_queue) == "table" then
            again._queued = true
            table.insert(State._decision_queue, 1, again)
            State._drain_decision_queue()
        else
            State.enqueue_decision(again)
        end
    end
    State.enqueue_decision(remember({
        type = "ability_choice",
        player_key = o.player_key,
        unit_id = o.unit_id,
        context = {
            source = o.source,
            unit_id = o.unit_id,
            card_name = o.card_name,
            title = o.title,
            text = o.text,
            options = options,
            default = o.default,
            mandatory = (o.mandatory == true) or nil,
            data = o.data,
        },
        -- S207: a prompt raised where the next step may clobber the slot (Stone's
        -- Dominance's draw, raised from an attack's outcome) asks to be rescued.
        rescue_on_clobber = (o.rescue_on_clobber == true) or nil,
        revalidate = function()
            if o.live and not o.live() then
                finish(nil)
                return false
            end
            return true
        end,
        on_refused = function()
            finish((o.live == nil or o.live()) and fallback or nil)
        end,
        callback = function(choice)
            if o.live and not o.live() then
                finish(nil)
                return
            end
            if type(choice) == "table" and choice.auto == true then
                finish(fallback)
                return
            end
            local key = Templates.ability_choice_key(options, choice)
            if key ~= nil then
                finish(key)
                return
            end
            refusals = refusals + 1
            if refusals > Templates.ABILITY_CHOICE_MAX_REFUSALS then
                finish(fallback)
                return
            end
            if printToAll then
                printToAll(
                    tostring(o.source or "Choice")
                        .. ": that answer names none of the choices -- answer one of: "
                        .. valid_answers()
                        .. ".",
                    { r = 1, g = 0.7, b = 0.3 }
                )
            end
            reraise()
        end,
    }))
end

---Per-source settles for a MANDATORY `ability_choice` lost to a reload (Flow
---class B): `fn(ctx, key) -> applied` where `ctx` is the record's sanitized
---context and `key` the fallback. Returns true when it applied the pick.
---@type table<string, fun(ctx: table, key: string): boolean>
Templates.ABILITY_CHOICE_SETTLE = {}

---S200 fix round (F2): settle a MANDATORY `ability_choice` lost to a reload --
---its fallback pick is made, through the source's own apply path, when the
---source has a settle and still applies. Called by Flow's B settle
---(flow.lua _settle_record). Returns the chosen option's label (for the
---notice) or nil when nothing was applied (Flow then reads it as abandoned).
---@param ctx table the record's sanitized context
---@return string|nil label
function Templates.settle_lost_choice(ctx)
    if type(ctx) ~= "table" or ctx.mandatory ~= true then
        return nil
    end
    local fn = Templates.ABILITY_CHOICE_SETTLE[ctx.source]
    if type(fn) ~= "function" then
        return nil
    end
    local key = Templates.ability_choice_fallback(ctx.options, ctx.default)
    if key == nil then
        return nil
    end
    local ok, applied = pcall(fn, ctx, key)
    if not (ok and applied) then
        return nil
    end
    for _, opt in ipairs(type(ctx.options) == "table" and ctx.options or {}) do
        if type(opt) == "table" and opt.key == key then
            return tostring(opt.label or key)
        end
    end
    return tostring(key)
end

---Stance's two options at level `level` (+N Accuracy, +N Speed).
---@param level number
---@return table[] { key, label, tooltip }
function Templates.stance_options(level)
    local n = tostring(tonumber(level) or 1)
    return {
        {
            key = "acc",
            label = "+" .. n .. " Accuracy",
            tooltip = "+" .. n .. " ACC this activation (every attack hits more often)",
        },
        {
            key = "spd",
            label = "+" .. n .. " Speed",
            tooltip = "+" .. n .. " SPD this activation (moves and charges go further)",
        },
    }
end

---The default Stance pick -- the bot's rule, and the answer an undriven bot
---seat, an unrenderable prompt, `{auto = true}` and a reload get: +Speed when
---the unit can attack no enemy from where it stands
---(Phases._get_valid_attack_targets, the menu's own list -- engagement, LoE and
---range included) and is not engaged, but some enemy lies beyond its charge
---range now and within it with +N SPD (rim to rim, 2 x SPD + melee reach, as
---Movement._validate_charge_raw bounds a charge); else +Accuracy.
---STATED LIMIT (S200 fix round, F7): the "+N SPD brings it into charge range"
---half is purely geometric -- rim-to-rim distance, no line of effect, no
---terrain or models in the way, no landing check. The bot's own planners have
---no cheap "could it charge one with S more inches" query (PP.reach /
---PP.can_attack_from are rim distances too; Movement._validate_charge_raw
---validates one charge at the unit's real SPD), so a +Speed pick can name an
---enemy the charge then cannot reach; the cost is the +N ACC not taken.
---@param uid string
---@param level number
---@return string "acc" | "spd"
function Templates.stance_default_pick(uid, level)
    local unit = State.units[uid]
    if not unit then
        return "acc"
    end
    local ok, targets = pcall(Phases._get_valid_attack_targets, uid)
    if ok and type(targets) == "table" and #targets > 0 then
        return "acc"
    end
    -- F7: an engaged unit fights where it stands (a move or a charge out of
    -- engagement draws free hits): Accuracy.
    if Engagement and Engagement.is_engaged and Engagement.is_engaged(uid) then
        return "acc"
    end
    local base = unit.stats and unit.stats.spd
    if type(base) ~= "number" then
        return "acc"
    end
    local spd = Combat.effective_stat(uid, "spd")
    if type(spd) ~= "number" then
        return "acc"
    end
    local mult = Config.CHARGE_SPEED_MULTIPLIER or 2
    local reach = (Combat.melee_reach and Combat.melee_reach(uid)) or Config.MELEE_RANGE or 1
    local now = spd * mult + reach
    local more = (spd + (tonumber(level) or 1)) * mult + reach
    local ids = {}
    for eid, e in pairs(State.units) do
        if e.owner ~= unit.owner and e.position then
            ids[#ids + 1] = eid
        end
    end
    table.sort(ids)
    for _, eid in ipairs(ids) do
        if not Movement.is_within_distance(uid, eid, now) and Movement.is_within_distance(uid, eid, more) then
            return "spd"
        end
    end
    return "acc"
end

---Apply Stance's pick `key` ("acc" | "spd") at `level` to `uid` for the rest
---of this activation: the `damage_and_buff` activation record named "Stance"
---(Spells.arm_activation_effect), which on_activation_end, every route that
---ends an activation without it (State.end_activation_if_active) and a reload
---with no live activation all drop, and a reload mid-activation rebuilds.
---@param uid string
---@param key string
---@param level number
function Templates.apply_stance(uid, key, level)
    local unit = State.units[uid]
    if not unit or (key ~= "acc" and key ~= "spd") then
        return
    end
    local n = tonumber(level) or 1
    Spells.arm_activation_effect("damage_and_buff", {
        target_id = uid,
        buff_stat = key,
        buff_value = n,
        spell_name = "Stance",
    })
    if printToAll then
        printToAll(
            "Stance: "
                .. tostring(unit.card_name or uid)
                .. " gets +"
                .. n
                .. ((key == "acc") and " Accuracy" or " Speed")
                .. " until the end of the activation.",
            { r = 0.8, g = 0.8, b = 0.5 }
        )
    end
end

---Stance's printed text at `level`: SKILL_DB's row for that level, else the
---printed level-2 row with its number replaced (no card prints another level
---yet; a level-3 prompt must not read "+2").
---@param level number
---@return string|nil
function Templates.stance_text(level)
    local rows = SKILL_DB and SKILL_DB["Stance"] and SKILL_DB["Stance"].levels
    if type(rows) ~= "table" then
        return nil
    end
    local n = tonumber(level) or 1
    if rows[n] then
        return rows[n]
    end
    if type(rows[2]) ~= "string" then
        return nil
    end
    local t = rows[2]:gsub("%+2 ", "+" .. n .. " ")
    return t
end

---F2: a Stance prompt lost to a reload, the activation it was raised for still
---live (the same unit active, alive, and no Stance record armed for it yet):
---the fallback pick is applied through the same Templates.apply_stance path, at
---the level the prompt carried.
Templates.ABILITY_CHOICE_SETTLE["Stance"] = function(ctx, key)
    local uid = ctx.unit_id
    local act = State.current_activation
    if type(uid) ~= "string" or not State.units[uid] or not act or act.unit_id ~= uid then
        return false
    end
    for _, rec in ipairs(State.activation_spell_effects or {}) do
        local d = type(rec) == "table" and rec.data or nil
        if type(d) == "table" and d.spell_name == "Stance" and d.target_id == uid then
            return false
        end
    end
    local level = tonumber(type(ctx.data) == "table" and ctx.data.level or nil)
        or tonumber(EffectRegistry.has_skill(uid, "Stance"))
        or 1
    Templates.apply_stance(uid, key, level)
    return true
end

---Stance: "Whenever this unit activates, choose one for it to get until the
---end of the activation: +N Accuracy. +N Speed." Builder's rulings (S200):
---mandatory (no decline), once per activation, before the unit acts. Queued
---on the on_activation_start drain (owned priority 3, as Command Beast); the
---bare SYNC arm (no production caller) is not offered. A sub-activation
---(Last Wail, Entrap the Mind) fires no on_activation_start: a granted action,
---not an activation. A bot seat no loop answers gets the default pick without
---a prompt. A unit that gains Stance after its activation started is not asked
---(the fire is over). S200 fix round: a unit holding Stance twice is asked
---ONCE, at the highest level (F6: same-name abilities collapse -- the `on`
---wrapper in Templates.register_effect runs only the EffectRegistry.is_primary
---entry); a reload at the open prompt makes the default pick (F2, the prompt
---is `mandatory`; Templates.ABILITY_CHOICE_SETTLE.Stance).
---@param effect table
---@return function
local function _create_stance_handler(effect)
    return function(data)
        if type(data) ~= "table" or type(data.continuations) ~= "table" then
            return
        end
        local bid = effect.unit_id
        if data.unit_id ~= bid then
            return
        end
        local bearer = State.units[bid]
        local act = State.current_activation
        if not bearer or not act or act.unit_id ~= bid then
            return
        end
        local level = tonumber(effect.level) or 1
        local pk = bearer.owner

        local function live()
            return State.current_activation == act and State.units[bid] ~= nil
        end

        table.insert(data.continuations, function(done)
            local fin = _once(done)
            if not live() then
                fin()
                return
            end
            if State.bot_undriven and State.bot_undriven(pk) then
                Templates.apply_stance(bid, Templates.stance_default_pick(bid, level), level)
                fin()
                return
            end
            local name = tostring(bearer.card_name or bid)
            Templates.ability_choice({
                player_key = pk,
                unit_id = bid,
                source = "Stance",
                card_name = bearer.card_name,
                title = "Stance: choose for " .. name,
                text = Templates.stance_text(level),
                options = Templates.stance_options(level),
                default = Templates.stance_default_pick(bid, level),
                -- F2: "choose one" -- a reload at this prompt makes the default
                -- pick (Templates.ABILITY_CHOICE_SETTLE.Stance), at this level.
                mandatory = true,
                data = { level = level },
                live = live,
                -- nil when the moment has passed (Templates.ability_choice checks `live`)
                on_choice = function(key)
                    if key then
                        Templates.apply_stance(bid, key, level)
                    end
                    fin()
                end,
            })
        end)
    end
end

-- =========================================================
-- Registration
-- =========================================================

-- =========================================================
-- Interactive passive handler factories (Phase 2E-3)
-- =========================================================

---Create a Persist handler: when otherwise-lethal damage would land on the
---bearer, prompt the owner to exhaust and survive at exactly 1 HP. The survive
---reduction (payload.amount = health - 1) MUST land BEFORE damage is applied —
---the old handler reacted on on_lethal_damage, which fires AFTER health is
---zeroed inside apply_damage, so the caller's defeat check killed the unit
---before the async prompt was answered. Instead we queue the prompt as a
---continuation on the on_damage_about_to_be_dealt pipeline (the Protection /
---Distract defer pattern), draining at priority 4 (after every reduction) so
---Persist sees the final post-reduction amount and never reaches 0 HP — no
---change to the defeat pipeline is needed. It hooks on_damage_about_to_be_dealt
---(which every damage source flows through) but only actually prompts when the
---caller passes on_complete AND the bearer is not exhausted. The reachable
---cases: an enemy attacking the bearer while it is still refreshed, and --
---since S71 drains every attack emitter -- a REFRESHED ally attacking through
---a granted AP action (Adrenaline Rush) and taking the defender's
---Counterattack: that ally is not the activated unit, so it is not exhausted
---and Persist prompts (rules-correct). The activated unit itself takes
---retaliation / free-hit damage already exhausted by begin_activation
---(actions.lua:153), so Persist correctly no-ops there ("cannot exhaust an
---already-exhausted unit").
---Stage 1 wires this attack path; the other lethal-damage categories
---(spell / aura / terrain / AoE / legacy) are staged for later sessions. The
---choice envelope is { persist = true|false } so the No button maps to a truthy
---value (onDecisionBtn2 ignores a falsy choices[2]).
---@param effect table
---@return function
local function _create_persist_handler(effect)
    return function(payload)
        if not payload.continuations then
            -- Caller didn't opt into async damage; the survive reduction can
            -- only land before damage via the continuations drain, so skip
            -- rather than queueing a continuation no one will run (mirrors
            -- Protection / Distract). This is the Stage-1 coverage boundary.
            return
        end
        -- Persist protects only its own bearer — no range/ally check.
        local holder = State.units[effect.unit_id]
        if not holder or holder.exhausted then
            return
        end
        if payload.target_id ~= effect.unit_id then
            return
        end

        table.insert(payload.continuations, function(done)
            -- ONE terminal, one-shot (the _prompt_jinx_discard shape, ~:571),
            -- declared before the first early return so EVERY path funnels
            -- through it: a done() called twice re-advances combat.lua's
            -- on_damage_about_to_be_dealt drain, running the next continuation
            -- AND the damage tail a second time (the S19 double-application).
            local finished = false
            local function finish()
                if finished then
                    return
                end
                finished = true
                done()
            end
            -- An earlier-draining continuation on the same unit may have
            -- exhausted the holder (e.g. another carrier / Distract); a spent
            -- unit cannot exhaust again, so it dies normally.
            if holder.exhausted then
                finish()
                return
            end
            -- Re-check lethality against the final, post-reduction amount. If
            -- earlier reductions (Resistance, graze, absorbs) already dropped
            -- it below lethal, there is nothing to survive — no prompt.
            if payload.amount < holder.health then
                finish()
                return
            end
            -- S25 A1: ENQUEUE, not a plain State.set_pending_decision (G2/G1).
            -- 2026-08-03 second re-audit Item 1 Part B covered only the RENDER
            -- failure: set_pending_decision fires on_refused for the decision
            -- IT is raising. It does NOT cover DISPLACEMENT -- state.lua:359
            -- gates the whole rescue/refuse block on `displaced._queued`, a
            -- stamp only State.enqueue_decision writes, so a plain-raised
            -- prompt clobbered by an unrelated raiser was dropped with no
            -- chain-back at all: finish() never ran, this drain stalled
            -- forever, and nothing was printed. Same hole (and same fix) as
            -- Jinx above and Caldera's Fist (effects/legacies.lua:1863).
            --
            -- NO rescue_on_clobber, per the rule at ~:550: the damage pipeline
            -- is SUSPENDED behind this prompt, so a rescued entry would hold
            -- apply_damage open until some arbitrary later resolve_decision,
            -- with no ordering barrier. Being displaced here means "you did not
            -- answer in time" -- drop and refuse, i.e. the bearer dies.
            State.enqueue_decision({
                type = "persist",
                unit_id = effect.unit_id,
                player_key = holder.owner, -- route to the (often non-active) defender's seat
                context = { target_id = payload.target_id, amount = payload.amount },
                revalidate = function(entry)
                    -- Re-check the two gates that can go stale between enqueue
                    -- and promotion (a sibling continuation exhausting the
                    -- holder, a further reduction dropping the hit below
                    -- lethal). G1: the drain's silent-drop path does NOT
                    -- complete for us, so finish here or the drain stalls --
                    -- the exact freeze this conversion exists to close.
                    if holder.exhausted or payload.amount < holder.health then
                        finish()
                        return false
                    end
                    entry.context.amount = payload.amount
                    return true
                end,
                -- on_refused and callback are mutually exclusive (state.lua's
                -- _resolved / _refused one-shots) and both funnel through the
                -- same terminal, so done() fires AT MOST once.
                on_refused = function()
                    finish()
                end,
                callback = function(choice)
                    -- ...and AT LEAST once, which the one-shot guard alone does
                    -- NOT give us (S25 A1 review round 2). State.resolve_decision
                    -- sets _resolved BEFORE it pcalls this callback
                    -- (state.lua:643-655), so on_refused can never fire
                    -- afterwards: a throw that unwound past a trailing finish()
                    -- would run done() ZERO times and stall the damage drain
                    -- forever with nothing printed. The mutating body is
                    -- therefore pcall'd and finish() runs on both arms.
                    local ok, err = pcall(function()
                        if choice and choice.persist then
                            holder.exhausted = true
                            payload.amount = holder.health - 1 -- final health = exactly 1
                            local obj = getObjectFromGUID(holder.guid)
                            if obj then
                                HudCompat.set_activated(obj, true)
                            end
                        end
                    end)
                    if not ok and printToAll then
                        printToAll("[Persist] resolve failed: " .. tostring(err), { r = 1, g = 0.4, b = 0.4 })
                    end
                    finish()
                end,
            })
        end)
    end
end

---S126: the damage-REDUCTION handlers (Resistance, Shielded, the Guardian's
---Aegis aura), keyed by handler function, so a Protection absorb can apply the
---PROTECTOR's own reductions to what it absorbs without firing the whole
---pipeline (a one-shot ward would be spent on a dry run). Weak keys: an
---entry Events.off dropped is never in the fire order anyway.
local _reduction_fns = setmetatable({}, { __mode = "k" })

---S126: `amount` after `unit_id`'s own damage reductions (Resistance, Shielded,
---the Aegis aura) -- the reduction handlers only, in pipeline order. July 2026
---FAQ p34, PROTECTION + RESISTANCE: "If a unit with Protection also has
---Resistance, does it reduce the damage it absorbs? A: Yes."
---@param unit_id string
---@param amount number
---@return number
function Templates.reduced_for(unit_id, amount)
    local p = {
        target_id = unit_id,
        amount = amount,
        original_amount = amount,
        source_context = { absorbed = true },
    }
    for _, entry in ipairs(Events._fire_order("on_damage_about_to_be_dealt")) do
        if _reduction_fns[entry.fn] then
            entry.fn(p)
        end
    end
    return math.max(0, p.amount)
end

---Check-games item 1 (planeval14 008 p1: Recoil's 1 on Athan reduced to 0 by a nearby Guardian's Aegis, nothing
---said): Templates.reduced_for's walk, one row per reduction handler that took something off `amount`, in pipeline
---order: { source_id = the handler's registry entry (EffectRegistry._effects key), by = what it took }. Read only
---(the handlers write only the scratch payload), so the agent view can say where a unit's Resistance comes from.
---@param unit_id string
---@param amount number
---@return table[]
function Templates.reductions_for(unit_id, amount)
    local p = {
        target_id = unit_id,
        amount = amount,
        original_amount = amount,
        source_context = { absorbed = true },
    }
    local out = {}
    for _, entry in ipairs(Events._fire_order("on_damage_about_to_be_dealt")) do
        if _reduction_fns[entry.fn] then
            local before = p.amount
            entry.fn(p)
            if p.amount < before then
                out[#out + 1] = { source_id = entry.source_id, by = before - p.amount }
            end
        end
    end
    return out
end

---Create a Protection handler: on damage about to be dealt, redirect to protector.
---@param effect table
---@param def table
---@return function
local function _create_protection_handler(effect, def)
    return function(payload)
        if not payload.continuations then
            -- Caller didn't opt into async damage; skip rather than queueing
            -- a continuation no one will drain.
            return
        end
        -- S198: Relentless damage "cannot be ... absorbed": no offer.
        if payload.relentless then
            return
        end
        -- S123 (owner ruling 2026-11-15): NO exhausted gate. Every level reads
        -- "Once/Twice/Thrice per activation, this unit may absorb damage that
        -- would be dealt to a nearby ally. Damage exceeding this unit's health
        -- is dealt to the original target." -- no refreshed condition, and the
        -- absorb does not exhaust the protector. The per-activation cap below
        -- counts against the CURRENT activation (State.current_activation.
        -- protection_uses, reset by Actions.begin_activation; S276: a Last
        -- Wail sub-activation SHARES the table of the activation it happens
        -- in, Actions.share_with_outer).
        local protector = State.units[effect.unit_id]
        if not protector then
            return
        end
        -- S147 (driven live 2026-11-17): a protector that is already defeated
        -- absorbs nothing. Its entry is still in State.units while its own
        -- defeat resolves (the Martyr's Blessing offer opens there), and a
        -- Brutal Outburst cast at that offer asked the dead Herald's seat to
        -- absorb. Martyr's Vexillum has the same guard (legacies.lua).
        if protector._defeating or (tonumber(protector.health) or 0) <= 0 then
            return
        end
        if payload.target_id == effect.unit_id then
            return
        end
        -- game_rules §514/§526: "absorbed damage cannot be absorbed again; all
        -- damage from one instance must go to one absorber". A Rush of
        -- Salvation absorb (and its overflow) arrives through apply_damage
        -- with this marker (S55 review #1); Protection's and Vexillum's own
        -- redirects never re-enter the pipeline, so only Rush needs it.
        if payload.source_context and payload.source_context.absorbed then
            return
        end
        -- Must be an ally
        local target = State.units[payload.target_id]
        if not target or target.owner ~= protector.owner then
            return
        end
        -- Must be within range
        if not Movement.is_within(effect.unit_id, payload.target_id, def.range) then
            return
        end
        -- Check uses remaining this activation
        local max_uses = effect.level
        local uses = 0
        if State.current_activation and State.current_activation.protection_uses then
            uses = State.current_activation.protection_uses[effect.unit_id] or 0
        end
        if uses >= max_uses then
            return
        end

        table.insert(payload.continuations, function(done)
            -- ONE terminal, one-shot, declared before the first early return so
            -- every path funnels through it -- see the Persist handler above for
            -- why (a second done() re-advances the damage drain).
            local finished = false
            local function finish()
                if finished then
                    return
                end
                finished = true
                done()
            end
            -- Earlier continuation (another Protection / Vexillum on the same
            -- unit) may have already absorbed all damage.
            -- S126: or SOME of it -- July 2026 FAQ p30, PROTECTION: "When an
            -- ally suffers damage but is nearby to 2 other allies with
            -- Protection, can they both use Protection and split the damage
            -- among themselves? A: No, all damage must be absorbed by one
            -- single unit." A second protector is not offered the overflow.
            if payload.amount <= 0 or payload.absorbed then
                finish()
                return
            end
            -- S25 A1: ENQUEUE, not a plain State.set_pending_decision (G2/G1),
            -- and NO rescue_on_clobber -- identical reasoning to Persist above
            -- (this prompt also suspends combat.lua's damage drain) and to
            -- Caldera's Fist, effects/legacies.lua:1863. Before this, a
            -- displaced damage_absorb prompt was dropped without on_refused
            -- (state.lua:359 owes it only to a `_queued` entry), so done()
            -- never fired and the attack froze with nothing printed.
            State.enqueue_decision({
                type = "damage_absorb",
                unit_id = effect.unit_id,
                player_key = protector.owner,
                context = {
                    source_label = "Protection Lv " .. tostring(effect.level),
                    bearer_id = effect.unit_id,
                    target_id = payload.target_id,
                    damage = payload.amount,
                    -- S168 (agent bridge round 17, review14c L2): the target's own reductions already taken off
                    -- `damage`; the absorb below takes the figure before them (FAQ p34). Read-only for the view.
                    reduced_by = payload.reduced_by or 0,
                },
                revalidate = function(entry)
                    -- A sibling absorb / Vexillum may have eaten the damage
                    -- between enqueue and promotion (S123: an exhausted
                    -- protector is no longer spent -- the card has no
                    -- refreshed condition). G1: the drain's silent-drop path
                    -- does NOT complete for us, so finish here or the drain
                    -- stalls.
                    if payload.amount <= 0 or payload.absorbed then -- S126: one absorber
                        finish()
                        return false
                    end
                    entry.context.damage = payload.amount
                    entry.context.reduced_by = payload.reduced_by or 0
                    return true
                end,
                -- Mutually exclusive with callback (state.lua's _resolved /
                -- _refused one-shots) and both funnel through the same
                -- terminal, so done() fires AT MOST once.
                on_refused = function()
                    finish()
                end,
                callback = function(choice)
                    -- ...and AT LEAST once — see the Persist callback above for
                    -- the mechanism (a throw past a trailing finish() runs done()
                    -- ZERO times, and _resolved is already set so on_refused
                    -- cannot cover it). THIS is the site that proved it
                    -- reachable: Events.fire runs handlers BARE (events.lua:130),
                    -- so any on_lethal_damage listener that throws unwinds
                    -- straight out of the fire below.
                    local absorbed = false
                    local ok, err = pcall(function()
                        if choice and choice.absorb then
                            absorbed = true
                            -- Track usage
                            if State.current_activation then
                                if not State.current_activation.protection_uses then
                                    State.current_activation.protection_uses = {}
                                end
                                local pu = State.current_activation.protection_uses
                                pu[effect.unit_id] = (pu[effect.unit_id] or 0) + 1
                            end
                            -- Redirect: absorb up to protector's HP, overflow to original.
                            -- S126, July 2026 FAQ p34, PROTECTION + RESISTANCE:
                            --   "If a unit with Protection absorbs damage from a unit
                            --   with Resistance, does it absorb the already reduced
                            --   damage? A: No." -- the absorb is taken from the figure
                            --   BEFORE the target's own reductions (`reduced_by`);
                            --   "If a unit with Protection also has Resistance, does it
                            --   reduce the damage it absorbs? A: Yes." -- the
                            --   protector suffers the absorb after ITS reductions.
                            -- The cap stays the printed "Damage exceeding this unit's
                            -- health is dealt to the original target" (FAQ p34
                            -- PROTECTION + PERSIST: "A unit can only absorb damage up
                            -- to its health"), measured on the absorbed figure. The
                            -- overflow keeps the target's own reductions, as before.
                            local target_reduction = payload.reduced_by or 0
                            local unreduced = payload.amount + target_reduction
                            local absorb = math.min(unreduced, protector.health)
                            local suffered = Templates.reduced_for(effect.unit_id, absorb)
                            local protector_before = protector.health
                            protector.health = math.max(0, protector.health - suffered)
                            -- S194: the protector's health is written here, not in
                            -- Combat.apply_damage, so the game log's line is here too
                            if GameLog and GameLog.absorb then
                                pcall(
                                    GameLog.absorb,
                                    effect.unit_id,
                                    payload.target_id,
                                    suffered,
                                    protector_before,
                                    protector.health,
                                    "Protection Lv " .. tostring(effect.level)
                                )
                            end
                            local overflow = math.max(0, unreduced - absorb - target_reduction)
                            payload.amount = overflow
                            -- S126: an absorb still counts as damage dealt (FAQ p24
                            -- TRIAL OF STONE; Combat.apply_damage's `context.tally`).
                            payload.absorbed_amount = (payload.absorbed_amount or 0) + suffered
                            -- S125: ABSORBED, not prevented (FAQ July 2026 ANDRAVON:
                            -- "Does Divine Retribution trigger if damage is redirected
                            -- or absorbed? (such as by using Protection) A: No.").
                            payload.absorbed = true
                            -- Sync HUD for protector
                            local obj = getObjectFromGUID(protector.guid)
                            if obj and suffered > 0 then
                                HudCompat.modify_health(obj, -suffered)
                            end
                            -- Check protector defeat
                            if protector.health <= 0 then
                                Events.fire("on_lethal_damage", {
                                    target_id = effect.unit_id,
                                    amount = suffered,
                                    context = { source = "protection_redirect" },
                                })
                            end
                        end
                    end)
                    if not ok and printToAll then
                        printToAll("[Protection] absorb failed: " .. tostring(err), { r = 1, g = 0.4, b = 0.4 })
                    end
                    if not absorbed then
                        finish()
                        return
                    end
                    -- S110: a protector the absorb took to 0 is DEFEATED, before
                    -- the overflow lands (Combat.settle_absorber_defeat). Outside
                    -- the pcall above so a throwing on_lethal_damage listener
                    -- cannot skip it; pcall'd itself so a throw still reaches
                    -- finish() (one-shot, so a defeat that already finished is
                    -- not re-advanced).
                    -- S126 (FAQ p35 CLEAVE + PROTECTION): an ATTACK's absorb that
                    -- defeats this protector tells the attack whether it fell
                    -- nearby the attacker, measured before the body leaves (the
                    -- attack's source_context is the table actions.lua reads).
                    -- S292 third fix round: the same rule for a Trial of Stone swing (no on_attack_resolved; its
                    -- resolver reads `payload.swing_note`, spells.lua _swing_answer_and_cleave).
                    local psc = payload.source_context
                    if Templates.absorber_fell_nearby(payload, effect.unit_id) then
                        if payload.source == "attack" and type(psc) == "table" then
                            psc.protection_defeated_nearby = true
                        end
                        if type(payload.swing_note) == "table" then
                            payload.swing_note.absorber_fell_nearby = true
                        end
                    end
                    local sok, serr =
                        pcall(Combat.settle_absorber_defeat, effect.unit_id, payload.source_unit_id, finish)
                    if not sok then
                        if printToAll then
                            printToAll("[Protection] defeat failed: " .. tostring(serr), { r = 1, g = 0.4, b = 0.4 })
                        end
                        finish()
                    end
                end,
            })
        end)
    end
end

---Overwatch holders waiting behind the one that currently owns the decision
---slot. Every holder in range reacts to the SAME Events.fire("on_move_resolved"),
---but State.pending_decision is a single slot (state.lua) — a second
---set_pending_decision silently overwrites the first, dropping that holder's
---reaction. Entries are {holder_id, mover_id}; _overwatch_next pops them one at
---a time from the resolved holder's callback so exactly one prompt is live at a
---time and only the last one resumes the mover's flow.
local _overwatch_queue = {}

---S77 F1 (rules-lens MAJOR): Overwatch chains NEST. A chain's shot is an attack,
---and an attack can start a MOVE inside the chain -- a Sentinel answering the
---shot charges the holder (Phases.reactive_charge) -- whose on_move_resolved
---starts a second chain for the CHARGER while the first still has holders
---queued for the original mover. Resetting `_overwatch_queue` there dropped
---those holders' shots. So a chain started while another is live
---(`_overwatch_depth > 0`) pushes the outer queue here and the inner chain's
---end pops it back before resuming. LIFO by construction: the inner chain runs
---entirely inside one outer holder's resolution (the outer shot's
---on_attack_outcome drain waits on the Sentinel, which waits on its charge,
---which waits on the inner chain).
local _overwatch_stack = {}
---Chains started and not yet ended. Above 0 when a new chain starts means it
---is nested (a sibling holder for the SAME move queues instead -- the
---_overwatch_prompt_outstanding gate in the handler). Templates.reset clears it,
---but has no production caller (specs only). A depth leaked by an abandoned
---chain is harmless: a finished chain's queue is empty, so a spurious push and
---pop moves an empty table (S77 verifier H61).
local _overwatch_depth = 0

---S68 / G36: a READ-ONLY plain copy of the queued holders, for Flow.capture's
---reload record (design section 4: "record, then drop" -- the bot and the
---beacon learn whose shots a reload lost). A copy, so no caller can edit the
---live chain; reads the upvalue at call time, since _overwatch_queue is
---reassigned (`= {}`) when a new chain starts. S77 F1: the stashed OUTER
---chains' holders are listed too, after the live chain's, innermost first --
---a reload loses them as well.
---@return table[] { {holder_id, mover_id}, ... }
function Templates.get_overwatch_queue()
    local out = {}
    for _, e in ipairs(_overwatch_queue) do
        table.insert(out, { holder_id = e.holder_id, mover_id = e.mover_id })
    end
    for i = #_overwatch_stack, 1, -1 do
        for _, e in ipairs(_overwatch_stack[i]) do
            table.insert(out, { holder_id = e.holder_id, mover_id = e.mover_id })
        end
    end
    return out
end

local _overwatch_prompt

---"Nearby" (game_rules.md glossary: within 1").
local _OVERWATCH_NEARBY_INCHES = 1

---Overwatch's trigger band: "an enemy resolves a move NEARBY OR WITHIN RNG".
---Rim-to-rim (Movement.is_within). RNG is the holder's EFFECTIVE rng
---(Combat.effective_stat -- modifiers apply; a printed-null rng reads 0, so
---only "nearby" is left). S96: this used to be a hard-coded 6" at all three
---sites (handler, chain step, revalidate); the card text wins (phase_3h).
---@param holder_id string
---@param mover_id string
---@return boolean
local function _overwatch_in_band(holder_id, mover_id)
    if Movement.is_within(holder_id, mover_id, _OVERWATCH_NEARBY_INCHES) then
        return true
    end
    local rng
    if Combat and Combat.effective_stat then
        rng = Combat.effective_stat(holder_id, "rng")
    else
        local h = State.units[holder_id]
        rng = h and h.stats and h.stats.rng
    end
    return type(rng) == "number" and rng > 0 and Movement.is_within(holder_id, mover_id, rng)
end

---Raise the next queued Overwatch prompt, or resume the mover's flow when the
---queue is empty. Re-checks every gate per entry: an earlier holder's shot may
---have killed the mover, and a queued holder may have been exhausted or
---defeated (Death Throes, retaliation) since it was queued.
---@param mover_owner string Seat whose move flow resumes once the chain ends
local function _overwatch_next(mover_owner)
    while #_overwatch_queue > 0 do
        local entry = table.remove(_overwatch_queue, 1)
        local holder = State.units[entry.holder_id]
        local mover = State.units[entry.mover_id]
        if
            holder
            and not holder.exhausted
            and mover
            and mover.owner ~= holder.owner
            -- S259: not its real owner's holder while Entrap the Mind controls it
            and not State.is_real_owner_unit_of_controlled(holder, mover)
            and _overwatch_in_band(entry.holder_id, entry.mover_id)
        then
            _overwatch_prompt(entry.holder_id, entry.mover_id, mover_owner)
            return
        end
    end
    -- This chain is over. S77 F1: if it ran nested inside another, put the
    -- outer chain's queue back BEFORE resuming -- the resume pops the nested
    -- emitter's stash, which runs on into the outer holder's continue_chain.
    if _overwatch_depth > 0 then
        _overwatch_depth = _overwatch_depth - 1
    end
    if #_overwatch_stack > 0 then
        _overwatch_queue = table.remove(_overwatch_stack)
    end
    Phases._resume_after_move(mover_owner)
end

---S160 (round 13, review10d X7): the Overwatch holder's prompt context. The
---text: "Whenever an enemy resolves a move nearby or within RNG, you may
---exhaust this unit. If you do, it performs an attack with +2 POW against that
---enemy." The facts a seat needs to judge it, all engine reads:
---  * `mover_id` (as before) and `target_id` -- the enemy the shot is against;
---  * `holder_id` -- the unit that would shoot;
---  * `attack_type` -- the attack the callback would make: "melee" when a melee
---    attack validates, else "ranged", else nil (no legal attack: the holder is
---    not spent, the callback says so);
---  * `pow_bonus = 2`;
---  * `exhausts_holder = true` -- taking it exhausts the holder, and an exhausted
---    unit does not activate again this round (it has not activated yet: the
---    prompt is raised only for a refreshed holder);
---  * `free_hits_first` -- the holder's engaged enemies, who each get a free hit
---    first when the shot is RANGED (FAQ July 2026 OVERWATCH; the callback's
---    Actions.ranged_free_hits_then), else an empty list.
---@param holder_id string
---@param mover_id string
---@return table
function Templates.overwatch_context(holder_id, mover_id)
    local ctx = {
        mover_id = mover_id,
        target_id = mover_id,
        holder_id = holder_id,
        pow_bonus = 2,
        exhausts_holder = true,
        free_hits_first = {},
    }
    local ok_m, melee = pcall(Combat.validate_melee_attack, holder_id, mover_id)
    if ok_m and type(melee) == "table" and melee.valid then
        ctx.attack_type = "melee"
    else
        local ok_r, ranged = pcall(Combat.validate_ranged_attack, holder_id, mover_id)
        if ok_r and type(ranged) == "table" and ranged.valid then
            ctx.attack_type = "ranged"
        end
    end
    if ctx.attack_type == "ranged" and Engagement and Engagement.check_retaliation then
        local ok_e, ret = pcall(Engagement.check_retaliation, holder_id, "ranged_attack")
        if ok_e and type(ret) == "table" then
            for _, rid in ipairs(ret.retaliators or {}) do
                table.insert(ctx.free_hits_first, rid)
            end
        end
    end
    return ctx
end

---Raise one holder's Overwatch prompt. Every branch of the callback continues
---the chain through _overwatch_next exactly once.
---@param holder_id string
---@param mover_id string
---@param mover_owner string Captured BEFORE the shot — the mover may be defeated
---by it, and State.units[mover_id] is gone by the time the callback needs a seat.
_overwatch_prompt = function(holder_id, mover_id, mover_owner)
    -- ONE terminal for the whole prompt, one-shot (the _prompt_jinx_discard
    -- shape, ~:571), declared before the first early return so every path
    -- funnels through it. Continuing the chain twice would resume the mover's
    -- flow twice — a second Phases._prompt_action over the first, and a second
    -- pop of Phases._move_continuation's stashed work.
    local finished = false
    local function continue_chain()
        if finished then
            return
        end
        finished = true
        _overwatch_next(mover_owner)
    end

    local holder = State.units[holder_id]
    if not holder then
        continue_chain()
        return
    end

    -- S25 A1: ENQUEUE, not a plain State.set_pending_decision (G2/G1). This
    -- chain-back is reachable ONLY from inside the callback below, and
    -- state.lua fires on_refused for ENQUEUED entries only (`_queued`, stamped
    -- by State.enqueue_decision alone — state.lua:359 gates the whole
    -- rescue/refuse block on it). A plain-raised prompt that got displaced was
    -- dropped with no chain-back at all: continue_chain() never ran, so
    -- Phases._resume_after_move never ran, current_activation stayed set, the
    -- mover's turn froze — and NOTHING was printed.
    --
    -- NO rescue_on_clobber, same as the other three A1 sites. The first draft
    -- of this conversion set it, on the theory that `resumes_flow` means
    -- nothing is suspended behind the prompt and that a rescued entry has a
    -- guaranteed later promotion point. Both halves are false, and this
    -- codebase already measured the first:
    --   * A rescued entry is only promoted into an EMPTY slot
    --     (_drain_decision_queue early-returns on a non-nil slot,
    --     state.lua:860) and every production callback re-prompts, so in
    --     practice the rescued reaction does not come back at all -- measured
    --     for Divine Retribution, which surfaced in ROUND 2 during the
    --     initiative bid (combat.lua:455-464).
    --   * `resumes_flow` does NOT mean nothing is suspended. It means the MOVE
    --     flow is suspended with its outstanding work stashed in
    --     Phases._move_continuation (phases.lua:974, :1370): a charge's bundled
    --     melee attack, Actions.execute_granted_move's drain, Trample Through's
    --     resolver_done, the on_move_resolved continuations drain. That is
    --     exactly the SUSPENDED-pipeline case the rule at ~:550 forbids
    --     rescuing.
    -- So: drop and refuse. on_refused fires continue_chain() immediately, the
    -- mover's flow resumes now, and the stashed continuation is popped. That
    -- can cost the plain-raised displacer its own prompt (a plain raise is
    -- clobberable by construction -- set_pending_decision's doc block), which
    -- is the trade phases.lua:390-394 already rules on: losing a reaction beats
    -- stranding the turn.
    State.enqueue_decision({
        type = "overwatch",
        unit_id = holder_id,
        -- The holder is NOT the active player: without player_key,
        -- main.lua's _on_pending_decision never hot-seats to their HUD.
        player_key = holder.owner,
        -- Opt in to Phases._resume_after_move's yield: every branch of the
        -- callback below continues the chain exactly once, so the move
        -- tail must not clobber this prompt with _prompt_action().
        resumes_flow = true,
        context = Templates.overwatch_context(holder_id, mover_id),
        -- Re-checked immediately before promotion (state.lua:893) -- exactly
        -- _overwatch_next's own gates, because a queued entry can sit behind an
        -- unrelated prompt: the holder may have been spent or defeated
        -- meanwhile, and the mover may have died or moved out of the band
        -- (nearby or within RNG, _overwatch_in_band).
        revalidate = function(entry)
            local h = State.units[holder_id]
            local m = State.units[mover_id]
            -- S160 (X7): the facts are re-read at promotion, as the gates are.
            if type(entry) == "table" and h and m then
                entry.context = Templates.overwatch_context(holder_id, mover_id)
            end
            if
                not h
                or h.exhausted
                or not m
                or m.owner == h.owner
                or State.is_real_owner_unit_of_controlled(h, m) -- S259
                or not _overwatch_in_band(holder_id, mover_id)
            then
                -- G1: the drain's silent-drop path (state.lua:893) fires neither
                -- on_refused nor the callback, so chain back HERE or the mover's
                -- flow is stranded -- the same freeze this conversion closes.
                -- Pinned by "a queued entry dropped by the drain's revalidate
                -- still resumes the mover once" in the spec.
                continue_chain()
                return false
            end
            return true
        end,
        -- Mutually exclusive with callback (state.lua's _resolved / _refused
        -- one-shots) and funnels through the same terminal, so the chain
        -- continues AT MOST once however this prompt ends.
        on_refused = function()
            continue_chain()
        end,
        callback = function(choice)
            -- ...and AT LEAST once, which the one-shot guard alone does NOT give
            -- us (S25 A1 review round 2). State.resolve_decision sets _resolved
            -- BEFORE it pcalls this callback (state.lua:643-655), so on_refused
            -- can never fire afterwards: a throw on the way to continue_chain()
            -- would strand the mover's turn with nothing printed.
            --
            -- Unlike the three damage-drain callbacks above, this one may
            -- legitimately RETURN with the chain still open —
            -- Actions._resolve_free_attack can resolve asynchronously (a die-roll
            -- prompt) and continues the chain from its own callback. So
            -- continue_chain() goes on the THROW arm only, never unconditionally
            -- after the body.
            local pow_source = "overwatch_pow:" .. holder_id
            local ok, err = pcall(function()
                -- DECISION_BTN_CHOICES hands back a TABLE envelope, so a bare
                -- `if choice then` treats the No button ({overwatch=false}) as
                -- an accept — it is truthy in Lua.
                if not (choice and choice.overwatch) then
                    continue_chain()
                    return
                end

                -- Validate BEFORE committing the exhaust. The exhaust is the
                -- price of the reaction, and _resolve_free_attack simply returns
                -- {valid=false} when the shot is impossible (out of melee reach
                -- with no RNG, obscured by terrain, ...) — paying first would
                -- burn the holder's whole activation for nothing. Melee is
                -- preferred; ranged is the fallback.
                local attack_type = nil
                if Combat.validate_melee_attack(holder_id, mover_id).valid then
                    attack_type = "melee"
                elseif Combat.validate_ranged_attack(holder_id, mover_id).valid then
                    attack_type = "ranged"
                end
                if not attack_type then
                    if printToAll then
                        printToAll(
                            "Overwatch: no legal attack — " .. (holder.card_name or holder_id) .. " is not spent.",
                            { r = 1, g = 0.8, b = 0.4 }
                        )
                    end
                    continue_chain()
                    return
                end

                holder.exhausted = true
                local obj = getObjectFromGUID(holder.guid)
                if obj then
                    HudCompat.set_activated(obj, true)
                end

                -- S257 (owner, 2026-12-16: "any attack is an attack"): the shot
                -- opens the `attack_declared` window (Shifting Winds, Rush of
                -- Salvation) like any attack, BEFORE the engaged enemies' free
                -- hits (rules 6.3, execute_granted_attack's order); the core is
                -- told it was declared (`declared`). Overrules delegated ruling 30.
                local shot_target = mover_id
                local declared = nil
                local function shoot()
                    -- Temporary +2 POW modifier, dropped inside the free-attack
                    -- callback so it lifts on every path (hit, miss).
                    -- pow_mod, never both pows: a crit is pow_hit +
                    -- pow_graze + pow_mod, so +2 on each gave +4 (R-S52-5, S53).
                    -- (S178 round 3: a named handler the agent bridge's mirror
                    -- registers again.)
                    Events.on_recipe(
                        "on_compute_stat",
                        "stat_add",
                        { holder_id, "pow_mod", 2 },
                        { source_id = pow_source, priority = 3 }
                    )

                    Actions._resolve_free_attack(
                        holder_id,
                        shot_target,
                        attack_type,
                        { roll = { reason = "overwatch" }, declared = declared },
                        function()
                            Events.off(pow_source)
                            continue_chain()
                        end
                    )
                end
                local function free_hits_then_shoot()
                    if not State.units[holder_id] or not State.units[shot_target] then
                        continue_chain()
                        return
                    end
                    if attack_type == "ranged" and Actions.ranged_free_hits_then then
                        Actions.ranged_free_hits_then(holder_id, "ranged", shot_target, shoot, function()
                            continue_chain()
                        end, "Overwatch holder defeated by retaliation")
                    else
                        shoot()
                    end
                end

                -- S125 (FAQ July 2026 OVERWATCH): "Q: If a unit with this
                -- ability is engaged with an enemy and another enemy triggers
                -- Overwatch by resolving a move within [RNG] of this unit, but
                -- not engaging with it, would performing its Overwatch attack
                -- provoke retaliation from the engaged enemy? A: Yes." So a
                -- RANGED Overwatch shot by an engaged holder opens the engaged
                -- enemies' free hits first -- the one mechanism every provoking
                -- ranged attack uses (Actions.ranged_free_hits_then, ruling
                -- SA-a). This case only: ruling SA-b (a reactive free attack
                -- does not provoke) stands for the other callers of
                -- Actions._resolve_free_attack. A melee shot provokes nothing
                -- (RB p13 lists ranged attacks, not melee). A holder the hits
                -- defeat does not shoot; the exhaust stays paid.
                if Actions and Actions.attack_declared_then then
                    Actions.attack_declared_then(holder_id, shot_target, attack_type, function(tid, absorber_id)
                        -- S257: this runs after the declared window's prompt, outside the pcall above, so it
                        -- guards itself: a throw is logged and the move goes on (continue_chain is one-shot).
                        local dok, derr = pcall(function()
                            declared = { absorber_id = absorber_id, redirected = tid ~= shot_target }
                            shot_target = tid
                            free_hits_then_shoot()
                        end)
                        if not dok then
                            if printToAll then
                                printToAll(
                                    "[Overwatch] resolve failed: " .. tostring(derr),
                                    { r = 1, g = 0.4, b = 0.4 }
                                )
                            end
                            Events.off(pow_source)
                            continue_chain()
                        end
                    end)
                else
                    declared = {}
                    free_hits_then_shoot()
                end
            end)
            if not ok then
                if printToAll then
                    printToAll("[Overwatch] resolve failed: " .. tostring(err), { r = 1, g = 0.4, b = 0.4 })
                end
                -- A throw between the Events.on above and the free attack's own
                -- callback would otherwise leave the +2 POW listener installed
                -- for the rest of the session. Events.off no-ops on an
                -- unregistered source, so this is safe on every throw path.
                Events.off(pow_source)
                continue_chain()
            end
        end,
    })
end

---Is some holder's Overwatch prompt already live for this move?
---
---S25 A1 follow-on. The guard below used to read State.pending_decision alone,
---which was exact while _overwatch_prompt raised PLAINLY (a plain raise always
---lands in the slot synchronously). Now that it enqueues, an entry can be
---queued but not yet promoted — the slot is occupied by something else, or the
---raise happened while State._draining_decision_queue was held — and a
---pending_decision-only check would read "no chain live", reset
---_overwatch_queue and start a SECOND chain for the same move. Both chains
---would then reach Phases._resume_after_move, resuming the mover's flow twice.
---@return boolean
local function _overwatch_prompt_outstanding()
    if State.pending_decision and State.pending_decision.type == "overwatch" then
        return true
    end
    for _, entry in ipairs(State._decision_queue or {}) do
        if type(entry) == "table" and entry.type == "overwatch" then
            return true
        end
    end
    return false
end

---Create an Overwatch handler: on enemy move resolved nearby, prompt for free attack.
---@param effect table
---@return function
local function _create_overwatch_handler(effect)
    return function(data)
        -- Forced movement is not a move the mover resolved (§6.6 lists it as
        -- not provoking). `reactions = false` is an emitter's opt-out for a
        -- move that must not provoke; S63 (CA-22) added it for Rush of
        -- Salvation's run, and S72 (register S-20) removed that use -- the run
        -- now drains and yields like Trample Through, so Overwatch answers it.
        -- No emitter sets the flag today; it stays as the documented opt-out.
        if data.forced or data.reactions == false then
            return
        end
        local holder = State.units[effect.unit_id]
        if not holder or holder.exhausted then
            return
        end
        local mover = State.units[data.unit_id]
        if not mover or mover.owner == holder.owner then
            return
        end
        -- S259 (owner, 2026-12-17): the real owner's units do not Overwatch
        -- their own unit while Entrap the Mind controls it. The same test at
        -- _overwatch_next and at the prompt's revalidate.
        if State.is_real_owner_unit_of_controlled(holder, mover) then
            return
        end
        -- Did the mover end nearby or within the holder's RNG?
        if not _overwatch_in_band(effect.unit_id, data.unit_id) then
            return
        end

        if _overwatch_prompt_outstanding() then
            -- Another holder already owns (or is queued for) the slot for this
            -- same move. Queue up behind it rather than starting a rival chain.
            table.insert(_overwatch_queue, { holder_id = effect.unit_id, mover_id = data.unit_id })
            return
        end

        -- First holder to react to this move: start a fresh chain, so a stale
        -- entry from an abandoned chain can never leak into it. S77 F1: unless
        -- a chain is still LIVE -- this move happened inside it (a reactive
        -- charge answering its shot) -- in which case its queued holders are
        -- stashed, not dropped, and _overwatch_next restores them.
        if _overwatch_depth > 0 then
            table.insert(_overwatch_stack, _overwatch_queue)
        end
        _overwatch_depth = _overwatch_depth + 1
        _overwatch_queue = {}
        _overwatch_prompt(effect.unit_id, data.unit_id, mover.owner)
    end
end

-- =========================================================
-- S206 (Nar'Tak stage 9): Spellbreaker
-- =========================================================
--
-- "Whenever an opponent plays a spell during the activation of an enemy nearby
-- or within RNG, you may exhaust this unit. If you do, it performs an attack
-- with +N POW against that enemy. On a hit, cancel that spell." Asked by the
-- spell-played reaction seam (Spells.spell_played_reactions), once the spell is
-- played and paid and before its counter window. Builder's rulings
-- (docs/decisions.md, Nar'Tak stage 9): "that enemy" is the ACTIVE unit; the
-- band is Overwatch's (`_overwatch_in_band`); the Hunter must be refreshed and
-- have a legal attack on it now (melee if it validates, else ranged: Overwatch's
-- order) -- else no offer and no exhaust; one `ability_choice` lists every
-- eligible Hunter of the owner (the owner orders them) and a decline; a Hunter
-- that tried and did not hit leaves the others to try; a decline or a cancel
-- ends the offers; a bot seat nothing drives is not asked (the automatic
-- decline, S206 fix round F1); the attack is shaped as Overwatch's (declared first, then a
-- ranged shot by an engaged Hunter gives free hits; S257 follow-up, owner 2026-12-16: "any
-- attack is an attack"); a hit or a critical hit cancels.

---The attack `hid` would make on `tid` now: "melee" when a melee attack
---validates, else "ranged" when a ranged one does, else nil (Overwatch's order).
---@param hid string
---@param tid string
---@return string|nil
function Templates.spellbreaker_attack_type(hid, tid)
    local ok_m, melee = pcall(Combat.validate_melee_attack, hid, tid)
    if ok_m and type(melee) == "table" and melee.valid then
        return "melee"
    end
    local ok_r, ranged = pcall(Combat.validate_ranged_attack, hid, tid)
    if ok_r and type(ranged) == "table" and ranged.valid then
        return "ranged"
    end
    return nil
end

---The Spellbreaker bearers that may answer a spell `caster_pk` plays now, in
---unit-id order, and the active unit they would attack: every refreshed unit
---with the skill, owned by the caster's opponent, whose enemy is the active
---unit, nearby or within its RNG, with a legal attack on it. `skip` (a set of
---unit ids) leaves out the Hunters that already tried this spell.
---@param caster_pk string
---@param skip table|nil
---@return string[] hunters, string|nil active_id
function Templates.spellbreaker_hunters(caster_pk, skip)
    local act = State.current_activation
    local aid = act and act.unit_id
    local active = aid and State.units[aid]
    if not active then
        return {}, nil
    end
    local out = {}
    for uid, u in pairs(State.units) do
        if
            not (skip and skip[uid])
            and u.owner ~= caster_pk
            and u.owner ~= active.owner
            and not u.exhausted
            and not u._defeating
            and EffectRegistry.has_skill(uid, "Spellbreaker")
            and _overwatch_in_band(uid, aid)
            and Templates.spellbreaker_attack_type(uid, aid) ~= nil
        then
            out[#out + 1] = uid
        end
    end
    table.sort(out)
    return out, aid
end

---One Hunter's facts for the offer (a plain table: it rides in the prompt's
---context, which the agent view, the bot and a reload record read).
---@param hid string
---@param aid string
---@return table
local function _spellbreaker_facts(hid, aid)
    local atype = Templates.spellbreaker_attack_type(hid, aid)
    local fh = {}
    if atype == "ranged" and Engagement and Engagement.check_retaliation then
        local ok_e, ret = pcall(Engagement.check_retaliation, hid, "ranged_attack")
        if ok_e and type(ret) == "table" then
            for _, rid in ipairs(ret.retaliators or {}) do
                fh[#fh + 1] = rid
            end
        end
    end
    return {
        unit_id = hid,
        level = tonumber(EffectRegistry.has_skill(hid, "Spellbreaker")) or 1,
        attack_type = atype,
        free_hits_first = fh,
    }
end

---Spellbreaker's printed text at `level` (SKILL_DB's row, else level 1's with the
---number replaced: no card prints another level yet).
---@param level number
---@return string|nil
function Templates.spellbreaker_text(level)
    local rows = SKILL_DB and SKILL_DB["Spellbreaker"] and SKILL_DB["Spellbreaker"].levels
    if type(rows) ~= "table" then
        return nil
    end
    local n = tonumber(level) or 1
    if rows[n] then
        return rows[n]
    end
    if type(rows[1]) ~= "string" then
        return nil
    end
    local t = rows[1]:gsub("%+1 POW", "+" .. n .. " POW")
    return t
end

---The seam provider (Spells.SPELL_PLAYED_REACTIONS[1]). Calls `done` exactly
---once: nil when no Hunter answers or none hits, `{ cancelled = true, by = hid }`
---on a hit or a critical hit.
---@param ctx table the seam's context { player_key, card_name, cost, ... }
---@param done fun(result: table|nil)
function Templates.spellbreaker_offer(ctx, done)
    -- One-shot that passes its result on (`_once` drops its argument). An
    -- answer given inside one of this provider's own pcalls is held until the
    -- pcall returns, so the cast's continuation (resolution, counter window)
    -- never runs under them: a throw there reaches the door's own catch.
    local finished = false
    local depth = 0
    local held = nil
    local function fin(res)
        if finished then
            return
        end
        finished = true
        if depth > 0 then
            held = { res = res }
            return
        end
        done(res)
    end
    local function guarded(fn)
        depth = depth + 1
        local ok, err = pcall(fn)
        depth = depth - 1
        return ok, err
    end
    local function flush()
        if depth == 0 and held then
            local h = held
            held = nil
            done(h.res)
        end
    end
    local caster = ctx and ctx.player_key
    local card_name = ctx and ctx.card_name
    local act = State.current_activation
    if not caster or not act then
        fin(nil)
        return
    end
    local tried = {}
    -- The Hunters this offer has exhausted (card names, in order): a reload at a
    -- re-raised offer says them (flow.lua's class-B notice).
    local spent = {}
    local offer
    local function name_of(uid)
        local u = State.units[uid]
        return tostring((u and u.card_name) or uid)
    end

    ---One Hunter's attack on the active unit; `next_step()` offers the rest on
    ---any result that does not cancel.
    local function shoot(hid, aid)
        tried[hid] = true
        local pow_source = "spellbreaker_pow:" .. hid
        local ok, err = guarded(function()
            local h = State.units[hid]
            if
                not h
                or h.exhausted
                or not State.units[aid]
                or State.current_activation ~= act
                or not _overwatch_in_band(hid, aid)
            then
                offer()
                return
            end
            -- Validate BEFORE the exhaust (the price): Overwatch's rule.
            local atype = Templates.spellbreaker_attack_type(hid, aid)
            if not atype then
                if printToAll then
                    printToAll(
                        "Spellbreaker: no legal attack -- " .. name_of(hid) .. " is not spent.",
                        { r = 1, g = 0.8, b = 0.4 }
                    )
                end
                offer()
                return
            end
            local level = tonumber(EffectRegistry.has_skill(hid, "Spellbreaker")) or 1
            h.exhausted = true
            local spent_before = {}
            for i, n in ipairs(spent) do
                spent_before[i] = n
            end
            spent[#spent + 1] = name_of(hid)
            local obj = getObjectFromGUID and h.guid and getObjectFromGUID(h.guid)
            if obj and HudCompat and HudCompat.set_activated then
                HudCompat.set_activated(obj, true)
            end
            local function after(result)
                Events.off(pow_source)
                local ok_a, err_a = guarded(function()
                    local rt = type(result) == "table" and result.result_type or nil
                    local hit = type(result) == "table"
                        and result.valid ~= false
                        and not result.cancelled
                        and (rt == "hit" or rt == "crit_hit")
                    if hit then
                        if printToAll then
                            printToAll(
                                "Spellbreaker: "
                                    .. name_of(hid)
                                    .. " hits -- "
                                    .. tostring(card_name)
                                    .. " is cancelled.",
                                { r = 1, g = 0.8, b = 0.4 }
                            )
                        end
                        fin({ cancelled = true, by = hid })
                        return
                    end
                    if printToAll then
                        printToAll(
                            "Spellbreaker: "
                                .. name_of(hid)
                                .. " does not hit -- "
                                .. tostring(card_name)
                                .. " goes on.",
                            { r = 1, g = 0.8, b = 0.4 }
                        )
                    end
                    offer()
                end)
                if not ok_a then
                    if printToAll then
                        printToAll("[Spellbreaker] failed: " .. tostring(err_a), { r = 1, g = 0.4, b = 0.4 })
                    end
                    fin(nil)
                end
                flush()
            end
            -- S257 follow-up (owner, 2026-12-16: "any attack is an attack"): the
            -- shot opens the declared window (Rush of Salvation, Shifting Winds)
            -- before the free hits, Overwatch's order; a redirect is shot at even
            -- out of range (FAQ p23), and a hit on it still cancels the spell.
            local shot_target = aid
            local declared = nil
            local function fire()
                -- +N POW as pow_mod, dropped in `after` on every path (Overwatch's shape).
                Events.on_recipe(
                    "on_compute_stat",
                    "stat_add",
                    { hid, "pow_mod", level },
                    { source_id = pow_source, priority = 3 }
                )
                Actions._resolve_free_attack(hid, shot_target, atype, {
                    -- S207 review fix F7: the cast in flight, for a reload's notice
                    roll = { reason = "spellbreaker", spell = card_name, door = ctx.door, spent = spent_before },
                    declared = declared,
                }, after)
            end
            -- A ranged attack by an engaged Hunter gives its engaged enemies a free
            -- hit first (FAQ on Overwatch, followed exactly); one that falls does
            -- not shoot, and the exhaust stays paid.
            local function free_hits_then_fire()
                if atype == "ranged" and Actions.ranged_free_hits_then then
                    Actions.ranged_free_hits_then(
                        hid,
                        "ranged",
                        shot_target,
                        fire,
                        after,
                        "Spellbreaker unit defeated by a free hit"
                    )
                else
                    fire()
                end
            end
            Actions.attack_declared_then(hid, aid, atype, function(tid, absorber_id)
                declared = { absorber_id = absorber_id, redirected = tid ~= aid }
                shot_target = tid
                local ok_d, err_d = guarded(free_hits_then_fire)
                if not ok_d then
                    Events.off(pow_source)
                    if printToAll then
                        printToAll("[Spellbreaker] failed: " .. tostring(err_d), { r = 1, g = 0.4, b = 0.4 })
                    end
                    fin(nil)
                end
                flush()
            end)
        end)
        if not ok then
            Events.off(pow_source)
            if printToAll then
                printToAll("[Spellbreaker] failed: " .. tostring(err), { r = 1, g = 0.4, b = 0.4 })
            end
            fin(nil)
        end
        flush()
    end

    offer = function()
        if State.current_activation ~= act then
            fin(nil)
            return
        end
        local hunters, aid = Templates.spellbreaker_hunters(caster, tried)
        if #hunters == 0 or not aid then
            fin(nil)
            return
        end
        local owner = State.units[hunters[1]].owner
        -- S206 fix round (F1): a roster-marked bot seat nothing answers gets the
        -- automatic decline (the engine contract for every "may" prompt; Demand
        -- Spell's shape): no Hunter is spent and the cast goes on.
        if State.bot_undriven and State.bot_undriven(owner) then
            fin(nil)
            return
        end
        -- The HUD paints at most four slots: three Hunters and the decline.
        local listed, facts, options = {}, {}, {}
        for i = 1, math.min(#hunters, 3) do
            local hid = hunters[i]
            local f = _spellbreaker_facts(hid, aid)
            listed[#listed + 1] = hid
            facts[#facts + 1] = f
            options[#options + 1] = {
                key = hid,
                label = "Exhaust " .. name_of(hid) .. ": attack " .. name_of(aid),
                tooltip = "+"
                    .. f.level
                    .. " POW "
                    .. tostring(f.attack_type)
                    .. " attack; a hit cancels "
                    .. tostring(card_name),
            }
        end
        options[#options + 1] = { key = "decline", label = "Decline", decline = true }
        local first_level = facts[1] and facts[1].level or 1
        local spent_copy = {}
        for i, nm in ipairs(spent) do
            spent_copy[i] = nm
        end
        Templates.ability_choice({
            player_key = owner,
            unit_id = listed[1],
            source = "Spellbreaker",
            card_name = State.units[listed[1]].card_name,
            title = "Spellbreaker: answer " .. tostring(card_name) .. " (" .. name_of(aid) .. ")",
            text = Templates.spellbreaker_text(first_level),
            options = options,
            data = {
                spell = card_name,
                caster = caster,
                cost = tonumber(ctx.cost),
                target_id = aid,
                hunters = facts,
                -- the cast door (a reload notice words a recalled spell's pile)
                door = ctx.door,
                -- the Hunters already spent on this spell (a re-raised offer)
                spent = spent_copy,
            },
            live = function()
                return State.current_activation == act and State.units[aid] ~= nil
            end,
            on_choice = function(key)
                if key == nil or key == "decline" or not State.units[key] then
                    fin(nil)
                    return
                end
                shoot(key, aid)
            end,
        })
    end

    offer()
end

---Pop a Pull prompt and run the pull (if accepted). Calls on_done when done.
---Used by the Pull handler via either the data.continuations path (real
---attack flow, defers past the next-action set_pending_decision clobber)
---or the inline path (legacy / direct-fire callers, e.g. tests that don't
---drain continuations).
---Compute how far to stop short of the bearer so the pulled standee's base
---doesn't visibly overlap the bearer's base while still ending within
---ENGAGEMENT_RANGE (so trap-on-engage effects like Trapjaw Chain trigger).
---Falls back to FALLBACK_BASE_RADIUS_INCHES (0.75") when Bridge or guids
---aren't available (tests). Result: ~1.75" center-to-center for typical
---standees → 0.25" rim gap, still ≤ 1" rim distance for engagement.
local function _compute_pull_standoff_inches(bearer, target)
    local r_a = Movement.base_radius_of(bearer)
    local r_b = Movement.base_radius_of(target)
    return r_a + r_b + 0.25
end

local function _do_pull_prompt(effect, target_id, on_done)
    local bearer = State.units[effect.unit_id]
    if not bearer then
        on_done()
        return
    end
    local target = State.units[target_id]
    local standoff = _compute_pull_standoff_inches(bearer, target)
    UI_Decision.show_pull_prompt({
        bearer_id = effect.unit_id,
        target_id = target_id,
        max_inches = effect.level,
        standoff = standoff,
        on_resolve = function(distance)
            if distance and distance > 0 then
                local b = State.units[effect.unit_id]
                local t = State.units[target_id]
                if b and t then
                    -- Standoff prevents the pulled standee from
                    -- overlapping the bearer; engine still ends inside
                    -- engagement range so trap-on-engage effects
                    -- (Trapjaw Chain) still fire. S69 S2b: the bearer is
                    -- the puller -- Trapjaw bites only on a pull BY IT.
                    -- S268: a queue drained before on_done, so Trapjaw's bite
                    -- (or a Hazardous tick) and its defeat -- Last Wail's offer
                    -- included -- complete before the attack goes on.
                    local conts = {}
                    Movement.force_pull(
                        target_id,
                        b.position,
                        distance,
                        standoff,
                        { puller_id = effect.unit_id, by = b.owner, continuations = conts }
                    )
                    Events.drain_continuations(conts, on_done, "on_move_resolved")
                    return
                end
            end
            on_done()
        end,
    })
end

---S288 (December 2026 FAQ p52, PULL + COUNTERATTACK): "Q: If an enemy with Counterattack is pulled into engagement
---with the attacker by the attack that scored a hit against it, can that enemy retaliate through Counterattack? A:
---Yes." Is `effect` (a Counterattack on the DEFENDER of this on_attack_resolved fire) out of reach now but on the
---receiving end of this very attack's Pull -- a ranged hit by a Pull bearer, the defender not defeated? Only
---Counterattack: Riposte answers a graze, and a graze pulls nothing.
---@param effect table the Counterattack effect entry
---@param data table the on_attack_resolved payload
---@return boolean
function Templates.pull_may_bring_in(effect, data)
    if effect.skill_name ~= "Counterattack" or data.retaliation then
        return false
    end
    if data.attack_type ~= "ranged" or data.target_id ~= effect.unit_id then
        return false
    end
    local rt = data.result and data.result.result_type
    if rt ~= "hit" and rt ~= "crit_hit" then
        return false
    end
    local gone = data.defender_defeated
    if gone == nil then
        gone = data.defeated
    end
    if gone then
        return false
    end
    return (EffectRegistry and EffectRegistry.has_skill(data.attacker_id, "Pull")) and true or false
end

---S288: after the Pull of this attack is made (or declined), each Counterattack defender that was out of reach at
---the hit (`data.pull_counterattackers`, Templates.pull_may_bring_in) is offered its retaliation -- the usual
---Combat.resolve_retaliation: pulled into reach, it may retaliate; left out of reach (a short or declined pull, a
---Heavy defender), nothing, and nothing said (S290). `done` runs once.
---@param data table the on_attack_resolved payload
---@param done fun()
function Templates.pull_counterattacks_then(data, done)
    local ids = type(data.pull_counterattackers) == "table" and data.pull_counterattackers or {}
    data.pull_counterattackers = nil
    local function step(i)
        if i > #ids or not State.units[data.attacker_id] then
            done()
            return
        end
        if not State.units[ids[i]] then
            step(i + 1)
            return
        end
        if Engagement and Engagement.update then
            Engagement.update()
        end
        -- S290 (review of batch 1): a unit the pull did not bring into its reach never had this retaliation, so it
        -- is skipped in silence -- Combat.resolve_retaliation's "out of reach now" line is for a retaliation that was
        -- in reach and is lost.
        if not Movement.is_within(data.attacker_id, ids[i], Combat.retaliation_range(ids[i])) then
            step(i + 1)
            return
        end
        Combat.resolve_retaliation(ids[i], data.attacker_id, function()
            step(i + 1)
        end, "retaliation")
    end
    step(1)
end

---Create a Pull handler: on ranged hit by bearer, prompt to pull target up to N inches.
---@param effect table
---@return function
local function _create_pull_handler(effect)
    return function(data)
        if not data or data.attack_type ~= "ranged" then
            return
        end
        if data.attacker_id ~= effect.unit_id then
            return
        end
        local rt = data.result and data.result.result_type
        if rt ~= "hit" and rt ~= "crit_hit" then
            return
        end
        -- "pull the DEFENDER": only its own death cancels the pull. S55 widened
        -- `defeated` to "this attack killed something" (a Rush of Salvation
        -- absorber counts), so read the defender-specific flag when the emitter
        -- provides one and fall back to `defeated` for the pipelines that do not.
        local defender_gone = data.defender_defeated
        if defender_gone == nil then
            defender_gone = data.defeated
        end
        if defender_gone then
            return
        end
        local target = State.units[data.target_id]
        if not target then
            return
        end
        local bearer = State.units[effect.unit_id]
        if not bearer then
            return
        end
        -- S205: a Heavy defender of the other side ignores the pull: no
        -- prompt, one line.
        if Movement.heavy_ignores(data.target_id, bearer.owner) then
            Movement.heavy_note(data.target_id, "pull")
            return
        end

        -- Defer the prompt through the attack's continuations queue so it
        -- doesn't get clobbered by Actions.perform_attack's post-event
        -- callback (which sets the next-action pending_decision). Mirrors
        -- the Tempest Scepter pattern in legacies.lua. When fired directly
        -- (test harness without a continuations table), prompt inline.
        -- S288: the Counterattack this pull may bring into reach answers after it (Templates.pull_counterattacks_then).
        if data.continuations then
            table.insert(data.continuations, function(done)
                _do_pull_prompt(effect, data.target_id, function()
                    Templates.pull_counterattacks_then(data, done)
                end)
            end)
        else
            _do_pull_prompt(effect, data.target_id, function()
                Templates.pull_counterattacks_then(data, function() end)
            end)
        end
    end
end

---S166 E1 (FAQ July 2026, RULINGS_LOG 36): the damage of a hit Distract turns into a critical graze. A critical
---graze is 1 (Config.CRIT_GRAZE_DAMAGE) and takes no POW modifiers, but "effects that say so" still add their extra
---damage: the attack's `bonus_damage` (the on_compute_stat channel, Rites of Might) and a skill's all-class extra
---(`extra_damage`, stamped by the Smite / Focused Blast / Fervor / Feign Opening resolvers). Wild Strike's "on a hit"
---2 is not stamped: a critical graze is not a hit.
---@param attack table|nil the resolve_attack result (payload.source_context.attack)
---@return number
function Templates.distract_damage(attack)
    local cg = tonumber(Config and Config.CRIT_GRAZE_DAMAGE) or 1
    if type(attack) ~= "table" then
        return cg
    end
    return cg + math.max(0, tonumber(attack.bonus_damage) or 0) + math.max(0, tonumber(attack.extra_damage) or 0)
end

---Create a Distract handler: on an attack hit, exhaust to make the hit a
---critical graze (exactly 1 damage). The conversion must land BEFORE damage is
---applied, so the prompt is queued as a continuation on payload.continuations
---(the Protection / damage_absorb defer pattern) and resolved during the drain
---— calling set_pending_decision inline would let the damage race past the
---prompt. The choice envelope is { distract = true|false } so the No button
---maps to a truthy value (onDecisionBtn2 ignores a falsy choices[2]).
---@param effect table
---@return function
local function _create_distract_handler(effect, def)
    return function(payload)
        if not payload.continuations then
            -- Caller didn't opt into async damage; the prompt can only resolve
            -- before damage via the continuations drain, so skip rather than
            -- queueing a continuation no one will run (mirrors Protection).
            return
        end
        -- S292 fix round (ring A): Distract was already asked before a Knockback
        -- push (Templates.distract_before_push). Its answer is on the attack
        -- result: the converting carrier applies the conversion here, with no
        -- second prompt (an earlier reduction to 0 is not resurrected, as
        -- below); a carrier that declined, or any other carrier once the hit
        -- was converted, is not asked again.
        local pre_ctx = payload.source_context or {}
        local pre = type(pre_ctx.attack) == "table" and pre_ctx.attack._distract_pre or nil
        if type(pre) == "table" then
            if pre.converted_by == effect.unit_id then
                table.insert(payload.continuations, function(done)
                    if payload.amount > 0 and not payload._distract_converted then
                        payload._distract_converted = true
                        payload.amount = Templates.distract_damage(pre_ctx.attack)
                    end
                    done()
                end)
                return
            end
            -- The moment "a hit would be scored" was before the push: a carrier
            -- the push brought into range is not asked afterwards either.
            return
        end
        local holder = State.units[effect.unit_id]
        if not holder or holder.exhausted then
            return
        end
        -- Must be from an attack that scored a hit
        local ctx = payload.source_context or {}
        local ar = ctx.attack_result
        if ar ~= "hit" and ar ~= "crit_hit" then
            return
        end
        -- Must target self or nearby ally (1", rim to rim -- S103; was 6)
        local target = State.units[payload.target_id]
        if not target or target.owner ~= holder.owner then
            return
        end
        if payload.target_id ~= effect.unit_id then
            if not Movement.is_within(effect.unit_id, payload.target_id, def.range) then
                return
            end
        end

        table.insert(payload.continuations, function(done)
            -- ONE terminal, one-shot, declared before the first early return so
            -- every path funnels through it -- see the Persist handler above for
            -- why (a second done() re-advances the damage drain).
            local finished = false
            local function finish()
                if finished then
                    return
                end
                finished = true
                done()
            end
            -- Skip the prompt when there's nothing to gain:
            --  * amount <= 0 — earlier reductions (Resistance, Shielded) already
            --    prevented the hit; converting to a 1-dmg crit graze would
            --    resurrect prevented damage.
            --  * _distract_converted — another carrier already turned this hit
            --    into a critical graze, so it's no longer "a hit" for the rest
            --    (multiple Distract carriers must not each be re-prompted).
            if payload.amount <= 0 or payload._distract_converted then
                finish()
                return
            end
            -- S25 A1: ENQUEUE, not a plain State.set_pending_decision (G2/G1),
            -- and NO rescue_on_clobber -- identical reasoning to Persist /
            -- Protection above (this prompt also suspends combat.lua's damage
            -- drain). Before this, a displaced distract prompt was dropped
            -- without on_refused (state.lua:359 owes it only to a `_queued`
            -- entry), so done() never fired and the attack froze silently.
            State.enqueue_decision({
                type = "distract",
                unit_id = effect.unit_id,
                player_key = holder.owner, -- route to the (often non-active) defender's seat
                -- S166 E1: `after_distract` = the damage once converted (1 + the attack's named extra).
                context = {
                    target_id = payload.target_id,
                    damage = payload.amount,
                    after_distract = Templates.distract_damage(ctx.attack),
                },
                revalidate = function(entry)
                    -- The same two gates the continuation checked above: another
                    -- carrier may have converted the hit, or a sibling reduction
                    -- may have prevented it, between enqueue and promotion. G1:
                    -- the drain's silent-drop path does NOT complete for us, so
                    -- finish here or the drain stalls.
                    if payload.amount <= 0 or payload._distract_converted or holder.exhausted then
                        finish()
                        return false
                    end
                    entry.context.damage = payload.amount
                    return true
                end,
                -- Mutually exclusive with callback (state.lua's _resolved /
                -- _refused one-shots) and both funnel through the same
                -- terminal, so done() fires AT MOST once.
                on_refused = function()
                    finish()
                end,
                callback = function(choice)
                    -- ...and AT LEAST once: the mutating body is pcall'd and
                    -- finish() runs on both arms. See the Persist callback above
                    -- for why the one-shot guard alone is not enough.
                    local ok, err = pcall(function()
                        if choice and choice.distract then
                            payload._distract_converted = true
                            holder.exhausted = true
                            -- S166 E1 (FAQ): 1 plus the attack's named extra damage, not a flat 1.
                            payload.amount = Templates.distract_damage(ctx.attack)
                            -- S75 F2 (ruling m3): flag the ATTACK RESULT (the
                            -- attack emitters pass it as source_context.attack)
                            -- so the outcome event reports `distracted` --
                            -- Mockery reads it as a critical graze. result_type
                            -- is deliberately left as scored: other readers key
                            -- off it.
                            if type(ctx.attack) == "table" then
                                ctx.attack.distracted = true
                            end
                            local obj = getObjectFromGUID(holder.guid)
                            if obj then
                                HudCompat.set_activated(obj, true)
                            end
                        end
                    end)
                    if not ok and printToAll then
                        printToAll("[Distract] resolve failed: " .. tostring(err), { r = 1, g = 0.4, b = 0.4 })
                    end
                    finish()
                end,
            })
        end)
    end
end

---S292 second fix round (review A1): the damage figure the damage-step Distract prompt would show for the hit of
---the on_attack_hit_pre_damage event `data` (its `revalidate` reads the pipeline's amount once the synchronous
---handlers have run), read now, before the push, without consuming anything:
---  * `amount` plus the attack's Devastate / Rend (Templates.peek_attack_riders; a retaliation's path reads none);
---  * the defender's reductions (Templates.reduced_for: Resistance, Shielded, the Aegis aura) and its ARMED one-shot
---    wards (Ward of Valcaris / Shield of Andravos: prevent_damage; Resonant Guard), left armed -- none of these
---    against a Relentless attacker (S198);
---  * Frailty (Writhing Pain: + its level when damage remains) and an armed health floor (Diehard).
---Not known yet, as before the push: a swift cast later in the damage window, Swarm's +POW a push may still take off.
---@param data table the on_attack_hit_pre_damage event
---@param amount number the hit's damage as the event carries it
---@return number
function Templates.distract_figure(data, amount)
    local result = data.result
    local tid = data.target_id
    local fig = tonumber(amount) or 0
    if not data.retaliation then
        fig = fig + Templates.peek_attack_riders(data.attacker_id, tid, data.attack_type, result)
    end
    local relentless = Combat and Combat.is_relentless and Combat.is_relentless(data.attacker_id, tid) or false
    if not relentless then
        fig = Templates.reduced_for(tid, fig)
    end
    local frailty, floor = 0, nil
    for _, rec in ipairs(State.activation_spell_effects or {}) do
        local d = type(rec) == "table" and rec.data
        if type(d) == "table" and d.target_id == tid then
            if not relentless and rec.kind == "prevent_damage" then
                fig = math.max(0, fig - (tonumber(d.prevention) or 0))
            elseif not relentless and rec.kind == "resonant_guard" then
                fig = math.max(0, fig - (tonumber(d.spell_count) or 0))
            elseif rec.kind == "apply_frailty" then
                frailty = frailty + (tonumber(d.frailty_level) or 0)
            elseif rec.kind == "floor_health" then
                floor = math.max(floor or 0, tonumber(d.floor) or 1)
            end
        end
    end
    if fig > 0 then
        fig = fig + frailty
    end
    local tu = State.units[tid]
    if floor and tu then
        fig = math.min(fig, math.max(0, (tonumber(tu.health) or 0) - floor))
    end
    return math.max(0, fig)
end

---S292 fix round (ring A, owner 2026-12-24): ask Distract BEFORE Knockback's
---push. Distract: "Whenever a hit would be scored against this unit or a nearby
---ally, you may exhaust this unit. If you do, that hit becomes a critical graze
---instead." Knockback: "Whenever this unit scores a hit, it may push the
---defender" -- so a hit Distract converts is no hit and is not pushed. Called by
---the Knockback continuation (effects/registry.lua) only, so every other attack
---asks Distract where it always did (the damage step). Each eligible carrier
---(the damage step's own gates: refreshed, the defender itself or an ally of it
---within the skill's range, the attack a hit or a critical hit, damage above 0)
---is asked in turn until one converts; the answers ride on the attack result
---(`_distract_pre`), so the damage step applies the conversion without asking
---again and asks no carrier twice. `on_done(converted)`.
---@param data table the on_attack_hit_pre_damage event
---@param on_done fun(converted: boolean)
function Templates.distract_before_push(data, on_done)
    local result = type(data) == "table" and data.result or nil
    local target = result and State.units[data.target_id]
    local rt = result and result.result_type
    local amount = tonumber(data.damage) or tonumber(result and result.damage) or 0
    if not target or (rt ~= "hit" and rt ~= "crit_hit") or amount <= 0 or result.distracted then
        on_done(false)
        return
    end
    local def = Templates.DEFINITIONS and Templates.DEFINITIONS["Distract"]
    local range = (def and def.range) or 1
    local holders = {}
    for uid, u in pairs(State.units) do
        if
            u.owner == target.owner
            and not u.exhausted
            and EffectRegistry
            and EffectRegistry.has_skill
            and EffectRegistry.has_skill(uid, "Distract")
            and (uid == data.target_id or Movement.is_within(uid, data.target_id, range))
        then
            holders[#holders + 1] = uid
        end
    end
    -- Marked even with no carrier: Distract's moment ("a hit would be scored")
    -- is now, before the push, so the damage step asks no one afterwards.
    local pre = result._distract_pre or { asked = {} }
    result._distract_pre = pre
    if #holders == 0 then
        on_done(false)
        return
    end
    table.sort(holders)
    -- S292 second fix round (review A1): the figure the damage-step prompt would show (riders in, reductions out),
    -- so the HUD and a bot's lethal read see the damage that lands, as before the reorder. Read once, before the
    -- first carrier is asked; nothing in it is spent.
    local shown = Templates.distract_figure(data, amount)
    -- As the damage step: a hit its reductions already take to 0 has nothing to convert, so no one is asked.
    if shown <= 0 then
        on_done(false)
        return
    end
    local i = 0
    local function ask_next()
        i = i + 1
        local hid = holders[i]
        if not hid then
            on_done(false)
            return
        end
        local holder = State.units[hid]
        if not holder or holder.exhausted or pre.asked[hid] or not State.units[data.target_id] then
            ask_next()
            return
        end
        local answered = false
        local function answer(yes)
            if answered then
                return
            end
            answered = true
            pre.asked[hid] = true
            if yes and State.units[hid] then
                pre.converted_by = hid
                holder.exhausted = true
                -- As the damage step marks it (S75 F2): the attack result reports `distracted`.
                result.distracted = true
                local obj = holder.guid and getObjectFromGUID and getObjectFromGUID(holder.guid)
                if obj then
                    HudCompat.set_activated(obj, true)
                end
                on_done(true)
                return
            end
            ask_next()
        end
        State.enqueue_decision({
            type = "distract",
            unit_id = hid,
            player_key = holder.owner,
            context = {
                target_id = data.target_id,
                damage = shown,
                after_distract = Templates.distract_damage(result),
                -- asked before the attacker's Knockback push
                before_push = true,
            },
            revalidate = function()
                local h = State.units[hid]
                if not h or h.exhausted or not State.units[data.target_id] then
                    answer(false)
                    return false
                end
                return true
            end,
            on_refused = function()
                answer(false)
            end,
            callback = function(choice)
                answer(type(choice) == "table" and choice.distract == true)
            end,
        })
    end
    ask_next()
end

-- Spell Immunity has NO handler factory, deliberately -- see the
-- "interactive_spell_immunity" branch of register_handlers below. There used
-- to be a _create_spell_immunity_handler() here that returned nil and whose
-- result was discarded; it existed only so the branch had something to call,
-- and its doc comment ("checked via Spells.check_spell_immunity()") described
-- a function that at the time had ZERO callers. Both are gone (S24 Stage 6).

---Register template handlers for an effect. Called by EffectRegistry.register().
---@param effect table Effect entry {source_id, unit_id, skill_name, level, owner, condition?}
---Create an Empower Spell handler: +level damage for spell-source damage during own activation.
---@param effect table Effect entry
---@return function
---S166 F1 (card text: Empower Spell / Witchcraft "whenever a unit suffers damage from a spell YOU PLAY"): the seat
---that played the spell dealing `payload`'s damage -- an explicit `payload.caster` (or source_context.caster: the
---Retribution reflection), else the innermost spell / swift / replay frame on the ResolutionStack (the per-cast
---record Spells.cast_frame_context fills with the caster's player_key); nil when neither says.
---@param payload table on_damage_about_to_be_dealt payload
---@return string|nil
function Templates.spell_caster(payload)
    if type(payload) ~= "table" then
        return nil
    end
    if type(payload.caster) == "string" then
        return payload.caster
    end
    local sc = payload.source_context
    if type(sc) == "table" and type(sc.caster) == "string" then
        return sc.caster
    end
    local stack = ResolutionStack and ResolutionStack._stack
    if type(stack) == "table" then
        for i = #stack, 1, -1 do
            local f = stack[i]
            if
                type(f) == "table"
                and (f.type == "spell" or f.type == "swift" or f.type == "spell_replay")
                and type(f.context) == "table"
                and type(f.context.player_key) == "string"
            then
                return f.context.player_key
            end
        end
    end
    return nil
end

---S166 F1: is the spell behind `payload` one the bearer's side played? A caster that is not known keeps the
---standing behaviour (the bonus applies).
local function _played_by_bearer_side(effect, payload)
    local caster = Templates.spell_caster(payload)
    if caster == nil then
        return true
    end
    local bearer = State.units[effect.unit_id]
    local owner = (bearer and bearer.owner) or effect.owner
    return owner == nil or caster == owner
end

---S292 (CD.md D21): one chat line for a spell-damage bonus a unit's skill adds
---(Empower Spell, Witchcraft), which used to change the damage silently.
---@param skill string
---@param bearer_id string
---@param target_id string|nil
---@param amount number
local function _say_spell_damage_bonus(skill, bearer_id, target_id, amount)
    if not printToAll then
        return
    end
    local bearer = State.units[bearer_id]
    local target = target_id and State.units[target_id]
    printToAll(
        skill
            .. " of "
            .. tostring(bearer and bearer.card_name or bearer_id)
            .. ": +"
            .. tostring(amount)
            .. " spell damage to "
            .. tostring(target and target.card_name or target_id or "the target"),
        { r = 0.85, g = 0.75, b = 1 }
    )
end

local function _create_empower_damage_handler(effect)
    return function(payload)
        if payload.source ~= "spell" then
            return
        end
        -- S288 (December 2026 FAQ p36, EMPOWER SPELL): "Does this ability increase the damage dealt by spells that
        -- make a unit perform an attack (such as Valorous Command)? A: No." Trial of Stone's swings and Rebounding
        -- Throw's throw are attacks the spell makes a unit perform (Combat.apply_damage `spell_attack`).
        if payload.spell_attack then
            return
        end
        if not State.current_activation or State.current_activation.unit_id ~= effect.unit_id then
            return
        end
        -- S166 F1: "a spell YOU play" -- never the opponent's (a Retribution cast in this unit's activation)
        if not _played_by_bearer_side(effect, payload) then
            return
        end
        -- S69 ADJ-1: "whenever a unit SUFFERS damage from a spell". At p3 this
        -- sees the post-prevention amount (prevention runs at p2), so a hit
        -- prevented to 0 suffers none and is not raised.
        if payload.amount <= 0 then
            return
        end
        payload.amount = payload.amount + effect.level
        -- S292 (CD.md D21): said, so the spell's damage line adds up.
        _say_spell_damage_bonus("Empower Spell", effect.unit_id, payload.target_id, effect.level)
    end
end

---Create an Empower Healing handler: +level healing whenever an ally recovers
---health during the bearer's activation. Per the skill's rules text ("whenever
---an ally unit recovers health, it recovers 1 extra health"), this is NOT
---scoped to spell sources — unlike Empower Spell, which is.
---@param effect table Effect entry
---@return function
local function _create_empower_healing_handler(effect)
    return function(payload)
        if not State.current_activation or State.current_activation.unit_id ~= effect.unit_id then
            return
        end
        -- Only allies (units the bearer's owner controls) get the bonus.
        local healed = State.units[payload.unit_id]
        if not healed or healed.owner ~= effect.owner then
            return
        end
        payload.amount = payload.amount + effect.level
    end
end

---Create a Witchcraft handler: +1 spell damage to any unit during the bearer's
---activation (mirrors Empower Spell's spell-source + own-activation gate), with
---an extra +1 while the bearer's health is at or below half its max.
---@param effect table Effect entry
---@return function
local function _create_witchcraft_handler(effect)
    return function(payload)
        if payload.source ~= "spell" then
            return
        end
        -- S288 (December 2026 FAQ p42, WITCHCRAFT): no extra damage on an attack a spell makes a unit perform.
        if payload.spell_attack then
            return
        end
        if not State.current_activation or State.current_activation.unit_id ~= effect.unit_id then
            return
        end
        -- S166 F1: the same "a spell you play" gate as Empower Spell
        if not _played_by_bearer_side(effect, payload) then
            return
        end
        -- S69 ADJ-1: same wording and tier as Empower Spell above -- a hit
        -- prevented to 0 suffers no damage, so there is nothing to increase.
        if payload.amount <= 0 then
            return
        end
        local bonus = 1
        local bearer = State.units[effect.unit_id]
        if bearer and bearer.health <= math.floor(bearer.max_health / 2) then
            bonus = bonus + 1
        end
        payload.amount = payload.amount + bonus
        -- S292 (CD.md D21 / C14): said, as Empower Spell's is.
        _say_spell_damage_bonus("Witchcraft", effect.unit_id, payload.target_id, bonus)
    end
end

---Create an Essence Binder handler: +level echo to bearer's owner whenever an
---enemy is defeated while the bearer is the actively-activating unit.
---@param effect table Effect entry
---@return function
local function _create_essence_binder_handler(effect)
    return function(data)
        if not State.current_activation or State.current_activation.unit_id ~= effect.unit_id then
            return
        end
        -- Defeated unit must belong to the opponent of the bearer's owner.
        if not data or data.owner == effect.owner then
            return
        end
        local player = State.players[effect.owner]
        if not player then
            return
        end
        local owner = effect.owner
        local lvl = effect.level
        local bearer = State.units[effect.unit_id]
        local bearer_name = (bearer and bearer.card_name) or effect.unit_id
        local dead = data.unit_id and State.units[data.unit_id]
        local victim = data.card_name or (dead and dead.card_name) or data.unit_id
        if type(data.continuations) == "table" then
            -- S71 (register D-22, section 14.4): the gates above ran at fire
            -- time; the echo QUEUES so it can be ordered against the owner's
            -- other triggers -- Liastrum Transmuter reads player.echo at DRAIN
            -- time, so Essence Binder first or Liastrum first changes what the
            -- discount can afford. The player is re-read in the thunk.
            table.insert(data.continuations, function(done)
                Templates.essence_binder_gain(owner, lvl, bearer_name, victim)
                done()
            end)
        else
            Templates.essence_binder_gain(owner, lvl, bearer_name, victim)
        end
    end
end

---Essence Binder's echo: seat `pk` gains `n`, with a chat and a game-log line naming the ability, its bearer and
---the defeated enemy (playtest fix: the gain was silent, unlike Echoing's and Stone's Dominance's).
---@param pk string
---@param n number
---@param bearer string the bearer's card name
---@param victim any the defeated unit's card name (or id)
function Templates.essence_binder_gain(pk, n, bearer, victim)
    local p = State.players and State.players[pk]
    if not p or type(n) ~= "number" or n <= 0 then
        return
    end
    local before = p.echo or 0
    p.echo = before + n
    local seat = (GameLog and GameLog.seat and GameLog.seat(pk)) or tostring(pk)
    local line = "Essence Binder ("
        .. tostring(bearer)
        .. "): "
        .. tostring(victim)
        .. " was defeated -- "
        .. seat
        .. " gains "
        .. n
        .. " echo ("
        .. before
        .. " -> "
        .. p.echo
        .. ")."
    if printToAll then
        printToAll(line, { r = 0.6, g = 0.8, b = 1 })
    end
    if GameLog and GameLog.note then
        GameLog.note(
            "Essence Binder: "
                .. tostring(bearer)
                .. " -- "
                .. seat
                .. " gains "
                .. n
                .. " Echo ("
                .. tostring(victim)
                .. ")"
        )
    end
    if UI_Engine and UI_Engine.update then
        pcall(UI_Engine.update)
    end
end

---S215 Reclaim Spell: "Whenever an enemy is defeated during this unit's activation, you may play a basic or elite
---spell from its owner's discard pile." Essence Binder's gate (the bearer is the active unit, the defeated unit is
---an enemy) at fire time; the offer queues as a defeat continuation (section 14.4), so it is ordered against the
---seat's other triggers and the defeat's drain waits for the whole cast.
---@param effect table Effect entry
---@return function
local function _create_reclaim_spell_handler(effect)
    return function(data)
        local act = State.current_activation
        if not act or act.unit_id ~= effect.unit_id or not data or data.owner == effect.owner then
            return
        end
        local bid, pk, owner_pk = effect.unit_id, effect.owner, data.owner
        local function offer(done)
            if Spells and Spells.reclaim_spell_offer then
                Spells.reclaim_spell_offer(bid, pk, owner_pk, done)
            else
                done()
            end
        end
        if type(data.continuations) == "table" then
            table.insert(data.continuations, offer)
        else
            offer(function() end)
        end
    end
end

function Templates.register_effect(effect)
    local def = Templates.DEFINITIONS[effect.skill_name]
    if not def then
        return
    end

    -- S66 (G1, game_rules.md section 13 "Replacing / Stacking Abilities"): a
    -- unit holding the same ability twice (printed + attachment, two items,
    -- a granted copy) has ONE live instance -- the one with the highest
    -- modifier. Both registry entries stay (unequip / ungrant / rehydrate
    -- keep working on their own ids); the GATE is decided at fire time by
    -- EffectRegistry.is_primary, so unequipping the live copy makes the
    -- other one live. Every branch below registers through this wrapper.
    -- `description` / `unit_id` label the handler for the section 14.4
    -- order prompts (S66 G3). The `return` keeps a `{cancelled=true}`.
    local function on(event_name, handler, opts)
        opts.description = opts.description or effect.skill_name
        opts.unit_id = effect.unit_id
        local wrapped = function(...)
            if EffectRegistry and EffectRegistry.is_primary and not EffectRegistry.is_primary(effect) then
                return
            end
            return handler(...)
        end
        if opts.reduction then
            _reduction_fns[wrapped] = true -- S126 (Templates.reduced_for)
        end
        Events.on(event_name, wrapped, opts)
    end

    if def.type == "damage_reduction" then
        local handler = _create_damage_reduction_handler(effect, def)
        on("on_damage_about_to_be_dealt", handler, {
            source_id = effect.source_id,
            owner = effect.owner,
            priority = 2, -- prevention
            reduction = true, -- S126 (Templates.reduced_for)
            relentless_beaten = true, -- owner's ruling 2026-12-10 (Combat.relentless_lost)
        })
    elseif def.type == "damage_reduction_aura" then
        local handler = _create_damage_reduction_aura_handler(effect, def)
        on("on_damage_about_to_be_dealt", handler, {
            source_id = effect.source_id,
            owner = effect.owner,
            priority = 2,
            reduction = true, -- S126 (Templates.reduced_for)
            relentless_beaten = true, -- owner's ruling 2026-12-10 (Combat.relentless_lost)
        })
    elseif def.type == "stat_aura" then
        local handler = _create_stat_aura_handler(effect, def)
        on("on_compute_stat", handler, {
            source_id = effect.source_id,
            owner = effect.owner,
            priority = 3,
        })
    elseif def.type == "on_activate" then
        -- Owned priority 3: since S71 a QUEUED heal / self-damage here is a
        -- section 14.4 trigger of Actions.begin_activation's ordered fire,
        -- labelled by `description` (the skill) and the bearer's card.
        local handler = _create_on_activate_handler(effect, def)
        on("on_activation_start", handler, {
            source_id = effect.source_id,
            owner = effect.owner,
            priority = 3,
        })
        -- S266 (OWNER RULING 2026-12-18, triage #18): Dash -- "During this
        -- unit's activation, it may perform a free move." -- gained DURING the
        -- bearer's own activation (a relic exchange handing it Boots of
        -- Celerity) is usable in that activation. The flag only goes up; a
        -- Dash already used this activation stays used (`dash_used`), so
        -- losing and regaining the item gives no second free move. Dash only:
        -- the other set_flag trigger (Single Minded) is not covered by the ruling.
        if def.effect == "set_flag" and def.flag == "dash_available" then
            local act = State.current_activation
            if act and act.unit_id == effect.unit_id then
                act.dash_available = true
            end
        end
    elseif def.type == "on_activate_aura" then
        -- Owned by the AURA SOURCE's seat (S71: a queued Fumes / Dire hit or
        -- Bestow Regeneration heal is that seat's trigger, one per emitter).
        local handler = _create_on_activate_aura_handler(effect, def)
        on("on_activation_start", handler, {
            source_id = effect.source_id,
            owner = effect.owner,
            priority = 3,
        })
    elseif def.type == "on_defeat" then
        local handler = _create_on_defeat_handler(effect, def)
        on("on_unit_defeated", handler, {
            source_id = effect.source_id,
            owner = effect.owner,
            priority = 3,
        })
    elseif def.type == "essence_binder" then
        local handler = _create_essence_binder_handler(effect)
        on("on_unit_defeated", handler, {
            source_id = effect.source_id,
            owner = effect.owner,
            priority = 3,
        })
    elseif def.type == "reclaim_spell" then
        on("on_unit_defeated", _create_reclaim_spell_handler(effect), {
            source_id = effect.source_id,
            owner = effect.owner,
            priority = 3,
        })
    elseif def.type == "attack_rider" then
        -- S289: Devastate / Rend -- read at the attack's damage site (Templates.attack_riders); nothing to register.
        return
    elseif def.type == "on_attack_resolved" then
        local handler = _create_on_attack_resolved_handler(effect, def)
        on("on_attack_resolved", handler, {
            source_id = effect.source_id,
            owner = effect.owner,
            priority = 3,
        })
        if def.effect == "free_move" then
            -- S132: Hit and Run also answers every other defeat by its bearer.
            -- Priority 4 (after the priority-3 owned triggers): it queues on
            -- `after_removal`, never on `continuations`, so it is never part
            -- of a section 14.4 order of the defeat event.
            on("on_unit_defeated", _create_hit_and_run_defeat_handler(effect), {
                source_id = effect.source_id,
                owner = effect.owner,
                priority = 4,
            })
        end
    elseif def.type == "graze_immunity" then
        local handler = _create_graze_immunity_handler(effect)
        on("on_damage_about_to_be_dealt", handler, {
            source_id = effect.source_id,
            owner = effect.owner,
            priority = 2, -- prevention tier, alongside Resistance/Shielded
            relentless_beaten = true, -- owner's ruling 2026-12-10 (Combat.relentless_lost)
        })
    elseif def.type == "empower_damage" then
        local handler = _create_empower_damage_handler(effect)
        on("on_damage_about_to_be_dealt", handler, {
            source_id = effect.source_id,
            owner = effect.owner,
            priority = 3, -- after prevention, before frailty
        })
    elseif def.type == "witchcraft" then
        local handler = _create_witchcraft_handler(effect)
        on("on_damage_about_to_be_dealt", handler, {
            source_id = effect.source_id,
            owner = effect.owner,
            priority = 3, -- after prevention, before frailty (same tier as empower_damage)
        })
    elseif def.type == "empower_healing" then
        local handler = _create_empower_healing_handler(effect)
        on("on_heal_amount", handler, {
            source_id = effect.source_id,
            owner = effect.owner,
            priority = 3,
        })
    elseif def.type == "interactive_persist" then
        local handler = _create_persist_handler(effect)
        on("on_damage_about_to_be_dealt", handler, {
            source_id = effect.source_id,
            owner = effect.owner,
            -- Priority 4 drains LAST, after Protection/Distract (1),
            -- Resistance/graze (2) and empower/witchcraft (3), so Persist sees
            -- the final post-reduction amount and only triggers if still lethal.
            priority = 4,
        })
    elseif def.type == "interactive_protection" then
        local handler = _create_protection_handler(effect, def)
        on("on_damage_about_to_be_dealt", handler, {
            source_id = effect.source_id,
            owner = effect.owner,
            priority = 1, -- before Resistance/Shielded at priority 2
            relentless_beaten = true, -- owner's ruling 2026-12-10 (Combat.relentless_lost)
        })
    elseif def.type == "interactive_overwatch" then
        local handler = _create_overwatch_handler(effect)
        on("on_move_resolved", handler, {
            source_id = effect.source_id,
            owner = effect.owner,
            priority = 3,
        })
    elseif def.type == "interactive_distract" then
        local handler = _create_distract_handler(effect, def)
        on("on_damage_about_to_be_dealt", handler, {
            source_id = effect.source_id,
            owner = effect.owner,
            priority = 1, -- before Resistance
        })
    elseif def.type == "interactive_pull" then
        local handler = _create_pull_handler(effect)
        on("on_attack_resolved", handler, {
            source_id = effect.source_id,
            owner = effect.owner,
            priority = 3,
        })
    elseif def.type == "on_kill" then
        -- S75: Reap / Triumphant, the KILLER's seat. Triumphant's queued heal
        -- is a section 14.4 trigger of process_defeat's ordered fire.
        local handler = _create_on_kill_handler(effect, def)
        on("on_unit_defeated", handler, {
            source_id = effect.source_id,
            owner = effect.owner,
            priority = 3,
        })
    elseif def.type == "mockery" then
        -- S75 F2: ONE listener on the narrow outcome event, which every attack
        -- resolution fires (own attack, retaliation / free hit, and the four
        -- paths that fire neither on_attack_resolved nor
        -- on_retaliation_resolved).
        on("on_attack_outcome", _create_mockery_handler(effect, def), {
            source_id = effect.source_id,
            owner = effect.owner,
            priority = 3,
        })
    elseif def.type == "unnerve" then
        -- S211: the outcome event (every attack resolution), merged into the
        -- attack emitters' ordered fire (Combat.OUTCOME_ALSO).
        on("on_attack_outcome", _create_unnerve_handler(effect), {
            source_id = effect.source_id,
            owner = effect.owner,
            priority = 3,
        })
        -- 2026-12-08 (owner's ruling): a graze that defeats the bearer, seen
        -- before the removal deregisters both halves.
        on("on_unit_defeated", _create_unnerve_defeat_handler(effect), {
            source_id = effect.source_id,
            owner = effect.owner,
            priority = 3,
        })
    elseif def.type == "repelled" then
        local on_defeat, on_resolved = _create_repelled_handlers(effect)
        on("on_unit_defeated", on_defeat, {
            source_id = effect.source_id,
            owner = effect.owner,
            priority = 3,
        })
        -- S75 F2: the outcome event. On the on_attack_resolved emitters it is
        -- merged into the same ordered fire (Combat.OUTCOME_ALSO), so the push
        -- is still one section 14.4 trigger beside Recoil / a Counterattack.
        on("on_attack_outcome", on_resolved, {
            source_id = effect.source_id,
            owner = effect.owner,
            priority = 3,
        })
    elseif def.type == "penance" then
        -- S76: the extra damage of an attack the bearer paid Penance for. ONE
        -- read of the virtual stat `bonus_damage` per attack
        -- (Combat.resolve_attack, after classification), so it lands on every
        -- result, the natural 1 included (game_rules section 6.3: named extra
        -- damage still applies). Bound to the defender the offer named; spent
        -- by a real read, reported and kept by a preview.
        on("on_compute_stat", function(payload)
            if payload.unit_id ~= effect.unit_id or payload.stat_name ~= "bonus_damage" then
                return
            end
            -- G34: two copies (two Scourges) pay the extra ONCE -- the amount is
            -- per attack, not per handler (matters for a preview, which does
            -- not clear the latch between the two handlers).
            if payload._penance_applied then
                return
            end
            local ctx = payload.context or {}
            local extra = Combat.penance_pending(effect.unit_id, ctx.defender_id)
            if not extra then
                return
            end
            payload.value = payload.value + extra
            payload._penance_applied = true
            if not ctx.preview then
                Combat.clear_penance(effect.unit_id)
            end
        end, {
            source_id = effect.source_id,
            owner = effect.owner,
            priority = 3,
        })
    elseif def.type == "sentinel" then
        -- S77: on the outcome event, merged into the attack emitters' ordered
        -- fire (Combat.OUTCOME_ALSO), so the offer is one section 14.4 trigger
        -- beside Recoil / Repelled / a Counterattack.
        on("on_attack_outcome", _create_sentinel_handler(effect), {
            source_id = effect.source_id,
            owner = effect.owner,
            priority = 3,
        })
    elseif def.type == "unleash" then
        on("on_activation_start", _create_unleash_handler(effect), {
            source_id = effect.source_id,
            owner = effect.owner,
            priority = 3,
        })
    elseif def.type == "command_beast" then
        on("on_activation_start", _create_command_beast_handler(effect, def), {
            source_id = effect.source_id,
            owner = effect.owner,
            priority = 3,
        })
    elseif def.type == "stance" then
        on("on_activation_start", _create_stance_handler(effect), {
            source_id = effect.source_id,
            owner = effect.owner,
            priority = 3,
        })
    elseif def.type == "spellbreaker" then
        -- S206: installs nothing -- the spell-played seam asks it
        -- (Templates.spellbreaker_offer), as Spell Immunity's resolution gate.
        return
    elseif def.type == "clean_strike" then
        -- S75: installs nothing -- Combat.resolve_attack reads the skill at
        -- classification (Combat.has_clean_strike). The branch exists so the
        -- type is explicitly accounted for (same shape as Spell Immunity).
        return
    elseif def.type == "interactive_spell_immunity" then
        -- Spell Immunity installs NOTHING here, and that is the whole design:
        -- there is no event to hang it on. It is a RESOLUTION-time opt-out
        -- (game_rules.md:530 -- "spells CAN still target a unit with Spell
        -- Immunity; targeting ~= affecting"), driven entirely from spells.lua:
        -- Spells.play_spell -> Spells._filter_immune_targets ->
        -- Spells.check_spell_immunity, which discovers bearers by calling
        -- EffectRegistry.has_skill(unit_id, "Spell Immunity"). Registering the
        -- effect in the registry -- which EffectRegistry.register already did
        -- before calling us -- is therefore the entire installation step.
        --
        -- This branch exists so the type is EXPLICITLY accounted for rather
        -- than silently falling off the end of the chain, which is what an
        -- unhandled def.type would look like from here. The bare `return` is
        -- the branch body -- an empty block is a luacheck W542.
        return
    end
end

-- =========================================================
-- Reset (for testing)
-- =========================================================

function Templates.reset()
    -- Handlers are tracked by Events. The one piece of module state is the
    -- Overwatch holder queue (`_overwatch_queue`, a file-local the reload
    -- record names via Templates.get_overwatch_queue); a fresh VM starts empty.
    -- S77 F1: and the nesting stash / depth beside it.
    _overwatch_queue = {}
    _overwatch_stack = {}
    _overwatch_depth = 0
end
