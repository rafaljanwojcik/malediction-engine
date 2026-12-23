-- S281: the helpers (`threats`, `threats deck`, `kill_plan`, `odds`, `combos`, `husks`) asked before the seat's first
-- decision. The headless console makes the game's coroutine at once but runs it (State.init: units, players) only
-- when the first decision is asked for, so a helper called earlier found State.units nil and raised "agent_view.lua:
-- attempt to index a nil value (field 'units')" from AB.uid_of. It now answers a plain line instead.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

describe("S281 the helpers before the game has started", function()
    before_each(function()
        _tts_mock.snapshot()
    end)
    after_each(function()
        _tts_mock.restore()
        rawset(_G, "AgentView", nil)
    end)

    it("answer that the game has not reached the first decision, and read the state once it has", function()
        State.init()
        dofile("lua/agent_view.lua")
        local AV = AgentView
        AV.C.me = "player1"
        AV._rc = {}
        local units, players = State.units, State.players
        State.units, State.players = nil, nil
        local asks = {
            { op = "threats", unit = "deck" },
            { op = "threats" },
            { op = "threats", unit = "E1" },
            { op = "kill_plan", unit = "E1" },
            { op = "kill_plan", unit = "all" },
            { op = "odds", unit = "M1", target = "E1" },
            { op = "combos" },
            { op = "husks" },
        }
        for _, req in ipairs(asks) do
            local ok, r = pcall(AV.query, req)
            assert.is_true(ok, req.op .. " raised: " .. tostring(r))
            assert.are.equal(AV.NOT_STARTED, r.error, req.op)
        end
        -- units without players is not a started game either
        State.units = units
        local ok, r = pcall(AV.query, { op = "threats", unit = "deck" })
        assert.is_true(ok)
        assert.are.equal(AV.NOT_STARTED, r.error)
        -- once the state exists, the helper reads it as before (an unknown unit, not "not started")
        State.players = players
        ok, r = pcall(AV.query, { op = "threats", unit = "E9" })
        assert.is_true(ok, tostring(r))
        assert.are.equal("no unit E9", r.error)
    end)
end)
