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
-- S221 / S222 (Mad Jonru stages 9-10):
--   Whispers from the Epitaph (channel, elite, 3): "Choose one (X is the number
--     of cards in your discard pile): * Look at the top X cards from your deck.
--     Add one to your hand and shuffle the rest into your deck. * An opponent
--     reveals X cards from their hand. You may choose one of the revealed cards
--     for them to discard." One mode slot; X is read when it resolves (the cast
--     card is in no pile then, so it never counts itself). Every choice is the
--     generic `ability_choice` (Templates.ability_choice: owned by the seat that
--     chooses, the bot's M5.ability_choice, the agent view's rows), marked
--     `data.step` = "keep" (the caster, hidden), "reveal" (the opponent, one
--     card per prompt) or "discard" (the caster, optional).
--   Lobotomy (swift, elite, 3): "As a player chooses a unit to activate but
--     before that unit is activated, choose a non-Seeker enemy. That enemy loses
--     all abilities until the end of the activation." Curse of Lethargy's window
--     (enemy_activation_start) with `any_seat`: the activating unit's opponent is
--     asked first, then its owner (SpellsSwift._activation_start_window). The
--     loss is EffectRegistry.lose_abilities / abilities_lost (the one predicate);
--     an activation-effect record owns the restore.
--
-- Rulings: docs/decisions.md ("Mad Jonru stage 8", "Mad Jonru deck stages 9-10").

JonruSpells = {}

JonruSpells.CHIMER = "Chimer Improvement"
JonruSpells.HARVEST = "Body Harvest"
JonruSpells.WHISPERS = "Whispers from the Epitaph"
JonruSpells.LOBOTOMY = "Lobotomy"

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
        -- S220: a defeat whose card went to hand (Everlasting Heart) left no card in the discard to harvest; S295
        -- (g112): nor did one Reaper's Edge banished.
        if type(da) == "table" and da.card_name == name and da.owner == pk and not da.to_hand and not da.banished then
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
        -- S321 (triage8 T8-L-E3): why, to the caster only (the deck is hidden): none answered, or none was chosen.
        local any = false
        for _, c in ipairs((State.players[player_key] and State.players[player_key].deck) or {}) do
            any = any or (JonruSpells.harvest_match(fallen, c) and true or false)
        end
        Spells.tell_seat(
            player_key,
            "[Body Harvest] no search: "
                .. (any and "you chose none" or ("your deck holds no unit that answers " .. fallen))
                .. "."
        )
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

-- =========================================================
-- Whispers from the Epitaph (S221)
-- =========================================================

local function _opponent(pk)
    return (pk == "player1") and "player2" or "player1"
end

