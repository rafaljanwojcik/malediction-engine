-- S193 review fixes, stage F3 (lua/ui.lua):
--   R-S4 / R-H5 / R-D6  the manual-play vote: a hot-seat confirm that is still
--                       open when the table goes online becomes a vote; a
--                       second press keeps the open vote; a refused press
--                       closes the vote (no timeout line for a closed panel);
--   R-H3                online, UI_Decision.hide() keeps the action panels'
--                       owner restriction until the next prompt paints;
--   R-S1 (ui part)      a prompt owned by an ABSENT seat (Bridge.seat_absent,
--                       F2) shows "Waiting for <Color> to return to their
--                       seat", opens no buttons, refuses a coloured click, and
--                       comes back when the seat is taken again.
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

local attrs, said, seated, handovers, refusal

local function said_has(fragment)
    for _, s in ipairs(said) do
        if s:find(fragment, 1, true) then
            return true
        end
    end
    return false
end

local saved_absent, saved_refresh

before_each(function()
    _tts_mock.snapshot()
    State.init()
    Events.reset()
    State.round = 3
    State.current_phase = "action"
    State.setup_started = true
    attrs, said, handovers, refusal = {}, {}, 0, nil
    seated = { Red = true, Blue = true }
    _G.UI.setAttribute = function(id, attr, value)
        attrs[id .. "." .. attr] = value
    end
    _G.UI.setXml = function() end
    _G.UI.getXml = function()
        return ""
    end
    _G.printToAll = function(msg)
        table.insert(said, msg)
    end
    _G.broadcastToAll = function() end
    _G.Player = setmetatable({}, {
        __index = function(_, color)
            return { color = color, seated = seated[color] == true }
        end,
    })
    _G.EngineMode = {
        enabled = true,
        handover_refusal = function()
            return refusal
        end,
        say_refusal = function() end,
        handover_to_manual = function()
            handovers = handovers + 1
        end,
    }
    UI_Engine._manual_votes = nil
    UI_Engine._manual_confirm_epoch = nil
    saved_absent, saved_refresh = Bridge.seat_absent, Bridge.refresh_hot_seat
    UI_Decision.hide()
    UI_Decision.reset_seat_cue()
end)

after_each(function()
    Bridge.seat_absent, Bridge.refresh_hot_seat = saved_absent, saved_refresh
    UI_Engine._manual_votes = nil
    UI_Engine._manual_confirm_epoch = nil
    _tts_mock.restore()
end)

local RED, BLUE = { color = "Red" }, { color = "Blue" }

-- ===========================================================================
describe("F3 R-S4: a hot-seat confirm still open when the table goes online", function()
    it("a Yes after the second human sits down is a vote, not a hand-over", function()
        State.hot_seat = true
        _G.onManualPlayClick(RED)
        assert.are.equal("true", attrs["engineManualConfirm.active"])
        State.hot_seat = false -- Blue sat down
        _G.onManualPlayConfirm(RED)
        assert.are.equal(0, handovers, "one click must not hand an online game over")
        assert.are.equal("Blue", attrs["engineManualConfirm.visibility"], "the confirm stays up for Blue")
        assert.is_true(said_has("Red accepts manual play; waiting for Blue"))
        _G.onManualPlayConfirm(BLUE)
        assert.are.equal(1, handovers)
    end)

    it("the seat-map callback turns the open confirm into a vote for both seats", function()
        State.hot_seat = true
        _G.onManualPlayClick(RED)
        Bridge.refresh_hot_seat = function()
            State.hot_seat = false
        end
        onPlayerChangeColor("Blue")
        assert.are.equal("Red|Blue", attrs["engineManualConfirm.visibility"])
        assert.is_truthy(attrs["engineManualConfirmText.text"]:find("Both players must accept", 1, true))
        assert.is_not_nil(UI_Engine._manual_votes)
    end)

    it("hot seat stays one press and one Yes", function()
        State.hot_seat = true
        _G.onManualPlayClick(RED)
        _G.onManualPlayConfirm(RED)
        assert.are.equal(1, handovers)
    end)

    it("a scripted Yes (no Player) still hands over at once", function()
        State.hot_seat = true
        _G.onManualPlayClick(RED)
        State.hot_seat = false
        _G.onManualPlayConfirm(nil)
        assert.are.equal(1, handovers)
    end)
end)

describe("F3 R-H5: pressing the button again keeps the open vote", function()
    it("the first seat's vote survives a second press and the window is not restarted", function()
        State.hot_seat = false
        _G.onManualPlayClick(RED)
        _G.onManualPlayConfirm(RED)
        _G.onManualPlayClick(BLUE)
        assert.are.equal(1, _tts_mock.wait_pending(), "still one window")
        assert.are.equal(0, _tts_mock.wait_settle(), "the live window did not end")
        assert.is_true(UI_Engine._manual_votes.player1 == true, "Red's vote kept")
        _G.onManualPlayConfirm(BLUE)
        assert.are.equal(1, handovers)
    end)
end)

describe("F3 R-D6: a refused press closes the vote", function()
    it("forgets the votes, ends the window quietly, and the timeout says nothing", function()
        State.hot_seat = false
        _G.onManualPlayClick(RED)
        refusal = "not now"
        _G.onManualPlayClick(RED)
        assert.is_nil(UI_Engine._manual_votes)
        assert.are.equal("false", attrs["engineManualConfirm.active"])
        _tts_mock.wait_timeout()
        assert.is_false(said_has(UI_Engine.MANUAL_VOTE_TIMEOUT))
    end)
end)

