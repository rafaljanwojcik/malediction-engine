-- WorkshopBuild: the Deck Workshop's deck builder rules (S395). Pure logic, no UI: lua/analyser_ui.lua paints it.
--
-- A built deck follows the deck-building rules of docs/reference/game_rules.md 2.6 and 18: 30 to 50 deck cards
-- (units, attachments, channel and swift spells), copies by rank (basic 3, elite 2, unique 1: DeckBuild.COPY_LIMIT),
-- and the FACTION RULE: a card with a faction sigil only in the deck of a Seeker who bears that sigil; a card with no
-- sigil in any deck; a card bearing two sigils only for a Seeker who bears both (fix round: WORKSHOP_DATA.card_faction
-- holds the list for such a card, data/seeker_sigils.json `_cards`). The card's faction is WORKSHOP_DATA.card_faction
-- (false: no sigil; a string, or the list of its sigils), the Seeker's sigils
-- WORKSHOP_DATA.sigils (data/seeker_sigils.json; partly inferred from the shipped lists, so it may hide a legal card
-- but never allows an illegal one). Both come from scripts/gen_workshop_data.py (lua/data/workshop_data.lua).
--
-- `cards` is always { [card name] = copies }. Every function is a field of this one table (the built script shares
-- one budget of top-level locals).

WorkshopBuild = WorkshopBuild or {}

