-- Spells: channel spell definitions, validation, resolution, and activation-scoped cleanup.
-- Depends on: Config, CARD_DB, State, Events, Combat, Actions.
-- Phase 2D-3: spell resolution framework + 10 channel spells + granted action support.

Spells = {}

-- Activation-scoped temporary effect source_ids (cleaned on activation end)
Spells._activation_effects = {}

-- S69 (D-23): kind -> function(rec) that registers the Events handler(s) of an
-- activation-scoped spell effect under rec.sid. Filled in beside the
-- resolvers (this file and effects/spells_swift.lua); any module may add a
-- kind. See Spells.arm_activation_effect ("Activation-scoped cleanup" below).
Spells._effect_builders = {}
-- kind -> function(data) -> the BASE source id for a new record. Optional;
-- the default is "spell_fx:<kind>:<target_id>".
Spells._effect_base_sid = {}
-- kind -> function(rec), run (protected) when a record is DROPPED instead of
-- running its own teardown: Spells.abandon_activation_effects (an activation
-- that ended without on_activation_end, or a reload with no live activation)
-- and a rehydrate that finds the record's target gone. Optional; set for the
-- two kinds whose teardown is more than their handlers -- Soul Tethering
-- (legacies.lua: ungrant the copied skill) and Reversion (spells_swift.lua:
-- return the cancelled card to hand).
Spells._effect_abandon = {}

-- =========================================================
-- Shared def-closure helpers
-- =========================================================
--
-- 🔴 THESE MUST STAY ABOVE `Spells.DEFINITIONS`. That table is a LITERAL, and
-- every closure inside it captures its upvalues LEXICALLY, AT LOAD. A file-local
-- declared below line 15 is not in scope for any of them: the closure would
-- silently read a nil GLOBAL of the same name instead, and only throw the first
-- time a seat opened that slot.

---Rank ordering, mirroring `_resolvers["pact_of_demise"]` EXACTLY, including
---its `or 1` tail.
---
---🔴 S35 F10 — THE HOLE IS CLOSED, AND CLOSING IT IS A RULES CHANGE. This table
---(and the four others that carried the same literal) hard-coded
---`{ basic, elite, champion, seeker }`. Measured against cards.lua on
---2026-09-06, the REAL vocabulary is basic 58 / elite 71 / unique 44 /
---legendary 24: "champion" and "seeker" name no card at all, and the two ranks
---that DO exist above elite were both missing — so `unique` and `legendary`
---fell through the `or 1` tail and scored as BASIC. Seekers ship
---`rank = "legendary"`, so an enemy Seeker was paintable, and killable, behind
---any chump ally. It is now `Config.RANK_ORDER` (config.lua), the same table
---phases.lua aliases for the Reforge gate, so there is one vocabulary in the
---engine instead of two.
---
---⚠️ THE `or 1` TAIL STAYS, and it is now unreachable for anything these
---comparisons can see: all 66 unit rows and all 10 seeker rows carry a rank
---that is a Config.RANK_ORDER key, and the only 15 rankless rows in CARD_DB
---are relics — which are never a Pact sacrifice, a Pact victim, or a Decree
---replacement. If a future pack ships a rank Config.RANK_ORDER does not know,
---it scores as BASIC (the lowest real rank) rather than throwing, and
---spec/s35_prestage3_rules_spec.lua's vocabulary probe goes red first so the
---new rank is added on purpose instead of being silently mis-scored.
---@type table<string, integer>
local _RANK_ORDER = Config.RANK_ORDER

---Score a card name's rank the way pact_of_demise's resolver does.
---Pure, and nil-safe: an unknown or missing card scores 1, exactly as the
---resolver's `card and _RANK_ORDER[card.rank] or 1` does.
---@param card_name string|nil
---@return integer
local function _rank_value(card_name)
    local card = CARD_DB and CARD_DB[card_name]
    return (card and _RANK_ORDER[card.rank]) or 1
end

---Could Pact of Demise take `enemy_id` with `ally_id`: engaged with each other,
---and the enemy's rank the same or lower (the resolver's two board clauses,
---through `_rank_value`, so slot 1, slot 2 and the resolver cannot disagree).
---@param ally_id string
---@param enemy_id string
---@return boolean
local function _pact_pair_ok(ally_id, enemy_id)
    local ally = State.units[ally_id]
    local enemy = State.units[enemy_id]
    if not ally or not enemy then
        return false
    end
    if Engagement and not Engagement.is_engaged_with(ally_id, enemy_id) then
        return false
    end
    return _rank_value(enemy.card_name) <= _rank_value(ally.card_name)
end

---Does this unit carry at least one NON-RELIC attachment?
---
---The predicate half of Rebounding Throw's slot 1, spelled with the same
---item/relic test the walk's own `item` branch uses (`card.card_type ==
---"relic"`), so slot 1 and slot 3 can never disagree about what is throwable.
---Pure; false for a missing unit rather than a throw.
---@param unit_id string
---@return boolean
local function _has_non_relic_item(unit_id)
    local unit = State.units and State.units[unit_id]
    if not unit then
        return false
    end
    for _, name in ipairs(unit.attachments or {}) do
        local card = CARD_DB and CARD_DB[name]
        if not (card and card.card_type == "relic") then
            return true
        end
    end
    return false
end

---Could `EffectRegistry.equip_attachment` accept a plain (non-relic) ITEM on
---this unit right now?
---
---S31 Stage B fix round F1, and it is a PICKER predicate only -- the rule lives
---in `EffectRegistry.equip_attachment`, which returns `(false, reason)` and
---whose callers must honour that return. This exists so Call to Arms does not
---paint a bearer the equip is about to refuse; it is not a second copy of the
---rule, and no resolver may lean on it in place of checking the return.
---
---Mirrors the two refusals that branch on the BEARER for an item-typed
---attachment (registry.lua): the Clumsy skill, and `item_count >= max_items`
---where max_items is 1, or 2 with Man-at-Arms, counting only non-relic
---attachments. The relic-slot refusal is deliberately not mirrored: this
---predicate's one caller reveals cards until `card_type == "attachment"`, so
---the card it is about to equip is never a relic.
---
---Pure, and false for a missing unit.
---
---S241 (equip aid): a refusal carries the seat's reason as a second value --
---"Clumsy", or "already carries <its items>".
---@param unit_id string
---@return boolean
---@return string|nil reason
local function _can_equip_item(unit_id)
    local unit = State.units and State.units[unit_id]
    if not unit then
        return false
    end
    if EffectRegistry and EffectRegistry.has_skill and EffectRegistry.has_skill(unit_id, "Clumsy") then
        return false, "Clumsy"
    end
    local item_count = 0
    local items = {}
    for _, name in ipairs(unit.attachments or {}) do
        local card = CARD_DB and CARD_DB[name]
        if not (card and card.card_type == "relic") then
            item_count = item_count + 1
            table.insert(items, tostring(name))
        end
    end
    local max_items = 1
    if EffectRegistry and EffectRegistry.has_skill and EffectRegistry.has_skill(unit_id, "Man-at-Arms") then
        max_items = 2
    end
    if item_count < max_items then
        return true
    end
    return false, "already carries " .. table.concat(items, " and ")
end

---S241 (equip aid): Call to Arms' bearer, the ally slot's candidate_filter --
---true, or false with the reason and the unit behind it: "engaged with
---<enemy>" (that enemy; FAQ July 2026 CALL TO ARMS: "Can this spell equip an
---item to a unit that is engaged? A: No."), then _can_equip_item's "Clumsy" /
---"already carries <items>". The picker's list and its hover text reasons are both
---read off this one function.
---@param unit_id string
---@return boolean ok
---@return string|nil reason
---@return string|nil blocker_id
function Spells.call_to_arms_bearer_verdict(unit_id)
    if Engagement and Engagement.is_engaged and Engagement.is_engaged(unit_id) then
        local blocker_id, blocker_name = nil, nil
        if Phases and Phases.equip_engaged_blocker then
            blocker_id, blocker_name = Phases.equip_engaged_blocker(unit_id)
        end
        return false, "engaged with " .. (blocker_name or "an enemy"), blocker_id
    end
    return _can_equip_item(unit_id)
end

---S130 (item B): Barter, by its card text and the FAQ -- the S31 automatic swap
---(owner ruling 1, "swap current one with the one from deck") is SUPERSEDED.
---
---Card text (CARD_DB["Barter"].ability_text): "Search your deck for an item and
---reveal it. You may return an item you own in play of the same rank or higher
---to your deck. If you do, play the revealed item without spending echo and
---equip it to any ally you own. Shuffle your deck."
---July 2026 FAQ p16, BARTER: "If I do not return an item to my hand (either by
---not having items on the battlefield or by choosing not to), do I reshuffle the
---revealed item into my deck? A: Yes."
---
---So the return is the caster's CHOICE ("You may"), it may be ANY non-relic item
---the caster owns in play (not only the future bearer's), its rank must be the
---revealed item's or higher, and the equip happens only "If you do". The card
---says "to your deck" (the FAQ's "to my hand" is read as the card's deck: card
---text > FAQ). The ally must be able to take the item once the return is made
---(the smallest literal reading: the card names no replacement of a full slot).
---
---A return answer is "none" or "<holder unit id>|<item name>".
Spells.BARTER_NONE = "none"

---@param value string|nil
---@return string|nil holder_id
---@return string|nil item_name
function Spells.barter_parse_return(value)
    if type(value) ~= "string" or value == Spells.BARTER_NONE then
        return nil, nil
    end
    local holder, name = string.match(value, "^([^|]+)|(.+)$")
    return holder, name
end

---May `ally_id` take `found_name` once `returned` comes off `holder_id`?
---
---S241 (equip aid): a third value is the seat's reason for the ally picker's
---hover text -- "Clumsy", or "already carries <its items>".
---@param ally_id string
---@param holder_id string|nil
---@return boolean ok
---@return string|nil why
---@return string|nil aid_reason
local function _barter_ally_can_take(ally_id, holder_id)
    local unit = State.units and State.units[ally_id]
    if not unit then
        return false, "no such unit"
    end
    if EffectRegistry and EffectRegistry.has_skill and EffectRegistry.has_skill(ally_id, "Clumsy") then
        return false, "it cannot equip attachments", "Clumsy"
    end
    local item_count = 0
    local items = {}
    for _, name in ipairs(unit.attachments or {}) do
        local card = CARD_DB and CARD_DB[name]
        if not (card and card.card_type == "relic") then
            item_count = item_count + 1
            table.insert(items, tostring(name))
        end
    end
    if holder_id == ally_id then
        item_count = item_count - 1
    end
    local max_items = 1
    if EffectRegistry and EffectRegistry.has_skill and EffectRegistry.has_skill(ally_id, "Man-at-Arms") then
        max_items = 2
    end
    if item_count >= max_items then
        return false, "its item slot is full", "already carries " .. table.concat(items, " and ")
    end
    return true, nil
end

---Is `return_value` a return Barter allows for `found_name`, cast by `player_key`?
---@param player_key string
---@param found_name string
---@param return_value string
---@return boolean ok
---@return string|nil why
local function _barter_return_ok(player_key, found_name, return_value)
    local holder_id, returned = Spells.barter_parse_return(return_value)
    local holder = holder_id and State.units and State.units[holder_id]
    if not (holder and returned) then
        return false, "no such item in play"
    end
    if holder.owner ~= player_key then
        return false, "it is not an item you own"
    end
    local held = false
    for _, name in ipairs(holder.attachments or {}) do
        if name == returned then
            held = true
            break
        end
    end
    local card = CARD_DB and CARD_DB[returned]
    if not held or (card and card.card_type == "relic") then
        return false, "no such item in play"
    end
    if _rank_value(returned) < _rank_value(found_name) then
        return false, returned .. " is of a lower rank"
    end
    return true, nil
end

---The return choices for a human or bot seat: "none" first, then every item the
---caster owns in play of the same rank or higher, for which at least one owned
---ally could then take the revealed item. Sorted by unit id for a stable list.
---@param player_key string
---@param found_name string|nil
---@return table[] options { value, label }
function Spells.barter_return_options(player_key, found_name)
    local options = {
        { value = Spells.BARTER_NONE, label = "Return nothing (the item is shuffled back)" },
    }
    if not found_name then
        return options
    end
    local ids = {}
    for uid, u in pairs(State.units or {}) do
        if u.owner == player_key then
            table.insert(ids, uid)
        end
    end
    table.sort(ids)
    for _, uid in ipairs(ids) do
        local u = State.units[uid]
        local seen = {}
        for _, name in ipairs(u.attachments or {}) do
            local value = uid .. "|" .. name
            if not seen[name] and _barter_return_ok(player_key, found_name, value) then
                seen[name] = true
                local taker = false
                for _, aid in ipairs(ids) do
                    if _barter_ally_can_take(aid, uid) then
                        taker = true
                        break
                    end
                end
                if taker then
                    table.insert(options, {
                        value = value,
                        label = "Return " .. name .. " (" .. tostring(u.card_name or uid) .. ")",
                    })
                end
            end
        end
    end
    return options
end

---Is this CARD_DB row a card of a rank the two NESTED cast doors may name?
---
---"A basic or elite spell" (Spell Plunder) and "basic or elite channels"
---(Rippling Potential) are the same printed clause, and both slot lists ask it,
---so it is spelled ONCE here rather than three times inline. Pure, and nil-safe:
---a pile may hold a name with no CARD_DB row (a Deck-Importer game, a renamed
---card), and the walk pcalls these predicates, so a nil index would drop the
---card SILENTLY -- the worse of the two failures.
---
---🔴 THIS IS STRICTER THAN `_resolvers["spell_plunder"]` IN FORM, and since
---the S35 rank truthing the gap between the two forms is CLOSED BY DATA. The
---resolver writes its rank gate as `if card.rank and card.rank ~= "basic" and
---card.rank ~= "elite" then return end` -- nil-PERMISSIVE, so a row with NO
---rank at all sails through it. When this block was first measured, 20 of the
---then-75 channel/swift rows carried no `rank` field -- the EXPENSIVE ones
---(Demanifest, Entrap the Mind, Death's Call, Rippling Potential itself) --
---and mirroring the resolver here would have offered every one as a FREE cast
---off a 3-echo wrapper. S35 item 6 plus the census-gap extension truthed
---`rank = "unique"` onto all of them: ZERO of the 87 channel/swift rows are
---rank-less now (the four named above all read "unique"), so on every real
---row the allow-list and the deny-list currently agree.
---
---The deny-vs-allow ASYMMETRY stays deliberate, and updated it reads:
---  * The allow-list remains the safe direction for a PICKER: it hides
---    options, never paints one the resolver then silently refuses, and
---    needs no data guarantee to stay correct. The resolver's deny-list
---    leans on the data STAYING truthy -- a future rank-less row (a new
---    pack, a scraper miss) sails through the resolver again while this
---    picker correctly hides it, reopening the two-rules-one-card gap at
---    the scripted door. What holds that line now is spec/cards_spec.lua's
---    census walk (all 44 Unique rows, the extension pinned by name) and
---    spells_spec's plunder pin (unique-rank Unmake refused at the
---    scripted door).
---  * `Phases._valid_discard_spells` (Spell Recall's listing) made exactly
---    this allow-list choice; the two pickers agree, and the resolver is
---    the odd one out in form only.
---(The four Spell Immunity tests this block once named as the cost of
---tightening the resolver migrated their fixture to "Twin Flames" -- rank
---"basic" -- when Unmake gained rank "unique".)
---@param card table|nil a CARD_DB row
---@return boolean
local function _is_basic_or_elite(card)
    if not card then
        return false
    end
    return card.rank == "basic" or card.rank == "elite"
end
-- S73: the one rank predicate, exposed for Mystic Reverberation's gate.
Spells.is_basic_or_elite = _is_basic_or_elite

-- =========================================================
-- Definitions
-- =========================================================
--
-- S31 Stage B WAVE 1 — seven channels given an ordered `target_slots` list.
-- Three notes that apply across the wave, each measured rather than assumed:
--
-- 1. 🔴 FOR TWO OF THEM A `candidate_filter` IS STILL THE ONLY RULES
--    ENFORCEMENT, not a UX narrowing. `trial_of_stone` never checks distance
--    and calls `Combat.resolve_attack(ally, defender, "melee", die)` at ANY
--    range; `rebounding_throw` never checks its printed 6 inches. In those two
--    a wrong filter does not fizzle at full echo — it makes an illegal thing
--    actually happen (a melee attack across the board). Amblis and Pact are the
--    other class: their resolvers re-check and return silently, so a wrong
--    filter there costs 4 / 2 echo and prints nothing.
--
--    ⚠️ AMENDED TWICE, and the original third member is why this note exists.
--    It read "`call_to_arms` guards its ally id with `State.units[ally_id]`
--    alone and never checks ownership" — true when written, false since S31's
--    fix round, which added that check after MEASURING Barter's identical hole
--    equipping a caster's item onto an opponent's unit through the scripted
--    door. The S31 follow-up then did the same for the seven resolvers whose
--    only ownership enforcement was their picker, this wave's five included
--    (trial_of_stone, rebounding_throw, shatter, pact_of_demise,
--    ravenous_swarm). What remains picker-only on those is the NON-ownership
--    half above, and each slot comment now says so in its own words.
-- 2. THE CASTING UNIT IS IN ITS OWN ALLY SLOT on Pact of Demise, Trial of Stone
--    and Ravenous Swarm, and that is a PIN, not an oversight: the printed text
--    says "an ally you own" / "an ally", and no resolver excludes the caster.
--    A unit can pact away itself. If that should change, it changes here and in
--    the three tests that assert it, not by a filter quietly tightening.
-- 3. NEITHER PACT NOR TRIAL PRE-FILTERS SLOT 1 FOR DEAD ENDS. A seat may pick
--    an ally engaged with nobody (Pact) or one that can melee nobody (Trial),
--    and then hit a mandatory empty slot 2. That aborts cleanly — "No valid
--    targets for <spell>", nothing charged, card still in hand — which is the
--    briefed behaviour. A look-ahead filter on slot 1 would be a design change.
--
-- S31 Stage B WAVE 2 — the four defs the `card_name` slot kind unlocks:
-- Convoke, Death Undone, Decree of Valcaris and Barter. Each already had a
-- resolver reading a card NAME out of its positional `targets` array, three of
-- them since Phase 2E/2F, and until Stage A no slot kind could put one there —
-- so the cast succeeded, the echo was spent, the resolver's own
-- `if not targets[1] then return end` fired and the seat paid full price for
-- nothing. Two notes that apply across the wave:
--
-- 4. 🔴 A `card_filter` IS HANDED THE CARD_DB ROW AND THAT ROW MAY BE NIL — a
--    pile can hold a name with no row. The walk pcalls these, so a nil index
--    costs the card SILENTLY rather than loudly. Every predicate below rejects
--    a nil row explicitly, on its first line.
-- 5. NONE OF THESE FOUR CARRIES A def-level `target_filter` EXCEPT DECREE, and
--    that is not an oversight: three of them LEAD with a card_name slot, and
--    the one-slot sugar can only describe a unit picker. Nothing regresses —
--    both readers of the sugar (`Phases._valid_discard_spells`' has_target and
--    the bail at the top of `Phases._prompt_recall_spell_target`) test
--    `target_slots or target_filter`. For Convoke, Death Undone and Barter it
--    is a REPAIR: all three declared neither shape until today, so a recalled
--    copy was listed as targetless and ran with an empty array.

---The two "play a unit from hand" channels (Dimension Breach, Answer the Call):
---the resolver deducts the unit's echo AFTER the spell's own cost was paid, so
---the hand picker offers a unit only when both can be paid (S31 doctrine:
---"picker must not offer what the resolver refuses"). S74 (register S-21; G38
---E4): the active Soul Sacrifice bearer can pay the SPELL with health, leaving
---the echo whole for the unit. The seam (Spells.pay_cast_cost) prices the same
---reserve for every seat (S74 revS MINOR-1; S92: a bot is asked too), so a bot
---and a human are offered the same units.
---@param pk string
---@param spell_name string
---@param card table the hand card's CARD_DB row (unit / seeker already checked)
---@param unit_name string|nil the unit's name (S204 fix round: it is never the Syphon / Harvest discard)
---@return boolean
local function _hand_unit_affordable(pk, spell_name, card, unit_name)
    local echo = (State.players[pk] and State.players[pk].echo) or 0
    -- S77: the lowest price the seat's Catalyst bearers could bring the spell
    -- to (a decline that then cannot cover the unit is "Cancel cast" at the seam).
    -- S78 F1 (LD-c): no X is passed, deliberately -- `spell_name` is a
    -- fixed-cost channel (Dimension Breach, Answer the Call and, since S266,
    -- Deadly Bargain's Spirit slot), for which get_echo_cost ignores X. An
    -- X-cost spell priced here would read X = 1.
    -- S204 fix round (F1): Syphon / Harvest too, with THIS unit reserved -- the
    -- card the spell plays cannot also be the discard (Spells.hand_reserved).
    local spell_cost = Spells.catalyst_min_cost(
        pk,
        Spells.get_echo_cost(pk, spell_name),
        spell_name,
        { reserved = { unit_name or card.name or "" } }
    )
    local unit_cost = card.echo_cost or 0
    if (echo - spell_cost) >= unit_cost then
        return true
    end
    if echo < unit_cost or not Spells.soul_sacrifice_unit(pk, spell_cost) then
        return false
    end
    return true
end

---Where the two "play a unit" channels' resolvers take the named unit from
---(S103): the caster's HAND (its index, removed at commit), else -- a Seeker
---"can be played from the Seeker zone like a unit from hand" (game_rules
---§2.1) -- the SEEKER ZONE when `card_name` is the caster's Seeker and it is
---there (Bridge.seeker_in_zone, the deploy door's predicate). nil when
---neither: the resolver then deploys nothing. The same rule as slot 1's
---`include_seeker` (Phases._card_name_pile), so a scripted array cannot play
---a Seeker the picker would not offer -- one already on the battlefield.
---@param pk string
---@param card_name string
---@return string|nil source "hand" | "seeker_zone"
---@return integer|nil hand_idx
local function _locate_played_unit(pk, card_name)
    local player = State.players[pk]
    for i, c in ipairs((player and player.hand) or {}) do
        if c == card_name then
            return "hand", i
        end
    end
    -- Bridge.seeker_in_zone tests `seeker_card == card_name` itself.
    if Bridge and Bridge.seeker_in_zone and Bridge.seeker_in_zone(pk, card_name) then
        return "seeker_zone", nil
    end
    return nil, nil
end

---`echo_reserve` for the same two channels (S74 owner ruling): the echo their
---resolution spends after the payment -- the named hand unit's cost. Read by
---Spells.play_spell and handed to the soul_sacrifice seam, whose decline then
---cancels the cast rather than pay for a resolution it could not afford.
---@param targets table
---@return number
local function _hand_unit_reserve(targets)
    local card = targets and type(targets[1]) == "string" and CARD_DB and CARD_DB[targets[1]]
    if card and (card.card_type == "unit" or card.card_type == "seeker") then
        return card.echo_cost or 0
    end
    return 0
end

---S292 fix round (ring E1): a def's `refuse_targets` for the spells whose chosen
---ally (targets[1]) performs an attack (Valorous Command, Trial of Stone,
---Rebounding Throw, For Hate's Sake): the active unit under Dreadheart's
---Presence ("cannot perform attacks") is refused before the cast is paid, on the
---scripted door too (the picker already leaves it out: requires_attack_target /
---the slot's candidate_filter).
---@param targets table|nil
---@return string|nil
function Spells.refuse_banned_attacker(targets)
    local uid = type(targets) == "table" and targets[1] or nil
    if type(uid) == "string" and Actions and Actions.attack_banned and Actions.attack_banned(uid) then
        return Actions.CANNOT_ATTACK_REASON
    end
    return nil
end

Spells.DEFINITIONS = {
    -- ===== Direct Damage (Channel) =====
    ["Twin Flames"] = {
        spell_type = "channel",
        echo_cost = 2,
        effect = "multi_damage",
        damage = 2,
        max_targets = 2,
        target_filter = "enemies",
    },
    ["Unmake"] = {
        spell_type = "channel",
        echo_cost = 5,
        effect = "single_damage",
        damage = 10,
        target_filter = "any_unit",
    },
    ["Liastrum Discharge"] = {
        spell_type = "channel",
        echo_cost = 3,
        effect = "conditional_damage",
        base_damage = 2,
        enhanced_damage = 4,
        condition = "hit_scored_this_activation",
        target_filter = "enemies",
    },
    ["Forced March"] = {
        spell_type = "channel",
        echo_cost = 2,
        effect = "damage_and_buff",
        damage = 2,
        buff_stat = "spd",
        buff_value = 3,
        target_filter = "any_unit",
    },
    ["Writhing Pain"] = {
        spell_type = "channel",
        echo_cost = 2,
        effect = "apply_frailty",
        frailty_level = 2,
        target_filter = "enemies",
    },

    -- ===== Healing (Channel) =====
    ["Healing Light"] = {
        spell_type = "channel",
        echo_cost = 2,
        effect = "heal",
        amount = 5,
        target_filter = "allies",
    },
    ["Mend the Dead"] = {
        spell_type = "channel",
        echo_cost = 2,
        effect = "heal",
        amount = 5,
        target_filter = "allies",
        faction_filter = "Fallen",
    },

    -- ===== Action Grants (Channel) =====
    ["Valorous Command"] = {
        spell_type = "channel",
        echo_cost = 2,
        effect = "grant_attack",
        target_filter = "allies",
        refuse_targets = function(targets)
            return Spells.refuse_banned_attacker(targets)
        end,
        -- Only offer allies that can actually attack (engaged for melee, or an
        -- enemy in ranged range) — otherwise the grant auto-skips on drain and
        -- the spell is wasted. Gated in Phases._get_valid_spell_targets.
        requires_attack_target = true,
    },
    ["Liastrum Stride"] = {
        spell_type = "channel",
        echo_cost = 1,
        effect = "grant_move",
        no_retaliation = true,
        target_filter = "allies",
    },

    -- ===== Debuffs (Channel) =====
    ["Dark Bindings"] = {
        spell_type = "channel",
        echo_cost = 2,
        effect = "exhaust_target",
        target_filter = "enemies",
        rank_filter = "basic",
    },

    -- ===== Damage Prevention (Swift) =====
    ["Ward of Valcaris"] = {
        spell_type = "swift",
        echo_cost = 3,
        effect = "prevent_damage",
        prevention_amount = 5,
        target_filter = "allies",
        timing = { window = "damage_about_to_be_dealt" },
    },
    ["Shield of Andravos"] = {
        spell_type = "swift",
        echo_cost = 4,
        effect = "prevent_damage",
        prevention_amount = 10,
        target_filter = "allies",
        timing = { window = "damage_about_to_be_dealt" },
    },
    ["Diehard"] = {
        spell_type = "swift",
        echo_cost = 3,
        effect = "floor_health",
        floor = 1,
        target_filter = "allies",
        timing = { window = "damage_about_to_be_dealt" },
    },

    -- ===== Proactive Swifts =====
    ["Brutal Outburst"] = {
        spell_type = "swift",
        echo_cost = 2,
        effect = "damage_and_buff",
        damage = 2,
        buff_stat = "acc",
        buff_value = 3,
        target_filter = "any_unit",
    },
    -- "Deal any amount of damage to an ally you own, up to its health.
    -- ANOTHER ally recovers health equal to the damage suffered this way."
    --
    -- S34 Stage G. Until now this def carried only the one-slot sugar, so a
    -- proactive cast from a seat collected ONE target and the resolver's
    -- `not targets[2] or not targets[3]` guard returned early at full echo --
    -- the charges-and-lies shape, closed here by giving the def all three
    -- slots. The sugar is KEPT: has_target and the Spell Recall listing read
    -- `target_slots or target_filter`, and the walk reads target_slots first.
    ["Somber Surrender"] = {
        spell_type = "swift",
        echo_cost = 3,
        effect = "sacrifice_heal",
        target_filter = "owned_allies",
        target_slots = {
            { kind = "unit", filter = "owned_allies", prompt = "Somber Surrender — deal damage to which ally?" },
            {
                kind = "unit",
                filter = "owned_allies",
                prompt = "Somber Surrender — which ally recovers that much health?",
                -- "ANOTHER ally": the resolver does not check the two differ
                -- (spells_swift.lua's sacrifice_heal reads them
                -- independently), so an unfiltered slot 2 would let a seat
                -- spend 3 echo damaging and healing the same ally for net
                -- zero. The Amblis Transposition slot-2 comment is the
                -- precedent.
                candidate_filter = function(unit_id, answers)
                    return answers and answers[1] ~= nil and unit_id ~= answers[1]
                end,
            },
            {
                kind = "number",
                min = 1,
                -- "up to its health": the resolver caps at source health too
                -- (its math.min clamp) -- mirrored so the picker never offers
                -- an amount the resolver would clamp.
                max = function(answers)
                    local src = answers and answers[1] and State.units[answers[1]]
                    return (src and src.health) or 0
                end,
                prompt = "Somber Surrender — how much damage?",
            },
        },
    },
    -- "Return an ally that has been defeated this activation from a discard
    -- pile to its owner's hand."
    ["Death Undone"] = {
        spell_type = "swift",
        echo_cost = 2,
        effect = "return_defeated",
        timing = { window = "any_time" },
        -- S31 Stage B, the card_name wave. NO def-level target_filter: slot 1
        -- is a CARD_NAME slot, so there is no one-slot unit sugar that could
        -- describe this card (same reasoning as the mode-led defs in wave 1).
        --
        -- ⚠️ THIS IS A REPAIR FOR THE SPELL RECALL LISTING, not a wash. Both
        -- readers of the sugar test `def.target_slots or def.target_filter`
        -- (Phases._valid_discard_spells' has_target, and the bail at the top of
        -- Phases._prompt_recall_spell_target), and Death Undone declared
        -- NEITHER until today -- so a recalled copy was listed as targetless,
        -- ran with an empty array and bailed out of its resolver's own
        -- `if not targets[1] then return end` at full price. That is the exact
        -- carry-over phases.lua:2501 records by name. It now walks its slot.
        --
        -- 🔴 IT IS A SWIFT AND IT STILL REACHES THE WALK. The drag door does
        -- not consult the timing window at all: main.lua's spell-drop handler
        -- screens on card_type == "channel"/"swift" and resolves
        -- {action = "spell"}, which Phases._action_spell dispatches on
        -- Spells.DEFINITIONS alone. `any_time` is what makes a PROACTIVE play
        -- legal by the rules (SpellsSwift._PROACTIVE_WINDOWS, spells_swift.lua),
        -- not what lets it through the door -- so giving a REACTION-ONLY swift
        -- target_slots would also make it walk them off a drag.
        target_slots = {
            {
                kind = "card_name",
                source = "discard",
                -- Stated rather than omitted. "caster" is the default, and the
                -- walk accepts the word explicitly; the plausible typo here is
                -- `"enemy"`, because the sibling field spells the other seat
                -- `answered_by = "opponent"`, and that typo silently enumerated
                -- the wrong pile until the walk started validating by name.
                source_owner = "caster",
                prompt = "Death Undone -- which fallen ally returns to your hand?",
                -- 🔴 THE DEFEAT LOG IS THE WHOLE FILTER, and the CARD_DB row is
                -- deliberately unread: a discard pile is full of legal-looking
                -- unit cards, and "was defeated THIS ACTIVATION" is not a
                -- property of the card, it is a property of the log. Mirrors
                -- `_swift_resolvers["return_defeated"]` (effects/spells_swift.lua)
                -- clause for clause -- BOTH of its clauses, `da.card_name ==
                -- card_name` AND `da.owner == player_key` -- so the picker and
                -- the resolver cannot disagree. Dropping the owner clause is
                -- realistic in a mirror match and would offer a card the
                -- resolver then refuses at 2 echo with nothing printed.
                --
                -- `pk` is the walk's caster key, which is the same key
                -- Spells.play_spell hands the resolver as `player_key` on every
                -- door (cast, drag and Spell Recall alike).
                card_filter = function(_card, name, _answers, _per_slot, pk)
                    local act = State.current_activation
                    if not act or not act.defeated_allies then
                        return false
                    end
                    for _, da in ipairs(act.defeated_allies) do
                        -- S220: not a defeat whose card went to hand (Everlasting Heart). S295: nor one
                        -- Reaper's Edge banished.
                        if da.card_name == name and da.owner == pk and not da.to_hand and not da.banished then
                            return true
                        end
                    end
                    return false
                end,
            },
        },
    },

    -- ===== Reactive Swifts =====
    -- 🔴 S32 Stage A: `target_filter = "allies"` DELETED, and the deletion is
    -- the fix rather than a tidy-up. The printed text is "as a hit is scored
    -- against an ally, treat THAT hit as a graze" -- there is no choice to make,
    -- and `_swift_resolvers["graze_and_move"]` accordingly reads no targets at
    -- all: it flips `trigger_context.converted_to_graze` and grants the move to
    -- `trigger_context.target_id`. The field was already recorded in
    -- docs/progress/verification_spells.md as opening a spurious ally picker on
    -- a proactive drag that charged 2 echo and did nothing.
    --
    -- What made it load-bearing is door 9. Once the reaction window honours a
    -- def's declared shape (S32 Stage A), a `target_filter` no resolver reads
    -- becomes a question the responder is asked mid-attack for no reason -- and
    -- MEASURED, it also stalled the reaction: the picker suspends the window, so
    -- the graze conversion never reached the damage calculation and three
    -- pre-existing specs went red on the un-grazed damage. The four wards in the
    -- damage window keep theirs because `_default_reaction_targets` reads it as
    -- the key that fills their target in; nothing reads Disembody's.
    ["Disembody"] = {
        spell_type = "swift",
        echo_cost = 2,
        effect = "graze_and_move",
        -- S295 (g085p2): "that hit becomes a graze. If it does, ..." -- once a Disembody answered in this window
        -- has converted the blow, there is no hit left to convert. The window's chain re-check read no filter,
        -- so a second copy was offered and cast for the same blow (a card and its echo spent, a second move
        -- queued). The resolver refuses the same case (spells_swift.lua graze_and_move).
        timing = {
            window = "hit_scored",
            filter = function(ctx)
                return not (type(ctx) == "table" and ctx.converted_to_graze == true)
            end,
        },
    },

    -- ===== Phase 2F-1: Counter-Spells (Swift) =====
    ["Neutralizing Ward"] = {
        spell_type = "swift",
        echo_cost = 3,
        effect = "counter_spell",
        timing = {
            window = "spell_play",
            filter = function(ctx)
                return ctx.card_type == "channel"
            end,
        },
    },
    ["Runefold Ward"] = {
        spell_type = "swift",
        echo_cost = 4,
        effect = "counter_spell",
        timing = { window = "spell_play" },
    },
    ["Reversion"] = {
        spell_type = "swift",
        echo_cost = 3,
        effect = "reversion",
        timing = { window = "spell_play" },
    },

    -- ===== Phase 2F-1: Damage-Response (Swift) =====
    ["Resonant Guard"] = {
        spell_type = "swift",
        echo_cost = 3,
        effect = "resonant_guard",
        timing = { window = "damage_about_to_be_dealt" },
        target_filter = "allies",
    },
    -- "As an ally would suffer lethal damage, choose another ally within 6 inches
    -- to be defeated. Prevent the damage that would be dealt to the original
    -- target, and it recovers 5 health."
    --
    -- 🔴 S33 STAGE I. This is the card the whole `ally_lethal_damage` conversion
    -- was for, and it was MEASURED LIVE doing nothing: offered at the moment an
    -- ally would die, 2 echo spent, card discarded, ally dead, sacrifice
    -- untouched. `price_of_devotion` reads THREE positional targets and the def
    -- gave it none.
    --
    -- ⚠️ THE RESOLVER'S SIGNATURE IS POSITIONAL AND THE ORDER IS ITS ORDER:
    -- targets[1] = the ally being saved, targets[2] = the ally sacrificed,
    -- targets[3] = the victim's pre-damage health. Slot 3 is engine-filled
    -- (`kind = "context"`), because it is a fact of the trigger rather than a
    -- choice -- see the walk's `context` branch.
    --
    -- ⚠️ SLOT 1 IS ASKED EVEN THOUGH THE WINDOW ALREADY KNOWS THE ANSWER. The
    -- victim IS `trigger_context.target_id`; a `context` slot could fill it. It
    -- is a real prompt anyway because the walk's slot-2 predicate is written
    -- against `answers[1]` ("within 6 inches of the unit slot 1 named"), and a
    -- one-click confirmation of who is dying is also the clearest possible frame
    -- for the question the card actually asks, which is who dies INSTEAD.
    ["Price of Devotion"] = {
        spell_type = "swift",
        echo_cost = 2,
        effect = "price_of_devotion",
        -- S158 (review9b N12): "As an ally would suffer lethal damage": once a
        -- cast has prevented that damage (the resolver sets
        -- `damage_prevented` on the window's context), no ally would suffer
        -- it any more, so the window's chain re-check -- the same window,
        -- the same context (SpellsSwift after_reactive) -- must not offer
        -- the card again for the same blow.
        -- Round 12d: and only while the blow is STILL lethal -- the window opens
        -- on a lethal prediction (combat.lua: pre_damage_health - amount <= 0),
        -- but a swift answered earlier in the same window (a heal) can leave the
        -- ally's live health above the blow, and the chain re-check reads this
        -- filter again. Refused only when that is provable (the unit and both
        -- numbers known); otherwise as before.
        timing = {
            window = "ally_lethal_damage",
            filter = function(ctx)
                if type(ctx) ~= "table" then
                    return true
                end
                if ctx.damage_prevented == true then
                    return false
                end
                local u = ctx.target_id ~= nil and State.units and State.units[ctx.target_id] or nil
                local hp, amount = u and tonumber(u.health), tonumber(ctx.amount)
                if hp and amount and hp - amount > 0 then
                    return false
                end
                return true
            end,
        },
        -- S292 (ring A23): "choose ANOTHER ally within 6 inches to be defeated"
        -- -- not offered when slot 2 would open empty. The offer check
        -- (SpellsSwift.is_reaction_live, which reads this field) probes slot 1
        -- only, so the card was offered, answered, and then refused with "No
        -- valid targets" while the ally died. Asked with slot 2's OWN filter and
        -- predicate, answers[1] = the dying ally (slot 1's only candidate), so the
        -- offer and the walk agree. Kept out of `timing.filter`: that filter is
        -- the lethal-blow question and its readers expect only that.
        offer_check = function(ctx)
            if type(ctx) ~= "table" or ctx.target_id == nil then
                return true
            end
            local u = State.units and State.units[ctx.target_id]
            if not (u and Phases and Phases._get_valid_spell_targets) then
                return true
            end
            local def = Spells.DEFINITIONS["Price of Devotion"]
            local slot2 = def and def.target_slots and def.target_slots[2]
            if not (slot2 and slot2.candidate_filter) then
                return true
            end
            local pk = u.owner
            local ok_probe, found = pcall(Phases._get_valid_spell_targets, pk, {
                target_filter = slot2.filter,
                candidate_filter = function(uid)
                    return slot2.candidate_filter(uid, { ctx.target_id }, nil, pk, ctx)
                end,
            }, ctx, { any = true })
            if ok_probe and type(found) == "table" and #found == 0 then
                return false
            end
            return true
        end,
        target_slots = {
            {
                kind = "unit",
                prompt = "Price of Devotion: save which ally?",
                filter = "owned_allies",
                candidate_filter = function(unit_id, _answers, _per_slot, _pk, trigger_context)
                    -- Only the unit this window is about. The card triggers on a
                    -- specific lethal blow, not on allies in general.
                    return trigger_context ~= nil and trigger_context.target_id == unit_id
                end,
            },
            {
                kind = "unit",
                prompt = 'Which ally is defeated instead? (a different ally within 6")',
                filter = "owned_allies",
                candidate_filter = function(unit_id, answers, _per_slot, _pk, _trigger_context)
                    local saved = answers and answers[1]
                    if not saved or unit_id == saved then
                        return false
                    end
                    if not (State.units[saved] and State.units[unit_id]) then
                        return false
                    end
                    -- Rim-to-rim (G6), exactly as the resolver re-checks it.
                    return Movement.is_within(saved, unit_id, 6) and true or false
                end,
            },
            {
                -- Engine-filled: the victim's health before the blow lands. Used
                -- by the resolver as the belt to `damage_prevented`'s braces, so
                -- the outcome is the same whether or not the caller honoured the
                -- prevention flag.
                kind = "context",
                field = "pre_damage_health",
            },
        },
    },

    -- ===== Phase 2F-1: Economy/Hand (Swift) =====
    ["Drown in Oblivion"] = {
        spell_type = "swift",
        echo_cost = 2,
        effect = "drown_in_oblivion",
        timing = { window = "any_time" },
    },
    ["Enforce Balance"] = {
        spell_type = "swift",
        echo_cost = 3,
        effect = "enforce_balance",
        timing = { window = "any_time" },
    },

    -- ===== Phase 2F-2: Attack-Reaction Swifts =====
    -- "As an opponent declares the target of a ranged attack, redirect that
    -- attack to a different unit within 6 inches of the original target."
    --
    -- S33 Stage F. `redirect_ranged` reads `targets[1]` and the def had no way to
    -- collect one, so from a seat this card cost 2 echo, reached the discard and
    -- did nothing. The resolver re-checks both clauses itself; the slot exists so
    -- the seat is only ever shown legal redirects, and so `is_reaction_live`
    -- refuses to offer the card when there are none.
    ["Shifting Winds"] = {
        spell_type = "swift",
        echo_cost = 2,
        effect = "redirect_ranged",
        timing = {
            window = "attack_declared",
            filter = function(ctx)
                return ctx.attack_type == "ranged"
            end,
        },
        target_slots = {
            {
                kind = "unit",
                prompt = 'Redirect the attack to which unit? (within 6" of the original target)',
                -- ⚠️ `any_unit`, NOT `allies`. The card says "a different unit"
                -- and says nothing about whose. Redirecting onto one of the
                -- ATTACKER's own units is the play that makes it worth 2 echo.
                --
                -- S54 CA-32, ruling R-S54-2 (G22): the redirect must ALSO be a
                -- unit the attacker could legally shoot from where it stands --
                -- range, LoS (Pinpoint honoured), Obscuring (Veilpiercer
                -- honoured) -- through Combat.validate_attack_geometry, which
                -- is the validators' own clause minus ownership. Before S54 the
                -- 6" ring was the only test, so a redirect could land beyond
                -- the attacker's RNG or behind a wall and `perform_attack`
                -- never re-validated it. A context with no live attacker has
                -- no attack to redirect: the geometry call refuses it
                -- ("attacker not found"), never falls open (Rush's S35 5a).
                -- It also refuses the attacker ITSELF ("cannot target itself"),
                -- which the ring alone used to offer once the shooter stood
                -- inside it.
                --
                -- 🔴 S126: R-S54-2's geometry clause is OVERRIDDEN by the July
                -- 2026 FAQ p23, SHIFTING WINDS: "Q: Can I redirect the attack to
                -- any unit (allies or enemies)? A: Yes. Follow-up Question: Can
                -- I redirect the attack to the attacker? A: Yes. Q: Does the new
                -- target of the attack have to be within range and LoS from the
                -- attacker? A: No. ... the attack would still be performed
                -- against the new target (meaning I would still conclude all the
                -- steps of the attack)? A: Yes." The card's own 6" of the
                -- original target is the only clause left; the attacker itself
                -- is a legal redirect.
                filter = "any_unit",
                candidate_filter = function(unit_id, _answers, _per_slot, _pk, trigger_context)
                    local original = trigger_context and trigger_context.target_id
                    if not original or unit_id == original then
                        return false
                    end
                    if not (State.units[original] and State.units[unit_id]) then
                        return false
                    end
                    -- A context with no live attacker has no attack to redirect.
                    if not (trigger_context.attacker_id and State.units[trigger_context.attacker_id]) then
                        return false
                    end
                    -- Rim-to-rim (G6): Movement.is_within takes game inches and
                    -- converts internally. Never raw Movement.distance.
                    return Movement.is_within(original, unit_id, 6) and true or false
                end,
            },
        },
    },
    -- "As an opponent declares an attack against an ally, another ally may
    -- perform a move with twice its SPD as long as it finishes that action
    -- nearby the defender. If it does, it absorbs the damage that would be
    -- dealt to the defender."
    --
    -- S34 Stage H: the first def through the anchored `position` slot kind,
    -- and what deleted its SUPPRESSED_REACTIONS line. Slot 1 names the
    -- absorber, slot 2 is the destination the responder DRAGS the absorber's
    -- standee to.
    ["Rush of Salvation"] = {
        spell_type = "swift",
        echo_cost = 3,
        effect = "rush_absorb",
        timing = { window = "attack_declared" },
        target_slots = {
            {
                kind = "unit",
                -- `allies` from the RESPONDER's seat (door 9 walks as the
                -- responder), matching the resolver's own
                -- `absorber.owner ~= player_key` refusal.
                filter = "allies",
                prompt = "Rush of Salvation -- choose the ally that absorbs the damage",
                -- Could ANY legal destination exist for this candidate? The
                -- resolver now has THREE clauses (S35 4c added the third):
                -- centre displacement <= 2xSPD in TTS units; finish
                -- rim-to-rim nearby the defender (Movement.is_within_position
                -- with both base radii off); and the run must be move-legal
                -- (Movement.validate_move with max_inches). The first two
                -- collapse into one reach test -- the defender must sit
                -- within 2xSPD plus the nearby slack. The third is
                -- destination-specific and cannot be pre-checked per
                -- candidate, EXCEPT for its raw nil/"-" speed sentinel,
                -- which refuses every destination at once -- so that
                -- sentinel is checked here too (fix round GM-1, Trample
                -- slot 1's shape). Offering an ally that cannot reach
                -- charges 3 echo for a cast the resolver then drops with
                -- nothing printed. PURE -- the scan, the walk pre-check and
                -- the paint each call it per candidate.
                candidate_filter = function(unit_id, _answers, _per_slot, _pk, trigger_context, scan_cache)
                    -- S35 5a: no trigger means no attack to respond to, so
                    -- REFUSE -- do not fall open. Every legitimate path
                    -- threads the real ctx (is_reaction_live and the walk,
                    -- S33 Stage F); a nil here is the proactive-listing
                    -- probe, which a reaction-only swift must not survive --
                    -- the fall-open let door 9's proactive walk offer every
                    -- ally and collect a 3-echo cast with no attack open.
                    -- Refuse, never throw: author predicates run under the
                    -- walk's pcall and a throw costs the whole offer.
                    if not trigger_context then
                        return false
                    end
                    -- S55 fix round #8: the CURRENT defender. The window's
                    -- chain re-check re-offers this card after Shifting Winds
                    -- has written `new_target_id` into the same context, so a
                    -- Rush answered second must run to -- and absorb for --
                    -- the redirected target, or the seat pays 3 echo for a
                    -- run the damage site then drops (absorb_for_id mismatch).
                    -- Same read in slot 2's position_filter and the resolver.
                    local defender_id = trigger_context.new_target_id or trigger_context.target_id
                    -- "ANOTHER ally may perform a move": the defender cannot
                    -- absorb for itself.
                    if not defender_id or unit_id == defender_id then
                        return false
                    end
                    local candidate = State.units[unit_id]
                    local defender = State.units[defender_id]
                    if not candidate or not defender then
                        -- The resolver's own existence guard no-ops the cast;
                        -- refusing the candidate is the same answer, pre-echo.
                        return false
                    end
                    -- Fix round GM-1: the raw nil/"-" stationary sentinel,
                    -- exactly Trample slot 1's. "Perform a MOVE" is something
                    -- a stationary unit cannot do -- slot 2's validate_move
                    -- clause refuses its EVERY destination (own position
                    -- included), so offering it here was a mirror break and
                    -- a 3-echo dead end. RAW, not effective_stat: that
                    -- returns 0 for "-" and would conflate "stationary" with
                    -- "debuffed to 0". The pre-S35 "stationary adjacent ally
                    -- absorbs in place" path this kills is rules-correct to
                    -- kill (session owner's ruling, 2026-09-06).
                    local raw_spd = candidate.stats and candidate.stats.spd
                    if not raw_spd or raw_spd == "-" then
                        return false
                    end
                    local max_move = Movement.to_tts(Combat.effective_stat(unit_id, "spd") * 2)
                    -- Both radii, exactly as the resolver's nearby clause
                    -- takes them: the defender's via rim_distance_position's
                    -- rule (0 without Bridge), the absorber's via the
                    -- resolver's own fallback line.
                    local defender_radius = Movement.base_radius_of(defender, 0)
                    local absorber_radius = Movement.base_radius_of(candidate)
                    -- + 0.001 mirrors is_within_position's epsilon, so the
                    -- reach bound is exactly "some destination both clauses
                    -- accept exists".
                    local reach_slack =
                        Movement.to_tts(Config.ENGAGEMENT_RANGE + defender_radius + absorber_radius + 0.001)
                    if Movement.distance(candidate.position, defender.position) > max_move + reach_slack then
                        return false
                    end
                    -- S271 (fix round): REFUSE ONLY ON PROOF. A cheap sample of
                    -- landing points (Spells._rush_landing_point: slot 2's own
                    -- test, the move's curve search skipped, at most
                    -- 10 points) is a fast ACCEPT; when it
                    -- finds nothing the ally is refused only when
                    -- Spells._rush_enclosed PROVES no legal point exists (its
                    -- base is ringed by bases it cannot pass, and nothing inside
                    -- the ring is nearby the defender) -- the boxed-in ally of
                    -- the S270 games. Anything else is listed, as before S271:
                    -- the drop's full search decides. Also what makes the card
                    -- unoffered when no ally qualifies (is_reaction_live probes
                    -- slot 1).
                    -- S271 fix round 2: the verdict is kept for the life of ONE
                    -- slot build (`scan_cache`, a plain table the synth passes
                    -- down -- Phases._unit_slot_synth), so its scan, its paint
                    -- and the walk's pre-check pay the probe once.
                    local key = "rush:" .. tostring(unit_id)
                    if type(scan_cache) == "table" and scan_cache[key] ~= nil then
                        return scan_cache[key]
                    end
                    local verdict = Spells._rush_landing_point(unit_id, trigger_context) ~= nil
                        or not Spells._rush_enclosed(unit_id, defender_id)
                    if type(scan_cache) == "table" then
                        scan_cache[key] = verdict
                    end
                    return verdict
                end,
            },
            {
                kind = "position",
                -- S34 fix round [4]: the BOUNDS parenthetical only. The
                -- renderer appends the one drag instruction, naming the
                -- concrete standee ("-- drag <ally> to the destination");
                -- a drag clause here painted the instruction twice.
                prompt = "Rush of Salvation (within 2x SPD, ending nearby the defender)",
                -- Mirrors the resolver clause for clause, so a bad drop
                -- RE-PROMPTS instead of casting-then-silently-failing. PURE --
                -- a re-raised slot calls it again on the next drop.
                position_filter = function(dest, answers, _per_slot, _pk, trigger_context)
                    -- S35 5a, same refusal as slot 1's candidate_filter (the
                    -- mirror invariant): no trigger, no attack to absorb.
                    if not trigger_context then
                        return false, "Rush of Salvation: no attack to respond to"
                    end
                    -- S271: the clauses live in Spells._rush_point_ok, which
                    -- slot 1 searches with (one test, two slots).
                    return Spells._rush_point_ok(answers and answers[1], dest, trigger_context)
                end,
            },
        },
    },
    -- "After a player makes an attack roll, choose one: that attack has +3 ACC /
    -- that attack has -3 ACC."
    --
    -- S33 Stage F, and the cheapest of the eleven: the choice is context-free, so
    -- it is a two-option `mode` slot and needs no new machinery at all.
    ["Brewing Fate"] = {
        spell_type = "swift",
        echo_cost = 2,
        effect = "brewing_fate",
        -- S257 (owner, 2026-12-16): "a player", so the attacker's seat may play it on its own roll too
        -- (SpellsSwift's after_attack_roll second pass).
        timing = { window = "after_attack_roll", any_seat = true },
        target_slots = {
            {
                kind = "mode",
                prompt = "Brewing Fate: shift the attack roll which way?",
                options = {
                    { value = "plus", label = "+3 ACC to that attack" },
                    { value = "minus", label = "-3 ACC to that attack" },
                },
            },
        },
    },
    -- "After a player makes an attack roll, roll an extra die. Use either of
    -- the die results to resolve the attack." The RESPONDER rolls the extra
    -- die (the target's owner, or since S257 the attacker's owner in the
    -- window's second pass -- spells_swift.lua's responder derivation).
    --
    -- S34 Stage G -- the roll-then-offer ruling (S33), and the reason this card
    -- was the LAST one out of SpellsSwift.SUPPRESSED_REACTIONS: its two options
    -- cannot EXIST until the extra die has been rolled, and a slot `options`
    -- function is called up to three times per offer (walk scan, prompt paint,
    -- liveness probe) -- so rolling inside `options` is either impure or rolls
    -- a die during a scan of a card the seat never plays. The roll is therefore
    -- its own slot (kind = "roll", raised mid-walk on the Combat.roll_die
    -- seam), and the offer is a PURE function of answers + trigger_context.
    --
    -- S276 (owner ruling 2026-12-21, "pay before looking"): the roll slot
    -- COMMITS the cast (Phases.slot_commits_cast). The walk stops in front of
    -- it, the reactive door pays the 2 echo, its nested counter window opens,
    -- and only then is the extra die rolled; the mode prompt after it is
    -- compelled. This overrules S34 Stage G's "a cancelled offer wastes the
    -- roll" and its fix-round [16] corollary (picking "original" was dominated
    -- by a free cancel): the look is paid for now.
    --
    -- ⚠️ STACKED CASTS, RULED (S34 fix round [1]). Two copies are deck-legal
    -- (elite = 2 per game_rules.md) and the chain re-check can offer the
    -- second on the SAME window with the SAME context. On any cast, option 1
    -- names the EFFECTIVE standing die -- new_die_value when an earlier copy
    -- substituted, else the original die_value -- and its value stays
    -- "original", which the resolver reads as KEEP THE STANDING RESULT
    -- (substitute nothing). "Either of the die results" on a second copy
    -- therefore means {standing result, fresh extra}: once the first roll has
    -- been substituted away, no later copy can resurrect it.
    ["Fortune's Favor"] = {
        spell_type = "swift",
        echo_cost = 2,
        effect = "fortunes_favor",
        -- S257 (owner, 2026-12-16): "a player", as Brewing Fate.
        timing = { window = "after_attack_roll", any_seat = true },
        target_slots = {
            { kind = "roll", prompt = "Fortune's Favor — roll the extra die" },
            {
                kind = "mode",
                prompt = "Fortune's Favor — use which result?",
                -- PURE: reads only answers[1] (the extra roll, slot 1's
                -- answer) and the trigger context it is handed. See the
                -- header -- purity is the whole reason the roll is slot 1.
                --
                -- S34 fix round [1]: the keep button names the EFFECTIVE
                -- standing die -- an earlier copy's new_die_value outranks
                -- the raw die_value, which the engine would no longer
                -- deliver (see the stacked-casts ruling in the def header).
                options = function(answers, _per_slot, trigger_context)
                    local standing = trigger_context and (trigger_context.new_die_value or trigger_context.die_value)
                    return {
                        { value = "original", label = "Keep current roll (" .. tostring(standing) .. ")" },
                        { value = "new", label = "Extra roll (" .. tostring(answers and answers[1]) .. ")" },
                    }
                end,
            },
        },
    },

    -- ===== Phase 2F-2: Complex Swifts =====
    ["Echo of Sarstan"] = {
        spell_type = "swift",
        echo_cost = 3,
        effect = "echo_of_sarstan",
        timing = {
            window = "damage_about_to_be_dealt",
            filter = function(ctx)
                return ctx.source == "attack"
            end,
        },
    },

    -- ===== Phase 2F-2: Damage-Response / Action-Response Swifts =====
    -- S126: answered AFTER the damage lands, in the `damage_suffered` window
    -- (Combat.apply_damage). July 2026 FAQ p22, RETRIBUTION: "Q: Can I play
    -- Retribution before suffering damage? A: No." and "If a unit suffers more
    -- damage than its health, does this spell deal to the attacker the full
    -- damage inflicted or only their remaining health? A: The full damage
    -- inflicted." -- the window's `amount` is the damage that landed, overkill
    -- included. (Until S126: `damage_about_to_be_dealt`, the raw amount.)
    ["Retribution"] = {
        spell_type = "swift",
        echo_cost = 3,
        effect = "retribution",
        timing = {
            window = "damage_suffered",
            filter = function(ctx)
                return ctx.source == "attack"
            end,
        },
    },
    -- "After an enemy resolves an action or ability by spending 1 AP, an ally
    -- performs that same action or ability."
    --
    -- S33 Stage F built the attack half. S57 / CA-39 (owner rulings R-S57-1)
    -- delivers the printed text: the window is raised by the three 1-AP
    -- emitters (perform_attack, _action_move's tail, _action_skill's callback;
    -- `ap_cost` is the real spend, so a charge or a free action never opens
    -- it), the mirrored ATTACK is the caster's pick among the ally's legal
    -- targets of the same type (no longer forced at the actor), the mirrored
    -- MOVE is a granted move, and a mirrored ABILITY is LENT -- any ally may
    -- perform it, at the level the enemy used, whether or not it owns the
    -- skill. The resolver (effects/spells_swift.lua) drives the granted
    -- prompts on the caster's seat; the slot asks here, one step earlier,
    -- whether the ally could perform that kind of action at all, so the card
    -- is never offered as a 3-echo click into "no valid target".
    --
    -- Not every 1-AP skill can be lent: `APSkills.grant_refusal` keeps Curse /
    -- Pray (per-level cap on the actor's activation) and Battle Cry / Spell
    -- Focus (they write onto the ENEMY's current_activation) out of every
    -- granted path, so the card is simply not offered on those triggers --
    -- recorded in G25 as a residual, not a defect of the lending rule.
    ["Arcane Mirroring"] = {
        spell_type = "swift",
        echo_cost = 3,
        effect = "arcane_mirroring",
        timing = {
            window = "action_resolved",
            filter = function(ctx)
                -- The grant entry the mirror drives lives in the actor's
                -- activation; with none live there is nowhere to park it.
                return ctx.ap_cost == 1 and State.current_activation ~= nil
            end,
        },
        target_slots = {
            {
                kind = "unit",
                prompt = "Which ally repeats that action?",
                filter = "owned_allies",
                candidate_filter = function(unit_id, _answers, _per_slot, _pk, trigger_context)
                    return Spells.mirror_candidate_ok(unit_id, trigger_context)
                end,
            },
        },
    },
    -- ===== Phase 2F-2: Activation-Disruption Swifts =====
    ["Curse of Lethargy"] = {
        spell_type = "swift",
        echo_cost = 3,
        effect = "curse_of_lethargy",
        timing = { window = "enemy_activation_start" },
    },
    ["Dreadheart's Presence"] = {
        spell_type = "swift",
        echo_cost = 4,
        effect = "dreadheart_presence",
        timing = { window = "enemy_activation_start" },
    },
    -- "Refresh an ally. (It can be activated again later during this action
    -- phase.)"
    --
    -- S33 Stage F, and the only one of the four buildable with zero new
    -- machinery and no trigger context at all -- the ally is chosen on its own
    -- terms. `endless_rage` refuses a unit that is not the caster's and not
    -- exhausted, so the slot asks exactly that and nothing is offered when the
    -- responder has no exhausted ally to refresh.
    ["Endless Rage"] = {
        spell_type = "swift",
        echo_cost = 5,
        effect = "endless_rage",
        -- R28-h (S79 F1): NO `timing` -- "Refresh an ally" names no trigger,
        -- so it is a PROACTIVE swift: the active player casts it from their
        -- own menu, the other seat from the R-28 quiet-point window. Register
        -- R-4 / S33 had pinned it to `action_phase_any`'s single fire point
        -- (activation start) to avoid stomping the decision slot from six
        -- places; the quiet-point window is exactly that machinery, so the
        -- rationale is superseded (see _PROACTIVE_WINDOWS in spells_swift.lua).
        target_slots = {
            {
                kind = "unit",
                prompt = "Refresh which ally?",
                filter = "owned_allies",
                candidate_filter = function(unit_id)
                    local unit = State.units[unit_id]
                    return (unit ~= nil and unit.exhausted == true)
                end,
            },
        },
    },
    ["Seize the Initiative"] = {
        spell_type = "swift",
        echo_cost = 3,
        effect = "seize_initiative",
        timing = { window = "first_activator_declared" },
    },

    -- ===== Phase 2E-2: Moderate Channel Spells =====
    ["Second Wind"] = {
        spell_type = "channel",
        echo_cost = 3,
        effect = "second_wind",
        target_filter = "allies",
    },
    -- "Deal 2 damage to all units on a single terrain piece."
    -- S35 Stage C (G4): a card_name slot whose options enumerate
    -- State.terrain_pieces -- the panel already carries arbitrary values
    -- (dreadful_command ships unit ids; number slots ship numbers), so
    -- value = entry.guid lands at targets[1] exactly as the resolver reads it.
    -- No terrain -> options {} -> the liveness mirror withholds the card.
    ["Nature's Wrath"] = {
        spell_type = "channel",
        echo_cost = 2,
        effect = "natures_wrath",
        target_slots = {
            {
                kind = "card_name",
                prompt = "Nature's Wrath -- deal 2 to all units on which terrain piece?",
                options = function()
                    local out = {}
                    for i, e in ipairs(State.terrain_pieces or {}) do
                        -- paintable_options drops a guid-less entry safely.
                        table.insert(out, {
                            value = e.guid,
                            label = ((e.card_name ~= "" and e.card_name) or "Terrain") .. " #" .. i,
                        })
                    end
                    return out
                end,
            },
        },
    },
    ["Corpse Explosion"] = {
        spell_type = "channel",
        echo_cost = 2,
        effect = "corpse_explosion",
        target_filter = "owned_allies",
    },
    -- "Choose a single point on the battlefield. Deal 5 damage to all units
    -- within 3 inches of that point."
    --
    -- S35 Stage D2 (G5). ONE slot: the blast centre, as the FREE position
    -- variant (kind="position", free=true -- the engine spawns a neutral
    -- target marker; there is no anchor unit to drag). NO position_filter:
    -- "a single point on the battlefield" IS the walk's default
    -- battlefield-bounds clause, so the def authors no rule of its own.
    -- Slot order matches the resolver: targets[1] = {x, y, z}.
    ["Cataclysmic Blast"] = {
        spell_type = "channel",
        echo_cost = 4,
        effect = "cataclysmic_blast",
        target_slots = {
            {
                kind = "position",
                free = true,
                -- S35, measured at the table: the free-position RENDERER
                -- appends its own "drag the target marker to the destination",
                -- and a compelled slot appends a third clause after that. A def
                -- prompt that also says "drag the marker" reads as a triple.
                -- The def names WHAT the point is; the renderer says HOW.
                prompt = "Cataclysmic Blast -- the blast centre",
            },
        },
    },
    ["Heartstab Blast"] = {
        spell_type = "channel",
        echo_cost = 2,
        effect = "heartstab_blast",
        target_filter = "allies",
    },
    ["Adrenaline Rush"] = {
        spell_type = "channel",
        echo_cost = 3,
        effect = "grant_ap_action",
        ap_budget = 1,
        target_filter = "allies",
    },
    ["Unstoppable Rush"] = {
        spell_type = "channel",
        echo_cost = 4,
        effect = "grant_ap_action",
        ap_budget = 2,
        -- S151 (owner ruling 2026-11-20, game_rules.md 6.7): "an action ...
        -- that costs up to 2AP" includes a charge (6.4) and a shift (6.5).
        -- Set by this card's text, never inferred from the budget.
        allow_charge = true,
        allow_shift = true,
        target_filter = "allies",
    },
    -- "An ally performs a melee attack. Then the defender performs a melee
    -- attack against that ally."
    ["Trial of Stone"] = {
        spell_type = "channel",
        echo_cost = 2,
        effect = "trial_of_stone",
        -- S292 fix round (ring E1): Dreadheart's Presence, before payment.
        refuse_targets = function(targets)
            return Spells.refuse_banned_attacker(targets)
        end,
        -- S31 Stage B: the slot-1 sugar, kept for the readers that never see
        -- target_slots (Phases._valid_discard_spells' has_target, the Spell
        -- Recall listing). The walk reads target_slots and never this.
        target_filter = "allies",
        target_slots = {
            {
                kind = "unit",
                filter = "allies",
                prompt = "Trial of Stone -- which ally attacks?",
                -- S292 fix round (ring E1): "An ally performs a melee attack" --
                -- not the active unit under Dreadheart's Presence ("cannot
                -- perform attacks"). The card says nothing of an ally that
                -- cannot attack, so it is not a legal performer: refused at the
                -- walk, before the cast is paid.
                candidate_filter = function(unit_id)
                    return not (Actions and Actions.attack_banned and Actions.attack_banned(unit_id))
                end,
            },
            {
                kind = "unit",
                filter = "enemies",
                prompt = "Trial of Stone -- which enemy does it attack?",
                -- 🔴 THE ONLY ENFORCEMENT OF THE WORD "MELEE" ON THIS CARD.
                -- `_resolvers["trial_of_stone"]` validates the two SIDES (S31
                -- follow-up) and nothing else: it rolls and calls
                -- Combat.resolve_attack(ally, defender, "melee", die) at
                -- whatever range it is handed, so an out-of-reach defender is
                -- not refused there, it is attacked across the board.
                --
                -- `Combat.validate_melee_attack` rather than a hand-rolled
                -- distance, so the picker inherits Reach, Ranged Only and line
                -- of effect for free and cannot drift from the attack it is
                -- about to drive.
                candidate_filter = function(unit_id, answers)
                    local ally_id = answers and answers[1]
                    if not ally_id or not State.units[ally_id] or not State.units[unit_id] then
                        return false
                    end
                    local check = Combat.validate_melee_attack(ally_id, unit_id)
                    return (check and check.valid) and true or false
                end,
            },
        },
    },
    -- "An ally equipped with an item performs a ranged attack with +2 POW
    -- against an enemy within 6 inches. After resolving the attack, return the
    -- equipped item to its owner's hand."
    ["Rebounding Throw"] = {
        spell_type = "channel",
        echo_cost = 2,
        effect = "rebounding_throw",
        -- S292 fix round (ring E1): Dreadheart's Presence, before payment.
        refuse_targets = function(targets)
            return Spells.refuse_banned_attacker(targets)
        end,
        -- S31 Stage B: slot-1 sugar. See Trial of Stone above.
        --
        -- ⚠️ `allies` IS LOAD-BEARING TWICE. Besides being the printed rule, it
        -- is what keeps the resolver's tail honest: the card says the item
        -- returns to "its owner's hand", but the resolver does
        -- `table.insert(State.players[player_key].hand, attachment_name)` with
        -- the CASTER's key. Owner and caster are the same seat only because
        -- this slot is `allies` — widening it to `any_unit` so a seat could
        -- throw an ENEMY's gear would also start STEALING the card. The
        -- resolver now refuses an enemy thrower itself (S31 follow-up), which
        -- closes the SCRIPTED route to that theft. The resolver's guard is
        -- hardcoded to "ally" rather than read off this filter, so widening the
        -- filter here would no longer widen the theft — it would paint targets
        -- the resolver then refuses with a chat line. Both halves change
        -- together or neither does.
        target_filter = "allies",
        target_slots = {
            {
                kind = "unit",
                filter = "allies",
                prompt = "Rebounding Throw -- which ally throws an item?",
                -- 🔴 SLOT 3 IS MANDATORY AND EXCLUDES RELICS, so an ally
                -- carrying nothing but a relic would answer slots 1 and 2 and
                -- then strand the walk at slot 3 ("No items to choose") — two
                -- clicks spent, nothing cast, and indistinguishable from a bug.
                -- Same non-relic test the item branch applies, so the two
                -- cannot disagree.
                -- S292 fix round (ring E1): and not the active unit under
                -- Dreadheart's Presence ("cannot perform attacks"; the card is
                -- silent on a thrower that cannot attack): not a legal thrower.
                candidate_filter = function(unit_id)
                    if Actions and Actions.attack_banned and Actions.attack_banned(unit_id) then
                        return false
                    end
                    return _has_non_relic_item(unit_id)
                end,
            },
            {
                kind = "unit",
                filter = "enemies",
                prompt = "Rebounding Throw -- which enemy within 6 inches?",
                -- S110: printed when this slot comes up empty (phases.lua's
                -- slot walk). Slot 1 screens only the item, so a thrower with
                -- RNG 0 -- most units -- reaches here with no enemy to offer.
                empty_reason = "the thrower needs line of sight to an enemy within 6 inches (any RNG, 0 included: "
                    .. "the card's 6 inches is the throw's range), and a unit whose RNG is printed '-' can never "
                    .. "make a ranged attack",
                -- 🔴 THE ONLY ENFORCEMENT OF EITHER RULE. The resolver
                -- re-checks the SIDES (S31 follow-up) and nothing else — not
                -- the range, not the item, not the attack — it rolls and calls
                -- Combat.resolve_attack(ally, enemy, "ranged", die).
                -- Rim-to-rim via Movement.is_within, never a raw centre
                -- distance, and anchored on the ALLY (answers[1]) rather than
                -- on the caster, who need not be the thrower.
                --
                -- HISTORY: S31 Stage B fix round F17 made
                -- `Combat.validate_ranged_attack` the second conjunct (the
                -- thrower needed RNG above 0, and the band was min(RNG, 6)
                -- inches). Before it the predicate was a bare distance test
                -- with no line of sight. The ruling below replaces the RNG half;
                -- the line-of-sight half stays. The printed 6 stays the first
                -- conjunct: a 10 RNG archer never throws past it.
                --
                -- 🔴 AMENDED 2026-12-06 by the owner's ruling (docs/decisions.md, "Rebounding Throw"): "it should
                -- allow it even for melee only units". The thrower's RNG no longer gates the throw: the card's
                -- printed 6 inches is its range for every thrower (an RNG 0 unit throws 6", an RNG 3 unit 6", an
                -- RNG 12 unit still 6"). Kept: an enemy (Combat.validate_ranged_attack's owner clause), a thrower
                -- whose RNG / ACC / POW is not printed '-' (Combat.has_ranged_stats: RB "RNG '-' -> cannot make
                -- ranged attacks ever"), and the ranged geometry -- line of sight (Pinpoint), Obscuring /
                -- Veilpiercer -- through the one geometry clause at rng = 6.
                candidate_filter = function(unit_id, answers)
                    local ally_id = answers and answers[1]
                    if not ally_id or not State.units[ally_id] or not State.units[unit_id] then
                        return false
                    end
                    if State.units[ally_id].owner == State.units[unit_id].owner then
                        return false
                    end
                    if not Movement.is_within(ally_id, unit_id, 6) then
                        return false
                    end
                    if not Combat.has_ranged_stats(ally_id) then
                        return false
                    end
                    local check = Combat.validate_attack_geometry(ally_id, unit_id, "ranged", { rng = 6 })
                    return (check and check.valid) and true or false
                end,
            },
            {
                kind = "item",
                -- 🔴 `on_slot = 1`, NOT THE DEFAULT. The item branch sources its
                -- options from `per_slot[slot.on_slot or (i - 1)]`, and i - 1
                -- here is slot 2 — the ENEMY. On a board where the enemy happens
                -- to carry something, the default silently offers THEIR kit and
                -- the resolver then unequips that name from the ALLY
                -- (EffectRegistry.unequip_attachment(ally_id, ...)) and pushes
                -- it into the caster's hand: a card conjured out of nothing, no
                -- error, full echo. On a board where they carry nothing it
                -- merely aborts the whole cast.
                on_slot = 1,
                -- cards.lua calls this an "item"; the item/relic split is
                -- enforceable nowhere else, and the resolver would happily
                -- return a relic to hand.
                exclude_relics = true,
                prompt = "Rebounding Throw -- which item is thrown and returned?",
            },
        },
    },
    -- "Place a unit anywhere within 5 inches of its current position ignoring
    -- obstacles." A UNIT, not one of yours -- pulling an enemy out of position
    -- is half of what the card is for, so `any_unit`.
    --
    -- S34 Stage H. Until the slots landed, a targetless cast fell straight
    -- through to play_spell with an EMPTY array: 3 echo charged, the
    -- resolver's `not target_id` guard returned, nothing printed -- the
    -- charges-and-lies shape.
    ["Telekinesis"] = {
        spell_type = "channel",
        echo_cost = 3,
        effect = "telekinesis",
        target_slots = {
            {
                kind = "unit",
                filter = "any_unit",
                prompt = "Telekinesis -- choose a unit to move",
                -- S205 fix round (review F2): the place is the whole effect, so
                -- an enemy Heavy unit (it ignores the caster's place) is no
                -- target; the resolver's own gate stays as the backstop.
                candidate_filter = function(unit_id, _answers, _per_slot, pk)
                    return Spells.heavy_move_refusal(unit_id, pk) == nil
                end,
                refused_note = function(_answers, _per_slot, _trigger_context, pk)
                    return Spells.heavy_move_note(pk)
                end,
            },
            {
                kind = "position",
                -- S34 fix round [4]: bounds only -- the renderer owns the
                -- drag clause. See Rush of Salvation.
                prompt = 'Telekinesis (within 5")',
                -- Mirrors the resolver's one clause: centre displacement from
                -- the unit's CURRENT position <= 5" + epsilon
                -- (Movement.to_inches over distance_to_position). The logical
                -- position is still PRE-drag at filter time, so the filter
                -- and the resolver measure the same origin. PURE.
                position_filter = function(dest, answers)
                    local target_id = answers and answers[1]
                    if not target_id or not State.units[target_id] then
                        return false, "Telekinesis: that unit is no longer on the battlefield"
                    end
                    local dist_inches = Movement.to_inches(Movement.distance_to_position(target_id, dest))
                    if dist_inches > 5 + 0.001 then
                        return false, "Telekinesis: the destination is more than 5\" from the unit's current position"
                    end
                    -- S62 (CA-17), §14.5 Place: there must be ROOM for the base
                    -- (fully on the battlefield, no model or husk, no tall /
                    -- short region) or the seat re-picks. The card's "ignoring
                    -- obstacles" is the PATH; the endpoint must still be
                    -- valid. The resolver mirrors this through
                    -- Movement.teleport_unit's own refusal.
                    local ok, why = Movement.place_point_ok(target_id, dest)
                    if not ok then
                        return false, "Telekinesis: " .. tostring(why)
                    end
                    return true
                end,
            },
        },
    },
    -- "Swap the positions of two units that are within 10 inches from each
    -- other." Two UNITS, not two of yours -- an enemy pair is a legal swap and
    -- is most of what the card is for, so `any_unit` on both slots.
    ["Amblis Transposition"] = {
        spell_type = "channel",
        echo_cost = 4,
        effect = "amblis_transposition",
        -- S31 Stage B: slot-1 sugar. See Trial of Stone above.
        target_filter = "any_unit",
        target_slots = {
            {
                kind = "unit",
                filter = "any_unit",
                prompt = "Amblis Transposition -- choose the first unit",
                -- S205 fix round (review F2): a swap with an enemy Heavy unit
                -- does not happen at all, so neither slot offers one.
                candidate_filter = function(unit_id, _answers, _per_slot, pk)
                    return Spells.heavy_move_refusal(unit_id, pk) == nil
                end,
                refused_note = function(_answers, _per_slot, _trigger_context, pk)
                    return Spells.heavy_move_note(pk)
                end,
            },
            {
                kind = "unit",
                filter = "any_unit",
                prompt = "Amblis Transposition -- choose the unit to swap it with",
                refused_note = function(_answers, _per_slot, _trigger_context, pk)
                    return Spells.heavy_move_note(pk)
                end,
                -- Both halves of the card's one restriction, plus the one the
                -- card does not print because it is unthinkable at a table:
                -- the resolver does NOT check that the two ids differ, so an
                -- unfiltered slot 2 would re-offer the unit slot 1 named and let
                -- a seat spend 4 echo swapping a unit with itself.
                --
                -- Anchored on answers[1], NOT on the caster. Measuring from the
                -- caster would offer pairs the resolver's own
                -- `Movement.is_within_distance(unit_a, unit_b, 10)` then refuses -- 4 echo
                -- for nothing, nothing printed. Rim-to-rim, matching it exactly.
                candidate_filter = function(unit_id, answers, _per_slot, pk)
                    local anchor = answers and answers[1]
                    if not anchor or unit_id == anchor then
                        return false
                    end
                    if Spells.heavy_move_refusal(unit_id, pk) then
                        return false
                    end
                    if not State.units[anchor] or not State.units[unit_id] then
                        return false
                    end
                    -- S235 (owner ruling 2026-12-10, the card wins): "ignoring obstacles" -- distance only, no
                    -- line of effect, exactly as the resolver measures.
                    if not Movement.is_within_distance(anchor, unit_id, 10) then
                        return false
                    end
                    -- S62 (CA-17), §14.5 Swap; S289 (December 2026 FAQ p18):
                    -- a base that does not fit at the other's point lands at
                    -- the nearest point it fits; refused only when there is
                    -- none (Movement.swap_points). The resolver reads the same.
                    return (Spells._amblis_fit_ok(anchor, unit_id))
                end,
            },
        },
    },
    -- "An ally performs a shift that can pass over and trace LoS through any
    -- unit. Deal 3 damage to each unit it passes over this way."
    --
    -- S34 Stage H: same charges-and-lies repair as Telekinesis above -- the
    -- sugar alone routed a targetless cast into a resolver that read
    -- targets[2] and returned.
    ["Trample Through"] = {
        spell_type = "channel",
        echo_cost = 3,
        effect = "trample_through",
        -- S31 Stage B slot-1 sugar, KEPT: has_target and the Spell Recall
        -- listing read it. See Trial of Stone.
        target_filter = "allies",
        target_slots = {
            {
                kind = "unit",
                filter = "allies",
                prompt = "Trample Through -- choose the ally that shifts",
                -- The resolver returns early on spd nil or "-" (the
                -- stationary sentinel): a unit that cannot shift at all.
                -- The sentinel MUST stay on the RAW stat: effective_stat
                -- returns 0 for "-" (combat.lua) and would conflate
                -- "stationary" with "debuffed to 0" -- and a debuffed-to-0
                -- ally is still a legal pick (a zero-length shift passes
                -- the bound below), so candidacy has no effective-SPD
                -- clause of its own (S35 4a: the effective read lives in
                -- slot 2 and the resolver, where a distance is bounded).
                -- PURE.
                candidate_filter = function(unit_id)
                    local unit = State.units[unit_id]
                    local spd = unit and unit.stats and unit.stats.spd
                    if not spd or spd == "-" then
                        return false
                    end
                    return true
                end,
            },
            {
                kind = "position",
                -- S34 fix round [4]: bounds only -- the renderer owns the
                -- drag clause. See Rush of Salvation.
                prompt = "Trample Through (within SPD, along the trample path)",
                -- Mirrors the resolver clause for clause (S35 4a+4b): the
                -- raw nil/"-" sentinel FIRST (see slot 1), then centre
                -- displacement <= EFFECTIVE SPD + epsilon (the shape
                -- Movement.validate_shift uses -- a Forced-March buff
                -- widens the shift, a debuff shrinks it), then the shift-
                -- legality line: TERRAIN blocks (tall or short), units are
                -- waived by the card's own words ("a shift that can pass
                -- over and trace LoS through any unit" -- has_shift_los is
                -- exactly that line: terrain regions only, no model layer,
                -- S65 G33), and the ally cannot finish with its base inside
                -- an obstacle (validate_shift's destination-overlap
                -- clause). PURE.
                position_filter = function(dest, answers)
                    local ally_id = answers and answers[1]
                    local ally = ally_id and State.units[ally_id]
                    local raw_spd = ally and ally.stats and ally.stats.spd
                    if not raw_spd or raw_spd == "-" then
                        return false, "Trample Through: that ally cannot shift"
                    end
                    local spd = Combat.effective_stat(ally_id, "spd")
                    local dist = Movement.to_inches(Movement.distance(ally.position, dest))
                    if dist > spd + 0.001 then
                        return false, "Trample Through: the shift is longer than the ally's SPD"
                    end
                    -- S142: the ally's ID, so "Only units on this terrain can
                    -- trace line of sight through it" (SKILL_DB "Obscuring")
                    -- waives a mire its base stands on; a line only the mire
                    -- screens says so (validate_shift's own words).
                    local line = Movement.has_shift_los(ally.position, dest, ally_id)
                    if not line.clear then
                        local first = line.blockers and line.blockers[1]
                        if first and first.kind == "obscuring" then
                            return false, "Trample Through: that point is obscured by terrain"
                        end
                        return false, "Trample Through: an obstacle blocks the trample line"
                    end
                    -- S61 (CA-1): the edge is a tall obstacle too -- the
                    -- ally's base must END fully on the battlefield
                    -- (validate_shift's bounds clause; the resolver mirrors).
                    if Movement.base_in_bounds and not Movement.base_in_bounds(dest, Movement.base_radius_of(ally)) then
                        return false, "Trample Through: that point is off the battlefield"
                    end
                    if Terrain and Terrain.circle_overlaps_region then
                        local radius = Movement.base_radius_of(ally)
                        if Terrain.circle_overlaps_region(dest, radius, { tall = true, short = true }) then
                            return false, "Trample Through: the ally cannot finish inside an obstacle"
                        end
                    end
                    -- S61 (CA-2): ... nor ON another model or a husk --
                    -- validate_shift's endpoint clause. The card waives units
                    -- on the LINE only ("pass over"), never as a landing.
                    if Movement.position_blocked_by_model then
                        local blocked = Movement.position_blocked_by_model(
                            dest,
                            Movement.base_radius_of(ally),
                            { [ally_id] = true }
                        )
                        if blocked then
                            return false, "Trample Through: the ally cannot finish on another model"
                        end
                    end
                    return true
                end,
            },
        },
    },

    -- ===== Phase 2E-3: Card Manipulation Channels =====
    -- "Search your deck for a basic unit. Reveal it and add it to your hand.
    -- Shuffle your deck."
    ["Convoke"] = {
        spell_type = "channel",
        echo_cost = 2,
        effect = "convoke",
        -- S31 Stage B. NO def-level target_filter -- slot 1 is a CARD_NAME
        -- slot; see Death Undone. Same repair for has_target / Spell Recall.
        target_slots = {
            {
                kind = "card_name",
                source = "deck",
                source_owner = "caster",
                prompt = "Convoke -- search your deck for a basic unit",
                -- Mirrors `_resolvers["convoke"]` clause for clause: the same
                -- `unit or seeker` type test and the same EXACT `rank ==
                -- "basic"` string test. Picking a name the resolver then
                -- refuses costs 2 echo and prints nothing, so the two must not
                -- drift.
                --
                -- ⚠️ THE `seeker` ARM IS HALF DEAD DATA, and reproduced anyway.
                -- Every seeker row in CARD_DB ships `rank = "legendary"`
                -- (measured), so against real cards `(unit or seeker) and
                -- basic` and `unit and basic` are indistinguishable. Kept
                -- because it is the resolver's own shape: narrowing it here
                -- would be the picker deciding a rule the resolver has not.
                --
                -- ⚠️ `card` MAY BE NIL -- a pile can hold a name with no
                -- CARD_DB row (a Deck-Importer game, a renamed card). Rejected
                -- explicitly rather than indexed: the walk pcalls this, so a
                -- nil index would drop the card SILENTLY, which is the worse of
                -- the two failures. The resolver's own `if not card` arm agrees.
                card_filter = function(card)
                    if not card then
                        return false
                    end
                    if card.card_type ~= "unit" and card.card_type ~= "seeker" then
                        return false
                    end
                    return card.rank == "basic"
                end,
            },
        },
    },
    -- "Look at the top three cards of your deck. Add one to your hand, and
    -- shuffle the rest into your deck."
    -- S35 Stage C (G1): the A2 peek source. The panel paints the deduped top-3
    -- window; the resolver re-peeks and validates the keep against it before
    -- any removal.
    ["Hunter's Sense"] = {
        spell_type = "channel",
        echo_cost = 2,
        effect = "hunters_sense",
        target_slots = {
            {
                kind = "card_name",
                source = "peek",
                peek_count = 3,
                -- S35 fix round (ADJ-1): "Add one to your hand" is imperative
                -- -- once the hidden window is painted the choice is compelled
                -- (the Chaotic Bargain ruling-2 precedent; looking IS
                -- casting). Without this, a decline aborted pre-charge: a
                -- free, repeatable scry of the caster's own deck top.
                mandatory = true,
                prompt = "Hunter's Sense -- add which of the top 3 to your hand?",
            },
        },
    },
    -- "Look at the top two cards of your deck, then put any number of them on
    -- the bottom of your deck and the rest back on top in any order."
    --
    -- S35 Stage C (G2): ONE composite mode slot over the arrangement space of
    -- the peeked top-2 -- 5 values for 2 cards, 2 for 1 card. The values are
    -- POSITIONAL over the resolver's own re-peek (duplicate-name safe) and a
    -- FROZEN bot vocabulary (Stage E files it in answer_protocol.md): do not
    -- rename them. The rejected alternative (two per-card mode slots + a
    -- conditional order slot) is three prompts and an optional-middle
    -- positional-shift hazard for the same information.
    ["Rewrite Destiny"] = {
        spell_type = "channel",
        echo_cost = 2,
        effect = "rewrite_destiny",
        target_slots = {
            {
                kind = "mode",
                prompt = "Rewrite Destiny -- arrange the top two cards",
                -- S35 fix round (ADJ-1): the option labels name BOTH peeked
                -- cards, so an abort-on-decline was a free look at the top 2.
                -- "Arrange them" is imperative: once painted, compelled.
                mandatory = true,
                -- S276 (owner ruling 2026-12-21): the options name the deck top,
                -- so the slot is a look -- asked after the payment
                -- (Phases.slot_commits_cast).
                looks_at_deck = true,
                -- pk via A1 (4th argument): a quickened/reaction walk runs at
                -- a non-active pk, so the peek must never read
                -- State.active_player. Empty deck -> {} -> the mode branch
                -- aborts pre-charge and the liveness mirror withholds the card.
                options = function(_answers, _per_slot, _ctx, pk)
                    local top = Phases._peek_top(pk, 2)
                    if #top == 0 then
                        return {}
                    end
                    if #top == 1 then
                        return {
                            { value = "top", label = top[1] .. " -- back on top" },
                            { value = "bottom", label = top[1] .. " -- to the bottom" },
                        }
                    end
                    return {
                        { value = "both_top", label = "Both on top: " .. top[1] .. ", then " .. top[2] },
                        { value = "both_top_swap", label = "Both on top: " .. top[2] .. ", then " .. top[1] },
                        { value = "bottom_first", label = top[1] .. " to the bottom; " .. top[2] .. " on top" },
                        { value = "bottom_second", label = top[2] .. " to the bottom; " .. top[1] .. " on top" },
                        { value = "both_bottom", label = "Both to the bottom" },
                    }
                end,
            },
        },
    },
    -- "Roll a die: on an odd result, discard a card and draw a card; on an
    -- even result, draw two cards."
    --
    -- S35 Stage C (G6): the S34 roll kind (Fortune's Favor precedent) -- the
    -- roll is its own slot so slot 2's fields are PURE functions of answers.
    -- fn-skip on even (the discard question is never asked); fn-mandatory on
    -- odd (ruling 2: "discard a card" is FORCED, which closes the
    -- roll-then-cancel reroll-fishing hole -- the walk spends nothing on
    -- abort, so a free decline after seeing the roll would be a reroll).
    -- No skip_value: the slot is TRAILING, so a skipped even-roll contributes
    -- nothing and no later answer can shift (the Rippling hazard needs a
    -- middle slot).
    ["Chaotic Bargain"] = {
        spell_type = "channel",
        echo_cost = 2,
        effect = "chaotic_bargain",
        target_slots = {
            { kind = "roll", prompt = "Chaotic Bargain" },
            {
                kind = "card_name",
                source = "hand",
                optional = true,
                skip = function(answers)
                    return (tonumber(answers[1]) or 0) % 2 == 0
                end,
                mandatory = function(answers)
                    return (tonumber(answers[1]) or 0) % 2 == 1
                end,
                -- 🔴 B-R3: the walk enumerates the LOGICAL hand, which still
                -- holds the card being cast -- without this filter the forced
                -- discard could name Chaotic Bargain ITSELF (and the tail
                -- would then fail to find it for the spell discard). The
                -- general class: every hand-sourced slot with no type
                -- constraint must exclude its own spell by name.
                --
                -- S140: a SECOND held copy is a real card "discard a card" can
                -- take (the cast copy leaves the hand at payment, S138), so the
                -- name is offered when the hand holds two or more copies. The
                -- resolver discards one copy from the hand and the cast's tail
                -- puts the held cast copy on the discard pile, so both land.
                -- Fix round (M-1): only when the cast copy IS in the hand --
                -- `cast_info.in_hand` (Phases._walk_target_slots); a Runefold /
                -- Spell Recall cast walks with the card in the discard, so one
                -- copy in hand is already a real card.
                card_filter = function(_card, name, _answers, _per_slot, pk, _trigger, cast_info)
                    if name ~= "Chaotic Bargain" then
                        return true
                    end
                    local need = (type(cast_info) == "table" and cast_info.in_hand == false) and 1 or 2
                    local hand = pk and State.players and State.players[pk] and State.players[pk].hand
                    local copies = 0
                    for _, held in ipairs(hand or {}) do
                        if held == name then
                            copies = copies + 1
                        end
                    end
                    return copies >= need
                end,
                prompt = "Chaotic Bargain -- odd: discard a card",
            },
        },
    },
    ["Shatter"] = {
        spell_type = "channel",
        echo_cost = 2,
        effect = "shatter",
        -- S29: target_filter is kept as the slot-1 sugar so nothing that reads
        -- it (Phases._valid_discard_spells' has_target, the Spell Recall
        -- listing) changes behaviour. target_slots is what the walk reads.
        target_filter = "enemies",
        target_slots = {
            { kind = "unit", filter = "enemies", prompt = "Shatter -- choose an enemy" },
            -- The resolver gates its whole second clause on targets[2]
            -- (spells.lua:1693) and nothing has ever supplied it, so from a
            -- seat Shatter has been a 2-echo 2-damage channel whose printed
            -- second clause is dead. `optional` because the card reads
            -- "deal 2 damage AND destroy one of its equipped items": with no
            -- items it must degrade to plain damage, not stall on an empty
            -- picker. exclude_relics because cards.lua:5264 says "items", and
            -- the item/relic split (phases.lua:4920) is enforceable nowhere
            -- else -- the resolver itself would happily destroy a relic.
            {
                kind = "item",
                on_slot = 1,
                exclude_relics = true,
                optional = true,
                prompt = "Shatter -- destroy which item?",
            },
        },
    },

    -- ===== Phase 2F-3 Batch 1: Simple Channels =====
    ["Rites of Healing"] = {
        spell_type = "channel",
        echo_cost = 4,
        effect = "rites_of_healing",
        -- 🔴 NO def-level target_filter, S31 Stage B fix round F21. It carried
        -- `target_filter = "allies"` beside a MODE slot 1 -- the exact shape
        -- Dilemma of Fate's and Call to Arms' comments call impossible, and the
        -- exact defect the S29 note below describes: one-slot sugar cannot
        -- describe a card whose first answer is a mode string, and any reader
        -- that consults the sugar alone hands a unit id into the mode slot.
        -- Inert until now only because every cast door tests `target_slots`
        -- first; it was a trap laid for the next reader, not a live bug.
        --
        -- The Spell Recall listing is unaffected: both readers of the sugar test
        -- `def.target_slots or def.target_filter` (Phases._valid_discard_spells'
        -- has_target, and the bail at the top of
        -- Phases._prompt_recall_spell_target), and target_slots is still here.
        -- S29: the resolver reads targets[1] as a MODE STRING ("single" /
        -- "multi", spells.lua:1773) while the def declared target_filter
        -- alone -- so the picker opened, painted a correct-looking list of
        -- allies, handed the resolver a unit id in the mode slot, matched
        -- neither literal, fell off the end (there is no else branch) and
        -- healed nobody for 4 echo. That is worse than never opening a picker.
        target_slots = {
            {
                kind = "mode",
                prompt = "Rites of Healing -- choose one",
                options = {
                    { value = "single", label = "An ally recovers 10 health" },
                    { value = "multi", label = "Up to three allies each recover 5" },
                },
            },
            {
                kind = "unit",
                filter = "allies",
                prompt = "Rites of Healing -- choose ally",
                -- The resolver clamps at `i = 2, math.min(4, #targets)`, i.e.
                -- three allies. A picker offering four would silently drop one.
                max_targets = function(answers)
                    return answers[1] == "multi" and 3 or 1
                end,
            },
        },
    },
    -- "Defeat a non-Seeker ally you own and an enemy of the same rank or lower
    -- that are engaged with each other."
    ["Pact of Demise"] = {
        spell_type = "channel",
        echo_cost = 2,
        effect = "pact_of_demise",
        -- S31 Stage B: slot-1 sugar. See Trial of Stone above.
        target_filter = "owned_allies",
        target_slots = {
            {
                kind = "unit",
                filter = "owned_allies",
                -- 🔴 SLOT-LEVEL, NOT DEF-LEVEL. The walk resolves this field as
                -- `s_exclude or def.card_type_exclude`, so putting it on the def
                -- would also drop enemy Seekers from SLOT 2 -- a narrowing the
                -- resolver does not make and the card does not print. The
                -- printed exclusion is on the ALLY only.
                card_type_exclude = "seeker",
                prompt = "Pact of Demise -- which ally is sacrificed?",
                -- S266 (triage #16): only an ally slot 2 could pair -- engaged
                -- with an enemy (a unit the caster does not own) of the same rank
                -- or lower. With none, the walk refuses "No valid targets" before
                -- anything is spent: that is how a target spell is uncastable.
                candidate_filter = function(unit_id, _answers, _per_slot, pk)
                    local ally = State.units[unit_id]
                    if not ally then
                        return false
                    end
                    local seat = pk or ally.owner
                    for eid, e in pairs(State.units) do
                        if eid ~= unit_id and e.owner ~= seat and not e._defeating and _pact_pair_ok(unit_id, eid) then
                            return true
                        end
                    end
                    return false, "engaged with no enemy of the same rank or lower"
                end,
            },
            {
                kind = "unit",
                filter = "enemies",
                prompt = "Pact of Demise -- which engaged enemy dies with it?",
                -- BOTH remaining clauses, because either alone paints a target
                -- the resolver silently refuses at 2 echo: it re-checks
                -- Engagement.is_engaged_with(ally, enemy) AND
                -- rank_order[enemy] <= rank_order[ally], and returns without a
                -- word on either.
                --
                -- ⚠️ The comparison is `_rank_value`, which mirrors the
                -- resolver's map byte for byte INCLUDING its `or 1` tail --
                -- both now read Config.RANK_ORDER (S35 F10, see the note on
                -- _RANK_ORDER). Ranking differently here would be the worse
                -- bug, not the fix: this slot must never paint a target the
                -- resolver then silently refuses at full echo.
                candidate_filter = function(unit_id, answers)
                    local ally_id = answers and answers[1]
                    if not ally_id then
                        return false
                    end
                    return _pact_pair_ok(ally_id, unit_id)
                end,
            },
        },
    },
    ["Death's Call"] = {
        spell_type = "channel",
        echo_cost = 5,
        effect = "deaths_call",
    },
    ["Gift of Flesh"] = {
        spell_type = "channel",
        echo_cost = 1,
        effect = "gift_of_flesh",
        target_filter = "owned_allies",
    },
    -- "An opponent chooses an effect for you to resolve: an ally recovers 8
    -- health / deal 4 damage to up to two enemies."
    ["Dilemma of Fate"] = {
        spell_type = "channel",
        echo_cost = 3,
        effect = "dilemma_of_fate",
        -- NO def-level target_filter: slot 1 is a MODE slot, so there is no
        -- one-slot sugar that could describe this card. has_target reads
        -- `target_slots or target_filter`, so the Spell Recall listing is
        -- unaffected.
        target_slots = {
            {
                kind = "mode",
                -- 🔴 THE OPPONENT CHOOSES. `answered_by` is a pure player_key
                -- swap on the pending decision, and player_key is what every
                -- ownership gate in ui.lua reads. Drop it and the CASTER picks
                -- their own dilemma -- the authored rule inverted, nothing
                -- printed, and a 3-echo elite quietly upgraded to "choose one".
                answered_by = "opponent",
                -- 🔴 THE OPPONENT MAY NOT DECLINE. Ruled by the session owner,
                -- S31: "No decline -- must choose." The printed card is "an
                -- opponent CHOOSES an effect for you to resolve", not "an
                -- opponent may choose", so a Decline button would hand the
                -- non-caster a free annulment of a 3-echo elite -- strictly
                -- better for them than either printed option, and therefore the
                -- only button any opponent would ever press.
                --
                -- `mandatory` is the walk's field (phases.lua): it paints no
                -- Decline button, and a cancel answer RE-RAISES this slot
                -- instead of aborting the walk -- bounded, so a render fault
                -- cannot loop forever. An empty seat is the same case: nothing
                -- answers, the prompt stays up, and the caster's spell is not
                -- annulled by an absence.
                mandatory = true,
                prompt = "Dilemma of Fate -- choose the effect your opponent must resolve",
                options = {
                    { value = "heal", label = "One of their allies recovers 8 health" },
                    { value = "damage", label = "They deal 4 damage to up to two of their enemies" },
                },
            },
            {
                kind = "unit",
                -- ⚠️ NO `answered_by` HERE, deliberately. The opponent names the
                -- effect; the CASTER resolves it. Setting it on both would let
                -- the opponent choose which of your allies gets healed -- and a
                -- unit slot cannot be routed anyway (the walk refuses it by
                -- name, because the same key picks the candidates and would
                -- invert which units count as allies).
                prompt = "Dilemma of Fate -- choose the target",
                filter = function(answers)
                    if answers[1] == "heal" then
                        return "allies"
                    end
                    if answers[1] == "damage" then
                        return "enemies"
                    end
                    return nil
                end,
                -- The resolver's damage loop is `for i = 2, math.min(3, #targets)`
                -- -- exactly two victims. An arity of 1 makes the card half a
                -- card; an arity of 3 silently drops the third pick.
                max_targets = function(answers)
                    if answers[1] == "damage" then
                        return 2
                    end
                    return 1
                end,
            },
        },
    },
    -- "Banish a unit card from any discard pile. If you do, an ally recovers
    -- 3 health."
    --
    -- S35 Stage C (G3): slot 1 is a mode slot whose VALUES ARE PLAYER KEYS --
    -- the owner is fixed before names enumerate, which is what makes the
    -- same-name-in-both-discards case unambiguous by construction. Slot 2
    -- enumerates the chosen pile (discards are public; the hidden-pile
    -- refusal exempts them). The resolver reads OWNER-FIRST -- see the ANCHOR
    -- comment at the registry.
    --
    -- 🔴 pk, NEVER State.active_player, in both options functions (ruling 6):
    -- this card QUICKENS, so the walk can run during the opponent's
    -- activation at a non-active pk -- the exact doctrine A1 threads pk for.
    ["Consume Carcass"] = {
        spell_type = "channel",
        echo_cost = 2,
        effect = "consume_carcass",
        quicken = { condition = "unit_entered_discard" },
        target_slots = {
            {
                kind = "mode",
                prompt = "Consume Carcass -- banish a unit from whose discard?",
                options = function(_answers, _per_slot, _ctx, pk)
                    local out = {}
                    for _, owner in ipairs({ "player1", "player2" }) do
                        local n = 0
                        for _, name in ipairs(State.players[owner].discard) do
                            local c = CARD_DB and CARD_DB[name]
                            if c and (c.card_type == "unit" or c.card_type == "seeker") then
                                n = n + 1
                            end
                        end
                        if n > 0 then
                            table.insert(out, {
                                value = owner,
                                label = ((owner == pk) and "Your discard (" or "Opponent's discard (") .. n .. ")",
                            })
                        end
                    end
                    return out
                end,
            },
            {
                kind = "card_name",
                prompt = "Consume Carcass -- banish which unit card?",
                -- The options escape hatch REPLACES enumeration, so the
                -- dedupe is ours to do (the shared machinery only runs on the
                -- source path).
                options = function(answers)
                    local pile = (State.players[answers[1]] and State.players[answers[1]].discard) or {}
                    local seen = {}
                    local out = {}
                    for _, name in ipairs(pile) do
                        if not seen[name] then
                            seen[name] = true
                            local c = CARD_DB and CARD_DB[name]
                            if c and (c.card_type == "unit" or c.card_type == "seeker") then
                                table.insert(out, { value = name, label = name })
                            end
                        end
                    end
                    return out
                end,
            },
            { kind = "unit", filter = "allies", prompt = "Consume Carcass -- which ally recovers 3?" },
        },
    },
    -- "Deal 4 damage to an enemy and 2 damage to an ally."
    --
    -- 🔴 ORDER IS THE WHOLE RISK ON THIS ONE. The resolver deals 4 to targets[1]
    -- and 2 to targets[2], so an ally-then-enemy declaration dealt 4 to YOUR
    -- unit and 2 to theirs -- every unit alive, no message, full echo spent.
    --
    -- ⚠️ AMENDED, S31 follow-up: THE RESOLVER IS NO LONGER FILTERLESS. It
    -- restates both of these sides before its `apply_damage_seq` and refuses a
    -- swapped pair with a chat line, so these two slots are no longer the only
    -- thing between a scripted array and that outcome. There is no other clause
    -- on this card, so nothing is left picker-only.
    ["Ravenous Swarm"] = {
        spell_type = "channel",
        echo_cost = 3,
        effect = "ravenous_swarm",
        quicken = { condition = "ally_defeated" },
        -- S31 Stage B: slot-1 sugar. See Trial of Stone above.
        target_filter = "enemies",
        target_slots = {
            {
                kind = "unit",
                filter = "enemies",
                prompt = "Ravenous Swarm -- which enemy takes 4 damage?",
            },
            {
                kind = "unit",
                filter = "allies",
                prompt = "Ravenous Swarm -- which ally takes 2 damage?",
            },
        },
    },
    -- "Look at the top two cards of your deck. Add one to your hand and
    -- banish the other. Deal damage to an enemy equal to the cost of the
    -- banished card."
    --
    -- S35 Stage C (G1): the A2 peek source, window of 2. Slot 2 is `optional`
    -- BY RULING (contract ruling 4): with no enemies on the board the cast
    -- degrades to keep/banish only -- the resolver already tolerates a nil
    -- enemy (and a scripted "", pinned). The resolver validates the keep
    -- against its own re-peek BEFORE any removal (a bogus scripted keep used
    -- to banish BOTH peeked cards).
    --
    -- S35 fix round (ADJ-1): BOTH slots are compelled once painted. See slot
    -- 2's own note for why the ruling's literal mechanism (decline_skips) is
    -- not what landed there.
    ["Choice of Brutality"] = {
        spell_type = "channel",
        echo_cost = 3,
        effect = "choice_of_brutality",
        target_slots = {
            {
                kind = "card_name",
                source = "peek",
                peek_count = 2,
                -- S35 fix round (ADJ-1): "keep one" is imperative once the
                -- top-2 window is painted -- same compulsion as Hunter's
                -- Sense, and for the same free-scry leak.
                mandatory = true,
                prompt = "Choice of Brutality -- keep which card? (the other is banished)",
            },
            {
                kind = "unit",
                filter = "enemies",
                -- 🔴 `optional` AND `mandatory` TOGETHER, AND THE PAIR IS THE
                -- POINT (S35 fix round, ADJ-1's slot-2 half). They are not
                -- contradictory here because the walk consults them at two
                -- different moments:
                --   * `optional` is contract ruling 4 and is read BEFORE the
                --     prompt: with no legal enemy the candidate scan returns
                --     {} and the empty-candidate arm SKIPS the slot
                --     (phases.lua, the `if #candidates == 0 then if
                --     slot.optional` branch) -- the cast degrades to
                --     keep/banish at full price, exactly as before.
                --   * `mandatory` is read only once the prompt is RAISED,
                --     i.e. only when at least one legal enemy exists -- which
                --     is precisely when "Deal damage to an enemy" is
                --     imperative. A decline then re-raises the slot
                --     (Phases._prompt_spell_target's `declined()` ->
                --     _bounded_reraise) instead of aborting the walk.
                --
                -- ⚠️ THE RULING SAID `decline_skips = true, skip_value = ""`
                -- HERE AND THAT IS UNIMPLEMENTABLE, so this is the same
                -- closure by the channel the walk actually has. The A3
                -- validation refuses decline_skips on any non-card_name slot
                -- BY NAME ("only card_name slots support it", phases.lua) and
                -- refuses decline_skips + mandatory as a contradiction, so
                -- authoring the ruling's literal pair here would abort every
                -- Choice of Brutality cast at slot 2 -- the card would be
                -- uncastable. The ruling reached for decline_skips on the
                -- premise that a unit slot's decline is an UNCONDITIONAL
                -- abort; that is true only of a NON-compelled unit slot
                -- (`mandatory` on unit slots landed in the S31 fix round, for
                -- Barter's second ruling). `mandatory` therefore closes the
                -- same back door -- a post-paint decline no longer walks away
                -- with a free look at the top 2 -- and lands inside the
                -- ruling's own accepted residual (the bounded give-up abort
                -- after MAX_UNRECOGNISED_REPROMPTS refusals + the beacon).
                --
                -- What it costs relative to the ruling's wording: a decline
                -- with enemies present RE-RAISES rather than degrading the
                -- cast. That is the stricter reading of the printed clause,
                -- not a laxer one.
                optional = true,
                mandatory = true,
                prompt = "Choice of Brutality -- deal the banished card's cost to which enemy?",
            },
        },
    },

    -- ===== Phase 2F-3 Batch 2: Deployment Channels =====
    -- "Play a unit and deploy it anywhere on the battlefield."
    --
    -- S35 Stage D2 (G5). Slot order matches the resolver: [1] hand card
    -- name, [2] position (ANCHOR-filed). The card_filter is the Answer the
    -- Call shape verbatim: unit/seeker (which also excludes the cast card
    -- itself -- the B-R3 class: the logical hand still holds it during the
    -- walk) PLUS echo affordability AFTER the spell's own cost, because the
    -- resolver deducts the unit's echo once play_spell has already taken the
    -- spell's ("picker must not offer what the resolver refuses", S31
    -- doctrine). The position slot is the FREE variant; since S62 (B-17) it
    -- carries one position_filter -- the deployed BASE fully on the
    -- battlefield (the walk's default clause tests the centre +/- 0.5").
    ["Dimension Breach"] = {
        spell_type = "channel",
        echo_cost = 4,
        effect = "dimension_breach",
        -- S74 (owner ruling): the unit's echo, spent by the resolver after the
        -- payment (Spells.pay_cast_cost `reserve`).
        echo_reserve = _hand_unit_reserve,
        target_slots = {
            {
                kind = "card_name",
                source = "hand",
                source_owner = "caster",
                -- S103: "Play a unit" includes the Seeker from the Seeker zone
                -- (Phases._card_name_pile); the resolver reads the same rule.
                include_seeker = true,
                prompt = "Dimension Breach -- deploy which unit? (its echo cost is paid)",
                card_filter = function(card, name, _answers, _per_slot, pk)
                    if not card or (card.card_type ~= "unit" and card.card_type ~= "seeker") then
                        return false
                    end
                    return _hand_unit_affordable(pk, "Dimension Breach", card, name)
                end,
            },
            {
                kind = "position",
                free = true,
                -- The renderer supplies the drag instruction (see Cataclysmic
                -- Blast's slot).
                prompt = "Dimension Breach -- the deploy point",
                -- S180 (owner): a HUMAN caster drags the chosen unit's own
                -- idle model (slot 1's card) out of their tray instead of the
                -- target marker (Spells.arm_unit_drag; the HUD wording is
                -- ui.lua's). No anchor, so no ring. No idle model: the marker,
                -- as before. A bot / agent / scripted answer is a point.
                drag_unit_slot = 1,
                -- S62 (register B-17): the walk's own clause tests the CENTRE
                -- +/- 0.5"; the deployed BASE must be fully on the battlefield
                -- (§9.1). The card's standee is not claimed yet, so the radius
                -- is the headless default. The resolver makes the same read.
                position_filter = function(dest)
                    if not Movement.base_in_bounds(dest, Spells._unclaimed_base_radius()) then
                        return false, "Dimension Breach: that point is not fully on the battlefield"
                    end
                    -- S113: nor into an obstacle (the resolver repeats it).
                    local obstacle = Movement.base_obstacle_reason(dest, Spells._unclaimed_base_radius())
                    if obstacle then
                        return false, "Dimension Breach: that point " .. obstacle
                    end
                    return true
                end,
            },
        },
    },
    -- "Play a unit and deploy it as a reinforcement to an engaged ally."
    --
    -- S35 Stage C (G6). Slot order matches the resolver: [1] card name,
    -- [2] ally, [3] position (ANCHOR-filed). The position slot is ANCHORED on
    -- slot 2 (Rush of Salvation precedent). S179: a human seat answers it by
    -- dragging the new unit's OWN model (drag_unit_slot below), which stays
    -- where it lands and becomes the unit; a bot / scripted answer is a point.
    --
    -- THE METRIC IS RIM-TO-RIM <= Config.REINFORCEMENT_RANGE (S58, audit
    -- CA-21): "as a reinforcement" means the reinforcement RULE, which the
    -- deploy door has enforced base-edge to base-edge since Phase 2H. The S35
    -- text here said centre-distance, citing Movement.validate_reinforcement's
    -- centre form as "the shipped enforcement" (S35 ruling 7, made on register
    -- row S-16's false premise) -- it was not shipped anywhere (zero callers),
    -- and with ~1.15" bases a centre rule's only legal drops STACKED the
    -- summoned unit on its anchor. Both clauses now live in
    -- Spells._answer_the_call_point_ok, shared by this filter and the
    -- resolver (register D-13's overlap test, for this card).
    ["Answer the Call"] = {
        spell_type = "channel",
        echo_cost = 2,
        effect = "answer_the_call",
        -- S74: the same reserve as Dimension Breach (the unit's echo).
        echo_reserve = _hand_unit_reserve,
        target_slots = {
            {
                kind = "card_name",
                source = "hand",
                source_owner = "caster",
                -- S103: the Seeker from the Seeker zone too, as Dimension Breach.
                include_seeker = true,
                prompt = "Answer the Call -- reinforce with which unit?",
                -- unit/seeker (which also excludes the cast card itself -- the
                -- B-R3 class: the logical hand still holds it during the walk)
                -- PLUS echo affordability (ruling 5): the resolver deducts the
                -- unit's echo AFTER play_spell has already taken the spell's
                -- own cost, so the picker must not offer a unit the resolver
                -- then refuses ("picker must not offer what the resolver
                -- refuses", S31 doctrine).
                card_filter = function(card, name, _answers, _per_slot, pk)
                    if not card or (card.card_type ~= "unit" and card.card_type ~= "seeker") then
                        return false
                    end
                    -- S74: Soul Sacrifice-aware, as Dimension Breach.
                    return _hand_unit_affordable(pk, "Answer the Call", card, name)
                end,
            },
            {
                kind = "unit",
                filter = "allies",
                prompt = "Answer the Call -- to which engaged ally?",
                -- S271: and with room beside it for the new unit -- the slot-3
                -- test (Spells._answer_the_call_point_ok) on the nearby-deploy
                -- grid (Spells._nearby_deploy_point). Without it an engaged ally
                -- boxed in was listed and slot 3 offered only Cancel.
                candidate_filter = function(unit_id)
                    if not (Engagement and Engagement.is_engaged(unit_id)) then
                        return false
                    end
                    -- S271 fix round: REFUSE ONLY ON PROOF -- the 32-point grid
                    -- is a fast accept; when it finds nothing the ally is
                    -- refused only when Spells._atc_no_room proves no point
                    -- the slot-3 test could accept exists.
                    if Spells._nearby_deploy_point(unit_id) ~= nil then
                        return true
                    end
                    return not Spells._atc_no_room(unit_id)
                end,
            },
            {
                kind = "position",
                on_slot = 2,
                -- No drag clause: the renderer appends the one drag
                -- instruction (S34 fix round [4]); the parenthetical carries
                -- the bound.
                prompt = "Answer the Call (within reinforcement range of the ally)",
                -- S179 (owner): a HUMAN seat drags the NEW unit's own model
                -- (slot 1's card) out of its tray, inside the green ring round
                -- the ally (Spells.arm_unit_drag; the HUD wording is
                -- ui.lua's). The ally is not touched.
                drag_unit_slot = 1,
                -- S99 F4: kept for the answerers the S179 drag is not armed for
                -- (a bot, an agent, a scripted seat): their HUD line, and the
                -- decision context unchanged.
                drag_goal = "to where the new unit arrives (the ally then returns to its place)",
                position_filter = function(dest, answers)
                    local ok, why = Spells._answer_the_call_point_ok(answers[2], dest)
                    if not ok then
                        return false, "Answer the Call: the destination " .. why
                    end
                    return true
                end,
            },
        },
    },
    ["Duplicate"] = {
        spell_type = "channel",
        echo_cost = 5,
        effect = "duplicate",
        -- S29: the resolver reads exactly targets[1] and performs NO ownership
        -- check of its own -- it takes the target's card_name, searches the
        -- CASTER's deck (Phases._remove_from_deck(player_key, ...)) and deploys
        -- for the caster. The filter is the only enforcement of the printed
        -- "an ally you own", so any_unit here would let you copy an opponent's
        -- unit out of your own deck.
        target_filter = "owned_allies",
        -- S29 review: a DEPLOYED Seeker is never in State.players[pk].deck, so
        -- Phases._remove_from_deck always misses and the resolver hits its
        -- "no copy in deck, graceful fail" return -- 5 echo, no unit, nothing
        -- printed. Same class as Demanifest's exclusion just below, and it was
        -- missed here. NOT extended to the other owned_allies defs (Somber
        -- Surrender, Gift of Flesh, Corpse Explosion): a Seeker is a legal if
        -- unwise target for those. It is categorically dead for Duplicate
        -- alone. A normal ally whose deck copy happens to be absent stays
        -- offerable -- that is legitimate hidden information, not a dead pick.
        card_type_exclude = "seeker",
    },
    ["Demanifest"] = {
        spell_type = "channel",
        echo_cost = 6,
        effect = "demanifest",
        -- S29: printed text is "Return a non-Seeker unit ... to its owner's
        -- hand", with no side restriction, so any_unit is right -- but the
        -- vocabulary could not express "non-Seeker" until card_type_exclude
        -- (phases.lua, _get_valid_spell_targets). Without it the picker paints
        -- the enemy Seeker and the resolver refuses it silently at 6 echo.
        target_filter = "any_unit",
        card_type_exclude = "seeker",
    },
    -- "Return a non-Seeker ally you own to your hand and deploy another unit of
    -- the same rank or lower in its place without spending echo. The deployed
    -- unit equips any attachments the returned unit had."
    ["Decree of Valcaris"] = {
        spell_type = "channel",
        echo_cost = 6,
        effect = "decree_of_valcaris",
        -- S31 Stage B: the slot-1 sugar, kept for the readers that never see
        -- target_slots. See Trial of Stone. The walk reads target_slots and
        -- never this.
        target_filter = "owned_allies",
        target_slots = {
            {
                kind = "unit",
                filter = "owned_allies",
                -- ON THE SLOT, not on the def. A def-level value is inherited
                -- by every unit slot through `s_exclude or def.card_type_exclude`
                -- (phases.lua), and while Decree's other slot is a card_name
                -- slot that never reads it, the wave-1 lesson stands: a
                -- legality string authored at def level travels.
                --
                -- 🔴 AND IT IS THE ONLY PLACE "NON-SEEKER" IS ENFORCED BEFORE
                -- THE CLICK. The resolver does re-check (`ally_card.card_type
                -- == "seeker"` -> return), so a wrong filter here costs 6 echo
                -- -- the most expensive channel in the game -- and prints
                -- nothing at all.
                card_type_exclude = "seeker",
                prompt = "Decree of Valcaris -- which ally returns to your hand?",
            },
            {
                kind = "card_name",
                source = "hand",
                source_owner = "caster",
                prompt = "Decree of Valcaris -- deploy which unit in its place?",
                -- 🔴 THE SPELL BEING CAST IS STILL IN THE LOGICAL HAND while
                -- the walk runs -- nothing removes it until the resolution tail
                -- -- so this enumeration SEES "Decree of Valcaris" itself. The
                -- rank clause does not save you: the Decree row carries NO rank
                -- and `_rank_value`'s `or 1` tail (like the resolver's) scores
                -- an absent rank as BASIC, so it would be offered as a
                -- replacement for any basic ally. It is the card_type half that
                -- excludes it, and nothing else.
                --
                -- 🔴 THE card_type HALF WAS PICKER-ONLY ENFORCEMENT UNTIL S35.
                -- `_resolvers["decree_of_valcaris"]` checked that the named
                -- card EXISTS in CARD_DB and that its rank fits, and never
                -- once asked what KIND of card it was -- it returned the ally,
                -- removed the named card from the hand, and handed the name
                -- straight to `Spells._deploy_unit`.
                --
                -- MEASURED then, dispatching { "a1", "Scout's Boots" } (an
                -- attachment; no rank clause can stop it, Scout's Boots is
                -- BASIC): the ally left State.units, its card landed in hand,
                -- "Scout's Boots" was consumed out of the hand, NO unit was
                -- deployed, 6 echo was spent and NOTHING was printed. The board
                -- was simply one ally down. S35 step 5d closed it: the resolver
                -- now restates this filter's card_type clause itself, so the
                -- picker is no longer the only fence on that path.
                --
                -- `unit` ONLY, never `seeker`: the printed text says "another
                -- unit" and a Seeker is never deployed from hand. Until S35 F10
                -- the rank clause could not have stopped one either -- every
                -- seeker row ships `rank = "legendary"`, which was not a key in
                -- the old `_RANK_ORDER`, so the `or 1` tail scored a Seeker as
                -- BASIC. It is a key now (Config.RANK_ORDER, value 4), but the
                -- card_type clause remains the load-bearing half.
                --
                -- The rank comparison itself goes through `_rank_value` on BOTH
                -- sides, which reproduces the resolver's map and its `or 1` tail
                -- exactly. An absent rank scores basic here and basic there, so
                -- the picker is never narrower than the rule it is enforcing.
                card_filter = function(card, name, answers)
                    if not card or card.card_type ~= "unit" then
                        return false
                    end
                    local ally_id = answers and answers[1]
                    local ally = ally_id and State.units[ally_id]
                    if not ally then
                        return false
                    end
                    return _rank_value(name) <= _rank_value(ally.card_name)
                end,
            },
        },
    },
    -- "Banish a basic or elite ally you own. If you do, you may return one
    -- unit from your discard to your hand. You may play one Spirit unit,
    -- deploying it in place of the banished ally, and it equips any
    -- attachments the banished ally had."
    --
    -- S35 Stage C (G6). Slot order matches the resolver: [1] ally, [2]/[3]
    -- card names. The two "you may" slots are `decline_skips` (A3) with ""
    -- skip_values -- the placeholders the resolver's own `~= ""` guards have
    -- expected all along, and the ONLY thing between "skip the discard
    -- return" and the Rippling arity shift (the Spirit name read at
    -- targets[2] -> wrong pile -> deploy silently lost).
    ["Deadly Bargain"] = {
        spell_type = "channel",
        echo_cost = 2,
        effect = "deadly_bargain",
        target_slots = {
            {
                kind = "unit",
                filter = "owned_allies",
                prompt = "Deadly Bargain -- banish which basic/elite ally?",
                -- Mirrors the resolver's own rank predicate, not the card's
                -- prose: a picker that offered a legendary would spend the
                -- echo and do nothing.
                candidate_filter = function(unit_id)
                    local u = State.units[unit_id]
                    local c = u and CARD_DB and CARD_DB[u.card_name]
                    return (c and (c.rank == "basic" or c.rank == "elite")) and true or false
                end,
            },
            {
                kind = "card_name",
                source = "discard",
                source_owner = "caster",
                optional = true,
                decline_skips = true,
                skip_value = "",
                prompt = "Deadly Bargain -- return a unit from your discard? (Cancel = skip)",
                card_filter = function(card)
                    return card ~= nil and (card.card_type == "unit" or card.card_type == "seeker")
                end,
            },
            {
                kind = "card_name",
                source = "hand",
                source_owner = "caster",
                optional = true,
                decline_skips = true,
                skip_value = "",
                -- S272 (owner ruling 2026-12-19, docs/decisions.md): "You may
                -- play one Spirit unit" includes a Seeker typed Spirit (Griza),
                -- from the Seeker zone -- a Seeker "can be played from the Seeker
                -- zone like a unit from hand" (game_rules §2.1), as Answer the
                -- Call / Dimension Breach (S103). The card_filter below keeps
                -- the Spirit subtype and her echo; the resolver takes her card
                -- from the zone (_locate_played_unit).
                include_seeker = true,
                prompt = "Deadly Bargain -- deploy a Spirit in its place? (Cancel = skip)",
                -- S266 (triage #2): "If you do, you may return one unit from
                -- your discard to your hand. You may play one Spirit unit" --
                -- in sequence, so the unit slot 2 returns is in the hand by
                -- now and may be the Spirit (the resolver returns it first).
                also_names = function(answers)
                    local back = answers and answers[2]
                    if type(back) == "string" and back ~= "" then
                        return { back }
                    end
                    return {}
                end,
                -- unit/seeker + the Spirit SUBTYPE (never the faction string --
                -- the Back for More lesson). Also excludes the cast card
                -- itself, a channel (B-R3 class, verified in spec).
                -- S266 (owner ruling 2026-12-18): PLUS echo affordability after
                -- the spell's own cost, as Answer the Call's slot 1 -- the
                -- resolver charges the Spirit's echo.
                card_filter = function(card, name, _answers, _per_slot, pk)
                    if
                        card == nil
                        or (card.card_type ~= "unit" and card.card_type ~= "seeker")
                        or not EffectRegistry.card_has_subtype(card, "Spirit")
                    then
                        return false
                    end
                    return _hand_unit_affordable(pk, "Deadly Bargain", card, name)
                end,
            },
        },
        -- S266: the Spirit's echo, reserved at the payment seam (the Answer the
        -- Call / Dimension Breach `echo_reserve`), read from slot 3.
        echo_reserve = function(targets)
            local card = targets and type(targets[3]) == "string" and CARD_DB and CARD_DB[targets[3]]
            if card and (card.card_type == "unit" or card.card_type == "seeker") then
                return card.echo_cost or 0
            end
            return 0
        end,
        -- S268: a scripted slot-3 answer the hand cannot supply is refused
        -- BEFORE the payment, for what it is (Spells.play_spell). The picker
        -- never offers one (it reads the hand plus slot 2's return); a scripted
        -- array naming the Seeker card (Griza is a Spirit) was refused as
        -- "insufficient echo" (its echo reserved), or with echo to spare
        -- banished the ally and deployed nothing. Not in the hand and not the
        -- card slot 2 returns from the discard -> refused, nothing spent.
        refuse_targets = function(targets, pk)
            local name = targets and targets[3]
            if type(name) ~= "string" or name == "" then
                return nil
            end
            local p = State.players[pk] or {}
            for _, c in ipairs(p.hand or {}) do
                if c == name then
                    return nil
                end
            end
            if targets[2] == name then
                for _, c in ipairs(p.discard or {}) do
                    if c == name then
                        return nil
                    end
                end
            end
            -- S272: the seat's own Seeker, in her zone (the slot's
            -- include_seeker; the resolver's _locate_played_unit), and only a
            -- Spirit: the picker never offers another Seeker, so a scripted one
            -- is refused here with nothing spent.
            if Bridge and Bridge.seeker_in_zone and Bridge.seeker_in_zone(pk, name) then
                if EffectRegistry.card_has_subtype(CARD_DB and CARD_DB[name], "Spirit") then
                    return nil
                end
                return tostring(name) .. " is not a Spirit (Deadly Bargain plays a Spirit unit)"
            end
            return tostring(name)
                .. " is not in your hand or your Seeker zone (Deadly Bargain plays the Spirit from the hand"
                .. " or a Spirit Seeker from the Seeker zone)"
        end,
    },
    -- "As an enemy is defeated, play a Fallen unit from your discard pile and
    -- deploy it in the defeated enemy's place. The deployed unit equips any
    -- relic the defeated unit had."
    --
    -- S32 Stage B. The `card_name` slot kind shipped in S31 and this def was one
    -- line away from working the whole time -- what blocked it was cast door 9
    -- (unrouted until Stage A) and the `enemy_defeated` emitter (bare until
    -- Stage B). Neither of those is in this file, which is why a def migration
    -- alone would have bought nothing.
    --
    -- 🔴 THE FILTER MIRRORS THE RESOLVER'S OWN PREDICATE, not the card's prose.
    -- `_swift_resolvers["back_for_more"]` rejects anything that is not a `unit`
    -- or `seeker` carrying the Fallen SUBTYPE (effects/spells_swift.lua), and a
    -- picker that offered a card the resolver then refused would spend the echo
    -- and do nothing -- exactly the failure S31 Stage B found twice. "Fallen" is
    -- a subtype and never a faction: `string.find(card.faction, "Fallen")`
    -- matches the FACTION "Legion of the Fallen" and so admits all 36 Legion
    -- cards instead of the 10 that actually carry the subtype.
    ["Back for More"] = {
        spell_type = "swift",
        echo_cost = 2,
        effect = "back_for_more",
        timing = { window = "enemy_defeated" },
        target_slots = {
            {
                kind = "card_name",
                source = "discard",
                source_owner = "caster",
                prompt = "Back for More: return a Fallen unit",
                card_filter = function(card, name, _answers, _per_slot, pk)
                    if type(card) ~= "table" then
                        return false
                    end
                    if card.card_type ~= "unit" and card.card_type ~= "seeker" then
                        return false
                    end
                    if not EffectRegistry.card_has_subtype(card, "Fallen") then
                        return false
                    end
                    -- S126: the unit is PAID for (July 2026 FAQ p16, BACK FOR
                    -- MORE: "Q: Do I still have to spend echo to play the unit?
                    -- A: Yes."), so only a unit the seat can pay for after this
                    -- spell's own price is offered (S31 doctrine: the picker
                    -- does not offer what the resolver refuses).
                    if type(pk) == "string" then
                        return _hand_unit_affordable(pk, "Back for More", card, name)
                    end
                    return true
                end,
            },
        },
    },

    -- ===== Phase 2F-3 Batch 3: Complex Channels =====
    -- "Look at an opponent's hand. You may choose a unit from their hand. If
    -- you do, your opponent must deploy it exhausted without spending echo.
    -- Then you gain echo equal to its cost."
    --
    -- S35 Stage D2 (G5). Slot order matches the resolver: [1] card name,
    -- [2] position (ANCHOR-filed).
    --
    -- Slot 1 is the reveal_hidden card (the A4 argued exemption: hand-only,
    -- caster-answered, publicly announced) and carries decline_skips +
    -- skip_value "" -- LOOKING IS CASTING. The walk spends nothing on abort,
    -- so a plain decline would be a repeatable FREE browse of the opponent's
    -- hand; with the flag a decline (and the empty/no-unit window, F3-1)
    -- skips into a full-price cast whose targets[1] is "", which the
    -- resolver reads as the clean no-steal path.
    --
    -- Slot 2 is the printed "your opponent MUST deploy it": the FREE
    -- position variant routed to the other seat (answered_by = "opponent" --
    -- the D1 asker relaxation exists for exactly this slot) and compelled
    -- (mandatory = true, no Cancel). It fn-skips when slot 1 contributed the
    -- "" placeholder -- nothing was stolen, so the opponent is never asked
    -- to deploy nothing.
    ["Mind Harvest"] = {
        spell_type = "channel",
        echo_cost = 2,
        effect = "mind_harvest",
        target_slots = {
            {
                kind = "card_name",
                source = "hand",
                source_owner = "opponent",
                reveal_hidden = true,
                decline_skips = true,
                skip_value = "",
                prompt = "Mind Harvest -- take which unit? (Cancel keeps nothing; the cast still resolves)",
                card_filter = function(card)
                    return (card and (card.card_type == "unit" or card.card_type == "seeker")) and true or false
                end,
            },
            {
                kind = "position",
                free = true,
                answered_by = "opponent",
                mandatory = true,
                skip = function(answers)
                    return answers[1] == ""
                end,
                -- The renderer supplies the drag instruction and, because this
                -- slot is compelled, the "cannot be declined" clause after it.
                prompt = "Mind Harvest -- opponent: where the taken unit deploys",
                -- S180 (owner): the answering seat -- the OPPONENT, whose card
                -- it is -- drags their own idle model of slot 1's card out of
                -- THEIR tray instead of the target marker (Spells.arm_unit_drag
                -- keys on the answering seat). No anchor, so no ring. No idle
                -- model: the marker, as before.
                drag_unit_slot = 1,
                -- S62 (register B-17): the deployed BASE must be fully on the
                -- battlefield, not just the centre +/- 0.5" (the walk's
                -- clause). Headless radius: the standee is not claimed yet.
                -- The compelled forfeit commits {0,1,0}, which passes.
                -- S321 (owner ruling 2026-12-26): and the NORMAL deploy rules (Spells.mind_harvest_point_ok).
                position_filter = function(dest, answers, _per_slot, pk)
                    return Spells.mind_harvest_point_ok(pk, answers and answers[1], dest)
                end,
            },
        },
    },
    -- "Play a basic or elite spell from an opponent's discard pile without
    -- spending echo. After resolving its effects, banish that spell."
    ["Spell Plunder"] = {
        spell_type = "channel",
        echo_cost = 3,
        effect = "spell_plunder",
        -- S31 Stage B, CAST DOOR 7. NO def-level target_filter: slot 1 is a
        -- CARD_NAME slot and no unit-picker sugar can describe it (same
        -- reasoning as Convoke / Death Undone / Barter).
        --
        -- 🔴 THIS LIST IS ONE SLOT LONG AND STOPS THERE ON PURPOSE. Everything
        -- after the card name belongs to the NESTED cast, and it is
        -- `_resolvers["spell_plunder"]` that walks the REPLAYED spell's own
        -- target_slots -- not this list. That is why the def shape and the
        -- routing are one change and never two: a slot here without the routing
        -- there gives the seat a picker for the wrapper and then silently drops
        -- every slot of the card it replays (a plundered Shatter deals its
        -- damage and keeps the target's item), with the whole suite green.
        target_slots = {
            {
                kind = "card_name",
                source = "discard",
                -- The OPPONENT's pile, and the caster names it. Legal only
                -- because a discard is PUBLIC: `_walk_target_slots` refuses a
                -- deck or a hand crossing seats in either direction, at raise
                -- time, precisely so an author cannot turn a slot into a
                -- decklist reveal.
                source_owner = "opponent",
                prompt = "Spell Plunder -- name a spell in your opponent's discard",
                -- Mirrors the resolver's two card_type clauses byte for byte --
                -- `channel` OR `swift`, because the card says "spell", not
                -- "channel".
                --
                -- 🔴 REACTION-ONLY SWIFTS ARE OUT, AT BOTH ENDS. S31 Stage B fix
                -- round F2. This comment used to argue the opposite -- that
                -- hiding them "would be the picker deciding a rule the resolver
                -- has not" -- AND IT WAS WRONG, twice over. The project had
                -- already ruled this exact class twice: `_skill_resolvers`
                -- ["spell_recall"] (effects/skills.lua) refuses a reaction-only
                -- spell AT THE RESOLVER with `valid = false` and says in so many
                -- words that "a UI filter is not a rule" -- i.e. the RESOLVER was
                -- tightened to match its picker, not the picker loosened to match
                -- its resolver -- and `_swift_resolvers["echo_of_sarstan"]`
                -- (effects/spells_swift.lua) names the same hazard on the same
                -- card. And "this resolver accepts them" was not an observation:
                -- nothing could supply this slot until Stage B, so it had never
                -- once happened at a seat.
                --
                -- WHAT IT COSTS THE CASTER, measured: 16 of the 20 basic/elite
                -- swifts in CARD_DB are reaction-only, and a proactive cast of
                -- one has nothing to react to -- Curse of Lethargy and
                -- Dreadheart's Presence write State.current_activation, which on
                -- your own turn is YOUR OWN activation, so the debuff lands on
                -- the caster and eats 1 of their AP.
                --
                -- Paired with the resolver's own gate in
                -- `_resolvers["spell_plunder"]`, exactly as
                -- `_valid_discard_spells` is paired with Spell Recall's: this
                -- half keeps the seat from being offered it, that half is the
                -- rule, and Stage 3's bot only meets the second one.
                --
                -- The rank clause is the ONE place this slot is narrower than
                -- the resolver, and `_is_basic_or_elite`'s docstring is where
                -- that is argued and measured.
                card_filter = function(card, name)
                    if not card then
                        return false
                    end
                    if card.card_type ~= "channel" and card.card_type ~= "swift" then
                        return false
                    end
                    if SpellsSwift and SpellsSwift.is_reaction_only and SpellsSwift.is_reaction_only(name) then
                        return false
                    end
                    return _is_basic_or_elite(card)
                end,
            },
        },
    },
    -- "Search your deck for up to two different basic or elite channels and
    -- reveal them. Add them to your hand. Shuffle your deck. Play one of the
    -- revealed spells without spending echo."
    ["Rippling Potential"] = {
        spell_type = "channel",
        echo_cost = 5,
        effect = "rippling_potential",
        -- S31 Stage B, CAST DOOR 8. Three own slots -- two card names and the
        -- choice between them -- and everything from targets[4] on belongs to
        -- the nested cast, which the resolver walks itself. See Spell Plunder.
        target_slots = {
            {
                kind = "card_name",
                source = "deck",
                -- Stated rather than omitted: "caster" IS the default, and the
                -- plausible typo is `"enemy"` (the sibling field spells the
                -- other seat `"opponent"`), which the walk refuses BY NAME
                -- rather than silently reading the wrong pile.
                source_owner = "caster",
                prompt = "Rippling Potential -- search your deck for a channel",
                -- `valid_channel` in the resolver, clause for clause: channel
                -- only (never a swift, never an item) and an EXACT basic/elite
                -- rank -- so "Unmake", a channel with no rank at all, is out of
                -- range here exactly as it is in the resolver.
                card_filter = function(card)
                    if not card then
                        return false
                    end
                    return card.card_type == "channel" and _is_basic_or_elite(card)
                end,
            },
            {
                kind = "card_name",
                source = "deck",
                source_owner = "caster",
                prompt = "Rippling Potential -- and a second, DIFFERENT channel? (Cancel = only the first)",
                -- S295 (g098p2): the printed "UP TO two". This slot used to be
                -- mandatory because the resolver refused one card, so declining
                -- the second pick cancelled the whole cast, and a deck with one
                -- eligible channel could not cast it at all. The resolver takes
                -- one card now (an empty `card2`), and the slot is a "you may"
                -- skip with the "" placeholder (the Deadly Bargain pattern), so
                -- slot 3's answer keeps index 3 -- the arity shift the old
                -- comment warned about cannot happen. An empty slot (one
                -- eligible channel) skips with the same placeholder.
                optional = true,
                decline_skips = true,
                skip_value = "",
                -- The `name ~= answers[1]` clause is not UX: the resolver drops
                -- the WHOLE cast when card1 == card2, so offering the first
                -- card again is a 5-echo dead end.
                card_filter = function(card, name, answers)
                    if name == answers[1] then
                        return false
                    end
                    if not card then
                        return false
                    end
                    return card.card_type == "channel" and _is_basic_or_elite(card)
                end,
            },
            {
                kind = "card_name",
                -- 🔴 `options` REPLACES pile enumeration outright (source /
                -- source_owner / card_filter are not consulted when it is
                -- present), and that is the whole point of this slot. The
                -- resolver hands `card_to_play` straight to Spells.play_spell
                -- with NO validation, and the only backstop downstream is
                -- can_play_spell's hand check -- which BOTH searched cards now
                -- pass, because the resolver has just put them in hand. So an
                -- unconstrained third slot would ship a FREE CAST OF ANY CARD
                -- IN HAND on a 5-echo channel: a NEW defect this migration
                -- would have introduced, since before it no seat could supply
                -- slot 3 at all.
                --
                -- A FUNCTION is legal here only because the CASTER answers this
                -- slot: `_walk_target_slots` refuses an options function on any
                -- slot routed to another seat (it has the walk's `answers` in
                -- scope and could read any pile). Putting `answered_by` on this
                -- slot would abort the whole cast by name.
                prompt = "Rippling Potential -- which revealed spell is cast free?",
                options = function(answers)
                    -- S295: the second pick may have been skipped (""): offer only what was revealed.
                    local out = { { value = answers[1], label = answers[1] } }
                    if type(answers[2]) == "string" and answers[2] ~= "" then
                        out[#out + 1] = { value = answers[2], label = answers[2] }
                    end
                    return out
                end,
            },
        },
    },
    -- "Reveal one card at a time from the top of your deck until you reveal an
    -- item. You may play it without spending echo or add it to your hand.
    -- Shuffle the rest of the cards revealed this way into your deck."
    --
    -- 🔴 S261: NEITHER SLOT IS EVER ASKED AT THE CAST. The card reveals FIRST
    -- and the caster decides with the item in view; until S261 both questions
    -- ("play or hand", "which ally") were this walk's, asked blind before the
    -- reveal. The resolver now reveals, then asks "play <item> or add it to your
    -- hand", then (played) "equip <item> to which ally?" with only the allies
    -- that may take THAT item (_resolvers["call_to_arms"]). Both slots below
    -- resolve to a skip (an empty optional slot: the walk accepts nothing), so
    -- a seat's walk hands the resolver an EMPTY targets array, which is what
    -- makes it ask. They stay declared for their readers: slot 2's
    -- candidate_filter is the one bearer rule (the resolver's picker and the
    -- built-in bot's plan (level key `hard`, the menu's Normal), bot.lua
    -- M7.CAST_PLANS["Call to Arms"], read it), and the
    -- bot's shape reading (Bot.spell_exclusion) is unchanged. A SCRIPTED caller
    -- that names the mode itself ({ "play", ally } / { "hand" }) is still
    -- honoured as before (the scripted door; every gate re-checked).
    ["Call to Arms"] = {
        spell_type = "channel",
        echo_cost = 2,
        effect = "call_to_arms",
        -- NO def-level target_filter: slot 1 is a MODE slot. See Dilemma of Fate.
        target_slots = {
            {
                kind = "mode",
                -- S261: never asked here (an empty option list on an optional
                -- slot skips it); the resolver asks after the reveal. The skip
                -- contributes "reveal" (Spells.CALL_TO_ARMS_ASK): the walk's
                -- default door refuses an EMPTY answer array ("Nothing to target",
                -- phases.lua, its recursion guard), and "reveal" is also what tells
                -- the resolver to ask rather than read a scripted mode.
                optional = true,
                skip_value = "reveal",
                prompt = "Call to Arms -- what happens to the revealed item?",
                options = function()
                    return {}
                end,
            },
            {
                kind = "unit",
                -- S261: never asked here either -- the filter is nil whatever the
                -- answers (an empty candidate list on an optional slot skips it).
                -- The resolver raises its own bearer picker after the reveal,
                -- with this slot's candidate_filter and the revealed item named.
                optional = true,
                prompt = "Call to Arms -- equip the item to which ally?",
                -- ⚠️ `owned_allies` WAS THE ONLY OWNERSHIP ENFORCEMENT ON THIS
                -- CARD, and is no longer (S31 fix round). The resolver guarded
                -- the id with `State.units[ally_id]` alone and never checked the
                -- owner, so the scripted door equipped the free item onto an
                -- ENEMY unit; it now degrades that to the hand branch with a
                -- printed line, exactly as it does for a Clumsy or full bearer.
                -- The filter stays `owned_allies` all the same: a picker that
                -- paints candidates the resolver will refuse is its own defect.
                --
                -- S31 Stage B fix round F21: spelled `owned_allies`, matching
                -- Barter's slot 2, which does the identical job. The two strings
                -- resolve to the same predicate (`unit.owner == pk`,
                -- phases.lua's target scan), so this is vocabulary and not
                -- behaviour -- but two spellings for one job is how a reader
                -- comes to believe there is a distinction.
                --
                -- S261: the walk's filter is nil whatever the answers (the slot
                -- is never asked here); the resolver's picker scans
                -- `owned_allies` with the candidate_filter below.
                filter = function()
                    return nil
                end,
                -- S31 Stage B fix round F1, the PICKER half. `equip_attachment`
                -- refuses a Clumsy bearer and a full item slot, and the reveal
                -- loop only ever stops on a `card_type == "attachment"` card, so
                -- both refusals are knowable before the pick. Without this the
                -- seat is painted a bearer that cannot take the item; the
                -- resolver now degrades that to hand rather than destroying the
                -- card, but a picker that offers a choice with no effect is
                -- still a picker lying to the seat.
                --
                -- 🔴 IT CAN EMPTY THE LIST, AND THAT IS THE RIGHT OUTCOME. On a
                -- board where no ally can take an item the candidate list is
                -- empty, which on this `optional` slot skips it outright and
                -- leaves answers at length one -- so the resolver takes the
                -- degrade-to-hand path, which is exactly what the card's "or add
                -- it to your hand" allows. It does NOT abort the cast.
                -- S125 (FAQ July 2026 CALL TO ARMS): "Q: Can this spell equip an
                -- item to a unit that is engaged? A: No." (Barter's answer is Yes.)
                -- S241 (equip aid): the refusal's reason rides along (second and
                -- third values), for the seat's hover text -- the same function.
                candidate_filter = function(unit_id)
                    return Spells.call_to_arms_bearer_verdict(unit_id)
                end,
                -- S261: no `equip_aid` here any more: the resolver's picker names
                -- the revealed item itself (its synth's equip_aid_item).
            },
        },
    },
    -- "Search your deck for an item and reveal it. You may return an item you
    -- own in play of the same rank or higher to your deck. If you do, play the
    -- revealed item without spending echo and equip it to any ally you own.
    -- Shuffle your deck."
    --
    -- S130 (item B): THREE questions, by the card and FAQ p16 -- which item
    -- (cancellable: the walk does no engine work until the last slot), which
    -- item to return or "none" (FAQ: not returning reshuffles the revealed
    -- item), and, only if one was returned, which ally wears it. The S31 owner
    -- ruling's automatic return (overridden: card text > FAQ > owner rulings)
    -- is gone; its "after you pick the item it should execute till end" half
    -- survives as `mandatory` on slots 2 and 3. See Spells.barter_return_options.
    ["Barter"] = {
        spell_type = "channel",
        echo_cost = 1,
        effect = "barter",
        -- S31 Stage B. NO def-level target_filter -- slot 1 is a CARD_NAME
        -- slot; see Death Undone.
        target_slots = {
            {
                kind = "card_name",
                source = "deck",
                source_owner = "caster",
                prompt = "Barter -- search your deck for an item",
                -- 🔴 `attachment` EXACTLY, never "anything you can equip". A
                -- RELIC docks on a unit and reads as equipment at the table,
                -- and `_resolvers["barter"]` refuses it outright
                -- (`item_data.card_type ~= "attachment"` -> shuffle and
                -- return). Offering one spends the echo and does nothing, with
                -- nothing printed.
                --
                -- ⚠️ `card` MAY BE NIL. Every arm returns a boolean (never a
                -- bare nil) -- the walk coerces either, but a predicate that
                -- returns nil reads like an oversight.
                --
                -- S56 / CA-38 (G24): and not a DEAD item -- one whose every
                -- printed skill has no engine code. The ONE pre-charge point on
                -- Barter's seat path; the resolver refuses by name too, for the
                -- scripted door. The walk passes `(card, name, answers)`; the
                -- name falls back to the row's own `name` field for a caller
                -- that passes only the row (the spec does).
                card_filter = function(card, name)
                    if not (card and card.card_type == "attachment") then
                        return false
                    end
                    local item_name = name or card.name
                    if EffectRegistry and EffectRegistry.attachment_implementation and item_name then
                        return not EffectRegistry.attachment_implementation(item_name).dead
                    end
                    return true
                end,
            },
            {
                -- S130 (item B): "You may return an item you own in play of the
                -- same rank or higher to your deck." -- the caster's choice,
                -- "none" included (FAQ p16: not returning reshuffles the revealed
                -- item). S31's automatic return is superseded (card text > FAQ >
                -- owner ruling). `mandatory`: past slot 1 the cast executes till
                -- the end (S31 ruling 1's surviving half); "none" is the decline.
                kind = "mode",
                prompt = "Barter -- return an item you own to your deck?",
                mandatory = true,
                options = function(answers, _per_slot, _ctx, pk)
                    return Spells.barter_return_options(pk or State.active_player, answers and answers[1])
                end,
            },
            {
                kind = "unit",
                -- "If you do, play the revealed item without spending echo and
                -- equip it to any ally you own." Skipped on "none" (the filter
                -- resolves to nil, the slot is optional). The resolver re-checks
                -- ownership and room for the scripted door.
                filter = function(answers)
                    local ret = answers and answers[2]
                    return (ret ~= nil and ret ~= Spells.BARTER_NONE) and "owned_allies" or nil
                end,
                optional = true,
                mandatory = true,
                prompt = "Barter -- equip the item to which ally?",
                -- S241 (equip aid): the refusal's seat reason rides along as the
                -- second value, for the hover text -- the same check the list uses.
                candidate_filter = function(unit_id, answers)
                    local holder_id = Spells.barter_parse_return(answers and answers[2])
                    local ok, _, aid_reason = _barter_ally_can_take(unit_id, holder_id)
                    return ok, aid_reason
                end,
                -- S241: the revealed item, named by the hover text line.
                equip_aid = function(answers)
                    return answers and answers[1]
                end,
            },
        },
    },
    -- Phase 2F-4: deferred from 2F-3
    ["Entrap the Mind"] = {
        spell_type = "channel",
        echo_cost = 6,
        effect = "entrap_the_mind",
        target_filter = "enemies",
        -- S103: the card says non-Seeker; the resolver refused one, the picker offered it.
        card_type_exclude = "seeker",
    },
    -- Phase 2F-4: missing spells found in validation pass
    ["Rites of Might"] = {
        spell_type = "channel",
        echo_cost = 2,
        effect = "rites_of_might",
        target_filter = "allies",
    },
    ["Thunderous Devastation"] = {
        spell_type = "channel",
        echo_cost = 4,
        effect = "thunderous_devastation",
        target_filter = "allies",
    },

    -- ===== v14.2.2 Reinforcement Pack spells =====
    -- S34 declared the twelve here as `effect = "unimplemented"` stubs. S78
    -- (D-3 batch 4) built them all; their defs live with their resolvers in
    -- effects/pack_spells_a.lua, pack_spells_b.lua, soul_mimicry.lua and
    -- spells_swift.lua (Landshift), which load after this file.
}

-- =========================================================
-- Echo cost (with terrain modifiers)
-- =========================================================

---Does an active Spell Focus discount `player_key`'s next spell? SKILL_DB:
---"The next spell you play this activation costs 1 fewer echo." The flag
---lives on the activation; "you" is the owner of the activating unit (S74,
---register S-21 -- it used to discount either seat).
---Spell Recall never consumes it: Spell Focus (1 AP) + Spell Recall (2 AP)
---exceed an activation's 2 AP, so the two are unreachable together (S74 revS
---INFO, recorded only).
---@param player_key string
---@return boolean
function Spells.spell_focus_applies(player_key)
    local act = State.current_activation
    if not act or not act.spell_focus_active then
        return false
    end
    -- S79 F1: the one "is this the activation owner?" reading.
    return Spells.caster_owns_activation(player_key)
end

---S79 (R28-c): is `player_key` the owner of the unit whose activation is in
---progress? The activation's own flags -- `spell_played` (Spell Strike: "if
---YOU played a spell this activation"), `channel_played` and the Dual Spell
---count -- belong to that seat's casts only. A swift the OTHER seat plays
---during the activation (a reaction, or the R-28 quiet-point window) is not
---the active unit's spell and must not mark them. False with no activation.
---@param player_key string|nil
---@return boolean
function Spells.caster_owns_activation(player_key)
    local act = State.current_activation
    local u = act and act.unit_id and State.units[act.unit_id]
    return u ~= nil and player_key ~= nil and u.owner == player_key
end

---SS-a (S79 F1, delegated ruling): record that `player_key` played a spell
---during the activation in progress -- PER SEAT, whichever seat it is. Set
---unconditionally by all three cast doors (the channel door, the proactive
---swift door, the reactive swift door). Spell Strike ("If YOU played a spell
---this activation") reads the entry for its BEARER's owner
---(StatMods condition `spell_played_this_activation`), so the opponent's
---Ward no longer buffs the active attacker, a non-active bearer whose owner
---cast keeps its +1, and the active player's cast does not buff the other
---seat's bearer. (`act.spell_played` stays, owner-scoped, with no RULE reader: only the bot's one-spell budget and
---its Spell Focus / Runefold gates read it; a cast that does not count toward the limit -- Reclaim Spell through
---Spells.cast_from_discard -- puts it back, S215 fix round.)
---@param player_key string|nil
function Spells.mark_spell_played(player_key)
    local act = State.current_activation
    if not act or not player_key then
        return
    end
    if type(act.spells_played_by) ~= "table" then
        act.spells_played_by = {}
    end
    act.spells_played_by[player_key] = true
end

---S209 (Nar'Tak stage 13, For Hate's Sake): record that `player_key` played a
---CHANNEL during the activation in progress -- per seat, on the serialized
---activation (`channels_played_by`), so it ends with the activation and rides
---a reload. Called once the channel is PLAYED (paid): the channel door
---(`_cast_after_payment`, which every channel takes -- a quickened one cast at
---the quiet point too: no channel reaches the proactive swift door, s79 QK4'),
---the proactive swift door's channel branch all the same (review fix F1, so a
---channel that one day reaches it still counts) and Spell Recall
---(effects/skills.lua). Any seat: a channel the NON-active seat plays counts for
---it too (review fix F3). A cancelled
---channel was still played; a swift never counts; a Mystic Reverberation copy is
---never played (it is a copy), so no door reaches here for it.
---@param player_key string|nil
---@param card_type string|nil the card's type (CARD_DB): only "channel" counts
function Spells.mark_channel_played(player_key, card_type)
    local act = State.current_activation
    if not act or not player_key or card_type ~= "channel" then
        return
    end
    if type(act.channels_played_by) ~= "table" then
        act.channels_played_by = {}
    end
    act.channels_played_by[player_key] = true
end

---R28-g (S79 F1): does this channel's Quicken hold for `player_key` right now?
---"If a unit card entered a discard pile during this activation" (Consume
---Carcass) is seat-independent; "If an ALLY was defeated during this
---activation" (Ravenous Swarm) counts only the CASTER's own defeated units --
---before S79 F1 any entry in `defeated_allies` (the log records both owners)
---quickened it, so the other seat's loss quickened YOUR Swarm.
---@param player_key string
---@param def table|nil
---@return boolean
function Spells.quicken_holds(player_key, def)
    local act = State.current_activation
    if not (act and type(def) == "table" and type(def.quicken) == "table") then
        return false
    end
    local cond = def.quicken.condition
    if cond == "unit_entered_discard" then
        return act.unit_discarded_this_activation == true
    elseif cond == "ally_defeated" then
        for _, da in ipairs(act.defeated_allies or {}) do
            if type(da) == "table" and da.owner == player_key then
                return true
            end
        end
    elseif cond == "opponent_channel_played" then
        -- S209 (For Hate's Sake): "If an opponent played a channel this
        -- activation" -- any seat other than the caster's.
        for pk, played in pairs(type(act.channels_played_by) == "table" and act.channels_played_by or {}) do
            if played == true and pk ~= player_key then
                return true
            end
        end
    end
    return false
end

---S125: an effect-granted EXTRA CHANNEL is up for `player_key` -- July 2026 RB
---p14 "Extra Channels": "Some abilities and effects might allow a player to play
---a Channel spell, disregarding the restrictions of when you could normally play
---a Channel spell. In this case, the spell does not count toward the limit of
---one Channel per activation." The grant is `current_activation._extra_channel_for
---= player_key`, raised by the door that grants it for exactly one cast (today:
---Chaotic Impulse, legacies.lua -- FAQ July 2026 EFFIGY OF CHAOS: "Q: Can I play
---channel spells through Chaotic Impulse even during my opponents' activation?
---A: Yes.") and consumed by the cast's payment (`_cast_after_payment`). It
---lifts the two channel TIMING gates only -- the owner's-activation check and
---the one-per-activation limit -- never the price: "Q: If a spell is revealed
---through Chaotic Impulse, do I still need to spend echo to play it? A: Yes."
---@param player_key string
---@return boolean
function Spells.extra_channel_holds(player_key)
    local act = State.current_activation
    return act ~= nil and player_key ~= nil and act._extra_channel_for == player_key
end

---S214 (Transmuter): "If you do, you may play an extra channel this activation." Raised on the activation record
---(`transmuter_channel_for = player_key`, Templates.transmuter_offer) for an activation of a unit the seat controls.
---Unlike `_extra_channel_for` (Chaotic Impulse) it lifts only the one-channel LIMIT, not the owner's-activation gate,
---and it is spent by the channel that needs it (`_cast_after_payment`: a channel cast while the limit is reached),
---not by the next channel: a first channel of the activation leaves it standing (ruling 8).
---@param player_key string
---@return boolean
function Spells.transmuter_extra_holds(player_key)
    local act = State.current_activation
    return act ~= nil and player_key ~= nil and act.transmuter_channel_for == player_key
end

---The activation's one-channel limit, Dual Spell's second channel from the hand included: would one more channel be
---over it? (Spells.can_play_spell's check, also read by `_cast_after_payment` to spend Transmuter's extra channel.)
---@param act table the activation record
---@param from_discard boolean the cast is played from a discard (Runefold): never Dual Spell's "from your hand"
---@return boolean
function Spells.channel_limit_reached(act, from_discard)
    if type(act) ~= "table" or not act.channel_played then
        return false
    end
    local has_dual = EffectRegistry and EffectRegistry.has_skill and EffectRegistry.has_skill(act.unit_id, "Dual Spell")
    local played = act.channels_played_from_hand or 0
    return not has_dual or played < 1 or played >= 2 or from_discard == true
end

---Spend the Spell Focus discount on `player_key`'s cast. Called by every cast
---door AFTER its payment settled (a cast refused before payment leaves it
---standing): the channel door (`_cast_after_payment`) and both swift doors
---(effects/spells_swift.lua -- the proactive wrapper and the reactive window).
---Only the seat it discounts spends it (S74, register S-21).
---@param player_key string
function Spells.consume_spell_focus(player_key)
    local act = State.current_activation
    -- S318 (triage7 M29): which seat's cast this was spent on, for the price note read after the payment
    -- (Spells.discount_note); every cast door's consume rewrites it, so only the cast that just paid reads it.
    if act then
        act._spell_focus_paid_by = Spells.spell_focus_applies(player_key) and player_key or nil
    end
    if Spells.spell_focus_applies(player_key) then
        State.current_activation.spell_focus_active = false
    end
end

---S78 (LD-a): a chosen X, validated -- a finite whole number of at least 1,
---else nil. The one reading of "X" the price and the cast door share.
---@param v any
---@return integer|nil
function Spells.valid_x(v)
    if type(v) ~= "number" or v ~= v or v == math.huge or v < 1 or v ~= math.floor(v) then
        return nil
    end
    return v
end

---S78 (LD-a): the X an X-cost def's cast chose -- `targets[def.x_index]`,
---validated (`Spells.valid_x`) -- or nil (not an X-cost def, or no legal X).
---@param def table|nil
---@param targets table|nil
---@return integer|nil
function Spells.x_of(def, targets)
    if not (def and def.x_cost and type(targets) == "table") then
        return nil
    end
    return Spells.valid_x(targets[def.x_index or 1])
end

-- =========================================================
-- Disruptor (S199, Nar'Tak stage 2)
-- =========================================================
--
-- Intemerate Charm, Disruptor 3 (Nar'Tak Bluebane prints Disruptor 4): "During
-- this unit's activation and the activation of enemies within 3", spells your
-- opponents play cost 3 extra echo." Builder's rulings (docs/decisions.md,
-- "Nar'Tak"): a seat pays it when it is not the bearer's owner and the active
-- unit is the bearer, or an enemy of the bearer within 3" (rim to rim, with line
-- of effect: Movement.is_within, as Catalyst reads its 6"); read when the spell
-- is priced; on one unit only the highest Disruptor (EffectRegistry.has_skill
-- reads the highest), two bearers add up; a bearer at 0 health, mid-defeat, off
-- the table or with its abilities suspended (Spirit Master's swap, which
-- has_skill honours) does not apply. Added FIRST in Spells.get_echo_cost: the
-- reductions apply to the raised price and a free cast stays free.
--
-- S199 fix round: a copy lent by Spirit Master does not count (the ability is
-- counted once, on the unit that really has it: EffectRegistry.own_skill_level);
-- a free cast is untouched, its X range included (PackSpellsA.ld_max_x).

Spells.DISRUPTOR_RANGE_INCHES = 3

---S199 fix round (F4): the cheap exact pre-check before any registry read.
---Every Disruptor that counts has a record in the serialized `unit.skills`:
---a printed skill, or one EffectRegistry.grant_skill wrote (an item's grant);
---register_unit_skills and grant_skill are the only producers of a unit's
---registry entries besides a Spirit Master loan, whose lent copy does not count
---(own_skill_level skips it). A unit whose list names no Disruptor is skipped.
---(A counter kept by the registry was not used: whole-table swaps of
---EffectRegistry._effects by the test harness and the specs bypass any
---counter, and a stale zero would switch the skill off.)
---@param u table unit
---@return boolean
local function _lists_disruptor(u)
    local skills = u.skills
    if type(skills) ~= "table" then
        return false
    end
    for i = 1, #skills do
        local s = skills[i]
        if s == "Disruptor" or (type(s) == "table" and s.name == "Disruptor") then
            return true
        end
    end
    return false
end

local function _by_unit_id(a, b)
    return a.unit_id < b.unit_id
end

---The Disruptor surcharge on a spell `player_key` plays right now, and the
---bearers it comes from (sorted by unit id). 0 and {} with no activation.
---@param player_key string the seat playing the spell
---@return number total
---@return table[] bearers { { unit_id = string, level = number } }
function Spells.disruptor_surcharge(player_key)
    local list = {}
    local act = State.current_activation
    local active_id = act and act.unit_id
    local active = active_id and State.units[active_id]
    if not player_key or not active or not (EffectRegistry and EffectRegistry.own_skill_level) then
        return 0, list
    end
    for uid, u in pairs(State.units) do
        if
            u.owner ~= nil
            and u.owner ~= player_key
            and not u._defeating
            and (tonumber(u.health) or 0) > 0
            and _lists_disruptor(u)
        then
            local level = EffectRegistry.own_skill_level(uid, "Disruptor")
            if type(level) == "number" and level > 0 then
                local applies = uid == active_id
                if not applies and active.owner ~= u.owner and Movement and Movement.is_within then
                    applies = Movement.is_within(uid, active_id, Spells.DISRUPTOR_RANGE_INCHES) == true
                end
                if applies then
                    list[#list + 1] = { unit_id = uid, level = level }
                end
            end
        end
    end
    if #list > 1 then
        table.sort(list, _by_unit_id)
    end
    local total = 0
    for _, e in ipairs(list) do
        total = total + e.level
    end
    return total, list
end

---The bearers of a surcharge, in words: "3 from Disruptor on Boneclaw Raider"
---(several joined by " + ").
---@param list table[] Spells.disruptor_surcharge's second return
---@return string
local function _disruptor_words(list)
    local parts = {}
    for _, e in ipairs(list) do
        local u = State.units[e.unit_id]
        parts[#parts + 1] = tostring(e.level) .. " from Disruptor on " .. tostring(u and u.card_name or e.unit_id)
    end
    return table.concat(parts, " + ")
end

---S292 (ring F23): what a Runefold Acquisition cast paid at its own door
---(normal cost + 1, Legacies._runefold_commit), which then runs the cast free.
---Set just before that nested Spells.play_spell, taken (and cleared) at its
---payment by `take_runefold_paid`, cleared by the door's tail either way.
---S321 (triage8 T8-L-E1): Liastrum Transmuter's door uses it too (it pays
---the cut price itself and runs the cast free); `via` names the door.
---@type table|nil { player_key, card_name, amount, via }
Spells._runefold_paid = nil

---@param player_key string
---@param card_name string
---@param amount number
---@param via string|nil the paying door (nil: "Runefold Acquisition")
function Spells.mark_runefold_paid(player_key, card_name, amount, via)
    Spells._runefold_paid = {
        player_key = player_key,
        card_name = card_name,
        amount = tonumber(amount) or 0,
        via = via or "Runefold Acquisition",
    }
end

---The echo the Runefold (or Transmuter) door paid for THIS cast
---(`player_key` playing `card_name`), once; nil when this cast is not one.
---@param player_key string
---@param card_name string
---@return number|nil amount
---@return string|nil via the paying door's name
function Spells.take_runefold_paid(player_key, card_name)
    local m = Spells._runefold_paid
    if type(m) ~= "table" or m.player_key ~= player_key or m.card_name ~= card_name then
        return nil
    end
    Spells._runefold_paid = nil
    return m.amount, m.via
end

---S199 fix round (F8): why a spell `player_key` plays now costs more, for a
---human: "price 5: 2 + 3 from Disruptor on Boneclaw Raider" when the price is
---the printed cost plus the surcharge, "price 4, including 3 from Disruptor on
---Boneclaw Raider" when something else changed it too (a reduction, an X).
---Nil when no Disruptor applies, the cast is free, or `price` is not above 0.
---@param player_key string
---@param card_name string
---@param price number|nil the price charged or asked (get_echo_cost, after Catalyst)
---@return string|nil
function Spells.disruptor_note(player_key, card_name, price)
    price = tonumber(price)
    if not price or price < 0 then
        return nil
    end
    local act = State.current_activation
    local free = act and act._free_next_spell
    if free == true or (free ~= nil and free == player_key) then
        return nil
    end
    local total, list = Spells.disruptor_surcharge(player_key)
    if total <= 0 then
        -- S318 (triage7 M29): no Disruptor -- a price CUT by Arcane terrain or Spell Focus is said too
        return Spells.discount_note(player_key, card_name, price)
    end
    if price <= 0 then
        return nil
    end
    local def = Spells.DEFINITIONS[card_name]
    local printed = def and not def.x_cost and tonumber(def.echo_cost) or nil
    if printed and printed + total == price then
        return "price " .. price .. ": " .. printed .. " + " .. _disruptor_words(list)
    end
    return "price " .. price .. ", including " .. _disruptor_words(list)
end

---S318 (triage7 M29: the agent's ECHO line read an Arcane cut as "+1 not itemised"): why a spell `player_key` plays
---costs LESS than its printed cost, for a human -- "price 1: 2 - 1 Arcane terrain", "price 0: 2 - 1 Arcane terrain - 1
---Spell Focus"; "price P, including - 1 Spell Focus" when the parts do not add up to the price (a floor at 0, another
---cut). Nil for an X-cost spell, a price not below the printed cost, or no named cut. Arcane: a channel cast by the
---active unit's owner while that unit is on Arcane terrain (Spells.get_echo_cost's own test). Spell Focus: still
---armed, or spent by this seat's cast that has just paid (Spells.consume_spell_focus marks it) -- the cast door reads
---the note after the payment.
---@param player_key string
---@param card_name string
---@param price number
---@return string|nil
function Spells.discount_note(player_key, card_name, price)
    local def = Spells.DEFINITIONS[card_name]
    local printed = def and not def.x_cost and tonumber(def.echo_cost) or nil
    if not printed or price >= printed then
        return nil
    end
    local act = State.current_activation
    local parts, cut = {}, 0
    if def.spell_type == "channel" and act then
        local caster = State.units[act.unit_id]
        if caster and caster.owner == player_key and Terrain and Terrain.get_terrain_with_skill then
            local ok, arcane = pcall(Terrain.get_terrain_with_skill, act.unit_id, "Arcane")
            if ok and arcane then
                parts[#parts + 1] = "- 1 Arcane terrain"
                cut = cut + 1
            end
        end
    end
    if act and (Spells.spell_focus_applies(player_key) or act._spell_focus_paid_by == player_key) then
        if printed - cut > price then
            parts[#parts + 1] = "- 1 Spell Focus"
            cut = cut + 1
        end
    end
    if #parts == 0 then
        return nil
    end
    if math.max(0, printed - cut) == price then
        return "price " .. price .. ": " .. printed .. " " .. table.concat(parts, " ")
    end
    return "price " .. price .. ", including " .. table.concat(parts, " ")
end

---S199 fix round (F8): for a prompt that offers spells without quoting their
---cost (the swift windows): "your spells cost 3 more: Disruptor on Boneclaw
---Raider", or nil when no Disruptor applies to `player_key` now.
---@param player_key string
---@return string|nil
function Spells.disruptor_reason(player_key)
    local total, list = Spells.disruptor_surcharge(player_key)
    if total <= 0 then
        return nil
    end
    local names = {}
    for _, e in ipairs(list) do
        local u = State.units[e.unit_id]
        names[#names + 1] = "Disruptor on " .. tostring(u and u.card_name or e.unit_id)
    end
    return "your spells cost " .. total .. " more: " .. table.concat(names, ", ")
end

---S199 fix round (F8): a refusal's words for a human: the reason, and the
---price note when the refusal carries one (`cost_note`, can_play_spell).
---@param result table|nil { reason, cost_note }
---@return string
function Spells.refusal_words(result)
    local reason = tostring(type(result) == "table" and result.reason or "unknown")
    local note = type(result) == "table" and result.cost_note or nil
    if type(note) == "string" and note ~= "" then
        return reason .. " (" .. note .. ")"
    end
    return reason
end

---Get the echo cost for a spell, applying terrain discounts (Arcane), Spell
---Focus (`Spells.spell_focus_applies`) and the scoped free-cast flag.
---S199: Disruptor's surcharge (`Spells.disruptor_surcharge`) is added first.
---S78 (LD-a): an X-cost def (`def.x_cost`) prices at `x` -- the X the cast
---chose -- and every modifier below applies to that; with no legal `x` it
---prices at the minimum X, 1 (the pre-target gates: can_play_spell, the menu).
---@param player_key string "player1"|"player2"
---@param card_name string
---@param x integer|nil the chosen X of an X-cost spell
---@param opts table|nil { no_disruptor = true }: price without the Disruptor
---  surcharge -- for a FREE cast's X range (PackSpellsA.ld_max_x; builder's
---  ruling: a free cast is not affected by Disruptor at all, its X range included)
---@return number
function Spells.get_echo_cost(player_key, card_name, x, opts)
    local def = Spells.DEFINITIONS[card_name]
    if not def then
        -- S199 fix round: no Disruptor surcharge here, on purpose. Every CARD_DB
        -- channel and swift has a definition (87 of 87, measured), so this arm
        -- prices only a non-spell card (a unit, an item) or an unknown name,
        -- and Disruptor taxes spells alone.
        local card = CARD_DB and CARD_DB[card_name]
        return card and card.echo_cost or 0
    end

    local cost = def.echo_cost
    if def.x_cost then
        cost = Spells.valid_x(x) or 1
    end

    -- S199: Disruptor, added before every reduction (builder's ruling: the
    -- reductions apply to the raised price) and before the free-cast override.
    if not (type(opts) == "table" and opts.no_disruptor) then
        cost = cost + Spells.disruptor_surcharge(player_key)
    end

    -- Arcane terrain discount: channels cost 1 less when caster is on Arcane terrain
    if def.spell_type == "channel" and State.current_activation then
        local caster_id = State.current_activation.unit_id
        local caster = State.units[caster_id]
        if caster and caster.owner == player_key then
            if Terrain and Terrain.get_terrain_with_skill then
                local arcane = Terrain.get_terrain_with_skill(caster_id, "Arcane")
                if arcane then
                    cost = math.max(0, cost - 1)
                end
            end
        end
    end

    -- Phase 2E: Spell Focus discount (-1 echo for next spell). S74 (register
    -- S-21): "the next spell YOU play" -- only the activating unit's owner; the
    -- other seat's reactive swift in the same window pays full price.
    if Spells.spell_focus_applies(player_key) then
        cost = math.max(0, cost - 1)
    end

    -- Phase 2F-2: Echo of Sarstan free spell. `_free_next_spell` is either
    -- the boolean `true` (blanket free -- only for free-cast sites that call
    -- Spells.play_spell with NO callback, so the nested counter-spell window
    -- resolves synchronously and an unscoped flag is never observable by
    -- anyone else) or a player_key string naming the ONE caster it's free
    -- for (2026-08-04 Phase C Task 4 fix round 1, finding 2: required once a
    -- free cast can open a LIVE swift_reaction window -- e.g. Liastrum
    -- Transmuter, legacies.lua, which DOES pass a callback -- where the
    -- responding player's own get_echo_cost(responder, ...) call must NOT
    -- also see the flag, or the opponent's counter-swift prices at 0 echo
    -- too). Spell Plunder / Rippling Potential moved to the scoped string
    -- form on 2026-08-06, when threading their tails through play_spell's
    -- completion callback made their windows live too.
    if State.current_activation then
        local free_flag = State.current_activation._free_next_spell
        if free_flag == true or free_flag == player_key then
            cost = 0
        end
    end

    return cost
end

-- =========================================================
-- Validation
-- =========================================================

---S126: Enforce Balance's erratum gate (July 2026 FAQ p5): the opponent holds
---MORE cards than the caster's hand without one Enforce Balance copy.
---@param player_key string
---@return boolean
function Spells.enforce_balance_legal(player_key)
    local opponent = (player_key == "player1") and "player2" or "player1"
    local me, them = State.players[player_key], State.players[opponent]
    if not (me and them) then
        return false
    end
    local mine = #(me.hand or {})
    for _, c in ipairs(me.hand or {}) do
        if c == "Enforce Balance" then
            mine = mine - 1
            break
        end
    end
    return #(them.hand or {}) > mine
end

-- S208 (Nar'Tak stage 12): Speak no Evil -- "Choose an enemy that is being
-- activated. During this activation, that enemy cannot use action abilities and
-- spells cannot be played." The ban is a record on the activation it was cast
-- into, `State.current_activation.speak_no_evil = { unit_id, by }` (written by
-- the resolver, effects/nartak_spells.lua), so it ends with that activation on
-- every path that ends one (End Activation, the unit's defeat, an early
-- teardown) and rides a save with the activation (State.serialize deep-copies
-- current_activation; a sub-activation's parent rides Flow's saved_activation).
-- These two readers are the only ones: every door asks them.
Spells.SPEAK_NO_EVIL = "Speak no Evil"
Spells.SPEAK_NO_EVIL_REASON = "Speak no Evil: spells cannot be played this activation"
Spells.SPEAK_NO_EVIL_ABILITY_REASON = "Speak no Evil: this unit cannot use action abilities this activation"

---The Speak no Evil ban in force, or nil: the current activation's record or,
---inside a sub-activation (Last Wail, Entrap the Mind), its parent's -- the
---sub-activation happens "during this activation".
---@return table|nil { unit_id, by }
function Spells.spell_ban()
    local act = State.current_activation
    if type(act) ~= "table" then
        return nil
    end
    if type(act.speak_no_evil) == "table" then
        return act.speak_no_evil
    end
    if act.is_sub_activation then
        local parent = Actions and Actions._saved_activation
        if type(parent) == "table" and type(parent.speak_no_evil) == "table" then
            return parent.speak_no_evil
        end
    end
    return nil
end

---Is `unit_id` the enemy Speak no Evil chose, while its ban is in force (no
---action abilities: AP-cost skills, charge skills, granted AP skill use)?
---@param unit_id string|nil
---@return boolean
function Spells.action_abilities_banned(unit_id)
    local ban = Spells.spell_ban()
    return ban ~= nil and ban.unit_id == unit_id
end

---Check if a player can play a spell.
---@param player_key string "player1"|"player2"
---@param card_name string
---@return table {valid=bool, reason=string|nil}
function Spells.can_play_spell(player_key, card_name)
    -- Must be in action phase
    if State.current_phase ~= "action" then
        return { valid = false, reason = "not in action phase" }
    end

    -- Must have an activation in progress
    if not State.current_activation then
        return { valid = false, reason = "no active activation" }
    end

    -- Card must be in player's hand
    local player = State.players[player_key]
    if not player then
        return { valid = false, reason = "invalid player" }
    end

    local in_hand = false
    for _, c in ipairs(player.hand) do
        if c == card_name then
            in_hand = true
            break
        end
    end
    if not in_hand then
        return { valid = false, reason = "card not in hand" }
    end

    -- Card must be a spell type
    local card = CARD_DB and CARD_DB[card_name]
    if not card then
        return { valid = false, reason = "card not found in database" }
    end
    if card.card_type ~= "channel" and card.card_type ~= "swift" then
        return { valid = false, reason = "card is not a spell" }
    end

    -- S208: Speak no Evil -- "spells cannot be played" by either player, by
    -- any door that asks this function (channel, swift, the swift wrapper, a
    -- hand drop, the quiet-point and step lists, Echo of Sarstan, Liastrum
    -- Transmuter, Runefold through _can_free_cast, the bot and the agent rows).
    if Spells.spell_ban() then
        return { valid = false, reason = Spells.SPEAK_NO_EVIL_REASON }
    end

    -- Get definition (may not exist for spells not yet implemented)
    local def = Spells.DEFINITIONS[card_name]

    -- S34: data-only pack spells refuse HERE, before echo, discard or any
    -- timing machinery — every door (scripted, swift wrapper, drag,
    -- nested) funnels through this function first, so the refusal is
    -- pre-charge everywhere. Spell Recall bypasses can_play_spell and
    -- carries its own copy of this gate (effects/skills.lua).
    -- S78 F1: the gate has ZERO members today -- S78 built all twelve pack
    -- spells. Kept as the refusal for any future data-only def.
    if def and def.effect == "unimplemented" then
        return { valid = false, reason = "not implemented in the engine yet" }
    end

    -- 🔴 S32 STAGE D: A REACTION-ONLY SWIFT IS CASTABLE ONLY WHILE ITS OWN
    -- WINDOW IS OPEN.
    --
    -- The defect this closes was live, not a post-migration hazard: a DRAGGED
    -- Curse of Lethargy resolved against `State.current_activation`, which on
    -- the caster's own turn is the CASTER's -- so 3 echo bought them -1 of their
    -- own AP. Dreadheart's Presence is the same shape, and every ward registered
    -- a prevention handler for damage that was not coming.
    --
    -- 🔴 WINDOW-AWARE, NOT BLANKET, AND A BLANKET GATE BREAKS ECHO OF SARSTAN.
    -- Echo tutors a swift and calls THIS function on it directly
    -- (effects/spells_swift.lua), and the cards it exists to fetch are
    -- reaction-only swifts from Echo's own window -- its deck filter already
    -- restricts the search to `window == own_window`. A flat refusal would turn
    -- the card's headline clause into "cannot be played right now".
    --
    -- ⚠️ IT DOES NOT SEAL THE PROACTIVE DISPATCH, and an earlier draft of this
    -- comment said it did — "a def migration can no longer manufacture a
    -- 'charges and lies' card, because the proactive dispatch stops reaching
    -- those resolvers at all". **That is false**, and the S32 adjudicator
    -- measured it false. The gate leaves exactly one door open by design (a
    -- reaction-only swift IS castable while its own window is open and this
    -- caster is its responder), and Echo of Sarstan walks through it on purpose.
    -- So a reaction-only resolver still reaches the proactive dispatch — see the
    -- 🔴 note at that dispatch in effects/spells_swift.lua, which is what hands it
    -- the open window's `trigger_context` instead of the bare nil that made a
    -- tutored Retribution charge 3 echo and do nothing.
    --
    -- What the gate DOES buy is narrower and worth stating exactly: no swift
    -- reaches a resolver outside its own window, and none reaches one at a seat
    -- that is not the responder. A def migration is safe against the "charges and
    -- lies" shape only because of the context threading in the sibling file, not
    -- because of this refusal.
    --
    -- Guarded on SpellsSwift being present: spells.lua loads first in the build
    -- order, and a spec may exercise it alone.
    if def and SpellsSwift and SpellsSwift.is_reaction_only and SpellsSwift.is_reaction_only(card_name) then
        local window = def.timing and def.timing.window
        local open = SpellsSwift.open_reaction and SpellsSwift.open_reaction()
        if not open or open.window ~= window then
            return {
                valid = false,
                reason = "reaction-only swift: nothing has opened its " .. tostring(window) .. " window",
            }
        end
        -- 🔴 THE RESPONDER TOO, NOT JUST THE WINDOW NAME. A window is one seat's
        -- chance to react; matching the name alone let the OTHER seat cast from
        -- it. The reachable shape: while a `damage_about_to_be_dealt` window is
        -- open at the defender's seat, the ACTIVE player drags their own
        -- allies-filtered ward -- `Phases._action_spell` casts as
        -- `State.active_player`, which is not the responder -- and the gate saw
        -- only that the name matched.
        if open.responder ~= player_key then
            return {
                valid = false,
                reason = "reaction-only swift: the open " .. tostring(window) .. " window is not yours to answer",
            }
        end
        -- 🔴 THE DEF'S OWN `timing.filter` TOO — the same predicate the
        -- availability scan runs before offering the card
        -- (SpellsSwift.check_timing_window). Without it the scan and the gate
        -- answer the same question differently: a swift the scan would never have
        -- offered for THIS trigger stayed castable proactively for as long as the
        -- window was open. Measured by the S32 adjudicator with Retribution
        -- (`filter = ctx.source == "attack"`) against a spell-sourced damage
        -- window: not offered, and allowed.
        --
        -- pcall'd because an author's predicate is arbitrary and this function is
        -- called from everywhere; a throw is treated as a refusal, which is the
        -- safe direction for a gate.
        --
        -- ⚠️ ONLY WHEN THERE IS A CONTEXT TO EVALUATE IT AGAINST. A filter answers
        -- "does this card answer THIS trigger?", and with no trigger recorded the
        -- question is unanswerable rather than answered "no". The nil case is real
        -- and legitimate: a caller that dispatches a reaction through
        -- `SpellsSwift.resolve_swift_effect` directly -- Spell Recall's replay, a
        -- spec, Stage 3's bot -- opens the window with no context of its own.
        -- Refusing there would break Echo of Sarstan's picker when driven that
        -- way (measured: a tutored Retribution stopped being castable). The
        -- window-open and responder tests above have already done their work.
        local filter = def.timing and def.timing.filter
        if type(filter) == "function" and open.context ~= nil then
            local ok_filter, passes = pcall(filter, open.context)
            if not ok_filter or not passes then
                return {
                    valid = false,
                    reason = "reaction-only swift: it does not answer the open " .. tostring(window) .. " trigger",
                }
            end
        end
    end

    -- Check echo cost. S72 (E4): a cost echo cannot cover is still LEGAL while
    -- the active Soul Sacrifice bearer could pay it with health instead; the
    -- payment seam (Spells.pay_cast_cost) then settles which. S77: likewise
    -- while the seat's Catalyst bearers could bring it within reach
    -- (Spells.cast_cost_affordable -- an UNDRIVEN bot seat has none,
    -- Spells.catalyst_bearers; a driven one is offered them like any seat).
    -- S204: and Syphon / Harvest, read for this card (it is not its own discard).
    local cost = Spells.get_echo_cost(player_key, card_name)
    if not Spells.cast_cost_affordable(player_key, cost, card_name) then
        -- S199 fix round (F8): the reason stays the same words (callers compare
        -- it); `cost_note` says why the price is higher, for a human.
        return {
            valid = false,
            reason = "insufficient echo",
            cost_note = Spells.disruptor_note(player_key, card_name, cost),
        }
    end

    -- S126: Enforce Balance's erratum. July 2026 FAQ p5, ERRATA ENFORCE BALANCE:
    -- "Clarified that it may only be used on an opponent who has more cards in
    -- hand than you." -- "An opponent that has more cards in hand than you must
    -- discard ...". "You" counts the hand WITHOUT this copy (EB-b, S79: a played
    -- card has left the hand).
    if card_name == "Enforce Balance" and not Spells.enforce_balance_legal(player_key) then
        return { valid = false, reason = "your opponent does not have more cards in hand than you" }
    end

    -- Channel-specific checks
    if card.card_type == "channel" then
        -- Phase 2F-3: Quicken — check if channel can bypass timing restrictions
        -- R28-g (S79 F1): through the one owner-correct reading.
        -- S125: an effect-granted extra channel (Chaotic Impulse) lifts the
        -- same two timing gates (Spells.extra_channel_holds, RB p14).
        local quickened = Spells.quicken_holds(player_key, def) or Spells.extra_channel_holds(player_key)

        if not quickened then
            -- Must be the owning player's activation
            local activating_unit = State.units[State.current_activation.unit_id]
            if not activating_unit or activating_unit.owner ~= player_key then
                return { valid = false, reason = "not your unit's activation" }
            end
        end

        -- Only one channel per activation (Dual Spell allows a second if first was from hand).
        -- R28-g (S79 F1): the ACTIVE seat's limit -- `channel_played` is
        -- owner-scoped (only the activation owner's channel marks it), so a
        -- quickened channel the OTHER seat casts is neither blocked by it nor
        -- counted against it ("any time you could play a swift").
        -- QK-a (S79, game_rules 7.1): "If a Channel gains Quicken (becomes
        -- Swift), it also does not count toward the limit" -- so a quickened
        -- channel is not blocked by it either, at either seat.
        if not quickened and State.current_activation.channel_played and Spells.caster_owns_activation(player_key) then
            -- S155: Dual Spell's second channel is "a second one from your
            -- hand"; a Runefold cast (staged in the hand, `_cast_from_discard`)
            -- is not, so it never rides the exemption (July 2026 FAQ, RUNEFOLD
            -- GAUNTLET: hand channel then discard channel -- "No").
            local from_discard = State.current_activation._cast_from_discard == player_key
            -- S214: Transmuter's extra channel lifts the limit (ruling 8), one cast.
            if
                Spells.channel_limit_reached(State.current_activation, from_discard)
                and not Spells.transmuter_extra_holds(player_key)
            then
                return { valid = false, reason = "already played a channel this activation" }
            end
        end
    end

    -- Swift-specific: activation must be in progress (either player) — already checked above

    return { valid = true, def = def }
end

-- =========================================================
-- Effect resolvers
-- =========================================================

---Spell effect resolvers.
---
---A resolver returns `true` to declare itself ASYNC — it has taken ownership of
---`resolver_done` and will call it from its own continuation, and the
---dispatcher in `Spells.play_spell` must not. Any other return means it
---finished synchronously and the dispatcher runs the tail. `resolver_done` is
---nil when a resolver is replayed outside play_spell (Spell Recall,
---skills.lua:1290), so every use of it must be guarded.
---@type table<string, fun(def: table, targets: table, player_key: string, resolver_done?: fun()): boolean|nil>
local _resolvers = {}
-- Exposed so other modules (e.g. Spell Recall in effects/skills.lua) can
-- replay a spell's resolver. Same table reference — mutations stay in sync.
Spells._resolvers = _resolvers

-- S34 backstop: no door should ever reach dispatch with an unimplemented
-- pack def — can_play_spell (and Spell Recall's copy of the gate in
-- effects/skills.lua) refuse pre-charge. If a future door skips the gate,
-- confess loudly instead of silently charging echo and doing nothing
-- (S33's "charges and lies" shape). S78 F1: no def carries
-- `effect = "unimplemented"` today (S78 built the twelve pack spells), so this
-- is armour for a future data-only def only.
_resolvers["unimplemented"] = function(_def, _targets, player_key, _done)
    printToAll(
        "[Engine] BUG: an unimplemented pack spell reached the resolver at seat "
            .. tostring(player_key)
            .. " — a cast door skipped the can_play_spell gate. Report this.",
        "Red"
    )
end

-- Spell damage/heal context for Empower Spell / Empower Healing
local _spell_ctx = { source = "spell" }

-- =========================================================
-- Resolver-side ownership guards
-- =========================================================
--
-- 🔴 THE PICKER IS NOT THE RULE. A `target_slots` entry's `filter` narrows what
-- a SEAT may click; the SCRIPTED door — `Spells.play_spell` with a hand-built
-- targets array — walks no slot at all and reaches the resolver with whatever
-- it was handed. Stage 3's bot uses that door, so do replays, so does Spell
-- Recall, and so do the two nested cast doors (`spell_plunder`,
-- `rippling_potential`), which forward a slice of their own targets verbatim.
--
-- It was MEASURED doing the illegal thing before S31's fix round:
-- `Spells.play_spell("player1", "Barter", { "Goredrinker Axe", "e1" })` with e1
-- owned by player2 equipped the caster's deck item onto the OPPONENT's unit and
-- printed nothing. Barter and Call to Arms were fixed there; these two helpers
-- let the seven resolvers that were in the same position restate the side their
-- OWN slot declares, so neither half is the sole enforcement.
--
-- ⚠️ THIS IS THE SIDE ONLY. Nothing here re-checks range, engagement, rank,
-- item ownership or attack legality — where those are still picker-only the
-- slot comment in `Spells.DEFINITIONS` says so, and says it narrowly.
--
-- ⚠️ ABSENT IS NOT WRONG-SIDED, deliberately. `_side_ok` answers true for a
-- target entry that is not a live unit, because every caller already handles
-- that case its own way: Trial of Stone, Rebounding Throw and Pact of Demise
-- return early on a missing unit; Rites of Healing and Dilemma of Fate test
-- `State.units[...]` per victim; Ravenous Swarm hands the id to
-- `Combat.apply_damage_seq`, which steps past a target that is gone. Refusing
-- an absent id here would change behaviour these guards have no business
-- changing — the Spell Immunity walk can legitimately hand a resolver a
-- SHORTER array (`Spells.ANCHOR_TARGET_EFFECTS`' note), and it also keeps every
-- non-unit entry (mode strings, card names) untouched, which is why those pass
-- through here unremarked rather than being mistaken for wrong-sided units.
--
-- ⚠️ AND IT IS THE SIDE AT DISPATCH. Ownership is read once, before the
-- resolver's first mutation; nothing re-reads it if a deferred prompt changes
-- the board mid-resolution. That is the same answer-time drift Shatter's own
-- item strip documents, and it is not made worse here.

---Amber, the colour every resolver-side refusal in this file already prints in.
---@type table
local _REFUSE_COLOR = { r = 1, g = 0.7, b = 0.4 }

---S193 (review R-H2): a line for ONE seat, for a line that names a card in
---that seat's hand or deck which the other seat has not seen (Hunter's Sense
---and Choice of Brutality keep a looked-at card hidden). Bridge.tell's
---contract: printToColor online, printToAll in hot seat. printToAll on a
---partial load. Never throws.
---@param player_key string
---@param msg string
---@param rgb table|nil
function Spells.tell_seat(player_key, msg, rgb)
    if Bridge and Bridge.tell then
        pcall(Bridge.tell, player_key, msg, rgb)
    elseif printToAll then
        pcall(printToAll, msg, rgb)
    end
end

---The base radius to judge a deploy point with BEFORE the card's standee is
---claimed (Dimension Breach, Mind Harvest, Back for More -- register B-17):
---Movement.base_radius_of's headless default, the same value Answer the
---Call's door measures when its ally has no standee. Stated, not measured.
---@return number inches
function Spells._unclaimed_base_radius()
    if Movement and Movement.base_radius_of then
        return Movement.base_radius_of(nil)
    end
    return 0.75
end

---Is `unit_id` on `side` relative to the caster?
---
---"allies" / "enemies" are RELATIVE TO THE CASTER everywhere in this engine
---(Phases._get_valid_spell_targets: `allies` and `owned_allies` are both
---`unit.owner == pk`, `enemies` is `unit.owner ~= pk`), and every nested and
---recalled cast passes the caster's own key down, so this test matches what the
---picker would have painted on any door.
---@param unit_id any a target array entry — a unit id, or anything else
---@param player_key string caster's player key
---@param side string "ally" (owner == caster) | "enemy" (owner ~= caster)
---@return boolean ok true when the entry is not a live unit, or is on that side
local function _side_ok(unit_id, player_key, side)
    local unit = unit_id and State.units and State.units[unit_id]
    if not unit then
        return true
    end
    if side == "ally" then
        return unit.owner == player_key
    end
    return unit.owner ~= player_key
end

---Say why the cast did nothing.
---
---Loud rather than a silent return: this branch is only reachable by a caller
---that walked no picker and therefore has no HUD to read, which is exactly the
---caller that most needs to be told. Same prefix, phrasing and amber as
---Barter's and Call to Arms' refusals.
---@param card_name string the printed card, for the chat prefix
---@param unit_id any the offending entry
---@param why string the clause this card's own slot enforces
---@return nil
local function _refuse_side(card_name, unit_id, why)
    local unit = unit_id and State.units and State.units[unit_id]
    printToAll("[" .. card_name .. "] " .. tostring((unit and unit.card_name) or unit_id) .. " " .. why, _REFUSE_COLOR)
end

---The point every one of a unit's attachment docks is measured from.
---
---`Bridge.move_attachment_card_to_discard`'s name-and-position scan — the only
---route left for an attachment with no bound GUID — needs this, and gets it
---from combat.lua on the defeat path. A non-defeat path has to derive it
---itself, and this is the same two-step resolution both Bridge dock functions
---use: the unit CARD's live position first, the battlefield standee only as
---the legacy fallback. They are NOT interchangeable — the unit card sits in
---the deployed row and the standee is out on the board, so handing the scan
---`unit.position` when a card exists points it several feet from every dock
---and it finds nothing.
---
---pcall-wrapped because the wrapper may belong to a destroyed object, where
---touching any field faults in a way a truth test cannot catch.
---@param unit table|nil
---@return table|nil position {x=,y=,z=} or the legacy {x,y,z} array; nil when
---        neither anchor is available (the scan is then unusable and the
---        caller should pass nil rather than a guess)
local function _attachment_anchor_pos(unit)
    if type(unit) ~= "table" then
        return nil
    end
    if unit.card_guid and unit.card_guid ~= "" and getObjectFromGUID then
        local card_obj = getObjectFromGUID(unit.card_guid)
        if card_obj then
            local ok, p = pcall(function()
                return card_obj.getPosition()
            end)
            if ok and p then
                return p
            end
        end
    end
    return unit.position
end
-- S78 F3 (ruling SM-e): Soul Mimicry's over-slot discard docks its card the
-- way Shatter's does, so it reads the same anchor.
Spells._attachment_anchor_pos = _attachment_anchor_pos

---Announce that an item has been DESTROYED, from a path that never touched
---`EffectRegistry.unequip_attachment`.
---
---THE ONE DISPATCH IN THIS FILE, shared by Gift of Flesh and Deadly Bargain on
---purpose. `spec/s43_ca50_fence_spec.lua` pins the count of
---`EffectRegistry.fire_item_destroyed` references per file (two: the presence
---guard and the pcall) precisely so the destroy fan-in cannot quietly spread;
---a second copy of these six lines would trip that fence, and rightly so.
---
---NOT routed through `unequip_attachment`: these paths push the item straight
---onto a pile, and walking the registry would waste skill un-grants and run the
---Lantern / Great Shield arms on a unit that is leaving the table.
---
---RELICS ARE GATED OUT INSIDE the emitter (`CARD_DB[name].card_type ==
---"relic"` -> fires nothing, returns false), so a caller never has to decide
---that for itself.
---
---pcall'd because a throwing listener must not strand a half-released unit --
---both callers still have a deregister and a `State.units` drop to come.
---@param unit_id string|nil the unit the item came off
---@param item_name string|nil
---@param owner string|nil the seat that owned the item
---@param site string the card name, for the beacon on a throwing listener
---@param reason string S53: `"defeat"` when the bearer was DEFEATED (Gift of
---       Flesh -- its half-award already counted the kit) or `"banish"` when it
---       was banished (Deadly Bargain, R-S53-3 -- a banish grants no mastery).
---       Neither pays item-destroyed mastery; both pay Hammerhaft's Heritage.
local function _fire_item_destroyed(unit_id, item_name, owner, site, reason)
    if EffectRegistry and EffectRegistry.fire_item_destroyed then
        local fired_ok, fire_err = pcall(EffectRegistry.fire_item_destroyed, unit_id, item_name, owner, reason)
        if not fired_ok and printToAll then
            printToAll(
                "["
                    .. site
                    .. "] a listener threw on "
                    .. tostring(item_name)
                    .. "'s destruction: "
                    .. tostring(fire_err),
                { r = 1, g = 0.5, b = 0.5 }
            )
        end
    end
end

---Destroy the kit a banished ally's replacement never received.
---
---🔴 S44 / CA-51, ruling R-S44-2. Deadly Bargain snapshots the ally's
---attachments, strips them (`reason = "transfer"` -- at strip time the outcome
---is not yet known) and banishes the unit card. When a Spirit receives the kit
---that transfer is the whole story; at every OTHER exit the snapshot used to be
---dropped on the floor, and the item was then in no unit's attachments, no
---hand, no deck and no discard, with its physical card still docked under a
---unit card that had already flown to the banish pile. It had left the game
---silently, and a Hammerhaft's Heritage seat was paid nothing for it.
---
---The ruling: those items are DESTROYED. The rules' only kit-destination rule
---is "unit card + equipped items -> owner's discard" (`game_rules.md:402`,
---scoped to defeat) and the discard is defined as the pile that holds destroyed
---items (`:57`); the card text only ever covers the Spirit-received case.
---
---LOGICAL INSERT FIRST, then the physical dispatch: the Bridge stacks the card
---at the height the discard pile now has (it reads `#State.players[pk].discard`).
---Same order as combat.lua's defeat sweep and Gift of Flesh, for the same reason.
---
---🔴 THE ANCHOR IS REAL, and the claim that it was not cost a review round.
---This used to pass `nil`, on the stated premise that "the ally's own card is
---already on the banish pile, so there is nothing to measure from". That is
---false: `Bridge.move_attachment_card_to_discard`'s own contract is that the
---anchor is the unit card's PRE-MOVE position, because "attachments are locked,
---so even after the unit card has been smooth-moved to discard the attachment
---still sits at this anchor until we move it" -- and nothing between the
---resolver's entry and this call moves an item card (`unequip_attachment` moves
---none; `_release_unit_model` touches only the standee and the unit card). With
---nil, path 2 -- the name-and-position scan, the ONLY route for an item with no
---bound GUID -- returned false before it started, so an unbound item got a
---discard entry while its locked card stayed at the banished ally's dock.
---
---`ctx.anchor_pos` is therefore the ally's unit-card position, captured beside
---the snapshot. The ONE arm that passes nil instead is the Spirit-refusal arm:
---the Spirit's own card can take the deployed slot the ally vacated, and a scan
---anchored there could match (within TOL_X) an identically-named item the Spirit
---DID receive and fling it to the discard. See the call sites.
---
---AND THE RETURN IS READ. A physical half that did not happen leaves the
---discard list naming a card still locked on the battlefield; the defeat sweep
---prints for exactly this outcome and this path printed nothing at all.
---
---⚠️ A RELIC DOES NOT GO TO A DISCARD -- it belongs to the relic deck -- but it
---is NOT skipped, which is what ruling R-S44-6 changed. The strip has already
---taken it off the ally by the time this runs, so "leave it alone" was never one
---of the options: the relic was in no unit's attachments, no pile, and not in
---`State.relic_deck`, i.e. out of the game. `Endgame.check_win_conditions`
---counts equipped relics over `State.units`, so losing one could hand the
---OPPONENT an instant relic_dominance win. It now takes §11's destination
---(`Combat.lose_relic_on_defeat`). S44 passed `penalty = false` (a banish is not
---a defeat); since S121 the 10-mastery penalty IS applied -- July 2026 rulebook
---p17: "When a unit equipped with a relic is defeated (or removed from the
---battlefield for any other reason), ... the unit's owner loses 10 mastery." A
---relic the deployed Spirit receives (`Spells._reequip_snapshot`) never reaches
---this function. `fire_item_destroyed` stays relic-gated inside, so the seat is
---still never paid for it.
---@param owner string|nil the seat whose discard receives the items
---@param ally_id string|nil the unit the items came off, for the event payload
---@param items table[]|nil `{ name, guid }` entries from Spells._snapshot_attachments
---@param ctx table|nil `{ unit = <the ally table>, death_pos = <its position>,
---        anchor_pos = <its unit-card position, or nil> }`, all captured before
---        `Spells._release_unit_model` flew the card and parked the standee.
local function _destroy_unreceived_kit(owner, ally_id, items, ctx)
    if type(items) ~= "table" or type(owner) ~= "string" then
        return
    end
    local seat = State.players[owner]
    if not seat or not seat.discard then
        return
    end
    ctx = ctx or {}
    -- S92 fix round: the cards this loop has already sent to the discard (GUID
    -- or object). A card mid smooth-move still reads the anchor, so two unbound
    -- same-name items would otherwise both "find" the first one.
    local kit_moved = {}
    for _, att in ipairs(items) do
        -- A snapshot entry with no name names nothing, and neither arm below can
        -- do anything useful with it.
        local named = type(att.name) == "string" and att.name ~= ""
        local card = named and CARD_DB and CARD_DB[att.name] or nil
        local is_relic = card ~= nil and card.card_type == "relic"
        if named and is_relic then
            -- S121: §11's destination AND its penalty. July 2026 rulebook p17:
            -- "When a unit equipped with a relic is defeated (or removed from
            -- the battlefield for any other reason), ... the unit's owner loses
            -- 10 mastery." A banish is such a removal (the S44 `penalty =
            -- false` is gone). Handed the relic by NAME because the strip has
            -- already rebuilt `unit.attachments`, and the position explicitly
            -- because the standee is already parked.
            if Combat and Combat.lose_relic_on_defeat then
                Combat.lose_relic_on_defeat(ally_id, ctx.unit, ctx.death_pos, {
                    relic = { name = att.name, guid = att.guid },
                    -- S45: the word the three relic beacons use. This ally was
                    -- BANISHED, and the lines said "defeated" until now.
                    event_label = "banish",
                })
            end
        elseif named then
            -- LOGICAL INSERT FIRST, then the physical dispatch: the Bridge
            -- stacks the card at the height the discard pile now HAS (it reads
            -- `#State.players[pk].discard`). Swap these two and the card is
            -- flung at the height of the card already on top -- two coincident
            -- unlocked Cards, which TTS auto-groups into a Deck.
            table.insert(seat.discard, att.name)
            -- S92 (RP-10): RETRIED before it gives up (Bridge.retry_physical),
            -- then the chat line AND the attention signal. The logical insert
            -- above already ran, so the table is what is behind.
            if Bridge and Bridge.move_attachment_card_to_discard then
                local item_name, item_guid, anchor = att.name, att.guid, ctx.anchor_pos
                local function try_move()
                    local moved, key =
                        Bridge.move_attachment_card_to_discard(owner, item_name, anchor, item_guid, kit_moved)
                    if moved == true and key ~= nil then
                        kit_moved[key] = true
                    end
                    return moved == true
                end
                local function exhausted()
                    if printToAll then
                        printToAll(
                            "[Deadly Bargain] "
                                .. tostring(item_name)
                                .. " was destroyed, but its card could not be moved to "
                                .. tostring(owner)
                                .. "'s discard pile -- it is still wherever it was. Move it by hand.",
                            { r = 1, g = 0.7, b = 0.4 }
                        )
                    end
                    if State.note_attention then
                        State.note_attention({
                            source = "Deadly Bargain",
                            card = item_name,
                            seat = owner,
                            class = "retry_failed",
                            believed = "in " .. tostring(owner) .. "'s discard pile",
                        })
                    end
                end
                if Bridge.retry_physical then
                    Bridge.retry_physical(try_move, exhausted)
                elseif not try_move() then
                    exhausted()
                end
            end
            -- `banish` (R-S53-3): banish collateral, not a destruction. The
            -- item goes to the discard and Hammerhaft is paid (R-S44-2), but
            -- "Banishing without defeating does NOT give mastery"
            -- (game_rules.md:61, :415), so no item-destroyed mastery moves.
            _fire_item_destroyed(ally_id, att.name, owner, "Deadly Bargain", "banish")
        end
    end
end

-- =========================================================
-- Spell Immunity for AoE bystanders (E-2 / gap 8)
-- =========================================================

---Name the card a resolver is currently running under.
---
---A resolver is handed its DEFINITION table, never the card name, and there are
---TWO dispatchers -- Spells.play_spell below and Spell Recall in
---effects/skills.lua -- so a "current spell" upvalue would have to be set in a
---file this one does not own, and saved/restored across the nested casts that
---Spells.DELEGATING_TARGET_EFFECTS performs. Reverse-mapping by TABLE IDENTITY
---needs neither: every card in Spells.DEFINITIONS owns its def table, so the
---match is exact even for an effect several cards share (single_damage).
---@param def table|nil The def table the dispatcher handed the resolver
---@param fallback string Card name to use when `def` is not a DEFINITIONS entry
---@return string
local function _spell_name_for_def(def, fallback)
    if def then
        for name, entry in pairs(Spells.DEFINITIONS) do
            if entry == def then
                return name
            end
        end
    end
    return fallback
end

---Run the Spell Immunity gate over an AoE resolver's OWN enumerated victims.
---
---E-2 / gap 8. The walk in Spells.play_spell can only ask the entries the
---CALLER put in `targets`, and for an area spell those are not the victims: a
---bare position (Cataclysmic Blast), a terrain guid (Nature's Wrath), an anchor
---ally (Corpse Explosion, Heartstab Blast, Trample Through), or nothing at all
---(Death's Call). Every unit the blast actually hits is enumerated inside the
---resolver, AFTER that gate has already run -- so a Spell-Immune bystander was
---never offered the prompt and always ate the damage. Cataclysmic Blast was the
---purest case: its targets[1] is a position table, so the gate had literally
---nobody to ask.
---
---ORDERING, deliberately: the whole victim list is gated FIRST and damaged
---SECOND. Interleaving (ask, damage, ask the next) lets a bystander be defeated
---by the splash while a later bystander's prompt is still parked in the single
---decision slot, which makes "was I even asked?" depend on the
---non-deterministic pairs() order of the enumeration. Gating first makes the
---prompt set a pure function of the board at resolution time, and matches what
---play_spell already does for a flat victim list. A unit that IS defeated
---mid-splash after answering is then skipped by the damage steppers, which all
---guard on State.units[uid] (Combat.apply_damage_seq, combat.lua:707).
---
---G6 is preserved: every caller still enumerates BEFORE any process_defeat, so
---the source still exists, and the enumerations stay rim-to-rim. G7 is
---untouched: this inserts a gate AHEAD of the damage and does not change the
---damage channel -- every splash/area damage call downstream keeps exactly the
---shape it already had.
---
---🔴 NOT FOLDABLE INTO `Spells.gate_channel_immunity`, and S28 Stage F looked.
---That gate's whole shape is the DELEGATING / ANCHOR / flat decision, and none
---of the three applies here: this function's input is not a caller-supplied
---`targets` array at all, it is the resolver's OWN enumeration of everything
---the blast reached. Every entry is a victim, so there is no anchor slot for an
---all-or-nothing rule to attach to and no positional contract to protect --
---"drop the ignorers, keep the rest" is the only correct shape there is. Routing
---this through the channel gate would additionally mean looking up
---ANCHOR_TARGET_EFFECTS by the resolver's own effect key, which for
---corpse_explosion IS an anchor effect: one immune bystander would then void
---the blast that its anchor had already legitimately authorised. The shared part
----- the chat line -- is `Spells._announce_ignorers`, and that is shared.
---@param victims table Array of unit ids the resolver enumerated
---@param def table|nil The resolver's own def table (names the prompt)
---@param fallback_name string Card name to fall back on
---@param on_survivors fun(kept: table) called EXACTLY once, on every path
local function _gate_aoe_victims(victims, def, fallback_name, on_survivors)
    local spell_name = _spell_name_for_def(def, fallback_name)
    -- One-shot. _filter_immune_targets already answers exactly once, but this
    -- continuation is reached from INSIDE State.resolve_decision's pcall the
    -- moment a bystander answers, so the terminal is latched locally the way
    -- every comparable site in the engine does it (play_spell's `post_ran`,
    -- combat.lua's `applied`, trample_through's `tail_ran`).
    local ran = false
    Spells._filter_immune_targets(victims, spell_name, function(kept, ignored)
        if ran then
            return
        end
        ran = true
        Spells._announce_ignorers(ignored, spell_name)
        on_survivors(kept)
    end)
end

-- Single damage: deal X damage to one target
_resolvers["single_damage"] = function(def, targets, _player_key, resolver_done)
    if not targets[1] then
        return -- nothing to damage; sync path runs the dispatcher tail
    end
    Combat.apply_damage_seq({ targets[1] }, def.damage, _spell_ctx, nil, resolver_done)
    return true
end

-- Multi damage: deal X damage to up to N targets
_resolvers["multi_damage"] = function(def, targets, _player_key, resolver_done)
    local max = def.max_targets or #targets
    local list = {}
    for i = 1, math.min(max, #targets) do
        if targets[i] then
            table.insert(list, targets[i])
        end
    end
    Combat.apply_damage_seq(list, def.damage, _spell_ctx, nil, resolver_done)
    return true
end

-- Conditional damage: deal base or enhanced based on condition
_resolvers["conditional_damage"] = function(def, targets, _player_key, resolver_done)
    if not targets[1] then
        return
    end
    local target_id = targets[1]
    local damage = def.base_damage

    if def.condition == "hit_scored_this_activation" then
        if State.current_activation and State.current_activation.hits_scored_against then
            local hits = State.current_activation.hits_scored_against[target_id] or 0
            if hits > 0 then
                damage = def.enhanced_damage
            end
        end
    end

    Combat.apply_damage_seq({ target_id }, damage, _spell_ctx, nil, resolver_done)
    return true
end

-- Heal: recover X health for one target
_resolvers["heal"] = function(def, targets)
    if targets[1] and State.units[targets[1]] then
        Combat.recover_health(targets[1], def.amount, _spell_ctx)
    end
end

-- Damage and buff: deal damage + register temporary stat modifier
_resolvers["damage_and_buff"] = function(def, targets, _player_key, resolver_done)
    if not targets[1] then
        return
    end
    local target_id = targets[1]

    -- Register the temporary stat buff (cleaned at activation end) AFTER damage
    -- resolves, so a deferred Persist prompt runs first — skipped if the damage
    -- defeated the target (process_defeat removed it).
    local function register_buff()
        if State.units[target_id] then
            -- S66 (G1, owner ruling): the buff is NAMED after the spell, so a
            -- second cast of the same spell on one unit applies once. The
            -- name is resolved HERE (a def table cannot be serialized) and
            -- its fallback is the BASE source id -- never the per-record
            -- unique sid (S69), which would make two casts of an
            -- unregistered def add instead of applying once.
            local base_sid = "spell_buff:" .. def.buff_stat .. ":" .. target_id
            Spells.arm_activation_effect("damage_and_buff", {
                target_id = target_id,
                buff_stat = def.buff_stat,
                buff_value = def.buff_value,
                spell_name = _spell_name_for_def(def, base_sid),
            })
        end
        resolver_done()
    end

    if def.damage and def.damage > 0 then
        Combat.apply_damage_seq({ target_id }, def.damage, _spell_ctx, nil, register_buff)
    else
        register_buff()
    end
    return true
end

-- Apply Frailty: register temporary damage amplification handler
_resolvers["apply_frailty"] = function(def, targets)
    if not targets[1] then
        return
    end
    local target_id = targets[1]

    if State.units[target_id] then
        Spells.arm_activation_effect("apply_frailty", { target_id = target_id, frailty_level = def.frailty_level })
    end
end

-- S69 (D-23) builders for the two resolvers above. Same event, priority and
-- body as the pre-S69 inline handlers; only the source id is per record.
-- data = {target_id, buff_stat, buff_value, spell_name}
Spells._effect_base_sid["damage_and_buff"] = function(d)
    return "spell_buff:" .. tostring(d.buff_stat) .. ":" .. tostring(d.target_id)
end
Spells._effect_builders["damage_and_buff"] = function(rec)
    local d = rec.data
    local target_id = d.target_id
    Events.on("on_compute_stat", function(payload)
        if payload.unit_id ~= target_id then
            return
        end
        if payload.stat_name ~= d.buff_stat then
            return
        end
        if StatMods and StatMods.contribute then
            StatMods.contribute(payload, d.spell_name, d.buff_value)
        else
            payload.value = payload.value + d.buff_value
        end
    end, {
        source_id = rec.sid,
        priority = 3,
    })
end

-- data = {target_id, frailty_level}
Spells._effect_base_sid["apply_frailty"] = function(d)
    return "spell_frailty:" .. tostring(d.target_id)
end
Spells._effect_builders["apply_frailty"] = function(rec)
    local d = rec.data
    local target_id = d.target_id
    Events.on("on_damage_about_to_be_dealt", function(payload)
        if payload.target_id ~= target_id then
            return
        end
        -- S69 ADJ-1: Frailty is "whenever this unit is DEALT damage". At p4
        -- this sees the post-prevention amount (Ward / Shield / Resistance
        -- run at p2), so a hit prevented to 0 was not dealt and stays 0.
        if payload.amount <= 0 then
            return
        end
        payload.amount = payload.amount + d.frailty_level
        -- S288 (December 2026 FAQ p19, ANDRAVON): the extra is recorded, so a prevention that drains after this
        -- pipeline (Andravon's Protection's continuation) judges the damage "before applying Frailty" and, when it
        -- prevents all of it, takes the extra away too ("If the damage is fully prevented, does the unit still
        -- suffer the extra damage from Frailty? A: No.").
        payload.frailty_extra = (payload.frailty_extra or 0) + d.frailty_level
    end, {
        source_id = rec.sid,
        priority = 4, -- after prevention, before floor
    })
end

-- Exhaust target: exhaust a basic-rank enemy
_resolvers["exhaust_target"] = function(_def, targets)
    if not targets[1] then
        return
    end
    local target_id = targets[1]
    local unit = State.units[target_id]
    if unit then
        unit.exhausted = true
        -- Visual: HUD "Activated" condition only. Do NOT tip the standee onto
        -- its side — same convention as Actions.end_activation. The tip was the
        -- last survivor of the retired anti-pattern and it also lied to the
        -- round refresh, which un-rotates standees to signal "refreshed".
        local obj = getObjectFromGUID(unit.guid)
        if obj then
            HudCompat.set_activated(obj, true)
        end
    end
end

-- S160 (round 13, review10c W2): a grant channel played OUTSIDE the caster's
-- own unit's activation -- through Chaotic Impulse, an extra channel the July
-- 2026 FAQ allows "even during my opponents' activation? A: Yes." (EFFIGY OF
-- CHAOS) -- used to append its grant to the ENEMY's activation, where no
-- spell tail of the caster ever drains it: the card and its echo were spent
-- for nothing. The text ("An ally performs an action ...", "An ally performs
-- an attack.", "An ally performs a move ...") makes the action part of the
-- spell's resolution, and FAQ HIT AND RUN answers that a unit acting through
-- Adrenaline Rush outside its own activation is legal ("Can a unit trigger
-- this ability even if it is not its activation? (Such as playing the
-- Adrenaline Rush spell) A: Yes."). So such a grant is driven AT ONCE, on
-- the caster's seat (the granted prompts' player_key is the unit's owner),
-- before the spell's tail -- the shape Arcane Mirroring and Entrap the Mind
-- (S121) already use. A cast in the caster's own activation keeps the spell
-- tail's drain (Phases._drain_granted_actions), unchanged.

---True when `player_key` casts while an activation of a unit it does not
---control is live.
---@param player_key string|nil
---@return boolean
function Spells.grant_out_of_own_activation(player_key)
    local act = State.current_activation
    local u = act and act.unit_id and State.units[act.unit_id]
    return player_key ~= nil and u ~= nil and u.owner ~= player_key
end

---Drive the grant `entry` (already on the live activation's list) now, then
---`resolver_done`. The ring is pointed back at the active unit afterwards
---(Arcane Mirroring's finish_swift).
---@param entry table
---@param resolver_done function|nil
local function _drive_grant_now(entry, resolver_done)
    local act = State.current_activation
    local done = false
    local function finish()
        if done then
            return
        end
        done = true
        if act and act.unit_id and State.current_activation == act and Bridge and Bridge.show_movement_range then
            pcall(Bridge.show_movement_range, act.unit_id)
        end
        if resolver_done then
            resolver_done()
        end
    end
    if entry.action == "attack" then
        Phases._prompt_granted_attack(entry, finish)
    elseif entry.action == "move" then
        Phases._prompt_granted_move(entry, finish)
    else
        -- `skipped` keeps any drain off the entry this drives (Entrap's shape);
        -- the ap_action door filters `consumed` / `closed`, never `skipped`.
        entry.skipped = true
        Phases._run_granted_ap_action(entry, finish)
    end
end

---A grant just recorded on the live activation: when cast outside the
---caster's own activation, drive it now (returns true: the resolver owns
---resolver_done); otherwise nil (the spell tail drains it, as before).
---@param entry table
---@param player_key string|nil
---@param resolver_done function|nil
---@return boolean|nil async
local function _drive_if_out_of_turn(entry, player_key, resolver_done)
    if
        resolver_done
        and Spells.grant_out_of_own_activation(player_key)
        and Phases
        and Phases._prompt_granted_attack
    then
        _drive_grant_now(entry, resolver_done)
        return true
    end
    return nil
end
-- S209: For Hate's Sake (effects/nartak_spells.lua) records its grant the same way.
Spells.drive_grant_if_out_of_turn = _drive_if_out_of_turn

-- Grant attack: grant ally a free attack
_resolvers["grant_attack"] = function(_def, targets, player_key, resolver_done)
    if not targets[1] then
        return
    end
    local target_id = targets[1]
    if State.current_activation and State.units[target_id] then
        local entry = {
            unit_id = target_id,
            action = "attack",
        }
        table.insert(State.current_activation.granted_actions, entry)
        Events.fire("on_free_action_granted", {
            unit_id = target_id,
            action = "attack",
            source = "Valorous Command",
        })
        return _drive_if_out_of_turn(entry, player_key, resolver_done)
    end
end

-- Grant move: grant ally a free move (optionally no retaliation)
_resolvers["grant_move"] = function(def, targets, player_key, resolver_done)
    if not targets[1] then
        return
    end
    local target_id = targets[1]
    if State.current_activation and State.units[target_id] then
        local entry = {
            unit_id = target_id,
            action = "move",
            no_retaliation = def.no_retaliation or false,
        }
        table.insert(State.current_activation.granted_actions, entry)
        Events.fire("on_free_action_granted", {
            unit_id = target_id,
            action = "move",
            source = "Liastrum Stride",
            no_retaliation = def.no_retaliation or false,
        })
        return _drive_if_out_of_turn(entry, player_key, resolver_done)
    end
end

-- Second Wind: refresh an exhausted ally if outnumbered
_resolvers["second_wind"] = function(_def, targets, player_key)
    if not targets[1] or not State.units[targets[1]] then
        return
    end

    -- Count enemies vs allies
    local allies = 0
    local enemies = 0
    for _, u in pairs(State.units) do
        if u.owner == player_key then
            allies = allies + 1
        else
            enemies = enemies + 1
        end
    end

    if enemies > allies then
        local target = State.units[targets[1]]
        target.exhausted = false
        local obj = getObjectFromGUID(target.guid)
        if obj then
            HudCompat.set_activated(obj, false)
        end
    end
end

-- Nature's Wrath: deal 2 spell damage to all units on a terrain piece
_resolvers["natures_wrath"] = function(def, targets, _player_key, resolver_done)
    local terrain_guid = targets[1]
    if not terrain_guid then
        return
    end

    -- Find terrain entry by guid
    local terrain_entry
    for _, entry in ipairs(State.terrain_pieces) do
        if entry.guid == terrain_guid then
            terrain_entry = entry
            break
        end
    end
    if not terrain_entry then
        return
    end

    -- Collect affected units first (before mutating state), then sequence so
    -- each Persist bearer's prompt resolves before the next is raised.
    local hit_ids = {}
    for uid in pairs(State.units) do
        if Terrain.is_on_terrain(uid, terrain_entry) then
            table.insert(hit_ids, uid)
        end
    end

    -- E-2: targets[1] is a terrain GUID, so play_spell's immunity walk had
    -- nobody to ask -- the occupants are only known here.
    _gate_aoe_victims(hit_ids, def, "Nature's Wrath", function(kept)
        Combat.apply_damage_seq(kept, 2, _spell_ctx, nil, resolver_done)
    end)
    return true
end

-- Corpse Explosion: 3 spell damage to units within 3" of target ally, then ally is defeated
_resolvers["corpse_explosion"] = function(def, targets, _player_key, resolver_done)
    local ally_id = targets[1]
    if not ally_id or not State.units[ally_id] then
        return
    end

    local SPLASH_RANGE_INCHES = 3

    -- Gather targets first (before modifying state -- G6: collect AoE targets
    -- before process_defeat so the source still exists).
    -- Rim-to-rim (G6): "all other units within 3 inches" of the chosen ally.
    -- Both operands are real units, so is_within applies directly; the old
    -- centre-to-centre form under-reached by the two base radii (~1.5").
    local splash_ids = {}
    for uid in pairs(State.units) do
        if uid ~= ally_id then
            if Movement.is_within(ally_id, uid, SPLASH_RANGE_INCHES) then
                table.insert(splash_ids, uid)
            end
        end
    end

    -- E-2: play_spell gated the ANCHOR (Spells.ANCHOR_TARGET_EFFECTS), whose
    -- ignore voids the whole resolver -- but the splash victims are enumerated
    -- here, after that walk, so they need their own gate. A bystander opting
    -- out spares only itself; the sacrifice still happens (game_rules.md:537
    -- makes the anchor, not the splash, the all-or-nothing slot).
    --
    -- Apply splash damage sequentially, then self-defeat the sacrificed ally
    -- once every splashed unit (and any deferred Persist prompt) has resolved.
    _gate_aoe_victims(splash_ids, def, "Corpse Explosion", function(kept)
        Combat.apply_damage_seq(kept, 3, _spell_ctx, nil, function()
            if State.units[ally_id] then
                Combat.process_defeat(ally_id, nil, resolver_done)
            else
                resolver_done()
            end
        end)
    end)
    return true
end

-- Cataclysmic Blast: 5 spell damage to all units within 3" of target position
---S132: deal `amount` to `ids` one unit at a time in the CASTER's order.
---July 2026 FAQ p17, CATACLISMIC BLAST: "Q: When multiple units suffer damage
---from this spell, who decides the order in which the damage is dealt to each
---unit? A: The player who played the spell." With two or more units still in
---play the caster picks the NEXT one through the existing unit picker
---(`action_select_spell_target`, Phases._prompt_spell_target, compelled: no
---Cancel); that unit takes its damage (and its defeat) before the next pick. One
---unit left: no prompt. A cancel / give-up / refused render keeps the listed
---order for the rest. Design choice (the FAQ names the chooser, not the
---mechanism): picks interleave with the damage.
---@param pk string the caster
---@param card_name string
---@param ids string[]
---@param amount number
---@param ctx table damage context
---@param done fun()
---@param opts table|nil S202 (Tremor, a unit's ability): `killer_id` credited
--- with a defeat (nil for a spell), `label` for the prompt (default the card
--- name: "<label> — choose the next unit to damage"), `order_pick` copied onto
--- the prompt's context ({ source, damage }: what the bot and the agent read
--- for an order pick that is not Cataclysmic Blast's).
function Spells._damage_in_caster_order(pk, card_name, ids, amount, ctx, done, opts)
    opts = opts or {}
    local killer_id = opts.killer_id
    local remaining = {}
    for _, id in ipairs(ids) do
        if State.units[id] then
            remaining[#remaining + 1] = id
        end
    end
    if #remaining == 0 then
        done()
        return
    end
    local function deal(id)
        for i, r in ipairs(remaining) do
            if r == id then
                table.remove(remaining, i)
                break
            end
        end
        Combat.apply_damage_seq({ id }, amount, ctx, killer_id, function()
            Spells._damage_in_caster_order(pk, card_name, remaining, amount, ctx, done, opts)
        end)
    end
    if #remaining == 1 or not (Phases and Phases._prompt_spell_target) then
        deal(remaining[1])
        return
    end
    local set = {}
    for _, id in ipairs(remaining) do
        set[id] = true
    end
    local answered = false
    local function fallback()
        if answered then
            return
        end
        answered = true
        Combat.apply_damage_seq(remaining, amount, ctx, killer_id, done)
    end
    Phases._prompt_spell_target(pk, card_name, {
        target_filter = "any_unit",
        max_targets = 1,
        candidate_filter = function(uid)
            return set[uid] == true
        end,
    }, {
        prompt = tostring(opts.label or card_name) .. " — choose the next unit to damage",
        order_pick = opts.order_pick,
        mandatory = true,
        on_targets = function(picked)
            if answered then
                return
            end
            answered = true
            local id = type(picked) == "table" and picked[1] or nil
            if type(id) == "table" then
                id = id.unit_id
            end
            if not (id and set[id]) then
                answered = false
                fallback()
                return
            end
            deal(id)
        end,
        on_cancel = fallback,
        on_refused = fallback,
    })
end

_resolvers["cataclysmic_blast"] = function(def, targets, player_key, resolver_done)
    local pos = targets[1]
    if not pos or type(pos) ~= "table" then
        return
    end

    -- Rim-to-rim (G6). The target is a bare POINT on the table, so the
    -- ONE-SIDED form applies: only each unit's own base radius comes off the
    -- centre distance. The old `distance <= to_tts(3)` had no rim term at all
    -- and under-reached by one base radius (~0.75"). Ruled rim-aware 2026-08-08.
    local BLAST_RANGE_INCHES = 3
    local hit_ids = {}
    for uid in pairs(State.units) do
        if Movement.is_within_position(uid, pos, BLAST_RANGE_INCHES) then
            table.insert(hit_ids, uid)
        end
    end

    -- E-2, the purest case: targets[1] is a bare POSITION, so play_spell's
    -- immunity walk had literally nobody to ask and no unit in the blast was
    -- ever offered the prompt. The victim list only exists here.
    -- S132: in the caster's order (Spells._damage_in_caster_order). Sorted
    -- first so the unasked default no longer depends on `pairs`.
    table.sort(hit_ids)
    _gate_aoe_victims(hit_ids, def, "Cataclysmic Blast", function(kept)
        Spells._damage_in_caster_order(player_key, "Cataclysmic Blast", kept, 5, _spell_ctx, resolver_done)
    end)
    return true
end

-- Heartstab Blast: 3 spell damage to units within engagement range of target ally, then push 2"
_resolvers["heartstab_blast"] = function(def, targets, player_key, resolver_done)
    local ally_id = targets[1]
    if not ally_id or not State.units[ally_id] then
        return
    end

    -- Captured up front: the push below happens inside apply_damage's
    -- on_complete, by which point the ally may already have been removed.
    local ally_pos = State.units[ally_id].position

    -- Gather nearby units (not the ally itself).
    -- Card text says "nearby", which IS engagement range and is rim-to-rim by
    -- definition -- engagement.lua:52 and Movement.is_nearby both go through
    -- Bridge.within_rim. The old centre-to-centre form disagreed with the
    -- engagement system it was supposed to mirror, under-reaching by the two
    -- base radii (~1.5").
    local nearby_ids = {}
    for uid in pairs(State.units) do
        if uid ~= ally_id then
            -- S121: "nearby" is "Within 1" and in LoE" (July 2026 RB p27) --
            -- Movement.is_within carries the LoE (and since S123 so does
            -- is_nearby, engagement's predicate -- the same answer at 1").
            if Movement.is_within(ally_id, uid, Config.ENGAGEMENT_RANGE) then
                table.insert(nearby_ids, uid)
            end
        end
    end
    -- S62 (CA-17, review lens B): the pushes stop on contact now, so two
    -- victims in line can block each other and the ORDER decides the board.
    -- Farthest from the ally first (ties by id), so an outer victim is pushed
    -- clear before the inner one slides into it -- deterministic, and the
    -- order a table would choose.
    local function dist_from_ally(uid)
        local u = State.units[uid]
        return (u and u.position and Movement.distance(ally_pos, u.position)) or 0
    end
    table.sort(nearby_ids, function(a, b)
        local da, db = dist_from_ally(a), dist_from_ally(b)
        if da ~= db then
            return da > db
        end
        return a < b
    end)

    -- E-2: play_spell gated the ANCHOR ally only; the "nearby" victims are
    -- enumerated here. Ignoring the spell also skips the PUSH, not just the
    -- damage -- an ignored unit is untouched by the whole effect.
    --
    -- Apply damage and push survivors, one target at a time. The per-target push
    -- is a post-damage side effect, so it runs in each apply_damage on_complete —
    -- after any deferred Persist prompt — and only on units that survived. (Not
    -- apply_damage_seq, which has no per-target hook for the push.)
    _gate_aoe_victims(nearby_ids, def, "Heartstab Blast", function(kept)
        local i = 0
        local function step()
            i = i + 1
            local uid = kept[i]
            if not uid then
                resolver_done()
                return
            end
            if not State.units[uid] then
                step()
                return
            end
            Combat.apply_damage(uid, 3, _spell_ctx, function()
                if State.units[uid] and Combat.check_defeat(uid) then
                    Combat.process_defeat(uid, nil, step)
                else
                    -- S268: the push's queue is drained before the next victim
                    -- (a lethal Hazardous landing's defeat, Last Wail's offer
                    -- included, completes first).
                    local conts = {}
                    if State.units[uid] then
                        -- S205: the caster's push (Heavy ignores it on an enemy)
                        Movement.force_push(uid, ally_pos, 2, { by = player_key, continuations = conts })
                    end
                    Events.drain_continuations(conts, step, "on_move_resolved")
                end
            end)
        end
        step()
    end)
    return true
end

-- Grant AP action: grant target an AP budget for a sub-action
_resolvers["grant_ap_action"] = function(def, targets, player_key, resolver_done)
    if not targets[1] or not State.units[targets[1]] then
        return
    end
    local target_id = targets[1]
    if State.current_activation then
        local entry = {
            unit_id = target_id,
            action = "ap_action",
            ap_budget = def.ap_budget or 1,
            -- S151: only Unstoppable Rush's def carries these (Adrenaline
            -- Rush's "costs 1AP" holds neither 2-AP action).
            allow_charge = def.allow_charge or nil,
            allow_shift = def.allow_shift or nil,
        }
        table.insert(State.current_activation.granted_actions, entry)
        Events.fire("on_free_action_granted", {
            unit_id = target_id,
            action = "ap_action",
            ap_budget = def.ap_budget or 1,
            source = def.ap_budget == 2 and "Unstoppable Rush" or "Adrenaline Rush",
        })
        -- S160 (W2): cast outside the caster's own activation -> driven now.
        return _drive_if_out_of_turn(entry, player_key, resolver_done)
    end
end

---S258 (owner, 2026-12-16: "any attack is an attack regardless if its granted"): a spell's own attack,
---from its declaration to its hit window, in a normal attack's order: the `attack_declared` window (Rush of
---Salvation, Shifting Winds), a ranged attack's free hits from the attacker's engaged enemies (S259), Penance,
---the die, the `after_attack_roll` windows (Brewing Fate, Fortune's Favor; then the attacker's after-roll
---step), the roll scored, the `hit_scored` window (Disembody).
---The shared helpers in actions.lua open the windows; with nothing castable each delivers inline.
---Exactly one of the three continuations runs, once:
---  k.hit(result, target_id, absorber_id) -- target_id after a redirect; absorber_id a Rush absorber or nil
---  k.gone() -- a unit left in a window or during the free hits (the attacker still standing): no attack result
---  k.self_defeated() -- the attacker was defeated before its roll: its own Penance, or (S259) a free hit
---`k.before_roll(target_id)` (optional) runs once the target is final, before Penance and the die.
---@param attacker_id string
---@param target_id string
---@param attack_type string "melee"|"ranged"
---@param kind string the attack kind the HUD names
---@param roll_ctx table Combat.roll_die context (target_card is filled from the final target)
---@param k table { hit, gone, self_defeated, before_roll? }
local function _spell_attack(attacker_id, target_id, attack_type, kind, roll_ctx, k)
    local ended = false
    local function once(fn)
        return function(...)
            if ended then
                return
            end
            ended = true
            fn(...)
        end
    end
    local hit, gone, self_defeated = once(k.hit), once(k.gone), once(k.self_defeated)

    local function roll_part(tid, absorber_id)
        if k.before_roll then
            k.before_roll(tid)
        end
        local ctx = {}
        for key, v in pairs(roll_ctx or {}) do
            ctx[key] = v
        end
        local tu = State.units[tid]
        if tid ~= target_id or not ctx.target_card then
            ctx.target_card = tu.card_name or tid
        end
        local function on_roll(die, acc_bonus)
            -- S301: `log_tag` names the attack in the game log's roll line (and the agent view's, which reads the
            -- same opts); Combat.resolve_attack reads only preview / retaliation / acc_bonus for the rules.
            local opts = { log_tag = kind }
            if acc_bonus and acc_bonus ~= 0 then
                opts.acc_bonus = acc_bonus
            end
            local result = Combat.resolve_attack(attacker_id, tid, attack_type, die, opts)
            -- S301 (record / display only): the roll's result line, as every other attack pipeline prints, and a
            -- record event for the match recorder. NOT on_attack_result: that is a rules seam (Thunderous
            -- Devastation's upgrade and others) whose scope a spell's attack does not join without a ruling.
            -- `on_spell_attack_result` has no rules listener; fired before the hit window, as on_attack_result is.
            if Combat.announce_attack then
                Combat.announce_attack(attacker_id, tid, result, kind)
            end
            Events.fire("on_spell_attack_result", {
                attacker_id = attacker_id,
                target_id = tid,
                attack_type = attack_type,
                result = result,
                source = kind,
            })
            if Actions and Actions.hit_scored_then then
                Actions.hit_scored_then(attacker_id, tid, attack_type, result, nil, function()
                    hit(result, tid, absorber_id)
                end)
            else
                hit(result, tid, absorber_id)
            end
        end
        local roll_cb
        if Actions and Actions.roll_windows_then then
            roll_cb = Actions.roll_windows_then(attacker_id, tid, attack_type, kind, on_roll, function()
                gone()
            end)
        else
            roll_cb = function(die)
                on_roll(die, 0)
            end
        end
        Combat.penance_then(attacker_id, tid, attack_type, function()
            local a = State.units[attacker_id]
            if not a then
                gone()
                return
            end
            Combat.roll_die(a.owner, roll_cb, ctx)
        end, function()
            self_defeated()
        end)
    end

    local function after_declared(tid, absorber_id)
        if not State.units[attacker_id] or not State.units[tid] then
            gone()
            return
        end
        -- S259 (owner, 2026-12-17; FAQ p11 "Can units make ranged attacks while
        -- engaged? A: Yes, provoking retaliation."): a RANGED attack by an engaged
        -- unit gives each engaged enemy its free hit, after the declared window
        -- and before Penance and the die (rules 6.3; the skill attacks' and
        -- Overwatch's order), through the one mechanism. An attacker the free
        -- hits defeat makes no attack: self_defeated (FAQ REBOUNDING THROW:
        -- defeated "before resolving that attack ... A: No." -- the item is not
        -- returned); a target gone meanwhile: gone. A melee attack provokes
        -- nothing (ranged_free_hits_then calls on at once).
        if attack_type == "ranged" and Actions and Actions.ranged_free_hits_then then
            Actions.ranged_free_hits_then(attacker_id, attack_type, tid, function()
                roll_part(tid, absorber_id)
            end, function()
                if State.units[attacker_id] then
                    gone()
                else
                    self_defeated()
                end
            end, "attacker defeated by a free hit")
            return
        end
        roll_part(tid, absorber_id)
    end

    if Actions and Actions.attack_declared_then then
        Actions.attack_declared_then(attacker_id, target_id, attack_type, after_declared)
    else
        after_declared(target_id, nil)
    end
end

---S258: a spell attack's damage with a Rush of Salvation absorber honoured (Actions.apply_attack_damage's
---rule: the absorber takes the whole figure; a Relentless attacker's damage is not absorbed), keeping the
---spell's own damage context (Trial of Stone's tally counts an absorb, FAQ p24). The unit that took it is
---checked for defeat (the attacker credited), then `on_done()`.
---S261 (S260 review): `wrap` is the resolver's _spell_attack_guard. The damage can suspend (a
---`damage_about_to_be_dealt` window, an async defeat such as a Persist prompt) and resume from
---State.resolve_decision, a stack no guard of the resolver's is on: the landed damage's step (the defeat check,
---the defeat, `on_done`) and the defeat's own completion are each wrapped, so a throw there still ends the cast.
---@param attacker_id string
---@param target_id string
---@param absorber_id string|nil
---@param amount number
---@param ctx table
---@param on_done fun()
---@param wrap? fun(fn: function): function
local function _spell_attack_damage(attacker_id, target_id, absorber_id, amount, ctx, on_done, wrap)
    wrap = wrap or function(fn)
        return fn
    end
    local hit_id = target_id
    local c = ctx
    local absorber = absorber_id and State.units[absorber_id]
    if
        absorber
        and (amount or 0) > 0
        and not (Combat.is_relentless and Combat.is_relentless(attacker_id, target_id))
        -- S276 (owner, 2026-12-21): a graze the defender's Phasing prevents is not damage "that would be dealt"
        -- (inert today: a spell attack's context carries no attack_result, so Phasing never meets it).
        and not (Combat.phasing_prevents_attack and Combat.phasing_prevents_attack(attacker_id, target_id, ctx))
    then
        hit_id = absorber_id
        c = {}
        for key, v in pairs(ctx or {}) do
            c[key] = v
        end
        local sc = {}
        for key, v in pairs(type(c.source_context) == "table" and c.source_context or {}) do
            sc[key] = v
        end
        sc.absorbed = true
        sc.absorbed_for = target_id
        c.source_context = sc
        if printToAll then
            local defender = State.units[target_id]
            printToAll(
                string.format(
                    -- S279 (faults7 #27): words only
                    "%s absorbs %d damage for %s (Rush of Salvation; the figure before its own "
                        .. "reductions, such as Resistance)",
                    tostring(absorber.card_name or absorber_id),
                    amount,
                    tostring((defender and defender.card_name) or target_id)
                ),
                { r = 0.6, g = 0.85, b = 1 }
            )
        end
    end
    if not State.units[hit_id] then
        on_done()
        return
    end
    Combat.apply_damage(
        hit_id,
        amount,
        c,
        wrap(function()
            if State.units[hit_id] and Combat.check_defeat(hit_id) then
                -- S292 second fix round (review D2): whether the unit this damage defeated stood nearby the attacker
                -- (Cleave's "defeats a nearby enemy"), measured before process_defeat removes the body -- as
                -- Actions.perform_attack measures its `defeated_nearby`. Handed to `on_done`.
                local nearby = State.units[attacker_id] ~= nil
                        and Movement
                        and Movement.is_within
                        and Movement.is_within(attacker_id, hit_id, Config.ENGAGEMENT_RANGE)
                    or false
                Combat.process_defeat(
                    hit_id,
                    attacker_id,
                    wrap(function()
                        on_done(nearby == true)
                    end)
                )
            else
                on_done(false)
            end
        end)
    )
end

---S292 second fix round (review D2; owner answer D, 2026-12-24: Cleave fires on a kill by any melee attack, whatever
---granted it, except Divine Retribution's attack). Cleave: "Whenever this unit defeats a nearby enemy with a melee
---attack, it may perform a free melee attack." A Trial of Stone swing ("An ally performs a melee attack. Then the
---defender performs a melee attack against that ally") that defeated a nearby enemy gives its Cleave bearer the free
---attack, immediately (July 2026 FAQ p27), once per kill. The swing fires no on_attack_resolved, so no other Cleave
---path sees it. The ACTIVE unit's Cleave goes through its own drain, as the on_attack_resolved trigger drives it
---(Phases._drain_cleave_attacks: its free attack's kill chains there, once); any other bearer through the drain a
---non-active kill uses (Phases._drain_retaliation_cleave, labelled "Cleave", not "(retaliation)"). Not for Rebounding
---Throw: its attack is a ranged attack (card text). No other after-attack effect is fired for a spell-made attack.
---@param swinger_id string the unit that made the swing
---@param killed_nearby boolean the swing's damage defeated a unit nearby the swinger
---@param after fun()
local function _spell_swing_cleave(swinger_id, killed_nearby, after)
    if
        not killed_nearby
        or not State.units[swinger_id]
        or not (EffectRegistry and EffectRegistry.has_skill and EffectRegistry.has_skill(swinger_id, "Cleave"))
        or not Phases
    then
        after()
        return
    end
    local act = State.current_activation
    if act and act.unit_id == swinger_id and Phases._drain_cleave_attacks then
        act.free_melee_attack = true
        local was_charging = act.is_charging
        act.is_charging = false
        Phases._drain_cleave_attacks(swinger_id, function()
            if State.current_activation == act then
                act.is_charging = was_charging
            end
            after()
        end, { in_drain = true })
        return
    end
    if Phases._drain_retaliation_cleave then
        Phases._drain_retaliation_cleave(swinger_id, after, { not_retaliation = true })
        return
    end
    after()
end

---S292 third fix round (owner ruling 2026-12-24: the order follows the FAQ). After a Trial of Stone swing, the
---attacked unit's Counterattack / Riposte answer ("Whenever a hit is scored against this unit, it may retaliate after
---the damage resolves") and the swinger's Cleave ("Whenever this unit defeats a nearby enemy with a melee attack")
---are triggered by the same swing, so they are simultaneous: July 2026 FAQ p35, CLEAVE + PROTECTION + COUNTERATTACK
---("... therefore triggering both Cleave and Counterattack, which of these abilities resolve first? A: The player with
---initiative chooses."); December 2026 FAQ, CLEAVE ("can I choose to resolve Cleave as the last effect? A: Yes.").
---Both held: the existing section 14.4 order (Events._choose_concurrent_order, the `concurrent_trigger_side` prompt at
---the initiative seat; a bot or a refused prompt keeps the initiative side first). The swing back is NOT among them:
---the card sequences it ("Then the defender performs a melee attack against that ally"), so it runs in `after`, once
---both have resolved. One or none held: the answer, then Cleave (either may be a no-op), as before.
---@param swinger_id string the unit that made the swing
---@param target_id string the unit the swing was made against
---@param res table|nil the swing's result
---@param killed_nearby boolean the swing's damage defeated a unit nearby the swinger
---@param after fun()
local function _swing_answer_and_cleave(swinger_id, target_id, res, killed_nearby, after)
    local function answer(done)
        if Templates and Templates.answer_card_attack then
            Templates.answer_card_attack(swinger_id, target_id, res, done)
        else
            done()
        end
    end
    local function cleave(done)
        _spell_swing_cleave(swinger_id, killed_nearby, done)
    end
    local swinger = State.units[swinger_id]
    local target = State.units[target_id]
    local answer_name = killed_nearby
        and swinger
        and target
        and EffectRegistry
        and EffectRegistry.has_skill
        and EffectRegistry.has_skill(swinger_id, "Cleave")
        and Templates
        and Templates.card_attack_answer
        and Templates.card_attack_answer(swinger_id, target_id, res)
    if not answer_name or not (Events and Events._choose_concurrent_order and Events.drain_continuations) then
        answer(function()
            cleave(after)
        end)
        return
    end
    -- The labels as Events.fire_ordered writes them: the skill, " — ", the bearer's card name.
    local triggers = {
        {
            key = "k1",
            owner = target.owner,
            source_id = target_id,
            label = answer_name .. " — " .. tostring(target.card_name or target_id),
            description = answer_name,
            unit_id = target_id,
            items = { answer },
        },
        {
            key = "k2",
            owner = swinger.owner,
            source_id = swinger_id,
            label = "Cleave — " .. tostring(swinger.card_name or swinger_id),
            description = "Cleave",
            unit_id = swinger_id,
            items = { cleave },
        },
    }
    Events._choose_concurrent_order("on_attack_resolved", triggers, function(items)
        Events.drain_continuations(items, after, "Trial of Stone trigger")
    end)
end

---S260: a guard for the continuations of a spell that builds its own attacks (Trial of Stone, Rebounding Throw).
---Those continuations run from a die answer (State.resolve_decision's pcall logs a throw and marks the flow given
---up) or from a swift cast's completion (SpellsSwift logs it: "failed mid-resolution -- the interrupted action
---continues"), so a throw in the damage, defeat or outcome step never reached the cast: its `resolver_done` never
---ran and the game waited. The skill attacks' `_guarded` (effects/skills.lua) only releases and re-raises; here the
---throw is reported on one chat line, `cleanup()` releases what the resolver holds, and `hand_back()` ends the cast,
---once -- the throw is NOT re-raised, because the flow does go on (re-raised, resolve_decision would mark a flow
---given up that is not). A throw after the cast has handed back (`handed_back()` true: its own tail) is not the
---resolver's and is re-raised unchanged. When nothing throws, nothing changes.
---Returns `wrap(fn)`: `fn` guarded; once a throw is caught, every guarded continuation is a no-op.
---S261 (S260 review): `cleanup(hand_back)` returning true takes the hand-back over (it calls `hand_back` itself,
---e.g. once a held HP-defeat settle has finished); otherwise, or if it throws, the guard hands back at once.
---@param label string the spell's name, for the chat line
---@param cleanup fun(hand_back: fun()): boolean|nil
---@param hand_back fun() one-shot: runs the resolver's `resolver_done`
---@param handed_back fun(): boolean
---@return fun(fn: function): function
local function _spell_attack_guard(label, cleanup, hand_back, handed_back)
    local failed = false
    return function(fn)
        return function(...)
            if failed then
                return
            end
            local ok, err = pcall(fn, ...)
            if ok then
                return
            end
            if failed or handed_back() then
                error(err, 0)
            end
            failed = true
            if printToAll then
                printToAll("[Engine] " .. label .. " failed: " .. tostring(err), { r = 1, g = 0.4, b = 0.4 })
            end
            if cleanup then
                local ok_c, took_over = pcall(cleanup, hand_back)
                -- S261 review: a cleanup that took the hand-back over may have run it synchronously (a held
                -- release with nothing to settle), and with it the cast's own tail: a throw after that is not the
                -- cleanup's -- re-raised, as TG10 re-raises a throw after the hand-back.
                if not ok_c and handed_back() then
                    error(took_over, 0)
                end
                if not ok_c and printToAll then
                    printToAll(
                        "[Engine] " .. label .. ": its cleanup failed too: " .. tostring(took_over),
                        { r = 1, g = 0.4, b = 0.4 }
                    )
                end
                if ok_c and took_over == true then
                    return
                end
            end
            hand_back()
        end
    end
end

-- Trial of Stone: ally performs melee vs defender, defender retaliates, compare damage, winner draws
_resolvers["trial_of_stone"] = function(_def, targets, player_key, resolver_done)
    local ally_id = targets[1]
    local defender_id = targets[2]
    if not ally_id or not defender_id then
        return
    end
    if not State.units[ally_id] or not State.units[defender_id] then
        return
    end

    -- 🔴 SLOT 1 IS `allies`, SLOT 2 IS `enemies` — the two sides this card's own
    -- target_slots list declares, restated for the door that walks no slot.
    -- Above the roll, because this resolver's first mutation is the attack
    -- itself: a refusal below `Combat.roll_die` would already have swung.
    --
    -- ⚠️ THE SIDE ONLY. Slot 2's `candidate_filter` is still the ONLY
    -- enforcement of the printed word "melee" — nothing here checks reach, line
    -- of effect or Ranged Only, so a scripted caller can still make this attack
    -- happen across the board. That hole is named in the slot's own comment and
    -- is not closed here.
    if not _side_ok(ally_id, player_key, "ally") then
        _refuse_side("Trial of Stone", ally_id, "is not your ally -- only a unit you own can be sent to the trial.")
        return
    end
    if not _side_ok(defender_id, player_key, "enemy") then
        _refuse_side(
            "Trial of Stone",
            defender_id,
            "is not an enemy -- Trial of Stone sets your ally against a unit you do not own."
        )
        return
    end
    -- S52 CA-27 (§5): a unit whose printed card has no melee stats cannot
    -- perform a melee attack at all. The ALLY must make one, so the cast is
    -- refused here, before any roll, with the side refusals' semantics (print,
    -- return; play_spell then finishes the cast normally -- no refund). The
    -- DEFENDER's case is handled at its swing below. Ranged Only is NOT
    -- checked here (the hole named above).
    if Combat.has_melee_stats and not Combat.has_melee_stats(ally_id) then
        _refuse_side("Trial of Stone", ally_id, "cannot perform a melee attack -- it has no melee stats")
        return
    end

    -- Ally attacks defender
    local ally = State.units[ally_id]
    local defender_start = State.units[defender_id]
    -- Captured up front: the defender may be defeated by the ally's hit, and its
    -- owner still decides who draws on a defender-wins comparison.
    local defender_owner = defender_start and defender_start.owner
    -- S96 (owner ruling): "An ally performs a melee attack. THEN the defender
    -- performs a melee attack against that ally." SEQUENTIAL: the ally's damage
    -- lands and its defeat resolves before the defender rolls; a defender that
    -- hit defeats never swings back (it deals 0 for the comparison). Before S96
    -- both dice were rolled first and a killed defender still hit back.
    -- S258 (owner, 2026-12-16: "any attack is an attack"): each swing is an
    -- attack and opens the target owner's reaction windows (_spell_attack): the
    -- declared window, then Penance (S76, PN-1 / PN-4), the die, the after-roll
    -- windows, the hit window. The swing back reverses the roles.

    -- S126: the comparison counts each side's damage AFTER reduction and
    -- prevention, an absorb included -- July 2026 FAQ p24, TRIAL OF
    -- STONE: "When determining the attack with the highest damage, do I
    -- count the damage before or after it is reduced and/or prevented?
    -- A: After the damage is reduced/prevented. Follow-up Question: If
    -- damage is absorbed, does it still count to determine the highest
    -- damage? A: Yes." Each apply carries its own tally
    -- (Combat.apply_damage `context.tally`); a side that never swings
    -- deals 0. Before S126 the RAW result.damage was compared. S258: a Rush
    -- of Salvation absorber's damage is tallied too (_spell_attack_damage).
    local ally_tally = { damage = 0 }
    local defender_tally = { damage = 0 }
    -- S198: each swing is the swinging unit's damage (`source_unit_id`), so a
    -- Relentless swinger's damage is not reduced (Combat.is_relentless).
    -- S207: `dealt_for` books each swing's damage to its attack (Stone's Dominance).
    -- S284: `attack_swing` -- each swing is an attack, so a swinger defeated
    -- before its damage is dealt deals none (Combat.attacker_fallen).
    -- S288: `spell_attack` -- an attack the spell makes a unit perform, not the spell's own damage (December 2026
    -- FAQ p36 EMPOWER SPELL / p42 WITCHCRAFT: no extra damage on it).
    local ally_ctx = {
        source = _spell_ctx.source,
        tally = ally_tally,
        source_unit_id = ally_id,
        attack_swing = true,
        spell_attack = true,
        -- S292 third fix round: a Protection absorber the swing defeated nearby the swinger (Cleave)
        swing_note = {},
    }
    local defender_ctx = {
        source = _spell_ctx.source,
        tally = defender_tally,
        source_unit_id = defender_id,
        attack_swing = true,
        spell_attack = true,
        swing_note = {},
    }
    -- The two swings' results (nil for a swing that never rolled).
    local result1 = nil
    local result2 = nil

    -- S258: the cast hands back once, whichever path ends it.
    local handed_back = false
    local function hand_back()
        if handed_back then
            return
        end
        handed_back = true
        if resolver_done then
            resolver_done()
        end
    end
    -- S260: every continuation below that runs the damage, the defeat or the outcomes is guarded -- a throw there is
    -- reported and the cast hands back once (_spell_attack_guard). Trial of Stone holds nothing to release.
    -- S261: the guarded entry points are the ones that can run on a stack of their own: each swing's `hit` (a die
    -- prompt), the damage's landed step and its defeat's completion (_spell_attack_damage's `wrap`: a damage
    -- window, an async defeat), `defender_swing` and `do_draws` (the `after` of a Counterattack / Riposte answer).
    local guard = _spell_attack_guard("Trial of Stone", nil, hand_back, function()
        return handed_back
    end)

    -- S75 F2: each swing is an attack resolution -> on_attack_outcome
    -- (Mockery). Fired once BOTH damages and defeats have resolved (the
    -- same "after the defeat" point as on_attack_resolved), ally's swing
    -- first. NOT on_attack_resolved: this path never fired it and
    -- converting an emitter is unruled new behaviour.
    local function fire_outcomes()
        Combat.fire_attack_outcome(ally_id, defender_id, "melee", result1, false)
        Combat.fire_attack_outcome(defender_id, ally_id, "melee", result2, false)
    end

    -- The comparison and the draw: the higher damage dealer's owner draws,
    -- a tie draws nothing. Every draw goes through Phases.draw_card so the
    -- REAL card leaves the deck box too (S40 / CA-46).
    local do_draws = guard(function()
        if handed_back then
            return
        end
        fire_outcomes()
        local ally_dealt = ally_tally.damage
        local defender_damage = defender_tally.damage
        -- S318 (triage7 D9): the comparison and the draw were silent; a public line (the card drawn is not named)
        local function say_draw(drawer)
            if not printToAll then
                return
            end
            local text
            if drawer then
                local p = State.players[drawer]
                text = "Trial of Stone: "
                    .. tostring((p and p.color) or drawer)
                    .. " draws a card (damage dealt "
                    .. tostring(ally_dealt)
                    .. " by the ally, "
                    .. tostring(defender_damage)
                    .. " back)."
            else
                text = "Trial of Stone: no one draws (damage dealt " .. tostring(ally_dealt) .. " each way: a tie)."
            end
            pcall(printToAll, text, { r = 0.8, g = 0.8, b = 0.9 })
        end
        if ally_dealt > defender_damage then
            if Phases and Phases.draw_card then
                say_draw(player_key)
                Phases.draw_card(player_key)
            end
        elseif defender_damage > ally_dealt then
            if defender_owner and Phases and Phases.draw_card then
                say_draw(defender_owner)
                Phases.draw_card(defender_owner)
            end
        else
            say_draw(nil)
        end
        hand_back()
    end)

    -- S146 R3 (owner ruling 2026-11-17): each of the two attacks is a
    -- card attack, not a retaliation, so the attacked unit's
    -- Counterattack / Riposte answers it after its damage and defeat
    -- (Templates.answer_card_attack). Order: the ally's attack, its
    -- answer, the defender's attack (if both still stand), its answer,
    -- then the comparison. The answers' damage is not either attack's,
    -- so it stays out of the comparison (open for the owner). The answer runs in _swing_answer_and_cleave.

    -- The defender's swing back has landed: apply it to the ally (or a Rush
    -- absorber) with its own killer credit. The on_complete lets a deferred
    -- Persist prompt resolve before the chain advances.
    local function damage_ally(amount, absorber_id)
        -- S261: not guarded itself -- it runs inside the damage's wrapped step (_spell_attack_damage's `wrap`)
        -- S292 second fix round (review D2): a swing back that defeated a nearby enemy gives the defender's Cleave.
        -- S292 third fix round: the ally's answer and that Cleave are ordered by the initiative seat (14.4).
        local function answered(killed_nearby)
            local nearby = killed_nearby or defender_ctx.swing_note.absorber_fell_nearby == true
            _swing_answer_and_cleave(defender_id, ally_id, result2, nearby, do_draws)
        end
        if State.units[ally_id] then
            _spell_attack_damage(defender_id, ally_id, absorber_id, amount, defender_ctx, answered, guard)
        else
            do_draws()
        end
    end

    -- Then the defender performs its melee attack against the ally -- only
    -- if both are still on the table after the ally's hit.
    local defender_swing = guard(function()
        local defender = State.units[defender_id]
        if not defender or not State.units[ally_id] then
            do_draws()
            return
        end
        -- S52 CA-27 (§5): a defender with no printed melee stats cannot
        -- swing back. No die is raised on its seat; it deals 0.
        if Combat.has_melee_stats and not Combat.has_melee_stats(defender_id) then
            printToAll(
                "[Trial of Stone] "
                    .. tostring(defender.card_name or defender_id)
                    .. " cannot retaliate (no melee stats)",
                _REFUSE_COLOR
            )
            do_draws()
            return
        end
        -- S76: the swing back is the DEFENDER's attack (PN-4: a retaliation
        -- counts) -- its own Penance, immediately before its d20. S258: its own
        -- windows, the caster's seat answering them.
        local ally_now = State.units[ally_id]
        _spell_attack(defender_id, ally_id, "melee", "Trial of Stone attack", {
            reason = "trial_of_stone",
            attack_type = "melee",
            attacker_card = defender.card_name or defender_id,
            target_card = ally_now and ally_now.card_name or ally_id,
        }, {
            hit = guard(function(res, _tid, absorber_id)
                result2 = res
                defender_ctx.dealt_for = res
                damage_ally(res.damage, absorber_id)
            end),
            -- a unit left in a window: the swing back deals 0
            gone = do_draws,
            -- S76 FM-3: the DEFENDER's own Penance defeated it before its
            -- swing back -- it never swings and deals 0.
            self_defeated = do_draws,
        })
    end)

    -- The ally's hit lands first, with the ally's killer credit.
    -- S146 R3: then the defender's answer, then its swing back.
    -- S261: not guarded itself -- it runs inside the damage's wrapped step (_spell_attack_damage's `wrap`)
    -- S292 second fix round (review D2): an ally's swing that defeated a nearby enemy gives its Cleave, before the
    -- swing back (which a defeated defender never makes).
    -- S292 third fix round (owner ruling 2026-12-24): the defender's answer and the ally's Cleave are triggered by the
    -- same swing; the initiative seat orders them (14.4). The swing back is the card's next step, after both.
    -- S292 third fix round (FAQ p35 CLEAVE + PROTECTION): a Protection absorber the swing defeated nearby the swinger
    -- counts too (`swing_note`, written by the absorb through Templates.absorber_fell_nearby, the attack path's rule).
    local function answered_then_swing(killed_nearby)
        local nearby = killed_nearby or ally_ctx.swing_note.absorber_fell_nearby == true
        _swing_answer_and_cleave(ally_id, defender_id, result1, nearby, defender_swing)
    end
    _spell_attack(ally_id, defender_id, "melee", "Trial of Stone attack", {
        reason = "trial_of_stone",
        attack_type = "melee",
        attacker_card = ally and ally.card_name or ally_id,
        target_card = defender_start and defender_start.card_name or defender_id,
    }, {
        hit = guard(function(res, tid, absorber_id)
            -- the defender is the unit attacked (a redirect cannot reach a
            -- melee attack today; kept for the rule's sake)
            if tid ~= defender_id then
                defender_id = tid
                defender_ctx.source_unit_id = tid
                defender_owner = State.units[tid] and State.units[tid].owner or defender_owner
            end
            result1 = res
            ally_ctx.dealt_for = res
            if State.units[defender_id] then
                _spell_attack_damage(
                    ally_id,
                    defender_id,
                    absorber_id,
                    res.damage,
                    ally_ctx,
                    answered_then_swing,
                    guard
                )
            else
                defender_swing()
            end
        end),
        -- a unit left in a window: no swing, no swing back; 0 against 0, nobody
        -- draws (the cast happened, nothing is refunded)
        gone = do_draws,
        -- S76 FM-3: the ally's own Penance defeated it before its swing -- no
        -- swing, so no swing back and no comparison: nobody draws, nothing is
        -- refunded (the cast happened).
        self_defeated = hand_back,
    })
    return true
end

-- Rebounding Throw: ally with attachment performs ranged +2 POW vs enemy within 6", return item
_resolvers["rebounding_throw"] = function(_def, targets, player_key, resolver_done)
    local ally_id = targets[1]
    local target_id = targets[2]
    local attachment_name = targets[3]
    if not ally_id or not target_id then
        return
    end
    if not State.units[ally_id] or not State.units[target_id] then
        return
    end

    -- 🔴 SLOT 1 IS `allies`, SLOT 2 IS `enemies`. Slot 1's side is load-bearing
    -- a second time, and the def already says why: the tail does
    -- `table.insert(State.players[player_key].hand, attachment_name)` with the
    -- CASTER's key, so the card only goes to "its owner's hand" while the
    -- thrower is a unit the caster owns. A scripted array naming an enemy
    -- thrower would unequip THEIR item and deal it into YOUR hand.
    --
    -- 🔴 ABOVE THE `Events.on` REGISTRATION, which is this resolver's first
    -- mutation: below it, a refusal would leave a live +2 POW handler bound to
    -- `pow_source` with nothing left to run `Events.off`, and it would then
    -- boost every subsequent attack that unit made for the rest of the game.
    --
    -- ⚠️ THE SIDE ONLY. Neither the printed 6 inches, nor the attack's
    -- legality, nor whether the ally actually carries `attachment_name` is
    -- checked here or anywhere below; slot 2's `candidate_filter` and slot 3
    -- remain the only enforcement of those, exactly as their comments say.
    if not _side_ok(ally_id, player_key, "ally") then
        _refuse_side("Rebounding Throw", ally_id, "is not your ally -- only a unit you own can throw its item.")
        return
    end
    if not _side_ok(target_id, player_key, "enemy") then
        _refuse_side("Rebounding Throw", target_id, "is not an enemy -- the throw only targets a unit you do not own.")
        return
    end

    -- +2 POW, registered once the target is final (below), dropped on every path.
    local pow_source = "rebounding_pow:" .. ally_id
    local pow_on = false
    local function drop_pow()
        if pow_on then
            pow_on = false
            Events.off(pow_source)
        end
    end

    local ally = State.units[ally_id]
    local target_unit = State.units[target_id]

    -- S260: the cast hands back once, whichever path ends it (a throw included).
    local handed_back = false
    local function hand_back()
        if handed_back then
            return
        end
        handed_back = true
        if resolver_done then
            resolver_done()
        end
    end
    -- S260: true while _return_item holds the HP defeats (released by the guard if a throw cuts it short).
    local holding = false
    -- S260: the damage, the defeat, the outcome and the item's return are guarded: a throw there is reported, the
    -- +2 POW handler and the HP-defeat hold are released, and the cast hands back once (_spell_attack_guard).
    -- S261 (S260 review): the cleanup releases the hold and hands back from the release's completion (an async
    -- settle -- a Persist prompt -- finishes before the cast ends). No drop_pow() here: `hit`, the only guarded step
    -- the +2 POW is live in, drops it before anything else runs.
    local guard = _spell_attack_guard(
        "Rebounding Throw",
        function(done)
            if holding then
                holding = false
                EffectRegistry.release_hp_defeats(done)
                return true
            end
            return false
        end,
        hand_back,
        function()
            return handed_back
        end
    )

    local _return_item = guard(function()
        -- S131 (item 1): an Amulet of Vigor thrown and returned takes its
        -- +HP with it (RB p27 "Health: A unit's health is their [HP]
        -- minus the damage they have suffered"), which can defeat the
        -- thrower. The defeat is judged after the return and the spell's
        -- tail runs from ITS completion, never beside an unfinished one.
        EffectRegistry.hold_hp_defeats()
        holding = true
        if attachment_name and State.units[ally_id] then
            -- S43 / CA-50: the item goes back to its owner's HAND, so this
            -- is a `returned`, never a destroy -- a Hammerhaft seat must not
            -- be paid echo for a throw it gets the item back from.
            -- S126: only an item STILL equipped comes back. FAQ p34, WILL
            -- OF THE FORGE + REBOUNDING THROW: "If I do destroy the item,
            -- does it return to my hand? A: No."
            local back = EffectRegistry.unequip_attachment(ally_id, attachment_name, nil, { reason = "returned" })
            if back then
                table.insert(State.players[player_key].hand, attachment_name)
            end
        end
        holding = false
        EffectRegistry.release_hp_defeats(hand_back)
    end)

    -- S258 (owner, 2026-12-16: "any attack is an attack"): the throw opens the
    -- target owner's reaction windows (_spell_attack): the declared window
    -- (Rush of Salvation absorbs; Shifting Winds redirects it -- a ranged
    -- attack -- and the throw goes on against the new target, the 6 inches not
    -- re-checked, FAQ p23), then (S259) an engaged thrower's free hits, then
    -- Penance (S76, PN-1 / PN-4), the die, the
    -- after-roll windows, the hit window. The card returns the item "After
    -- resolving the attack", whoever it hit, so a redirect changes only the
    -- target.
    _spell_attack(ally_id, target_id, "ranged", "Rebounding Throw attack", {
        reason = "rebounding_throw",
        attack_type = "ranged",
        attacker_card = ally and ally.card_name or ally_id,
        target_card = target_unit and target_unit.card_name or target_id,
    }, {
        before_roll = function()
            -- pow_mod, never both pows: a crit is pow_hit + pow_graze + pow_mod,
            -- so +2 on each pow gave a crit +4 (R-S52-5, S53). (S178 round 3: a named
            -- handler the agent bridge's mirror registers again.)
            Events.on_recipe(
                "on_compute_stat",
                "stat_add",
                { ally_id, "pow_mod", 2 },
                { source_id = pow_source, priority = 3 }
            )
            pow_on = true
        end,
        hit = guard(function(result, tid, absorber_id)
            -- The POW boost is only needed for the attack roll and the hit
            -- window's graze (Disembody); drop it before damage so it can't
            -- leak across the deferred Persist window.
            drop_pow()

            -- Damage, then return the attachment (post-damage side effect) in the
            -- on_complete so a deferred Persist prompt resolves first.
            -- S126: the throw's damage names its thrower and the attack, so
            -- Caldera's Fist can answer it (FAQ p34 WILL OF THE FORGE +
            -- REBOUNDING THROW: "can I destroy the item with the Caldera's Fist
            -- ability? A: Yes."). Still `source = "spell"`: no other reader of
            -- attack damage changes.
            -- S288: `spell_attack` (December 2026 FAQ p36 EMPOWER SPELL / p42 WITCHCRAFT), as Trial of Stone's swings.
            local throw_ctx = {
                source = _spell_ctx.source,
                source_unit_id = ally_id,
                source_context = { rebounding_throw = true, attack = result, attack_type = "ranged" },
                spell_attack = true,
            }
            _spell_attack_damage(
                ally_id,
                tid,
                absorber_id,
                result.damage,
                throw_ctx,
                -- S261: not guarded itself -- it runs inside the damage's wrapped step (`wrap` below)
                function()
                    -- S75 F2: the throw is a ranged attack the ally resolves ->
                    -- on_attack_outcome (Repelled pushes, Mockery reads a graze),
                    -- after the damage and any defeat. NOT on_attack_resolved (an
                    -- unruled emitter conversion).
                    Combat.fire_attack_outcome(ally_id, tid, "ranged", result, false)
                    -- S146 R3 (owner ruling 2026-11-17): the target's Counterattack /
                    -- Riposte answers the throw (within its melee reach), before the
                    -- item comes back.
                    if Templates and Templates.answer_card_attack then
                        Templates.answer_card_attack(ally_id, tid, result, _return_item)
                    else
                        _return_item()
                    end
                end,
                guard
            )
        end),
        -- S258: a unit left in a window -- no throw lands; the spell's last step
        -- still runs (the item comes back to a thrower still standing).
        gone = function()
            drop_pow()
            _return_item()
        end,
        -- S76 FM-4: the thrower's own Penance defeated it -- no throw. The +2 POW
        -- handler must not leak; the item is not returned (the defeat already
        -- discarded it); the cast happened, so nothing is refunded.
        -- S259 (owner, 2026-12-17): the same for an engaged thrower a free hit
        -- defeats before the throw (FAQ REBOUNDING THROW: "If a unit performing
        -- an attack as the result of this spell is defeated before resolving
        -- that attack (such as by suffering retaliation), can I still return the
        -- item to my hand? A: No.").
        self_defeated = function()
            drop_pow()
            hand_back()
        end,
    })
    return true
end

-- Telekinesis: place any unit within 5" of current position to new position
_resolvers["telekinesis"] = function(_def, targets, player_key, resolver_done)
    local target_id = targets[1]
    local dest = targets[2]
    if not target_id or not dest or not State.units[target_id] then
        return
    end

    -- Validate: destination within 5" of current position
    local dist_inches = Movement.to_inches(Movement.distance_to_position(target_id, dest))
    if dist_inches > 5 + 0.001 then
        return -- out of range, silently fail
    end

    -- S62 (CA-17): a Place needs room -- teleport_unit refuses a point off the
    -- battlefield, on a model / husk or inside a tall / short region (the
    -- slot's position_filter refused the seat before the echo; a scripted
    -- answer lands here and is told why).
    -- S205: the caster's place (Heavy ignores it on an enemy; the echo stays spent)
    -- S268: the place's queue, drained before the spell's tail -- a unit placed
    -- onto a Hazardous piece and killed there is defeated (Last Wail's offer
    -- included) before the cast completes. Async (true) only when something
    -- was queued; otherwise the synchronous shape, as before.
    local conts = {}
    local res = Movement.teleport_unit(target_id, dest, { by = player_key, continuations = conts })
    if res and res.moved == false and res.reason and printToAll then
        printToAll("Telekinesis: " .. tostring(res.reason), _REFUSE_COLOR)
    end
    if #conts == 0 or not resolver_done then
        Events.drain_continuations(conts, nil, "on_move_resolved")
        return
    end
    Events.drain_continuations(conts, resolver_done, "on_move_resolved")
    return true
end

---S62 (CA-17) -- §14.5 Swap: "use the model's centremost point; if no room for
---the base, the owner places it at the nearest valid point". S289 (December
---2026 FAQ p18, owner: the engine computes that point): true when both swappers
---have a landing point (Movement.swap_points). The read of slot 2's
---candidate_filter; the resolver reads Movement.swap_points itself.
---@param unit_a string
---@param unit_b string
---@return boolean ok
---@return string|nil why
function Spells._amblis_fit_ok(unit_a, unit_b)
    -- Movement.swap_fit_ok is the one Swap read (S62 review, lens B: Swap
    -- Spellbound is the same §14.5 Swap and reads it too).
    return Movement.swap_fit_ok(unit_a, unit_b)
end

---S289 (December 2026 FAQ p18): the chat line for a swapper that did not fit at the other's point and landed at the
---nearest point its base fits; nothing when it landed on the point.
---@param source string the card or skill
---@param uid string
---@param wanted table the other swapper's position
---@param dest table where it lands
function Spells._note_swap_shift(source, uid, wanted, dest)
    local wx, _, wz = Movement.xyz(wanted)
    local dx, _, dz = Movement.xyz(dest)
    if not (wx and dx) then
        return
    end
    local off = Movement.from_tts(math.sqrt((wx - dx) ^ 2 + (wz - dz) ^ 2))
    if off < 0.001 or not printToAll then
        return
    end
    local u = State.units[uid]
    printToAll(
        string.format(
            "%s: %s does not fit at the other unit's position -- placed at the nearest point its base fits "
                .. '(%.1f" away).',
            source,
            tostring(u and u.card_name or uid),
            off
        ),
        { r = 0.85, g = 0.85, b = 0.85 }
    )
end

---S205 fix round (review F2): the reason a seat hears for an enemy Heavy unit
---that an effect whose ONLY result is moving it cannot target.
Spells.HEAVY_REFUSAL = "Heavy: ignores forced movement"

---S205 fix round (review F2): why `unit_id` is no target for seat `pk`'s
---effect whose only result is moving it (Telekinesis, both Amblis
---Transposition slots): it is Heavy and on the other side, so it would ignore
---the move and the cast would buy nothing. nil when it is a target. `pk` nil
---(a caller that names no seat) refuses nothing: the resolver's gate decides.
---PURE (a candidate filter: called more than once per candidate).
---@param unit_id string
---@param pk string|nil the casting seat
---@return string|nil
function Spells.heavy_move_refusal(unit_id, pk)
    if pk ~= nil and Movement.heavy_ignores and Movement.heavy_ignores(unit_id, pk) then
        return Spells.HEAVY_REFUSAL
    end
    return nil
end

---S205 fix round (review F2): the line the caster's seat is told at such a
---slot (the walk's `refused_note`): the enemy Heavy units it does not offer,
---"<card>, <card> -- Heavy: ignores forced movement (not a target)"; nil when
---there are none.
---@param pk string|nil
---@return string|nil
function Spells.heavy_move_note(pk)
    local names = {}
    for uid, u in pairs(State.units or {}) do
        if Spells.heavy_move_refusal(uid, pk) then
            names[#names + 1] = tostring(u.card_name or uid)
        end
    end
    if #names == 0 then
        return nil
    end
    table.sort(names)
    return table.concat(names, ", ") .. " -- " .. Spells.HEAVY_REFUSAL .. " (not a target)"
end

-- Amblis Transposition: swap two units within 10" of each other
_resolvers["amblis_transposition"] = function(_def, targets, player_key, resolver_done)
    local unit_a = targets[1]
    local unit_b = targets[2]
    if not unit_a or not unit_b then
        return
    end
    if not State.units[unit_a] or not State.units[unit_b] then
        return
    end

    -- Validate the two units are within 10" of each other.
    -- Rim-to-rim (G6) -- both operands are real units, and the old
    -- centre-to-centre form under-reached by the two base radii (~1.5"),
    -- rejecting pairs the card allows.
    -- S235 (owner ruling 2026-12-10): "within 10 inches from each other ignoring obstacles" -- the distance only,
    -- no line of effect (Movement.is_within_distance), against RB p11's default.
    if not Movement.is_within_distance(unit_a, unit_b, 10) then
        return
    end

    -- S62 (CA-17), §14.5 Swap; S289 (December 2026 FAQ p18): each unit lands at
    -- the other's point, or at the nearest point its base fits
    -- (Movement.swap_points). Refused only when no such point exists.
    local dest_a, dest_b, why = Movement.swap_points(unit_a, unit_b)
    if not dest_a then
        if printToAll then
            printToAll("Amblis Transposition: " .. tostring(why), _REFUSE_COLOR)
        end
        return
    end

    -- S205: Heavy -- an enemy Heavy unit in the caster's swap blocks the whole
    -- swap (both stay; the echo stays spent).
    if Movement.heavy_blocks_swap(unit_a, unit_b, player_key) then
        return
    end

    local pos_a = State.units[unit_a].position
    local pos_b = State.units[unit_b].position
    Spells._note_swap_shift("Amblis Transposition", unit_a, pos_b, dest_a)
    Spells._note_swap_shift("Amblis Transposition", unit_b, pos_a, dest_b)

    State.units[unit_a].position = dest_a
    State.units[unit_b].position = dest_b

    local obj_a = getObjectFromGUID(State.units[unit_a].guid)
    if obj_a then
        obj_a.setPositionSmooth(dest_a)
    end
    local obj_b = getObjectFromGUID(State.units[unit_b].guid)
    if obj_b then
        obj_b.setPositionSmooth(dest_b)
    end

    if Engagement and Engagement.update then
        Engagement.update()
    end

    -- S63 (CA-22): a Swap is a §14.5 forced move and until S63 fired nothing,
    -- so a unit swapped ONTO a Hazardous piece never ticked. One event per
    -- unit through Movement.fire_swap_moves (a hop). A lethal landing tick
    -- defeats the arriving unit INSIDE this resolver; the spell tail's handoff
    -- covers the active unit (S63 review, lens B). S268: the ticks queue on
    -- `conts`, drained before the spell's tail, so that defeat (Last Wail's
    -- offer included) completes first; async (true) only when queued.
    local conts = {}
    Movement.fire_swap_moves(unit_a, pos_a, dest_a, unit_b, pos_b, dest_b, conts)
    if #conts == 0 or not resolver_done then
        Events.drain_continuations(conts, nil, "on_move_resolved")
        return
    end
    Events.drain_continuations(conts, resolver_done, "on_move_resolved")
    return true
end

---S166 G2 (review13c): the units Trample Through's shift from `origin` to `dest` passes over (the resolver's own
---enumeration). S288 (December 2026 FAQ p32, TRAMPLE THROUGH: "When determining which units are passed over during
---the shift granted by Trample Through, do I consider the entire base of the shifting unit rather than only the
---traced LoS? A: Yes."): every unit but the ally whose base the shifting ally's base crosses on the way -- its centre
---closer to the origin-destination segment than the two radii added (Overrun's swept-base test, skills.lua
---_overrun_passed) -- nearest along the path first. Before S288 only a centre within half an inch of the line
---counted. Pure: no state is read but positions and base radii.
---@param ally_id string
---@param origin table position
---@param dest table position
---@return string[]
function Spells.trample_victims(ally_id, origin, dest)
    local ox, oz = origin[1] or origin.x, origin[3] or origin.z
    local dx_val, dz_val = (dest[1] or dest.x) - ox, (dest[3] or dest.z) - oz
    local line_len = math.sqrt(dx_val * dx_val + dz_val * dz_val)

    local found = {}
    if line_len > 0.001 then
        local a = { ox, 0, oz }
        local b = { ox + dx_val, 0, oz + dz_val }
        local radius = Movement.base_radius_of(ally_id)
        for uid, u in pairs(State.units) do
            if uid ~= ally_id and u.position then
                local reach = radius + Movement.base_radius_of(u) - 0.001
                if Movement.segment_point_distance_inches(a, b, u.position) < reach then
                    local ux, uz = u.position[1] or u.position.x, u.position[3] or u.position.z
                    local t = ((ux - ox) * dx_val + (uz - oz) * dz_val) / (line_len * line_len)
                    table.insert(found, { id = uid, along = t })
                end
            end
        end
    end
    table.sort(found, function(p, q)
        if p.along ~= q.along then
            return p.along < q.along
        end
        return p.id < q.id
    end)
    local trampled = {}
    for i, p in ipairs(found) do
        trampled[i] = p.id
    end
    return trampled
end

-- Trample Through: ally shifts through units dealing 3 damage to each on path
_resolvers["trample_through"] = function(def, targets, _player_key, resolver_done)
    local ally_id = targets[1]
    local dest = targets[2]
    if not ally_id or not dest or not State.units[ally_id] then
        return
    end

    local ally = State.units[ally_id]
    -- Raw nil/"-" sentinel FIRST (effective_stat returns 0 for "-", which
    -- would conflate "stationary" with "debuffed to 0"), then the bound is
    -- EFFECTIVE SPD (S35 4a) -- the shape Movement.validate_shift uses.
    -- Every clause here mirrors the slot-2 position_filter, which refuses
    -- the same drop with a reason string instead of these silent
    -- pre-mutation returns (the agreement doctrine).
    local raw_spd = ally.stats and ally.stats.spd
    if not raw_spd or raw_spd == "-" then
        return
    end

    -- Validate shift distance <= effective SPD
    local spd = Combat.effective_stat(ally_id, "spd")
    local dist = Movement.to_inches(Movement.distance(ally.position, dest))
    if dist > spd + 0.001 then
        return
    end

    -- S35 4b: shift legality for the line itself -- TERRAIN blocks (tall or
    -- short), units are waived by the card's own words ("a shift that can
    -- pass over and trace LoS through any unit"). Movement.has_shift_los is
    -- exactly that terrain-only line: tall and short regions, no model layer
    -- (S65, G33: units and husks screen has_los, never this). Both gates sit BEFORE the
    -- trample enumeration, so a refusal touches nothing.
    -- S142: the ally's ID (the Obscuring waiver for a base on the mire), and
    -- the refusal is said aloud in the filter's own words, not swallowed.
    local line = Movement.has_shift_los(ally.position, dest, ally_id)
    if not line.clear then
        local first = line.blockers and line.blockers[1]
        local why = (first and first.kind == "obscuring") and "Trample Through: that point is obscured by terrain"
            or "Trample Through: an obstacle blocks the trample line"
        if printToAll then
            printToAll(why, { r = 1, g = 0.4, b = 0.4 })
        end
        return
    end

    -- S61 (CA-1): ... nor off the battlefield (validate_shift's bounds
    -- clause -- the edge is a tall obstacle, §9.1). Mirrors slot 2's filter.
    if Movement.base_in_bounds and not Movement.base_in_bounds(dest, Movement.base_radius_of(ally)) then
        return
    end

    -- ... and the ally cannot finish with its base inside an obstacle
    -- (validate_shift's own destination-overlap clause).
    if Terrain and Terrain.circle_overlaps_region then
        local radius = Movement.base_radius_of(ally)
        if Terrain.circle_overlaps_region(dest, radius, { tall = true, short = true }) then
            return
        end
    end

    -- S61 (CA-2): ... nor ON another model or a husk (validate_shift's
    -- endpoint clause). Mirrors slot 2's filter.
    if Movement.position_blocked_by_model then
        local blocked = Movement.position_blocked_by_model(dest, Movement.base_radius_of(ally), { [ally_id] = true })
        if blocked then
            return
        end
    end

    local origin = ally.position

    -- S166 G2: the units on the line, by Spells.trample_victims (the same enumeration, moved out so the agent
    -- view names them on the position rows before the answer)
    local trampled = Spells.trample_victims(ally_id, origin, dest)

    -- E-2: play_spell gated the ANCHOR pair ([1] mover, [2] destination); the
    -- units standing in the path are enumerated here. A trampled unit that
    -- ignores the spell takes no damage, and the ally still completes its shift.
    --
    -- Deal 3 damage to each trampled unit, then move the ally — the move and its
    -- on_move_resolved are post-damage side effects, so they run in the final
    -- on_complete, after every trampled unit's deferred Persist prompt resolves.
    _gate_aoe_victims(trampled, def, "Trample Through", function(kept)
        Combat.apply_damage_seq(kept, 3, _spell_ctx, ally_id, function()
            -- Move ally to destination. S63 (CA-22): the point BEFORE the
            -- write, copied, for the payload's `origin`.
            local run_origin = Movement.copy_xyz(ally.position)
            ally.position = dest
            local obj = getObjectFromGUID(ally.guid)
            if obj then
                obj.setPositionSmooth(dest)
            end

            if Engagement and Engagement.update then
                Engagement.update()
            end

            -- S24 Stage 5: on_move_resolved carries an opt-in `continuations` queue.
            -- A handler that needs to raise a player prompt — a lethal Hazardous
            -- tick on the landing spot reaching Persist / Protection — defers onto
            -- it instead of resolving inline, and this emitter waits for the drain
            -- before running its tail. Without the wait, resolver_done fires the
            -- whole post-resolve spell tail (which ends in a re-prompt) and steals
            -- the single State.pending_decision slot back from the reaction, which
            -- strands the drain and drops the damage entirely (terrain.lua,
            -- apply_hazardous_damage's doc block).
            -- S128 (owner call 2026-11-15, overriding R-S63-1 for shifts): the
            -- card reads "an ally performs a SHIFT", and RB p13 judges a shift's
            -- terrain effects along "the line traced for the shift" --
            -- `traversal = "line"` like _action_shift.
            local payload = {
                unit_id = ally_id,
                origin = run_origin,
                destination = dest,
                forced = false,
                traversal = "line",
                continuations = {},
            }

            -- resolver_done is the spell dispatcher's sentinel: the ENTIRE
            -- post-resolve tail (ResolutionStack.pop → on_spell_resolved →
            -- hand-to-discard → on_card_discarded → the caller's callback) hangs off
            -- it. The drain is advance-on-failure, so `tail` is reachable from
            -- INSIDE its pcall whenever a continuation resolves inline; a throw
            -- there is swallowed and re-advances the drain, so the tail body must be
            -- one-shot or it re-enters _yield_after_move and can re-stash
            -- resolver_done into the single Phases._move_continuation slot, replaying
            -- the spell tail after the next reaction chain. Mirrors combat.lua's
            -- `applied` / `tail_ran` / `finalized`. (resolver_done carries its own
            -- `tail_fired` latch, so a doubled resolve is absorbed one layer down —
            -- this guard stops the tail body itself from running twice.)
            local tail_ran = false
            local function tail()
                if tail_ran then
                    return
                end
                tail_ran = true
                -- This is a non-forced move, so an Overwatch holder near the landing
                -- spot can react, raising a `resumes_flow` decision on THEIR seat.
                -- Calling resolver_done() straight away runs the spell tail, whose
                -- _prompt_action overwrites that single decision slot before the
                -- holder can click it (and, since the decision carries player_key,
                -- hot-seats them in and back out first). Yield like the three Phases
                -- move tails; Phases._resume_after_move pops this continuation when
                -- the reaction chain ends.
                if Phases and Phases._yield_keep_outer and Phases._yield_keep_outer(resolver_done) then
                    return
                end
                resolver_done()
            end
            -- Also one-shot: this closure is handed to Phases._move_continuation,
            -- and re-running it would re-run every queued continuation (DOUBLE
            -- DAMAGE), which the terminal guard inside drain_continuations cannot
            -- catch -- that one protects `on_done` only, not the list. Measured by
            -- the S24 Stage 5 adversarial pass: a mover on a Hazardous 3 piece goes
            -- 10 -> 7 -> 4 when the stash is invoked twice. `tail_ran` does NOT
            -- cover this: it dedupes the terminal, not the queued continuations.
            local drained = false
            local function drain_then_tail()
                if drained then
                    return
                end
                drained = true
                Events.drain_continuations(payload.continuations, tail, "on_move_resolved")
            end

            Events.fire("on_move_resolved", payload)
            -- Overwatch raises INLINE during the fire above while the hazard tick
            -- DEFERS. Draining right here would raise a Persist prompt over the live
            -- Overwatch prompt — the same clobber one layer up — so the yield
            -- stashes `drain_then_tail`, not the bare tail, and
            -- Phases._resume_after_move pops it once the reaction chain ends.
            if Phases and Phases._yield_keep_outer and Phases._yield_keep_outer(drain_then_tail) then
                return
            end
            drain_then_tail()
        end)
    end)
    return true
end

-- Phase 2E-3: Convoke — basic unit from deck to hand + shuffle
_resolvers["convoke"] = function(_def, targets, player_key)
    local card_name = targets[1]
    if not card_name then
        return
    end

    -- Validate basic unit in deck
    local card = CARD_DB and CARD_DB[card_name]
    if not card or (card.card_type ~= "unit" and card.card_type ~= "seeker") then
        return
    end
    if card.rank ~= "basic" then
        return
    end

    local removed = Phases._remove_from_deck(player_key, card_name)
    if removed then
        table.insert(State.players[player_key].hand, removed)
        -- CA-44: the physical card has to leave the deck box too. A bare
        -- Phases._shuffle_deck here desyncs the decks permanently and lets the
        -- next Bridge.shuffle_deck re-mint this card into the deck while it is
        -- still in hand.
        Phases.mirror_deck_take_to_hand(player_key, removed)
    end
end

-- Phase 2E-3: Hunter's Sense — peek top 3, keep 1, shuffle rest back
--
-- S140 (owner ruling 2026-11-16): "Look at the top three cards" TRIGGERS ARK'S
-- VISION, and "the reveal is offered first, the card's own choice is made from
-- what remains". The look fires HERE, at resolution (a countered cast never
-- looks; the walk is free of engine work -- Rewrite Destiny's S135 note), and
-- the keep named at cast time is applied to what Ark's Vision left
-- (Spells._hunters_sense_after_look). A keep Ark's Vision drew is chosen again
-- from the cards left (Spells._hunters_sense_rechoose). A non-spell reveal
-- moves nothing (`replaces_window`: this effect re-places every card anyway).
_resolvers["hunters_sense"] = function(_def, targets, player_key, resolver_done)
    local keep_name = targets[1]
    if not keep_name then
        return
    end

    local top3 = Phases._peek_top(player_key, 3)
    if #top3 == 0 then
        return
    end

    -- S35 Stage C: validate the keep against the re-peek BEFORE any removal.
    -- A scripted bogus name used to fall through the keep loop and bottom-
    -- and-shuffle ALL THREE peeked cards -- a silent mis-file at full echo.
    -- The walk's peek picker can only answer from the window, so this is the
    -- scripted-array mirror of that guarantee.
    local keep_in_window = false
    for _, c in ipairs(top3) do
        if c == keep_name then
            keep_in_window = true
            break
        end
    end
    if not keep_in_window then
        -- S193 (R-H2): names a looked-at card; the caster's line only.
        Spells.tell_seat(
            player_key,
            "[Hunter's Sense] "
                .. tostring(keep_name)
                .. " is not among the top "
                .. #top3
                .. " -- the deck is untouched.",
            _REFUSE_COLOR
        )
        return
    end

    if not (Legacies and Legacies.fire_cards_peeked) then
        Spells._hunters_sense_apply(player_key, top3, keep_name)
        return
    end
    -- One-shot: every path below (decline, reveal, re-choice, refusal, stale)
    -- ends here exactly once.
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
    Legacies.fire_cards_peeked(player_key, top3, "hunters_sense", function(payload)
        local ok = pcall(Spells._hunters_sense_after_look, player_key, top3, keep_name, payload.arks_vision, finish)
        if not ok then
            finish()
        end
    end, { replaces_window = true })
    return true
end

---S140: Hunter's Sense once Ark's Vision has been answered. `rec` is the
---reveal it wrote on the payload (nil when nothing was revealed). A drawn card
---leaves the window; the keep applies to what is left when it is still there,
---else the seat chooses again. A top that is no longer the looked-at cards is
---left as it is (the Finding-6 direction, Rewrite Destiny's stale arm).
---Calls `finish` exactly once.
---@param player_key string
---@param top string[] the looked-at cards, top first
---@param keep_name string the cast-time keep
---@param rec table|nil { index, name, drawn }
---@param finish fun()
function Spells._hunters_sense_after_look(player_key, top, keep_name, rec, finish)
    local window = {}
    for i, c in ipairs(top) do
        if not (rec and rec.drawn and rec.index == i) then
            table.insert(window, c)
        end
    end
    local deck = State.players[player_key].deck
    for i, c in ipairs(window) do
        if deck[i] ~= c then
            printToAll(
                "[Hunter's Sense] the top of the deck is no longer the cards looked at -- the deck is untouched.",
                _REFUSE_COLOR
            )
            finish()
            return
        end
    end
    if #window == 0 then
        finish() -- the one card looked at is in hand: nothing is left to add
        return
    end
    for _, c in ipairs(window) do
        if c == keep_name then
            Spells._hunters_sense_apply(player_key, window, keep_name)
            finish()
            return
        end
    end
    Spells._hunters_sense_rechoose(player_key, window, rec and rec.name, finish)
end

---S140: "the card's own choice is made from what remains" -- the keep was the
---card Ark's Vision drew, so the seat adds one of the cards left. One distinct
---name (or an undriven bot seat) needs no question; otherwise a compelled
---card-name pick at the seat (the walk's own picker type and panel). Any
---unusable answer, and a refused render, add the first card left: "Add one to
---your hand" is not optional, and the cast must not freeze.
---@param player_key string
---@param window string[] the cards left, top first
---@param drawn string|nil the card Ark's Vision drew
---@param finish fun()
function Spells._hunters_sense_rechoose(player_key, window, drawn, finish)
    local options, valid = {}, {}
    for _, c in ipairs(window) do
        if not valid[c] then
            valid[c] = true
            table.insert(options, { value = c, label = c })
        end
    end
    local function take(name)
        if not valid[name] then
            name = options[1].value
            -- S193 (R-H2): the kept card is hidden in the hand; the caster's line only.
            Spells.tell_seat(
                player_key,
                "[Hunter's Sense] no card was chosen -- "
                    .. tostring(name)
                    .. ", the first card left, is added to your hand.",
                _REFUSE_COLOR
            )
        end
        Spells._hunters_sense_apply(player_key, window, name)
        finish()
    end
    if #options == 1 or (State.bot_undriven and State.bot_undriven(player_key)) then
        take(options[1].value)
        return
    end
    State.set_pending_decision({
        type = "action_select_spell_slot_card_name",
        player_key = player_key,
        refuse_on_clobber = true,
        context = {
            card_name = "Hunter's Sense",
            prompt = "Hunter's Sense -- Ark's Vision drew "
                .. tostring(drawn)
                .. "; add which of the cards left to your hand?",
            options = options,
            mandatory = true,
        },
        on_refused = function()
            take(nil)
        end,
        callback = function(choice)
            take(type(choice) == "table" and choice.card_name or nil)
        end,
    })
end

---S140: the S35/S37 body of the resolver, over a window of the top cards of
---the deck (the looked-at cards Ark's Vision left) and a keep in it.
---@param player_key string
---@param top3 string[]
---@param keep_name string
function Spells._hunters_sense_apply(player_key, top3, keep_name)
    -- Remove the window from the deck
    for _ = 1, math.min(#top3, #State.players[player_key].deck) do
        table.remove(State.players[player_key].deck, 1)
    end

    -- Find and keep the chosen card, put rest back
    local kept = false
    local rest = {}
    for _, c in ipairs(top3) do
        if c == keep_name and not kept then
            table.insert(State.players[player_key].hand, c)
            kept = true
        else
            table.insert(rest, c)
        end
    end

    -- Shuffle rest back into deck. The returned cards were only REORDERED —
    -- they are still physically in the deck box, so they need no mirror. The
    -- KEPT card does: without the take it stays in the deck box while sitting
    -- in the hand, and the next shuffle resyncs it back into the deck (CA-44).
    -- The mirror shuffles for us, so the logical shuffle here would be
    -- redundant work whose result the resync discards.
    if #rest > 0 then
        Phases._put_on_bottom(player_key, rest)
    end
    if kept then
        Phases.mirror_deck_take_to_hand(player_key, keep_name)
    elseif #rest > 0 then
        -- ⚠️ UNREACHABLE TODAY, AND SAID SO HERE SO NOBODY RE-FILES IT. S37
        -- opened with this arm booked as a surviving CA-44 residual -- a
        -- logical-only shuffle with the physical deck untouched. It is not one:
        -- the S35 `keep_in_window` gate above returns BEFORE the removal loop
        -- whenever the named keep is not in the peeked window, so by the time
        -- this branch is evaluated `keep_name` is guaranteed to be in `top3`
        -- and `kept` is guaranteed true. Measured, not reasoned: replacing this
        -- line with a raised error in a full copy of the tree left the whole
        -- suite green, and an independent reviewer reproduced that separately.
        --
        -- Kept correct rather than kept as it was, because if that gate is ever
        -- relaxed this becomes live, and a logical-only Fisher-Yates here would
        -- reintroduce CA-44's order desync exactly as it did in its siblings.
        --
        -- S38: routed through the guard with its siblings, so no REFUSAL arm in
        -- `lua/effects/` still spells the raw
        -- `if Bridge and Bridge.shuffle_deck then ... else ... end` idiom by
        -- hand. ⚠️ SCOPED, because the unscoped version of this sentence was
        -- false: three two-armed copies survive in `lua/phases.lua` (inside
        -- `mirror_deck_takes_to_hand`, `shuffle_deck_after_take` and
        -- `_mirror_deck_card_to_battlefield`), and they are a different shape --
        -- each sits AFTER a physical move it has already performed, so it is
        -- reconciling rather than refusing. Correct for the same reason
        -- here as everywhere: the peeked cards were only REORDERED and are all
        -- still physically in the box, so on the day this becomes reachable the
        -- two decks agree and the guard takes its middle arm.
        Phases.shuffle_deck_if_synced(player_key, "[Hunter's Sense] nothing was kept")
    end
end

-- Rewrite Destiny — peek top 2, arrange them per targets[1].
--
-- S35 Stage C REWRITE. targets[1] is ONE value from the frozen composite
-- vocabulary (the def's mode slot), POSITIONAL over this resolver's own
-- re-peek -- duplicate-name safe, and every legal value places every peeked
-- card by construction (a total mapping):
--   2 cards: both_top | both_top_swap | bottom_first | bottom_second |
--            both_bottom      (bottom_first = top[1] to the bottom)
--   1 card:  top | bottom
-- The single validation gate sits AHEAD of the only mutation, so an illegal
-- answer -- the LEGACY {name, placement} pair-table shape included -- fails
-- validation and touches NOTHING (the exact inversion of the old destroy
-- hazard, where an unrecognised shape removed two cards and put none back).
--
-- S135 (play-test round 7, U-E1): "Look at the top two cards" TRIGGERS ARK'S
-- VISION ("Whenever you look at one or more cards from the top of your deck"),
-- and FAQ p16 puts the reveal BEFORE this effect finishes, after which the card
-- may still go to the bottom. The look is fired HERE, at resolution, and not
-- where the walk paints the arrangement: by the rules the cards are looked at
-- as the spell resolves (a countered cast never looks), and the walk is
-- contractually free of engine work (phases.lua, the S35 Stage B ruling on walk
-- peeks). The arrangement the seat already chose is then applied BY CARD to
-- whatever Ark's Vision left: a drawn card leaves a one-card window whose
-- placement is the one the arrangement gave the other card; a non-spell reveal
-- moves nothing (`replaces_window` -- this effect re-places both cards anyway).
_resolvers["rewrite_destiny"] = function(_def, targets, player_key, resolver_done)
    local top = Phases._peek_top(player_key, 2)
    if #top == 0 then
        return
    end

    local choice = targets[1]
    local legal
    if #top == 1 then
        legal = { top = true, bottom = true }
    else
        legal = { both_top = true, both_top_swap = true, bottom_first = true, bottom_second = true, both_bottom = true }
    end
    if type(choice) ~= "string" or not legal[choice] then
        printToAll(
            "[Rewrite Destiny] " .. tostring(choice) .. " is not a legal arrangement -- the deck is untouched.",
            _REFUSE_COLOR
        )
        return
    end

    if not (Legacies and Legacies.fire_cards_peeked) then
        Spells._rewrite_destiny_arrange(player_key, top, choice)
        return
    end
    Legacies.fire_cards_peeked(player_key, top, "rewrite_destiny", function(payload)
        local window, arrangement = Spells._rewrite_destiny_after_look(player_key, top, choice, payload.arks_vision)
        if window then
            Spells._rewrite_destiny_arrange(player_key, window, arrangement)
        end
        if resolver_done then
            resolver_done()
        end
    end, { replaces_window = true })
    return true
end

-- Each looked-at card's placement under a two-card arrangement, top first.
local _RD_PLACE = {
    both_top = { "top", "top" },
    both_top_swap = { "top", "top" },
    bottom_first = { "bottom", "top" },
    bottom_second = { "top", "bottom" },
    both_bottom = { "bottom", "bottom" },
}
---S135: what is left to arrange after Ark's Vision, and the arrangement over
---it. `rec` is the reveal Ark's Vision wrote on the payload (nil when nothing
---was revealed). Returns nil (and says why, unless nothing is left) when the
---top of the deck is no longer the looked-at cards -- the deck is then left as
---it is, the Finding-6 direction.
---@param player_key string
---@param top string[] the looked-at cards, top first
---@param choice string the seat's arrangement over `top`
---@param rec table|nil { index, name, drawn }
---@return string[]|nil window
---@return string|nil arrangement
function Spells._rewrite_destiny_after_look(player_key, top, choice, rec)
    local deck = State.players[player_key].deck
    local function stale()
        printToAll(
            "[Rewrite Destiny] the top of the deck is no longer the cards looked at -- the deck is untouched.",
            _REFUSE_COLOR
        )
        return nil
    end
    if rec and rec.drawn then
        if #top == 1 then
            return nil -- the one card looked at is in hand: nothing to arrange
        end
        local keep = (rec.index == 1) and 2 or 1
        if deck[1] ~= top[keep] then
            return stale()
        end
        return { top[keep] }, _RD_PLACE[choice][keep]
    end
    if #top == 1 then
        if deck[1] ~= top[1] then
            return stale()
        end
        return top, choice
    end
    if deck[1] == top[1] and deck[2] == top[2] then
        return top, choice
    end
    -- S135 fix round: no "swapped" arm. A take Ark's Vision could not finish
    -- puts the card back where it was (logical and physical in the same
    -- order), so any other order is stale.
    return stale()
end

---S135: the arrangement itself -- the S37 physical-first body of the resolver,
---over a window of one or two cards (the top of the deck) and an arrangement
---legal for that size.
---@param player_key string
---@param top string[]
---@param choice string
function Spells._rewrite_destiny_arrange(player_key, top, choice)
    -- 🔴 S37 / CA-44: THE PHYSICAL HALF RUNS FIRST, AND THE LOGICAL HALF IS
    -- GATED ON IT. Every arm below used to mutate the Lua array only, leaving
    -- the physical deck in its original order. Before S40 Bridge.draw_card
    -- coupled the two by ORDER, so the next draw dealt a different card than
    -- the engine had recorded; it takes by NAME now, and the desync shows up
    -- instead in Phases._peek_top, in this card's own top-two peek, and in the
    -- next Bridge.shuffle_deck resync. This is CA-44's order-desync half; the
    -- tutors S36 fixed were its take-desync half.
    --
    -- Gating rather than firing both unconditionally is the Finding-6 doctrine
    -- Bridge.move_deck_top_to_bottom already carries (its drop-below arm):
    -- doing the logical reorder while the physical mirror silently no-ops
    -- desyncs the decks PERMANENTLY, which is worse than the card doing
    -- nothing. "No physical deck at all" is the third outcome and is NOT a
    -- refusal -- see Phases.mirror_deck_top_reorder.
    local mirrored, mirror_reason, settle = Phases.mirror_deck_top_reorder(player_key, choice)
    if not mirrored then
        printToAll(
            "[Rewrite Destiny] the top of the deck could not be rearranged ("
                .. tostring(mirror_reason)
                .. ") -- the deck is untouched.",
            _REFUSE_COLOR
        )
        return
    end

    -- The only mutation, one gate behind us: remove the window, then place
    -- every card of it per the chosen arrangement.
    for _ = 1, #top do
        table.remove(State.players[player_key].deck, 1)
    end
    -- ⚠️ NO EARLY `return` IN THE 1-CARD BRANCH. It used to return here, which
    -- skipped the `settle()` call at the bottom of this function. Unreachable
    -- today (only `both_bottom` hands back a settle, and it is not legal with a
    -- 1-card window) -- but it is a trap primed to fire the moment a second arm
    -- needs one, and the failure it would cause is a silent deck desync.
    if #top == 1 then
        if choice == "top" then
            Phases._put_on_top(player_key, { top[1] })
        else
            Phases._put_on_bottom(player_key, { top[1] })
        end
    elseif choice == "both_top" then
        Phases._put_on_top(player_key, { top[1], top[2] })
    elseif choice == "both_top_swap" then
        Phases._put_on_top(player_key, { top[2], top[1] })
    elseif choice == "bottom_first" then
        Phases._put_on_bottom(player_key, { top[1] })
        Phases._put_on_top(player_key, { top[2] })
    elseif choice == "bottom_second" then
        Phases._put_on_bottom(player_key, { top[2] })
        Phases._put_on_top(player_key, { top[1] })
    else
        -- both_bottom. The engine's own guess at the order is top[1] above
        -- top[2]; the settle below adopts whichever order TTS's two merges
        -- actually landed in, and the printed card ("place any number of them on
        -- the bottom of your deck") fixes none, so either is legal.
        Phases._put_on_bottom(player_key, { top[1], top[2] })
    end

    -- Present only for the arm whose physical landing order physics decides.
    -- Must run AFTER the logical half above -- that is why it is handed back as
    -- a thunk rather than scheduled inside the mirror.
    if settle then
        settle()
    end
end

-- Chaotic Bargain — odd: discard + draw 1, even: draw 2.
--
-- S35 Stage C REWRITE: the roll arrives as targets[1] from the def's roll
-- slot (the walk raises the real die_roll decision mid-walk and coerces the
-- answer to a number) -- the internal Combat.roll_die is gone, so the seat
-- sees the roll BEFORE the discard question, in the printed order. The walk
-- guarantees a number; a scripted array does not, and a non-number here must
-- be refused loudly rather than guessed at (nil % 2 throws inside a drain's
-- pcall, which is the silent kind of failure).
_resolvers["chaotic_bargain"] = function(_def, targets, player_key)
    local roll = tonumber(targets[1])
    if roll == nil then
        printToAll(
            "[Chaotic Bargain] " .. tostring(targets[1]) .. " is not a die value -- the bargain is unresolved.",
            _REFUSE_COLOR
        )
        return
    end
    if roll % 2 == 1 then
        -- Odd: the discard is compelled at the picker (fn-mandatory), and
        -- S35 fix round (ADJ-3) mirrors the compulsion HERE: the scripted
        -- door used to dodge it -- ""/nil/any not-in-hand name kept the full
        -- hand and still drew. The no-discard path is accepted only when the
        -- hand holds NO card at all. S140: it used to be the def's slot-2
        -- name key (~= "Chaotic Bargain"), written when the CAST COPY was still
        -- in the logical hand at resolver time; since S138 it is held OUT of
        -- the hand from payment (Spells.hold_cast_card), so every card in hand
        -- here -- a SECOND copy of this spell included -- is a real card that
        -- "discard a card" can take, and compels. (The walk's filter, which
        -- runs BEFORE the payment and still sees the cast copy, offers a copy
        -- only when the hand holds two.)
        local card_to_discard = targets[2]
        local discarded = false
        if card_to_discard and card_to_discard ~= "" then
            discarded = Phases._discard_from_hand(player_key, card_to_discard) ~= nil
            -- 🔴 S42: THE PHYSICAL MIRROR, WHICH THIS ARM NEVER HAD.
            -- `Phases._discard_from_hand` is LOGICAL ONLY: it fires
            -- `on_card_discarded` with `source = "discard_from_hand"`, and the
            -- one Bridge listener on that event
            -- (`Bridge._on_card_discarded_reactive_swift`) returns immediately
            -- unless the source is "reactive_swift". The CAST copy is moved by
            -- the spell-drop capture, but the compelled discard is a DIFFERENT
            -- held card and nothing moved it -- so the engine's discard pile
            -- grew while the card stayed in the player's hand zone on the table.
            -- Gated on the truthy `discarded` so the refusal arm below moves
            -- nothing.
            --
            -- 🔴 GUARDED, AND THE BARE CALL WAS A REAL HOLE (S42 review round
            -- F2). `dispatch` calls this resolver BARE, so a throw out of the
            -- mirror -- it touches live TTS userdata, the one thing here that
            -- faults for reasons no caller controls -- escaped past the draw
            -- this arm still owes, past `resolver_done` (the ResolutionStack
            -- pop, `post_resolved`'s hand->discard of the CAST copy,
            -- `on_spell_resolved`) and past the caller callback that ends in
            -- `Phases._prompt_action`. The discarded card had already left the
            -- logical hand, so the seat lost it and never got the prompt back.
            --
            -- Same shape as Spelleater Mask (actions.lua ~2508-2519), which the
            -- same session converted from bare to pcall + beacon -- an inline
            -- pcall and one amber line naming the site. ⚠️ THIS FILE HAS NO
            -- `guarded_bridge_call` HELPER (legacies.lua:47 owns the only one)
            -- and deliberately does not gain a third copy of it.
            --
            -- S92 (RP-10): `Bridge.discard_hand_card_with_retry` -- never throws,
            -- reads the return, retries, raises the attention signal. See
            -- Actions.use_spelleater for the same change.
            if discarded and Bridge and Bridge.discard_hand_card_with_retry then
                Bridge.discard_hand_card_with_retry(player_key, card_to_discard, "Chaotic Bargain")
            elseif discarded and Bridge and Bridge.discard_hand_card_by_name then
                -- A Bridge double without the helper keeps the old beacon.
                local ok_mirror, mirror_err = pcall(Bridge.discard_hand_card_by_name, player_key, card_to_discard)
                if not ok_mirror and printToAll then
                    printToAll(
                        "[Chaotic Bargain] the physical discard of "
                            .. tostring(card_to_discard)
                            .. " failed ("
                            .. tostring(mirror_err)
                            .. ") -- check the discard pile and move it there by hand if it is not.",
                        { 1, 0.5, 0.5 }
                    )
                    State.note_attention({
                        source = "Chaotic Bargain",
                        card = card_to_discard,
                        seat = player_key,
                        class = "desync",
                        believed = "in the discard pile, not in the hand",
                    })
                end
            end
        end
        if not discarded then
            local compelled = #State.players[player_key].hand > 0
            if compelled then
                printToAll(
                    "[Chaotic Bargain] the odd roll compels a discard and "
                        .. tostring(card_to_discard)
                        .. " is not a card in your hand -- the bargain is unresolved.",
                    _REFUSE_COLOR
                )
                return
            end
        end
        -- S40 / CA-46: a mirrored draw, so the deck box loses the same card.
        Phases.draw_card(player_key)
    else
        -- Even: draw 2 (mirrored -- S40 / CA-46)
        Phases.draw_card(player_key)
        Phases.draw_card(player_key)
    end
end

-- Phase 2E-3: Shatter — 2 spell damage to unit + destroy attachment
_resolvers["shatter"] = function(_def, targets, player_key, resolver_done)
    local target_id = targets[1]
    local item_name = targets[2]
    if not target_id or not State.units[target_id] then
        return
    end

    -- 🔴 SLOT 1 IS `enemies`, AND IT IS THE ONLY UNIT SLOT ON THE CARD — slot 2
    -- is an `item` slot sourced from slot 1's own kit, so there is exactly one
    -- side to state. Above the damage, which is the first mutation.
    --
    -- ⚠️ THE SIDE ONLY. Slot 2's `exclude_relics` is still the only thing
    -- keeping a RELIC out of this resolver, and the strip below would happily
    -- destroy one; the item is not re-checked against the victim's kit either
    -- (the `came_off` note below owns that). Neither is closed here.
    if not _side_ok(target_id, player_key, "enemy") then
        _refuse_side("Shatter", target_id, "is not an enemy -- Shatter only breaks the gear of a unit you do not own.")
        return
    end

    -- Deal 2 spell damage, then destroy the attachment — but only if the target
    -- survives (defeated → process_defeat removed it, no item strip). The strip
    -- moves into on_complete so a deferred Persist prompt resolves first.
    Combat.apply_damage_seq({ target_id }, 2, _spell_ctx, nil, function()
        if item_name and State.units[target_id] then
            local victim = State.units[target_id]
            -- The dock anchor, read BEFORE the removal. Nothing moves the unit
            -- card on this path (the victim survives — that is the whole reason
            -- this branch exists), so it is still exactly where every dock is
            -- measured from; taking it early only keeps it out of the way of
            -- the list rebuild below.
            local anchor_pos = _attachment_anchor_pos(victim)

            -- S43 / CA-50: Shatter is one of the three genuine destroys in the
            -- tree -- the item goes to its owner's DISCARD and is gone.
            -- S128: health follows the lost +HP (RB p27); a victim it takes to 0
            -- is defeated AFTER the card moves, before the spell's tail
            -- (EffectRegistry.release_hp_defeats below).
            EffectRegistry.hold_hp_defeats()
            local came_off, removed_guid =
                EffectRegistry.unequip_attachment(target_id, item_name, nil, { reason = "destroy" })
            -- Item goes to owner's discard
            local owner = victim.owner
            -- ⚠️ UNCONDITIONAL, and left that way deliberately. `came_off` is
            -- false when the named item is not on that unit — a state this
            -- resolver can reach, because nothing between the target pick and
            -- here re-checks the item, and the damage above can open a Persist
            -- prompt that other effects resolve underneath (the same
            -- answer-time drift `Caldera's Fist` documents at
            -- effects/legacies.lua ~1940). The pile then grows a card the unit
            -- never lost. That is a PRE-EXISTING defect, it is not S28 B2's,
            -- and gating this line would change what the discard contains — so
            -- only the PHYSICAL half below is gated, where a wrong move would
            -- fling a real card off a real table.
            table.insert(State.players[owner].discard, item_name)
            -- S405 (item H, planeval17 g18): the destroyed item is named (a declared target, public); before, no
            -- line said which item went.
            if came_off and printToAll then
                printToAll(
                    "Shatter destroys "
                        .. tostring(item_name)
                        .. " ("
                        .. tostring(victim.card_name or target_id)
                        .. "'s item); it goes to its owner's discard pile.",
                    { r = 0.8, g = 0.8, b = 0.8 }
                )
            end

            -- 🔴 S28 B2 — the unfiled bug. Until now this resolver moved NO
            -- card at all: the item left the engine and its physical card
            -- stayed docked under the victim forever. Nothing else collects it,
            -- because the sweep that normally does (combat.lua's defeat loop)
            -- only runs when the carrier DIES, and Shatter's whole item branch
            -- is gated on the carrier SURVIVING.
            --
            -- Logical insert first, so the Bridge stacks the card at the height
            -- the discard pile now has (it reads `#State.players[pk].discard`).
            -- Same order as combat.lua's defeat loop and
            -- EffectRegistry.transfer_attachments, for the same reason.
            --
            -- The anchor IS supplied here, unlike transfer_attachments (S28 B1),
            -- which passes nil because on a live transfer there is no honest
            -- one. Here there is: the victim is alive, its unit card has not
            -- moved, and an unbound item — still the normal state for anything
            -- equipped by Barter or Call to Arms — can only be found by the
            -- Bridge's name-and-position scan, which REQUIRES an anchor.
            --
            -- 🔴 Gated on `came_off`. When no attachment actually left the
            -- unit there is no card to send anywhere, and the scan above would
            -- happily match a still-equipped copy by name near this very
            -- anchor and fling it into the discard — turning a harmless
            -- phantom discard entry into a lost card on the table.
            local moved = false
            if came_off and Bridge and Bridge.move_attachment_card_to_discard then
                moved = Bridge.move_attachment_card_to_discard(owner, item_name, anchor_pos, removed_guid)
            end

            -- 🔴 Then, and only then, slide the survivors up. `unequip_attachment`
            -- compacted both lists, so a mid-list removal left every later card
            -- one dock too far out.
            --
            -- Gated on the removal having actually dispatched, which is
            -- `reflow_attachment_cards`' stated precondition: reflowing while
            -- the shattered card is still parked slides a survivor ON TOP of
            -- it, and two coincident unlocked Cards are what TTS auto-groups
            -- into a Deck. A false here means the card could not be found at
            -- all, in which case leaving the survivors on their old (stale but
            -- distinct) docks is strictly the safer failure.
            if moved and EffectRegistry.reflow_attachment_cards then
                EffectRegistry.reflow_attachment_cards(target_id)
            end
            EffectRegistry.release_hp_defeats(resolver_done)
            return
        end
        resolver_done()
    end)
    return true
end

-- =========================================================
-- Phase 2F-3 Batch 1: Simple Channel resolvers
-- =========================================================

-- Rites of Healing: mode "single" = 1 ally recovers 10, mode "multi" = up to 3 allies recover 5
_resolvers["rites_of_healing"] = function(_def, targets, player_key)
    local mode = targets[1]
    -- 🔴 SLOT 1 IS A MODE STRING AND SLOT 2 IS `allies` — one unit slot, one
    -- side, but a variable ARITY (`max_targets` is 3 under "multi", 1 under
    -- "single"), so the range checked is the range each arm actually reads.
    -- Checking beyond it would let an entry the resolver never touches refuse
    -- the whole cast.
    --
    -- ⚠️ VALIDATE-THEN-HEAL, in two passes under "multi". A single pass would
    -- heal the allies ahead of a wrong-sided entry and then refuse, which is
    -- the half-applied state these guards exist to avoid.
    --
    -- ⚠️ NOT AN ANCHOR (Spells.ANCHOR_TARGET_EFFECTS says so, and says why), so
    -- the Spell Immunity walk COMPACTS this array before dispatch: a shorter
    -- list here is normal and legal, the mode string stays at index 1, and the
    -- survivors keep their order. Both passes bound off `#targets` for that
    -- reason rather than off a fixed arity.
    if mode == "single" then
        if not _side_ok(targets[2], player_key, "ally") then
            _refuse_side(
                "Rites of Healing",
                targets[2],
                "is not your ally -- Rites of Healing only heals units you own."
            )
            return
        end
        if targets[2] and State.units[targets[2]] then
            Combat.recover_health(targets[2], 10, _spell_ctx)
        end
    elseif mode == "multi" then
        -- 🔴 DISTINCT ALLIES (S35 step 5c, session owner's ruling: refusal,
        -- NOT silent dedupe). "Up to three allies each recover 5" prints
        -- distinctness; a duplicated id in a hand-built array healed one ally
        -- twice. Refused whole and pre-mutation like the side clause beside
        -- it — deduping instead would resolve a cast the caster never legally
        -- described. SCRIPTED-DOOR ONLY: the seat cannot compose a duplicate
        -- — a Rites multi cast routes exclusively through the SPELL picker
        -- (onSpellTargetClick, main.lua), which ignores a click on an
        -- already-picked unit unconditionally and re-paints only the
        -- unpicked. (The two SKILL accumulate pickers dedupe only under
        -- ctx.distinct — deliberate, Onslaught stacks repeats — but no Rites
        -- cast ever routes through them, so they carry no weight here.) The
        -- set tracks ids within the READ range only — an entry beyond the
        -- arity is never read, so it may not refuse either (the arity
        -- comment above).
        local seen = {}
        for i = 2, math.min(4, #targets) do
            local tid = targets[i]
            if tid and seen[tid] then
                _refuse_side("Rites of Healing", tid, "is listed twice -- the chosen allies must be distinct.")
                return
            end
            if tid then
                seen[tid] = true
            end
            if not _side_ok(tid, player_key, "ally") then
                _refuse_side("Rites of Healing", tid, "is not your ally -- Rites of Healing only heals units you own.")
                return
            end
        end
        for i = 2, math.min(4, #targets) do
            if targets[i] and State.units[targets[i]] then
                Combat.recover_health(targets[i], 5, _spell_ctx)
            end
        end
    end
end

-- Pact of Demise: defeat own non-Seeker ally + engaged enemy of ≤ rank
_resolvers["pact_of_demise"] = function(_def, targets, player_key, resolver_done)
    local ally_id = targets[1]
    local enemy_id = targets[2]
    if not ally_id or not enemy_id then
        return
    end
    if not State.units[ally_id] or not State.units[enemy_id] then
        return
    end

    -- 🔴 SLOT 1 IS `owned_allies`, SLOT 2 IS `enemies` — and the printed text is
    -- explicit about both halves: "Defeat a non-Seeker ally YOU OWN and AN
    -- ENEMY of the same rank or lower that are engaged with each other."
    -- (`owned_allies` and `allies` are the same predicate in
    -- Phases._get_valid_spell_targets; the def uses the stricter-sounding name.)
    --
    -- First, above the three clauses below it and far above the two
    -- process_defeat calls: on the scripted door a wrong-sided pair could
    -- otherwise pass the rank test and kill one of the caster's own units for
    -- free, or hand the caster a kill on two of the OPPONENT's.
    --
    -- ⚠️ THE SIDE ONLY. The non-Seeker, engaged and rank clauses below are
    -- unchanged, including the fact that they still return in SILENCE.
    if not _side_ok(ally_id, player_key, "ally") then
        _refuse_side("Pact of Demise", ally_id, "is not your ally -- the sacrifice must be a unit you own.")
        return
    end
    if not _side_ok(enemy_id, player_key, "enemy") then
        _refuse_side("Pact of Demise", enemy_id, "is not an enemy -- the pact takes a unit you do not own with it.")
        return
    end

    -- Validate ally is non-Seeker
    local ally_card = CARD_DB and CARD_DB[State.units[ally_id].card_name]
    if ally_card and ally_card.card_type == "seeker" then
        return
    end

    -- Validate engaged
    if Engagement and not Engagement.is_engaged_with(ally_id, enemy_id) then
        return
    end

    -- Validate enemy rank ≤ ally rank.
    -- 🔴 S35 F10: Config.RANK_ORDER, not the stale
    -- `{ basic, elite, champion, seeker }` literal — see the note on
    -- `_RANK_ORDER` at the top of this file. Under the old table a LEGENDARY
    -- enemy (every Seeker) and a UNIQUE enemy both scored 1 through the `or 1`
    -- tail, so a basic ally passed this gate against either and both were
    -- defeated: a 2-echo basic-for-Seeker trade. `_rank_value` (the slot-2
    -- picker mirror) reads the same table, so picker and resolver still agree.
    local rank_order = Config.RANK_ORDER
    local enemy_card = CARD_DB and CARD_DB[State.units[enemy_id].card_name]
    local ally_rank = ally_card and rank_order[ally_card.rank] or 1
    local enemy_rank = enemy_card and rank_order[enemy_card.rank] or 1
    if enemy_rank > ally_rank then
        return
    end

    -- Defeat both, serialized: the first defeat (and any Death-Throes AoE
    -- prompt it opens on a neighbor's Persist) fully resolves before the second,
    -- and resolver_done fires only after both — so the spell-dispatcher's
    -- post-resolve tail never stomps a pending survive-prompt. The validation
    -- failures above return without resolver_done; the dispatcher then runs its
    -- tail synchronously, since no async work was started.
    Combat.process_defeat(ally_id, nil, function()
        if State.units[enemy_id] then
            Combat.process_defeat(enemy_id, nil, resolver_done)
        else
            resolver_done()
        end
    end)
    return true
end

-- Death's Call: 3 damage to all non-Fallen, draw per defeat
--
-- G5: "Fallen" is a SUBTYPE (card.subtypes), never a faction. The previous
-- `string.find(card.faction, "Fallen")` gate matched the FACTION "Legion of
-- the Fallen", so every one of the 36 Legion cards read as Fallen and was
-- spared — in a Legion matchup the spell damaged nobody. Only the 10 cards
-- carrying the subtype are exempt.
_resolvers["deaths_call"] = function(def, _targets, player_key, resolver_done)
    local uids = {}
    for uid, u in pairs(State.units) do
        local is_fallen = EffectRegistry.card_has_subtype(u.card_name, "Fallen")
        if not is_fallen then
            table.insert(uids, uid)
        end
    end

    -- E-2: Death's Call reads NO targets at all, so play_spell's immunity walk
    -- iterated an empty array and could never fire. The whole board is the
    -- victim list and it is only known here.
    --
    -- Damage each non-Fallen unit one at a time, counting only the defeats this
    -- spell actually causes (a Persist survivor is not counted). The per-defeat
    -- draws are a post-damage side effect → final on_complete. A custom stepper
    -- is used because apply_damage_seq does not expose the per-target defeat.
    _gate_aoe_victims(uids, def, "Death's Call", function(kept)
        local defeats = 0
        local i = 0
        local function step()
            i = i + 1
            local uid = kept[i]
            if not uid then
                -- S40 / CA-46: mirrored draws, one real card per defeat.
                for _ = 1, defeats do
                    if Phases and Phases.draw_card then
                        Phases.draw_card(player_key)
                    end
                end
                resolver_done()
                return
            end
            if not State.units[uid] then
                step()
                return
            end
            Combat.apply_damage(uid, 3, _spell_ctx, function()
                if State.units[uid] and Combat.check_defeat(uid) then
                    defeats = defeats + 1
                    Combat.process_defeat(uid, nil, step)
                else
                    step()
                end
            end)
        end
        step()
    end)
    return true
end

-- Gift of Flesh: defeat own ally, opponent gets half mastery, caster gains half as echo
_resolvers["gift_of_flesh"] = function(_def, targets, player_key, resolver_done)
    local ally_id = targets[1]
    if not ally_id or not State.units[ally_id] then
        return
    end
    local unit = State.units[ally_id]

    -- Validate non-Seeker and owned
    local card_data = CARD_DB and CARD_DB[unit.card_name]
    if card_data and card_data.card_type == "seeker" then
        return
    end
    if unit.owner ~= player_key then
        return
    end
    -- S121: "Choose an ally you OWN" -- an enemy controlled through Entrap the
    -- Mind is an ally, not an ally you own (July 2026 FAQ p20 ENTRAP THE MIND:
    -- "Does the enemy become an ally I own while I control it? A: No, just an
    -- ally.").
    if unit._entrapped_true_owner ~= nil and unit._entrapped_true_owner ~= player_key then
        return
    end

    -- S266: "It is defeated" -- Last Wail's "before removing it from the
    -- battlefield" comes first (Combat.offer_before_defeat); the rest of the
    -- defeat runs once that drain ends, or inline when nothing was offered.
    -- Read NOW: the door below can suspend past the replay's frame.
    local replaying = Spells.is_replaying()
    -- The defeat proper, run inline or once the door's drain ends. An inner
    -- closure (not a sibling function) so this resolver's echo clause stays in
    -- its own body -- spec/s73_f2_fixes_spec.lua F-A reads it there.
    local function defeat()
        if Combat and Combat._before_defeat_done then
            Combat._before_defeat_done[ally_id] = nil
        end
        local opponent = (player_key == "player1") and "player2" or "player1"

        -- S121: "the mastery they would normally gain for defeating that unit" is
        -- July 2026 rulebook p16's "mastery equal to the defeated unit's cost" --
        -- no attachment term (Combat.defeat_mastery).
        local mastery = (Combat and Combat.defeat_mastery) and Combat.defeat_mastery(unit.card_name) or 0
        local half_mastery = math.floor(mastery / 2)

        -- Fire defeat event (for triggers). S113: with a continuations list and
        -- DRAINED before the removal, exactly as Combat.process_defeat does. The
        -- bare fire let every on_unit_defeated handler take its sync fallback, so a
        -- prompt it queued (Chaotic Impulse's "play the revealed spell") surfaced
        -- only after this resolver had removed the unit and -- when the caster ate
        -- the ACTIVE unit -- ended the activation: the prompt offered Play and the
        -- answer was refused "(the activation ended)", the revealed spell lost.
        -- S220: "It is defeated" -- an Everlasting Heart carrier's card returns to
        -- its owner's hand (Combat.heart_returns_to_hand), decided now, at the defeat.
        local to_hand = (Combat and Combat.heart_returns_to_hand and Combat.heart_returns_to_hand(unit)) or false
        local defeat_payload = {
            unit_id = ally_id,
            killer_id = nil,
            owner = unit.owner,
            card_name = unit.card_name,
            source = "gift_of_flesh",
            returns_to_hand = to_hand or nil,
            continuations = {},
        }
        -- S117: "It is defeated" -- while the drain below runs the unit is, by the
        -- rules, already off the battlefield (game_rules.md section 11), so no
        -- spell target list may offer it (Phases._get_valid_spell_targets). A
        -- module-local mark, not State: a reload mid-drain loses the drain anyway.
        Spells._leaving[ally_id] = true
        Events.fire_ordered("on_unit_defeated", defeat_payload)
        Events.drain_continuations(defeat_payload.continuations, function()
            Spells._leaving[ally_id] = nil
            Spells._gift_of_flesh_finish(ally_id, unit, to_hand)

            -- Award half mastery to opponent
            State.players[opponent].mastery = State.players[opponent].mastery + half_mastery

            -- Caster gains half as echo
            -- "You gain echo equal to that amount": a PLAYER-level clause, not repeated
            -- by a replay (S73 F2; Spells.is_replaying). The opponent's mastery above
            -- stays: it is the defeated unit's own reward ("instead" of the usual one).
            if not replaying then
                State.players[player_key].echo = State.players[player_key].echo + half_mastery
            end
            if resolver_done then
                resolver_done()
            end
        end, "on_unit_defeated")
    end

    if Combat and Combat.offer_before_defeat then
        local asked = Combat.offer_before_defeat(ally_id, nil, function()
            if State.units[ally_id] then
                defeat()
            elseif resolver_done then
                resolver_done()
            end
        end)
        if asked then
            return true
        end
    end
    defeat()
    return true
end

---S117: units whose Gift of Flesh defeat is draining its on_unit_defeated
---triggers (set by the resolver, cleared before the removal half).
Spells._leaving = Spells._leaving or {}

---S117: is `uid` inside Gift of Flesh's defeat drain ("It is defeated" -- by
---game_rules.md section 11 already removed: "When a model is removed from the
---battlefield: - It ceases to be a target of any current abilities/effects.")?
---Gift of Flesh does not go through Combat.process_defeat, so `_defeating` is
---never set on its unit; Phases._get_valid_spell_targets asks both.
---@param uid string
---@return boolean
function Spells.in_gift_of_flesh_drain(uid)
    return Spells._leaving[uid] == true
end

---S113: the removal half of Gift of Flesh, run once the defeat's
---on_unit_defeated continuations have drained.
---@param ally_id string
---@param unit table the unit record captured before the fire
---@param to_hand boolean|nil S220: an Everlasting Heart carrier, whose card returns to its owner's hand
function Spells._gift_of_flesh_finish(ally_id, unit, to_hand)
    if State.units[ally_id] ~= unit then
        -- A continuation already took the unit off the table; nothing to remove.
        return
    end
    -- Track defeated ally
    if State.current_activation and State.current_activation.defeated_allies then
        table.insert(State.current_activation.defeated_allies, {
            unit_id = ally_id,
            card_name = unit.card_name,
            owner = unit.owner,
            to_hand = to_hand or nil, -- S220: see combat.lua's process_defeat
        })
    end

    -- Handle attachments: non-relics to discard, relics handled normally.
    --
    -- 🔴 S28 W1 — the PHYSICAL half, which was missing. Until now this loop
    -- pushed each item's NAME into the discard and moved no card at all, so
    -- every equipped item's card stayed docked and LOCKED on a battlefield
    -- with nothing over it: `Spells._release_unit_model(unit, "discard")`
    -- below flies the unit card away and `State.units[ally_id] = nil` drops
    -- the last engine reference to the dock. Byte-for-byte the bug S28 B2
    -- fixed in Shatter (`_resolvers["shatter"]` above), and worse than it,
    -- because Shatter's victim SURVIVES and its unit card stays parked over
    -- the orphan.
    --
    -- Why nothing else collects them: combat.lua's defeat sweep is the only
    -- attachment collector in the engine, and this resolver fires
    -- `Events.fire("on_unit_defeated", ...)` ITSELF rather than routing
    -- through `Combat.process_defeat`, so that sweep never runs.
    --
    -- The anchor is read BEFORE the loop and before the unit card moves —
    -- it is the point every one of this unit's docks is measured from, and
    -- `Bridge.move_attachment_card_to_discard`'s name-and-position scan (the
    -- only route left for an item with no bound GUID, which is still the
    -- normal state for anything equipped by Barter or Call to Arms) is
    -- unusable without it. NOT gated on the anchor resolving, unlike
    -- combat.lua's sweep: a BOUND card needs no anchor, and refusing to move
    -- it because the scan would have been unusable is a strictly worse
    -- failure than letting the Bridge take its GUID path.
    --
    -- ⚠️ RELICS ARE SKIPPED BY THIS LOOP, physically as well as logically —
    -- same as combat.lua's sweep, which skips them for both halves because a
    -- relic belongs to the relic deck, not to a seat's discard pile. S44 /
    -- CA-53 closed what that skip used to leave open: the defeat path pairs it
    -- with `Bridge.return_relic_to_deck` + `Endgame.spawn_husk` + the owner's
    -- mastery penalty, and this resolver had none of the three. It now calls
    -- `Combat.lose_relic_on_defeat` — the same block, extracted — immediately
    -- after this loop. The rules question it was waiting on is answered:
    -- "It is defeated" on the printed card means §11 applies (R-S44-3).
    if unit.attachments then
        local anchor_pos = _attachment_anchor_pos(unit)
        -- INDEX BY POSITION, NOT BY CARDS MOVED. `attachment_guids` is dense
        -- and parallel to `attachments`, so `att_index` is the only correct
        -- key. A relic is skipped by this loop but still occupies its slot, so
        -- any "cards moved so far" counter drifts the moment a relic sits
        -- ahead of an item — and would hand that item the RELIC's GUID.
        -- Verbatim the hazard combat.lua's sweep carries.
        -- 🔴 S43 / CA-50: A SNAPSHOT, NOT THE LIVE LIST. The fire below is the
        -- first thing on this path that hands control to a listener, and a
        -- listener is free to mutate `unit.attachments` (Hammerhaft's own echo
        -- handler does not, but nothing stops the next one) -- `ipairs` over a
        -- list something else is editing skips entries silently. Both the name
        -- AND the GUID are read here, while the index is still the one the
        -- parallel `attachment_guids` list is keyed by.
        local doomed = {}
        for att_index, att_name in ipairs(unit.attachments) do
            local att_data = CARD_DB and CARD_DB[att_name]
            if not att_data or att_data.card_type ~= "relic" then
                local att_guid = nil
                if EffectRegistry and EffectRegistry.attachment_guid then
                    att_guid = EffectRegistry.attachment_guid(unit, att_index)
                end
                table.insert(doomed, { name = att_name, guid = att_guid })
            end
        end
        for _, doomed_item in ipairs(doomed) do
            -- Logical insert FIRST, then the dispatch: the Bridge stacks
            -- the card at the height the discard pile now has (it reads
            -- `#State.players[pk].discard`). Same order as combat.lua's
            -- defeat loop and Shatter, for the same reason.
            table.insert(State.players[unit.owner].discard, doomed_item.name)
            if Bridge and Bridge.move_attachment_card_to_discard then
                Bridge.move_attachment_card_to_discard(unit.owner, doomed_item.name, anchor_pos, doomed_item.guid)
            end
            -- 🔴 S43 / CA-50: FIRE THE DESTROY EVENT, WHICH THIS PATH NEVER DID.
            -- This is one of the two most canonical destroys in the game (the
            -- other is combat.lua's defeat sweep) and neither routed through
            -- `EffectRegistry.unequip_attachment`, so `on_item_destroyed` was
            -- never fired and a Hammerhaft's Heritage seat was paid NOTHING for
            -- items it genuinely lost -- while being paid for Barter returns it
            -- did not lose. Fired AFTER both halves of the discard so a listener
            -- reading the pile sees the item in it. S44 moved the dispatch
            -- itself into `_fire_item_destroyed`, which Deadly Bargain's
            -- un-received kit now shares; the reasoning is there.
            -- S53 / CA-30: `defeat` -- the half-award below already counts
            -- this item, so it must not pay the opponent a second time.
            _fire_item_destroyed(ally_id, doomed_item.name, unit.owner, "Gift of Flesh", "defeat")
        end
    end

    -- 🔴 S44 / CA-53: THIS IS A DEFEAT, so §11 Losing Relics applies in full.
    -- The printed card says "It is defeated"; the resolver fires
    -- `on_unit_defeated` itself above rather than routing through
    -- `Combat.process_defeat`, and the relic half of that sweep was therefore
    -- the one piece of a defeat that never happened here. Until S44 a Gift of
    -- Flesh on a relic-bearer left the relic card docked under a unit card that
    -- was about to fly to the discard, spawned no husk, pushed the relic NAME
    -- nowhere (so the logical and physical relic decks disagreed by one card
    -- for the rest of the game) and charged the owner no penalty.
    --
    -- Ruling R-S44-3: the owner loses the FULL
    -- `Config.RELIC_CARRIER_MASTERY_PENALTY`. The card's "half the mastery"
    -- clause modifies what the OPPONENT GAINS, nothing else.
    --
    -- BEFORE `Spells._release_unit_model` on purpose: the helper reads the
    -- death position off the bound standee, and the release parks that standee
    -- back at its tray slot. After the item loop, so a listener on
    -- `on_item_destroyed` still sees the relic on the bearer.
    --
    -- Guarded on the module: spells.lua is concatenated ahead of nothing in
    -- particular, and a resolver spec that loads this file alone must not fault.
    if Combat and Combat.lose_relic_on_defeat then
        -- S220: a Heart carrier's own line (below) is the one line of its defeat.
        Combat.lose_relic_on_defeat(ally_id, unit, nil, { quiet_return = to_hand or nil })
    end

    -- Move card to discard. The LOGICAL insert comes first: the physical
    -- dispatch inside _release_unit_model stacks the card by the length of
    -- this very list (Bridge.move_card_to_discard), so releasing first would
    -- land it on top of the card already there.
    -- S220: an Everlasting Heart carrier's card goes to its owner's hand instead.
    local card_dest = to_hand and "hand" or "discard"
    if to_hand then
        table.insert(State.players[unit.owner].hand, unit.card_name)
    else
        table.insert(State.players[unit.owner].discard, unit.card_name)
    end

    -- Release both physicals: the model parks at its tray slot, NOT destroyed
    -- — the card is going to the discard and can come back from there — and
    -- the physical card follows its logical copy onto the discard pile (or
    -- into the hand).
    Spells._release_unit_model(unit, card_dest)
    if to_hand and Combat and Combat.say_heart_return then
        -- No mastery clause: Gift of Flesh pays its own half award after this.
        Combat.say_heart_return(unit.owner, unit.card_name, nil)
    end

    -- 🔴 S44 FIX ROUND 1, FOUND LIVE: THE CASTER CAN EAT ITSELF, and until now
    -- that froze the table. "Choose an ally you own" admits the ACTIVE unit, so
    -- a seat can cast this from a unit's own activation and target that unit.
    -- The defeat half was already right; what was missing is the ACTIVATION
    -- TEARDOWN, and it has to live here because this resolver deliberately does
    -- NOT route through `Combat.process_defeat` (see the comment at the item
    -- loop above) -- so the defeat window inside it (`_after_defeat_window`,
    -- combat.lua:~1443), which is where that teardown normally happens, never
    -- runs.
    --
    -- Without it: `State.current_activation` stays truthy while
    -- `State.units[ally_id]` is nil, so the spell tail's
    -- `Phases._handoff_if_activation_ended(pk, { queue = true })` sees a live
    -- activation and returns false, and `_drain_granted_actions` ->
    -- `Phases._prompt_action` early-returns silently on a unit that is gone.
    -- Measured result on a real game: no prompt, an empty queue, `phase ==
    -- "action"`, and neither seat able to act.
    --
    -- S44 fix round 3: the six lines that used to sit here became a shared
    -- helper. S45 promoted that helper out of this file into
    -- `State.end_activation_if_active` (state.lua) -- THE one teardown for every
    -- registry-bypassing removal, reachable from combat.lua and legacies.lua too,
    -- which a file-local here was not. The whole rationale lives there.
    -- Gated inside on the unit_id match, so eating a NON-active ally still
    -- leaves the caster's turn running -- the ordinary case, and the commoner one.
    State.end_activation_if_active(ally_id, unit)

    -- Deregister effects and remove unit
    EffectRegistry.deregister_unit(ally_id)
    State.units[ally_id] = nil

    if Engagement and Engagement.update then
        Engagement.update()
    end
end

-- Dilemma of Fate: opponent chooses "heal" (ally recovers 8) or "damage" (up to 2 enemies take 4)
_resolvers["dilemma_of_fate"] = function(_def, targets, player_key, resolver_done)
    local mode = targets[1]
    -- 🔴 THE SIDE IS MODE-DEPENDENT, and this is the one card in the set where
    -- it is. Slot 2's `filter` is a FUNCTION of slot 1's answer — "heal" ->
    -- `allies`, "damage" -> `enemies` — so the guard has to branch the same way
    -- rather than apply one rule. Its arity moves with the mode too (1 vs 2),
    -- and the ranges below are the ones each arm actually reads.
    --
    -- ⚠️ RELATIVE TO THE CASTER, NOT TO THE CHOOSER. The OPPONENT answers slot
    -- 1 (`answered_by = "opponent"`), and the option labels are written from
    -- their side — "One of THEIR allies recovers 8 health" — but slot 2 carries
    -- no `answered_by` (a unit slot cannot: `Phases._walk_target_slots` aborts
    -- by name), so its allies/enemies are the CASTER's, as they are everywhere
    -- else in the engine. `player_key` here is the caster's key.
    --
    -- ⚠️ NOT AN ANCHOR, so the Spell Immunity walk compacts this array too;
    -- same reasoning as Rites of Healing above.
    if mode == "heal" then
        if not _side_ok(targets[2], player_key, "ally") then
            _refuse_side("Dilemma of Fate", targets[2], "is not your ally -- the heal is resolved on a unit you own.")
            return
        end
        if targets[2] and State.units[targets[2]] then
            Combat.recover_health(targets[2], 8, _spell_ctx)
        end
        return -- sync: dispatcher runs the tail
    elseif mode == "damage" then
        local list = {}
        for i = 2, math.min(3, #targets) do
            if not _side_ok(targets[i], player_key, "enemy") then
                _refuse_side(
                    "Dilemma of Fate",
                    targets[i],
                    "is not an enemy -- the damage is dealt to units you do not own."
                )
                return
            end
        end
        for i = 2, math.min(3, #targets) do
            if targets[i] then
                table.insert(list, targets[i])
            end
        end
        Combat.apply_damage_seq(list, 4, _spell_ctx, nil, resolver_done)
        return true
    end
end

-- Consume Carcass: banish unit from any discard + ally recovers 3
--
-- S35 Stage C: reads reordered OWNER-FIRST -- [1] discard owner (a player
-- key, the def's mode slot value), [2] card name, [3] ally. The owner being
-- fixed before the name is what makes same-name-in-both-discards unambiguous.
_resolvers["consume_carcass"] = function(_def, targets, player_key)
    local discard_owner = targets[1]
    local card_name = targets[2]
    local ally_id = targets[3]
    if not card_name or not discard_owner or not ally_id then
        return
    end
    -- A scripted garbage owner must not throw inside a drain's pcall (the
    -- silent kind of failure): no such player, no such pile, nothing happens.
    if not State.players[discard_owner] then
        return
    end

    -- Validate card is a unit
    local card = CARD_DB and CARD_DB[card_name]
    if not card or (card.card_type ~= "unit" and card.card_type ~= "seeker") then
        return
    end

    -- Remove from discard, add to banish
    local discard = State.players[discard_owner].discard
    local removed = false
    for i, c in ipairs(discard) do
        if c == card_name then
            table.remove(discard, i)
            removed = true
            break
        end
    end
    if not removed then
        return
    end
    State.banish_cards(player_key, discard_owner, card_name, { from = "discard", source = "Consume Carcass" })
    -- S74: the physical card follows (the Runefold mirror), from and to the
    -- pile OWNER's slots, after the logical insert (the Bridge stacks by
    -- #banish). Physical only: a miss or a throw warns and the logical banish
    -- stands. Mystic Reverberation's `part` replay never reaches this resolver
    -- (its heal is an atom), so a replay banishes nothing.
    --
    -- S92 (RP-10): a miss is RETRIED (a discard pile that is still merging, or a
    -- card still smooth-moving onto it, is not found the same frame); only the
    -- spent retries print and raise the attention signal.
    if Bridge and Bridge.move_card_from_discard_to_banish then
        local last_err = nil
        local function try_move()
            local ok_mv, moved = pcall(Bridge.move_card_from_discard_to_banish, discard_owner, card_name)
            if not ok_mv then
                last_err = moved
                return false
            end
            return moved ~= false
        end
        local function exhausted()
            if printToAll then
                printToAll(
                    "[Consume Carcass] could not move "
                        .. tostring(card_name)
                        .. " to the banish pile on the table"
                        .. (last_err == nil and "" or (": " .. tostring(last_err)))
                        .. " -- move it by hand.",
                    { r = 1, g = 0.6, b = 0.3 }
                )
            end
            if State.note_attention then
                State.note_attention({
                    source = "Consume Carcass",
                    card = card_name,
                    seat = discard_owner,
                    class = "retry_failed",
                    believed = "in " .. tostring(discard_owner) .. "'s banish pile",
                })
            end
        end
        if Bridge.retry_physical then
            Bridge.retry_physical(try_move, exhausted)
        elseif not try_move() then
            exhausted()
        end
    end

    -- Heal ally 3. S35 fix round (ADJ-6): the heal SIDE, mirrored from slot
    -- 3's filter="allies" -- refused loudly for the heal clause only, since
    -- the banish above is already legally resolved (the ADJ-4 per-clause
    -- shape). A scripted enemy id used to donate the 3 healing.
    if State.units[ally_id] then
        if not _side_ok(ally_id, player_key, "ally") then
            _refuse_side("Consume Carcass", ally_id, "is not your ally -- the 3 health is recovered by a unit you own.")
            return
        end
        Combat.recover_health(ally_id, 3, _spell_ctx)
    end
end

-- Ravenous Swarm: 4 damage to enemy + 2 damage to ally
_resolvers["ravenous_swarm"] = function(_def, targets, player_key, resolver_done)
    local enemy_id = targets[1]
    local ally_id = targets[2]
    if not enemy_id or not ally_id then
        return
    end
    -- S126: "" = that unit IGNORED the spell (Spell Immunity) -- the other
    -- clause still resolves (FAQ p37, SPELL IMMUNITY + RAVENOUS SWARM; see
    -- Spells.SLOTWISE_TARGET_EFFECTS). Sides are checked on what is left.
    if enemy_id == "" or ally_id == "" then
        local victims, amounts = {}, {}
        if enemy_id ~= "" and _side_ok(enemy_id, player_key, "enemy") then
            table.insert(victims, enemy_id)
            amounts[enemy_id] = 4
        end
        if ally_id ~= "" and _side_ok(ally_id, player_key, "ally") then
            table.insert(victims, ally_id)
            amounts[ally_id] = 2
        end
        if #victims == 0 then
            return
        end
        Combat.apply_damage_seq(victims, function(tid)
            return amounts[tid]
        end, _spell_ctx, nil, resolver_done)
        return true
    end

    -- 🔴 SLOT 1 IS `enemies` (4 damage), SLOT 2 IS `allies` (2 damage) — the
    -- ORDER is the whole risk on this card, as the def's own header says: with
    -- no side check the array { ally, enemy } dealt 4 to YOUR unit and 2 to
    -- theirs, every unit alive, no message, full echo spent. That is the one
    -- this pair closes; the def header is amended to match.
    --
    -- Above `apply_damage_seq`, which is the only mutation.
    if not _side_ok(enemy_id, player_key, "enemy") then
        _refuse_side("Ravenous Swarm", enemy_id, "is not an enemy -- the 4 damage is dealt to a unit you do not own.")
        return
    end
    if not _side_ok(ally_id, player_key, "ally") then
        _refuse_side("Ravenous Swarm", ally_id, "is not your ally -- the 2 damage is dealt to a unit you own.")
        return
    end

    -- Enemy takes 4, ally takes 2, in that order. Sequenced so each unit's
    -- deferred Persist prompt resolves before the next is damaged.
    Combat.apply_damage_seq({ enemy_id, ally_id }, function(tid)
        return (tid == enemy_id) and 4 or 2
    end, _spell_ctx, nil, resolver_done)
    return true
end

-- Choice of Brutality: peek 2, keep 1, banish other, damage = banished echo cost
_resolvers["choice_of_brutality"] = function(_def, targets, player_key, resolver_done)
    local keep_card = targets[1]
    local enemy_id = targets[2]
    if not keep_card then
        return
    end

    local top2 = Phases._peek_top(player_key, 2)
    if #top2 == 0 then
        return
    end

    -- S35 Stage C: validate the keep against the re-peek BEFORE any removal.
    -- A scripted bogus keep used to fall through the loop below and banish
    -- BOTH peeked cards at full echo. Same guard shape as hunters_sense.
    local keep_in_window = false
    for _, c in ipairs(top2) do
        if c == keep_card then
            keep_in_window = true
            break
        end
    end
    if not keep_in_window then
        -- S193 (R-H2): names a looked-at card; the caster's line only.
        Spells.tell_seat(
            player_key,
            "[Choice of Brutality] "
                .. tostring(keep_card)
                .. " is not among the top "
                .. #top2
                .. " -- the deck is untouched.",
            _REFUSE_COLOR
        )
        return
    end

    -- S41 fix round (CA-47): the damage SIDE is read HERE, before the mirror,
    -- and the answer is carried to the tail. Ownership is "the side at dispatch"
    -- everywhere in this file (_side_ok's doc block), and the mirror is the
    -- first thing in this resolver that can take a frame -- re-reading it
    -- afterwards would make the refusal depend on a board the seat has had time
    -- to change, which is precisely the drift that note rules out.
    local side_ok = _side_ok(enemy_id, player_key, "enemy")

    -- S140: one latched terminal for the whole resolver (the look, then the
    -- keep / banish / damage tail below). See the CA-47 note in the body.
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

    -- S140 (owner ruling 2026-11-16): "Look at the top two cards" TRIGGERS
    -- ARK'S VISION, and "the card's own choice is made from what remains". The
    -- look fires HERE, at resolution, never in the walk (Rewrite Destiny's
    -- S135 note). A drawn card leaves ONE card: "Add one to your hand and
    -- banish the other" then has no other, so that card goes to the hand --
    -- the engine's existing one-card-window outcome (no banish, no damage),
    -- whichever of the two Ark's Vision drew. A non-spell reveal moves nothing
    -- (`replaces_window`: both cards are re-placed by this effect anyway).
    if not (Legacies and Legacies.fire_cards_peeked) then
        Spells._choice_of_brutality_apply(player_key, top2, keep_card, enemy_id, side_ok, finish)
        return true
    end
    Legacies.fire_cards_peeked(player_key, top2, "choice_of_brutality", function(payload)
        local ok = pcall(function()
            local window, keep =
                Spells._choice_of_brutality_after_look(player_key, top2, keep_card, payload.arks_vision)
            if window then
                Spells._choice_of_brutality_apply(player_key, window, keep, enemy_id, side_ok, finish)
            else
                finish()
            end
        end)
        if not ok then
            finish()
        end
    end, { replaces_window = true })
    return true
end

---S140: what is left for Choice of Brutality after Ark's Vision, and the keep
---over it. `rec` is the reveal (nil when nothing was revealed). Returns nil
---when nothing is left, or (with a refusal line) when the top of the deck is
---no longer the looked-at cards -- the deck is then left as it is.
---@param player_key string
---@param top string[] the looked-at cards, top first
---@param keep_card string the cast-time keep
---@param rec table|nil { index, name, drawn }
---@return string[]|nil window
---@return string|nil keep
function Spells._choice_of_brutality_after_look(player_key, top, keep_card, rec)
    local deck = State.players[player_key].deck
    local function stale()
        printToAll(
            "[Choice of Brutality] the top of the deck is no longer the cards looked at -- the deck is untouched.",
            _REFUSE_COLOR
        )
        return nil
    end
    if rec and rec.drawn then
        if #top == 1 then
            return nil -- the one card looked at is in hand: nothing to keep or banish
        end
        local left = top[(rec.index == 1) and 2 or 1]
        if deck[1] ~= left then
            return stale()
        end
        -- S193 (R-H2): `left` goes to a hidden hand; the caster's line only.
        Spells.tell_seat(
            player_key,
            "[Choice of Brutality] Ark's Vision drew "
                .. tostring(rec.name)
                .. " -- "
                .. tostring(left)
                .. ", the one card left, is added to your hand; nothing is banished and no damage is dealt.",
            { 0.8, 0.8, 1 }
        )
        return { left }, left
    end
    for i, c in ipairs(top) do
        if deck[i] ~= c then
            return stale()
        end
    end
    return top, keep_card
end

---S140: the S35/S41 body of the resolver, over a window of one or two cards
---(the top of the deck) and a keep in it. Ends in `finish` exactly once.
---@param player_key string
---@param top2 string[]
---@param keep_card string
---@param enemy_id string|nil
---@param side_ok boolean the damage side, read at dispatch
---@param finish fun()
function Spells._choice_of_brutality_apply(player_key, top2, keep_card, enemy_id, side_ok, finish)
    -- Remove top cards from deck
    for _ = 1, math.min(#top2, #State.players[player_key].deck) do
        table.remove(State.players[player_key].deck, 1)
    end

    -- Determine which is kept and which is banished
    local banished_card = nil
    local kept = false
    for _, c in ipairs(top2) do
        if c == keep_card and not kept then
            table.insert(State.players[player_key].hand, c)
            kept = true
        else
            banished_card = c
            -- S213: added unreported; the banish is reported below once the physical take confirms it (a banish the
            -- mirror pulls back reports nothing). One of the two `report = false` sites BS11 names.
            State.banish_cards(player_key, player_key, c, { report = false })
        end
    end

    -- 🔴 S41 / CA-47 -- EVERYTHING BELOW IS POST-MUTATION, so it all routes
    -- through ONE latched terminal. Before this, the resolver's only async arm
    -- was the damage; now the mirror is async too, and there are six ways out
    -- (1-card window, mirror threw, banish refused, side refused, nothing to
    -- damage, damage done). `resolver_done` already latches itself with
    -- `tail_fired`, but the local latch is what this file keeps at every such
    -- site (trample_through's `tail_ran`, play_spell's `post_ran`) because the
    -- terminal is reachable from INSIDE the mirror's own pcall around the take:
    -- a throw downstream is swallowed there and can re-advance the caller.
    -- S140: `finish` is that latch, built by the resolver and passed in.

    -- A 1-card window: the validated keep IS that card (kept above), so
    -- there is nothing banished and nobody to damage. The old `if not kept`
    -- hand-insert here was reachable only by the bogus-keep path the guard
    -- above now refuses -- and it double-filed the card (banish AND hand).
    --
    -- The card still has to LEAVE THE BOX, which is why this arm mirrors rather
    -- than returning: one hand take, no shuffle, no keep/banish pairing. There
    -- is no body between the report and the terminal here, so `finish` is the
    -- on_done directly -- the pcall the two-card arm wraps its body in has
    -- nothing to protect on this one.
    if #top2 == 1 then
        local ok_mirror = pcall(Phases.mirror_deck_takes_no_shuffle, player_key, {
            { name = keep_card, dest = "hand" },
        }, finish)
        if not ok_mirror then
            finish()
        end
        return true
    end

    ---What happens once the two cards have (or have not) really moved.
    ---@param res table `{ keep = boolean, banish = boolean }` from the mirror
    local function after_mirror(res)
        res = res or {}

        -- 🔴 THE DAMAGE GATES ON THE BANISH, AND ONLY ON THE BANISH (user
        -- ruling, 2026-09-14). The damage IS the banished card's echo cost, so a
        -- banish the mirror could not perform -- it has already pulled the card
        -- back out of `.banish` and put it on top of the deck -- leaves nothing
        -- to measure. Checked ahead of the side refusal on purpose: with no
        -- banish there is no damage clause left for a wrong-sided target to be
        -- refused FROM, and printing "is not an enemy" as well would blame the
        -- seat for an engine fault.
        if not res.banish then -- banish-census: not a pile (the mirror's answer)
            printToAll(
                "[Choice of Brutality] the banish could not be completed -- '"
                    .. tostring(banished_card)
                    .. "' has been put back in your deck, no damage is dealt, the echo is spent.",
                _REFUSE_COLOR
            )
            finish()
            return
        end

        -- A failed KEEP is the other half of the same ruling, and it does NOT
        -- stop the damage: the banish happened, so the cost is real. The mirror
        -- has already repaired the card to the top and pulled it out of hand;
        -- this says so, because otherwise a card the seat watched itself keep
        -- simply is not there.
        --
        -- S213: the banish stood (the mirror confirmed it), so it is reported here, once; a banish the mirror
        -- pulled back (above) reports nothing.
        Spells.note_banished(
            player_key,
            banished_card,
            { owner = player_key, from = "deck", source = "Choice of Brutality" }
        )
        --
        -- 🔴 IT SPEAKS ONLY FOR THE KEEP. It used to end "...and the damage is
        -- dealt", which is a promise about a clause two gates further down: the
        -- side refusal below can still cancel the damage, and the seat then read
        -- two contradictory lines in one resolution. Each clause reports itself.
        if not res.keep then
            -- S193 (R-H2): names the kept (hidden) card; the caster's line only.
            Spells.tell_seat(
                player_key,
                "[Choice of Brutality] could not pull '"
                    .. tostring(keep_card)
                    .. "' out of "
                    .. tostring(player_key)
                    .. "'s deck -- it has been put back on top; the banish stands.",
                _REFUSE_COLOR
            )
        end

        -- S35 fix round (ADJ-4): the damage SIDE, mirrored from slot 2's
        -- filter="enemies" -- per-clause, the Deadly Bargain deploy-clause shape:
        -- the keep and the banish above are already legally resolved, so only the
        -- damage tail is refused. A scripted own-unit target used to take (and
        -- could be DEFEATED by) the banished card's cost. _side_ok passes nil, ""
        -- and absent ids, so the existing no-enemy degrade path is untouched.
        if not side_ok then
            _refuse_side(
                "Choice of Brutality",
                enemy_id,
                "is not an enemy -- the banished card's cost is dealt to a unit you do not own."
            )
            finish()
            return
        end

        -- Deal damage = banished card's echo cost. Damage is the last step, after
        -- all deck manipulation -- logical above, physical in the mirror.
        if banished_card and enemy_id and State.units[enemy_id] then
            -- S78 F2 (LD-d): the PRINTED cost as a number -- a banished
            -- Liastrum Decimation ("X") deals 0 instead of throwing on `> 0`.
            local damage = Config.printed_echo_cost(banished_card)
            if damage > 0 then
                Combat.apply_damage_seq({ enemy_id }, damage, _spell_ctx, nil, finish)
                return
            end
        end
        finish()
    end

    -- 🔴 `return true` ON BOTH MIRROR ARMS, AND IT IS LOAD-BEARING. The
    -- dispatcher reads the return value as "who owns resolver_done"
    -- (_resolvers' type annotation): anything but `true` means the resolver
    -- finished synchronously and `Spells.play_spell` runs the spell tail itself
    -- -- which would discard the Choice of Brutality card, fire
    -- on_spell_resolved and re-prompt the seat while the two deck takes are
    -- still in flight. (S140: the resolver returns that `true` itself now,
    -- around the look; this function's own return is not read.)
    --
    -- Both the CALL and the BODY of on_done are pcall'd, for two different
    -- reasons. The call: `mirror_deck_keep_and_banish` promises never to throw,
    -- and if that promise ever breaks the cast must not freeze with the
    -- ResolutionStack still pushed. The body: it runs INSIDE the mirror's own
    -- pcall around the take, so a throw there is swallowed by the mirror and
    -- `finish` would never be reached -- the exact hazard Echo of Sarstan's
    -- guarded on_done documents (effects/spells_swift.lua).
    local ok_mirror = pcall(
        Phases.mirror_deck_keep_and_banish,
        player_key,
        top2,
        keep_card,
        banished_card,
        function(res)
            local ok_body = pcall(after_mirror, res)
            if not ok_body then
                finish()
            end
        end
    )
    if not ok_mirror then
        finish()
    end
    return true
end

-- =========================================================
-- Phase 2F-3 Batch 2: Deployment Channel resolvers
-- =========================================================

-- Dimension Breach: deploy unit from hand at any position, pay unit's echo
_resolvers["dimension_breach"] = function(_def, targets, player_key)
    local card_name = targets[1]
    local position = targets[2]
    if not card_name or not position then
        return
    end

    -- S62 (register B-17): the deployed base must be fully on the battlefield.
    -- Mirrors the slot's position_filter (the seat was refused before the
    -- echo); a scripted point lands here and is told why. Before any charge.
    if not Movement.base_in_bounds(position, Spells._unclaimed_base_radius()) then
        if printToAll then
            printToAll("Dimension Breach: that point is not fully on the battlefield", _REFUSE_COLOR)
        end
        return
    end
    local obstacle = Movement.base_obstacle_reason(position, Spells._unclaimed_base_radius())
    if obstacle then
        if printToAll then
            printToAll("Dimension Breach: that point " .. obstacle, _REFUSE_COLOR)
        end
        return
    end

    -- Validate in hand -- or, S103, the caster's Seeker in the Seeker zone.
    local source, found_idx = _locate_played_unit(player_key, card_name)
    if not source then
        return
    end

    -- Validate is unit
    local card = CARD_DB and CARD_DB[card_name]
    if not card or (card.card_type ~= "unit" and card.card_type ~= "seeker") then
        return
    end

    -- Deduct unit's echo cost
    local unit_cost = card.echo_cost or 0
    if State.players[player_key].echo < unit_cost then
        return
    end
    State.players[player_key].echo = State.players[player_key].echo - unit_cost

    -- Remove from hand (a Seeker from the zone has no hand entry: it stays
    -- tracked by `seeker_card`, as Bridge.stage_unit leaves it).
    if found_idx then
        table.remove(State.players[player_key].hand, found_idx)
    end

    -- Deploy. card_source = "hand": the physical card is still sitting in the
    -- caster's TTS hand zone -- the removal above was the LOGICAL list only.
    -- "seeker_zone": the Seeker card at its zone slot.
    -- S180: the model the seat dragged there, when it did
    -- (Spells.take_unit_handoff), is the one claimed, in place.
    Spells._deploy_unit(player_key, card_name, position, {
        card_source = source,
        preferred_standee = Spells.take_unit_handoff(player_key, card_name, "Dimension Breach"),
    })
end

---Is `dest` a legal Answer the Call deploy point for a reinforcement to
---`ally_id`? THE one rule for both doors -- the def's position_filter (the
---seat's drag) and the resolver (a scripted array) -- so the picker can never
---offer what the resolver refuses, nor the reverse.
---
---Two clauses, in order:
---  1. Within Config.REINFORCEMENT_RANGE of the ally, RIM-TO-RIM (S58, audit
---     CA-21): Movement.is_within_position's two-sided form, both bases off.
---  2. Not overlapping any unit's or husk's base (register D-13, this card):
---     Bridge.worst_overlap with the same summoned base. There is no standee
---     in hand to nudge, so an overlap is refused by the obstacle's CARD NAME
---     (the _refuse_side convention -- never a raw id) rather than clamped.
---     Without Bridge (a spec that never loads it) this clause is skipped;
---     clause 1 still runs, with the ally's base at 0 (stricter, never
---     looser -- rim_distance_position's headless convention).
---
---THE SUMMONED UNIT HAS NO STANDEE YET (Spells._deploy_unit claims one
---asynchronously, after the resolver), so its base is ESTIMATED from the
---ally's own live standee -- every standee on this table is the same model
---family, measured ~1.15" (driving_the_game §4; 0.75" is bridge.lua's
---no-standee fallback and the mock's answer). S58 review lens A/B: a fixed
---0.75" here let the accepted band begin 0.4" INSIDE the ally's real base and
---refused 0.4" of legal rim on the far side; bridge.lua (S30 F2) already rules
---that nothing may quietly substitute 0.75" for a measurable radius.
---
---The reason is a predicate phrase ("is not within ...", "overlaps ..."),
---so each door prefixes its own subject.
---@param ally_id string
---@param dest table {x,y,z} or {x=,y=,z=}
---@return boolean ok
---@return string|nil why
function Spells._answer_the_call_point_ok(ally_id, dest)
    local ally = State.units[ally_id]
    if not ally then
        return false, "has no ally to reinforce -- the ally is gone"
    end
    local summoned_radius = Movement.base_radius_of(ally)
    if not Movement.is_within_position(ally_id, dest, Config.REINFORCEMENT_RANGE, summoned_radius) then
        return false, "is not within reinforcement range of the ally"
    end
    -- S61 (CA-1): the summoned base must be fully on the battlefield --
    -- Movement.validate_reinforcement's bounds clause, which this door does
    -- not call (its anchor is an ENGAGED ally). The generic position slot
    -- only tests the CENTRE +/- the tolerance.
    if Movement.base_in_bounds and not Movement.base_in_bounds(dest, summoned_radius) then
        return false, "is not fully on the battlefield"
    end
    -- S113: nor into an obstacle (Movement.base_obstacle_reason).
    local terrain_why = Movement.base_obstacle_reason and Movement.base_obstacle_reason(dest, summoned_radius)
    if terrain_why then
        return false, terrain_why
    end
    if Bridge and Bridge.worst_overlap then
        local obstacle, _, _, obstacle_id = Bridge.worst_overlap(dest, summoned_radius, nil)
        if obstacle then
            local blocker = State.units[obstacle_id]
            local shown = (blocker and blocker.card_name) or (State.husks and State.husks[obstacle_id] and "a husk")
            return false, "overlaps " .. tostring(shown or obstacle_id) .. "'s base"
        end
    end
    return true
end

---S103: rim gaps (inches) and bearings the nearby-deploy search tries, nearest
---first. Unit vectors, not cos/sin calls, so the list is bit-identical on every
---host; +x first. One table, not file-scope locals: the build shares one chunk
---and one local budget.
Spells.NEARBY_DEPLOY = {
    RIM_GAPS = { 0.25, 0.5, 0.75, 1.0 },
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

---S103: the nearest legal point to deploy a unit "nearby" `ally_id` when the
---card asks for no point (Duplicate). Deterministic: rim gaps nearest first,
---then the bearings in order, the first candidate that passes
---Spells._answer_the_call_point_ok -- the one nearby-deploy rule (within
---Config.REINFORCEMENT_RANGE = 1" rim-to-rim, fully on the battlefield,
---overlapping no unit or husk), with the arriving base estimated from the
---ally's own (for Duplicate the SAME card, so the same model). nil when every
---candidate is refused: the caller must deploy nothing.
---@param ally_id string
---@return table|nil point {x, y, z}
function Spells._nearby_deploy_point(ally_id)
    local ally = State.units[ally_id]
    if not ally then
        return nil
    end
    local ax, ay, az = Movement.xyz(ally.position)
    if not ax then
        return nil
    end
    local r = Movement.base_radius_of(ally)
    for _, gap in ipairs(Spells.NEARBY_DEPLOY.RIM_GAPS) do
        if gap <= Config.REINFORCEMENT_RANGE then
            local d = Movement.to_tts(2 * r + gap)
            for _, b in ipairs(Spells.NEARBY_DEPLOY.BEARINGS) do
                local p = { ax + b[1] * d, ay or 1, az + b[2] * d }
                if Spells._answer_the_call_point_ok(ally_id, p) then
                    return p
                end
            end
        end
    end
    return nil
end

---S271 fix round: a SOUND proof that no point Spells._answer_the_call_point_ok
---accepts exists beside `ally_id` -- true only when certain. Every accepted
---point lies within reinforcement range of the ally (centres at most its radius
---+ the new base's + REINFORCEMENT_RANGE + 0.001 apart) and off every unit's
---base (the ally's included); bounds, terrain and husks only refuse more, so
---they are left out. Checked on a grid of pitch Spells.RUSH_PROOF_PITCH with
---Lipschitz margins (a point that could be free is within h of a sample that
---passes the loosened tests), so the grid never makes the proof wrongly succeed.
---@param ally_id string
---@return boolean
function Spells._atc_no_room(ally_id)
    local ally = State.units[ally_id]
    if not ally then
        return false
    end
    local cx, _, cz = Movement.xyz(ally.position)
    if not cx then
        return false
    end
    local rs = Movement.to_tts(Movement.base_radius_of(ally))
    local reach = rs + rs + Movement.to_tts(Config.REINFORCEMENT_RANGE + 0.001)
    local h = Movement.to_tts(Spells.RUSH_PROOF_PITCH)
    local near = {}
    for _, u in pairs(State.units) do
        local ux, _, uz = Movement.xyz(u.position)
        if ux then
            local ru = Movement.to_tts(Movement.base_radius_of(u))
            if math.sqrt((ux - cx) ^ 2 + (uz - cz) ^ 2) < reach + h + ru + rs then
                table.insert(near, { x = ux, z = uz, r = ru })
            end
        end
    end
    -- S271 fix round 2: at most Spells.RUSH_PROOF_CELLS samples a side (a big
    -- base takes a coarser pitch; the margins grow with it, so the proof only
    -- fails more often, never wrongly).
    h = math.max(h, 2 * (reach + h) / Spells.RUSH_PROOF_CELLS)
    local lim = reach + h
    local samples = 0
    Spells._proof_samples = 0
    local x = cx - lim
    while x <= cx + lim do
        local z = cz - lim
        while z <= cz + lim do
            samples = samples + 1
            Spells._proof_samples = samples
            if math.sqrt((x - cx) ^ 2 + (z - cz) ^ 2) <= lim then
                local free = true
                for _, v in ipairs(near) do
                    if math.sqrt((x - v.x) ^ 2 + (z - v.z) ^ 2) < v.r + rs - h then
                        free = false
                        break
                    end
                end
                if free then
                    return false
                end
            end
            z = z + h
        end
        x = x + h
    end
    return true
end

---S271: Rush of Salvation's slot-2 test -- is `dest` a legal landing point for
---`absorber_id` against `trigger_context`'s CURRENT defender? The position
---filter calls it per drop, slot 1 searches with it (Spells._rush_landing_point),
---and the resolver mirrors it clause for clause. PURE.
---@param absorber_id string|nil
---@param dest table
---@param trigger_context table
---@return boolean ok
---@return string|nil why
---@param probe? boolean S271 fix round: slot 1's cheap probe -- validate_move
---  with `no_search` (the curve search skipped: an unsearched refusal is not a
---  verdict, so the probe only ever ACCEPTS on it).
function Spells._rush_point_ok(absorber_id, dest, trigger_context, probe)
    local absorber = absorber_id and State.units[absorber_id]
    if not absorber then
        return false, "Rush of Salvation: the ally is no longer on the battlefield"
    end
    -- S55 fix round #8: the CURRENT defender (see slot 1).
    local defender_id = trigger_context and (trigger_context.new_target_id or trigger_context.target_id)
    if not defender_id or not State.units[defender_id] then
        return false, "Rush of Salvation: the defender is no longer on the battlefield"
    end
    -- Resolver clause 1: centre displacement <= 2xSPD, both
    -- sides in TTS units. The logical position is still
    -- PRE-drag at filter time, so both measure the same
    -- origin.
    local max_distance = Movement.to_tts(Combat.effective_stat(absorber_id, "spd") * 2)
    if Movement.distance(absorber.position, dest) > max_distance then
        return false, "Rush of Salvation: that is farther than twice the ally's SPD"
    end
    -- Resolver clause 2: finish NEARBY the defender,
    -- rim-to-rim -- two-sided, the absorber's radius via
    -- extra_radius (omitting it is how the card was once
    -- unplayable at every legal drop; see the resolver).
    local absorber_radius = Movement.base_radius_of(absorber)
    if not Movement.is_within_position(defender_id, dest, Config.ENGAGEMENT_RANGE, absorber_radius) then
        return false, "Rush of Salvation: the ally must finish nearby the defender"
    end
    -- Resolver clause 3 (S35 4c): "perform a MOVE" means the
    -- run is move-legal, not teleport-with-a-cap -- tall
    -- terrain blocks a path segment's line, models/husks AND
    -- terrain regions block its swept base (S60, CA-16: a
    -- walker cannot thread a gap narrower than its base; since
    -- S80 a blocked chord may be answered by a curve, judged
    -- segment by segment),
    -- the destination must not overlap an obstacle or (for
    -- a flyer) a model, the base must end fully on the
    -- battlefield (S61, CA-1), and Flying bypasses the PATH
    -- only (S60, CA-19) -- all composed inside
    -- Movement.validate_move, with `max_inches` replacing
    -- only the SPD bound (the 2xSPD clause above bounds the
    -- chord; `max_inches` bounds a curve's length). Mirrored
    -- clause-for-clause with the resolver so
    -- a bad drop RE-PROMPTS instead of casting-then-silently-
    -- failing.
    local mv = Movement.validate_move(absorber_id, dest, {
        max_inches = Combat.effective_stat(absorber_id, "spd") * 2,
        no_search = probe == true or nil,
    })
    if not mv.valid then
        return false, "Rush of Salvation: that is not a legal move (" .. (mv.reason or "blocked") .. ")"
    end
    return true
end

---S271: a landing point slot 2's test accepts for `absorber_id`, found by a
---CHEAP sample -- a fast ACCEPT for slot 1, never a refusal. The line toward the
---absorber (at the edge of "nearby" and mid-way), then the eight
---Spells.NEARBY_DEPLOY bearings at Spells.RUSH_SEARCH_GAPS, nearest the absorber
---first, each tested by Spells._rush_point_ok in probe mode (no curve search),
---at most 10 tests. nil: none found (which proves nothing).
---No memo (S271 fix round): the probe is bounded and cheap.
---@param absorber_id string
---@param trigger_context table|nil
---@return table|nil point
function Spells._rush_landing_point(absorber_id, trigger_context)
    local defender_id = trigger_context and (trigger_context.new_target_id or trigger_context.target_id)
    local du = defender_id and State.units[defender_id]
    local au = State.units[absorber_id]
    if not du or not au then
        return nil
    end
    local dx, dy, dz = Movement.xyz(du.position)
    local ax, _, az = Movement.xyz(au.position)
    if not dx or not ax then
        return nil
    end
    -- The defender's radius as the nearby clause reads it (0 without Bridge:
    -- Movement.rim_distance_position's rule -- slot 1's reach test reads it so too).
    local rd, ra = Movement.base_radius_of(du, 0), Movement.base_radius_of(au)
    local reach = Movement.to_tts(Combat.effective_stat(absorber_id, "spd") * 2)
    local pts = {}
    local function add(ux, uz, gap, k)
        local d = Movement.to_tts(rd + ra + gap)
        local p = { dx + ux * d, dy or 1, dz + uz * d }
        local ex, ez = p[1] - ax, p[3] - az
        local far = math.sqrt(ex * ex + ez * ez)
        if far <= reach then
            table.insert(pts, { p = p, far = far, k = k })
        end
    end
    local tx, tz = ax - dx, az - dz
    local tl = math.sqrt(tx * tx + tz * tz)
    if tl > 1e-6 then
        add(tx / tl, tz / tl, Config.ENGAGEMENT_RANGE, 1)
        add(tx / tl, tz / tl, 0.5, 2)
    end
    for gi, gap in ipairs(Spells.RUSH_SEARCH_GAPS) do
        if gap <= Config.ENGAGEMENT_RANGE then
            for bi, b in ipairs(Spells.NEARBY_DEPLOY.BEARINGS) do
                add(b[1], b[2], gap, gi * 100 + bi)
            end
        end
    end
    table.sort(pts, function(a, b)
        if a.far ~= b.far then
            return a.far < b.far
        end
        return a.k < b.k
    end)
    for _, c in ipairs(pts) do
        if Spells._rush_point_ok(absorber_id, c.p, trigger_context, true) then
            return c.p
        end
    end
    return nil
end

---S271: the rim gaps (inches) slot 1's sample tries on the eight bearings.
Spells.RUSH_SEARCH_GAPS = { 0.5 }
---S271 fix round: the work bound of slot 1's sample is STRUCTURAL -- at most 2
---line points + 8 bearings x #RUSH_SEARCH_GAPS = 10 Movement.validate_move
---calls per ally per probe, each with `no_search` (no curve search: the chord,
---the landing and the bounds only), so a probe can never stall the window.
---S271 fix round: the sample pitch (inches) of Spells._rush_enclosed's proof.
Spells.RUSH_PROOF_PITCH = 0.1
---S271 fix round 2: how many grid samples the last Rush / Answer the Call
---proof visited (read by the specs that pin the work bound).
Spells._proof_samples = 0
---S271 fix round 2: the grid's samples a side, at most (the work bound: at most
---(CELLS + 3)^2 samples per proof, each O(ring size)); a wider ring takes a
---coarser pitch, which only makes the proof fail more often, never wrongly.
Spells.RUSH_PROOF_CELLS = 40

---S271 fix round: a SOUND proof that `absorber_id` has no legal Rush landing
---point against `defender_id` -- true only when certain, false whenever unsure:
---  * the absorber walks (Flying passes over models: no proof);
---  * the units whose bases come within its base's DIAMETER of it, taken in
---    angle order round it, close a ring: every angular step under 180 deg (so
---    the ring of centres encloses it) and every two neighbours' rims closer
---    than its diameter less 0.01" (a base cannot pass between them, nor over
---    a centre-to-centre segment without overlapping one of the two);
---  * the defender's centre lies outside that ring, and no point the
---    absorber's centre can occupy inside it (off every ring base) is nearby
---    the defender (rims within ENGAGEMENT_RANGE + 0.01", the larger of the
---    defender's two radius reads) -- checked on a grid of pitch
---    Spells.RUSH_PROOF_PITCH with Lipschitz margins, so the grid only ever
---    makes the proof fail, never wrongly succeed.
---Terrain and husks only block MORE, so leaving them out keeps it sound.
---@param absorber_id string
---@param defender_id string|nil
---@return boolean
function Spells._rush_enclosed(absorber_id, defender_id)
    local au = State.units[absorber_id]
    local du = defender_id and State.units[defender_id]
    if not au or not du then
        return false
    end
    if Movement.is_flying and Movement.is_flying(absorber_id) then
        return false
    end
    local cx, _, cz = Movement.xyz(au.position)
    local qx, _, qz = Movement.xyz(du.position)
    if not cx or not qx then
        return false
    end
    local r = Movement.to_tts(Movement.base_radius_of(au))
    local atan2 = math.atan2 or math.atan
    local ring = {}
    for uid, u in pairs(State.units) do
        if uid ~= absorber_id then
            local ux, _, uz = Movement.xyz(u.position)
            if ux then
                local ru = Movement.to_tts(Movement.base_radius_of(u))
                local d = math.sqrt((ux - cx) ^ 2 + (uz - cz) ^ 2)
                -- S271 fix round 2: a mover that STARTS overlapping a base may
                -- move away from it (movement.lua's S108 rule, and its
                -- very-short-move shortcut skips the sweep): no proof then.
                if d < ru + r + Movement.to_tts(0.01) then
                    return false
                end
                if d - ru - r < 2 * r then
                    table.insert(ring, { x = ux, z = uz, r = ru, a = atan2(uz - cz, ux - cx) })
                end
            end
        end
    end
    local n = #ring
    Spells._proof_samples = 0
    if n < 3 then
        return false
    end
    table.sort(ring, function(a, b)
        return a.a < b.a
    end)
    local margin = Movement.to_tts(0.01)
    for i = 1, n do
        local a, b = ring[i], ring[(i % n) + 1]
        local step = b.a - a.a
        if i == n then
            step = step + 2 * math.pi
        end
        if step >= math.pi - 1e-9 then
            return false
        end
        local ab = math.sqrt((b.x - a.x) ^ 2 + (b.z - a.z) ^ 2)
        if ab >= a.r + b.r + 2 * r - margin then
            return false
        end
    end
    -- The defender outside the ring (ray cast) and far from every edge.
    local inside = false
    local j = n
    for i = 1, n do
        local a, b = ring[i], ring[j]
        if ((a.z > qz) ~= (b.z > qz)) and (qx < (b.x - a.x) * (qz - a.z) / (b.z - a.z) + a.x) then
            inside = not inside
        end
        j = i
    end
    if inside then
        return false
    end
    -- Every point the absorber's CENTRE can occupy lies inside the ring and at
    -- least (its radius + theirs) from every ring centre. Sampled on a grid of
    -- pitch h with Lipschitz margins (each such point is within h of a sample
    -- that passes the loosened tests below), so "no sample is nearby" proves
    -- "no point is".
    local rd = math.max(Movement.base_radius_of(du), Movement.base_radius_of(du, 0))
    local need = Movement.to_tts(rd + Movement.base_radius_of(au) + Config.ENGAGEMENT_RANGE + 0.01)
    local bx0, bx1, bz0, bz1 = math.huge, -math.huge, math.huge, -math.huge
    for _, v in ipairs(ring) do
        bx0, bx1 = math.min(bx0, v.x), math.max(bx1, v.x)
        bz0, bz1 = math.min(bz0, v.z), math.max(bz1, v.z)
    end
    -- The grid: at most Spells.RUSH_PROOF_CELLS samples a side (the pitch grows
    -- on a wide ring -- the margins grow with it, so the proof only weakens).
    local h =
        math.max(Movement.to_tts(Spells.RUSH_PROOF_PITCH), math.max(bx1 - bx0, bz1 - bz0) / Spells.RUSH_PROOF_CELLS)
    local function seg_dist(px, pz, a, b)
        local ex, ez = b.x - a.x, b.z - a.z
        local len2 = ex * ex + ez * ez
        local t = 0
        if len2 > 0 then
            t = math.max(0, math.min(1, ((px - a.x) * ex + (pz - a.z) * ez) / len2))
        end
        local sx, sz = a.x + t * ex, a.z + t * ez
        return math.sqrt((px - sx) ^ 2 + (pz - sz) ^ 2)
    end
    local function in_ring(px, pz)
        local ins = false
        local k = n
        for i = 1, n do
            local a, b = ring[i], ring[k]
            if ((a.z > pz) ~= (b.z > pz)) and (px < (b.x - a.x) * (pz - a.z) / (b.z - a.z) + a.x) then
                ins = not ins
            end
            k = i
        end
        if ins then
            return true
        end
        for i = 1, n do
            if seg_dist(px, pz, ring[i], ring[(i % n) + 1]) <= h then
                return true
            end
        end
        return false
    end
    local minx, maxx, minz, maxz = math.huge, -math.huge, math.huge, -math.huge
    for _, v in ipairs(ring) do
        minx, maxx = math.min(minx, v.x), math.max(maxx, v.x)
        minz, maxz = math.min(minz, v.z), math.max(maxz, v.z)
    end
    local samples = 0
    local x = minx - h
    while x <= maxx + h do
        local z = minz - h
        while z <= maxz + h do
            samples = samples + 1
            Spells._proof_samples = samples
            local free = true
            for _, v in ipairs(ring) do
                if math.sqrt((x - v.x) ^ 2 + (z - v.z) ^ 2) < v.r + r - h then
                    free = false
                    break
                end
            end
            if free and in_ring(x, z) and math.sqrt((x - qx) ^ 2 + (z - qz) ^ 2) - h <= need then
                return false
            end
            z = z + h
        end
        x = x + h
    end
    return true
end

-- =========================================================
-- S179 / S180: the own-standee drag of a unit put onto the board
-- =========================================================
--
-- Three spells put a unit from a hand onto the board at a point a seat
-- chooses: Answer the Call (slot 3, anchored on the engaged ally), Dimension
-- Breach (slot 2, anywhere) and Mind Harvest (slot 2, anywhere -- answered by
-- the OPPONENT, the hand's owner, who must deploy it). A HUMAN answering seat
-- drags the NEW unit's own idle model out of ITS tray (main.lua's door), and
-- on an accepted drop that model stays put and becomes the unit. The slot
-- names the card's slot with `drag_unit_slot`; everything below is shared.
--
-- Two plain-data records, both on Spells -- which the agent snapshot never
-- ships (lua/agent_snapshot.lua SN.ROOTS lists two other Spells fields only):
-- the card a seat chose from a hand is hidden from the other seat until the
-- spell resolves, and these name it.
--
--   Spells._unit_drag     while the slot's prompt is up:
--     { pk (the answering seat = the tray the model comes from = the new
--       unit's owner), caster (the casting seat), spell, card_name (the unit),
--       ally_id (Answer the Call's anchor: the ring; nil for a free slot),
--       standee_guid (an idle model found at raise, or nil), marker (Answer
--       the Call's fallback target marker, or nil), dropped_guid (set by the
--       door just before it resolves) }
--   Spells._unit_handoff  from an accepted drop until the resolver claims the
--     model, or the cast ends without it:
--     { pk (the CASTER: the cast's settles key on it), owner (the new unit's
--       owner: the resolver's take keys on it), spell, card_name, guid }
--
-- Armed for a HUMAN answering seat only (never State.is_bot -- the bot and the
-- agent answer by point -- and never under an auto-resolver): every other
-- answerer gets the slot exactly as before. A FREE slot with no idle model of
-- the card arms nothing at all (the engine's target marker, exactly as
-- before); Answer the Call's fallback marker lives on the record, its ring
-- stays up.

Spells._unit_drag = nil
Spells._unit_handoff = nil

---Arm the own-standee drag for a unit-deploy position prompt about to be
---raised: find an idle model of `card_name` in `pk`'s tray (else, for an
---anchored slot, spawn the target marker as the handle), and show the green
---ring round the ally when there is one. Returns the record, or nil when
---nothing is armed (a bot seat, an auto-resolver, no card, or a free slot with
---no idle model). Never throws.
---@param pk string the answering seat (its tray; the new unit's owner)
---@param card_name string|nil the unit the spell deploys (the card slot's answer)
---@param ally_id string|nil Answer the Call's engaged ally (the ring); nil for a free slot
---@param opts table|nil { caster = <casting seat, default pk>, spell = <spell name> }
---@return table|nil record
function Spells.arm_unit_drag(pk, card_name, ally_id, opts)
    opts = type(opts) == "table" and opts or {}
    -- S179 fix round (P-A 2): a record an earlier prompt never closed, and a
    -- hand-off an earlier cast never settled, are settled first -- a model is
    -- never left on the board because a newer drag overwrote its record. (No-op
    -- in a bot game: neither record is ever written there.)
    if Spells._unit_drag then
        Spells.disarm_unit_drag(false)
    end
    if Spells._unit_handoff then
        local h = Spells._unit_handoff
        Spells.settle_unit_handoff(h.pk, h.spell)
    end
    Spells._unit_drag = nil
    if type(card_name) ~= "string" or card_name == "" then
        return nil
    end
    if State._decision_auto_resolver or (State.is_bot and State.is_bot(pk)) then
        return nil
    end
    local rd = {
        pk = pk,
        caster = opts.caster or pk,
        spell = opts.spell,
        card_name = card_name,
        ally_id = ally_id,
    }
    pcall(function()
        rd.standee_guid = Bridge and Bridge.idle_standee_for and Bridge.idle_standee_for(card_name, pk) or nil
    end)
    if not rd.standee_guid then
        -- S180: a FREE slot already has the engine's own handle (its target
        -- marker): with no idle model it keeps that, exactly as before.
        if not ally_id then
            return nil
        end
        if Phases and Phases._spawn_target_marker then
            local ok, marker = pcall(Phases._spawn_target_marker, pk)
            rd.marker = ok and marker or nil
        end
    end
    Spells._unit_drag = rd
    if ally_id and Bridge and Bridge.show_reinforcement_ring then
        pcall(Bridge.show_reinforcement_ring, ally_id)
    end
    return rd
end

---The armed drag record when it belongs to decision `d`, else nil. Read by
---the drop door and the HUD. S179 fix round (P-C): matched by IDENTITY -- the
---raise stores the decision table it hands State.set_pending_decision in
---`rd.decision` -- never by look-alike keys, so another position prompt of the
---same seat can never inherit a record whose prompt went away without an exit.
---@param d table|nil
---@return table|nil
function Spells.unit_drag(d)
    local rd = Spells._unit_drag
    local box = rd and rd.decision
    if type(d) ~= "table" or type(box) ~= "table" or rawget(box, "d") ~= d then
        return nil
    end
    return rd
end

---Bind the armed record to the decision table about to be raised (P-C).
---🔴 THE REFERENCE IS BOXED IN A TABLE WITH A METATABLE. The agent snapshot's
---function index walks every module's plain tables to NAME functions, and it
---does not descend into a table with a metatable (agent_snapshot.lua
---fn_index_job). Held plainly, Spells._unit_drag.decision would make it name
---the live decision's callback and on_refused after a path of game DATA
---("Spells._unit_drag.decision.callback") and ship that path in a capture -- a
---name the far side cannot find again. Boxed, they stay the closures they
---always were.
---@param decision table
function Spells.bind_unit_drag_decision(decision)
    local rd = Spells._unit_drag
    if rd and type(decision) == "table" then
        rd.decision = setmetatable({ d = decision }, {})
    end
end

---S179 fix round (P-A 1): THE settle every cast door reaches. A hand-off still
---open when the next action menu is raised (Phases._prompt_action), the
---activation ends (Actions.end_activation) or the phase changes
---(Phases.advance) belongs to a cast that ended without its resolver claiming
---the model -- Runefold's Catalyst decline or can_play_runefold refusal,
---Liastrum Transmuter's play_it decline, Spell Recall's direct resolver call
---refusing, _action_spell's own refusals -- so the model goes home. Not while
---the spell's own resolution frame is open (the counter-spell window, a Spell
---Immunity prompt): that cast is still under way and its post_resolved settles
---it. The frame is the CASTER's (h.pk), also for Mind Harvest, whose model is
---the opponent's. Never throws.
function Spells.settle_open_unit_handoff()
    local h = Spells._unit_handoff
    if not h then
        return
    end
    local stack = ResolutionStack and ResolutionStack._stack
    for _, f in ipairs(type(stack) == "table" and stack or {}) do
        local c = type(f) == "table" and f.context or nil
        if type(f) == "table" and f.source_id == h.spell and type(c) == "table" and c.player_key == h.pk then
            return
        end
    end
    pcall(Spells.settle_unit_handoff, h.pk, h.spell)
end

---S179 fix round (P-B): the chat line for a drag the point rule refused as out
---of range, in the HUD sentence's own words. The rule (and so context.check's
---reason, which the bot and the agent read) is unchanged; only the line the
---seat reads differs. The chosen unit is never named: chat is public and the
---card is still a hidden hand card. nil for any other refusal (the rule's own
---reason is then printed, e.g. "overlaps <ally>'s base").
---@param spell_name string
---@param ally_id string
---@param reason string|nil the rule's refusal
---@return string|nil line
function Spells.reinforcement_refusal_line(spell_name, ally_id, reason)
    if type(reason) ~= "string" or not reason:find("not within reinforcement range", 1, true) then
        return nil
    end
    local ally = State.units and State.units[ally_id]
    local who = (ally and ally.card_name) or "the ally"
    return tostring(spell_name) .. ": the new unit's base must reach inside the green ring around " .. who .. "."
end

---Disarm the drag record on an exit of its prompt. `accepted`: the destination
---was taken -- a model the door saw dropped is handed off to the resolver
---(Spells._unit_handoff, tagged on the model for the reload sweep) and stays
---where it was dropped. Otherwise a dropped model goes home to its tray slot.
---Either way the marker is destroyed, the ring hidden and the record cleared.
---Never throws.
---@param accepted boolean|nil
---@param spell_name string|nil the spell (the hand-off's key); default the record's
---@param only table|nil S180: disarm only when the armed record IS this one -- a
---       prompt's own exit never takes down a newer prompt's record (the free
---       fork passes the record it armed; nil = whatever is armed, as in S179)
function Spells.disarm_unit_drag(accepted, spell_name, only)
    local rd = Spells._unit_drag
    if only ~= nil and rd ~= only then
        return
    end
    Spells._unit_drag = nil
    if not rd then
        return
    end
    if rd.marker and Phases and Phases._teardown_target_marker then
        pcall(Phases._teardown_target_marker, rd.marker)
    end
    if rd.ally_id and Bridge and Bridge.hide_reinforcement_ring then
        pcall(Bridge.hide_reinforcement_ring)
    end
    local guid = rd.dropped_guid
    if not guid then
        return
    end
    if accepted then
        Spells._unit_handoff = {
            pk = rd.caster or rd.pk,
            owner = rd.pk,
            spell = spell_name or rd.spell or "Answer the Call",
            card_name = rd.card_name,
            guid = guid,
        }
        if Bridge and Bridge.tag_deploy_standee then
            Bridge.tag_deploy_standee(guid, true)
        end
    elseif Bridge and Bridge.return_standee_to_origin then
        pcall(Bridge.return_standee_to_origin, guid)
    end
end

---The resolver's read: the GUID of the model the seat dropped for this
---deploy, when the hand-off is for this owner's `card_name` (and, when given,
---this spell). Consumed (cleared, tag removed) on a match.
---@param owner string the new unit's owner (Mind Harvest: the caster's opponent)
---@param card_name string the unit
---@param spell_name string|nil the resolving spell
---@return string|nil guid
function Spells.take_unit_handoff(owner, card_name, spell_name)
    local h = Spells._unit_handoff
    if not h or (h.owner or h.pk) ~= owner or h.card_name ~= card_name then
        return nil
    end
    if spell_name ~= nil and h.spell ~= spell_name then
        return nil
    end
    Spells._unit_handoff = nil
    if Bridge and Bridge.tag_deploy_standee then
        Bridge.tag_deploy_standee(h.guid, false)
    end
    return h.guid
end

---A cast's end (resolved, countered, voided, refused before or after the
---payment): a hand-off of `spell_name` cast by `pk` the resolver never
---consumed means the dropped model became nothing -- send it home. Never
---throws.
---@param pk string the caster
---@param spell_name string
function Spells.settle_unit_handoff(pk, spell_name)
    local h = Spells._unit_handoff
    if not h or h.pk ~= pk or h.spell ~= spell_name then
        return
    end
    Spells._unit_handoff = nil
    if Bridge and Bridge.tag_deploy_standee then
        Bridge.tag_deploy_standee(h.guid, false)
    end
    local claimed = false
    for _, u in pairs(State.units or {}) do
        if type(u) == "table" and u.guid == h.guid then
            claimed = true
        end
    end
    if not claimed and Bridge and Bridge.return_standee_to_origin then
        pcall(Bridge.return_standee_to_origin, h.guid)
    end
end

---The reload half (main.lua onLoad; Setup.reset_for_new_game): neither record
---survives a reload, the model's tag does. Every tagged model that no unit
---holds goes home; every tag is removed. S180: the S179 tag
---(Bridge.LEGACY_DEPLOY_TAG) is read too, for a save made with that build.
---Never throws.
function Spells.sweep_stranded_unit_standees()
    Spells._unit_drag = nil
    Spells._unit_handoff = nil
    pcall(function()
        if not getAllObjects then
            return
        end
        local held = {}
        for _, u in pairs(State.units or {}) do
            if type(u) == "table" and type(u.guid) == "string" then
                held[u.guid] = true
            end
        end
        for _, obj in ipairs(getAllObjects() or {}) do
            local ok, notes = pcall(function()
                return obj.getGMNotes()
            end)
            if ok and type(notes) == "string" and Bridge.has_deploy_tag(notes) then
                local guid = nil
                pcall(function()
                    guid = obj.getGUID()
                end)
                if guid then
                    Bridge.tag_deploy_standee(guid, false)
                    if not held[guid] then
                        pcall(Bridge.return_standee_to_origin, guid)
                    end
                end
            end
        end
    end)
end

-- Answer the Call: deploy unit from hand near engaged ally, pay unit's echo
_resolvers["answer_the_call"] = function(_def, targets, player_key)
    local card_name = targets[1]
    local ally_id = targets[2]
    local position = targets[3]
    if not card_name or not ally_id or not position then
        return
    end

    -- S35 fix round (ADJ-2): the ally SIDE, mirrored from slot 2's
    -- filter="allies" -- beside the engagement predicate below, which used to
    -- be the only half checked: a scripted array naming an engaged ENEMY
    -- anchored the reinforcement within 1 inch of that enemy -- the teleport
    -- class the range mirror below exists to close, open through the side
    -- half. Same _side_ok/_refuse_side pair as deadly_bargain's siblings.
    if not _side_ok(ally_id, player_key, "ally") then
        _refuse_side(
            "Answer the Call",
            ally_id,
            "is not your ally -- a reinforcement deploys to an engaged ally you own."
        )
        return
    end

    -- Validate ally is engaged
    if not Engagement or not Engagement.is_engaged(ally_id) then
        return
    end

    -- Validate in hand -- or, S103, the caster's Seeker in the Seeker zone.
    local source, found_idx = _locate_played_unit(player_key, card_name)
    if not source then
        return
    end

    -- Validate is unit
    local card = CARD_DB and CARD_DB[card_name]
    if not card or (card.card_type ~= "unit" and card.card_type ~= "seeker") then
        return
    end

    -- S35 Stage C: the destination mirror, BEFORE the echo deduction -- the
    -- same two clauses as the def's position_filter, through
    -- Spells._answer_the_call_point_ok (S58: rim-to-rim range + no overlap).
    -- The picker can be bypassed by any scripted array (or Stage 3's bot),
    -- which without this could teleport-deploy anywhere on the table. Loud,
    -- the Ravenous Swarm refusal shape.
    local ally = State.units[ally_id]
    if not ally then
        return
    end
    -- S35 fix round (ADJ-5): numeric coords in either accepted shape BEFORE
    -- the point helper measures anything -- a malformed table ({"a",1,2}, or
    -- the natural {destination=...} envelope typo) used to throw arithmetic
    -- AFTER play_spell charged the 2 echo and pushed ResolutionStack, whose
    -- pop lives in the never-reached tail (the throw-inside-a-drain's-pcall
    -- silent-failure class mind_harvest guards against). Loud, like the
    -- range / overlap refusal below; the non-table case joins the same line.
    if
        type(position) ~= "table"
        or tonumber(position.x or position[1]) == nil
        or tonumber(position.z or position[3]) == nil
    then
        printToAll(
            "[Answer the Call] the destination is not a battlefield point -- nothing is deployed.",
            _REFUSE_COLOR
        )
        return
    end
    local point_ok, point_why = Spells._answer_the_call_point_ok(ally_id, position)
    if not point_ok then
        printToAll("[Answer the Call] the destination " .. point_why .. " -- nothing is deployed.", _REFUSE_COLOR)
        return
    end

    -- Deduct unit's echo cost. S35 fix round (ADJ-7): loud, matching the
    -- range mirror above (contract ruling 5 made affordability first-class on
    -- this card) -- a scripted unaffordable unit used to spend the spell's 2
    -- echo, deploy nothing and print nothing.
    local unit_cost = card.echo_cost or 0
    if State.players[player_key].echo < unit_cost then
        printToAll(
            "[Answer the Call] "
                .. tostring(card_name)
                .. " costs "
                .. tostring(unit_cost)
                .. " echo and only "
                .. tostring(State.players[player_key].echo)
                .. " remains -- nothing is deployed.",
            _REFUSE_COLOR
        )
        return
    end
    State.players[player_key].echo = State.players[player_key].echo - unit_cost

    -- Remove from hand (not for a Seeker from the zone -- see dimension_breach).
    if found_idx then
        table.remove(State.players[player_key].hand, found_idx)
    end

    -- Deploy near ally (physical card in the caster's hand zone, or the
    -- Seeker card at its zone slot). S179: the model the seat dragged there,
    -- when it did (Spells.take_unit_handoff), is the one claimed.
    Spells._deploy_unit(player_key, card_name, position, {
        card_source = source,
        preferred_standee = Spells.take_unit_handoff(player_key, card_name, "Answer the Call"),
    })
end

-- Duplicate: search deck for copy of ally, deploy nearby free, shuffle
_resolvers["duplicate"] = function(_def, targets, player_key)
    local ally_id = targets[1]
    if not ally_id or not State.units[ally_id] then
        return
    end
    local card_name = State.units[ally_id].card_name

    -- S103: "deploy this copy nearby that ally" -- the copy used to be
    -- deployed AT the ally's own position (the same table, distance 0: one
    -- base inside the other). The point is found BEFORE the deck search so a
    -- boxed-in ally refuses with the copy still in the deck. Loud, the Answer
    -- the Call refusal shape (the spell's echo is spent: the cast happened).
    local point = Spells._nearby_deploy_point(ally_id)
    if not point then
        printToAll(
            "[Duplicate] no free point nearby " .. tostring(card_name) .. " -- nothing is deployed.",
            _REFUSE_COLOR
        )
        return
    end

    -- Search deck for same card
    local removed = Phases._remove_from_deck(player_key, card_name)
    if not removed then
        -- S108 (play2 G-E6): the cast happened and the search found nothing --
        -- every copy is on the table or in a discard. It used to end here
        -- SILENTLY (5 echo, no unit, no line). Loud, the refusal above's shape.
        -- The ally stays offerable (S29: what is left in your deck is hidden).
        printToAll(
            "[Duplicate] no copy of " .. tostring(card_name) .. " left in the deck -- nothing is deployed.",
            _REFUSE_COLOR
        )
        return
    end

    -- Deploy nearby (free, no unit echo). card_source = "deck":
    -- Phases._remove_from_deck above took the LOGICAL copy, so the physical
    -- one is still in the deck object. A fallback to the hand here would steal
    -- a second copy the player is holding.
    Spells._deploy_unit(player_key, card_name, point, { free = true, card_source = "deck" })
    -- CA-44: the deploy above takes the PHYSICAL card, so a bare
    -- Phases._shuffle_deck here would throw that agreement straight back away
    -- with an independent logical reorder. The take is async, so the shuffle
    -- must RECONCILE rather than simply run later: if the take has not landed,
    -- Bridge.shuffle_deck's resync re-adds this card to the logical deck while
    -- its unit is already on the battlefield.
    Phases.shuffle_deck_after_take(player_key, card_name)
end

-- Demanifest: return non-Seeker unit + attachments to hand
_resolvers["demanifest"] = function(_def, targets)
    local unit_id = targets[1]
    if not unit_id or not State.units[unit_id] then
        return
    end

    -- Validate non-Seeker
    local card = CARD_DB and CARD_DB[State.units[unit_id].card_name]
    if card and card.card_type == "seeker" then
        return
    end

    Spells._return_unit_to_hand(unit_id, {
        return_non_relic_attachments = true,
        remove_relics = true,
    })
end

-- Decree of Valcaris: return ally, deploy replacement from hand, transfer attachments
_resolvers["decree_of_valcaris"] = function(_def, targets, player_key)
    local ally_id = targets[1]
    local replacement_card = targets[2]
    if not ally_id or not replacement_card then
        return
    end
    local ally = State.units[ally_id]
    if not ally then
        return
    end

    -- Validate non-Seeker and owned
    local ally_card = CARD_DB and CARD_DB[ally.card_name]
    if ally_card and ally_card.card_type == "seeker" then
        return
    end
    if ally.owner ~= player_key then
        return
    end

    -- Validate replacement rank ≤ ally rank.
    -- 🔴 S35 F10: Config.RANK_ORDER — see `_RANK_ORDER` at the top of this
    -- file. The stale literal scored every `unique` replacement as BASIC, so a
    -- basic ally could be swapped for a unique unit; the slot-2 `card_filter`
    -- reads `_rank_value`, which is now the same table.
    local rank_order = Config.RANK_ORDER
    local replacement_data = CARD_DB and CARD_DB[replacement_card]
    if not replacement_data then
        return
    end
    -- S35 step 5d: the replacement must BE a unit. Until now the slot's
    -- card_filter was the only enforcement (picker-only), and the def's own
    -- comment records the measured cost of trusting it from the scripted
    -- door: { ally, "Scout's Boots" } removed the ally, consumed the Boots,
    -- deployed NOTHING and printed nothing. `unit` only, never `seeker` —
    -- the printed text says "another unit" and a Seeker is never deployed
    -- from hand (the slot's own ruling, restated here). Silent, like the
    -- rank and hand clauses around it.
    if replacement_data.card_type ~= "unit" then
        return
    end
    local ally_rank = ally_card and rank_order[ally_card.rank] or 1
    local repl_rank = rank_order[replacement_data.rank] or 1
    if repl_rank > ally_rank then
        return
    end

    -- Validate replacement in hand
    local hand = State.players[player_key].hand
    local found_idx = nil
    for i, c in ipairs(hand) do
        if c == replacement_card then
            found_idx = i
            break
        end
    end
    if not found_idx then
        return
    end

    -- Snapshot position and attachments before removal.
    --
    -- S28 B1 (#12): {name, guid} PAIRS, not bare names — the physical card is
    -- part of the kit the replacement inherits, and this is the last moment
    -- the binding is readable.
    local snap_position = ally.position
    local snap_attachments = Spells._snapshot_attachments(ally)
    -- 🔴 S45 / CA-55 -- THE TWO THINGS THE REFUSED KIT'S FATE NEEDS, CAPTURED
    -- HERE, because `Spells._release_unit_model` below parks the standee and
    -- `State.units[ally_id] = nil` drops the unit, while the fate is not known
    -- until `Spells._reequip_snapshot` has answered at the tail.
    --  * `ally_owner` -- the seat whose HAND receives whatever the replacement
    --    turns down. Equal to `player_key` by the validation above
    --    (`ally.owner ~= player_key` -> return), and read off the ALLY anyway:
    --    the destination is a property of the kit's owner, not of whoever cast
    --    the spell, so the day those two can differ this line is already right.
    --  * `kit_death_pos` -- where a husk goes if a refused RELIC has to take
    --    §11's destination (R-S44-6, below). NORMALISED, not passed raw:
    --    `unit.position` is shape-tolerant in this engine (every forced move --
    --    Knockback, Pull, Teleport -- leaves the keyed `{x=,y=,z=}` form behind
    --    while the rest of the code writes the `{x,y,z}` array),
    --    `Endgame.spawn_husk` indexes `[1] [2] [3]`, and
    --    `Combat.lose_relic_on_defeat` SKIPS its own normalisation when
    --    `death_pos` already IS a table -- so handing it `ally.position` raw
    --    spawns the husk at `{nil, nil, nil}` for any ally that had ever been
    --    pushed. Same call, same reason, as Deadly Bargain's fix-round-3
    --    addendum below; `Movement.xyz` reads either shape.
    --  * `ally` itself is not captured because it does not need to be: the table
    --    stays live after the nil. `Combat.lose_relic_on_defeat` reads `owner` off
    --    it, and -- when `opts.relic.guid` is nil or "" -- `relic_card_guid` as
    --    the GUID fallback (combat.lua:~1210), which is the useful behaviour for
    --    a relic attached by `Bridge.attach_relic_to_unit`. Both survive the nil;
    --    `unit.attachments` and `unit.position` are skipped on this call shape.
    local ally_owner = ally.owner
    local kit_death_pos = { Movement.xyz(snap_position) }
    -- S92 (RP-10, class a'): the DOCK anchor (the ally's unit card), read now,
    -- because `_release_unit_model` below flies that card to the hand. The
    -- refused kit's unbound cards are found by name inside this box.
    local kit_anchor_pos = _attachment_anchor_pos(ally)

    -- Return ally: add card to hand, deregister, remove from State.units
    -- (DON'T process attachments — they transfer to the new unit)
    -- Unequip attachments first (deregister their effects) without moving them
    --
    -- S43 / CA-50: `transfer`. The kit is snapshotted and re-equipped onto the
    -- replacement by `Spells._reequip_snapshot` below; nothing is destroyed and
    -- nothing is played, so a Hammerhaft seat is paid nothing and prompted
    -- nothing on EITHER half of the pair.
    -- S131 (item 1): the ally LEAVES play -- Decree of Valcaris: "Return a non-Seeker ally you own to your hand" --
    -- so the +HP its kit carries off is no defeat (EffectRegistry._settle_hp_loss, `_hp_silent`).
    -- RB p27 "Health: A unit's health is their [HP] minus the damage they have
    -- suffered" binds a unit in play; before this a damaged Amulet bearer was
    -- run through process_defeat mid-cast and its card ended up in two piles.
    EffectRegistry._hp_silent = (EffectRegistry._hp_silent or 0) + 1
    for _, att in ipairs(snap_attachments) do
        EffectRegistry.unequip_attachment(ally_id, att.name, nil, { reason = "transfer" })
    end
    EffectRegistry._hp_silent = math.max(0, EffectRegistry._hp_silent - 1)
    -- S46 / R-S46-5: `ally_owner`, the SAME seat the refused kit goes to at the
    -- tail. Inert today (`ally.owner ~= player_key` returned above), but two
    -- names for one seat is how a ruling splits a card from its kit the day the
    -- guard loosens.
    table.insert(State.players[ally_owner].hand, ally.card_name)
    EffectRegistry.deregister_unit(ally_id)
    -- Model to its tray slot, physical card back into the owner's hand zone.
    -- Both must move BEFORE the replacement is deployed below: that deploy
    -- scans the hand zone for its own card, and a returned card still lying in
    -- the deployed area is one the scan could pick up by mistake when the
    -- replacement happens to share this unit's name.
    Spells._release_unit_model(ally, "hand")
    -- 🔴 S45: THE FOURTH MEMBER OF THE CLASS S44 FOUND LIVE, and it was already
    -- shipping when S44 closed the other three. Slot 1's filter is `owned_allies`
    -- plus `card_type_exclude = "seeker"` and nothing else, so it admits the
    -- ACTIVE unit exactly as Gift of Flesh's "choose an ally you own" does -- and
    -- a seat that Decreed the unit it was activating froze the table: no prompt,
    -- an empty queue, `phase == "action"`, neither seat able to act. See
    -- `State.end_activation_if_active` (state.lua).
    State.end_activation_if_active(ally_id, ally)
    State.units[ally_id] = nil

    -- Remove replacement from hand
    table.remove(hand, found_idx)

    -- Deploy replacement free at same position (physical card in hand zone).
    local new_id =
        Spells._deploy_unit(player_key, replacement_card, snap_position, { free = true, card_source = "hand" })

    -- Equip snapshotted attachments onto the new unit, carrying each binding
    -- and walking each physical card to its new dock. Safe to do
    -- SYNCHRONOUSLY here: the deploy above uses card_source = "hand", and
    -- Bridge.take_card_to_deployed_area's hand path is synchronous, so
    -- `unit.card_guid` is already set and the dock anchors on the replacement's
    -- own card. (If that bind failed — a Deck-Importer game, no printed copy —
    -- the Bridge falls back to the unit's battlefield position, which is still
    -- the right unit.)
    --
    -- 🔴 S45 / CA-55 -- THE REFUSED KIT NOW HAS A DESTINATION, AND UNTIL NOW IT
    -- HAD NONE. `_reequip_snapshot` reports what it refused -- the second item of
    -- a two-item ally replaced by a one-slot basic, a relic or anything else on a
    -- Clumsy replacement -- and this site DROPPED that report. S44's comment here
    -- said so and deferred the ruling (CA-55). A dropped entry was in no unit's
    -- attachments, no hand, no deck and no discard, its physical card left docked
    -- under a unit card that had already flown to the hand zone.
    --
    -- RULING R-S45-1, and it is deliberately NOT Deadly Bargain's destroy: THE
    -- ALLY WENT TO HAND, SO ITS UNRECEIVED KIT FOLLOWS IT. A banished ally's kit
    -- is destroyed because the unit is gone for good (R-S44-2); this ally is a
    -- card in its owner's hand that can be redeployed and re-equipped, so
    -- destroying its kit would charge the seat for a swap it can undo. A RELIC is
    -- the exception on both sides -- it belongs to the relic deck and a relic in a
    -- hand is not a state this game has -- so it takes R-S44-6's destination:
    -- §11's, minus §11's penalty, because a return to hand is not a defeat and
    -- the -10 is defeat-scoped.
    --
    -- ⚠️ §11's DESTINATION BRINGS A HUSK WITH IT, which the first cut of this
    -- ruling never said. A refused relic therefore leaves a husk on the table for
    -- the end phase to claim off, with no defeat anywhere -- that is deliberate
    -- (the husk is the claim point that keeps the 4-husk / 4-relic pool conserved
    -- while the relic sits in the deck), and it is placed BESIDE the replacement
    -- rather than under it, via `Endgame.free_husk_position_near` at the call
    -- below. It is also the one arm of this ruling with a residue: if the husk
    -- tray is exhausted, `Combat.lose_relic_on_defeat` moves NOTHING (R-S45-2)
    -- and the relic is in no engine list until a husk is freed. That arm cannot
    -- be reached in honest play -- see the rationale in spec/s45_ca55_spec.lua --
    -- and it says so in one amber line when it is.
    --
    -- UNCONDITIONAL, WHICH IS THE `new_id == nil` HALF OF THE FIX. The old
    -- `if new_id then` gate skipped the call entirely when the deploy failed, so
    -- the WHOLE snapshot was lost at once -- the worst of the shapes and the only
    -- one with no partial. The helper already answers the whole snapshot for a
    -- non-string unit_id, so there is exactly one definition of "refused".
    --
    -- NO ITEM EVENT IS FIRED FOR THESE. The strip above already said `transfer`;
    -- a transfer-then-`returned` nets a Hammerhaft's Heritage seat nothing while
    -- reading as two moves, and `unequip_attachment` has already run for every
    -- entry in the snapshot. `_fire_item_destroyed` is wrong for a different
    -- reason: nothing was destroyed, so it would pay the seat echo for a card
    -- sitting in its own hand.
    local unreceived = Spells._reequip_snapshot(new_id, snap_attachments)
    -- S92: GUIDs this loop has already walked to the hand (see the a' arm).
    local kit_moved_guids = {}
    for _, att in ipairs(unreceived) do
        -- A snapshot entry with no name names nothing, and neither arm below can
        -- do anything useful with it. Same guard as `_destroy_unreceived_kit`.
        local named = type(att.name) == "string" and att.name ~= ""
        local att_card = named and CARD_DB and CARD_DB[att.name] or nil
        if named and att_card ~= nil and att_card.card_type == "relic" then
            -- Handed the relic by NAME because the strip has already rebuilt
            -- `unit.attachments`, and the position explicitly because the standee
            -- is already parked.
            --
            -- 🔴 BESIDE THE REPLACEMENT, NOT UNDER IT (S45 fix round, lens 2
            -- BLOCKER-1). §11's destination brings a HUSK with it, and this is the
            -- only caller whose death position is a square that is still
            -- OCCUPIED: `snap_position` is where `Spells._deploy_unit` just put
            -- the replacement. A husk on a model's own centre makes that model
            -- immobile (`Movement.has_clear_charge_path` clamps t to [0,1], so a
            -- blocker at the origin blocks every destination), which is a
            -- defect the seat pays for a legal play. Deadly Bargain's two arms
            -- are NOT changed: the ally's square is vacated there.
            if Combat and Combat.lose_relic_on_defeat then
                local husk_pos = kit_death_pos
                if Endgame and Endgame.free_husk_position_near then
                    husk_pos = Endgame.free_husk_position_near(kit_death_pos)
                end
                -- S121: with the -10 (July 2026 rulebook p17, "(or removed from
                -- the battlefield for any other reason) ... the unit's owner
                -- loses 10 mastery"). The husk goes beside the replacement --
                -- RB p19: "If a model must be placed on a specific point of the
                -- battlefield but cannot (because there is no room for the
                -- model's base), its owner places it in the nearest possible
                -- point of the battlefield."
                Combat.lose_relic_on_defeat(ally_id, ally, husk_pos, {
                    relic = { name = att.name, guid = att.guid },
                    -- S45: the word the three relic beacons use. This ally went
                    -- to its owner's HAND; the lines said "defeated" until now.
                    event_label = "return to hand",
                })
            end
        elseif named then
            -- LOGICAL INSERT FIRST, then the physical dispatch -- the house order
            -- at every pile site in this engine (the discard mirrors read
            -- `#State.players[pk].discard` for the drop HEIGHT, so there the other
            -- order stacks two coincident unlocked Cards and TTS groups them into
            -- a Deck). The hand zone drops on its own position and so has no such
            -- consequence; one order everywhere is worth more than the two saved
            -- lines of thought.
            table.insert(State.players[ally_owner].hand, att.name)
            -- 🔴 TWO FAILURE SHAPES, TWO LINES, AND THE SECOND ONE WAS SILENT
            -- (S45 fix round, lens 2 MAJOR-3). A move that was ATTEMPTED and
            -- refused is not the same event as an item that had no card to move:
            --  * bound + the Bridge answers false -> "could not be moved";
            --  * NOT BOUND -> nothing is attempted, and until now nothing was
            --    said either. `att.guid` is nil/"" for every attachment equipped
            --    via Barter or Call to Arms (both DECK-sourced, so there is no
            --    GUID to bind at the equip -- combat.lua's own note says so), and
            --    a Barter'd item refused by a one-slot replacement leaves its
            --    locked card at the departed ally's anchor, now under the
            --    REPLACEMENT's card, while the seat's hand lists it.
            -- `_destroy_unreceived_kit` recovers its own unbound case with
            -- `move_attachment_card_to_discard`'s name-and-position scan.
            --
            -- S92 (RP-10, class a'): THE BY-NAME PRIMITIVE NOW EXISTS --
            -- `Bridge.move_attachment_card_to_hand`: the GUID first, then the
            -- name scan at the anchor captured above. 🔴 The scan EXCLUDES every
            -- GUID bound to the replacement (its card and its kit): the
            -- replacement deployed into this ally's slot, so a same-name item it
            -- KEPT is docked inside the very box being scanned -- the S27
            -- neighbour-copy bug. And every GUID this loop already moved (a card
            -- mid smooth-move still reads the anchor position). Not retried: the
            -- card is a settled dock card, not one in flight.
            local bound = type(att.guid) == "string" and att.guid ~= ""
            if Bridge and Bridge.move_attachment_card_to_hand then
                local moved, moved_guid = Bridge.move_attachment_card_to_hand(
                    ally_owner,
                    att.name,
                    kit_anchor_pos,
                    att.guid,
                    Spells._replacement_kit_guids(new_id, kit_moved_guids)
                )
                if moved and moved_guid then
                    kit_moved_guids[moved_guid] = true
                end
                if not moved then
                    if printToAll then
                        if bound then
                            printToAll(
                                "[Decree of Valcaris] "
                                    .. tostring(att.name)
                                    .. " was returned to "
                                    .. tostring(ally_owner)
                                    .. "'s hand, but its card could not be moved -- it is still wherever it was. "
                                    .. "Move it by hand.",
                                { r = 1, g = 0.7, b = 0.4 }
                            )
                        else
                            printToAll(
                                "[Decree of Valcaris] "
                                    .. tostring(att.name)
                                    .. " was returned to "
                                    .. tostring(ally_owner)
                                    .. "'s hand, but no card GUID names its copy and none was found at its dock -- "
                                    .. "it is still wherever it was, possibly under the replacement's own card. "
                                    .. "Move it to the hand by hand.",
                                { r = 1, g = 0.7, b = 0.4 }
                            )
                        end
                    end
                    if State.note_attention then
                        State.note_attention({
                            source = "Decree of Valcaris",
                            card = att.name,
                            seat = ally_owner,
                            class = "desync",
                            believed = "in " .. tostring(ally_owner) .. "'s hand",
                        })
                    end
                end
            end
        end
    end

    if Engagement and Engagement.update then
        Engagement.update()
    end
end

-- Deadly Bargain: banish ally + optional discard return + optional Spirit deploy
_resolvers["deadly_bargain"] = function(_def, targets, player_key)
    local ally_id = targets[1]
    local discard_return_card = targets[2] -- optional
    local spirit_card = targets[3] -- optional
    if not ally_id then
        return
    end
    local ally = State.units[ally_id]
    if not ally or ally.owner ~= player_key then
        return
    end

    -- Validate basic/elite
    local ally_card = CARD_DB and CARD_DB[ally.card_name]
    local rank_ok = ally_card and (ally_card.rank == "basic" or ally_card.rank == "elite")
    if not rank_ok then
        return
    end

    -- Snapshot position + attachments. S28 B1 (#12): {name, guid} PAIRS —
    -- see Spells._snapshot_attachments. The ally is about to be BANISHED, so
    -- its unit card leaves for the banish pile; anything not carried across
    -- here is a card stranded at a dock whose owner is gone.
    local snap_position = ally.position
    local snap_attachments = Spells._snapshot_attachments(ally)
    -- Captured BEFORE the unit leaves: every destination below is keyed on the
    -- seat that owned the kit, and `ally` is dropped from State.units halfway
    -- through this function.
    local ally_owner = ally.owner
    -- 🔴 S44 FIX ROUND 2 -- THE THREE THINGS THE KIT'S FATE NEEDS, ALL CAPTURED
    -- HERE, because `Spells._release_unit_model` below destroys all three and
    -- the fate is not known until after the Spirit block.
    --  * `kit_anchor` -- the ally's UNIT-CARD position, which is what
    --    `Bridge.move_attachment_card_to_discard`'s name-and-position scan
    --    measures from. Read now, while the card is still parked over the dock;
    --    read after the release it would answer the banish pile. (Cleared below
    --    on the one arm where it would be dangerous.)
    --  * `kit_death_pos` -- where a husk goes if an un-received RELIC has to
    --    take §11's destination (R-S44-6). Passed explicitly because the standee
    --    is parked by then, so the helper's own standee read would answer the
    --    tray.
    --  * `ally` itself, which stays a live Lua table after `State.units[ally_id]
    --    = nil` and is all `Combat.lose_relic_on_defeat` needs for `owner`.
    local kit_anchor = _attachment_anchor_pos(ally)
    -- 🔴 NORMALISED, NOT PASSED RAW (fix round 3 addendum). `unit.position` is
    -- SHAPE-TOLERANT in this engine: every forced move -- Knockback, Pull,
    -- Teleport -- leaves the keyed `{x=,y=,z=}` form behind, while the rest of
    -- the code writes the `{x,y,z}` array. `Endgame.spawn_husk` indexes
    -- `[1] [2] [3]`, and `Combat.lose_relic_on_defeat` SKIPS its own
    -- normalisation when `death_pos` already is a table -- so handing it
    -- `ally.position` raw spawned the husk at `{nil, nil, nil}` for any ally
    -- that had ever been pushed. `Movement.xyz` reads either shape; combat.lua's
    -- own capture uses it for exactly this reason.
    --
    -- An UNREADABLE position degrades to `{}` here, which is the same empty
    -- table the defeat sweep builds and deliberately does not default (a husk
    -- relocated to the origin is a worse, quieter bug). It is also unreachable
    -- from this resolver without `snap_position` being nil, which would already
    -- have deployed the Spirit at nil one block below.
    local kit_death_pos = { Movement.xyz(snap_position) }

    -- Banish ally (NOT defeat — no mastery). Fully true for the kit as well:
    -- the items no Spirit receives fire `banish` (R-S53-3, in
    -- `_destroy_unreceived_kit`), which pays Hammerhaft but never §11 mastery.
    -- Unequip attachments first
    --
    -- S43 / CA-50: `transfer`, same ruling as Decree of Valcaris above. The
    -- STRIP stays a transfer because its outcome is not known when it runs --
    -- the kit is snapshotted for a Spirit that may or may not arrive. S44 /
    -- CA-51 settles the other branch: whatever no Spirit receives is DESTROYED
    -- by `_destroy_unreceived_kit` below, which fires the destroy explicitly.
    -- So the pair still nets zero for a Hammerhaft seat on a transfer, and pays
    -- exactly once on a loss.
    -- S131 (item 1): the ally LEAVES play -- Deadly Bargain: "Banish a basic or elite ally you own" --
    -- so the +HP its kit carries off is no defeat (EffectRegistry._settle_hp_loss, `_hp_silent`).
    -- RB p27 "Health: A unit's health is their [HP] minus the damage they have
    -- suffered" binds a unit in play; before this a damaged Amulet bearer was
    -- run through process_defeat mid-cast and its card ended up in two piles.
    EffectRegistry._hp_silent = (EffectRegistry._hp_silent or 0) + 1
    for _, att in ipairs(snap_attachments) do
        EffectRegistry.unequip_attachment(ally_id, att.name, nil, { reason = "transfer" })
    end
    EffectRegistry._hp_silent = math.max(0, EffectRegistry._hp_silent - 1)
    EffectRegistry.deregister_unit(ally_id)
    -- Logical banish first, then both physicals — Bridge.move_card_to_banish
    -- stacks the card by the length of the banish list it is being added to.
    -- S213: a banish from the table, not a defeat (Echoing's banish half pays it); the one banish writer reports it.
    State.banish_cards(
        player_key,
        ally.owner,
        ally.card_name,
        { from = "table", source = "Deadly Bargain", unit_id = ally_id }
    )
    Spells._release_unit_model(ally, "banish")
    -- 🔴 S44 FIX ROUND 3, FOUND LIVE ON THE FINAL BUILD: "Choose a basic or
    -- elite ally" admits the ACTIVE unit, and a seat that banishes the unit it
    -- is activating froze the table exactly as Gift of Flesh did in round 1 --
    -- `State.current_activation` still naming the banished unit, no prompt, an
    -- empty queue. A banish is not even a defeat, which is why this site went
    -- unlooked-at twice. Third member of the class; see
    -- `State.end_activation_if_active` (state.lua), where S45 promoted the helper.
    State.end_activation_if_active(ally_id, ally)
    State.units[ally_id] = nil
    if Engagement and Engagement.update then
        Engagement.update()
    end

    -- Optional: return unit from own discard to hand
    if discard_return_card and discard_return_card ~= "" then
        local discard = State.players[player_key].discard
        for i, c in ipairs(discard) do
            if c == discard_return_card then
                local return_card_data = CARD_DB and CARD_DB[discard_return_card]
                if
                    return_card_data
                    and (return_card_data.card_type == "unit" or return_card_data.card_type == "seeker")
                then
                    table.remove(discard, i)
                    table.insert(State.players[player_key].hand, discard_return_card)
                end
                break
            end
        end
    end

    -- Optional: deploy Spirit unit from hand at banished position, transfer attachments
    --
    -- 🔴 S44 / CA-51 -- EVERY EXIT FROM HERE OWES THE KIT A DESTINATION. There
    -- are four ways to leave this block without a Spirit wearing the snapshot:
    -- no Spirit named at all, a named card that is not a Spirit, a named Spirit
    -- that is not in hand, and a deploy that fails. All four used to drop the
    -- table on the floor. `unreceived` starts as the WHOLE snapshot and is
    -- narrowed to `_reequip_snapshot`'s refusals only on the path that actually
    -- equips; the tail call below covers three of the four exits and the
    -- not-a-Spirit `return` carries its own.
    local unreceived = snap_attachments
    ---Everything `_destroy_unreceived_kit` needs that the release has destroyed.
    ---A closure rather than a hoisted table so it always reads the CURRENT
    ---`kit_anchor` -- the Spirit arm clears it.
    ---@return table
    local function kit_ctx()
        return { unit = ally, death_pos = kit_death_pos, anchor_pos = kit_anchor }
    end
    if spirit_card and spirit_card ~= "" then
        -- S35 Stage C: the Spirit mirror, BEFORE the deploy. This slot was
        -- Decree-of-Valcaris-class -- the resolver deployed ANY named hand
        -- card (a spell name would be deployed as a unit). unit/seeker + the
        -- Spirit SUBTYPE, matching the def's slot-3 card_filter; only the
        -- deploy clause is refused -- the banish and the discard return above
        -- have already resolved, per the design.
        local spirit_data = CARD_DB and CARD_DB[spirit_card]
        local spirit_ok = spirit_data
            and (spirit_data.card_type == "unit" or spirit_data.card_type == "seeker")
            and EffectRegistry.card_has_subtype(spirit_data, "Spirit")
        if not spirit_ok then
            printToAll(
                "[Deadly Bargain] "
                    .. tostring(spirit_card)
                    .. " is not a Spirit unit -- nothing is deployed in the ally's place.",
                _REFUSE_COLOR
            )
            _destroy_unreceived_kit(ally_owner, ally_id, unreceived, kit_ctx())
            return
        end
        local hand = State.players[player_key].hand
        -- S272 (owner ruling 2026-12-19): the hand first (the unit slot 2
        -- returned is there by now), else a Spirit Seeker from her Seeker zone
        -- -- the Answer the Call / Dimension Breach lookup. `found` is true for
        -- either; `found_idx` names a hand entry only.
        local source, found_idx = _locate_played_unit(player_key, spirit_card)
        local found = source ~= nil
        -- S266 (OWNER RULING 2026-12-18, closes R-17): "You may PLAY one Spirit
        -- unit" -- played, so it costs its echo, as Answer the Call and
        -- Dimension Breach charge for "play". The slot offers only a Spirit
        -- the seat can afford after the spell; a scripted array naming one it
        -- cannot is refused here, loud, the Answer the Call shape. The banish
        -- and the return have resolved; the kit takes the no-Spirit exit.
        local unit_cost = spirit_data.echo_cost or 0
        local echo_now = State.players[player_key].echo or 0
        if found and echo_now < unit_cost then
            printToAll(
                "[Deadly Bargain] "
                    .. tostring(spirit_card)
                    .. " costs "
                    .. tostring(unit_cost)
                    .. " echo and only "
                    .. tostring(echo_now)
                    .. " remains -- nothing is deployed in the ally's place.",
                _REFUSE_COLOR
            )
            found = false
        end
        if found then
            -- A Seeker from her zone has no hand entry: she stays tracked by
            -- `seeker_card` (dimension_breach's note), and her physical card is
            -- taken from the zone slot (card_source "seeker_zone").
            if found_idx then
                table.remove(hand, found_idx)
            end
            State.players[player_key].echo = echo_now - unit_cost
            local new_id = Spells._deploy_unit(player_key, spirit_card, snap_position, { card_source = source })
            -- Transfer snapshotted attachments, bindings and cards included.
            -- ⚠️ A Spirit is usually a BASIC unit (one item slot) while the
            -- banished ally may be an elite with Man-at-Arms carrying two, so
            -- the second equip is genuinely refused here in normal play.
            --
            -- 🔴 S44 / CA-51 REVERSED WHAT HAPPENS TO THAT REFUSED CARD. The
            -- comment that stood here said it was "NOT discarded — that is the
            -- pre-existing rule for this spell", but there was no rule: the
            -- refused entry simply stopped being referenced by anything, bound
            -- to a dock under a unit card that had already gone to the banish
            -- pile. Ruling R-S44-2 makes it a destroy, exactly like the items
            -- no Spirit was ever offered. `_reequip_snapshot` now reports its
            -- refusals so this site can tell the two apart.
            if new_id then
                unreceived = Spells._reequip_snapshot(new_id, snap_attachments)
                -- 🔴 AND THE ANCHOR IS DROPPED ON THIS ARM ALONE. The Spirit's
                -- own card has just taken the deployed slot the ally vacated, so
                -- the anchor now names the SPIRIT's dock. A name-and-position
                -- scan from there matches within TOL_X, and on a Spirit that
                -- received an identically-named item it would fling the card the
                -- Spirit IS wearing to the discard. A refused entry with a bound
                -- GUID still takes path 1 and needs no anchor; an unbound one
                -- stays a logical-only move, which is what it already was.
                kit_anchor = nil
            end
        end
    end
    _destroy_unreceived_kit(ally_owner, ally_id, unreceived, kit_ctx())
end

-- =========================================================
-- Phase 2F-3 Batch 3: Complex Channel resolvers
-- =========================================================

---S321 (owner ruling 2026-12-26): where Mind Harvest's taken unit may deploy. The card ("your opponent must deploy
---it exhausted without spending echo") names no place, so the NORMAL deploy rules apply -- fully within the
---deploying seat's zone, or from round 2 a reinforcement point (Ambush's Concealing terrain for an Ambush unit) --
---by the engine's own deploy predicate, Bridge.validate_placement (stacking, obstacles, zone, Ambush,
---reinforcement), judged for the deploying seat (the caster's opponent) at the unclaimed base radius. Ending
---engaged is allowed (December 2026 FAQ, DEPLOY). The board-bounds and obstacle reads come first (their own words).
---Dimension Breach ("anywhere on the battlefield") does not use this.
---@param caster_pk string the seat that cast Mind Harvest
---@param card_name string|nil the taken unit card
---@param dest any the point
---@return boolean ok
---@return string|nil reason
function Spells.mind_harvest_point_ok(caster_pk, card_name, dest)
    local r = Spells._unclaimed_base_radius()
    if not Movement.base_in_bounds(dest, r) then
        return false, "Mind Harvest: that point is not fully on the battlefield"
    end
    -- S113: nor into an obstacle.
    local obstacle = Movement.base_obstacle_reason(dest, r)
    if obstacle then
        return false, "Mind Harvest: that point " .. obstacle
    end
    if Bridge and Bridge.validate_placement then
        local deployer = (caster_pk == "player1") and "player2" or "player1"
        local x = tonumber(type(dest) == "table" and (dest.x or dest[1]))
        local z = tonumber(type(dest) == "table" and (dest.z or dest[3]))
        local y = tonumber(type(dest) == "table" and (dest.y or dest[2])) or 1
        local ok_call, valid, why = pcall(
            Bridge.validate_placement,
            deployer,
            { x, y, z },
            nil,
            type(card_name) == "string" and card_name or nil,
            r
        )
        if not ok_call then
            return false, "Mind Harvest: the deploy check faulted: " .. tostring(valid)
        end
        if not valid then
            return false,
                "Mind Harvest: the unit deploys by the normal deploy rules (its owner's zone, or from round 2 a "
                    .. "reinforcement point): "
                    .. tostring(why or "that point is not a legal deploy point")
        end
    end
    return true, nil
end

-- Mind Harvest: browse opponent hand, choose unit, deploy under opponent's control, gain echo
_resolvers["mind_harvest"] = function(_def, targets, player_key)
    local unit_card_name = targets[1]
    -- S35 Stage D2: type-guard the position. The walk always hands a
    -- destination table (or nothing at all -- the fn-skipped slot on the
    -- no-steal path), but a scripted array can carry garbage, and
    -- _deploy_unit would store it verbatim as the unit's logical position (a
    -- string position then faults every later Movement read). Non-table ->
    -- the same deploy default the nil case already takes.
    --
    -- S35 fix round (MH-3): a TABLE with non-numeric or missing coords used
    -- to pass the type guard verbatim -- the steal committed and every later
    -- Movement read faulted inside pcall'd drains (the documented
    -- silent-failure class). Either coordinate failing tonumber in both
    -- accepted shapes (x/[1], z/[3] -- the walk's own dx/dz read) -> the
    -- same {0,1,0} deploy default.
    local position = targets[2]
    if
        type(position) ~= "table"
        or tonumber(position.x or position[1]) == nil
        or tonumber(position.z or position[3]) == nil
    then
        position = nil
    end
    -- S62 (register B-17): a numeric point whose base would hang over the
    -- edge is refused, not deployed off-board. Mirrors the slot's
    -- position_filter; a scripted point lands here and is told why. Before
    -- any mutation (the steal below is the first). S321 (owner ruling
    -- 2026-12-26): the slot's whole check, the normal deploy rules included.
    if position and type(unit_card_name) == "string" and unit_card_name ~= "" then
        local ok_pt, why_pt = Spells.mind_harvest_point_ok(player_key, unit_card_name, position)
        if not ok_pt then
            if printToAll then
                printToAll(tostring(why_pt), _REFUSE_COLOR)
            end
            return
        end
    end
    -- "" is the no-steal placeholder (decline_skips + skip_value on slot 1:
    -- a decline, or an empty/no-unit revealed window). It passes this truthy
    -- guard on purpose and resolves clean below: the hand search finds no ""
    -- card, so the cast completes at full charge having taken nothing --
    -- looking IS casting.
    if not unit_card_name then
        return
    end

    local opponent = (player_key == "player1") and "player2" or "player1"

    -- Validate card in opponent's hand and is a unit
    local opp_hand = State.players[opponent].hand
    local found_idx = nil
    for i, c in ipairs(opp_hand) do
        if c == unit_card_name then
            found_idx = i
            break
        end
    end
    if not found_idx then
        return
    end

    local card = CARD_DB and CARD_DB[unit_card_name]
    if not card or (card.card_type ~= "unit" and card.card_type ~= "seeker") then
        return
    end

    -- Remove from opponent hand
    table.remove(opp_hand, found_idx)

    -- Deploy under opponent's control, exhausted. Both the deployed-card
    -- area and the hand zone scanned are the OPPONENT's -- that is where the
    -- card physically is, and they are the new unit's owner.
    -- S180: the model the OPPONENT dragged there from their own tray, when
    -- they did (Spells.take_unit_handoff, keyed on the new unit's owner), is
    -- the one claimed, in place -- still exhausted, still free.
    Spells._deploy_unit(opponent, unit_card_name, position or { 0, 1, 0 }, {
        free = true,
        exhausted = true,
        card_source = "hand",
        preferred_standee = Spells.take_unit_handoff(opponent, unit_card_name, "Mind Harvest"),
    })

    -- Caster gains echo = card's echo cost
    local echo_gain = card.echo_cost or 0
    State.players[player_key].echo = State.players[player_key].echo + echo_gain
end

-- =========================================================
-- S213 (Mad Jonru stage 3): the banish seam
-- =========================================================

---Report a banish. The engine's banishes do not call it themselves: they go through
---State.banish_cards (state.lua), the ONE writer of a banish pile, which adds the cards
---and calls this (docs/dev/adding_cards.md, "Banishing a card";
---spec/s213_jonru_banish_seam_spec.lua BS11 is the census of the writers). It fires
---`on_cards_banished { by, owner, cards, from, source, phase, defeated,
---settle, unit_id }` for the readers of banishes (Salvage the Flesh, Graft and
---Necrophage's users, the game log, the agent view, the harness counters), then
---pays Echoing's banish half (Templates.echoing_on_banished, called directly so no
---listener can be lost on a reload; after the event so the game log names the
---banish before the echo it pays). Bids are not reported (Bidding._banish_card:
---never in the action phase; its own per-card `on_card_banished` stays).
---@param by string|nil the seat whose effect banished (nil: unknown)
---@param cards string|string[] the card(s) banished, one event for all
---@param opts table|nil `{ owner = the pile's seat (default `by`), from =
---  "hand"|"discard"|"deck"|"table", source = the ability or spell, defeated =
---  true for a defeat that banishes (Reaper's Edge), settle = true for a reload
---  settle, unit_id = the unit banished from the table }`
---@return table|nil ev the event fired (nil when there was no card)
function Spells.note_banished(by, cards, opts)
    opts = type(opts) == "table" and opts or {}
    local list = {}
    if type(cards) == "string" then
        list[1] = cards
    elseif type(cards) == "table" then
        for _, c in ipairs(cards) do
            if type(c) == "string" then
                list[#list + 1] = c
            end
        end
    end
    if #list == 0 then
        return nil
    end
    local ev = {
        by = by,
        owner = opts.owner or by,
        cards = list,
        from = opts.from,
        source = opts.source,
        phase = State.current_phase,
        defeated = opts.defeated == true or nil,
        settle = opts.settle == true or nil,
        unit_id = opts.unit_id,
    }
    -- A throw here must not strand the banishing tail that called the seam.
    local ok_f, err_f = pcall(Events.fire, "on_cards_banished", ev)
    if not ok_f and printToAll then
        printToAll("[Engine] on_cards_banished handler failed: " .. tostring(err_f), { r = 1, g = 0.3, b = 0.3 })
    end
    if Templates and Templates.echoing_on_banished then
        local ok, err = pcall(Templates.echoing_on_banished, ev)
        if not ok and printToAll then
            printToAll("[Echoing] failed: " .. tostring(err), { r = 1, g = 0.3, b = 0.3 })
        end
    end
    -- S217: Salvage the Flesh (Malwat Cauldron) reads the same report.
    if Legacies and Legacies.salvage_on_banished then
        local ok, err = pcall(Legacies.salvage_on_banished, ev)
        if not ok and printToAll then
            printToAll("[Salvage the Flesh] failed: " .. tostring(err), { r = 1, g = 0.3, b = 0.3 })
        end
    end
    return ev
end

---Take a plundered card out of whichever CASTER pile it came to rest in and
---put it in `dest`.
---
---The search half of `_banish_plundered` and `_return_plundered_uncast`, which
---differ ONLY in the destination pile (S31, ruling 3). Spelled once because the
---duplicate-name hazard `resting_pile` exists to close is subtle enough that two
---copies would drift: see `_banish_plundered`'s header for the measured defect.
---@param player_key string the caster
---@param spell_name string
---@param resting_pile string|nil "discard" if the nested cast completed;
---       "hand" (the default) for every abort exit
---@return boolean removed
local function _take_plundered_out(player_key, spell_name, resting_pile)
    local caster = State.players[player_key]
    local piles
    if resting_pile == "discard" then
        piles = { caster.discard, caster.hand }
    else
        piles = { caster.hand, caster.discard }
    end
    for _, pile in ipairs(piles) do
        for i, c in ipairs(pile) do
            if c == spell_name then
                table.remove(pile, i)
                return true
            end
        end
    end
    return false
end

---`_take_plundered_out`, then the card into `dest` (a DISCARD pile: a banish goes through State.banish_cards, the
---one banish writer -- `_banish_plundered`).
---@param player_key string the caster
---@param spell_name string
---@param resting_pile string|nil
---@param dest table the discard pile the card is inserted into
---@return boolean moved
local function _take_plundered_back(player_key, spell_name, resting_pile, dest)
    if _take_plundered_out(player_key, spell_name, resting_pile) then
        table.insert(dest, spell_name)
        return true
    end
    return false
end

---Move a plundered card out of the CASTER's zone into its owner's banish.
---
---A nested cast that resolved normally left it in the caster's DISCARD; every
---other exit -- a cancelled or refused picker, a `can_play_spell` rejection
---(e.g. the phase moved on) -- left it in the caster's HAND. A card that comes
---to rest in EITHER caster pile is a permanent, silent transfer of the
---opponent's card — it becomes re-shuffleable and re-playable by the thief.
---
---🔴 NO LONGER THE ONLY EXIT (S31, ruling 3). "After resolving its effects,
---banish that spell" used to be read here as unconditional; a COUNTERED cast
---resolves none of its effects and is now routed to `_return_plundered_uncast`
---instead. Everything else -- resolved, cancelled picker, refused, no
---activation -- still lands here. The anti-theft property above is what both
---helpers are for; only the destination differs.
---
---🔴 `resting_pile` DECIDES WHICH PILE IS SEARCHED FIRST, AND IT IS NOT
---COSMETIC (S31 Stage B fix round F4). Piles hold NAMES, so the search cannot
---tell the plundered card from a copy of the same name the caster already
---owned -- and both seats may legally run the same basic. Fixed discard-first,
---an abort exit banished the CASTER's own copy out of their discard and left
---the plundered card in the caster's hand for good: the exact permanent theft
---this helper exists to prevent, plus a card destroyed out of the caster's
---discard, plus a chat line that was false about the card it named. Same class
---as the S28 Stage E fix on Runefold's `_banish` (effects/legacies.lua), ruled a
---defect then on the same duplicate-name premise. Caller-tracked because only
---the caller knows which exit it took.
---
---⚠️ THE OTHER PILE IS STILL SEARCHED, as a fallback, and that is deliberate.
---It can only fire when the tracked pile does not hold the name at all -- i.e.
---the tracking was wrong, or a listener moved the card -- and in that case a
---name search is the only handle left. Leaving the opponent's spell in a caster
---pile is the worse failure of the two.
---@param player_key string the caster
---@param opponent string the card's owner
---@param spell_name string
---@param resting_pile string|nil "discard" if the nested cast completed;
---       "hand" (the default) for every abort exit
---@return boolean moved
local function _banish_plundered(player_key, opponent, spell_name, resting_pile, source)
    -- S216 (L3): an owner with no banish pile is refused BEFORE the card leaves the caster's pile (it was lost).
    if not State.can_banish_to(opponent) then
        return false
    end
    local moved = _take_plundered_out(player_key, spell_name, resting_pile)
    if moved then
        State.banish_cards(player_key, opponent, spell_name, { from = "discard", source = source or "Spell Plunder" })
    end
    return moved
end
Spells._banish_plundered = _banish_plundered

---A plundered spell that was COUNTERED goes back to its OWNER'S DISCARD.
---
---🔴 RULED BY THE SESSION OWNER, S31: "extend the Runefold ruling -- don't
---banish." Spell Plunder reads "after resolving its effects, banish that
---spell"; a countered cast resolves none of them, so the banish clause never
---triggers -- the identical reading `Legacies.play_runefold_spell` already
---applies to its own card (effects/legacies.lua, `if not cancelled then
---_banish() end`), and detected the identical way, off `result.cancelled`.
---
---🔴 WHERE IT DIFFERS FROM RUNEFOLD, AND WHY. Runefold's card is the CASTER'S
---OWN, so its countered spell simply stays where `play_spell`'s tail put it --
---the caster's discard -- and Runefold does nothing at all. This card's is the
---OPPONENT'S. Leaving it in the caster's discard would be exactly the permanent,
---silent transfer `_banish_plundered`'s header exists to prevent: re-shuffleable
---and re-playable by the thief. Their hand is worse still. So the card is moved
---one pile further than Runefold moves it, to the pile it would have reached if
---its owner had cast it -- the OPPONENT's discard. Both halves of the ruling are
---load-bearing: don't banish (it never resolved), and don't keep (it is not
---yours).
---@param player_key string the caster
---@param opponent string the card's owner
---@param spell_name string
---@param resting_pile string|nil see `_banish_plundered`
---@return boolean moved
local function _return_plundered_uncast(player_key, opponent, spell_name, resting_pile)
    return _take_plundered_back(player_key, spell_name, resting_pile, State.players[opponent].discard)
end

-- Spell Plunder: play basic/elite spell from opponent discard free, banish after.
-- DELEGATING (Spells.DELEGATING_TARGET_EFFECTS): targets[2..] belong to the
-- nested cast, which gates Spell Immunity itself — so this resolver is ASYNC,
-- and the banish tail rides play_spell's completion callback.
_resolvers["spell_plunder"] = function(_def, targets, player_key, on_complete)
    local spell_name = targets[1]
    if not spell_name then
        return
    end

    local opponent = (player_key == "player1") and "player2" or "player1"

    -- Find in opponent discard, validate basic/elite spell
    local opp_discard = State.players[opponent].discard
    local found_idx = nil
    for i, c in ipairs(opp_discard) do
        if c == spell_name then
            found_idx = i
            break
        end
    end
    if not found_idx then
        -- S31 Stage B fix round F12 — SAY SO. Reachable from a seat: the recall
        -- door walks this card's slot BEFORE `_skill_resolvers["spell_recall"]`
        -- removes the wrapper from the pile it is enumerating, so a recalled
        -- Spell Plunder offers ITSELF, and by the time this resolver looks the
        -- only copy is gone. Measured cost of that pick: 2 AP, no echo, no
        -- effect, and until this line not one word of chat. Narrowing the
        -- enumeration so the wrapper cannot appear in its own picker needs the
        -- walk to know the pile the wrapper came from -- phases.lua, not this
        -- file -- and is left as a carry-over.
        printToAll(
            "[Spell Plunder] " .. tostring(spell_name) .. " is not in your opponent's discard -- nothing is plundered.",
            { r = 1, g = 0.7, b = 0.4 }
        )
        return
    end

    local card = CARD_DB and CARD_DB[spell_name]
    if not card then
        return
    end
    if card.card_type ~= "channel" and card.card_type ~= "swift" then
        return
    end
    if card.rank and card.rank ~= "basic" and card.rank ~= "elite" then
        return
    end
    -- 🔴 S31 Stage B fix round F2 — THE RULE, not the picker's half of it. A
    -- reaction-only swift has nothing to react to when it is replayed
    -- proactively on the caster's own turn, and several of them write
    -- State.current_activation -- which here is the CASTER's -- so the debuff
    -- and its 1 AP land on the thief. `_skill_resolvers["spell_recall"]`
    -- (effects/skills.lua) refuses the identical class at the identical place
    -- and for the identical reason; the slot's `card_filter` is the seat's half,
    -- this is the one a scripted driver or Stage 3's bot meets.
    --
    -- 🔴 POSITION IS LOAD-BEARING, same as Spell Recall's. It must stay ABOVE
    -- the `table.remove` below: past that point the card has left the
    -- opponent's discard and refusing here would delete it from the game.
    if SpellsSwift and SpellsSwift.is_reaction_only and SpellsSwift.is_reaction_only(spell_name) then
        printToAll(
            "[Spell Plunder] " .. spell_name .. " is a reaction -- it cannot be played out of a discard on your turn.",
            { r = 1, g = 0.7, b = 0.4 }
        )
        return
    end

    -- 🔴 S35 F5 — THE ONE DOOR THE S34 SWEEP MISSED, and it was a live
    -- charges-and-lies played with SOMEONE ELSE'S CARD.
    --
    -- Every other door funnels through `Spells.can_play_spell`, whose
    -- `def.effect == "unimplemented"` refusal sits above the echo
    -- deduction and the discard move; Spell Recall carries its own copy
    -- (effects/skills.lua). This resolver gated on FOUR things -- found in the
    -- opponent's discard, channel/swift, basic/elite, not reaction-only -- and
    -- never once asked whether the def was implemented. MEASURED before this
    -- line, dispatching { "Salvage", "player2" }: valid = true, caster echo
    -- 20 -> 17, and the opponent's Salvage moved PERMANENTLY from their discard
    -- to their banish with zero chat output. The nested `Spells.play_spell`
    -- did refuse the cast -- correctly, pre-charge -- but by then the card had
    -- already left the discard, so `finish_plunder`'s banish tail ate it.
    --
    -- 🔴 POSITION IS LOAD-BEARING, identical to the reaction-only guard above
    -- and to Spell Recall's copy: ABOVE the `table.remove`. Below it the card
    -- has left the opponent's discard and a refusal would delete it from the
    -- game.
    --
    -- AND IT PRINTS. Every sibling refusal in this resolver says why (the
    -- not-in-discard branch, the reaction-only branch), and Chaotic Impulse
    -- (effects/legacies.lua) answers the identical `result.valid == false`
    -- shape by putting the card back AND printing the reason. A silent refusal
    -- here reads to the seat as an engine fault: they paid 3 echo for Spell
    -- Plunder and nothing at all happened.
    local plundered_def = Spells.DEFINITIONS and Spells.DEFINITIONS[spell_name]
    if plundered_def and plundered_def.effect == "unimplemented" then
        printToAll(
            "[Spell Plunder] " .. spell_name .. " is not implemented in the engine yet -- it stays in the discard.",
            { r = 1, g = 0.7, b = 0.4 }
        )
        return
    end

    -- Remove from opponent discard, add to caster hand
    table.remove(opp_discard, found_idx)
    table.insert(State.players[player_key].hand, spell_name)

    local activation = State.current_activation
    if not activation then
        -- Unreachable through play_spell (can_play_spell demands an
        -- activation), but the card has already left the opponent's discard, so
        -- still honour "banish that spell" rather than stranding it in hand.
        -- The card was inserted into the caster's HAND two statements above and
        -- nothing has moved it since, so name that pile (F4).
        _banish_plundered(player_key, opponent, spell_name, "hand")
        return
    end

    -- Play it free
    local saved_channel = activation.channel_played
    -- S31 Stage B fix round F11 — THE COUNTER IS SAVED TOO, byte for byte what
    -- the twin `finish_ripple` has always done. Restoring `channel_played`
    -- alone left `channels_played_from_hand` carrying the nested cast's
    -- increment, and `Spells.can_play_spell`'s Dual Spell branch refuses a
    -- second channel from hand on `played >= 2` -- so a Dual Spell bearer lost
    -- their second channel to Spell Plunder while keeping it through Rippling
    -- Potential's identical free replay. Two cards, one printed clause, two
    -- different numbers of channels.
    local saved_channels_from_hand = activation.channels_played_from_hand
    -- S31 Stage B fix round F18 — RESTORE, NEVER BLANKET-CLEAR. Both nested
    -- doors wrote `_free_next_spell = false` on their terminal rather than
    -- putting back what was there on entry, which is the defect
    -- effects/legacies.lua records as already ruled and fixed in Chaotic Impulse
    -- ("(c) `_free_next_spell` was cleared to `false` unconditionally rather
    -- than restored, so a nested free-cast lost an outer grant"). Doors 7 and 8
    -- took the scoped-string half of that fix and not the restore half.
    --
    -- ⚠️ `saved_free` IS NOT ALWAYS NIL, and the review finding that asked for
    -- this said it was. MEASURED against source: `Spells.get_echo_cost` READS
    -- the flag and never consumes it, and Spell Plunder is an elite CHANNEL --
    -- so Echo of Sarstan, which tutors a basic/elite channel and casts it with
    -- the grant still up, reaches this resolver with `_free_next_spell` already
    -- set to the caster's key. On that path the old blanket clear was consuming
    -- Echo's grant on Echo's behalf, and Echo restores its own saved value in
    -- its play_spell callback a few frames later either way. What changes is
    -- only the window in between -- and handing a grant back to the effect that
    -- owns it, rather than clearing it for them, is exactly what the ruling
    -- above says to do.
    --
    -- On the ordinary paths (a drag, Spell Recall) `saved_free` is nil and
    -- nothing observable changes at all.
    local saved_free = activation._free_next_spell
    activation.channel_played = false
    activation.channels_played_from_hand = 0
    -- Scope the free-cast flag to THIS caster rather than the blanket `true`:
    -- the callback below turns the nested cast's counter-spell window into a
    -- LIVE one, and an unscoped flag would price the OPPONENT's counter-swift
    -- at 0 echo too (Spells.get_echo_cost documents the same hazard).
    --
    -- ⚠️ S31 Stage B WIDENS THAT WINDOW. It now also spans the nested card's
    -- OWN target picker, which is open for as long as the seat takes to answer
    -- it. Deliberate: the flag is what makes the replayed spell free, and the
    -- picker is raised before the cast. The `player_key` scoping is what keeps
    -- that window harmless, which is why it is not a `true`.
    activation._free_next_spell = player_key
    -- S73 F2 (revB-rules MAJOR-2): the plain-data half of `finish_plunder`,
    -- for a reload anywhere inside the nested cast -- the flags it restores and
    -- the stolen card it sends home (Spells.open_nested_cast).
    local nested_rec = Spells.open_nested_cast(activation, player_key, {
        _free_next_spell = saved_free,
        channel_played = saved_channel,
        channels_played_from_hand = saved_channels_from_hand,
    }, { opponent = opponent, card_name = spell_name })

    -- THE ONE TERMINAL, shared by every exit below. One-shot guarded (G7)
    -- because it is reachable from inside a decision drain's pcall, where a
    -- downstream throw re-advances the drain and would otherwise banish twice
    -- and complete twice.
    --
    -- 🔴 THE `channel_played` RESTORE IS NOW UNCONDITIONAL, AND THAT IS A FIX.
    -- It read `if not saved_channel then activation.channel_played =
    -- saved_channel end` -- which assigns `false` only when the value is
    -- ALREADY false, and is skipped entirely when it is true: a no-op in both
    -- branches. Reached through play_spell, `saved_channel` is ALWAYS true (the
    -- wrapper is a channel and play_spell sets the flag before dispatching), so
    -- the dead branch was invisible whenever the replayed card was also a
    -- channel -- the nested play_spell re-set the flag itself. Replay a SWIFT
    -- and nothing set it: the caster kept a second channel that activation.
    -- Rippling Potential's twin restores unconditionally and always has.
    --
    -- ⚠️ UNFENCED. spec/s31_nested_doors_spec.lua's door-7 tests replay a
    -- CHANNEL throughout, so none of them goes red if this line reverts; the
    -- spec author said so explicitly. It is repaired here rather than left
    -- alone because Stage B's cancel path needs a correct restore anyway, and
    -- two different restores in one resolver is how the dead branch survived.
    --
    -- 🔴 `resting_pile` IS TRACKED, NOT GUESSED (F4). It starts at "hand" --
    -- where the `table.insert` above this block put the card -- and only a
    -- play_spell that actually took it moves it on. See `_banish_plundered`.
    local resting_pile = "hand"
    -- 🔴 RULING 3, THE FLAG. Set only from the nested cast's own result, and
    -- only for a cast that was COUNTERED. It starts false so every exit that
    -- never reached `play_spell` at all -- no activation, a cancelled or refused
    -- picker -- keeps the banish it has always taken.
    --
    -- ⚠️ AND THAT ASYMMETRY IS NOT SETTLED. By the ruling's own reasoning ("a
    -- countered spell never resolved, so 'after resolving its effects' never
    -- triggers") a plundered card whose picker was CANCELLED resolved nothing
    -- either, and is banished anyway. It is left alone because the owner ruled
    -- on the countered case and only that one; flagged here rather than
    -- silently widened.
    local countered = false
    local tail_ran = false
    local function finish_plunder()
        if tail_ran then
            return
        end
        tail_ran = true
        Spells.close_cast_tail(nested_rec)
        if State.current_activation == activation then
            activation._free_next_spell = saved_free
            activation.channel_played = saved_channel
            activation.channels_played_from_hand = saved_channels_from_hand
        end
        -- ONE OF THE TWO RUNS ON EVERY EXIT, including a cancelled pick: see
        -- `_banish_plundered`'s header. By the time any picker can open, the
        -- card has already left the opponent's discard and is sitting in the
        -- caster's hand, so a cancel that merely returned would hand the thief
        -- a permanent copy of the opponent's spell.
        --
        -- 🔴 A COUNTERED CAST IS NOT BANISHED (S31, ruling 3) -- it goes home to
        -- its owner's discard. Not the caster's, which is theft, and not the
        -- caster's hand, which is worse theft. See `_return_plundered_uncast`.
        if countered then
            _return_plundered_uncast(player_key, opponent, spell_name, resting_pile)
            -- S223: home in its owner's discard -- Expropriate's replay may take it from there.
            Spells.run_after_cancel(player_key, spell_name, opponent, function()
                if on_complete then
                    on_complete()
                end
            end)
            return
        end
        _banish_plundered(player_key, opponent, spell_name, resting_pile)
        if on_complete then
            on_complete()
        end
    end

    -- The tail MUST run after the nested cast completes, not after
    -- play_spell returns: the nested cast suspends whenever a target has Spell
    -- Immunity, and a straight-line tail then searched the discard before the
    -- card was in it and left the opponent's spell in the caster's discard for
    -- good.
    local function cast(spell_targets)
        Spells.play_spell(player_key, spell_name, spell_targets, function(result)
            -- WHERE THE CARD ENDED UP, read off play_spell's own answer rather
            -- than assumed (F4). `valid = false` is the only shape that never
            -- touched the card -- can_play_spell refused it, or the echo
            -- deduction failed -- and it is still in hand. Every other answer,
            -- INCLUDING a countered `{ valid = true, cancelled = true }`, went
            -- through post_resolved, which puts it on the discard (S138: it
            -- was held out of the hand from the payment, Spells.hold_cast_card,
            -- and Spells.take_cast_card settles it).
            --
            if result and result.valid == false then
                resting_pile = "hand"
            else
                resting_pile = "discard"
            end
            -- 🔴 RULING 3, THE DETECTION -- byte for byte what
            -- `Legacies.play_runefold_spell` reads for the identical clause on
            -- its own card (effects/legacies.lua, S28 Stage E). `cancelled` is
            -- ADDITIVE on play_spell's result: a countered cast still reports
            -- `valid = true` because it WAS legally played and the echo WAS
            -- spent. So this is a second, independent question from the
            -- `valid == false` one above, not an else-arm of it.
            countered = (result and result.cancelled) and true or false
            finish_plunder()
        end)
    end

    -- Collect spell targets (targets[2+])
    local scripted = {}
    for i = 2, #targets do
        table.insert(scripted, targets[i])
    end

    -- 🔴 THE SCRIPTED SLICE SHORT-CIRCUITS, exactly as Echo of Sarstan's door
    -- does. `targets[2..]` IS the nested cast's positional array; a bot, a
    -- replay driver, Spell Recall's resolver and every pre-existing spec for
    -- this card supply it whole, and a driver that already named where the
    -- replayed spell goes must not be asked to name it again. Only an EMPTY
    -- slice -- which is what a seat's own walk produces, since this card's
    -- target_slots list stops at the card name -- routes to a picker.
    if scripted[1] then
        cast(scripted)
        return true
    end

    -- S31 Stage B, CAST DOOR 7. Route the NESTED cast through the replayed
    -- card's own target shape instead of casting it at an empty array.
    --
    -- 🔴 OUR OWN on_cancel AND on_refused, NOT THE WALK'S DEFAULTS. Spell
    -- Plunder is DRAGGED, so `Bridge.capture_spell_drop` is armed for the
    -- WRAPPER while this nested picker is open. The walk's default abort branch
    -- calls `Bridge.release_spell_drop()`, which would fly the outer card home
    -- mid-resolution while the outer cast still logically discards it -- the
    -- reported stranded-card bug with the sign flipped. Supplying both keys
    -- keeps the walk off that branch; the wrapper's OWN slot-1 walk (raised by
    -- Phases._action_spell with no opts) still takes it, which is the one
    -- moment the drag is genuinely ours to send home.
    local inner_def = Spells.DEFINITIONS and Spells.DEFINITIONS[spell_name]
    local pick_opts = {
        on_targets = function(picked)
            cast(picked or {})
        end,
        on_cancel = function()
            printToAll(
                "[Spell Plunder] " .. spell_name .. " was not cast -- it is banished unplayed.",
                { r = 1, g = 0.7, b = 0.4 }
            )
            finish_plunder()
        end,
        on_refused = function()
            finish_plunder()
        end,
    }
    if inner_def and inner_def.target_slots then
        Phases._walk_target_slots(player_key, spell_name, inner_def, pick_opts)
        return true
    end
    if inner_def and inner_def.target_filter then
        Phases._prompt_spell_target(player_key, spell_name, inner_def, pick_opts)
        return true
    end

    -- A targetless spell (Death's Call damages the whole board and reads no
    -- targets at all): cast it as this resolver always has.
    cast({})
    return true
end

-- =========================================================
-- S215 (Mad Jonru stage 5): playing a spell out of a discard pile -- the door
-- =========================================================
-- Reclaim Spell (Epitaph Librarian) plays "a basic or elite spell from its owner's discard pile" and banishes it
-- after resolving; Expropriate (stage 11) replays a cancelled spell through the same door ("free", no banish).
-- Spell Plunder's shape: the card is staged into the caster's hand and played through Spells.play_spell (so the
-- price, the cost reducers, the counter window and the spell-played reactions are the ordinary cast's), its target
-- picker is the card's own walk, and the card's fate is decided by the cast's own result:
--   resolved             -> banished into its OWNER's banish pile (the seam reports it), unless `banish_after` is
--                           false, when it goes back to its owner's discard;
--   cancelled (countered) -> its owner's discard (ruling 17: "a cancelled one stays in the discard"); echo spent;
--   refused / picker cancelled -> its owner's discard, nothing spent.
-- The physical card never leaves its owner's discard pile until the banish (Bridge.move_card_from_discard_to_banish).
-- `extra_channel`: the cast ignores the activation's one-channel limit and does not count toward it (the flags are
-- saved and put back, Spell Plunder's way). A reload inside the cast: the nested record (Spells.open_nested_cast,
-- `uncast_home`) sends a card still in the caster's hand home to its owner's discard and banishes a resolved one.

---Why `pk` cannot play `name` from `owner_pk`'s discard pile right now (nil: it can).
---@param pk string the caster
---@param owner_pk string the discard pile's seat
---@param name string
---@param opts table|nil `{ free = bool, extra_channel = bool }`
---@return string|nil reason
function Spells.cast_from_discard_refusal(pk, owner_pk, name, opts)
    opts = type(opts) == "table" and opts or {}
    local act = State.current_activation
    local pdata = State.players and State.players[pk]
    local odata = State.players and State.players[owner_pk]
    if not (act and pdata and odata) then
        return "no activation"
    end
    if Spells.spell_ban and Spells.spell_ban() then
        return "no spell may be played this activation"
    end
    local found = false
    for _, c in ipairs(odata.discard or {}) do
        if c == name then
            found = true
            break
        end
    end
    if not found then
        return "not in the discard pile"
    end
    local card = CARD_DB and CARD_DB[name]
    if not card or (card.card_type ~= "channel" and card.card_type ~= "swift") then
        return "not a spell"
    end
    -- S223: Expropriate's replay ("play that spell") is any rank (`any_rank`).
    if not opts.any_rank and card.rank ~= "basic" and card.rank ~= "elite" then
        return "only a basic or elite spell"
    end
    if SpellsSwift and SpellsSwift.is_reaction_only and SpellsSwift.is_reaction_only(name) then
        return "a reaction cannot be played out of a discard pile"
    end
    local def = Spells.DEFINITIONS[name]
    if not def or def.effect == "unimplemented" then
        return "not implemented in the engine yet"
    end
    -- The real cast gate, against a staged copy in the caster's hand (Runefold's _can_free_cast).
    local saved_free, saved_channel, saved_count, saved_grant =
        act._free_next_spell, act.channel_played, act.channels_played_from_hand, act._extra_channel_for
    if opts.free then
        act._free_next_spell = pk
    end
    if opts.extra_channel then
        act.channel_played = false
        act.channels_played_from_hand = 0
    end
    -- S223: `grant_extra` -- RB p14's extra channel (Spells.extra_channel_holds): a channel in any activation, not
    -- counted toward the limit (Expropriate's replay in the enemy's activation).
    if opts.grant_extra and card.card_type == "channel" then
        act._extra_channel_for = pk
    end
    table.insert(pdata.hand, name)
    local ok, res = pcall(Spells.can_play_spell, pk, name)
    for i = #pdata.hand, 1, -1 do
        if pdata.hand[i] == name then
            table.remove(pdata.hand, i)
            break
        end
    end
    act._free_next_spell, act.channel_played, act.channels_played_from_hand = saved_free, saved_channel, saved_count
    act._extra_channel_for = saved_grant
    if not ok then
        return "validation failed"
    end
    if res and res.valid then
        return nil
    end
    return (res and res.reason) or "refused"
end

---Play `name` out of `owner_pk`'s discard pile for `pk` (see the section header). `on_done(result)` runs exactly
---once: `{ valid = false, reason }` (nothing spent, the card where it was), or `{ valid = true, cancelled = bool,
---banished = bool }`.
---@param pk string
---@param owner_pk string
---@param name string
---@param opts table|nil `{ source = label, free = bool, extra_channel = bool, banish_after = bool (default true),
---  targets = the nested cast's targets (a scripted driver; nil raises the card's own picker) }`
---@param on_done fun(result: table)|nil
function Spells.cast_from_discard(pk, owner_pk, name, opts, on_done)
    opts = type(opts) == "table" and opts or {}
    local source = opts.source or "Discard cast"
    local reported = false
    local function report(r)
        if reported then
            return
        end
        reported = true
        if on_done then
            on_done(r)
        end
    end
    local why = Spells.cast_from_discard_refusal(pk, owner_pk, name, opts)
    if why then
        if printToAll then
            printToAll("[" .. source .. "] " .. tostring(name) .. " cannot be played: " .. why .. ".", _REFUSE_COLOR)
        end
        report({ valid = false, reason = why })
        return
    end
    local act = State.current_activation
    local pdata, odata = State.players[pk], State.players[owner_pk]
    -- Point of no return: out of the owner's discard, staged in the caster's hand.
    for i, c in ipairs(odata.discard) do
        if c == name then
            table.remove(odata.discard, i)
            break
        end
    end
    table.insert(pdata.hand, name)
    -- S215 fix round: `spell_played` is saved and put back with the channel flags. It is the activation owner's
    -- "a spell that counts was played" (the bot's one-spell budget, Bot.castable_spells; Spell Focus's
    -- "before the activation's spell"); a cast that does not count toward the limit must not spend it. The rule
    -- readers of "you played a spell this activation" (Spell Strike, For Hate's Sake's quicken) read the per-seat
    -- `spells_played_by` / `channels_played_by`, which the cast keeps.
    local saved = {
        _free_next_spell = act._free_next_spell,
        channel_played = act.channel_played,
        channels_played_from_hand = act.channels_played_from_hand,
        spell_played = act.spell_played,
        _extra_channel_for = act._extra_channel_for,
    }
    if opts.free then
        act._free_next_spell = pk
    end
    if opts.extra_channel then
        act.channel_played = false
        act.channels_played_from_hand = 0
    end
    -- S223: the extra-channel grant (see the refusal); spent by the cast's payment, restored by `finish`.
    local granted = opts.grant_extra and CARD_DB[name] and CARD_DB[name].card_type == "channel" or false
    if granted then
        act._extra_channel_for = pk
    end
    local keys = opts.extra_channel
            and {
                "_free_next_spell",
                "channel_played",
                "channels_played_from_hand",
                "spell_played",
            }
        or { "_free_next_spell" }
    if granted then
        keys[#keys + 1] = "_extra_channel_for"
    end
    local nested_rec = Spells.open_nested_cast(act, pk, saved, {
        opponent = owner_pk,
        card_name = name,
        uncast_home = true,
        discard_home = opts.banish_after == false or nil,
    }, keys)
    -- S194: a card in a discard pile is public.
    -- S219 (L2): the seat's name (GameLog.seat), never its key, and whose pile.
    if GameLog and GameLog.note then
        local seat = (GameLog.seat and GameLog.seat(pk)) or tostring(pk)
        local pile = (owner_pk == pk) and "their own discard pile"
            or (((GameLog.seat and GameLog.seat(owner_pk)) or tostring(owner_pk)) .. "'s discard pile")
        pcall(GameLog.note, source .. ": " .. seat .. " plays " .. tostring(name) .. " from " .. pile)
    end
    local resting = "hand"
    local tail_ran = false
    ---@param outcome string "refused" | "cancelled" | "resolved"
    ---@param reason string|nil
    local function finish(outcome, reason)
        if tail_ran then
            return
        end
        tail_ran = true
        Spells.close_cast_tail(nested_rec)
        if State.current_activation == act then
            act._free_next_spell = saved._free_next_spell
            if opts.extra_channel then
                act.channel_played = saved.channel_played
                act.channels_played_from_hand = saved.channels_played_from_hand
                act.spell_played = saved.spell_played
            end
            if granted then
                act._extra_channel_for = saved._extra_channel_for
            end
        end
        if outcome == "refused" then
            _return_plundered_uncast(pk, owner_pk, name, resting)
            report({ valid = false, reason = reason or "not played" })
            return
        end
        if outcome == "cancelled" or opts.banish_after == false then
            _return_plundered_uncast(pk, owner_pk, name, resting)
            local r = { valid = true, cancelled = outcome == "cancelled", banished = false }
            if outcome == "cancelled" then
                -- S223: the cancelled card is home in its owner's pile now -- Expropriate's replay may take it
                -- from there.
                Spells.run_after_cancel(pk, name, owner_pk, function()
                    report(r)
                end)
                return
            end
            report(r)
            return
        end
        local banished = _banish_plundered(pk, owner_pk, name, resting, source)
        if banished and Bridge and Bridge.move_card_from_discard_to_banish then
            pcall(Bridge.move_card_from_discard_to_banish, owner_pk, name)
        end
        if banished and printToAll then
            printToAll(source .. ": " .. tostring(name) .. " is banished.", { r = 0.8, g = 0.8, b = 0.8 })
        end
        if owner_pk == pk then
            -- Molech's Augury: "a spell played from YOUR discard pile" (Spell Recall's gate)
            Events.fire("on_spell_played_from_discard", { player_key = pk, card_name = name })
        end
        report({ valid = true, cancelled = false, banished = banished })
    end
    local function cast(targets)
        local tails_before = #Spells._open_tails
        local ok_cast, err = pcall(Spells.play_spell, pk, name, targets or {}, function(result)
            if result and result.valid == false then
                resting = "hand"
                finish("refused", result.reason)
                return
            end
            resting = "discard"
            finish((result and result.cancelled) and "cancelled" or "resolved")
        end)
        if not ok_cast then
            if printToAll then
                printToAll("[" .. source .. "] the cast failed: " .. tostring(err), _REFUSE_COLOR)
            end
            if not tail_ran then
                Spells.drop_cast_tails_after(tails_before)
                -- where the card is now: a throw before the payment leaves it in the hand
                local in_hand = false
                for _, c in ipairs(pdata.hand) do
                    if c == name then
                        in_hand = true
                    end
                end
                resting = in_hand and "hand" or "discard"
                finish("refused", "the cast failed")
            end
        end
    end
    if type(opts.targets) == "table" then
        cast(opts.targets)
        return
    end
    local def = Spells.DEFINITIONS[name]
    local pick_opts = {
        on_targets = function(picked)
            cast(picked or {})
        end,
        on_cancel = function()
            if printToAll then
                printToAll("[" .. source .. "] " .. tostring(name) .. " was not played.", { r = 1, g = 0.7, b = 0.4 })
            end
            finish("refused", "cancelled")
        end,
        on_refused = function()
            finish("refused", "no target")
        end,
    }
    if def.target_slots then
        Phases._walk_target_slots(pk, name, def, pick_opts)
        return
    end
    if def.target_filter then
        Phases._prompt_spell_target(pk, name, def, pick_opts)
        return
    end
    cast({})
end

---The spells Reclaim Spell may offer `pk` from `owner_pk`'s discard right now: each name once, in pile order, that
---the door would play (Spells.cast_from_discard_refusal, the limit ignored).
---@param pk string
---@param owner_pk string
---@return string[]
function Spells.reclaim_candidates(pk, owner_pk)
    local out, seen = {}, {}
    local odata = State.players and State.players[owner_pk]
    for _, name in ipairs((odata and odata.discard) or {}) do
        if type(name) == "string" and not seen[name] then
            seen[name] = true
            if
                Spells.cast_from_discard_refusal(pk, owner_pk, name, { extra_channel = true }) == nil
                and Spells.spell_target_live(pk, name)
            then
                out[#out + 1] = name
            end
        end
    end
    return out
end

---S215 fix round: can `pk` aim spell `name` at anything right now? The engine's own target probe, as the reaction
---offer uses it (SpellsSwift.is_reaction_live): a slot list asks its FIRST slot (Phases._slot_has_candidates: an
---optional or `skip` slot is always answerable), the one-slot sugar asks Phases._get_valid_spell_targets, a spell
---with no target is live. A probe that throws falls open (true), as there. Reclaim Spell's list reads it ("each
---spell its seat could play right now": Dark Bindings with no basic enemy is not one).
---@param pk string
---@param name string
---@return boolean
function Spells.spell_target_live(pk, name)
    local def = Spells.DEFINITIONS and Spells.DEFINITIONS[name]
    if type(def) ~= "table" or not Phases then
        return true
    end
    if type(def.target_slots) == "table" then
        local slot = def.target_slots[1]
        if slot == nil or not Phases._slot_has_candidates then
            return true
        end
        local ok, answerable = pcall(Phases._slot_has_candidates, pk, def, slot, nil)
        if not ok then
            return true
        end
        if not answerable then
            return false
        end
        -- S295 (g105p2): and the mandatory UNIT slots after it, given an answer to the slots before. Trial of
        -- Stone's slot 1 (any ally that may attack) always had a candidate, so it was offered with no enemy in
        -- melee reach of any ally -- its slot 2 -- and the cast could only be cancelled.
        return Spells._unit_slots_answerable(pk, name, def)
    end
    if def.target_filter and Phases._get_valid_spell_targets then
        local ok, list = pcall(Phases._get_valid_spell_targets, pk, def)
        if not ok or type(list) ~= "table" then
            return true
        end
        return #list > 0
    end
    return true
end

---S295: can the leading run of mandatory UNIT slots of `def` be answered in order -- some candidate for slot 1 such
---that slot 2 has a candidate given it, and so on? Each slot's candidates are the walk's own (Phases._unit_slot_synth +
---Phases._get_valid_spell_targets, the answers so far in scope). The walk stops (answerable) at the first slot that is
---not a unit slot, is optional or carries `skip`: those are never probed here, as Phases._slot_has_candidates treats
---them. Anything the engine cannot evaluate falls open (true), the probe's documented direction.
---@param pk string
---@param name string
---@param def table
---@return boolean
function Spells._unit_slots_answerable(pk, name, def)
    local slots = def.target_slots
    if not (Phases and Phases._unit_slot_synth and Phases._get_valid_spell_targets) then
        return true
    end
    local budget = 400
    local function walk(i, answers)
        local slot = slots[i]
        if type(slot) ~= "table" or slot.kind ~= "unit" or slot.optional or slot.skip ~= nil then
            return true
        end
        local oks, synth = pcall(Phases._unit_slot_synth, name, def, slot, i, answers, {}, nil, pk)
        if not (oks and type(synth) == "table") then
            return true
        end
        local okt, list = pcall(Phases._get_valid_spell_targets, pk, synth)
        if not (okt and type(list) == "table") then
            return true
        end
        for _, x in ipairs(list) do
            local uid = type(x) == "table" and (x.unit_id or x.id) or x
            if type(uid) == "string" then
                budget = budget - 1
                if budget <= 0 then
                    return true
                end
                local nxt = {}
                for k, v in ipairs(answers) do
                    nxt[k] = v
                end
                nxt[i] = uid
                if walk(i + 1, nxt) then
                    return true
                end
            end
        end
        return false
    end
    local ok, r = pcall(walk, 1, {})
    return (not ok) or (r and true or false)
end

---S215 Reclaim Spell: the offer, raised from the defeat's drain of an enemy defeated during the bearer `bid`'s
---activation, to the seat `pk` that controls it. `done` (the drain's continuation) runs once, after the whole cast.
---The prompt is the generic `ability_choice` (source "Reclaim Spell"): one row per castable spell with its price,
---and Decline; a pick raises the spell's own target picker, then the cast. An undriven bot seat is not asked. A
---reload at the offer loses it (Flow class B); inside the cast, the nested record settles the card.
---@param bid string
---@param pk string
---@param owner_pk string the defeated enemy's owner
---@param done fun()|nil
function Spells.reclaim_spell_offer(bid, pk, owner_pk, done)
    local fired = false
    local function fin()
        if fired then
            return
        end
        fired = true
        if done then
            done()
        end
    end
    local act = State.current_activation
    if not act or act.unit_id ~= bid or not State.units[bid] then
        fin()
        return
    end
    if State.bot_undriven and State.bot_undriven(pk) then
        fin()
        return
    end
    local names = Spells.reclaim_candidates(pk, owner_pk)
    if #names == 0 then
        fin()
        return
    end
    local options = {}
    for _, n in ipairs(names) do
        local okc, cost = pcall(Spells.get_echo_cost, pk, n)
        local price = (okc and tonumber(cost)) or Config.printed_echo_cost(n)
        options[#options + 1] = { key = n, label = n .. " (" .. tostring(price) .. " echo)" }
    end
    options[#options + 1] = { key = "decline", label = "Decline", decline = true }
    local card = State.units[bid].card_name or "Reclaim Spell"
    Templates.ability_choice({
        player_key = pk,
        unit_id = bid,
        source = "Reclaim Spell",
        card_name = card,
        title = "Reclaim Spell: play a spell from the enemy's discard pile?",
        text = card
            .. " defeated an enemy: you may play a basic or elite spell from its owner's discard pile (paid; it does"
            .. " not count toward your channel limit), then it is banished.",
        options = options,
        default = "decline",
        data = { owner = owner_pk },
        live = function()
            return State.current_activation == act and State.units[bid] ~= nil
        end,
        on_choice = function(key)
            if key == nil or key == "decline" then
                fin()
                return
            end
            Spells.cast_from_discard(pk, owner_pk, key, { source = "Reclaim Spell", extra_channel = true }, function()
                fin()
            end)
        end,
    })
end

-- Rippling Potential: search deck for 2 different basic/elite channels, add to hand, play one free.
-- DELEGATING (Spells.DELEGATING_TARGET_EFFECTS), NOT an anchor: targets[1..3]
-- are card names but targets[4..] belong to the nested cast, which gates Spell
-- Immunity itself. Filed as an anchor until 2026-08-06, so one immune nested
-- target used to void the deck search as well.
_resolvers["rippling_potential"] = function(_def, targets, player_key, on_complete)
    local card1 = targets[1]
    local card2 = targets[2]
    local card_to_play = targets[3]
    -- S295 (g098p2): "Search your deck for UP TO two different ... channels" -- one card is a legal search. A
    -- skipped second pick arrives as the slot's "" placeholder (or nil from a scripted caller).
    if card2 == "" then
        card2 = nil
    end
    if not card1 or card1 == "" then
        return
    end

    -- Validate both are different basic/elite channels in deck
    local function valid_channel(cn)
        local c = CARD_DB and CARD_DB[cn]
        return c and c.card_type == "channel" and (c.rank == "basic" or c.rank == "elite")
    end
    if not valid_channel(card1) or (card2 ~= nil and not valid_channel(card2)) then
        return
    end
    if card1 == card2 then
        return
    end
    if card_to_play == "" then
        card_to_play = nil
    end

    -- Remove both from deck
    local r1 = Phases._remove_from_deck(player_key, card1)
    local r2 = card2 ~= nil and Phases._remove_from_deck(player_key, card2) or nil
    if not r1 and not r2 then
        return
    end

    -- Add both to hand
    if r1 then
        table.insert(State.players[player_key].hand, card1)
    end
    if r2 then
        table.insert(State.players[player_key].hand, card2)
    end

    -- CA-44: BOTH takes before the shuffle. Mirroring one card at a time would
    -- resync the other straight back into the deck while it is already in hand.
    local taken = {}
    if r1 then
        table.insert(taken, card1)
    end
    if r2 then
        table.insert(taken, card2)
    end
    Phases.mirror_deck_takes_to_hand(player_key, taken)

    -- Free play one
    if card_to_play and State.current_activation then
        local activation = State.current_activation
        local saved_channel = activation.channel_played
        local saved_channels_from_hand = activation.channels_played_from_hand
        -- S31 Stage B fix round F18 — RESTORE, NEVER BLANKET-CLEAR. The twin of
        -- the same line in `_resolvers["spell_plunder"]`; the argument, the
        -- ruling it comes from and the "nothing observable changes today"
        -- caveat are all written out there.
        local saved_free = activation._free_next_spell
        activation.channel_played = false
        activation.channels_played_from_hand = 0
        -- Caster-scoped, not the blanket `true` — see spell_plunder above. S31
        -- Stage B widens the window to cover the nested card's own picker too;
        -- the scoping is what keeps that harmless.
        activation._free_next_spell = player_key
        -- S73 F2 (revB-rules MAJOR-2): the flags `finish_ripple` restores, as
        -- plain data for a reload inside the nested cast (its picker, its own
        -- drain's prompts). The searched cards stay where they are: the search
        -- has happened (see below).
        local nested_rec = Spells.open_nested_cast(activation, player_key, {
            _free_next_spell = saved_free,
            channel_played = saved_channel,
            channels_played_from_hand = saved_channels_from_hand,
        }, nil)

        -- THE ONE TERMINAL, shared by every exit below, one-shot guarded (G7)
        -- because it is reachable from inside a decision drain's pcall.
        --
        -- 🔴 THE SEARCH IS NOT UNDONE ON A CANCEL. "Search your deck ... add
        -- them to your hand. Shuffle your deck" has already HAPPENED by the
        -- time any picker can open -- it is printed text, and it is a separate
        -- effect of this card from the free cast (the doctrine
        -- spec/effects/spells_spec.lua already pins for an immune nested
        -- target: an immunity "does not void Rippling Potential's deck
        -- search"). Only the cast is abandoned, and only the flags are put back.
        local tail_ran = false
        local function finish_ripple()
            if tail_ran then
                return
            end
            tail_ran = true
            Spells.close_cast_tail(nested_rec)
            if State.current_activation == activation then
                activation._free_next_spell = saved_free
                activation.channel_played = saved_channel
                activation.channels_played_from_hand = saved_channels_from_hand
            end
            if on_complete then
                on_complete()
            end
        end

        -- Same ordering hazard as spell_plunder: the nested cast suspends on a
        -- Spell Immunity prompt, so the flag restore has to ride the completion
        -- callback or it unscopes the free cast while the window is still open.
        local function cast(spell_targets)
            Spells.play_spell(player_key, card_to_play, spell_targets, finish_ripple)
        end

        local scripted = {}
        for i = 4, #targets do
            table.insert(scripted, targets[i])
        end

        -- 🔴 THE SCRIPTED SLICE SHORT-CIRCUITS -- `targets[4..]` IS the nested
        -- cast's positional array, and a driver that supplied one must not be
        -- prompted for it again. See the twin note in spell_plunder; only an
        -- EMPTY slice (what a seat's own three-slot walk produces) routes to a
        -- picker.
        if scripted[1] then
            cast(scripted)
            return true
        end

        -- S31 Stage B, CAST DOOR 8. Route the nested cast through the replayed
        -- card's own target shape. OUR OWN on_cancel / on_refused for the same
        -- reason Spell Plunder needs them: this card is DRAGGED, its
        -- Bridge.capture_spell_drop is armed for the WRAPPER while this picker
        -- is open, and the walk's default abort branch would release it and fly
        -- the outer card home mid-resolution.
        local inner_def = Spells.DEFINITIONS and Spells.DEFINITIONS[card_to_play]
        local pick_opts = {
            on_targets = function(picked)
                cast(picked or {})
            end,
            on_cancel = function()
                printToAll(
                    "[Rippling Potential] " .. card_to_play .. " was not cast -- it stays in hand.",
                    { r = 1, g = 0.7, b = 0.4 }
                )
                finish_ripple()
            end,
            on_refused = function()
                finish_ripple()
            end,
        }
        if inner_def and inner_def.target_slots then
            Phases._walk_target_slots(player_key, card_to_play, inner_def, pick_opts)
            return true
        end
        if inner_def and inner_def.target_filter then
            Phases._prompt_spell_target(player_key, card_to_play, inner_def, pick_opts)
            return true
        end

        cast({})
        return true
    end
end

-- Call to Arms: reveal from top until attachment found, play free or add to hand, shuffle rest.
---S261 review: does `player_key`'s deck still start with `revealed` (the cards a prompt was raised on, the item
---last)? A prompt answered on a deck that has changed since would deliver another item than it named.
---@param player_key string
---@param revealed string[]
---@return boolean
local function _call_to_arms_deck_matches(player_key, revealed)
    local deck = State.players[player_key] and State.players[player_key].deck or {}
    for i, c in ipairs(revealed) do
        if deck[i] ~= c then
            return false
        end
    end
    return true
end

-- S261: the body that moves the cards, once the mode (and the ally, under "play") is known -- the pre-S261
-- resolver's body, unchanged. `choice` "play" or "hand"; `ally_id` the bearer under "play".
-- S261 review: `seen` (optional), the reveal a seat's prompt was raised on ({ revealed = {...}, item = name }): when
-- the deck no longer starts with those cards nothing moves and "stale" is returned (the caller reveals again).
local function _call_to_arms_apply(player_key, choice, ally_id, seen)
    if type(seen) == "table" and type(seen.revealed) == "table" then
        if not _call_to_arms_deck_matches(player_key, seen.revealed) then
            return "stale"
        end
    end
    local deck = State.players[player_key].deck
    local revealed = {}
    local found_item = nil

    -- Pop from top until attachment found or deck empty
    while #deck > 0 do
        local card_name = table.remove(deck, 1)
        local card = CARD_DB and CARD_DB[card_name]
        if card and card.card_type == "attachment" then
            found_item = card_name
            break
        else
            table.insert(revealed, card_name)
        end
    end

    -- Shuffle revealed non-attachment cards back into deck.
    --
    -- 🔴 S42 / CA-48: THIS LOOP MOVED, ABOVE THE EQUIP BELOW, AND THAT IS THE
    -- FIX. It used to sit under the `found_item` block, so for the whole of
    -- `EffectRegistry.equip_attachment` the engine's deck was missing every
    -- revealed card -- and a Hammerhaft's Heritage seat reaches into the deck
    -- inside that window (`on_item_equipped` -> the legacy's handler). When the
    -- tutored item was the engine's LAST listed card the list was EMPTY there:
    -- `Phases._draw_card` set `deck_empty_loss` and, outside setup,
    -- `Endgame.check_immediate_loss` ended the game -- over cards that were
    -- about to be put back, one line later. Pre-existing, not an S40 regression:
    -- the logical-only draw emptied the same list.
    --
    -- 🔴 S43 / CA-50 UPDATED THE MECHANISM BUT NOT THE REQUIREMENT. The legacy
    -- no longer draws from inside the equip: it raises a
    -- `hammerhafts_heritage_draw` prompt ("you MAY draw a card") that a seat
    -- answers later, and `Phases.draw_card` runs in the callback, long after
    -- this resolver has returned. THE RESTORE MUST STILL COME FIRST, for two
    -- reasons that both live inside the equip's window:
    --   * the prompt's `revalidate` reads `#State.players[pk].deck` AT RAISE
    --     TIME, which is inside the window. With the restore below the equip, a
    --     last-card tutor raises nothing at all and the seat silently loses the
    --     card it was owed;
    --   * under `State._decision_auto_resolver` -- every bot, every driver and
    --     most specs -- the queue is BYPASSED and the callback runs
    --     synchronously, i.e. exactly where the S42 draw ran. The deck-out is
    --     one resolver away, not gone.
    --
    -- With the restore first, the list at that raise is whole minus only the
    -- tutored item, which is also what the deck box holds minus nothing (the box
    -- has not changed yet) -- and `Phases.draw_card` takes by NAME, so the seat
    -- gets the engine's top card whatever order the box is in. Revealed cards
    -- still go to the BOTTOM, so `deck[1]` is the card that was under the
    -- tutored item, or the first revealed card when there was none.
    --
    -- 🔴 STILL BEFORE THE PHYSICAL HALF BELOW, AND THAT ORDER IS LOAD-BEARING
    -- (S39, preserved a fortiori by the move). The revealed cards were popped
    -- off the engine's list and never left the deck box, so between those two
    -- points the two decks disagree by exactly those cards -- and
    -- `Phases.shuffle_deck_if_synced`, which the mirror's completion runs,
    -- compares them as a MULTISET and would REFUSE.
    --
    -- ⚠️ THE HISTORY, KEPT BECAUSE IT WAS MEASURED. S39's first write-up claimed
    -- this loop had moved and the review round proved it had not: what moved in
    -- S39 was the `hand` insert for a non-equipped item, hoisted OUT of the
    -- `found_item` block -- where it ran BEFORE this restore -- and down beside
    -- the mirror that now has to follow it. S42 is the session in which this
    -- loop really does move, and only past the EQUIP; it remains above both
    -- physical halves.
    for _, c in ipairs(revealed) do
        table.insert(deck, c)
    end

    -- Hoisted out of the `found_item` block below (S37): the trailing shuffle
    -- now has to know WHICH of the three situations it is closing, and
    -- "equipped" is the one that distinguishes them.
    local equipped = false
    ---Which entry in the bearer's attachments list the equip appended, so the
    ---degrade below can take THAT one off rather than the first name match.
    local equipped_idx = nil

    -- Handle found item
    if found_item then
        -- 🔴 S31 Stage B fix round F1 — THE EQUIP'S REFUSAL RETURN IS THE WHOLE
        -- POINT OF THIS SHAPE. `EffectRegistry.equip_attachment` answers
        -- `(false, reason)` on a Clumsy bearer and on a full item slot, and this
        -- resolver used to drop that return on the floor with the degrade-to-hand
        -- branch sitting in the `else` it could no longer reach: the card had
        -- already been popped off the deck, so a refused equip left it in no
        -- deck, no hand, no discard, no banish and on no unit -- destroyed,
        -- silently, at full echo. Fall-through instead of if/else, so BOTH ways
        -- of not equipping it end in the same hand.
        --
        -- 🔴 FIXED HERE AND NOT ONLY IN THE PICKER. The slot-2 predicate below
        -- keeps a dead pick from being painted at a seat, but the scripted door
        -- (`Phases._action_spell`'s targets array, Spell Recall, Stage 3's bot)
        -- reaches this resolver without walking any slot at all.
        --
        -- 🔴 AND THE OWNERSHIP GATE IS PART OF THAT SAME ARGUMENT (S31 fix
        -- round, found alongside Barter's identical hole). "Equip it to an ally"
        -- means an ally YOU own; slot 2's `owned_allies` filter enforced it for
        -- a seat and NOTHING enforced it for the scripted door, which reached
        -- this line with `State.units[ally_id]` as the whole test. The refusal
        -- is a degrade, not an abort: the card's own alternative is "or add it
        -- to your hand", and `equipped` staying false is exactly what routes it
        -- there -- so a bot naming an enemy loses the equip, not the card.
        local bearer_ok = choice == "play" and ally_id and State.units[ally_id] ~= nil
        if bearer_ok and State.units[ally_id].owner ~= player_key then
            bearer_ok = false
            printToAll(
                "[Call to Arms] "
                    .. tostring(State.units[ally_id].card_name or ally_id)
                    .. " is not your ally -- the item goes to your hand instead.",
                { r = 1, g = 0.7, b = 0.4 }
            )
        end
        -- S125 (FAQ July 2026 CALL TO ARMS): "Q: Can this spell equip an item to
        -- a unit that is engaged? A: No." -- the scripted door too; the card's
        -- "or add it to your hand" takes the item.
        if bearer_ok and Engagement and Engagement.is_engaged and Engagement.is_engaged(ally_id) then
            bearer_ok = false
            printToAll(
                "[Call to Arms] "
                    .. tostring(State.units[ally_id].card_name or ally_id)
                    .. " is engaged -- the item goes to your hand instead.",
                { r = 1, g = 0.7, b = 0.4 }
            )
        end
        -- S56 / CA-38 (G24): a revealed DEAD item (every printed skill without
        -- engine code) is never equipped. The card's own text offers the other
        -- route -- "or add it to your hand" -- so this is the card being read,
        -- not a refusal, and `bearer_ok = false` is exactly what routes it
        -- there. Checked here rather than left to the registry's backstop, which
        -- would refuse the same way but print its door-skipped BUG line.
        if
            bearer_ok
            and EffectRegistry.attachment_implementation
            and EffectRegistry.attachment_implementation(found_item).dead
        then
            bearer_ok = false
            printToAll(
                "[Call to Arms] "
                    .. found_item
                    .. " is not implemented in the engine yet -- it goes to your hand instead.",
                { r = 1, g = 0.7, b = 0.4 }
            )
        end
        if bearer_ok then
            -- ⚠️ THE GUID ARGUMENT IS nil, AND STAYS nil (S39). The card is a
            -- face inside a Deck object at this moment and has no GUID of its
            -- own until something takeObject()s it, so there is nothing to pass;
            -- the binding happens AFTER the dock, inside
            -- `Phases.mirror_deck_equip` below. The ordering is circular --
            -- `Bridge._compute_attachment_target` derives the dock offset from
            -- `#unit.attachments`, so the equip has to land first -- and Reforge
            -- solved it the same way.
            --
            -- (This headline read "THE EQUIP IS TWO-ARG, AND STAYS TWO-ARG"
            -- until S43 fix round 2, when it had come to contradict the call
            -- under it. The call is FOUR-arg now; what S39's ruling was ever
            -- about is the THIRD argument, and that is still nil.)
            --
            -- S43 / CA-50: the 4th argument is the reason -- `play`. This is one
            -- of the four genuine plays, and the one CA-48's comment above is
            -- about: a Hammerhaft seat is prompted for its "may draw a card"
            -- here.
            local ok, reason = EffectRegistry.equip_attachment(ally_id, found_item, nil, { reason = "play" })
            equipped = ok and true or false
            -- The index the equip appended, for the degrade below: an
            -- unequip-by-NAME strips the FIRST match, which on a Man-at-Arms
            -- bearer already carrying a copy of this card is the pre-existing
            -- BOUND one. Review round; same fix as Barter's.
            equipped_idx = ok and #(State.units[ally_id].attachments or {}) or nil
            if not ok then
                local bearer = State.units[ally_id]
                printToAll(
                    "[Call to Arms] "
                        .. tostring(bearer and bearer.card_name or ally_id)
                        .. " cannot equip "
                        .. found_item
                        .. " ("
                        .. tostring(reason or "unknown")
                        .. ") -- it goes to your hand instead.",
                    { r = 1, g = 0.7, b = 0.4 }
                )
            end
        end
    end

    -- (The revealed-card restore now runs ABOVE the equip block -- S42 / CA-48;
    -- see the comment beside the loop for why, and for the S39 constraint it
    -- still satisfies.)

    -- 🔴 S39 / CA-41: THE EQUIP BRANCH NOW MOVES THE REAL CARD. Until this
    -- landed, a deck-sourced equip docked the item in the ENGINE while its card
    -- stayed a face inside the deck box, and the trailing
    -- `Phases.shuffle_deck_after_take` merely CONTAINED that -- it ran the
    -- physical shuffle, detected the +1 occurrence delta, dropped the phantom
    -- copy and printed a warning on EVERY cast, leaving the engine's list one
    -- entry shorter than the box. That containment is gone with the divergence
    -- it contained.
    if found_item and equipped then
        if
            not Phases.mirror_deck_equip(
                player_key,
                ally_id,
                found_item,
                "[Call to Arms] the tutored item",
                function(success)
                    if success then
                        Phases.shuffle_deck_if_synced(player_key, "[Call to Arms] the item is equipped")
                    end
                end
            )
        then
            -- Its card never left the box, so the engine must not claim it is
            -- docked. Degrade to the card's own alternative -- "or add it to
            -- your hand" -- which is the same fall-through a refused equip takes.
            -- S43 / CA-50: `rollback`. The mirror refused, so this undoes the
            -- logical equip a line above -- nothing was destroyed and the item
            -- never left the deck box.
            EffectRegistry.unequip_attachment_at(ally_id, equipped_idx, found_item, { reason = "rollback" })
            equipped = false
        end
    end

    -- 🔴 S37 / CA-44: ONE TRAILING `Phases._shuffle_deck` USED TO SERVE THREE
    -- DIFFERENT SITUATIONS, and it was the wrong call in all three. A logical
    -- Fisher-Yates gives a different random order than the physical deck's --
    -- the peeks read position and the next Bridge.shuffle_deck resync rebuilds
    -- the engine list from the box -- so that line WAS the desync, every cast,
    -- whichever branch got here. (Bridge.draw_card itself takes by NAME since
    -- S40, so the draw is no longer where it showed.)
    --
    -- The EQUIPPED situation is handled above, inside the mirror's own
    -- completion: the deck box changes a frame after the call, and shuffling
    -- beside the take resyncs the card straight back.
    if found_item and not equipped then
        -- The plain deck->hand tutor shape. Mirrors the take onto the physical
        -- deck and shuffles INSIDE the take's callback -- shuffling beside it
        -- would resync the card straight back.
        table.insert(State.players[player_key].hand, found_item)
        Phases.mirror_deck_take_to_hand(player_key, found_item)
    elseif not found_item then
        -- Nothing was found, so nothing left the deck: the revealed cards were
        -- only READ. A physical shuffle is all that is owed, and its resync
        -- makes the two orders identical again.
        --
        -- ⚠️ S38 PUT A GUARD IN FRONT OF THAT RESYNC, AND S39 REMOVED THE
        -- HAZARD IT WAS GUARDING AGAINST -- the guard stays, because the class
        -- is wider than the one caller that used to produce it (a mid-flight
        -- take, a save/reload, any future logical-only edit) and because a
        -- guarded shuffle costs nothing when the decks agree. The paragraph
        -- below records what it used to be for.
        --
        -- The resync is safe only while the two decks hold the same cards, and
        -- the EQUIP branch just above USED TO LEAVE the engine's list one SHORTER
        -- than the deck box (the pinned CA-41 residual). So a Call to Arms that
        -- finds nothing, cast after one that equipped, used to re-mint the
        -- docked item into the engine's deck -- silently, with no warning,
        -- because the equip branch's own beacon had already been printed on the
        -- earlier cast. Same three arms as everywhere else; see
        -- Phases.shuffle_deck_if_synced.
        Phases.shuffle_deck_if_synced(player_key, "[Call to Arms] nothing was found")
    end
end

---S261: what Call to Arms reveals, READ without moving a card: the cards from the top of `player_key`'s deck down to
---and including the first item (card_type "attachment"; the whole deck when none), and that item or nil. Nothing
---leaves the deck until the caster has answered (_call_to_arms_apply pops the same cards then), so a reload with a
---question open loses only the question -- the deck is as it was (flow.lua: the slot prompts are class B).
---@param player_key string
---@return string[] revealed
---@return string|nil item
function Spells.call_to_arms_reveal(player_key)
    local revealed = {}
    local pdata = State.players and State.players[player_key]
    for _, c in ipairs((pdata and pdata.deck) or {}) do
        revealed[#revealed + 1] = c
        local cd = CARD_DB and CARD_DB[c]
        if cd and cd.card_type == "attachment" then
            return revealed, c
        end
    end
    return revealed, nil
end

---S261: the bearer picker's synth for the revealed `item`: the caster's own units the item may legally be equipped to
---(the def's slot-2 candidate_filter: not engaged -- FAQ July 2026 CALL TO ARMS "Can this spell equip an item to a
---unit that is engaged? A: No." -- not Clumsy, a free item slot), the item named for the equip aid's hover text.
---@param item string
---@return table
function Spells.call_to_arms_bearer_def(item)
    local slot = Spells.DEFINITIONS["Call to Arms"].target_slots[2]
    return {
        target_filter = "owned_allies",
        candidate_filter = slot.candidate_filter,
        max_targets = 1,
        equip_aid_item = item,
    }
end

---S261: the units `player_key` may equip the revealed `item` to (ids, in the picker's order), and why there are
---none. An item the engine cannot run (S56 / CA-38: every printed skill without engine code) has no bearer: the
---card's "or add it to your hand" takes it, as the equip branch always did.
---@param player_key string
---@param item string
---@return string[] bearers
---@return string|nil why_none
function Spells.call_to_arms_bearers(player_key, item)
    if EffectRegistry.attachment_implementation and EffectRegistry.attachment_implementation(item).dead then
        return {}, "it is not implemented in the engine yet"
    end
    local ok, valid = pcall(Phases._get_valid_spell_targets, player_key, Spells.call_to_arms_bearer_def(item))
    local out = {}
    for _, e in ipairs((ok and type(valid) == "table") and valid or {}) do
        if type(e) == "table" and e.unit_id ~= nil then
            out[#out + 1] = e.unit_id
        end
    end
    if #out == 0 then
        return out, "no ally you own can be equipped with it (engaged, Clumsy or no free item slot)"
    end
    return out, nil
end

---S261 (owner rule fault, 2026-12-17): Call to Arms REVEALS FIRST, then asks. Card: "Reveal one card at a time from the
---top of your deck until you reveal an item. You may play it without spending echo or add it to your hand. Shuffle
---the rest of the cards revealed this way into your deck." Until S261 the walk asked "play or hand" and "which ally"
---before anything was revealed, so the caster decided blind.
---
---A seat's cast arrives as { "reveal" } (the def's two slots always skip; slot 1's skip_value), a bare cast as {}:
---either way the resolver reveals in public (one chat line: every revealed card, the item last), then:
---  * no item: today's no-item path (nothing moves; the deck is shuffled);
---  * an item no ally may take (or one the engine cannot run): no question -- it goes to the hand with one line, the
---    reading the engine has always given a choice with no effect (the old picker emptied its list and the walk
---    skipped the slot; Hunter's Sense takes a lone option without asking);
---  * otherwise "play <item> or add it to your hand" (action_select_spell_slot_mode, compelled), then under "play"
---    "equip <item> to which ally?" (action_select_spell_target, compelled, only the legal bearers, the item named
---    for the equip aid). A refused render, or a decline that outlasts the re-prompt bound, takes the hand.
---A scripted caller that names the mode itself ({ "play", ally } / { "hand" }) is honoured as before.
---A throw in the answer's continuation is reported and the cast still ends, once (_spell_attack_guard); an item it
---had popped and not placed goes to the caster's hand (the card's own alternative), so it is never lost.
---S261 review: an answer is acted on only while the deck still starts with what was revealed; otherwise the deck is
---revealed again and the caster asked again (a stale prompt named another item, and its bearers were for that one).
---While a question is open the cast's tail record carries `call_to_arms` (Spells.call_to_arms_mark_tail), so a
---reload that loses the question takes the hand branch (Spells.settle_cast_tails).
_resolvers["call_to_arms"] = function(_def, targets, player_key, resolver_done)
    local choice = targets and targets[1]
    if choice == "play" or choice == "hand" then
        -- The scripted door (Phases._action_spell's targets array from a driver, the harness): the pre-S261 shape.
        _call_to_arms_apply(player_key, choice, targets[2])
        return
    end

    -- From here the cast may wait on the caster: it hands back once, whichever answer ends it.
    local finished = false
    local function finish()
        if finished then
            return
        end
        finished = true
        Spells.call_to_arms_mark_tail(player_key, nil)
        if resolver_done then
            resolver_done()
        end
    end
    -- The item an answer is placing, and how many copies of it existed before: a throw inside the placing
    -- (an equip, a mirror) must not lose the popped card.
    local placing = nil
    local guard = _spell_attack_guard(
        "Call to Arms",
        function()
            local p = placing
            placing = nil
            if p and Spells.call_to_arms_copies(player_key, p.item) < p.before then
                table.insert(State.players[player_key].hand, p.item)
                if printToAll then
                    printToAll(
                        "[Call to Arms] " .. p.item .. " goes to your hand instead.",
                        { r = 1, g = 0.7, b = 0.4 }
                    )
                end
                pcall(Phases.mirror_deck_take_to_hand, player_key, p.item)
            end
            return false
        end,
        finish,
        function()
            return finished
        end
    )

    local ask -- forward: raises the questions for one reveal
    ---Reveal in public and ask; true when a question is now up (the cast waits), false when it settled at once.
    local function reveal_and_ask()
        local revealed, item = Spells.call_to_arms_reveal(player_key)
        if printToAll then
            local pdata = State.players[player_key] or {}
            local seat = tostring(pdata.color or player_key)
            local what = #revealed > 0 and table.concat(revealed, ", ") or "nothing (the deck is empty)"
            printToAll(
                "[Call to Arms] " .. seat .. " reveals " .. what .. (item and "" or " -- no item"),
                { r = 0.75, g = 0.85, b = 1 }
            )
        end
        if GameLog and GameLog.note and #revealed > 0 then
            local seat = (GameLog.seat and GameLog.seat(player_key)) or tostring(player_key)
            pcall(GameLog.note, "Call to Arms: " .. seat .. " reveals " .. table.concat(revealed, ", "))
        end
        if not item then
            _call_to_arms_apply(player_key, "hand", nil)
            return false
        end
        local bearers, why_none = Spells.call_to_arms_bearers(player_key, item)
        if #bearers == 0 then
            if printToAll then
                printToAll(
                    "[Call to Arms] " .. item .. ": " .. tostring(why_none) .. " -- it goes to your hand.",
                    { r = 1, g = 0.7, b = 0.4 }
                )
            end
            _call_to_arms_apply(player_key, "hand", nil)
            return false
        end
        ask({ revealed = revealed, item = item })
        return true
    end

    ---The deck changed while the question was open: say so and reveal again; the cast ends when nothing is asked.
    local function stale()
        if printToAll then
            printToAll(
                "[Call to Arms] the deck changed while you were choosing -- revealing again.",
                { r = 1, g = 0.7, b = 0.4 }
            )
        end
        if not reveal_and_ask() then
            finish()
        end
    end

    local function settle(mode, ally_id, seen)
        Spells.call_to_arms_mark_tail(player_key, nil)
        placing = { item = seen.item, before = Spells.call_to_arms_copies(player_key, seen.item) }
        local r = _call_to_arms_apply(player_key, mode, ally_id, seen)
        placing = nil
        if r == "stale" then
            stale()
            return
        end
        finish()
    end

    -- S261 follow-up: NO shortcut for a bot seat without the loop (State.bot_undriven). The two questions are
    -- raised for every seat, exactly as the walk raised them before S261, so the bot's own answer code (a Hard
    -- plan's bearer, bot.lua M7.CAST_PLANS["Call to Arms"]) answers them; a first-bearer shortcut here skipped it.
    ask = function(seen)
        local item = seen.item
        Spells.call_to_arms_mark_tail(player_key, seen)
        local to_hand = guard(function()
            settle("hand", nil, seen)
        end)
        local function ask_ally()
            Phases._prompt_spell_target(player_key, "Call to Arms", Spells.call_to_arms_bearer_def(item), {
                prompt = "Call to Arms -- equip " .. item .. " to which ally?",
                mandatory = true,
                on_targets = guard(function(picked)
                    settle("play", type(picked) == "table" and picked[1] or nil, seen)
                end),
                on_cancel = to_hand,
                on_refused = to_hand,
            })
        end
        Phases._prompt_spell_slot_choice(player_key, "action_select_spell_slot_mode", {
            card_name = "Call to Arms",
            prompt = "Call to Arms -- you revealed "
                .. item
                .. ": play it without spending echo (equip it to an ally) or add it to your hand?",
            options = {
                { value = "play", label = "Play " .. item .. " free (equip it to an ally)" },
                { value = "hand", label = "Add " .. item .. " to your hand" },
            },
            mandatory = true,
            -- the revealed item, for the readers of the prompt (the agent view)
            revealed_item = item,
            revealed = seen.revealed,
        }, {
            on_pick = guard(function(value)
                if value ~= "play" then
                    settle("hand", nil, seen)
                elseif not _call_to_arms_deck_matches(player_key, seen.revealed) then
                    -- the bearers would be asked for an item that is no longer the one revealed
                    Spells.call_to_arms_mark_tail(player_key, nil)
                    stale()
                else
                    ask_ally()
                end
            end),
            on_cancel = to_hand,
            on_refused = to_hand,
        })
    end

    if reveal_and_ask() then
        return true
    end
end

---S261 review: every copy of `item` `player_key` holds -- deck, hand, discard, banish, and on any unit.
---@param player_key string
---@param item string
---@return integer
function Spells.call_to_arms_copies(player_key, item)
    local p = State.players[player_key] or {}
    local n = 0
    local function add(list)
        for _, c in ipairs(type(list) == "table" and list or {}) do
            if c == item then
                n = n + 1
            end
        end
    end
    add(p.deck)
    add(p.hand)
    add(p.discard)
    -- (spelled as a read the banish census sees as one: s213 BS11 -- no pile but in `#` / `ipairs(`)
    for _, c in ipairs(p.banish or {}) do
        if c == item then
            n = n + 1
        end
    end
    for _, u in pairs(State.units or {}) do
        add(u.attachments)
    end
    return n
end

---S261 review (the reload hook): while a Call to Arms question is open, the cast's open card tail (the innermost
---one for this caster's Call to Arms, Spells._open_tails) carries `call_to_arms = { revealed, item }`; nil clears it.
---A reload loses the question with the VM, and Spells.settle_cast_tails then takes the card's alternative -- the
---item to the hand, the rest shuffled -- instead of leaving the revealed cards on top in their known order and the
---paid-for item out of reach.
---@param player_key string
---@param seen table|nil
function Spells.call_to_arms_mark_tail(player_key, seen)
    for i = #Spells._open_tails, 1, -1 do
        local e = Spells._open_tails[i]
        if
            type(e) == "table"
            and e.kind ~= "nested"
            and e.player_key == player_key
            and e.card_name == "Call to Arms"
        then
            if type(seen) == "table" then
                local revealed = {}
                for _, c in ipairs(seen.revealed or {}) do
                    revealed[#revealed + 1] = c
                end
                e.call_to_arms = { revealed = revealed, item = seen.item }
            else
                e.call_to_arms = nil
            end
            return
        end
    end
end

---S261 review: the hand branch for a Call to Arms question a reload abandoned (`ca` = the tail's `call_to_arms`). The
---card's alternative: the first item from the top goes to the hand and the rest is shuffled back -- the revealed
---item when the deck still starts with the reveal, else a fresh reveal (the card reveals until an item).
---@param player_key string
---@param ca table
function Spells.call_to_arms_settle_abandoned(player_key, ca)
    if not (State.players and State.players[player_key]) then
        return
    end
    local _, item = Spells.call_to_arms_reveal(player_key)
    _call_to_arms_apply(player_key, "hand", nil)
    if printToAll then
        local pdata = State.players[player_key]
        local who = pdata.color and (pdata.color .. "'s ") or "the "
        local what = item and (item .. " goes to the hand and the rest is shuffled into the deck")
            or "no item is left to take; the deck is shuffled"
        printToAll(
            "Reloaded: "
                .. who
                .. "Call to Arms question (revealed "
                .. tostring(type(ca) == "table" and ca.item or "an item")
                .. ") was abandoned: "
                .. what
                .. ".",
            { r = 1, g = 0.75, b = 0.3 }
        )
    end
end

-- Barter (S130, card text + FAQ p16): `targets` = { revealed item, return,
-- ally }. A return of "none" (or none given) reshuffles the revealed item; any
-- other return is "<holder>|<item>", an item the caster owns in play of the same
-- rank or higher, which goes to the deck, and the revealed item is equipped free
-- to the named ally. Every gate is re-checked here for the scripted door.
_resolvers["barter"] = function(_def, targets, player_key)
    -- S130 (item B): { revealed item, return ("none" | "<holder>|<item>"), ally }.
    local item_name = targets[1]
    local return_value = targets[2]
    local ally_id = targets[3]
    if not item_name then
        return
    end

    -- Search deck for the named attachment
    local deck = State.players[player_key].deck
    local found = false
    for _, c in ipairs(deck) do
        if c == item_name then
            found = true
            break
        end
    end
    -- 🔴 S38 / CA-44: THE REFUSAL ARMS SHUFFLE, BUT ONLY WHEN IT IS SAFE. (Five
    -- when this was written; SIX since S56 / CA-38 added the dead-item arm, so
    -- the guard is on seven sites with the terminal -- `s37_deck_mirror_spec`
    -- counts them.)
    -- Nothing left the deck on any of these paths, so the two decks were still
    -- in agreement and a logical Fisher-Yates is exactly what breaks them apart
    -- -- the same defect closed in Call to Arms' no-item branch. But the naive
    -- conversion to a bare `Bridge.shuffle_deck` was WORSE here than the bug:
    -- this resolver's own terminal (CA-41) left the engine's deck and the deck
    -- box holding DIFFERENT CARDS after every swap, and a resync from a diverged
    -- box deletes one card and mints another. Cast 1 swaps, cast 2 refuses, and
    -- the swapped-out item is gone from the game.
    --
    -- ⚠️ S39 CLOSED CA-41, so this resolver no longer manufactures that state --
    -- the terminal below goes through the SAME guard as these arms. The guard
    -- stays on all of them because it protects a CLASS, not that one producer:
    -- a take still in flight, a save/reload inside the window, or a deck box
    -- that has become unreadable all present the same hazard.
    --
    -- `Phases.shuffle_deck_if_synced` shuffles the physical deck when the two
    -- still agree as a MULTISET, and otherwise does nothing but say so. Each arm
    -- passes its OWN tag: these arms are the only lines in the engine reachable
    -- exclusively through the SCRIPTED door (Spells.play_spell with a targets
    -- array), so their reader has no HUD, and three of them are silent.
    if not found then
        Phases.shuffle_deck_if_synced(player_key, "[Barter] the named card is not in your deck")
        return
    end

    -- Validate it's an attachment
    local item_data = CARD_DB and CARD_DB[item_name]
    if not item_data or item_data.card_type ~= "attachment" then
        Phases.shuffle_deck_if_synced(player_key, "[Barter] the named card is not an item")
        return
    end

    -- S235 (owner ruling 2026-12-10): "Search your deck for an item and reveal it" -- the found item is public,
    -- named to the whole table and in the game log (the cast line never names a card-name target).
    local seat_word = (GameLog and GameLog.seat) and GameLog.seat(player_key) or tostring(player_key)
    local reveal = "[Barter] " .. seat_word .. " reveals " .. item_name .. " from the deck."
    printToAll(reveal, { r = 0.7, g = 0.9, b = 1 })
    if GameLog and GameLog.note then
        GameLog.note(reveal)
    end

    -- S56 / CA-38 (G24): a DEAD item -- every printed skill without engine code.
    -- Post-charge, as the five arms around it are: slot 1's `card_filter` is the
    -- only pre-charge point and a scripted cast that names a dead item has
    -- walked past it. Said with a LINE, like the ownership arm below, because
    -- this is reachable only by a caller with no HUD to read. Nothing has left
    -- the deck, so the shuffle is safe; the item stays where it was.
    if EffectRegistry.attachment_implementation and EffectRegistry.attachment_implementation(item_name).dead then
        printToAll(
            "[Barter] " .. item_name .. " is not implemented in the engine yet -- it stays in your deck.",
            { r = 1, g = 0.7, b = 0.4 }
        )
        Phases.shuffle_deck_if_synced(player_key, "[Barter] the named item is not implemented")
        return
    end

    -- S130: "You may return an item ... If you do, play the revealed item".
    -- July 2026 FAQ p16: "If I do not return an item ... (either by not having
    -- items on the battlefield or by choosing not to), do I reshuffle the
    -- revealed item into my deck? A: Yes." Nothing left the deck, so the
    -- guarded shuffle is safe.
    if return_value == nil or return_value == Spells.BARTER_NONE then
        printToAll("[Barter] nothing was returned -- " .. item_name .. " is shuffled back into your deck.", {
            r = 0.7,
            g = 0.9,
            b = 1,
        })
        Phases.shuffle_deck_if_synced(player_key, "[Barter] no item returned")
        return
    end
    local ok_return, return_why = _barter_return_ok(player_key, item_name, return_value)
    if not ok_return then
        printToAll(
            "[Barter] that return is not allowed ("
                .. tostring(return_why)
                .. ") -- "
                .. item_name
                .. " stays in your deck.",
            { r = 1, g = 0.7, b = 0.4 }
        )
        Phases.shuffle_deck_if_synced(player_key, "[Barter] the return is not allowed")
        return
    end
    local holder_id, returned = Spells.barter_parse_return(return_value)
    local holder = State.units[holder_id]

    local ally = ally_id and State.units[ally_id]
    if not ally then
        Phases.shuffle_deck_if_synced(player_key, "[Barter] there is no such ally")
        return
    end

    -- "equip it to any ally you own" -- enforced here for the scripted door.
    if ally.owner ~= player_key then
        printToAll(
            "[Barter] "
                .. tostring(ally.card_name or ally_id)
                .. " is not your ally -- Barter only equips an ally you own.",
            { r = 1, g = 0.7, b = 0.4 }
        )
        Phases.shuffle_deck_if_synced(player_key, "[Barter] that ally is not yours")
        return
    end

    -- Said BEFORE anything moves, for a scripted caller with no HUD.
    local ok_take, why = _barter_ally_can_take(ally_id, holder_id)
    if not ok_take then
        printToAll(
            "[Barter] "
                .. tostring(ally.card_name or ally_id)
                .. " cannot equip "
                .. item_name
                .. " ("
                .. tostring(why or "unknown")
                .. ") -- it stays in your deck.",
            { r = 1, g = 0.7, b = 0.4 }
        )
        Phases.shuffle_deck_if_synced(player_key, "[Barter] the bearer cannot take the item")
        return
    end

    -- 🔴 S39 / CA-41: ONE TERMINAL, ONE SHUFFLE, AND IT IS LATCHED.
    --
    -- The six refusal arms above each shuffle and return; from here on there
    -- are four more ways out, and exactly one of them may shuffle. On the
    -- SUCCESS path the shuffle has to wait for the deck box to have actually
    -- changed -- `Phases.mirror_deck_equip`'s completion fires from takeObject's
    -- own callback, a frame later in TTS -- because shuffling beside the take
    -- resyncs the tutored card straight back into the engine's deck. On the
    -- abort paths it has to run INLINE, after the rollback, or the cast ends
    -- with a card printed "Shuffle your deck" and no shuffle. The latch is what
    -- lets both be written without either double-shuffling.
    local settled = false
    local function settle()
        if settled then
            return
        end
        settled = true
        Phases.shuffle_deck_if_synced(player_key, "[Barter] the swap is resolved")
    end

    -- The swap, when the bearer has no room. Unequip first: it is what frees
    -- the slot the equip below needs.
    --
    -- 🔴 THE SECOND RETURN IS THE WHOLE OF CA-41's WORSE HALF, and until S39 it
    -- was dropped on the floor here. `EffectRegistry.unequip_attachment` hands
    -- back the GUID of the physical card that just came off; without it the card
    -- stayed docked under a unit that no longer carried it while the deck it
    -- supposedly rejoined did not contain it -- so anything that rebuilt the
    -- engine's deck from the box DELETED it outright.
    local returned_moved = false
    -- S128: health follows the returned +HP (RB p27); judged when Barter is done.
    EffectRegistry.hold_hp_defeats()
    local unequipped, returned_guid
    do
        -- 🔴 S43 / CA-50 ITSELF, MEASURED HERE. This is `returned` -- the worn
        -- item goes back into the seat's own DECK. It used to fire
        -- `on_item_destroyed` and a Hammerhaft seat was paid the item's echo for
        -- a swap that destroyed nothing.
        unequipped, returned_guid = EffectRegistry.unequip_attachment(holder_id, returned, nil, { reason = "returned" })
        if not unequipped then
            -- Unreachable: `_barter_return_ok` found `returned` on the holder.
            -- Nothing came off, so nothing is equipped ("If you do") and
            -- nothing is inserted (that would MINT a card).
            Phases.shuffle_deck_if_synced(player_key, "[Barter] the return did not happen")
            EffectRegistry.release_hp_defeats()
            return
        end
    end

    ---Put the bearer's own item back exactly as the cast found it.
    ---
    ---🔴 THE RE-EQUIP IS THREE-ARG, and that is an untagged sibling defect fixed
    ---here because this change is what makes the GUID available: the pre-S39
    ---rollback re-equipped `returned` two-arg, 31 lines after the unequip that
    ---had just handed its GUID back, so a Barter rollback left a previously
    ---BOUND item unbound for the rest of the game -- and the deploy swap's
    ---physical loop SKIPS unbound entries.
    ---
    ---⚠️ THE RE-EQUIP'S OWN RETURN IS STILL CHECKED, and if IT is refused the
    ---swapped item STAYS in the deck rather than being conjured back onto a unit
    ---that cannot hold it. Worse board, nothing leaves the game -- the ruling
    ---this branch has carried since S31.
    local function restore_returned()
        if not returned then
            return
        end
        -- S43 / CA-50: `rollback`. Putting the bearer's own item back exactly as
        -- the cast found it is not a play, so no draw prompt is raised.
        if not EffectRegistry.equip_attachment(holder_id, returned, returned_guid, { reason = "rollback" }) then
            -- The bearer will not take its own item back. Unreachable in
            -- practice -- the unequip above freed the very slot this needs, the
            -- unit exists -- so
            -- this is the belt on the braces.
            --
            -- WHEN THE CARD DID MOVE (returned_moved), leaving the name in the
            -- engine's deck is CORRECT and the two decks still agree: the card
            -- is in the box and the engine lists it. That is exactly the S31
            -- ruling -- the item stays in the deck rather than being conjured
            -- back onto a unit that cannot hold it.
            --
            -- 🔴 WHEN IT DID NOT, THE TWO DISAGREE AND NOTHING HERE CAN FIX IT:
            -- the card is physically on the ally's dock while the engine's deck
            -- claims it, and the one operation that would reconcile them is the
            -- mirror that has just refused. Say so, loudly, rather than leave a
            -- silent divergence for the next resync to turn into a deleted card.
            if not returned_moved then
                printToAll(
                    "[Barter] "
                        .. tostring(returned)
                        .. " could not be put back on "
                        .. tostring(holder.card_name or holder_id)
                        .. " and its card never left the unit -- the engine's deck lists a card that is "
                        .. "not in the deck box. Move the card into the deck box by hand before shuffling.",
                    { r = 1, g = 0.5, b = 0.5 }
                )
                -- S92 (RP-10, class b): no auto-repair; name what State believes.
                if State.note_attention then
                    State.note_attention({
                        source = "Barter",
                        card = returned,
                        seat = holder.owner,
                        class = "desync",
                        believed = "in the deck; its card is still on " .. tostring(holder.card_name or holder_id),
                    })
                end
            end
            return
        end
        if not returned_moved then
            -- Its card never left the dock (the unequip mirror refused), so
            -- there is nothing to bring back out of the deck box.
            --
            -- 🔴 THAT SENTENCE IS A GUARANTEE THE PRIMITIVE MAKES, not an
            -- assumption made here, and the review round caught it being the
            -- second. `Bridge.move_attachment_card_to_deck` never reports false
            -- with the card left somewhere it did not start: every arm that has
            -- already touched it restores its position and lock first, and every
            -- arm that refuses before touching it leaves it docked. Two arms
            -- used to return false with the card unlocked and lying over the
            -- deck box, which made this re-equip staple the item onto a unit
            -- whose card was somewhere else.
            --
            -- ⚠️ S44 / D-18 added arms of the SECOND kind -- the collapse path
            -- resolves the lone card, checks for `group` and refuses before the
            -- card is read at all -- so "restores position and lock" is no
            -- longer the whole mechanism. The guarantee this branch depends on
            -- ("false means nothing moved") is unchanged, and in fact stronger.
            --
            -- 🔴 AND NO `_remove_from_deck` ON THIS ARM -- S42 review round F1.
            -- The remove used to run above this branch, because the caller
            -- pushed `returned` onto the engine's list BEFORE the mirror and an
            -- abort therefore owed the list an undo. The push now happens AFTER
            -- a truthy `returned_moved` (see the call site), so on this arm
            -- `returned` was never inserted and there is nothing to take out.
            -- Removing anyway would not be a no-op on a deck that legitimately
            -- holds another copy of the same card: `_remove_from_deck` deletes
            -- the FIRST name match, so it would eat a real entry.
            return
        end
        -- `returned_moved` is exactly the condition under which the caller
        -- inserted it, so this undoes that insert and nothing else.
        Phases._remove_from_deck(player_key, returned)
        if Phases.mirror_deck_equip(player_key, holder_id, returned, "[Barter] the swap is off", nil) then
            return
        end
        -- Its card could not come back out. Undo the logical half too, so the
        -- two decks still agree -- which is the property every abort here buys.
        -- BY INDEX: the re-equip above appended this entry, and a by-name
        -- removal would take the bearer's OTHER copy on a Man-at-Arms unit.
        -- S43 / CA-50: `rollback` -- this undoes `restore_returned`'s own
        -- re-equip a few lines above.
        EffectRegistry.unequip_attachment_at(
            holder_id,
            #(State.units[holder_id].attachments or {}),
            returned,
            { reason = "rollback" }
        )
        table.insert(deck, returned)
    end

    if returned then
        returned_moved = Phases.mirror_deck_unequip(player_key, holder_id, returned, returned_guid)
        if not returned_moved then
            -- 🔴 ABORT, AND KEEP THE DECKS IN AGREEMENT (the S39 ruling).
            -- Proceeding logically from here IS CA-41: the item would sit in the
            -- engine's deck while its card stayed docked on the ally. The
            -- commonest way in is an UNBOUND item -- anything a two-arg equip
            -- put on a unit, i.e. a legacy save or one of the three
            -- unbound-equip sites the audit records -- and the honest answer to
            -- that is "this swap cannot be mirrored", not "mirror half of it".
            restore_returned()
            printToAll(
                "[Barter] "
                    .. tostring(holder.card_name or holder_id)
                    .. "'s "
                    .. returned
                    .. " could not be returned to your deck -- the swap is off.",
                { r = 1, g = 0.7, b = 0.4 }
            )
            settle()
            EffectRegistry.release_hp_defeats()
            return
        end
        -- 🔴 AFTER THE MIRROR, NOT BEFORE IT -- S42 review round F1, and the
        -- move is what makes the widened unequip gate WORK at all. The gate
        -- (`Phases.mirror_deck_unequip` -> `Bridge.deck_is_present` ->
        -- `_lone_deck_card_at_home`) corroborates a lone Card at the deck home
        -- against the engine's own list and refuses it whenever the list holds
        -- more than one entry. That corroboration is stated as a TAKE-direction
        -- premise -- "every caller pops the engine's deck list BEFORE the
        -- mirror" (bridge.lua's own block) -- and this line used to break it for
        -- the RETURN direction: with `returned` pushed above the call, the list
        -- held the still-listed `item_name` PLUS `returned` at the gate, so a
        -- collapsed deck box was refused as "not the deck", the mirror took its
        -- HEADLESS arm, and the swap proceeded with the returned card still
        -- docked on a unit that no longer carried it. That is the silent card
        -- loss the 2026-09-15 ruling widened the gate to close. Pushing here
        -- keeps the shared rule and its premise true in both directions.
        --
        -- ⚠️ S44 / D-18 RAISED THE STAKES ON THAT ORDERING. Until this session
        -- the gate admitted a collapsed box and then
        -- `Bridge.move_attachment_card_to_deck` REFUSED it anyway ("the deck box
        -- has collapsed to a single card, so the move cannot be confirmed"), so
        -- getting the push order wrong cost a worse refusal. The primitive now
        -- REGROUPS with the lone Card and confirms the merge, synchronously --
        -- so on a collapsed box this return genuinely succeeds, and the same
        -- corroboration (`#logical_deck > 1` -> "not the deck") is now consulted
        -- TWICE on the way there: once at the gate, once inside the primitive.
        -- A list that is one entry too long here refuses in both places.
        --
        -- AT THE BOTTOM, on purpose, and the physical half puts it at the TOP
        -- (`Phases.mirror_deck_unequip` stages the card above the box and
        -- `putObject` inserts there). So until the terminal shuffle resyncs
        -- them, the two lists hold one multiset in two orders. S40 measured
        -- what that costs: a draw fired inside the equip below (Hammerhaft's
        -- Heritage) used to read the decks by POSITION and dealt the just-
        -- returned item straight back into the caster's hand. The draw is by
        -- NAME now (`Bridge.draw_card`), so the engine's top -- the card the
        -- seat would have drawn anyway -- is what leaves the box. Inserting at
        -- the top here instead would make the seat draw its own returned item
        -- before the shuffle, which is worse, not more consistent.
        table.insert(deck, returned)
    end

    -- Remove found item from deck, equip free.
    --
    -- 🔴 THE REMOVE COMES FIRST, AND THE ORDER IS LOAD-BEARING NOW THAT THE
    -- SHUFFLE IS GUARDED. `Phases.shuffle_deck_if_synced` compares the engine's
    -- list against the deck box as a MULTISET, and the mirror's completion can
    -- fire in-frame -- so an engine list that still holds a card the box has
    -- just given up would read as a divergence and REFUSE the terminal shuffle.
    --
    -- ⚠️ THE GUID ARGUMENT STAYS nil. The card is a face inside a Deck object at
    -- this moment and has no GUID of its own until something takeObject()s it,
    -- so there is nothing to pass; the binding happens AFTER the dock, inside
    -- `Phases.mirror_deck_equip`. The ordering is circular --
    -- `Bridge._compute_attachment_target` derives the dock offset from
    -- `#unit.attachments`, so the equip must land first -- and Reforge solved it
    -- the same way three sessions earlier.
    --
    -- (This headline read "THE EQUIP STAYS TWO-ARG" until S43 fix round 2, when
    -- it had come to contradict the call under it. The call is FOUR-arg now; the
    -- claim was always about the THIRD argument, and that is still nil.)
    Phases._remove_from_deck(player_key, item_name)
    -- S43 / CA-50: the 4th argument is the reason -- `play`. Barter's tutored
    -- item is genuinely played onto the bearer, so a Hammerhaft seat is prompted
    -- here, exactly once per cast.
    local ok, reason = EffectRegistry.equip_attachment(ally_id, item_name, nil, { reason = "play" })
    -- 🔴 THE INDEX THE EQUIP APPENDED, CAPTURED HERE, because the rollback below
    -- must take off THIS copy and `unequip_attachment` removes the FIRST name
    -- match. On a Man-at-Arms bearer already carrying a copy of the same card,
    -- an unequip-by-name strips the pre-existing BOUND one and leaves the new
    -- unbound one in its place -- two entries swapped, one card bound to the
    -- wrong unit slot. `unequip_attachment_at` exists for exactly this and
    -- verifies the name at the index before removing anything. Review round.
    local equipped_idx = ok and #(State.units[ally_id].attachments or {}) or nil
    if not ok then
        -- 🔴 THE REFUSAL RETURN IS CHECKED AND ROLLED BACK (S31 Stage B fix
        -- round F3, kept through the ruling). The remove happens FIRST, and on
        -- the swap branch the bearer's own item is already in the deck by the
        -- time the equip is refused -- so dropping this return lost the tutored
        -- card AND stripped the bearer, for 1 echo, in silence.
        table.insert(deck, item_name)
        restore_returned()
        printToAll(
            "[Barter] "
                .. tostring(ally.card_name or ally_id)
                .. " cannot equip "
                .. item_name
                .. " ("
                .. tostring(reason or "unknown")
                .. ") -- the swap is off.",
            { r = 1, g = 0.7, b = 0.4 }
        )
        settle()
        EffectRegistry.release_hp_defeats()
        return
    end

    -- The physical half of the equip: pull the tutored card out of the deck box,
    -- dock it under the ally and bind it. `settle` is deferred into the take's
    -- own completion, so the shuffle sees a deck box that has already changed.
    if
        not Phases.mirror_deck_equip(player_key, ally_id, item_name, "[Barter] the tutored item", function(success)
            if success then
                settle()
            end
        end)
    then
        -- Same ruling as the arm above, applied to the other card: undo the
        -- logical equip and leave the item in the deck.
        --
        -- 🔴 AND RESTORE THE BEARER, which this arm used to skip. It printed
        -- "the swap is off" while leaving the ally holding NOTHING -- its own
        -- item already in the deck, the tutored one refused -- so the sentence
        -- was false and the cast was strictly destructive of board position.
        -- `restore_returned` is the same rollback the equip-refusal arm above
        -- runs, and `returned`'s card really is in the box by this point, so it
        -- can be taken back out. Review round; the two arms are symmetric now.
        -- S43 / CA-50: `rollback`, and the duplicate-name arm the census names
        -- at ~6966 -- it takes off the APPENDED copy, not the bearer's
        -- pre-existing bound one, and fires nothing for Hammerhaft.
        EffectRegistry.unequip_attachment_at(ally_id, equipped_idx, item_name, { reason = "rollback" })
        table.insert(deck, item_name)
        restore_returned()
        printToAll(
            "[Barter] " .. item_name .. "'s card could not be pulled out of your deck box -- the swap is off.",
            { r = 1, g = 0.7, b = 0.4 }
        )
        settle()
        EffectRegistry.release_hp_defeats()
        return
    end

    if returned then
        -- The automatic swap is INVISIBLE otherwise: two cards move, one off a
        -- unit and one out of the deck, and before the ruling the seat at least
        -- clicked the item it was giving up. Now nothing asks, so this line is
        -- the only record of what was traded.
        printToAll(
            "[Barter] "
                .. tostring(holder.card_name or holder_id)
                .. "'s "
                .. returned
                .. " returns to the deck; "
                .. tostring(ally.card_name or ally_id)
                .. " equips "
                .. item_name
                .. ".",
            { r = 0.7, g = 0.9, b = 1 }
        )
    end

    -- 🔴 NO SHUFFLE HERE, AND THAT IS THE CHANGE. This used to be the engine's
    -- last bare `Phases._shuffle_deck` IN THIS RESOLVER, kept bare because the two CA-41 sites
    -- above pushed the decks apart in opposite directions at equal totals and a
    -- resync would therefore delete the swapped-out item and duplicate the
    -- tutored one. Both sites now move the real cards, so the terminal is an
    -- ordinary guarded shuffle -- run from `settle`, inside the take's
    -- completion, because the deck box changes a frame after this line.
    --
    -- Pinned by the source-scan fence in spec/s37_deck_mirror_spec.lua, which
    -- now asserts SIX guarded shuffles and ZERO bare ones in this resolver.
    EffectRegistry.release_hp_defeats()
end

-- Phase 2F-4: Rites of Might — next ally attack deals extra damage = engaged allies count
--
-- 🔴 S35 B-1 — THE LATCH HONOURS `context.preview`, AND IT IS THE ONLY
-- CONSUME-ON-READ HANDLER IN THE ENGINE. "The ally's next attack" is
-- implemented as a one-shot spent on the `bonus_damage` read inside
-- `Combat.resolve_attack` -- which is also the function a bot's
-- evaluator, or any "what would this hit for?" readout, calls speculatively.
-- MEASURED before this guard: baseline damage 4, a preview returned 5 and ATE
-- the buff, and the attack actually made then dealt 4. Three echo spent on a
-- hypothesis, silently.
--
-- The fix is deliberately the latch and nothing else. Re-seating consumption
-- onto the `on_attack_result` seam (the Thunderous Devastation precedent)
-- would have changed which attacks consume the buff at all: only 4 of the 18
-- (S53 count) production `Combat.resolve_attack` call sites fire
-- `on_attack_result` (the four in actions.lua), so every skill
-- attack, spell attack, retaliation and free hit would have kept the buff
-- alive. That is a rules change, not a repair. See the docstring on
-- `Combat.resolve_attack` for the contract this leans on.
--
-- S53 CA-31 / RP-7 — THE BONUS RIDES `bonus_damage`, NOT THE POWS. This is
-- "extra damage", not a POW modifier, so it registers on the virtual stat
-- `bonus_damage`, which `Combat.resolve_attack` reads exactly ONCE, AFTER the
-- die is classified, and adds to EVERY result: a hit, a graze (until S53 the
-- latch closed on the `pow_hit` read and the graze branch used the unbuffed
-- `pow_graze` -- every graze starved, RP-7), a crit (+X once, not +2X), and a
-- natural 1 (game_rules.md §6.3: no POW modifiers, but "bonus damage" still
-- applies -- until S53 the latch was spent and the bonus thrown away, CA-31).
-- A preview still reports the bonus and leaves the latch up. A site that
-- later rebuilds `result.damage` (Disembody, Thunderous Devastation) re-adds
-- `result.bonus_damage` rather than re-reading this spent one-shot.
_resolvers["rites_of_might"] = function(_def, targets, player_key)
    local target_id = targets[1]
    if not target_id then
        return
    end
    -- Count engaged allies owned by player. S160 (delegated ruling 26): "allies
    -- YOU OWN" -- not an enemy controlled through Entrap the Mind (FAQ).
    local engaged_count = 0
    for uid, u in pairs(State.units) do
        if u.owner == player_key and (not State.owns or State.owns(u, player_key)) then
            local engaged = Engagement and Engagement.get_engaged_enemies(uid) or {}
            if #engaged > 0 then
                engaged_count = engaged_count + 1
            end
        end
    end
    -- Register the one-shot bonus damage for the next attack. S69: X is fixed
    -- at cast time and rides the record with the latch.
    Spells.arm_activation_effect(
        "rites_of_might",
        { target_id = target_id, engaged_count = engaged_count, used = false }
    )
end

-- S69 (D-23). data = {target_id, engaged_count, used}. THE LATCH IS ON THE
-- RECORD, read through Spells._live_effect_record, so a save between the spend
-- and the activation end writes it spent, and a State list replaced by an undo
-- or snapshot restore still receives the spend.
Spells._effect_base_sid["rites_of_might"] = function(d)
    return "spell:rites_of_might:" .. tostring(d.target_id)
end
Spells._effect_builders["rites_of_might"] = function(rec)
    local target_id = rec.data.target_id
    Events.on("on_compute_stat", function(payload)
        if payload.unit_id ~= target_id then
            return
        end
        local d = Spells._live_effect_record(rec).data
        if d.used then
            return
        end
        local engaged_count = d.engaged_count
        if payload.stat_name == "bonus_damage" then
            -- S66 (G1, review): BY NAME -- a Dual Spell caster can channel
            -- this twice on one ally; the two latches then apply the highest
            -- figure once, not the sum (the Forced March ruling).
            if StatMods and StatMods.contribute then
                StatMods.contribute(payload, "Rites of Might", engaged_count)
            else
                payload.value = payload.value + engaged_count
            end
            -- A PREVIEW REPORTS THE BONUS AND LEAVES THE LATCH UP. The
            -- modifier is applied either way -- a preview that hid the buff
            -- would be a differently-wrong evaluator -- and only the spend is
            -- conditional.
            if not (payload.context and payload.context.preview) then
                d.used = true
                -- S235: the defender this extra damage lands on, for its Spell Immunity (below).
                Spells.note_bonus_defender(d, payload, engaged_count)
            end
        end
    end, {
        source_id = rec.sid,
        priority = 3,
    })

    -- S235 (owner ruling 2026-12-10): the extra damage affects the DEFENDER, so a defender with Spell Immunity may
    -- ignore it. Spells.ask_bonus_immunity (S257: shared with Warana and Break the Striga).
    Spells.ask_bonus_immunity(rec, "Rites of Might", target_id)
end

---S257: a next-attack bonus spell's latch was spent by a real attack: note the defender its extra damage lands on
---and how much, for that defender's Spell Immunity question (Spells.ask_bonus_immunity).
---@param d table the effect record's data
---@param payload table the `bonus_damage` on_compute_stat payload
---@param amount number|nil the extra damage this spell added
function Spells.note_bonus_defender(d, payload, amount)
    local defender = payload.context and payload.context.defender_id
    if type(defender) == "string" and (tonumber(amount) or 0) > 0 then
        d.ignorable = { defender = defender, amount = tonumber(amount) }
    end
end

---S235 / S257 (owner rulings 2026-12-10 and 2026-12-16): "an ally's next attack deals X extra damage" affects the
---DEFENDER, so a defender with Spell Immunity may ignore it ("Whenever a spell would affect this unit, it may ignore
---that spell"). Rites of Might, Warana and Break the Striga. The bonus is read inside the synchronous
---Combat.resolve_attack, where no prompt can be raised, so the question is asked where the attack's damage is about
---to be dealt (the on_damage_about_to_be_dealt continuations): an ignore takes this spell's extra damage back off.
---Matched on the attack that spent the latch (Spells.note_bonus_defender): this ally's attack damage, on that
---defender, carrying a bonus at least this large. One question per spell name (two casts of one spell: the larger X,
---as applied); each spell is named in its own question and announce line, and an ignore removes only its own bonus.
---S257: the questions go FIRST in the continuations, ahead of Protection's absorb and Persist, so nothing reads the
---damage with an ignored bonus still in it. Resistance and the other reductions are plain subtractions with one clamp
---at the end (Combat.apply_damage), so taking the bonus off after them leaves what they would have left of the base.
---@param rec table the effect record
---@param spell_name string the card name asked about
---@param target_id string the ally whose next attack carries the bonus
function Spells.ask_bonus_immunity(rec, spell_name, target_id)
    Events.on("on_damage_about_to_be_dealt", function(payload)
        local d = Spells._live_effect_record(rec).data
        local ign = d.ignorable
        if type(ign) ~= "table" or payload.source ~= "attack" or payload.source_unit_id ~= target_id then
            return
        end
        if payload.target_id ~= ign.defender then
            return
        end
        local sc = type(payload.source_context) == "table" and payload.source_context or {}
        local atk = type(sc.attack) == "table" and sc.attack or nil
        if atk and (tonumber(atk.bonus_damage) or 0) < (tonumber(ign.amount) or 0) then
            return
        end
        d.ignorable = nil
        if not payload.continuations then
            return -- a bare caller cannot wait for a prompt: the extra damage stands
        end
        if not (EffectRegistry and EffectRegistry.has_skill(ign.defender, "Spell Immunity")) then
            return
        end
        payload._s257_bonus = payload._s257_bonus or {}
        local shared = payload._s257_bonus[spell_name]
        if type(shared) == "table" then
            shared.amount = math.max(shared.amount, tonumber(ign.amount) or 0)
            return
        end
        shared = { amount = tonumber(ign.amount) or 0 }
        payload._s257_bonus[spell_name] = shared
        local defender = ign.defender
        payload._s257_front = (payload._s257_front or 0) + 1
        table.insert(payload.continuations, payload._s257_front, function(done)
            local answered = false
            Spells.check_spell_immunity(defender, spell_name, function(immune)
                if answered then
                    return
                end
                answered = true
                if immune then
                    Spells._announce_ignorers({ defender }, spell_name)
                    payload.amount = math.max(0, (tonumber(payload.amount) or 0) - shared.amount)
                end
                done()
            end)
        end)
    end, {
        source_id = rec.sid,
        priority = 1,
    })
end

-- Phase 2F-4 / S35 Item 3: Thunderous Devastation — "During this activation on
-- an ally's next attack: graze becomes hit; hit becomes crit. You may push the
-- defender up to X inches, X = damage dealt by that attack."
--
-- Two handlers under ONE source_id (Events.off removes across event names, so
-- the single _activation_effects insert cleans both at activation end):
--  * H1 on on_attack_result (the sync result-mutation seam, actions.lua) does
--    the upgrade in place, recomputing damage exactly the way the engine's own
--    Disembody graze recalc does (_after_hit_window). Because the seam fires
--    before the hit_scored window / chat / tracking, the upgraded result is
--    what every downstream reader sees.
--  * H2 on on_attack_resolved arms the push via the continuations channel with
--    the Knockback prompt (registry.lua's _register_knockback_generic shape).
--
-- Rulings bound (session owner, S35 Stage A — do not re-litigate):
--  * R3.1 push only on the hit→crit arm (the push sentence sits inside the
--    second bullet of the printed text): no push on graze→hit, none on a
--    natural crit.
--  * R3.2 the buff is consumed by the ally's next attack whatever its result —
--    "next attack" is a timing, not a condition (a natural crit_hit or
--    crit_graze uses it up with no upgrade).
--  * R3.3 X = final result.damage read at on_attack_resolved, so a Disembody
--    downgrade in the hit_scored window shrinks the push.
--  * R3.4 retaliation rolls are excluded — they never fire on_attack_result
--    (scoping lives at the fire sites, actions.lua). The "mirrored" half of
--    this clause was SUPERSEDED in S57 (R-S57-1 §2): an Arcane Mirroring
--    mirrored attack is now the ally's own granted attack and consumes the
--    buff like any other -- owner to confirm (G25).
_resolvers["thunderous_devastation"] = function(_def, targets, player_key)
    local target_id = targets and targets[1]
    local unit = target_id and State.units[target_id]
    if not unit then
        return
    end
    -- Resolver-side ownership guard (phase_2r.md §7b closeout class): "an
    -- ally's next attack" — the picker only offers allies, so this is the
    -- scripted door's enforcement.
    if unit.owner ~= player_key then
        _refuse_side(
            "Thunderous Devastation",
            target_id,
            "is not your ally -- the buff rides a unit you own into its next attack."
        )
        return
    end

    Spells.arm_activation_effect("thunderous_devastation", {
        target_id = target_id,
        player_key = player_key,
        used = false,
    })
end

-- S69 (D-23). data = {target_id, player_key, used}. `used` (R3.2) is on the
-- record, read through Spells._live_effect_record. `push_armed` stays a
-- closure local ON PURPOSE: it spans H1 -> H2 of ONE attack, and a reload
-- between them is a G36 class-B settle (reload_recovery_design.md section
-- 5.2 / 5.4) that abandons that attack -- its on_attack_resolved never fires,
-- so a persisted push would have nothing to ride.
Spells._effect_base_sid["thunderous_devastation"] = function(d)
    return "spell:thunderous_devastation:" .. tostring(d.target_id)
end
Spells._effect_builders["thunderous_devastation"] = function(rec)
    local target_id = rec.data.target_id
    local player_key = rec.data.player_key
    local source_id = rec.sid
    local push_armed = nil

    -- H1: upgrade the ally's next attack result, in place.
    -- SQ-3 RULED (S35 fix round): a double cast on the same ally COMPOUNDS —
    -- both live H1 closures fire in sequence, upgrading one attack
    -- graze→hit→crit (the S34 stacked-Fortune's-Favor precedent: stacked
    -- effects compose on the current, effective state). Register row.
    Events.on("on_attack_result", function(payload)
        if payload.attacker_id ~= target_id then
            return
        end
        local d = Spells._live_effect_record(rec).data
        if d.used then
            return
        end
        d.used = true -- R3.2: consumed whatever the result
        local result = payload.result
        local attacker_label = tostring(
            (State.units[payload.attacker_id] and State.units[payload.attacker_id].card_name) or payload.attacker_id
        )
        local ctx = {
            attack_type = payload.attack_type,
            attacker_id = payload.attacker_id,
            defender_id = payload.target_id,
        }
        -- S126: a CRITICAL graze is a graze for this bullet. July 2026 FAQ p24,
        -- THUNDEROUS DEVASTATION: "Q: Does this spell turn a critical graze into
        -- a hit? A: Yes." (overrides R3.2's "a natural crit_graze uses it up with
        -- no upgrade"). It becomes a plain hit: is_critical drops, no push.
        if result.result_type == "graze" or result.result_type == "crit_graze" then
            result.result_type = "hit"
            result.is_critical = false
            local pow_hit = Combat.effective_stat(payload.attacker_id, "pow_hit", ctx)
            local pow_mod = Combat.effective_stat(payload.attacker_id, "pow_mod", ctx)
            -- S53: + the named bonus resolve_attack already read (a re-read
            -- would find a one-shot like Rites of Might spent).
            result.damage = pow_hit + pow_mod + (result.bonus_damage or 0)
            -- CS-6 (S35 fix round): announce the upgrade — without this line
            -- the chat shows raw arithmetic under an upgraded label and the
            -- opponent cannot tell the spell from an engine bug.
            if printToAll then
                printToAll(
                    "[Thunderous Devastation] " .. attacker_label .. ": graze upgraded to hit",
                    { r = 0.6, g = 1, b = 0.6 }
                )
            end
        elseif result.result_type == "hit" then
            result.result_type = "crit_hit"
            local pow_hit = Combat.effective_stat(payload.attacker_id, "pow_hit", ctx)
            local pow_graze = Combat.effective_stat(payload.attacker_id, "pow_graze", ctx)
            local pow_mod = Combat.effective_stat(payload.attacker_id, "pow_mod", ctx)
            result.damage = pow_hit + pow_graze + pow_mod + (result.bonus_damage or 0)
            result.is_critical = true
            push_armed = { defender = payload.target_id } -- R3.1: this arm only
            if printToAll then
                printToAll(
                    "[Thunderous Devastation] " .. attacker_label .. ": hit upgraded to critical hit",
                    { r = 0.3, g = 1, b = 0.3 }
                )
            end
        end
    end, {
        source_id = source_id,
        priority = 3,
        owner = player_key, -- S66 (G3): the caster's seat owns the trigger
        description = "Thunderous Devastation",
    })

    -- H2: on the same attack's on_attack_resolved, offer the push. The
    -- continuations drain runs before the attack's callback (actions.lua), so
    -- the prompt cannot be clobbered by the next action prompt.
    Events.on("on_attack_resolved", function(data)
        if not push_armed then
            return
        end
        if data.attacker_id ~= target_id or data.target_id ~= push_armed.defender then
            return
        end
        local defender_id = push_armed.defender
        push_armed = nil
        -- R3.3: X = the attack's final result.damage. That rule is unchanged for
        -- an attack Distract did not touch.
        local max_push = data.result and data.result.damage or 0
        -- S292 (owner ruling 2026-12-24, CD.md D3): "X is equal to the damage
        -- dealt by that attack" -- after Distract turned the hit into a critical
        -- graze, X is the damage that attack actually dealt to the defender
        -- (`dealt_to`, booked by Combat.note_attack_dealt after reductions and
        -- preventions: a fully warded graze books 0, so no push), not the scored
        -- damage Distract replaced (`result.damage` is left as scored,
        -- templates.lua Distract). Only when nothing was booked for the defender
        -- is the critical graze's own figure used (Templates.distract_damage).
        -- S292 fix round (ring E3): `dealt` is nil, never false, when nothing was
        -- booked, so that fallback runs (it used to be skipped and X was 0).
        --
        -- Owner ruling 2026-12-24 (second answer, review E3b): X is ALWAYS the
        -- damage the attack actually dealt, Distract or not -- a hit a Ward fully
        -- prevented pushes 0, one Resistance cut pushes by what landed. `dealt_to`
        -- counts the share an absorber took for the defender too (it is keyed by
        -- the unit the damage was meant for): that is damage dealt by the attack.
        -- Nothing booked (a caller that never reached the damage step): the
        -- scored damage as before, or the critical graze's figure when distracted.
        if data.result then
            local dealt = nil
            if type(data.result.dealt_to) == "table" then
                dealt = tonumber(data.result.dealt_to[defender_id])
            end
            if dealt == nil and data.result.distracted then
                dealt = Templates and Templates.distract_damage and Templates.distract_damage(data.result) or 0
            end
            if dealt ~= nil then
                max_push = dealt
            end
        end
        local attacker = State.units[target_id]
        if max_push <= 0 or not attacker or not State.units[defender_id] then
            return -- nothing to push, or the defender did not survive the attack
        end
        local attacker_pos = attacker.position
        -- S205: the caster's push; a Heavy enemy ignores it (no prompt).
        local by = player_key
        if Movement.heavy_ignores(defender_id, by) then
            Movement.heavy_note(defender_id, "push")
            return
        end
        if not data.continuations then
            -- Direct-fire caller (tests that don't drain a continuations
            -- queue): apply the full push with no prompt — same fallback as
            -- EffectRegistry._register_knockback_generic.
            Movement.force_push(defender_id, attacker_pos, max_push, { by = by })
            return
        end
        table.insert(data.continuations, function(done)
            local function offer_push()
                if UI_Decision and UI_Decision.show_knockback_prompt then
                    UI_Decision.show_knockback_prompt({
                        attacker_id = target_id,
                        target_id = defender_id,
                        max_inches = max_push,
                        on_resolve = function(distance)
                            -- S268: the push's queue drained before done() (a
                            -- lethal Hazardous landing's defeat first).
                            local conts = {}
                            if distance and distance > 0 and State.units[defender_id] then
                                Movement.force_push(
                                    defender_id,
                                    attacker_pos,
                                    distance,
                                    { by = by, continuations = conts }
                                )
                            end
                            Events.drain_continuations(conts, done, "on_move_resolved")
                        end,
                    })
                else
                    -- No UI bound (unit tests without the UI layer): apply the
                    -- full push so the engine behaves predictably.
                    local conts = {}
                    Movement.force_push(defender_id, attacker_pos, max_push, { by = by, continuations = conts })
                    Events.drain_continuations(conts, done, "on_move_resolved")
                end
            end
            -- S235 (owner ruling 2026-12-10): the push affects the defender, so a defender with Spell Immunity is
            -- asked first (Spells.check_spell_immunity: no prompt without the skill); an ignore means no push. The
            -- upgrade itself is the attacker's and stands.
            if not State.units[defender_id] then
                done()
                return
            end
            local answered = false
            Spells.check_spell_immunity(defender_id, "Thunderous Devastation", function(immune)
                if answered then
                    return
                end
                answered = true
                if immune then
                    Spells._announce_ignorers({ defender_id }, "Thunderous Devastation")
                    done()
                    return
                end
                offer_push()
            end)
        end)
    end, {
        source_id = source_id,
        priority = 3,
        owner = player_key, -- S66 (G3): the caster's seat owns the trigger
        description = "Thunderous Devastation",
    })
end

-- Phase 2F-4: Entrap the Mind
-- S121: ASYNC, so control returns the moment the controlled unit's 2AP are
-- done. July 2026 FAQ p5 erratum (card text): "Choose a non-Seeker enemy to
-- control. You may have that unit use up to 2AP to perform actions or use its
-- abilities as if it were its own activation and it is an ally while using its
-- actions and abilities. Then, return that unit to its owner's control." --
-- "Clarified that the spell does not create a separate activation." Until S121
-- the grant was left to the spell tail's drain and control came back only at
-- the CASTER's activation end (the "KNOWN LIMITATION" in legacies.lua), i.e.
-- the unit stayed an ally after its actions were over. A refused start
-- (false) is synchronous, so the dispatcher runs the tail itself.
_resolvers["entrap_the_mind"] = function(_def, targets, player_key, resolver_done)
    local target_id = targets[1]
    if not target_id then
        return
    end
    if Legacies and Legacies.resolve_entrap_the_mind then
        -- A replay outside play_spell passes no resolver_done (see _resolvers'
        -- header): then the pre-S121 drain path runs and nothing is async.
        local started = Legacies.resolve_entrap_the_mind(player_key, target_id, resolver_done)
        return started == true and resolver_done ~= nil
    end
end

-- =========================================================
-- Infrastructure helpers (Phase 2F-3)
-- =========================================================

---Snapshot a unit's attachments as {name, guid} PAIRS, in list order.
---
---S28 B1 (#12). The resolvers that replace a unit and keep its kit used to
---snapshot bare NAMES, which throws away the only record of WHICH physical
---card each name is. Re-equipping from that snapshot then produced an unbound
---attachment on the replacement, and — because nothing knew the GUID any more
---— the card object stayed parked at the DEAD unit's dock while its unit card
---flew off to the hand zone or the banish pile. The player was left with an
---item lying loose in the deployed row and a unit whose card showed nothing
---under it.
---
---Reads through `EffectRegistry.attachment_guid`, which normalises the `""`
---sentinel to nil, so `guid` here is either a real GUID or absent — never the
---sentinel. `Spells._reequip_snapshot` puts the sentinel back by passing nil
---to a three-arg equip.
---
---Must be taken BEFORE the unequip loop: `unequip_attachment` rebuilds both
---lists, so the NAME-GUID PAIRING is only readable here. (Each unequip does
---return the GUID it removed, but by-name removal takes the first match, so a
---loop that pairs as it goes can hand two same-named copies each other's
---binding; the snapshot keeps every pair intact up front.)
---@param unit table|nil the unit about to lose its attachments
---@return table[] list of `{ name = string, guid = string|nil }`, in list order
function Spells._snapshot_attachments(unit)
    local out = {}
    if type(unit) ~= "table" or not unit.attachments then
        return out
    end
    for i, name in ipairs(unit.attachments) do
        table.insert(out, { name = name, guid = EffectRegistry.attachment_guid(unit, i) })
    end
    return out
end

---S92 (RP-10): the GUID set a by-name dock scan beside unit `unit_id` must
---never take -- the unit's own card and every card bound to its kit -- merged
---with `extra` (a set). Decree of Valcaris' refused-kit return passes its
---replacement here: the replacement deployed into the departed ally's slot, so
---its re-equipped kit docks inside the same scan box.
---@param unit_id string|nil
---@param extra table|nil set of GUIDs
---@return table set
function Spells._replacement_kit_guids(unit_id, extra)
    local out = {}
    for g, v in pairs(type(extra) == "table" and extra or {}) do
        if v then
            out[g] = true
        end
    end
    local unit = unit_id and State.units[unit_id]
    if type(unit) ~= "table" then
        return out
    end
    if type(unit.card_guid) == "string" and unit.card_guid ~= "" then
        out[unit.card_guid] = true
    end
    if type(unit.relic_card_guid) == "string" and unit.relic_card_guid ~= "" then
        out[unit.relic_card_guid] = true
    end
    for i in ipairs(unit.attachments or {}) do
        local g = EffectRegistry.attachment_guid and EffectRegistry.attachment_guid(unit, i)
        if type(g) == "string" and g ~= "" then
            out[g] = true
        end
    end
    return out
end

---Re-equip a `Spells._snapshot_attachments` snapshot onto another unit,
---carrying each binding and moving each physical card to its new dock.
---
---🔴 THE EQUIP CAN BE REFUSED and the refusal is routine, not exotic: the
---replacement may have fewer item slots than the unit it replaces (an elite
---Man-at-Arms carrying two items, replaced by a basic with one), may already
---hold a relic, or may have Clumsy. `equip_attachment` reports that as
---`false, reason` and appends NOTHING. Docking on an unchecked
---`#unit.attachments` after a refusal would send the refused card to the slot
---of the item that IS there — two cards coincident and unlocked, which is
---precisely what TTS auto-groups into a Deck, losing both GUID bindings.
---So: check `ok`, then confirm the tail really is the name we just equipped.
---
---The GUID itself is carried by `equip_attachment`'s third argument, which
---binds it in the same statement that inserts the name — there is no window in
---which the two lists disagree, and a refused equip binds nothing at all. This
---function never touches `unit.attachment_guids` directly, so G9 density is
---the registry's guarantee, not a second implementation of it here.
---
---Docking is gated on a non-empty GUID rather than left to
---`Bridge.move_card_to_attachment_slot`'s own nil guard, matching the deploy
---swap in phases.lua: an unbound attachment is then visibly a no-op at the
---call site instead of a call that quietly does nothing one file away.
---
---`slot_index` is passed EXPLICITLY. The Bridge's fallback derives the dock
---from `#unit.attachments` at call time, which is only right while the call is
---the single move following a single equip — true here today, but one extra
---equip anywhere in this loop would silently stack every remaining card on top
---of the last one.
---🔴 S44 / CA-51: IT NOW REPORTS WHAT IT REFUSED, and the refusals are the
---FIRST return value, because they are the ones a caller must do something
---about. A refused entry is a card that is on no unit, in no pile and bound to
---a dock whose owner may already have left the table; before S44 both callers
---discarded the return and the item simply vanished. `equipped` is still
---returned behind it — nothing reads it today, and it is kept only so the
---function still says what it DID as well as what it did not.
---
---A refusal is `equip_attachment` answering false (rank, slot, Clumsy, a relic
---already worn). The narrower case where it answers TRUE but the tail is not
---the name we asked for is NOT a refusal: the registry appended, so the item is
---on the unit — only the dock move is skipped, which is what the block comment
---above is about.
---@param unit_id string the unit receiving the kit
---@param snapshot table[] from Spells._snapshot_attachments
---@return table[] refused the `{ name, guid }` entries that were NOT equipped
---@return string[] equipped names actually equipped, in order
function Spells._reequip_snapshot(unit_id, snapshot)
    local refused, equipped = {}, {}
    if type(snapshot) ~= "table" then
        return refused, equipped
    end
    if type(unit_id) ~= "string" then
        -- No receiver at all, so nothing was received: the WHOLE snapshot is
        -- refused. Returning an empty list here would tell the caller the kit
        -- had landed somewhere, which is the exact lie CA-51 was.
        for _, att in ipairs(snapshot) do
            table.insert(refused, att)
        end
        return refused, equipped
    end
    for _, att in ipairs(snapshot) do
        -- S43 / CA-50: `transfer`. This is the receiving half of the pair whose
        -- giving half (Decree of Valcaris / Deadly Bargain) also says transfer,
        -- so a Hammerhaft seat nets zero prompts and zero echo across the move.
        local ok = EffectRegistry.equip_attachment(unit_id, att.name, att.guid, { reason = "transfer" })
        if ok then
            -- Re-read the unit each pass rather than hoisting it: equipping
            -- fires skill grants and a Max Health resync, and an effect that
            -- removed the unit mid-loop would leave a hoisted reference
            -- pointing at a table nothing else can reach.
            local unit = State.units[unit_id]
            local names = unit and unit.attachments
            -- equip APPENDS, so the entry it just wrote is the tail. Confirm
            -- the tail is actually the name we asked for before using the index
            -- as a dock slot; see the block comment above for what an unchecked
            -- index costs.
            local index = names and #names or 0
            if index > 0 and names[index] == att.name then
                table.insert(equipped, att.name)
                if att.guid and att.guid ~= "" and Bridge and Bridge.move_card_to_attachment_slot then
                    Bridge.move_card_to_attachment_slot(unit_id, att.guid, index)
                end
            end
        else
            table.insert(refused, att)
        end
    end
    return refused, equipped
end

---Dispatch a departing unit's physical CARD to the pile its logical copy just
---went to.
---
---Branch-for-branch the non-defeat twin of Combat._finalize_defeat's dispatch
---(combat.lua). The destinations differ only in that a non-defeat exit can
---send a card back to the HAND, which a defeat never does.
---
---No-op on a missing card_guid — the normal state for a unit whose physical
---card was never found (a Deck-Importer game, a summon of a card with no
---printed copy). Every Bridge primitive here already returns immediately on
---nil, so the guard is belt-and-braces rather than a gate.
---@param owner string|nil owner of the destination pile
---@param card_guid string|nil the unit's bound card GUID
---@param dest string|nil "hand" | "discard" | "banish"; anything else is a no-op
function Spells._release_unit_card(owner, card_guid, dest)
    if not Bridge or not owner or type(card_guid) ~= "string" or card_guid == "" then
        return
    end
    if dest == "hand" and Bridge.move_card_to_hand then
        Bridge.move_card_to_hand(owner, card_guid)
    elseif dest == "discard" and Bridge.move_card_to_discard then
        Bridge.move_card_to_discard(owner, card_guid)
    elseif dest == "banish" and Bridge.move_card_to_banish then
        Bridge.move_card_to_banish(owner, card_guid)
    end
end

---Release a unit's PHYSICALS when the unit leaves play by a route that is NOT
---a defeat — returned to hand, banished as a cost, consumed by an effect.
---
---The non-defeat twin of Combat._finalize_defeat's tail (combat.lua), which
---owes THREE things in this order, not one:
---
---  1. reset the HP bar and clear the ACTIVATED plate while the model is still
---     addressable;
---  2. park the standee back at the tray slot recorded in its GMNotes so it can
---     be re-deployed when the card comes back, falling through to destroying
---     it only when there is no origin to return it to
---     (Bridge.return_standee_to_origin's own fallback chain ends in the
---     miniature pool, then destroy);
---  3. dispatch the unit's physical CARD to whichever pile the caller just put
---     its logical copy in.
---
---Step 3 was missing and is not cosmetic. The card stayed face-up in the
---deployed-card area — publicly visible, while the owner's logical hand said
---otherwise — and the NEXT summon of that card scans the hand zone, finds
---nothing, and binds no card_guid at all, reinstating exactly the defeat-path
---no-op Spells._bind_summoned_card exists to fix, plus a second orphan on the
---table.
---
---Step 1 is unreachable by any later repair. The caller drops the unit from
---State.units, and HudCompat.resync_health / resync_activated_labels both walk
---pairs(State.units) — so they are structurally blind to this model and a bar
---or plate left wrong here is PERMANENT. effects/legacies.lua's Everlasting
---Heart park, the only other path that parks a LIVE model, carries the same
---reasoning at length. Each half gets its OWN pcall: HudCompat.reset_health is
---a bare pair of obj.calls with no internal guard, and a stale-userdata fault
---in either must not cost the other, nor the park and the card dispatch queued
---behind them.
---
---All of this became load-bearing the moment Spells._deploy_unit started
---binding REAL objects. Until then a summoned unit's guid was the synthetic
---"guid_<uid>" (so `destroyObject(getObjectFromGUID(unit.guid))` resolved to
---nothing) and its card_guid was nil — both halves were accidentally correct
---by being no-ops. With a real model bound, the old line would destroy one of
---the mod's shipped standees permanently, and the mod ships a finite number of
---each.
---@param unit table|nil the unit leaving play (reads guid, card_guid, owner, max_health)
---@param card_dest string|nil "hand" | "discard" | "banish"; nil leaves the card where it is
function Spells._release_unit_model(unit, card_dest)
    if type(unit) ~= "table" then
        return
    end

    local guid = unit.guid
    if type(guid) == "string" and guid ~= "" then
        if unit.max_health then
            pcall(function()
                if HudCompat and HudCompat.reset_health and getObjectFromGUID then
                    local model = getObjectFromGUID(guid)
                    if model then
                        HudCompat.reset_health(model, unit.max_health)
                    end
                end
            end)
        end
        pcall(function()
            if HudCompat and HudCompat.set_activated and getObjectFromGUID then
                local model = getObjectFromGUID(guid)
                if model then
                    HudCompat.set_activated(model, false)
                end
            end
        end)

        if Bridge and Bridge.return_standee_to_origin then
            Bridge.return_standee_to_origin(guid)
        else
            local obj = getObjectFromGUID(guid)
            if obj then
                destroyObject(obj)
            end
        end
    end

    Spells._release_unit_card(unit.owner, unit.card_guid, card_dest)
end

---Push a freshly claimed standee's activation tint into line with the engine.
---
---A spell summon enters play REFRESHED unless something says otherwise
---(`_deploy_unit` sets `exhausted = (opts.exhausted == true) or
---Bridge.deploys_exhausted(card_name)`: a card that says "exhausted", such as
---Mind Harvest, or a unit printed Drained; December 2026 FAQ p14, DEPLOY:
---units deployed by abilities or spells enter refreshed unless specified).
---Every other exhaust path pairs the flag with HudCompat.set_activated —
---Actions.begin_activation does it, Combat.process_defeat clears it. Without
---this an exhausted summon's raised model renders READY while the engine holds
---exhausted = true: the player clicks it to activate, is refused, and nothing
---on the table explains why. It self-corrects only at the end-of-round refresh.
---
---Twin of the identically-named file-local in skills.lua. It is a TABLE
---function here on purpose: the build concatenates every module into one
---chunk, so a second top-level `local function _sync_claimed_standee_hud`
---would shadow that one for everything defined after it.
---
---Guarded terminal: pcall'd, because it runs inside
---Bridge.claim_standee_for_card's callback, which can itself be reached from a
---decision callback under a continuations drain (G1). A HUD fault must not
---unbind the GUID we just wrote.
---@param guid string GUID of the claimed standee
---@param exhausted boolean|nil The unit's engine-side exhausted flag
function Spells._sync_claimed_standee_hud(guid, exhausted)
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

---Bind a real standee to a freshly summoned unit.
---
---The model already exists: Bridge.return_standee_to_origin parks a defeated
---unit's standee back at its tray slot rather than destroying it ("units can
---come back from the discard pile"), so raising a unit is a CLAIM, not a
---spawn. Since S25 the claim also falls back to the miniature pool when
---nothing idle is on the table, which is what makes it work in a
---Deck-Importer game where setup never placed a single model.
---
---**Fire-and-forget, never CPS.** Spells._deploy_unit returns `uid`
---SYNCHRONOUSLY and three call sites capture that return value and equip
---attachments onto it: `decree_of_valcaris` and `deadly_bargain` in this file,
---and `back_for_more` in effects/spells_swift.lua. (Earlier drafts of this
---block named "Soul Swap" — there is no such resolver.) Turning
---this into a continuation would break them silently. The claim's callback may
---fire on a LATER frame — Bridge.claim_standee_for_card's pool fallback waits
---on takeObject — so the callback re-checks that the unit still exists before
---writing to it.
---
---**Guarded terminal (G1/G3).** The Bridge call is pcall-wrapped and failure
---is a supported outcome: the unit keeps its synthetic `guid_<uid>` and stays
---logical-only, which is what every spell summon did before this change.
---
---NOTE (gap, deliberate): Bridge.place_unit ALSO renames the physical unit
---card to the standee's full name so duplicates stay distinguishable. That is
---now reachable here — Spells._bind_summoned_card gives the unit a card object
---— but the two callbacks are independent and either can be the late one, so
---pairing them needs a join. Left for a follow-up; skills.lua:1479 carries the
---same gap.
---@param uid string
---@param card_name string
---@param owner string owner of the NEW unit, which is not always the caster
---@param position table {x,y,z}
---@param preferred_guid string|nil S179: the model the seat dragged to
---  `position` (Answer the Call) -- claimed first, in place
function Spells._claim_summoned_standee(uid, card_name, owner, position, preferred_guid)
    if not (Bridge and Bridge.claim_standee_for_card) then
        return
    end
    local claim_opts = preferred_guid and { preferred_guid = preferred_guid } or nil
    local ok, err = pcall(function()
        local function on_claimed(success, guid, detail)
            if success and type(guid) == "string" and guid ~= "" then
                local unit = State.units[uid]
                if not unit then
                    -- The unit went away inside the takeObject window (a
                    -- reaction defeated it; Mind Harvest's summon belongs to
                    -- the opponent and can be answered). Bailing out silently
                    -- leaves a REAL mini — pulled from the 132-mini pool —
                    -- standing on the battlefield forever, bound to nothing.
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
                -- in between (an attachment equipped onto the fresh unit, e.g.
                -- Amulet of Vigor on a Decree of Valcaris replacement) pushed
                -- its delta at the synthetic guid and had it silently dropped,
                -- leaving the model permanently reading the printed statline
                -- while the engine holds the real one. Nothing later repairs
                -- it: HudCompat.resync_health has no production caller.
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
                Spells._sync_claimed_standee_hud(guid, unit.exhausted)
                return
            end
            if printToAll then
                printToAll(
                    "[Engine] " .. card_name .. " summoned without a model: " .. tostring(detail),
                    { 1, 0.7, 0.4 }
                )
            end
        end
        if claim_opts then
            Bridge.claim_standee_for_card(card_name, owner, position, on_claimed, claim_opts)
        else
            Bridge.claim_standee_for_card(card_name, owner, position, on_claimed)
        end
    end)
    if not ok and printToAll then
        printToAll("[Engine] standee claim failed for " .. card_name .. ": " .. tostring(err), { 1, 0.5, 0.5 })
    end
end

---Bind a freshly summoned unit to its PHYSICAL CARD.
---
---Without this `unit.card_guid` is nil, and Combat.process_defeat's
---move_card_to_discard / move_card_to_banish / move_card_to_seeker_zone all
---take a card_guid and return immediately on nil — so for every summoned unit
---the physical card silently never left play. A Fallen unit raised out of the
---discard could be raised again, forever, off a card sitting on the
---battlefield.
---
---`source` is a HARD restriction, not a preference (see
---Bridge.take_card_to_deployed_area): the caller knows which pile the logical
---copy came out of, and a fallback across piles would steal a duplicate the
---player is holding in hand.
---
---Fire-and-forget and late-by-contract for the same reasons as the standee
---claim above — hence the re-check that the unit still exists.
---
---A failed bind is beacon-gated rather than broadcast: it is expected in a
---Deck-Importer game and for any summon of a card with no physical copy, and
---the unit is fully playable either way.
---
---**`on_bound` (S51 / CA-45).** Optional, and every pre-S51 caller passes
---nothing. It is the only way to act on the card AFTER it is bound: the bind
---is late by contract (a merged discard pile or the draw deck goes through
---takeObject), so anything that anchors on `unit.card_guid` -- Back for More's
---relic dock -- must run from here rather than after `_deploy_unit` returns.
---Fired AT MOST ONCE -- and never, if the bridge's take callback never
---arrives (no timeout exists to fire it) -- from the same callback that writes
---`card_guid`:
---`on_bound(true, card_guid)` when the write happened, `on_bound(false)` when
---the bridge reported failure, the unit left play in the meantime, or the
---bridge call threw before resolving. A local latch makes it one-shot even if
---the bridge's own callback ever arrives twice. It is pcall'd (guarded
---terminal, G1): it can run inside a takeObject callback or a decision drain,
---and a fault in it must not unbind the card just written.
---@param uid string
---@param player_key string owner of the deployed-card area to park it in
---@param card_name string
---@param source string|nil "hand" | "discard" | "deck"
---@param on_bound fun(success: boolean, card_guid: string|nil)|nil
function Spells._bind_summoned_card(uid, player_key, card_name, source, on_bound)
    local fired = false
    local function report(success, card_guid)
        if fired then
            return
        end
        fired = true
        if type(on_bound) == "function" then
            local ok_cb, err_cb = pcall(on_bound, success, card_guid)
            if not ok_cb and printToAll then
                printToAll(
                    "[Engine] card-bound follow-up failed for " .. tostring(card_name) .. ": " .. tostring(err_cb),
                    { 1, 0.5, 0.5 }
                )
            end
        end
    end
    if not (Bridge and Bridge.take_card_to_deployed_area) then
        report(false)
        return
    end
    local ok, err = pcall(function()
        Bridge.take_card_to_deployed_area(player_key, card_name, source, function(success, card_guid)
            if fired then
                return
            end
            if success and type(card_guid) == "string" and card_guid ~= "" and State.units[uid] then
                State.units[uid].card_guid = card_guid
                report(true, card_guid)
            else
                report(false)
            end
        end)
    end)
    if not ok then
        if Config and Config.DEBUG_BEACONS and printToAll then
            printToAll("[Engine] card bind failed for " .. card_name .. ": " .. tostring(err), { 1, 0.5, 0.5 })
        end
        report(false)
    end
end

---Deploy a unit onto the battlefield from a card.
---@param player_key string Owner of the new unit
---@param card_name string Card name from CARD_DB (must be unit/seeker type)
---@param position table {x,y,z}
---@param opts table|nil deploy options: `card_source` ("hand" | "discard" |
---       "deck"), `exhausted`, `transfer_attachments` / `source_unit_id` /
---       `exclude_relics` / `relics_only`, and `on_card_bound` -- an optional
---       fun(success, card_guid) handed to Spells._bind_summoned_card, fired
---       at most once when the physical card is (or fails to be) bound, which
---       may be a LATER frame than this function's return. S179:
---       `preferred_standee` -- the GUID of a model the seat dragged to
---       `position` (Answer the Call; S180 Dimension Breach, Mind Harvest),
---       claimed first and in place.
---@return string|nil new_unit_id, or nil on failure
function Spells._deploy_unit(player_key, card_name, position, opts)
    opts = opts or {}
    local card = CARD_DB and CARD_DB[card_name]
    if not card then
        return nil
    end
    if card.card_type ~= "unit" and card.card_type ~= "seeker" then
        return nil
    end

    -- Generate unique ID
    local uid = "deployed_" .. card_name:gsub("%s+", "_"):lower() .. "_" .. tostring(os.clock()):gsub("%.", "")
    if State.units[uid] then
        uid = uid .. "_" .. tostring(math.random(1000, 9999))
    end

    -- Stats come from the ONE canonical CARD_DB -> engine mapper. Do NOT
    -- re-derive them here: the previous inline version read flat card.acc /
    -- card.spd / card.hp fields, a shape no CARD_DB entry has (all 54 unit
    -- cards nest them under card.stats), so every read returned nil and every
    -- summoned unit silently got the fallback statline regardless of its card.
    -- Duplicating the mapping is exactly what let the two copies drift.
    local stats = Bridge._map_card_stats(card)
    local max_health = stats.hp

    -- Create State.units entry
    State.units[uid] = {
        guid = "guid_" .. uid,
        card_name = card_name,
        owner = player_key,
        position = position or { 0, 1, 0 },
        -- S121: default REFRESHED. July 2026 rulebook p10: "Units can be in
        -- one of two states ... REFRESHED (upright) or EXHAUSTED (sideways).
        -- Units enter play refreshed." Only a card whose own text says
        -- "exhausted" passes `exhausted = true` (Mind Harvest: "your opponent
        -- must deploy it exhausted"; Convoke Fallen: "play it exhausted").
        -- S212: or Drained ("This unit is deployed exhausted.").
        exhausted = (opts.exhausted == true) or Bridge.deploys_exhausted(card_name),
        health = max_health,
        max_health = max_health,
        conditions = {},
        attachments = {},
        deployed_this_round = true,
        stats = stats,
        skills = {},
    }

    -- Copy skills from card
    if card.skills then
        for _, skill in ipairs(card.skills) do
            if type(skill) == "table" then
                table.insert(State.units[uid].skills, { name = skill.name, level = skill.level or 1 })
            elseif type(skill) == "string" then
                table.insert(State.units[uid].skills, { name = skill, level = 1 })
            end
        end
    end

    -- Register skills
    EffectRegistry.register_unit_skills(uid)

    -- Bind the physical objects, BEFORE the event fires so listeners see a
    -- unit with a body and a card. Both calls are fire-and-forget by
    -- construction: this function returns `uid` synchronously and three call
    -- sites capture that return value, so neither may become a continuation.
    -- Their callbacks re-check State.units[uid] because either can be late.
    if opts.preferred_standee then
        -- S179 / S180: the model the seat dragged there (Spells.take_unit_handoff).
        Spells._claim_summoned_standee(uid, card_name, player_key, position or { 0, 1, 0 }, opts.preferred_standee)
    else
        Spells._claim_summoned_standee(uid, card_name, player_key, position or { 0, 1, 0 })
    end
    -- `opts.on_card_bound` (S51 / CA-45) is forwarded, never awaited: it fires
    -- whenever the card actually lands, which may be after this returns.
    Spells._bind_summoned_card(uid, player_key, card_name, opts.card_source, opts.on_card_bound)

    -- Transfer attachments from source unit if requested
    if opts.transfer_attachments and opts.source_unit_id and State.units[opts.source_unit_id] then
        EffectRegistry.transfer_attachments(opts.source_unit_id, uid, {
            exclude_relics = opts.exclude_relics,
            relics_only = opts.relics_only,
        })
    end

    -- Fire deployment event
    Events.fire("on_unit_deployed", {
        unit_id = uid,
        card_name = card_name,
        owner = player_key,
        position = position,
        source = "spell_deploy",
    })

    return uid
end

---Return a unit to its owner's hand, handling attachments and cleanup.
---@param unit_id string
---@param opts table|nil {return_non_relic_attachments=bool, remove_relics=bool}
function Spells._return_unit_to_hand(unit_id, opts)
    opts = opts or {}
    local unit = State.units[unit_id]
    if not unit then
        return
    end

    local owner = unit.owner
    local card_name = unit.card_name

    -- Handle attachments
    --
    -- S46 / R-S46-3: THE PHYSICAL HALF, which S28 B1 recorded here as "NOT
    -- FIXED". Both unequips below used to discard the attachment's GUID, so an
    -- item card stayed docked under a unit card that was about to fly to the
    -- hand zone, and a relic was unequipped and then went NOWHERE -- in no unit,
    -- no pile, not `State.relic_deck`. The printed text is "Return a non-Seeker
    -- unit and any of its equipped non-relic attachments to its owner's hand. It
    -- loses any equipped relic."
    --
    -- The bindings are SNAPSHOTTED FIRST (`Spells._snapshot_attachments`) so
    -- every name stays PAIRED with its own guid, even when two copies share a
    -- name. `unequip_attachment` does return the GUID it removed, but it removes
    -- by name (first match) and rebuilds both lists; walking the snapshot in list
    -- order keeps each entry's binding without re-deriving it.
    --  * a NON-RELIC takes Decree of Valcaris' refused-kit shape: logical insert
    --    first, then `Bridge.move_card_to_hand(owner, guid)`, one beacon when the
    --    Bridge refuses the move and one when there is no GUID to move.
    --  * a RELIC takes Decree's refused-RELIC destination:
    --    `Combat.lose_relic_on_defeat` with `penalty = false` (a return to hand
    --    is not a defeat; §11's -10 is defeat-scoped), the snapshot entry named
    --    explicitly (it has already been unequipped, so a scan would find
    --    nothing -- and cannot double-process it), and a husk position OFFSET
    --    beside the spot the unit is vacating -- the R-S46-3 ruling's words.
    --    `Endgame.free_husk_position_near` only ever returns a point on its 2" /
    --    3" rings, and hands the original point back only when every ring point
    --    is refused; it is passed `vacating_unit_id` so this unit is not counted
    --    as a blocker (which only matters for a base of radius >= ~1.4", the
    --    size that reaches its own 2" ring) and so its ring-full line talks about
    --    a vacated square, not a unit left standing on it. Called HERE, before
    --    `_release_unit_model` parks the standee below.
    --    AN UNREADABLE POSITION PASSES `nil`: `lose_relic_on_defeat` then reads
    --    the live standee (still on the table at this point) and beacons if that
    --    fails too. Handing it `{}` would skip both, because it only reads for
    --    itself when `death_pos` is not a table. The explicit `Movement.xyz`
    --    here is otherwise the fallback for when `free_husk_position_near` is
    --    absent -- the helper normalises its own input either way.
    -- S128: the unit is leaving the battlefield with its items, so the +HP it
    -- loses on the way is no defeat (EffectRegistry._settle_hp_loss).
    EffectRegistry._hp_silent = (EffectRegistry._hp_silent or 0) + 1
    if unit.attachments then
        local snapshot = Spells._snapshot_attachments(unit)
        -- S92 (RP-10, class a'): the dock anchor, read BEFORE
        -- `_release_unit_model` (below) flies the unit card, and the GUIDs the
        -- loop has already moved (a card mid smooth-move still reads here).
        local dock_anchor = _attachment_anchor_pos(unit)
        local dock_moved = {}
        for _, att in ipairs(snapshot) do
            local att_data = CARD_DB and CARD_DB[att.name]
            local is_relic = att_data and att_data.card_type == "relic"
            if is_relic and opts.remove_relics then
                -- Relics are lost (not returned)
                --
                -- S43 / CA-50: `destroy`, and the two arms of this `if` do NOT
                -- share a word. The printed text splits them -- "return a unit
                -- and any of its equipped non-relic attachments to its owner's
                -- hand; IT LOSES ANY EQUIPPED RELIC" -- so the relic half is the
                -- only destruction in this resolver and the non-relic half below
                -- is a plain return. (The S43 census gave both arms `returned`;
                -- S43 fix round 1 corrected this one to match the card and this
                -- line's own comment.)
                --
                -- INERT at runtime either way: `fire_item_destroyed` is
                -- relic-gated inside, so a relic fires no item event whatever
                -- word this arm names, and a Hammerhaft seat is paid nothing
                -- here. The label exists so Stage D's source-scan fence can
                -- assert the right vocabulary per site.
                EffectRegistry.unequip_attachment(unit_id, att.name, nil, { reason = "destroy" })
                if Combat and Combat.lose_relic_on_defeat then
                    -- S121: July 2026 rulebook p17: "When a unit equipped with a
                    -- relic is defeated (or removed from the battlefield for any
                    -- other reason), remove its model from the battlefield and
                    -- place a husk onto the battlefield, centered on the defeated
                    -- unit's previous position. Return that relic card to the
                    -- bottom of the relic deck, and the unit's owner loses 10
                    -- mastery." FAQ p19 DEMANIFEST: "... is its owner required to
                    -- place a husk in the unit's place and lose the 10 mastery
                    -- from that relic? A: Yes." So: CENTRED on the vacated square
                    -- (the R-S46-3 ring offset is gone -- the square is empty once
                    -- the model leaves) and WITH the -10 (`penalty = false` gone).
                    local hx, hy, hz = Movement.xyz(unit.position)
                    local husk_pos = nil
                    if type(hx) == "number" and type(hz) == "number" then
                        husk_pos = { hx, hy, hz }
                    end
                    Combat.lose_relic_on_defeat(unit_id, unit, husk_pos, {
                        relic = { name = att.name, guid = att.guid },
                        event_label = "return to hand",
                    })
                end
            elseif not is_relic and opts.return_non_relic_attachments then
                -- Non-relic attachments return to owner's hand -- S43 / CA-50:
                -- `returned`, not a destroy. Nothing reaches a discard.
                EffectRegistry.unequip_attachment(unit_id, att.name, nil, { reason = "returned" })
                table.insert(State.players[owner].hand, att.name)
                -- Two failure shapes, two lines -- the same split Decree's tail
                -- makes: a move ATTEMPTED and refused, and an item with no card
                -- to move (every Barter / Call to Arms equip is deck-sourced and
                -- unbound).
                --
                -- S92 (RP-10, class a'): `Bridge.move_attachment_card_to_hand`
                -- -- the GUID, then the name scan at the dock anchor read above,
                -- excluding the cards this loop already moved.
                local bound = type(att.guid) == "string" and att.guid ~= ""
                if Bridge and Bridge.move_attachment_card_to_hand then
                    local moved, moved_guid =
                        Bridge.move_attachment_card_to_hand(owner, att.name, dock_anchor, att.guid, dock_moved)
                    if moved and moved_guid then
                        dock_moved[moved_guid] = true
                    end
                    if not moved then
                        if printToAll then
                            if bound then
                                printToAll(
                                    "[Demanifest] "
                                        .. tostring(att.name)
                                        .. " was returned to "
                                        .. tostring(owner)
                                        .. "'s hand, but its card could not be moved -- it is still wherever it was. "
                                        .. "Move it by hand.",
                                    { r = 1, g = 0.7, b = 0.4 }
                                )
                            else
                                printToAll(
                                    "[Demanifest] "
                                        .. tostring(att.name)
                                        .. " was returned to "
                                        .. tostring(owner)
                                        .. "'s hand, but no card GUID names its copy and none was found at its dock "
                                        .. "-- it is still docked where the unit stood. Move it to the hand by hand.",
                                    { r = 1, g = 0.7, b = 0.4 }
                                )
                            end
                        end
                        if State.note_attention then
                            State.note_attention({
                                source = "Demanifest",
                                card = att.name,
                                seat = owner,
                                class = "desync",
                                believed = "in " .. tostring(owner) .. "'s hand",
                            })
                        end
                    end
                end
            end
        end
    end
    EffectRegistry._hp_silent = math.max(0, EffectRegistry._hp_silent - 1)

    -- Deregister all effects
    EffectRegistry.deregister_unit(unit_id)

    -- Add card to owner's hand
    table.insert(State.players[owner].hand, card_name)

    -- Release the TTS model back to its tray slot, NOT destroy it, and send
    -- the physical card into the hand zone behind it — the card is going to
    -- the owner's hand and will be redeployed from there. Without the second
    -- half the logical hand held N cards and the physical zone N-1.
    Spells._release_unit_model(unit, "hand")

    -- S29 review BLOCKER, and the site that named the class. Demanifest reached
    -- this the moment S29 gave it target_filter = "any_unit", which paints the
    -- caster's own active unit; before that the cast was an invisible no-op, so
    -- adding the filter turned a silent nothing into a soft-lock.
    --
    -- S44 fix round 3: the block that used to be written out here became a
    -- shared helper, used by Gift of Flesh and Deadly Bargain -- two sites that
    -- went on to ship the same freeze anyway. S45 promoted it to
    -- `State.end_activation_if_active` (state.lua) and fenced it; the full
    -- rationale lives there.
    State.end_activation_if_active(unit_id, unit)

    -- Remove from State.units
    State.units[unit_id] = nil

    -- Update engagement
    if Engagement and Engagement.update then
        Engagement.update()
    end

    Events.fire("on_unit_returned_to_hand", {
        unit_id = unit_id,
        card_name = card_name,
        owner = owner,
    })
end

-- =========================================================
-- Granted action queries
-- =========================================================

---S57 / CA-39: could `unit_id` perform the kind of 1-AP action
---`trigger_context` describes, as Arcane Mirroring's ally? The slot's
---candidate_filter (asked by the offer scan, the picker paint and the
---liveness probe -- so it must be PURE) and the resolver's own precondition,
---kept as ONE predicate so the slot never offers a unit the resolver then
---refuses. Fails closed on anything it cannot read.
---  * attack -> the ally has at least one legal target of the SAME attack
---    type (any enemy -- the caster picks; R-S57-1 §2).
---  * move   -> the ally can move at all (a null-speed unit cannot perform a
---    move at any length -- Movement.validate_move's sentinel).
---  * skill  -> the skill can be LENT (APSkills.grant_refusal says nothing
---    against it inside a 1-AP grant) and, when it needs a target, the ally
---    has one. The ally's own skills are not consulted (R-S57-1 §3).
---@param unit_id string The candidate ally
---@param ctx table|nil The action_resolved trigger context
---@return boolean
function Spells.mirror_candidate_ok(unit_id, ctx)
    if type(ctx) ~= "table" then
        return false
    end
    local unit = State.units[unit_id]
    if not unit then
        return false
    end
    if ctx.action_type == "attack" then
        local validate
        if ctx.attack_type == "melee" then
            validate = Combat and Combat.validate_melee_attack
        elseif ctx.attack_type == "ranged" then
            validate = Combat and Combat.validate_ranged_attack
        end
        if not validate then
            return false
        end
        for tid, target in pairs(State.units) do
            if target.owner ~= unit.owner then
                local v = validate(unit_id, tid)
                if v and v.valid then
                    return true
                end
            end
        end
        return false
    elseif ctx.action_type == "move" then
        local base_spd = unit.stats and unit.stats.spd
        if base_spd == nil or base_spd == "-" then
            return false
        end
        local spd = Combat and Combat.effective_stat and Combat.effective_stat(unit_id, "spd") or base_spd
        return type(spd) == "number" and spd > 0
    elseif ctx.action_type == "skill" then
        if not (APSkills and APSkills.DEFINITIONS and APSkills.grant_refusal) then
            return false
        end
        local def = APSkills.DEFINITIONS[ctx.skill_name]
        if not def or APSkills.grant_refusal(def, 1) ~= nil then
            return false
        end
        -- S222 fix round (R3): a lobotomized ally would lose the lent skill (an ability gained during the loss).
        if EffectRegistry and EffectRegistry.abilities_lost and EffectRegistry.abilities_lost(unit_id) then
            return false
        end
        if not (Phases and Phases._skill_needs_target and Phases._get_valid_skill_targets) then
            return false
        end
        if not Phases._skill_needs_target(def) then
            return true
        end
        local ok, valid = pcall(Phases._get_valid_skill_targets, unit_id, ctx.skill_name, def)
        if not ok or type(valid) ~= "table" then
            return false
        end
        local mt = def.multi_target
        local need = (mt and mt.distinct and mt.min) or 1
        return #valid >= need
    end
    return false
end

---Check if a unit has a granted action of the given type. Scans the
---activation's own grants first, then State.end_of_activation_grants (S35
---Stage A Item 1 — Disembody's grant lives outside the activation and is
---queried at drain time, when current_activation is already nil). Both scans
---skip TERMINAL entries — consumed OR skipped, matching the drain predicates
---in phases.lua: a declined entry is dead, and with two same-unit grants a
---first-match scan that ignored `skipped` would consume the DECLINED entry
---and leave the accepted one live for the drain to re-prompt (S35 fix round,
---ASYNC-1). Mid-activation code DOES reach these queries for non-active
---units — the granted-actions drain consumes for granted ALLIES — so the
---reason the second list leaks no mid-activation affordance is ownership
---disjointness, not caller discipline: every mid-activation grantee is the
---ACTIVE player's ally, while Disembody's grantee belongs to the defender,
---so the two lists can never name the same unit while an activation is live
---(XD-7).
---
---S57 / CA-39 narrowed that sentence: Arcane Mirroring's grant (an
---`arcane_mirroring`-tagged entry for the OPPONENT's ally, pushed and driven
---to completion by its own resolver inside one reaction) is a mid-activation
---entry whose grantee is NOT the active player's ally, so the two lists CAN
---name the same unit while an activation is live: a Disembody defender D is
---the caster's unit, and a later move mirrored with D puts `{D, move}` on
---both lists. What keeps that correct is ORDER, not disjointness -- these
---scans read the activation list first, and the mirror's entry is consumed,
---skipped or closed before its resolver completes, so Disembody's entry is
---never consumed by a mirror.
---@param unit_id string
---@param action_type string "attack"|"move"
---@return table|nil The granted action entry, or nil
function Spells.has_granted_action(unit_id, action_type)
    if State.current_activation and State.current_activation.granted_actions then
        for _, ga in ipairs(State.current_activation.granted_actions) do
            if ga.unit_id == unit_id and ga.action == action_type and not ga.consumed and not ga.skipped then
                return ga
            end
        end
    end
    if State.end_of_activation_grants then
        for _, ga in ipairs(State.end_of_activation_grants) do
            if ga.unit_id == unit_id and ga.action == action_type and not ga.consumed and not ga.skipped then
                return ga
            end
        end
    end
    return nil
end

---Consume a granted action for a unit. Same two-list scan as
---has_granted_action (identical predicate — not consumed AND not skipped —
---activation list first).
---@param unit_id string
---@param action_type string "attack"|"move"
---@return table|nil The consumed entry, or nil if none found
function Spells.consume_granted_action(unit_id, action_type)
    if State.current_activation and State.current_activation.granted_actions then
        for _, ga in ipairs(State.current_activation.granted_actions) do
            if ga.unit_id == unit_id and ga.action == action_type and not ga.consumed and not ga.skipped then
                ga.consumed = true
                return ga
            end
        end
    end
    if State.end_of_activation_grants then
        for _, ga in ipairs(State.end_of_activation_grants) do
            if ga.unit_id == unit_id and ga.action == action_type and not ga.consumed and not ga.skipped then
                ga.consumed = true
                return ga
            end
        end
    end
    return nil
end

-- =========================================================
-- The per-cast record (S72, RP-11 / D-9)
-- =========================================================

---The PRINTED echo cost of a spell: its definition's `echo_cost`, else the
---card's. Owner ruling E1: Essence Burst deals "that spell's cost" -- the
---printed number, whatever was actually charged (a Spell Focus / Arcane
---discount, a free Liastrum / Runefold / Echo of Sarstan cast, a Spell Recall).
---@param card_name string
---@return number
function Spells.printed_cost(card_name)
    local def = Spells.DEFINITIONS and Spells.DEFINITIONS[card_name]
    if def and type(def.echo_cost) == "number" then
        return def.echo_cost
    end
    -- S78 F2 (LD-d): the shared reading ("X" / missing -> 0).
    return Config.printed_echo_cost(card_name)
end

---The context every cast's ResolutionStack frame carries (S72 S1): who cast it,
---the cost CHARGED, the PRINTED cost, and `healed` -- the allies that recovered
---health from it, appended by Combat.recover_health while this frame is on top.
---S73 (the replay seam, Mystic Reverberation): `affected = { [uid] = { damage,
---healed, requested_damage, requested_heal } }` -- every unit a SPELL-sourced heal
---or damage was aimed at while this frame was on top. `damage` / `healed` are
---what LANDED (the health write inside Combat.apply_damage; Combat.recover_health
---after its cap); `requested_damage` / `requested_heal` (S73 fix round) are what
---the resolver ASKED for, recorded at ENTRY -- apply_damage's top, before the
---pre-damage window; recover_health before the `on_heal_amount` pipeline
---(Empower Healing) and the cap. Mystic Reverberation reads only the requested
---pair (the printed amount); nothing in lua/ reads the landed pair today.
---A `spell_replay` frame (Spells.replay_effect) carries the
---same record, so a replay collects its own and never writes into the cast that
---triggered it.
---The four casting sites (the channel door below, the reactive and proactive
---swift paths in effects/spells_swift.lua, Spell Recall in effects/skills.lua)
---all build their frame through this, so the record has one shape.
---@param player_key string
---@param card_name string
---@param charged number|nil
---@param extra table|nil extra context keys (the reactive swift's `trigger`)
---@return table
function Spells.cast_frame_context(player_key, card_name, charged, extra)
    local ctx = {
        player_key = player_key,
        cost = charged or 0,
        printed_cost = Spells.printed_cost(card_name),
        healed = {},
        affected = {},
    }
    if type(extra) == "table" then
        for k, v in pairs(extra) do
            ctx[k] = v
        end
    end
    return ctx
end

---A COPY of a frame's healed ids, for the `on_spell_resolved` payload (S72 S3) --
---a copy, so a listener that edits its list cannot reach the frame's.
---@param frame table|nil
---@return string[]
function Spells.healed_ids_of(frame)
    local out = {}
    local healed = type(frame) == "table" and type(frame.context) == "table" and frame.context.healed or nil
    if type(healed) == "table" then
        for _, uid in ipairs(healed) do
            table.insert(out, uid)
        end
    end
    return out
end

---A COPY of a frame's `affected` record (S73), for the `on_spell_resolved`
---payload and the replay's `done` result -- entry tables copied too, so a
---listener that edits its copy cannot reach the frame's.
---@param frame table|nil
---@return table<string, {damage: number, healed: number, requested_damage: number, requested_heal: number}>
function Spells.affected_of(frame)
    local out = {}
    local affected = type(frame) == "table" and type(frame.context) == "table" and frame.context.affected or nil
    if type(affected) == "table" then
        for uid, rec in pairs(affected) do
            if type(rec) == "table" then
                out[uid] = {
                    damage = rec.damage or 0,
                    healed = rec.healed or 0,
                    -- S73 fix round: the amounts the spell ASKED for (Combat,
                    -- at entry), before mitigation / the cap.
                    requested_damage = rec.requested_damage or 0,
                    requested_heal = rec.requested_heal or 0,
                }
            end
        end
    end
    return out
end

---A shallow copy of a positional targets array (S73: the payload's
---`dispatched_targets`). `#` is not used: a skipped optional slot can leave a
---hole, and every index the resolver could read must ride along.
---@param t table|nil
---@return table
local function _copy_targets(t)
    local out = {}
    if type(t) == "table" then
        for k, v in pairs(t) do
            out[k] = v
        end
    end
    return out
end
Spells._copy_targets = _copy_targets

-- =========================================================
-- The open cast tails (S73 fix round: the reload hole)
-- =========================================================

---Every cast's DISCARD lives in its `on_spell_resolved` drain's terminal
---(`post_resolved`; Spell Recall's `banish_tail`), a closure. A prompt raised
---from that drain -- Mystic Reverberation, Essence Burst, Dreadful Command,
---Warding Insight -- holds the terminal open, and a save taken there reloads
---into a fresh VM where the closure is gone: the echo spent, the effect
---landed, and the card still in the HAND (a free re-cast) -- or, for a
---recall, in no pile at all. Measured at all four prompts (S73 F1 E1-E4c).
---
---So each emitter OPENS a plain-data record of its tail and CLOSES it first
---thing in the terminal. S73 F3 (owner ruling): every door opens it as soon as
---the cast is PAID and its resolution begins (after on_spell_played and the
---frame push) -- not at on_spell_resolved -- because the counter window, Spell
---Immunity, Persist / Protection mid-damage and die prompts sit between the two
---and a reload at any of them left the paid card in the hand (a recall's in no
---pile). A cast refused before payment opens none. Flow records
---the open ones (`rec.module.open_spell_tails`) and settles them on load
---(`Spells.settle_cast_tails`, from Flow's `_settle_record`, BEFORE its class
---branch -- whatever the pending prompt's class) by running the
---State half of the lost terminal -- the hand -> discard move (or the recall's
----> banish) and the event that moves the physical card. A terminal that ran
---normally closed its record, so nothing is discarded twice. Module state: a
---fresh VM starts with none (design section 4's "record" policy).
---@type table[]
Spells._open_tails = {}

---Open a cast's tail record. `entry` is plain data:
---`{ player_key, card_name, from_hand = bool, pile = "discard"|"banish",
---pile_owner, source = <the on_card_discarded source>|nil }`.
---@param entry table
---@return table entry
function Spells.open_cast_tail(entry)
    table.insert(Spells._open_tails, entry)
    return entry
end

---S138 (owner ruling 2026-11-16, round 7 E3 / U-13): "a spell that is being
---resolved cannot be discarded" -- it is not in its caster's hand while it
---resolves. A from-hand cast door calls this as its tail record opens (the
---cast is paid, the resolution has begun): ONE copy of the card leaves the
---LOGICAL hand and the record is marked `held`, so every hand read inside the
---resolution -- each discard / pick-from-hand prompt, its fallback, a hand
---count, the bot -- cannot see it. The tail's terminal
---(Spells.take_cast_card) then puts it on its pile instead of taking it out of
---the hand. The PHYSICAL card is not moved: it still leaves the hand zone when
---the terminal fires on_card_discarded, exactly as before.
---@param entry table|nil the record Spells.open_cast_tail returned
---@return table|nil entry
function Spells.hold_cast_card(entry)
    if type(entry) ~= "table" or entry.from_hand ~= true or entry.held then
        return entry
    end
    local pdata = State.players and State.players[entry.player_key]
    local hand = pdata and pdata.hand
    if type(hand) ~= "table" then
        return entry
    end
    for i, c in ipairs(hand) do
        if c == entry.card_name then
            table.remove(hand, i)
            entry.held = true
            break
        end
    end
    return entry
end

---S138: a cast terminal's hand half. A held card (Spells.hold_cast_card) is
---already out of the hand, so nothing is taken; otherwise one copy of
---`card_name` leaves `player_key`'s hand (the pre-S138 move, for a cast whose
---card was not in the hand when its tail opened). The caller then puts the
---card on its pile.
---@param entry table|nil the cast's tail record
---@param player_key string
---@param card_name string
function Spells.take_cast_card(entry, player_key, card_name)
    if type(entry) == "table" and entry.held then
        entry.held = nil
        return
    end
    local hand = State.players[player_key].hand
    for i, c in ipairs(hand) do
        if c == card_name then
            table.remove(hand, i)
            break
        end
    end
end

---S138: the copies of `card_name` held out of `pk`'s hand by casts still
---resolving (Spells.hold_cast_card).
---@param pk string
---@param card_name string
---@return integer
function Spells.held_copies(pk, card_name)
    local n = 0
    for _, e in ipairs(Spells._open_tails) do
        if type(e) == "table" and e.held and e.player_key == pk and e.card_name == card_name then
            n = n + 1
        end
    end
    return n
end

-- The activation flags a nested free cast scopes (and its door restores).
local NESTED_FLAG_KEYS = { "_free_next_spell", "channel_played", "channels_played_from_hand" }

---The flag half of a NESTED record (Spells.open_nested_cast): the values its
---door saved, back on the activation it scoped -- only when that activation is
---still the current one, and only the keys a door may scope.
---@param e table
local function _restore_nested_flags(e)
    local act = State.current_activation
    if type(act) == "table" and e.unit_id ~= nil and act.unit_id == e.unit_id then
        local saved = type(e.saved) == "table" and e.saved or {}
        for _, key in ipairs(type(e.keys) == "table" and e.keys or {}) do
            -- Only the three flags a door scopes, whatever the record says --
            -- plus S125's one-cast extra-channel grant (Chaotic Impulse's door
            -- restores it, so a reload mid-cast cannot leave it standing).
            -- S215 fix round: and Reclaim Spell's `spell_played` (Spells.cast_from_discard with `extra_channel`).
            if key == "_extra_channel_for" or key == "spell_played" then
                act[key] = saved[key]
            end
            for _, allowed in ipairs(NESTED_FLAG_KEYS) do
                if key == allowed then
                    act[key] = saved[key]
                end
            end
        end
    end
end

---S138 fix round: un-hold one card record -- its card back into its caster's
---hand, where the pre-S138 stranded cast left it.
---@param e table
local function _return_held_card(e)
    e.held = nil
    local pdata = State.players and State.players[e.player_key]
    if pdata and type(pdata.hand) == "table" then
        table.insert(pdata.hand, e.card_name)
    end
end

---Close every tail opened after the first `n` (a caller that caught a throw
---out of a cast it started: the stranded casts' terminals will never run).
---S138: a held card goes back into its caster's hand, where the pre-S138
---stranded cast left it (Runefold's `_restore` then reads it there). S138 fix
---round: a dropped NESTED record puts its door's flags back (innermost first,
---as the doors' terminals would have) -- its door's terminal will not run
---either, so a free grant it scoped would otherwise stay up for the rest of
---the activation. A terminal that DOES run later is still safe: it finds its
---card un-held (Spells.take_cast_card takes the hand copy) and re-writes the
---same saved flags.
---@param n number the count `#Spells._open_tails` read before the cast
function Spells.drop_cast_tails_after(n)
    while #Spells._open_tails > (n or 0) do
        local e = table.remove(Spells._open_tails)
        if type(e) == "table" and e.kind == "nested" then
            _restore_nested_flags(e)
        elseif type(e) == "table" and e.held then
            _return_held_card(e)
        end
    end
end

---S138 fix round: the boundary sweep for a held card no caller's catch
---returned -- a top-level cast whose throw State.resolve_decision's pcall
---swallowed. Run at the activation boundary (Spells._register_cleanup), where
---a cast still open is stranded by definition (ResolutionStack.clear_stranded
---clears its frame there too): each HELD card record is closed and its card
---goes back into the hand, so it neither vanishes nor keeps counting in
---SpellsSwift.free_copies. Loud, like clear_stranded; silent (0) on the normal
---path.
---@param reason string|nil
---@return integer returned
function Spells.release_held_cast_cards(reason)
    local n = 0
    for i = #Spells._open_tails, 1, -1 do
        local e = Spells._open_tails[i]
        if type(e) == "table" and e.kind ~= "nested" and e.held then
            table.remove(Spells._open_tails, i)
            _return_held_card(e)
            n = n + 1
            if printToAll then
                printToAll(
                    "[Engine] "
                        .. tostring(e.card_name)
                        .. " was stranded mid-resolution -- returned to "
                        .. tostring(e.player_key)
                        .. "'s hand at "
                        .. tostring(reason or "boundary")
                        .. ".",
                    "Orange"
                )
            end
        end
    end
    return n
end

---Close a tail record (by identity). Nil-safe; a second close is a no-op.
---@param entry table|nil
function Spells.close_cast_tail(entry)
    if entry == nil then
        return
    end
    for i, e in ipairs(Spells._open_tails) do
        if e == entry then
            table.remove(Spells._open_tails, i)
            return
        end
    end
end

---Open a NESTED-cast record (S73 F2, revB-rules MAJOR-2): the plain-data half
---of a nested cast door's terminal (`finish_plunder` / `finish_ripple`), open
---for as long as its nested cast runs. A reload inside the nested cast -- its
---picker, its counter window, its own on_spell_resolved drain -- used to keep
---the scoped free grant (`_free_next_spell`, serialized with the activation:
---every later spell that activation free), the cleared `channel_played` and the
---zeroed `channels_played_from_hand`, and (Spell Plunder) the opponent's card in
---a CASTER pile. The settle puts back exactly what the terminal would have.
---`saved` = the values the door saved on entry (nil allowed); `card` =
---`{ card_name, opponent }` for Spell Plunder (the stolen card to its owner's
---banish), `{ card_name, banish = true }` for Runefold (banished after
---resolving, into the caster's own banish), else nil; `keys` = the flags
---this door restores (default all three; Echo of Sarstan's door restores only
---`_free_next_spell` -- a nested channel's own `channel_played` stands). Close
---it FIRST in the door's terminal (Spells.close_cast_tail).
---@param activation table the activation the door scoped
---@param player_key string the caster
---@param saved table<string, any>
---@param card table|nil
---@param keys string[]|nil
---@return table entry
function Spells.open_nested_cast(activation, player_key, saved, card, keys)
    local restore = {}
    local values = {}
    for _, key in ipairs(type(keys) == "table" and keys or NESTED_FLAG_KEYS) do
        table.insert(restore, key)
        values[key] = type(saved) == "table" and saved[key] or nil
    end
    return Spells.open_cast_tail({
        kind = "nested",
        player_key = player_key,
        unit_id = type(activation) == "table" and activation.unit_id or nil,
        keys = restore,
        saved = values,
        plunder_opponent = type(card) == "table" and card.opponent or nil,
        plunder_card = type(card) == "table" and card.card_name or nil,
        banish_own = type(card) == "table" and card.banish == true or nil, -- banish-census: not a pile
        -- S215 (Spells.cast_from_discard): a card still in the caster's hand goes back to its owner's DISCARD
        uncast_home = type(card) == "table" and card.uncast_home == true or nil,
        -- S223 (Expropriate's replay, `banish_after = false`): the card goes back to its owner's discard however the
        -- cast ends, a reload included -- never banished.
        discard_home = type(card) == "table" and card.discard_home == true or nil,
    })
end

---The seat that OWNS the card `player_key` is casting as `card_name` right now: the other seat when the cast is the
---nested cast of a door that plays another seat's card (Spell Plunder; Reclaim Spell through
---Spells.cast_from_discard -- the open nested record names the card and its owner), else the caster.
---Reversion's "return it to its OWNER's hand" reads it (spells_swift.lua, the spell_play window's targets).
---@param player_key string|nil the caster
---@param card_name string|nil
---@return string|nil owner
function Spells.cast_card_owner(player_key, card_name)
    for i = #Spells._open_tails, 1, -1 do
        local e = Spells._open_tails[i]
        if
            type(e) == "table"
            and e.kind == "nested"
            and e.player_key == player_key
            and e.plunder_card == card_name
            and type(e.plunder_opponent) == "string"
        then
            return e.plunder_opponent
        end
    end
    return player_key
end

-- =========================================================
-- S223 (Mad Jonru stage 11): the after-cancel step
-- =========================================================
--
-- Expropriate: "... cancel that spell, then you may play that spell without spending echo." The replay needs the
-- cancelled card where its cast left it -- in a pile -- so the reaction cannot play it from inside the counter window.
-- The reaction's resolver queues an entry (Spells.queue_after_cancel); each cast door, once the cancelled card has
-- reached its pile and before the door hands its result on, runs the step (Spells.run_after_cancel): the channel door
-- and the proactive swift door when the caster owns the card (Spells.after_cancel_here), else the nested door that
-- played another seat's card (Spells.cast_from_discard, Spell Plunder) after sending the card home. The queue is
-- transient (a reload between the cancel and the step loses the step: the card stays in its pile), but it rides the
-- save as plain data (Flow's record, module.after_cancel) so the reload can say so (S224 fix round, F4).

Spells._after_cancel = Spells._after_cancel or {}

---Handlers by entry kind: fun(entry, cont). `entry` = { kind, caster, card, by, ... } plus `owner` (the pile the card
---is in, filled by run_after_cancel). Each must call `cont` exactly once.
Spells.AFTER_CANCEL = Spells.AFTER_CANCEL or {}

---Queue an after-cancel step for `entry.caster`'s cast of `entry.card`.
---@param entry table
function Spells.queue_after_cancel(entry)
    if type(entry) == "table" and type(entry.card) == "string" and type(entry.caster) == "string" then
        table.insert(Spells._after_cancel, entry)
    end
end

---Does the door casting `card_name` for `caster` run the step itself? Not when the cast is the nested cast of a door
---that plays another seat's card (Spells.cast_card_owner names that seat): that door runs it once the card is home.
---@param caster string
---@param card_name string
---@return boolean
function Spells.after_cancel_here(caster, card_name)
    return Spells.cast_card_owner(caster, card_name) == caster
end

---Run the queued step for `caster`'s cancelled `card_name` (now in `owner`'s discard pile), then `cont` -- once. With
---no step queued (every cancel but Expropriate's), `cont` at once.
---@param caster string
---@param card_name string
---@param owner string
---@param cont function
function Spells.run_after_cancel(caster, card_name, owner, cont)
    local done = false
    local function go()
        if done then
            return
        end
        done = true
        if cont then
            cont()
        end
    end
    local list = Spells._after_cancel or {}
    for i, e in ipairs(list) do
        if e.caster == caster and e.card == card_name then
            table.remove(list, i)
            e.owner = owner
            local h = Spells.AFTER_CANCEL[e.kind]
            if type(h) ~= "function" then
                break
            end
            local ok, err = pcall(h, e, go)
            if not ok then
                if printToAll then
                    printToAll("[Engine] the step after " .. tostring(card_name) .. " failed: " .. tostring(err), {
                        r = 1,
                        g = 0.4,
                        b = 0.4,
                    })
                end
                go()
            end
            return
        end
    end
    go()
end

---S224 fix round (F4): plain copies of the queued after-cancel steps, for Flow's record (the reload says each is
---lost); nil when none is queued.
---@return table[]|nil
function Spells.after_cancel_record()
    local list = Spells._after_cancel or {}
    if #list == 0 then
        return nil
    end
    local out = {}
    for _, e in ipairs(list) do
        out[#out + 1] = { kind = tostring(e.kind), caster = tostring(e.caster), card = tostring(e.card), by = e.by }
    end
    return out
end

---Plain copies of the open tails, for Flow's record; nil when none is open.
---@return table[]|nil
function Spells.open_cast_tails_record()
    if #Spells._open_tails == 0 then
        return nil
    end
    local out = {}
    for _, e in ipairs(Spells._open_tails) do
        if e.kind == "nested" then
            local keys = {}
            local saved = {}
            for _, key in ipairs(type(e.keys) == "table" and e.keys or {}) do
                table.insert(keys, key)
                saved[key] = type(e.saved) == "table" and e.saved[key] or nil
            end
            table.insert(out, {
                kind = "nested",
                player_key = e.player_key,
                unit_id = e.unit_id,
                keys = keys,
                saved = saved,
                plunder_opponent = e.plunder_opponent,
                plunder_card = e.plunder_card,
                banish_own = e.banish_own == true or nil,
                uncast_home = e.uncast_home == true or nil,
                discard_home = e.discard_home == true or nil,
            })
        else
            table.insert(out, {
                player_key = e.player_key,
                card_name = e.card_name,
                from_hand = e.from_hand == true,
                -- S138: the card is out of the hand (Spells.hold_cast_card).
                held = e.held == true or nil,
                pile = e.pile,
                pile_owner = e.pile_owner,
                source = e.source,
                -- S261 review: an open Call to Arms question (Spells.call_to_arms_mark_tail)
                call_to_arms = type(e.call_to_arms) == "table" and {
                    revealed = e.call_to_arms.revealed,
                    item = e.call_to_arms.item,
                } or nil,
            })
        end
    end
    return out
end

---Settle one NESTED record (see Spells.open_nested_cast): the flags back on
---the activation it scoped (when that activation survived the reload), then
---the stolen card home. `resting` is where the card is: "discard" when the
---nested cast's own card tail was settled just before (that settle puts the
---card on the discard: a HELD card straight from the record, S138, any other
---card out of the hand), else "hand" (a reload at the nested picker,
---before the nested cast was paid and its card held: the live cancel's
---reading -- banished unplayed).
---@param e table
---@param resting string
local function _settle_nested(e, resting)
    _restore_nested_flags(e)
    local pk, opp, name = e.player_key, e.plunder_opponent, e.plunder_card
    local pdata = pk and State.players and State.players[pk]
    if type(name) ~= "string" or not pdata then
        return
    end
    if opp and State.players[opp] and e.discard_home then
        -- S223 (Expropriate's replay): back to its owner's discard pile, paid or not -- the replay never banishes.
        _take_plundered_back(pk, name, resting, State.players[opp].discard)
    elseif opp and State.players[opp] and e.uncast_home and resting ~= "discard" then
        -- S215 (Spells.cast_from_discard): a reload before the cast was paid -- the live cancel's reading, the card
        -- back in its owner's discard pile (it never physically left it).
        _take_plundered_back(pk, name, resting, State.players[opp].discard)
    elseif opp and State.players[opp] then
        if _take_plundered_out(pk, name, resting) then
            -- S213: the live terminal's banish, reported (flagged as a settle).
            State.banish_cards(pk, opp, name, {
                from = "discard",
                source = e.uncast_home and "Reclaim Spell" or "Spell Plunder",
                settle = true,
            })
            if e.uncast_home and Bridge and Bridge.move_card_from_discard_to_banish then
                pcall(Bridge.move_card_from_discard_to_banish, opp, name)
            end
        end
    elseif e.banish_own and resting == "discard" then
        -- Runefold's `_banish`: only a card the nested cast's own tail put in
        -- the discard (its live terminal runs after that one). That tail is
        -- open from the nested cast's PAYMENT (S73 F3), so a reload at its
        -- counter window / immunity / mid-resolver prompt banishes it too; only
        -- a reload before it was paid leaves the card where it was.
        for i = #pdata.discard, 1, -1 do
            if pdata.discard[i] == name then
                table.remove(pdata.discard, i)
                State.banish_cards(pk, pk, name, {
                    from = "discard",
                    source = "Runefold Acquisition",
                    settle = true,
                })
                if Bridge and Bridge.move_card_from_discard_to_banish then
                    pcall(Bridge.move_card_from_discard_to_banish, pk, name)
                end
                break
            end
        end
    end
end

---Settle the tails a save caught open (Flow, on load): exactly the State half
---of each lost terminal, INNERMOST FIRST (the reverse of the order they were
---opened -- the order the terminals would have run live: a nested cast's tail
---before its door's, the door's before its wrapper's). A card tail: one copy of
---the card out of the caster's hand (when it was cast from there), into its
---pile, then the event the terminal fires (`on_card_discarded`: Cursed Resolve,
---Bridge's reactive-swift physical move) or the recall's physical discard ->
---banish. A nested record (S73 F2): Spells.open_nested_cast.
---What the terminal did AFTER that (the caller's callback, Runefold's
---banish-after-resolving, Molech's Augury) was a closure and is lost.
---@param list table[]|nil
function Spells.settle_cast_tails(list)
    if type(list) ~= "table" then
        return
    end
    -- Cards a settled tail moved hand -> discard, per caster: where a nested
    -- Spell Plunder's stolen card now rests.
    local discarded = {}
    for i = #list, 1, -1 do
        local e = list[i]
        if type(e) == "table" and e.kind == "nested" then
            local key = tostring(e.player_key) .. "|" .. tostring(e.plunder_card)
            _settle_nested(e, discarded[key] and "discard" or "hand")
        else
            Spells._settle_card_tail(e, discarded)
            -- S261 review: a Call to Arms question the reload lost takes the hand branch (after the card's own
            -- settle, as the live answer ran before the cast's terminal discarded it -- the order does not matter).
            if type(e) == "table" and type(e.call_to_arms) == "table" then
                Spells.call_to_arms_settle_abandoned(e.player_key, e.call_to_arms)
            end
        end
    end
end

---One card tail (see Spells.settle_cast_tails): the hand -> pile move and
---its event. `discarded` (optional) collects "<pk>|<card>" for each card moved
---hand -> discard, for a nested Spell Plunder record settled after it.
---@param e table
---@param discarded table<string, boolean>|nil
function Spells._settle_card_tail(e, discarded)
    local pk = type(e) == "table" and e.player_key or nil
    local name = type(e) == "table" and e.card_name or nil
    local pdata = pk and State.players and State.players[pk]
    local owner = (type(e) == "table" and e.pile_owner) or pk
    local odata = owner and State.players and State.players[owner]
    if not (pdata and type(name) == "string" and odata and (e.pile == "discard" or e.pile == "banish")) then
        return
    end
    if e.from_hand and not e.held then
        -- S138: a HELD card (Spells.hold_cast_card) is already out of the
        -- hand -- it goes straight to its pile, and no hand copy is taken.
        -- S73 F3: the card must actually be in the hand. A tail now stays open
        -- from payment through the whole resolution, so a cast stranded by a
        -- throw could leave a stale record behind; settling it must never
        -- MANUFACTURE a card (the old unconditional insert did).
        local removed = false
        for i, c in ipairs(pdata.hand or {}) do
            if c == name then
                table.remove(pdata.hand, i)
                removed = true
                break
            end
        end
        if not removed then
            return
        end
    end
    if e.pile == "discard" then
        table.insert(odata.discard, name)
        if e.from_hand and type(discarded) == "table" then
            discarded[pk .. "|" .. name] = true
        end
        Events.fire("on_card_discarded", { player_key = pk, card_name = name, source = e.source })
    else
        -- S213: a recall's banish, through the one banish writer (reported, flagged as a settle).
        State.banish_cards(pk, owner, name, { from = "discard", source = e.source or "Spell Recall", settle = true })
        if Bridge and Bridge.move_card_from_discard_to_banish then
            pcall(Bridge.move_card_from_discard_to_banish, owner, name)
        end
    end
end

-- =========================================================
-- The cast-cost seam: Soul Sacrifice (S72, RP-11)
-- =========================================================

---The unit whose Soul Sacrifice can pay `cost` for `player_key`'s cast right
---now, or nil. Griza, Lingering Wound: "During this unit's activation, whenever
---you play a spell, you may deal damage to this unit equal to the spell's cost
---instead of spending echo." So: the cost is positive; the bearer is the ACTIVE
---unit (a Last Wail sub-activation names another unit and so excludes her);
---the caster owns her; she is not mid-defeat; and she SURVIVES it (owner
---ruling E2: `health > cost` -- a lethal sacrifice is never offered).
---Read by the affordability gates too (E4: a cast echo cannot cover is legal
---while she could pay -- `Spells.can_play_spell` and the reactive offer scan).
---@param player_key string
---@param cost number
---@return string|nil unit_id
function Spells.soul_sacrifice_unit(player_key, cost)
    if type(cost) ~= "number" or cost <= 0 then
        return nil
    end
    local act = State.current_activation
    if not act or not act.unit_id then
        return nil
    end
    local uid = act.unit_id
    local u = State.units[uid]
    if not u or u.owner ~= player_key or u._defeating then
        return nil
    end
    if not (EffectRegistry and EffectRegistry.has_skill and EffectRegistry.has_skill(uid, "Soul Sacrifice")) then
        return nil
    end
    if type(u.health) ~= "number" or u.health <= cost then
        return nil
    end
    return uid
end

---Stage 2 of the cast-cost seam (S77: the S72 body of Spells.pay_cast_cost,
---which now runs the Catalyst offer first and calls this at the reduced cost).
---Pay a cast's charged cost -- the seam the three deduction sites call (the
---channel door below, the reactive and the proactive swift in
---effects/spells_swift.lua). Liastrum / Runefold / the free casts pay outside
---it and reach it at cost 0 (E5), so they are never offered the sacrifice.
---
---`on_paid(ok, reason)` runs EXACTLY ONCE (one-shot latch), synchronously
---whenever no prompt is raised:
---  * cost <= 0 -> paid, nothing moves (the old `if cost > 0` guard);
---  * echo < `reserve` -> refused up front, nothing spent (S74 revS MINOR-1):
---    no payment of the cost can leave the echo the resolution spends, so no
---    Sacrifice is offered and a bot never sacrifices for nothing;
---  * no Soul Sacrifice bearer can pay (`Spells.soul_sacrifice_unit`) -> echo;
---  * a BOT seat that cannot be asked (no continuation, or the slot holds a
---    decision): echo when echo - cost still covers `reserve`, else the
---    sacrifice (echo >= reserve here, by the line above). S92 (M5-ctl-3): a
---    bot seat that CAN be asked gets the prompt like any seat;
---  * a caller that cannot wait (`async_ok` false: no continuation) or a slot
---    already holding a decision -> echo, exactly as before this seam;
---  * otherwise `soul_sacrifice` at the caster's seat. Yes (`choice.sacrifice
---    == true`, re-checked against a FRESH eligibility read -- G12) is a DIRECT
---    health write plus the HUD mirror (owner ruling E3, the Somber Surrender
---    "cost, not dealt damage" ruling: no prevention, no wards, no damage
---    windows); anything else -- No, a junk answer, an unrenderable or
---    displaced prompt (on_refused) -- pays echo, UNLESS `reserve` says the
---    echo left after paying the spell could not cover what the cast's own
---    resolution then spends (S74 owner ruling: the unit of Dimension Breach
---    and Answer the Call). Then the decline is "Cancel cast": the cast is
---    refused with reason "cancelled" (the seat's choice, not a shortfall --
---    S74 revS MINOR-2), nothing spent. `context.echo` carries the echo SPENDABLE
---    on the cost (echo - reserve), so the HUD's existing label rule
---    (echo < cost -> "Cancel cast") reads true; `context.echo_reserved` names
---    the reserve.
---An echo shortfall reports `on_paid(false, "insufficient echo")`, so every
---caller's EXISTING refusal path releases the card (the door's on_spell_done
---returns a dragged card to the hand; nothing was spent, nothing moved).
---@param player_key string
---@param card_name string
---@param cost number the CHARGED cost (get_echo_cost)
---@param async_ok boolean whether the caller can take its result later
---@param on_paid fun(ok: boolean, reason: string|nil)
---@param reserve? number echo the cast's resolution itself spends after payment (default 0)
---@param bot_ask? boolean S92: may a BOT seat be prompted for this cast (Spells.bot_may_ask)
local function _pay_cast_cost_core(player_key, card_name, cost, async_ok, on_paid, reserve, bot_ask)
    reserve = (type(reserve) == "number" and reserve > 0) and reserve or 0
    local paid = false
    local function settle(ok, reason)
        if paid then
            return
        end
        paid = true
        on_paid(ok, reason)
    end

    local function pay_echo()
        local ok, reason = Actions.deduct_echo(player_key, cost)
        if ok then
            settle(true)
        else
            settle(false, reason or "insufficient echo")
        end
    end

    -- The seat declined the sacrifice (No, junk, a refused / displaced prompt,
    -- a stale Yes): pay echo -- or, when echo could not then cover the
    -- resolution's own reserve, refuse the cast with nothing spent (S74).
    local function decline()
        local p = State.players[player_key]
        if reserve > 0 and p and (p.echo - cost) < reserve then
            settle(false, "cancelled")
            return
        end
        pay_echo()
    end

    local function sacrifice(uid)
        local u = State.units[uid]
        local before = u.health
        u.health = u.health - cost
        -- S194: a health write outside Combat.apply_damage -> its own game-log
        -- line. The spell is named when it is played, not here.
        if GameLog and GameLog.health_lost then
            pcall(GameLog.health_lost, uid, before, u.health, "Soul Sacrifice, instead of " .. cost .. " Echo")
        end
        local obj = getObjectFromGUID and u.guid and getObjectFromGUID(u.guid) or nil
        if obj and HudCompat and HudCompat.modify_health then
            HudCompat.modify_health(obj, -cost)
        end
        if printToAll then
            printToAll(
                "[Soul Sacrifice] "
                    .. tostring(u.card_name or uid)
                    .. " takes "
                    .. cost
                    .. " damage instead of "
                    .. cost
                    .. " echo for "
                    .. tostring(card_name)
                    .. ".",
                { r = 0.8, g = 0.6, b = 1 }
            )
        end
        if UI_Engine and UI_Engine.update then
            UI_Engine.update()
        end
        settle(true)
    end

    if type(cost) ~= "number" or cost <= 0 then
        settle(true)
        return
    end
    -- S74 revS MINOR-1: no payment can leave the resolution's reserve -- the
    -- sacrifice keeps the whole echo, and even that is short. A true shortfall.
    local p_now = State.players[player_key]
    if reserve > 0 and p_now and p_now.echo < reserve then
        settle(false, "insufficient echo")
        return
    end
    local uid = Spells.soul_sacrifice_unit(player_key, cost)
    if not uid then
        -- S74: with no bearer echo is the only payment; if it cannot cover the
        -- spell AND the reserve, the resolution would refuse after the spell
        -- was spent. Refuse now, nothing spent.
        if reserve > 0 and p_now and (p_now.echo - cost) < reserve then
            settle(false, "insufficient echo")
            return
        end
        pay_echo()
        return
    end
    -- M5-ctl-3 (S92): a bot seat is ASKED like any seat when the seam can wait
    -- AND the cast is one the bot may be asked about (`bot_ask`, from
    -- Spells.pay_cast_cost: a driven bot's own CHANNEL cast, no swift window
    -- open -- BOT3-ctl-8 / G47). Otherwise the old automatic rule stands:
    -- no continuation, a taken slot, a swift, an open window, an undriven bot.
    -- S152: a REMOTE seat is asked like a human (State.bot_picks).
    if
        State.bot_picks
        and State.bot_picks(player_key)
        and (not bot_ask or not async_ok or State.pending_decision ~= nil)
    then
        local player = State.players[player_key]
        if player and (player.echo - cost) >= reserve then
            pay_echo()
        else
            sacrifice(uid)
        end
        return
    end
    if not async_ok or State.pending_decision ~= nil then
        -- S74 (verifier): the seat cannot be asked here, so echo is the only
        -- payment -- the same reserve refusal as the no-bearer branch above.
        if reserve > 0 and p_now and (p_now.echo - cost) < reserve then
            settle(false, "insufficient echo")
            return
        end
        pay_echo()
        return
    end

    local u = State.units[uid]
    local player = State.players[player_key]
    State.set_pending_decision({
        type = "soul_sacrifice",
        player_key = player_key,
        unit_id = uid,
        -- The continuation is the only chain back into the cast: a raise that
        -- displaces this one must still settle it (pays echo).
        refuse_on_clobber = true,
        context = {
            card_name = card_name,
            cost = cost,
            unit_id = uid,
            unit_card = u.card_name,
            echo = (player and player.echo or 0) - reserve,
            echo_reserved = reserve,
            -- S199 fix round (F8): why the cost is raised (nil without Disruptor)
            cost_note = Spells.disruptor_note(player_key, card_name, cost),
        },
        on_refused = function()
            decline()
        end,
        callback = function(choice)
            if type(choice) == "table" and choice.sacrifice == true then
                if Spells.soul_sacrifice_unit(player_key, cost) == uid then
                    sacrifice(uid)
                    return
                end
            end
            decline()
        end,
    })
end

-- =========================================================
-- The cast-cost seam, stage 1: Catalyst (S77, D-3 batch 3)
-- =========================================================
--
-- Liastrum Accumulator, Catalyst 2: "Whenever you play a spell during the
-- activation of a unit within 6 inches, you may exhaust this unit. If you do,
-- reduce the cost of that spell by 2." Delegated rulings CA-a .. CA-e (S77):
--
--   * "you" = the bearer's CURRENT owner, and only that seat's casts;
--   * "during the activation of a unit within 6 inches" = SOME unit is the
--     active unit (State.current_activation.unit_id, friend or foe) and the
--     bearer is rim-to-rim within 6" of it (Movement.is_within);
--   * the bearer is on the table (in State.units, health > 0, not
--     `_defeating`) and NOT exhausted. The activating unit is exhausted at
--     activation start, so an activating Accumulator is never its own Catalyst;
--   * the offer is made BEFORE any payment, in this seam, so every door that
--     charges a cast through Spells.pay_cast_cost reaches it: the channel door
--     (Spells.play_spell -- the action menu and a card drop, via
--     Phases._action_spell) and both swift doors (effects/spells_swift.lua);
--   * offered only while the cost the offer would reduce is > 0; several
--     bearers are offered ONE AT A TIME in sorted id order, each Yes another
--     -2, stopping when the cost reaches 0 (floored there);
--   * it sits AFTER every modifier Spells.get_echo_cost applies (Disruptor's
--     +N, Arcane -1, Spell Focus -1, a free-cast flag's 0). The reductions are
--     subtractions floored at 0, and among THEM the order cannot change the
--     price: max(0, c - a - b). S199: Disruptor is an ADDITION, so its place
--     does matter (adding it after a floored reduction gives a higher price);
--     get_echo_cost adds it FIRST (builder's ruling: the reductions apply to
--     the raised price), and Catalyst then comes off that raised price;
--   * the EXHAUST is paid when the cast actually pays (`_pay_cast_cost_core`
--     reports ok). A cast refused or cancelled after the answer -- Soul
--     Sacrifice's "Cancel cast", an echo shortfall -- leaves every accepted
--     Accumulator ready. A reload at the offer is Flow B (lua/flow.lua): the
--     prompt is raised before anything is spent, so nothing is lost but the cast;
--   * S92 (M5-ctl-3): a BOT seat is offered like any seat (it answers through
--     the pending decision, Bot.SPECIFIC.catalyst), so its affordability is
--     widened by the bearers too. (Before S92 it was never asked.)

Spells.CATALYST_RANGE_INCHES = 6
Spells.CATALYST_REDUCTION = 2

---Is `uid` a Catalyst bearer that could answer `player_key`'s cast right now?
---The one predicate the bearer list and the fresh re-read at a Yes share (G12).
---@param player_key string
---@param uid string
---@param active_id string the active unit
---@return boolean
local function _catalyst_eligible(player_key, uid, active_id)
    local u = State.units[uid]
    if not u or u.owner ~= player_key or u.exhausted == true or u._defeating then
        return false
    end
    if (tonumber(u.health) or 0) <= 0 then
        return false
    end
    if not (EffectRegistry and EffectRegistry.has_skill and EffectRegistry.has_skill(uid, "Catalyst")) then
        return false
    end
    if not (State.units[active_id] and Movement and Movement.is_within) then
        return false
    end
    return Movement.is_within(uid, active_id, Spells.CATALYST_RANGE_INCHES) == true
end

---The active unit's id when an activation is in progress, else nil.
---@return string|nil
local function _catalyst_active_id()
    local act = State.current_activation
    local id = act and act.unit_id
    if id and State.units[id] then
        return id
    end
    return nil
end

---`player_key`'s Catalyst bearers that could reduce a cast right now, in sorted
---id order (the offer order). Empty with no activation in progress, or with no
---eligible bearer.
---@param player_key string
---@return string[]
function Spells.catalyst_bearers(player_key)
    local out = {}
    -- M5-ctl-3 (S92): a DRIVEN bot seat is offered too (Bot.SPECIFIC.catalyst),
    -- so its affordability widens with the bearers like any seat's; an
    -- undriven bot seat is never asked and keeps the old {} (M5-ctl-10).
    if not player_key or (State.bot_undriven and State.bot_undriven(player_key)) then
        return out
    end
    local active_id = _catalyst_active_id()
    if not active_id then
        return out
    end
    for uid in pairs(State.units) do
        if _catalyst_eligible(player_key, uid, active_id) then
            table.insert(out, uid)
        end
    end
    table.sort(out)
    return out
end

-- S204 (Nar'Tak stage 7): the DISCARD reducers, offered in the same stage as
-- Catalyst, after every bearer (docs/decisions.md, Nar'Tak stage 7):
--
--   * Syphon N (Ka'Raa, Eyes of Avakra): "Whenever you play a spell during this
--     unit's activation, you may discard a card. If you do, reduce the cost of
--     that spell by N." Offered while the Syphon unit is the ACTIVE unit, alive
--     and not `_defeating`, for a spell its OWNER plays (any door that reaches
--     this stage, a swift in a reaction window included); once per spell.
--   * Harvest N (a spell keyword, `Spells.DEFINITIONS[name].harvest`; Warana):
--     "Whenever you play a spell, you may discard this card. If you do, reduce
--     the cost of that spell by N." Any time, any spell its owner plays; one
--     offer per copy in hand other than the card being played.
--   * The card being played is never a discard (owner ruling 2026-11-16): one
--     copy of it is left out of the hand while it is paid for (the cast card
--     stays in the logical hand until `Spells.hold_cast_card`). A door that
--     plays a card from elsewhere (Runefold Acquisition: the discard pile)
--     says so with `opts.not_in_hand`.
--   * S204 fix round (F1, builder's ruling): a card the spell itself needs from
--     the hand (a `card_name` slot with `source = "hand"`) cannot also be the
--     discard: the doors pass the cast's answers as `opts.reserved`
--     (Spells.hand_reserved); an affordability reading before the answers keeps
--     Spells.hand_slot_need cards out instead.
--   * Accept-then-commit, as for Catalyst: the discards are made by `commit()`
--     once the cast has paid and before it resolves (Liastrum Transmuter and
--     Runefold: at their nested cast's payment, Spells.commit_at_payment),
--     through `Phases._discard_from_hand` (so on_card_discarded fires: Cursed
--     Resolve) and the physical mirror.
--   * Reductions floor at 0; a price already at 0 raises no offer.

---Syphon's level on the active unit when it can reduce `player_key`'s cast
---right now (the unit is the active unit, `player_key` owns it, it is alive and
---not `_defeating`), with the unit's id; else 0.
---@param player_key string
---@return number level
---@return string|nil unit_id
local function _syphon_unit(player_key)
    local active_id = _catalyst_active_id()
    if not active_id then
        return 0, nil
    end
    local u = State.units[active_id]
    if not u or u.owner ~= player_key or u._defeating or (tonumber(u.health) or 0) <= 0 then
        return 0, nil
    end
    local lv = EffectRegistry and EffectRegistry.has_skill and EffectRegistry.has_skill(active_id, "Syphon")
    lv = tonumber(lv) or 0
    if lv <= 0 then
        return 0, nil
    end
    return lv, active_id
end

---The Harvest level a spell card prints (`Spells.DEFINITIONS[name].harvest`),
---0 for a card without it.
---@param card_name string
---@return number
function Spells.harvest_level(card_name)
    local def = Spells.DEFINITIONS and Spells.DEFINITIONS[card_name]
    local n = def and tonumber(def.harvest) or 0
    if n > 0 then
        return n
    end
    return 0
end

---S204 fix round (F1, builder's ruling): a card the spell itself needs from
---the hand cannot also be the Syphon / Harvest discard. Is `slot` one whose
---answer names a card of the CASTER's own hand (a `card_name` slot with
---`source = "hand"`, not the opponent's -- Mind Harvest)?
---@param slot table
---@return boolean
local function _slot_takes_own_hand(slot)
    return type(slot) == "table"
        and slot.kind == "card_name"
        and slot.source == "hand"
        and (slot.source_owner == nil or slot.source_owner == "caster")
end

---S268: does an EARLIER clause of the same cast put a copy of `name` into the
---hand before this slot's card is played (`slot.also_names`: Deadly Bargain's
---slot 2 returns a unit from the discard, slot 3 plays a Spirit from the
---hand)? Only when the discard really holds it (the resolver returns only what
---is there). The answer is a NAME, and two copies of one card are the same card
---for the cast, so a returned copy covers the play and the copy already in
---hand is not the spell's: it may pay a Syphon / Catalyst discard.
---@param slot table
---@param targets table
---@param player_key string
---@param name string
---@return boolean
local function _covered_by_also_names(slot, targets, player_key, name)
    if type(slot.also_names) ~= "function" then
        return false
    end
    local ok, extra = pcall(slot.also_names, targets)
    if not ok or type(extra) ~= "table" then
        return false
    end
    local named = false
    for _, n in ipairs(extra) do
        if n == name then
            named = true
            break
        end
    end
    if not named then
        return false
    end
    local p = State.players[player_key]
    for _, c in ipairs((p and p.discard) or {}) do
        if c == name then
            return true
        end
    end
    return false
end

---S204 fix round (F1): the hand cards `targets` (the cast's answers, slot i at
---targets[i]) take for the spell itself -- Chaotic Bargain's forced discard,
---the unit Dimension Breach / Answer the Call play, Decree of Valcaris's
---replacement, Deadly Bargain's Spirit (S268: not when the cast's own slot 2
---returns a copy of it first -- _covered_by_also_names). A multiset (a name
---twice when two slots name it); a skipped slot's "" placeholder is not a card. The reducer
---offers leave these out (`opts.reserved`), so ONE card never pays for the
---discount and the spell's own need at once. Never throws.
---@param player_key string
---@param card_name string
---@param targets table|nil
---@return string[]
function Spells.hand_reserved(player_key, card_name, targets)
    local out = {}
    local def = Spells.DEFINITIONS and Spells.DEFINITIONS[card_name]
    local slots = def and def.target_slots
    if type(slots) ~= "table" or type(targets) ~= "table" or not player_key then
        return out
    end
    for i, slot in ipairs(slots) do
        local v = targets[i]
        if
            _slot_takes_own_hand(slot)
            and type(v) == "string"
            and v ~= ""
            and not _covered_by_also_names(slot, targets, player_key, v)
        then
            table.insert(out, v)
        end
    end
    return out
end

---S204 fix round (F1): how many of the caster's hand cards `card_name` will
---take for itself before its answers are known (an affordability reading):
---one per own-hand slot the seat cannot skip (a `decline_skips` slot -- Deadly
---Bargain's Spirit -- may be left empty, so it reserves nothing). Chaotic
---Bargain's odd-roll discard counts: the roll is not known yet.
---@param card_name string|nil
---@return integer
function Spells.hand_slot_need(card_name)
    local def = card_name and Spells.DEFINITIONS and Spells.DEFINITIONS[card_name]
    local n = 0
    for _, slot in ipairs((def and type(def.target_slots) == "table" and def.target_slots) or {}) do
        if _slot_takes_own_hand(slot) and not slot.decline_skips then
            n = n + 1
        end
    end
    return n
end

---The cards of `player_key`'s hand a reducer may discard, in hand order: the
---hand minus one copy of the card being played (unless it is played from
---elsewhere) minus the multiset `reserved` (the discards already accepted, and
----- S204 fix round, F1 -- the cards the cast's own answers take).
---@param player_key string
---@param card_name string|nil
---@param reserved string[]|nil
---@param not_in_hand boolean|nil
---@return string[]
local function _free_hand(player_key, card_name, reserved, not_in_hand)
    local p = State.players[player_key]
    local skip = {}
    for _, c in ipairs(reserved or {}) do
        skip[c] = (skip[c] or 0) + 1
    end
    if card_name and not not_in_hand then
        skip[card_name] = (skip[card_name] or 0) + 1
    end
    local out = {}
    for _, c in ipairs((p and p.hand) or {}) do
        if (skip[c] or 0) > 0 then
            skip[c] = skip[c] - 1
        else
            table.insert(out, c)
        end
    end
    return out
end

---The most the discard reducers could take off a price, given the free hand
---and Syphon's level: every Harvest copy, plus Syphon on another card (or on
---the cheapest Harvest copy when nothing else is left, if that gains).
---@param free string[]
---@param syphon_lv number
---@return number
local function _discard_potential(free, syphon_lv)
    local n_h, sum, min_h = 0, 0, nil
    for _, c in ipairs(free) do
        local h = Spells.harvest_level(c)
        if h > 0 then
            n_h = n_h + 1
            sum = sum + h
            if min_h == nil or h < min_h then
                min_h = h
            end
        end
    end
    if syphon_lv > 0 and #free > 0 then
        if #free > n_h then
            return syphon_lv + sum
        end
        return math.max(sum, syphon_lv + sum - (min_h or 0))
    end
    return sum
end

---S204 fix round (F1): `free` without `n` cards the spell's own slots will
---take, answers unknown: the seat would answer them with its least useful
---cards, so the cards without Harvest go first, then the lowest Harvest.
---@param free string[]
---@param n integer
---@return string[]
local function _drop_anonymous(free, n)
    local out = {}
    for _, c in ipairs(free) do
        table.insert(out, c)
    end
    for _ = 1, n do
        local idx, low = nil, nil
        for i, c in ipairs(out) do
            local h = Spells.harvest_level(c)
            if low == nil or h < low then
                idx, low = i, h
            end
        end
        if not idx then
            break
        end
        table.remove(out, idx)
    end
    return out
end

---S204 fix round (F3): would the discard reducers be OFFERED to `player_key`
---for a cast of `card_name`? The ONE predicate the offer's gate
---(Spells.offer_cost_reducers) and the affordability readers
---(Spells.discard_reduction) share. Never for an undriven bot seat (nothing
---answers it, M5-ctl-10). A bot seat that picks its own answers (driven, not
---remote) is asked only for a cast its door vouches for: `opts.bot_ask` when
---the caller says (the channel door passes Spells.bot_may_ask; Liastrum
---Transmuter and Runefold pass false -- they never ask a bot), else
---Spells.bot_may_ask itself -- so a swift, or any cast inside an open window,
---is never priced with a discard the bot will not be asked for. A human or a
---remote-agent seat: always.
---@param player_key string
---@param card_name string|nil
---@param opts table|nil { bot_ask = boolean }
---@return boolean
function Spells.discards_offered_to(player_key, card_name, opts)
    if not player_key then
        return false
    end
    if State.bot_undriven and State.bot_undriven(player_key) then
        return false
    end
    if State.bot_picks and State.bot_picks(player_key) then
        if type(opts) == "table" and opts.bot_ask ~= nil then
            return opts.bot_ask == true
        end
        return Spells.bot_may_ask(player_key, card_name) == true
    end
    return true
end

---How much Syphon and Harvest could take off `player_key`'s cast of
---`card_name` right now (0 without a card name, or for a seat the offer would
---not ask -- Spells.discards_offered_to: an undriven bot, M5-ctl-10; a driven
---bot's swift, S204 fix round F3). `opts.reserved` (the cast's own hand
---answers, Spells.hand_reserved) leaves those cards out; WITHOUT it (an
---affordability reading before the answers) Spells.hand_slot_need cards are
---left out instead, the least useful first (F1).
---@param player_key string
---@param card_name string|nil
---@param opts table|nil { not_in_hand = boolean, reserved = string[], bot_ask = boolean }
---@return number
function Spells.discard_reduction(player_key, card_name, opts)
    if not player_key or not card_name or not Spells.discards_offered_to(player_key, card_name, opts) then
        return 0
    end
    local lv = _syphon_unit(player_key)
    local not_in_hand = type(opts) == "table" and opts.not_in_hand == true
    local reserved = type(opts) == "table" and type(opts.reserved) == "table" and opts.reserved or nil
    local free = _free_hand(player_key, card_name, reserved, not_in_hand)
    if reserved == nil then
        free = _drop_anonymous(free, Spells.hand_slot_need(card_name))
    end
    return _discard_potential(free, lv)
end

---The lowest price `player_key` could bring `cost` to by taking every reducer
---on offer: every Catalyst bearer and, given the spell's name (S204), Syphon and
---every Harvest copy (floored at 0). Read by the affordability gates.
---@param player_key string
---@param cost number
---@param card_name string|nil the spell being played (S204: without it only Catalyst counts)
---@param opts table|nil { not_in_hand = boolean, reserved = string[], bot_ask = boolean } (Spells.discard_reduction)
---@return number
function Spells.catalyst_min_cost(player_key, cost, card_name, opts)
    if type(cost) ~= "number" or cost <= 0 then
        return cost
    end
    local n = #Spells.catalyst_bearers(player_key)
    local off = n * Spells.CATALYST_REDUCTION + Spells.discard_reduction(player_key, card_name, opts)
    return math.max(0, cost - off)
end

---Can `player_key` pay a cast priced `cost` by SOME route the seam offers:
---echo, the active Soul Sacrifice bearer (G38 E4), or either after taking every
---reducer on offer (S77 Catalyst; S204 Syphon and Harvest, given the card)? The
---one affordability reading `Spells.can_play_spell` and the reactive offer scan
---(effects/spells_swift.lua) share.
---@param player_key string
---@param cost number
---@param card_name string|nil
---@return boolean
function Spells.cast_cost_affordable(player_key, cost, card_name)
    local p = State.players[player_key]
    local echo = (p and p.echo) or 0
    if echo >= cost or Spells.soul_sacrifice_unit(player_key, cost) then
        return true
    end
    local low = Spells.catalyst_min_cost(player_key, cost, card_name)
    if low < cost then
        return echo >= low or Spells.soul_sacrifice_unit(player_key, low) ~= nil
    end
    return false
end

---Exhaust an accepted Catalyst bearer once its cast has paid: the flag plus the
---HUD "Activated" mirror (the exhaust_target convention -- never tip a standee).
---A bearer that is gone or already exhausted by then is skipped.
---@param uid string
local function _catalyst_exhaust(uid)
    local u = State.units[uid]
    if not u or u.exhausted == true then
        return
    end
    u.exhausted = true
    if u.guid then
        Spells._sync_claimed_standee_hud(u.guid, true)
    end
    if printToAll then
        printToAll(
            "[Catalyst] " .. tostring(u.card_name or uid) .. " is exhausted to reduce a spell's cost by 2.",
            { r = 0.6, g = 0.8, b = 1 }
        )
    end
end

---Make an accepted Syphon / Harvest discard once its cast has paid: the logical
---move (Phases._discard_from_hand, which fires on_card_discarded), the physical
---mirror (guarded), a chat line and a log line. A card no longer in the hand by
---then is skipped.
---@param player_key string
---@param rec table { card = string, source = string, reduction = number, spell = string }
local function _reducer_discard(player_key, rec)
    if not (Phases and Phases._discard_from_hand) then
        return
    end
    if Phases._discard_from_hand(player_key, rec.card) == nil then
        -- S204 fix round (F2): never silent -- the discount was given for it.
        local miss = "["
            .. tostring(rec.source)
            .. "] "
            .. tostring(rec.card)
            .. " is no longer in the hand: it was not discarded, though "
            .. tostring(rec.spell)
            .. " was reduced by "
            .. tostring(rec.reduction)
            .. "."
        if printToAll then
            printToAll(miss, { r = 1, g = 0.3, b = 0.3 })
        end
        if GameLog and GameLog.note then
            GameLog.note(miss)
        end
        return
    end
    if Legacies and Legacies._mirror_hand_discard and Bridge then
        local ok, err = pcall(Legacies._mirror_hand_discard, player_key, rec.card, rec.source)
        if not ok and printToAll then
            printToAll("[" .. rec.source .. "] physical discard failed: " .. tostring(err), { r = 1, g = 0.3, b = 0.3 })
        end
    end
    local pdata = State.players[player_key]
    local seat = (pdata and pdata.color) or tostring(player_key)
    local line = "["
        .. rec.source
        .. "] "
        .. seat
        .. " discards "
        .. tostring(rec.card)
        .. " to reduce "
        .. tostring(rec.spell)
        .. "'s cost by "
        .. tostring(rec.reduction)
        .. "."
    if printToAll then
        printToAll(line, { r = 0.6, g = 0.8, b = 1 })
    end
    if GameLog and GameLog.note then
        GameLog.note(line)
    end
end

---The reducer offers (stage 1 of the cast-cost seam), callable on its own so a
---door that charges OUTSIDE `Spells.pay_cast_cost` (Liastrum Transmuter's and
---Runefold Acquisition's pre-deductions, effects/legacies.lua) can reach it too.
---In order: every Catalyst bearer (sorted id order, S77), then Syphon on the
---active unit, then each Harvest copy in hand order (S204). Each offer is made
---only while the price it would reduce is > 0, and each Yes takes its amount off,
---floored at 0.
---
---`on_done(ok, reason, price, commit)` runs EXACTLY ONCE. ok = true: `price` is
---the reduced cost to charge, and `commit()` exhausts every accepted bearer and
---makes every accepted discard -- call it only once the cast has actually paid
---(never on a refusal). ok = false only for reason "cancelled": the seat
---declined when no route could pay without the reduction (nothing committed).
---
---No prompt is raised -- `on_done(true, nil, cost, <no-op>)` at once -- when
---the cost is <= 0, the caller cannot wait (`async_ok` false), the slot already
---holds a decision, echo cannot cover `reserve`, or no reducer is on offer.
---
---A No (or junk, or a stale Yes whose bearer / card is no longer eligible --
---G12) moves on to the next offer -- unless no route could then pay (echo, Soul
---Sacrifice, the offers left), when it is "Cancel cast" (`context.
---cancel_on_no`, which the HUD labels). A displaced offer (refuse_on_clobber)
---stops offering and settles at the price reached so far, never re-raising
---over the decision that displaced it.
---
---`opts.no_soul_sacrifice` (S77 F1): the door pays in echo only (Liastrum
---Transmuter's and Runefold Acquisition's own deductions), so "could the cast
---still be paid" must not count the Soul Sacrifice route -- a No at a price
---only health could cover is "Cancel cast". `opts.not_in_hand` (S204): the card
---is played from elsewhere (Runefold), so no hand copy is set aside for it.
---`opts.reserved` (S204 fix round, F1): the hand cards the cast's own answers
---take (Spells.hand_reserved) -- never offered as a discard.
---@param player_key string
---@param card_name string
---@param cost number the price before the reducers (get_echo_cost, or a door's own)
---@param async_ok boolean
---@param reserve number|nil echo the resolution spends after payment
---@param on_done fun(ok: boolean, reason: string|nil, price: number|nil, commit: fun())
---@param opts table|nil { no_soul_sacrifice = boolean, bot_ask = boolean, not_in_hand = boolean, reserved = string[] }
function Spells.offer_cost_reducers(player_key, card_name, cost, async_ok, reserve, on_done, opts)
    local no_ss = type(opts) == "table" and opts.no_soul_sacrifice == true
    local not_in_hand = type(opts) == "table" and opts.not_in_hand == true
    local res = (type(reserve) == "number" and reserve > 0) and reserve or 0
    local accepted = {}
    local discards = {}
    local done = false
    local function commit()
        local list, cards = accepted, discards
        accepted, discards = {}, {}
        for _, uid in ipairs(list) do
            _catalyst_exhaust(uid)
        end
        for _, rec in ipairs(cards) do
            _reducer_discard(player_key, rec)
        end
    end
    local function settle(ok, reason, price)
        if done then
            return
        end
        done = true
        on_done(ok, reason, price, commit)
    end

    local p = State.players[player_key]
    local echo = (p and p.echo) or 0
    if type(cost) ~= "number" or cost <= 0 or not async_ok or State.pending_decision ~= nil or echo < res then
        settle(true, nil, cost)
        return
    end
    local bearers = Spells.catalyst_bearers(player_key)
    local bot_ask = type(opts) == "table" and opts.bot_ask == true
    -- S204 fix round (F3): the same predicate the affordability readers use
    -- (Spells.discard_reduction), with this door's own `bot_ask`.
    local discards_on = Spells.discards_offered_to(player_key, card_name, { bot_ask = bot_ask })
    -- S92 fix round (M-1, BOT3-ctl-8 / G47): a BOT seat is offered only for a
    -- cast its caller vouches for (`opts.bot_ask`, Spells.pay_cast_cost's
    -- Spells.bot_may_ask) -- never a swift, never inside a window, never a
    -- door that charges outside the seam (Liastrum Transmuter, Runefold).
    -- S152: a REMOTE seat is offered like a human (State.bot_picks). (The
    -- discards' half of this gate is Spells.discards_offered_to's, above.)
    if State.bot_picks and State.bot_picks(player_key) and not bot_ask then
        bearers = {}
    end
    -- S204 fix round (F1): the hand cards the cast's own answers take
    -- (Spells.hand_reserved) are never a discard.
    local cast_reserved = (type(opts) == "table" and type(opts.reserved) == "table") and opts.reserved or {}

    local function reserved_names()
        local out = {}
        for _, c in ipairs(cast_reserved) do
            table.insert(out, c)
        end
        for _, rec in ipairs(discards) do
            table.insert(out, rec.card)
        end
        return out
    end
    local function free_now()
        return _free_hand(player_key, card_name, reserved_names(), not_in_hand)
    end
    local function syphon_now()
        if not discards_on then
            return 0, nil
        end
        return _syphon_unit(player_key)
    end
    if #bearers == 0 and (not discards_on or _discard_potential(free_now(), (syphon_now())) <= 0) then
        settle(true, nil, cost)
        return
    end

    ---Could the cast still be paid at `at_cost` with `pot` more reduction to come?
    local function payable(at_cost, pot)
        local low = math.max(0, at_cost - pot)
        local now = State.players[player_key]
        local e = (now and now.echo) or 0
        if e - low >= res then
            return true
        end
        if no_ss then
            return false
        end
        return e >= res and Spells.soul_sacrifice_unit(player_key, low) ~= nil
    end

    ---Raise one discard offer. `on_yes(card)` takes an accepted pick from
    ---`candidates`; `decline()` handles a No.
    local function ask_discard(source, unit_id, cur, reduction, candidates, cancel_on_no, on_yes, decline)
        local u = unit_id and State.units[unit_id]
        State.set_pending_decision({
            type = "optional_discard",
            player_key = player_key,
            unit_id = unit_id,
            refuse_on_clobber = true,
            context = {
                source = source,
                card_name = card_name,
                cost = cur,
                reduced_cost = math.max(0, cur - reduction),
                reduction = reduction,
                unit_id = unit_id,
                unit_card = u and u.card_name or nil,
                candidates = candidates,
                echo = echo - res,
                cancel_on_no = cancel_on_no,
                cast_cost = true,
            },
            on_refused = function()
                settle(true, nil, cur)
            end,
            callback = function(choice)
                local pick = type(choice) == "table" and choice.card_name or nil
                if type(pick) == "string" then
                    for _, c in ipairs(candidates) do
                        if c == pick then
                            for _, f in ipairs(free_now()) do
                                if f == pick then
                                    on_yes(pick)
                                    return
                                end
                            end
                        end
                    end
                end
                decline()
            end,
        })
    end

    local offer_syphon, offer_harvest

    ---The Harvest copies, one offer each, from the queue built when Syphon's
    ---turn ended (hand order).
    offer_harvest = function(queue, k, cur)
        if cur <= 0 or k > #queue then
            settle(true, nil, cur)
            return
        end
        local name = queue[k]
        local h = Spells.harvest_level(name)
        local still = false
        for _, f in ipairs(free_now()) do
            if f == name then
                still = true
                break
            end
        end
        if h <= 0 or not still then
            offer_harvest(queue, k + 1, cur)
            return
        end
        local rest = 0
        for j = k + 1, #queue do
            rest = rest + Spells.harvest_level(queue[j])
        end
        local cancel_on_no = not payable(cur, rest)
        ask_discard("Harvest", nil, cur, h, { name }, cancel_on_no, function(pick)
            table.insert(discards, { card = pick, source = "Harvest", reduction = h, spell = card_name })
            offer_harvest(queue, k + 1, math.max(0, cur - h))
        end, function()
            if cancel_on_no then
                settle(false, "cancelled", nil)
                return
            end
            offer_harvest(queue, k + 1, cur)
        end)
    end

    local function start_harvest(cur)
        local queue = {}
        if discards_on then
            for _, c in ipairs(free_now()) do
                if Spells.harvest_level(c) > 0 then
                    table.insert(queue, c)
                end
            end
        end
        offer_harvest(queue, 1, cur)
    end

    offer_syphon = function(cur)
        local lv, uid = syphon_now()
        local free = free_now()
        if cur <= 0 or lv <= 0 or #free == 0 then
            start_harvest(cur)
            return
        end
        local candidates, seen = {}, {}
        for _, c in ipairs(free) do
            if not seen[c] then
                seen[c] = true
                table.insert(candidates, c)
            end
        end
        local cancel_on_no = not payable(cur, _discard_potential(free, 0))
        ask_discard("Syphon", uid, cur, lv, candidates, cancel_on_no, function(pick)
            local lv_now, uid_now = syphon_now()
            if lv_now <= 0 or uid_now ~= uid then
                -- G12: the Syphon unit is no longer the active unit (or lost the skill).
                if cancel_on_no then
                    settle(false, "cancelled", nil)
                    return
                end
                start_harvest(cur)
                return
            end
            table.insert(discards, { card = pick, source = "Syphon", reduction = lv_now, spell = card_name })
            start_harvest(math.max(0, cur - lv_now))
        end, function()
            if cancel_on_no then
                settle(false, "cancelled", nil)
                return
            end
            start_harvest(cur)
        end)
    end

    local offer
    offer = function(i, cur)
        if cur <= 0 then
            settle(true, nil, cur)
            return
        end
        if i > #bearers then
            offer_syphon(cur)
            return
        end
        local uid = bearers[i]
        local active_id = _catalyst_active_id()
        if not active_id or not _catalyst_eligible(player_key, uid, active_id) then
            offer(i + 1, cur)
            return
        end
        local more = (#bearers - i) * Spells.CATALYST_REDUCTION
        if discards_on then
            more = more + _discard_potential(free_now(), (syphon_now()))
        end
        local cancel_on_no = not payable(cur, more)
        local function decline()
            if cancel_on_no then
                settle(false, "cancelled", nil)
                return
            end
            offer(i + 1, cur)
        end
        local u = State.units[uid]
        local reduced = math.max(0, cur - Spells.CATALYST_REDUCTION)
        State.set_pending_decision({
            type = "catalyst",
            player_key = player_key,
            unit_id = uid,
            -- The continuation is the only chain back into the cast: a raise
            -- that displaces this one must still settle it.
            refuse_on_clobber = true,
            context = {
                card_name = card_name,
                cost = cur,
                reduced_cost = reduced,
                unit_id = uid,
                unit_card = u.card_name,
                echo = echo - res,
                cancel_on_no = cancel_on_no,
            },
            on_refused = function()
                settle(true, nil, cur)
            end,
            callback = function(choice)
                local now_active = _catalyst_active_id()
                if
                    type(choice) == "table"
                    and choice.exhaust == true
                    and now_active
                    and _catalyst_eligible(player_key, uid, now_active)
                then
                    table.insert(accepted, uid)
                    offer(i + 1, reduced)
                    return
                end
                decline()
            end,
        })
    end
    offer(1, cost)
end

---The S77 name, kept: every caller of the Catalyst stage reaches the S204
---discard reducers through it too.
Spells.offer_catalyst = Spells.offer_cost_reducers

---S193 (review R-H2b): show the physical card of an ACCEPTED cast to everyone.
---
---Online, a card picked up out of a hand is hidden from the other seat
---(main.lua onObjectPickUp), and the drop door no longer reveals it, so a cast
---refused or cancelled before payment goes home still hidden. A cast is
---accepted when it is paid (Spells.pay_cast_cost, shared by the channel door
---and both swift doors), so this runs there. Only the card the seat dragged
---for THIS cast is touched: Bridge's capture (Bridge.capture_spell_drop) for
---the same seat and card name. A HUD-clicked swift has no capture and is
---revealed when it reaches the discard pile. Bridge.reveal_card is a no-op in
---hot seat for a card the engine never hid. Never throws.
---@param player_key string
---@param card_name string
---@return boolean revealed true when a captured card was handed to Bridge.reveal_card
function Spells.reveal_cast_card(player_key, card_name)
    local drop = Bridge and Bridge._pending_spell_drop
    if type(drop) ~= "table" or drop.player_key ~= player_key or not drop.guid then
        return false
    end
    if drop.card_name ~= nil and drop.card_name ~= card_name then
        return false
    end
    local ok, obj = pcall(function()
        return getObjectFromGUID and getObjectFromGUID(drop.guid) or nil
    end)
    if not ok or not obj then
        return false
    end
    if Bridge and Bridge.reveal_card then
        pcall(Bridge.reveal_card, obj)
    end
    return true
end

---Pay a cast's charged cost -- THE seam the three deduction sites call (the
---channel door below, the reactive and the proactive swift in
---effects/spells_swift.lua). S77: stage 1 is the Catalyst offer
---(`Spells.offer_catalyst`); stage 2 is the S72 / S74 payment,
---`_pay_cast_cost_core`, whose contract (Soul Sacrifice, the `reserve`, the bot
---rule, "Cancel cast") is unchanged and runs at the REDUCED cost. The accepted
---Accumulators are exhausted only when stage 2 reports the cast paid.
---
---`on_paid(ok, reason, charged)` runs EXACTLY ONCE. `charged` is the price
---actually paid (after every accepted Catalyst); callers build the cast frame
---with it.
---@param player_key string
---@param card_name string
---@param cost number the CHARGED cost (get_echo_cost)
---@param async_ok boolean whether the caller can take its result later
---@param on_paid fun(ok: boolean, reason: string|nil, charged: number|nil)
---@param reserve? number echo the cast's resolution itself spends after payment (default 0)
---@param reserved? string[] S204 fix round (F1): the hand cards the cast's own answers take (Spells.hand_reserved)
function Spells.pay_cast_cost(player_key, card_name, cost, async_ok, on_paid, reserve, reserved)
    local bot_ask = Spells.bot_may_ask(player_key, card_name)
    Spells.offer_catalyst(player_key, card_name, cost, async_ok, reserve, function(ok, reason, price, commit)
        if not ok then
            on_paid(false, reason, nil)
            return
        end
        _pay_cast_cost_core(player_key, card_name, price, async_ok, function(paid, why)
            if paid then
                commit()
                -- S204 fix round (F2): a door that charged this cast itself
                -- (Liastrum Transmuter, Runefold) makes its accepted reducers
                -- here too -- when the cast it fronts is paid, before it resolves.
                Spells._run_door_commit(player_key, card_name)
                -- S193 (review R-H2b): the cast is ACCEPTED here -- legal,
                -- targeted and paid -- so its dragged card is public from now
                -- on (before the counter window, which must see it).
                Spells.reveal_cast_card(player_key, card_name)
            end
            on_paid(paid, why, price)
        end, reserve, bot_ask)
    end, { bot_ask = bot_ask, reserved = reserved })
end

---S204 fix round (F2): the reducer commits armed by the doors that charge a
---cast OUTSIDE Spells.pay_cast_cost (Liastrum Transmuter, Runefold
---Acquisition: each deducts its own price, then plays the spell as a free
---nested cast). In arm order; plain closures, session-only (a reload rebuilds
---no door, and none can be armed across one: the arm and the nested cast's
---payment are one synchronous step).
Spells._door_commits = {}

---Arm `commit` (an Spells.offer_cost_reducers commit) to run when
---`player_key`'s cast of `card_name` is PAID -- the nested free cast the door
---is about to make, in Spells.pay_cast_cost -- so the accepted Catalyst
---bearers are exhausted and the accepted discards made before the spell
---resolves (nothing in its resolution can take or be offered a promised card;
---a reload mid-resolution keeps the discard with the discount). Returns
---`disarm()`: the door calls it once its cast settles, on EVERY path; it
---answers true when the commit never ran (a refused cast: nothing is made).
---@param player_key string
---@param card_name string
---@param commit fun()|nil
---@return fun(): boolean disarm
function Spells.commit_at_payment(player_key, card_name, commit)
    local rec = { player_key = player_key, card_name = card_name, commit = commit }
    table.insert(Spells._door_commits, rec)
    return function()
        for i, r in ipairs(Spells._door_commits) do
            if r == rec then
                table.remove(Spells._door_commits, i)
                return true
            end
        end
        return false
    end
end

---Run (once) the newest armed door commit for `player_key`'s `card_name`.
---@param player_key string
---@param card_name string
function Spells._run_door_commit(player_key, card_name)
    for i = #Spells._door_commits, 1, -1 do
        local r = Spells._door_commits[i]
        if r.player_key == player_key and r.card_name == card_name then
            table.remove(Spells._door_commits, i)
            if type(r.commit) == "function" then
                r.commit()
            end
            return
        end
    end
end

---S92 fix round (M-1; BOT3-ctl-8 / G47 "a bot is never prompted in a reaction
---window"): may a BOT seat be PROMPTED (Catalyst, Soul Sacrifice) while paying
---for `card_name`? Only a driven bot (State.bot_answers) paying for a CHANNEL
---card while no reaction window is open -- its own menu cast. Every swift (the
---silent reaction and quiet-point hooks) and every cast inside an open window
---keeps the old automatic, unprompted payment. False for a human seat (not
---read there: a human is always asked).
---@param player_key string
---@param card_name string
---@return boolean
function Spells.bot_may_ask(player_key, card_name)
    if not (State.bot_answers and State.bot_answers(player_key)) then
        return false
    end
    local cd = CARD_DB and CARD_DB[card_name]
    if not cd or cd.card_type ~= "channel" then
        return false
    end
    if SpellsSwift and SpellsSwift.open_reaction_window and SpellsSwift.open_reaction_window() ~= nil then
        return false
    end
    return true
end

-- =========================================================
-- S206 (Nar'Tak stage 9): the spell-played reaction seam
-- =========================================================

---The reactions to "an opponent plays a spell" that can CANCEL it, asked in this
---order once a cast is played and paid and before its `spell_play` counter
---window (builder's ruling 8: spell-played reactions resolve before counter
---swifts). Each entry is `{ name, offer = fn(ctx, done), cancels? }`; `offer` calls
---`done(nil)` (no reaction, or one that did not cancel) or
---`done({ cancelled = true })` EXACTLY once, on every path (a provider that never
---calls back stalls the cast). Spellbreaker (effects/templates.lua) is the first;
---S207: Bloodboil (effects/legacies.lua) is the second. An entry flagged
---`cancels = true` is a reaction whose point is the cancel: it is skipped once
---the spell is cancelled. An entry without the flag still runs after a cancel
---(Bloodboil, builder's ruling 8: "an opponent plays a spell" happened), with
---`ctx.cancelled = true`. The functions are looked up at call time
---(templates.lua and legacies.lua load before the casts run).
Spells.SPELL_PLAYED_REACTIONS = {
    {
        name = "Spellbreaker",
        cancels = true,
        offer = function(ctx, done)
            if Templates and Templates.spellbreaker_offer then
                return Templates.spellbreaker_offer(ctx, done)
            end
            done(nil)
        end,
    },
    {
        name = "Bloodboil",
        offer = function(ctx, done)
            if Legacies and Legacies.bloodboil_offer then
                return Legacies.bloodboil_offer(ctx, done)
            end
            done(nil)
        end,
    },
}

---S206: ask every spell-played reaction about a cast that has just been played
---and paid. Called by the four cast doors -- the channel door
---(`_cast_after_payment`), the proactive swift door and the reactive swift door
---(effects/spells_swift.lua), and Spell Recall (effects/skills.lua; S206 fix
---round, builder's ruling: a recalled spell is PLAYED) -- after
---`on_spell_played`, the frame push and the cast's tail record, and before the
---`spell_play` counter window (Spell Recall opens none) and the resolver. Not a
---door: Mystic Reverberation's replay (a copy resolves; it is not played).
---
---`ctx` = { player_key (the caster), card_name, card_type, targets, door =
---"channel" | "proactive" | "reactive" | "recall", cost (the price charged), async (the
---door has a continuation), trigger_context? }. A synchronous caller (`async`
---not true: the legacy sync shape of Spells.play_spell, which no production
---caller uses) asks nothing -- the counter window's own guard for such callers.
---Providers are asked in order. S207: the first cancel is KEPT (the result
---stays cancelled, `by` names the first canceller); after it the `cancels`
---entries are skipped and the others still asked (ctx.cancelled = true). `on_done`
---gets `{ cancelled = bool, by = string? }` exactly once. Returns that result
---when everything answered synchronously, else nil.
---@param ctx table
---@param on_done fun(result: table)|nil
---@return table|nil
function Spells.spell_played_reactions(ctx, on_done)
    local result = nil
    local delivered = false
    local function deliver(res)
        if delivered then
            return
        end
        delivered = true
        result = {
            cancelled = (type(res) == "table" and res.cancelled == true) or false,
            by = type(res) == "table" and res.by or nil,
        }
        if on_done then
            on_done(result)
        end
    end
    if type(ctx) ~= "table" or ctx.async ~= true then
        deliver(nil)
        return result
    end
    local list = Spells.SPELL_PLAYED_REACTIONS or {}
    local cancel = nil
    local function step(i)
        if delivered then
            return
        end
        local entry = list[i]
        if not entry then
            deliver(cancel)
            return
        end
        if cancel and entry.cancels then
            step(i + 1)
            return
        end
        local advanced = false
        -- The pcall covers the PROVIDER only, never the cast's continuation: an
        -- answer given while the provider is still running (no prompt) is held
        -- and acted on after the pcall returns, so a throw further down the cast
        -- (its resolution, the counter window) reaches the door's own catch
        -- (S138's stranded-card returns) instead of being swallowed here.
        local in_provider = true
        local held = nil
        local function proceed(res)
            if cancel == nil and type(res) == "table" and res.cancelled == true then
                cancel = res
                ctx.cancelled = true
            end
            step(i + 1)
        end
        local function done(res)
            if advanced then
                return
            end
            advanced = true
            if in_provider then
                held = { res = res }
                return
            end
            proceed(res)
        end
        local ok, err = pcall(entry.offer, ctx, done)
        in_provider = false
        if not ok then
            if printToAll then
                printToAll(
                    "[Engine] " .. tostring(entry.name) .. " (spell played) failed: " .. tostring(err),
                    { r = 1, g = 0.4, b = 0.4 }
                )
            end
            if not advanced then
                advanced = true
                held = { res = nil }
            end
        end
        if held then
            proceed(held.res)
        end
    end
    step(1)
    return result
end

-- =========================================================
-- Resolution
-- =========================================================

---The rest of a cast once its cost is paid (S72): activation flags,
---on_spell_played, the frame push, the counter-spell window, the resolver and
---the tail. Split out of `Spells.play_spell` so the payment can suspend on the
---`soul_sacrifice` prompt BEFORE any of it. Returns the cast's synchronous
---result, or nil when it suspended.
local _cast_after_payment

---Play a spell card: validate, deduct cost, resolve effect, discard.
---Phase 2H-48: optional trailing `callback` lets the counter-spell window
---suspend on player input. Legacy sync callers (no callback, sync
---auto-resolver, or no available counter) continue to see the result
---returned synchronously.
---2026-08-06: the Spell Immunity walk (below, inside `finish`) is a SECOND
---place this can suspend — but only when a target actually has the skill, so
---every other cast keeps its synchronous return.
---@param player_key string "player1"|"player2"
---@param card_name string
---@param targets string[] Target unit IDs
---@param callback? fun(result: table) Optional CPS continuation
---@return table|nil {valid=bool, reason=string|nil} when sync, nil when suspended
function Spells.play_spell(player_key, card_name, targets, callback)
    targets = targets or {}

    -- S273 fix round (F6): every refusal below forgets the walk held in front of
    -- a committing slot (Phases.slot_commits_cast) -- it will never be resumed.
    local function forget_held_walk()
        if Phases and Phases.drop_deferred_walk then
            Phases.drop_deferred_walk(targets)
        end
    end

    local check = Spells.can_play_spell(player_key, card_name)
    if not check.valid then
        forget_held_walk()
        -- S179 / S180: a refused cast leaves no dragged unit model on the board.
        Spells.settle_unit_handoff(player_key, card_name)
        if callback then
            callback(check)
        end
        return check
    end

    local card = CARD_DB[card_name]
    local def = Spells.DEFINITIONS[card_name]

    -- S268: a def's `refuse_targets(targets, player_key)` names an answer the
    -- resolution cannot honour (Deadly Bargain's Spirit not in the hand),
    -- refused HERE, before any payment, with its own reason. pcall'd: a
    -- throwing check refuses nothing.
    if def and type(def.refuse_targets) == "function" then
        local ok_t, why = pcall(def.refuse_targets, targets, player_key)
        if ok_t and type(why) == "string" and why ~= "" then
            forget_held_walk()
            Spells.settle_unit_handoff(player_key, card_name)
            if printToAll then
                printToAll(
                    "[" .. tostring(card_name) .. "] " .. why .. " -- the cast is refused, nothing spent.",
                    _REFUSE_COLOR
                )
            end
            local refused = { valid = false, reason = why }
            if callback then
                callback(refused)
            end
            return refused
        end
    end

    -- S50 CA-10 (ruling R-S50-1): a cast does NOT push an undo snapshot -- only
    -- a move is undoable. A prior move's snapshot is left alone and goes dirty
    -- the moment the cast spends echo / moves a card (State.undo_is_clean), so
    -- "Undo Last" is not offered after a spell.

    -- Pay the cost (S72, RP-11): echo, or Soul Sacrifice's health. The seam
    -- answers synchronously unless it raises the `soul_sacrifice` prompt -- only
    -- for a caller that passed a continuation -- and then this returns nil, the
    -- documented "suspended" result. A refusal reaches the caller exactly as the
    -- old deduct_echo failure did: {valid = false, reason}, before anything moved.
    -- S78 (LD-a): an X-cost cast is priced at the X it chose, and a cast that
    -- names no legal X (a scripted / bot array) is refused HERE, before any
    -- payment -- never charged at the minimum price for an effect it cannot have.
    local x = nil
    if def and def.x_cost then
        x = Spells.x_of(def, targets)
        if not x then
            forget_held_walk()
            local refused = { valid = false, reason = "X must be a whole number of at least 1" }
            if callback then
                callback(refused)
            end
            return refused
        end
    end
    local cost = Spells.get_echo_cost(player_key, card_name, x)
    local result = nil
    -- S74: the echo this cast's own resolution spends after the payment (a
    -- def's `echo_reserve`; Dimension Breach and Answer the Call today), so the
    -- seam can refuse a cast no payment leaves room for, and the soul_sacrifice
    -- decline can cancel instead of paying for a resolution it cannot afford.
    local reserve = 0
    if def and type(def.echo_reserve) == "function" then
        local ok_r, v = pcall(def.echo_reserve, targets, player_key)
        reserve = (ok_r and type(v) == "number") and v or 0
    end
    Spells.pay_cast_cost(player_key, card_name, cost, callback ~= nil, function(ok, reason, charged)
        if not ok then
            forget_held_walk()
            Spells.settle_unit_handoff(player_key, card_name)
            result = { valid = false, reason = reason }
            if callback then
                callback(result)
            end
            return
        end
        -- S77: `charged` is the price after any Catalyst the seat accepted.
        result = _cast_after_payment(player_key, card_name, targets, callback, card, def, charged or cost)
    end, reserve, Spells.hand_reserved(player_key, card_name, targets))
    return result
end

_cast_after_payment = function(player_key, card_name, targets, callback, card, def, cost)
    -- Set activation flags. Guarded (S72 review lens A MINOR-3): this body now
    -- runs on the far side of the soul_sacrifice prompt, and can_play_spell's
    -- activation check was taken BEFORE it. No seat path ends the activation
    -- while that prompt is up, but a driver can; the flags are then moot.
    local act = State.current_activation
    if act then
        -- S125: an extra channel (RB p14) "does not count toward the limit of
        -- one Channel per activation"; the grant is for this ONE cast, so it is
        -- spent here, with the payment (Spells.extra_channel_holds).
        local extra = Spells.extra_channel_holds(player_key)
        if extra then
            act._extra_channel_for = nil
        end
        -- S155: a Runefold cast is staged in the hand but played from the
        -- discard; the marker is for this ONE cast and is spent here.
        local from_discard = act._cast_from_discard == player_key
        if from_discard then
            act._cast_from_discard = nil
        end
        -- R28-c (S79): the flags are the activation owner's. A swift the other
        -- seat casts here (Brutal Outburst through the R-28 quiet-point window
        -- rides this channel resolver) marks nothing. An unquickened channel's
        -- caster always owns the activation (can_play_spell's owner check).
        if Spells.caster_owns_activation(player_key) then
            -- QK-a (S79): a quickened channel does not count toward the limit.
            if card.card_type == "channel" and not extra and not Spells.quicken_holds(player_key, def) then
                -- S214: a channel over the limit rode Transmuter's extra channel: spent here, with the payment.
                if Spells.channel_limit_reached(act, from_discard) and Spells.transmuter_extra_holds(player_key) then
                    act.transmuter_channel_for = nil
                end
                act.channel_played = true
                -- Phase 2E: track channels played from hand for Dual Spell
                -- (S155: a Runefold channel spends the limit, not this count).
                if not from_discard then
                    act.channels_played_from_hand = (act.channels_played_from_hand or 0) + 1
                end
            end
            act.spell_played = true
        end
        -- SS-a (S79 F1): per seat, unconditionally.
        Spells.mark_spell_played(player_key)
        -- S209 (For Hate's Sake's Quicken): a channel played, per seat (after
        -- the limit's own quicken read above).
        Spells.mark_channel_played(player_key, card.card_type)

        -- Phase 2E: consume Spell Focus discount (S74: the one consumer all
        -- three cast doors share, after the payment settled)
        Spells.consume_spell_focus(player_key)
    end

    -- S199 fix round (F8): why the price paid was raised (nil without Disruptor),
    -- read now, at payment; the cast line says it when the spell resolves.
    local cost_note = Spells.disruptor_note(player_key, card_name, cost)
    -- S292 (ring F23): a Runefold Acquisition cast is priced 0 here (the door
    -- charged cost + 1 itself, Legacies._runefold_commit); what it paid, for
    -- the cancel line below. Taken at payment, this cast's own.
    local runefold_paid, paid_via = Spells.take_runefold_paid(player_key, card_name)

    -- S273: a cast whose walk is held in front of a committing slot
    -- (Phases.slot_commits_cast). S276 (owner ruling 2026-12-21): the counter
    -- window opens right after the payment, so the held walk is resumed only
    -- once the spell-played reactions and the counter window let the spell
    -- resolve (counter_done, below). `on_spell_played` fires here, at payment,
    -- for every cast (the spell IS played and paid -- before Spellbreaker and
    -- the counter window, docs/decisions.md): for a held cast it carries the
    -- answers given before the payment only (none, for Dilemma of Fate).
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

    -- Phase 2F: counter-spell window
    -- S72 S1: the frame is the per-cast record (charged / printed cost, healed).
    local frame = {
        type = "spell",
        source_id = card_name,
        context = Spells.cast_frame_context(player_key, card_name, cost, { cost_note = cost_note }),
    }
    ResolutionStack.push(frame)

    local sync_result = nil
    local fired = false
    -- S73: what the resolver was actually handed (see the payload below).
    local dispatched = nil
    -- Playtest fix (B): the cast line was said at dispatch (Spells.announce_cast); the resolved event skips it.
    local announced = false
    -- S73 F3 (owner ruling: the pre-resolution reload hole). The cast is PAID
    -- and its resolution has begun, so its tail record opens HERE -- before the
    -- counter window, the Spell Immunity walk and the resolver, every one of
    -- which can raise a prompt (a delegating resolver runs a whole nested cast;
    -- F2 opened it at dispatch for those only). A save at any of them reloads
    -- into a fresh VM where `post_resolved` is gone; Flow settles this record
    -- instead: the card to the discard, the echo still spent, the rest of the
    -- effect lost. `resolver_done` REUSES this one record (never a second), and
    -- `post_resolved` closes it first thing, so the live path moves the card
    -- once. Opened after `on_spell_played` on purpose: a handler throwing there
    -- (bare Events.fire) unwinds out of the cast before any tail exists.
    local early_tail = Spells.open_cast_tail({
        player_key = player_key,
        card_name = card_name,
        from_hand = true,
        pile = "discard",
        pile_owner = player_key,
        source = "spell_played",
    })
    -- S138 (owner ruling, round 7 U-13): the resolving spell is not in the
    -- hand -- out of it from here until `post_resolved` puts it on the discard.
    Spells.hold_cast_card(early_tail)
    -- S278 review L12 (words only): the armed `reversion` records for this card and seat, counted as this cast's
    -- counter window opens; a cancel names Reversion only when that window armed one more (a second copy cancelled
    -- by another counter in the same activation does not)
    local function reversions_of_this_card()
        local n = 0
        for _, rec in ipairs(State.activation_spell_effects or {}) do
            local d = type(rec) == "table" and rec.kind == "reversion" and rec.data or nil
            if d and d.card_name == card_name and d.owner == player_key then
                n = n + 1
            end
        end
        return n
    end
    local reversions_before = nil
    local function finish(spell_cancelled)
        -- The post-resolve tail (pop ResolutionStack → on_spell_resolved →
        -- discard card → on_card_discarded → caller callback) MUST NOT run while
        -- a deferred Persist / Protection prompt is still pending mid-damage, or
        -- the caster's UI re-prompt stomps the single-slot State.pending_decision
        -- (the S17 soft-lock). A damage resolver that suspends on such a prompt
        -- returns true (async) and calls resolver_done itself from its final
        -- on_complete. Sync resolvers (the ~52 non-damage effects, plus damage
        -- resolvers when no prompt actually pends) return nil and the dispatcher
        -- runs the tail. tail_fired makes any double call harmless.
        local tail_fired = false
        local function resolver_done()
            if tail_fired then
                return
            end
            tail_fired = true
            ResolutionStack.pop()

            -- Everything downstream of on_spell_resolved: hand → discard,
            -- on_card_discarded (which Bridge listens on to move the physical
            -- card, bridge.lua:3458), and the caller's callback — whose own
            -- tail ends in Phases._prompt_action (phases.lua:1546).
            --
            -- One-shot: this is a tail reached from INSIDE the drain's pcall
            -- whenever a reaction resolves inline, so a throw downstream is
            -- swallowed and re-advances the drain (G7). drain_continuations'
            -- `done_ran` already latches the terminal; this guard is the local
            -- restatement the codebase keeps at every such site (phases.lua's
            -- `tail_ran`, combat.lua's `applied`), and it also covers the
            -- discard running twice if this function is ever reached by
            -- another route.
            local post_ran = false
            -- S73 fix round: the plain-data record of THIS terminal
            -- (Spells.open_cast_tail -- a reload in between settles it instead
            -- of losing it). It is `early_tail`, open since the cast was paid
            -- (S73 F3); set just before the drain fires.
            local tail = nil
            local function post_resolved()
                if post_ran then
                    return
                end
                post_ran = true
                Spells.close_cast_tail(tail)
                -- S179 / S180: a dragged unit model the resolver did not
                -- claim (countered, voided, refused) goes back to its tray.
                Spells.settle_unit_handoff(player_key, card_name)

                -- Move card from hand to discard (S138: a held card is already
                -- out of the hand -- Spells.take_cast_card).
                Spells.take_cast_card(tail, player_key, card_name)
                table.insert(State.players[player_key].discard, card_name)
                Events.fire("on_card_discarded", {
                    player_key = player_key,
                    card_name = card_name,
                    source = "spell_played",
                    -- S236 (owner's ruling): a cancelled spell's card is discarded (Cursed Resolve pays)
                    cancelled = spell_cancelled and true or nil,
                })
                -- S318 (triage7 M26): a Reversion-cancelled card leaves the discard again at once
                if spell_cancelled then
                    Spells.hold_reverted_card(card_name)
                end

                -- `cancelled` is ADDITIVE (S28 Stage E fix round). A countered
                -- cast has always reported `valid = true` -- it WAS legally
                -- played, the echo WAS spent -- so every existing caller keeps
                -- reading exactly the field it read before. What it could not
                -- do until now is tell "resolved" from "countered", which the
                -- `on_spell_resolved` payload three lines below has carried all
                -- along. Legacies.play_runefold_spell needs it to honour
                -- "after resolving its effects, banish that spell": a countered
                -- spell resolves none of them, so it must not be banished.
                sync_result = { valid = true, cancelled = spell_cancelled and true or false }
                -- S223: a cancelled card is in its caster's discard now -- Expropriate's replay may take it from there
                -- (Spells.after_cancel_here: a nested cast's door runs the step once the card is home instead).
                if spell_cancelled and Spells.after_cancel_here(player_key, card_name) then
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

            -- S24 Stage 8 fix: on_spell_resolved used to fire BARE, so a
            -- handler raising a player prompt (Dreadful Command,
            -- legacies.lua:2061) had it clobbered on the next statement by the
            -- spell tail's re-prompt — the same measured failure as
            -- on_damage_prevented (combat.lua). fire_async seeds
            -- `continuations` and drains before the tail, so that handler's
            -- existing G2 `run(done)` shape now sequences correctly.
            --
            -- SCOPE, MEASURED: this emitter serves Dreadful Command. Warding
            -- Insight (Legacies._register_warding_insight, legacies.lua ~2707)
            -- also listens on on_spell_resolved but can never reach THIS
            -- emitter: every effect in its trigger set (`_PREVENTION_EFFECTS`,
            -- legacies.lua ~1565) has a `_swift_resolvers` entry, and
            -- SpellsSwift reassigns `Spells.play_spell` (spells_swift.lua
            -- ~3234) to divert exactly those into its own path. Pinned by
            -- spec/effects/spells_spec.lua ~5881 ("cannot serve Warding
            -- Insight: every prevention effect is a swift"), which fails the day
            -- a prevention effect becomes a channel.
            --
            -- ⚠️ THIS PARAGRAPH USED TO SAY THE TWO SWIFT EMITTERS WERE "STILL
            -- BARE AND NEED THE SAME ONE-LINE CHANGE". They are not, and have
            -- not been for several sessions: BOTH are `Events.fire_async` with
            -- their own `post_resolved` tail, exactly like this one --
            -- spells_swift.lua ~2147 (the reactive window's `close_out`) and
            -- ~3334 (the proactive swift's). So Warding Insight sequences
            -- correctly on the path it can actually reach, and there is no
            -- outstanding work here. (S43 fix round 3; the old line numbers were
            -- stale too, and are corrected above.)
            --
            -- What makes the deferral work is the same drain shape everywhere:
            -- a handler pushes a `run(done)` onto `data.continuations`, and the
            -- drain calls its `after_fn` -- the tail being deferred -- ONLY on
            -- the terminal branch (`index > #continuations`), never beside an
            -- entry. Each entry advances by calling the `done` it is handed, and
            -- on a throw the drain advances for it exactly once. Compare
            -- actions.lua ~2248, the granted-actions drain, which is the same
            -- three lines.
            --
            -- Consequence for the caller: a deferring handler means
            -- `sync_result` is still nil when play_spell returns, i.e. the
            -- documented "nil when suspended" branch. That branch already
            -- existed for the counter-spell window and the Spell Immunity
            -- walk, so no caller contract changes — but it can now be taken by
            -- a spell that has neither.
            --
            -- Seeded unconditionally (no `async_ok` twin, unlike apply_damage):
            -- this emitter always owns a tail to defer — `post_resolved` above
            -- is its own code, not an optional caller callback.
            --
            -- S72 S3: `spell_cost` (PRINTED, ruling E1) and `healed_ids` (the
            -- allies that recovered health from THIS cast) ride on the payload,
            -- read off this cast's own frame -- the one it pushed, not whatever
            -- the pop happened to return.
            --
            -- S73 (the replay seam): `effect` (the resolver key), the targets
            -- EXACTLY as handed to the resolver -- after the Spell Immunity
            -- gate; {} when nothing was dispatched (countered, an anchor void,
            -- no resolver) -- `trigger_context` (nil: a channel answers no
            -- trigger) and `affected`, this cast's per-unit damage / heal record.
            --
            -- ⚠️ `cancelled` HERE MEANS COUNTERED ONLY (S73 fix round, owner
            -- ruling: the meaning is kept). A cast voided by Spell Immunity
            -- reports `cancelled = false` with `dispatched_targets = {}` and an
            -- empty `affected`; a listener that must also skip a void reads
            -- those (Mystic Reverberation does). The REACTIVE emitter
            -- (spells_swift.lua) differs: there it is countered OR voided.
            tail = early_tail
            Events.fire_async("on_spell_resolved", {
                player_key = player_key,
                card_name = card_name,
                card_type = card.card_type,
                targets = targets,
                cancelled = spell_cancelled,
                spell_cost = frame.context.printed_cost,
                healed_ids = Spells.healed_ids_of(frame),
                effect = def and def.effect or nil,
                dispatched_targets = dispatched or {},
                trigger_context = nil,
                announced = announced or nil,
                affected = Spells.affected_of(frame),
                cost_note = frame.context.cost_note,
            }, post_resolved)
        end

        -- Resolve effect (unless countered)
        if spell_cancelled then
            -- S113: the cast is spent and does nothing -- say so.
            if printToAll then
                -- S224 fix round (F5): a free cast (Expropriate's replay) spent no echo
                local paid = (tonumber(cost) or 0) > 0
                local spent = paid and "the card and its echo are spent"
                    or "the card is spent; it was played without spending echo"
                -- S292 (ring F23): a Runefold cast paid at its own door (cost + 1),
                -- so its price here is 0 but its echo IS spent.
                local rf_echo = "its echo is spent"
                if runefold_paid and runefold_paid > 0 then
                    paid = true
                    rf_echo = "its "
                        .. tostring(runefold_paid)
                        .. " echo (paid through "
                        .. tostring(paid_via or "Runefold Acquisition")
                        .. ") is spent"
                    if paid_via == nil or paid_via == "Runefold Acquisition" then
                        spent = "the card goes back to the discard pile, not banished; " .. rf_echo
                    else
                        -- S321 (T8-L-E1): Liastrum Transmuter paid its cut price at its own door
                        spent = "the card is spent; " .. rf_echo
                    end
                end
                -- S279 (faults7 #13): a Reversion cancel returns the card to its owner's hand at the end of the
                -- activation (its armed `reversion` record, effects/spells_swift.lua): not spent. Words only.
                if reversions_before and reversions_of_this_card() > reversions_before then
                    local seat = State.players[player_key]
                    spent = (paid and rf_echo or "it was played without spending echo")
                        .. "; Reversion returns the card to "
                        .. tostring((seat and seat.color) or player_key)
                        .. "'s hand at the end of this activation"
                end
                printToAll(
                    tostring(card_name) .. " is cancelled -- it does not resolve (" .. spent .. ").",
                    { r = 1, g = 0.8, b = 0.4 }
                )
            end
            resolver_done()
            return
        end
        if not def then
            printToAll("[Engine] No definition for spell: " .. card_name, "Orange")
            resolver_done()
            return
        end
        local resolver = _resolvers[def.effect]
        if not resolver then
            printToAll(
                "[Engine] No resolver for spell: " .. card_name .. " (effect: " .. tostring(def.effect) .. ")",
                "Orange"
            )
            resolver_done()
            return
        end

        local function dispatch(dispatch_targets)
            dispatched = _copy_targets(dispatch_targets)
            announced = Spells.announce_cast({
                player_key = player_key,
                card_name = card_name,
                targets = targets,
                dispatched_targets = dispatched,
                cost_note = frame.context.cost_note,
            })
            local is_async = resolver(def, dispatch_targets, player_key, resolver_done)
            if is_async ~= true then
                resolver_done()
            end
        end

        -- Spell Immunity (game_rules.md:530) is a RESOLUTION-time opt-out, not
        -- a targeting filter, so the gate sits here: after the counter-spell
        -- window (a countered spell must never prompt) and before the resolver
        -- ever runs. It is sequential — one prompt at a time on the single
        -- decision slot — and completes synchronously unless a target actually
        -- has the skill, so the sync return contract of play_spell is unchanged
        -- for every other cast.
        --
        -- S28 Stage F: the delegating stand-down, the chat line, the anchor
        -- void and the flat-list compaction all used to be written out here AND
        -- transcribed into Spell Recall (effects/skills.lua), which carried a
        -- "KEEP IN SYNC" comment to prove it. Both now call the one gate; the
        -- three shapes are documented at Spells.gate_channel_immunity.
        Spells.gate_channel_immunity(def, card_name, targets, dispatch, resolver_done)
    end

    -- S289 (December 2026 FAQ p25, FOR HATE'S SAKE: "Can I play and resolve For
    -- Hate's Sake before resolving the enemy Channel spell that triggered it?
    -- A: Yes."): an uncancelled CHANNEL, past its counter window, offers the
    -- caster's opponent the `enemy_channel` step (SpellsSwift.STEP_SWIFTS: For
    -- Hate's Sake only, while its Quicken holds) before it resolves. Nothing is
    -- offered (and the resolution goes on at once) for anything else.
    local function resolve_after_step()
        if card.card_type ~= "channel" or not (SpellsSwift and SpellsSwift.offer_step_swifts) then
            finish(false)
            return
        end
        SpellsSwift.offer_step_swifts({
            step = "enemy_channel",
            seats = { (player_key == "player1") and "player2" or "player1" },
            names = SpellsSwift.STEP_SWIFTS.enemy_channel,
            context = { card_name = card_name, caster = player_key },
            while_spell_resolves = true,
        }, function()
            finish(false)
        end)
    end

    local function counter_done(counter_result)
        if fired then
            return
        end
        fired = true
        local cancelled = counter_result and counter_result.cancelled or false
        -- S276 (owner ruling 2026-12-21): a held walk -- the opponent's choice of
        -- Dilemma of Fate, Mind Harvest's look at a hand, a look at the deck top,
        -- a die roll -- is asked only now, after the payment AND the counter
        -- window. A cancelled cast asks nobody, shows nothing and rolls nothing:
        -- its record is dropped and the cast settles as cancelled (cost spent).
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
                    resolve_after_step()
                end)
            then
                return
            end
        end
        if cancelled then
            finish(true)
            return
        end
        resolve_after_step()
    end

    local function open_counter_window()
        reversions_before = reversions_of_this_card()
        if SpellsSwift and SpellsSwift.check_timing_window then
            local counter_ctx = {
                player_key = player_key,
                card_name = card_name,
                card_type = card.card_type,
                -- S289 (December 2026 FAQ pp27-29, owner's ruling): no targets. "Can I play this spell after my
                -- opponent has declared the target for an effect of a spell? No." The counter window is about the
                -- spell, not its targets; nothing in it may read them (the bots, the agent's view, the prompt).
            }
            if callback then
                SpellsSwift.check_timing_window("spell_play", counter_ctx, counter_done)
            else
                local counter_result = SpellsSwift.check_timing_window("spell_play", counter_ctx)
                counter_done(counter_result)
            end
        else
            counter_done(nil)
        end
    end

    -- S206: the spell-played reactions (Spellbreaker) answer first; a cancel
    -- skips the counter window and settles the cast as a cancelled one.
    local function ask_reactions()
        Spells.spell_played_reactions({
            player_key = player_key,
            card_name = card_name,
            card_type = card.card_type,
            targets = targets,
            door = "channel",
            cost = cost,
            async = callback ~= nil,
        }, function(reaction)
            if reaction.cancelled then
                counter_done({ cancelled = true })
                return
            end
            open_counter_window()
        end)
    end

    -- S273 (rules 7.3, "Declare spell and spend echo" first) and S276 (owner
    -- ruling 2026-12-21): the order of a cast is payment -> on_spell_played ->
    -- the spell-played reactions (Spellbreaker) -> the counter window -> (not
    -- cancelled) a held walk's remaining slots (counter_done) -> Spell Immunity
    -- -> the resolver.
    ask_reactions()

    return sync_result
end

-- =========================================================
-- Activation-scoped cleanup
-- =========================================================

---Register the activation-end cleanup listener.
---Called once during module init (or after reset).
function Spells._register_cleanup()
    Events.on("on_activation_end", function()
        for _, source_id in ipairs(Spells._activation_effects) do
            Events.off(source_id)
        end
        Spells._activation_effects = {}
        -- S69 (D-23): the records go with their handlers. A Reversion record
        -- is normally gone already -- its own handler runs at priority 3 and
        -- drops itself -- and even were it still listed, Events.fire iterates
        -- a sorted COPY (events.lua), so this Events.off could not stop it
        -- running in this same pass.
        State.activation_spell_effects = {}

        -- S28 Stage F -- the ResolutionStack leak. Until now
        -- `ResolutionStack.reset()` had NO production caller at all, so a cast
        -- that stranded (a throw inside a suspended resolver, swallowed by
        -- State.resolve_decision's pcall) leaked its frame forever; ten of them
        -- and every reactive swift window is dead for the rest of the session.
        --
        -- The activation boundary is a SAFE place to clear because
        -- Actions.end_activation is only ever reached from the UI driver in
        -- phases.lua, never from inside a resolver -- so a frame still open here
        -- is stranded by definition. clear_stranded is loud and returns 0 on the
        -- normal path, so this is silent for every well-behaved activation.
        --
        -- Guarded because a handful of spec files require effects.spells without
        -- effects.resolution.
        if ResolutionStack and ResolutionStack.clear_stranded then
            ResolutionStack.clear_stranded("activation end")
        end
        -- S138 fix round: the same boundary for a HELD card (Spells.
        -- hold_cast_card) whose stranded cast no catch returned.
        Spells.release_held_cast_cards("activation end")
    end, {
        source_id = "spells_cleanup",
        priority = 4, -- cleanup priority
    })
end

-- Initialize cleanup listener
Spells._register_cleanup()

-- =========================================================
-- S69 (D-23): activation effects as State records
-- =========================================================
--
-- An activation-scoped spell effect is a record {kind, sid, data} in
-- State.activation_spell_effects (serialized) plus the handler(s) its builder
-- registers under `sid`, plus `sid` in Spells._activation_effects (so the
-- activation-end cleanup offs it). `data` is plain JSON-safe values only, and
-- every mutable latch lives in it. After a load the closures are gone and
-- Spells.rehydrate_activation_effects rebuilds them from the records.

---@param sid string
---@return boolean
local function _effect_sid_taken(sid)
    for _, r in ipairs(State.activation_spell_effects or {}) do
        if type(r) == "table" and r.sid == sid then
            return true
        end
    end
    for _, s in ipairs(Spells._activation_effects) do
        if s == sid then
            return true
        end
    end
    return Events._handlers_by_source[sid] ~= nil
end

---A source id no live record, VM-list entry or Events source uses. The FIRST
---record for a base keeps the pre-S69 id exactly (specs and in-TTS scenarios
---look handlers up by it); a duplicate -- two Wards of one amount on one ally,
---two Diehards, two Frailty casts, which all SHARED one id before S69 -- gets
---`<base>#2`, `#3`, ... Probing against the State list is what keeps a new arm
---from colliding with a rehydrated record after a reload, where any VM-local
---counter would restart at zero.
---@param base string
---@return string
function Spells._unique_effect_sid(base)
    if not _effect_sid_taken(base) then
        return base
    end
    local n = 2
    while _effect_sid_taken(base .. "#" .. n) do
        n = n + 1
    end
    return base .. "#" .. n
end

---The record `rec` stands for in State NOW. A handler must read and write its
---latches through this, not through the table it was built with: an undo
---(State.pop_undo) or a snapshot restore replaces State's list with a deep
---copy, and a write to the old table would never reach a save. Falls back to
---`rec` when State no longer lists it.
---@param rec table
---@return table
function Spells._live_effect_record(rec)
    for _, r in ipairs(State.activation_spell_effects or {}) do
        if type(r) == "table" and r.sid == rec.sid then
            return r
        end
    end
    return rec
end

---@param sid string
local function _forget_sid(sid)
    for i = #Spells._activation_effects, 1, -1 do
        if Spells._activation_effects[i] == sid then
            table.remove(Spells._activation_effects, i)
        end
    end
end

---Tear one effect down: its handlers, its record, its VM-list entry. The
---one-shots (Ward / Shield, Resonant Guard, Reversion) call this from their
---own handler when they fire.
---@param sid string
function Spells.drop_activation_effect(sid)
    Events.off(sid)
    local list = State.activation_spell_effects or {}
    for i = #list, 1, -1 do
        if type(list[i]) == "table" and list[i].sid == sid then
            table.remove(list, i)
        end
    end
    _forget_sid(sid)
end

---S318 (triage7 M26): Reversion -- "Instead of placing that spell in the discard pile, return it to its owner's hand
---at the end of the activation." A cast door calls this right after it settled a CANCELLED card in a discard pile
---(the pile is where every reader expects the card for the moment, and on_card_discarded has fired as before, so
---Cursed Resolve and the physical mover see no change). When an armed `reversion` record names this card and has
---not taken its card yet, the copy is taken back OUT of the owner's discard (the newest copy of that name) and the
---record marks it `held`: from now until the activation ends the card is in no pile, so Runefold, Resonant Guard's X,
---Spell Recall and every other reader of the discard no longer see it. The record's return puts it in the hand.
---Never throws; false when nothing was held.
---@param card_name string
---@return boolean held
function Spells.hold_reverted_card(card_name)
    local ok, held = pcall(function()
        for _, rec in ipairs(State.activation_spell_effects or {}) do
            local d = type(rec) == "table" and rec.kind == "reversion" and type(rec.data) == "table" and rec.data or nil
            if d and d.card_name == card_name and not d.held then
                local p = State.players[d.owner]
                local pile = p and p.discard
                if type(pile) == "table" then
                    for i = #pile, 1, -1 do
                        if pile[i] == card_name then
                            table.remove(pile, i)
                            d.held = true
                            return true
                        end
                    end
                end
            end
        end
        return false
    end)
    return ok and held == true
end

---@param msg string
local function _warn(msg)
    if printToAll then
        printToAll("[Spells] " .. msg, { r = 1, g = 0.6, b = 0.3 })
    end
end

---Arm an activation-scoped spell effect: record it in State, register its
---handler(s) through `Spells._effect_builders[kind]`, and list its sid for the
---activation-end cleanup. NEVER THROWS: an unknown kind, or a builder that
---throws, prints a `[Spells]` warning, leaves nothing behind and returns nil.
---@param kind string a key of Spells._effect_builders
---@param data table plain JSON-safe values; `data.target_id`, when set, is the
---  unit whose disappearance drops the record at rehydrate
---@return table|nil rec {kind, sid, data}
function Spells.arm_activation_effect(kind, data)
    local builder = Spells._effect_builders[kind]
    if type(builder) ~= "function" then
        _warn("unknown activation effect kind " .. tostring(kind) .. " -- not armed")
        return nil
    end
    if type(data) ~= "table" then
        data = {}
    end
    if type(State.activation_spell_effects) ~= "table" then
        State.activation_spell_effects = {}
    end
    local base_fn = Spells._effect_base_sid[kind]
    local base = base_fn and base_fn(data) or ("spell_fx:" .. kind .. ":" .. tostring(data.target_id))
    local rec = { kind = kind, sid = Spells._unique_effect_sid(base), data = data }
    table.insert(State.activation_spell_effects, rec)
    local ok, err = pcall(builder, rec)
    if not ok then
        Spells.drop_activation_effect(rec.sid)
        _warn("arming " .. tostring(kind) .. " failed: " .. tostring(err))
        return nil
    end
    table.insert(Spells._activation_effects, rec.sid)
    return rec
end

---Run `Spells._effect_abandon[rec.kind]`, if any, for a record a rehydrate
---DROPS (no live activation, or its target gone) -- the hook for an effect
---whose teardown is more than its handlers (S3: Soul Tethering's granted
---skill copy lives in the serialized unit.skills and must be ungranted).
---Protected; a throw is a `[Spells]` warning.
---@param rec table
local function _abandon(rec)
    local fn = Spells._effect_abandon[rec.kind]
    if type(fn) ~= "function" then
        return
    end
    local ok, err = pcall(fn, rec)
    if not ok then
        _warn("abandoning activation effect " .. tostring(rec.sid) .. " failed: " .. tostring(err))
    end
end

---Drop EVERY activation-scoped record: per record, its handlers off, its
---VM-list entry forgotten and `Spells._effect_abandon[kind]` run (Reversion
---returns its card, Soul Tethering ungrants its copy); then the State list is
---emptied. The records-only half of the on_activation_end cleanup.
---
---Two callers (S69 ADJ-7):
---  * `Spells.rehydrate_activation_effects` with no live activation (a save
---    taken in the gap between activations);
---  * `State.end_activation_if_active` -- an activation that ends WITHOUT
---    on_activation_end (a defeat tail, return-to-hand, unravel), which used to
---    leave every record live into the next activation. Also Last Wail's
---    `finish()` when the parent died during the sub-activation.
---
---Deliberately NOT the whole on_activation_end cleanup (`_register_cleanup`):
---that also runs `ResolutionStack.clear_stranded`, safe only because
---Actions.end_activation is never reached from inside a resolver, whereas
---`State.end_activation_if_active` IS (the return-to-hand resolvers, the
---combat defeat tails). Non-record VM-list entries (Entrap's restore source)
---are left for that cleanup, exactly as before.
---
---NEVER THROWS: a non-table list is replaced, a malformed record is skipped,
---and `_abandon` is protected.
function Spells.abandon_activation_effects()
    local list = State.activation_spell_effects
    if type(list) == "table" then
        for _, rec in ipairs(list) do
            if type(rec) == "table" and type(rec.sid) == "string" then
                Events.off(rec.sid)
                _forget_sid(rec.sid)
                _abandon(rec)
            end
        end
    end
    State.activation_spell_effects = {}
end

---Rebuild the handlers of State.activation_spell_effects after a load (S3:
---Flow.settle_logical calls this; the closures did not survive the VM).
---  * No live activation (`State.current_activation` nil): nothing can still
---    be "during this activation" -- Spells.abandon_activation_effects, the
---    same records-only teardown the live no-on_activation_end routes run.
---  * Per record, in order: a record whose `data.target_id` unit is gone is
---    dropped (dropped records run `Spells._effect_abandon[kind]`, if set);
---    otherwise its sid is cleared from Events, its builder re-run,
---    and the sid listed once in Spells._activation_effects.
---Idempotent (a second call leaves one handler set per record). NEVER THROWS:
---a malformed record, an unknown kind or a throwing builder drops THAT record
---with a `[Spells]` warning.
function Spells.rehydrate_activation_effects()
    local list = State.activation_spell_effects
    if type(list) ~= "table" then
        State.activation_spell_effects = {}
        return
    end
    if State.current_activation == nil then
        Spells.abandon_activation_effects()
        return
    end
    local kept = {}
    for _, rec in ipairs(list) do
        local sid = type(rec) == "table" and rec.sid or nil
        local ok, err = pcall(function()
            if type(sid) ~= "string" or type(rec.data) ~= "table" then
                error("malformed record")
            end
            local builder = Spells._effect_builders[rec.kind]
            if type(builder) ~= "function" then
                error("unknown kind " .. tostring(rec.kind))
            end
            Events.off(sid)
            _forget_sid(sid)
            local tid = rec.data.target_id
            if tid ~= nil and not State.units[tid] then
                _abandon(rec)
                return -- the target left the table: dropped
            end
            table.insert(kept, rec)
            builder(rec)
            table.insert(Spells._activation_effects, sid)
        end)
        if not ok then
            if type(sid) == "string" then
                Events.off(sid)
                _forget_sid(sid)
            end
            for i = #kept, 1, -1 do
                if kept[i] == rec then
                    table.remove(kept, i)
                end
            end
            _warn("rehydrating activation effect " .. tostring(sid) .. " failed: " .. tostring(err))
        end
    end
    State.activation_spell_effects = kept
end

---Register quicken tracking: set unit_discarded_this_activation on card/unit discard events.
function Spells._register_quicken_tracking()
    Events.on("on_card_discarded", function(data)
        if not State.current_activation then
            return
        end
        local card = CARD_DB and CARD_DB[data.card_name]
        if card and (card.card_type == "unit" or card.card_type == "seeker") then
            State.current_activation.unit_discarded_this_activation = true
        end
    end, {
        source_id = "spells_quicken_discard",
        priority = 1,
    })
    Events.on("on_unit_defeated", function(data)
        -- S220: an Everlasting Heart carrier's card goes to its owner's hand: no
        -- unit card entered a discard pile.
        if type(data) == "table" and data.returns_to_hand then
            return
        end
        if State.current_activation then
            State.current_activation.unit_discarded_this_activation = true
        end
    end, {
        source_id = "spells_quicken_defeat",
        priority = 1,
    })
end

Spells._register_quicken_tracking()

--- What each Quicken condition reads as in the cast line (Spells.quicken_holds has the conditions).
Spells.QUICKEN_REASON = {
    unit_entered_discard = "a unit card entered a discard pile this activation",
    ally_defeated = "an ally was defeated this activation",
    opponent_channel_played = "an opponent played a channel this activation",
}

---The cast line's note for a card played by its Quicken: " (Quicken: <what happened>)" when `card_name` has a
---Quicken condition that holds for `player_key` and the activation is another seat's; "" otherwise (in the
---caster's own activation the card needs no Quicken to be played).
---@param player_key string|nil
---@param card_name string|nil
---@return string
function Spells.quicken_cast_note(player_key, card_name)
    local act = State.current_activation
    local def = Spells.DEFINITIONS and Spells.DEFINITIONS[card_name]
    if type(act) ~= "table" or type(def) ~= "table" or type(def.quicken) ~= "table" then
        return ""
    end
    -- whose activation it is: the active seat (an activation record carries no seat of its own)
    local active = State.active_player
    if not player_key or active == nil or active == player_key then
        return ""
    end
    local reason = Spells.QUICKEN_REASON[def.quicken.condition]
    if not reason or not Spells.quicken_holds(player_key, def) then
        return ""
    end
    return " (Quicken: " .. reason .. ")"
end

---S193 (online test 2026-12-05, item 6.6): the public chat line for a resolved
---spell -- "<Seat> casts <card> on <unit>[, <unit>]." or "<Seat> casts <card>."
---(Healing Light left no line at all, R35.)
---
---It names the spell (played, so public) and only the UNIT targets (on the
---board, so public), de-duplicated in order. A string target that is not a unit
---id is a CARD NAME -- picked out of a hand or a deck (Mind Harvest, the
---tutors) -- and may still be hidden, so it is never printed; positions are not
---named either. Skipped: a countered cast (the cast door prints its own "is
---cancelled" line) and a REACTIVE swift, which keeps its own wording
---(spells_swift.lua: the counter line and Retribution's line; the damage wards
---are read off the damage). Bids are not spells and never fire this event.
---A cast every unit target ignored (Spell Immunity voided it) reads
---"<Seat> casts <card> (no effect)." -- see NIT-4 in the body.
---@param data table|nil on_spell_resolved payload
---@return string|nil line the line, or nil when nothing is said
function Spells.cast_line(data)
    if type(data) ~= "table" or data.cancelled == true or data.reactive == true then
        return nil
    end
    if type(data.card_name) ~= "string" or data.card_name == "" then
        return nil
    end
    local seat = (Bridge and Bridge.seat_word and Bridge.seat_word(data.player_key)) or tostring(data.player_key)
    ---The unit targets of `list`, by card name, de-duplicated in order.
    local function unit_names(list)
        local names, seen = {}, {}
        if type(list) == "table" then
            for _, t in ipairs(list) do
                local unit = type(t) == "string" and State.units and State.units[t]
                if unit and not seen[t] then
                    seen[t] = true
                    names[#names + 1] = tostring(unit.card_name or t)
                end
            end
        end
        return names
    end
    -- S193 review NIT-4: `dispatched_targets` is what the resolver was handed.
    -- The targets are read only when the payload has NO dispatched list (an
    -- older emitter); an EMPTY one means nothing was dispatched -- every unit
    -- target ignored the spell (Spell Immunity), or there was no resolver --
    -- and the cast is said to have had no effect rather than naming units it
    -- never touched.
    -- S199 fix round (F8): the price paid, when Disruptor raised it (the note
    -- the cast door read at payment: Spells.disruptor_note).
    local paid = (type(data.cost_note) == "string" and data.cost_note ~= "") and (" (" .. data.cost_note .. ")") or ""
    -- Owner, 2026-12-03: a channel cast in the other seat's activation read as a rule fault. It is legal by the
    -- card's Quicken, so the line says which condition held (the reason goes before the price).
    paid = Spells.quicken_cast_note(data.player_key, data.card_name) .. paid
    local dispatched = data.dispatched_targets
    local names
    if type(dispatched) == "table" then
        names = unit_names(dispatched)
        if #names == 0 and #unit_names(data.targets) > 0 then
            return seat .. " casts " .. data.card_name .. " (no effect)" .. paid .. "."
        end
    else
        names = unit_names(data.targets)
    end
    if #names == 0 then
        return seat .. " casts " .. data.card_name .. paid .. "."
    end
    return seat .. " casts " .. data.card_name .. " on " .. table.concat(names, ", ") .. paid .. "."
end

---Subscribe the cast line (module load, and again from Spells.reset).
---Playtest fix (B): say a cast's line as its effect begins -- before any line its resolver prints ("[Chimer
---Improvement] ... gains Resistance 2" used to come before "Red casts Chimer Improvement on ..."). The channel door
---and the proactive swift door call it at dispatch (after the counter window and the Spell Immunity gate, with the
---targets as dispatched) and mark their resolved event `announced`, which the resolved-time printer then skips. A
---cast that never dispatches (countered, voided) keeps its line at resolution, as before. Never throws.
---@param data table { player_key, card_name, targets, dispatched_targets, cost_note }
---@return boolean said
function Spells.announce_cast(data)
    local ok, line = pcall(Spells.cast_line, data)
    if ok and line and printToAll then
        pcall(printToAll, line, { r = 0.75, g = 0.85, b = 1 })
        return true
    end
    return false
end

---S276 fix round (A-S1, A-S2): a HELD cast (Phases.slot_commits_cast) fires `on_spell_played` at its payment, before
---the counter window, with only the answers given before the payment (none, for Dilemma of Fate). Once its held
---slots are answered -- not countered, right before it resolves -- the door fires `on_spell_targets_declared` with
---the full answers, so the readers that name a cast's targets or its die (the game log, the cue glow, the agent
---mirror's lines, Chaotic Bargain's die tail) get them. Fired once per held cast and never for any other cast, so a
---non-held cast has no second line and a countered cast has only its payment-time one. pcall'd: the cast is paid and
---its tail is open, so a throwing listener must not strand it.
---@param data table { player_key, card_name, card_type, targets, reactive? }
function Spells.fire_targets_declared(data)
    -- The option the OTHER seat chose for the cast (Dilemma of Fate's "heal" / "damage": a mode slot with
    -- `answered_by = "opponent"`), public once chosen: `data.option`, for the lines that name the targets.
    pcall(function()
        local def = Spells.DEFINITIONS[data.card_name]
        local n = 0
        for _, slot in ipairs((def and def.target_slots) or {}) do
            n = n + 1
            if slot.kind == "mode" and slot.answered_by == "opponent" then
                local v = type(data.targets) == "table" and data.targets[n]
                if type(v) == "string" and v ~= "" then
                    data.option = v
                end
                return
            end
        end
    end)
    local ok, err = pcall(Events.fire, "on_spell_targets_declared", data)
    if not ok and printToAll then
        printToAll("[Engine] on_spell_targets_declared failed: " .. tostring(err), { r = 1, g = 0.4, b = 0.4 })
    end
end

function Spells._register_cast_line()
    Events.on("on_spell_resolved", function(data)
        if type(data) == "table" and data.announced == true then
            return
        end
        local ok, line = pcall(Spells.cast_line, data)
        if ok and line and printToAll then
            pcall(printToAll, line, { r = 0.75, g = 0.85, b = 1 })
        end
    end, {
        source_id = "spells_cast_line",
        priority = 1,
    })
end

Spells._register_cast_line()

-- =========================================================
-- Target validation helpers
-- =========================================================

---Check if a target is valid for a spell definition's target_filter.
---@param target_id string
---@param player_key string The spell caster's player key
---@param def table Spell definition
---@return boolean
function Spells.is_valid_target(target_id, player_key, def)
    local unit = State.units[target_id]
    if not unit then
        return false
    end

    local filter = def.target_filter
    if not filter or filter == "any_unit" then
        return true
    end

    if filter == "enemies" then
        return unit.owner ~= player_key
    elseif filter == "allies" then
        return unit.owner == player_key
    elseif filter == "owned_allies" then
        -- S121: July 2026 FAQ p20 ENTRAP THE MIND: "Does the enemy become an
        -- ally I own while I control it? A: No, just an ally."
        return unit.owner == player_key
            and (unit._entrapped_true_owner == nil or unit._entrapped_true_owner == player_key)
    end

    return true
end

---Check if a target passes the rank_filter.
---@param target_id string
---@param def table Spell definition
---@return boolean
function Spells.passes_rank_filter(target_id, def)
    if not def.rank_filter then
        return true
    end
    local unit = State.units[target_id]
    if not unit then
        return false
    end
    local card = CARD_DB and CARD_DB[unit.card_name]
    if not card then
        return false
    end
    return card.rank == def.rank_filter
end

---Check if a target passes the faction_filter.
---
---The filter value is matched as an exact FACTION or as a SUBTYPE — never as
---a substring. There is exactly one def in the codebase using faction_filter:
---Mend the Dead (spells.lua:72), and its value "Fallen" is a **subtype**, not
---a faction. The old substring arm
---(`string.find(card.faction, def.faction_filter)`) existed solely to make
---that one subtype-shaped filter accidentally work, and it worked wrongly: it
---matched the faction "Legion of the Fallen", selecting all 36 Legion cards
---instead of the 10 carrying the Fallen subtype. No real faction is a
---substring of another ("Legion of the Fallen", "Conclave of the Spheres",
---"Order of the Shattered Throne", "Primal Blood"), so the arm bought nothing
---legitimate — do not re-add it. Subtype tests go through
---EffectRegistry.card_has_subtype (G5); a future real faction filter matches
---exactly.
---@param target_id string
---@param def table Spell definition
---@return boolean
function Spells.passes_faction_filter(target_id, def)
    if not def.faction_filter then
        return true
    end
    local unit = State.units[target_id]
    if not unit then
        return false
    end
    local card = CARD_DB and CARD_DB[unit.card_name]
    if not card then
        return false
    end
    return card.faction == def.faction_filter or EffectRegistry.card_has_subtype(card, def.faction_filter)
end

-- =========================================================
-- Spell Immunity (Phase 2E-3; rebuilt asynchronous 2026-08-06)
-- =========================================================

---THE THREE SHAPES A `targets` ARRAY CAN HAVE
---
---The Spell Immunity walk in `Spells.play_spell` treats a spell's `targets`
---one of three ways, and picking the wrong one is a live defect every time.
---When you classify a NEW resolver, ask the questions in this order:
---
---1. Does the resolver hand some slice of `targets` to a NESTED
---   `Spells.play_spell`? -> `Spells.DELEGATING_TARGET_EFFECTS` (below).
---   The nested cast runs this very gate itself, so the outer walk must not
---   run at all.
---2. Otherwise, does it read `targets[2..]`, or use `targets[1]` as anything
---   other than a victim? -> `Spells.ANCHOR_TARGET_EFFECTS` (here).
---   All-or-nothing: one ignore voids the whole resolver.
---3. Otherwise it is a flat victim list -> neither registry. The walk drops
---   just the ignoring units and hands the rest over.
---
---Anchor and delegating are mutually exclusive; a delegating effect filed as
---an anchor aborts wholesale on an ignore that its nested cast was already
---handling correctly (the pre-2026-08-06 `rippling_potential` bug).
---
---Effects whose `targets` array is an ORDERED CONTRACT rather than a flat
---list of victims: each slot carries a distinct meaning (reference point,
---destination, card name, mode string, discard owner). Two independent
---reasons force the same all-or-nothing handling:
---
---1. RULES. game_rules.md:530 — a unit that ignores a spell ignores the
---   ENTIRE effect, "including being a reference point", and :537 is
---   explicit: "Corpse Explosion: if the chosen unit ignores the spell,
---   neither the AoE damage nor the defeat occurs." Dropping the anchor out
---   of the array is NOT the same as ignoring the spell.
---2. MECHANICS. Removing element i shifts every later element down one, so a
---   filtered array is silently re-read against the wrong contract —
---   pact_of_demise would take its enemy as the sacrificed ally.
---
---So for these effects the immunity walk is all-or-nothing: if ANY target
---ignores, the resolver never runs (the spell is still CAST — echo is spent,
---the card discards, on_spell_resolved fires). If nobody ignores, the
---ORIGINAL targets array is dispatched untouched.
---
---Every other effect takes a flat victim list, where dropping just the
---ignoring unit is exactly right (Twin Flames still burns its second target).
---Audited resolver-by-resolver 2026-08-06 over spells.lua:700-2540; the key
---is "does this resolver read targets[2..3], or use targets[1] as anything
---other than a victim". Slots that are never unit ids (card names, mode
---strings, positions) can never raise a prompt in the first place — they are
---listed for the reader, and cost nothing.
---@type table<string, boolean>
---S126: effects whose targets are POSITIONAL but whose clauses are separate,
---so a unit that ignores the spell drops out of its own clause only: its slot
---is blanked to "" (Spells.gate_channel_immunity) and the resolver skips a
---blank. July 2026 FAQ p37, SPELL IMMUNITY + RAVENOUS SWARM: "If the ally with
---the Spell Immunity ability decides to ignore the spell (to not suffer 2
---damage), will the spell still resolve its effect and deal 4 damage to the
---enemy unit? A: Yes."
---@type table<string, boolean>
Spells.SLOTWISE_TARGET_EFFECTS = {
    ravenous_swarm = true, -- [1] enemy (4 dmg), [2] ally (2 dmg)
}

Spells.ANCHOR_TARGET_EFFECTS = {
    -- targets[1] is a reference point, not a victim
    corpse_explosion = true, -- [1] anchor ally: splash centre, then defeated (game_rules.md:537)
    heartstab_blast = true, -- [1] anchor ally: "nearby" centre + push origin; takes no damage itself
    trample_through = true, -- [1] ally mover (path origin), [2] destination
    telekinesis = true, -- [1] unit moved, [2] destination position
    -- positional pairs/triples: filtering any slot shifts the rest
    trial_of_stone = true, -- [1] ally attacker, [2] defender
    rebounding_throw = true, -- [1] ally attacker, [2] victim, [3] attachment name
    amblis_transposition = true, -- [1] unit A, [2] unit B (swap)
    shatter = true, -- [1] victim, [2] item name
    pact_of_demise = true, -- [1] sacrificed ally, [2] enemy
    -- S126: ravenous_swarm LEFT this table for Spells.SLOTWISE_TARGET_EFFECTS
    -- (below): an ignoring unit blanks ITS slot only (FAQ p37).
    -- [2] is absent only when the board held no legal enemy (the def's slot is
    -- optional AND mandatory: it skips on an empty scan, and compels once
    -- raised -- ADJ-1). A scripted "" is tolerated exactly like an absent [2].
    choice_of_brutality = true, -- [1] kept card name (validated vs re-peek), [2] enemy (may be absent)
    decree_of_valcaris = true, -- [1] ally, [2] replacement card
    -- S209: [2] is "" when the optional slot was declined (no deploy).
    triumph_over_weakness = true, -- [1] ally defeated, [2] replacement card or ""
    -- S35 Stage C: "" at [2]/[3] is a SKIPPED optional slot's placeholder
    -- (decline_skips + skip_value = ""), which is what keeps [3] meaning the
    -- Spirit when [2] is declined. [3] must be a Spirit unit/seeker; the
    -- resolver refuses anything else by name (deploy clause only).
    deadly_bargain = true, -- [1] ally, [2] discard-return name or "", [3] Spirit name or ""
    answer_the_call = true, -- [1] card name, [2] ally, [3] position
    -- S31 ruling 1 cut Barter's third slot; [1] is still a card NAME, so the
    -- only entry the walk can prompt about is the ally, and voiding on its
    -- ignore is the same all-or-nothing this table is for.
    barter = true, -- [1] item name, [2] ally
    call_to_arms = true, -- [1] mode string, [2] ally
    -- S35 Stage C: reads reordered OWNER-FIRST to match the def's mode-led
    -- slot order (owner fixed before names enumerate).
    consume_carcass = true, -- [1] discard owner (player key), [2] card name, [3] ally
    -- S35 Stage C: [1] a die value, [2] a card name -- neither is ever a
    -- unit id, so this filing is inert armor like choice_of_brutality's
    -- card-name half: listed for the reader and for the multi-slot
    -- classification fence, and costs nothing.
    --
    -- S35 fix round (ADJ-8): [2] is ABSENT whenever the slot skipped (even
    -- roll fn-skip OR empty-window optional skip) -- the slot has no
    -- skip_value, so BOTH skip paths contribute NOTHING. "" only ever
    -- arrives from scripted arrays, which the resolver tolerates like nil.
    chaotic_bargain = true, -- [1] die value (number), [2] discard name, absent when the slot skipped
    -- S33 Stage I: [1] the ally saved, [2] the ally defeated instead, [3] the
    -- engine-filled pre-damage health. An immunity compaction that dropped [1]
    -- would slide the SACRIFICE into the saved slot and a bare number into the
    -- sacrifice slot -- the pact_of_demise failure exactly, with a number in it.
    -- All-or-nothing is also the right ruling on its own terms: a card that
    -- trades one ally's life for another's must not half-happen.
    price_of_devotion = true, -- [1] saved ally, [2] sacrificed ally, [3] pre-damage health
    -- S35 Stage D2: def-driven now. [1] a caster-hand unit/seeker name
    -- (affordability-filtered at the picker, re-checked by the resolver),
    -- [2] the free-position destination {x, y, z}. Neither is ever a unit
    -- id, so the filing is inert armor like chaotic_bargain's.
    dimension_breach = true, -- [1] card name, [2] position
    -- S35 Stage D2: def-driven now. [1] an opponent-hand unit/seeker name,
    -- OR "" -- the no-steal placeholder (decline_skips + skip_value: a
    -- decline, or an empty/no-unit revealed window), on which the resolver
    -- steals nothing and the cast still resolves at full charge; [2] the
    -- opponent-chosen free-position destination, ABSENT on the "" path (the
    -- slot fn-skips), and type-guarded to the deploy default on garbage.
    mind_harvest = true, -- [1] card name or "", [2] position or absent
    -- NOT here: rippling_potential. It looks like an anchor ([1..3] are card
    -- names) but its tail targets go to a nested cast -- see
    -- Spells.DELEGATING_TARGET_EFFECTS.
    --
    -- NOT here either, correctly (S35 Stage C reader lines): the SINGLE-SLOT
    -- migrations are out of the multi-slot fence's scope -- one answer cannot
    -- be shifted by a compaction, and none of them is a unit id:
    --   * hunters_sense -- [1] the kept card name, validated vs the
    --     resolver's own re-peek before any removal;
    --   * rewrite_destiny -- [1] one value of the frozen arrangement
    --     vocabulary (both_top / both_top_swap / bottom_first / bottom_second
    --     / both_bottom; top / bottom for a 1-card deck), positional over the
    --     re-peek; anything else -- the legacy pair-table shape included --
    --     fails validation and touches nothing;
    --   * natures_wrath -- [1] a terrain GUID;
    --   * cataclysmic_blast (S35 Stage D2) -- [1] a bare battlefield point
    --     {x, y, z}, the blast centre, from the single free position slot.
    --
    -- 🔴 NOT HERE EITHER, AND THEY USED TO BE: `rites_of_healing` and
    -- `dilemma_of_fate`. Unfiled by the session owner's ruling, S31 -- "unfile
    -- both, continue for other targets". Neither has a real anchor: their
    -- `targets[1]` is a MODE STRING, and question 2 of the classification above
    -- ("does it use targets[1] as anything other than a victim") reads yes on a
    -- mode string when the rule it is proxying for is game_rules.md:530 --
    -- ignoring a spell is something a UNIT does, and a string cannot ignore
    -- anything. Their tails ARE flat victim lists (up to three allies to heal,
    -- up to two enemies to damage), so game_rules.md:530's "multi-target spells
    -- continue for other targets" applies and one immune victim voiding the
    -- whole card was the wrong outcome.
    --
    -- ⚠️ THE COMPACTION IS THE THING TO CHECK, AND BOTH SURVIVE IT -- verified
    -- against `Spells._filter_immune_targets`, not assumed. That walk keeps
    -- every non-unit entry untouched (`type(t) ~= "string" or not
    -- State.units[t]` -> insert), so the mode string at [1] is ALWAYS index 1 of
    -- `kept`, whatever happens behind it; only ignoring units are dropped, and
    -- the survivors keep their relative order. Both resolvers read their victims
    -- as a RANGE off the tail (`for i = 2, math.min(N, #targets)`) rather than at
    -- fixed indices, so a shorter array simply loops fewer times:
    --   * every victim immune -> `#kept == 1`, the loop bound is 1, zero
    --     iterations. dilemma's damage arm then hands an EMPTY list to
    --     Combat.apply_damage_seq, whose `if not tid then on_complete()` fires
    --     the continuation on the first step -- so the async `return true` still
    --     completes and the cast does not hang.
    --   * some immune -> the survivors heal / take damage, exactly the ruling.
    --   * none immune -> `kept` is a copy of the original, same order.
    -- The single-target arms (`mode == "single"` / `mode == "heal"`) read
    -- targets[2] directly, which is nil when the one victim ignored -- and both
    -- guard it with `targets[2] and State.units[targets[2]]`.
}

---Effects that REPLAY another spell: they slice their tail targets off and
---hand them to a nested `Spells.play_spell`, which applies the Spell Immunity
---gate itself, under the name of the spell that is actually resolving.
---
---For these the outer walk must stand down ENTIRELY -- no prompt, no
---filtering, dispatch the original array untouched. Walking them too produced
---three measured defects, all fixed 2026-08-06:
---
---1. NAME. The prompt asked the defender about the WRAPPER. Replaying Twin
---   Flames via Spell Plunder raised `context.spell_name == "Spell Plunder"`,
---   a spell that affects nobody; the effect being ignored was Twin Flames.
---2. DOUBLE PROMPT. The same unit was asked twice for one effect -- once by
---   the outer walk, once by the nested cast.
---3. ORDERING (the severe one). The nested cast can now SUSPEND on its own
---   immunity prompt, so any straight-line tail after it runs too early.
---   Spell Plunder's banish tail searched the caster's discard before the
---   nested `resolver_done` had put the card there, silently leaving the
---   opponent's spell in the CASTER's discard -- permanently stolen, re-
---   shuffleable and re-playable. Both resolvers now thread their tail
---   through play_spell's completion callback instead.
---
---A member must also scope `_free_next_spell` to its caster (the string form,
---not the blanket `true`) because passing that callback turns the nested
---counter-spell window into a LIVE one -- see `Spells.get_echo_cost`.
---@type table<string, boolean>
Spells.DELEGATING_TARGET_EFFECTS = {
    spell_plunder = true, -- [1] card name from opponent discard, [2..] the replayed spell's targets
    rippling_potential = true, -- [1..3] card names, [4..] the replayed spell's targets
}

---Ask a Spell-Immune target whether it ignores this spell.
---
---ASYNCHRONOUS BY CONSTRUCTION: the answer is a player prompt, so there is no
---synchronous boolean to hand back. The pre-2026-08-06 version raised the
---prompt and then `return immune` on a still-false upvalue — in production
---State._decision_auto_resolver is nil, so the callback runs later out of
---State.resolve_decision, long after the return. It could therefore only ever
---return false, and it had no callers at all; the prompt was decorative. The
---three specs that "covered" it only passed because they set the auto-resolver,
---which makes set_pending_decision run the callback inline.
---
---Immunity is checked at RESOLUTION, never at targeting: game_rules.md:530,
---"Spells CAN still target a unit with Spell Immunity (targeting ~= affecting)."
---Nothing here belongs in Spells.can_play_spell or in the target picker.
---
---The prompt is routed to the DEFENDER's seat (`unit.owner`), like Persist /
---Protection / Distract — the immune unit is usually the non-active opponent.
---Unlike those, Spell Immunity costs nothing and has no per-activation limit,
---so there is deliberately no `exhausted` guard.
---@param target_id string
---@param spell_name string
---@param on_result fun(immune: boolean) REQUIRED; called EXACTLY once
function Spells.check_spell_immunity(target_id, spell_name, on_result)
    if type(on_result) ~= "function" then
        -- Loud rather than throwing: this runs inside decision drains, where a
        -- throw is swallowed and strands the caller. A missing continuation is
        -- a call-site bug (the 2-arg synchronous form no longer exists).
        printToAll("[Engine] check_spell_immunity requires an on_result continuation", "Orange")
        return
    end
    -- has_skill returns the LEVEL (a number) or false — never true. Truthiness
    -- only; `== true` would never match.
    if not EffectRegistry or not EffectRegistry.has_skill(target_id, "Spell Immunity") then
        on_result(false)
        return
    end
    local unit = State.units[target_id]
    if not unit then
        on_result(false)
        return
    end
    local fired = false
    local function done(immune)
        if fired then
            return
        end
        fired = true
        on_result(immune)
    end
    State.set_pending_decision({
        type = "spell_immunity",
        unit_id = target_id,
        player_key = unit.owner, -- route to the (usually non-active) defender's seat
        context = { spell_name = spell_name, target_id = target_id },
        -- A prompt that cannot be rendered must not strand the cast: the spell
        -- simply resolves normally. on_refused and callback are mutually
        -- exclusive (state.lua), so done() fires exactly once either way; the
        -- one-shot guard is the house style for terminals reachable from
        -- inside a drain's pcall.
        on_refused = function()
            done(false)
        end,
        callback = function(choice)
            -- Read the ENVELOPE FIELD (G4). `if choice then` is TRUE for
            -- { ignore = false } — the S21 "the No button shoots" defect.
            -- Guarded on type() rather than `choice ~= nil`: a UI that hands
            -- back a bare boolean would otherwise throw on `choice.ignore`,
            -- and State.resolve_decision pcalls the callback — so the throw
            -- would be swallowed, done() would never fire, and the cast would
            -- hang forever. Answering "not immune" is the safe failure.
            done(type(choice) == "table" and choice.ignore == true)
        end,
    })
end

---Walk a spell's targets and ask every Spell-Immune one whether it ignores.
---
---SEQUENTIAL by construction: State.pending_decision is a single slot, so two
---prompts raised in the same tick clobber each other (the S21 two-holder
---race). Modelled on Combat.apply_damage_seq — one step per target, the next
---raised only from the previous one's continuation. Twin Flames (max_targets
---= 2) is the reachable two-prompt case today.
---
---When no target has Spell Immunity the whole walk completes synchronously,
---so callers keep their existing sync behaviour; only a genuinely immune
---target suspends.
---@param targets table Raw targets array. MAY hold entries that are not unit
---       ids — position tables ({x,y,z}, cataclysmic_blast), terrain guids
---       (natures_wrath), card names, mode strings, player keys. Anything that
---       is not a live unit id passes through untouched.
---@param spell_name string
---@param on_done fun(kept: table, ignored: table) kept preserves original order
function Spells._filter_immune_targets(targets, spell_name, on_done)
    targets = targets or {}
    local kept, ignored = {}, {}
    local n = #targets
    local i = 0
    local function step()
        i = i + 1
        if i > n then
            on_done(kept, ignored)
            return
        end
        local t = targets[i]
        if type(t) ~= "string" or not State.units[t] then
            if t ~= nil then
                table.insert(kept, t)
            end
            step()
            return
        end
        Spells.check_spell_immunity(t, spell_name, function(immune)
            if immune then
                table.insert(ignored, t)
            else
                table.insert(kept, t)
            end
            step()
        end)
    end
    step()
end

---Announce, in chat, every target that ignored the spell.
---
---S28 Stage F. This block was transcribed FOUR times -- in `Spells.play_spell`,
---in Spell Recall (effects/skills.lua), in `_gate_aoe_victims` above and in
---`_gate_swift_immunity` (effects/spells_swift.lua). It is the only part of the
---post-filter handling all four genuinely share: the control flow around it
---differs in ways that are load-bearing (see `Spells.gate_channel_immunity`),
---but the player-facing line must not. All four now call this.
---@param ignored table|nil Array of unit ids that answered "ignore"
---@param spell_name string
function Spells._announce_ignorers(ignored, spell_name)
    if not ignored or #ignored == 0 then
        return
    end
    local names = {}
    for _, tid in ipairs(ignored) do
        local u = State.units[tid]
        table.insert(names, (u and u.card_name) or tid)
    end
    printToAll("[Engine] " .. table.concat(names, ", ") .. " ignores " .. spell_name .. " (Spell Immunity)", "Yellow")
end

---Run the Spell Immunity gate for a CHANNEL dispatch, then hand over.
---
---S28 Stage F folded the two identical copies of this block: the one in
---`Spells.play_spell`'s `finish` and the one in Spell Recall
---(effects/skills.lua), which carried a "KEEP IN SYNC with the walk in
---Spells.play_spell" comment because it was a transcription. They differed only
---in the names of their two continuations.
---
---🔴 THE OTHER TWO GATES ARE NOT FOLDABLE INTO THIS ONE, and the next reader
---should not try. `_gate_aoe_victims` (above) has no anchor concept at all --
---its input is the resolver's OWN enumeration of blast victims, so every entry
---is a victim and there is nothing an all-or-nothing rule could attach to.
---`_gate_swift_immunity` (effects/spells_swift.lua) is VOID-OR-INTACT and must
---never hand back a compacted array, which is exactly what the flat-list branch
---here does hand back. Both carry the same warning at their own definition.
---
---THREE SHAPES, decided by the two registries above:
---  1. DELEGATING -> stand down entirely. The tail targets belong to a nested
---     `Spells.play_spell` that runs this gate itself, under the name of the
---     spell actually resolving; walking them here asks the defender twice and
---     titles the prompt after the wrapper.
---  2. ANCHOR -> all-or-nothing. One ignore voids the whole resolver
---     (game_rules.md:537); nobody ignoring dispatches the ORIGINAL array,
---     whose slots are positional and must not be renumbered.
---  3. flat victim list -> dispatch the compacted survivors, original order.
---
---SYNCHRONOUS unless a target actually has the skill: the walk suspends only
---when it raises a prompt, so callers that read `Spells.play_spell`'s RETURN
---VALUE keep their existing behaviour.
---
---NO `ran` LATCH HERE, DELIBERATELY. Its two siblings -- `_gate_aoe_victims`
---(above) and `_gate_swift_immunity` (effects/spells_swift.lua) -- both open
---their continuation with a one-shot `ran` guard and both document it as house
---style for a terminal reachable from inside a decision drain's pcall. The
---asymmetry is intentional and NOT a defect to "fix": the guard would be
---unreachable here. `Spells._filter_immune_targets` reaches `on_done` exactly
---once (its `step` recursion has a single `i > n` exit and no other path to the
---continuation), and `Spells.check_spell_immunity` already latches its own
---terminal with `fired`, so a re-entrant `resolve_decision` cannot re-drive the
---walk that would call us twice. Adding a `ran` here would be dead code that
---reads as though it were load-bearing -- which is worse than the asymmetry.
---@param def table Resolver definition; read for `effect` only
---@param spell_name string Card name -- what the prompt is titled with
---@param targets table Raw targets array
---@param on_dispatch fun(dispatch_targets: table) run the resolver
---@param on_void fun() an anchor ignored: skip the resolver, still run the tail
function Spells.gate_channel_immunity(def, spell_name, targets, on_dispatch, on_void)
    if Spells.DELEGATING_TARGET_EFFECTS[def.effect] then
        on_dispatch(targets)
        return
    end

    Spells._filter_immune_targets(targets, spell_name, function(kept, ignored)
        Spells._announce_ignorers(ignored, spell_name)

        -- S126: positional slots whose ignoring unit drops out ALONE -- the
        -- slot is blanked to "" (not removed, so the others keep their
        -- meaning) and the rest of the effect resolves.
        if Spells.SLOTWISE_TARGET_EFFECTS[def.effect] then
            local ig = {}
            for _, u in ipairs(ignored or {}) do
                ig[u] = true
            end
            local out = {}
            for i = 1, #targets do
                local t = targets[i]
                out[i] = (type(t) == "string" and ig[t]) and "" or t
            end
            on_dispatch(out)
            return
        end

        if Spells.ANCHOR_TARGET_EFFECTS[def.effect] then
            if #ignored > 0 then
                -- An ignoring anchor voids the WHOLE effect, it is not merely
                -- skipped: "if the chosen unit ignores the spell, neither the
                -- AoE damage nor the defeat occurs" (game_rules.md:537). The
                -- spell was still CAST -- the caller's tail still discards or
                -- banishes the card and fires its events.
                on_void()
                return
            end
            -- Nobody ignored: the resolver gets its ORIGINAL array, whose slots
            -- are positional (see Spells.ANCHOR_TARGET_EFFECTS).
            on_dispatch(targets)
            return
        end

        on_dispatch(kept)
    end)
end

-- =========================================================
-- The replay seam (S73, Mystic Reverberation)
-- =========================================================

---Would `uid` be a legal answer for target slot `slot_index` of `card_name`,
---cast by `player_key`, given the earlier slots' answers? The SAME filters the
---picker paints from -- not a second copy of them:
---  * a def with `target_slots`: the slot's synth (`Phases._unit_slot_synth`,
---    the unit branch's own builder -- filter / faction / rank / type-exclude /
---    requires_attack_target / the composed def AND slot candidate_filter) run
---    through `Phases._get_valid_spell_targets`, with `prior_targets` as the
---    answers so far. A non-unit slot answers false.
---  * the one-slot sugar (`target_filter`): `Phases._get_valid_spell_targets`
---    on the def itself, at any index (a multi-target sugar slot reuses it).
---`prior_targets` is the flat positional array; each earlier slot is taken to
---have contributed ONE value (true of every shipped unit slot that can precede
---another). Never throws: anything unknown, missing or faulted is false.
---@param card_name string
---@param player_key string the caster
---@param slot_index number
---@param uid string
---@param prior_targets table|nil the answers to slots 1..slot_index-1
---@param trigger_context table|nil a reaction's trigger (Arcane Mirroring's filter reads it)
---@return boolean
function Spells.slot_accepts(card_name, player_key, slot_index, uid, prior_targets, trigger_context)
    local def = Spells.DEFINITIONS and Spells.DEFINITIONS[card_name]
    if not def or type(uid) ~= "string" or not State.units[uid] then
        return false
    end
    if not (Phases and Phases._get_valid_spell_targets) then
        return false
    end
    -- The def itself for the sugar; the slot's synth for a target_slots def
    -- (whose composed candidate_filter already closes over the trigger).
    local scan_def = def
    local scan_ctx = trigger_context
    if def.target_slots then
        local slot = def.target_slots[slot_index]
        if not slot or slot.kind ~= "unit" or not Phases._unit_slot_synth then
            return false
        end
        local answers, per_slot = {}, {}
        for j = 1, (slot_index or 1) - 1 do
            local v = nil
            if type(prior_targets) == "table" then
                v = prior_targets[j]
            end
            answers[j] = v
            per_slot[j] = (v ~= nil) and { v } or {}
        end
        local ok_synth, synth = pcall(
            Phases._unit_slot_synth,
            card_name,
            def,
            slot,
            slot_index,
            answers,
            per_slot,
            trigger_context,
            player_key
        )
        if not ok_synth or not synth then
            return false
        end
        scan_def = synth
        scan_ctx = nil
    end
    local ok_scan, candidates = pcall(Phases._get_valid_spell_targets, player_key, scan_def, scan_ctx)
    if not ok_scan or type(candidates) ~= "table" then
        return false
    end
    for _, c in ipairs(candidates) do
        if c.unit_id == uid then
            return true
        end
    end
    return false
end

---True while a REPLAY's resolver is the thing resolving: the top
---ResolutionStack frame is a `spell_replay` (Spells.replay_effect pushes it
---around the dispatch). S73 F2 (revB-rules MAJOR-1, owner ruling): a replay
---repeats a spell's effects ON A UNIT, and the replay is not a cast -- so a
---resolver's PLAYER-level clause (an echo gain, a draw, mastery, a card moved
---for the caster) must not run again. Resolvers with such a clause ask this:
---Resonant Guard's "you gain echo equal to that amount" and Gift of Flesh's
---echo (spells_swift.lua / below). TOP frame only: a real cast made INSIDE a
---replay (a reaction to the substitute's mirrored attack) pushes its own frame
---and is a cast in full.
---@return boolean
function Spells.is_replaying()
    local top = ResolutionStack and ResolutionStack.peek and ResolutionStack.peek()
    return type(top) == "table" and top.type == "spell_replay"
end

---Run a spell's EFFECT again, on a caller-built targets array, WITHOUT casting
---it (S73, the replay seam; Mystic Reverberation is the caller). Owner ruling:
---the replay is NOT a cast -- no echo, no `on_spell_played`, no counter-spell
---window, no `on_spell_resolved` (so no Essence Burst / Dreadful Command /
---Warding Insight / Mystic Reverberation chain off it) -- but Spell Immunity on
---the substituted unit DOES apply (it is that spell's effect).
---
---The dispatch is Spell Recall's (effects/skills.lua): `def.effect` looked up in
---the swift table first (`SpellsSwift._swift_resolvers`, through
---`SpellsSwift.resolve_swift_effect`, the one swift dispatch point), else the
---channel `_resolvers`. It pushes a `type = "spell_replay"` ResolutionStack
---frame, so Combat's per-cast record (`affected`, `healed`) lands in the
---replay's frame and never in the cast beneath it, and pops it (only if it is
---still on top) before `done`.
---
---Spell Immunity: with `opts.substitute_id` the gate asks THAT unit only -- the
---rest of the array was already gated by the original cast (re-asking Trial of
---Stone's defender would be a second prompt for one spell) -- and an ignore
---voids the whole replay (the substitute is what the replay is about).
---Without it, the original cast's gate runs over the whole array (the channel
---gate's three shapes, or the swift void-or-intact gate).
---
---`opts.atom` (S73 fix round, owner ruling "a multi-part spell repeats only
---the bearer's part"): `{ kind = "damage"|"heal", amount = n }` replaces the
---resolver with ONE atom on `opts.substitute_id` -- the printed amount of the
---bearer's part (Ravenous Swarm's 2, Consume Carcass's 3, Dilemma of Fate's 8),
---never the spell's other parts. Damage goes through the async arm
---(`Combat.apply_damage`, `source = "spell"`) and then `process_defeat` (no
---killer: a replay is no unit's attack); a heal through `Combat.recover_health`.
---Both record on this replay's frame. Requires `substitute_id`.
---
---`opts.done(result)` runs EXACTLY ONCE (one-shot latch), whether the resolver
---is sync, async (returns true and calls its completion later -- Trial of
---Stone's die prompts, a damage arm suspended on Persist / Protection), voided,
---missing, refused at a full stack, or throws synchronously. `result` =
---`{ replayed = bool, reason = string|nil, affected = <copy of the frame's
---record> }`; `replayed` is false for an unknown / unimplemented spell, a void
---("ignored"), a full stack ("stack full") and a throw ("error").
---
---🔴 THE pcall TRAPS THE RESOLVER, NOT THE CALLER (S73 fix round, revA-rules
---MINOR-2). A resolver that completes synchronously completes INSIDE the
---pcall; that completion is only NOTED there (`completed_sync`), and `finish`
----- the frame pop, then the caller's `done` -- runs after the pcall returns.
---So a throw in the caller's continuation (Mystic Reverberation's `done` is the
---rest of the cast's on_spell_resolved drain: the discard and the caller's
---tail) propagates to whoever called, instead of being swallowed and
---misreported as "replaying <spell> failed". A completion that arrives LATER
---(an async resolver's prompt answered) calls `finish` directly.
---
---🔴 A FULL STACK REFUSES (revA-rules MINOR-1). At ResolutionStack.MAX_DEPTH
---the push fails, and dispatching anyway would record the replay's heal or
---damage into whatever frame is on top -- the cast beneath it, the one thing a
---replay must never write into. Nothing is dispatched; `done` gets
---`replayed = false, reason = "stack full"` (check_timing_window's own depth
---guard refuses the same way).
---@param opts table {card_name, player_key, targets, trigger_context?, substitute_id?, atom?, done?}
function Spells.replay_effect(opts)
    opts = type(opts) == "table" and opts or {}
    local card_name = opts.card_name
    local player_key = opts.player_key
    local atom = type(opts.atom) == "table" and opts.atom or nil
    local frame = nil
    local pushed = false
    local finished = false
    local function finish(replayed, reason)
        if finished then
            return
        end
        finished = true
        if pushed and ResolutionStack.peek() == frame then
            ResolutionStack.pop()
        end
        pushed = false
        if type(opts.done) == "function" then
            opts.done({ replayed = replayed, reason = reason, affected = Spells.affected_of(frame) })
        end
    end

    local def = Spells.DEFINITIONS and Spells.DEFINITIONS[card_name]
    if not def or def.effect == "unimplemented" then
        finish(false, "no implemented effect")
        return
    end
    local swift_resolvers = SpellsSwift and SpellsSwift._swift_resolvers
    local is_swift = (swift_resolvers and swift_resolvers[def.effect]) ~= nil
    local resolver = _resolvers[def.effect]
    if atom then
        local amount = tonumber(atom.amount) or 0
        if (atom.kind ~= "damage" and atom.kind ~= "heal") or amount <= 0 or type(opts.substitute_id) ~= "string" then
            finish(false, "no atom")
            return
        end
    elseif not is_swift and not resolver then
        finish(false, "no resolver")
        return
    end

    frame = {
        type = "spell_replay",
        source_id = card_name,
        -- S85 BOT3-ctl-10: a replay is not a cast and holds no card from hand.
        from_hand = false,
        context = Spells.cast_frame_context(player_key, card_name, 0, { trigger = opts.trigger_context }),
    }
    pushed = ResolutionStack.push(frame) == true
    if not pushed then
        finish(false, "stack full")
        return
    end

    local targets = _copy_targets(opts.targets)

    ---The atom: the printed amount, on the substitute.
    ---@param on_done fun()
    local function run_atom(on_done)
        local sub = opts.substitute_id
        local amount = tonumber(atom.amount) or 0
        if not State.units[sub] then
            on_done()
            return
        end
        local ctx = { source = "spell", spell_name = card_name }
        if atom.kind == "heal" then
            Combat.recover_health(sub, amount, ctx)
            on_done()
            return
        end
        Combat.apply_damage(sub, amount, ctx, function()
            if State.units[sub] and Combat.check_defeat(sub) then
                Combat.process_defeat(sub, nil, on_done)
            else
                on_done()
            end
        end)
    end

    local function dispatch(dispatch_targets)
        -- True only while the pcall below is on the call stack: a completion
        -- arriving then is NOTED and finished after the pcall returns.
        local in_dispatch = true
        local completed_sync = false
        local function complete()
            if in_dispatch then
                completed_sync = true
                return
            end
            finish(true)
        end
        -- S138 fix round: a replayed resolver can run a nested cast from the
        -- hand (Rippling Potential, Spell Plunder); a throw out of it strands
        -- that cast's held card and its door's flags (Spells.drop_cast_tails_after).
        local tails_before = #Spells._open_tails
        local ok, err = pcall(function()
            if atom then
                run_atom(complete)
                return
            end
            if is_swift then
                SpellsSwift.resolve_swift_effect(
                    def,
                    card_name,
                    dispatch_targets,
                    player_key,
                    opts.trigger_context,
                    complete
                )
                return
            end
            local is_async = resolver(def, dispatch_targets, player_key, complete)
            if is_async ~= true then
                completed_sync = true
            end
        end)
        in_dispatch = false
        if not ok then
            Spells.drop_cast_tails_after(tails_before)
            if printToAll then
                printToAll(
                    "[Engine] replaying " .. tostring(card_name) .. " failed: " .. tostring(err),
                    { r = 1, g = 0.4, b = 0.4 }
                )
            end
            finish(false, "error")
            return
        end
        if completed_sync then
            finish(true)
        end
    end

    local sub = opts.substitute_id
    if type(sub) == "string" and State.units[sub] then
        Spells.check_spell_immunity(sub, card_name, function(immune)
            if immune then
                Spells._announce_ignorers({ sub }, card_name)
                finish(false, "ignored")
                return
            end
            dispatch(targets)
        end)
        return
    end
    if is_swift then
        SpellsSwift.gate_swift_immunity(def, card_name, targets, function(dispatch_targets)
            if not dispatch_targets then
                finish(false, "ignored")
                return
            end
            dispatch(dispatch_targets)
        end)
        return
    end
    Spells.gate_channel_immunity(def, card_name, targets, dispatch, function()
        finish(false, "ignored")
    end)
end

-- =========================================================
-- Reset (for testing)
-- =========================================================

function Spells.reset()
    -- Clean up any lingering activation effects
    for _, source_id in ipairs(Spells._activation_effects) do
        Events.off(source_id)
    end
    Spells._activation_effects = {}
    -- S73 fix round: no cast is mid-tail after a reset.
    Spells._open_tails = {}
    -- S292 (ring F23): no Runefold door is mid-cast after a reset.
    Spells._runefold_paid = nil
    -- S204 fix round (F2): no door commit is armed after a reset.
    Spells._door_commits = {}
    -- S117: no Gift of Flesh drain is open after a reset.
    Spells._leaving = {}
    -- S223: no after-cancel step (Expropriate's replay) is waiting after a reset.
    Spells._after_cancel = {}
    -- S179 / S180: no unit drag or hand-off is open after a reset.
    Spells._unit_drag = nil
    Spells._unit_handoff = nil
    -- S69 (D-23): the records go with their handlers.
    if State then
        State.activation_spell_effects = {}
    end

    -- Re-register cleanup listener
    Events.off("spells_cleanup")
    Spells._register_cleanup()

    -- Re-register quicken tracking
    Events.off("spells_quicken_discard")
    Events.off("spells_quicken_defeat")
    Spells._register_quicken_tracking()

    -- S193: the cast chat line
    Events.off("spells_cast_line")
    Spells._register_cast_line()
end
