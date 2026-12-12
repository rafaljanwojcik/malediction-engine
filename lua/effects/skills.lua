-- APSkills: AP-cost activated abilities for Tier C unit skills.
-- Depends on: Config, CARD_DB, State, Events, Movement, Engagement, Combat, Actions,
--             EffectRegistry, Spells.
-- Phase 2E-1: Heal, Battle Cry, Curse, Pray, Spell Focus, Wild Strike.

APSkills = {}

-- =========================================================
-- Definitions
-- =========================================================

---@type table<string, table>
APSkills.DEFINITIONS = {
    ["Heal"] = {
        ap_cost = 1,
        effect = "heal_ally",
        heal_per_level = true,
        -- "allies" includes the healer itself (FAQ July 2026 HEAL: "Q: Can a
        -- unit with this ability target itself? A: Yes."; owner ruling
        -- 2026-11-15).
        target_filter = "allies",
        range_stat = "rng",
        -- S123 (owner ruling 2026-11-15): "An ally nearby or within RNG" --
        -- the reach is max(nearby = 1", RNG). The old `range_fallback = 6`
        -- for a printed RNG 0 (Sigrith) had no card text behind it.
        range_floor = 1,
        once_per_ally = true,
        provokes_retaliation = true,
    },
    ["Battle Cry"] = {
        ap_cost = 1,
        effect = "battle_cry",
        target_filter = "other_allies",
        range = 6,
        once_per_ally = true,
    },
    ["Curse"] = {
        ap_cost = 1,
        effect = "curse_aoe",
        range = 6,
        cap_per_level = true,
        provokes_retaliation = true,
    },
    ["Pray"] = {
        ap_cost = 1,
        effect = "pray_aoe",
        range = 6,
        cap_per_level = true,
        provokes_retaliation = true,
    },
    ["Spell Focus"] = {
        ap_cost = 1,
        effect = "spell_focus",
    },
    ["Wild Strike"] = {
        ap_cost = 1,
        effect = "wild_strike",
    },
    -- Phase 2E-2
    ["Smite"] = {
        ap_cost = 2,
        effect = "smite",
    },
    ["Teleport"] = {
        ap_cost = 2,
        effect = "teleport",
        target_filter = "position",
        provokes_retaliation = true,
    },
    ["Swap Spellbound"] = {
        -- ap_cost 1 (S8 fix): scrape gave 0; the skill costs 1 AP. DEFINITIONS
        -- is the engine source of truth for the panel label + the spend;
        -- SKILL_DB/taxonomy ap_cost is not consulted.
        ap_cost = 1,
        effect = "swap_spellbound",
        target_filter = "spellbound_allies",
        range = 10,
        -- S235 (owner ruling 2026-12-10, the card wins): "within 10 inches, ignoring obstacles" -- the 10 inch
        -- check needs no line of effect (Movement.is_within_distance), not RB p11's measurement-with-LoE.
        range_ignores_loe = true,
    },
    ["Onslaught"] = {
        ap_cost = 2,
        effect = "onslaught",
        -- S11: up to 3 melee attacks, may stack on one enemy (repeats allowed).
        multi_target = { max = 3, min = 1, distinct = false },
    },
    ["Sweep"] = {
        ap_cost = 1,
        effect = "sweep",
        -- S11: exactly 2 distinct enemies (resolver applies -2 acc).
        multi_target = { max = 2, min = 2, distinct = true },
    },
    ["Overwhelm"] = {
        ap_cost = 2,
        effect = "overwhelm",
    },
    ["Bombardment"] = {
        ap_cost = 1,
        effect = "bombardment",
    },
    ["Spirit Master"] = {
        ap_cost = 1,
        effect = "spirit_master",
        target_filter = "spirit_ally_and_enemy",
        -- S50 W1: the resolver needs a PAIR -- the Spirit proxy and the enemy
        -- it attacks. The shared multi-target accumulator (main.lua
        -- onUnitTargetClick, both skill pickers) collects exactly two distinct
        -- painted units, in either click order; the resolver sorts out roles.
        multi_target = { max = 2, min = 2, distinct = true },
    },
    -- Phase 2E-3
    ["Reforge"] = {
        ap_cost = 2,
        effect = "reforge",
        provokes_retaliation = true,
        -- Phase 2H-46: signal to Phases._action_skill that the picker
        -- chain for Reforge (discard-pick item → ally target → confirm)
        -- is custom — APSkills.is_valid_target short-circuits this filter.
        target_filter = "reforge",
        range = 6,
    },
    ["Necromancy"] = {
        ap_cost = 2,
        effect = "necromancy",
        provokes_retaliation = true,
        -- S24 Stage 7: DEFINITIONS is the source of truth for target-prompt
        -- wiring (Phases._skill_needs_target reads target_filter, NOT
        -- SKILL_DB). Without this the skill panel called use_skill with an
        -- EMPTY targets array and the resolver rejected every use with
        -- "necromancy requires a card name" — the skill had never once been
        -- usable from a seat. The filter drives a bespoke picker chain
        -- (Phases._prompt_skill_necromancy → discard-pick panel), so
        -- APSkills.is_valid_target short-circuits it, exactly like
        -- "reforge"/"discard_spell".
        target_filter = "necromancy",
    },
    ["Spell Recall"] = {
        ap_cost = 2,
        effect = "spell_recall",
        target_filter = "discard_spell",
        -- S208 fix round (F2): the skill PLAYS a spell (APSkills.can_use_skill's Speak no Evil gate)
        plays_spell = true,
    },
    ["Call Spellbound"] = {
        ap_cost = 2,
        effect = "call_spellbound",
        provokes_retaliation = true,
        -- S24 Stage 7: same unreachability as Necromancy above — no
        -- target_filter meant use_skill always got an empty targets array and
        -- the resolver rejected with "call spellbound requires card name and
        -- action" (the live failure recorded in
        -- docs/progress/verification_unit_skills.md:458-461). Drives the
        -- Phases._prompt_skill_call_spellbound chain (deck card-pick →
        -- deploy-or-hand).
        target_filter = "call_spellbound",
    },
    -- S76 Q1 (D-3 batch 2): six reinforcement-pack AP skills. Delegated
    -- rulings are in spec/s76_q1_spec.lua's header.
    ["Focused Blast"] = {
        -- "This unit performs a ranged attack with +6 RNG that deals 5 extra
        -- damage." A unit-target picker over APSkills.skill_attack_type.
        ap_cost = 2,
        effect = "focused_blast",
        target_filter = "skill_attack",
        attack_kind = "ranged",
        rng_bonus = 6,
        extra_damage = 5,
    },
    ["Discharge Spell"] = {
        -- S204 (Nar'Tak stage 7, Ka'Raa, Eyes of Avakra): "You may discard a
        -- spell. If you do, this unit performs an attack that deals N extra
        -- damage." The Fervor shape: the walk asks the enemy, then the spell
        -- (APSkills.skill_slots); melee when in reach, else ranged (FV-b); N is
        -- the level, on every class (S166 E1). Not usable without a spell in
        -- hand or an enemy to attack (APSkills.can_use_skill, `discard_spell`).
        ap_cost = 1,
        effect = "discharge_spell",
        slots = "discharge_spell",
        attack_kind = "any",
        discard_spell = true,
    },
    ["Graft"] = {
        -- S216 (Mad Jonru stage 6: Mad Jonru, Starving Maw; Chimer Fleshgrafter): "Banish a unit from your hand or
        -- discard pile and choose one of its abilities or stats. If you do, another ally you own within 3"
        -- performs an action of up to 1AP using the chosen ability or stat." The walk (APSkills.skill_slots
        -- "graft"): the pile, the unit card, what to use, the ally; the resolver banishes the card and drives the
        -- ally's action at once (APSkills.graft_*). Not usable when no walk can finish (APSkills.can_use_skill).
        ap_cost = 1,
        effect = "graft",
        slots = "graft",
        graft = true,
    },
    ["Demand Spell"] = {
        -- S205 (Nar'Tak stage 8, Helena, Bane of the Striga): "This unit
        -- performs a melee attack. Before resolving damage, the defender's
        -- owner may discard a spell. If they don't, this attack deals N extra
        -- damage." A unit-target picker over APSkills.skill_attack_type, melee
        -- ONLY; the defender's answer sits between the roll and the damage
        -- (_run_skill_attack's `before_damage`, APSkills.demand_spell_ask).
        ap_cost = 1,
        effect = "demand_spell",
        target_filter = "skill_attack",
        attack_kind = "melee",
    },
    ["Fervor"] = {
        -- "You may spend up to N echo. If you do, this unit performs an attack
        -- that deals that much extra damage." Target, then amount: the
        -- slot walk (APSkills.skill_slots, `slots`).
        ap_cost = 1,
        effect = "fervor",
        slots = "fervor",
        attack_kind = "any",
        -- S200 (Nar'Tak stage 3): the most echo is the skill's LEVEL (Fervor 1
        -- on Knight of the Takras, Fervor 2 on Siro): APSkills.echo_max. It
        -- was a fixed 2 until then.
        echo_per_level = true,
        -- S76 F2 (ruling FV-a'): "If you do" -- spending 0 is not doing it, so
        -- there is no attack. The amount is 1..min(level, echo); a seat with no
        -- echo cannot use Fervor (APSkills.can_use_skill, before any AP).
        echo_min = 1,
    },
    ["Feign Opening"] = {
        -- "Choose an enemy to retaliate against this unit. This unit performs
        -- an attack against that enemy that deals extra damage equal to the
        -- damage suffered by the retaliation."
        ap_cost = 1,
        effect = "feign_opening",
        target_filter = "skill_attack",
        attack_kind = "any",
        feign = true,
    },
    ["Overrun"] = {
        -- "This unit performs a move that can pass over units and husks. Deal 2
        -- damage to each unit it passes over this way." The drop picker, then
        -- APSkills.position_check judges SPD and the path.
        ap_cost = 2,
        effect = "overrun",
        target_filter = "position",
        pass_damage = 2,
    },
    ["Relocate"] = {
        -- "Place this unit anywhere within 12 inches of its current position
        -- ignoring obstacles. Deal 2 damage to each other nearby unit. Provokes
        -- retaliation." The Teleport shape plus the 12in clause and the blast.
        ap_cost = 2,
        effect = "relocate",
        target_filter = "position",
        provokes_retaliation = true,
        place_range = 12,
        nearby_damage = 2,
    },
    ["Soul Tithe"] = {
        -- "Deal up to 3 damage to another ally you own within 6 inches. If you
        -- do, gain echo equal to the damage suffered this way." Ally, then
        -- amount: the slot walk.
        ap_cost = 1,
        effect = "soul_tithe",
        slots = "soul_tithe",
        range = 6,
        max_damage = 3,
    },
    ["Rushdown"] = {
        -- S201 (Nar'Tak stage 4): "This unit performs a charge. If it scores a
        -- hit, it may perform a melee attack after the charge resolves." No
        -- resolver: `charge = true` routes the skill through the CHARGE door
        -- (Phases._action_charge_skill -> _action_charge_drag ->
        -- _action_charge_execute, the same validation, AP spend, free hits,
        -- move and bundled attack as the Charge action). The charge's attack
        -- scoring a hit (APSkills.charge_skill_hit) banks one free melee attack
        -- that Phases._drain_cleave_attacks offers, labelled "Rushdown"
        -- (`current_activation.free_melee_source`).
        ap_cost = 2,
        effect = "rushdown",
        charge = true,
    },
    ["Tremor"] = {
        -- S202 (Nar'Tak stage 5): "Deal 2 damage to each other unit nearby this
        -- unit. It pushes those units 2"." (Anga Pummeler, Tremor 2). No target:
        -- the victims are every other unit nearby (Movement.is_nearby), allies
        -- too. The damage is the LEVEL, dealt by the unit, in its owner's order
        -- (Spells._damage_in_caster_order); then each survivor is pushed `push`
        -- inches straight away from it, the farthest first.
        ap_cost = 1,
        effect = "tremor",
        push = 2,
    },
}

---S201: did a charge's attack `result` earn a charge skill's extra attack?
---Rushdown: "If it scores a hit" -- a hit or a critical hit; a graze, a
---critical graze (a Disembody-converted hit reads "graze"), a refused or a
---cancelled attack do not.
---@param result table|nil the bundled attack's perform_attack result
---@return boolean
function APSkills.charge_skill_hit(result)
    if type(result) ~= "table" or result.valid ~= true or result.cancelled then
        return false
    end
    return result.result_type == "hit" or result.result_type == "crit_hit"
end

-- target_filter values whose "target" is NOT a unit_id — a board position, a
-- spell/item/unit CARD NAME — and which therefore drive a bespoke picker chain
-- in phases.lua rather than the generic unit-target picker. APSkills.
-- is_valid_target short-circuits every one of them; the picker chain (and the
-- resolver) does the real validation.
local _CARD_NAME_TARGET_FILTERS = {
    position = true,
    discard_spell = true,
    reforge = true,
    necromancy = true,
    call_spellbound = true,
}

-- =========================================================
-- Validation
-- =========================================================

-- The unit-target rule of the S76 Q1 pickers (defined below, with them).
local _q1_target_ok

---S204: the spell cards (channel or swift) in `player_key`'s hand, one entry
---per distinct name in hand order -- what Discharge Spell may discard.
---@param player_key string|nil
---@return string[]
function APSkills.hand_spells(player_key)
    local out, seen = {}, {}
    local p = player_key and State.players[player_key]
    for _, name in ipairs((p and p.hand) or {}) do
        local cd = CARD_DB and CARD_DB[name]
        local ct = cd and cd.card_type
        if (ct == "channel" or ct == "swift") and not seen[name] then
            seen[name] = true
            table.insert(out, name)
        end
    end
    return out
end

---Check if a unit can use an AP-cost skill.
---@param unit_id string
---@param skill_name string
---@return table {valid=bool, reason=string|nil}
function APSkills.can_use_skill(unit_id, skill_name)
    -- Must have an active activation for this unit
    if not State.current_activation or State.current_activation.unit_id ~= unit_id then
        return { valid = false, reason = "unit is not activated" }
    end

    -- Must have the skill
    local level = EffectRegistry and EffectRegistry.has_skill(unit_id, skill_name)
    if not level then
        return { valid = false, reason = "unit does not have skill: " .. skill_name }
    end

    -- Must have a definition
    local def = APSkills.DEFINITIONS[skill_name]
    if not def then
        return { valid = false, reason = "unknown AP skill: " .. skill_name }
    end

    -- S208: Speak no Evil -- "that enemy cannot use action abilities" this
    -- activation: every AP-cost skill (a charge skill such as Rushdown too, so
    -- Phases.usable_charge_skill drops it). Moving, attacking, charging and
    -- shifting are not abilities and stay legal.
    if Spells and Spells.action_abilities_banned and Spells.action_abilities_banned(unit_id) then
        return { valid = false, reason = Spells.SPEAK_NO_EVIL_ABILITY_REASON }
    end
    -- S208 fix round (F2): a skill that PLAYS a spell (Spell Recall) is refused for every unit while the ban holds
    -- ("spells cannot be played" binds both players), so no menu, bot or agent lists it. Discharge Spell discards a
    -- spell and plays none: it stays usable for a unit that is not the chosen enemy.
    if def.plays_spell and Spells and Spells.spell_ban and Spells.spell_ban() then
        return { valid = false, reason = Spells.SPEAK_NO_EVIL_REASON }
    end

    -- Must have enough AP
    if not Actions.has_ap(def.ap_cost) then
        return { valid = false, reason = "insufficient AP" }
    end

    -- S76 F2 (FV-a'): a skill whose effect is spending echo (Fervor) is not
    -- usable without at least `echo_min` of it -- not offered in the menu,
    -- and refused here before any AP is spent.
    if def.echo_min then
        local unit = State.units[unit_id]
        local p = unit and State.players[unit.owner]
        if ((p and p.echo) or 0) < def.echo_min then
            return { valid = false, reason = "not enough echo" }
        end
    end

    -- S204: a skill whose cost is discarding a spell (Discharge Spell) is not
    -- usable without a spell card in hand, nor without an enemy it could
    -- attack -- not offered in the menu, refused here before any AP is spent.
    if def.discard_spell then
        local unit = State.units[unit_id]
        if not APSkills.hand_spells(unit and unit.owner)[1] then
            return { valid = false, reason = "no spell in hand to discard" }
        end
        local any = false
        for tid, t in pairs(State.units) do
            if unit and t.owner ~= unit.owner and _q1_target_ok(unit_id, skill_name, def, tid) then
                any = true
                break
            end
        end
        if not any then
            return { valid = false, reason = "no valid target" }
        end
    end

    -- S216: Graft is usable only when a whole walk can finish: a unit card in the hand or discard pile with a use
    -- that another ally the seat owns within 3" can act on (APSkills.graft_piles).
    if def.graft then
        local unit = State.units[unit_id]
        if #APSkills.graft_piles(unit_id, unit and unit.owner) == 0 then
            return { valid = false, reason = 'no unit card to graft, or no ally within 3" to use it' }
        end
    end

    -- S201: a skill that performs a charge (Rushdown) is usable when the
    -- Charge action is: the HUD's Charge toggle is offered only to a unit that
    -- can make a melee attack at all (ui.lua _show_action_choose_action), and
    -- the per-target checks are the charge door's own.
    if def.charge and Combat and Combat.melee_eligibility then
        local melee = Combat.melee_eligibility(unit_id)
        if not melee.valid then
            return { valid = false, reason = melee.reason }
        end
    end

    -- Check per-activation cap (Curse/Pray)
    if def.cap_per_level then
        local usage = State.current_activation.skill_usage[skill_name]
        if usage and usage.uses >= level then
            return { valid = false, reason = "skill cap reached this activation" }
        end
    end

    return { valid = true, level = level }
end

---S50 W1: whether `proxy_id` may be Spirit Master's proxy for `unit_id` --
---ANOTHER unit of the same owner, a Spirit (CARD_DB subtype, or the
---spirit_type flag Umberland Lantern sets), within 6in of the master. The ONE
---owner of that rule: APSkills.is_valid_target (the picker's paint) and the
---spirit_master resolver both ask it, so the offer and the answer agree.
---@param unit_id string The Spirit Master
---@param proxy_id string The candidate proxy
---@return boolean
function APSkills.spirit_proxy_ok(unit_id, proxy_id)
    if proxy_id == unit_id then
        return false
    end
    local unit = State.units[unit_id]
    local proxy = State.units[proxy_id]
    if not unit or not proxy or proxy.owner ~= unit.owner then
        return false
    end
    local is_spirit = proxy.spirit_type
        or (EffectRegistry and EffectRegistry.card_has_subtype(proxy.card_name, "Spirit"))
    if not is_spirit then
        return false
    end
    return Movement.is_within(unit_id, proxy_id, 6) and true or false
end

---S143: can `proxy_id` perform the Spirit Master melee attack on `target_id`
---for `unit_id`? SKILL_DB "Spirit Master": the Spirit "performs a melee attack
---using this unit's ACC, POW, and abilities instead of its own" -- so the
---attack's own abilities (Reach: "This unit's melee attacks can target enemies
---within 2 inches."; Ranged Only) are the MASTER's, read from the Spirit's
---position. Combat.validate_melee_attack under the registry view of the swap
---(EffectRegistry.with_spirit_master_view). The ONE pair test: the resolver,
---the picker's paint (is_valid_target), the second-click repaint and the bot
---(through spirit_master_second_targets) all ask it.
---@param unit_id string The Spirit Master
---@param proxy_id string The Spirit that attacks
---@param target_id string The enemy
---@return table {valid=bool, reason=string|nil}
function APSkills.spirit_master_pair_check(unit_id, proxy_id, target_id)
    if not (EffectRegistry and EffectRegistry.with_spirit_master_view) or not State.units[proxy_id] then
        return Combat.validate_melee_attack(proxy_id, target_id)
    end
    return EffectRegistry.with_spirit_master_view(unit_id, proxy_id, function()
        return Combat.validate_melee_attack(proxy_id, target_id)
    end)
end

---S50 round 2 (P2b): what Spirit Master's picker repaints after the FIRST
---click -- only the partner role for that pick, so a seat cannot build
---{proxy, proxy}, {foe, foe} or {proxy A, a foe only proxy B reaches}. An own
---proxy picked first -> the enemies IT can melee; an enemy picked first -> the
---valid proxies that can melee IT. The same Combat.validate_melee_attack the
---resolver runs (and `valid_targets` is the picker's own list, whose own units
---all passed spirit_proxy_ok), so every pair painted here resolves.
---Only NARROWS the paint: the entries are taken from `valid_targets` (never
---added), and the caller keeps the original list for its membership check.
---@param unit_id string The Spirit Master
---@param first_id string The unit clicked first
---@param valid_targets table Candidate entries { unit_id = ... }
---@return table remaining The subset that pairs with first_id
function APSkills.spirit_master_second_targets(unit_id, first_id, valid_targets)
    local remaining = {}
    local unit = State.units[unit_id]
    local first = State.units[first_id]
    if not unit or not first then
        return remaining
    end
    local first_is_proxy = first.owner == unit.owner
    -- One test per direction, and nothing else: the pick and the candidate must
    -- be a legal melee (attacker, target) pair. validate_melee_attack refuses a
    -- friendly target, so the role follows from it -- an own pick keeps only
    -- enemies, an enemy pick only own units -- and every own unit in a Spirit
    -- Master `valid_targets` already passed spirit_proxy_ok (is_valid_target),
    -- so a separate role / "not first_id" term could never change the result.
    -- S143: the pair test is spirit_master_pair_check (the master's Reach, not
    -- the Spirit's own), the same one the resolver runs.
    for _, t in ipairs(valid_targets or {}) do
        local pair
        if first_is_proxy then
            pair = APSkills.spirit_master_pair_check(unit_id, first_id, t.unit_id)
        else
            pair = APSkills.spirit_master_pair_check(unit_id, t.unit_id, first_id)
        end
        if pair.valid then
            table.insert(remaining, t)
        end
    end
    return remaining
end

-- =========================================================
-- S76 Q1 (D-3 batch 2): the shared reads of the six pack skills
-- =========================================================

---"Nearby" is a defined term: within 1 inch (game_rules.md glossary), the same
---inch engagement measures.
local _NEARBY_INCHES = 1

---Which attack `unit_id` would make on `target_id` for a skill attack, or nil
---and the reason. ONE read for the picker (is_valid_target) and the resolver.
---`def.attack_kind`: "ranged" (Focused Blast) -- a ranged attack only, its RNG
---widened by `def.rng_bonus` for THIS check (ruling FB-b); "any" (Fervor,
---Feign Opening) -- melee when the target is in melee reach, else ranged
---(ruling FV-b: the basic attack picker's own melee preference).
---@param unit_id string
---@param skill_name string
---@param target_id string
---@return string|nil attack_type "melee"|"ranged"
---@return string|nil reason
function APSkills.skill_attack_type(unit_id, skill_name, target_id)
    local def = APSkills.DEFINITIONS[skill_name]
    local unit = State.units[unit_id]
    local target = target_id and State.units[target_id]
    if not def or not unit or not target then
        return nil, "target not found"
    end
    if unit.owner == target.owner then
        return nil, "cannot attack friendly unit"
    end
    local kind = def.attack_kind or "any"
    local melee_reason = nil
    if kind ~= "ranged" then
        local v = Combat.validate_melee_attack(unit_id, target_id)
        if v.valid then
            return "melee", nil
        end
        melee_reason = v.reason
    end
    -- S205: "melee" (Demand Spell) -- a melee attack only, never a shot.
    if kind == "melee" then
        return nil, melee_reason
    end
    -- Ranged: a printed-null RNG can never shoot (section 5); a printed 0 can
    -- be raised by the bonus.
    if not Combat.has_ranged_stats(unit_id) then
        return nil, melee_reason or "unit has no ranged stats"
    end
    local rng = (Combat.effective_stat(unit_id, "rng") or 0) + (def.rng_bonus or 0)
    if rng <= 0 then
        return nil, melee_reason or "no ranged capability"
    end
    local v = Combat.validate_attack_geometry(unit_id, target_id, "ranged", { rng = rng })
    if v.valid then
        return "ranged", nil
    end
    return nil, v.reason
end

---Ruling FO-a: can `enemy_id` retaliate against `unit_id` right now? It has
---melee stats and `unit_id` is inside its retaliation reach -- the same
---Combat.retaliation_range the triggered retaliations gate on (templates.lua)
---and Combat.resolve_retaliation re-checks.
---@param enemy_id string
---@param unit_id string
---@return boolean
function APSkills.can_retaliate_against(enemy_id, unit_id)
    if not State.units[enemy_id] or not State.units[unit_id] then
        return false
    end
    if Combat.has_melee_stats and not Combat.has_melee_stats(enemy_id) then
        return false
    end
    return Movement.is_within(unit_id, enemy_id, Combat.retaliation_range(enemy_id)) and true or false
end

---The unit-target rule of the four S76 Q1 unit pickers (Focused Blast, Feign
---Opening, Fervor's enemy slot, Soul Tithe's ally slot).
---@return boolean
_q1_target_ok = function(unit_id, skill_name, def, target_id)
    local unit = State.units[unit_id]
    local target = State.units[target_id]
    if not unit or not target then
        return false
    end
    if def.effect == "soul_tithe" then
        -- Ruling ST-a: ANOTHER ally the caster's owner owns, rim-to-rim within 6".
        return target_id ~= unit_id
            and target.owner == unit.owner
            and (Movement.is_within(unit_id, target_id, def.range) and true or false)
    end
    if not APSkills.skill_attack_type(unit_id, skill_name, target_id) then
        return false
    end
    if def.feign and not APSkills.can_retaliate_against(target_id, unit_id) then
        return false
    end
    return true
end

---S200: the most echo `unit_id` may spend on `skill_name` -- the skill's level
---for an echo-spending skill (`def.echo_per_level`: Fervor N, "spend up to N
---echo"), read with EffectRegistry.has_skill (the highest copy, as every level
---read). nil for any other skill; 0 for a unit that lacks the skill.
---@param unit_id string
---@param skill_name string
---@return number|nil
function APSkills.echo_max(unit_id, skill_name)
    local def = APSkills.DEFINITIONS[skill_name]
    if not (def and def.echo_per_level) then
        return nil
    end
    local level = EffectRegistry and EffectRegistry.has_skill and EffectRegistry.has_skill(unit_id, skill_name)
    return tonumber(level) or 0
end

---The ordered slots a `def.slots` skill walks (Phases._walk_target_slots, the
---spell machinery): Fervor = the enemy, then the echo amount 1..min(level, echo)
---(ruling FV-a', S76 F2); Soul Tithe = the ally, then the damage 1..3 (ST-a). The unit
---slots narrow through _q1_target_ok, so the walk paints exactly what the
---resolver accepts. nil for any other skill.
---@param unit_id string the caster
---@param skill_name string
---@return table|nil slots
function APSkills.skill_slots(unit_id, skill_name)
    local def = APSkills.DEFINITIONS[skill_name]
    if not def or not def.slots then
        return nil
    end
    local function narrow(cand)
        return _q1_target_ok(unit_id, skill_name, def, cand)
    end
    if def.slots == "fervor" then
        return {
            {
                kind = "unit",
                filter = "enemies",
                candidate_filter = narrow,
                prompt = skill_name .. " — attack which enemy?",
            },
            {
                kind = "number",
                min = def.echo_min,
                max = function()
                    local unit = State.units[unit_id]
                    local p = unit and State.players[unit.owner]
                    return math.min(APSkills.echo_max(unit_id, skill_name) or 0, (p and p.echo) or 0)
                end,
                prompt = skill_name .. " — spend how much echo (extra damage)?",
            },
        }
    end
    if def.slots == "discharge_spell" then
        -- S204: the enemy, then the spell to discard (the seat's own hand,
        -- spells only). The card is still in hand until the resolver.
        return {
            {
                kind = "unit",
                filter = "enemies",
                candidate_filter = narrow,
                prompt = skill_name .. " — attack which enemy?",
            },
            {
                kind = "card_name",
                source = "hand",
                card_filter = function(card)
                    local ct = card and card.card_type
                    return ct == "channel" or ct == "swift"
                end,
                prompt = skill_name .. " — discard which spell?",
            },
        }
    end
    if def.slots == "graft" then
        -- S216: the pile, the unit card, the use, the ally (each list narrowed to what can still finish).
        local owner = State.units[unit_id] and State.units[unit_id].owner
        return {
            {
                kind = "mode",
                options = function()
                    local out = {}
                    for _, pile in ipairs(APSkills.graft_piles(unit_id, owner)) do
                        out[#out + 1] = { value = pile, label = APSkills.GRAFT_PILE_WORDS[pile] }
                    end
                    return out
                end,
                prompt = skill_name .. " — banish a unit card from which pile?",
            },
            {
                kind = "card_name",
                options = function(answers)
                    local out = {}
                    for _, name in ipairs(APSkills.graft_cards(unit_id, owner, answers[1])) do
                        out[#out + 1] = { value = name, label = name }
                    end
                    return out
                end,
                prompt = skill_name .. " — banish which unit card?",
            },
            {
                kind = "mode",
                options = function(answers)
                    local out = {}
                    for _, use in ipairs(APSkills.graft_uses(answers[2])) do
                        if #APSkills.graft_allies(unit_id, use) > 0 then
                            out[#out + 1] = { value = use.key, label = use.label }
                        end
                    end
                    return out
                end,
                prompt = skill_name .. " — use which of its abilities or stats?",
            },
            {
                kind = "unit",
                filter = "owned_allies",
                candidate_filter = function(cand, answers)
                    local use = APSkills.graft_use(answers and answers[2], answers and answers[3])
                    return use ~= nil and APSkills.graft_ally_ok(unit_id, cand, use)
                end,
                prompt = skill_name .. ' — which ally within 3" performs the action?',
            },
        }
    end
    if def.slots == "soul_tithe" then
        return {
            {
                kind = "unit",
                filter = "owned_allies",
                candidate_filter = narrow,
                prompt = skill_name .. " — damage which ally?",
            },
            {
                kind = "number",
                min = 1,
                max = def.max_damage,
                prompt = skill_name .. " — how much damage (echo gained = damage suffered)?",
            },
        }
    end
    return nil
end

---The Overrun move's legality (ruling OV-a), strict: up to effective SPD
---(centre travel), room at the end point (Movement.place_point_ok: on the
---battlefield, no model / husk, no tall or short region), and -- for a walker
----- a path that terrain does not block (units and husks are passed over). A
---flyer's path is never blocked (G28).
---S80 F1 (ruling OV-a, CA-15): Overrun is a MOVE, and a move may curve. A
---walker's chord that terrain blocks is answered by Movement.find_move_path
---with EVERY unit and husk excluded (they are passed over, not gone round),
---bounded by the same effective SPD; the refusal keeps the chord's reason as
---its prefix (Movement.path_refusal_suffix). The third return is the witness
---path the base goes along -- the chord when it was clear (and for a flyer,
---which passes over everything) -- and the pass-over set is judged on it.
---@return boolean ok
---@return string|nil reason
---@return table|nil path {x, y, z} waypoints from the unit to `dest` (when ok)
local function _overrun_ok(unit_id, dest)
    local unit = State.units[unit_id]
    if not unit then
        return false, "unit not found"
    end
    if Movement.finite_xyz(dest) == nil then
        return false, "not a position"
    end
    local base_spd = unit.stats and unit.stats.spd
    if base_spd == nil or base_spd == "-" then
        return false, "null speed stat"
    end
    local spd = Combat.effective_stat(unit_id, "spd") or base_spd
    local dist = Movement.to_inches(Movement.distance(unit.position, dest))
    if not (dist <= spd + 0.001) then -- luacheck: ignore 581 (NaN is the point)
        return false, "exceeds speed"
    end
    local ok_room, why_room = Movement.place_point_ok(unit_id, dest)
    if not ok_room then
        return false, why_room
    end
    local chord = { Movement.copy_xyz(unit.position), Movement.copy_xyz(dest) }
    if not Movement.is_flying(unit_id) then
        -- The region band only: every unit and husk is excluded (passed over).
        local exclude = {}
        for uid in pairs(State.units) do
            exclude[uid] = true
        end
        for hid in pairs(State.husks or {}) do
            exclude[hid] = true
        end
        local chord_reason = nil
        if not Movement.has_loe(unit.position, dest, { unit.guid }).clear then
            chord_reason = "path blocked"
        else
            local clear, blocker =
                Movement.has_clear_charge_path(unit.position, dest, Movement.base_radius_of(unit), exclude)
            if not clear then
                chord_reason = "path blocked by " .. tostring(blocker or "obstacle")
            end
        end
        if chord_reason then
            local found, why =
                Movement.find_move_path(unit_id, dest, { max_inches = spd, exclude = exclude, skip_chord = true })
            if not found then
                return false, chord_reason .. Movement.path_refusal_suffix(why, spd)
            end
            return true, nil, found.path
        end
    end
    return true, nil, chord
end

---OV-b along a path (S80 F1): every other unit whose base the mover's base
---overlaps on ANY segment of `path`, nearest along the path first (its
---distance from the start of the first segment that overlaps it, plus the
---path run before that segment; for the chord that is the distance from the
---origin, exactly as before S80).
---@param unit_id string the mover
---@param path table {x, y, z} waypoints
---@return string[] ids
local function _overrun_passed(unit_id, path)
    local radius = Movement.base_radius_of(State.units[unit_id])
    local passed = {}
    for uid, u in pairs(State.units) do
        if uid ~= unit_id and u.position then
            local reach = radius + Movement.base_radius_of(u) - 0.001
            local run = 0
            for i = 1, #path - 1 do
                local a, b = path[i], path[i + 1]
                if Movement.segment_point_distance_inches(a, b, u.position) < reach then
                    table.insert(passed, {
                        id = uid,
                        along = run + Movement.to_inches(Movement.distance(a, u.position)),
                    })
                    break
                end
                run = run + Movement.to_inches(Movement.distance(a, b))
            end
        end
    end
    table.sort(passed, function(a, b)
        if a.along ~= b.along then
            return a.along < b.along
        end
        return a.id < b.id
    end)
    local ids = {}
    for i, p in ipairs(passed) do
        ids[i] = p.id
    end
    return ids
end

---S92 (Stage 3a): what an Overrun to `dest` would pass over -- the
---resolver's own two reads (_overrun_ok's legality and witness path, then
---_overrun_passed along it), PURE: nothing moves, no free hit is asked,
---nothing is damaged. For a caller judging a point before choosing it (the
---bot); the door still runs Phases._skill_position_status. Never throws.
---@param unit_id string
---@param dest table {x, y, z}
---@return boolean ok
---@return string[]|nil passed ids, nearest first (when ok)
---@return string|nil reason (when not ok)
function APSkills.overrun_preview(unit_id, dest)
    local ok_call, ok, why, path = pcall(_overrun_ok, unit_id, dest)
    if not ok_call then
        return false, nil, "the preview faulted: " .. tostring(ok)
    end
    if not ok then
        return false, nil, why
    end
    local ok_p, passed = pcall(_overrun_passed, unit_id, path)
    if not ok_p then
        return false, nil, "the preview faulted: " .. tostring(passed)
    end
    return true, passed, nil
end

---Relocate's 12in clause plus the Place's room (ruling RL-a, G30), strict.
---@return boolean ok
---@return string|nil reason
local function _relocate_ok(unit_id, def, dest)
    local unit = State.units[unit_id]
    if not unit then
        return false, "unit not found"
    end
    if Movement.finite_xyz(dest) == nil then
        return false, "not a position"
    end
    local dist = Movement.to_inches(Movement.distance(unit.position, dest))
    if not (dist <= def.place_range + 0.001) then -- luacheck: ignore 581
        return false, "farther than " .. tostring(def.place_range) .. " inches"
    end
    return Movement.place_point_ok(unit_id, dest)
end

---The position picker's per-skill check (Phases._prompt_skill_position calls it
---after the nudge, the edge pull and the room check): Overrun's SPD and path,
---Relocate's 12in. A drop at most Movement.speed_clamp_tolerance() past the
---limit is pulled onto it first (as a move drop is). Any other skill: accepted
---unchanged. Never throws.
---@param unit_id string
---@param skill_name string
---@param dest table {x, y, z}
---@return boolean ok
---@return table dest the (possibly pulled) destination
---@return string|nil reason
function APSkills.position_check(unit_id, skill_name, dest)
    local def = APSkills.DEFINITIONS[skill_name]
    local unit = State.units[unit_id]
    if not def or not unit or (def.effect ~= "overrun" and def.effect ~= "relocate") then
        return true, dest, nil
    end
    local limit
    if def.effect == "overrun" then
        limit = Combat.effective_stat(unit_id, "spd") or 0
    else
        limit = def.place_range
    end
    local pulled = Movement.clamp_to_speed(unit.position, dest, limit)
    if pulled == nil then
        return false, dest, (def.effect == "overrun") and "exceeds speed" or ("farther than " .. limit .. " inches")
    end
    local ok, why
    if def.effect == "overrun" then
        ok, why = _overrun_ok(unit_id, pulled)
    else
        ok, why = _relocate_ok(unit_id, def, pulled)
    end
    if not ok then
        return false, dest, why
    end
    return true, pulled, nil
end

---Check if a target is valid for the given AP skill.
---@param unit_id string The unit using the skill
---@param skill_name string
---@param target_id string
---@return boolean
function APSkills.is_valid_target(unit_id, skill_name, target_id)
    local def = APSkills.DEFINITIONS[skill_name]
    if not def then
        return false
    end

    -- S76 Q1: the skill-attack picker (Focused Blast, Feign Opening) and the
    -- two slot-walk unit slots (Fervor's enemy, Soul Tithe's ally).
    if def.target_filter == "skill_attack" or def.slots then
        return _q1_target_ok(unit_id, skill_name, def, target_id)
    end

    -- Position-based and discard-spell-pick skills skip unit target validation
    -- (their "target" is a board position or a spell name, not a unit_id).
    -- "reforge" passes both an item name AND a target unit through the
    -- custom picker chain (Phase 2H-46) — _action_skill drives target
    -- validation through Phases._get_reforge_targets, so short-circuit here.
    -- "necromancy" / "call_spellbound" (S24 Stage 7) take a CARD NAME, never a
    -- unit_id: their pickers list the caster's discard / deck, and the
    -- resolvers re-validate the pick against CARD_DB themselves.
    if _CARD_NAME_TARGET_FILTERS[def.target_filter] then
        return true
    end

    local unit = State.units[unit_id]
    local target = State.units[target_id]
    if not unit or not target then
        return false
    end

    -- S50 W1: Spirit Master paints BOTH halves of its pair in one picker --
    -- the proxy and the enemy. SKILL_DB: "Another Spirit ally within 6 inches
    -- performs a melee attack using this unit's ACC, POW, and abilities
    -- instead of its own." So never the caster; an own unit only if it can be
    -- the proxy AND has someone to hit; an enemy only if some proxy can reach
    -- it (the same Combat.validate_melee_attack the resolver runs). No range /
    -- once-per-ally terms apply (the definition carries neither).
    if def.target_filter == "spirit_ally_and_enemy" then
        -- (The caster is refused by spirit_proxy_ok's "another" term.)
        if target.owner == unit.owner then
            if not APSkills.spirit_proxy_ok(unit_id, target_id) then
                return false
            end
            -- S143: the pair test under the swap (spirit_master_pair_check).
            for eid, e in pairs(State.units) do
                if e.owner ~= unit.owner and APSkills.spirit_master_pair_check(unit_id, target_id, eid).valid then
                    return true
                end
            end
            return false
        end
        for pid, p in pairs(State.units) do
            if
                p.owner == unit.owner
                and APSkills.spirit_proxy_ok(unit_id, pid)
                and APSkills.spirit_master_pair_check(unit_id, pid, target_id).valid
            then
                return true
            end
        end
        return false
    end

    -- Target filter
    if def.target_filter == "spellbound_allies" then
        if target.owner ~= unit.owner or target_id == unit_id then
            return false
        end
        if not EffectRegistry.card_has_subtype(target.card_name, "Spellbound") then
            return false
        end
        -- S62 (CA-17): the swap needs room both ways -- the picker must not
        -- offer an ally the resolver then refuses.
        if Movement.swap_fit_ok and not Movement.swap_fit_ok(unit_id, target_id) then
            return false
        end
    elseif def.target_filter == "allies" then
        if target.owner ~= unit.owner then
            return false
        end
    elseif def.target_filter == "other_allies" then
        if target.owner ~= unit.owner or target_id == unit_id then
            return false
        end
    elseif def.target_filter == "enemies" then
        if target.owner == unit.owner then
            return false
        end
    end

    -- Range check
    local range = def.range
    if def.range_stat then
        -- S53: a printed-null range stat can never be used (game_rules.md §5),
        -- so the skill has no target at all -- the range_floor below is for
        -- a printed 0, not for a null. (Unreachable today: no null-RNG card
        -- carries Heal.)
        if Combat.printed_stat_is_null(unit_id, def.range_stat) then
            return false
        end
        range = Combat.effective_stat(unit_id, def.range_stat) or 0
        -- S123 (owner ruling 2026-11-15): Heal reads "An ally nearby or within
        -- RNG", so its reach is max(nearby, RNG): 1" at RNG 0 (Sigrith), RNG
        -- when that is larger. Was a 6" fallback for RNG <= 0.
        if def.range_floor and range < def.range_floor then
            range = def.range_floor
        end
    end
    -- The healer itself is always in its own reach (FAQ July 2026 HEAL: a
    -- unit with this ability can target itself) -- no self-distance / self-LoE
    -- trace.
    -- S235: `range_ignores_loe` (Swap Spellbound, "ignoring obstacles") measures the distance only.
    local within = def.range_ignores_loe and Movement.is_within_distance or Movement.is_within
    if range and target_id ~= unit_id and not within(unit_id, target_id, range) then
        return false
    end

    -- Once-per-ally check
    if def.once_per_ally then
        local usage = State.current_activation.skill_usage[skill_name]
        if usage and usage.targeted_allies and usage.targeted_allies[target_id] then
            return false
        end
    end

    -- Battle Cry: target rank must be <= user rank
    if skill_name == "Battle Cry" then
        local user_card = CARD_DB and CARD_DB[unit.card_name]
        local target_card = CARD_DB and CARD_DB[target.card_name]
        if user_card and target_card then
            -- 🔴 S35 F10: Config.RANK_ORDER (config.lua), not the stale
            -- `{ basic, elite, champion, seeker }` literal. Measured against
            -- cards.lua: no card is rank "champion" or "seeker", and the two
            -- real ranks above elite -- `unique` (44 rows) and `legendary`
            -- (24) -- were both absent, so the `or 0` tail INVERTED this gate
            -- for exactly the ranks that exist. A unique USER scored 0 and
            -- could rally nobody at all (a basic ally read as 1 > 0), while a
            -- unique or legendary TARGET scored 0 and always passed. The tail
            -- is now `or 1` for the same reason it is `or 1` on the spell
            -- sites: an unranked card is treated as the lowest REAL rank
            -- rather than as below-basic. Unreachable today -- all 66 unit
            -- rows carry a rank, and the only 15 rankless rows in CARD_DB are
            -- relics, which are never units.
            local rank_order = Config.RANK_ORDER
            local user_rank = rank_order[user_card.rank] or 1
            local target_rank = rank_order[target_card.rank] or 1
            if target_rank > user_rank then
                return false
            end
        end
    end

    return true
end

-- =========================================================
-- Effect resolvers
-- =========================================================

---@type table<string, fun(def: table, unit_id: string, level: number, targets: table, callback: function)>
local _skill_resolvers = {}

-- Heal: recover level health for target ally
_skill_resolvers["heal_ally"] = function(_def, _unit_id, level, targets, callback)
    if targets[1] and State.units[targets[1]] then
        Combat.recover_health(targets[1], level)
    end
    callback({ valid = true })
end

-- Battle Cry: grant the ally an attack OR a move. Per the card, the granting
-- player chooses which when the grant drains (Phases._prompt_granted_choice) —
-- the seat UI only supplies the ally, so the resolver records the choice as
-- "attack_or_move" rather than committing to a type here.
_skill_resolvers["battle_cry"] = function(_def, _unit_id, _level, targets, callback)
    if not targets[1] or not State.units[targets[1]] then
        callback({ valid = true })
        return
    end

    local target_id = targets[1]

    if State.current_activation and State.current_activation.granted_actions then
        table.insert(State.current_activation.granted_actions, {
            unit_id = target_id,
            action = "attack_or_move",
        })
        Events.fire("on_free_action_granted", {
            unit_id = target_id,
            action = "attack_or_move",
            source = "Battle Cry",
        })
    end

    callback({ valid = true })
end

-- Curse: for each enemy within range, opponent loses 1 echo (cap per activation)
_skill_resolvers["curse_aoe"] = function(def, unit_id, level, _targets, callback)
    local unit = State.units[unit_id]
    if not unit then
        callback({ valid = true })
        return
    end
    local opponent = (unit.owner == "player1") and "player2" or "player1"
    local usage = State.current_activation.skill_usage["Curse"]
    local current_uses = usage and usage.uses or 0
    local cap = level

    local count = 0
    for uid, u in pairs(State.units) do
        if u.owner ~= unit.owner and Movement.is_within(unit_id, uid, def.range) then
            if current_uses + count < cap then
                count = count + 1
            end
        end
    end

    if count > 0 and State.players[opponent] then
        local deduct = math.min(count, State.players[opponent].echo)
        State.players[opponent].echo = State.players[opponent].echo - deduct
        -- Update usage
        if not State.current_activation.skill_usage["Curse"] then
            State.current_activation.skill_usage["Curse"] = { uses = 0 }
        end
        State.current_activation.skill_usage["Curse"].uses = State.current_activation.skill_usage["Curse"].uses + deduct
    end

    callback({ valid = true, count = count })
end

-- Pray: for each other ally within range, gain 1 echo (cap per activation)
_skill_resolvers["pray_aoe"] = function(def, unit_id, level, _targets, callback)
    local unit = State.units[unit_id]
    if not unit then
        callback({ valid = true })
        return
    end
    local usage = State.current_activation.skill_usage["Pray"]
    local current_uses = usage and usage.uses or 0
    local cap = level

    local count = 0
    for uid, u in pairs(State.units) do
        if uid ~= unit_id and u.owner == unit.owner and Movement.is_within(unit_id, uid, def.range) then
            if current_uses + count < cap then
                count = count + 1
            end
        end
    end

    if count > 0 and State.players[unit.owner] then
        State.players[unit.owner].echo = State.players[unit.owner].echo + count
        if not State.current_activation.skill_usage["Pray"] then
            State.current_activation.skill_usage["Pray"] = { uses = 0 }
        end
        State.current_activation.skill_usage["Pray"].uses = State.current_activation.skill_usage["Pray"].uses + count
    end

    callback({ valid = true, count = count })
end

-- Spell Focus: next spell this activation costs 1 fewer echo
_skill_resolvers["spell_focus"] = function(_def, _unit_id, _level, _targets, callback)
    if State.current_activation then
        State.current_activation.spell_focus_active = true
    end
    callback({ valid = true })
end

-- Wild Strike: melee attack with -2 ACC, on hit +2 damage
---Apply skill-attack damage through the full combat damage pipeline (so
---on_damage_about_to_be_dealt reactions — Distract, Protection, Resistance,
---Vexillum — fire on skill hits exactly as on a basic attack) and commit the
---action like an attack. Async: `after()` runs once the pipeline, including any
---interactive continuation (e.g. a Distract prompt), has fully resolved.
---
---Combat skills are as committal as a basic attack: the dice have been rolled,
---so the undo snapshot is dropped here (mirrors Actions.perform_attack's
---point-of-no-return) — a player cannot revert a skill attack or reclaim its AP.
---@param attacker_id string unit credited with the attack (the proxy for Spirit Master)
---@param target_id string
---@param amount number final damage to deal (including any skill bonus)
---@param result table the resolve_attack result (carries result_type for tagging)
---@param after fun() post-damage continuation (defeat checks, on_attack_resolved, ...)
local function _apply_skill_attack_damage(attacker_id, target_id, amount, result, after)
    State.clear_undo()
    -- S99 F3: a skill attack had no chat line (live: Smite defeated its target
    -- and the chat showed only the die). `amount` carries the skill's bonus.
    if Combat.announce_attack then
        Combat.announce_attack(attacker_id, target_id, result, "skill attack", amount)
    end
    local function apply()
        if not State.units[target_id] then
            -- The pre-damage push moved the defender onto lethal terrain.
            after()
            return
        end
        Combat.apply_damage(target_id, amount, {
            source = "attack",
            source_unit_id = attacker_id,
            source_context = { attack_result = result.result_type, attack = result },
        }, after)
    end
    -- S113: the pre-damage window every other attack path opens (perform_attack,
    -- the free / granted / Fang attacks, retaliation). Its one subscriber is
    -- Knockback ("whenever this unit scores a hit, it may push the defender"),
    -- which a skill attack's hit never offered before.
    if Actions and Actions.fire_pre_damage then
        Actions.fire_pre_damage({
            attacker_id = attacker_id,
            target_id = target_id,
            attack_type = result.attack_type,
            result = result,
            continuations = {},
        }, apply)
    else
        apply()
    end
end

---The terminal of a skill attack whose bearer its own Penance defeated (fixer
---reading FM-1): valid -- the skill fired, use_skill's refund wrapper refunds
---only valid == false -- and cancelled (the Q2 actions.lua shape). The defeat
---already tore down the activation if the bearer was the active unit.
---@param extra table|nil fields merged in (Onslaught / Sweep: attacks so far)
---@return table
local function _penance_cancel(extra)
    local r = { valid = true, cancelled = true, self_defeated = true, reason = "attacker defeated by Penance" }
    for k, v in pairs(extra or {}) do
        r[k] = v
    end
    return r
end

---Ruling SA-a: a RANGED skill attack provokes the engaged enemies' free hits
---before the roll (section 6.3 step 3), as perform_attack's ranged arm does.
---`after()` runs once they have all resolved with the attacker alive; a dead
---attacker ends the skill through `callback` (cancelled -- no refund, the
---provokes_retaliation shape). S76 FM: moved up from the Q1 block so the two
---older ranged skill attacks (Overwhelm, Bombardment) can call it too.
local function _ranged_free_hits(unit_id, after, callback)
    -- S76 F2: the one mechanism lives in actions.lua (the granted-AP attack and
    -- Fang's free attack use it too). No target check here: every caller
    -- checks its own target(s) after.
    Actions.ranged_free_hits_then(unit_id, "ranged", nil, after, callback, "unit defeated by retaliation")
end

_skill_resolvers["wild_strike"] = function(_def, unit_id, _level, targets, callback)
    local target_id = targets[1]
    if not target_id or not State.units[target_id] then
        callback({ valid = false, reason = "no valid target" })
        return
    end

    -- Validate melee attack
    local validation = Combat.validate_melee_attack(unit_id, target_id)
    if not validation.valid then
        callback({ valid = false, reason = validation.reason })
        return
    end

    -- Register temporary stat modifier for this attack
    local acc_source = "wild_strike_acc:" .. unit_id

    -- (S178 round 3: a named handler, so the agent bridge's mirror registers it again)
    Events.on_recipe("on_compute_stat", "stat_add", { unit_id, "acc", -2 }, { source_id = acc_source, priority = 3 })

    -- Roll die and resolve
    local unit = State.units[unit_id]
    local target_unit = State.units[target_id]
    -- S76: Penance, immediately before the d20 (PN-1 / PN-4).
    Combat.penance_then(unit_id, target_id, "melee", function()
        -- S146 R1 (owner ruling 2026-11-17): Brutal Outburst after this roll (the attacking unit's seat).
        Combat.roll_die(
            unit.owner,
            Combat.offer_after_roll_then(unit_id, target_id, "Wild Strike attack", function(die_value)
                local result = Combat.resolve_attack(unit_id, target_id, "melee", die_value)

                -- Wild Strike: on hit, +2 damage
                local bonus = 0
                if result.result_type == "hit" or result.result_type == "crit_hit" then
                    bonus = 2
                end

                _apply_skill_attack_damage(unit_id, target_id, result.damage + bonus, result, function()
                    -- Clean up stat modifier
                    Events.off(acc_source)

                    -- Thread the on_attack_resolved tail through process_defeat so a
                    -- Death-Throes target opening a neighbor's Persist resolves first.
                    local function _after_defeat(defeated)
                        -- S71 / D-22: the Fang shape -- seeded lists, the ordered
                        -- fire, retaliators then continuations drained, one-shot tail.
                        Actions.note_hit(unit_id, target_id, "melee", result)
                        local ev = {
                            attacker_id = unit_id,
                            target_id = target_id,
                            attack_type = "melee",
                            result = result,
                            defeated = defeated,
                            defender_defeated = defeated,
                            retaliators = {},
                            continuations = {},
                        }
                        Combat.stamp_attack_outcome(ev)
                        Events.fire_ordered("on_attack_resolved", ev, Actions.attack_resolved_opts(unit_id))
                        Actions.drain_attack_resolved(ev, unit_id, function()
                            result.valid = true
                            result.defeated = defeated
                            callback(result)
                        end)
                    end

                    if State.units[target_id] and Combat.check_defeat(target_id) then
                        Combat.process_defeat(target_id, unit_id, function()
                            _after_defeat(true)
                        end)
                    else
                        _after_defeat(false)
                    end
                end)
            end, function(reason)
                -- Removed by the Outburst: the AP stay spent (valid), no leak.
                Events.off(acc_source)
                callback({ valid = true, cancelled = true, reason = reason })
            end),
            {
                reason = "wild_strike",
                attack_type = "melee",
                attacker_card = unit and unit.card_name or unit_id,
                target_card = target_unit and target_unit.card_name or target_id,
                -- Fix round 2 (Phase C Task 6 / Last Wail review), Finding 1: this
                -- die roll is reachable from inside an advance-on-failure drain
                -- (Last Wail's parting-shot skill) the same way the granted-attack
                -- die roll was (actions.lua:1343-1361, fix round 1). No roll
                -- happened, so clean up the temporary ACC modifier (it would
                -- otherwise leak forever) and refund via the wrapped callback
                -- (use_skill / use_skill_from_grant auto-refund on valid=false).
                on_refused = function()
                    Events.off(acc_source)
                    callback({ valid = false, reason = "die roll prompt could not be rendered" })
                end,
            }
        )
    end, function()
        -- S76 FM-1: the bearer's own Penance defeated it -- no die, no
        -- attack; the temporary ACC handler must not leak, nothing is refunded.
        Events.off(acc_source)
        callback(_penance_cancel())
    end)
end

-- Smite: melee attack with +2 ACC, +5 extra damage on hit or graze
_skill_resolvers["smite"] = function(_def, unit_id, _level, targets, callback)
    local target_id = targets[1]
    if not target_id or not State.units[target_id] then
        callback({ valid = false, reason = "no valid target" })
        return
    end

    local validation = Combat.validate_melee_attack(unit_id, target_id)
    if not validation.valid then
        callback({ valid = false, reason = validation.reason })
        return
    end

    local acc_source = "smite_acc:" .. unit_id
    Events.on_recipe("on_compute_stat", "stat_add", { unit_id, "acc", 2 }, { source_id = acc_source, priority = 3 })

    local unit = State.units[unit_id]
    local target_unit = State.units[target_id]
    -- S76: Penance, immediately before the d20 (PN-1 / PN-4).
    Combat.penance_then(unit_id, target_id, "melee", function()
        -- S146 R1 (owner ruling 2026-11-17): Brutal Outburst after this roll (the attacking unit's seat).
        Combat.roll_die(
            unit.owner,
            Combat.offer_after_roll_then(unit_id, target_id, "Smite attack", function(die_value)
                local result = Combat.resolve_attack(unit_id, target_id, "melee", die_value)

                local bonus = 0
                if
                    result.result_type == "hit"
                    or result.result_type == "crit_hit"
                    or result.result_type == "graze"
                    or result.result_type == "crit_graze"
                then
                    bonus = 5
                end
                -- S166 E1 (FAQ, RULINGS 36): "5 extra damage" lands on every class, so it is the extra a
                -- critical graze keeps when Distract converts the hit (templates.lua reads it).
                result.extra_damage = bonus

                _apply_skill_attack_damage(unit_id, target_id, result.damage + bonus, result, function()
                    Events.off(acc_source)

                    local function _after_defeat(defeated)
                        -- S71 / D-22: the Fang shape -- seeded lists, the ordered
                        -- fire, retaliators then continuations drained, one-shot tail.
                        Actions.note_hit(unit_id, target_id, "melee", result)
                        local ev = {
                            attacker_id = unit_id,
                            target_id = target_id,
                            attack_type = "melee",
                            result = result,
                            defeated = defeated,
                            defender_defeated = defeated,
                            retaliators = {},
                            continuations = {},
                        }
                        Combat.stamp_attack_outcome(ev)
                        Events.fire_ordered("on_attack_resolved", ev, Actions.attack_resolved_opts(unit_id))
                        Actions.drain_attack_resolved(ev, unit_id, function()
                            result.valid = true
                            result.defeated = defeated
                            callback(result)
                        end)
                    end

                    if State.units[target_id] and Combat.check_defeat(target_id) then
                        Combat.process_defeat(target_id, unit_id, function()
                            _after_defeat(true)
                        end)
                    else
                        _after_defeat(false)
                    end
                end)
            end, function(reason)
                Events.off(acc_source)
                callback({ valid = true, cancelled = true, reason = reason })
            end),
            {
                reason = "smite",
                attack_type = "melee",
                attacker_card = unit and unit.card_name or unit_id,
                target_card = target_unit and target_unit.card_name or target_id,
                -- Fix round 2 (Phase C Task 6 / Last Wail review), Finding 1: see
                -- wild_strike's identical on_refused above.
                on_refused = function()
                    Events.off(acc_source)
                    callback({ valid = false, reason = "die roll prompt could not be rendered" })
                end,
            }
        )
    end, function()
        -- S76 FM-1: the bearer's own Penance defeated it -- no die, no
        -- attack; the temporary ACC handler must not leak, nothing is refunded.
        Events.off(acc_source)
        callback(_penance_cancel())
    end)
end

-- Teleport: move unit to a position (provokes retaliation, handled by use_skill)
_skill_resolvers["teleport"] = function(_def, unit_id, _level, targets, callback)
    local dest = targets[1]
    -- S50 W11 (defence in depth behind the position picker): a table is not a
    -- position. `{}` used to THROW in the old centre clamp after use_skill had
    -- spent the 2 AP, and a NaN coordinate teleported the unit to NaN. Refused
    -- here, the refund wrapper in use_skill gives the AP back.
    if Movement.finite_xyz(dest) == nil then
        callback({ valid = false, reason = "no valid destination" })
        return
    end

    -- S62 (CA-17), §14.5 Place: teleport_unit refuses a point with no room for
    -- the base (off the battlefield, on a model / husk, inside a tall / short
    -- region) -- the door's own nudge handles shallow overlaps and refuses
    -- stacks before this; bounds and regions are what reaches here. The
    -- refund wrapper gives the 2 AP back on valid = false.
    -- S205: its own place (Heavy on the bearer does not stop it).
    local res = Movement.teleport_unit(unit_id, dest, { by = State.units[unit_id] and State.units[unit_id].owner })
    if not res or not res.moved then
        callback({ valid = false, reason = (res and res.reason) or "no valid destination" })
        return
    end
    callback({ valid = true })
end

-- Swap Spellbound: swap positions with a Spellbound ally within 10"
_skill_resolvers["swap_spellbound"] = function(_def, unit_id, _level, targets, callback)
    local target_id = targets[1]
    if not target_id or not State.units[target_id] then
        callback({ valid = false, reason = "no valid target" })
        return
    end

    local unit = State.units[unit_id]
    local target = State.units[target_id]
    local unit_pos = unit.position
    local target_pos = target.position

    -- S62 (CA-17, review lens B): a §14.5 Swap needs room for EACH base at the
    -- other's point (a wide caster cannot take a narrow ally's spot at the
    -- edge, against a block or beside a model). Mirrors the target filter;
    -- refused here with the reason, the AP comes back through use_skill.
    if Movement.swap_fit_ok then
        local fit, why = Movement.swap_fit_ok(unit_id, target_id)
        if not fit then
            callback({ valid = false, reason = why })
            return
        end
    end

    -- S205: Heavy -- a swap the caster's side makes; an enemy Heavy unit in it
    -- (never a target today: the filter is an ally) blocks the whole swap.
    if Movement.heavy_blocks_swap and Movement.heavy_blocks_swap(unit_id, target_id, unit.owner) then
        callback({ valid = false, reason = "Heavy: the swap does not happen" })
        return
    end

    -- Swap positions
    unit.position = target_pos
    target.position = unit_pos

    local obj1 = getObjectFromGUID(unit.guid)
    if obj1 then
        obj1.setPositionSmooth(target_pos)
    end
    local obj2 = getObjectFromGUID(target.guid)
    if obj2 then
        obj2.setPositionSmooth(unit_pos)
    end

    if Engagement and Engagement.update then
        Engagement.update()
    end

    -- S63 (CA-22): a Swap fires on_move_resolved for both units (forced,
    -- force_type "swap", a hop) so a unit swapped onto a Hazardous piece
    -- ticks. Same emitter as Amblis Transposition. A lethal landing tick
    -- defeats the caster INSIDE this resolver (the Teleport skill's shape);
    -- _action_skill's tail hands the turn off when the active unit died.
    Movement.fire_swap_moves(unit_id, unit_pos, target_pos, target_id, target_pos, unit_pos)

    callback({ valid = true })
end

-- Onslaught: up to 3 sequential melee attacks
_skill_resolvers["onslaught"] = function(_def, unit_id, _level, targets, callback)
    local results = {}

    local function resolve_attack(index)
        local target_id = targets[index]
        if not target_id or not State.units[target_id] or not State.units[unit_id] then
            callback({ valid = true, attacks = results })
            return
        end

        local validation = Combat.validate_melee_attack(unit_id, target_id)
        if not validation.valid then
            callback({ valid = true, attacks = results })
            return
        end

        local unit = State.units[unit_id]
        local target_unit = State.units[target_id]
        -- S76: Penance before EACH attack's d20 (PN-1 / PN-4).
        Combat.penance_then(unit_id, target_id, "melee", function()
            -- S146 R1 (owner ruling 2026-11-17): Brutal Outburst after this roll (the attacking unit's seat).
            Combat.roll_die(
                unit.owner,
                Combat.offer_after_roll_then(unit_id, target_id, "Onslaught attack", function(die_value)
                    local result = Combat.resolve_attack(unit_id, target_id, "melee", die_value)
                    _apply_skill_attack_damage(unit_id, target_id, result.damage, result, function()
                        -- Thread the per-attack tail through process_defeat so a
                        -- Death-Throes target opening a neighbor's Persist resolves
                        -- before the next attack in the loop is rolled.
                        local function _after_defeat(defeated)
                            -- S71 / D-22: the Fang shape, per attack. The next die rolls
                            -- only after THIS attack's retaliations and continuations
                            -- resolved; a retaliation kill ends the loop at resolve_attack's
                            -- `State.units[unit_id]` check.
                            Actions.note_hit(unit_id, target_id, "melee", result)
                            local ev = {
                                attacker_id = unit_id,
                                target_id = target_id,
                                attack_type = "melee",
                                result = result,
                                defeated = defeated,
                                defender_defeated = defeated,
                                retaliators = {},
                                continuations = {},
                            }
                            Combat.stamp_attack_outcome(ev)
                            Events.fire_ordered("on_attack_resolved", ev, Actions.attack_resolved_opts(unit_id))
                            Actions.drain_attack_resolved(ev, unit_id, function()
                                table.insert(results, { result = result, defeated = defeated })

                                if index < 3 then
                                    resolve_attack(index + 1)
                                else
                                    callback({ valid = true, attacks = results })
                                end
                            end)
                        end

                        if State.units[target_id] and Combat.check_defeat(target_id) then
                            Combat.process_defeat(target_id, unit_id, function()
                                _after_defeat(true)
                            end)
                        else
                            _after_defeat(false)
                        end
                    end)
                end, function()
                    -- Removed by the Outburst: this attack is over (no result);
                    -- the sequence goes on to the next attack, whose own checks end
                    -- it when the attacker or its target is gone. AP stay spent.
                    if index < 3 then
                        resolve_attack(index + 1)
                    else
                        callback({ valid = true, attacks = results })
                    end
                end),
                {
                    reason = "onslaught",
                    attack_type = "melee",
                    attacker_card = unit and unit.card_name or unit_id,
                    target_card = target_unit and target_unit.card_name or target_id,
                    -- Fix round 2 (Phase C Task 6 / Last Wail review), Finding 1:
                    -- this die roll is reachable from inside an advance-on-failure
                    -- drain. Unlike wild_strike/smite this is a sequence (up to 3
                    -- attacks) -- any earlier attacks in `results` already landed,
                    -- so this must NOT report valid=false (which would refund the
                    -- WHOLE skill's AP cost even though real damage already
                    -- happened). Mirror the "ran out of valid targets" early
                    -- returns above: stop the sequence, report what happened so
                    -- far as valid=true, no refund.
                    -- Fix round 3 (2026-08-04 Phase C final review), Finding 1:
                    -- that reasoning only holds when `results` is non-empty. A
                    -- refusal on the FIRST roll (index 1) means zero attacks
                    -- landed -- reporting valid=true there burned the whole AP
                    -- cost (and, under Last Wail's grant, the spirit's entire
                    -- "one action up to 2 AP") for literally nothing. Report
                    -- valid=false in that case so use_skill / use_skill_from_grant's
                    -- own refund path returns the AP, exactly as a resolver
                    -- rejection would.
                    on_refused = function()
                        if #results == 0 then
                            callback({ valid = false, reason = "onslaught die roll refused before any attack landed" })
                        else
                            callback({ valid = true, attacks = results })
                        end
                    end,
                }
            )
        end, function()
            -- S76 FM-1: the bearer's own Penance defeated it -- the sequence
            -- stops; the attacks that already landed stand, nothing is refunded.
            callback(_penance_cancel({ attacks = results }))
        end)
    end

    resolve_attack(1)
end

-- Sweep: 2 melee attacks at -2 ACC vs 2 different enemies
_skill_resolvers["sweep"] = function(_def, unit_id, _level, targets, callback)
    if not targets[1] or not targets[2] then
        callback({ valid = false, reason = "sweep requires 2 targets" })
        return
    end
    if targets[1] == targets[2] then
        callback({ valid = false, reason = "sweep targets must be different" })
        return
    end

    local acc_source = "sweep_acc:" .. unit_id
    Events.on_recipe("on_compute_stat", "stat_add", { unit_id, "acc", -2 }, { source_id = acc_source, priority = 3 })

    local results = {}

    local function resolve_attack(index)
        local target_id = targets[index]
        if not target_id or not State.units[target_id] or not State.units[unit_id] then
            Events.off(acc_source)
            callback({ valid = true, attacks = results })
            return
        end

        local validation = Combat.validate_melee_attack(unit_id, target_id)
        if not validation.valid then
            Events.off(acc_source)
            callback({ valid = true, attacks = results })
            return
        end

        local unit = State.units[unit_id]
        local target_unit = State.units[target_id]
        -- S76: Penance before EACH attack's d20 (PN-1 / PN-4).
        Combat.penance_then(unit_id, target_id, "melee", function()
            -- S146 R1 (owner ruling 2026-11-17): Brutal Outburst after this roll (the attacking unit's seat).
            Combat.roll_die(
                unit.owner,
                Combat.offer_after_roll_then(unit_id, target_id, "Sweep attack", function(die_value)
                    local result = Combat.resolve_attack(unit_id, target_id, "melee", die_value)
                    _apply_skill_attack_damage(unit_id, target_id, result.damage, result, function()
                        local function _after_defeat(defeated)
                            -- S71 / D-22: the Fang shape, per attack (Onslaught's loop).
                            -- The -2 ACC stays registered across attack 1's drain -- attack
                            -- 2 still needs it, and it only reads the Sweep attacker's own
                            -- ACC, which a retaliation against it never reads -- and is
                            -- removed in the final tail (or resolve_attack's early exits).
                            Actions.note_hit(unit_id, target_id, "melee", result)
                            local ev = {
                                attacker_id = unit_id,
                                target_id = target_id,
                                attack_type = "melee",
                                result = result,
                                defeated = defeated,
                                defender_defeated = defeated,
                                retaliators = {},
                                continuations = {},
                            }
                            Combat.stamp_attack_outcome(ev)
                            Events.fire_ordered("on_attack_resolved", ev, Actions.attack_resolved_opts(unit_id))
                            Actions.drain_attack_resolved(ev, unit_id, function()
                                table.insert(results, { result = result, defeated = defeated })

                                if index < 2 then
                                    resolve_attack(index + 1)
                                else
                                    Events.off(acc_source)
                                    callback({ valid = true, attacks = results })
                                end
                            end)
                        end

                        if State.units[target_id] and Combat.check_defeat(target_id) then
                            Combat.process_defeat(target_id, unit_id, function()
                                _after_defeat(true)
                            end)
                        else
                            _after_defeat(false)
                        end
                    end)
                end, function()
                    -- Removed by the Outburst: on to the next attack (Onslaught's
                    -- shape); the -2 ACC comes off at the end.
                    if index < 2 then
                        resolve_attack(index + 1)
                    else
                        Events.off(acc_source)
                        callback({ valid = true, attacks = results })
                    end
                end),
                {
                    reason = "sweep",
                    attack_type = "melee",
                    attacker_card = unit and unit.card_name or unit_id,
                    target_card = target_unit and target_unit.card_name or target_id,
                    -- Fix round 2 (Phase C Task 6 / Last Wail review), Finding 1:
                    -- same reasoning as onslaught's on_refused above -- a
                    -- sequence, not a single attack -- plus the -2 ACC modifier
                    -- registered before the roll must not leak.
                    -- Fix round 3 (2026-08-04 Phase C final review), Finding 2:
                    -- same empty-results hole as onslaught's -- a refusal on the
                    -- FIRST roll means zero attacks landed, so report valid=false
                    -- to get the AP back instead of silently eating it.
                    on_refused = function()
                        Events.off(acc_source)
                        if #results == 0 then
                            callback({ valid = false, reason = "sweep die roll refused before any attack landed" })
                        else
                            callback({ valid = true, attacks = results })
                        end
                    end,
                }
            )
        end, function()
            -- S76 FM-1: the bearer's own Penance defeated it -- the sequence
            -- stops (the -2 ACC handler removed); the attacks that already
            -- landed stand, nothing is refunded.
            Events.off(acc_source)
            callback(_penance_cancel({ attacks = results }))
        end)
    end

    resolve_attack(1)
end

-- Overwhelm: ranged attack; on hit, exhaust defender if rank <= own rank
_skill_resolvers["overwhelm"] = function(_def, unit_id, _level, targets, callback)
    local target_id = targets[1]
    if not target_id or not State.units[target_id] then
        callback({ valid = false, reason = "no valid target" })
        return
    end

    local validation = Combat.validate_ranged_attack(unit_id, target_id)
    if not validation.valid then
        callback({ valid = false, reason = validation.reason })
        return
    end

    local unit = State.units[unit_id]
    local target_unit = State.units[target_id]
    -- S76 FM (ruling SA-a): a ranged skill attack provokes the engaged
    -- enemies' free hits before the roll; then Penance (PN-1 / PN-4).
    _ranged_free_hits(unit_id, function()
        if not State.units[target_id] then
            callback({ valid = true, cancelled = true, reason = "target no longer exists" })
            return
        end
        Combat.penance_then(unit_id, target_id, "ranged", function()
            -- S146 R1 (owner ruling 2026-11-17): Brutal Outburst after this roll (the attacking unit's seat).
            Combat.roll_die(
                unit.owner,
                Combat.offer_after_roll_then(unit_id, target_id, "Overwhelm attack", function(die_value)
                    local result = Combat.resolve_attack(unit_id, target_id, "ranged", die_value)
                    _apply_skill_attack_damage(unit_id, target_id, result.damage, result, function()
                        -- Thread the post-defeat tail (rank-exhaust + on_attack_resolved)
                        -- through process_defeat so a Death-Throes target opening a
                        -- neighbor's Persist resolves first.
                        local function _after_defeat(defeated)
                            -- On hit (not graze), exhaust if rank <= own rank
                            if not defeated and State.units[target_id] then
                                local rt = result.result_type
                                if rt == "hit" or rt == "crit_hit" then
                                    -- 🔴 S35 F10: Config.RANK_ORDER — the same stale
                                    -- literal and the same `or 0` inversion as Battle Cry
                                    -- above; the reasoning is written out there. A basic
                                    -- attacker used to exhaust a unique defender, and a
                                    -- unique attacker could exhaust nothing.
                                    local rank_order = Config.RANK_ORDER
                                    local user_card = CARD_DB and CARD_DB[unit.card_name]
                                    local target_card = CARD_DB and CARD_DB[State.units[target_id].card_name]
                                    if user_card and target_card then
                                        local user_rank = rank_order[user_card.rank] or 1
                                        local target_rank = rank_order[target_card.rank] or 1
                                        if target_rank <= user_rank then
                                            State.units[target_id].exhausted = true
                                            -- Mark exhaustion with the "Activated" HUD condition only
                                            -- (same as normal activation, actions.lua:161); do NOT
                                            -- physically rotate the standee.
                                            local obj = getObjectFromGUID(State.units[target_id].guid)
                                            if obj then
                                                HudCompat.set_activated(obj, true)
                                            end
                                        end
                                    end
                                end
                            end

                            -- S71 / D-22: the Fang shape -- seeded lists, the ordered
                            -- fire, retaliators then continuations drained, one-shot tail.
                            Actions.note_hit(unit_id, target_id, "ranged", result)
                            local ev = {
                                attacker_id = unit_id,
                                target_id = target_id,
                                attack_type = "ranged",
                                result = result,
                                defeated = defeated,
                                defender_defeated = defeated,
                                retaliators = {},
                                continuations = {},
                            }
                            Combat.stamp_attack_outcome(ev)
                            Events.fire_ordered("on_attack_resolved", ev, Actions.attack_resolved_opts(unit_id))
                            Actions.drain_attack_resolved(ev, unit_id, function()
                                result.valid = true
                                result.defeated = defeated
                                callback(result)
                            end)
                        end

                        if State.units[target_id] and Combat.check_defeat(target_id) then
                            Combat.process_defeat(target_id, unit_id, function()
                                _after_defeat(true)
                            end)
                        else
                            _after_defeat(false)
                        end
                    end)
                end, function(reason)
                    callback({ valid = true, cancelled = true, reason = reason })
                end),
                {
                    reason = "overwhelm",
                    attack_type = "ranged",
                    attacker_card = unit and unit.card_name or unit_id,
                    target_card = target_unit and target_unit.card_name or target_id,
                    -- Fix round 2 (Phase C Task 6 / Last Wail review), Finding 1: same
                    -- shape as wild_strike/smite's on_refused above -- single attack,
                    -- no temporary modifier to clean up here.
                    on_refused = function()
                        callback({ valid = false, reason = "die roll prompt could not be rendered" })
                    end,
                }
            )
        end, function()
            callback(_penance_cancel())
        end)
    end, callback)
end

-- Bombardment: ranged attack; on hit, 3 splash damage to units within 3" of defender
_skill_resolvers["bombardment"] = function(_def, unit_id, _level, targets, callback)
    local target_id = targets[1]
    if not target_id or not State.units[target_id] then
        callback({ valid = false, reason = "no valid target" })
        return
    end

    local validation = Combat.validate_ranged_attack(unit_id, target_id)
    if not validation.valid then
        callback({ valid = false, reason = validation.reason })
        return
    end

    local unit = State.units[unit_id]
    local target_unit = State.units[target_id]
    -- S76 FM (ruling SA-a): a ranged skill attack provokes the engaged
    -- enemies' free hits before the roll; then Penance (PN-1 / PN-4).
    _ranged_free_hits(unit_id, function()
        if not State.units[target_id] then
            callback({ valid = true, cancelled = true, reason = "target no longer exists" })
            return
        end
        Combat.penance_then(unit_id, target_id, "ranged", function()
            -- S146 R1 (owner ruling 2026-11-17): Brutal Outburst after this roll (the attacking unit's seat).
            Combat.roll_die(
                unit.owner,
                Combat.offer_after_roll_then(unit_id, target_id, "Bombardment attack", function(die_value)
                    local result = Combat.resolve_attack(unit_id, target_id, "ranged", die_value)

                    _apply_skill_attack_damage(unit_id, target_id, result.damage, result, function()
                        -- On hit, splash 3 damage to each other unit within 3" of the defender.
                        -- Collect targets rim-to-rim (the tabletop convention; Movement.is_within)
                        -- BEFORE process_defeat removes the defender — so the blast still lands
                        -- around the target on a lethal hit, measured from the live defender's base.
                        local splash_targets = {}
                        local rt = result.result_type
                        if (rt == "hit" or rt == "crit_hit") and State.units[target_id] then
                            for uid in pairs(State.units) do
                                if uid ~= target_id and Movement.is_within(target_id, uid, 3) then
                                    table.insert(splash_targets, uid)
                                end
                            end
                            table.sort(splash_targets)
                        end

                        -- defeated is an upvalue: set true in the threaded process_defeat
                        -- callback below, then read by after_splash after the splash resolves.
                        local defeated = false

                        -- S132: THE SPLASH IS A TRIGGER of the attack's ordered
                        -- on_attack_resolved fire, owned by the attacker's seat, so a
                        -- Pull on the same hit is ordered against it by the owner.
                        -- July 2026 FAQ p33, BOMBARDMENT + PULL: "Q: If a unit with Pull
                        -- performs the Bombardment action and scores a hit, does its
                        -- owner choose in which order both abilities resolve? A: Yes."
                        -- A one-shot handler (registered for this fire only, `seq` 0 so
                        -- an unasked order keeps the splash first, as before S132)
                        -- queues the splash; the targets were measured above, before
                        -- the defender's defeat. Splash is area damage, not an attack
                        -- hit: apply_damage_seq with a non-attack source, so Persist /
                        -- Protection can answer it and it fires no on-hit reaction.
                        local function after_defeat()
                            -- S71 / D-22: the Fang shape for the PRIMARY target only --
                            -- seeded lists, the ordered fire, the drain, one-shot tail.
                            Actions.note_hit(unit_id, target_id, "ranged", result)
                            local ev = {
                                attacker_id = unit_id,
                                target_id = target_id,
                                attack_type = "ranged",
                                result = result,
                                defeated = defeated,
                                defender_defeated = defeated,
                                splash_targets = splash_targets,
                                retaliators = {},
                                continuations = {},
                            }
                            local splash_src = "s132_bombardment_splash_" .. tostring(unit_id)
                            if #splash_targets > 0 then
                                Events.on("on_attack_resolved", function(data)
                                    if data ~= ev or type(data.continuations) ~= "table" then
                                        return
                                    end
                                    table.insert(data.continuations, function(done)
                                        Combat.apply_damage_seq(
                                            splash_targets,
                                            3,
                                            -- S198 F2: `dealt_by`, read only by Relentless
                                            { source = "skill_splash", dealt_by = unit_id },
                                            unit_id,
                                            done
                                        )
                                    end)
                                end, {
                                    source_id = splash_src,
                                    owner = unit and unit.owner or nil,
                                    priority = 3,
                                    description = "Bombardment",
                                    unit_id = unit_id,
                                })
                                for _, h in ipairs(Events._handlers["on_attack_resolved"] or {}) do
                                    if h.source_id == splash_src then
                                        h.seq = 0
                                    end
                                end
                            end
                            Combat.stamp_attack_outcome(ev)
                            Events.fire_ordered("on_attack_resolved", ev, Actions.attack_resolved_opts(unit_id))
                            Events.off(splash_src)
                            Actions.drain_attack_resolved(ev, unit_id, function()
                                result.valid = true
                                result.defeated = defeated
                                result.splash_targets = splash_targets
                                callback(result)
                            end)
                        end

                        -- Primary defeat first (a Death-Throes defender's own AoE can open a
                        -- neighbor's Persist), THEN the ordered fire (splash, Pull, ...) --
                        -- each sequential on the single decision slot, no stomp.
                        if State.units[target_id] and Combat.check_defeat(target_id) then
                            Combat.process_defeat(target_id, unit_id, function()
                                defeated = true
                                after_defeat()
                            end)
                        else
                            after_defeat()
                        end
                    end)
                end, function(reason)
                    callback({ valid = true, cancelled = true, reason = reason })
                end),
                {
                    reason = "bombardment",
                    attack_type = "ranged",
                    attacker_card = unit and unit.card_name or unit_id,
                    target_card = target_unit and target_unit.card_name or target_id,
                    -- Fix round 2 (Phase C Task 6 / Last Wail review), Finding 1: same
                    -- shape as overwhelm's on_refused above -- the splash never runs
                    -- since it depends on a resolved attack result.
                    on_refused = function()
                        callback({ valid = false, reason = "die roll prompt could not be rendered" })
                    end,
                }
            )
        end, function()
            callback(_penance_cancel())
        end)
    end, callback)
end

-- S178 round 3 (group 3): Spirit Master's forwarders as named handlers (Events.on_recipe), the same bodies the
-- resolver below registered as closures. A = { proxy_id, stat, master's value, master's named parts } for the seed;
-- { proxy_id, master_id } for the lazy reads.
--
-- The forwarded context is a COPY with attacker_id = the master: the conditional pow_mod skills (Melee Expert,
-- Ambush, Swarm, ...) test `context.attacker_id == payload.unit_id`, and the original context names the proxy.
-- R-S53-5 addendum: the proxy is the attacking body, not "another ally" -- Swarm's target_engaged_ally skips it
-- (stat_mods.lua).
local function _spirit_master_ctx(context, master_id, proxy_id)
    local c = {}
    for k, v in pairs(context or {}) do
        c[k] = v
    end
    c.attacker_id = master_id
    c.proxy_id = proxy_id
    return c
end
Events.RECIPES.master_seed = function(A, payload)
    if payload.unit_id ~= A[1] or payload.stat_name ~= A[2] then
        return
    end
    payload.value = 0
    payload.named = nil
    StatMods.fold_named(payload, A[3], A[4])
end
Events.RECIPES.master_pow_mod = function(A, payload)
    if payload.unit_id ~= A[1] or payload.stat_name ~= "pow_mod" then
        return
    end
    local v, named = StatMods.effective_named(A[2], "pow_mod", _spirit_master_ctx(payload.context, A[2], A[1]))
    StatMods.fold_named(payload, v, named)
end
Events.RECIPES.master_bonus = function(A, payload)
    if payload.unit_id ~= A[1] or payload.stat_name ~= "bonus_damage" then
        return
    end
    payload.value = payload.value
        + Combat.effective_stat(A[2], "bonus_damage", _spirit_master_ctx(payload.context, A[2], A[1]))
end

-- Spirit Master: another Spirit ally within 6" performs melee attack using master's ACC/POW
_skill_resolvers["spirit_master"] = function(_def, unit_id, _level, targets, callback)
    local proxy_id = targets[1]
    local attack_target = targets[2]
    if not proxy_id or not attack_target then
        callback({ valid = false, reason = "spirit master requires proxy and attack target" })
        return
    end
    if not State.units[proxy_id] or not State.units[attack_target] then
        callback({ valid = false, reason = "invalid units" })
        return
    end

    local unit = State.units[unit_id]
    -- S50 W1: the seat's accumulator hands the pair over in CLICK order, and
    -- nothing tells a player to click the proxy first -- so an enemy-then-ally
    -- pair is the same answer and is swapped, never refused.
    if State.units[proxy_id].owner ~= unit.owner and State.units[attack_target].owner == unit.owner then
        proxy_id, attack_target = attack_target, proxy_id
    end
    -- "ANOTHER Spirit ally" (SKILL_DB): the master is never its own proxy.
    -- Griza is herself a Spirit, so every other check below would pass.
    if proxy_id == unit_id then
        callback({ valid = false, reason = "proxy must be another unit" })
        return
    end

    -- Validate proxy is a Spirit subtype ally within 6"
    local proxy = State.units[proxy_id]
    if proxy.owner ~= unit.owner then
        callback({ valid = false, reason = "proxy must be an ally" })
        return
    end
    local is_spirit = EffectRegistry.card_has_subtype(proxy.card_name, "Spirit")
    -- Also check spirit_type flag (set by Umberland Lantern)
    if proxy.spirit_type then
        is_spirit = true
    end
    if not is_spirit then
        callback({ valid = false, reason = "proxy must be a Spirit" })
        return
    end
    if not Movement.is_within(unit_id, proxy_id, 6) then
        callback({ valid = false, reason = "proxy out of range" })
        return
    end

    -- Validate melee attack from proxy's position. S143: with the master's
    -- abilities, not the Spirit's ("using this unit's ACC, POW, and abilities
    -- instead of its own") -- an own Reach 3 no longer reaches 3".
    local validation = APSkills.spirit_master_pair_check(unit_id, proxy_id, attack_target)
    if not validation.valid then
        callback({ valid = false, reason = validation.reason })
        return
    end

    -- S130 (item A): July 2026 FAQ p31, SPIRIT MASTER -- the Spirit "gain[s]
    -- the abilities granted by the attachments" of the master ("A: Yes") and
    -- not those of its own attachments ("A: No"). S143: SKILL_DB "using this
    -- unit's ACC, POW, and abilities instead of its own" -- the PRINTED skills
    -- swap too (EffectRegistry.lend_spirit_master_abilities has the line). The
    -- loan covers the attack: Penance, the roll, the damage, the defeat and the
    -- on_attack_resolved fire (whose triggers are captured as they fire); it
    -- ends before the drain, so a retaliation against the Spirit (FAQ p31: "The
    -- spirit who performed the attack" is retaliated against) meets the
    -- Spirit's own abilities -- the retaliation is the defender's attack, not
    -- the Spirit Master attack.
    -- Override proxy's ACC and POW with master's stats
    local acc_source = "spirit_master_acc:" .. unit_id
    local pow_hit_source = "spirit_master_pow_hit:" .. unit_id
    local pow_graze_source = "spirit_master_pow_graze:" .. unit_id
    local pow_mod_source = "spirit_master_pow_mod:" .. unit_id
    local bonus_source = "spirit_master_bonus_damage:" .. unit_id
    local function _forwarders_off()
        Events.off(acc_source)
        Events.off(pow_hit_source)
        Events.off(pow_graze_source)
        Events.off(pow_mod_source)
        Events.off(bonus_source)
    end
    -- S143 fix round (MINOR 5): the forwarders ride the loan's restore, so the
    -- activation-end net (EffectRegistry._register_spirit_master_net) takes
    -- both off if the window is ever stranded.
    local end_loan = EffectRegistry.lend_spirit_master_abilities(unit_id, proxy_id, _forwarders_off)

    -- S143 fix round (MINOR 3): the master's figure keeps its NAMED parts
    -- (StatMods.effective_named) and is SEEDED into the Spirit's payload at
    -- priority 1 (StatMods.fold_named onto an emptied payload: the replace), so
    -- the effects others put on the Spirit at priority 3 fold with it by name --
    -- game_rules.md section 5: "If altered by 2+ abilities with the same name,
    -- only the highest modifier applies". One Inspire reaching both the master
    -- and the Spirit counts once; so does one enemy Aura of Fear.
    local master_acc, master_acc_named = StatMods.effective_named(unit_id, "acc")
    local master_pow_hit, master_pow_hit_named = StatMods.effective_named(unit_id, "pow_hit")
    local master_pow_graze, master_pow_graze_named = StatMods.effective_named(unit_id, "pow_graze")
    -- (S178 round 3: named handlers, Events.RECIPES.master_seed / master_pow_mod / master_bonus above the
    -- resolver, so the agent bridge's mirror registers them again)
    Events.on_recipe(
        "on_compute_stat",
        "master_seed",
        { proxy_id, "acc", master_acc, master_acc_named },
        { source_id = acc_source, priority = 1 }
    )
    Events.on_recipe(
        "on_compute_stat",
        "master_seed",
        { proxy_id, "pow_hit", master_pow_hit, master_pow_hit_named },
        { source_id = pow_hit_source, priority = 1 }
    )
    Events.on_recipe(
        "on_compute_stat",
        "master_seed",
        { proxy_id, "pow_graze", master_pow_graze, master_pow_graze_named },
        { source_id = pow_graze_source, priority = 1 }
    )

    -- Ruling R-S53-5: the proxy attack is the MASTER's attack ("this unit's
    -- ACC, POW, and abilities"), so the proxy's `pow_mod` and `bonus_damage`
    -- reads forward to the master -- LAZILY, inside the read, never by value
    -- here. That keeps a preview a preview and spends a master one-shot
    -- (Rites of Might) exactly once, on the read the result actually uses.
    -- Pre-S53 the carry was itself defective: the eager
    -- `effective_stat(unit_id, "pow_hit")` above spent the Rites latch BEFORE
    -- the roll, on pow_hit only (a graze or natural 1 lost it), and even when
    -- the die prompt was then refused. Rites now rides `bonus_damage`, which
    -- those eager reads do not touch.
    --
    -- The forwarded context is a COPY with attacker_id = the master: the
    -- conditional pow_mod skills (Melee Expert, Ambush, Swarm, ...) test
    -- `context.attacker_id == payload.unit_id`, and the original context names
    -- the proxy, so passing it through verbatim would silently drop them.
    -- `preview`, `attack_type`, `defender_id` and `result_type` ride along.
    -- (the copy is _spirit_master_ctx, beside the named handlers above the resolver)

    -- S143: FOLD, at priority 4. Pre-S143 this REPLACED the proxy's pow_mod so
    -- the proxy's own Power could not apply -- which also erased what OTHERS
    -- put on the Spirit. The loan now suspends the Spirit's own abilities (its
    -- printed and item Power, Swarm, Melee Expert, ...), so what is left on the
    -- Spirit's pow_mod is others' effects, which apply (owner ruling
    -- 2026-11-16: enemy auras and spells on the Spirit still apply to the
    -- attack -- they are not the Spirit's own abilities). The same holds for
    -- acc / pow_hit / pow_graze above: replaced at priority 1, so others'
    -- priority-3 modifiers on the Spirit (Brutal Outburst's +3 ACC, an enemy
    -- Aura of Fear) stack on the master's value, and the Spirit's own no
    -- longer do (suspended). S143 fix round (MAJOR 2): folded BY NAME
    -- (StatMods.fold_named), never a plain add -- game_rules.md section 5: "If
    -- altered by 2+ abilities with the same name, only the highest modifier
    -- applies". One Aura of Swarm reaching both units, or the master's own Swarm
    -- beside an aura's Swarm on the Spirit, adds +1 once.
    Events.on_recipe(
        "on_compute_stat",
        "master_pow_mod",
        { proxy_id, unit_id },
        { source_id = pow_mod_source, priority = 4 }
    )

    -- ADD: the proxy has no bonus of its own today, but a future one must not
    -- be erased.
    Events.on_recipe(
        "on_compute_stat",
        "master_bonus",
        { proxy_id, unit_id },
        { source_id = bonus_source, priority = 3 }
    )

    -- S76: Penance, immediately before the d20 (PN-1 / PN-4), offered to the
    -- PROXY, the body that performs the attack (fixer reading FM-2). S143: the
    -- Penance is the MASTER's, lent ("using this unit's ... abilities instead
    -- of its own"); the Spirit's own is suspended. The Spirit suffers the
    -- damage it pays.
    --
    -- S143 fix round (MINOR 5): the window is protected -- an error thrown
    -- anywhere in the synchronous chain below closes the loan and the
    -- forwarders before it is re-raised (a stranded asynchronous prompt is the
    -- activation-end net's).
    local window_ok, window_err = pcall(Combat.penance_then, proxy_id, attack_target, "melee", function()
        -- S146 R1 (owner ruling 2026-11-17): Brutal Outburst after this roll,
        -- offered to the SPIRIT's seat (the attacking body; the master's seat
        -- too). The loan stays open through the offer; removed by it, the loan
        -- and the forwarders close and the AP stay spent.
        Combat.roll_die(
            unit.owner,
            Combat.offer_after_roll_then(proxy_id, attack_target, "Spirit Master attack", function(die_value)
                local result = Combat.resolve_attack(proxy_id, attack_target, "melee", die_value)
                -- The proxy makes the attack, so credit it as the attacker.
                _apply_skill_attack_damage(proxy_id, attack_target, result.damage, result, function()
                    -- Cleanup stat overrides
                    Events.off(acc_source)
                    Events.off(pow_hit_source)
                    Events.off(pow_graze_source)
                    Events.off(pow_mod_source)
                    Events.off(bonus_source)

                    local function _after_defeat(defeated)
                        -- S71 / D-22: the Fang shape with the PROXY as the attacker --
                        -- the retaliation swings at the body that made the attack.
                        Actions.note_hit(proxy_id, attack_target, "melee", result)
                        local ev = {
                            attacker_id = proxy_id,
                            target_id = attack_target,
                            attack_type = "melee",
                            result = result,
                            defeated = defeated,
                            defender_defeated = defeated,
                            retaliators = {},
                            continuations = {},
                        }
                        Combat.stamp_attack_outcome(ev)
                        Events.fire_ordered("on_attack_resolved", ev, Actions.attack_resolved_opts(proxy_id))
                        end_loan()
                        Actions.drain_attack_resolved(ev, proxy_id, function()
                            result.valid = true
                            result.defeated = defeated
                            callback(result)
                        end)
                    end

                    if State.units[attack_target] and Combat.check_defeat(attack_target) then
                        Combat.process_defeat(attack_target, proxy_id, function()
                            _after_defeat(true)
                        end)
                    else
                        _after_defeat(false)
                    end
                end)
            end, function(reason)
                end_loan()
                callback({ valid = true, cancelled = true, reason = reason })
            end),
            {
                reason = "spirit_master",
                attack_type = "melee",
                attacker_card = State.units[proxy_id] and State.units[proxy_id].card_name or proxy_id,
                target_card = State.units[attack_target] and State.units[attack_target].card_name or attack_target,
                -- Fix round 2 (Phase C Task 6 / Last Wail review), Finding 1: same
                -- shape as wild_strike/smite's on_refused above, but five
                -- temporary stat overrides (ACC, both POW bands, and since S53
                -- R-S53-5 the pow_mod / bonus_damage forwarders) to clean up
                -- instead of one.
                on_refused = function()
                    Events.off(acc_source)
                    Events.off(pow_hit_source)
                    Events.off(pow_graze_source)
                    Events.off(pow_mod_source)
                    Events.off(bonus_source)
                    end_loan()
                    callback({ valid = false, reason = "die roll prompt could not be rendered" })
                end,
            }
        )
    end, function()
        -- S76 FM-1: the proxy's own Penance defeated it -- no attack; the five
        -- forwarders must not leak, nothing is refunded.
        Events.off(acc_source)
        Events.off(pow_hit_source)
        Events.off(pow_graze_source)
        Events.off(pow_mod_source)
        Events.off(bonus_source)
        end_loan()
        callback(_penance_cancel())
    end)
    if not window_ok then
        end_loan()
        error(window_err, 0)
    end
end

-- Phase 2E-3: Reforge — equip attachment from discard onto ally
_skill_resolvers["reforge"] = function(_def, unit_id, _level, targets, callback)
    local item_name = targets[1]
    local target_id = targets[2]
    if not item_name or not target_id then
        callback({ valid = false, reason = "reforge requires item name and target unit" })
        return
    end

    local unit = State.units[unit_id]
    local target = State.units[target_id]
    if not unit or not target then
        callback({ valid = false, reason = "invalid units" })
        return
    end
    -- S50 W13: "equip it to an ally you own" (SKILL_DB). The picker only
    -- offers own units (Phases._get_reforge_targets), but nothing here
    -- checked, so a composed answer equipped an item onto an enemy.
    if target.owner ~= unit.owner then
        callback({ valid = false, reason = "target must be an ally you own" })
        return
    end

    -- Validate item in discard
    local found = false
    for i, c in ipairs(State.players[unit.owner].discard) do
        if c == item_name then
            found = i
            break
        end
    end
    if not found then
        callback({ valid = false, reason = "item not in discard" })
        return
    end

    -- Validate card is an attachment
    local card = CARD_DB and CARD_DB[item_name]
    if not card or card.card_type ~= "attachment" then
        callback({ valid = false, reason = "card is not an attachment" })
        return
    end

    -- S56 / CA-38 (G24): a DEAD item -- every printed skill without engine code
    -- -- is refused before the discard is touched, so `use_skill`'s refund
    -- wrapper hands the AP back. The picker (`Phases._valid_discard_attachments`)
    -- never paints one; this arm is for the scripted door, which walks no
    -- picker. Same words as `Spells.can_play_spell`'s unimplemented arm.
    if EffectRegistry.attachment_implementation and EffectRegistry.attachment_implementation(item_name).dead then
        callback({ valid = false, reason = "not implemented in the engine yet" })
        return
    end

    -- Validate rank: item rank <= unit rank. Source-of-truth ordering
    -- lives in Config.RANK_ORDER so this can't drift from the UI filter
    -- in phases.lua. Missing ranks (unrecognised values, or a card
    -- entry that omits `rank`) skip the check rather than defaulting to
    -- 0 — the previous fallback rejected legendary-rank seekers
    -- (live: Auric Evenhand) because "legendary" was absent from the
    -- table and resolved to 0.
    --
    -- S164 (delegated ruling 31, the FAQ above it): the rank is the CASTER's. Reforge: "Choose an item of this
    -- unit's rank or lower from your discard pile"; July 2026 FAQ, REFORGE: "Does this ability consider the rank of
    -- the unit using this ability or the one equipping the item to determine which item can be played from the
    -- discard? A: The unit using this ability." (It compared the equip target's rank before.)
    local caster = State.units[unit_id]
    local caster_card = caster and CARD_DB and CARD_DB[caster.card_name]
    if card.rank and caster_card and caster_card.rank then
        local item_rank = Config.RANK_ORDER[card.rank]
        local unit_rank = Config.RANK_ORDER[caster_card.rank]
        if item_rank and unit_rank and item_rank > unit_rank then
            callback({ valid = false, reason = "item rank exceeds the rank of the unit using Reforge" })
            return
        end
    end

    -- Validate target within 6"
    if not Movement.is_within(unit_id, target_id, 6) then
        callback({ valid = false, reason = "target out of range" })
        return
    end

    -- Remove from discard
    table.remove(State.players[unit.owner].discard, found)

    -- Equip
    --
    -- S43 / CA-50: `play`. Reforge takes an item out of the discard and puts it
    -- onto a unit -- one of the four genuine plays in the tree, so a Hammerhaft's
    -- Heritage seat is prompted for its "may draw a card" here.
    --
    -- S56 / CA-38 (verifier C1): THE RETURN IS READ. Until S56 it was dropped,
    -- so a refused equip (Clumsy, a full item slot -- and now the registry's
    -- dead-card backstop) had already taken the card off the discard, docked it
    -- nowhere and reported `valid = true`: the one play door where a refusal
    -- DESTROYED the card. The picker keeps a seat off those bearers; the
    -- scripted door does not walk the picker. Put it back where it was and
    -- refuse with the registry's reason, so `use_skill` refunds the AP.
    local ok, reason = EffectRegistry.equip_attachment(target_id, item_name, nil, { reason = "play" })
    if not ok then
        table.insert(State.players[unit.owner].discard, found, item_name)
        callback({ valid = false, reason = reason or "equip refused" })
        return
    end

    callback({ valid = true })
end

-- =========================================================
-- Summon helpers (S24 Stage 7) — shared by Necromancy / Call Spellbound
-- =========================================================

---Geometry constants for summon placement. Grouped into one table rather than
---four file-scope locals because every module in `lua/` is concatenated into a
---single TTS chunk and they all share one local budget.
---
---BASE_RADIUS_INCHES is the radius assumed for the summoned unit itself. A
---summon picks its spot BEFORE Bridge.claim_standee_for_card binds a model, so
---there is nothing to measure — 0.75 is exactly what Bridge's own
---`_placed_standee_radius(nil)` assumes, i.e. what Bridge.clamp_to_no_overlap
---will use when we hand it a nil standee, so our arithmetic and its verdict
---agree by construction.
---
---The doc comment this replaces justified a flat `+1` offset with "standee base
---radius is 0.5\"". No such constant exists anywhere in the engine:
---Bridge.FALLBACK_BASE_RADIUS_INCHES is 0.75 and Config.SCALE_FACTOR is 1.0, so
---`+1` centre-to-centre was half an inch of ONE BASE INSIDE THE OTHER. That was
---invisible while summons were logical-only; S24 Stage 7 gave them a real
---Custom_Model, and two colliders sharing space get shoved apart by TTS physics
---to somewhere `unit.position` knows nothing about.
---
---MAX_RIM_INCHES: "deploy it nearby" is within 1" RIM-TO-RIM (G6,
---game_rules.md:217/229). Call Spellbound's "within 6 inches" is wider, so any
---spot legal under this constant is legal for both callers.
---
---RIM_GAPS are tried nearest-first. 0.25" is the preferred gap: clear of the
---caster's base but visually adjacent. Exactly 0 (rims touching) is legal by the
---rules and rejected by nothing, but two touching colliders still jostle, so we
---never aim for it.
---
---BEARINGS are unit vectors rather than math.cos/sin calls so the candidate list
---is bit-identical on every host. +x is first, which keeps the pre-fix spot
---(summon appears to the caster's right) whenever it is actually free.
local SUMMON = {
    BASE_RADIUS_INCHES = 0.75,
    MAX_RIM_INCHES = 1,
    RIM_GAPS = { 0.25, 0.6, 1.0 },
    BEARINGS = {
        { 1, 0 },
        { 0.7071, 0.7071 },
        { 0, 1 },
        { -0.7071, 0.7071 },
        { -1, 0 },
        { -0.7071, -0.7071 },
        { 0, -1 },
        { 0.7071, -0.7071 },
    },
}

---Inches → TTS units and back, without hard-depending on Movement's converters.
---Both are a multiplication by Config.SCALE_FACTOR (1.0 today), and guarding them
---keeps placement working under a partially stubbed Movement — several phases
---specs cut the module down to the two functions they exercise, and
---Bridge.clamp_to_no_overlap bails out on `not Movement` for the same reason.
---@param inches number
---@return number
local function _summon_to_tts(inches)
    if Movement and Movement.to_tts then
        return Movement.to_tts(inches)
    end
    return inches * ((Config and Config.SCALE_FACTOR) or 1)
end

---@param tts number
---@return number
local function _summon_to_inches(tts)
    if Movement and Movement.to_inches then
        return Movement.to_inches(tts)
    end
    return tts / ((Config and Config.SCALE_FACTOR) or 1)
end

---Pull a position inside Config.BATTLEFIELD_BOUNDS by the FULL base, not just
---the centre (the old centre clamp, removed S62, still left half a standee
---hanging over the table edge); Bridge.clamp_to_deployment_zone's own
---clamp_axis insets by the radius for exactly this reason, and
---Movement.nearest_in_bounds (S62) is the same arithmetic in inches. A caster
---at x >= 14 used to put its summon past Config.BATTLEFIELD_BOUNDS.max_x = 15.
---@param x number TTS units
---@param z number TTS units
---@param radius_inches number
---@return number x
---@return number z
local function _clamp_base_into_bounds(x, z, radius_inches)
    local b = Config and Config.BATTLEFIELD_BOUNDS
    if not b then
        return x, z
    end
    local r = _summon_to_tts(radius_inches)
    local function axis(v, lo, hi)
        lo, hi = lo + r, hi - r
        if lo > hi then
            return (lo + hi) / 2
        end
        return math.max(lo, math.min(hi, v))
    end
    return axis(x, b.min_x, b.max_x), axis(z, b.min_z, b.max_z)
end

---Run one candidate spot through the same overlap clamp every other placement
---path in the engine uses (phases.lua move/shift/charge, ui.lua deploy-confirm)
---and return it only if it comes out CLEAN.
---
---Bridge.clamp_to_no_overlap returns nil for "unclampable" — dead-centre on
---another base, or deeper than OVERLAP_CLAMP_TOLERANCE_INCHES. That verdict is a
---rejection, not a position; the old summon path never asked for it at all, so a
---summon next to an occupied square produced two models on identical
---coordinates. When the clamp DOES nudge, the nudge can push the base back over
---the table edge, so the bounds clamp runs after it and the result is re-checked:
---a spot is accepted only when a second pass finds nothing left to nudge.
---@param pos table {x, y, z} array form
---@return table|nil settled Clean position, or nil to reject this candidate
local function _settle_summon_spot(pos, radius)
    radius = radius or SUMMON.BASE_RADIUS_INCHES
    if not (Bridge and Bridge.clamp_to_no_overlap) then
        return pos
    end
    -- A THROWN clamp and a REFUSING clamp are not the same answer. A throw means
    -- the collision layer is unavailable (headless spec, stubbed Movement, faulted
    -- TTS) — falling back to the raw candidate is exactly the pre-fix behaviour,
    -- i.e. no regression. `nil` is the clamp's deliberate "unclampable, reject"
    -- verdict and must be honoured.
    local ok, clamped = pcall(Bridge.clamp_to_no_overlap, pos, nil, radius)
    if not ok then
        return pos
    end
    if type(clamped) ~= "table" then
        return nil
    end
    local px, pz = _clamp_base_into_bounds(clamped[1] or pos[1], clamped[3] or pos[3], radius)
    local settled = { px, clamped[2] or pos[2], pz }
    -- S113: never into an obstacle (Movement.base_obstacle_reason).
    if Movement.base_obstacle_reason and Movement.base_obstacle_reason(settled, radius) then
        return nil
    end
    local ok2, recheck, was_clamped = pcall(Bridge.clamp_to_no_overlap, settled, nil, radius)
    if not ok2 then
        return settled
    end
    if type(recheck) ~= "table" or was_clamped then
        return nil
    end
    return settled
end

---Pick a legal spot for a summoned unit: near the caster, fully inside the
---battlefield, and overlapping nothing.
---
---Searches rings of increasing rim gap, +x first, and returns the first spot
---that survives _settle_summon_spot AND is still within 1" rim-to-rim of the
---caster (the bounds clamp can push a candidate out of "nearby", which would
---otherwise deploy the unit further away than the card allows).
---
---Uses Movement.xyz so it works for BOTH position shapes — `unit.position[1] + 1`
---crashes once a forced move has left the keyed {x=,y=,z=} form behind.
---
---Returns nil when the caster is boxed in. Callers MUST treat that as a
---rejection and bail out BEFORE the card leaves its pile — that is the whole
---reason this runs first in both resolvers. Placing the unit anyway is what the
---old code did, and with a real model bound it means a physical collider on top
---of another one.
---@param unit table Caster's State.units entry
---@param requested table|nil Explicit spot (Call Spellbound's targets[3]); tried
---  first, with no "nearby" constraint — the card allows 6", and an explicit
---  request is the player's choice. Falls through to the ring search if illegal.
---@param card_name string|nil S113: the summoned card -- its REAL base radius
---  (Bridge.modelless_place_radius, the deploy door's one read) is what the spot is
---  judged at; nil or unreadable keeps SUMMON.BASE_RADIUS_INCHES
---@return table|nil position {x, y, z} array form, or nil when nothing is legal
local function _summon_position(unit, requested, card_name)
    local ux, uy, uz = Movement.xyz(unit.position)
    if not ux then
        return nil
    end
    local r = SUMMON.BASE_RADIUS_INCHES
    if card_name and Bridge and Bridge.modelless_place_radius then
        local ok_r, rr = pcall(Bridge.modelless_place_radius, { card_name = card_name })
        if ok_r and type(rr) == "number" and rr > 0 then
            r = rr
        end
    end

    if requested then
        local rx, ry, rz = Movement.xyz(requested)
        if rx then
            local px, pz = _clamp_base_into_bounds(rx, rz, r)
            local settled = _settle_summon_spot({ px, ry or uy, pz }, r)
            if settled then
                return settled
            end
        end
    end

    -- The caster's radius IS measurable (it has a bound model), so read it
    -- rather than assuming: a big-base seeker needs a wider ring to clear.
    local caster_r = Movement.base_radius_of(unit, SUMMON.BASE_RADIUS_INCHES)
    local touching = caster_r + r

    for _, gap in ipairs(SUMMON.RIM_GAPS) do
        local dist = _summon_to_tts(touching + gap)
        for _, dir in ipairs(SUMMON.BEARINGS) do
            local px, pz = _clamp_base_into_bounds(ux + dir[1] * dist, uz + dir[2] * dist, r)
            local settled = _settle_summon_spot({ px, uy, pz }, r)
            if settled then
                local dx, dz = settled[1] - ux, settled[3] - uz
                local rim = _summon_to_inches(math.sqrt(dx * dx + dz * dz)) - touching
                -- S121: and in LoE -- "deploy it nearby" (Necromancy), and
                -- July 2026 RB p27 "Nearby: Within 1" and in LoE." / RB p11
                -- "Whenever a spell, action, ability, or effect requires a
                -- measurement, it also requires LoE."
                local in_loe = true
                if Movement.has_loe_to_base and unit.position then
                    in_loe = Movement.has_loe_to_base(unit.position, settled, r).clear == true
                end
                if rim <= SUMMON.MAX_RIM_INCHES + 0.001 and in_loe then
                    return settled
                end
            end
        end
    end
    return nil
end

---S93 (M6 fix 2): would the summon placement search find a spot next to this
---caster right now? The SAME `_summon_position` the Necromancy resolver runs
---(with no requested spot), exposed as a read so the bot can withhold a
---Necromancy it would otherwise see refused with "no legal space to deploy the
---raised unit nearby" (AP auto-refunded, one wasted menu answer). Pure: the
---search only reads positions and Bridge.clamp_to_no_overlap's verdicts.
---False for a missing unit and for a search that throws -- the resolver does
---not pcall it, so a throw there is a refusal too.
---@param unit_id string
---@return boolean
function APSkills.summon_space_ok(unit_id)
    local unit = State.units and State.units[unit_id]
    if not unit then
        return false
    end
    local ok, pos = pcall(_summon_position, unit)
    return ok and pos ~= nil
end

---Build the State.units entry for a summoned unit. Split out from the two
---resolvers because both used to hand-roll it and both carried the SAME two
---bugs: `card.stats.hp` (real CARD_DB nests `stats.health`, so every summon
---silently got the 5-HP fallback and a statline of nils) and
---`skills = card.skills` (an ALIAS of the shared CARD_DB table — mutating
---unit.skills, e.g. Fevered Surge, would corrupt the card database for every
---other copy). Stats now come from the one canonical mapper,
---Bridge._map_card_stats, exactly as Bridge.place_unit and
---Spells._deploy_unit do; a nil `spd` is preserved deliberately (the
---"cannot move" sentinel — Arcane Sentinel is in Call Spellbound's legal pool).
---
---Pure table construction: it reads CARD_DB and touches nothing else, so it
---can be called BEFORE the card is removed from its source pile. That
---ordering is what closes the rollback hole — see the resolvers.
---@param card table CARD_DB entry
---@param card_name string
---@param owner string
---@param position table {x,y,z}
---@param uid string Unit id to build for (guid is a placeholder until claimed)
---@return table entry
local function _build_summoned_unit(card, card_name, owner, position, uid)
    local stats = Bridge._map_card_stats(card)
    local max_health = stats.hp
    local skills = {}
    if card.skills then
        for _, skill in ipairs(card.skills) do
            if type(skill) == "table" then
                table.insert(skills, { name = skill.name, level = skill.level or 1 })
            elseif type(skill) == "string" then
                table.insert(skills, { name = skill, level = 1 })
            end
        end
    end
    return {
        -- Placeholder until Bridge.claim_standee_for_card binds a real model.
        -- A failed claim leaves this synthetic guid in place, which is exactly
        -- the pre-S24 behaviour for every summon path — a no-regression
        -- fallback, not a broken summon.
        guid = "guid_" .. uid,
        card_name = card_name,
        owner = owner,
        position = position,
        -- S121: REFRESHED. July 2026 rulebook p10: "Units enter play
        -- refreshed." Neither summon text says otherwise -- Necromancy: "Play
        -- and deploy it nearby without spending echo."; Call Spellbound: "You
        -- may play it and deploy it within 6 inches." S212: Drained excepted.
        exhausted = Bridge.deploys_exhausted(card_name),
        health = max_health,
        max_health = max_health,
        conditions = {},
        attachments = {},
        deployed_this_round = true,
        stats = stats,
        skills = skills,
    }
end

---Push a freshly claimed standee's activation tint into line with the engine.
---
---A summon enters play REFRESHED since S121 (`_build_summoned_unit`; July 2026
---rulebook p10 "Units enter play refreshed"), so this now CLEARS a second-hand
---model's mark. Before S121 it entered exhausted, and EVERY other exhaust
---path pairs that flag with HudCompat.set_activated —
---Actions.begin_activation does it at actions.lua:161, Combat.process_defeat
---clears it at combat.lua:1023. The claim path did not, so the raised model
---rendered READY while the engine held exhausted = true: the player clicks it to
---activate and is refused, with nothing on the table explaining why. It
---self-corrected only at the end-of-round refresh (phases.lua:5262).
---
---HudCompat.set_activated is idempotent in both directions by construction (see
---its own doc block — a bare ModifyCondition amount of 1 on a model already at 1
---overflows to 2 and the model then renders UN-activated, which is precisely the
---failure this fixes). That matters here because a claimed standee is a
---second-hand model: it may be a defeated unit's, already cleared by
---process_defeat, or one that was never activated at all.
---
---Guarded terminal: pcall'd, because it runs inside Bridge.claim_standee_for_card's
---callback, which can itself be reached from a decision callback under a
---continuations drain (G1). A HUD fault must not unbind the GUID we just wrote.
---@param guid string GUID of the claimed standee
---@param exhausted boolean|nil The unit's engine-side exhausted flag
local function _sync_claimed_standee_hud(guid, exhausted)
    if not (HudCompat and HudCompat.set_activated and getObjectFromGUID) then
        return
    end
    pcall(function()
        local obj = getObjectFromGUID(guid)
        if obj then
            HudCompat.set_activated(obj, exhausted and true or false)
        end
    end)
end

---Bind a real standee to a freshly summoned unit. The model already exists:
---Bridge.return_standee_to_origin parks a defeated unit's standee back at its
---tray slot rather than destroying it ("units can come back from the discard
---pile"), so raising a unit is a CLAIM, not a spawn. Since S25 the claim also
---falls back to the miniature pool when nothing idle is on the table, which is
---what makes it work in a Deck-Importer game where setup never placed a model.
---
---Mirrors the deploy path's binding — `Bridge.place_unit`, which writes the
---standee GUID onto the unit, writes `card_guid` beside it, and then converges
---the HP bar with HudCompat.set_health. All three halves are reproduced here
---(the card half by _bind_summoned_card at the call sites). Cited by FUNCTION
---NAME on purpose: this block used to name bridge.lua:3061-3092, and
---bridge.lua has since grown ~1000 lines above that point, so the numbers now
---land on the deployment-zone/keep-out-arc code instead.
---
---**Fire-and-forget, never CPS.** The claim's callback may fire on a LATER
---frame — Bridge.claim_standee_for_card's pool fallback waits on takeObject —
---so the callback re-checks that the unit still exists before writing to it,
---and hands the model back when it does not.
---
---Guarded terminal (G1/G3): the Bridge call is pcall-wrapped and failure is a
---supported outcome — the unit keeps its synthetic guid and stays
---logical-only, which is what every summon did before this change. Never
---raises, so the resolver's own `callback` is always reached.
---
---NOTE (gap, deliberate): Bridge.place_unit ALSO renames the physical unit
---card to the standee's full name so duplicates stay distinguishable. That is
---now reachable — _bind_summoned_card gives the unit a card object — but the
---two callbacks are independent and either can be the late one, so pairing
---them needs a join. Left for a follow-up; Spells._claim_summoned_standee
---carries the same gap.
---@param uid string
---@param card_name string
---@param owner string
---@param position table {x,y,z}
local function _claim_summoned_standee(uid, card_name, owner, position)
    if not (Bridge and Bridge.claim_standee_for_card) then
        return
    end
    local ok, err = pcall(function()
        Bridge.claim_standee_for_card(card_name, owner, position, function(success, guid, detail)
            if success and type(guid) == "string" and guid ~= "" then
                local unit = State.units[uid]
                if not unit then
                    -- The unit went away inside the takeObject window (a
                    -- reaction defeated it; Necromancy provokes retaliation).
                    -- Bailing out silently leaves a REAL mini — pulled from the
                    -- 132-mini pool — standing on the battlefield forever,
                    -- bound to nothing, and scored as "on the battlefield" by
                    -- the claim ranking so every later claim deprioritises it.
                    -- The origin GMNote is written by the time the callback
                    -- fires, so the park lands it back in its tray slot.
                    -- release_claimed_standee is preferred over
                    -- return_standee_to_origin here: it restores the exact spot
                    -- the model stood on BEFORE the claim teleported it, and it
                    -- never falls through to destroyObject. A release is not a
                    -- defeat, and the mod ships a finite number of each model.
                    -- It falls back to the tray slot when no record exists.
                    if Bridge.release_claimed_standee then
                        pcall(function()
                            Bridge.release_claimed_standee(guid)
                        end)
                    elseif Bridge.return_standee_to_origin then
                        pcall(function()
                            Bridge.return_standee_to_origin(guid)
                        end)
                    end
                    return
                end
                unit.guid = guid
                -- S193 (6.4): the bound standee's tooltip names the unit's stats.
                if Bridge.label_standee and getObjectFromGUID then
                    pcall(function()
                        Bridge.label_standee(getObjectFromGUID(guid), unit.card_name, unit.owner)
                    end)
                end
                -- Only now can the HUD be addressed: before this write the
                -- unit's guid was the synthetic "guid_<uid>" placeholder,
                -- which resolves to no object.
                --
                -- Converge the BAR first. Bridge._place_claimed_standee badges
                -- it to CARD_DB's printed health, which is correct only at the
                -- instant of the claim — and on the miniature-pool path that
                -- instant is a frame later. Anything that adjusted max_health
                -- in between (an attachment equipped onto the fresh unit)
                -- pushed its delta at the synthetic guid and had it silently
                -- dropped, leaving the model permanently reading the printed
                -- statline while the engine holds the real one. Nothing later
                -- repairs it: HudCompat.resync_health has no production caller.
                -- set_health is idempotent, so the synchronous path pays
                -- nothing. Guarded terminal (G1), same as the HUD sync below.
                pcall(function()
                    if HudCompat and HudCompat.set_health and getObjectFromGUID then
                        local model = getObjectFromGUID(guid)
                        if model then
                            HudCompat.set_health(model, unit.health, unit.max_health)
                        end
                    end
                end)
                _sync_claimed_standee_hud(guid, unit.exhausted)
                return
            end
            if printToAll then
                printToAll(
                    "[Engine] " .. card_name .. " summoned without a model: " .. tostring(detail),
                    { 1, 0.7, 0.4 }
                )
            end
        end)
    end)
    if not ok and printToAll then
        printToAll("[Engine] standee claim failed for " .. card_name .. ": " .. tostring(err), { 1, 0.5, 0.5 })
    end
end

---Bind a freshly summoned unit to its PHYSICAL CARD.
---
---Delegates to Spells._bind_summoned_card rather than re-implementing it: the
---summon idiom already existed in three places and only this one was missing
---the card half entirely (`grep -c card_guid lua/effects/skills.lua` returned
---0), so a fourth private copy is the last thing it needs. The wrapper exists
---only to carry the module guard — every other cross-module call in this file
---(Spells.DEFINITIONS, Phases._remove_from_deck) is written the same way.
---
---Without the bind `unit.card_guid` stays nil and every consumer of it
---silently no-ops:
---  * Bridge.attach_relic_to_unit returns early on `not unit.card_guid` after
---    printing "No card bound for unit ...; relic stays at its current
---    position", so a raised unit that claims a relic in the end phase leaves
---    the relic card sitting in the display slot;
---  * Combat's move_card_to_discard / move_card_to_banish take a card_guid and
---    return immediately on nil, so a raised unit banished by Reaper's Edge is
---    banished logically while its card stays on the discard pile — and can be
---    raised again off a card that is a unit on the table.
---
---`source` is a HARD restriction, not a preference (see
---Bridge.take_card_to_deployed_area): the caller knows which pile the LOGICAL
---copy came out of, and a fallback across piles would steal a duplicate the
---player is holding in hand.
---@param uid string
---@param owner string
---@param card_name string
---@param source string "hand" | "discard" | "deck"
local function _bind_summoned_card(uid, owner, card_name, source)
    if not (Spells and Spells._bind_summoned_card) then
        return
    end
    Spells._bind_summoned_card(uid, owner, card_name, source)
end

---Physically shuffle a player's deck AFTER a named card has been pulled out of
---it, and drop any copy the shuffle's physical→logical resync put back.
---
---Bridge.shuffle_deck rebuilds the logical deck FROM the physical one, so it
---must run after the take, never before — shuffling first would re-add the
---card the resolver has just turned into a unit. When the take FAILED the card
---is still in the deck box and the resync re-adds it anyway, which would leave
---the engine holding a card that is simultaneously a unit on the battlefield;
---the occurrence delta is exactly "the take did not happen", so it both drops
---the phantom and is the honest trigger for the warning. The residual (a
---physical card the logical deck does not list) is reported rather than
---repaired: on_unit_deployed has already fired and nothing here can un-summon
---a unit.
---
---Never throws — reachable from a skill resolver running inside a decision
---callback under a continuations drain (G1).
---@param player_key string
---@param card_name string the card that should have just left the deck
local function _shuffle_deck_after_take(player_key, card_name)
    -- S36 (CA-44): the body moved to Phases.shuffle_deck_after_take so the
    -- spell resolvers needing the same reconcile can reach it. `duplicate` in
    -- spells.lua was running a bare logical shuffle purely because the correct
    -- helper was a local in this file and therefore out of scope. Kept as a
    -- thin delegate so every call site here reads unchanged.
    if Phases and Phases.shuffle_deck_after_take then
        Phases.shuffle_deck_after_take(player_key, card_name)
    elseif Phases and Phases._shuffle_deck then
        Phases._shuffle_deck(player_key)
    end
end

-- Phase 2E-3: Necromancy — deploy basic Fallen unit from discard
-- S24 Stage 7: reachable from the seat at last (target_filter = "necromancy"
-- → Phases._prompt_skill_necromancy → the discard-pick panel).
_skill_resolvers["necromancy"] = function(_def, unit_id, _level, targets, callback)
    local card_name = targets[1]
    if not card_name then
        callback({ valid = false, reason = "necromancy requires a card name" })
        return
    end
    local offered = false
    -- S141 fix round (MAJOR 1): how many copies of the TARGET's name the
    -- discard held when the offer was made. FAQ p36: "banishing the target and
    -- having Necromancy bring nothing to the battlefield" -- with two copies,
    -- a name lookup after the banish found the other one and raised it. The
    -- count keys on Necromancy's target name only: a Consume Carcass that
    -- banished a DIFFERENT card leaves it unchanged.
    local copies_before = nil
    local resolve

    local function copies_in_discard(owner)
        local n = 0
        local pdata = State.players[owner]
        for _, c in ipairs((pdata and pdata.discard) or {}) do
            if c == card_name then
                n = n + 1
            end
        end
        return n
    end

    -- S141 fix round (MINOR 5): once the opponent has been offered a response,
    -- Necromancy has been used; a check that fails on the second pass is a
    -- use that brings nothing (AP spent), never a refusal that refunds.
    local function refuse(reason)
        if offered then
            callback({ valid = true, cancelled = true, reason = reason })
            return
        end
        callback({ valid = false, reason = reason })
    end

    -- S141: July 2026 FAQ p36, CONSUME CARCASS + NECROMANCY: "When a unit uses
    -- the Necromancy ability, can I use my Consume Carcass spell with Quicken
    -- to remove the unit card from the discard pile that was targeted by
    -- Necromancy, thus banishing the target and having Necromancy bring
    -- nothing to the battlefield? A: Yes." Once the pick has passed every
    -- check below, the caster's opponent is offered Consume Carcass
    -- (SpellsSwift.offer_step_swifts: only while its Quicken holds -- "If a
    -- unit card entered a discard pile during this activation, this card gains
    -- Quicken"), then the checks run again. A target banished by that cast is
    -- not a refusal: Necromancy was used and brings nothing (AP spent).
    local function offer_then_resolve(owner)
        offered = true
        copies_before = copies_in_discard(owner)
        if not (SpellsSwift and SpellsSwift.offer_step_swifts) then
            resolve()
            return
        end
        SpellsSwift.offer_step_swifts({
            step = "necromancy",
            seats = { (owner == "player1") and "player2" or "player1" },
            names = SpellsSwift.STEP_SWIFTS.necromancy,
            unit_id = unit_id,
            context = { card_name = card_name },
        }, function()
            resolve()
        end)
    end

    resolve = function()
        local unit = State.units[unit_id]
        if not unit then
            refuse(offered and "caster removed before the deploy" or "caster not found")
            return
        end

        -- Validate in discard
        local found = false
        for i, c in ipairs(State.players[unit.owner].discard) do
            if c == card_name then
                found = i
                break
            end
        end
        if not found or (copies_before ~= nil and copies_in_discard(unit.owner) < copies_before) then
            if offered then
                if printToAll then
                    printToAll(
                        "[Engine] Necromancy: " .. tostring(card_name) .. " left the discard -- nothing is deployed.",
                        { r = 1, g = 0.7, b = 0.4 }
                    )
                end
            end
            refuse(offered and "the target left the discard" or "card not in discard")
            return
        end

        -- Validate basic Fallen unit
        local card = CARD_DB and CARD_DB[card_name]
        if not card then
            refuse("card not in database")
            return
        end
        if card.card_type ~= "unit" and card.card_type ~= "seeker" then
            refuse("card is not a unit")
            return
        end
        if card.rank ~= "basic" then
            refuse("only basic units can be raised")
            return
        end
        -- "Fallen" is a SUBTYPE, never a faction (G5). The previous
        -- `string.find(card.faction, "Fallen")` matched the FACTION "Legion of
        -- the Fallen", so ANY basic Legion unit could be raised instead of only
        -- the ones carrying the Fallen subtype.
        if not EffectRegistry.card_has_subtype(card, "Fallen") then
            refuse("only Fallen units can be raised")
            return
        end

        -- ROLLBACK HOLE, closed (S24 Stage 7). This used to `table.remove` the
        -- card from the discard FIRST and build the unit afterwards, so anything
        -- that faulted in between — and Bridge._map_card_stats now runs in that
        -- window — destroyed the card without producing the unit. Everything
        -- fallible now happens BEFORE the removal; the two mutations that follow
        -- (table.remove + the State.units write) are infallible table operations
        -- with nothing between them. There is deliberately no rollback on a failed
        -- STANDEE claim: the unit is raised either way, it just has no model
        -- (Bridge.claim_standee_for_card's documented fallback), so restoring the
        -- card there would duplicate it.
        -- S145: never the id of a unit in play (a random suffix could collide).
        local new_id = card_name .. "_necro_" .. tostring(math.random(1000, 9999))
        while State.units[new_id] do
            new_id = card_name .. "_necro_" .. tostring(math.random(1000, 9999))
        end
        -- Placement is fallible, so it belongs on THIS side of the removal: a boxed-in
        -- caster rejects the skill (AP refunded by APSkills.use_skill's auto-refund)
        -- with the card still in the discard, rather than raising a unit on top of
        -- whatever is already standing there.
        local pos = _summon_position(unit, nil, card_name)
        if not pos then
            refuse("no legal space to deploy the raised unit nearby")
            return
        end
        if not offered then
            offer_then_resolve(unit.owner)
            return
        end
        local entry = _build_summoned_unit(card, card_name, unit.owner, pos, new_id)

        table.remove(State.players[unit.owner].discard, found)
        State.units[new_id] = entry

        EffectRegistry.register_unit_skills(new_id)
        -- Bind the physical objects BEFORE the event fires, so listeners see a unit
        -- with a body AND a card. Both calls are fire-and-forget by construction —
        -- neither may become a continuation, because this resolver returns through
        -- `callback` synchronously — and both re-check State.units[new_id] from
        -- inside their own callback because either can be late.
        --
        -- The card comes out of the DISCARD: that is where the logical copy was,
        -- and table.remove above has just taken it from there.
        _claim_summoned_standee(new_id, card_name, unit.owner, pos)
        _bind_summoned_card(new_id, unit.owner, card_name, "discard")

        Events.fire("on_unit_deployed", {
            unit_id = new_id,
            card_name = card_name,
            owner = unit.owner,
            position = pos,
            source = "necromancy",
        })

        callback({ valid = true, unit_id = new_id })
    end

    resolve()
end

-- Phase 2E-3: Spell Recall — play spell from discard for free, banish after
_skill_resolvers["spell_recall"] = function(_def, unit_id, _level, targets, callback)
    local spell_name = targets[1]
    local from_player = targets[2]
    if not spell_name or not from_player then
        callback({ valid = false, reason = "spell recall requires spell name and player key" })
        return
    end

    local unit = State.units[unit_id]
    if not unit then
        callback({ valid = false, reason = "caster not found" })
        return
    end
    -- Caster perspective: the bearer plays the spell ("Play basic/elite
    -- spell from any discard" — docs/architecture/card_effects_tier_c.md:52).
    -- Inner-resolver/event player_key is the BEARER's owner; the discard
    -- pile is just the physical source of the card. Matches Spell Plunder,
    -- which plays the opponent's spell as the caster.
    local caster_pk = unit.owner

    -- Find spell in discard
    local found = false
    for i, c in ipairs(State.players[from_player].discard) do
        if c == spell_name then
            found = i
            break
        end
    end
    if not found then
        callback({ valid = false, reason = "spell not in discard" })
        return
    end

    -- Validate: basic or elite channel/swift
    local card = CARD_DB and CARD_DB[spell_name]
    if not card then
        callback({ valid = false, reason = "card not in database" })
        return
    end
    if card.card_type ~= "channel" and card.card_type ~= "swift" then
        callback({ valid = false, reason = "card is not a spell" })
        return
    end
    -- Card text: "basic/elite spell from any discard". Allow-list rather
    -- than deny-list (the pre-2H-43 code only rejected champion, which let
    -- legendary slip through). Mirrors Spell Plunder
    -- (lua/effects/spells.lua:2088).
    if card.rank ~= "basic" and card.rank ~= "elite" then
        callback({ valid = false, reason = "can only recall basic or elite spells" })
        return
    end
    -- S28 A2: a REACTION-ONLY swift cannot be recalled. Its timing.window
    -- names an event (damage_about_to_be_dealt, attack_declared, ...) and
    -- there is no such event in flight when you spend 2 AP on your own turn;
    -- worse, Curse of Lethargy and Dreadheart's Presence write
    -- State.current_activation, so a proactive replay debuffs the CASTER.
    -- The picker in phases.lua drops these too, but a UI filter is not a
    -- rule -- Stage 3's bot calls APSkills.use_skill directly.
    --
    -- 🔴 POSITION IS LOAD-BEARING. This must stay ABOVE the table.remove
    -- below and ABOVE the on_spell_played fire. Below either one it would
    -- create a card that has left the discard and was never played -- gone
    -- from the game entirely. `valid = false` is the key APSkills.use_skill's
    -- refund wrapper reads (skills.lua, `result.valid == false`), so the 2 AP
    -- come back and the player can pick something else.
    if SpellsSwift and SpellsSwift.is_reaction_only and SpellsSwift.is_reaction_only(spell_name) then
        callback({ valid = false, reason = "cannot recall a reaction-only spell" })
        return
    end
    -- S34: data-only pack spells (def.effect == "unimplemented") refuse here
    -- (zero such defs since S78 built the twelve; armour for a future one)
    -- too — Spell Recall bypasses Spells.can_play_spell entirely, so it needs
    -- its own copy of the gate. Same position constraint as the reaction-only
    -- refusal above: ABOVE the table.remove and the on_spell_played fire, and
    -- `valid = false` so APSkills.use_skill's refund wrapper returns the 2 AP.
    local recall_def = Spells.DEFINITIONS and Spells.DEFINITIONS[spell_name]
    if recall_def and recall_def.effect == "unimplemented" then
        callback({ valid = false, reason = "not implemented in the engine yet" })
        return
    end
    -- S208: Speak no Evil -- a recall PLAYS a spell, and "spells cannot be
    -- played" this activation. Same position rule as the two gates above.
    if Spells.spell_ban and Spells.spell_ban() then
        callback({ valid = false, reason = Spells.SPEAK_NO_EVIL_REASON })
        return
    end

    -- Remove from discard
    table.remove(State.players[from_player].discard, found)

    -- Resolve via spell resolvers (free cast — echo cost skipped, banish
    -- swap kept). Mirror Spells.play_spell's event ordering so listeners
    -- (counters, on-spell-played triggers, etc.) see the same shape.
    local spell_targets = targets[3] or {}
    -- S209 (For Hate's Sake's Quicken): a recalled channel is a channel played.
    if Spells.mark_channel_played then
        Spells.mark_channel_played(caster_pk, card.card_type)
    end
    Events.fire("on_spell_played", {
        player_key = caster_pk,
        card_name = spell_name,
        card_type = card.card_type,
        targets = spell_targets,
    })

    -- S72 S1: a recall PLAYS a spell, so it gets the per-cast record every other
    -- cast carries -- a ResolutionStack frame whose `healed` list
    -- Combat.recover_health fills (Essence Burst: "a spell you play"). Charged 0
    -- (the recall is free), printed = the card's own cost (ruling E1). Popped in
    -- finish_recall, before on_spell_resolved fires, exactly where the three
    -- casting paths pop theirs. `pushed` guards the pop: at MAX_DEPTH the push is
    -- refused, and popping anyway would take somebody else's frame.
    local recall_frame = {
        type = "spell",
        source_id = spell_name,
        -- S85 BOT3-ctl-10: the recalled card came out of a DISCARD, so this
        -- frame spends no hand copy (SpellsSwift.free_copies).
        from_hand = false,
        context = Spells.cast_frame_context(caster_pk, spell_name, 0),
    }
    local recall_pushed = ResolutionStack ~= nil and ResolutionStack.push(recall_frame) == true
    -- S73: what the resolver was actually handed (the payload's dispatched_targets).
    local recall_dispatched = nil
    -- Review fix (REV76 item 3): the cast line is said at dispatch (Spells.announce_cast); the resolved event skips it.
    local recall_announced = false

    -- Everything below the resolver is the CAST TAIL, and it must not run
    -- until the effect has actually finished. Two things here can suspend:
    -- the Spell Immunity walk, and the resolver itself (a damage resolver
    -- returns true and completes from a deferred Persist/Protection
    -- continuation; a recalled Spell Plunder completes only when its NESTED
    -- cast does). A straight-line tail would banish the card and hand
    -- `callback` back to the UI driver — which re-prompts the CASTER on top
    -- of a decision the DEFENDER has not answered yet. That is the S17
    -- single-slot soft-lock, and the same ownership defect fixed in
    -- spell_plunder on 2026-08-06.
    -- One-shot guarded (G7): reachable from inside a decision drain's pcall,
    -- where a downstream throw re-advances the drain.
    local tail_ran = false
    -- The part of the recall that must not run until any on_spell_resolved
    -- reaction has resolved. Separately one-shot: it is the drain's terminal,
    -- so it is reachable from inside the drain's pcall.
    local banish_ran = false
    -- S73 fix round: this terminal's plain-data record (Spells.open_cast_tail
    -- -- a reload in between banishes the card instead of losing it: it
    -- already left the discard above). S73 F3 (owner ruling: the
    -- pre-resolution reload hole): opened HERE, as soon as the card has left
    -- the discard and been played -- before the Spell Immunity walk and the
    -- resolver, either of which can raise a prompt (F2 opened it at dispatch
    -- for a recalled DELEGATING spell only; before that a reload at an
    -- immunity prompt left the card in NO pile). `finish_recall` reuses it.
    local recall_tail = nil
    if Spells and Spells.open_cast_tail then
        recall_tail = Spells.open_cast_tail({
            player_key = caster_pk,
            card_name = spell_name,
            from_hand = false,
            pile = "banish",
            pile_owner = from_player,
        })
    end
    local function banish_tail()
        if banish_ran then
            return
        end
        banish_ran = true
        if Spells and Spells.close_cast_tail then
            Spells.close_cast_tail(recall_tail)
        end

        -- Banish the spell instead of discarding. The card stays in the
        -- discard owner's banish pile (you can't move a card to a different
        -- player's pile), matching Spell Plunder's discard→banish convention.
        -- S213: through the one banish writer, which reports to the banish seam.
        State.banish_cards(caster_pk, from_player, spell_name, { from = "discard", source = "Spell Recall" })

        -- Physically move the recalled card from the TTS discard pile to the
        -- banish pile. Bridge.move_card_from_discard_to_banish scans the
        -- physical discard for a card matching `spell_name` and relocates it
        -- (no-op in busted where Bridge is a stub). Engine state lists are
        -- already up-to-date above, so the bridge helper only needs to drive
        -- the physical move.
        if Bridge and Bridge.move_card_from_discard_to_banish then
            Bridge.move_card_from_discard_to_banish(from_player, spell_name)
        end

        -- S24 Stage 9 -- MOLECH'S AUGURY REACHABILITY.
        -- `on_spell_played_from_discard` used to have exactly ONE emitter,
        -- Legacies.play_runefold_spell, and at the time that function had zero
        -- callers -- so the legacy listening on it was correct, specced and
        -- UI-wired, and could not fire in a real game at all. Spell Recall is a
        -- discard-play a player can reach from a seat today (2 AP, granted by
        -- Ring of Time) and it is literally "a spell played from a discard
        -- pile", so it raises the trigger here.
        --
        -- ⚠️ THE "ZERO CALLERS" HALF IS STALE and was corrected in S41:
        -- `Legacies.play_runefold_spell` IS called now -- lua/ui.lua's Runefold
        -- pick reaches `Phases._prompt_runefold_pick` (lua/phases.lua), which
        -- calls it -- so there are two live emitters, not one.
        --
        -- GATED ON THE PILE BEING THE CASTER'S OWN. Molech's Augury reads
        -- "after you resolve a spell played from YOUR discard pile"; Spell
        -- Recall reads "from ANY discard pile". A recall out of the opponent's
        -- pile is a legal recall that is not "your discard pile".
        --
        -- The payload is kept identical to the runefold emitter's
        -- (player_key + card_name) because that is what the handler reads, and
        -- the fire sits AFTER the banish for the same reason it does there:
        -- the trigger is "after you RESOLVE", and the runefold emitter banishes
        -- first too.
        --
        -- fire_async rather than a bare fire: the handler is written for the
        -- continuations channel (G2), and `callback` is what hands control back
        -- to the UI driver, which immediately re-prompts the caster. Firing
        -- bare would put the reveal prompt up and clobber it one statement
        -- later (the handler carries rescue_on_clobber precisely because its
        -- only emitter fires bare). Completing into the callback makes the
        -- recall wait for the reaction instead. With no handler registered the
        -- drain is empty and the completion runs inline, so this is a no-op for
        -- every other recall.
        if from_player == caster_pk then
            Events.fire_async("on_spell_played_from_discard", {
                player_key = caster_pk,
                card_name = spell_name,
            }, function()
                callback({ valid = true })
            end)
            return
        end

        callback({ valid = true })
    end

    local function finish_recall()
        if tail_ran then
            return
        end
        tail_ran = true

        if recall_pushed and ResolutionStack.peek() == recall_frame then
            ResolutionStack.pop()
        end
        recall_pushed = false

        -- ASYNC (S24 Stage 8 remediation): an on_spell_resolved listener that
        -- defers (Warding Insight, Dreadful Command) needs the banish tail to
        -- WAIT, or the prompt is clobbered one statement later.
        -- S72 S3: the printed cost and the healed ids, off the recall's frame.
        -- S73 (the replay seam): `effect`, the targets as dispatched ({} when
        -- nothing was -- a void, an unimplemented spell), `trigger_context`
        -- (nil: a recall is a proactive play) and `affected`.
        if recall_tail == nil and Spells and Spells.open_cast_tail then
            recall_tail = Spells.open_cast_tail({
                player_key = caster_pk,
                card_name = spell_name,
                from_hand = false,
                pile = "banish",
                pile_owner = from_player,
            })
        end
        Events.fire_async("on_spell_resolved", {
            player_key = caster_pk,
            card_name = spell_name,
            card_type = card.card_type,
            targets = spell_targets,
            -- Always false ON THIS PATH (S73 fix round: what `cancelled` means
            -- at each emitter; a Spellbreaker cancel takes `cancel_recall`,
            -- below, which reports true): a recall opens no counter window, and a recall voided
            -- by Spell Immunity reads `dispatched_targets = {}` / an empty
            -- `affected` -- the channel door's reading of a void.
            cancelled = false,
            spell_cost = recall_frame.context.printed_cost,
            healed_ids = Spells.healed_ids_of(recall_frame),
            effect = recall_def and recall_def.effect or nil,
            dispatched_targets = recall_dispatched or {},
            trigger_context = nil,
            affected = Spells.affected_of(recall_frame),
            announced = recall_announced or nil,
        }, banish_tail)
    end

    -- S206 fix round (F3, builder's ruling): a cancel by a spell-played reaction
    -- (Spellbreaker). The recalled spell resolves none of its effects, so --
    -- as Runefold Acquisition's identical "After resolving its effects, banish
    -- that spell" (the S28 Stage E owner ruling, legacies.lua) -- it is NOT
    -- banished: it comes to rest in the discard pile it was recalled from (the
    -- physical card never left it), the 2 AP stay spent, `on_spell_resolved`
    -- reports `cancelled = true`, and Molech's Augury ("after you resolve")
    -- does not fire. One-shot with the resolution's tail (`tail_ran`).
    local function cancel_recall()
        if tail_ran then
            return
        end
        tail_ran = true
        if recall_pushed and ResolutionStack.peek() == recall_frame then
            ResolutionStack.pop()
        end
        recall_pushed = false
        Events.fire_async("on_spell_resolved", {
            player_key = caster_pk,
            card_name = spell_name,
            card_type = card.card_type,
            targets = spell_targets,
            cancelled = true,
            spell_cost = recall_frame.context.printed_cost,
            healed_ids = Spells.healed_ids_of(recall_frame),
            effect = recall_def and recall_def.effect or nil,
            dispatched_targets = {},
            trigger_context = nil,
            affected = Spells.affected_of(recall_frame),
        }, function()
            if banish_ran then
                return
            end
            banish_ran = true
            if Spells and Spells.close_cast_tail then
                Spells.close_cast_tail(recall_tail)
            end
            table.insert(State.players[from_player].discard, spell_name)
            callback({ valid = true, cancelled = true })
        end)
    end

    local function resolve_recalled()
        local def = Spells and Spells.DEFINITIONS[spell_name]
        local resolver = def and Spells._resolvers and Spells._resolvers[def.effect]
        -- S28 A2: the two resolver registries are DISJOINT ON PURPOSE
        -- (effects/spells_swift.lua, the note on _swift_resolvers), and this site
        -- only ever read the channel one. A recalled swift therefore spent 2 AP,
        -- banished the card and did nothing — no resolver, no beacon. Membership
        -- is keyed on the EFFECT, not on card.card_type: Brutal Outburst is a
        -- swift CARD whose `damage_and_buff` resolver lives in the channel table,
        -- and it has always worked.
        local swift_resolvers = SpellsSwift and SpellsSwift._swift_resolvers
        local is_swift_effect = (def and swift_resolvers and swift_resolvers[def.effect]) ~= nil
        if not resolver and not is_swift_effect then
            -- Unimplemented spell: the recall still happened, so still banish.
            finish_recall()
            return
        end

        -- Same contract as Spells.play_spell's dispatcher (spells.lua:2915): a
        -- resolver returning `true` has taken ownership of the completion and
        -- calls it itself; anything else means it finished synchronously.
        -- Passing a real completion also un-breaks the 10 resolver-side call
        -- sites that invoke resolver_done() BARE, which the old 3-arg dispatch
        -- left nil: recalling Shatter (a basic channel) threw "attempt to call a
        -- nil value (upvalue 'resolver_done')" at spells.lua:1542, and since the
        -- tail never ran the card ended up in NEITHER pile — gone from the
        -- discard, never added to the banish.
        --
        -- The swift branch delegates the identical contract to A1's ONE swift
        -- dispatch point rather than re-implementing it; that entry point also
        -- supplies a real `resolver_done`, which is what a replay outside
        -- Spells.play_spell would otherwise leave nil.
        --
        -- CARRY-OVER (S28 A2, deliberate — do not "fix" here): the seat's picker
        -- supplies at most ONE target id, and some proactive swifts want more
        -- (sacrifice_heal reads {source, beneficiary, amount}; return_defeated
        -- reads a card NAME). Those recalls reach their resolver now, but bail on
        -- their own arity guard. Needs a per-effect target descriptor and a
        -- multi-step picker; see the matching note in phases.lua.
        local function dispatch(dispatch_targets)
            recall_dispatched = Spells._copy_targets(dispatch_targets)
            -- the cast line as the effect begins (the channel and proactive swift doors' rule), with the targets as
            -- dispatched -- after the Spell Immunity gate
            if Spells.announce_cast then
                recall_announced = Spells.announce_cast({
                    player_key = caster_pk,
                    card_name = spell_name,
                    targets = spell_targets,
                    dispatched_targets = recall_dispatched,
                })
            end
            if is_swift_effect then
                SpellsSwift.resolve_swift_effect(def, spell_name, dispatch_targets, caster_pk, nil, finish_recall)
                return
            end
            if resolver(def, dispatch_targets, caster_pk, finish_recall) ~= true then
                finish_recall()
            end
        end

        -- A swift's targets are VOID-OR-INTACT and POSITIONAL, so it must NOT go
        -- through the channel walk below: that hands the resolver
        -- _filter_immune_targets's COMPACTED `kept`, which silently re-points
        -- every slot after an ignorer. SpellsSwift already owns the correct gate —
        -- reuse it rather than transcribing a fifth copy of the walk. It handles its
        -- own delegating effects (echo_of_sarstan), so the DELEGATING_TARGET_EFFECTS
        -- test inside Spells.gate_channel_immunity below — which is keyed by CHANNEL
        -- effect names — is not the right gate here.
        --
        -- Unguarded on purpose: `is_swift_effect` is only true because
        -- SpellsSwift._swift_resolvers answered above, so the module is present,
        -- and `dispatch` calls SpellsSwift.resolve_swift_effect the same way. A
        -- `SpellsSwift.gate_swift_immunity and ...` guard would fall a swift
        -- through to the COMPACTING channel walk below, which is the one outcome
        -- this branch exists to prevent.
        if is_swift_effect then
            SpellsSwift.gate_swift_immunity(def, spell_name, spell_targets, function(dispatch_targets)
                if not dispatch_targets then
                    -- Somebody ignored: the whole effect is void, but the spell
                    -- was still recalled, so the tail still banishes.
                    finish_recall()
                    return
                end
                dispatch(dispatch_targets)
            end)
            return
        end

        -- Spell Immunity (game_rules.md:530) is a RESOLUTION-time opt-out, and a
        -- recalled spell resolves like any other — but this dispatch deliberately
        -- bypasses Spells.play_spell (which would double-fire the two events
        -- above, re-run can_play_spell against a card that is in a DISCARD not a
        -- hand, spend echo, and burn the activation's one-channel slot), so the
        -- gate inside it never ran.
        --
        -- S28 Stage F: this used to be a TRANSCRIPTION of the block in
        -- Spells.play_spell's `finish`, carrying a "KEEP IN SYNC" comment to say so.
        -- Both now call the one gate, which owns the delegating stand-down, the chat
        -- line, the anchor void and the flat-list compaction. `finish_recall` is the
        -- void continuation for the same reason `resolver_done` is over there: the
        -- spell was still recalled, so the tail still banishes.
        Spells.gate_channel_immunity(def, spell_name, spell_targets, dispatch, finish_recall)
    end

    -- S206 fix round (F3, builder's ruling: docs/decisions.md): a spell played
    -- through Spell Recall IS played ("Play a basic or elite spell from any
    -- discard pile"), so the spell-played reactions (Spellbreaker: "Whenever an
    -- opponent plays a spell") are asked -- here, once the 2 AP are spent, the
    -- card has left the discard, on_spell_played has fired and the frame and the
    -- tail record are open, and before the spell resolves. The recall still
    -- opens no counter-swift window (the engine's precedent, unchanged). With no
    -- reaction the seam answers synchronously and the recall runs as before.
    if not Spells.spell_played_reactions then
        -- a partially loaded spec (no seam): the recall as before
        resolve_recalled()
        return
    end
    Spells.spell_played_reactions({
        player_key = caster_pk,
        card_name = spell_name,
        card_type = card.card_type,
        targets = spell_targets,
        door = "recall",
        cost = 0,
        async = true,
    }, function(reaction)
        if reaction.cancelled then
            cancel_recall()
            return
        end
        resolve_recalled()
    end)
end

-- Phase 2E-3: Call Spellbound — deploy or add to hand from deck
-- S24 Stage 7: reachable from the seat at last (target_filter =
-- "call_spellbound" → Phases._prompt_skill_call_spellbound → the shared
-- card-pick panel → a Deploy / Add-to-hand HUD choice).
_skill_resolvers["call_spellbound"] = function(_def, unit_id, _level, targets, callback)
    local card_name = targets[1]
    local action = targets[2] -- "deploy" or "hand"
    if not card_name or not action then
        callback({ valid = false, reason = "call spellbound requires card name and action" })
        return
    end

    local unit = State.units[unit_id]
    if not unit then
        callback({ valid = false, reason = "caster not found" })
        return
    end

    -- Validate Spellbound subtype
    local card = CARD_DB and CARD_DB[card_name]
    if not card then
        callback({ valid = false, reason = "card not in database" })
        return
    end
    if not EffectRegistry.card_has_subtype(card, "Spellbound") then
        callback({ valid = false, reason = "card is not Spellbound" })
        return
    end
    -- Only the DEPLOY branch needs a unit card. The card text imposes no rank
    -- restriction (all 5 real Spellbound cards are units, but a Spellbound
    -- non-unit would previously have been "deployed" as a State.units entry
    -- with no statline). The hand branch accepts anything Spellbound.
    if action == "deploy" and card.card_type ~= "unit" and card.card_type ~= "seeker" then
        callback({ valid = false, reason = "card is not a unit" })
        return
    end

    -- Everything fallible runs BEFORE the card leaves the deck (same
    -- rollback-hole reasoning as Necromancy above): the summoned entry is
    -- built first, so _remove_from_deck and the State.units write are the last
    -- two — and infallible — mutations.
    local new_id, pos, entry
    if action == "deploy" then
        -- S145: never the id of a unit in play (a random suffix could collide).
        repeat
            new_id = card_name .. "_called_" .. tostring(math.random(1000, 9999))
        until not State.units[new_id]
        -- targets[3] is an explicit spot (no UI supplies one today; the picker
        -- chain sends {card_name, mode}). It is a REQUEST, not a command — it
        -- goes through the same clamp as the searched fallback, and an illegal
        -- one falls back to the search rather than dropping a model on someone.
        pos = _summon_position(unit, targets[3], card_name)
        if not pos then
            callback({ valid = false, reason = "no legal space to deploy the called unit nearby" })
            return
        end
        entry = _build_summoned_unit(card, card_name, unit.owner, pos, new_id)
    end

    -- Remove from deck
    local removed = Phases._remove_from_deck(unit.owner, card_name)
    if not removed then
        callback({ valid = false, reason = "card not in deck" })
        return
    end

    if action == "deploy" then
        State.units[new_id] = entry
        EffectRegistry.register_unit_skills(new_id)
        -- Body and card, both bound before the event fires — see the Necromancy
        -- resolver for why neither may become a continuation. The physical card
        -- take is the DECK one, so it doubles as this branch's deck mirror; the
        -- shuffle that has to follow it runs below.
        _claim_summoned_standee(new_id, card_name, unit.owner, pos)
        _bind_summoned_card(new_id, unit.owner, card_name, "deck")
        Events.fire("on_unit_deployed", {
            unit_id = new_id,
            card_name = card_name,
            owner = unit.owner,
            position = pos,
            source = "call_spellbound",
        })
    else
        table.insert(State.players[unit.owner].hand, card_name)
        -- "Otherwise, REVEAL it and add it to your hand" — the card moves from
        -- one hidden zone to another, so the reveal is an announcement, same
        -- as Call the Fallen's (legacies.lua:421-426).
        if printToAll then
            printToAll("[Call Spellbound] " .. unit.owner .. " reveals " .. card_name .. ".", { 0.6, 0.9, 0.7 })
        end
    end

    Phases._shuffle_deck(unit.owner)

    -- Physical mirror. BOTH branches run one now.
    --
    -- HAND branch: ordering and failure repair are the Call the Fallen template
    -- verbatim (legacies.lua:428-570): logical mutations first, then the Bridge
    -- call SYNCHRONOUSLY inside a pcall with the terminal (`callback`) called
    -- unconditionally after — never deferred with Wait.frames, because a frame
    -- later the deck has moved on. On failure the physical deck still holds the
    -- card, so undo our own logical hand mutation (only if the loop actually
    -- finds it — the player may have played it in the window, and an
    -- unconditional re-insert would mint a phantom copy), bottom it, and
    -- shuffle anyway.
    --
    -- DEPLOY branch: the take is the card BIND above
    -- (Bridge.take_card_to_deployed_area, source "deck"), so all that is left
    -- here is the shuffle that has to follow it. Skipping the mirror entirely —
    -- what this branch originally did — left the physical deck holding the card
    -- in its ORIGINAL order while the logical deck lost it and was reshuffled,
    -- so every later Bridge.draw_card dealt a card the engine had not popped.
    --
    -- It no longer routes through Phases._mirror_deck_card_to_battlefield. That
    -- detour was a FOURTH implementation of "a card leaves a pile to become a
    -- unit" (deck → hand zone → timed discard_hand_card_by_name retries), it
    -- bound no card_guid, and it parked the card on the DISCARD PILE while the
    -- unit it belongs to was alive on the battlefield: a player reading the
    -- table saw a card that had apparently been in the discard the whole time
    -- it was in play, and any scan of the PHYSICAL discard (Necromancy's own
    -- card bind, Back for More) could pull it while it was still deployed. The
    -- card now goes where Bridge.place_unit and Spells._deploy_unit put theirs
    -- — the owner's deployed-card area, bound to the unit — and the three
    -- summon idioms agree. Phases._mirror_deck_card_to_battlefield has no
    -- caller left.
    if action == "deploy" then
        _shuffle_deck_after_take(unit.owner, card_name)
    else
        local ok_mirror, err_mirror = pcall(function()
            if Bridge and Bridge.take_deck_card_to_hand then
                Bridge.take_deck_card_to_hand(unit.owner, card_name, function(success, reason)
                    if not success then
                        if printToAll then
                            printToAll(
                                "[Call Spellbound] physical mirror failed to move '"
                                    .. tostring(card_name)
                                    .. "' for "
                                    .. unit.owner
                                    .. ": "
                                    .. tostring(reason)
                                    .. " -- repairing desync",
                                { 1, 0.5, 0.5 }
                            )
                        end
                        local hand = State.players[unit.owner].hand
                        local removed_from_hand = false
                        for i = #hand, 1, -1 do
                            if hand[i] == card_name then
                                table.remove(hand, i)
                                removed_from_hand = true
                                break
                            end
                        end
                        if removed_from_hand then
                            Phases._put_on_bottom(unit.owner, { card_name })
                        end
                    end
                    if Bridge and Bridge.shuffle_deck then
                        Bridge.shuffle_deck(unit.owner)
                    end
                end)
            end
        end)
        if not ok_mirror and printToAll then
            printToAll(
                "[Call Spellbound] physical mirror failed to invoke for " .. unit.owner .. ": " .. tostring(err_mirror),
                { 1, 0.5, 0.5 }
            )
        end
    end

    callback({ valid = true, unit_id = new_id })
end

-- =========================================================
-- S76 Q1 (D-3 batch 2) resolvers
-- =========================================================

-- (`_ranged_free_hits`, ruling SA-a, lives above `wild_strike` since S76 FM:
-- Overwhelm and Bombardment call it too.)

---ONE skill attack, the Fang shape (contract G41): free hits for a ranged one
---(SA-a), the die, resolve_attack, the result's damage + `opts.bonus` through
---_apply_skill_attack_damage, the defeat, note_hit, the ordered
---on_attack_resolved fire MERGED with on_attack_outcome
---(Actions.attack_resolved_opts), the retaliators-then-continuations drain, a
---one-shot terminal. `opts.on_refused` runs before the valid=false terminal
---when the roll prompt cannot be rendered (a refund hook).
---@param unit_id string
---@param target_id string
---@param attack_type string "melee"|"ranged"
---S205: `opts.before_damage(result, deal)` runs between the final roll and
---the damage step; it must call `deal(extra)` once (Demand Spell's answer).
---@param opts table { reason: string, bonus: number, on_refused?: fun(), before_damage?: function }
---@param callback fun(result: table)
local function _run_skill_attack(unit_id, target_id, attack_type, opts, callback)
    local function roll()
        if not State.units[target_id] then
            callback({ valid = true, cancelled = true, reason = "target no longer exists" })
            return
        end
        local unit = State.units[unit_id]
        local target_unit = State.units[target_id]
        -- S76: Penance, immediately before the d20 (PN-1 / PN-4) -- after the
        -- SA-a free hits and the target check, so it names the final defender.
        Combat.penance_then(unit_id, target_id, attack_type, function()
            -- S146 R1 (owner ruling 2026-11-17): Brutal Outburst after this roll (the attacking unit's seat).
            Combat.roll_die(
                unit.owner,
                Combat.offer_after_roll_then(unit_id, target_id, "skill attack", function(die_value)
                    local result = Combat.resolve_attack(unit_id, target_id, attack_type, die_value)
                    -- S205: `opts.before_damage(result, deal)` -- the roll is final
                    -- (the after-the-roll swifts are behind us) and nothing of the
                    -- damage step has started (no chat line, no Knockback push, no
                    -- prevention prompt). It calls `deal(extra)` exactly once with
                    -- the extra damage it adds (Demand Spell's answer).
                    local dealt = false
                    local function deal(extra)
                        if dealt then
                            return
                        end
                        dealt = true
                        local bonus = (opts.bonus or 0) + (tonumber(extra) or 0)
                        -- S166 E1: this bonus is on every class ("deals N extra damage"), kept on a Distract graze.
                        result.extra_damage = bonus
                        _apply_skill_attack_damage(unit_id, target_id, result.damage + bonus, result, function()
                            local function _after_defeat(defeated)
                                Actions.note_hit(unit_id, target_id, attack_type, result)
                                local ev = {
                                    attacker_id = unit_id,
                                    target_id = target_id,
                                    attack_type = attack_type,
                                    result = result,
                                    defeated = defeated,
                                    defender_defeated = defeated,
                                    retaliators = {},
                                    continuations = {},
                                }
                                Combat.stamp_attack_outcome(ev)
                                Events.fire_ordered("on_attack_resolved", ev, Actions.attack_resolved_opts(unit_id))
                                Actions.drain_attack_resolved(ev, unit_id, function()
                                    result.valid = true
                                    result.defeated = defeated
                                    callback(result)
                                end)
                            end
                            if State.units[target_id] and Combat.check_defeat(target_id) then
                                Combat.process_defeat(target_id, unit_id, function()
                                    _after_defeat(true)
                                end)
                            else
                                _after_defeat(false)
                            end
                        end)
                    end
                    if opts.before_damage then
                        opts.before_damage(result, deal)
                    else
                        deal(0)
                    end
                end, function(reason)
                    callback({ valid = true, cancelled = true, reason = reason })
                end),
                {
                    reason = opts.reason,
                    attack_type = attack_type,
                    attacker_card = unit and unit.card_name or unit_id,
                    target_card = target_unit and target_unit.card_name or target_id,
                    on_refused = function()
                        if opts.on_refused then
                            opts.on_refused()
                        end
                        callback({ valid = false, reason = "die roll prompt could not be rendered" })
                    end,
                }
            )
        end, function()
            -- S76 FM-1: the bearer's own Penance defeated it -- no die, no
            -- attack, nothing refunded (Fervor's echo was spent for this attack
            -- exactly as the AP was: fixer reading FM-7).
            callback(_penance_cancel())
        end)
    end
    if attack_type == "ranged" then
        _ranged_free_hits(unit_id, roll, callback)
    else
        roll()
    end
end

-- Focused Blast: a ranged attack, +6 RNG for its range check (FB-b), 5 extra
-- damage on every result (FB-a, the Smite reading).
_skill_resolvers["focused_blast"] = function(def, unit_id, _level, targets, callback)
    local target_id = targets[1]
    local attack_type, why = APSkills.skill_attack_type(unit_id, "Focused Blast", target_id)
    if attack_type ~= "ranged" then
        callback({ valid = false, reason = why or "no valid target" })
        return
    end
    _run_skill_attack(unit_id, target_id, "ranged", {
        reason = "focused_blast",
        bonus = def.extra_damage,
    }, callback)
end

-- Fervor N: spend 1..N echo (FV-a', S76 F2: spending none is not "if you do" --
-- no attack), then an attack (melee when in reach, FV-b) that deals that much
-- extra damage. S200: N is the level the use was granted at (use_skill's
-- has_skill read, or a lent copy's level on the grant door).
_skill_resolvers["fervor"] = function(def, unit_id, level, targets, callback)
    local target_id = targets[1]
    local spend = targets[2]
    local most = tonumber(level) or APSkills.echo_max(unit_id, "Fervor") or 0
    if type(spend) ~= "number" or spend ~= math.floor(spend) or spend < def.echo_min or spend > most then
        callback({ valid = false, reason = "invalid echo amount" })
        return
    end
    local attack_type, why = APSkills.skill_attack_type(unit_id, "Fervor", target_id)
    if not attack_type then
        callback({ valid = false, reason = why or "no valid target" })
        return
    end
    local owner = State.units[unit_id].owner
    local ok, why_echo = Actions.deduct_echo(owner, spend)
    if not ok then
        callback({ valid = false, reason = why_echo })
        return
    end
    _run_skill_attack(unit_id, target_id, attack_type, {
        reason = "fervor",
        bonus = spend,
        on_refused = function()
            if State.players[owner] then
                State.players[owner].echo = State.players[owner].echo + spend
            end
        end,
    }, callback)
end

-- =========================================================
-- S216: Graft (Mad Jonru stage 6; docs/dev/jonru_deck_plan.md rulings 2-6)
-- =========================================================
--
-- "Banish a unit from your hand or discard pile and choose one of its abilities or stats. If you do, another ally
-- you own within 3" performs an action of up to 1AP using the chosen ability or stat."
--   * a stat (ACC, POW -- both numbers --, RNG, SPD; never DEF or HP, ruling 2) REPLACES the ally's printed value
--     for that action, every modifier still applying (ruling 4): a lease on the grant entry, read by
--     Combat.stat_lease. ACC / POW: an attack (either kind); RNG: a ranged attack; SPD: a move (ruling 3);
--   * an AP ability of at most 1 AP is the action itself (lent, as Arcane Mirroring lends one); one the granted
--     loop cannot run (a slot walk, a charge, a picker: APSkills.grant_refusal) is not offered;
--   * any other ability is a passive: the ally has it (granted) for an action of up to 1 AP (attack, move or one of
--     its own abilities);
--   * the ally: another unit the seat OWNS, within 3" with line of effect (Movement.is_within), exhausted or not
--     (ruling 5), that can take such an action now;
--   * the banish goes through State.banish_cards (`by` = the seat, `from` = the pile, source "Graft").
-- The grant is driven at once, inside the skill; the lease and the granted passive end when the action does, with
-- the activation, and on a reload (APSkills.graft_settle_after_load, from Flow.settle_logical).

APSkills.GRAFT = "Graft"
APSkills.GRAFT_RANGE = 3
APSkills.GRAFT_PILE_WORDS = { hand = "Your hand", discard = "Your discard pile" }
local _GRAFT_STAT_WORDS = { acc = "Accuracy", pow = "Power", rng = "Range", spd = "Speed" }
local _GRAFT_STATS = { "acc", "pow", "rng", "spd" }

---Playtest fix (census of every passive a unit card prints): the passives that can never do anything on Graft's
---action -- "another ally" acts inside the Graft user's activation, never its own, takes one action of up to 1 AP,
---and is already on the table. Not offered (the menu, the bot and the agent view all read APSkills.graft_uses).
---Each by its printed text (SKILL_DB); anything doubtful stays offered (docs/decisions.md).
APSkills.GRAFT_INERT_PASSIVES = {
    -- "during this unit's activation" (the ally is not the activating unit)
    ["Essence Binder"] = true,
    ["Reclaim Spell"] = true,
    ["Empower Spell"] = true,
    ["Witchcraft"] = true,
    ["Syphon"] = true,
    ["Dash"] = true,
    ["Single Minded"] = true,
    -- "whenever (you activate) this unit (activates)": its activation does not start
    ["Regeneration"] = true,
    ["Decaying"] = true,
    ["Stance"] = true,
    ["Necrophage"] = true,
    ["Command Beast"] = true,
    ["Frenzied"] = true,
    -- another unit's activation start (no other unit activates during the action)
    ["Bestow Regeneration"] = true,
    ["Mind Drain"] = true,
    ["Dire"] = true,
    ["Draining Presence"] = true,
    ["Noxious Fumes"] = true,
    ["Unleash"] = true,
    -- deployment and play only (the ally is already on the table)
    ["Drained"] = true,
    ["Undertaker"] = true,
    ["Rally"] = true,
}

---The unit cards (CARD_DB card_type "unit") in `pk`'s `pile` ("hand" / "discard"), each name once, in pile order.
---@param pk string|nil
---@param pile string|nil
---@return string[]
function APSkills.graft_pile_units(pk, pile)
    local out, seen = {}, {}
    local p = pk and State.players and State.players[pk]
    if not p or (pile ~= "hand" and pile ~= "discard") then
        return out
    end
    for _, name in ipairs(p[pile] or {}) do
        local card = type(name) == "string" and CARD_DB and CARD_DB[name]
        if card and card.card_type == "unit" and not seen[name] then
            seen[name] = true
            out[#out + 1] = name
        end
    end
    return out
end

---What a Graft may use of unit card `name`, in the card's order: its stats (not null; RNG and SPD above 0), then its
---abilities. Each `{ key, kind = "stat"|"ability"|"passive", stat, value, hit, graze, skill, level, label }`.
---@param name string|nil
---@return table[]
function APSkills.graft_uses(name)
    local out = {}
    local card = type(name) == "string" and CARD_DB and CARD_DB[name]
    if not (card and card.card_type == "unit") then
        return out
    end
    local st = card.stats or {}
    for _, stat in ipairs(_GRAFT_STATS) do
        if stat == "pow" then
            local hit, graze = tonumber(st.power_hit), tonumber(st.power_graze)
            if hit ~= nil and graze ~= nil then
                out[#out + 1] = {
                    key = "stat:pow",
                    kind = "stat",
                    stat = "pow",
                    hit = hit,
                    graze = graze,
                    label = "Power " .. hit .. "/" .. graze .. " (an attack)",
                }
            end
        else
            local field = (stat == "acc" and "accuracy") or (stat == "rng" and "range") or "speed"
            local v = tonumber(st[field])
            if v ~= nil and (stat == "acc" or v > 0) then
                local what = (stat == "spd" and "a move") or (stat == "rng" and "a ranged attack") or "an attack"
                out[#out + 1] = {
                    key = "stat:" .. stat,
                    kind = "stat",
                    stat = stat,
                    value = v,
                    label = _GRAFT_STAT_WORDS[stat] .. " " .. v .. " (" .. what .. ")",
                }
            end
        end
    end
    for _, s in ipairs(card.skills or {}) do
        local def = APSkills.DEFINITIONS[s.name]
        local level = tonumber(s.level) or 1
        local shown = s.name .. ((level ~= 1) and (" " .. level) or "")
        if def then
            -- an AP ability of at most 1 AP that the granted loop can run (the action itself, ruling 3)
            if (def.ap_cost or 0) <= 1 and APSkills.grant_refusal(def, 1, { graft = true }) == nil then
                out[#out + 1] = {
                    key = "skill:" .. s.name,
                    kind = "ability",
                    skill = s.name,
                    level = level,
                    label = shown .. " (" .. tostring(def.ap_cost or 0) .. " AP, the action)",
                }
            end
        elseif not APSkills.GRAFT_INERT_PASSIVES[s.name] then
            out[#out + 1] = {
                key = "skill:" .. s.name,
                kind = "passive",
                skill = s.name,
                level = level,
                label = shown .. " (passive, on an action of up to 1 AP)",
            }
        end
    end
    return out
end

---The use `key` of card `name` (APSkills.graft_uses), or nil.
---@param name any
---@param key any
---@return table|nil
function APSkills.graft_use(name, key)
    for _, use in ipairs(APSkills.graft_uses(name)) do
        if use.key == key then
            return use
        end
    end
    return nil
end

---The lease a stat use puts on the grant entry (Combat.stat_lease), or nil for an ability.
---@param use table
---@return table|nil
function APSkills.graft_lease(use)
    if type(use) ~= "table" or use.kind ~= "stat" then
        return nil
    end
    if use.stat == "pow" then
        return { stat = "pow", hit = use.hit, graze = use.graze }
    end
    return { stat = use.stat, value = use.value }
end

---Run `fn` with `lease` on `uid` as a probe (Combat._lease_probe), the query memo set aside (its answers were
---computed without the lease). Never throws; returns fn's first result, or nil on a throw.
local function _with_probe(uid, lease, fn)
    local saved_probe = Combat._lease_probe
    local memo = Movement and Movement._query_memo
    if Movement then
        Movement._query_memo = nil
    end
    Combat._lease_probe = { unit_id = uid, lease = lease }
    local ok, out = pcall(fn)
    Combat._lease_probe = saved_probe
    if Movement then
        Movement._query_memo = memo
    end
    return ok and out or nil
end

---Can `ally_id` be Graft's ally for `user_id` with `use`: another unit the user's seat OWNS (an Entrapped enemy is
---"just an ally"), not being defeated, within 3" with line of effect, and able to take the action now (ruling 3):
---ACC / POW an attack (melee and ranged stats not null); RNG a ranged attack with the leased Range; SPD a move (a
---Speed that is not null); an ability the ally could use as the action (its target, if it needs one); a passive
---any action. Exhausted allies may (ruling 5).
---@param user_id string
---@param ally_id string
---@param use table
---@return boolean
function APSkills.graft_ally_ok(user_id, ally_id, use)
    local user = State.units[user_id]
    local ally = State.units[ally_id]
    if not (user and ally and type(use) == "table") or ally_id == user_id then
        return false
    end
    if ally.owner ~= user.owner then
        return false
    end
    if ally._entrapped_true_owner ~= nil and ally._entrapped_true_owner ~= user.owner then
        return false
    end
    if ally._defeating or (tonumber(ally.health) or 0) <= 0 then
        return false
    end
    if not Movement.is_within(user_id, ally_id, APSkills.GRAFT_RANGE) then
        return false
    end
    if use.kind == "stat" then
        if use.stat == "spd" then
            return type(ally.stats and ally.stats.spd) == "number" and not Combat.printed_stat_is_null(ally_id, "spd")
        end
        local lease = APSkills.graft_lease(use)
        if use.stat == "rng" then
            if not Combat.has_ranged_stats(ally_id) then
                return false
            end
            local list = _with_probe(ally_id, lease, function()
                return Phases._get_valid_attack_targets_of_type(ally_id, "ranged")
            end)
            return type(list) == "table" and #list > 0
        end
        if not (Combat.has_melee_stats(ally_id) or Combat.has_ranged_stats(ally_id)) then
            return false
        end
        local list = _with_probe(ally_id, lease, function()
            return Phases._get_granted_attack_targets(ally_id)
        end)
        return type(list) == "table" and #list > 0
    end
    -- S222 fix round (R3): an ability or a passive is an ability the ally would gain during Lobotomy's loss, so lost
    -- too: such an ally is no Graft ally for it. A stat (ACC, POW, RNG, SPD) is no ability: a move or an attack stays.
    if (use.kind == "ability" or use.kind == "passive") and EffectRegistry.abilities_lost(ally_id) then
        return false
    end
    if use.kind == "ability" then
        local def = APSkills.DEFINITIONS[use.skill]
        if not def or APSkills.grant_refusal(def, 1, { graft = true }) ~= nil then
            return false
        end
        if Spells and Spells.action_abilities_banned and Spells.action_abilities_banned(ally_id) then
            return false
        end
        if not Phases._skill_needs_target(def) then
            return true
        end
        local ok, list = pcall(Phases._get_valid_skill_targets, ally_id, use.skill, def)
        return ok and type(list) == "table" and #list > 0
    end
    return use.kind == "passive"
end

---The allies (ids, sorted) that can act with `use` for `user_id`.
---@param user_id string
---@param use table|nil
---@return string[]
function APSkills.graft_allies(user_id, use)
    local out = {}
    if type(use) ~= "table" then
        return out
    end
    for aid in pairs(State.units) do
        if APSkills.graft_ally_ok(user_id, aid, use) then
            out[#out + 1] = aid
        end
    end
    table.sort(out)
    return out
end

---The unit cards of `pile` with at least one use some ally can act on.
---@param user_id string
---@param pk string|nil
---@param pile string|nil
---@return string[]
function APSkills.graft_cards(user_id, pk, pile)
    local out = {}
    for _, name in ipairs(APSkills.graft_pile_units(pk, pile)) do
        for _, use in ipairs(APSkills.graft_uses(name)) do
            if #APSkills.graft_allies(user_id, use) > 0 then
                out[#out + 1] = name
                break
            end
        end
    end
    return out
end

---The piles ("hand", "discard") holding a card Graft can use now.
---@param user_id string
---@param pk string|nil
---@return string[]
function APSkills.graft_piles(user_id, pk)
    local out = {}
    for _, pile in ipairs({ "hand", "discard" }) do
        if #APSkills.graft_cards(user_id, pk, pile) > 0 then
            out[#out + 1] = pile
        end
    end
    return out
end

---The granted-skill source id of a passive Graft lends `ally_id`.
---@param ally_id string
---@param skill string
---@return string
function APSkills.graft_source(ally_id, skill)
    return "graft:" .. tostring(ally_id) .. ":" .. tostring(skill)
end

-- The passive's record (Spells.arm_activation_effect): data = { target_id, temp_source }. The grant lives in the
-- serialized unit.skills; the record ungrants it at activation end, and on every route that ends an activation
-- without that event (Raptor's Lift's shape). The resolver drops it as soon as the action ends.
if Spells and Spells._effect_builders then
    Spells._effect_base_sid["graft_passive"] = function(d)
        return tostring(d.temp_source) .. ":cleanup"
    end
    Spells._effect_builders["graft_passive"] = function(rec)
        local d = rec.data
        if type(d.target_id) ~= "string" or type(d.temp_source) ~= "string" then
            error("graft_passive record without target_id / temp_source")
        end
        Events.on("on_activation_end", function()
            EffectRegistry.ungrant_skill(d.target_id, d.temp_source)
        end, { source_id = rec.sid, priority = 3 })
    end
    Spells._effect_abandon["graft_passive"] = function(rec)
        local d = rec.data or {}
        if type(d.target_id) == "string" and type(d.temp_source) == "string" then
            EffectRegistry.ungrant_skill(d.target_id, d.temp_source)
        end
    end
end

---End a Graft grant: the lease off, the passive ungranted and its record dropped. Idempotent.
---@param entry table
function APSkills.graft_end(entry)
    if type(entry) ~= "table" or type(entry.graft) ~= "table" then
        return
    end
    entry.lease_done = true
    local g = entry.graft
    if g.temp_source then
        EffectRegistry.ungrant_skill(entry.unit_id, g.temp_source)
    end
    if g.sid and Spells and Spells.drop_activation_effect then
        Spells.drop_activation_effect(g.sid)
    end
end

---S216: a reload ends every Graft grant the save caught open (its prompt was lost; Flow skips the door grant and
---says so): the lease and the lent passive go. Called by Flow.settle_logical, after the records' rehydrate.
function APSkills.graft_settle_after_load()
    local act = State.current_activation
    for _, e in ipairs((type(act) == "table" and act.granted_actions) or {}) do
        if type(e) == "table" and type(e.graft) == "table" and not e.lease_done then
            APSkills.graft_end(e)
        end
    end
end

---The chat / game-log name of a unit.
local function _graft_name(uid)
    local u = State.units[uid]
    return tostring((u and u.card_name) or uid)
end

---Take one copy of `name` out of `pk`'s `pile`. true when taken.
local function _graft_take(pk, pile, name)
    local p = State.players[pk]
    local list = nil
    if p and pile == "hand" then
        list = p.hand
    elseif p and pile == "discard" then
        list = p.discard
    end
    for i, c in ipairs(list or {}) do
        if c == name then
            table.remove(list, i)
            return true
        end
    end
    return false
end

_skill_resolvers["graft"] = function(_def, unit_id, _level, targets, callback)
    local pile, card, key, ally_id = targets[1], targets[2], targets[3], targets[4]
    local unit = State.units[unit_id]
    local pk = unit and unit.owner
    local act = State.current_activation
    local use = APSkills.graft_use(card, key)
    if not (unit and act and (pile == "hand" or pile == "discard")) then
        callback({ valid = false, reason = "Graft: no activation or no pile" })
        return
    end
    local held = false
    for _, name in ipairs(APSkills.graft_pile_units(pk, pile)) do
        if name == card then
            held = true
        end
    end
    if not held then
        callback({ valid = false, reason = "Graft: no such unit card in your " .. tostring(pile) })
        return
    end
    if not use then
        callback({ valid = false, reason = "Graft: that card has no such ability or stat" })
        return
    end
    if type(ally_id) ~= "string" or not APSkills.graft_ally_ok(unit_id, ally_id, use) then
        callback({ valid = false, reason = "Graft: that ally cannot act with it" })
        return
    end
    if not State.can_banish_to(pk) or not _graft_take(pk, pile, card) then
        callback({ valid = false, reason = "Graft: the card could not be banished" })
        return
    end
    -- Playtest fix (D): the Graft line first, then what the banish triggers (Echoing, Salvage the Flesh), then the
    -- ally's action -- the banish is a cost paid before it, so Salvage's heal (or its pick) resolves here.
    local line = "[Graft] "
        .. _graft_name(unit_id)
        .. " banishes "
        .. tostring(card)
        .. " from "
        .. (pile == "hand" and "the hand" or "the discard pile")
        .. ": "
        .. _graft_name(ally_id)
        .. " performs an action using its "
        .. tostring(use.label)
    if printToAll then
        printToAll(line, { r = 0.6, g = 0.8, b = 1 })
    end
    if GameLog and GameLog.note then
        GameLog.note(line)
    end
    local ev = State.banish_cards(pk, pk, card, { from = pile, source = APSkills.GRAFT, unit_id = unit_id })
    -- The physical card follows (after the logical insert: the Bridge stacks by #banish). Physical only.
    if Bridge then
        if pile == "discard" and Bridge.move_card_from_discard_to_banish then
            pcall(Bridge.move_card_from_discard_to_banish, pk, card)
        elseif pile == "hand" and Bridge.discard_hand_card_with_retry then
            -- S219 (R5): with the retry (a hand zone that has not re-read yet) and its honest line + attention, as
            -- Legacies._mirror_hand_discard; never throws.
            pcall(Bridge.discard_hand_card_with_retry, pk, card, APSkills.GRAFT, { to_banish = true })
        elseif pile == "hand" and Bridge.discard_hand_card_by_name then
            pcall(Bridge.discard_hand_card_by_name, pk, card, { to_banish = true })
        end
    end
    -- (D) the grant waits for Salvage the Flesh's pick, when the banish raised one (ev.salvage_then). Its entry is
    -- written NOW, `skipped` (nothing drains it) and not `closed`: a reload at the pick finds an open Graft grant, and
    -- Flow.settle_logical's sweep says the action was lost (review fix, REV76 item 2).
    act.granted_actions = act.granted_actions or {}
    local g = { use = use.key, card = card }
    local entry =
        { unit_id = ally_id, door = "graft", label = "GRAFT", source = APSkills.GRAFT, graft = g, skipped = true }
    table.insert(act.granted_actions, entry)
    local function drive()
        -- a stat use is driven as an ordinary grant (not skipped); an ability / passive keeps `skipped` (below)
        entry.skipped = nil
        local def = nil
        if use.kind == "stat" then
            entry.stat_lease = APSkills.graft_lease(use)
            if use.stat == "spd" then
                entry.action = "move"
            else
                entry.action = "attack"
                if use.stat == "rng" then
                    entry.attack_type = "ranged"
                end
            end
        elseif use.kind == "ability" then
            def = APSkills.DEFINITIONS[use.skill]
            entry.action = "ap_action"
            entry.ap_budget = (def and def.ap_cost) or 1
            entry.lent_skill = { name = use.skill, level = use.level }
            entry.skipped = true
        else
            local source = APSkills.graft_source(ally_id, use.skill)
            EffectRegistry.grant_skill(ally_id, {
                skill_name = use.skill,
                source_id = source,
                level = use.level,
                source_type = "granted",
                owner = pk,
            })
            g.temp_source = source
            local rec = Spells
                and Spells.arm_activation_effect
                and Spells.arm_activation_effect("graft_passive", { target_id = ally_id, temp_source = source })
            g.sid = rec and rec.sid or nil
            entry.action = "ap_action"
            entry.ap_budget = 1
            entry.skipped = true
        end
        Events.fire("on_free_action_granted", {
            unit_id = ally_id,
            action = entry.action,
            source = APSkills.GRAFT,
            graft_use = use.key,
        })

        local finished = false
        local function fin()
            if finished then
                return
            end
            finished = true
            APSkills.graft_end(entry)
            if not entry.consumed then
                entry.skipped = true
            end
            entry.closed = true
            Phases._action_mode = nil
            local cur = State.current_activation
            if cur and cur.unit_id and Bridge and Bridge.show_movement_range then
                pcall(Bridge.show_movement_range, cur.unit_id)
            end
            callback({ valid = true })
        end
        if entry.action == "attack" then
            Phases._prompt_granted_attack(entry, fin)
        elseif entry.action == "move" then
            Phases._prompt_granted_move(entry, fin)
        elseif def then
            Phases._prompt_mirrored_skill(entry, def, fin)
        else
            Phases._run_granted_ap_action(entry, fin)
        end
    end
    if type(ev) == "table" and type(ev.salvage_then) == "function" then
        ev.salvage_then(drive)
    else
        drive()
    end
end

-- S204 Discharge Spell N: discard a spell from hand (a discard, not a cast:
-- on_card_discarded fires, nothing is played, Syphon is not offered), then an
-- attack (melee when in reach, FV-b) that deals N extra damage on every class.
-- Both answers are checked before the card moves.
_skill_resolvers["discharge_spell"] = function(def, unit_id, level, targets, callback)
    local target_id, spell = targets[1], targets[2]
    local unit = State.units[unit_id]
    local owner = unit and unit.owner
    local held = false
    for _, name in ipairs(APSkills.hand_spells(owner)) do
        if name == spell then
            held = true
            break
        end
    end
    if not held then
        callback({ valid = false, reason = "no such spell in hand" })
        return
    end
    if not _q1_target_ok(unit_id, "Discharge Spell", def, target_id) then
        callback({ valid = false, reason = "no valid target" })
        return
    end
    local attack_type, why = APSkills.skill_attack_type(unit_id, "Discharge Spell", target_id)
    if not attack_type then
        callback({ valid = false, reason = why or "no valid target" })
        return
    end
    if Phases._discard_from_hand(owner, spell) == nil then
        callback({ valid = false, reason = "no such spell in hand" })
        return
    end
    if Legacies and Legacies._mirror_hand_discard and Bridge then
        local ok_m, err_m = pcall(Legacies._mirror_hand_discard, owner, spell, "Discharge Spell")
        if not ok_m and printToAll then
            printToAll("[Discharge Spell] physical discard failed: " .. tostring(err_m), { r = 1, g = 0.3, b = 0.3 })
        end
    end
    local bonus = tonumber(level) or 0
    local line = "[Discharge Spell] "
        .. tostring(unit.card_name or unit_id)
        .. " discards "
        .. tostring(spell)
        .. ": its attack deals "
        .. tostring(bonus)
        .. " extra damage."
    if printToAll then
        printToAll(line, { r = 0.6, g = 0.8, b = 1 })
    end
    if GameLog and GameLog.note then
        GameLog.note(line)
    end
    _run_skill_attack(unit_id, target_id, attack_type, {
        reason = "discharge_spell",
        bonus = bonus,
        -- S204 fix round (F4): the die prompt could not be rendered -- the
        -- attack never happens and use_skill refunds the AP, so the spell goes
        -- back from the discard pile to the hand (Fervor refunds its echo on the
        -- same path), logically and on the table.
        on_refused = function()
            local p = State.players[owner]
            if not p then
                return
            end
            for i = #p.discard, 1, -1 do
                if p.discard[i] == spell then
                    table.remove(p.discard, i)
                    table.insert(p.hand, spell)
                    if Bridge and Bridge.move_card_from_discard_to_hand then
                        local ok_b, err_b = pcall(Bridge.move_card_from_discard_to_hand, owner, spell)
                        if not ok_b and printToAll then
                            printToAll(
                                "[Discharge Spell] physical return failed: " .. tostring(err_b),
                                { r = 1, g = 0.3, b = 0.3 }
                            )
                        end
                    end
                    if printToAll then
                        printToAll(
                            "[Discharge Spell] the attack could not be made: "
                                .. tostring(spell)
                                .. " returns to the hand.",
                            { r = 0.6, g = 0.8, b = 1 }
                        )
                    end
                    return
                end
            end
        end,
    }, callback)
end

-- Feign Opening: the chosen enemy retaliates first (FO-a, a kind "retaliation" -- S125: no forfeit
-- swing -- offer, forfeit, reach re-check); then this unit attacks it with the
-- health it lost as extra damage (FO-b). A defeat by the retaliation cancels.
_skill_resolvers["feign_opening"] = function(def, unit_id, _level, targets, callback)
    local target_id = targets[1]
    if not _q1_target_ok(unit_id, "Feign Opening", def, target_id) then
        callback({ valid = false, reason = "no valid target" })
        return
    end
    local before = State.units[unit_id].health or 0
    -- S125 (FAQ July 2026 FEIGN OPENING): "Q: Can a unit forgo its retaliation
    -- from this ability? A: No." -- no retaliation_offer (no_forfeit).
    Combat.resolve_retaliation(target_id, unit_id, function()
        local me = State.units[unit_id]
        if not me then
            callback({ valid = true, cancelled = true, reason = "unit defeated by retaliation" })
            return
        end
        local suffered = math.max(0, before - math.max(0, me.health or 0))
        local attack_type = APSkills.skill_attack_type(unit_id, "Feign Opening", target_id)
        if not attack_type then
            -- The retaliation happened (the skill fired); the attack cannot.
            if printToAll then
                printToAll("Feign Opening: the attack cannot be made now", { r = 1, g = 0.8, b = 0.6 })
            end
            callback({ valid = true, cancelled = true, reason = "target no longer attackable" })
            return
        end
        _run_skill_attack(unit_id, target_id, attack_type, {
            reason = "feign_opening",
            bonus = suffered,
        }, function(result)
            if type(result) == "table" and result.valid ~= false then
                result.suffered = suffered
            end
            callback(result)
        end)
    end, "retaliation", { no_forfeit = true })
end

---S205: the seat's colour for a chat line ("Blue"), else the key.
local function _seat_word(pk)
    local p = pk and State.players[pk]
    return tostring((p and p.color) or pk or "?")
end

---S205 (Nar'Tak stage 8) Demand Spell: "Before resolving damage, the
---defender's owner may discard a spell. If they don't, this attack deals N
---extra damage." Asks the defender's owner through the generic
---`optional_discard` (context.source = "Demand Spell"), then calls
---`deal(0)` on a discard, `deal(n)` otherwise -- exactly once.
---  * ALWAYS asked, even with no spell in hand (then the only answer is the
---    decline): skipping the prompt would tell the attacker the hand holds no
---    spell. Every result deals damage (there is no miss), so every attack asks.
---  * Only the spells (channel or swift) in hand are offered
---    (APSkills.hand_spells); an answer naming anything else declines.
---  * A discard is a discard (Phases._discard_from_hand: on_card_discarded,
---    the physical mirror) and public; a decline names no card.
---  * An undriven bot seat is not asked (it would stall): it declines. A
---    driven bot seat and a remote seat are asked (the bot loop, the agent).
---  * A prompt that cannot be shown (on_refused) reads as no discard.
---  * Reload: Flow class B, as every prompt between an attack's roll and its
---    damage -- the attack is lost (Flow's own notice, `_settle_record`).
---@param attacker_id string
---@param target_id string
---@param n number the extra damage (the level)
---@param result table the resolve_attack result
---@param deal fun(extra: number)
function APSkills.demand_spell_ask(attacker_id, target_id, n, result, deal)
    local defender = State.units[target_id]
    local attacker = State.units[attacker_id]
    if not defender then
        deal(0)
        return
    end
    local pk = defender.owner
    local a_name = tostring((attacker and attacker.card_name) or attacker_id)
    local function say(line)
        if printToAll then
            printToAll(line, { r = 0.6, g = 0.8, b = 1 })
        end
        -- guarded as Movement.heavy_note's: a failing log never stops the attack
        if GameLog and GameLog.note then
            pcall(GameLog.note, line)
        end
    end
    local function declined(why)
        say(
            "[Demand Spell] "
                .. _seat_word(pk)
                .. " discards no spell"
                .. (why or "")
                .. ": "
                .. a_name
                .. "'s attack deals "
                .. tostring(n)
                .. " extra damage."
        )
        deal(n)
    end
    if State.bot_undriven and State.bot_undriven(pk) then
        declined(nil)
        return
    end
    local candidates = APSkills.hand_spells(pk)
    local damage = tonumber(result and result.damage) or 0
    State.set_pending_decision({
        type = "optional_discard",
        player_key = pk,
        unit_id = target_id,
        refuse_on_clobber = true,
        context = {
            source = "Demand Spell",
            demand = true,
            attacker_id = attacker_id,
            attacker_card = a_name,
            target_id = target_id,
            target_card = tostring(defender.card_name or target_id),
            result_type = result and result.result_type,
            die_value = result and result.die_value,
            damage = damage,
            bonus = n,
            damage_if_declined = damage + n,
            candidates = candidates,
            decline_label = "Take " .. tostring(n) .. " extra damage",
        },
        on_refused = function()
            declined(" (the prompt could not be shown)")
        end,
        callback = function(choice)
            local pick = type(choice) == "table" and choice.card_name or nil
            if type(pick) == "string" then
                for _, c in ipairs(APSkills.hand_spells(pk)) do
                    if c == pick and Phases._discard_from_hand(pk, pick) ~= nil then
                        if Legacies and Legacies._mirror_hand_discard and Bridge then
                            local ok_m, err_m = pcall(Legacies._mirror_hand_discard, pk, pick, "Demand Spell")
                            if not ok_m and printToAll then
                                printToAll(
                                    "[Demand Spell] physical discard failed: " .. tostring(err_m),
                                    { r = 1, g = 0.3, b = 0.3 }
                                )
                            end
                        end
                        say(
                            "[Demand Spell] "
                                .. _seat_word(pk)
                                .. " discards "
                                .. pick
                                .. ": "
                                .. a_name
                                .. "'s attack deals no extra damage."
                        )
                        deal(0)
                        return
                    end
                end
            end
            declined(nil)
        end,
    })
end

-- Demand Spell N (S205): a melee attack; the defender's owner answers between
-- the roll and the damage (APSkills.demand_spell_ask), N the level.
_skill_resolvers["demand_spell"] = function(def, unit_id, level, targets, callback)
    local target_id = targets[1]
    if not _q1_target_ok(unit_id, "Demand Spell", def, target_id) then
        callback({ valid = false, reason = "no valid target" })
        return
    end
    local n = tonumber(level) or 0
    _run_skill_attack(unit_id, target_id, "melee", {
        reason = "demand_spell",
        bonus = 0,
        before_damage = function(result, deal)
            APSkills.demand_spell_ask(unit_id, target_id, n, result, deal)
        end,
    }, callback)
end

-- Overrun: a MOVE (OV-a) whose path passes over units and husks; 2 damage to
-- each unit passed over (OV-b). The granted-move emitter shape
-- (Actions.execute_granted_move): free hits, a push interrupts, the write,
-- on_move_resolved with continuations, the Overwatch yield, a one-shot tail.
_skill_resolvers["overrun"] = function(def, unit_id, _level, targets, callback)
    local dest = targets[1]
    local ok, why, path = _overrun_ok(unit_id, dest)
    if not ok then
        callback({ valid = false, reason = why })
        return
    end
    local px, py, pz = Movement.finite_xyz(dest)
    dest = { px, py, pz }

    if Engagement.update then
        Engagement.update()
    end
    local rets = Engagement.check_retaliation(unit_id, "move").retaliators
    local pre = Movement.copy_xyz(State.units[unit_id].position)

    local function after_hits()
        local unit = State.units[unit_id]
        local cx, _, cz = Movement.xyz(unit.position)
        if math.abs(cx - pre[1]) > 0.001 or math.abs(cz - pre[3]) > 0.001 then
            -- OV-b: a push by a free hit interrupts the move -- no move, no damage.
            if printToAll then
                printToAll("Overrun interrupted: the free hit pushed the unit", { r = 1, g = 0.7, b = 0.4 })
            end
            callback({ valid = true, interrupted = true })
            return
        end
        local origin = Movement.copy_xyz(unit.position)
        -- OV-b: every unit whose base the swept base overlaps, nearest first --
        -- along the witness path (S80 F1: a curve passes over what IT
        -- overlaps, not what the chord would have).
        local passed_ids = _overrun_passed(unit_id, path)

        unit.position = Movement.copy_xyz(dest)
        -- S80 (CP-i): the standee follows the witness path.
        if Bridge and Bridge.move_standee_along then
            Bridge.move_standee_along(unit.guid, dest, path)
        else
            local obj = getObjectFromGUID(unit.guid)
            if obj then
                obj.setPositionSmooth(dest)
            end
        end

        local result = { valid = true, passed_over = passed_ids }
        local function move_resolved()
            -- A defeat the pass-over damage caused may have taken the mover
            -- with it (an on-defeat blast): its move has nothing left to
            -- resolve.
            if not State.units[unit_id] then
                callback(result)
                return
            end
            local payload = {
                unit_id = unit_id,
                origin = origin,
                destination = Movement.copy_xyz(dest),
                traversal = "base",
                -- S80 F1 (CP-g): where the base went -- the Hazardous handler
                -- judges a curved run on its segments.
                path = path,
                skill_name = "Overrun",
                continuations = {},
            }
            local tail_ran = false
            local function tail()
                if tail_ran then
                    return
                end
                tail_ran = true
                local function finish()
                    callback(result)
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
            Events.fire("on_move_resolved", payload)
            if Engagement and Engagement.update then
                Engagement.update()
            end
            if Phases and Phases._yield_keep_outer and Phases._yield_keep_outer(drain_then_tail) then
                return
            end
            drain_then_tail()
        end

        -- S76 F2 (ruling OV-b'): the passing already happened, so its damage
        -- lands BEFORE on_move_resolved fires -- an Overwatch shot that kills
        -- the mover (a hand-off that drops this resolver's tail) can no longer
        -- take the passed units' 2 with it. Nearest first (OV-b).
        Combat.apply_damage_seq(passed_ids, def.pass_damage, {
            source = "skill",
            skill_name = "Overrun",
            source_unit_id = unit_id,
        }, unit_id, move_resolved)
    end

    local function step(i)
        if i > #rets then
            after_hits()
            return
        end
        Combat.resolve_retaliation(rets[i], unit_id, function()
            if not State.units[unit_id] then
                callback({ valid = true, cancelled = true, reason = "unit defeated by retaliation" })
                return
            end
            step(i + 1)
        end, "free_hit")
    end
    step(1)
end

-- Relocate: a Place within 12in (RL-a; the free hits already resolved in
-- use_skill), then 2 damage to each OTHER unit nearby the new spot (RL-b).
_skill_resolvers["relocate"] = function(def, unit_id, _level, targets, callback)
    local dest = targets[1]
    local ok, why = _relocate_ok(unit_id, def, dest)
    if not ok then
        callback({ valid = false, reason = why })
        return
    end
    local px, py, pz = Movement.finite_xyz(dest)
    dest = { px, py, pz }
    -- Measured against the base AT the new point, before the Place (a lethal
    -- Hazardous landing must not cancel the blast's geometry).
    local radius = Movement.base_radius_of(State.units[unit_id])
    local victims = {}
    for uid in pairs(State.units) do
        if uid ~= unit_id and Movement.is_within_position(uid, dest, _NEARBY_INCHES, radius) then
            table.insert(victims, uid)
        end
    end
    table.sort(victims)
    -- S205: its own place (Heavy on the bearer does not stop it).
    local res = Movement.teleport_unit(unit_id, dest, { by = State.units[unit_id] and State.units[unit_id].owner })
    if not res or not res.moved then
        callback({ valid = false, reason = (res and res.reason) or "no valid destination" })
        return
    end
    Combat.apply_damage_seq(
        victims,
        def.nearby_damage,
        {
            source = "skill",
            skill_name = "Relocate",
            source_unit_id = unit_id,
        },
        unit_id,
        function()
            callback({ valid = true, damaged = victims })
        end
    )
end

---S202: Tremor's victims -- every other unit nearby `unit_id` (rulebook:
---within 1" and in line of effect, Movement.is_nearby), allies included,
---sorted by id. Read by the resolver, the bot and the agent view.
---@param unit_id string
---@return string[]
function APSkills.tremor_victims(unit_id)
    local out = {}
    if not State.units[unit_id] then
        return out
    end
    for uid in pairs(State.units) do
        if uid ~= unit_id and Movement.is_nearby(unit_id, uid) then
            out[#out + 1] = uid
        end
    end
    table.sort(out)
    return out
end

-- Tremor (S202): `level` damage to each other unit nearby, dealt by the unit
-- (`source_unit_id`, the Relocate shape: Relentless reads it, the unit is the
-- killer), one victim at a time in its owner's order (the Cataclysmic Blast
-- pick, Spells._damage_in_caster_order: asked while two or more remain); THEN
-- each victim still on the table is pushed `def.push` inches straight away
-- from where the unit stood, the farthest first (Heartstab Blast's order, so
-- an outer victim clears the way for an inner one). A victim defeated by the
-- damage is gone and is not pushed.
_skill_resolvers["tremor"] = function(def, unit_id, level, _targets, callback)
    local unit = State.units[unit_id]
    if not unit then
        callback({ valid = false, reason = "unit not found" })
        return
    end
    local ox, oy, oz = Movement.finite_xyz(unit.position)
    local origin = { ox, oy, oz }
    -- S205: the side whose effect pushes, read now (the unit may fall to a
    -- retaliation-free tick before the pushes; its owner does not change).
    local by = unit.owner
    local victims = APSkills.tremor_victims(unit_id)
    local amount = tonumber(level) or 1
    -- Playtest fix (J): one chat line for the use, as other abilities have ("[Graft] ...", "uses Rushdown"); the
    -- damage itself stays in the game log, as every non-attack damage does. A Tremor with nobody nearby says so
    -- (its AP is spent: the card text has no condition).
    do
        local names = {}
        for _, uid in ipairs(victims) do
            names[#names + 1] = tostring(State.units[uid] and State.units[uid].card_name or uid)
        end
        local line = "[Tremor] " .. tostring(unit.card_name or unit_id)
        if #names == 0 then
            line = line .. ": no other unit is nearby -- nothing is damaged or pushed."
        else
            line = line
                .. " deals "
                .. amount
                .. " damage to each other unit nearby and pushes the survivors "
                .. tostring(def.push or 2)
                .. '": '
                .. table.concat(names, ", ")
                .. "."
        end
        if printToAll then
            printToAll(line, { r = 0.8, g = 0.8, b = 0.5 })
        end
        if GameLog and GameLog.note then
            GameLog.note(line)
        end
    end
    local ctx = { source = "skill", skill_name = "Tremor", source_unit_id = unit_id }
    local function pushes()
        local left = {}
        for _, uid in ipairs(victims) do
            if State.units[uid] then
                left[#left + 1] = uid
            end
        end
        local function dist(uid)
            local p = State.units[uid].position
            return Movement.distance(origin, p)
        end
        table.sort(left, function(a, b)
            local da, db = dist(a), dist(b)
            if da ~= db then
                return da > db
            end
            return a < b
        end)
        for _, uid in ipairs(left) do
            if State.units[uid] then
                Movement.force_push(uid, origin, def.push or 2, { by = by })
            end
        end
        callback({ valid = true, damaged = victims, pushed = left })
    end
    Spells._damage_in_caster_order(unit.owner, unit.card_name, victims, amount, ctx, pushes, {
        killer_id = unit_id,
        label = "Tremor",
        order_pick = { source = "Tremor", damage = amount },
    })
end

-- Soul Tithe: 1..3 damage to another owned ally within 6in; echo = the health
-- it actually lost (ST-a). Killing it is allowed.
_skill_resolvers["soul_tithe"] = function(def, unit_id, _level, targets, callback)
    local ally_id = targets[1]
    local amount = targets[2]
    if not _q1_target_ok(unit_id, "Soul Tithe", def, ally_id) then
        callback({ valid = false, reason = "not another ally within " .. tostring(def.range) .. " inches" })
        return
    end
    if type(amount) ~= "number" or amount ~= math.floor(amount) or amount < 1 or amount > def.max_damage then
        callback({ valid = false, reason = "invalid damage amount" })
        return
    end
    local owner = State.units[unit_id].owner
    local before = State.units[ally_id].health or 0
    Combat.apply_damage(ally_id, amount, {
        source = "skill",
        skill_name = "Soul Tithe",
        source_unit_id = unit_id,
    }, function()
        local ally = State.units[ally_id]
        local after = ally and math.max(0, ally.health or 0) or 0
        local suffered = math.max(0, before - after)
        if suffered > 0 and State.players[owner] then
            State.players[owner].echo = State.players[owner].echo + suffered
        end
        local function done()
            callback({ valid = true, suffered = suffered })
        end
        if State.units[ally_id] and Combat.check_defeat(ally_id) then
            Combat.process_defeat(ally_id, unit_id, done)
        else
            done()
        end
    end)
end

-- =========================================================
-- Execution
-- =========================================================

---Use an AP-cost skill. Spends AP, handles retaliation, resolves effect.
---@param unit_id string
---@param skill_name string
---@param targets string[] Target unit IDs (or mixed data)
---@param callback function|nil Called with (result_table)
function APSkills.use_skill(unit_id, skill_name, targets, callback)
    targets = targets or {}
    callback = callback or function() end

    local check = APSkills.can_use_skill(unit_id, skill_name)
    if not check.valid then
        callback({ valid = false, reason = check.reason })
        return
    end

    local def = APSkills.DEFINITIONS[skill_name]
    local level = check.level

    -- S201: a charge skill has no resolver of its own; it is performed by the
    -- charge door (Phases._action_charge_skill). Refused here before any AP is
    -- spent, so a direct call can never pay 2 AP for nothing.
    if def.charge then
        callback({ valid = false, reason = skill_name .. " is performed as a charge" })
        return
    end

    -- S50 CA-10 (ruling R-S50-1): a skill does NOT push an undo snapshot --
    -- only a move is undoable. A RESOLVED skill (any result but valid == false)
    -- drops a prior move's undo point in the refund wrapper below: a skill whose
    -- serialized footprint happens to equal a move's (Teleport writes only the
    -- position + AP; a Curse / Pray that reaches nobody writes only AP) would
    -- otherwise pass State.undo_is_clean and stay undoable. A REFUSED skill
    -- (AP refunded) keeps the move's point.

    -- Spend AP
    local ok, reason = Actions.spend_ap(def.ap_cost)
    if not ok then
        callback({ valid = false, reason = reason })
        return
    end

    -- Auto-refund AP if the resolver rejects (e.g. Reforge rank mismatch).
    -- The skill action didn't actually take effect, so the AP must come
    -- back so the player can try a different target / item / etc. without
    -- losing turn economy. `cancelled=true` results (e.g. unit killed by
    -- the provokes_retaliation free hit before the resolver ran) are
    -- treated as "the skill DID fire, just with a null payoff" and do
    -- NOT refund — matches how a missed melee attack doesn't refund AP.
    local original_callback = callback
    callback = function(result)
        if result and result.valid == false and def.ap_cost and def.ap_cost > 0 then
            if State.current_activation then
                State.current_activation.ap = State.current_activation.ap + def.ap_cost
                if UI_Engine and UI_Engine.update then
                    UI_Engine.update()
                end
            end
        end
        -- R-S50-1: the skill happened, so the move before it is no longer
        -- undoable. BEFORE original_callback -- it raises the action menu, whose
        -- inline revalidate would otherwise paint "Undo Last" first.
        if not (result and result.valid == false) then
            State.clear_undo()
        end
        original_callback(result)
    end

    -- Track once-per-ally targeting
    if def.once_per_ally and targets[1] then
        if not State.current_activation.skill_usage[skill_name] then
            State.current_activation.skill_usage[skill_name] = { targeted_allies = {} }
        end
        State.current_activation.skill_usage[skill_name].targeted_allies[targets[1]] = true
    end

    -- Fire skill used event
    Events.fire("on_skill_used", {
        unit_id = unit_id,
        skill_name = skill_name,
        level = level,
        targets = targets,
    })

    -- Resolve effect (possibly with retaliation first)
    local resolver = _skill_resolvers[def.effect]
    if not resolver then
        callback({ valid = true })
        return
    end

    if def.provokes_retaliation then
        -- Handle retaliation before resolution. Refresh engaged pairs first so
        -- a stale set doesn't silently drop retaliators (the move path's
        -- reason, phases.lua _action_move). S52 CA-25: "skill" is now in
        -- engagement.lua's _retaliation_actions, so this chain -- and the
        -- caster-killed `cancelled` arm below -- is live for the first time.
        if Engagement.update then
            Engagement.update()
        end
        local ret_check = Engagement.check_retaliation(unit_id, "skill")
        local retaliators = ret_check.retaliators

        local function resolve_retaliations(index, after_fn)
            if index > #retaliators then
                after_fn()
                return
            end
            -- Skills with provokes_retaliation provoke an engagement-leaving
            -- free hit, not a skill-driven retaliation.
            Combat.resolve_retaliation(retaliators[index], unit_id, function()
                if not State.units[unit_id] then
                    callback({ valid = true, cancelled = true, reason = "unit defeated by retaliation" })
                    return
                end
                resolve_retaliations(index + 1, after_fn)
            end, "free_hit")
        end

        resolve_retaliations(1, function()
            resolver(def, unit_id, level, targets, callback)
        end)
    else
        resolver(def, unit_id, level, targets, callback)
    end
end

-- Phase 2H-53: target_filters that drive a bespoke picker (position drop,
-- discard-spell list, reforge item+confirm, S24 Stage 7's necromancy /
-- call_spellbound card pickers). These are NOT offered inside a granted-AP
-- sub-activation (Adrenaline / Unstoppable Rush) in v1. This file is the ONE
-- owner of the grant exclusion (S50 CA-11): phases.lua and actions.lua ask
-- APSkills.grant_refusal below instead of keeping their own copy.
local _GRANT_EXOTIC_TARGET = {
    position = true,
    discard_spell = true,
    reforge = true,
    necromancy = true,
    call_spellbound = true,
    -- NOT spirit_ally_and_enemy. S50 V17 added it here on the premise that the
    -- granted picker is single-select; that premise was false -- the granted
    -- picker runs the same multi-target accumulator as the normal one -- and
    -- since S50 W1 Spirit Master declares multi_target { max 2, min 2,
    -- distinct }, so it needs no picker of its own and is grantable.
}
-- Effects excluded from grants because they misbehave when fired by a
-- non-active ally: spell_focus buffs the ACTIVE unit's next spell, and
-- battle_cry would push another granted_actions entry (grant-from-a-grant).
local _GRANT_EXCLUDE_EFFECT = {
    spell_focus = true,
    battle_cry = true,
}

---Why a skill may NOT be used inside a granted-AP sub-activation (Adrenaline /
---Unstoppable Rush), or nil when it may. The single owner of the grant
---exclusion (S50 CA-11): the offer (get_grantable_skills), the phases answer
---side (Phases._run_granted_ap_action) and the Actions door
---(Actions.execute_granted_ap_action) all filter through it, so what is hidden
---from the offer is also refused on answer. Unit-independent: whether the unit
---HAS the skill is the caller's check (EffectRegistry.has_skill).
---Each term returns its own reason (stable substrings pinned by
---spec/s50_ca11_ca12_spec.lua).
---TWO REASON VOCABULARIES for the budget term: the Actions door passes
---math.huge here and reports an over-budget skill with its own
---"sub-action cost exceeds AP budget", so at budget 1 a 2-AP picker skill reads
---"needs a picker" at the door and "over budget" on the phases answer. Key on
---valid == false, never on reason substrings.
---S133: `grant` (optional) is the granted_actions entry. A LAST WAIL grant
---(`grant.last_wail`, effects/legacies.lua) is the dying Spirit's OWN
---sub-activation (Actions.begin_sub_activation makes it State.current_activation),
---so the two terms whose reason is "writes the ACTIVE unit's activation" --
---cap_per_level (Curse / Pray) and spell_focus -- write the right activation
---there and are lifted. July 2026 FAQ, IHRENIV: "Q: When a Spirit I own is
---defeated, can it perform an ability that costs AP through its Last Wail
---action? A: Yes." SKILL_DB "Last Wail": "... you may have it perform an action
---that costs up to 2 AP." The picker terms and battle_cry stay (not built: the
---granted loop has no picker for them, and a Battle Cry grant would be pushed
---onto a sub-activation that is discarded at the Wail's end).
---@param def table|nil An APSkills.DEFINITIONS entry (nil = unknown skill)
---@param ap_budget number The grant's remaining AP budget
---@param grant table|nil S133: the granted_actions entry
---@return string|nil reason nil when the skill may be used inside the grant
function APSkills.grant_refusal(def, ap_budget, grant)
    local last_wail = type(grant) == "table" and grant.last_wail == true
    if def == nil then
        return "unknown skill"
    end
    if (def.ap_cost or 0) > (ap_budget or 0) then
        return "over budget"
    end
    if def.target_filter ~= nil and _GRANT_EXOTIC_TARGET[def.target_filter] then
        return "needs a picker, not available inside a granted action"
    end
    -- S76 Q1 (ruling GR-a): a multi-slot walk (Fervor, Soul Tithe) is a
    -- bespoke picker too -- the granted picker is a unit picker only.
    if def.slots ~= nil then
        return "needs a picker, not available inside a granted action"
    end
    -- S201: a charge skill (Rushdown) runs through the active unit's charge
    -- door (its drag, its AP and its extra attack banked on the activation);
    -- the granted loop has its own charge and no such door.
    if def.charge then
        return "performs a charge, not available inside a granted action"
    end
    if def.effect ~= nil and _GRANT_EXCLUDE_EFFECT[def.effect] and not (last_wail and def.effect == "spell_focus") then
        return "excluded from grants"
    end
    if def.cap_per_level and not last_wail then
        return "has a per-level cap, not available inside a granted action"
    end
    return nil
end

---Use an AP-cost skill inside a granted-AP sub-activation (Adrenaline /
---Unstoppable Rush). Mirrors use_skill's tail but budget-scoped: it does NOT
---debit AP (the caller, Actions.execute_granted_ap_action, already debited
---from entry.ap_budget) and never touches State.current_activation.ap — the
---active unit keeps its AP (2H-51 invariant). On a resolver rejection
---(valid=false) it refunds the cost back to entry.ap_budget and clears
---entry.consumed so the player can pick again; a cancelled=true result (caster
---died to the provokes_retaliation free hit) does NOT refund.
---@param unit_id string The granted ally
---@param skill_name string
---@param targets table Target unit IDs (or mixed data)
---@param entry table The granted_actions entry { unit_id, action="ap_action", ap_budget, consumed }
---@param callback function|nil Called with (result_table)
function APSkills.use_skill_from_grant(unit_id, skill_name, targets, entry, callback)
    targets = targets or {}
    callback = callback or function() end

    local def = APSkills.DEFINITIONS[skill_name]
    if not def then
        callback({ valid = false, reason = "unknown skill" })
        return
    end
    -- S208: Speak no Evil's chosen enemy (the granted list already drops it).
    if Spells and Spells.action_abilities_banned and Spells.action_abilities_banned(unit_id) then
        callback({ valid = false, reason = Spells.SPEAK_NO_EVIL_ABILITY_REASON })
        return
    end
    -- S222 fix round (R3): a unit under Lobotomy uses no ability, a LENT one included (Arcane Mirroring, Graft: an
    -- ability it would gain during the loss is lost too).
    if EffectRegistry.abilities_lost(unit_id) then
        callback({ valid = false, reason = EffectRegistry.LOBOTOMY_REASON })
        return
    end
    -- S57 / CA-39: a LENT skill (Arcane Mirroring, R-S57-1 §3) -- the grant
    -- entry names the skill and the level the enemy used, and the ally's own
    -- skills are not consulted for that name. Second of the two gates on this
    -- path (Actions.execute_granted_ap_action is the first).
    local lent = entry and entry.lent_skill
    local level
    if type(lent) == "table" and lent.name == skill_name then
        level = lent.level or 1
    else
        level = EffectRegistry.has_skill(unit_id, skill_name)
    end
    if not level then
        callback({ valid = false, reason = "unit lacks skill" })
        return
    end

    -- S50 CA-10 (ruling R-S50-1): no undo snapshot -- only a move is undoable,
    -- and a RESOLVED skill drops a prior move's undo point in the wrapper below
    -- (see APSkills.use_skill).

    -- Refund the cost to the grant's budget if the resolver rejects (same
    -- rule as use_skill, but scoped to entry.ap_budget — never
    -- current_activation.ap). cancelled=true (caster killed by the
    -- provokes_retaliation free hit before the resolver ran) is treated as
    -- "the skill DID fire, just with a null payoff" and does NOT refund.
    local original_callback = callback
    callback = function(result)
        if result and result.valid == false and def.ap_cost and def.ap_cost > 0 then
            entry.ap_budget = (entry.ap_budget or 0) + def.ap_cost
            entry.consumed = false
            if UI_Engine and UI_Engine.update then
                UI_Engine.update()
            end
        end
        -- R-S50-1: as in use_skill -- BEFORE original_callback re-raises a menu.
        if not (result and result.valid == false) then
            State.clear_undo()
        end
        original_callback(result)
    end

    -- Fire skill used event (no once_per_ally write — that tracks the ACTIVE
    -- unit's per-activation cap, which a granted ally must not touch).
    Events.fire("on_skill_used", {
        unit_id = unit_id,
        skill_name = skill_name,
        level = level,
        targets = targets,
    })

    -- Resolve effect (possibly with retaliation first).
    local resolver = _skill_resolvers[def.effect]
    if not resolver then
        callback({ valid = true })
        return
    end

    if def.provokes_retaliation then
        -- Same refresh as use_skill (S52 CA-25).
        if Engagement.update then
            Engagement.update()
        end
        local ret_check = Engagement.check_retaliation(unit_id, "skill")
        local retaliators = ret_check.retaliators

        local function resolve_retaliations(index, after_fn)
            if index > #retaliators then
                after_fn()
                return
            end
            Combat.resolve_retaliation(retaliators[index], unit_id, function()
                if not State.units[unit_id] then
                    callback({ valid = true, cancelled = true, reason = "unit defeated by retaliation" })
                    return
                end
                resolve_retaliations(index + 1, after_fn)
            end, "free_hit")
        end

        resolve_retaliations(1, function()
            resolver(def, unit_id, level, targets, callback)
        end)
    else
        resolver(def, unit_id, level, targets, callback)
    end
end

---Get the AP-cost skills a unit could use inside a granted-AP sub-activation
---for the given budget. Cannot reuse get_available_skills — that gates on the
---active-unit + active-AP via can_use_skill. Filters through
---APSkills.grant_refusal: over budget, exotic-picker skills (Teleport / Spell
---Recall / Reforge / Necromancy / Call Spellbound), spell_focus / battle_cry
---(mis-behave as grants), and cap_per_level (Curse/Pray, whose resolvers
---self-write the ACTIVE unit's per-activation cap). Unit-target skills,
---including the multi-target ones (Onslaught, Sweep, and Spirit Master's
---proxy + enemy pair since S50 W1), ARE offered: the granted picker runs the
---same accumulator as the normal one.
---@param unit_id string
---@param ap_budget number Remaining sub-activation budget
---@param grant table|nil S133: the granted_actions entry (see grant_refusal)
---@return table[] Array of {skill_name, level, ap_cost} sorted by name
function APSkills.get_grantable_skills(unit_id, ap_budget, grant)
    local result = {}
    -- S208: Speak no Evil's chosen enemy uses no action ability, granted AP included.
    if Spells and Spells.action_abilities_banned and Spells.action_abilities_banned(unit_id) then
        return result
    end
    for skill_name, def in pairs(APSkills.DEFINITIONS) do
        local level = EffectRegistry.has_skill(unit_id, skill_name)
        if level and APSkills.grant_refusal(def, ap_budget, grant) == nil then
            table.insert(result, {
                skill_name = skill_name,
                level = level,
                ap_cost = def.ap_cost,
            })
        end
    end
    table.sort(result, function(a, b)
        return a.skill_name < b.skill_name
    end)
    return result
end

---Get available AP-cost skills for a unit.
---@param unit_id string
---@return table[] Array of {skill_name, level, ap_cost}
function APSkills.get_available_skills(unit_id)
    local result = {}
    for skill_name, def in pairs(APSkills.DEFINITIONS) do
        local check = APSkills.can_use_skill(unit_id, skill_name)
        if check.valid then
            table.insert(result, {
                skill_name = skill_name,
                level = check.level,
                ap_cost = def.ap_cost,
            })
        end
    end
    table.sort(result, function(a, b)
        return a.skill_name < b.skill_name
    end)
    return result
end

-- =========================================================
-- Reset (for testing)
-- =========================================================

function APSkills.reset()
    -- No persistent state; skill_usage is in State.current_activation
end
