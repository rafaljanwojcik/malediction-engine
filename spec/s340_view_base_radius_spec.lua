-- S340 (step 12, decision 5): the agent view's unit rows carry each unit's base radius (`base_r`, inches, to 0.01),
-- read through the engine's ONE base-radius source (Movement.base_radius_of: an explicit `base_radius`, else the
-- standee's bounds via Bridge.get_base_radius, else the engine's 0.75" fallback), so the connector's community notes
-- can measure "within 6 in" rim to rim. A new field only: every other field of the row is as before.
-- Real CARD_DB rows only.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local MAULER = "Cabra Mauler"
local THUNDER = "Thundersteps"

local function card_unit(id, owner, pos, card_name, extra)
    local card = CARD_DB[card_name]
    assert(card, "fixture drift: no CARD_DB row for " .. card_name)
    local stats = Bridge._map_card_stats(card)
    local skills = {}
    for _, s in ipairs(card.skills or {}) do
        table.insert(skills, { name = s.name, level = s.level })
    end
    local spec = {
        unit_id = id,
        owner = owner,
        card_name = card_name,
        position = pos,
        stats = stats,
        skills = skills,
        max_health = stats.hp,
        health = stats.hp,
    }
    State.add_test_unit(spec)
    for k, v in pairs(extra or {}) do
        State.units[id][k] = v
    end
    EffectRegistry.register_unit_skills(id)
    return id
end

local function row_of(v, code)
    for _, u in ipairs(v.units or {}) do
        if u.id == code then
            return u
        end
    end
    return nil
end

describe("S340 the view's unit base radius", function()
    local saved = {}
    local function stub(tbl, key, fn)
        table.insert(saved, { tbl = tbl, key = key, val = tbl[key] })
        tbl[key] = fn
    end

    before_each(function()
        _tts_mock.snapshot()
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
            State.players[pk].mastery = 0
        end
    end)
    after_each(function()
        for i = #saved, 1, -1 do
            saved[i].tbl[saved[i].key] = saved[i].val
        end
        saved = {}
        if State then
            State.pending_decision = nil
            State.current_activation = nil
        end
        _tts_mock.restore()
        rawset(_G, "AgentView", nil)
    end)

    local function view(me)
        Engagement.update()
        dofile("lua/agent_view.lua")
        local AV = AgentView
        AV.C.me = me or "player1"
        AV._rc = {}
        AV._exp_cache = nil
        return AV, AV.view(nil, true)
    end

    it("an explicit base radius (the headless world's) per unit, to 0.01", function()
        card_unit("A", "player1", { 0, 1, 0 }, THUNDER, { base_radius = 0.8865 })
        card_unit("B", "player2", { 10, 1, 0 }, MAULER, { base_radius = 0.591 })
        local AV, v = view("player1")
        assert.are.equal(0.89, row_of(v, AV.code("A")).base_r)
        assert.are.equal(0.59, row_of(v, AV.code("B")).base_r)
    end)

    it("a standee's radius by its guid (Bridge.get_base_radius), as the engine reads it", function()
        stub(Bridge, "get_base_radius", function(guid)
            return ({ gA = 1.182, gB = 0.4 })[guid]
        end)
        card_unit("A", "player1", { 0, 1, 0 }, THUNDER, { guid = "gA" })
        card_unit("B", "player2", { 10, 1, 0 }, MAULER, { guid = "gB" })
        local AV, v = view("player1")
        assert.are.equal(1.18, row_of(v, AV.code("A")).base_r)
        assert.are.equal(0.4, row_of(v, AV.code("B")).base_r)
    end)

    it("is THE engine read (Movement.base_radius_of); nil when that read fails, the row otherwise whole", function()
        card_unit("A", "player1", { 0, 1, 0 }, THUNDER)
        card_unit("B", "player2", { 10, 1, 0 }, MAULER)
        local calls = {}
        stub(Movement, "base_radius_of", function(e)
            calls[#calls + 1] = e
            return e == "A" and 1.234 or 0.5
        end)
        local AV, v = view("player1")
        assert.are.equal(1.23, row_of(v, AV.code("A")).base_r)
        assert.are.equal(0.5, row_of(v, AV.code("B")).base_r)
        assert.truthy(#calls >= 2)
        Movement.base_radius_of = function()
            error("unreadable")
        end
        local AV2, v2 = view("player1")
        local ra = row_of(v2, AV2.code("A"))
        assert.is_nil(ra.base_r)
        assert.are.equal(THUNDER, ra.card)
        assert.truthy(ra.x and ra.z and ra.hp)
    end)

    it("with no standee and no override: the engine's own 0.75 in fallback", function()
        card_unit("A", "player1", { 0, 1, 0 }, THUNDER)
        local AV, v = view("player1")
        assert.are.equal(0.75, row_of(v, AV.code("A")).base_r)
    end)

    it("adds a field only: the rest of the row does not depend on the radius", function()
        card_unit("A", "player1", { 0, 1, 0 }, THUNDER, { base_radius = 0.5 })
        card_unit("B", "player2", { 10, 1, 0 }, MAULER, { base_radius = 0.5 })
        local AV, v1 = view("player1")
        local j1 = {}
        for _, u in ipairs(v1.units) do
            u.base_r = nil
            j1[#j1 + 1] = AV.json(u)
        end
        -- AMENDED S403 (planeval15 game 009 follow-up: a base of radius AB.LARGE_BASE_RADIUS (1.0") or more is said on
        -- the unit line's traits): the field-only check is made below that threshold (0.9)
        State.units.A.base_radius = 0.9
        State.units.B.base_radius = 0.9
        local AV2, v2 = view("player1")
        for i, u in ipairs(v2.units) do
            assert.are.equal(0.9, u.base_r)
            u.base_r = nil
            assert.are.equal(j1[i], AV2.json(u))
        end
    end)
end)
