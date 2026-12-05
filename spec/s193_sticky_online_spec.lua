-- S193 review, fixer F2: sticky online and the bridge's hide / label fixes.
--
--   R-S1   once a game in progress has had two seated humans it stays online
--          (State.online_locked, saved, cleared by State.init): a seat that
--          empties does not drop the table to hot seat, switch_seat_for_player
--          moves nobody, no hide is lifted, and the empty seat's prompts wait
--          (Bridge.seat_ok refuses, Bridge.seat_absent says whose seat). A bot
--          seat lifts the lock (the owner hands the empty seat to the bot).
--   R-H1   a card going back to its owner's hand keeps its hide for the
--          flight; the hide is lifted once it has landed.
--   R-H4   a hide is from every colour but the owner's (spectators too); a
--          table going online again re-hides what is still tracked.
--   R-D8   a standee returned to its tray / the pool loses its stat line.
--   R-RG2  HudCompat._labelled is forgotten by the new-game reset.
--   6.11   unit buttons on standees that would overlap are spread apart.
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
require("lua.effects.templates")
require("lua.effects.resolution")
require("lua.actions")
require("lua.endgame")
require("lua.effects.spells")
require("lua.effects.spells_swift")
require("lua.effects.legacies")
require("lua.terrain")
require("lua.placement")
require("lua.bridge")
require("lua.bidding")
require("lua.hud_compat")
require("lua.ui")
require("lua.setup")

before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

local seated, color_changes

