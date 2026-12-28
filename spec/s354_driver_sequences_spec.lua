-- S354 (Decks screen fix round, U1 / U2): the live drivers' Lua, run against the engine. scripts/workshop_release.py
-- (the release smoke test) and scripts/capture_terrain_fixture.py (the terrain-fixture capture) drive Step 0 through
-- the mod's globals; since Confirm Seekers opens the Decks screen, nothing unpacks until its decks are confirmed. This
-- spec reads each driver's Lua strings (and the smoke test's step order) out of the Python file and runs them in
-- order on the real Setup / DecksUI: the unpack must start and setup_ready must come. The Python side (the polls
-- that stop a stuck run) is scripts/agent_bridge/tests/test_driver_scripts.py.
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

local function read(path)
    local f = assert(io.open(path, "rb"))
    local text = f:read("*a")
    f:close()
    return (text:gsub("\r\n", "\n"))
end

---A Python constant NAME = '...' or NAME = ( '...' '...' ) as the one string Python makes of it.
local function py_string(text, name)
    local one = text:match("\n" .. name .. " = '([^'\n]*)'\n")
    if one then
        return one
    end
    local block = text:match("\n" .. name .. " = %(\n(.-)\n%)\n")
    assert(block, "no string constant " .. name)
    local parts = {}
    for line in block:gmatch("[^\n]+") do
        local lit = line:match("^%s*'([^']*)'%s*$")
        if lit then
            parts[#parts + 1] = lit
        else
            -- a double-quoted literal (no single quote inside it)
            lit = line:match('^%s*"([^"]*)"%s*$')
            assert(lit, name .. ": not a string literal line: " .. line)
            parts[#parts + 1] = lit
        end
    end
    return table.concat(parts)
end

---workshop_release.SMOKE_STEPS as { { label, NAME } } in order.
local function smoke_steps(text)
    local block = text:match("\nSMOKE_STEPS = %(\n(.-)\n%)\n")
    assert(block, "no SMOKE_STEPS")
    local out = {}
    for label, name in block:gmatch('%(%s*"(%w+)",%s*([%u_]+),%s*%d+%s*%)') do
        out[#out + 1] = { label = label, name = name }
    end
    return out
end

local function run(code)
    local chunk = assert(load(code, "driver", "t", _G))
    return chunk()
end

local unpacked

before_each(function()
    _tts_mock.snapshot()
    State.init()
    State.bot_players = {}
    State.remote_players = {}
    State.hot_seat = true
    rawset(UI, "setAttribute", function() end)
    _G.printToAll = function() end
    unpacked = {}
    -- the unpack is its own specs' (setup_spec): here it records and answers when told
    Setup.unpack_deck_box = function(guid, color, on_complete)
        unpacked[#unpacked + 1] = { guid = guid, color = color, done = on_complete }
    end
    -- the table furniture (setup_spec) and the bot's own loop (the bot specs) are not under test here
    Setup.start_standard = function() end
    rawset(_G, "Lesson", nil)
    rawset(_G, "Tutorial", nil)
    Setup.clear_seeker("red")
    Setup.clear_seeker("blue")
    DecksUI.reset()
end)

after_each(function()
    DecksUI.reset()
    _tts_mock.restore()
end)

local function finish_unpacks()
    for _, u in ipairs(unpacked) do
        u.done()
    end
end

---A Bot with what the drivers call (the real one starts its loop, which the bot specs cover). `repaint`: the seat
---change repaints the Decks screen as R-UI-2 asks of Bot.set_seat (both shapes must reach setup_ready).
local function stub_bot(repaint)
    rawset(_G, "Bot", {
        setup_vs_bot = function()
            State.bot_players.player2 = true
            Setup.start_standard()
        end,
        on_standard_mode = function() end,
        set_seat = function(pk, on)
            State.bot_players[pk] = on and true or nil
            if repaint then
                DecksUI.repaint()
            end
        end,
        set_level = function() end,
    })
end

describe("S354 A: the release smoke test's steps start the game", function()
    local text = read("scripts/workshop_release.py")

    it("A1. the steps run in the order mode, seekers, bots, decks", function()
        local labels = {}
        for _, s in ipairs(smoke_steps(text)) do
            labels[#labels + 1] = s.label
        end
        assert.are.same({ "mode", "seekers", "bots", "decks" }, labels)
    end)

    for _, repaint in ipairs({ false, true }) do
        it(
            "A2. run in order they unpack both seats and raise setup_ready (seat change repaints: "
                .. tostring(repaint)
                .. ")",
            function()
                stub_bot(repaint)
                local answers = {}
                for _, s in ipairs(smoke_steps(text)) do
                    answers[s.label] = run(py_string(text, s.name))
                end
                assert.is_true(answers.decks == "loading" or answers.decks == "start", tostring(answers.decks))
                assert.are.equal(2, #unpacked)
                finish_unpacks()
                assert.are.equal("setup_ready", State.pending_decision and State.pending_decision.type)
                assert.are.equal("start", DecksUI.stage)
                local state = run(py_string(text, "SMOKE_STATE"))
                assert.are.equal("setup_ready|setup|", state:match("^[^|]+|[^|]+|"))
                assert.are.equal("start", state:match("|([^|]+)$"))
            end
        )
    end

    it("A3. without the decks step nothing unpacks and the screen waits (the state the poll fails on)", function()
        stub_bot(false)
        for _, s in ipairs(smoke_steps(text)) do
            if s.label ~= "decks" then
                run(py_string(text, s.name))
            end
        end
        assert.are.equal(0, #unpacked)
        assert.are.equal("choose", run(py_string(text, "SMOKE_STATE")):match("|([^|]+)$"))
    end)
end)

describe("S354 B: the terrain capture's steps fill the trays", function()
    local text = read("scripts/capture_terrain_fixture.py")

    it("B1. mode, seekers, decks: both seats unpack, setup_ready comes, the poll reads it", function()
        stub_bot(false)
        rawset(_G, "EngineMode", { set_enabled = function() end, enabled = true })
        run("return (function() " .. py_string(text, "MODE_LUA") .. " end)()")
        local seekers = py_string(text, "SEEKERS_LUA"):gsub("@RED@", "vorendal"):gsub("@BLUE@", "jonru")
        run("return (function() " .. seekers .. " end)()")
        assert.are.equal(0, #unpacked)
        local stage = run("return (function() " .. py_string(text, "DECKS_LUA") .. " end)()")
        assert.are.equal("loading", stage)
        assert.are.equal(2, #unpacked)
        finish_unpacks()
        local st = run("return (function() " .. py_string(text, "POLL_LUA") .. " end)()")
        assert.are.equal("setup_ready|", st:sub(1, 12))
        assert.are.equal("|start", st:sub(-6))
        rawset(_G, "EngineMode", nil)
    end)
end)
