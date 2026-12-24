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
--   For Hate's Sake (channel, unique, 3; S209, stage 13): "An ally performs an
--     attack. If an opponent played a channel this activation, this spell gains
--     Quicken and an ally may perform an attack or charge against the active
--     enemy instead." The base mode is Valorous Command's granted attack. The
--     Quicken condition `opponent_channel_played` reads the per-seat
--     `channels_played_by` record (Spells.mark_channel_played). Quickened with
--     an active ENEMY, the grant is ONE action out of both modes -- an attack on
--     any enemy, or an attack or charge against the active enemy: an ap_action
--     entry flagged `attack_or_charge` (no move, no skill, no shift) whose charge
--     is fixed on `charge_target_id` (Phases._granted_charge_shift_offer and the
--     Actions door read both).
--   Triumph Over Weakness (channel, unique, 3; S209, stage 14): "Defeat an ally
--     you own. You may deploy another unit that costs up to its cost plus 3 in
--     its place without spending echo. The deployed unit equips any attachments
--     the defeated unit had." Decree of Valcaris' two slots (an owned ally, the
--     Seeker included -- S224 fix round; an optional card from the hand); the
--     defeat is Combat.process_defeat's
--     async arm with the replacement as its first successor (opts.successor),
--     deployed through ConvokeFallen.deploy_in_place (Convoke Fallen's point and
--     kit rules), refreshed.
--
-- Rulings: docs/decisions.md ("Nar'Tak stage 11" / "stage 12" / "stage 13" /
-- "stage 14").

NartakSpells = {}

NartakSpells.WARANA = "Warana"
NartakSpells.STRIGA = "Break the Striga"
NartakSpells.RITUAL = "Ritual of the Bloodfruit"
NartakSpells.SPEAK = "Speak no Evil"
NartakSpells.HATES_SAKE = "For Hate's Sake"
NartakSpells.TRIUMPH = "Triumph Over Weakness"

-- Triumph Over Weakness: "costs up to its cost plus 3".
NartakSpells.TRIUMPH_MARGIN = 3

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
---writes it spent). S257 (owner ruling 2026-12-16): a Spell Immune defender
---is asked about the extra damage, as Rites of Might's (Spells.ask_bonus_immunity).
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
            local x = amount(payload, d)
            StatMods.contribute(payload, name, x)
            if not (payload.context and payload.context.preview) then
                d.used = true
                Spells.note_bonus_defender(d, payload, x)
            end
        end, {
            source_id = rec.sid,
            priority = 3,
        })
        Spells.ask_bonus_immunity(rec, name, target_id)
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

-- =========================================================
-- For Hate's Sake (S209, Nar'Tak stage 13)
-- =========================================================

---The ACTIVE unit when it is an enemy of `player_key` (another seat's unit), else nil.
---@param player_key string
---@return string|nil unit_id
function NartakSpells.active_enemy(player_key)
    local act = State.current_activation
    local u = act and act.unit_id and State.units[act.unit_id]
    if u and player_key and u.owner ~= player_key then
        return act.unit_id
    end
    return nil
end

---For Hate's Sake's second mode for `player_key` right now: the active enemy when the spell is quickened (an
---opponent played a channel this activation) and an active enemy exists; else nil (the base mode only).
---@param player_key string
---@return string|nil the active enemy
function NartakSpells.hates_sake_enemy(player_key)
    local def = Spells.DEFINITIONS[NartakSpells.HATES_SAKE]
    if not Spells.quicken_holds(player_key, def) then
        return nil
    end
    return NartakSpells.active_enemy(player_key)
end

---Can `uid` charge `tid` through a granted charge now? The offer's own predicate
---(Phases._granted_charge_shift_offer): the grant's gates (Single Minded, SPD), Movement.is_charge_enemy and a
---landing the charge door accepts (Movement.charge_door_landing_any).
---@param uid string
---@param tid string
---@return boolean
function NartakSpells.can_charge(uid, tid)
    local u, t = State.units[uid], tid and State.units[tid]
    if not (u and t and u.position and t.position) then
        return false
    end
    if Actions.granted_move_action_refusal(uid, { allow_charge = true }, "charge") then
        return false
    end
    if not Movement.is_charge_enemy(u, t) then
        return false
    end
    local ok, dest = pcall(Movement.charge_door_landing_any, uid, tid)
    return ok and dest ~= nil
end

---The ally slot's narrowing: an ally that can attack an enemy now (the base mode, Valorous Command's
---requires_attack_target), or -- with the second mode -- charge the active enemy.
local function _hates_sake_candidate(uid, _answers, _per_slot, pk)
    -- S292 fix round (ring E1): both modes are an attack (a charge ends in one); the active unit under Dreadheart's
    -- Presence ("cannot perform attacks") performs neither, so it is no candidate.
    if Actions and Actions.attack_banned and Actions.attack_banned(uid) then
        return false
    end
    if #Phases._get_valid_attack_targets(uid) > 0 then
        return true
    end
    local enemy = NartakSpells.hates_sake_enemy(pk)
    return enemy ~= nil and enemy ~= uid and NartakSpells.can_charge(uid, enemy)
