-- S208 (Nar'Tak stages 11 and 12): the Nar'Tak deck's four spells. Loaded after
-- effects/spells.lua, effects/spells_swift.lua and the two pack files
-- (lua/_build_order.txt). Each definition here is the card's ONLY definition in
-- Spells.DEFINITIONS; the resolvers go into the shared dispatch tables.
--
--   Warana (channel, basic, 2): "During this activation, an ally's next attack
--     deals 2 extra damage. Harvest 2: ..." -- Rites of Might's text and
--     mechanism: a chosen ally (filter "allies"), a one-shot on the attack's
--     `bonus_damage` read (every result; a preview reports it and leaves it
--     up), gone at the end of the activation. Harvest 2 is the definition's
--     `harvest` (stage 7, Spells.harvest_level).
--   Break the Striga (channel, basic, 2): "... deals X extra damage, where X is
--     the number of spells in the discard pile of the defender's owner." The
--     same latch; X is read AT THE ATTACK from the read's `defender_id`
--     (NartakSpells.striga_x): the channel and swift cards in that pile then.
--   Ritual of the Bloodfruit (swift, elite, 3): "Until the end of this
--     activation, an ally gets +1 POW, +2 SPD, and +3 ACC." Three
--     `damage_and_buff` records named after the spell (Raptor's Lift's shape),
--     on an ally the caster owns.
--   Speak no Evil (swift, elite, 3): "Choose an enemy that is being activated.
--     During this activation, that enemy cannot use action abilities and spells
--     cannot be played." Curse of Lethargy's window (enemy_activation_start);
--     the resolver writes the ban onto the activation. The gates that read it
--     are in the shared predicates (Spells.spell_ban, effects/spells.lua).
--
-- Rulings: docs/decisions.md ("Nar'Tak stage 11" / "stage 12").

NartakSpells = {}

NartakSpells.WARANA = "Warana"
NartakSpells.STRIGA = "Break the Striga"
NartakSpells.RITUAL = "Ritual of the Bloodfruit"
NartakSpells.SPEAK = "Speak no Evil"

-- Warana's printed bonus.
NartakSpells.WARANA_BONUS = 2
-- Ritual of the Bloodfruit's three bonuses, by engine stat name (POW is
-- `pow_mod`: the modifier on every damaging result, Combat.resolve_attack).
NartakSpells.RITUAL_BUFFS = {
    { stat = "pow_mod", value = 1 },
    { stat = "spd", value = 2 },
    { stat = "acc", value = 3 },
}

---Break the Striga's X against `defender_id`: the spell cards (channel or
---swift, CARD_DB) in the discard pile of the defender's owner -- the true owner
---of an enemy controlled through Entrap the Mind. Banished cards are not in the
---discard pile. `seat` (fix round F3): the defender's owner when there is no
---unit to read it from (the bot's hypothetical defender, PP.hyp_profile's
---`defender_owner`). 0 for an unknown defender with no seat.
---@param defender_id string|nil
---@param seat string|nil
---@return integer
function NartakSpells.striga_x(defender_id, seat)
    local unit = defender_id and State.units[defender_id]
    local owner = unit and (unit._entrapped_true_owner or unit.owner) or seat
    if not owner then
        return 0
    end
    local p = State.players and State.players[owner]
    local n = 0
    for _, c in ipairs((p and p.discard) or {}) do
        local card = CARD_DB and CARD_DB[c]
        if card and (card.card_type == "channel" or card.card_type == "swift") then
            n = n + 1
        end
    end
    return n
end

-- S208 fix round (F4): the activation-effect kind each buff spell arms.
NartakSpells.BONUS_KIND = {
    [NartakSpells.WARANA] = "warana",
    [NartakSpells.STRIGA] = "break_the_striga",
    [NartakSpells.RITUAL] = "damage_and_buff",
}

---S208 fix round (F4): does `uid` hold `card`'s bonus now -- Warana's or Break
---the Striga's latch unspent, Ritual's buffs this activation? Same-name bonuses
---apply once, so a second cast on that unit adds nothing (it stays legal).
---@param card string
---@param uid string|nil
---@return boolean
function NartakSpells.bonus_held(card, uid)
    local kind = NartakSpells.BONUS_KIND[card]
    if not (kind and uid) then
        return false
    end
    for _, r in ipairs(State.activation_spell_effects or {}) do
        local d = type(r) == "table" and r.data
        if r.kind == kind and type(d) == "table" and d.target_id == uid then
            if kind == "damage_and_buff" then
                if d.spell_name == card then
                    return true
                end
            elseif not d.used then
                return true
            end
        end
    end
    return false
end

---S208 fix round (F4): the words for a second cast on a unit holding the bonus.
---@param card string
---@return string
function NartakSpells.held_words(card)
    return "already has " .. card .. "'s bonus: a second cast adds nothing"
end

---S208 fix round (F4): say in chat that `uid` already holds `card`'s bonus (a
---second cast adds nothing; it still resolves). Called before the new record.
---@param card string
---@param uid string
local function _say_if_held(card, uid)
    if printToAll and NartakSpells.bonus_held(card, uid) then
        local u = State.units[uid]
        printToAll("[" .. card .. "] " .. tostring(u and u.card_name or uid) .. " " .. NartakSpells.held_words(card))
    end
