-- S95 Stage A (docs/progress/phase_3g.md, rulings R-1..R-7): the official
-- mod's author Global and the engine coexist behind `EngineMode`.
--
-- What each block pins, and the production change that turns it red:
--   (a) the proxy env      -- an author write leaking into _G (drop the store
--                             in __newindex), or a MIRROR key not reaching _G;
--   (b) install() routing  -- any route class sent to the wrong side, or the
--                             engine capture taken AFTER the rebind;
--   (c) mode buttons       -- a non-Clash mode button that leaves the switch on;
--   (d) save / load        -- the combined format, each legacy shape, garbage;
--   (e) the REAL author    -- mod_extracts/global_script.lua loaded through the
--                             same wrapper the build emits, then install();
--   (f) the build          -- scripts/build_lua.py --out must carry the author
--                             text verbatim (CRLF-normalised) inside the wrapper.
--
-- busted never calls install() anywhere else (R-7), so every test here builds
-- its own EngineMode from lua/engine_mode.lua and puts _G back afterwards.

local ENGINE_MODE_PATH = "lua/engine_mode.lua"
local AUTHOR_PATH = "mod_extracts/global_script.lua"

-- The wrapper the build emits around the author text. Kept in step with
-- AUTHOR_BLOCK_HEAD / AUTHOR_BLOCK_TAIL in scripts/build_lua.py; (f) proves it.
local BLOCK_HEAD = "do local _ENV = EngineMode.author_env()\n"
local BLOCK_TAIL = "\nend"

local function read_file(path)
    local f = assert(io.open(path, "rb"), "cannot open " .. path)
    local s = f:read("*a")
    f:close()
    return s
end

-- Every global these tests may write. Restored after each test so the routing
-- dispatchers never leak into another spec file's view of _G.
local TOUCHED = {
    "Wait",
    "EngineMode",
    "engineEnabled",
    "dialogBoxVersion",
    "onLoad",
    "onSave",
    "onPlayerConnect",
    "onChat",
    "onObjectPickUp",
    "onObjectDrop",
    "onObjectRandomize",
    "onObjectNumberTyped",
    "onPlayerChangeColor",
    "onPlayerDisconnect",
    "onObjectEnterZone",
    "onObjectLeaveZone",
    "onUpdate",
    "hideSplash",
    "hideTooltip",
    "setupIntroCheck",
    "confirmSoloPlay",
    "cancelSoloPlay",
    "learnRules",
    "learnTTS",
    "nextDialogBox",
    "skipDialogBox",
    "preconSelection",
    "onPreconSelection",
    "setupPrecon",
    "setupAllegiance",
    "setupNemesis",
    "setupDominion",
    "setupVeteran",
    "showDeckSpawner",
    "showNewDeckSpawner",
    "playAgain",
    "confirmPlayAgain",
    "cancelPlayAgain",
    "endRound",
    "closeMainMenuMenu",
    "setupVsBot",
    "setupVsBotEasy",
    "setupVsBotHard",
    "authorOnlyHelper",
    "sharedName",
    "UI_Engine",
    "JSON",
    "printToAll",
    "State",
    "Bridge",
    "ModIntegrity",
    "Player",
}

