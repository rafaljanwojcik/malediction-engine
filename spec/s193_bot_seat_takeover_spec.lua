-- S193 stage F5 (lua/ui.lua): a seat left empty in a LOCKED online game.
--
--   * Blue leaves mid-game (the table stays online, Bridge.online_locked): the
--     Blue Human/Bot toggle shows to Red (UI_Engine.bot_toggle_visible), and Red
--     may hand Blue's empty seat to the bot (onBotSeatToggle). The bot seat
--     lifts the lock, the table re-reads as one human and a bot, and the bot
--     answers the prompt Blue left waiting.
--   * While Blue is seated (and once Blue is back) Red is refused, as before.
--   * Only Blue can be a bot: an empty RED seat continues through the
--     manual-play vote, which waits only for seated seats.
--   * An absent owner's prompt stays closed to the other seat: the waiting
--     line, no buttons, no card pickers, a coloured click refused.

require("config")
require("cards")
require("state")
require("events")
require("effects.registry")
require("effects.stat_mods")
require("phases")
require("bidding")
require("movement")
require("geometry")
require("engagement")
require("combat")
require("effects.templates")
require("effects.resolution")
require("actions")
require("endgame")
require("effects.spells")
require("effects.spells_swift")
require("effects.legacies")
require("effects.skills")
require("terrain")
require("placement")
require("hud_compat")
require("bridge")
require("ui")
require("setup")
require("setup_compat")
require("flow")
require("test_harness")
require("main")
require("bot")

local RED, BLUE, GREY = { color = "Red" }, { color = "Blue" }, { color = "Grey" }
local WAITING = "Waiting for Blue to return to their seat"

local attrs, said, seated

local function said_has(fragment)
    for _, s in ipairs(said) do
        if s:find(fragment, 1, true) then
            return true
        end
    end
    return false
end

---A decision owed by `pk` whose callback records the answer.
local function raise(ty, pk, got, context)
    local d = {
        type = ty,
        player_key = pk,
        context = context or {},
        callback = function(choice)
            table.insert(got, choice == nil and "<nil>" or choice)
        end,
    }
    State.pending_decision = d
    UI_Decision.show(d)
    return d
end

before_each(function()
    _tts_mock.snapshot()
    _tts_mock.wait_time_defer(true)
    State.init()
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    Bot.stop()
    Bot.PACE_TICKS = 0
    Bridge._hidden_card_guids = {}
    attrs, said = {}, {}
    _G.UI.setAttribute = function(id, attr, value)
        attrs[id .. "." .. attr] = value
    end
    _G.printToAll = function(msg)
        table.insert(said, tostring(msg))
    end
    _G.broadcastToAll = function() end
    seated = { Red = true, Blue = true }
    _G.Player = setmetatable({}, {
        __index = function(_, c)
            return { color = c, seated = seated[c] == true }
        end,
    })
    _G.getSeatedPlayers = function()
        local out = {}
        for c, on in pairs(seated) do
            if on then
                table.insert(out, c)
            end
        end
        return out
    end
    UI_Decision.hide()
    UI_Decision.reset_seat_cue()
    -- A game in progress with both humans seated: the table locks online.
    State.setup_started = true
    State.current_phase = "action"
    State.round = 3
    Bridge.refresh_hot_seat()
    said = {}
end)

after_each(function()
    Bot.stop()
    State.bot_players = {}
    State.pending_decision = nil
    UI_Decision.hide()
    _tts_mock.restore()
end)

local function blue_leaves()
    seated.Blue = false
    onPlayerDisconnect(BLUE)
end