end

-- =========================================================
-- Definitions
-- =========================================================

Spells.DEFINITIONS[NartakSpells.WARANA] = {
    spell_type = "channel",
    echo_cost = 2,
    effect = "warana",
    target_filter = "allies",
    harvest = 2,
}

Spells.DEFINITIONS[NartakSpells.STRIGA] = {
    spell_type = "channel",
    echo_cost = 2,
    effect = "break_the_striga",
    target_filter = "allies",
}

Spells.DEFINITIONS[NartakSpells.RITUAL] = {
    spell_type = "swift",
    echo_cost = 3,
    effect = "ritual_of_the_bloodfruit",
    target_filter = "allies",
}

Spells.DEFINITIONS[NartakSpells.SPEAK] = {
    spell_type = "swift",
    echo_cost = 3,
    effect = "speak_no_evil",
    timing = { window = "enemy_activation_start" },
}

-- =========================================================
-- Warana / Break the Striga: the next-attack latch
-- =========================================================

---The shared builder: on the target's `bonus_damage` read, contribute
---`amount(payload)` under `name` (by name: two casts of one spell on one ally
---apply once, the Forced March ruling; different spells stack), then spend the
---latch unless the read is a preview. The latch is on the record, read through
---Spells._live_effect_record (a save between the spend and the activation end
---writes it spent).
local function _latch_builder(name, amount)
    return function(rec)
        local target_id = rec.data.target_id
        Events.on("on_compute_stat", function(payload)
            if payload.unit_id ~= target_id or payload.stat_name ~= "bonus_damage" then
                return
            end
            local d = Spells._live_effect_record(rec).data
            if d.used then
                return
            end
            StatMods.contribute(payload, name, amount(payload, d))
            if not (payload.context and payload.context.preview) then
                d.used = true
            end
        end, {
            source_id = rec.sid,
            priority = 3,
        })
    end
end

Spells._effect_base_sid["warana"] = function(d)
    return "spell:warana:" .. tostring(d.target_id)
end
Spells._effect_builders["warana"] = _latch_builder(NartakSpells.WARANA, function()
    return NartakSpells.WARANA_BONUS
end)

Spells._effect_base_sid["break_the_striga"] = function(d)
    return "spell:break_the_striga:" .. tostring(d.target_id)
end
Spells._effect_builders["break_the_striga"] = _latch_builder(NartakSpells.STRIGA, function(payload)
    local ctx = payload.context
    if type(ctx) ~= "table" then
        return 0
    end
    return NartakSpells.striga_x(ctx.defender_id, ctx.defender_owner)
end)

Spells._resolvers["warana"] = function(_def, targets)
    local uid = targets and targets[1]
    if type(uid) ~= "string" or not State.units[uid] then
        return
    end
    _say_if_held(NartakSpells.WARANA, uid)
    Spells.arm_activation_effect("warana", { target_id = uid, used = false })
end

Spells._resolvers["break_the_striga"] = function(_def, targets)
    local uid = targets and targets[1]
    if type(uid) ~= "string" or not State.units[uid] then
        return
    end
    _say_if_held(NartakSpells.STRIGA, uid)
    Spells.arm_activation_effect("break_the_striga", { target_id = uid, used = false })
end

-- =========================================================
-- Ritual of the Bloodfruit
-- =========================================================

-- A swift with no `_swift_resolvers` entry: the swift wrapper falls through to
-- the channel dispatch (Brutal Outburst's route), so the resolver lives here.
Spells._resolvers["ritual_of_the_bloodfruit"] = function(_def, targets, player_key)
    local uid = targets and targets[1]
    local unit = type(uid) == "string" and State.units[uid] or nil
    if not unit or unit.owner ~= player_key then
        return
    end
    _say_if_held(NartakSpells.RITUAL, uid)
    for _, b in ipairs(NartakSpells.RITUAL_BUFFS) do
        Spells.arm_activation_effect("damage_and_buff", {
            target_id = uid,
            buff_stat = b.stat,
            buff_value = b.value,
            spell_name = NartakSpells.RITUAL,
        })
    end
end

-- =========================================================
-- Speak no Evil
-- =========================================================

-- The enemy being activated is the current activation's unit (the window is
-- enemy_activation_start, so it is the caster's enemy by construction; checked
-- again here). Spell Immunity: the unit is affected without a target slot, so
-- spells_swift.lua's _ATTACKER_IMMUNE_EFFECTS / _affected_unit list this effect
-- -- an ignoring enemy voids the whole spell (no ban at all).
SpellsSwift._swift_resolvers["speak_no_evil"] = function(_def, _targets, player_key)
    local act = State.current_activation
    if type(act) ~= "table" then
        return
    end
    local unit = State.units[act.unit_id]
    if not unit or unit.owner == player_key then
        return
    end
    act.speak_no_evil = { unit_id = act.unit_id, by = player_key }
    if printToAll then
        printToAll(
            "[Speak no Evil] "
                .. tostring(unit.card_name or act.unit_id)
                .. " cannot use action abilities, and no spell can be played, this activation.",
            { r = 0.8, g = 0.6, b = 1 }
        )
    end
end
