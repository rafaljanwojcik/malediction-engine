-- S218 (Mad Jonru stage 8): the Mad Jonru deck's two swifts. Loaded after
-- effects/nartak_spells.lua (lua/_build_order.txt). Each definition here is the
-- card's ONLY definition in Spells.DEFINITIONS; the resolvers go into the shared
-- dispatch table (Spells._resolvers: a swift with no `_swift_resolvers` entry
-- resolves there, as Ritual of the Bloodfruit does).
--
--   Chimer Improvement (swift, basic, 3): "Choose one: During this activation,
--     an ally gains Resistance 2. / During this activation, an ally gains
--     Berserk 2." A proactive swift (no `timing`: Ritual of the Bloodfruit's
--     route -- the caster's own menu, and the opponent's quiet points). Slot 1
--     is the ally (filter "allies": a unit the caster controls counts, ruling
--     18), slot 2 the mode. The grant is Raptor's Lift's Flying shape: a granted
--     skill in the serialized unit.skills and an activation-effect record that
--     owns only the ungrant (at activation end, on abandon, after a reload with
--     no live activation). Holding the same ability already: the highest level
--     applies once (Templates.register_effect's is_primary).
--   Body Harvest (swift, basic, 2): "Banish a unit that has been defeated this
--     activation from your discard pile. If you do, you may search your deck
--     for a unit of its rank or that shares one of its abilities. If you do, you
--     may reveal it and add it to your hand, then shuffle your deck." Slot 1 is
--     Death Undone's card_name slot (the activation's defeat log, the caster's
--     own unit cards); slot 2 an optional deck card_name slot filtered on slot
--     1's answer (same rank, or a shared printed ability name). The banish goes
--     through State.banish_cards (Echoing, Salvage the Flesh); the take is
--     Convoke's (Phases.mirror_deck_take_to_hand, whose physical take ends in a
--     shuffle). The pick is revealed to both seats (ruling 24).
--
-- Rulings: docs/decisions.md ("Mad Jonru stage 8").

JonruSpells = {}

JonruSpells.CHIMER = "Chimer Improvement"
JonruSpells.HARVEST = "Body Harvest"

-- Chimer Improvement's printed level, for either ability.
JonruSpells.CHIMER_LEVEL = 2
-- The two modes, by skill name (the mode answer IS the skill name).
JonruSpells.CHIMER_MODES = { "Resistance", "Berserk" }
JonruSpells.CHIMER_LABELS = {
    Resistance = "Resistance 2 (whenever it is dealt damage, it suffers 2 fewer)",
    Berserk = "Berserk 2 (+2 POW while its health is half its HP or lower)",
}

local _COLOR = { r = 0.6, g = 0.8, b = 1 }

local function _say(line)
    if printToAll then
        printToAll(line, _COLOR)
    end
    if GameLog and GameLog.note then
        pcall(GameLog.note, line)
    end
end

local function _seat_name(pk)
    if GameLog and GameLog.seat then
        local ok, s = pcall(GameLog.seat, pk)
        if ok and type(s) == "string" then
            return s
        end
    end
    return tostring(pk)
end

-- =========================================================
-- Chimer Improvement
-- =========================================================

---The `granted_by` id of the skill Chimer Improvement grants `uid` in `mode`.
---One per unit and ability, so a second cast of the same choice on the same
---unit is the same grant (grant_skill dedupes it).
---@param uid string
---@param mode string
---@return string
function JonruSpells.chimer_source(uid, mode)
    return "spell:" .. JonruSpells.CHIMER .. ":" .. tostring(mode) .. ":" .. tostring(uid)
end

---Is `mode` one of the two printed choices?
---@param mode any
---@return boolean
function JonruSpells.chimer_mode_ok(mode)
    for _, m in ipairs(JonruSpells.CHIMER_MODES) do
        if m == mode then
            return true
        end
    end
    return false
end

Spells.DEFINITIONS[JonruSpells.CHIMER] = {
    spell_type = "swift",
    echo_cost = 3,
    effect = "chimer_improvement",
    target_slots = {
        { kind = "unit", filter = "allies", prompt = "Chimer Improvement -- which ally gains the ability?" },
        {
            kind = "mode",
            prompt = "Chimer Improvement -- which ability, during this activation?",
            options = function()
                local opts = {}
                for _, m in ipairs(JonruSpells.CHIMER_MODES) do
                    table.insert(opts, { value = m, label = JonruSpells.CHIMER_LABELS[m] })
                end
                return opts
            end,
        },
    },
}

