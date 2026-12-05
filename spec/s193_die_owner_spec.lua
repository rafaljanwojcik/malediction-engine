-- S193 (online fix list 1.1, dice): a seat must not roll the other seat's die.
--
-- `Combat._on_die_settled(die_obj, player_color)` answers the waiter of the
-- seat whose TINT the die carries. Live (2026-12-05) Blue's seat could roll
-- Red's die and the roll was counted as Red's. Online (State.hot_seat ==
-- false) a roll by a colour that is not the die owner's SEATED colour is now
-- refused: the waiter is not answered and the roller is told privately. Hot
-- seat, a nil colour (scripted rolls, the bot's Bot.roll_physical) and an
-- owner whose colour is unseated (a bot seat, a disconnect) all fall open.
require("spec.tts_mock")
require("lua.config")
require("lua.cards")
require("lua.state")
require("lua.events")
require("lua.effects.registry")
require("lua.effects.stat_mods")
require("lua.phases")
require("lua.movement")
require("lua.geometry")
require("lua.engagement")
require("lua.combat")
require("lua.bridge")

describe("S193 1.1: the die owner gate", function()
    local polls -- Wait.condition calls queued by _on_die_settled
    local told -- Bridge.tell calls
    local waited -- values the player1 waiter received
    local seated -- colour -> seated?
    local saved_player

    local function red_die(value)
        return {
            name = "Die_20",
            resting = true,
            getGUID = function()
                return "die_red"
            end,
            getColorTint = function()
                return { r = 1, g = 0, b = 0 }
            end,
            getValue = function()
                return value
            end,
            isDestroyed = function()
                return false
            end,
        }
    end

    ---Settle every queued poll the way TTS would once the die rests.
    local function settle()
        for _, p in ipairs(polls) do
            if p.cond() then
                p.run()
            end
        end
    end

    before_each(function()
        _tts_mock.snapshot()
        State.init()
        State.players.player1.color = "Red"
        State.players.player2.color = "Blue"
        seated = { Red = true, Blue = true }
        saved_player = _G.Player
        _G.Player = setmetatable({}, {
            __index = function(_, color)
                return { color = color, seated = seated[color] == true }
            end,
        })
        polls = {}
        _G.Wait.condition = function(run, cond)
            table.insert(polls, { run = run, cond = cond })
        end
        told = {}
        Bridge.tell = function(who, msg)
            table.insert(told, { who = who, msg = tostring(msg) })
            return true
        end
        waited = {}
        Combat._roll_waiters = {
            player1 = function(v)
                table.insert(waited, v)
            end,
        }
    end)

    after_each(function()
        Combat._roll_waiters = {}
        _G.Player = saved_player
        _tts_mock.restore()
    end)

    it("online: Blue rolling Red's die is refused, and Blue is told privately", function()
        State.hot_seat = false
        Combat._on_die_settled(red_die(20), "Blue")
        settle()
        assert.are.same({}, waited, "the roll must not be taken as Red's")
        assert.is_not_nil(Combat._roll_waiters.player1, "Red's roll is still awaited")
        assert.are.equal(1, #told, "one private line")
        assert.are.equal("Blue", told[1].who, "to the roller, not to the table")
        assert.is_truthy(told[1].msg:find("Red", 1, true), "the line names whose die it is: " .. told[1].msg)
    end)

    it("online: Red rolling Red's die is taken", function()
        State.hot_seat = false
        Combat._on_die_settled(red_die(14), "Red")
        settle()
        assert.are.same({ 14 }, waited)
        assert.are.equal(0, #told)
    end)

    it("online: a roll with no colour (scripted, bot) is taken", function()
        State.hot_seat = false
        Combat._on_die_settled(red_die(9))
        settle()
        assert.are.same({ 9 }, waited)
    end)

    it("online: falls open when the die owner's colour is unseated (bot seat, disconnect)", function()
        State.hot_seat = false
        seated.Red = false
        Combat._on_die_settled(red_die(11), "Blue")
        settle()
        assert.are.same({ 11 }, waited)
    end)

    it("online: falls open when the die owner has no colour", function()
        State.hot_seat = false
        State.players.player1.color = nil
        Combat._on_die_settled(red_die(12), "Blue")
        settle()
        assert.are.same({ 12 }, waited)
    end)

    it("hot seat: the other colour's roll is taken, as before", function()
        State.hot_seat = true
        Combat._on_die_settled(red_die(7), "Blue")
        settle()
        assert.are.same({ 7 }, waited)
        assert.are.equal(0, #told)
    end)

    it("online: a refused roll does not need Bridge.tell to exist", function()
        State.hot_seat = false
        Bridge.tell = nil
        assert.has_no.errors(function()
            Combat._on_die_settled(red_die(20), "Blue")
            settle()
        end)
        assert.are.same({}, waited)
    end)
end)