end

Spells.DEFINITIONS[NartakSpells.HATES_SAKE] = {
    spell_type = "channel",
    echo_cost = 3,
    effect = "for_hates_sake",
    target_filter = "allies",
    quicken = { condition = "opponent_channel_played" },
    candidate_filter = _hates_sake_candidate,
    -- S292 fix round (ring E1): Dreadheart's Presence, refused before payment on the scripted door too.
    refuse_targets = function(targets)
        return Spells.refuse_banned_attacker(targets)
    end,
}

Spells._resolvers["for_hates_sake"] = function(_def, targets, player_key, resolver_done)
    local uid = targets and targets[1]
    local unit = type(uid) == "string" and State.units[uid] or nil
    local act = State.current_activation
    if not (unit and act and unit.owner == player_key) then
        return
    end
    act.granted_actions = act.granted_actions or {}
    local enemy = NartakSpells.hates_sake_enemy(player_key)
    local entry
    if enemy and enemy ~= uid then
        -- ONE action (the door consumes the grant after it): an attack on any enemy (the base mode) or an attack or
        -- a charge against the active enemy. The budget fits a charge (2 AP) and an attack (1).
        entry = {
            unit_id = uid,
            action = "ap_action",
            ap_budget = Config.AP_COST_CHARGE,
            allow_charge = true,
            attack_or_charge = true,
            charge_target_id = enemy,
            source = NartakSpells.HATES_SAKE,
            label = NartakSpells.HATES_SAKE,
        }
    else
        entry = { unit_id = uid, action = "attack", label = NartakSpells.HATES_SAKE }
    end
    table.insert(act.granted_actions, entry)
    Events.fire("on_free_action_granted", {
        unit_id = uid,
        action = entry.action,
        source = NartakSpells.HATES_SAKE,
    })
    return Spells.drive_grant_if_out_of_turn(entry, player_key, resolver_done)
end