-- The record (Spells.arm_activation_effect): data = { target_id, temp_source }
-- -- plain strings. Raptor's Lift's Flying record, unchanged in shape.
Spells._effect_base_sid["chimer_improvement"] = function(d)
    return tostring(d.temp_source) .. ":cleanup"
end
Spells._effect_builders["chimer_improvement"] = function(rec)
    local d = rec.data
    if type(d.target_id) ~= "string" or type(d.temp_source) ~= "string" then
        error("chimer_improvement record without target_id / temp_source")
    end
    Events.on("on_activation_end", function()
        EffectRegistry.ungrant_skill(d.target_id, d.temp_source)
    end, {
        source_id = rec.sid,
        priority = 3,
    })
end
Spells._effect_abandon["chimer_improvement"] = function(rec)
    local d = rec.data or {}
    if type(d.target_id) == "string" and type(d.temp_source) == "string" then
        EffectRegistry.ungrant_skill(d.target_id, d.temp_source)
    end
end

---Grant `mode` (Resistance / Berserk) 2 to `uid` for this activation, for caster `player_key`. true when granted;
---false (nothing changed) for a unit that is not the caster's ally or a mode that is not printed.
---@param player_key string
---@param uid any
---@param mode any
---@return boolean
function JonruSpells.chimer_grant(player_key, uid, mode)
    local unit = type(uid) == "string" and State.units[uid] or nil
    -- "an ally": a unit on the caster's side, controlled ones included (ruling 18).
    if not unit or unit.owner ~= player_key or not JonruSpells.chimer_mode_ok(mode) then
        return false
    end
    local source = JonruSpells.chimer_source(uid, mode)
    EffectRegistry.grant_skill(uid, {
        skill_name = mode,
        source_id = source,
        level = JonruSpells.CHIMER_LEVEL,
        source_type = "granted",
        owner = unit.owner,
    })
    Spells.arm_activation_effect("chimer_improvement", { target_id = uid, temp_source = source })
    _say(
        "[Chimer Improvement] "
            .. tostring(unit.card_name or uid)
            .. " gains "
            .. tostring(mode)
            .. " "
            .. JonruSpells.CHIMER_LEVEL
            .. " during this activation"
    )
    return true
end

Spells._resolvers["chimer_improvement"] = function(_def, targets, player_key)
    JonruSpells.chimer_grant(player_key, targets and targets[1], targets and targets[2])
end

-- =========================================================
-- Body Harvest
-- =========================================================

---How many copies of `name` this activation's list `key` holds for `pk` (`defeated_allies` or `harvested`).
local function _tally(act, key, pk, name)
    local n = 0
    for _, da in ipairs((act and type(act[key]) == "table" and act[key]) or {}) do
        -- S220: a defeat whose card went to hand (Everlasting Heart) left no card in the discard to harvest.
        if type(da) == "table" and da.card_name == name and da.owner == pk and not da.to_hand then
            n = n + 1
        end
    end
    return n
end

---Can `pk` still harvest a unit card `name` defeated during the current activation?
---Death Undone's test (the activation's defeat log, `owner == pk`), plus the
---card is a unit card (a Seeker card is not one -- the stage 6 Graft ruling),
---and fewer copies were harvested this activation than were defeated in it
---(`current_activation.harvested`, one entry per resolved banish): one defeat
---allows one harvest, whatever other copies the discard pile holds.
---@param pk string
---@param name string
---@return boolean
function JonruSpells.harvest_fallen(pk, name)
    local card = CARD_DB and CARD_DB[name]
    if not (card and card.card_type == "unit") then
        return false
    end
    local act = State.current_activation
    return _tally(act, "defeated_allies", pk, name) > _tally(act, "harvested", pk, name)
end

---Book one harvest of `name` by `pk` on the current activation (saved with it).
local function _note_harvest(pk, name)
    local act = State.current_activation
    if not act then
        return
    end
    if type(act.harvested) ~= "table" then
        act.harvested = {}
    end
    table.insert(act.harvested, { owner = pk, card_name = name })
end

---The printed ability names of card `name`, as a set.
local function _ability_names(name)
    local set = {}
    local card = CARD_DB and CARD_DB[name]
    for _, s in ipairs((card and card.skills) or {}) do
        if type(s) == "table" and type(s.name) == "string" then
            set[s.name] = true
        end
    end
    return set
end

---Does deck card `pick` answer the search for `fallen`: a unit card of its
---rank, or one that shares one of its printed abilities (by name)?
---@param fallen string
---@param pick string
---@return boolean
function JonruSpells.harvest_match(fallen, pick)
    local a = CARD_DB and CARD_DB[fallen]
    local b = CARD_DB and CARD_DB[pick]
    if not (a and b and b.card_type == "unit") then
        return false
    end
    if a.rank ~= nil and a.rank == b.rank then
        return true
    end
    local own = _ability_names(fallen)
    for n in pairs(_ability_names(pick)) do
        if own[n] then
            return true
        end
    end
    return false