-- ===========================================================================
describe("F3 R-H3: hide() keeps the action panels' owner restriction online", function()
    local PANELS = { "engineSkills", "engineActiveRelics", "engineLegacies" }
    local function action_menu()
        local d = {
            type = "action_choose_action",
            player_key = "player1",
            context = { ap = 2, available_skills = { { skill_name = "Cleave", ap_cost = 1 } } },
            callback = function() end,
        }
        State.pending_decision = d
        UI_Decision.show(d)
    end

    it("online: still Red's after hide()", function()
        State.hot_seat = false
        action_menu()
        UI_Decision.hide()
        for _, id in ipairs(PANELS) do
            assert.are.equal("Red", attrs[id .. ".visibility"], id)
        end
    end)

    it("hot seat: hide() still clears them (unchanged)", function()
        State.hot_seat = true
        action_menu()
        attrs["engineSkills.visibility"] = "Red" -- a latched restriction
        UI_Decision.hide()
        for _, id in ipairs(PANELS) do
            assert.are.equal("", attrs[id .. ".visibility"], id)
        end
    end)

    it("going back to hot seat clears the kept restriction", function()
        State.hot_seat = false
        action_menu()
        UI_Decision.hide()
        State.pending_decision = nil
        seated.Blue = false
        Bridge.refresh_hot_seat = function()
            State.hot_seat = true
        end
        onPlayerDisconnect(BLUE)
        for _, id in ipairs(PANELS) do
            assert.are.equal("", attrs[id .. ".visibility"], id)
        end
    end)
end)

-- ===========================================================================
describe("F3 R-S1: a prompt owned by an absent seat", function()
    local resolved
    local function bid_for_blue()
        resolved = false
        local d = {
            type = "action_choose_action",
            player_key = "player2",
            context = { ap = 2 },
            callback = function()
                resolved = true
            end,
        }
        State.pending_decision = d
        UI_Decision.show(d)
    end

    before_each(function()
        State.hot_seat = false
        seated.Blue = false
        Bridge.refresh_hot_seat = function() end -- F2's sticky online
        Bridge.seat_absent = function(pk)
            return pk == "player2" and not seated.Blue
        end
    end)

    it("says who is awaited and opens no buttons", function()
        bid_for_blue()
        assert.are.equal("Waiting for Blue to return to their seat", attrs["enginePromptText.text"])
        assert.are.equal("true", attrs["enginePrompt.active"])
        assert.are.equal("false", attrs["enginePromptBtn1.active"])
        assert.are.equal("false", attrs["enginePromptBtn2.active"])
    end)

    it("refuses the remaining seat's click; a scripted answer still goes through", function()
        bid_for_blue()
        onDecisionBtn1(RED)
        assert.is_false(resolved)
        onDecisionBtn1(nil)
        assert.is_true(resolved)
    end)

    it("the action menu of an absent seat shows no action panels", function()
        resolved = false
        local d = {
            type = "action_choose_action",
            player_key = "player2",
            context = { ap = 2, available_skills = { { skill_name = "Cleave", ap_cost = 1 } } },
            callback = function() end,
        }
        State.pending_decision = d
        UI_Decision.show(d)
        assert.are.equal("Waiting for Blue to return to their seat", attrs["enginePromptText.text"])
        assert.are.equal("false", attrs["engineSkills.active"])
    end)

    it("the prompt comes back when the seat is taken again", function()
        bid_for_blue()
        seated.Blue = true
        onPlayerChangeColor("Blue")
        assert.are_not.equal("Waiting for Blue to return to their seat", attrs["enginePromptText.text"])
        assert.are.equal("Blue", attrs["enginePrompt.visibility"])
        onDecisionBtn1(BLUE)
        assert.is_true(resolved)
    end)

    it("the seat emptying under a live prompt repaints it as waiting", function()
        seated.Blue = true
        bid_for_blue()
        seated.Blue = false
        onPlayerDisconnect(BLUE)
        assert.are.equal("Waiting for Blue to return to their seat", attrs["enginePromptText.text"])
        onDecisionBtn1(RED)
        assert.is_false(resolved)
    end)

    it("a placement confirm (painted outside UI_Decision.show) reads the same", function()
        UI_Decision.show_placement_confirm({ guid = "t1", kind = "terrain", placing_player = "player2" })
        assert.are.equal("Waiting for Blue to return to their seat", attrs["enginePromptText.text"])
        assert.are.equal("false", attrs["enginePromptBtn1.active"])
        UI_Decision._placement_pending = nil
    end)

    it("the seat toast says the game waits, not that the prompt is open", function()
        local toasts = {}
        _G.broadcastToAll = function(msg)
            table.insert(toasts, msg)
        end
        bid_for_blue()
        assert.are.equal(1, #toasts)
        assert.is_truthy(toasts[1]:find("the game waits for them to return", 1, true))
    end)

    it("without Bridge.seat_absent the fall-open stays (unchanged)", function()
        Bridge.seat_absent = nil
        bid_for_blue()
        onDecisionBtn1(RED)
        assert.is_true(resolved)
    end)

    it("hot seat ignores seat_absent", function()
        State.hot_seat = true
        bid_for_blue()
        assert.are_not.equal("Waiting for Blue to return to their seat", attrs["enginePromptText.text"])
    end)

    it("a bot seat is never 'absent'", function()
        State.bot_players = { player2 = true }
        bid_for_blue()
        assert.is_falsy((attrs["enginePromptText.text"] or ""):find("return to their seat", 1, true))
        assert.is_false(UI_Decision.owner_absent("player2"))
        -- and a seat callback does not keep re-showing the bot's prompt
        local real, shows = UI_Decision.show, 0
        UI_Decision.show = function(...)
            shows = shows + 1
            return real(...)
        end
        onPlayerConnect({ color = "Grey" })
        UI_Decision.show = real
        assert.are.equal(0, shows)
    end)
end)
