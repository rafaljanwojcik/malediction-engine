-- S95 (Stage 3 release, Stage B): the "Rules engine" switch and the "About the
-- engine" panel on the engine's main-menu panel (`engineVsBotMenu`).
--
-- Rulings R-3 (the switch defaults to OFF) and R-5 / R-6 (phase_3g.md). The
-- switch flips `EngineMode.enabled` through `EngineMode.set_enabled`; this file
-- never loads lua/engine_mode.lua (Stage A's module), it stubs it, so the
-- handlers are tested against the interface alone.
require("spec.tts_mock")
require("lua.config")
require("lua.state")
require("lua.events")
require("lua.ui")

local ON_TEXT = "Rules engine: ON"
local OFF_TEXT = "Rules engine: OFF"
local TOOLTIP = "OFF: the official mod, as always. ON: Clash runs on the rules engine, with bots."

local attrs, said, saved_mode

local function capture()
    attrs = {}
    said = {}
    _G.UI.setAttribute = function(id, attr, value)
        attrs[id .. "." .. attr] = value
    end
    _G.printToAll = function(msg)
        table.insert(said, msg)
    end
end

local function stub_mode(enabled)
    local mode = { enabled = enabled, calls = {} }
    function mode.set_enabled(on)
        table.insert(mode.calls, on)
        mode.enabled = on
    end
    _G.EngineMode = mode
    return mode
end

before_each(function()
    _tts_mock.snapshot()
    saved_mode = rawget(_G, "EngineMode")
    State.init()
    capture()
end)

after_each(function()
    _G.EngineMode = saved_mode
    _tts_mock.restore()
end)

-- The panel the S81 / S87 specs read, cut at its own closing tag. The new
-- vs-bot block is a layout, not a Panel, so the first "</Panel>" still closes
-- engineVsBotMenu.
local function panel_xml(id)
    local xml = UI_Engine.get_xml()
    local at = xml:find('<Panel id="' .. id .. '"', 1, true)
    assert.is_truthy(at, id .. " is declared")
    return xml:sub(at, xml:find("</Panel>", at, true) + #"</Panel>" - 1)
end

local function element(xml, id)
    local at = xml:find('id="' .. id .. '"', 1, true)
    assert.is_truthy(at, id .. " is declared")
    local stop = xml:find(">", at, true)
    return xml:sub(at, stop)
end

local function top_edge(height, offset)
    return offset + height / 2
end

-- =========================================================================
describe("S95 engine switch: UI_Engine.set_engine_switch", function()
    it("ON paints the switch gold, shows the vs-bot block and grows the panel", function()
        UI_Engine.set_engine_switch(true)
        assert.are.equal(ON_TEXT, attrs["engineSwitchBtn.text"])
        assert.are.equal("true", attrs["engineVsBotBlock.active"])
        local h = tonumber(attrs["engineVsBotMenu.height"])
        local y = tonumber(attrs["engineVsBotMenu.offsetXY"]:match("^0 (%-?%d+)$"))
        assert.are.equal(214, h) -- the Hard note under the levels (was 190)
        assert.are.equal(-179, top_edge(h, y))
        assert.are.equal("Black", attrs["engineSwitchBtn.textColor"])
        assert.is_truthy(attrs["engineSwitchBtn.colors"]:find("^#C9A23A"))
    end)

    it("OFF paints the switch muted, hides the vs-bot block and shrinks the panel", function()
        UI_Engine.set_engine_switch(false)
        assert.are.equal(OFF_TEXT, attrs["engineSwitchBtn.text"])
        assert.are.equal("false", attrs["engineVsBotBlock.active"])
        local h = tonumber(attrs["engineVsBotMenu.height"])
        local y = tonumber(attrs["engineVsBotMenu.offsetXY"]:match("^0 (%-?%d+)$"))
        assert.are.equal(48, h)
        assert.are.equal(-179, top_edge(h, y))
        assert.are_not.equal("Black", attrs["engineSwitchBtn.textColor"])
        assert.is_nil(attrs["engineSwitchBtn.colors"]:find("^#C9A23A"))
    end)

    it("anything but true reads as OFF", function()
        UI_Engine.set_engine_switch(nil)
        assert.are.equal(OFF_TEXT, attrs["engineSwitchBtn.text"])
        UI_Engine.set_engine_switch("true")
        assert.are.equal(OFF_TEXT, attrs["engineSwitchBtn.text"])
    end)

    it("is repeatable: ON, OFF, ON lands on the ON state", function()
        UI_Engine.set_engine_switch(true)
        UI_Engine.set_engine_switch(false)
        UI_Engine.set_engine_switch(true)
        assert.are.equal(ON_TEXT, attrs["engineSwitchBtn.text"])
        assert.are.equal("true", attrs["engineVsBotBlock.active"])
        assert.are.equal("214", attrs["engineVsBotMenu.height"])
    end)

    it("is safe before the panel exists: a throwing setAttribute, or no UI at all", function()
        _G.UI.setAttribute = function()
            error("no such element")
        end
        assert.has_no.errors(function()
            UI_Engine.set_engine_switch(true)
        end)
        local ui = _G.UI
        _G.UI = nil
        assert.has_no.errors(function()
            UI_Engine.set_engine_switch(false)
        end)
        _G.UI = ui
    end)

    it("the declared XML is the OFF state, with the same top edge", function()
        local panel = panel_xml("engineVsBotMenu")
        local h = tonumber(panel:match('^<Panel id="engineVsBotMenu"[^>]-height="(%d+)"'))
        local y = tonumber(panel:match('^<Panel id="engineVsBotMenu"[^>]-offsetXY="0 (%-?%d+)"'))
        assert.are.equal(48, h)
        assert.are.equal(-179, top_edge(h, y))
        assert.is_truthy(element(panel, "engineVsBotBlock"):find('active="false"', 1, true))
        assert.is_truthy(element(panel, "engineSwitchBtn"):find('text="' .. OFF_TEXT .. '"', 1, true))
    end)
end)

-- =========================================================================
describe("S95 engine switch: onEngineSwitchToggle", function()
    it("is a global the XML onClick can find", function()
        assert.are.equal("function", type(_G.onEngineSwitchToggle))
        assert.are.equal("function", type(_G.onEngineAboutOpen))
        assert.are.equal("function", type(_G.onEngineAboutClose))
    end)

    it("OFF to ON flips the flag through EngineMode, repaints, and says so", function()
        local mode = stub_mode(false)
        _G.onEngineSwitchToggle({ color = "Red" })
        assert.are.same({ true }, mode.calls)
        assert.is_true(mode.enabled)
        assert.are.equal(ON_TEXT, attrs["engineSwitchBtn.text"])
        assert.are.equal(1, #said)
        assert.is_truthy(said[1]:find("^%[Engine%] Rules engine ON"))
    end)

    it("ON to OFF flips it back", function()
        local mode = stub_mode(true)
        _G.onEngineSwitchToggle({ color = "Red" })
        assert.are.same({ false }, mode.calls)
        assert.is_false(mode.enabled)
        assert.are.equal(OFF_TEXT, attrs["engineSwitchBtn.text"])
        assert.are.equal(1, #said)
        assert.is_truthy(said[1]:find("^%[Engine%] Rules engine OFF"))
    end)

    it("refuses once setup has started (State.setup_started)", function()
        local mode = stub_mode(false)
        State.current_phase = "setup"
        State.setup_started = true
        _G.onEngineSwitchToggle({ color = "Red" })
        assert.are.same({}, mode.calls)
        assert.is_false(mode.enabled)
        assert.is_nil(attrs["engineSwitchBtn.text"])
        assert.are.equal(1, #said)
        assert.is_truthy(said[1]:find("main menu", 1, true))
    end)

    it("refuses past the setup phase even with setup_started unset (a loaded game)", function()
        local mode = stub_mode(true)
        State.current_phase = "action"
        State.setup_started = false
        _G.onEngineSwitchToggle({ color = "Red" })
        assert.are.same({}, mode.calls)
        assert.is_true(mode.enabled)
        assert.are.equal(1, #said)
    end)

    it("at the fresh main menu (setup phase, not started) it is allowed", function()
        local mode = stub_mode(false)
        State.current_phase = "setup"
        State.setup_started = false
        _G.onEngineSwitchToggle(nil)
        assert.are.same({ true }, mode.calls)
    end)

    it("without EngineMode loaded it changes nothing and does not throw", function()
        _G.EngineMode = nil
        assert.has_no.errors(function()
            _G.onEngineSwitchToggle({ color = "Red" })
        end)
        assert.is_nil(attrs["engineSwitchBtn.text"])
        assert.are.equal(1, #said)
    end)
end)

-- =========================================================================
describe("S95 about panel", function()
    it("Open shows the panel with its text; Close hides it", function()
        _G.onEngineAboutOpen({ color = "Red" })
        assert.are.equal("true", attrs["engineAboutPanel.active"])
        assert.are.equal(UI_Engine.ABOUT_TEXT, attrs["engineAboutText.text"])
        _G.onEngineAboutClose({ color = "Red" })
        assert.are.equal("false", attrs["engineAboutPanel.active"])
    end)

    it("the text is short, plain and covers what the brief lists", function()
        local text = UI_Engine.ABOUT_TEXT
        local words = 0
        for _ in text:gmatch("%S+") do
            words = words + 1
        end
        -- 260: the S95 B2 mid-game "switch to manual play" sentence (owner request).
        assert.is_true(words >= 150 and words <= 260, words .. " words")
        assert.is_nil(text:find("[\128-\255]"))
        for _, needle in ipairs({
            "Clash",
            "official",
            "AP",
            "line of effect",
            "engagement",
            "dice",
            "swift",
            "terrain",
            "husks",
            "relics",
            "mastery",
            "hot seat",
            "Red and Blue",
            -- S156 (owner decision 7): Easy and Normal are bots; S279 (naming): Hard pairs Claude (the connector)
            "Easy and Normal start a game against a bot",
            "Hard pairs Claude, which plays Blue through the connector",
            "You play Red",
            "main menu",
            "Allegiance",
            "Nemesis",
            "Dominion",
            "Precon",
            "Intro",
        }) do
            assert.is_truthy(text:find(needle, 1, true), needle)
        end
    end)
end)

-- =========================================================================
-- A small well-formedness check: every tag closes, in order, and no comment
-- holds a double hyphen. build_lua.py runs the real parser at build time; this
-- keeps the same failure visible in busted.
local function check_well_formed(xml)
    local stack = {}
    local body = xml:gsub("<!%-%-(.-)%-%->", function(c)
        assert.is_nil(c:find("--", 1, true), "double hyphen in an XML comment")
        return ""
    end)
    for slash, name, rest in body:gmatch("<(/?)([%w_]+)([^>]*)>") do
        if slash == "/" then
            assert.are.equal(stack[#stack], name, "closing tag " .. name)
            table.remove(stack)
        elseif rest:sub(-1) ~= "/" then
            table.insert(stack, name)
        end
    end
    assert.are.equal(0, #stack, "unclosed: " .. table.concat(stack, ","))
end

describe("S95 XML", function()
    it("the whole engine XML stays well formed", function()
        check_well_formed(UI_Engine.get_xml())
    end)

    it("the well-formed check bites on an unclosed tag", function()
        assert.has.errors(function()
            check_well_formed('<Panel id="x"><Text text="a" /></Panel><Panel id="y">')
        end)
        assert.has.errors(function()
            check_well_formed("<!-- a -- b --><Panel></Panel>")
        end)
    end)

    it("declares the switch, the about button and the vs-bot block with their handlers", function()
        local panel = panel_xml("engineVsBotMenu")
        check_well_formed(panel)
        local switch = element(panel, "engineSwitchBtn")
        assert.is_truthy(switch:find('onClick="onEngineSwitchToggle"', 1, true))
        assert.is_truthy(switch:find('tooltip="' .. TOOLTIP .. '"', 1, true))
        local about = element(panel, "engineAboutBtn")
        assert.is_truthy(about:find('onClick="onEngineAboutOpen"', 1, true))
        assert.is_truthy(about:find('text="About"', 1, true))
        -- The vs-bot buttons live inside the block, after the switch row.
        local block_at = panel:find('id="engineVsBotBlock"', 1, true)
        local switch_at = panel:find('id="engineSwitchBtn"', 1, true)
        assert.is_true(switch_at < block_at)
        local inner = {
            "engineVsBotMenuTitle",
            "engineVsBotEasyBtn",
            "engineVsBotMenuBtn",
            "engineVsBotHardBtn",
            "engineTutorialBtn",
        }
        for _, id in ipairs(inner) do
            assert.is_true(panel:find('id="' .. id .. '"', 1, true) > block_at, id .. " is inside the block")
        end
    end)

    it("declares the about panel hidden, centred, with a scroll body and a Close button", function()
        local panel = panel_xml("engineAboutPanel")
        check_well_formed(panel)
        local head = panel:match("^<Panel[^>]*>")
        assert.is_truthy(head:find('active="false"', 1, true))
        assert.is_truthy(head:find('rectAlignment="MiddleCenter"', 1, true))
        assert.is_truthy(panel:find("<VerticalScrollView", 1, true))
        assert.is_truthy(element(panel, "engineAboutTitle"))
        assert.is_truthy(element(panel, "engineAboutText"))
        assert.is_truthy(element(panel, "engineAboutCloseBtn"):find('onClick="onEngineAboutClose"', 1, true))
    end)

    it("the new panels are ASCII only", function()
        for _, id in ipairs({ "engineVsBotMenu", "engineAboutPanel" }) do
            assert.is_nil(panel_xml(id):find("[\128-\255]"), id)
        end
    end)
end)