-- ===========================================================================
describe("S193 F5: Red hands an absent Blue's seat to the bot", function()
    it("the table is locked online before anyone leaves (the precondition)", function()
        assert.is_false(State.hot_seat)
        assert.is_true(Bridge.online_locked())
    end)

    it("Red can't flip the toggle while Blue is seated, and does not see it", function()
        UI_Engine.update()
        assert.are.equal("false", attrs["engineBotToggle.active"])
        assert.is_false(UI_Engine.bot_toggle_visible())
        onBotSeatToggle(RED)
        assert.is_false(State.is_bot("player2"))
        assert.is_true(said_has("Only Blue can switch"))
    end)

    it("Blue leaves: the toggle shows to Red at the seat callback itself", function()
        attrs = {}
        blue_leaves()
        assert.is_false(State.hot_seat, "still online (locked)")
        assert.is_true((Bridge.seat_absent("player2")))
        assert.is_true(UI_Engine.bot_toggle_visible())
        assert.are.equal("true", attrs["engineBotToggle.active"], "painted by the disconnect, not a later update")
        UI_Engine.update()
        assert.are.equal("true", attrs["engineBotToggle.active"])
    end)

    it("Red flips Blue to the bot: the lock lifts and the bot answers Blue's waiting prompt", function()
        local got = {}
        raise("mulligan", "player2", got, { mulligan_count = 0, hand = {} })
        blue_leaves()
        assert.are.equal(WAITING, attrs["enginePromptText.text"])
        onBotSeatToggle(RED)
        assert.is_true(State.is_bot("player2"))
        assert.is_false(Bridge.online_locked(), "a bot seat lifts the lock")
        assert.is_true(State.online_locked, "lifted, not cleared")
        assert.is_true(State.hot_seat, "one human and a bot: re-read at once")
        assert.is_false(UI_Decision.owner_absent("player2"))
        assert.is_falsy((attrs["enginePromptText.text"] or ""):find("return to their seat", 1, true))
        assert.is_truthy((attrs["enginePromptText.text"] or ""):find("(Bot", 1, true), "the thinking line")
        assert.is_true(UI_Engine.bot_toggle_visible())
        assert.are.equal("acted", Bot.tick())
        assert.are.same({ "keep" }, got)
    end)

    it("names who handed the seat over", function()
        blue_leaves()
        onBotSeatToggle(RED)
        assert.is_true(said_has("Red handed the empty Blue seat to the bot"))
    end)

    it("Blue back before that: normal rules apply again", function()
        blue_leaves()
        seated.Blue = true
        attrs = {}
        onPlayerConnect(BLUE)
        assert.is_false((Bridge.seat_absent("player2")))
        assert.are.equal("false", attrs["engineBotToggle.active"])
        onBotSeatToggle(RED)
        assert.is_false(State.is_bot("player2"))
        assert.is_true(said_has("Only Blue can switch"))
    end)

    it("a spectator can't flip an absent Blue's seat", function()
        blue_leaves()
        onBotSeatToggle(GREY)
        assert.is_false(State.is_bot("player2"))
    end)

    it("Blue, on return, can take the seat back from the bot", function()
        blue_leaves()
        onBotSeatToggle(RED)
        seated.Blue = true
        onPlayerConnect(BLUE)
        assert.is_false(State.hot_seat, "two humans seated again")
        onBotSeatToggle(BLUE)
        assert.is_false(State.is_bot("player2"))
    end)

    it("an empty RED seat is not the bot's: Blue can't hand Red to the bot", function()
        seated.Red = false
        onPlayerDisconnect(RED)
        onBotSeatToggle(BLUE)
        -- Blue may only flip its OWN seat: Blue becomes the bot, Red stays human.
        assert.is_false(State.is_bot("player1"))
    end)
end)

-- ===========================================================================
describe("S193 F5: an empty Red seat continues through the manual-play vote", function()
    local handovers
    before_each(function()
        handovers = 0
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
        UI_Engine.close_manual_vote()
        UI_Engine._manual_confirm_epoch = nil
    end)

    it("Blue alone, the table locked: Blue's one acceptance hands over", function()
        seated.Red = false
        onPlayerDisconnect(RED)
        assert.is_false(State.hot_seat, "still online")
        assert.is_true((Bridge.seat_absent("player1")))
        _G.onManualPlayClick(BLUE)
        assert.is_not_nil(UI_Engine._manual_votes, "online: a vote")
        _G.onManualPlayConfirm(BLUE)
        assert.are.equal(1, handovers, "the absent seat is not waited for")
    end)

    it("both seated: one acceptance waits for the other (unchanged)", function()
        _G.onManualPlayClick(BLUE)
        _G.onManualPlayConfirm(BLUE)
        assert.are.equal(0, handovers)
        _G.onManualPlayConfirm(RED)
        assert.are.equal(1, handovers)
    end)
end)

-- ===========================================================================
describe("S193 F5: an absent owner's prompt stays closed", function()
    it("a swift reaction listing the absent seat's hand opens no picker and no button", function()
        local got = {}
        raise("swift_reaction", "player2", got, {
            available_swifts = { "Fortune's Favor" },
            window_type = "spell_play",
            trigger_context = { player_key = "player1", card_name = "Firebolt" },
        })
        assert.are.equal("true", attrs["engineSwiftReaction.active"], "Blue seated: the picker is Blue's")
        assert.are.equal("Blue", attrs["engineSwiftReaction.visibility"])
        blue_leaves()
        assert.are.equal(WAITING, attrs["enginePromptText.text"])
        assert.are.equal("false", attrs["engineSwiftReaction.active"])
        assert.are.equal("false", attrs["enginePromptBtn1.active"])
        assert.are.equal("false", attrs["enginePromptBtn2.active"])
        onSwiftReactionBtn1Click(RED)
        onDecisionBtn2(RED)
        assert.are.same({}, got, "Red's clicks are refused")
    end)

    it("a later seat event (a spectator joining) keeps it closed", function()
        local got = {}
        raise("mulligan", "player2", got, { mulligan_count = 0, hand = {} })
        blue_leaves()
        onPlayerConnect(GREY)
        assert.are.equal(WAITING, attrs["enginePromptText.text"])
        assert.are.equal("false", attrs["enginePromptBtn1.active"])
        onDecisionBtn1(RED)
        assert.are.same({}, got)
    end)
end)
