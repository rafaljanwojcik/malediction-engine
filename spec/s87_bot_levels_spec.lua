-- S87 (Stage 3 milestone 4, stages 0 + 1a): the bot's difficulty LEVEL.
--
-- Owner decisions: three start buttons (Easy / Normal / Hard) on the vs-Bot
-- menu, Normal being today's bot; the level is chosen at the menu only and the
-- HUD shows it; it survives save/reload; it is per seat (a bot-vs-bot soak can
-- run Easy against Hard). The store lives on `Bot`, never in State (the MG-4
-- State-field scan, and an Undo must never rewind who the bot is).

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

local said
local saved_print
local saved = {}

local function lines_with(needle)
    local out = {}
    for _, s in ipairs(said) do
        if s:find(needle, 1, true) then
            table.insert(out, s)
        end
    end
    return out
end

local function stub(tbl, key, fn)
    table.insert(saved, { tbl = tbl, key = key, val = tbl[key] })
    tbl[key] = fn
end

local function capture_attrs()
    local attrs = {}
    stub(_G.UI, "setAttribute", function(id, attr, value)
        attrs[id .. "." .. attr] = value
    end)
    return attrs
end

local function capture_save()
    local out = nil
    stub(_G.JSON, "encode", function(v)
        out = v
        return "ENC"
    end)
    onSave()
    return out
end

local function load_save(data)
    stub(_G.JSON, "decode", function()
        return data
    end)
    onLoad("SAVED")
end

before_each(function()
    _tts_mock.snapshot()
    State.init()
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    Bot.stop()
    Bot.vs_bot = false
    Bot._levels = {}
    Bot.PACE_TICKS = 0
    UI_Decision.hide()
    UI_Decision.reset_seat_cue()
    said = {}
    saved_print = _G.printToAll
    _G.printToAll = function(msg)
        table.insert(said, tostring(msg))
    end
    _tts_mock.wait_time_defer(true)
end)

after_each(function()
    for i = #saved, 1, -1 do
        saved[i].tbl[saved[i].key] = saved[i].val
    end
    saved = {}
    _G.printToAll = saved_print
    Bot.stop()
    Bot.vs_bot = false
    Bot._levels = {}
    State.bot_players = {}
    State.pending_decision = nil
    _tts_mock.restore()
end)

-- =========================================================================
describe("S87 bot levels -- the store (stage 0)", function()
    it("knows exactly three levels", function()
        assert.are.same({ easy = true, normal = true, hard = true }, Bot.LEVELS)
    end)

    it("a seat nobody set is Normal", function()
        assert.are.equal("normal", Bot.level("player1"))
        assert.are.equal("normal", Bot.level("player2"))
        assert.are.equal("Normal", Bot.level_word("player2"))
    end)

    it("set_level stores a known level per seat, and the word follows", function()
        Bot.set_level("player2", "hard")
        Bot.set_level("player1", "easy")
        assert.are.equal("hard", Bot.level("player2"))
        assert.are.equal("easy", Bot.level("player1"))
        -- S156 (owner decision 7): the key `hard` is the bot the player sees as Normal
        assert.are.equal("Normal", Bot.level_word("player2"))
        assert.are.equal("Easy", Bot.level_word("player1"))
    end)

    it("an unknown or nil level is Normal, and clears the seat", function()
        for _, bad in ipairs({ "extreme", "HARD", 3, true, {} }) do
            Bot.set_level("player2", "hard")
            Bot.set_level("player2", bad)
            assert.are.equal("normal", Bot.level("player2"), tostring(bad))
        end
        Bot.set_level("player2", "hard")
        Bot.set_level("player2", nil)
        assert.are.equal("normal", Bot.level("player2"))
        assert.is_nil(Bot._levels.player2, "normal is stored as absence")
        Bot.set_level("player2", "normal")
        assert.is_nil(Bot._levels.player2)
    end)

    it("is never written into State (MG-4 / the Undo snapshot)", function()
        -- State.serialize is built from a fixed field list, so it cannot carry a
        -- new field; the real guard is the MG-4 State-field scan in
        -- spec/s35_prestage3_spec.lua. This only checks no alias is created.
        Bot.set_level("player2", "hard")
        assert.is_nil(State.bot_levels)
    end)

    it("a level a driver wrote straight into Bot._levels that is not a level reads Normal", function()
        for _, bad in ipairs({ "extreme", 5, true, {} }) do
            Bot._levels.player2 = bad
            assert.are.equal("normal", Bot.level("player2"), tostring(bad))
            assert.are.equal("Normal", Bot.level_word("player2"), tostring(bad))
        end
        Bot._levels.player2 = "hard"
        assert.are.equal("hard", Bot.level("player2"))
    end)

    it("Bot.start keeps the levels (a harness sets a level, then starts)", function()
        Bot.set_level("player2", "hard")
        Bot.set_level("player1", "easy")
        Bot.start()
        assert.are.equal("hard", Bot.level("player2"))
        assert.are.equal("easy", Bot.level("player1"))
        Bot.stop()
        assert.are.equal("hard", Bot.level("player2"))
    end)
end)

