-- S423 (owner, 2026-12-31): the loading bar waits for the game's own loading. setup_ready (and START THE GAME)
-- used to come as soon as every deck box had unpacked, while TTS was still loading the pictures and models of the
-- objects just spawned (measured live: 5 objects `loading_custom` at the raise, 0 two seconds later). Now both
-- unpack routes (the Decks screen's confirm and the older Confirm Seekers) wait for Loading.when_assets_ready, and
-- the bar holds below 100 until then.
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
require("analyser_ui")
require("setup_compat")
require("flow")
require("main")

local CONSTS = {
    "ASSETS_POLL_SECONDS",
    "ASSETS_QUIET_POLLS",
    "ASSETS_MAX_SECONDS",
    "ASSETS_HOLD_PERCENT",
    "ASSETS_HINT",
}

local saved_consts, writes, bar_writes, hint_writes, raises, busy, unpacked

---The table's objects: `busy` of them still loading their custom asset.
local function install_objects()
    _G.getAllObjects = function()
        local out = {}
        for i = 1, busy do
            out[i] = { loading_custom = true }
        end
        out[#out + 1] = { loading_custom = false, spawning = false }
        return out
    end
end

local function record()
    writes, bar_writes, hint_writes = {}, {}, {}
    rawset(UI, "setAttribute", function(id, attr, value)
        writes[id .. "." .. attr] = value
        if attr == "percentage" then
            bar_writes[#bar_writes + 1] = tonumber(value)
        elseif attr == "text" and (id == "engineDecksLoadHint" or id == Loading.HINT_ID) then
            hint_writes[#hint_writes + 1] = value
        end
    end)
end

local function max_bar()
    local m = -1
    for _, v in ipairs(bar_writes) do
        if v > m then
            m = v
        end
    end
    return m
end

local function count(t, v)
    local n = 0
    for _, x in ipairs(t) do
        if x == v then
            n = n + 1
        end
    end
    return n
end

before_each(function()
    _tts_mock.snapshot()
    saved_consts = {}
    for _, k in ipairs(CONSTS) do
        saved_consts[k] = Loading[k]
    end
    State.init()
    State.bot_players = {}
    State.remote_players = {}
    State.hot_seat = true
    _G.printToAll = function() end
    busy = 0
    install_objects()
    raises = 0
    local real_set = State.set_pending_decision
    State.set_pending_decision = function(d, ...)
        if type(d) == "table" and d.type == "setup_ready" then
            raises = raises + 1
        end
        return real_set(d, ...)
    end
    unpacked = {}
    Setup.unpack_deck_box = function(guid, color, on_complete, on_progress, opts)
        unpacked[#unpacked + 1] = { guid = guid, color = color, opts = opts, done = on_complete, prog = on_progress }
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
    Loading.cancel()
    Setup.clear_seeker("red")
    Setup.clear_seeker("blue")
    DecksUI.reset()
    record()
end)

after_each(function()
    for _, k in ipairs(CONSTS) do
        Loading[k] = saved_consts[k]
    end
    DecksUI.reset()
    Loading.cancel()
    _tts_mock.restore()
end)

describe("S423 A: Loading.assets_busy", function()
    it("A1. counts the objects loading a custom asset and the ones still spawning", function()
        _G.getAllObjects = function()
            return {
                { loading_custom = true },
                { spawning = true },
                { loading_custom = true, spawning = true },
                { loading_custom = false, spawning = false },
                {},
            }
        end
        assert.are.equal(3, Loading.assets_busy())
    end)

    it("A2. an object whose read throws (a dead handle) is skipped", function()
        local dead = setmetatable({}, {
            __index = function()
                error("dead handle")
            end,
        })
        _G.getAllObjects = function()
            return { dead, { loading_custom = true }, dead }
        end
        assert.are.equal(1, Loading.assets_busy())
    end)

    it("A3. no getAllObjects, or one that throws: 0", function()
        rawset(_G, "getAllObjects", nil)
        assert.are.equal(0, Loading.assets_busy())
        _G.getAllObjects = function()
            error("boom")
        end
        assert.are.equal(0, Loading.assets_busy())
    end)
end)

describe("S423 B: Loading.when_assets_ready", function()
    local done, id

    before_each(function()
        done = 0
        _tts_mock.wait_time_defer(true)
        id = Loading.begin("decks", { "Red", "Blue" }, "decks")
        record()
    end)

    local function on_done()
        done = done + 1
    end

    it("B1. nothing loading at the first look: on_done at once, nothing written, nothing scheduled", function()
        Loading.when_assets_ready(id, on_done)
        assert.are.equal(1, done)
        assert.are.same({}, writes)
        assert.are.equal(0, _tts_mock.wait_time_pending())
    end)

    it("B2. busy, then quiet: on_done once, after the QUIET_POLLS-th quiet poll and not before", function()
        for _, n in ipairs({ 2, 3 }) do
            Loading.ASSETS_QUIET_POLLS = n
            done = 0
            id = Loading.begin("decks", { "Red", "Blue" }, "decks")
            record()
            busy = 4
            Loading.when_assets_ready(id, on_done)
            assert.are.equal(0, done)
            assert.are.equal(Loading.ASSETS_HINT, hint_writes[#hint_writes])
            assert.are.equal(1, _tts_mock.wait_time_pending())
            assert.are.equal(Loading.ASSETS_POLL_SECONDS, _tts_mock.wait_time_seconds(1))
            _tts_mock.wait_time_step() -- still busy
            assert.are.equal(0, done)
            busy = 0
            for _ = 1, n - 1 do
                _tts_mock.wait_time_step()
                assert.are.equal(0, done, "quiet polls: " .. n)
            end
            _tts_mock.wait_time_step()
            assert.are.equal(1, done, "quiet polls: " .. n)
            assert.are.equal(0, _tts_mock.wait_time_pending(), "nothing left scheduled")
        end
    end)

    it("B3. busy, quiet once, busy again: the quiet count restarts", function()
        Loading.ASSETS_QUIET_POLLS = 2 -- this test counts its polls by hand
        busy = 1
        Loading.when_assets_ready(id, on_done)
        busy = 0
        _tts_mock.wait_time_step() -- quiet 1
        busy = 2
        _tts_mock.wait_time_step() -- busy: restart
        busy = 0
        _tts_mock.wait_time_step() -- quiet 1
        assert.are.equal(0, done)
        _tts_mock.wait_time_step() -- quiet 2
        assert.are.equal(1, done)
        assert.are.equal(0, _tts_mock.wait_time_pending())
    end)

    it("B4. never quiet: on_done once after ASSETS_MAX_SECONDS, then nothing left", function()
        Loading.ASSETS_POLL_SECONDS = 0.5
        Loading.ASSETS_MAX_SECONDS = 3 -- six polls
        busy = 1
        Loading.when_assets_ready(id, on_done)
        for _ = 1, 5 do
            _tts_mock.wait_time_step()
        end
        assert.are.equal(0, done)
        assert.are.equal(0.5, _tts_mock.wait_time_seconds(1))
        _tts_mock.wait_time_step()
        assert.are.equal(1, done)
        assert.are.equal(0, _tts_mock.wait_time_pending())
        _tts_mock.wait_time_step()
        assert.are.equal(1, done)
    end)

    it("B5. a nil or stale id: on_done at once, even with objects loading", function()
        busy = 3
        Loading.when_assets_ready(nil, on_done)
        assert.are.equal(1, done)
        Loading.finish(id)
        Loading.when_assets_ready(id, on_done)
        assert.are.equal(2, done)
        assert.are.equal(0, _tts_mock.wait_time_pending())
    end)

    it("B6. the session cancelled while waiting: on_done never runs and the poll stops", function()
        busy = 3
        Loading.when_assets_ready(id, on_done)
        Loading.cancel()
        busy = 0
        for _ = 1, 5 do
            _tts_mock.wait_time_step()
        end
        assert.are.equal(0, done)
        assert.are.equal(0, _tts_mock.wait_time_pending())
    end)

    it("B7. no Wait: on_done at once", function()
        busy = 3
        rawset(_G, "Wait", nil)
        Loading.when_assets_ready(id, on_done)
        assert.are.equal(1, done)
    end)
end)

describe("S423 C: the bar holds below 100 until the wait is over", function()
    it("C1. the parts done fill the bar to ASSETS_HOLD_PERCENT only; the release fills it to 100", function()
        for _, hold in ipairs({ 95, 80 }) do
            Loading.ASSETS_HOLD_PERCENT = hold
            Loading.ASSETS_QUIET_POLLS = 2 -- this test counts its polls by hand
            _tts_mock.wait_time_defer(true)
            local id = Loading.begin("decks", { "Red", "Blue" }, "decks")
            record()
            Loading.set_part(id, "Red", 1)
            assert.are.equal(50, bar_writes[#bar_writes])
            Loading.set_part(id, "Blue", 1)
            assert.are.equal(hold, max_bar(), "hold " .. hold)
            busy = 1
            Loading.when_assets_ready(id, function()
                Loading.finish(id)
            end)
            _tts_mock.wait_time_step()
            busy = 0
            _tts_mock.wait_time_step()
            _tts_mock.wait_time_step()
            assert.are.equal(100, bar_writes[#bar_writes], "hold " .. hold)
            assert.are.equal(1, count(bar_writes, 100))
        end
    end)

    it("C2. the same hold for the full-screen seekers bar; the engine bar is untouched", function()
        Loading.ASSETS_HOLD_PERCENT = 70
        local id = Loading.begin("seekers", { "Red" })
        record()
        Loading.set_part(id, "Red", 1)
        assert.are.equal(70, max_bar())
        id = Loading.begin("engine", { "ui" })
        record()
        Loading.set_part(id, "ui", 1)
        assert.are.equal(100, max_bar())
    end)
end)

local function confirm_decks()
    Setup.select_seeker("red", "sigrith")
    Setup.select_seeker("blue", "thundersteps")
    onConfirmSeekers()
    DecksUI.choose("red", "official")
    DecksUI.choose("blue", "official")
    onConfirmDecks()
end

local function finish_unpacks()
    for _, u in ipairs(unpacked) do
        u.done()
    end
end

describe("S423 D: the Decks route waits for the game's loading", function()
    it("D1. objects loading: no setup_ready and no START until the quiet polls are over; then exactly one", function()
        _tts_mock.wait_time_defer(true)
        confirm_decks()
        busy = 5
        finish_unpacks()
        assert.are.equal(0, raises)
        assert.is_nil(State.pending_decision)
        assert.are_not.equal("start", DecksUI.stage)
        assert.are_not.equal("true", writes["engineDecksStartBtn.active"])
        assert.is_true(max_bar() <= Loading.ASSETS_HOLD_PERCENT)
        assert.are.equal(Loading.ASSETS_HINT, writes["engineDecksLoadHint.text"])
        busy = 0
        -- the shipped quiet count (3 s of polls, live 2026-12-31): not one poll early
        for _ = 1, Loading.ASSETS_QUIET_POLLS - 1 do
            _tts_mock.wait_time_step()
            assert.are.equal(0, raises)
        end
        _tts_mock.wait_time_step()
        assert.are.equal(1, raises)
        assert.are.equal("setup_ready", State.pending_decision.type)
        assert.are.equal("start", DecksUI.stage)
        assert.are.equal("true", writes["engineDecksStartBtn.active"])
        assert.are.equal("100", writes["engineDecksLoadBar.percentage"])
        assert.are.equal(0, _tts_mock.wait_time_pending())
        -- the failsafe of the finished session stays silent
        _tts_mock.wait_timeout()
        assert.are.equal(1, raises)
    end)

    it("D2. nothing loading: setup_ready at the last unpack, as before", function()
        _tts_mock.wait_time_defer(true)
        confirm_decks()
        finish_unpacks()
        assert.are.equal(1, raises)
        assert.are.equal("start", DecksUI.stage)
        assert.are.equal(0, _tts_mock.wait_time_pending())
    end)

    it("D3. the failsafe fires while waiting: it raises the one setup_ready and the wait raises nothing", function()
        _tts_mock.wait_time_defer(true)
        confirm_decks()
        busy = 5
        finish_unpacks()
        _tts_mock.wait_timeout()
        assert.are.equal(1, raises)
        busy = 0
        for _ = 1, 4 do
            _tts_mock.wait_time_step()
        end
        assert.are.equal(1, raises)
        assert.are.equal(0, _tts_mock.wait_time_pending())
    end)

    it("D4. a new game while waiting (PLAY AGAIN): nothing is raised, nothing left scheduled", function()
        _tts_mock.wait_time_defer(true)
        confirm_decks()
        busy = 5
        finish_unpacks()
        Setup.reset_logical_state()
        busy = 0
        for _ = 1, 4 do
            _tts_mock.wait_time_step()
        end
        assert.are.equal(0, raises)
        assert.are.equal(0, _tts_mock.wait_time_pending())
    end)

    it("D5. the game's epoch moved while waiting (the session left current): the release raises nothing", function()
        _tts_mock.wait_time_defer(true)
        confirm_decks()
        busy = 5
        finish_unpacks()
        State._game_epoch = (State._game_epoch or 0) + 1
        busy = 0
        for _ = 1, 4 do
            _tts_mock.wait_time_step()
        end
        assert.are.equal(0, raises)
        assert.is_nil(State.pending_decision)
    end)
end)

describe("S423 E: the Confirm Seekers route waits for the game's loading", function()
    before_each(function()
        Setup.select_seeker("red", "sigrith")
        Setup.select_seeker("blue", "thundersteps")
    end)

    it(
        "E1. objects loading: no setup_ready until the quiet polls are over; then exactly one, the overlay down",
        function()
            _tts_mock.wait_time_defer(true)
            Setup.confirm_seeker_selection()
            busy = 2
            finish_unpacks()
            assert.are.equal(0, raises)
            assert.is_true(Loading.shown)
            assert.is_true(max_bar() <= Loading.ASSETS_HOLD_PERCENT)
            assert.are.equal(Loading.ASSETS_HINT, writes[Loading.HINT_ID .. ".text"])
            busy = 0
            -- the shipped quiet count (3 s of polls, live 2026-12-31): not one poll early
            for _ = 1, Loading.ASSETS_QUIET_POLLS - 1 do
                _tts_mock.wait_time_step()
                assert.are.equal(0, raises)
            end
            _tts_mock.wait_time_step()
            assert.are.equal(1, raises)
            assert.are.equal("setup_ready", State.pending_decision.type)
            assert.is_false(Loading.shown)
            assert.are.equal(0, _tts_mock.wait_time_pending())
            _tts_mock.wait_timeout()
            assert.are.equal(1, raises)
        end
    )

    it("E2. nothing loading: setup_ready at the last unpack, as before", function()
        _tts_mock.wait_time_defer(true)
        Setup.confirm_seeker_selection()
        finish_unpacks()
        assert.are.equal(1, raises)
        assert.is_false(Loading.shown)
    end)

    it("E3. the failsafe fires while waiting: it raises the one setup_ready and the wait raises nothing", function()
        _tts_mock.wait_time_defer(true)
        Setup.confirm_seeker_selection()
        busy = 2
        finish_unpacks()
        _tts_mock.wait_timeout()
        assert.are.equal(1, raises)
        assert.is_false(Loading.shown)
        busy = 0
        for _ = 1, 4 do
            _tts_mock.wait_time_step()
        end
        assert.are.equal(1, raises)
        assert.are.equal(0, _tts_mock.wait_time_pending())
    end)

    it("E4. the failsafe fires while a seat still unpacks: it raises nothing; the late unpack raises once", function()
        _tts_mock.wait_time_defer(true)
        Setup.confirm_seeker_selection()
        unpacked[1].done()
        _tts_mock.wait_timeout()
        assert.are.equal(0, raises)
        busy = 2
        unpacked[2].done()
        -- the session is over (the failsafe ended it): nothing left to hold the bar for
        assert.are.equal(1, raises)
        assert.are.equal(0, _tts_mock.wait_time_pending())
    end)

    it("E5. a new game while waiting: nothing is raised", function()
        _tts_mock.wait_time_defer(true)
        Setup.confirm_seeker_selection()
        busy = 2
        finish_unpacks()
        Setup.reset_logical_state()
        busy = 0
        for _ = 1, 4 do
            _tts_mock.wait_time_step()
        end
        assert.are.equal(0, raises)
        assert.are.equal(0, _tts_mock.wait_time_pending())
    end)

    it("E6. the game's epoch moved while waiting: the release raises nothing", function()
        _tts_mock.wait_time_defer(true)
        Setup.confirm_seeker_selection()
        busy = 2
        finish_unpacks()
        State._game_epoch = (State._game_epoch or 0) + 1
        busy = 0
        for _ = 1, 4 do
            _tts_mock.wait_time_step()
        end
        assert.are.equal(0, raises)
    end)
end)
