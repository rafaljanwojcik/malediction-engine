-- S193 (online fixes, stage S2C, item 7): the agent's event lines and stage 1's new chat lines.
-- The relic claim's "could not be moved under <unit>'s card. Move it under the unit by hand." is the
-- physical-card layer speaking: headless no relic card is ever bound, so it would follow every display claim. It is
-- noise to the agent, as the older "could not be moved to ... move it by hand" line is. Every resolved-fact line
-- stage 1 added (the cast line, the claim outcome, Andravon's Protection, the claim refusal) stays visible.

local Game = dofile("scripts/bot_match/game.lua")
Game.load_engine(".")

describe("S193 S2C: the agent's view of stage 1's chat lines", function()
    local AB

    before_each(function()
        _tts_mock.snapshot()
        State.init()
        rawset(_G, "GAME_REF", Game)
        rawset(_G, "C", {
            me = "player1",
            log = {},
            offered = function(_, list)
                return list
            end,
        })
        AB = dofile("scripts/agent_bridge/bridge.lua")
    end)

    after_each(function()
        _tts_mock.restore()
        rawset(_G, "C", nil)
        rawset(_G, "GAME_REF", nil)
    end)

    local function seen(line)
        rawget(_G, "C").log = { line }
        return AB.seat_line(1)
    end

    it("drops the relic claim's move-it-by-hand line", function()
        assert.is_nil(
            seen("Martyr's Vexillum could not be moved under Test Unit's card. Move it under the unit by hand.")
        )
    end)

    for _, line in ipairs({
        "Red casts Telekinesis on Citadel Knight.",
        "Blue casts Mind Harvest.",
        "Red claims Martyr's Vexillum with Test Unit: +10 Mastery (now 10).",
        "Red passes the relic claim.",
        "That claim was refused: not one of this player's claimable unit + husk pairs.",
        "Andravon's Protection prevented 3 of 4",
        "Citadel Knight cannot claim a relic: it is engaged.",
    }) do
        it("keeps a resolved-fact line: " .. line, function()
            assert.is_not_nil(seen(line))
        end)
    end
end)
