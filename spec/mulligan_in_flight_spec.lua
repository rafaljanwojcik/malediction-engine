-- The mulligan must never lose cards that are still flying to the hand.
--
-- Measured live 2026-12-08 (Clash vs Bot, Normal, the bot on Blue): after the
-- bot took one mulligan its engine deck held 17 and its hand 5 (one banished
-- by the setup bid) -- seven cards gone from the game -- while Blue's hand zone
-- physically held 12. `Bridge.draw_card` deals with `takeObject` to the hand
-- zone's position, so the card FLIES there over several frames and is not in
-- `hand_zone.getObjects()` until it lands. The bot answers the mulligan prompt
-- on its next tick (Bot.TICK_SECONDS = 0.5), before the seven had landed:
-- `Bridge.return_hand_to_deck` put back the cards it found (none), moved the
-- logical hand into the logical deck anyway, and `Bridge.shuffle_deck` then
-- rebuilt the logical deck from the physical one, which lacked those seven.
--
-- The world below models exactly that: a deck whose takeObject leaves the card
-- "in flight" (not in the hand zone) until the spec lands it.
require("config")
require("cards")
require("state")
require("events")
require("effects.registry")
require("effects.stat_mods")
require("movement")
require("phases")
require("bidding")
require("bridge")

before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

local DECK_GUID = "flydeck01"

---A small physical world for player1: a deck box, a hand zone, and the cards
---in the air between them.
local function make_world(names)
    local w = { rows = {}, zone = {}, flying = {}, put_fail = {}, lines = {} }
    local next_id = 0
    local function card_obj(name, guid)
        return _tts_mock.make_object({
            type = "Card",
            guid = guid,
            _name = name,
            getName = function()
                return name
            end,
            getNickname = function()
                return name
            end,
        })
    end
    for _, n in ipairs(names) do
        next_id = next_id + 1
        table.insert(w.rows, { GUID = "c" .. next_id, Nickname = n })
    end
    w.deck = _tts_mock.make_object({
        type = "Deck",
        guid = DECK_GUID,
        getData = function()
            return { ContainedObjects = w.rows }
        end,
        getQuantity = function()
            return #w.rows
        end,
        shuffle = function()
            -- A deterministic but real permutation (reverse).
            local r = {}
            for i = #w.rows, 1, -1 do
                table.insert(r, w.rows[i])
            end
            w.rows = r
        end,
        takeObject = function(params)
            local idx = 1
            if params and params.guid then
                idx = nil
                for i, row in ipairs(w.rows) do
                    if row.GUID == params.guid then
                        idx = i
                        break
                    end
                end
                if not idx then
                    return nil
                end
            end
            local row = table.remove(w.rows, idx)
            if not row then
                return nil
            end
            local card = card_obj(row.Nickname, row.GUID)
            -- IN FLIGHT: not in the hand zone yet.
            table.insert(w.flying, card)
            if params and params.callback_function then
                params.callback_function(card)
            end
            return card
        end,
        putObject = function(card)
            if w.put_fail[card.guid] then
                error("stale card")
            end
            for i, c in ipairs(w.zone) do
                if c == card then
                    table.remove(w.zone, i)
                    break
                end
            end
            table.insert(w.rows, { GUID = card.guid, Nickname = card._name })
        end,
    })
    w.hand_zone = _tts_mock.make_object({
        guid = Config.GUIDS.red_hand_zone,
        getObjects = function()
            local out = {}
            for _, c in ipairs(w.zone) do
                table.insert(out, c)
            end
            return out
        end,
        getPosition = function()
            return { x = 0, y = 2, z = -20 }
        end,
    })
    ---Every card in the air reaches the hand zone.
    function w.land()
        for _, c in ipairs(w.flying) do
            table.insert(w.zone, c)
        end
        w.flying = {}
    end
    ---Land only the first `n` cards in the air.
    function w.land_some(n)
        for _ = 1, n do
            local c = table.remove(w.flying, 1)
            if c then
                table.insert(w.zone, c)
            end
        end
    end
    local orig = _G.getObjectFromGUID
    _G.getObjectFromGUID = function(guid)
        if guid == Config.GUIDS.red_hand_zone then
            return w.hand_zone
        end
        if guid == DECK_GUID then
            return w.deck
        end
        return orig(guid)
    end
    _G.printToAll = function(msg)
        table.insert(w.lines, tostring(msg))
    end
    Bridge._deck_objects = {}
    Bridge._deck_guids = {}
    Bridge.set_deck_object("player1", w.deck)
    return w
