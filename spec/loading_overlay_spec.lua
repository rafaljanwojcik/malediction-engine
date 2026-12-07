-- The full-screen loading overlay (lua/loading.lua), owner's request
-- 2026-12-05: shown after Confirm Seekers until the Start the Game prompt, and
-- on load (engine on) until the engine's XML is in and a game in progress has
-- been restored. Never with the engine off; never stuck (a failsafe hides it).

before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

require("config")
require("state")
require("events")
require("movement")
require("geometry")
require("terrain")
require("placement")
require("phases")
require("bidding")
require("bridge")
require("loading")
require("ui")
require("setup")
require("main")

---Record every UI.setAttribute write to the overlay's three ids.
local function spy_ui()
    local log = { active = {}, percentage = {}, title = {} }
    _G.UI.setAttribute = function(id, attr, value)
        if id == Loading.PANEL_ID and attr == "active" then
            log.active[#log.active + 1] = value
        elseif id == Loading.BAR_ID and attr == "percentage" then
            log.percentage[#log.percentage + 1] = value
        elseif id == Loading.TITLE_ID and attr == "text" then
            log.title[#log.title + 1] = value
        end
    end
    return log
end

local function last(t)
    return t[#t]
end

local function printed_timeouts(lines)
    local n = 0
    for _, m in ipairs(lines) do
        if m == Loading.TIMEOUT_CHAT then
            n = n + 1
        end
    end
    return n
end

describe("Loading overlay", function()
    local printed, saved_em

    before_each(function()
        State.init()
        Events.reset()
        printed = {}
        _G.printToAll = function(m)
            printed[#printed + 1] = tostring(m)
        end
        saved_em = rawget(_G, "EngineMode")
        Loading.cancel()
    end)

    after_each(function()
        rawset(_G, "EngineMode", saved_em)
        _G.UI.loading = nil
    end)

    describe("the XML", function()
        it("is a full-screen, click-blocking panel with a title and a bar", function()
            local xml = Loading.get_xml(true, "T")
            assert.is_truthy(xml:find('id="engineLoadingOverlay"', 1, true))
            assert.is_truthy(xml:find('width="100%" height="100%"', 1, true))
            assert.is_truthy(xml:find('raycastTarget="true"', 1, true))
            assert.is_truthy(xml:find('<ProgressBar id="engineLoadingBar"', 1, true))
            assert.is_truthy(xml:find('id="engineLoadingTitle" text="T"', 1, true))
            local _, opens = xml:gsub("<Panel", "")
            local _, closes = xml:gsub("</Panel>", "")
            assert.are.equal(opens, closes, "balanced Panel tags")
            assert.is_nil(xml:find("--", 1, true), "no double hyphen anywhere")
        end)

        it("declares itself active only when asked", function()
            assert.is_truthy(Loading.get_xml(true):find('raycastTarget="true" active="true"', 1, true))
            assert.is_truthy(Loading.get_xml(false):find('raycastTarget="true" active="false"', 1, true))
        end)
    end)

    describe("the session", function()
        it("begin shows it with its title and an empty bar", function()
            local ui = spy_ui()
            local id = Loading.begin("seekers", { "Red", "Blue" })
            assert.is_number(id)
            assert.is_true(Loading.shown)
            assert.are.equal("true", last(ui.active))
            assert.are.equal(Loading.TITLES.seekers, last(ui.title))
            assert.are.equal("0", last(ui.percentage))
        end)

        it("engine off: begin shows nothing and returns nil", function()
            _G.EngineMode = { enabled = false }
            local ui = spy_ui()
            assert.is_nil(Loading.begin("seekers", { "Red" }))
            assert.is_false(Loading.shown)
            assert.are.equal(0, #ui.active)
        end)

        it("the bar is the mean of the parts, never moves back, and ignores a stale session", function()
            local ui = spy_ui()
            local old = Loading.begin("seekers", { "Red", "Blue" })
            local id = Loading.begin("seekers", { "Red", "Blue" })
            Loading.set_part(id, "Red", 0.5)
            assert.are.equal("25", last(ui.percentage))
            Loading.set_part(id, "Red", 0.2)
            assert.are.equal("25", last(ui.percentage), "never backwards")
            Loading.set_part(old, "Blue", 1)
            assert.are.equal("25", last(ui.percentage), "a stale session moves nothing")
            Loading.set_part(id, "Blue", 1)
            assert.are.equal("75", last(ui.percentage))
            assert.is_false(Loading.finish(old))
            assert.is_true(Loading.shown)
            assert.is_true(Loading.finish(id))
            assert.is_false(Loading.shown)
            assert.are.equal("false", last(ui.active))
        end)

        it("the failsafe hides a stuck session and prints one chat line", function()
            local ui = spy_ui()
            local id = Loading.begin("seekers", { "Red" })
            Loading.arm_failsafe(id)
            assert.are.equal(1, _tts_mock.wait_pending())
            assert.are.equal(0, _tts_mock.wait_settle(), "still loading: nothing fires")
            assert.are.equal(1, _tts_mock.wait_timeout())
            assert.is_false(Loading.shown)
            assert.are.equal("false", last(ui.active))
            assert.are.equal(1, printed_timeouts(printed))
        end)

        it("the failsafe of a finished session stays silent", function()
            local id = Loading.begin("seekers", { "Red" })
            Loading.arm_failsafe(id)
            Loading.finish(id)
            _tts_mock.wait_settle()
            _tts_mock.wait_timeout()
            assert.are.equal(0, printed_timeouts(printed))
        end)

        it("a finished session arms nothing", function()
            local id = Loading.begin("seekers", { "Red" })
            Loading.finish(id)
            Loading.arm_failsafe(id)
            assert.are.equal(0, _tts_mock.wait_pending())
        end)

        it("cancel hides it and makes every earlier session stale", function()
            local ui = spy_ui()
            local id = Loading.begin("seekers", { "Red" })
            Loading.cancel()
            assert.is_false(Loading.shown)
            assert.are.equal("false", last(ui.active))
            assert.is_false(Loading.finish(id))
        end)
    end)

    describe("Confirm Seekers", function()
        local unpacks

        before_each(function()
            unpacks = {}
            Setup.unpack_deck_box = function(guid, color, on_complete, on_progress)
                unpacks[color] = { guid = guid, done = on_complete, progress = on_progress }
            end
            Setup.select_seeker("red", "sigrith")
            Setup.select_seeker("blue", "thundersteps")
        end)

        it("shows it on confirm, moves the bar with the unpack, hides it at setup_ready", function()
            local ui = spy_ui()
            Setup.confirm_seeker_selection()
            assert.is_true(Loading.shown, "up right after the confirm")
            assert.are.equal("true", last(ui.active))
            assert.are.equal(Loading.TITLES.seekers, last(ui.title))
            assert.is_nil(State.pending_decision)

            unpacks.Red.progress(0.5)
            assert.are.equal("25", last(ui.percentage))
            unpacks.Red.done()
            assert.are.equal("50", last(ui.percentage))
            assert.is_true(Loading.shown, "one seat still unpacking")
            unpacks.Blue.progress(1 / 3)
            assert.are.equal("67", last(ui.percentage))

            unpacks.Blue.done()
            assert.are.equal("setup_ready", State.pending_decision and State.pending_decision.type)
            assert.is_false(Loading.shown, "down once Start the Game is raised")
            assert.are.equal("false", last(ui.active))
        end)

        it("arms a failsafe that unlocks the screen if an unpack never finishes", function()
            local ui = spy_ui()
            Setup.confirm_seeker_selection()
            unpacks.Red.done()
            assert.are.equal(1, _tts_mock.wait_pending())
            _tts_mock.wait_timeout()
            assert.is_false(Loading.shown)
            assert.are.equal("false", last(ui.active))
            assert.are.equal(1, printed_timeouts(printed))
            -- The late callback still raises the prompt; nothing re-shows.
            unpacks.Blue.done()
            assert.are.equal("setup_ready", State.pending_decision.type)
            assert.are.equal("false", last(ui.active))
        end)

        it("a throw while scheduling an unpack hides it and still propagates", function()
            local ui = spy_ui()
            Setup.unpack_deck_box = function()
                error("boom")
            end
            assert.has_error(function()
                Setup.confirm_seeker_selection()
            end)
            assert.is_false(Loading.shown)
            assert.are.equal("false", last(ui.active))
        end)

        it("a new game (PLAY AGAIN) mid-unpack hides it, and the stale unpack cannot re-show it", function()
            local ui = spy_ui()
            Setup.confirm_seeker_selection()
            Setup.reset_logical_state()
            assert.is_false(Loading.shown)
            assert.are.equal("false", last(ui.active))
            local n = #ui.active
            unpacks.Red.done()
            unpacks.Blue.done()
            assert.are.equal(n, #ui.active, "nothing painted by the abandoned unpack")
        end)

        it("the Deck Importer path (no seeker unpacked) never shows it", function()
            Setup.select_seeker("red", "none")
            Setup.select_seeker("blue", "none")
            local ui = spy_ui()
            Setup.confirm_seeker_selection()
            assert.are.equal(0, #ui.active)
            assert.are.equal("setup_ready", State.pending_decision.type)
        end)

        it("engine off: never shown", function()
            _G.EngineMode = { enabled = false }
            local ui = spy_ui()
            Setup.confirm_seeker_selection()
            unpacks.Red.done()
            unpacks.Blue.done()
            assert.are.equal(0, #ui.active)
            assert.are.equal(0, _tts_mock.wait_pending())
        end)
    end)

    describe("Setup.unpack_deck_box reports its progress", function()
        it("standee by standee, then the whole item", function()
            local seen = {}
            local function model(g)
                return {
                    guid = g,
                    getGUID = function()
                        return g
                    end,
                }
            end
            local models_bag = {
                getObjects = function()
                    return { { guid = "m1" }, { guid = "m2" } }
                end,
                takeObject = function(opts)
                    opts.callback_function(model(opts.guid))
                end,
                destruct = function() end,
            }
            local bag = {
                getObjects = function()
                    return { { name = "Models", nickname = "Models", guid = "mb" } }
                end,
                takeObject = function(opts)
                    opts.callback_function(models_bag)
                end,
                destruct = function() end,
            }
            _G.getObjectFromGUID = function()
                return {
                    clone = function()
                        return bag
                    end,
                }
            end
            Setup.place_models = function() end
            local completed = 0
            Setup.unpack_deck_box("box", "Red", function()
                completed = completed + 1
            end, function(f)
                seen[#seen + 1] = f
            end)
            assert.are.same({ 0.5, 1 }, seen)
            assert.are.equal(1, completed)
        end)
    end)

    describe("onLoad", function()
        local xml

        before_each(function()
            xml = ""
            _G.UI.getXml = function()
                return xml
            end
            _G.UI.setXml = function(s)
                xml = s
            end
        end)

        -- A JSON round trip for onSave -> onLoad (the mock's encode is lossy).
        local function round_trip_json()
            local captured = nil
            _G.JSON.encode = function(val)
                captured = val
                return "ENCODED"
            end
            _G.JSON.decode = function(str)
                if str == "ENCODED" then
                    return captured
                end
                return nil
            end
        end

        local function overlay_declared(doc)
            local at = doc:find('id="engineLoadingOverlay"', 1, true)
            assert.is_truthy(at, "the overlay is installed")
            return doc:match('raycastTarget="true" active="(%a+)"', at)
        end

        it("engine on: declared active in the XML, hidden once the XML is in", function()
            _G.UI.loading = true
            local ui = spy_ui()
            onLoad("")
            assert.are.equal("true", overlay_declared(xml))
            assert.is_true(Loading.shown, "still loading: still up")
            assert.are.equal(Loading.TITLES.engine, last(ui.title))
            assert.are.equal("true", last(ui.active))
            assert.is_true(_tts_mock.wait_pending() >= 1)
            _G.UI.loading = false
            _tts_mock.wait_settle()
            assert.is_false(Loading.shown)
            assert.are.equal("false", last(ui.active))
            assert.are.equal(0, printed_timeouts(printed))
        end)

        it("the overlay is the last panel of the engine block (draws on top)", function()
            onLoad("")
            local at = xml:find('id="engineLoadingOverlay"', 1, true)
            local block_end = xml:find('id="engineXmlBlockEnd"', 1, true)
            assert.is_truthy(at and block_end and at < block_end)
            for _, other in ipairs({ "engineHud", "enginePrompt", "gameOverOverlay", "seekerPanel" }) do
                local p = xml:find('id="' .. other .. '"', 1, true)
                if p then
                    assert.is_true(p < at, other .. " draws above the overlay")
                end
            end
        end)

        it("engine on, XML already in: up and down within the load, nothing left armed", function()
            local ui = spy_ui()
            onLoad("")
            assert.are.equal("true", ui.active[1])
            assert.is_false(Loading.shown)
            assert.are.equal("false", last(ui.active))
            assert.are.equal(0, _tts_mock.wait_pending())
        end)

        it("a game in progress: waits for the restore block too", function()
            local frames = {}
            _G.Wait.frames = function(fn, n)
                frames[#frames + 1] = { fn = fn, n = n }
            end
            ---Run (and drop) every parked Wait.frames of exactly `n` frames.
            local function run_frames(n)
                local keep, due = {}, {}
                for _, f in ipairs(frames) do
                    if f.n == n then
                        due[#due + 1] = f
                    else
                        keep[#keep + 1] = f
                    end
                end
                frames = keep
                for _, f in ipairs(due) do
                    f.fn()
                end
                return #due
            end
            round_trip_json()
            State.setup_started = true
            local saved = onSave()
            State.init()
            local ui = spy_ui()
            onLoad(saved)
            assert.is_true(Loading.shown)
            -- The XML is in first (the settle), the restore block still owed.
            assert.are.equal(1, run_frames(Loading.ONLOAD_SETTLE_FRAMES))
            assert.is_true(Loading.shown, "the restore block has not run yet")
            -- The 5-frame blocks (main.lua's restore and resyncs).
            assert.is_true(run_frames(5) >= 1)
            assert.is_false(Loading.shown)
            assert.are.equal("false", last(ui.active))
        end)

        it("the restore block alone does not hide it while the XML is still loading", function()
            _G.UI.loading = true
            round_trip_json()
            State.setup_started = true
            local saved = onSave()
            State.init()
            onLoad(saved)
            assert.is_true(Loading.shown, "restore done, XML not in")
            _G.UI.loading = false
            _tts_mock.wait_settle()
            assert.is_false(Loading.shown)
        end)

        it("a load that never settles is unlocked by the failsafe, and re-hidden once the XML is in", function()
            _G.UI.loading = true
            local ui = spy_ui()
            onLoad("")
            _tts_mock.wait_timeout()
            assert.is_false(Loading.shown)
            assert.are.equal(1, printed_timeouts(printed))
            local n = #ui.active
            _G.UI.loading = false
            _tts_mock.wait_settle()
            assert.are.equal("false", last(ui.active))
            assert.is_true(#ui.active > n, "hidden again once the document is in")
        end)

        it("engine off: declared hidden, never painted, nothing armed", function()
            _G.EngineMode = { enabled = false }
            _G.UI.loading = true
            local ui = spy_ui()
            onLoad("")
            assert.are.equal("false", overlay_declared(xml))
            assert.is_false(Loading.shown)
            -- 2026-12-07: the release save's own XmlUI carries the overlay
            -- declared active, so the off path hides it (and never shows it).
            assert.is_true(#ui.active >= 1)
            for _, v in ipairs(ui.active) do
                assert.are.equal("false", v)
            end
            assert.are.equal(0, printed_timeouts(printed))
        end)

        it("a re-push with the engine off drops a session the previous load left up", function()
            _G.UI.loading = true
            onLoad("")
            assert.is_true(Loading.shown)
            _G.EngineMode = { enabled = false }
            onLoad("")
            assert.is_false(Loading.shown)
            _tts_mock.wait_timeout()
            assert.are.equal(0, printed_timeouts(printed), "the old failsafe is stale")
        end)
    end)
end)

-- 2026-12-07 (owner): the overlay at the opening menu was a blip. It is now in
-- the release save's own XmlUI (up from the first frame), its small line names
-- the engine code, and its bar runs on a clock up to CREEP_MAX and waits there.
describe("Loading overlay: the opening-menu bar", function()
    local saved_em

    local function spy_hint()
        local log = { hint = {}, percentage = {}, active = {} }
        _G.UI.setAttribute = function(id, attr, value)
            if id == Loading.HINT_ID and attr == "text" then
                log.hint[#log.hint + 1] = value
            elseif id == Loading.BAR_ID and attr == "percentage" then
                log.percentage[#log.percentage + 1] = value
            elseif id == Loading.PANEL_ID and attr == "active" then
                log.active[#log.active + 1] = value
            end
        end
        return log
    end

    before_each(function()
        State.init()
        saved_em = rawget(_G, "EngineMode")
        Loading.cancel()
    end)

    after_each(function()
        rawset(_G, "EngineMode", saved_em)
        _G.UI.loading = nil
    end)

    it("the XML's small line has an id and names the engine code by default", function()
        local xml = Loading.get_xml(true)
        assert.is_truthy(
            xml:find('<Text id="engineLoadingHint" text="Please wait until the engine code loads."', 1, true)
        )
        assert.is_truthy(Loading.get_xml(true, "T", "H"):find('id="engineLoadingHint" text="H"', 1, true))
    end)

    it("begin writes the line of its kind", function()
        local ui = spy_hint()
        Loading.begin("seekers", { "Red" })
        assert.are.equal("Please wait until the table is ready.", last(ui.hint))
        Loading.begin("engine", { "ui" })
        assert.are.equal("Please wait until the engine code loads.", last(ui.hint))
    end)

    it("the engine bar runs on its clock to CREEP_MAX, holds there, and ignores a stale session", function()
        assert.are.equal(99, Loading.CREEP_MAX)
        local ui = spy_hint()
        local old = Loading.begin("engine", { "ui", "restore" })
        local id = Loading.begin("engine", { "ui", "restore" })
        local steps = math.floor(Loading.CREEP_SECONDS / Loading.CREEP_INTERVAL + 0.5)
        assert.is_true(steps >= 5)
        assert.is_true(Loading.creep_step(id, 1))
        local first = tonumber(last(ui.percentage))
        assert.is_true(first > 0 and first < 99)
        assert.are.equal("true", last(ui.active), "each step shows the panel again")
        assert.are.equal(Loading.HINTS.engine, last(ui.hint))
        assert.is_true(Loading.creep_step(id, steps))
        assert.are.equal("99", last(ui.percentage))
        assert.is_true(Loading.creep_step(id, steps * 4))
        assert.are.equal("99", last(ui.percentage), "held until the load ends")
        local n = #ui.percentage
        assert.is_false(Loading.creep_step(old, 1))
        assert.is_false(Loading.creep_step(nil, 1))
        assert.are.equal(n, #ui.percentage, "a stale session writes nothing")
    end)

    it("an engine part that finishes at once does not move the bar; the last one fills it", function()
        local ui = spy_hint()
        local id = Loading.begin("engine", { "ui", "restore" })
        Loading.set_part(id, "restore", 1)
        assert.are.equal("0", last(ui.percentage))
        Loading.set_part(id, "ui", 1)
        assert.are.equal("100", last(ui.percentage))
    end)

    it("a seekers bar is still the mean of its parts", function()
        local ui = spy_hint()
        local id = Loading.begin("seekers", { "Red", "Blue" })
        Loading.set_part(id, "Red", 1)
        assert.are.equal("50", last(ui.percentage))
    end)

    it("the clock ticks every CREEP_INTERVAL while the load lasts and stops with it", function()
        _tts_mock.wait_time_defer(true)
        _G.UI.loading = true
        local ui = spy_hint()
        onLoad("")
        assert.is_true(Loading.shown)
        local before = tonumber(last(ui.percentage))
        local ticks = 0
        for i = 1, _tts_mock.wait_time_pending() do
            if _tts_mock.wait_time_seconds(i) == Loading.CREEP_INTERVAL then
                ticks = ticks + 1
            end
        end
        assert.are.equal(1, ticks, "one tick is armed")
        _tts_mock.wait_time_step()
        assert.is_true(tonumber(last(ui.percentage)) > before)
        _G.UI.loading = false
        _tts_mock.wait_settle()
        assert.is_false(Loading.shown)
        local n = #ui.percentage
        _tts_mock.wait_time_step()
        _tts_mock.wait_time_step()
        assert.are.equal(n, #ui.percentage, "no tick writes after the load")
        _tts_mock.wait_time_defer(false)
    end)

    it("a load whose XML is already in arms no clock", function()
        _tts_mock.wait_time_defer(true)
        onLoad("")
        assert.is_false(Loading.shown)
        for i = 1, _tts_mock.wait_time_pending() do
            assert.are_not.equal(Loading.CREEP_INTERVAL, _tts_mock.wait_time_seconds(i))
        end
        _tts_mock.wait_time_defer(false)
    end)

    it("engine off: an overlay the save itself declares is hidden at once and again once the XML is in", function()
        _G.EngineMode = { enabled = false }
        _G.UI.loading = true
        local ui = spy_hint()
        onLoad("")
        assert.are.equal("false", ui.active[1])
        local n = #ui.active
        _G.UI.loading = false
        _tts_mock.wait_settle()
        assert.is_true(#ui.active > n)
        assert.are.equal("false", last(ui.active))
        assert.is_false(Loading.shown)
    end)
end)
