-- S193 stage 2A (6.9b, owner ruling 2026-12-05): "Switch to manual play"
-- stays; ONLINE it needs both players. Pressing it opens the confirm for both
-- seats, the switch happens only once both accept, either No (or the 60 s
-- timeout) cancels with a line to both. Hot seat is unchanged: one Yes.
-- EngineMode's hand-over itself is spec/s95_manual_handover_spec.lua's; here
-- it is a spy.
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
require("lua.bridge")
require("lua.ui")

local attrs, said, seated, handovers

local function said_has(fragment)
    for _, s in ipairs(said) do
        if s:find(fragment, 1, true) then
            return true
        end
    end
    return false
end

before_each(function()
    _tts_mock.snapshot()
    State.init()
    State.round = 3
    State.current_phase = "action"
    State.setup_started = true
    attrs, said, handovers = {}, {}, 0
    seated = { Red = true, Blue = true }
    _G.UI.setAttribute = function(id, attr, value)
        attrs[id .. "." .. attr] = value
    end
    _G.printToAll = function(msg)
        table.insert(said, msg)
    end
    _G.Player = setmetatable({}, {
        __index = function(_, color)
            return { color = color, seated = seated[color] == true }
        end,
    })
    _G.EngineMode = {
        enabled = true,
        handover_refusal = function()
            return nil
        end,
        say_refusal = function() end,
        handover_to_manual = function()
            handovers = handovers + 1
        end,
    }
    UI_Engine._manual_votes = nil
    UI_Engine._manual_confirm_epoch = nil
end)

after_each(function()
    UI_Engine._manual_votes = nil
    UI_Engine._manual_confirm_epoch = nil
    _tts_mock.restore()
end)

local RED, BLUE, GREY = { color = "Red" }, { color = "Blue" }, { color = "Grey" }

describe("S193 6.9b: hot seat is unchanged", function()
    it("one press and one Yes hand over; the panel is unrestricted", function()
        State.hot_seat = true
        _G.onManualPlayClick(RED)
        assert.are.equal("true", attrs["engineManualConfirm.active"])
        assert.are.equal("", attrs["engineManualConfirm.visibility"])
        _G.onManualPlayConfirm(RED)
        assert.are.equal(1, handovers)
    end)
end)

describe("S193 6.9b: online, both players accept", function()
    before_each(function()
        State.hot_seat = false
    end)

    it("the press opens the confirm for both seats and tells both", function()
        _G.onManualPlayClick(RED)
        assert.are.equal("true", attrs["engineManualConfirm.active"])
        assert.are.equal("Red|Blue", attrs["engineManualConfirm.visibility"])
        assert.is_truthy(attrs["engineManualConfirmText.text"]:find("Both players must accept", 1, true))
        assert.is_true(said_has("Red asked to switch this game to manual play"))
        assert.are.equal(0, handovers)
    end)

    it("one Yes is not enough; the second seat's Yes hands over", function()
        _G.onManualPlayClick(RED)
        _G.onManualPlayConfirm(RED)
        assert.are.equal(0, handovers, "Red alone must not switch the game")
        assert.are.equal("Blue", attrs["engineManualConfirm.visibility"], "the confirm stays up for Blue only")
        assert.are.equal("true", attrs["engineManualConfirm.active"])
        assert.is_true(said_has("Red accepts manual play; waiting for Blue"))
        _G.onManualPlayConfirm(BLUE)
        assert.are.equal(1, handovers)
        assert.are.equal("false", attrs["engineManualConfirm.active"])
    end)

    it("the same seat accepting twice is still one vote", function()
        _G.onManualPlayClick(BLUE)
        _G.onManualPlayConfirm(BLUE)
        _G.onManualPlayConfirm(BLUE)
        assert.are.equal(0, handovers)
    end)

    it("either No cancels, with a line to both, and a Yes still in flight refuses", function()
        _G.onManualPlayClick(RED)
        _G.onManualPlayConfirm(RED)
        _G.onManualPlayCancel(BLUE)
        assert.are.equal(0, handovers)
        assert.are.equal("false", attrs["engineManualConfirm.active"])
        assert.is_true(said_has("Blue kept the rules engine"))
        _G.onManualPlayConfirm(BLUE)
        assert.are.equal(0, handovers)
        assert.is_true(said_has(UI_Engine.MANUAL_STALE_CONFIRM))
    end)

    it("the timeout cancels, with a line to both", function()
        _G.onManualPlayClick(RED)
        _G.onManualPlayConfirm(RED)
        assert.is_true(_tts_mock.wait_timeout() >= 1)
        assert.are.equal("false", attrs["engineManualConfirm.active"])
        assert.is_true(said_has(UI_Engine.MANUAL_VOTE_TIMEOUT))
        _G.onManualPlayConfirm(BLUE)
        assert.are.equal(0, handovers)
    end)

    -- Amended in review fix R-H5: a press while a vote is open now KEEPS that
    -- vote (it used to replace it, wiping the other seat's acceptance).
    it("a vote's window ends when the vote closes; a press while open keeps it", function()
        _G.onManualPlayClick(RED)
        assert.are.equal(1, _tts_mock.wait_pending())
        _G.onManualPlayCancel(RED)
        assert.are.equal(1, _tts_mock.wait_settle(), "a closed vote's window ends quietly")
        assert.are.equal(0, _tts_mock.wait_pending())
        _G.onManualPlayClick(RED)
        _G.onManualPlayClick(BLUE) -- pressed again while open: the same vote
        assert.are.equal(0, _tts_mock.wait_settle(), "the open vote's window is not replaced")
        assert.are.equal(1, _tts_mock.wait_pending(), "the live vote's window stays")
        assert.is_false(said_has(UI_Engine.MANUAL_VOTE_TIMEOUT))
    end)

    it("a spectator can neither vote nor cancel", function()
        _G.onManualPlayClick(RED)
        _G.onManualPlayConfirm(GREY)
        _G.onManualPlayCancel(GREY)
        assert.are.equal("true", attrs["engineManualConfirm.active"])
        _G.onManualPlayConfirm(RED)
        _G.onManualPlayConfirm(BLUE)
        assert.are.equal(1, handovers)
    end)

    it("a seat that emptied is not waited for (fall-open)", function()
        _G.onManualPlayClick(RED)
        seated.Blue = false
        _G.onManualPlayConfirm(RED)
        assert.are.equal(1, handovers)
    end)

    it("a scripted Yes (no Player) hands over at once, as today", function()
        _G.onManualPlayClick(RED)
        _G.onManualPlayConfirm(nil)
        assert.are.equal(1, handovers)
    end)
end)