end

local function names30()
    local t = {}
    for i = 1, 30 do
        t[i] = "Card" .. i
    end
    return t
end

---Every card of the seat, logical side: deck + hand, sorted.
local function logical_cards(pk)
    local p = State.players[pk]
    local all = {}
    for _, n in ipairs(p.deck) do
        table.insert(all, n)
    end
    for _, n in ipairs(p.hand) do
        table.insert(all, n)
    end
    table.sort(all)
    return all
end

local function sorted(t)
    local c = {}
    for i, v in ipairs(t) do
        c[i] = v
    end
    table.sort(c)
    return c
end

local function said(w, needle)
    for _, l in ipairs(w.lines) do
        if l:find(needle, 1, true) then
            return true
        end
    end
    return false
end

describe("mulligan with the dealt cards still in flight", function()
    local w, done

    before_each(function()
        State.init()
        Events.reset()
        State._decision_auto_resolver = nil
        State.players.player1.deck = names30()
        State.players.player1.hand = {}
        w = make_world(names30())
        done = 0
        Bidding.start_mulligan("player1", function()
            done = done + 1
        end)
        -- The opening seven are in the air; the prompt is up.
        assert.are.equal(7, #State.players.player1.hand)
        assert.are.equal(7, #w.flying)
        assert.are.equal(0, #w.zone)
        assert.are.equal("mulligan", State.pending_decision and State.pending_decision.type)
    end)

    it("waits for the seven to land, then redraws six -- no card leaves the game", function()
        local before_hand = sorted(State.players.player1.hand)
        State.resolve_decision("mulligan")

        -- Nothing returned, shuffled or drawn while the cards are flying.
        assert.are.same(before_hand, sorted(State.players.player1.hand))
        assert.are.equal(23, #State.players.player1.deck)
        assert.are.equal(23, #w.rows)
        assert.are.equal(1, _tts_mock.wait_pending())

        -- Still waiting with only some of them down.
        w.land_some(4)
        _tts_mock.wait_settle()
        assert.are.equal(7, #State.players.player1.hand)
        assert.are.equal(1, _tts_mock.wait_pending())

        w.land()
        _tts_mock.wait_settle()

        -- The redraw happened: six in hand (in the air), 24 in the deck on both sides.
        assert.are.equal(6, #State.players.player1.hand)
        assert.are.equal(24, #State.players.player1.deck)
        assert.are.equal(24, #w.rows)
        assert.are.equal(0, #w.zone)
        assert.are.same(sorted(names30()), logical_cards("player1"))
        local physical = {}
        for _, r in ipairs(w.rows) do
            table.insert(physical, r.Nickname)
        end
        for _, c in ipairs(w.flying) do
            table.insert(physical, c._name)
        end
        assert.are.same(sorted(names30()), sorted(physical))
        -- And the engine's hand is exactly the six cards dealt.
        local flying = {}
        for _, c in ipairs(w.flying) do
            table.insert(flying, c._name)
        end
        assert.are.same(sorted(flying), sorted(State.players.player1.hand))

        assert.are.equal("mulligan", State.pending_decision and State.pending_decision.type)
        assert.are.equal(1, State.pending_decision.context.mulligan_count)
        w.land()
        State.resolve_decision("keep")
        assert.are.equal(1, done)
    end)

    it("is not answered twice while it waits", function()
        State.resolve_decision("mulligan")
        assert.is_nil(State.pending_decision)
        State.resolve_decision("mulligan")
        assert.are.equal(1, _tts_mock.wait_pending())
        w.land()
        _tts_mock.wait_settle()
        assert.are.equal(6, #State.players.player1.hand)
        assert.are.equal(24, #State.players.player1.deck)
        assert.are.equal(0, done)
    end)

    it("on a timeout keeps the hand it has, every card still in the game", function()
        local before_hand = sorted(State.players.player1.hand)
        State.resolve_decision("mulligan")
        w.land_some(3)
        _tts_mock.wait_timeout()

        assert.are.equal(1, done)
        assert.are.same(before_hand, sorted(State.players.player1.hand))
        assert.are.equal(23, #State.players.player1.deck)
        assert.are.equal(23, #w.rows)
        assert.are.same(sorted(names30()), logical_cards("player1"))
        assert.is_true(said(w, "Mulligan unavailable"))
        -- The timeout's own line, not the refusal behind it in
        -- Bridge.return_hand_to_deck (which would keep the hand too).
        assert.is_true(said(w, "had not reached the hand"))
        assert.is_nil(State.pending_decision)
    end)

    it("a keep also waits for the hand to land before the game moves on", function()
        State.resolve_decision("keep")
        assert.are.equal(0, done)
        w.land()
        _tts_mock.wait_settle()
        assert.are.equal(1, done)
        assert.are.same(sorted(names30()), logical_cards("player1"))
    end)

    it("a keep whose hand never lands still moves on, once", function()
        State.resolve_decision("keep")
        _tts_mock.wait_timeout()
        assert.are.equal(1, done)
        _tts_mock.wait_settle()
        assert.are.equal(1, done)
    end)

    it("a reload during the wait resumes at the same rung with every card", function()
        State.resolve_decision("mulligan")
        -- The VM goes away: its Wait registrations with it.
        _tts_mock.wait_reset()
        w.land()
        State.pending_decision = nil
        Bidding.start_mulligan("player1", function()
            done = done + 1
        end)
        assert.are.equal(7, #State.players.player1.hand)
        assert.are.equal(23, #State.players.player1.deck)
        assert.are.equal("mulligan", State.pending_decision and State.pending_decision.type)
        assert.are.equal(0, State.pending_decision.context.mulligan_count)
        assert.are.same(sorted(names30()), logical_cards("player1"))
    end)

    it("a new game during the wait drops it", function()
        State.resolve_decision("mulligan")
        State._game_epoch = (State._game_epoch or 0) + 1
        w.land()
        _tts_mock.wait_settle()
        assert.are.equal(7, #State.players.player1.hand)
        assert.are.equal(23, #State.players.player1.deck)
    end)
end)

describe("Bridge.return_hand_to_deck with cards missing from the hand zone", function()
    before_each(function()
        State.init()
        Events.reset()
    end)

    it("refuses and mutates nothing when the zone holds fewer cards than the hand", function()
        local w = make_world({ "D1", "D2", "D3" })
        State.players.player1.deck = { "D1", "D2", "D3" }
        State.players.player1.hand = {}
        Bridge.draw_cards("player1", 3)
        w.land_some(1)
        local hand = sorted(State.players.player1.hand)

        local ok, reason, put_back = Bridge.return_hand_to_deck("player1")

        assert.is_false(ok)
        assert.is_string(reason)
        assert.is_nil(put_back)
        assert.are.same(hand, sorted(State.players.player1.hand))
        assert.are.equal(0, #State.players.player1.deck)
        assert.are.equal(0, #w.rows)
        assert.are.equal(1, #w.zone)
    end)

    it("reports how many cards it put back", function()
        local w = make_world({ "D1", "D2", "D3" })
        State.players.player1.deck = { "D1", "D2", "D3" }
        State.players.player1.hand = {}
        Bridge.draw_cards("player1", 3)
        w.land()
        local ok, _, put_back = Bridge.return_hand_to_deck("player1")
        assert.is_true(ok)
        assert.are.equal(3, put_back)
        assert.are.equal(3, #w.rows)
    end)
end)

describe("a mulligan whose put-back falls short", function()
    before_each(function()
        State.init()
        Events.reset()
        State._decision_auto_resolver = nil
    end)

    it("does not rebuild the engine's deck from a deck box missing the hand", function()
        local w = make_world(names30())
        State.players.player1.deck = names30()
        State.players.player1.hand = {}
        Bidding._mulligan_round("player1", 0, function() end)
        w.land()
        -- One card in the hand faults on putObject (a stale handle).
        w.put_fail[w.zone[1].guid] = true
        State.resolve_decision("mulligan")
        _tts_mock.wait_settle()

        assert.are.equal(6, #State.players.player1.hand)
        assert.are.same(sorted(names30()), logical_cards("player1"))
        assert.is_true(said(w, "put back"))
    end)
end)

describe("the mulligan without Bridge stays synchronous", function()
    it("redraws at once, nothing waits", function()
        State.init()
        Events.reset()
        State._decision_auto_resolver = nil
        _G.Bridge = nil
        State.players.player1.deck = names30()
        State.players.player1.hand = {}
        Bidding._mulligan_round("player1", 0, function() end)
        State.resolve_decision("mulligan")
        assert.are.equal(0, _tts_mock.wait_pending())
        assert.are.equal(6, #State.players.player1.hand)
        assert.are.equal(24, #State.players.player1.deck)
    end)
end)