-- S95 review: a Player world for the seat tests. `seats` maps colour -> true
-- for "seated"; `people` lists the connected players by colour. Returns the
-- list of changeColor calls ("<from>-><to>").
local function install_players(seats, people)
    local moves = {}
    local list = {}
    for _, c in ipairs(people or {}) do
        local p = { color = c }
        p.changeColor = function(to)
            moves[#moves + 1] = p.color .. "->" .. to
            p.color = to
        end
        list[#list + 1] = p
    end
    _G.Player = setmetatable({
        getPlayers = function()
            return list
        end,
    }, {
        __index = function(_, colour)
            return { seated = seats[colour] == true }
        end,
    })
    return moves
end

-- A State with Blue (player2) on the bot roster, or nobody when `bot` is false.
local function install_bot_state(bot)
    _G.State = {
        players = { player1 = { color = "Red" }, player2 = { color = "Blue" } },
        is_bot = function(pk)
            return bot and pk == "player2" or false
        end,
    }
end

local saved_globals

local function snapshot_globals()
    saved_globals = {}
    for _, n in ipairs(TOUCHED) do
        saved_globals[n] = { v = rawget(_G, n) }
    end
end

local function restore_globals(author)
    for _, n in ipairs(TOUCHED) do
        rawset(_G, n, saved_globals[n].v)
    end
    -- Exports of the real author's functions (e): drop every name the author
    -- store holds that was not a global before this test.
    if author then
        for k in pairs(author) do
            if saved_globals[k] == nil and type(k) == "string" then
                rawset(_G, k, nil)
            end
        end
    end
end

local function fresh_engine_mode()
    _G.EngineMode = nil
    dofile(ENGINE_MODE_PATH)
    return _G.EngineMode
end

-- A JSON stand-in that really round-trips: encode hands back a token, decode
-- maps the token back to the very table. Strings registered with `known`
-- decode to a fixed table (a legacy save shape); anything else is garbage and
-- decodes the way TTS's does on bad input: it throws.
local function install_token_json()
    local store = {}
    local n = 0
    local known = {}
    _G.JSON = {
        encode = function(v)
            n = n + 1
            local tok = "<json#" .. n .. ">"
            store[tok] = v
            return tok
        end,
        decode = function(s)
            if store[s] ~= nil then
                return store[s]
            end
            if known[s] ~= nil then
                return known[s]
            end
            error("JSON.decode: not JSON: " .. tostring(s))
        end,
    }
    return known
end

-- A recording UI_Engine: only the vs-bot panel write matters here.
local function install_ui_engine(calls)
    _G.UI_Engine = {
        set_vs_bot_menu = function(on)
            calls[#calls + 1] = "vs_bot=" .. tostring(on)
        end,
        set_engine_switch = function(on)
            calls[#calls + 1] = "switch=" .. tostring(on)
        end,
    }
end

describe("S95 EngineMode", function()
    local EM
    local calls

    before_each(function()
        snapshot_globals()
        calls = {}
        install_ui_engine(calls)
        _G.printToAll = function() end
        _G.State, _G.Bridge, _G.ModIntegrity = nil, nil, nil
        EM = fresh_engine_mode()
    end)

    after_each(function()
        restore_globals(EM and EM.author)
    end)

    -- =====================================================================
    describe("(a) the author proxy env", function()
        it("keeps author writes out of _G, and the proxy itself empty", function()
            local env = EM.author_env()
            env.currentRound = 3
            env.authorOnlyHelper = function() end
            assert.is_nil(rawget(_G, "currentRound"))
            assert.is_nil(rawget(_G, "authorOnlyHelper"))
            assert.are.equal(3, EM.author.currentRound)
            assert.is_nil(next(env), "the proxy must stay empty so every write reaches __newindex")
            -- A second write to the same key still goes through the store.
            env.currentRound = 4
            assert.are.equal(4, EM.author.currentRound)
            assert.is_nil(rawget(_G, "currentRound"))
        end)

        it("mirrors MIRROR keys (dialogBoxVersion) to _G, including a write of nil", function()
            local env = EM.author_env()
            env.dialogBoxVersion = "intro"
            assert.are.equal("intro", rawget(_G, "dialogBoxVersion"))
            assert.are.equal("intro", EM.author.dialogBoxVersion)
            env.dialogBoxVersion = nil
            assert.is_nil(rawget(_G, "dialogBoxVersion"))
        end)

        it("reads the author's own store first, then falls through to _G", function()
            local env = EM.author_env()
            assert.are.equal(_G.UI, env.UI, "TTS APIs resolve through _G")
            _G.sharedName = "engine"
            assert.are.equal("engine", env.sharedName)
            env.sharedName = "author"
            assert.are.equal("author", env.sharedName)
            assert.are.equal("engine", rawget(_G, "sharedName"))
        end)

        it("a function defined under local _ENV resolves its free names through the proxy", function()
            local env = EM.author_env()
            local chunk = assert(load("function readRound() return currentRound end currentRound = 7", "t", "t", env))
            chunk()
            assert.are.equal(7, EM.author.readRound())
            assert.is_nil(rawget(_G, "readRound"))
        end)
    end)

    -- =====================================================================
    describe("(b) install() routing", function()
        local hits

        -- Fake engine globals and a fake author store, one function per name,
        -- each recording "<side>:<name>" so a test can see who ran.
        local function arrange(names_engine, names_author)
            hits = {}
            for _, n in ipairs(names_engine) do
                _G[n] = function(...)
                    hits[#hits + 1] = "engine:" .. n
                    return "engine:" .. n, ...
                end
            end
            local env = EM.author_env()
            for _, n in ipairs(names_author) do
                env[n] = function(...)
                    hits[#hits + 1] = "author:" .. n
                    return "author:" .. n, ...
                end
            end
        end

        it("captures the engine's functions BEFORE rebinding _G", function()
            arrange({ "setupVeteran", "onChat" }, { "setupVeteran" })
            local engine_fn = _G.setupVeteran
            EM.install()
            assert.are.equal(engine_fn, EM.engine.setupVeteran)
            assert.are_not.equal(engine_fn, _G.setupVeteran, "_G now holds the dispatcher")
            assert.is_function(EM.engine.onChat)
        end)

        it("a second install() keeps the first capture rather than capturing a dispatcher", function()
            arrange({ "setupVeteran" }, { "setupVeteran" })
            local engine_fn = _G.setupVeteran
            EM.install()
            EM.install()
            assert.are.equal(engine_fn, EM.engine.setupVeteran)
        end)

        it("enabled -> engine, else author: setupVeteran, spawners, play-again trio, onObjectEnterZone", function()
            local names = {
                "setupVeteran",
                "showDeckSpawner",
                "showNewDeckSpawner",
                "playAgain",
                "confirmPlayAgain",
                "cancelPlayAgain",
                "onObjectEnterZone",
            }
            arrange(names, names)
            EM.install()
            for _, n in ipairs(names) do
                EM.enabled = false
                hits = {}
                local r = _G[n]("p")
                assert.are.same({ "author:" .. n }, hits, n .. " disabled")
                assert.are.equal("author:" .. n, r, n .. " passes the return value through")
                EM.enabled = true
                hits = {}
                _G[n]("p")
                assert.are.same({ "engine:" .. n }, hits, n .. " enabled")
            end
        end)

        it("endRound has only the author's side, so it gets the author's either way", function()
            arrange({}, { "endRound" })
            EM.install()
            EM.enabled = true
            _G.endRound()
            EM.enabled = false
            _G.endRound()
            assert.are.same({ "author:endRound", "author:endRound" }, hits)
        end)

        it("author always: splash, tooltip, learn, dialog boxes, the precon dropdown", function()
            local names = {
                "hideSplash",
                "hideTooltip",
                "learnRules",
                "learnTTS",
                "nextDialogBox",
                "skipDialogBox",
                "onPreconSelection",
            }
            arrange(names, names)
            EM.install()
            for _, n in ipairs(names) do
                for _, on in ipairs({ true, false }) do
                    EM.enabled = on
                    hits = {}
                    _G[n]()
                    assert.are.same({ "author:" .. n }, hits, n .. " enabled=" .. tostring(on))
                    assert.are.equal(on, EM.enabled, n .. " leaves the switch alone")
                end
            end
        end)

        it("engine-only events run the engine's when enabled and are no-ops when disabled", function()
            local names = {
                "onChat",
                "onObjectPickUp",
                "onObjectDrop",
                "onObjectRandomize",
                "onObjectNumberTyped", -- S193 review R-S2: F1's die-number door
                "onPlayerChangeColor",
                "onPlayerDisconnect",
            }
            arrange(names, {})
            EM.install()
            for _, n in ipairs(names) do
                EM.enabled = false
                hits = {}
                assert.is_nil(_G[n]("x"), n .. " returns nothing when disabled")
                assert.are.same({}, hits, n .. " disabled")
                EM.enabled = true
                _G[n]("x")
                assert.are.same({ "engine:" .. n }, hits, n .. " enabled")
            end
        end)

        it("onChat passes the engine's false (suppress the line) back to TTS", function()
            hits = {}
            _G.onChat = function()
                return false
            end
            EM.install()
            EM.enabled = true
            assert.is_false(_G.onChat("!x", {}))
        end)

        it("author-only events run the author's only when disabled", function()
            local names = { "onObjectLeaveZone", "onUpdate" }
            arrange({}, names)
            EM.install()
            for _, n in ipairs(names) do
                EM.enabled = false
                hits = {}
                _G[n]()
                assert.are.same({ "author:" .. n }, hits, n .. " disabled")
                EM.enabled = true
                hits = {}
                _G[n]()
                assert.are.same({}, hits, n .. " enabled")
            end
        end)

        it("onPlayerConnect runs the author's always, the engine's only when enabled (F2)", function()
            arrange({ "onPlayerConnect" }, { "onPlayerConnect" })
            EM.install()
            EM.enabled = true
            hits = {}
            _G.onPlayerConnect({})
            assert.are.same({ "author:onPlayerConnect", "engine:onPlayerConnect" }, hits)
            EM.enabled = false
            hits = {}
            _G.onPlayerConnect({})
            assert.are.same({ "author:onPlayerConnect" }, hits)
        end)

        it("closeMainMenuMenu and cancelSoloPlay run the author's, then the engine's vs-bot half", function()
            arrange({ "closeMainMenuMenu", "cancelSoloPlay" }, { "closeMainMenuMenu", "cancelSoloPlay" })
            EM.install()
            for _, on in ipairs({ true, false }) do
                EM.enabled = on
                hits = {}
                _G.closeMainMenuMenu()
                _G.cancelSoloPlay()
                assert.are.same({
                    "author:closeMainMenuMenu",
                    "engine:closeMainMenuMenu",
                    "author:cancelSoloPlay",
                    "engine:cancelSoloPlay",
                }, hits)
            end
        end)

        it("a name with only one side defined gets that side", function()
            arrange({ "showDeckSpawner" }, { "hideSplash" })
            EM.install()
            EM.enabled = false
            _G.showDeckSpawner()
            EM.enabled = true
            _G.hideSplash()
            assert.are.same({ "engine:showDeckSpawner", "author:hideSplash" }, hits)
        end)

        it("a route with neither side defined is left unbound", function()
            _G.onUpdate = nil
            arrange({}, {})
            EM.install()
            assert.is_nil(rawget(_G, "onUpdate"))
        end)

        it("exports every other author function to _G under its own name", function()
            arrange({}, { "authorOnlyHelper" })
            EM.install()
            assert.is_function(_G.authorOnlyHelper)
            EM.enabled = true
            _G.authorOnlyHelper("a")
            assert.are.same({ "author:authorOnlyHelper" }, hits, "an export ignores the switch")
        end)

        it("an unmeasured collision is routed enabled -> engine, else author, and recorded", function()
            arrange({ "sharedName" }, { "sharedName" })
            EM.install()
            EM.enabled = false
            _G.sharedName()
            EM.enabled = true
            _G.sharedName()
            assert.are.same({ "author:sharedName", "engine:sharedName" }, hits)
            assert.are.same({ "sharedName" }, EM.collisions)
        end)

        it("author data that is not a function is never exported", function()
            local env = EM.author_env()
            env.currentRound = 1
            EM.install()
            assert.is_nil(rawget(_G, "currentRound"))
        end)
    end)

    -- =====================================================================
    describe("(c) a non-Clash mode turns the engine off first (R-5)", function()
        local MODE_BUTTONS = {
            "confirmSoloPlay",
            "preconSelection",
            "setupPrecon",
            "setupAllegiance",
            "setupNemesis",
            "setupDominion",
        }

        for _, n in ipairs(MODE_BUTTONS) do
            it(n .. " sets enabled = false, hides the vs-bot panel, then runs the author's", function()
                local seen_enabled = "unset"
                local env = EM.author_env()
                env[n] = function()
                    seen_enabled = EM.enabled
                    calls[#calls + 1] = "author:" .. n
                end
                EM.install()
                EM.set_enabled(true)
                assert.is_true(_G.engineEnabled)
                for k in pairs(calls) do
                    calls[k] = nil
                end
                _G[n]()
                assert.is_false(EM.enabled)
                assert.is_false(seen_enabled, "the switch is off BEFORE the author's handler runs")
                assert.is_false(_G.engineEnabled, "the engineEnabled mirror follows")
                assert.are.same({ "switch=false", "vs_bot=false", "author:" .. n }, calls)
            end)
        end

        -- S95 review F4: the Intro button with one player seated only opens
        -- the author's solo-play confirm; the switch goes off at its confirm.
        describe("setupIntroCheck (F4)", function()
            local order

            before_each(function()
                order = {}
                local env = EM.author_env()
                for _, n in ipairs({ "setupIntroCheck", "confirmSoloPlay", "cancelSoloPlay" }) do
                    env[n] = function()
                        order[#order + 1] = n .. ":" .. tostring(EM.enabled)
                    end
                end
                EM.install()
                EM.set_enabled(true)
            end)

            it("both seated: the author starts the intro at once, so the switch is off first", function()
                install_players({ Red = true, Blue = true })
                _G.setupIntroCheck()
                assert.is_false(EM.enabled)
                assert.are.same({ "setupIntroCheck:false" }, order)
            end)

            it("one seated: the switch stays on through the confirm; Cancel leaves it on", function()
                install_players({ Red = true })
                for k in pairs(calls) do
                    calls[k] = nil
                end
                _G.setupIntroCheck()
                assert.is_true(EM.enabled, "the solo-play confirm is not a mode start")
                assert.are.same({ "vs_bot=false" }, calls, "the vs-bot panel still hides under the confirm")
                _G.cancelSoloPlay()
                assert.is_true(EM.enabled)
                assert.are.same({ "setupIntroCheck:true", "cancelSoloPlay:true" }, order)
            end)

            it("one seated, then Confirm: the switch goes off before the intro starts", function()
                install_players({ Red = true })
                _G.setupIntroCheck()
                _G.confirmSoloPlay()
                assert.is_false(EM.enabled)
                assert.are.same({ "setupIntroCheck:true", "confirmSoloPlay:false" }, order)
            end)
        end)

        it("setupVeteran (Clash) does NOT turn the engine off", function()
            local env = EM.author_env()
            env.setupVeteran = function() end
            _G.setupVeteran = function() end
            EM.install()
            EM.set_enabled(true)
            _G.setupVeteran()
            assert.is_true(EM.enabled)
        end)

        it("the vs-bot buttons turn the engine ON, then run the engine's", function()
            local seen = {}
            for _, n in ipairs({ "setupVsBot", "setupVsBotEasy", "setupVsBotHard" }) do
                _G[n] = function()
                    seen[#seen + 1] = n .. "=" .. tostring(EM.enabled)
                end
            end
            EM.install()
            for _, n in ipairs({ "setupVsBot", "setupVsBotEasy", "setupVsBotHard" }) do
                EM.set_enabled(false)
                _G[n]()
            end
            assert.are.same({ "setupVsBot=true", "setupVsBotEasy=true", "setupVsBotHard=true" }, seen)
        end)
    end)

    -- =====================================================================
    describe("the switch panel follows the author's menu (engine off)", function()
        before_each(function()
            EM.author_env().setupVeteran = function() end
            EM.author.confirmPlayAgain = function() end
            _G.setupVeteran = function() end
            _G.confirmPlayAgain = function() end
            EM.install()
        end)

        it("a hand-played Clash start hides the switch panel", function()
            EM.enabled = false
            calls = {}
            install_ui_engine(calls)
            _G.setupVeteran()
            assert.are.same({ "vs_bot=false" }, calls)
        end)

        it("the author's play-again brings the panel back, repainted (no Wait: at once)", function()
            _G.Wait = nil
            EM.enabled = false
            calls = {}
            install_ui_engine(calls)
            _G.confirmPlayAgain()
            assert.are.same({ "vs_bot=true", "switch=false" }, calls)
        end)

        it("with Wait present, the panel waits out the author's loading bar", function()
            local queued, frames = nil, nil
            _G.Wait = {
                frames = function(fn, n)
                    queued, frames = fn, n
                end,
            }
            EM.enabled = false
            calls = {}
            install_ui_engine(calls)
            _G.confirmPlayAgain()
            assert.are.same({ "vs_bot=false" }, calls, "hidden while the loading bar runs")
            assert.are.equal(EM.AUTHOR_LOADING_FRAMES, frames)
            assert.is_true(frames >= 105, "100 bar frames + 5 before the author hides it")
            queued()
            assert.are.same({ "vs_bot=false", "vs_bot=true", "switch=false" }, calls)
        end)

        it("an engine Clash start leaves the panel to the engine", function()
            EM.enabled = true
            calls = {}
            install_ui_engine(calls)
            _G.setupVeteran()
            assert.are.same({}, calls)
        end)
    end)

    describe("(d) combined onSave / onLoad", function()
        local known
        local log

        before_each(function()
            known = install_token_json()
            log = {}
            _G.onLoad = function(s)
                log[#log + 1] = { side = "engine", data = s, enabled = EM.enabled }
            end
            _G.onSave = function()
                return "ENGINE-STATE"
            end
            local env = EM.author_env()
            env.onLoad = function(s)
                log[#log + 1] = { side = "author", data = s, enabled = EM.enabled }
            end
            env.onSave = function()
                return "AUTHOR-STATE"
            end
            EM.install()
        end)

        it("defaults to ON before any load (owner, 2026-12-03; it was off)", function()
            assert.is_true(EM.DEFAULT_ENABLED)
            assert.is_true(EM.enabled)
        end)

        it("onSave writes both flags, the author's string, and the engine's only when enabled", function()
            EM.enabled = false
            local d = JSON.decode(_G.onSave())
            assert.are.same({ enabled = false }, d.engine_mode)
            assert.are.equal("AUTHOR-STATE", d.author)
            assert.is_nil(d.engine)

            EM.enabled = true
            d = JSON.decode(_G.onSave())
            assert.are.same({ enabled = true }, d.engine_mode)
            assert.are.equal("AUTHOR-STATE", d.author)
            assert.are.equal("ENGINE-STATE", d.engine)
        end)

        for _, on in ipairs({ true, false }) do
            it("round-trips with enabled = " .. tostring(on) .. ", engine first, then author", function()
                EM.enabled = on
                local saved = _G.onSave()
                EM.enabled = not on
                _G.engineEnabled = nil
                _G.onLoad(saved)
                assert.are.equal(on, EM.enabled)
                assert.are.equal(on, _G.engineEnabled, "refresh_ui set the engineEnabled mirror")
                assert.are.equal(2, #log)
                assert.are.equal("engine", log[1].side)
                assert.are.equal(on and "ENGINE-STATE" or "", log[1].data)
                assert.are.equal(on, log[1].enabled, "the flag is set BEFORE the engine's onLoad runs")
                assert.are.equal("author", log[2].side)
                assert.are.equal("AUTHOR-STATE", log[2].data)
            end)
        end

        it('"" loads with the default (on), both sides get ""', function()
            EM.enabled = false
            _G.onLoad("")
            assert.is_true(EM.enabled)
            assert.are.same({ "", "" }, { log[1].data, log[2].data })
        end)

        it('nil loads with the default (on), both sides get ""', function()
            EM.enabled = false
            _G.onLoad(nil)
            assert.is_true(EM.enabled)
            assert.are.same({ "", "" }, { log[1].data, log[2].data })
        end)

        it('garbage (decode throws) loads with the default (on), both sides get ""', function()
            EM.enabled = false
            _G.onLoad("{not json")
            assert.is_true(EM.enabled)
            assert.are.same({ "", "" }, { log[1].data, log[2].data })
        end)

        it("a hand-played game saved with the menu closed keeps the switch panel closed", function()
            local official = '{"saved_main_menu":"false"}'
            known[official] = { saved_main_menu = "false" }
            calls = {}
            install_ui_engine(calls)
            _G.onLoad(official)
            assert.is_false(EM.enabled)
            -- painted in onLoad and again once the XML is in (the mock runs the wait at once)
            assert.are.same({ "vs_bot=false", "switch=false", "switch=false" }, calls)
        end)

        it("an ENGINE game saved with the menu closed (before Start the Game) hides the panel too (F5)", function()
            local combined = "combined-on-menu-closed"
            local author = '{"saved_main_menu":"false"}'
            known[combined] = { engine_mode = { enabled = true }, engine = "", author = author }
            known[author] = { saved_main_menu = "false" }
            calls = {}
            install_ui_engine(calls)
            _G.onLoad(combined)
            assert.is_true(EM.enabled)
            assert.are.same({ "vs_bot=false", "switch=true", "switch=true" }, calls)
        end)

        it("the official mod's own state (menu open) leaves the switch panel alone, switch on", function()
            local official = '{"saved_main_menu":"true"}'
            known[official] = { saved_main_menu = "true" }
            calls = {}
            install_ui_engine(calls)
            _G.onLoad(official)
            assert.is_true(EM.enabled)
            assert.are.same({ "switch=true", "switch=true" }, calls)
        end)

        it("paints the switch again once the engine's XML is in (a load-time write is lost)", function()
            -- Live, 2026-12-03: a fresh table loaded with the engine ON and the menu
            -- still read "Rules engine: OFF" with no bot buttons. The engine installs
            -- its XML with UI.setXml during onLoad and TTS applies it frames later,
            -- so the paint made inside onLoad was overwritten by the declared state.
            local official = '{"saved_main_menu":"true"}'
            known[official] = { saved_main_menu = "true" }
            calls = {}
            install_ui_engine(calls)
            local queued, frames = {}, {}
            local saved_wait = rawget(_G, "Wait")
            _G.Wait = {
                frames = function(fn, n)
                    queued[#queued + 1] = fn
                    frames[#frames + 1] = n
                end,
            }
            _G.onLoad(official)
            assert.are.same({ "switch=true" }, calls)
            assert.are.equal(1, #queued, "one repaint is scheduled")
            assert.is_true(frames[1] >= 10, "late enough for the XML to be applied")
            EM.enabled = false -- whatever the switch says by then is what gets painted
            queued[1]()
            _G.Wait = saved_wait
            assert.are.same({ "switch=true", "switch=false" }, calls)
        end)

        it("a decode that is not a table loads with the default (on)", function()
            known["42"] = 42
            EM.enabled = false
            _G.onLoad("42")
            assert.is_true(EM.enabled)
            assert.are.same({ "", "" }, { log[1].data, log[2].data })
        end)

        it("a legacy pre-S95 ENGINE save (round / current_phase) loads enabled, whole string to the engine", function()
            local legacy = '{"round":3,"current_phase":"action"}'
            known[legacy] = { round = 3, current_phase = "action" }
            _G.onLoad(legacy)
            assert.is_true(EM.enabled)
            assert.are.equal(legacy, log[1].data)
            assert.are.equal("", log[2].data)
        end)

        it("the AUTHOR state with its menu OPEN (the release as built) loads ON, whole string to the author", function()
            local official = '{"saved_main_menu":"True","saved_current_round":1}'
            known[official] = { saved_main_menu = "True", saved_current_round = 1, saved_tooltip_window = "False" }
            EM.enabled = false
            _G.onLoad(official)
            assert.is_true(EM.enabled)
            assert.are.equal("", log[1].data)
            assert.are.equal(official, log[2].data)
        end)

        it("the AUTHOR state with its menu CLOSED (a hand-played game in progress) loads disabled", function()
            local official = '{"saved_main_menu":"False","saved_current_round":3}'
            known[official] = { saved_main_menu = "False", saved_current_round = 3 }
            EM.enabled = true
            _G.onLoad(official)
            assert.is_false(EM.enabled)
            assert.are.equal("", log[1].data)
            assert.are.equal(official, log[2].data)
        end)

        it("the author check runs before the engine check (detection order)", function()
            local odd = "odd"
            -- menu closed: the author branch answers "disabled", the engine branch would answer "enabled"
            known[odd] = { saved_main_menu = "False", round = 2 }
            _G.onLoad(odd)
            assert.is_false(EM.enabled)
            assert.are.equal(odd, log[2].data)
        end)

        it("an engine onLoad that throws does not stop the author's onLoad", function()
            EM.engine.onLoad = function()
                error("boom")
            end
            local printed = {}
            _G.printToAll = function(m)
                printed[#printed + 1] = m
            end
            _G.onLoad("")
            assert.are.equal(1, #log)
            assert.are.equal("author", log[1].side)
            assert.are.equal(1, #printed)
            assert.truthy(printed[1]:find("boom", 1, true))
        end)
    end)

    -- =====================================================================
    describe("set_enabled / refresh_ui", function()
        it("sets the flag and the engineEnabled mirror", function()
            EM.set_enabled(true)
            assert.is_true(EM.enabled)
            assert.is_true(_G.engineEnabled)
            EM.set_enabled(false)
            assert.is_false(EM.enabled)
            assert.is_false(_G.engineEnabled)
        end)

        it("paints the menu switch with the new state", function()
            EM.set_enabled(true)
            assert.are.equal("switch=true", calls[#calls])
            EM.set_enabled(false)
            assert.are.equal("switch=false", calls[#calls])
        end)

        it("coerces a non-boolean to a boolean", function()
            EM.set_enabled(1)
            assert.is_true(EM.enabled)
            EM.set_enabled(nil)
            assert.is_false(EM.enabled)
        end)

        it("off -> on refreshes the hot-seat map and checks the mod once per session (F2, F13)", function()
            local refreshes, checks = 0, 0
            _G.Bridge = {
                refresh_hot_seat = function()
                    refreshes = refreshes + 1
                end,
            }
            _G.ModIntegrity = {
                check_all = function()
                    checks = checks + 1
                end,
            }
            EM.enabled = false
            EM.set_enabled(true)
            assert.are.equal(1, refreshes)
            assert.are.equal(1, checks)
            EM.set_enabled(true)
            assert.are.equal(1, refreshes, "on -> on is not a switch-on")
            EM.set_enabled(false)
            assert.are.equal(1, refreshes, "on -> off refreshes nothing")
            EM.set_enabled(true)
            assert.are.equal(2, refreshes)
            assert.are.equal(1, checks, "the mod check runs once per session")
        end)

        it("a release build runs no mod check on a switch-on (2026-12-07)", function()
            local checks = 0
            _G.ModIntegrity = {
                check_all = function()
                    checks = checks + 1
                end,
            }
            rawset(_G, "MALEDICTION_RELEASE", true)
            EM.enabled = false
            local ok, err = pcall(EM.set_enabled, true)
            rawset(_G, "MALEDICTION_RELEASE", nil)
            assert.is_true(ok, tostring(err))
            assert.are.equal(0, checks)
        end)

        it("an onLoad that already checked the mod (engine on) leaves the switch-on check out", function()
            local checks = 0
            _G.ModIntegrity = {
                check_all = function()
                    checks = checks + 1
                end,
            }
            EM.integrity_checked = true
            EM.set_enabled(true)
            assert.are.equal(0, checks)
        end)
    end)

    -- =====================================================================
    describe("the bot seat stays the bot's (F6)", function()
        local said

        before_each(function()
            said = {}
            _G.printToAll = function(m)
                said[#said + 1] = m
            end
            install_token_json()
            EM.author_env().onLoad = function()
                -- The author's seating: a White host is moved to the empty Blue.
                for _, p in ipairs(Player.getPlayers()) do
                    if p.color == "White" then
                        p.changeColor("Blue")
                    end
                end
            end
            EM.author.onPlayerConnect = EM.author.onLoad
            _G.onLoad = function() end
            _G.onPlayerConnect = function() end
            EM.install()
        end)

        it("engine on with a bot Blue: a human the author seats at Blue goes to Grey, one line", function()
            install_bot_state(true)
            local moves = install_players({ Red = false }, { "White" })
            local saved = JSON.encode({ engine_mode = { enabled = true }, engine = "", author = "" })
            _G.onLoad(saved)
            assert.are.same({ "White->Blue", "Blue->Grey" }, moves)
            assert.are.same({ EM.UNSEAT_CHAT }, said)
        end)

        it("a second human joining a bot game is moved off the bot's seat too", function()
            install_bot_state(true)
            local moves = install_players({}, { "Red", "White" })
            EM.enabled = true
            _G.onPlayerConnect({})
            assert.are.same({ "White->Blue", "Blue->Grey" }, moves)
            assert.are.equal(1, #said)
        end)

        it("no bot seat, or the engine off: the author's seating stands", function()
            install_bot_state(false)
            local moves = install_players({}, { "White" })
            EM.enabled = true
            _G.onPlayerConnect({})
            assert.are.same({ "White->Blue" }, moves)
            install_bot_state(true)
            moves = install_players({}, { "White" })
            EM.enabled = false
            _G.onPlayerConnect({})
            assert.are.same({ "White->Blue" }, moves)
            assert.are.same({}, said)
        end)
    end)

    -- =====================================================================
    describe("export_author() right after the author block (F7)", function()
        it("binds author-only and routed names before any engine module loads", function()
            local env = EM.author_env()
            local ran = {}
            for _, n in ipairs({ "authorOnlyHelper", "setupVeteran", "hideSplash" }) do
                env[n] = function()
                    ran[#ran + 1] = n
                end
            end
            env.onLoad = function()
                ran[#ran + 1] = "onLoad"
            end
            env.onSave = function()
                return "A"
            end
            _G.onLoad, _G.onSave, _G.setupVeteran, _G.hideSplash = nil, nil, nil, nil
            install_token_json()
            EM.export_author()
            -- The engine never loaded (no install()): the official mod still works.
            _G.authorOnlyHelper()
            _G.setupVeteran()
            _G.hideSplash()
            _G.onLoad("")
            assert.are.same({ "authorOnlyHelper", "setupVeteran", "hideSplash", "onLoad" }, ran)
            assert.are.equal("A", JSON.decode(_G.onSave()).author)
        end)

        it("an engine module defined after it is captured by install(), and routed", function()
            local env = EM.author_env()
            env.setupVeteran = function()
                return "author"
            end
            _G.setupVeteran = nil
            EM.export_author()
            local engine_fn = function()
                return "engine"
            end
            _G.setupVeteran = engine_fn -- what setup_compat.lua does later in the build
            EM.install()
            assert.are.equal(engine_fn, EM.engine.setupVeteran)
            assert.are.same({}, EM.collisions)
            EM.enabled = true
            assert.are.equal("engine", _G.setupVeteran())
            EM.enabled = false
            assert.are.equal("author", _G.setupVeteran())
        end)

        it("an engine module that redefines an exported author-only name is a recorded collision", function()
            EM.author_env().sharedName = function()
                return "author"
            end
            EM.export_author()
            _G.sharedName = function()
                return "engine"
            end
            EM.install()
            assert.are.same({ "sharedName" }, EM.collisions)
            EM.enabled = false -- the author's side answers while the switch is off
            assert.are.equal("author", _G.sharedName())
        end)

        it("a route the engine never defines keeps the early dispatcher and is not captured", function()
            EM.author_env().hideSplash = function() end
            _G.hideSplash = nil
            EM.export_author()
            local early = _G.hideSplash
            EM.export_author()
            EM.install()
            EM.install()
            assert.is_nil(EM.engine.hideSplash, "a dispatcher is never captured as the engine's")
            assert.is_function(early)
        end)
    end)

    -- =====================================================================
    describe("(e) the REAL author Global through the build's wrapper", function()
        local function load_real_author()
            local text = read_file(AUTHOR_PATH)
            local chunk = assert(load(BLOCK_HEAD .. text .. BLOCK_TAIL, "=global_script.lua", "t", _G))
            chunk()
        end

        it("defines into the store, not _G, and mirrors dialogBoxVersion", function()
            load_real_author()
            assert.is_function(EM.author.setupBasic)
            assert.is_function(EM.author.onSave)
            assert.is_nil(rawget(_G, "setupBasic"), "nothing exported before install()")
            assert.are.equal(0, EM.author.dialogBox)
            assert.are.same({}, EM.author.savedStates)
        end)

        it("install() exports the author-only names and routes the shared ones", function()
            _G.setupVeteran = function()
                return "engine"
            end
            load_real_author()
            local real = EM.author.setupVeteran
            assert.are.equal(
                "=global_script.lua",
                debug.getinfo(real, "S").source,
                "the store holds the file's function"
            )
            EM.install()

            assert.is_function(_G.setupBasic)
            for i = 1, 4 do
                assert.is_function(_G["chooseDeploymentZone_" .. i], "createButton click_function " .. i)
                assert.is_function(_G["chooseDeploymentZoneMulti_" .. i])
            end
            assert.is_function(_G.saveMiniState)
            assert.are.same({}, EM.collisions, "no collision beyond the measured list")

            -- Disabled setupVeteran reaches the author's function. Spy on the
            -- store entry rather than run the body (it drives TTS objects);
            -- the dispatcher looks the store up at call time.
            local reached = 0
            EM.author.setupVeteran = function()
                reached = reached + 1
            end
            EM.enabled = false
            _G.setupVeteran()
            assert.are.equal(1, reached)
            EM.enabled = true
            assert.are.equal("engine", _G.setupVeteran())
            assert.are.equal(1, reached)
        end)

        it("every XmlUI onClick resolves after export_author() alone (an engine that failed to load)", function()
            load_real_author()
            EM.export_author()
            local xml = read_file("mod_extracts/xml_ui.xml")
            local n = 0
            for name in xml:gmatch('onClick="([%w_]+)"') do
                n = n + 1
                assert.is_function(rawget(_G, name), name)
            end
            assert.is_true(n >= 20, "only " .. n .. " onClick names found -- the scan broke")
        end)

        it("every XmlUI onClick in the mod's own XML resolves to a function in _G after install()", function()
            load_real_author()
            EM.install()
            local xml = read_file("mod_extracts/xml_ui.xml")
            local n = 0
            for name in xml:gmatch('onClick="([%w_]+)"') do
                n = n + 1
                assert.is_function(rawget(_G, name), name)
            end
            assert.is_true(n >= 20, "only " .. n .. " onClick names found -- the scan broke")
        end)
    end)

    -- =====================================================================
    describe("(f) scripts/build_lua.py carries the author text verbatim", function()
        local out_path
        local built

        local function crlf(s)
            return (s:gsub("\r\n", "\n"):gsub("\n", "\r\n"))
        end

        setup(function()
            local tmp = os.getenv("TEMP") or os.getenv("TMPDIR") or "/tmp"
            out_path = tmp .. "/s95_build_" .. tostring(os.time()) .. "_" .. tostring(math.random(1e6)) .. ".lua"
            local cmd = 'python scripts/build_lua.py --out "' .. out_path .. '" 2>&1'
            local p = assert(io.popen(cmd))
            local msg = p:read("*a")
            p:close()
            local f = io.open(out_path, "rb")
            assert(f, "build_lua.py --out wrote nothing: " .. msg)
            built = f:read("*a")
            f:close()
            os.remove(out_path)
        end)

        it("contains the wrapped author text byte-identical (line endings normalised to CRLF)", function()
            local author = read_file(AUTHOR_PATH)
            local block = crlf(BLOCK_HEAD .. author .. BLOCK_TAIL)
            assert.truthy(built:find(block, 1, true), "the wrapped author block is not in the build verbatim")
        end)

        it("places the author block right after engine_mode.lua, and ends with EngineMode.install()", function()
            local em_at = built:find("-- ===== engine_mode.lua =====", 1, true)
            local author_at = built:find("-- ===== author Global", 1, true)
            local config_at = built:find("-- ===== config.lua =====", 1, true)
            assert.truthy(em_at and author_at and config_at)
            assert.is_true(em_at < author_at and author_at < config_at)
            assert.truthy(built:match("EngineMode%.install%(%)%s*$"), "install() must be the last statement")
        end)

        it("calls EngineMode.export_author() right after the author block, before any engine module (F7)", function()
            local author_at = built:find("-- ===== author Global", 1, true)
            local export_at =
                built:find("-- ===== EngineMode.export_author =====\r\nEngineMode.export_author()", 1, true)
            local config_at = built:find("-- ===== config.lua =====", 1, true)
            assert.truthy(export_at, "no export_author() section")
            assert.is_true(author_at < export_at and export_at < config_at)
            -- Nothing but blank lines between the author block's closing `end` and the marker.
            assert.truthy(built:sub(author_at, export_at - 1):match("\r\nend%s*$"))
        end)

        it("the author block compiles as emitted", function()
            local s = built:find("-- ===== author Global", 1, true)
            local e = built:find("-- ===== config.lua =====", s, true)
            local block = built:sub(s, e - 1)
            local fn, err = load(block, "=author_block", "t", {})
            assert.is_function(fn, tostring(err))
        end)
    end)
end)
