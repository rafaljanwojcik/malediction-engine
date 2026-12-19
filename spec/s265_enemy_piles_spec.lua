-- S265 (owner's request 2026-12-18): the agent's `deck enemy` answer reflects the enemy's PUBLIC piles: the standard
-- list's copies still to come (printed minus on the table, equipped, in its discard, banished), its discard and
-- banish piles card by card, and the effects of the enemy that take a card from a discard (its own or yours) with the
-- cards each can reach now. The view's two facts: the standard list's cancels / preventions still to come, and the
-- ENEMY DISCARD line (live reuse effects and their reach). The enemy's hand and deck are never read.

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

-- the real standard lists (data/card_effect_tags.json "decks"): the 30 deck cards, without the Seeker and the Legacy
local DECKS = nil
local function standard_list(key)
    if not DECKS then
        local f = assert(io.open("data/card_effect_tags.json", "r"))
        local text = f:read("a")
        f:close()
        DECKS = Game.Intent.json_decode(text).decks
    end
    local names = {}
    for name in pairs(DECKS[key]) do
        names[#names + 1] = name
    end
    table.sort(names)
    local out = {}
    for _, name in ipairs(names) do
        local cd = CARD_DB[name]
        assert(cd, "fixture drift: no CARD_DB row for " .. name)
        if cd.card_type ~= "seeker" and cd.card_type ~= "legacy" then
            for _ = 1, DECKS[key][name] do
                out[#out + 1] = name
            end
        end
    end
    assert(#out == 30, key .. ": a standard list holds 30 cards, got " .. #out)
    return out
end

local function card_unit(id, owner, pos, card_name)
    local card = CARD_DB[card_name]
    assert(card, "fixture drift: no CARD_DB row for " .. card_name)
    local stats = Bridge._map_card_stats(card)
    local skills = {}
    for _, s in ipairs(card.skills or {}) do
        table.insert(skills, { name = s.name, level = s.level })
    end
    State.add_test_unit({
        unit_id = id,
        owner = owner,
        card_name = card_name,
        position = pos,
        stats = stats,
        skills = skills,
        max_health = stats.hp,
        health = stats.hp,
    })
    return id
end

local function find(list, field, value)
    for _, e in ipairs(list or {}) do
        if e[field] == value then
            return e
        end
    end
    return nil
end

local function reuse_of(res, effect, pile)
    for _, e in ipairs(res.reuse or {}) do
        if e.effect == effect and e.pile == pile then
            return e
        end
    end
    return nil
end

local function names_of(entry)
    local out = {}
    for _, c in ipairs(entry and entry.cards or {}) do
        out[c.card] = c.n
    end
    return out
end

describe("S265 the enemy's public piles in `deck enemy`", function()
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

    -- player1 is the agent's seat; player2 the enemy, whose hand and deck raise on any read of a card
    local function base(enemy_key, enemy_list)
        State.init()
        State.round = 3
        State.current_phase = "action"
        State._legacy_effects = {}
        for _, pk in ipairs({ "player1", "player2" }) do
            State.players[pk].discard = {}
            State.players[pk].banish = {}
            State.players[pk].hand = {}
            State.players[pk].deck = {}
            State.players[pk].echo = 10
        end
        State.players.player2.standard_list = enemy_list
        State.players.player2.seeker_card = enemy_key
        State.players.player2.hand = hidden(5, "hand")
        State.players.player2.deck = hidden(17, "deck")
        dofile("lua/agent_view.lua")
        local AV = AgentView
        AV.C.me = "player1"
        AV._rc = {}
        return AV
    end

    it("a copy on the table, equipped, in the discard or banished each takes one from still to come", function()
        local AV = base("Polinore, Prime Archivist", standard_list("polinore"))
        local r0 = AV.enemy_deck_list()
        assert.is_true(r0.standard)
        assert.are.equal(3, find(r0.cards, "card", "Conclave Scholar").left)
        assert.are.equal(2, find(r0.cards, "card", "Hunter's Bow").left)
        card_unit("E", "player2", { 0, 1, 0 }, "Conclave Scholar")
        State.units.E.attachments = { "Hunter's Bow" }
        State.players.player2.discard = { "Twin Flames" }
        State.players.player2.banish = { "Liastrum Discharge" }
        local r = AV.enemy_deck_list()
        assert.are.equal(3, find(r.cards, "card", "Conclave Scholar").n)
        assert.are.equal(2, find(r.cards, "card", "Conclave Scholar").left)
        assert.are.equal(1, find(r.cards, "card", "Hunter's Bow").left)
        assert.are.equal(2, find(r.cards, "card", "Twin Flames").left)
        assert.are.equal(2, find(r.cards, "card", "Liastrum Discharge").left)
        assert.are.equal(1, find(r.discard, "card", "Twin Flames").n)
        assert.are.equal(1, find(r.banished, "card", "Liastrum Discharge").n)
        assert.truthy(r.text:find("STILL TO COME 26 ", 1, true), r.text)
        -- S269: no reuse effect of Polinore's here (no Legacy set, none on the list): no "can come back" claim
        assert.truthy(r.text:find("IN ITS DISCARD 1: 1x Twin Flames", 1, true), r.text)
        assert.truthy(r.text:find("BANISHED 1 (gone for good): 1x Liastrum Discharge", 1, true), r.text)
        assert.truthy(r.text:find("ON THE TABLE OR EQUIPPED 2: 1x Conclave Scholar, 1x Hunter's Bow", 1, true), r.text)
        assert.is_nil(r.text:find("not what is left", 1, true), r.text)
    end)

    it("never below zero: a card seen more often than printed, or not on the list, is reported", function()
        local AV = base("Polinore, Prime Archivist", standard_list("polinore"))
        State.players.player2.discard = { "Twin Flames", "Twin Flames", "Twin Flames", "Unmake" }
        State.players.player2.banish = { "Twin Flames" }
        local r = AV.enemy_deck_list()
        assert.are.equal(0, find(r.cards, "card", "Twin Flames").left)
        local over = find(r.over, "card", "Twin Flames")
        assert.are.same({ card = "Twin Flames", seen = 4, n = 3 }, over)
        assert.are.same({ card = "Unmake", seen = 1, n = 0 }, find(r.over, "card", "Unmake"))
        assert.truthy(r.text:find("Twin Flames (4 seen, 3 printed)", 1, true), r.text)
        assert.truthy(r.text:find("Unmake (1 seen, not on the list)", 1, true), r.text)
        assert.truthy(r.text:find("ALL ACCOUNTED FOR: Twin Flames (3)", 1, true), r.text)
    end)

    it("Runefold Acquisition (its Legacy) reaches only the basic or elite spells in its discard", function()
        local AV = base("Polinore, Prime Archivist", standard_list("polinore"))
        State.players.player2.discard = { "Twin Flames", "Neutralizing Ward", "Demanifest", "Hunter's Bow" }
        assert.is_nil(reuse_of(AV.enemy_deck_list(), "Runefold Acquisition", "its"), "no Legacy: no source")
        State.players.player2.legacy_card = "Runefold Gauntlet"
        local r = AV.enemy_deck_list()
        local e = reuse_of(r, "Runefold Acquisition", "its")
        assert.truthy(e, r.text)
        -- Neutralizing Ward is reaction-only, Demanifest unique, Hunter's Bow not a spell
        assert.are.same({ ["Twin Flames"] = 1 }, names_of(e))
        assert.are.same({ "its Legacy Runefold Gauntlet" }, e.from)
        assert.truthy(
            r.text:find(
                "Runefold Acquisition (its Legacy Runefold Gauntlet): plays a basic or elite spell from its own "
                    .. "discard",
                1,
                true
            ),
            r.text
        )
        assert.truthy(r.text:find("reaches in its discard now: 1x Twin Flames", 1, true), r.text)
    end)

    it(
        "Spell Plunder takes from YOUR discard while a copy is still to come; the seeker's Necromancy from its",
        function()
            local AV = base("Countess Morrida Umberland", standard_list("morrida"))
            State.players.player1.discard = { "Twin Flames", "Unmake", "Hunter's Bow", "Neutralizing Ward" }
            State.players.player2.discard = { "Umberland Shade", "Fleshripper", "Spell Plunder" }
            local r = AV.enemy_deck_list()
            local e = reuse_of(r, "Spell Plunder", "yours")
            assert.truthy(e, r.text)
            assert.are.same({ ["Twin Flames"] = 1 }, names_of(e))
            assert.are.same({ "if it still holds Spell Plunder (1 still to come)" }, e.from)
            assert.is_nil(reuse_of(r, "Spell Plunder", "its"), "an opponent's discard only")
            assert.truthy(r.text:find("reaches in your discard now: 1x Twin Flames", 1, true), r.text)
            -- the Seeker is not on the table: no Necromancy
            assert.is_nil(reuse_of(r, "Necromancy", "its"))
            card_unit("S", "player2", { 0, 1, 0 }, "Countess Morrida Umberland")
            local r2 = AV.enemy_deck_list()
            local n = reuse_of(r2, "Necromancy", "its")
            assert.truthy(n, r2.text)
            -- Fleshripper is elite
            assert.are.same({ ["Umberland Shade"] = 1 }, names_of(n))
            assert.truthy(n.from[1]:find("its Seeker Countess Morrida Umberland", 1, true), n.from[1])
            -- both copies of Spell Plunder accounted for: no longer possible
            State.players.player2.banish = { "Spell Plunder" }
            assert.is_nil(reuse_of(AV.enemy_deck_list(), "Spell Plunder", "yours"))
        end
    )

    it("a custom deck: the list is unknown; the piles and only the publicly sourced reuse notes", function()
        local AV = base("Polinore, Prime Archivist", nil)
        State.players.player2.discard = { "Twin Flames", "Spell Plunder" }
        State.players.player1.discard = { "Twin Flames" }
        State.players.player2.legacy_card = "Runefold Gauntlet"
        local r = AV.enemy_deck_list()
        assert.is_nil(r.error)
        assert.is_false(r.standard)
        assert.are.same({}, r.cards)
        assert.truthy(r.text:find("its deck list is unknown", 1, true), r.text)
        assert.is_nil(r.text:find("STILL TO COME", 1, true), r.text)
        assert.truthy(r.text:find("IN ITS DISCARD 2", 1, true), r.text)
        assert.truthy(reuse_of(r, "Runefold Acquisition", "its"), r.text)
        -- a Spell Plunder seen in its discard is no public source of another copy
        assert.is_nil(reuse_of(r, "Spell Plunder", "yours"), r.text)
    end)

    it("the ENEMY DISCARD fact: nil with nothing reachable; changes when a pile changes", function()
        local AV = base("Polinore, Prime Archivist", standard_list("polinore"))
        assert.is_nil(AV.discard_reuse_fact("player1"))
        State.players.player2.legacy_card = "Runefold Gauntlet"
        assert.is_nil(AV.discard_reuse_fact("player1"), "a live effect that reaches nothing: no line")
        State.players.player2.discard = { "Twin Flames", "Neutralizing Ward" }
        local f1 = AV.discard_reuse_fact("player1")
        assert.are.equal(
            "ENEMY DISCARD: 2 cards, banished 0; reuse: Runefold Acquisition (its Legacy Runefold Gauntlet) "
                .. "reaches 1 in its discard: Twin Flames",
            f1
        )
        State.players.player2.discard = { "Twin Flames", "Neutralizing Ward", "Liastrum Stride" }
        local f2 = AV.discard_reuse_fact("player1")
        assert.are_not.equal(f1, f2)
        assert.truthy(f2:find("reaches 2 in its discard: Liastrum Stride, Twin Flames", 1, true), f2)
        -- in the view, every view (the console shows it when it changed)
        card_unit("A", "player1", { 0, 1, 0 }, "Conclave Scholar")
        Engagement.update()
        assert.are.equal(f2, AV.view().opp.discard_reuse)
    end)

    it("the standard-list fact counts the cancels / preventions still to come", function()
        local AV = base("Polinore, Prime Archivist", standard_list("polinore"))
        local s = AV.standard_list_fact("player1")
        assert.are.equal(
            "enemy standard list: 3 cancels / preventions (2x Neutralizing Ward, 1x Runefold Ward), 3 still to come",
            s
        )
        State.players.player2.discard = { "Neutralizing Ward" }
        assert.truthy(AV.standard_list_fact("player1"):find(", 2 still to come", 1, true))
    end)

    it("every card or skill text that names a discard pile is in the reuse table or the not-applicable one", function()
        dofile("lua/agent_view.lua")
        local AV = AgentView
        local function names_discard(t)
            t = tostring(t or ""):lower()
            return t:find("discard pile", 1, true)
                or t:find("your discard", 1, true)
                or t:find("from a discard", 1, true)
                or t:find("any discard", 1, true)
                or t:find("'s discard", 1, true)
        end
        local missed = {}
        local function check(name, text)
            if names_discard(text) and AV.DISCARD_REUSE[name] == nil and AV.DISCARD_NOT_REUSE[name] == nil then
                missed[#missed + 1] = name
            end
        end
        for name, cd in pairs(CARD_DB) do
            check(name, cd.ability_text)
        end
        for name, sk in pairs(SKILL_DB) do
            for _, t in pairs(sk.levels or {}) do
                check(name, t)
            end
        end
        table.sort(missed)
        assert.are.same({}, missed)
        for name in pairs(AV.DISCARD_REUSE) do
            assert.truthy(CARD_DB[name] or SKILL_DB[name], "no card or skill " .. name)
            assert.is_nil(AV.DISCARD_NOT_REUSE[name], name .. " in both tables")
        end
        for name in pairs(AV.DISCARD_NOT_REUSE) do
            assert.truthy(CARD_DB[name] or SKILL_DB[name], "no card or skill " .. name)
        end
    end)
end)