-- =========================================================
-- Triumph Over Weakness (S209, Nar'Tak stage 14)
-- =========================================================

---The highest printed cost a replacement for `ally_id` may have (its printed cost + 3), or nil.
---@param ally_id string|nil
---@return number|nil
function NartakSpells.triumph_cap(ally_id)
    local u = ally_id and State.units[ally_id]
    if not u then
        return nil
    end
    return Config.printed_echo_cost(u.card_name) + NartakSpells.TRIUMPH_MARGIN
end

---Is `name` a legal replacement for `ally_id`: a UNIT card (never a Seeker, never a spell) whose printed cost is at
---most the ally's + 3? Another copy of the ally's own name is allowed.
---@param name any
---@param ally_id string|nil
---@return boolean
function NartakSpells.triumph_fits(name, ally_id)
    local card = type(name) == "string" and CARD_DB and CARD_DB[name]
    local cap = NartakSpells.triumph_cap(ally_id)
    if type(card) ~= "table" or card.card_type ~= "unit" or not cap then
        return false
    end
    return Config.printed_echo_cost(card) <= cap
end

---The ally Triumph may defeat for `player_key`: an ally the caster OWNS (never one it only controls through Entrap
---the Mind), not already being defeated. The Seeker may be chosen (S224 fix round, owner's ruling: a defeated Seeker
---returns to its owner's Seeker zone and the opponent gains its cost -- game_rules.md; it does not end the game).
---Returns nil when allowed, else why.
---@return string|nil
function NartakSpells.triumph_ally_refusal(ally_id, player_key)
    local u = type(ally_id) == "string" and State.units[ally_id] or nil
    if not u then
        return "is not on the battlefield"
    end
    if u.owner ~= player_key or (u._entrapped_true_owner ~= nil and u._entrapped_true_owner ~= player_key) then
        return "is not an ally you own"
    end
    if u._defeating then
        return "is already being defeated"
    end
    return nil
end

local VIOLET = { r = 0.75, g = 0.6, b = 1 }
local AMBER = { r = 1, g = 0.7, b = 0.4 }

local function _say(msg, color)
    if printToAll then
        printToAll("[" .. NartakSpells.TRIUMPH .. "] " .. msg, color or VIOLET)
    end
end

Spells.DEFINITIONS[NartakSpells.TRIUMPH] = {
    spell_type = "channel",
    echo_cost = 3,
    effect = "triumph_over_weakness",
    -- The slot-1 sugar for the readers that never see target_slots (Decree's shape).
    target_filter = "owned_allies",
    target_slots = {
        {
            kind = "unit",
            filter = "owned_allies",
            prompt = "Triumph Over Weakness -- defeat which ally you own?",
        },
        {
            kind = "card_name",
            source = "hand",
            source_owner = "caster",
            optional = true,
            decline_skips = true,
            skip_value = "",
            prompt = "Triumph Over Weakness -- deploy which unit in its place? (Cancel = none)",
            -- The spell itself is in the hand while the walk runs: the unit clause excludes it.
            card_filter = function(_card, name, answers)
                return NartakSpells.triumph_fits(name, answers and answers[1])
            end,
        },
    },
}

---Is `name` in `pk`'s hand?
local function _in_hand(pk, name)
    for _, c in ipairs((State.players[pk] or {}).hand or {}) do
        if c == name then
            return true
        end
    end
    return false
end

Spells._resolvers["triumph_over_weakness"] = function(_def, targets, player_key, resolver_done)
    local ally_id = targets and targets[1]
    local why = NartakSpells.triumph_ally_refusal(ally_id, player_key)
    if why then
        local u = type(ally_id) == "string" and State.units[ally_id] or nil
        _say(tostring(u and u.card_name or ally_id) .. " " .. why .. " -- nothing is defeated.", AMBER)
        return
    end
    local ally = State.units[ally_id]
    local dead_name = tostring(ally.card_name)
    local repl = targets[2]
    local successor = nil
    if type(repl) == "string" and repl ~= "" then
        if not _in_hand(player_key, repl) then
            _say(repl .. " is not deployed: it is not in your hand.", AMBER)
        elseif not NartakSpells.triumph_fits(repl, ally_id) then
            _say(
                repl
                    .. " is not deployed: only a unit costing up to "
                    .. tostring(NartakSpells.triumph_cap(ally_id))
                    .. " may replace "
                    .. dead_name
                    .. ".",
                AMBER
            )
        else
            successor = { owner = player_key, card_name = repl, source = NartakSpells.TRIUMPH }
            -- Review fix F4: will the replacement take the place? Its card still in hand and room at the centre
            -- (ConvokeFallen.deploy_in_place's own checks). Convoke Fallen reads it: offered only when it will not.
            function successor.can_take_place(dead_id, dead_unit)
                return _in_hand(player_key, repl) and ConvokeFallen.place_point(dead_id, dead_unit) ~= nil
            end
            function successor.run(dead_id, dead_unit)
                local new_id, fail, moved, refused = ConvokeFallen.deploy_in_place({
                    pk = player_key,
                    card_name = repl,
                    source = "hand",
                    dead_id = dead_id,
                    dead_unit = dead_unit,
                })
                if fail == "no_room" then
                    _say(
                        "there is no room for "
                            .. repl
                            .. ' within 1" of '
                            .. dead_name
                            .. "'s position -- it is not deployed and stays in your hand.",
                        AMBER
                    )
                    return nil
                end
                if not new_id then
                    _say(repl .. " is not deployed (" .. tostring(fail) .. ").", AMBER)
                    return nil
                end
                _say(
                    dead_name
                        .. " is replaced by "
                        .. repl
                        .. " (no echo)"
                        .. ConvokeFallen.kit_words(moved, refused)
                        .. "."
                )
                return new_id
            end
        end
    end
    -- Review fix F6: a reload landing on a defeat trigger's prompt finishes this defeat through Flow's sweep, which
    -- seeds no successor. This mark rides the save (the unit is serialized State) so the reload can say so
    -- (NartakSpells.reload_settle_notice); the unit and the mark leave together when the defeat finishes.
    ally._triumph_in_flight = { by = player_key, replacement = successor and repl or nil }
    -- A real defeat: the async arm (on_unit_defeated, the opponent's mastery, the kit sweep, the activation's
    -- teardown when the ally is the active unit). The successor runs inside it, before the sweep.
    Combat.process_defeat(ally_id, nil, function()
        if resolver_done then
            resolver_done()
        end
    end, { successor = successor })
    return resolver_done ~= nil or nil
end

---Review fix F6: the reload notice for a Triumph defeat caught mid-way (a defeat trigger's prompt was pending): Flow's
---defeat sweep finishes the defeat (no successor), so the replacement is not deployed and stays in the hand, and the
---spell does not finish -- the open cast tail puts the card in the discard, the echo stays spent (the stage 10 notice
---for a cast caught mid-flight). Called by Flow's sweep with the unit before its settle; prints nothing for a unit
---without the mark.
---@param unit table the unit being settled
function NartakSpells.reload_settle_notice(unit)
    local mark = type(unit) == "table" and unit._triumph_in_flight or nil
    if type(mark) ~= "table" or not printToAll then
        return
    end
    local pdata = mark.by and State.players and State.players[mark.by]
    local who = (pdata and pdata.color) and (pdata.color .. "'s ") or "the "
    local dead = tostring(unit.card_name or "the ally")
    local what
    if type(mark.replacement) == "string" then
        what = dead .. " is defeated, but " .. mark.replacement .. " is not deployed and stays in the hand"
    else
        what = dead .. " is defeated"
    end
    printToAll(
        "Reloaded: "
            .. who
            .. NartakSpells.TRIUMPH
            .. " was caught mid-defeat by the reload: "
            .. what
            .. "; the spell does not finish (the card is in the discard, its echo stays spent).",
        AMBER
    )
end
