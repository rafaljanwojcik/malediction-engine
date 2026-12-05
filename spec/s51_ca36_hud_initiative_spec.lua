-- S51 CA-36: the HUD names the initiative holder.
--
-- 1. The engine HUD info row (engineP1Info / engineP2Info) carries "  [INIT]"
--    on the HOLDER's cell only, painted from State.initiative on every
--    UI_Engine.update() -- and only once somebody HOLDS initiative
--    (State.initiative_assigned). State.init seeds State.initiative =
--    "player1", which is not a holder: before the setup bid (whose stake IS
--    initiative) neither cell is marked, matching the token on its neutral home.
-- 2. The challenger's initiative-bid prompt names the holder ("P<n> holds
--    initiative") -- the one moment a player decides based on who holds it.
-- 3. The holder's defense prompt is untouched.
require("spec.tts_mock")
require("lua.config")
require("lua.cards")
require("lua.state")
require("lua.events")
require("lua.movement")
require("lua.geometry")
require("lua.terrain")
require("lua.placement")
require("lua.phases")
require("lua.ui")

before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

describe("S51 CA-36 -- the HUD names the initiative holder", function()
    local ui_calls

    ---Last value written to (id, attr) in this test.
    ---@param id string
    ---@param attr string
    ---@return string|nil
    local function last_value(id, attr)
        local found = nil
        for _, c in ipairs(ui_calls) do
            if c.id == id and c.attr == attr then
                found = c.val
            end
        end
        return found
    end

    before_each(function()
        State.init()
        Events.reset()
        ui_calls = {}
        _G.UI.setAttribute = function(id, attr, val)
            table.insert(ui_calls, { id = id, attr = attr, val = val })
        end
        -- Bridge is not loaded by this file. The `_G.Bridge` stub keeps these
        -- examples independent of whether it is: the challenger prompt calls
        -- Bridge.highlight_bid_zone, and the stub neutralises it.
        _G.Bridge = { highlight_bid_zone = function() end }
        State.players.player1.echo = 4
        State.players.player1.mastery = 12
        State.players.player2.echo = 6
        State.players.player2.mastery = 8
    end)

    it("before anybody holds initiative (State.init's seed) NEITHER cell carries [INIT]", function()
        -- State.init: initiative = "player1" (a seed), initiative_assigned = false.
        assert.is_false(State.initiative_assigned, "fixture: State.init must leave initiative unassigned")
        UI_Engine.update()
        assert.are.equal("P1  Echo: 4  Mastery: 12", last_value("engineP1Info", "text"))
        assert.are.equal("P2  Echo: 6  Mastery: 8", last_value("engineP2Info", "text"))
    end)

    it("player1 holds: the P1 cell carries [INIT], the P2 cell does not", function()
        State.initiative = "player1"
        State.initiative_assigned = true
        UI_Engine.update()
        local p1 = last_value("engineP1Info", "text")
        local p2 = last_value("engineP2Info", "text")
        assert.are.equal("P1  Echo: 4  Mastery: 12  [INIT]", p1)
        assert.are.equal("P2  Echo: 6  Mastery: 8", p2)
    end)

    it("flipping to player2 moves the marker: both cells are re-asserted", function()
        State.initiative = "player1"
        State.initiative_assigned = true
        UI_Engine.update()
        ui_calls = {}
        State.initiative = "player2"
        UI_Engine.update()
        local p1 = last_value("engineP1Info", "text")
        local p2 = last_value("engineP2Info", "text")
        assert.is_not_nil(p1, "the P1 cell was not repainted on the flip")
        assert.is_not_nil(p2, "the P2 cell was not repainted on the flip")
        assert.are.equal("P1  Echo: 4  Mastery: 12", p1)
        assert.are.equal("P2  Echo: 6  Mastery: 8  [INIT]", p2)
    end)

    it("the challenger prompt names a player2 holder (from the bid's context)", function()
        State.initiative = "player2"
        UI_Decision._show_initiative_bid_challenger({
            type = "initiative_bid_challenger",
            player_key = "player1",
            context = { holder = "player2" },
        })
        local text = last_value("enginePromptText", "text")
        assert.is_not_nil(text)
        assert.truthy(text:find("P2 holds initiative", 1, true), "prompt was: " .. tostring(text))
        assert.is_nil(text:find("P1 holds", 1, true))
        assert.are.equal("Pass", last_value("enginePromptBtn1", "text"))
    end)

    -- S2-UI-3: the bid's own context.holder wins over State.initiative. The
    -- two disagree here ONLY so the precedence is observable.
    it("the challenger prompt prefers context.holder over State.initiative", function()
        State.initiative = "player1"
        UI_Decision._show_initiative_bid_challenger({
            type = "initiative_bid_challenger",
            player_key = "player1",
            context = { holder = "player2" },
        })
        local text = last_value("enginePromptText", "text")
        assert.truthy(text:find("P2 holds initiative", 1, true), "prompt was: " .. tostring(text))
        assert.is_nil(text:find("P1 holds", 1, true))
    end)

    it("the challenger prompt falls back to State.initiative when the context has no holder", function()
        State.initiative = "player2"
        UI_Decision._show_initiative_bid_challenger({
            type = "initiative_bid_challenger",
            player_key = "player1",
            context = {},
        })
        local text = last_value("enginePromptText", "text")
        assert.truthy(text:find("P2 holds initiative", 1, true), "prompt was: " .. tostring(text))
    end)

    it("the challenger prompt names a player1 holder too", function()
        State.initiative = "player1"
        UI_Decision._show_initiative_bid_challenger({
            type = "initiative_bid_challenger",
            player_key = "player2",
            context = { holder = "player1" },
        })
        local text = last_value("enginePromptText", "text")
        assert.truthy(text:find("P1 holds initiative", 1, true), "prompt was: " .. tostring(text))
    end)

    -- S193 (6.1) amended: the text now names the drop target (the gold square)
    -- and still says the bid is face-down (D12).
    it("the holder/defense prompt text names the gold square and keeps face-down", function()
        State.initiative = "player2"
        UI_Decision._show_initiative_bid_holder({
            type = "initiative_bid_holder",
            player_key = "player2",
            context = { challenger = "player1" },
        })
        assert.are.equal(
            "INITIATIVE DEFENSE — Their bid is face-down. Drag a card into the gold square in the middle "
                .. "of the battlefield to bid blind, or forfeit",
            last_value("enginePromptText", "text")
        )
        assert.are.equal("Forfeit", last_value("enginePromptBtn1", "text"))
    end)
end)
