-- S280 (the agent's game plan, docs/dev/agent_game_plan.md): `plan material` shows the enemy's STARTING list, read
-- from the printed copies (`n`) of the game side's `deck enemy` answer (AgentView.enemy_deck_list). Owner's decision
-- 2026-12-21: players see each other's deck lists before the game. This spec pins what that list can and cannot tell:
-- one row per card name, sorted by name, each with its printed copies; the same rows whatever order the list was
-- recorded in (the order of the deck cannot be recovered), whatever the enemy holds in hand or has left in its deck
-- (both raise on any read of a card), and whatever has been played since (`n` never moves; only `left` counts play).
-- No engine code changes with it: the answer is AB.enemy_deck_list as S265 built it.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local function hidden(n, what)
    return setmetatable({}, {
        __len = function()
            return n
        end,
        __index = function()
            error("the opponent's " .. what .. " was read", 2)
        end,
        __pairs = function()
            error("the opponent's " .. what .. " was walked", 2)
        end,
    })
end

-- the real Polinore list (data/card_effect_tags.json "decks"): its 30 deck cards, in the file's own key order
local function polinore_list()
    local f = assert(io.open("data/card_effect_tags.json", "r"))
    local text = f:read("a")
    f:close()
    local deck = Game.Intent.json_decode(text).decks.polinore
    local names = {}
    for name in pairs(deck) do
        names[#names + 1] = name
    end
    table.sort(names)
    local out = {}
    for _, name in ipairs(names) do
        local cd = CARD_DB[name]
        assert(cd, "fixture drift: no CARD_DB row for " .. name)
        if cd.card_type ~= "seeker" and cd.card_type ~= "legacy" then
            for _ = 1, deck[name] do
                out[#out + 1] = name
            end
        end
    end
    assert(#out == 30, "a standard list holds 30 cards, got " .. #out)
    return out
end

-- the starting list as `plan material` reads it: name and printed copies, in the answer's order
local function starting(rows)
    local out = {}
    for _, c in ipairs(rows) do
        out[#out + 1] = c.card .. "=" .. tostring(c.n)
    end
    return table.concat(out, "|")
end

describe("S280 the enemy's starting list for the game plan", function()
    before_each(function()
        _tts_mock.snapshot()
    end)
    after_each(function()
        if State then
            State.pending_decision = nil
            State.current_activation = nil
        end
        _tts_mock.restore()
        rawset(_G, "AgentView", nil)
    end)

    local function base(list, hand_n, deck_n)
        State.init()
        State.round = 1
        State.current_phase = "setup"
        State._legacy_effects = {}
        for _, pk in ipairs({ "player1", "player2" }) do
            State.players[pk].discard = {}
            State.players[pk].banish = {}
            State.players[pk].hand = {}
            State.players[pk].deck = {}
            State.players[pk].echo = 10
        end
        State.players.player2.standard_list = list
        State.players.player2.seeker_card = "Polinore, Prime Archivist"
        State.players.player2.hand = hidden(hand_n, "hand")
        State.players.player2.deck = hidden(deck_n, "deck")
        dofile("lua/agent_view.lua")
        local AV = AgentView
        AV.C.me = "player1"
        AV._rc = {}
        return AV
    end

    it("one row per name, sorted by name, with its printed copies; the hand and the deck are never read", function()
        local list = polinore_list()
        local r = base(list, 5, 25).enemy_deck_list()
        assert.is_true(r.standard)
        local total, prev = 0, ""
        for _, c in ipairs(r.cards) do
            assert.is_true(c.card > prev, "sorted by name: " .. c.card .. " after " .. prev)
            prev = c.card
            total = total + c.n
        end
        assert.are.equal(30, total)
        assert.are.equal(14, #r.cards, "one row per card name")
        assert.are.equal("Polinore, Prime Archivist", r.seeker)
    end)

    it("the order the list was recorded in cannot be recovered: every order gives the same rows", function()
        local list = polinore_list()
        local want = starting(base(list, 5, 25).enemy_deck_list().cards)
        local rev = {}
        for i = #list, 1, -1 do
            rev[#rev + 1] = list[i]
        end
        assert.are.equal(want, starting(base(rev, 5, 25).enemy_deck_list().cards))
        local shuffled = {}
        for i = 1, #list do
            shuffled[i] = list[((i * 7) % #list) + 1]
        end
        assert.are.equal(want, starting(base(shuffled, 5, 25).enemy_deck_list().cards))
    end)

    it(
        "what the enemy holds or has left changes nothing: a different hand size and deck size give the same rows",
        function()
            local list = polinore_list()
            local want = starting(base(list, 5, 25).enemy_deck_list().cards)
            assert.are.equal(want, starting(base(list, 0, 30).enemy_deck_list().cards))
            assert.are.equal(want, starting(base(list, 9, 11).enemy_deck_list().cards))
        end
    )

    it("play since the start moves `left` only: the printed copies stay the starting list", function()
        local list = polinore_list()
        local AV = base(list, 5, 22)
        local want = starting(AV.enemy_deck_list().cards)
        State.players.player2.discard = { "Twin Flames", "Twin Flames" }
        State.players.player2.banish = { "Demanifest" }
        local r = AV.enemy_deck_list()
        assert.are.equal(want, starting(r.cards))
        for _, c in ipairs(r.cards) do
            if c.card == "Twin Flames" then
                assert.are.equal(1, c.left)
            end
        end
    end)
end)
