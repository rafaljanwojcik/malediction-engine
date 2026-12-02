-- Reinforcement-pack spells, batch B (S78, D-3 batch 4, builder P2): Salvage,
-- Demand Confession, Triumvirate Liturgy, Choice of Malady.
--
-- Each def here is the card's ONLY definition in Spells.DEFINITIONS (the S34
-- data-only `effect = "unimplemented"` stubs were deleted from spells.lua at the
-- S78 merge) and registers its resolver in Spells._resolvers. Loaded after
-- effects/spells.lua and effects/spells_swift.lua (lua/_build_order.txt).
--
-- Delegated rulings (S78), as implemented:
--   SV-a  Salvage mills min(2, #deck) cards off the TOP of the caster's deck
--         into their discard (an empty deck mills nothing; a mill is not a
--         draw, so deck_empty_loss is never set here), mirrored onto the table
--         by Phases.mirror_deck_takes_no_shuffle (a failed take is repaired to
--         the deck top and is NOT reported as discarded). on_card_discarded
--         fires per milled card (source "salvage", the Molech's Augury
--         precedent: Cursed Resolve sees a discard). Then the caster may
--         return ONE card from the WHOLE discard pile -- the milled cards
--         included -- whose CARD_DB rank is basic or elite and whose card_type
--         is not "unit" (seekers are legendary, so never offered). The cast
--         Salvage card itself is in NO pile while it resolves (S138: held out
--         of the hand, Spells.hold_cast_card; the spell tail puts it on the
--         discard afterwards), so it is never on offer; a second Salvage
--         already in the pile is. The return moves the
--         real card (PackSpellsB._move_discard_card_to_hand).
--   DC-a  Demand Confession: the caster may reveal a card from their hand (the
--         cast copy excluded while it is still there) -- one chat line, name +
--         printed cost ("X" and a missing cost read 0) -- or decline: nothing.
--   DC-b  The opponent is offered only their hand cards of that cost, at THEIR
--         seat, or "Don't reveal". Revealing ends the spell (one chat line).
--         Holding no such card skips the prompt and counts as "don't".
--   DC-c  On "don't" the caster picks one card from a list of the opponent's
--         whole hand (names only, at the CASTER's seat); it is discarded
--         (Phases._discard_from_hand + the physical hand-to-pile mirror). An
--         empty hand discards nothing. One distinct name is no choice: it is
--         discarded without a prompt (the Essence Burst shape).
--   TL-a  Triumvirate Liturgy: ONE prompt at cast time -- a mode slot at the
--         caster -- picks the effect the OPPONENT resolves. The caster resolves
--         the other two in printed order (draw 2, refresh an ally, gain 5
--         echo), then the opponent resolves the given one. Each applies to the
--         player resolving it: Phases.draw_card from their own deck; refresh
--         one exhausted unit THEY own (none = nothing, one = no prompt);
--         +5 echo (skipped on a replay, G39).
--   CM-a  Choice of Malady targets a refreshed non-Seeker enemy (the picker:
--         target_filter "enemies" + card_type_exclude "seeker" + a
--         not-exhausted candidate_filter; re-checked at resolution for the
--         scripted door). Its owner is asked "Exhaust" / "Don't"; Exhaust
--         exhausts it (HUD mark), otherwise the CASTER draws three.
--   BOT   S92 (M5-ctl-3): the OPTIONAL choices (Salvage's pick, Demand
--         Confession's reveal and answer, Choice of Malady's exhaust) are
--         asked of a bot seat like any seat. A MANDATORY choice still takes
--         the first sorted option for a bot (Demand Confession's discard
--         pick, Triumvirate's refresh -- the Essence Burst rule).
--   HIDDEN The opponent's hand is listed only in `demand_confession_discard`,
--         owned by the CASTER, so ui.lua shows the panel to that seat only --
--         when State.hot_seat is false. In hot seat (one human at one screen)
--         every prompt is visible to whoever looks, and the context is in
--         State.pending_decision for any script to read. Nothing here prints
--         the opponent's hand to chat.
--   RELOAD All six prompts are Flow class B (lua/flow.lua): a reload at one
--         declines it; the cast's tail record still puts the paid card in the
--         discard; the rest of the effect is lost.
--
-- Every resolver here owns `resolver_done` (returns true) and calls it exactly
-- once through a latched `finish`, whether it prompts or not.

PackSpellsB = {}

local AMBER = { r = 1, g = 0.7, b = 0.4 }
local VIOLET = { r = 0.8, g = 0.6, b = 1 }

local function _say(msg, color)
    if printToAll then
        printToAll(msg, color or VIOLET)
    end
end

---@param pk string
---@return string
local function _opponent(pk)
    return (pk == "player1") and "player2" or "player1"
end

---The seat's colour for chat lines ("Red"), else the key.
---@param pk string
---@return string
local function _seat(pk)
    local p = State.players and State.players[pk]
    return (p and p.color) or tostring(pk)
end

---@param pk string
---@return boolean
local function _is_bot(pk)
    -- S152: the bot picks only for a bot seat that is not REMOTE.
    return (State.bot_picks and State.bot_picks(pk)) == true
end

---One-shot wrapper: `fn` (may be nil) runs at most once.
---@param fn fun()|nil
---@return fun()
local function _once(fn)
    local ran = false
    return function()
        if ran then
            return
        end
        ran = true
        if fn then
            fn()
        end
    end
end

---@param list table|nil
---@param value any
---@return boolean
local function _has(list, value)
    for _, v in ipairs(list or {}) do
        if v == value then
            return true
        end
    end
    return false
end

---Distinct names of `list`, sorted.
---@param list table|nil
---@return string[]
local function _distinct_sorted(list)
    local seen, out = {}, {}
    for _, n in ipairs(list or {}) do
        if type(n) == "string" and not seen[n] then
            seen[n] = true
            out[#out + 1] = n
        end
    end
    table.sort(out)
    return out
end

---The card's PRINTED echo cost; "X" (Liastrum Decimation) and a missing cost
---read 0 (ruling DC-a).
---@param card_name string
---@return number
function PackSpellsB.printed_cost(card_name)
    -- S78 F2: the one shared reading (ruling LD-d generalises DC-a).
    return Config.printed_echo_cost(card_name)
end

---Draw `n` cards for `pk` through the effect draw (Phases.draw_card: the real
---card moves; an empty deck is the engine's deck-out, as on any draw).
---@return integer drawn
local function _draw(pk, n)
    local drawn = 0
    for _ = 1, n do
        local got
        if Phases and Phases.draw_card then
            got = Phases.draw_card(pk)
        end
        if got then
            drawn = drawn + 1
        end
    end
    return drawn
end

---Set a unit's exhausted flag and its HUD "Activated" mark (the
---exhaust_target / endless_rage convention: no standee tip).
---@param uid string
---@param exhausted boolean
local function _set_exhausted(uid, exhausted)
    local unit = State.units[uid]
    if not unit then
        return
    end
    unit.exhausted = exhausted
    local obj = unit.guid and getObjectFromGUID and getObjectFromGUID(unit.guid)
    if obj and HudCompat and HudCompat.set_activated then
        pcall(HudCompat.set_activated, obj, exhausted)
    end
end

-- =========================================================================
-- The physical discard -> hand move (Salvage)
-- =========================================================================

---Move a card named `card_name` from `pk`'s PHYSICAL discard pile into their
---hand zone: `Bridge.move_card_from_discard_to_hand` (S78 F1 moved the body
---there, onto bridge.lua's own card-name resolvers and pile finder). Nil-safe
---and never throws.
---@param pk string
---@param card_name string
---@return boolean|nil moved true moved / dispatched, false a pile exists but no
---  such card was found (or the mover faulted), nil nothing to mirror (no
---  Bridge, or an empty pile -- a headless fixture)
function PackSpellsB._move_discard_card_to_hand(pk, card_name)
    if not (Bridge and Bridge.move_card_from_discard_to_hand) then
        return nil
    end
    local ok, moved = pcall(Bridge.move_card_from_discard_to_hand, pk, card_name)
    if not ok then
        return false
    end
    return moved
end

-- =========================================================================
-- Salvage (basic, channel 2)
-- =========================================================================

---Basic or elite non-unit cards in `pk`'s discard pile, distinct, sorted.
---@param pk string
---@return string[]
function PackSpellsB.salvage_eligible(pk)
    local out = {}
    local p = State.players[pk]
    for _, name in ipairs(_distinct_sorted(p and p.discard)) do
        local card = CARD_DB and CARD_DB[name]
        if
            card
            and (card.rank == "basic" or card.rank == "elite")
            and card.card_type ~= "unit"
            and card.card_type ~= "seeker"
        then
            out[#out + 1] = name
        end
    end
    return out
end

---Return `name` from the discard to the hand, logically and physically.
local function _salvage_return(pk, name)
    local p = State.players[pk]
    local at = nil
    for i = #p.discard, 1, -1 do
        if p.discard[i] == name then
            at = i
            break
        end
    end
    if not at then
        return false
    end
    table.remove(p.discard, at)
    table.insert(p.hand, name)
    -- S92 (RP-10): `false` (a pile exists, the card is not on it yet) is
    -- RETRIED -- a pile still merging or a card still landing; spent -> the
    -- chat line and the attention signal. `nil` (no pile: headless) is not.
    local function try_move()
        return PackSpellsB._move_discard_card_to_hand(pk, name) ~= false
    end
    local function exhausted()
        _say(
            "[Salvage] could not find " .. name .. " on the discard pile -- move it to your hand by hand.",
            { 1, 0.5, 0.5 }
        )
        if State.note_attention then
            State.note_attention({
                source = "Salvage",
                card = name,
                seat = pk,
                class = "retry_failed",
                believed = "in " .. tostring(pk) .. "'s hand, not on the discard pile",
            })
        end
    end
    if Bridge and Bridge.retry_physical then
        Bridge.retry_physical(try_move, exhausted)
    elseif not try_move() then
        exhausted()
    end
    _say("[Salvage] " .. _seat(pk) .. " returns " .. name .. " from the discard pile to their hand.")
    return true
end
-- S92 fix round: exported for its spec (the retry + attention arms).
PackSpellsB._salvage_return = _salvage_return

---The "you may return" half: prompt, bot decline, or nothing to offer.
function PackSpellsB._salvage_offer(pk, finish)
    local names = PackSpellsB.salvage_eligible(pk)
    if #names == 0 then
        _say("[Salvage] no basic or elite non-unit card is in " .. _seat(pk) .. "'s discard pile -- nothing returns.")
        finish()
        return
    end
    -- M5-ctl-3 (S92): a bot seat is asked like any seat (Bot.SPECIFIC.salvage_pick);
    -- M5-ctl-10: an undriven bot seat declines, as before S92.
    if State.bot_undriven and State.bot_undriven(pk) then
        finish()
        return
    end
    local function entries(list)
        local out = {}
        for _, n in ipairs(list) do
            out[#out + 1] = { label = n .. " (" .. tostring(CARD_DB[n].rank) .. ")", name = n }
        end
        return out
    end
    State.set_pending_decision({
        type = "salvage_pick",
        -- The cast's only chain back: a raise that displaces it must still
        -- settle it (on_refused -- the soul_sacrifice shape).
        refuse_on_clobber = true,
        player_key = pk,
        context = { card_name = "Salvage", entries = entries(names) },
        on_refused = function()
            finish()
        end,
        callback = function(choice)
            local want = type(choice) == "table" and choice.card_name or nil
            if want and _has(PackSpellsB.salvage_eligible(pk), want) then
                _salvage_return(pk, want)
            else
                _say("[Salvage] " .. _seat(pk) .. " returns nothing.")
            end
            finish()
        end,
    })
end

Spells.DEFINITIONS["Salvage"] = {
    spell_type = "channel",
    echo_cost = 2,
    effect = "salvage",
}

Spells._resolvers["salvage"] = function(_def, _targets, pk, resolver_done)
    local finish = _once(resolver_done)
    local p = State.players[pk]
    if not p then
        finish()
        return true
    end
    local milled = {}
    for _ = 1, math.min(2, #p.deck) do
        local c = table.remove(p.deck, 1)
        table.insert(p.discard, c)
        milled[#milled + 1] = c
    end
    if #milled == 0 then
        _say("[Salvage] " .. _seat(pk) .. "'s deck is empty -- nothing is discarded.")
        PackSpellsB._salvage_offer(pk, finish)
        return true
    end

    local function after_mill(results)
        local done_names = {}
        for i, c in ipairs(milled) do
            local r = type(results) == "table" and results[i] or nil
            -- A failed take was repaired to the deck top by the mirror: it was
            -- not discarded, so it is neither announced nor evented.
            if r == nil or r.ok then
                done_names[#done_names + 1] = c
                pcall(Events.fire, "on_card_discarded", { player_key = pk, card_name = c, source = "salvage" })
            end
        end
        if #done_names > 0 then
            _say(
                "[Salvage] "
                    .. _seat(pk)
                    .. " discards the top "
                    .. ((#done_names == 1) and "card" or (#done_names .. " cards"))
                    .. " of their deck: "
                    .. table.concat(done_names, ", ")
                    .. "."
            )
        end
        PackSpellsB._salvage_offer(pk, finish)
    end

    local takes = {}
    for _, c in ipairs(milled) do
        takes[#takes + 1] = { name = c, dest = "discard" }
    end
    if not (Phases and Phases.mirror_deck_takes_no_shuffle) then
        after_mill(nil)
        return true
    end
    -- Both the call and the body are guarded (choice_of_brutality's reason):
    -- the body runs inside the mirror's own pcall around the take.
    local ok_mirror = pcall(Phases.mirror_deck_takes_no_shuffle, pk, takes, function(results)
        local ok_body = pcall(after_mill, results)
        if not ok_body then
            finish()
        end
    end)
    if not ok_mirror then
        finish()
    end
    return true
end

-- =========================================================================
-- Demand Confession (elite, channel 2)
-- =========================================================================

---Is the cast copy of `card_name` still in `pk`'s hand while it resolves? The
---innermost open cast tail (Spells._open_tails) says: the hand door opens it
---with from_hand = true; Spell Recall and the nested casts take the card from a
---discard (from_hand = false).
---@param pk string
---@param card_name string
---@return boolean
local function _cast_copy_in_hand(pk, card_name)
    local tails = Spells._open_tails or {}
    for i = #tails, 1, -1 do
        local e = tails[i]
        if type(e) == "table" and e.card_name == card_name and e.player_key == pk then
            -- S138: a HELD cast copy is already out of the hand
            -- (Spells.hold_cast_card), so there is nothing to skip.
            return e.from_hand == true and not e.held
        end
    end
    return false
end

---The cards `pk` may reveal: the hand, minus the cast copy when it is there.
---@param pk string
---@return string[] distinct, sorted
function PackSpellsB.reveal_options(pk)
    local hand = {}
    local skip = _cast_copy_in_hand(pk, "Demand Confession")
    for _, c in ipairs(State.players[pk].hand or {}) do
        if skip and c == "Demand Confession" then
            skip = false
        else
            hand[#hand + 1] = c
        end
    end
    return _distinct_sorted(hand)
end

---`pk`'s hand cards of printed cost `cost`, distinct, sorted.
---@param pk string
---@param cost number
---@return string[]
function PackSpellsB.matching_cost(pk, cost)
    local out = {}
    for _, n in ipairs(_distinct_sorted(State.players[pk].hand)) do
        if PackSpellsB.printed_cost(n) == cost then
            out[#out + 1] = n
        end
    end
    return out
end

local function _cost_entries(list)
    local out = {}
    for _, n in ipairs(list) do
        out[#out + 1] = { label = n .. " (cost " .. PackSpellsB.printed_cost(n) .. ")", name = n }
    end
    return out
end

local function _name_entries(list)
    local out = {}
    for _, n in ipairs(list) do
        out[#out + 1] = { label = n, name = n }
    end
    return out
end

---DC-c: the caster looks at the opponent's hand and chooses a discard.
local function _dc_look(pk, opp, finish)
    local names = _distinct_sorted(State.players[opp].hand)
    if #names == 0 then
        _say("[Demand Confession] " .. _seat(opp) .. "'s hand is empty -- nothing is discarded.")
        finish()
        return
    end
    local function discard(name)
        local fresh = _distinct_sorted(State.players[opp].hand)
        if not _has(fresh, name) then
            name = fresh[1]
        end
        if not name then
            finish()
            return
        end
        if Phases and Phases._discard_from_hand and Phases._discard_from_hand(opp, name) then
            -- S92 (RP-10): retried, return read, attention raised -- see
            -- Bridge.discard_hand_card_with_retry.
            if Bridge and Bridge.discard_hand_card_with_retry then
                Bridge.discard_hand_card_with_retry(opp, name, "Demand Confession")
            elseif Bridge and Bridge.discard_hand_card_by_name then
                if not pcall(Bridge.discard_hand_card_by_name, opp, name) then
                    _say(
                        "[Demand Confession] the physical discard of "
                            .. name
                            .. " failed -- check the discard pile and move it there by hand if it is not.",
                        { 1, 0.5, 0.5 }
                    )
                    State.note_attention({
                        source = "Demand Confession",
                        card = name,
                        seat = opp,
                        class = "desync",
                        believed = "in the discard pile, not in the hand",
                    })
                end
            end
            _say(
                "[Demand Confession] "
                    .. _seat(pk)
                    .. " chooses "
                    .. name
                    .. " from "
                    .. _seat(opp)
                    .. "'s hand -- discarded."
            )
        end
        finish()
    end
    -- One distinct name is no choice; a bot caster takes the first sorted.
    if #names == 1 or _is_bot(pk) then
        discard(names[1])
        return
    end
    State.set_pending_decision({
        type = "demand_confession_discard",
        -- The cast's only chain back: a raise that displaces it must still
        -- settle it (on_refused -- the soul_sacrifice shape).
        refuse_on_clobber = true,
        player_key = pk,
        context = { card_name = "Demand Confession", opponent = _seat(opp), entries = _name_entries(names) },
        on_refused = function()
            discard(names[1])
        end,
        callback = function(choice)
            -- Mandatory: Auto, junk or a name no longer held take the first.
            discard(type(choice) == "table" and choice.card_name or nil)
        end,
    })
end

---DC-b: the opponent may reveal a card of the same cost.
local function _dc_revealed(pk, opp, card, finish)
    local cost = PackSpellsB.printed_cost(card)
    _say("[Demand Confession] " .. _seat(pk) .. " reveals " .. card .. " (cost " .. cost .. ").")
    local function dont()
        _say("[Demand Confession] " .. _seat(opp) .. " does not reveal a card of cost " .. cost .. ".")
        _dc_look(pk, opp, finish)
    end
    local matches = PackSpellsB.matching_cost(opp, cost)
    if #matches == 0 then
        _say("[Demand Confession] " .. _seat(opp) .. " has no card of cost " .. cost .. " to reveal.")
        _dc_look(pk, opp, finish)
        return
    end
    -- M5-ctl-3 (S92): a bot opponent is asked like any seat
    -- (Bot.SPECIFIC.demand_confession_answer); M5-ctl-10: undriven declines.
    if State.bot_undriven and State.bot_undriven(opp) then
        dont()
        return
    end
    State.set_pending_decision({
        type = "demand_confession_answer",
        -- The cast's only chain back: a raise that displaces it must still
        -- settle it (on_refused -- the soul_sacrifice shape).
        refuse_on_clobber = true,
        player_key = opp,
        context = {
            card_name = "Demand Confession",
            revealed = card,
            cost = cost,
            entries = _cost_entries(matches),
        },
        on_refused = function()
            dont()
        end,
        callback = function(choice)
            local want = type(choice) == "table" and choice.card_name or nil
            if want and _has(PackSpellsB.matching_cost(opp, cost), want) then
                _say(
                    "[Demand Confession] "
                        .. _seat(opp)
                        .. " reveals "
                        .. want
                        .. " (cost "
                        .. cost
                        .. ") -- nothing is discarded."
                )
                finish()
                return
            end
            dont()
        end,
    })
end

Spells.DEFINITIONS["Demand Confession"] = {
    spell_type = "channel",
    echo_cost = 2,
    effect = "demand_confession",
}

Spells._resolvers["demand_confession"] = function(_def, _targets, pk, resolver_done)
    local finish = _once(resolver_done)
    local opp = _opponent(pk)
    if not (State.players[pk] and State.players[opp]) then
        finish()
        return true
    end
    local function nothing()
        _say("[Demand Confession] " .. _seat(pk) .. " reveals nothing -- no effect.")
        finish()
    end
    local options = PackSpellsB.reveal_options(pk)
    -- M5-ctl-3 (S92): a bot caster is asked like any seat
    -- (Bot.SPECIFIC.demand_confession_reveal); M5-ctl-10: undriven declines.
    if #options == 0 or State.bot_undriven and State.bot_undriven(pk) then
        nothing()
        return true
    end
    State.set_pending_decision({
        type = "demand_confession_reveal",
        -- The cast's only chain back: a raise that displaces it must still
        -- settle it (on_refused -- the soul_sacrifice shape).
        refuse_on_clobber = true,
        player_key = pk,
        context = { card_name = "Demand Confession", entries = _cost_entries(options) },
        on_refused = function()
            nothing()
        end,
        callback = function(choice)
            local want = type(choice) == "table" and choice.card_name or nil
            if want and _has(PackSpellsB.reveal_options(pk), want) then
                _dc_revealed(pk, opp, want, finish)
                return
            end
            nothing()
        end,
    })
    return true
end

-- =========================================================================
-- Triumvirate Liturgy (unique, channel 5)
-- =========================================================================

---The three effects in printed order.
PackSpellsB.TRIUMVIRATE_EFFECTS = { "draw", "refresh", "echo" }

---Exhausted units `pk` owns, sorted ids.
---@param pk string
---@return string[]
function PackSpellsB.exhausted_allies(pk)
    local out = {}
    for uid, u in pairs(State.units or {}) do
        if u.owner == pk and u.exhausted == true then
            out[#out + 1] = uid
        end
    end
    table.sort(out)
    return out
end

local function _tl_refresh(who, nxt)
    local ids = PackSpellsB.exhausted_allies(who)
    if #ids == 0 then
        _say("[Triumvirate Liturgy] " .. _seat(who) .. " has no exhausted ally -- nothing is refreshed.")
        nxt()
        return
    end
    local function refresh(uid)
        local fresh = PackSpellsB.exhausted_allies(who)
        if not _has(fresh, uid) then
            uid = fresh[1]
        end
        if uid then
            _set_exhausted(uid, false)
            _say(
                "[Triumvirate Liturgy] "
                    .. _seat(who)
                    .. " refreshes "
                    .. tostring(State.units[uid] and State.units[uid].card_name or uid)
                    .. "."
            )
        end
        nxt()
    end
    -- One candidate is no choice; a bot takes the first sorted (mandatory).
    if #ids == 1 or _is_bot(who) then
        refresh(ids[1])
        return
    end
    local entries = {}
    for _, uid in ipairs(ids) do
        entries[#entries + 1] = { label = tostring(State.units[uid].card_name or uid), name = uid }
    end
    State.set_pending_decision({
        type = "triumvirate_refresh",
        -- The cast's only chain back: a raise that displaces it must still
        -- settle it (on_refused -- the soul_sacrifice shape).
        refuse_on_clobber = true,
        player_key = who,
        context = { card_name = "Triumvirate Liturgy", entries = entries },
        on_refused = function()
            refresh(ids[1])
        end,
        callback = function(choice)
            refresh(type(choice) == "table" and choice.card_name or nil)
        end,
    })
end

---Apply one effect for the player resolving it, then `nxt`.
local function _tl_apply(effect, who, nxt)
    if effect == "draw" then
        local n = _draw(who, 2)
        _say("[Triumvirate Liturgy] " .. _seat(who) .. " draws " .. n .. ((n == 1) and " card." or " cards."))
        nxt()
    elseif effect == "refresh" then
        _tl_refresh(who, nxt)
    else
        -- G39: a player-level echo clause is not repeated by a replay.
        if not (Spells.is_replaying and Spells.is_replaying()) then
            State.players[who].echo = (State.players[who].echo or 0) + 5
            _say("[Triumvirate Liturgy] " .. _seat(who) .. " gains 5 echo.")
        end
        nxt()
    end
end

Spells.DEFINITIONS["Triumvirate Liturgy"] = {
    spell_type = "channel",
    echo_cost = 5,
    effect = "triumvirate_liturgy",
    -- NO def-level target_filter: slot 1 is a MODE slot (Dilemma of Fate's
    -- shape). The CASTER answers it: "choose two" is the same choice as naming
    -- the one the opponent gets (ruling TL-a). Not mandatory -- this is the
    -- cast's own choice, so declining it cancels the cast with nothing spent.
    target_slots = {
        {
            kind = "mode",
            prompt = "Triumvirate Liturgy -- choose the effect your OPPONENT resolves (you resolve the other two)",
            options = {
                { value = "draw", label = "Opponent draws 2 cards (you refresh an ally, gain 5 echo)" },
                { value = "refresh", label = "Opponent refreshes an ally (you draw 2 cards, gain 5 echo)" },
                { value = "echo", label = "Opponent gains 5 echo (you draw 2 cards, refresh an ally)" },
            },
        },
    },
}

Spells._resolvers["triumvirate_liturgy"] = function(_def, targets, pk, resolver_done)
    local finish = _once(resolver_done)
    local given = targets and targets[1]
    if not _has(PackSpellsB.TRIUMVIRATE_EFFECTS, given) or not State.players[pk] then
        _say(
            "[Triumvirate Liturgy] '" .. tostring(given) .. "' is not one of its three effects -- nothing resolves.",
            AMBER
        )
        finish()
        return true
    end
    local opp = _opponent(pk)
    local steps = {}
    for _, e in ipairs(PackSpellsB.TRIUMVIRATE_EFFECTS) do
        if e ~= given then
            steps[#steps + 1] = { e, pk }
        end
    end
    steps[#steps + 1] = { given, opp }
    local i = 0
    local function step()
        i = i + 1
        local s = steps[i]
        if not s then
            finish()
            return
        end
        _tl_apply(s[1], s[2], step)
    end
    step()
    return true
end

-- =========================================================================
-- Choice of Malady (unique, channel 3)
-- =========================================================================

---Is `uid` a legal Choice of Malady target for `pk`: an enemy, not a Seeker,
---refreshed?
---@param uid string
---@param pk string
---@return boolean ok
---@return string|nil why
function PackSpellsB.malady_target_ok(uid, pk)
    local u = uid and State.units[uid]
    if not u then
        return false, "is not on the battlefield"
    end
    if u.owner == pk then
        return false, "is not an enemy"
    end
    local card = CARD_DB and CARD_DB[u.card_name]
    if card and card.card_type == "seeker" then
        return false, "is a Seeker"
    end
    if u.exhausted == true then
        return false, "is already exhausted"
    end
    return true
end

Spells.DEFINITIONS["Choice of Malady"] = {
    spell_type = "channel",
    echo_cost = 3,
    effect = "choice_of_malady",
    -- "Choose a refreshed non-Seeker enemy": the side, the Seeker exclusion
    -- (Demanifest's card_type_exclude) and the refreshed test. The resolver
    -- re-checks all three for the scripted door.
    target_filter = "enemies",
    card_type_exclude = "seeker",
    candidate_filter = function(unit_id)
        local u = State.units[unit_id]
        return u ~= nil and u.exhausted ~= true
    end,
}

Spells._resolvers["choice_of_malady"] = function(_def, targets, pk, resolver_done)
    local finish = _once(resolver_done)
    local tid = targets and targets[1]
    if tid == nil then
        -- Voided (Spell Immunity) or no target handed: nothing happens.
        finish()
        return true
    end
    local ok, why = PackSpellsB.malady_target_ok(tid, pk)
    if not ok then
        local u = State.units[tid]
        _say("[Choice of Malady] " .. tostring(u and u.card_name or tid) .. " " .. why .. " -- nothing happens.", AMBER)
        finish()
        return true
    end
    local unit = State.units[tid]
    local owner = unit.owner
    local name = unit.card_name or tid
    local function caster_draws()
        local n = _draw(pk, 3)
        _say(
            "[Choice of Malady] "
                .. _seat(owner)
                .. " does not exhaust "
                .. name
                .. " -- "
                .. _seat(pk)
                .. " draws "
                .. n
                .. ((n == 1) and " card." or " cards.")
        )
        finish()
    end
    local function exhaust()
        if PackSpellsB.malady_target_ok(tid, pk) then
            _set_exhausted(tid, true)
            _say("[Choice of Malady] " .. _seat(owner) .. " exhausts " .. name .. ".")
            finish()
            return
        end
        caster_draws()
    end
    -- M5-ctl-3 (S92): a bot owner is asked like any seat
    -- (Bot.SPECIFIC.choice_of_malady); M5-ctl-10: undriven declines.
    if State.bot_undriven and State.bot_undriven(owner) then
        caster_draws()
        return true
    end
    State.set_pending_decision({
        type = "choice_of_malady",
        -- The cast's only chain back: a raise that displaces it must still
        -- settle it (on_refused -- the soul_sacrifice shape).
        refuse_on_clobber = true,
        player_key = owner,
        unit_id = tid,
        context = { card_name = "Choice of Malady", unit_id = tid, unit_card = name },
        on_refused = function()
            caster_draws()
        end,
        callback = function(choice)
            if type(choice) == "table" and choice.exhaust == true then
                exhaust()
                return
            end
            caster_draws()
        end,
    })
    return true
end
