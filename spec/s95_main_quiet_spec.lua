-- S95 Stage A (docs/progress/phase_3g.md R-3): main.lua's onLoad with the
-- engine switch OFF still installs the engine XML, but quietly -- no "engine
-- loaded" line, no ModIntegrity check, no bot re-arm, no HUD, and no
-- battlefield debug buttons. With EngineMode absent (every pre-S95 spec) or
-- enabled, onLoad behaves exactly as before.
--
-- The production change each test names: drop the `engine_on` guard at that
-- site in lua/main.lua's onLoad.

before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

require("config")
require("state")
require("events")
require("phases")
require("bidding")
require("bridge")
require("ui")
_G.Setup = _G.Setup or {}
_G.Setup.init_ui = _G.Setup.init_ui or function()
    return ""
end
require("main")

describe("S95 main.lua onLoad and the engine switch", function()
    local printed, checks, buttons, after_loads, hud_shows, xml_sets
    local saved_em, saved_mi, saved_bot

    before_each(function()
        State.init()
        Events.reset()
        printed, checks, buttons, after_loads, hud_shows, xml_sets = {}, 0, 0, 0, 0, 0
        saved_em, saved_mi, saved_bot = rawget(_G, "EngineMode"), rawget(_G, "ModIntegrity"), rawget(_G, "Bot")
        _G.printToAll = function(m)
            printed[#printed + 1] = tostring(m)
        end
        _G.ModIntegrity = {
            check_all = function()
                checks = checks + 1
            end,
        }
        _G.Bot = {
            after_load = function()
                after_loads = after_loads + 1
            end,
        }
        _G.getObjectFromGUID = function(guid)
            if guid == Config.GUIDS.battlefield then
                return {
                    createButton = function()
                        buttons = buttons + 1
                    end,
                }
            end
            return nil
        end
        local real_set_xml = UI.setXml
        _G.UI.setXml = function(...)
            xml_sets = xml_sets + 1
            if real_set_xml then
                return real_set_xml(...)
            end
        end
        UI_Engine.show = function()
            hud_shows = hud_shows + 1
        end
        UI_Engine.update = function() end
        -- A save of a game in progress, so the HUD-restore guard is reachable.
        _G.JSON.decode = function(s)
            if s == "IN-PROGRESS" then
                return { round = 2, current_phase = "action" }
            end
            return nil
        end
    end)

    after_each(function()
        rawset(_G, "EngineMode", saved_em)
        rawset(_G, "ModIntegrity", saved_mi)
        rawset(_G, "Bot", saved_bot)
    end)

    local function loaded_lines()
        local n = 0
        for _, m in ipairs(printed) do
            if m:find("Malediction engine loaded", 1, true) then
                n = n + 1
            end
        end
        return n
    end

    it("disabled: the XML is installed, and nothing else announces the engine", function()
        _G.EngineMode = { enabled = false }
        onLoad("IN-PROGRESS")
        assert.are.equal(1, xml_sets, "the engine XML is always installed")
        assert.are.equal(0, loaded_lines(), "no 'engine loaded' line")
        assert.are.equal(0, checks, "no ModIntegrity check")
        assert.are.equal(0, buttons, "no battlefield debug buttons")
        assert.are.equal(0, after_loads, "no bot re-arm")
        assert.are.equal(0, hud_shows, "no HUD")
    end)

    -- S95 review F2 / F3: the realistic engine-off load -- an official-format
    -- save through the REAL EngineMode.on_load and the REAL author onLoad,
    -- with Red and Blue both seated (the case that printed "[Engine] Two
    -- seated players detected"), then a player connecting.
    it("disabled: an official save with Red and Blue seated prints no [Engine] line, keeps vector paint", function()
        -- install() rebinds dozens of _G names: put the whole of _G back after.
        local before_g = {}
        for k, v in pairs(_G) do
            before_g[k] = v
        end
        local real_setvl = Global.setVectorLines
        finally(function()
            _G.Global.setVectorLines = real_setvl
            for k in pairs(_G) do
                if before_g[k] == nil then
                    rawset(_G, k, nil)
                end
            end
            for k, v in pairs(before_g) do
                rawset(_G, k, v)
            end
        end)
        local main_onload = onLoad
        local engine_connect = onPlayerConnect
        local people = { { color = "Red", host = true, promoted = true }, { color = "Blue", promoted = true } }
        for _, p in ipairs(people) do
            p.promote = function() end
            p.changeColor = function(c)
                p.color = c
            end
        end
        _G.Player = setmetatable({
            getPlayers = function()
                return people
            end,
        }, {
            __index = function(_, colour)
                return { seated = colour == "Red" or colour == "Blue" }
            end,
        })
        local vectors = 0
        _G.Global.setVectorLines = function()
            vectors = vectors + 1
        end
        local OFFICIAL = "OFFICIAL"
        _G.JSON.decode = function(s)
            if s == OFFICIAL then
                return {
                    saved_main_menu = "false",
                    saved_round_tracker_panel = "true",
                    saved_current_round = 2,
                }
            end
            return nil
        end
        _G.EngineMode = nil
        dofile("lua/engine_mode.lua")
        local f = assert(io.open("mod_extracts/global_script.lua", "rb"))
        local author_text = f:read("*a")
        f:close()
        assert(load("do local _ENV = EngineMode.author_env()\n" .. author_text .. "\nend", "=author", "t", _G))()
        _G.onLoad, _G.onPlayerConnect = main_onload, engine_connect
        EngineMode.install()
        State.hot_seat = true

        onLoad(OFFICIAL)
        onPlayerConnect(people[2])

        assert.is_false(EngineMode.enabled)
        for _, m in ipairs(printed) do
            assert.is_nil(m:find("[Engine]", 1, true), "printed with the engine off: " .. m)
        end
        assert.are.equal(1, xml_sets, "the engine XML is still installed")
        assert.are.equal(0, vectors, "players' vector paint is not wiped (F3)")
    end)

    it("enabled: the vector lines are cleared and the hot-seat map refreshed", function()
        local vectors, refreshes = 0, 0
        local real_setvl, real_refresh = Global.setVectorLines, Bridge.refresh_hot_seat
        _G.Global.setVectorLines = function()
            vectors = vectors + 1
        end
        Bridge.refresh_hot_seat = function()
            refreshes = refreshes + 1
        end
        _G.EngineMode = { enabled = true }
        onLoad("")
        _G.Global.setVectorLines, Bridge.refresh_hot_seat = real_setvl, real_refresh
        assert.are.equal(1, vectors)
        assert.are.equal(1, refreshes)
    end)

    it("disabled: the decision hook is still wired, so switching on later works", function()
        _G.EngineMode = { enabled = false }
        State._on_pending_decision = nil
        onLoad("")
        assert.is_function(State._on_pending_decision)
    end)

    it("enabled: the load's integrity check marks the session checked (F13: no second run on switch-on)", function()
        _G.EngineMode = { enabled = true, integrity_checked = false }
        onLoad("IN-PROGRESS")
        assert.is_true(EngineMode.integrity_checked)
    end)

    -- 2026-12-07: the check walks every object's getData() (4.1 s measured on
    -- the release save, one frame after onLoad, freezing the opening menu). A
    -- release save is built from the patched mod and make_release.py runs the
    -- same check at build time, so a release build does not run it.
    it("enabled, dev build: the mod check runs", function()
        _G.EngineMode = { enabled = true, integrity_checked = false }
        onLoad("IN-PROGRESS")
        assert.are.equal(1, checks)
    end)

    it("enabled, release build: no mod check, and the session counts as checked", function()
        _G.EngineMode = { enabled = true, integrity_checked = false }
        rawset(_G, "MALEDICTION_RELEASE", true)
        local ok, err = pcall(onLoad, "IN-PROGRESS")
        rawset(_G, "MALEDICTION_RELEASE", nil)
        assert.is_true(ok, tostring(err))
        assert.are.equal(0, checks)
        assert.is_true(EngineMode.integrity_checked)
    end)

    it("enabled: everything runs as before", function()
        _G.EngineMode = { enabled = true }
        onLoad("IN-PROGRESS")
        assert.are.equal(1, xml_sets)
        assert.are.equal(1, loaded_lines())
        assert.are.equal(1, checks)
        assert.are.equal(3, buttons)
        assert.are.equal(1, after_loads)
        assert.are.equal(1, hud_shows)
    end)

    it("EngineMode absent (a pre-S95 spec world) reads as enabled", function()
        _G.EngineMode = nil
        onLoad("")
        assert.are.equal(1, loaded_lines())
        assert.are.equal(3, buttons)
    end)

    it("runTests turns the engine on first (R-7)", function()
        local seen = nil
        _G.EngineMode = {
            enabled = false,
            set_enabled = function(on)
                seen = on
            end,
        }
        local real_runner = rawget(_G, "TestRunner")
        _G.TestRunner = {
            run = function()
                return { summary = { passed = 0, total = 0, failed = 0 }, results = {} }
            end,
        }
        runTests("none")
        assert.is_true(seen)
        seen = nil
        onDebugRunTests()
        assert.is_true(seen)
        rawset(_G, "TestRunner", real_runner)
    end)
end)
