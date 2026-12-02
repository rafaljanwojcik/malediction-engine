-- S178 (the agent view's cost; the owner: "quite frequently the game freezes and is not responding"): the build memo
-- of the engine's move check (AB.vm). One build of the view asks Movement.validate_move the same question in the
-- same state more than once; the answer is kept for that build only, under the question AND every piece of state a
-- probe of the view writes, and handed out as a copy. Nothing the agent reads may change.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

local MAULER = "Cabra Mauler"
local RAIDER = "Boneclaw Raider"

local function card_unit(id, owner, pos, card_name)
    local card = CARD_DB[card_name]
    assert(card, "fixture drift: no CARD_DB row for " .. card_name)
    local stats = Bridge._map_card_stats(card)
    State.add_test_unit({
        unit_id = id,
        owner = owner,
        card_name = card_name,
        position = pos,
        stats = stats,
        skills = {},
        max_health = stats.hp,
        health = stats.hp,
    })
    return id
end

describe("S178 the view's build memo of the move check (Lua)", function()
    local AV, calls, real

    before_each(function()
        _tts_mock.snapshot()
        State.init()
        State.round = 3
        State.current_phase = "action"
        State._legacy_effects = {}
        card_unit("M", "player1", { 0, 1, 0 }, MAULER)
        card_unit("R", "player2", { 6, 1, 0 }, RAIDER)
        State.current_activation = { unit_id = "M", ap_remaining = 2, ap = 2 }
        Engagement.update()
        dofile("lua/agent_view.lua")
        AV = AgentView
        AV.C.me = "player1"
        calls = 0
        real = Movement.validate_move
        Movement.validate_move = function(...)
            calls = calls + 1
            return real(...)
        end
    end)
    after_each(function()
        Movement.validate_move = real
        State.current_activation = nil
        _tts_mock.restore()
        rawset(_G, "AgentView", nil)
    end)

    local DEST = { 1, 1, 0 }

    it("M1. outside a build nothing is kept: every question reaches the engine", function()
        assert.is_nil(AV._bm)
        AV.vm("M", DEST)
        AV.vm("M", DEST)
        assert.equals(2, calls)
    end)

    it("M2. inside a build the same question in the same state reaches the engine once", function()
        AV._bm = {}
        local a = AV.vm("M", DEST)
        local b = AV.vm("M", { 1, 1, 0 })
        assert.equals(1, calls)
        assert.is_true(a.valid)
        assert.same(a, b)
    end)

    it("M3. a kept answer is handed out as a copy: writing into one changes no later answer", function()
        AV._bm = {}
        local a = AV.vm("M", DEST)
        assert.is_table(a.path)
        local want = #a.path
        a.valid = false
        a.path[#a.path + 1] = { 99, 99 }
        local b = AV.vm("M", DEST)
        b.valid = "spoiled"
        local c = AV.vm("M", DEST)
        assert.equals(1, calls)
        assert.is_true(c.valid)
        assert.equals(want, #c.path)
        assert.are_not.equal(b.path, c.path)
    end)

    it("M4. another destination, another unit or another option is another question", function()
        AV._bm = {}
        AV.vm("M", DEST)
        AV.vm("M", { 1.5, 1, 0 })
        assert.equals(2, calls)
        AV.vm("R", { 6.5, 1, 0 })
        assert.equals(3, calls)
        AV.vm("M", DEST, { max_distance = 1 })
        assert.equals(4, calls)
        AV.vm("M", DEST, { max_distance = 2 })
        assert.equals(5, calls)
        AV.vm("M", DEST, { max_distance = 2 })
        assert.equals(5, calls)
    end)

    -- each piece of state a probe of the view writes, changed alone: the question is asked again, and asked once
    -- more only (the new state is kept too); put back, the first answer serves again
    -- (`no_return`: a unit added and taken away may leave the engine's unit table in another order, and the state
    -- then reads as another one: a question asked once more, never a wrong answer; nothing is claimed there)
    local function asked_again(label, change, undo, no_return)
        it("M5. " .. label .. " changed: the engine is asked again", function()
            AV._bm = {}
            AV.vm("M", DEST)
            change()
            Engagement.update()
            AV.vm("M", DEST)
            AV.vm("M", DEST)
            assert.equals(2, calls)
            undo()
            Engagement.update()
            local again = AV.vm("M", DEST)
            assert.is_true(again.valid)
            if not no_return then
                assert.equals(2, calls)
            end
        end)
    end

    asked_again("another unit's position", function()
        State.units.R.position = { 5, 1, 0 }
    end, function()
        State.units.R.position = { 6, 1, 0 }
    end)
    asked_again("a unit's exhausted flag", function()
        State.units.R.exhausted = true
    end, function()
        State.units.R.exhausted = false
    end)
    asked_again("a unit's health", function()
        State.units.R.health = 1
    end, function()
        State.units.R.health = State.units.R.max_health
    end)
    asked_again("the phase", function()
        State.current_phase = "refresh"
    end, function()
        State.current_phase = "action"
    end)
    asked_again("a field of the activation", function()
        State.current_activation.ap_remaining = 1
    end, function()
        State.current_activation.ap_remaining = 2
    end)
    asked_again("a stand-in unit on the board", function()
        card_unit("X", "player2", { -6, 1, 0 }, RAIDER)
    end, function()
        State.units.X = nil
    end, true)

    it("M6. the activation replaced by another table is another state", function()
        AV._bm = {}
        AV.vm("M", DEST)
        local old = State.current_activation
        State.current_activation = nil
        AV.vm("M", DEST)
        State.current_activation = old
        AV.vm("M", DEST)
        assert.equals(2, calls)
    end)

    it("M7. a build's memo does not outlive it: the view, a query and the rows leave none behind", function()
        AV.view("M")
        assert.is_nil(AV._bm)
        local after_view = calls
        assert.is_true(after_view > 0)
        AV.C.me = "player1"
        AV.query({ op = "view" })
        assert.is_nil(AV._bm)
        local before = calls
        AV.vm("M", DEST)
        AV.vm("M", DEST)
        assert.equals(2, calls - before)
    end)

    it("M8. the view reads the same with the memo and with every question sent to the engine", function()
        local with = AV.view("M", true)
        local vm = AV.vm
        AV.vm = function(uid, dest, opts)
            return Movement.validate_move(uid, dest, opts)
        end
        AV._exp_cache, AV._closed_cache = nil, nil
        local without = AV.view("M", true)
        AV.vm = vm
        assert.is_table(with)
        assert.same(with, without)
    end)
end)
