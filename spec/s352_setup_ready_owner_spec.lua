-- S352 fix round (owner, 2026-12-27): "a bot or the agent must never be the one who reveals the board for a human:
-- in a game with a human seat, setup_ready is answered only by a human pressing START (or the programmatic
-- driver)". Every setup_ready raise names its owner through State.setup_ready_owner -- Red, unless Red is a bot seat
-- (the agent's included) and Blue is not -- and the bot loop (Bot.next_item -> Bot.owns, which reads the decision's
-- player_key) then leaves a human's Start alone. A game with no human seat still has the bot press Start. Each raise
-- site is covered: the Decks confirm, the old Confirm Seekers path, the scan-failure retry and the reload.
require("config")
require("cards")
require("card_id_map_overrides")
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
require("data.card_spawn_db")
require("data.deck_lists")
require("deck_build")
require("loading")
require("ui")
require("setup")
require("decks_ui")
require("setup_compat")
require("flow")
require("main")
require("bot")

local unpacked

before_each(function()
    _tts_mock.snapshot()
    State.init()
    State.bot_players = {}
    State.remote_players = {}
    State.hot_seat = true
    _G.printToAll = function() end
    rawset(UI, "setAttribute", function() end)
    unpacked = {}
    Setup.unpack_deck_box = function(guid, color, on_complete)
        unpacked[#unpacked + 1] = { guid = guid, color = color, done = on_complete }
    end
    Setup.lay_out_imported_standees = function(_pk, on_done)
        if on_done then
            on_done({})
        end
        return {}
    end
    rawset(_G, "Lesson", nil)
    rawset(_G, "Tutorial", nil)
    rawset(_G, "EngineMode", nil)
    Setup.clear_seeker("red")
    Setup.clear_seeker("blue")
    DecksUI.reset()
end)

after_each(function()
    DecksUI.reset()
    State.bot_players = {}
    State.remote_players = {}
    _tts_mock.restore()
end)

local function finish_unpacks()
    for _, u in ipairs(unpacked) do
        u.done()
    end
end

---Seekers picked, Confirm Seekers, the Decks confirm, the unpacks finished: setup_ready is up.
local function decks_to_start()
    Setup.select_seeker("red", "sigrith")
    Setup.select_seeker("blue", "thundersteps")
    onConfirmSeekers()
    -- (no human half: the Decks screen confirms at once)
    if DecksUI.stage == "choose" then
        onConfirmDecks()
    end
    assert.are.equal(2, #unpacked)
    finish_unpacks()
    local d = State.pending_decision
    assert.are.equal("setup_ready", d and d.type)
    return d
end

describe("S352 owner rule: no bot or agent reveals the board for a human", function()
    it("O1. State.setup_ready_owner: a human seat whenever there is one", function()
        assert.are.equal("player1", State.setup_ready_owner(), "two humans: Red")
        State.bot_players = { player2 = true }
        assert.are.equal("player1", State.setup_ready_owner(), "human Red against a bot")
        State.bot_players = { player1 = true }
        assert.are.equal("player2", State.setup_ready_owner(), "a bot on Red, the human on Blue")
        State.remote_players = { player1 = true }
        assert.are.equal("player2", State.setup_ready_owner(), "the agent on Red, the human on Blue")
        State.bot_players = { player1 = true, player2 = true }
        assert.are.equal("player1", State.setup_ready_owner(), "no human seat: Red (a bot)")
    end)

    it(
        "O2. the Decks flow, a bot on Red and the human on Blue: Start is Blue's, the bot loop does not take it",
        function()
            State.bot_players = { player1 = true }
            local d = decks_to_start()
            assert.are.equal("player2", d.player_key)
            assert.is_false(Bot.owns(d))
            assert.is_nil(Bot.next_item())
        end
    )

    it("O3. the agent on Red (a remote bot seat) and the human on Blue: the agent does not take Start", function()
        State.bot_players = { player1 = true }
        State.remote_players = { player1 = true }
        local d = decks_to_start()
        assert.are.equal("player2", d.player_key)
        assert.is_nil(Bot.next_item())
    end)

    it("O4. a human on Red against the bot or the agent on Blue: Start stays Red's", function()
        State.bot_players = { player2 = true }
        State.remote_players = { player2 = true }
        local d = decks_to_start()
        assert.are.equal("player1", d.player_key)
        assert.is_nil(Bot.next_item())
    end)

    it("O5. no human seat (bot against bot, the soak): the bot presses Start", function()
        State.bot_players = { player1 = true, player2 = true }
        local d = decks_to_start()
        local item = Bot.next_item()
        assert.are.equal("decision", item and item.kind)
        assert.are.equal(d, item.decision)
    end)

    it("O6. the old Confirm Seekers path (a seat on 'none'): the raise names the human Blue seat", function()
        State.bot_players = { player1 = true }
        Setup.select_seeker("red", "sigrith")
        Setup.select_seeker("blue", "none")
        onConfirmSeekers()
        assert.is_nil(DecksUI.stage, "the old path")
        finish_unpacks()
        local d = State.pending_decision
        assert.are.equal("setup_ready", d and d.type)
        assert.are.equal("player2", d.player_key)
        assert.is_nil(Bot.next_item())
    end)

    it("O7. the scan-failure retry re-raises Start for the human Blue seat", function()
        State.bot_players = { player1 = true }
        decks_to_start()
        Setup.populate_decks_from_table = function()
            error("stale object")
        end
        State.resolve_decision("start_game")
        local d = State.pending_decision
        assert.are.equal("setup_ready", d and d.type)
        assert.are.equal("player2", d.player_key)
        assert.is_nil(Bot.next_item())
    end)

    it("O8. a reload between the Decks confirm and Start re-raises Start for the human Blue seat", function()
        State.bot_players = { player1 = true }
        decks_to_start()
        local store = {}
        _G.JSON.encode = function(v)
            store[#store + 1] = v
            return "S352O#" .. #store
        end
        _G.JSON.decode = function(s)
            return store[tonumber(s:match("#(%d+)$"))]
        end
        local saved = onSave()
        State._on_pending_decision = nil
        State.init()
        DecksUI.reset()
        -- who drives a seat is the session's, not the save's: the bot's own after_load puts the roster back
        local real_after_load = Bot.after_load
        Bot.after_load = function()
            State.bot_players = { player1 = true }
        end
        local ok, err = pcall(onLoad, saved)
        Bot.after_load = real_after_load
        assert.is_true(ok, tostring(err))
        local d = State.pending_decision
        assert.are.equal("setup_ready", d and d.type)
        assert.are.equal("player2", d.player_key)
        assert.is_nil(Bot.next_item())
    end)

    it(
        "O10. the roster changing after the raise (Red handed to the bot, Blue a human): Start stays a human's",
        function()
            local d = decks_to_start()
            assert.are.equal("player1", d.player_key, "two humans: Red's")
            -- online, Red's seat is handed to the bot while Blue (a human) waits: the decision still names player1
            State.bot_players = { player1 = true }
            assert.is_false(Bot.owns(d))
            assert.is_nil(Bot.next_item())
            -- and with every seat a bot the bot presses it
            State.bot_players = { player1 = true, player2 = true }
            assert.is_true(Bot.owns(d))
        end
    )

    it("O9. the driver's State.resolve_decision still answers a human's Start", function()
        State.bot_players = { player1 = true }
        decks_to_start()
        Setup.populate_decks_from_table = function() end
        local started = 0
        local real_start = Phases.start_game
        Phases.start_game = function()
            started = started + 1
        end
        State.resolve_decision()
        Phases.start_game = real_start
        assert.are.equal(1, started)
    end)
end)

-- R-UI-2 (U4): a seat handed to the bot (or back) through Bot.set_seat alone -- a driver, Bot.set_mode, a take-over --
-- repaints the Decks screen: the half's role is read again, and a screen left with no human half confirms the decks.
describe("S352 Bot.set_seat repaints the Decks screen", function()
    after_each(function()
        Bot.stop()
    end)

    local function open_two_humans()
        Setup.select_seeker("red", "sigrith")
        Setup.select_seeker("blue", "thundersteps")
        onConfirmSeekers()
        assert.are.equal("choose", DecksUI.stage)
        assert.are.equal("human", DecksUI.sides.blue.role)
    end

    it("R1. a half handed to the bot reads as the bot's at once (no click needed)", function()
        open_two_humans()
        Bot.set_seat("player2", true)
        assert.are.equal("bot", DecksUI.sides.blue.role)
        assert.are.equal("choose", DecksUI.stage, "Red, a human, still sets the decks")
        Bot.set_seat("player2", false)
        assert.are.equal("human", DecksUI.sides.blue.role)
    end)

    it("R2. both halves handed to the bot: the decks are confirmed (no human left to press Ready)", function()
        open_two_humans()
        Bot.set_seat("player1", true)
        Bot.set_seat("player2", true)
        assert.are_not.equal("choose", DecksUI.stage)
        assert.are.equal(2, #unpacked)
    end)

    it("R3. Bot.set_seat with no Decks screen up changes nothing of it", function()
        assert.is_nil(DecksUI.stage)
        Bot.set_seat("player2", true)
        assert.is_nil(DecksUI.stage)
        assert.are.equal(0, #unpacked)
    end)
end)