end

-- The "search nothing" answer (the skipped slot's placeholder).
JonruSpells.HARVEST_NONE = ""

Spells.DEFINITIONS[JonruSpells.HARVEST] = {
    spell_type = "swift",
    echo_cost = 2,
    effect = "body_harvest",
    -- Death Undone's window: a proactive play at any time (spells_swift.lua's
    -- _PROACTIVE_WINDOWS), so the seat whose unit fell on the opponent's turn
    -- casts it at that activation's quiet point.
    timing = { window = "any_time" },
    target_slots = {
        {
            kind = "card_name",
            source = "discard",
            source_owner = "caster",
            prompt = "Body Harvest -- banish which unit defeated this activation?",
            card_filter = function(_card, name, _answers, _per_slot, pk)
                return JonruSpells.harvest_fallen(pk, name)
            end,
        },
        {
            kind = "card_name",
            source = "deck",
            source_owner = "caster",
            optional = true,
            decline_skips = true,
            skip_value = JonruSpells.HARVEST_NONE,
            prompt = "Body Harvest -- search your deck: which unit to reveal and add to your hand? (Cancel = none)",
            card_filter = function(_card, name, answers)
                return JonruSpells.harvest_match(answers and answers[1], name)
            end,
        },
    },
}

---Take one copy of `name` out of `pk`'s discard pile. true when taken.
local function _take_from_discard(pk, name)
    local p = State.players[pk]
    for i, c in ipairs((p and p.discard) or {}) do
        if c == name then
            table.remove(p.discard, i)
            return true
        end
    end
    return false
end

---The search: take `pick` from `pk`'s deck into the hand when it answers the search for `fallen` (re-validated at
---resolution: the walk named it, the deck may have changed since), then the physical take and the shuffle (Convoke's
---mirror). Returns the card taken, or nil (nothing changed).
---@param pk string
---@param fallen string
---@param pick string
---@return string|nil
function JonruSpells.harvest_find(pk, fallen, pick)
    if not JonruSpells.harvest_match(fallen, pick) then
        return nil
    end
    local removed = Phases._remove_from_deck(pk, pick)
    if not removed then
        return nil
    end
    table.insert(State.players[pk].hand, removed)
    Phases.mirror_deck_take_to_hand(pk, removed)
    return removed
end

Spells._resolvers["body_harvest"] = function(_def, targets, player_key)
    local fallen, pick = targets and targets[1], targets and targets[2]
    if type(fallen) ~= "string" or not JonruSpells.harvest_fallen(player_key, fallen) then
        -- S219 (V4): e.g. a second copy whose fallen card the first one already banished. Said, never silent; the echo
        -- stays spent (the spell was cast and resolved with nothing to act on).
        _say(
            "[Body Harvest] "
                .. _seat_name(player_key)
                .. " finds no unit defeated this activation left to banish"
                .. (type(fallen) == "string" and (" (" .. fallen .. ")") or "")
                .. " -- nothing happens."
        )
        return
    end
    if not State.can_banish_to(player_key) or not _take_from_discard(player_key, fallen) then
        Spells.tell_seat(player_key, "[Body Harvest] " .. fallen .. " is not in your discard pile -- nothing happens.")
        return
    end
    _note_harvest(player_key, fallen)
    State.banish_cards(player_key, player_key, fallen, { from = "discard", source = JonruSpells.HARVEST })
    if Bridge and Bridge.move_card_from_discard_to_banish then
        pcall(Bridge.move_card_from_discard_to_banish, player_key, fallen)
    end
    local seat = _seat_name(player_key)
    if type(pick) ~= "string" or pick == JonruSpells.HARVEST_NONE then
        _say("[Body Harvest] " .. seat .. " banishes " .. fallen .. " from the discard pile (no search)")
        return
    end
    local removed = JonruSpells.harvest_find(player_key, fallen, pick)
    if not removed then
        _say(
            "[Body Harvest] "
                .. seat
                .. " banishes "
                .. fallen
                .. " from the discard pile; "
                .. tostring(pick)
                .. " is no longer in the deck"
        )
        return
    end
    _say(
        "[Body Harvest] "
            .. seat
            .. " banishes "
            .. fallen
            .. " from the discard pile, searches the deck and reveals "
            .. removed
            .. " (added to the hand; the deck is shuffled)"
    )
end