---The distinct names of `list`, in first-seen order, and how many of each.
local function _distinct(list)
    local out, n = {}, {}
    for _, c in ipairs(list or {}) do
        if n[c] == nil then
            out[#out + 1] = c
            n[c] = 0
        end
        n[c] = n[c] + 1
    end
    return out, n
end

---`list` without one copy of each name in `taken` (a multiset difference).
local function _minus(list, taken)
    local left = {}
    for _, c in ipairs(taken or {}) do
        left[c] = (left[c] or 0) + 1
    end
    local out = {}
    for _, c in ipairs(list or {}) do
        if (left[c] or 0) > 0 then
            left[c] = left[c] - 1
        else
            out[#out + 1] = c
        end
    end
    return out
end

---Card-name options for an `ability_choice` (key = the name; "Name (x2)" for copies).
local function _name_options(list)
    local names, n = _distinct(list)
    local opts = {}
    for _, c in ipairs(names) do
        opts[#opts + 1] = { key = c, label = (n[c] > 1) and (c .. " (x" .. n[c] .. ")") or c }
    end
    return opts
end

local function _undriven(pk)
    return State.bot_undriven and State.bot_undriven(pk) or false
end

---S222 fix round (R2): may a line naming `pk`'s hidden card be sent to `pk`? Only online (State.hot_seat == false,
---where Bridge.tell prints to that seat's colour alone) and only to a human seat.
---@param pk string
---@return boolean
function JonruSpells.may_name_privately(pk)
    if State.hot_seat ~= false then
        return false
    end
    if State.is_bot and State.is_bot(pk) then
        return false
    end
    return true
end

JonruSpells.WHISPERS_LABELS = {
    look = "Look at the top X cards of your deck: add one to your hand, shuffle the rest into your deck",
    reveal = "An opponent reveals X cards from their hand: you may choose one of them for them to discard",
}

---X: the cards in `pk`'s discard pile now. Read when the spell resolves -- the cast card is held out of every pile
---until its tail puts it on the discard, so it never counts itself (ruling 9a).
---@param pk string
---@return number
function JonruSpells.whispers_x(pk)
    local p = State.players and State.players[pk]
    return #((p and p.discard) or {})
end

Spells.DEFINITIONS[JonruSpells.WHISPERS] = {
    spell_type = "channel",
    echo_cost = 3,
    effect = "whispers_epitaph",
    target_slots = {
        {
            kind = "mode",
            prompt = "Whispers from the Epitaph -- choose one (X = the cards in your discard pile)",
            options = function()
                return {
                    { value = "look", label = JonruSpells.WHISPERS_LABELS.look },
                    { value = "reveal", label = JonruSpells.WHISPERS_LABELS.reveal },
                }
            end,
        },
    },
}

---The look's apply: `keep` from `window` (the looked-at cards still on top of the deck) into the hand, the rest
---shuffled into the deck (Hunter's Sense's body: Spells._hunters_sense_apply -- the take's mirror shuffles). The kept
---card is named to the caster only when that cannot reach the other seat (JonruSpells.may_name_privately); the public
---line names nothing.
---@param pk string
---@param window string[]
---@param keep string
function JonruSpells.whispers_keep(pk, window, keep)
    local found = false
    for _, c in ipairs(window or {}) do
        if c == keep then
            found = true
        end
    end
    if not found then
        keep = window[1]
    end
    Spells._hunters_sense_apply(pk, window, keep)
    -- S222 fix round (R2): the kept card is named only where the line cannot reach the other seat (online, to a human
    -- caster: Bridge.tell prints to that colour alone). At a hot-seat table -- every game against a bot, and two
    -- humans at one screen -- Bridge.tell falls back to the public chat: no name there; the caster sees the card
    -- arrive in the hand.
    if JonruSpells.may_name_privately(pk) then
        Spells.tell_seat(pk, "[Whispers from the Epitaph] you add " .. tostring(keep) .. " to your hand.")
    end
    _say(
        "[Whispers from the Epitaph] "
            .. _seat_name(pk)
            .. " adds one of the "
            .. #window
            .. " cards looked at to their hand and shuffles the rest into the deck."
    )
end

---Is the top of `pk`'s deck still `window`, in order?
local function _top_is(pk, window)
    local deck = State.players[pk].deck or {}
    for i, c in ipairs(window) do
        if deck[i] ~= c then
            return false
        end
    end
    return true
end

---The "keep" prompt over `window` (or the only card, with no question). Calls `finish` once.
local function _whispers_keep_prompt(pk, window, finish)
    if #window == 0 then
        finish()
        return
    end
    local names = _distinct(window)
    if #names == 1 or _undriven(pk) then
        JonruSpells.whispers_keep(pk, window, window[1])
        finish()
        return
    end
    Templates.ability_choice({
        player_key = pk,
        source = JonruSpells.WHISPERS,
        card_name = JonruSpells.WHISPERS,
        -- S222 fix round (R7): the HUD paints the title only (UI_Decision._show_ability_choice)
        title = "Whispers from the Epitaph: add one of the top "
            .. #window
            .. " cards of your deck to your hand (the rest are shuffled in)",
        text = "You look at the top "
            .. #window
            .. " cards of your deck. Add one to your hand; the rest are shuffled in",
        options = _name_options(window),
        default = window[1],
        mandatory = true,
        data = { step = "keep", caster = pk, window = window },
        on_choice = function(key)
            if _top_is(pk, window) then
                JonruSpells.whispers_keep(pk, window, key or window[1])
            else
                _say("[Whispers from the Epitaph] the top of the deck changed since the look: nothing is added.")
            end
            finish()
        end,
    })
end

---Mode "look". Calls `finish` once.
function JonruSpells.whispers_look(pk, x, finish)
    local seat = _seat_name(pk)
    if x <= 0 then
        _say("[Whispers from the Epitaph] " .. seat .. "'s discard pile is empty (X = 0): no card is looked at.")
        finish()
        return
    end
    local top = Phases._peek_top(pk, x)
    if #top == 0 then
        _say("[Whispers from the Epitaph] " .. seat .. "'s deck is empty: no card is looked at.")
        finish()
        return
    end
    _say(
        "[Whispers from the Epitaph] "
            .. seat
            .. " looks at the top "
            .. #top
            .. " card"
            .. ((#top == 1) and "" or "s")
            .. " of their deck (X = "
            .. x
            .. ")."
    )
    if not (Legacies and Legacies.fire_cards_peeked) then
        _whispers_keep_prompt(pk, top, finish)
        return
    end
    -- Ark's Vision ("whenever you look at one or more cards from the top of your deck"): offered first; a card it
    -- draws leaves the look, and the keep is chosen from what remains (Hunter's Sense's S140 order).
    Legacies.fire_cards_peeked(pk, top, "whispers_epitaph", function(payload)
        local rec = payload and payload.arks_vision
        local window = {}
        for i, c in ipairs(top) do
            if not (rec and rec.drawn and rec.index == i) then
                window[#window + 1] = c
            end
        end
        if not _top_is(pk, window) then
            _say("[Whispers from the Epitaph] the top of the deck changed since the look: nothing is added.")
            finish()
            return
        end
        _whispers_keep_prompt(pk, window, finish)
    end, { replaces_window = true })
end

---The caster's optional discard over `revealed` (the opponent's revealed cards). Calls `finish` once.
local function _whispers_discard_prompt(pk, opp, revealed, finish)
    local function apply(key)
        local hand = State.players[opp].hand or {}
        local held = false
        for _, c in ipairs(hand) do
            if c == key then
                held = true
            end
        end
        if type(key) ~= "string" or key == "none" or not held then
            _say(
                "[Whispers from the Epitaph] "
                    .. _seat_name(pk)
                    .. " has "
                    .. _seat_name(opp)
                    .. " discard none of them."
            )
            finish()
            return
        end
        if Phases._discard_from_hand(opp, key) and Bridge and Bridge.discard_hand_card_with_retry then
            pcall(Bridge.discard_hand_card_with_retry, opp, key, JonruSpells.WHISPERS)
        end
        _say(
            "[Whispers from the Epitaph] "
                .. _seat_name(pk)
                .. " chooses "
                .. key
                .. ": "
                .. _seat_name(opp)
                .. " discards it."
        )
        finish()
    end
    if _undriven(pk) then
        apply(nil)
        return
    end
    local opts = _name_options(revealed)
    opts[#opts + 1] = { key = "none", label = "Discard none of them", decline = true }
    Templates.ability_choice({
        player_key = pk,
        source = JonruSpells.WHISPERS,
        card_name = JonruSpells.WHISPERS,
        title = "Whispers from the Epitaph: "
            .. _seat_name(opp)
            .. " revealed "
            .. table.concat(revealed, ", ")
            .. " -- you may choose one for them to discard",
        text = _seat_name(opp)
            .. " revealed "
            .. table.concat(revealed, ", ")
            .. ". You may choose one for them to discard",
        options = opts,
        default = "none",
        data = { step = "discard", caster = pk, opponent = opp, revealed = revealed },
        on_choice = apply,
    })
end

---Mode "reveal". The opponent chooses the X cards (one prompt per card, at their seat); the revealed cards are
---public. Calls `finish` once.
function JonruSpells.whispers_reveal(pk, x, finish)
    local opp = _opponent(pk)
    local seat, oseat = _seat_name(pk), _seat_name(opp)
    local hand = (State.players[opp] and State.players[opp].hand) or {}
    if x <= 0 then
        _say(
            "[Whispers from the Epitaph] "
                .. seat
                .. "'s discard pile is empty (X = 0): "
                .. oseat
                .. " reveals nothing."
        )
        finish()
        return
    end
    if #hand == 0 then
        _say("[Whispers from the Epitaph] " .. oseat .. " has no card in hand to reveal.")
        finish()
        return
    end
    local need = math.min(x, #hand)
    local revealed = {}
    local function done_revealing()
        _say(
            "[Whispers from the Epitaph] "
                .. oseat
                .. " reveals "
                .. #revealed
                .. " card"
                .. ((#revealed == 1) and "" or "s")
                .. " (X = "
                .. x
                .. "): "
                .. table.concat(revealed, ", ")
                .. "."
        )
        _whispers_discard_prompt(pk, opp, revealed, finish)
    end
    if need >= #hand then
        for _, c in ipairs(hand) do
            revealed[#revealed + 1] = c
        end
        done_revealing()
        return
    end
    local function ask()
        local left = _minus(State.players[opp].hand or {}, revealed)
        if #revealed >= need or #left == 0 then
            done_revealing()
            return
        end
        -- S222 fix round (R6): one card name left (copies of it count once) is no question -- as the keep prompt.
        if _undriven(opp) or #_distinct(left) == 1 then
            revealed[#revealed + 1] = left[1]
            ask()
            return
        end
        Templates.ability_choice({
            player_key = opp,
            source = JonruSpells.WHISPERS,
            card_name = JonruSpells.WHISPERS,
            title = "Whispers from the Epitaph ("
                .. seat
                .. "'s spell): reveal a card from your hand ("
                .. (#revealed + 1)
                .. " of "
                .. need
                .. "); "
                .. seat
                .. " may then make you discard one revealed card",
            text = seat
                .. " cast Whispers from the Epitaph: reveal "
                .. need
                .. " cards from your hand, one at a time; "
                .. seat
                .. " may then choose one of them for you to discard",
            options = _name_options(left),
            default = left[1],
            mandatory = true,
            data = { step = "reveal", caster = pk, opponent = opp, need = need, revealed = _minus(revealed, {}) },
            on_choice = function(key)
                local fresh = _minus(State.players[opp].hand or {}, revealed)
                local pick = fresh[1]
                for _, c in ipairs(fresh) do
                    if c == key then
                        pick = key
                    end
                end
                if pick == nil then
                    done_revealing()
                    return
                end
                revealed[#revealed + 1] = pick
                ask()
            end,
        })
    end
    ask()
end

Spells._resolvers["whispers_epitaph"] = function(_def, targets, player_key, resolver_done)
    local ran = false
    local function finish()
        if ran then
            return
        end
        ran = true
        if resolver_done then
            resolver_done()
        end
    end
    local mode = targets and targets[1]
    if not (State.players and State.players[player_key]) or (mode ~= "look" and mode ~= "reveal") then
        _say("[Whispers from the Epitaph] no mode was chosen -- nothing happens.")
        return
    end
    local x = JonruSpells.whispers_x(player_key)
    local ok, err = pcall(function()
        if mode == "look" then
            JonruSpells.whispers_look(player_key, x, finish)
        else
            JonruSpells.whispers_reveal(player_key, x, finish)
        end
    end)
    if not ok then
        _say("[Whispers from the Epitaph] the spell could not resolve (" .. tostring(err) .. ").")
        finish()
    end
    return true
end

-- A MANDATORY Whispers prompt lost to a reload (Flow class B, Templates.settle_lost_choice): the keep is made with the
-- fallback (the first card looked at) when the top is still those cards; a reveal is not made (nothing moves -- the
-- rest of the effect is lost, as every class-B prompt's; the cast card is in the discard by its tail record).
Templates.ABILITY_CHOICE_SETTLE[JonruSpells.WHISPERS] = function(ctx, key)
    local data = type(ctx) == "table" and type(ctx.data) == "table" and ctx.data or nil
    if not (data and data.step == "keep" and type(data.caster) == "string" and type(data.window) == "table") then
        return false
    end
    local pk, window = data.caster, data.window
    if not (State.players and State.players[pk]) or #window == 0 or not _top_is(pk, window) then
        return false
    end
    JonruSpells.whispers_keep(pk, window, key)
    return true
end

-- =========================================================
-- Lobotomy (S222)
-- =========================================================

---Is `uid` a Seeker unit?
local function _is_seeker(uid)
    local u = State.units[uid]
    local c = u and CARD_DB and CARD_DB[u.card_name]
    return c ~= nil and c.card_type == "seeker"
end

Spells.DEFINITIONS[JonruSpells.LOBOTOMY] = {
    spell_type = "swift",
    echo_cost = 3,
    effect = "lobotomy",
    -- "As a player chooses a unit to activate": either seat (ruling 10a) -- the
    -- activating unit's opponent in the window's printed pass, its owner in the
    -- any-seat pass (SpellsSwift._activation_start_window).
    timing = { window = "enemy_activation_start", any_seat = true },
    target_slots = {
        {
            kind = "unit",
            filter = "enemies",
            card_type_exclude = "seeker",
            prompt = "Lobotomy -- which non-Seeker enemy loses all abilities until the end of the activation?",
        },
    },
}

---The end of the loss (the activation's end, an abandoned record): the abilities come back. Said once.
---S222 fix rounds (R5, D3): a unit LEAVING PLAY gets nothing back -- a defeat, Gift of Flesh, Decree of Valcaris,
---Deadly Bargain, a return to hand, the Everlasting Heart: each abandons the activation's records through
---State.end_activation_if_active while the unit is still in State.units (and most after deregister_unit). The one
---test is State.is_leaving_play: the mark is cleared, nothing is registered (no Max Health delta to a parked
---standee) and nothing is said. A unit that left before the activation ended is not in State.units: nothing either.
---@param uid any
function JonruSpells.lobotomy_end(uid)
    if type(uid) ~= "string" then
        return
    end
    local u = State.units[uid]
    if not u then
        return
    end
    if State.is_leaving_play and State.is_leaving_play(uid) then
        u.abilities_lost = nil
        return
    end
    -- S222 second fix pass (N1): a Soul Mimicry copy taken during the loss ends with this activation too, and its
    -- restore (priority 3) ungrants it right after this one: it is not registered here at all.
    local mark = SoulMimicry and SoulMimicry.MARK
    local function sm_copy(skill)
        return mark ~= nil
            and type(skill) == "table"
            and type(skill.granted_by) == "string"
            and skill.granted_by:find(mark, 1, true) ~= nil
    end
    if EffectRegistry.restore_abilities(uid, sm_copy) then
        _say("[Lobotomy] " .. tostring(u and u.card_name or uid) .. " regains its abilities.")
    end
end

-- The record (Spells.arm_activation_effect): data = { target_id }. The builder re-asserts the mark (a reload keeps it
-- on the serialized unit anyway) and owns the restore at the activation's end; the abandon restores too.
Spells._effect_base_sid["lobotomy"] = function(d)
    return "spell:lobotomy:" .. tostring(d.target_id)
end
Spells._effect_builders["lobotomy"] = function(rec)
    local tid = rec.data.target_id
    if type(tid) ~= "string" then
        error("lobotomy record without target_id")
    end
    local u = State.units[tid]
    if u then
        u.abilities_lost = true
    end
    -- S222 fix round (R1): priority 1, before EVERY other on_activation_end handler. At priority 3 this unowned
    -- handler ran after every OWNED priority-3 one (Events' section 14.4 buckets: the initiative seat, the other seat,
    -- then unowned), so Soul Mimicry's restore read the unit while it was still marked: Man-at-Arms absent, an item
    -- shed for good. The handlers of this event that read a unit's abilities -- Soul Mimicry's restore (its
    -- shed_excess_items reads Man-at-Arms) and, through ungrant_skill's Max Health sync, the ungrants of Necrophage,
    -- Soul Tethering, Chimer Improvement, Raptor's Lift and Graft's passive -- all sit at priority 3 or 4, and the only
    -- priority-2 one (Runefold Acquisition's flag) reads none.
    Events.on("on_activation_end", function()
        JonruSpells.lobotomy_end(tid)
    end, {
        source_id = rec.sid,
        priority = 1,
    })
end
Spells._effect_abandon["lobotomy"] = function(rec)
    JonruSpells.lobotomy_end(rec.data and rec.data.target_id)
end

---Apply Lobotomy from caster `pk` to `uid`: the record, then the loss (a lost Max Health can defeat the unit: `done`
---runs after that defeat settles). false (and `done` called) when `uid` is no non-Seeker enemy of `pk`.
---@param pk string
---@param uid any
---@param done function|nil
---@return boolean
function JonruSpells.lobotomize(pk, uid, done)
    local u = type(uid) == "string" and State.units[uid] or nil
    if not u or u.owner == pk or _is_seeker(uid) then
        _say("[Lobotomy] no non-Seeker enemy to choose -- nothing happens.")
        if done then
            done()
        end
        return false
    end
    local name = tostring(u.card_name or uid)
    if EffectRegistry.abilities_lost(uid) then
        _say("[Lobotomy] " .. name .. " has already lost all its abilities this activation.")
        if done then
            done()
        end
        return false
    end
    _say(
        "[Lobotomy] "
            .. name
            .. " ("
            .. _seat_name(u.owner)
            .. ") loses all its abilities until the end of the activation."
    )
    Spells.arm_activation_effect("lobotomy", { target_id = uid })
    -- Frenzied was read when the activation began (Actions.begin_activation's snapshot): a unit that lost it is not
    -- compelled to charge.
    local act = State.current_activation
    if type(act) == "table" and act.unit_id == uid then
        act.frenzied_must_charge = false
    end
    EffectRegistry.lose_abilities(uid, done)
    return true
end

SpellsSwift._swift_resolvers["lobotomy"] = function(_def, targets, player_key, _trigger_context, resolver_done)
    local uid = targets and targets[1]
    if uid == nil then
        -- Voided (Spell Immunity) or no target handed.
        _say("[Lobotomy] the spell has no target -- nothing happens.")
        return
    end
    local ran = false
    JonruSpells.lobotomize(player_key, uid, function()
        if ran then
            return
        end
        ran = true
        if resolver_done then
            resolver_done()
        end
    end)
    return true
end

-- =========================================================
-- Expropriate (S223, Mad Jonru stage 11)
-- =========================================================
--
-- "As a spell is played, banish a card of its rank from your discard pile. If you do, cancel that spell, then you may
-- play that spell without spending echo." A reaction in the spell_play window (the counters' window: the caster's
-- opponent answers, so only an opponent's spell -- ruling 22). One card_name slot over the reactor's own discard,
-- filtered on the played spell's printed rank (any card type). The resolver banishes the card (State.banish_cards:
-- Echoing, Salvage the Flesh), marks the window's context (the reactive door cancels the trigger off it) and queues
-- the replay step (Spells.queue_after_cancel), which the played spell's door runs once the cancelled card is in its
-- owner's discard pile: an `ability_choice` at the Expropriate seat, then Spells.cast_from_discard -- free, any rank,
-- a channel as RB p14's extra channel (any activation, not counted toward the limit), its own targets, and the card
-- back to its owner's discard pile afterwards (never banished). A reaction-only spell is cancelled but not replayed.

JonruSpells.EXPROPRIATE = "Expropriate"

---The printed rank of card `name`, or nil.
---@param name any
---@return string|nil
function JonruSpells.rank_of(name)
    local c = type(name) == "string" and CARD_DB and CARD_DB[name] or nil
    return type(c) == "table" and type(c.rank) == "string" and c.rank or nil
end

---The cards (distinct names, sorted) in `pk`'s discard pile that share `spell`'s printed rank.
---@param pk string
---@param spell string|nil
---@return string[]
function JonruSpells.expropriate_fodder(pk, spell)
    local rank = JonruSpells.rank_of(spell)
    local out, seen = {}, {}
    if not rank then
        return out
    end
    local p = State.players and State.players[pk]
    for _, c in ipairs((p and p.discard) or {}) do
        if not seen[c] and JonruSpells.rank_of(c) == rank then
            seen[c] = true
            out[#out + 1] = c
        end
    end
    table.sort(out)
    return out
end

Spells.DEFINITIONS[JonruSpells.EXPROPRIATE] = {
    spell_type = "swift",
    echo_cost = 5,
    effect = "expropriate",
    timing = {
        window = "spell_play",
        filter = function(ctx)
            return type(ctx) == "table" and JonruSpells.rank_of(ctx.card_name) ~= nil
        end,
    },
    target_slots = {
        {
            kind = "card_name",
            source = "discard",
            source_owner = "caster",
            prompt = "Expropriate -- banish which card of the spell's rank from your discard pile?",
            card_filter = function(_card, name, _answers, _per_slot, _pk, trigger_context)
                local spell = type(trigger_context) == "table" and trigger_context.card_name or nil
                local rank = JonruSpells.rank_of(spell)
                return rank ~= nil and JonruSpells.rank_of(name) == rank
            end,
        },
    },
}

---The cast_from_discard options of the replay (ruling 22): free, any rank, RB p14's extra channel, home afterwards.
JonruSpells.REPLAY_OPTS = {
    source = JonruSpells.EXPROPRIATE,
    free = true,
    extra_channel = true,
    grant_extra = true,
    any_rank = true,
    banish_after = false,
}

---Why the Expropriate seat `by` cannot replay `name` from `owner`'s discard pile now (nil: it can).
---@param by string
---@param owner string
---@param name string
---@return string|nil
function JonruSpells.replay_refusal(by, owner, name)
    if SpellsSwift and SpellsSwift.is_reaction_only and SpellsSwift.is_reaction_only(name) then
        return "a reaction is cancelled but cannot be played again"
    end
    return Spells.cast_from_discard_refusal(by, owner, name, JonruSpells.REPLAY_OPTS)
end

SpellsSwift._swift_resolvers["expropriate"] = function(_def, targets, player_key, trigger_context, _resolver_done)
    local spell = type(trigger_context) == "table" and trigger_context.card_name or nil
    local caster = type(trigger_context) == "table" and trigger_context.player_key or nil
    local pick = targets and targets[1]
    local seat = _seat_name(player_key)
    local rank = JonruSpells.rank_of(spell)
    if type(pick) ~= "string" or not rank or JonruSpells.rank_of(pick) ~= rank then
        _say("[Expropriate] " .. seat .. " banishes nothing -- " .. tostring(spell) .. " is not cancelled.")
        return
    end
    if not State.can_banish_to(player_key) or not _take_from_discard(player_key, pick) then
        _say(
            "[Expropriate] "
                .. pick
                .. " is no longer in "
                .. seat
                .. "'s discard pile -- "
                .. tostring(spell)
                .. " is not cancelled."
        )
        return
    end
    State.banish_cards(player_key, player_key, pick, { from = "discard", source = JonruSpells.EXPROPRIATE })
    if Bridge and Bridge.move_card_from_discard_to_banish then
        pcall(Bridge.move_card_from_discard_to_banish, player_key, pick)
    end
    trigger_context._expropriated = { by = player_key }
    _say(
        "[Expropriate] "
            .. seat
            .. " banishes "
            .. pick
            .. " ("
            .. rank
            .. ") from the discard pile: "
            .. tostring(spell)
            .. " is cancelled."
    )
    if type(caster) == "string" then
        Spells.queue_after_cancel({ kind = "expropriate", caster = caster, card = spell, by = player_key })
    end
end

---The replay step (Spells.AFTER_CANCEL.expropriate): `e` = { caster, card, by, owner }. The offer, then the cast; or
---a said refusal. `cont` once, after the replay settles.
---@param e table
---@param cont function
function JonruSpells.expropriate_replay(e, cont)
    local by, owner, name = e.by, e.owner or e.caster, e.card
    local seat = _seat_name(by)
    local why = JonruSpells.replay_refusal(by, owner, name)
    if why then
        _say("[Expropriate] " .. seat .. " cannot play " .. tostring(name) .. ": " .. why .. ".")
        cont()
        return
    end
    if _undriven(by) then
        cont()
        return
    end
    local act = State.current_activation
    Templates.ability_choice({
        player_key = by,
        source = JonruSpells.EXPROPRIATE,
        card_name = JonruSpells.EXPROPRIATE,
        title = "Expropriate: play " .. tostring(name) .. " without spending echo?",
        text = tostring(name)
            .. " is cancelled. You may play it now, free, with your own choices (a channel does not count toward"
            .. " your channel limit); it then goes back to its owner's discard pile.",
        options = {
            { key = "replay", label = "Play " .. tostring(name) .. " (no echo)" },
            { key = "decline", label = "Decline", decline = true },
        },
        default = "decline",
        data = { spell = name, owner = owner, caster = e.caster },
        live = function()
            return State.current_activation == act
        end,
        on_choice = function(key)
            if key ~= "replay" then
                _say("[Expropriate] " .. seat .. " does not play " .. tostring(name) .. ".")
                cont()
                return
            end
            _say("[Expropriate] " .. seat .. " plays " .. tostring(name) .. " without spending echo.")
            -- S224 fix round (F5): a replay cancelled by another Expropriate is replayed in turn (a ping-pong); the
            -- innermost replay says where the card goes, the outer ones stay quiet (one line per card)
            local said_before = JonruSpells._home_lines
            Spells.cast_from_discard(by, owner, name, JonruSpells.REPLAY_OPTS, function(r)
                if type(r) == "table" and r.valid ~= false and JonruSpells._home_lines == said_before then
                    JonruSpells._home_lines = JonruSpells._home_lines + 1
                    _say("[Expropriate] " .. tostring(name) .. " goes back to its owner's discard pile.")
                end
                cont()
            end)
        end,
    })
end

---S224 fix round (F5): how many "goes back to its owner's discard pile" lines were said (a counter, never reset: only
---its change across one replay is read).
JonruSpells._home_lines = JonruSpells._home_lines or 0

Spells.AFTER_CANCEL["expropriate"] = JonruSpells.expropriate_replay

-- =========================================================
-- Jonru's Mastercraft (S224, Mad Jonru stage 12)
-- =========================================================
--
-- "Choose an ally you own and any number of other allies you own within 3 inches of it. Defeat those allies and
-- search your deck for a unit that costs up to the total cost of the allies defeated this way. If you do, play it
-- without spending echo and deploy it in the first chosen unit's place equipped with any attachments that unit had.
-- Shuffle your deck." Slots: [1] the first ally (Triumph Over Weakness's: owned, not mid-defeat; the Seeker allowed --
-- S224 fix round: a defeated Seeker returns to its Seeker zone, the opponent gains its cost);
-- [2] "alone" / "more" (skipped as "alone" when no other ally qualifies -- the seat's multi-pick needs a click);
-- [3] the other allies (owned, within 3" with line of effect of the first: Movement.is_within; the Seeker allowed --
-- ruling 25b); [4] the deck pick (optional; "" = none), a unit costing up to the chosen allies' printed costs. The
-- resolver defeats the others one at a time (real defeats: mastery, defeat triggers), then the first with Triumph's
-- successor (Combat.process_defeat opts.successor; ConvokeFallen.deploy_in_place from the deck: the kit moves where
-- the unit can carry it, Drained arrives exhausted). The cap is re-read then: the allies actually defeated. The deck
-- is shuffled whatever happens.

JonruSpells.MASTERCRAFT = "Jonru's Mastercraft"
JonruSpells.MASTERCRAFT_RANGE = 3
JonruSpells.MASTERCRAFT_NONE = ""

---Why `uid` cannot be Mastercraft's FIRST ally for `pk` (nil: it can): Triumph Over Weakness's refusal.
---@return string|nil
function JonruSpells.mastercraft_first_refusal(uid, pk)
    return NartakSpells.triumph_ally_refusal(uid, pk)
end

---Can `uid` be one of the OTHER allies defeated with first ally `first` for `pk`? Owned (not only controlled), not
---the first, not mid-defeat, within 3" of the first with line of effect. The Seeker may be one (ruling 25b).
---@return boolean
function JonruSpells.mastercraft_other_ok(uid, first, pk)
    local u = type(uid) == "string" and State.units[uid] or nil
    if not u or uid == first or type(first) ~= "string" or not State.units[first] then
        return false
    end
    if u.owner ~= pk or (u._entrapped_true_owner ~= nil and u._entrapped_true_owner ~= pk) or u._defeating then
        return false
    end
    local ok, within = pcall(Movement.is_within, uid, first, JonruSpells.MASTERCRAFT_RANGE)
    return ok and within == true
end

---The other allies that may join first ally `first` (sorted ids).
---@return string[]
function JonruSpells.mastercraft_others(first, pk)
    local out = {}
    for uid in pairs(State.units or {}) do
        if JonruSpells.mastercraft_other_ok(uid, first, pk) then
            out[#out + 1] = uid
        end
    end
    table.sort(out)
    return out
end

---The total printed cost of the units `ids` (each once; missing units count 0).
---@param ids table
---@return number
function JonruSpells.mastercraft_total(ids)
    local total, seen = 0, {}
    for _, id in ipairs(ids or {}) do
        local u = type(id) == "string" and not seen[id] and State.units[id] or nil
        if u then
            seen[id] = true
            total = total + Config.printed_echo_cost(u.card_name)
        end
    end
    return total
end

---Is `name` a unit card that costs up to `cap`?
---@return boolean
function JonruSpells.mastercraft_fits(name, cap)
    local c = type(name) == "string" and CARD_DB and CARD_DB[name] or nil
    return type(c) == "table" and c.card_type == "unit" and type(cap) == "number" and Config.printed_echo_cost(c) <= cap
end

---The chosen allies from a walk's per-slot answers: slot 1 and slot 3.
local function _chosen(answers, per_slot)
    local ids = {}
    if type(per_slot) == "table" and type(per_slot[1]) == "table" then
        for _, v in ipairs(per_slot[1]) do
            ids[#ids + 1] = v
        end
        for _, v in ipairs(type(per_slot[3]) == "table" and per_slot[3] or {}) do
            ids[#ids + 1] = v
        end
    elseif type(answers) == "table" then
        ids[1] = answers[1]
    end
    return ids
end

Spells.DEFINITIONS[JonruSpells.MASTERCRAFT] = {
    spell_type = "channel",
    echo_cost = 3,
    effect = "jonru_mastercraft",
    -- The slot-1 sugar for the readers that never see target_slots (Triumph's shape).
    target_filter = "owned_allies",
    target_slots = {
        {
            kind = "unit",
            filter = "owned_allies",
            candidate_filter = function(uid, _answers, _per_slot, pk)
                return JonruSpells.mastercraft_first_refusal(uid, pk or State.active_player) == nil
            end,
            prompt = "Jonru's Mastercraft -- defeat which ally you own first (the new unit takes its place)?",
        },
        {
            kind = "mode",
            skip = function(answers, _per_slot, _tctx, pk)
                return #JonruSpells.mastercraft_others(answers and answers[1], pk or State.active_player) == 0
            end,
            skip_value = "alone",
            options = {
                { value = "alone", label = "Only that ally" },
                { value = "more", label = 'Also other allies you own within 3" of it' },
            },
            prompt = "Jonru's Mastercraft -- defeat other allies within 3 inches too?",
        },
        {
            kind = "unit",
            optional = true,
            filter = function(answers)
                return (answers and answers[2] == "more") and "owned_allies" or nil
            end,
            candidate_filter = function(uid, answers, _per_slot, pk)
                return JonruSpells.mastercraft_other_ok(uid, answers and answers[1], pk or State.active_player)
            end,
            max_targets = function(answers, _per_slot, _tctx, pk)
                return math.max(1, #JonruSpells.mastercraft_others(answers and answers[1], pk or State.active_player))
            end,
            prompt = "Jonru's Mastercraft -- which other allies within 3\" of it are defeated too?",
        },
        {
            kind = "card_name",
            source = "deck",
            source_owner = "caster",
            optional = true,
            decline_skips = true,
            skip_value = JonruSpells.MASTERCRAFT_NONE,
            prompt = "Jonru's Mastercraft -- search your deck: which unit to play in its place? (Cancel = none)",
            card_filter = function(_card, name, answers, per_slot)
                return JonruSpells.mastercraft_fits(name, JonruSpells.mastercraft_total(_chosen(answers, per_slot)))
            end,
        },
    },
}

-- [1] the first ally, [2] the mode, [3..n-1] the others, [n] the pick. All-or-nothing (Triumph's filing).
Spells.ANCHOR_TARGET_EFFECTS.jonru_mastercraft = true

---Parse the resolver's targets.
---@return string|nil first
---@return string[] others
---@return string|nil pick
function JonruSpells.mastercraft_parse(targets)
    local first = targets and targets[1]
    local others = {}
    local n = type(targets) == "table" and #targets or 0
    local pick = n >= 3 and targets[n] or nil
    for i = 3, n - 1 do
        if type(targets[i]) == "string" and targets[i] ~= "" then
            others[#others + 1] = targets[i]
        end
    end
    return first, others, pick
end

local function _in_deck(pk, name)
    for _, c in ipairs((State.players[pk] or {}).deck or {}) do
        if c == name then
            return true
        end
    end
    return false
end

local function _shuffle(pk)
    Phases.shuffle_deck_if_synced(pk, "[Jonru's Mastercraft] the deck is shuffled")
end

Spells._resolvers["jonru_mastercraft"] = function(_def, targets, player_key, resolver_done)
    local first, others, pick = JonruSpells.mastercraft_parse(targets)
    local function done()
        if resolver_done then
            resolver_done()
        end
    end
    local why = JonruSpells.mastercraft_first_refusal(first, player_key)
    if why then
        local u = type(first) == "string" and State.units[first] or nil
        _say(
            "[Jonru's Mastercraft] " .. tostring(u and u.card_name or first) .. " " .. why .. " -- nothing is defeated."
        )
        _shuffle(player_key)
        done()
        return resolver_done ~= nil or nil
    end
    local first_name = tostring(State.units[first].card_name)
    -- Re-read at resolution: an ally no longer within 3" (or gone) is not defeated.
    local list = {}
    for _, id in ipairs(others) do
        if JonruSpells.mastercraft_other_ok(id, first, player_key) then
            list[#list + 1] = id
        else
            _say("[Jonru's Mastercraft] " .. tostring(id) .. ' is no longer an ally within 3" -- it is not defeated.')
        end
    end
    table.sort(list)
    local names = { first_name }
    for _, id in ipairs(list) do
        names[#names + 1] = tostring(State.units[id].card_name)
    end
    -- S224 fix round (F3): the deck pick is the caster's private choice until the unit is deployed (a played unit is
    -- public); before that every line says only that the deck is searched, so a pick that is never deployed stays
    -- unknown to the opponent.
    _say(
        "[Jonru's Mastercraft] "
            .. _seat_name(player_key)
            .. " defeats "
            .. table.concat(names, ", ")
            .. " and searches the deck."
    )
    local defeated_cost = 0
    local function cost_if_gone(id, name)
        if not State.units[id] then
            defeated_cost = defeated_cost + Config.printed_echo_cost(name)
        end
    end
    local function defeat_first()
        local ally = State.units[first]
        if not ally then
            _say("[Jonru's Mastercraft] " .. first_name .. " is gone -- nothing takes its place.")
            _shuffle(player_key)
            done()
            return
        end
        local successor = nil
        if type(pick) == "string" and pick ~= JonruSpells.MASTERCRAFT_NONE then
            successor = { owner = player_key, card_name = pick, source = JonruSpells.MASTERCRAFT }
            local function cap()
                return defeated_cost + Config.printed_echo_cost(first_name)
            end
            function successor.can_take_place(dead_id, dead_unit)
                return _in_deck(player_key, pick)
                    and JonruSpells.mastercraft_fits(pick, cap())
                    and ConvokeFallen.place_point(dead_id, dead_unit) ~= nil
            end
            function successor.run(dead_id, dead_unit)
                if not _in_deck(player_key, pick) then
                    _say("[Jonru's Mastercraft] the unit found is no longer in the deck -- nothing is deployed.")
                    _shuffle(player_key)
                    return nil
                end
                if not JonruSpells.mastercraft_fits(pick, cap()) then
                    _say(
                        "[Jonru's Mastercraft] the unit found costs more than the allies defeated, which cost "
                            .. tostring(cap())
                            .. " in total -- it is not deployed and stays in the deck."
                    )
                    _shuffle(player_key)
                    return nil
                end
                local new_id, fail, moved, refused = ConvokeFallen.deploy_in_place({
                    pk = player_key,
                    card_name = pick,
                    source = "deck",
                    dead_id = dead_id,
                    dead_unit = dead_unit,
                    after_deploy = function()
                        Phases.shuffle_deck_after_take(
                            player_key,
                            pick,
                            "[Jonru's Mastercraft] " .. pick .. " is on the battlefield"
                        )
                    end,
                })
                if fail == "no_room" then
                    _say(
                        "[Jonru's Mastercraft] there is no room within 1\" of "
                            .. first_name
                            .. "'s position -- the unit found is not deployed and stays in the deck."
                    )
                    _shuffle(player_key)
                    return nil
                end
                if not new_id then
                    _say("[Jonru's Mastercraft] the unit found is not deployed (" .. tostring(fail) .. ").")
                    _shuffle(player_key)
                    return nil
                end
                local nu = State.units[new_id]
                _say(
                    "[Jonru's Mastercraft] "
                        .. first_name
                        .. " is replaced by "
                        .. pick
                        .. " from the deck (no echo"
                        .. ((nu and nu.exhausted) and ", exhausted" or "")
                        .. ")"
                        .. ConvokeFallen.kit_words(moved, refused)
                        .. "."
                )
                return new_id
            end
        end
        ally._mastercraft_in_flight = { by = player_key, replacement = successor and pick or nil }
        Combat.process_defeat(first, nil, function()
            if not successor then
                _shuffle(player_key)
            end
            done()
        end, { successor = successor })
    end
    local i = 0
    local function next_other()
        i = i + 1
        local id = list[i]
        if not id then
            defeat_first()
            return
        end
        local u = State.units[id]
        if not u or u._defeating then
            next_other()
            return
        end
        local name = u.card_name
        u._mastercraft_in_flight = { by = player_key }
        Combat.process_defeat(id, nil, function()
            cost_if_gone(id, name)
            next_other()
        end)
    end
    next_other()
    return resolver_done ~= nil or nil
end

---The reload notice for a Mastercraft defeat caught mid-way (Flow's defeat sweep finishes it with no successor): the
---unit is not deployed and stays in the deck (never named: F3); the spell does not finish. Prints nothing for a unit
---without the mark.
---@param unit table
function JonruSpells.reload_settle_notice(unit)
    local mark = type(unit) == "table" and unit._mastercraft_in_flight or nil
    if type(mark) ~= "table" or not printToAll then
        return
    end
    local dead = tostring(unit.card_name or "the ally")
    local what = dead .. " is defeated"
    if type(mark.replacement) == "string" then
        what = what .. ", but the unit found is not deployed and stays in the deck"
    end
    printToAll(
        "Reloaded: "
            .. _seat_name(mark.by)
            .. "'s Jonru's Mastercraft was caught mid-defeat by the reload: "
            .. what
            .. "; the spell does not finish (the card is in the discard, its echo stays spent).",
        { r = 1, g = 0.7, b = 0.4 }
    )
end