do
    local W = WorkshopBuild

    W.RANKS = { "basic", "elite", "unique" }

    ---The size range, from DeckBuild (30 to 50).
    function W._min()
        return (DeckBuild and DeckBuild.DECK_SIZE_MIN) or 30
    end

    function W._max()
        return (DeckBuild and DeckBuild.DECK_SIZE_MAX) or 50
    end

    function W._data()
        local d = rawget(_G, "WORKSHOP_DATA")
        return type(d) == "table" and d or {}
    end

    ---The Seeker's display name (Setup's), or the key.
    function W._name(seeker)
        local setup = rawget(_G, "Setup")
        local n = setup and setup.seeker_name and setup.seeker_name(seeker) or nil
        local box = type(DECK_LISTS) == "table" and seeker ~= nil and DECK_LISTS[seeker] or nil
        return n or (type(box) == "table" and box.seeker) or tostring(seeker)
    end

    ---Is `seeker` a Seeker the Workshop knows (it has sigils in the data)?
    function W.known(seeker)
        local s = W._data().sigils
        return seeker ~= nil and type(s) == "table" and type(s[seeker]) == "table"
    end

    ---The Seeker's sigils (a fresh array; empty for a Seeker the data does not know).
    ---@param seeker string|nil
    ---@return string[]
    function W.sigils(seeker)
        local out = {}
        if W.known(seeker) then
            for i, s in ipairs(W._data().sigils[seeker]) do
                out[i] = s
            end
        end
        return out
    end

    ---The card data's rank of a deck card ("basic" | "elite" | "unique"), or nil.
    function W.rank_of(name)
        local cd = type(CARD_DB) == "table" and type(name) == "string" and CARD_DB[name] or nil
        return cd and cd.rank or nil
    end

    ---Is `name` a deck card the card data knows (unit, attachment, channel, swift)?
    function W._deck_card(name)
        local cd = type(CARD_DB) == "table" and type(name) == "string" and CARD_DB[name] or nil
        return cd ~= nil and DeckBuild.TYPE_ORDER[cd.card_type] ~= nil
    end

    ---Why `seeker` may not play `name` by the faction rule, or nil when it may. A card the faction table does not
    ---list is refused (its sigil cannot be checked).
    ---@return string|nil
    function W._faction_refusal(seeker, name)
        local f = (W._data().card_faction or {})[name]
        if f == false then
            return nil
        end
        -- (fix round) a card bearing two sigils has the list of both: the Seeker must bear every one
        local need = (type(f) == "string") and { f } or f
        if type(need) ~= "table" or #need == 0 then
            return name .. ": its sigil is not in the Workshop's data"
        end
        local has = {}
        for _, s in ipairs(W.sigils(seeker)) do
            has[s] = true
        end
        for _, x in ipairs(need) do
            if not has[x] then
                if #need == 1 then
                    return name .. " carries the " .. x .. " sigil, which " .. W._name(seeker) .. " does not bear"
                end
                return name
                    .. " carries the sigils "
                    .. table.concat(need, " and ")
                    .. "; "
                    .. W._name(seeker)
                    .. " does not bear "
                    .. x
            end
        end
        return nil
    end

    ---May `seeker` put `name` in a deck (a deck card, the faction rule)?
    ---@return boolean
    function W.in_pool(seeker, name)
        return W.known(seeker) and W._deck_card(name) and W._faction_refusal(seeker, name) == nil
    end

    ---Built pools, per Seeker and rank (static data: built once a session).
    W._pools = {}

    ---The cards `seeker` may put in a deck of one rank, in wall order (DeckBuild.entries: type, echo cost, name):
    ---{ name, card_type, echo_cost, face, count = 0, cap = the rank's copy limit }. A fresh copy each call.
    ---@param seeker string|nil
    ---@param rank string "basic" | "elite" | "unique"
    ---@return table[]
    function W.pool(seeker, rank)
        local cap = DeckBuild.COPY_LIMIT[rank]
        if not W.known(seeker) or not cap then
            return {}
        end
        local key = seeker .. "|" .. rank
        local rows = W._pools[key]
        if not rows then
            local cards = {}
            for name in pairs(W._data().card_faction or {}) do
                if W.rank_of(name) == rank and W.in_pool(seeker, name) then
                    cards[name] = 0
                end
            end
            rows = DeckBuild.entries(cards)
            W._pools[key] = rows
        end
        local out = {}
        for i, e in ipairs(rows) do
            out[i] = {
                name = e.name,
                card_type = e.card_type,
                echo_cost = e.echo_cost,
                face = e.face,
                count = 0,
                cap = cap,
            }
        end
        return out
    end

    ---The size problem of a deck of `total` cards, or nil.
    function W._size_line(total)
        local lo, hi = W._min(), W._max()
        local range = " (a deck holds " .. lo .. " to " .. hi .. ")"
        if total < lo then
            local n = lo - total
            return "add " .. n .. " more " .. ((n == 1) and "card" or "cards") .. range
        end
        if total > hi then
            local n = total - hi
            return "take out " .. n .. " " .. ((n == 1) and "card" or "cards") .. range
        end
        return nil
    end

    ---Is `cards` a legal deck for `seeker`? DeckBuild.check (30 to 50 deck cards the card data knows, copies by
    ---rank), the faction rule and a known Seeker. Every problem is its own line: the Seeker first, then the cards (by
    ---name), then the size.
    ---@param seeker string|nil
    ---@param cards table|nil { [name] = copies }
    ---@return boolean ok
    ---@return string[] lines (empty when ok)
    function W.check(seeker, cards)
        local lines = {}
        if seeker == nil then
            lines[#lines + 1] = "pick a Seeker first"
        elseif not W.known(seeker) then
            lines[#lines + 1] = "unknown Seeker " .. tostring(seeker)
        end
        if type(cards) ~= "table" then
            lines[#lines + 1] = "a deck needs its cards"
            return false, lines
        end
        local ok, why = DeckBuild.check(cards)
        if not ok and why then
            -- (DeckBuild.check joins its problems with "; "; its size line, which holds a "; " of its own, is
            -- replaced by W._size_line)
            why = why:gsub("the list holds %-?%d+ cards; a deck holds %d+ to %d+", "")
            for part in (why .. "; "):gmatch("(.-); ") do
                if part ~= "" then
                    lines[#lines + 1] = part
                end
            end
        end
        if W.known(seeker) then
            local names = {}
            for name in pairs(cards) do
                if W._deck_card(name) then
                    names[#names + 1] = name
                end
            end
            table.sort(names)
            for _, name in ipairs(names) do
                local r = W._faction_refusal(seeker, name)
                if r then
                    lines[#lines + 1] = r
                end
            end
        end
        local size = W._size_line(DeckBuild.total(cards))
        if size then
            lines[#lines + 1] = size
        end
        return #lines == 0, lines
    end

    ---May one more copy of some card of `rank` go into `cards` (the "+" of a rank's row)? A pool card under its cap
    ---and a deck under 50 cards.
    ---@return boolean
    function W.can_add(cards, seeker, rank)
        if not W.known(seeker) or DeckBuild.total(cards) >= W._max() then
            return false
        end
        local cap = DeckBuild.COPY_LIMIT[rank] or 0
        for _, e in ipairs(W.pool(seeker, rank)) do
            if (cards[e.name] or 0) < cap then
                return true
            end
        end
        return false
    end

    ---Add one copy of `name` to `cards` (changed in place). Refused (nothing changes) for no or an unknown Seeker, a
    ---card the Seeker may not play, a card at its rank's cap, a deck of 50.
    ---@return boolean ok
    ---@return string|nil reason
    function W.add(cards, seeker, name)
        if seeker == nil then
            return false, "pick a Seeker first"
        end
        if not W.known(seeker) then
            return false, "unknown Seeker " .. tostring(seeker)
        end
        if not W._deck_card(name) then
            return false, tostring(name) .. " is not a deck card"
        end
        local r = W._faction_refusal(seeker, name)
        if r then
            return false, r
        end
        local rank = W.rank_of(name)
        local cap = DeckBuild.COPY_LIMIT[rank]
        if not cap then
            return false, name .. " has no rank the copy limits know"
        end
        local have = cards[name] or 0
        if have >= cap then
            return false, name .. ": a " .. rank .. " card, at most " .. cap .. ((cap == 1) and " copy" or " copies")
        end
        if DeckBuild.total(cards) >= W._max() then
            return false, "the deck is full: " .. W._max() .. " cards at most"
        end
        cards[name] = have + 1
        return true, nil
    end

    ---Take one copy of `name` out of `cards` (changed in place; the last copy takes the card out).
    ---@return boolean ok
    ---@return string|nil reason
    function W.remove(cards, name)
        local have = type(cards) == "table" and cards[name] or nil
        if type(have) ~= "number" or have < 1 then
            return false, tostring(name) .. " is not in the deck"
        end
        if have <= 1 then
            cards[name] = nil
        else
            cards[name] = have - 1
        end
        return true, nil
    end

    ---The builder's status line: "n cards (30 to 50)", and the first problem when the deck is not legal.
    ---@return string
    function W.status(seeker, cards)
        local line = DeckBuild.total(cards) .. " cards (" .. W._min() .. " to " .. W._max() .. ")"
        local ok, lines = W.check(seeker, cards)
        if ok then
            return line
        end
        return line .. ": " .. tostring(lines[1])
    end
end