---Install a seat map: `seated[c] == true` is occupied. Every Player[c] has a
---changeColor that records the move (and performs it).
local function install_players()
    color_changes = {}
    _G.Player = setmetatable({}, {
        __index = function(_, c)
            return {
                color = c,
                seated = seated[c] == true,
                changeColor = function(to)
                    table.insert(color_changes, { from = c, to = to })
                    seated[c] = false
                    seated[to] = true
                end,
            }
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
end

---A game in progress with both humans seated, refreshed once (the lock).
local function locked_game()
    State.setup_started = true
    State.current_phase = "action"
    seated = { Red = true, Blue = true }
    install_players()
    Bridge.refresh_hot_seat()
end

describe("S193 R-S1 sticky online", function()
    before_each(function()
        State.init()
        Bridge._hidden_card_guids = {}
        seated = {}
        install_players()
    end)

    it("locks once a game in progress has two seated humans", function()
        locked_game()
        assert.is_false(State.hot_seat)
        assert.is_true(State.online_locked)
    end)

    it("does not lock before the game has started (the seeker menu)", function()
        State.setup_started = false
        State.current_phase = "setup"
        seated = { Red = true, Blue = true }
        Bridge.refresh_hot_seat()
        assert.is_false(State.hot_seat)
        assert.is_false(State.online_locked)
        seated.Blue = false
        Bridge.refresh_hot_seat()
        assert.is_true(State.hot_seat, "unlocked, one human left -> hot seat, as today")
    end)

    it("a seat that empties keeps the table online", function()
        locked_game()
        seated.Blue = false
        assert.is_false(Bridge.refresh_hot_seat())
        assert.is_false(State.hot_seat)
        assert.is_false(Bridge.detect_hot_seat())
    end)

    it("switch_seat_for_player moves nobody while locked", function()
        locked_game()
        seated.Blue = false
        Bridge.refresh_hot_seat()
        -- even if the flag reads hot seat for a moment (a load path)
        State.hot_seat = true
        Bridge.switch_seat_for_player("player2")
        assert.are.equal(0, #color_changes, "the remaining human must not be moved into the empty seat")
    end)

    it("hot seat, unlocked: switch_seat_for_player still hands off (unchanged)", function()
        seated = { Red = true }
        Bridge.refresh_hot_seat()
        assert.is_true(State.hot_seat)
        Bridge.switch_seat_for_player("player2")
        assert.are.equal(1, #color_changes)
        assert.are.equal("Blue", color_changes[1].to)
    end)

    it("no hide is lifted when a seat empties", function()
        locked_game()
        local calls = {}
        local card = _tts_mock.make_object({
            guid = "c1",
            setHiddenFrom = function(list)
                table.insert(calls, list)
            end,
        })
        _G.getObjectFromGUID = function(g)
            return g == "c1" and card or nil
        end
        assert.is_true(Bridge.hide_card_from_opponent(card, "player1"))
        calls = {}
        seated.Blue = false
        Bridge.refresh_hot_seat()
        assert.are.equal(0, #calls, "nothing revealed")
        assert.is_not_nil(Bridge._hidden_card_guids.c1)
    end)

    it("an empty seat's prompt is refused to the other seat, a scripted answer still passes", function()
        locked_game()
        seated.Blue = false
        Bridge.refresh_hot_seat()
        local ok, owner = Bridge.seat_ok("Red", "player2")
        assert.is_false(ok)
        assert.are.equal("Blue", owner)
        assert.is_true(Bridge.seat_ok(nil, "player2"), "the bot / a driver passes nil")
        assert.is_true(Bridge.seat_ok("Red", "player1"))
    end)

    it("seat_absent names the empty seat, and only while locked", function()
        locked_game()
        assert.is_false(Bridge.seat_absent("player2"), "seated")
        seated.Blue = false
        Bridge.refresh_hot_seat()
        local absent, color = Bridge.seat_absent("player2")
        assert.is_true(absent)
        assert.are.equal("Blue", color)
        assert.is_true((Bridge.seat_absent("Blue")), "a colour works too")
        assert.is_false(Bridge.seat_absent("player1"))
        assert.is_false(Bridge.seat_absent(nil))
        assert.is_false(Bridge.seat_absent("Green"))
        seated.Blue = true
        Bridge.refresh_hot_seat()
        assert.is_false(Bridge.seat_absent("player2"), "the human came back")
    end)

    it("seat_absent is false in hot seat and on an unlocked table", function()
        seated = { Red = true }
        Bridge.refresh_hot_seat()
        assert.is_false(Bridge.seat_absent("player2"))
        State.hot_seat = false -- online, but not locked
        assert.is_false(Bridge.seat_absent("player2"))
    end)

    it("handing the empty seat to the bot lifts the lock: a bot game as today", function()
        locked_game()
        seated.Blue = false
        Bridge.refresh_hot_seat()
        State.bot_players.player2 = true
        assert.is_false(Bridge.online_locked())
        assert.is_true(Bridge.refresh_hot_seat(), "one human and a bot = hot seat")
        assert.is_false(Bridge.seat_absent("player2"), "a bot seat is never absent")
        assert.is_true(Bridge.seat_ok("Red", "player2"), "falls open again")
        assert.is_true(Bridge.seat_ok(nil, "player2"))
        assert.is_true(State.online_locked, "lifted, not cleared")
    end)

    it("the bot's hidden cards stay hidden when the bot takes the seat", function()
        locked_game()
        local calls = {}
        local card = _tts_mock.make_object({
            guid = "c2",
            setHiddenFrom = function(list)
                table.insert(calls, list)
            end,
        })
        _G.getObjectFromGUID = function(g)
            return g == "c2" and card or nil
        end
        Bridge.hide_card_from_opponent(card, "player2")
        calls = {}
        seated.Blue = false
        State.bot_players.player2 = true
        Bridge.refresh_hot_seat()
        assert.are.equal(0, #calls)
    end)

    it("both humans leaving breaks nothing", function()
        locked_game()
        seated = {}
        local ok, hot = pcall(Bridge.refresh_hot_seat)
        assert.is_true(ok)
        assert.is_false(hot)
        assert.is_true(Bridge.seat_ok(nil, "player1"))
        assert.is_true((Bridge.seat_absent("player1")))
        assert.is_true((Bridge.seat_absent("player2")))
    end)

    it("an unreadable seat map leaves the lock standing and never throws", function()
        locked_game()
        _G.Player = setmetatable({}, {
            __index = function()
                error("stale seat")
            end,
        })
        local ok, hot = pcall(Bridge.refresh_hot_seat)
        assert.is_true(ok)
        assert.is_false(hot)
        assert.is_false(Bridge.seat_absent("player2"), "a throwing read is not evidence of absence")
    end)

    it("is saved, cleared by State.init, and kept live through an undo restore", function()
        locked_game()
        local saved = State.serialize()
        assert.is_true(saved.online_locked)
        State.init()
        assert.is_false(State.online_locked, "a new game / Play Again / hand-over starts unlocked")
        State.deserialize(saved)
        assert.is_true(State.online_locked, "a reload keeps the lock")
        State.online_locked = false
        State.restore_snapshot(saved)
        assert.is_false(State.online_locked, "an undo / snapshot never changes who sat at the table")
    end)

    it("an old save without the key stays unlocked", function()
        local saved = State.serialize()
        saved.online_locked = nil
        State.online_locked = false
        State.deserialize(saved)
        assert.is_false(State.online_locked)
    end)

    it("the new-game reset clears the lock", function()
        locked_game()
        pcall(Setup.reset_logical_state)
        assert.is_false(State.online_locked)
    end)
end)

describe("S193 R-H4 hides from all but the owner", function()
    local calls, card

    before_each(function()
        State.init()
        Bridge._hidden_card_guids = {}
        calls = {}
        card = _tts_mock.make_object({
            guid = "card01",
            setHiddenFrom = function(list)
                table.insert(calls, list)
            end,
        })
        _G.getObjectFromGUID = function(g)
            return g == "card01" and card or nil
        end
        locked_game()
    end)

    it("hides from every colour except the owner's, spectators included", function()
        assert.is_true(Bridge.hide_card_from_opponent(card, "player1"))
        local list = calls[1]
        local set = {}
        for _, c in ipairs(list) do
            set[c] = true
        end
        assert.is_nil(set.Red, "never from its owner")
        assert.is_true(set.Blue)
        assert.is_true(set.Grey, "spectators")
        assert.is_true(set.White)
        assert.is_true(set.Black)
    end)

    it("an unlocked fall back to hot seat lifts the hides and going online re-hides them", function()
        State.online_locked = false
        Bridge.hide_card_from_opponent(card, "player1")
        calls = {}
        seated.Blue = false
        Bridge.refresh_hot_seat()
        assert.is_true(State.hot_seat)
        assert.are.same({ {} }, calls, "lifted")
        assert.is_not_nil(Bridge._hidden_card_guids.card01, "still tracked")
        calls = {}
        seated.Blue = true
        Bridge.refresh_hot_seat()
        assert.are.equal(1, #calls, "re-hidden")
        local set = {}
        for _, c in ipairs(calls[1]) do
            set[c] = true
        end
        assert.is_nil(set.Red)
        assert.is_true(set.Blue)
    end)

    it("reset_session_caches lifts and forgets every hide", function()
        Bridge.hide_card_from_opponent(card, "player1")
        calls = {}
        Bridge.reset_session_caches()
        assert.are.same({ {} }, calls)
        assert.is_nil(next(Bridge._hidden_card_guids))
    end)
end)

describe("S193 R-H1 a card flying back to its hand stays hidden", function()
    local calls, card, moving

    before_each(function()
        State.init()
        Bridge._hidden_card_guids = {}
        calls = {}
        moving = false
        card = _tts_mock.make_object({
            guid = "card01",
            setHiddenFrom = function(list)
                table.insert(calls, list)
            end,
            isSmoothMoving = function()
                return moving
            end,
        })
        _G.getObjectFromGUID = function(g)
            if g == "card01" then
                return card
            end
            return _tts_mock.make_object({ guid = g })
        end
        Bridge._hand_zone_guids = { player1 = "hz1", player2 = "hz2" }
        locked_game()
        Bridge.hide_card_from_opponent(card, "player1")
        calls = {}
    end)

    it("move_card_to_hand keeps the hide for the flight and lifts it on landing", function()
        _tts_mock.wait_time_defer(true)
        _tts_mock.wait_frames_defer(true)
        card.setPositionSmooth = function()
            moving = true
        end
        assert.is_true(Bridge.move_card_to_hand("player1", "card01"))
        assert.are.equal(0, #calls, "not revealed as the flight starts")
        _tts_mock.wait_time_step() -- the one frame
        assert.are.equal(0, #calls, "still in the air")
        moving = false
        _tts_mock.wait_settle()
        assert.are.same({ {} }, calls, "lifted once it has landed")
        assert.is_nil(Bridge._hidden_card_guids.card01)
    end)

    it("return_bid_card_to_hand keeps the hide for the flight", function()
        _tts_mock.wait_time_defer(true)
        _tts_mock.wait_frames_defer(true)
        Bridge.return_bid_card_to_hand("player1", card)
        assert.are.equal(0, #calls)
        _tts_mock.wait_time_step()
        _tts_mock.wait_settle()
        assert.are.same({ {} }, calls, "lifted once landed (nothing moving)")
    end)

    it("a newer hide made during the flight is not lifted by the landing", function()
        _tts_mock.wait_time_defer(true)
        _tts_mock.wait_frames_defer(true)
        Bridge.move_card_to_hand("player1", "card01")
        Bridge.hide_card_from_opponent(card, "player1") -- picked up again
        calls = {}
        _tts_mock.wait_time_step()
        _tts_mock.wait_settle()
        assert.are.equal(0, #calls)
        assert.is_not_nil(Bridge._hidden_card_guids.card01)
    end)

    it("a card bound for the OTHER seat's hand is revealed at once", function()
        Bridge.move_card_to_hand("player2", "card01")
        assert.are.same({ {} }, calls)
    end)
end)

describe("S193 R-D8 a returned standee loses its stat line", function()
    local desc, std

    before_each(function()
        State.init()
        desc = "Red | ACC 4"
        std = _tts_mock.make_object({
            guid = "std01",
            setDescription = function(d)
                desc = d
            end,
            getDescription = function()
                return desc
            end,
            getGMNotes = function()
                return ""
            end,
        })
    end)

    it("the pool-bag fallback unlabels before bagging", function()
        local desc_when_bagged = nil
        local pool = _tts_mock.make_object({
            guid = "pool",
            putObject = function()
                desc_when_bagged = desc
            end,
        })
        Config.GUIDS = Config.GUIDS or {}
        local saved = Config.GUIDS.miniature_pool
        Config.GUIDS.miniature_pool = "pool"
        _G.getObjectFromGUID = function(g)
            return (g == "std01" and std) or (g == "pool" and pool) or nil
        end
        Bridge.return_standee_to_origin("std01")
        Config.GUIDS.miniature_pool = saved
        assert.are.equal("RSS_Model", desc_when_bagged)
    end)

    it("the tray park unlabels too", function()
        std.getGMNotes = function()
            return "origin:1,2,3"
        end
        _G.getObjectFromGUID = function(g)
            return g == "std01" and std or nil
        end
        assert.is_true(Bridge.return_standee_to_origin("std01"))
        assert.are.equal("RSS_Model", desc)
    end)

    it("a claimed model released to its old spot unlabels", function()
        Bridge._claimed_standee_return.std01 = { position = { x = 1, y = 1, z = 1 } }
        _G.getObjectFromGUID = function(g)
            return g == "std01" and std or nil
        end
        Bridge.release_claimed_standee("std01")
        assert.are.equal("RSS_Model", desc)
    end)
end)

describe("S193 R-RG2 the activated-marker tracker resets with a new game", function()
    it("Setup.reset_logical_state forgets HudCompat._labelled", function()
        State.init()
        HudCompat._labelled = { std01 = false, std02 = "activated" }
        pcall(Setup.reset_logical_state)
        assert.is_nil(next(HudCompat._labelled))
    end)
end)

describe("S193 6.11 crowded unit buttons", function()
    local made

    local function standee(guid, x, z, yaw)
        return _tts_mock.make_object({
            guid = guid,
            getPosition = function()
                return { x = x, y = 1, z = z }
            end,
            getRotation = function()
                return { x = 0, y = yaw or 0, z = 0 }
            end,
            createButton = function(p)
                made[guid] = p
            end,
        })
    end

    before_each(function()
        State.init()
        made = {}
    end)

    it("spreads two Activate buttons on standees closer than a button", function()
        local a, b = standee("a", 0, 0), standee("b", 0.5, 0.1)
        _G.getObjectFromGUID = function(g)
            return (g == "a" and a) or (g == "b" and b) or nil
        end
        Bridge.show_activate_buttons("player1", {
            { unit_id = "u1", guid = "a" },
            { unit_id = "u2", guid = "b" },
        })
        assert.are.equal(0, made.a.position[3], "the first stays centred")
        assert.is_true(math.abs(made.b.position[3]) >= 0.6, "the second steps clear: " .. made.b.position[3])
    end)

    it("leaves standees far apart alone", function()
        local a, b = standee("a", 0, 0), standee("b", 5, 0)
        _G.getObjectFromGUID = function(g)
            return (g == "a" and a) or (g == "b" and b) or nil
        end
        Bridge.show_activate_buttons("player1", {
            { unit_id = "u1", guid = "a" },
            { unit_id = "u2", guid = "b" },
        })
        assert.are.equal(0, made.a.position[3])
        assert.are.equal(0, made.b.position[3])
    end)

    it("steps in table space: a standee turned 180 gets the opposite local z", function()
        local a, b = standee("a", 0, 0, 0), standee("b", 0.3, 0, 180)
        _G.getObjectFromGUID = function(g)
            return (g == "a" and a) or (g == "b" and b) or nil
        end
        Bridge.show_activate_buttons("player1", {
            { unit_id = "u1", guid = "a" },
            { unit_id = "u2", guid = "b" },
        })
        assert.is_true(made.b.position[3] < 0, "a world +z step is local -z at yaw 180")
    end)

    it("spreads spell Target buttons", function()
        local a, b = standee("a", 0, 0), standee("b", 0.2, 0)
        State.units = { u1 = { guid = "a" }, u2 = { guid = "b" } }
        _G.getObjectFromGUID = function(g)
            return (g == "a" and a) or (g == "b" and b) or nil
        end
        assert.are.equal(2, Bridge.show_spell_target_buttons({ { unit_id = "u1" }, { unit_id = "u2" } }))
        assert.are_not.equal(made.a.position[3], made.b.position[3])
    end)
end)