-- =========================================================================
describe("S87 bot levels -- Bot.noise, the deterministic jitter", function()
    it("returns an integer 0..99, the same for the same parts on every call", function()
        local a = Bot.noise("move", "u1", 3)
        assert.are.equal(a, Bot.noise("move", "u1", 3))
        assert.are.equal(a, Bot.noise("move", "u1", 3))
        assert.is_true(a >= 0 and a <= 99)
        assert.are.equal(math.floor(a), a)
    end)

    it("is a pure function of its parts (no math.random)", function()
        stub(math, "random", function()
            error("Bot.noise must never call math.random")
        end)
        local ok, v = pcall(Bot.noise, "x", 1)
        assert.is_true(ok, tostring(v))
        assert.are.equal(Bot.noise("x", 1), v)
    end)

    it("keeps part boundaries: (ab, c) and (a, bc) are different keys", function()
        local differ = 0
        for i = 1, 20 do
            if Bot.noise("ab", "c", i) ~= Bot.noise("a", "bc", i) then
                differ = differ + 1
            end
        end
        assert.is_true(differ >= 15, "only " .. differ .. " of 20 differ")
    end)

    it("an integer-valued number hashes like its integer; a fraction uses %.6g", function()
        -- Over 20 keys each, so one chance collision mod 100 cannot mask a wrong format.
        for r = 1, 20 do
            assert.are.equal(Bot.noise("x", 3, r), Bot.noise("x", 6 / 2, r))
            assert.are.equal(Bot.noise("x", 3, r), Bot.noise("x", "3", r))
            assert.are.equal(Bot.noise("x", 0.5, r), Bot.noise("x", "0.5", r))
            assert.are.equal(Bot.noise("x", 1 / 3, r), Bot.noise("x", "0.333333", r))
            assert.are.equal(Bot.noise("x", 1 / 7, r), Bot.noise("x", "0.142857", r))
        end
    end)

    it("refuses a table, function or userdata part with a clear error", function()
        for _, bad in ipairs({ {}, function() end }) do
            local ok, err = pcall(Bot.noise, "x", bad)
            assert.is_false(ok)
            assert.is_truthy(tostring(err):find("Bot.noise", 1, true), tostring(err))
        end
    end)

    it("successive rounds are not a fixed step (real mixing, not a linear last char)", function()
        local diffs = {}
        local n = 0
        local prev = Bot.noise("move", "u1", 1)
        for r = 2, 20 do
            local v = Bot.noise("move", "u1", r)
            local d = (v - prev) % 100
            if not diffs[d] then
                diffs[d] = true
                n = n + 1
            end
            prev = v
        end
        assert.is_true(n >= 10, "only " .. n .. " distinct round-to-round differences")
    end)

    it("two units over rounds 1..20 are independent, not one constant offset apart", function()
        local offsets = {}
        local n, differ = 0, 0
        for r = 1, 20 do
            local a, b = Bot.noise("move", "u1", r), Bot.noise("move", "u2", r)
            if a ~= b then
                differ = differ + 1
            end
            local o = (b - a) % 100
            if not offsets[o] then
                offsets[o] = true
                n = n + 1
            end
        end
        assert.is_true(differ >= 15, "only " .. differ .. " of 20 differ")
        assert.is_true(n >= 5, "only " .. n .. " distinct offsets")
    end)

    it("spreads 1000 different keys roughly uniformly (each decile 50..150)", function()
        local bins = {}
        for i = 0, 9 do
            bins[i] = 0
        end
        for i = 1, 1000 do
            local v = Bot.noise("key", i)
            bins[math.floor(v / 10)] = bins[math.floor(v / 10)] + 1
        end
        for i = 0, 9 do
            assert.is_true(bins[i] >= 50 and bins[i] <= 150, "decile " .. i .. " = " .. bins[i])
        end
    end)

    it("different inputs give different values (not a constant)", function()
        local seen = {}
        local n = 0
        for i = 1, 20 do
            local v = Bot.noise("t", i)
            if not seen[v] then
                seen[v] = true
                n = n + 1
            end
        end
        assert.is_true(n >= 10, "only " .. n .. " distinct values in 20")
    end)
end)

-- =========================================================================
describe("S87 bot levels -- the menu (stage 1a)", function()
    local function panel_xml()
        local xml = UI_Engine.get_xml()
        local at = xml:find('<Panel id="engineVsBotMenu"', 1, true)
        assert.is_truthy(at)
        return xml:sub(at, xml:find("</Panel>", at, true))
    end

    local function element(panel, id)
        local at = panel:find('id="' .. id .. '"', 1, true)
        assert.is_truthy(at, id .. " is declared")
        local stop = panel:find("/>", at, true)
        return panel:sub(at, stop)
    end

    -- S156 (owner decision 7): Normal starts the bot keyed `hard`; Hard pairs a chat agent (setupVsAgent).
    it("declares Easy / Normal / Hard with their handlers; Normal keeps the old id", function()
        local panel = panel_xml()
        local easy = element(panel, "engineVsBotEasyBtn")
        local normal = element(panel, "engineVsBotMenuBtn")
        local hard = element(panel, "engineVsBotHardBtn")
        assert.is_truthy(easy:find('onClick="setupVsBotEasy"', 1, true))
        assert.is_truthy(easy:find('text="Easy"', 1, true))
        assert.is_truthy(easy:find('tooltip="Makes mistakes; never counters your spells"', 1, true))
        assert.is_truthy(normal:find('onClick="setupVsBotHard"', 1, true))
        assert.is_truthy(normal:find('text="Normal"', 1, true))
        assert.is_truthy(normal:find('tooltip="The standard bot: weighs exact odds, mastery and husks"', 1, true))
        assert.is_truthy(hard:find('onClick="setupVsAgent"', 1, true))
        assert.is_truthy(hard:find('text="Hard"', 1, true))
        assert.is_truthy(
            hard:find('tooltip="Play against Claude: pair the Claude desktop app with the code it shows"', 1, true)
        )
    end)

    it("keeps the title line, and its top edge where the old one-button panel had it", function()
        local panel = panel_xml()
        assert.is_truthy(panel:find('text="Clash vs Bot (you are Red)"', 1, true))
        local h = tonumber(panel:match('^<Panel id="engineVsBotMenu"[^>]-height="(%d+)"'))
        local y = tonumber(panel:match('^<Panel id="engineVsBotMenu"[^>]-offsetXY="0 (%-?%d+)"'))
        assert.is_truthy(h)
        assert.is_truthy(y)
        -- The S81 panel was 58 high at offset -208: top edge -179, just under mainMenu.
        assert.are.equal(-179, y + h / 2)
        -- S95: the panel is declared in the engine-OFF state, the switch row
        -- alone (48 high); UI_Engine.set_engine_switch grows it to 142 when ON
        -- (spec/s95_engine_menu_spec.lua). The top edge is unchanged.
        assert.are.equal(48, h)
    end)

    it("is ASCII only, and no XML comment inside it holds a double hyphen", function()
        local panel = panel_xml()
        assert.is_nil(panel:find("[\128-\255]"))
        for body in panel:gmatch("<!%-%-(.-)%-%->") do
            assert.is_nil(body:find("--", 1, true))
        end
    end)

    it("each button sets player2's level BEFORE the chain runs, and names it", function()
        for _, case in ipairs({
            { fn = "setupVsBotEasy", level = "easy", word = "Easy" },
            -- S156: setupVsBot (no longer on the menu) starts the new Normal too
            { fn = "setupVsBot", level = "hard", word = "Normal" },
            { fn = "setupVsBotHard", level = "hard", word = "Normal" },
        }) do
            Bot._levels = {}
            said = {}
            local at_chain = nil
            stub(Setup, "start_standard", function()
                at_chain = Bot.level("player2")
                assert.is_true(State.is_bot("player2"))
            end)
            _G[case.fn]({ color = "Red" })
            assert.are.equal(case.level, at_chain, case.fn)
            assert.are.equal(case.level, Bot.level("player2"), case.fn)
            assert.are.equal("normal", Bot.level("player1"), "the human seat is untouched")
            assert.are.equal(1, #lines_with("Clash vs Bot (" .. case.word .. "): you play Red"), case.fn)
        end
    end)

    it("the level is set before set_mode and start (a starting loop already sees it)", function()
        stub(Setup, "start_standard", function() end)
        local at_mode = nil
        local real = Bot.set_mode
        stub(Bot, "set_mode", function(on)
            at_mode = Bot.level("player2")
            return real(on)
        end)
        setupVsBotHard({ color = "Red" })
        assert.are.equal("hard", at_mode)
    end)

    it("no carry-over: each start sets its own level (S156: setupVsBot is the new Normal, key hard)", function()
        stub(Setup, "start_standard", function() end)
        setupVsBotEasy()
        setupVsBot()
        assert.are.equal("hard", Bot.level("player2"))
        setupVsBotEasy()
        assert.are.equal("easy", Bot.level("player2"))
        setupVsBotHard()
        assert.are.equal("hard", Bot.level("player2"))
    end)

    it("the plain Clash button after a Hard vs-Bot game clears the level", function()
        stub(Setup, "start_standard", function() end)
        setupVsBotHard()
        setupVeteran()
        assert.are.equal("normal", Bot.level("player2"))
        assert.is_false(State.is_bot("player2"))
    end)

    it("the plain Clash button clears EVERY level, mode armed or not", function()
        stub(Setup, "start_standard", function() end)
        State.bot_players = { player1 = true, player2 = true }
        Bot.set_level("player1", "easy")
        Bot.set_level("player2", "hard")
        setupVeteran()
        assert.are.equal("normal", Bot.level("player1"))
        assert.are.equal("normal", Bot.level("player2"))
    end)

    it("Hard vs-Bot, Blue toggled off, plain Clash, Blue toggled on: Normal", function()
        stub(Setup, "start_standard", function() end)
        setupVsBotHard()
        Bot.set_mode(false)
        setupVeteran()
        onBotSeatToggle()
        assert.are.equal("Blue: Bot (Normal)", UI_Engine.bot_toggle_label())
    end)
end)

-- =========================================================================
describe("S87 bot levels -- the HUD shows the level", function()
    it("the Blue toggle label names the level, Normal included", function()
        assert.are.equal("Blue: Human", UI_Engine.bot_toggle_label())
        State.bot_players = { player2 = true }
        assert.are.equal("Blue: Bot (Normal)", UI_Engine.bot_toggle_label())
        Bot.set_level("player2", "hard")
        assert.are.equal("Blue: Bot (Normal)", UI_Engine.bot_toggle_label(), "S156: key hard reads Normal")
        Bot.set_level("player2", "easy")
        assert.are.equal("Blue: Bot (Easy)", UI_Engine.bot_toggle_label())
        State.bot_players = {}
        assert.are.equal("Blue: Human", UI_Engine.bot_toggle_label())
    end)

    it("UI_Engine.update and the toggle both paint it", function()
        local attrs = capture_attrs()
        Bot.set_level("player2", "hard")
        State.bot_players = { player2 = true }
        UI_Engine.update()
        assert.are.equal("Blue: Bot (Normal)", attrs["engineBotToggleBtn.text"])
        onBotSeatToggle()
        assert.are.equal("Blue: Human", attrs["engineBotToggleBtn.text"])
        onBotSeatToggle()
        assert.are.equal("Blue: Bot (Normal)", attrs["engineBotToggleBtn.text"], "the level outlives a toggle")
        assert.are.equal("hard", Bot.level("player2"))
    end)

    it("the thinking line names the level (UI_Decision.show path)", function()
        local attrs = capture_attrs()
        State.bot_players = { player2 = true }
        Bot.set_level("player2", "hard")
        local d = { type = "mulligan", player_key = "player2", context = { mulligan_count = 0, hand = {} } }
        State.pending_decision = d
        assert.is_true(UI_Decision.show(d))
        assert.are.equal("Blue (Bot, Normal) is thinking...", attrs["enginePromptText.text"])
    end)

    it("the thinking line names the level (_show_hud_prompt path, placement banner)", function()
        local attrs = capture_attrs()
        State.bot_players = { player2 = true }
        Bot.set_level("player2", "easy")
        State.placement = { stage = "husks", turn = 2, _drops_open = true, skip_request = {} }
        UI_Decision._show_placement_stage_banner()
        assert.are.equal("Blue (Bot, Easy) is thinking...", attrs["enginePromptText.text"])
    end)

    it("per seat: a soak's Red bot shows its own level", function()
        Bot.set_level("player1", "easy")
        Bot.set_level("player2", "hard")
        assert.are.equal("Red (Bot, Easy) is thinking...", UI_Decision.bot_thinking_text("player1"))
        assert.are.equal("Blue (Bot, Normal) is thinking...", UI_Decision.bot_thinking_text("player2"))
    end)
end)

-- =========================================================================
describe("S87 bot levels -- save and reload", function()
    it("onSave writes the non-normal seats beside State, never into it", function()
        Bot.set_mode(true)
        Bot.set_level("player2", "hard")
        local data = capture_save()
        assert.are.same({ player2 = "hard" }, data.bot_levels)
    end)

    it("onSave writes nothing when every seat is Normal", function()
        Bot.set_mode(true)
        local data = capture_save()
        assert.is_nil(data.bot_levels)
    end)

    it("a hand-marked soak (no vs-Bot mode) saves no levels: a load would never read them", function()
        State.bot_players = { player1 = true, player2 = true }
        Bot.set_level("player1", "easy")
        Bot.set_level("player2", "hard")
        local data = capture_save()
        assert.is_nil(data.bot_levels)
        assert.is_true(data.bot_seats)
    end)

    it("per seat: in a vs-Bot game a leveled player1 is saved and restored too", function()
        Bot.set_mode(true)
        Bot.set_level("player1", "easy")
        Bot.set_level("player2", "hard")
        State.current_phase = "action"
        State.round = 2
        local data = capture_save()
        assert.are.same({ player1 = "easy", player2 = "hard" }, data.bot_levels)
        Bot._levels = {}
        Bot.vs_bot = false
        State.bot_players = {}
        load_save(data)
        assert.are.equal("easy", Bot.level("player1"))
        assert.are.equal("hard", Bot.level("player2"))
    end)

    it("a Hard vs-Bot game reloads as key hard, and the reload line says Normal (S156)", function()
        load_save({ current_phase = "action", round = 2, vs_bot = true, bot_levels = { player2 = "hard" } })
        assert.is_true(State.is_bot("player2"))
        assert.are.equal("hard", Bot.level("player2"))
        assert.are.equal("normal", Bot.level("player1"))
        assert.are.equal(1, #lines_with("Reloaded a Clash vs Bot game (Normal)"))
    end)

    it("the saved level is applied BEFORE set_mode re-arms the seat", function()
        local at_mode = nil
        local real = Bot.set_mode
        stub(Bot, "set_mode", function(on)
            at_mode = Bot.level("player2")
            return real(on)
        end)
        load_save({ current_phase = "action", round = 2, vs_bot = true, bot_levels = { player2 = "easy" } })
        assert.are.equal("easy", at_mode)
    end)

    -- S156 (owner decision 9): a save with no level for Blue (the old Normal) loads as the new Normal (key hard)
    it("an old Normal vs-Bot save (no level) reloads as key hard, over a stale in-VM Easy", function()
        Bot.set_level("player2", "easy")
        load_save({ current_phase = "action", round = 2, vs_bot = true })
        assert.are.equal("hard", Bot.level("player2"))
        assert.are.equal(1, #lines_with("Reloaded a Clash vs Bot game (Normal)"))
    end)

    it("garbage levels in the save read as no level: Blue loads as key hard (S156), Red as normal", function()
        for _, bad in ipairs({ "hard", 7, { player2 = "extreme" }, { player2 = 5 }, { player2 = { "hard" } } }) do
            Bot._levels = {}
            said = {}
            load_save({ current_phase = "action", round = 2, vs_bot = true, bot_levels = bad })
            assert.are.equal("hard", Bot.level("player2"), tostring(bad))
            assert.are.equal("normal", Bot.level("player1"), tostring(bad))
        end
    end)

    it("a reload that is not a vs-Bot game clears every level (V-D1 equivalent)", function()
        for _, data in ipairs({
            { current_phase = "action", round = 2 },
            { current_phase = "action", round = 2, bot_seats = true, bot_levels = { player2 = "hard" } },
            { current_phase = "setup", setup_started = false, vs_bot = true, bot_levels = { player2 = "hard" } },
        }) do
            Bot.set_level("player1", "easy")
            Bot.set_level("player2", "hard")
            load_save(data)
            assert.are.equal("normal", Bot.level("player1"))
            assert.are.equal("normal", Bot.level("player2"))
        end
    end)

    it("round trip: onSave of a Hard game, then onLoad of that data", function()
        Bot.set_mode(true)
        Bot.set_level("player2", "hard")
        State.current_phase = "action"
        State.round = 2
        local data = capture_save()
        Bot._levels = {}
        Bot.vs_bot = false
        State.bot_players = {}
        load_save(data)
        assert.are.equal("hard", Bot.level("player2"))
        assert.is_true(State.is_bot("player2"))
    end)
end)
