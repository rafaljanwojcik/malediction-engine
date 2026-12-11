-- S81 (Stage 3 milestone 1, "Clash vs Bot"): the driver and its wiring.
--   * the roster and the entry handler (BOT-a / BOT-b), and the plain Clash
--     button disarming it again;
--   * the seeker auto-pick at confirm (BOT-c);
--   * the loop (BOT-d): Wait.time, pacing, the inline-scheduler guard;
--   * the watchdog (BOT-e): the next fallback, then ONE stuck line, never a loop;
--   * never answering a human seat;
--   * the HUD toggle (BOT-f) and the click gate + thinking line (BOT-l).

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

---Every chat line containing `needle`.
local function lines_with(needle)
    local out = {}
    for _, s in ipairs(said) do
        if s:find(needle, 1, true) then
            table.insert(out, s)
        end
    end
    return out
end

---A bot-owned decision whose callback records what it was answered with.
---`reraise` = "same" re-raises THE SAME table (an answer that did nothing),
---"new" raises a fresh table of the same type each time (the engine's
---refuse-and-re-ask), nil lets the answer stand.
local function raise(ty, pk, reraise, got)
    local d
    d = {
        type = ty,
        player_key = pk,
        context = {},
        callback = function(choice)
            table.insert(got, choice == nil and "<nil>" or choice)
            if reraise == "same" then
                State.set_pending_decision(d)
            elseif reraise == "new" then
                raise(ty, pk, reraise, got)
            end
        end,
    }
    State.set_pending_decision(d)
    return d
end

before_each(function()
    _tts_mock.snapshot()
    State.init()
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    Bot.stop()
    Bot.start()
    Bot.stop()
    Bot.PACE_TICKS = 0
    -- The painted prompt owner is a ui.lua upvalue no snapshot reaches.
    UI_Decision.hide()
    said = {}
    saved_print = _G.printToAll
    _G.printToAll = function(msg)
        table.insert(said, tostring(msg))
    end
end)

after_each(function()
    _G.printToAll = saved_print
    Bot.stop()
    State.bot_players = {}
    State.pending_decision = nil
    _tts_mock.restore()
end)

-- =========================================================================
describe("S81 bot driver -- the roster and the entry handler (BOT-a / BOT-b)", function()
    it("setupVsBot marks Blue as the bot, starts the loop, and runs Setup.start_standard", function()
        _tts_mock.wait_time_defer(true)
        local started = 0
        Setup.start_standard = function()
            started = started + 1
            assert.is_true(State.is_bot("player2"), "the roster is marked BEFORE the chain runs")
        end
        setupVsBot({ color = "Red" })
        assert.are.equal(1, started)
        assert.is_true(State.is_bot("player2"))
        assert.is_false(State.is_bot("player1"), "the human seat stays human")
        assert.is_true(Bot._running)
        assert.are.equal(1, _tts_mock.wait_time_pending(), "one tick scheduled")
        assert.are.equal(Bot.TICK_SECONDS, _tts_mock.wait_time_seconds(1))
    end)

    it("the roster survives the chain's own reset (Setup.reset_for_new_game carries it)", function()
        _tts_mock.wait_time_defer(true)
        Setup.start_standard = function()
            Setup.reset_for_new_game()
        end
        setupVsBot()
        assert.is_true(State.is_bot("player2"))
    end)

    it("the plain Clash button after a vs-Bot game disarms the menu's roster", function()
        _tts_mock.wait_time_defer(true)
        Setup.start_standard = function() end
        setupVsBot()
        setupVeteran()
        assert.is_false(State.is_bot("player2"))
        assert.is_false(Bot._running)
    end)

    it("...but leaves a roster a driver marked by hand (the S49 soak recipe)", function()
        Setup.start_standard = function() end
        State.bot_players = { player2 = true }
        setupVeteran()
        assert.is_true(State.is_bot("player2"))
    end)

    it("the menu button is declared in the engine XML with its handler", function()
        local xml = UI_Engine.get_xml()
        assert.is_truthy(xml:find('id="engineVsBotMenu"', 1, true))
        -- S156 (owner decision 7): the Normal button now starts the bot keyed `hard`
        assert.is_truthy(xml:find('onClick="setupVsBotHard"', 1, true))
        assert.is_truthy(xml:find('onClick="onBotSeatToggle"', 1, true))
        -- The S81 additions are ASCII (the rest of ENGINE_XML predates the rule).
        for _, id in ipairs({ "engineVsBotMenu", "engineBotToggle" }) do
            local at = xml:find('<Panel id="' .. id .. '"', 1, true)
            local panel = xml:sub(at, xml:find("</Panel>", at, true))
            assert.is_nil(panel:find("[\128-\255]"), id .. " is not ASCII")
        end
    end)

    it("Setup.start_standard itself hides the menu button with the menu", function()
        local writes = {}
        _G.UI.setAttribute = function(id, attr, value)
            if (id == "engineVsBotMenu" or id == "mainMenu") and attr == "active" then
                table.insert(writes, id .. "=" .. tostring(value))
            end
        end
        pcall(Setup.start_standard)
        assert.is_truthy(writes[1], "start_standard reached the menu hide")
        local seen = {}
        for _, w in ipairs(writes) do
            seen[w] = true
        end
        assert.is_true(seen["mainMenu=false"])
        assert.is_true(seen["engineVsBotMenu=false"])
    end)

    it("the menu button is hidden by start_standard and shown again by PLAY AGAIN", function()
        local writes = {}
        _G.UI.setAttribute = function(id, attr, value)
            if id == "engineVsBotMenu" and attr == "active" then
                table.insert(writes, value)
            end
        end
        closeMainMenuMenu()
        confirmPlayAgain()
        assert.are.same({ "false", "true" }, writes)
    end)
end)

-- =========================================================================
describe("S81 bot driver -- the seeker auto-pick (BOT-c)", function()
    it("gives the bot seat a random seeker other than Red's, with one chat line", function()
        State.bot_players = { player2 = true }
        Setup.select_seeker("red", "sigrith")
        Setup.clear_seeker("blue")
        local picked = Setup._auto_pick_bot_seekers()
        local sel = Setup.get_seeker_selection()
        assert.are.equal("sigrith", sel.red)
        assert.is_truthy(picked.blue)
        assert.are.equal(picked.blue, sel.blue)
        assert.are_not.equal("sigrith", sel.blue)
        assert.are_not.equal("none", sel.blue)
        assert.are.equal(1, #lines_with("Blue (Bot) plays"))
        -- Many draws: never the opposite seat's seeker, never "none".
        for _ = 1, 60 do
            Setup.clear_seeker("blue")
            Setup._auto_pick_bot_seekers()
            local b = Setup.get_seeker_selection().blue
            assert.is_true(b ~= "sigrith" and b ~= "none" and b ~= nil, tostring(b))
        end
    end)

    it("keeps a seeker the human picked for the bot", function()
        State.bot_players = { player2 = true }
        Setup.select_seeker("red", "sigrith")
        Setup.select_seeker("blue", "auric")
        Setup._auto_pick_bot_seekers()
        assert.are.equal("auric", Setup.get_seeker_selection().blue)
    end)

    it("keeps the custom-deck tile the human picked for the bot: the bot gets an imported deck", function()
        State.bot_players = { player2 = true }
        Setup.select_seeker("red", "none")
        Setup.select_seeker("blue", "none")
        local picked = Setup._auto_pick_bot_seekers()
        assert.is_nil(picked.blue)
        assert.are.equal("none", Setup.get_seeker_selection().blue)
        assert.are.equal(0, #lines_with("Blue (Bot) plays"))
    end)

    it("never picks for a human seat", function()
        Setup.select_seeker("red", "sigrith")
        Setup.select_seeker("blue", "none")
        Setup._auto_pick_bot_seekers()
        assert.are.equal("none", Setup.get_seeker_selection().blue)
    end)

    it("is run by the confirm button itself", function()
        local ran = 0
        local real = Setup._auto_pick_bot_seekers
        Setup._auto_pick_bot_seekers = function()
            ran = ran + 1
            return real()
        end
        Setup.unpack_deck_box = function() end
        State.bot_players = { player2 = true }
        Setup.select_seeker("red", "sigrith")
        Setup.clear_seeker("blue")
        onConfirmSeekers()
        assert.are.equal(1, ran)
    end)
end)

-- =========================================================================
describe("S81 bot driver -- never answers a human seat", function()
    it("a decision owed by the human is left alone", function()
        State.bot_players = { player2 = true }
        local got = {}
        raise("mulligan", "player1", nil, got)
        for _ = 1, 5 do
            assert.are.equal("idle", Bot.tick())
        end
        assert.are.same({}, got)
        assert.are.equal("mulligan", State.pending_decision.type)
    end)

    it("an owner-less decision is answered only when EVERY seat is a bot", function()
        State.bot_players = { player2 = true }
        local got = {}
        raise("mulligan", nil, nil, got)
        assert.are.equal("idle", Bot.tick())
        State.bot_players = { player1 = true, player2 = true }
        assert.are.equal("acted", Bot.tick())
        assert.are.same({ "keep" }, got)
    end)

    it("the bot's own decision is answered with the policy's answer", function()
        State.bot_players = { player2 = true }
        local got = {}
        raise("mulligan", "player2", nil, got)
        assert.are.equal("acted", Bot.tick())
        assert.are.same({ "keep" }, got)
    end)

    it("a placement turn of the human's is left alone", function()
        State.bot_players = { player2 = true }
        State.placement =
            { stage = "terrain_1", turn = 1, _drops_open = true, skip_request = { p1 = false, p2 = false } }
        assert.is_nil(Bot.next_item())
        assert.are.equal("idle", Bot.tick())
        assert.is_false(State.placement.skip_request.p1)
    end)

    it("does nothing once the game has a result", function()
        State.bot_players = { player2 = true }
        local got = {}
        raise("mulligan", "player2", nil, got)
        State.game_result = { winner = "player1", reason = "mastery" }
        assert.are.equal("idle", Bot.tick())
        assert.are.same({}, got)
    end)
end)

-- =========================================================================
describe("S81 bot driver -- the watchdog (BOT-e)", function()
    it("a table that stays pending gets the next fallback after WATCH_TICKS, then ONE stuck line", function()
        State.bot_players = { player2 = true }
        local got = {}
        -- deaths_whisper has two answers: keep on top, then bottom.
        raise("deaths_whisper", "player2", "same", got)
        assert.are.equal("acted", Bot.tick())
        assert.are.same({ { place = "top" } }, got)
        for _ = 1, Bot.WATCH_TICKS - 1 do
            assert.are.equal("waiting", Bot.tick())
        end
        assert.are.equal("acted", Bot.tick())
        assert.are.same({ { place = "top" }, { place = "bottom" } }, got)
        for _ = 1, Bot.WATCH_TICKS - 1 do
            assert.are.equal("waiting", Bot.tick())
        end
        assert.are.equal("stuck", Bot.tick())
        for _ = 1, 20 do
            assert.are.equal("stuck", Bot.tick())
        end
        assert.are.equal(2, #got, "never answered again")
        assert.are.equal(1, #lines_with("[Bot] stuck on deaths_whisper"))
    end)

    it("a still-pending table is not answered twice even when the state moves meanwhile", function()
        State.bot_players = { player2 = true }
        local got = {}
        raise("deaths_whisper", "player2", "same", got)
        assert.are.equal("acted", Bot.tick())
        State.players.player1.echo = State.players.player1.echo + 1 -- e.g. a card landed
        assert.are.equal("waiting", Bot.tick())
        assert.are.equal(1, #got)
    end)

    -- S81 F-2: the contract is "a new table that follows DIRECTLY from the
    -- bot's own answer, with no other decision answered in between, is the
    -- engine refusing it". The old reading -- any same-type table at the same
    -- coarse fingerprint -- also caught DISTINCT prompts (two swift windows,
    -- three retaliators); spec/s81_bot_fixes_spec.lua's F-2 block pins those.
    it("a re-raise straight off the bot's own answer (a new table, nothing answered between) escalates", function()
        State.bot_players = { player2 = true }
        local got = {}
        raise("deaths_whisper", "player2", "new", got)
        assert.are.equal("acted", Bot.tick())
        assert.are.equal("acted", Bot.tick())
        assert.are.same({ { place = "top" }, { place = "bottom" } }, got)
        assert.are.equal("stuck", Bot.tick())
        assert.are.equal("stuck", Bot.tick())
        assert.are.equal(1, #lines_with("[Bot] stuck on"))
    end)

    it("a question that comes back after progress is answered afresh", function()
        State.bot_players = { player2 = true }
        local got = {}
        raise("deaths_whisper", "player2", "new", got)
        assert.are.equal("acted", Bot.tick())
        State.players.player2.echo = State.players.player2.echo + 3 -- the game moved on
        assert.are.equal("acted", Bot.tick())
        assert.are.same({ { place = "top" }, { place = "top" } }, got)
    end)

    it("an answer that throws is one red beacon, and the loop goes on", function()
        State.bot_players = { player2 = true }
        local d = {
            type = "mulligan",
            player_key = "player2",
            context = {},
            callback = function() end,
        }
        State.pending_decision = d
        local real = Bot._resolve
        Bot._resolve = function()
            error("spec: boom")
        end
        assert.are.equal("acted", Bot.tick())
        Bot._resolve = real
        assert.are.equal(1, #lines_with("failed on mulligan"))
    end)

    it("a die is never 'stuck': a second roll in an unchanged state is rolled again", function()
        State.bot_players = { player2 = true }
        local got = {}
        raise("die_roll", "player2", "new", got)
        for _ = 1, 6 do
            assert.are.equal("acted", Bot.tick())
        end
        assert.are.equal(6, #got)
        for _, v in ipairs(got) do
            assert.is_true(type(v) == "number" and v >= 1 and v <= 20)
        end
        assert.are.equal(0, #lines_with("[Bot] stuck"))
    end)

    it("answering a die disarms the seat's physical-die waiter", function()
        State.bot_players = { player2 = true }
        Combat._roll_waiters = { player2 = function() end }
        local got = {}
        raise("die_roll", "player2", nil, got)
        assert.are.equal("acted", Bot.tick())
        assert.is_nil(Combat._roll_waiters.player2)
    end)

    it("paces: after acting it waits PACE_TICKS before the next action", function()
        Bot.PACE_TICKS = 2
        State.bot_players = { player2 = true }
        local got = {}
        raise("mulligan", "player2", "new", got)
        assert.are.equal("acted", Bot.tick())
        assert.are.equal("cooldown", Bot.tick())
        assert.are.equal("cooldown", Bot.tick())
        assert.are.equal(1, #got)
    end)
end)

-- =========================================================================
describe("S81 bot driver -- the loop (BOT-d)", function()
    it("ticks on Wait.time and re-schedules itself, one tick at a time", function()
        _tts_mock.wait_time_defer(true)
        State.bot_players = { player2 = true }
        local got = {}
        raise("mulligan", "player2", nil, got)
        Bot.start()
        assert.are.equal(1, _tts_mock.wait_time_pending())
        _tts_mock.wait_time_step()
        assert.are.same({ "keep" }, got)
        assert.are.equal(1, _tts_mock.wait_time_pending(), "the next tick is already scheduled")
        Bot.stop()
        _tts_mock.wait_time_step()
        assert.are.equal(0, _tts_mock.wait_time_pending(), "a stopped loop does not reschedule")
    end)

    it("a restart retires the older loop (one tick per interval, never two)", function()
        _tts_mock.wait_time_defer(true)
        Bot.start()
        Bot.start()
        assert.are.equal(2, _tts_mock.wait_time_pending())
        _tts_mock.wait_time_step()
        assert.are.equal(1, _tts_mock.wait_time_pending())
    end)

    it("an inline scheduler parks the loop instead of recursing", function()
        Bot._inline_scheduler = false
        Bot.start()
        assert.is_true(Bot._inline_scheduler)
    end)
end)

-- =========================================================================
describe("S81 bot driver -- the HUD (BOT-f / BOT-l)", function()
    it("the Blue toggle flips the roster and starts the bot", function()
        _tts_mock.wait_time_defer(true)
        assert.are.equal("Blue: Human", UI_Engine.bot_toggle_label())
        onBotSeatToggle({ color = "Red" })
        assert.is_true(State.is_bot("player2"))
        assert.is_true(Bot._running)
        assert.are.equal("Blue: Bot (Normal)", UI_Engine.bot_toggle_label())
        onBotSeatToggle({ color = "Red" })
        assert.is_false(State.is_bot("player2"))
        assert.are.equal("Blue: Human", UI_Engine.bot_toggle_label())
    end)

    it("a human's click on a bot prompt is ignored with ONE amber line; a scripted call is not", function()
        State.bot_players = { player2 = true }
        local got = {}
        raise("mulligan", "player2", nil, got)
        onDecisionBtn1({ color = "Red" })
        onDecisionBtn2({ color = "Red" })
        assert.are.same({}, got)
        assert.are.equal(1, #lines_with("belongs to Blue (Bot)"))
        onDecisionBtn1()
        assert.are.same({ "keep" }, got)
    end)

    it("the human's own prompt still takes the human's click", function()
        State.bot_players = { player2 = true }
        local got = {}
        raise("mulligan", "player1", nil, got)
        onDecisionBtn1({ color = "Red" })
        assert.are.same({ "keep" }, got)
    end)

    it("a bot prompt paints the thinking line and no buttons", function()
        State.bot_players = { player2 = true }
        local attrs = {}
        _G.UI.setAttribute = function(id, attr, value)
            attrs[id .. "." .. attr] = value
        end
        local d = { type = "mulligan", player_key = "player2", context = { mulligan_count = 0, hand = {} } }
        State.pending_decision = d
        assert.is_true(UI_Decision.show(d))
        assert.are.equal("Blue (Bot, Normal) is thinking...", attrs["enginePromptText.text"])
        assert.are.equal("false", attrs["enginePromptBtn1.active"])
        assert.are.equal("false", attrs["enginePromptBtn2.active"])
    end)

    it("the same prompt for a human seat keeps its buttons", function()
        local attrs = {}
        _G.UI.setAttribute = function(id, attr, value)
            attrs[id .. "." .. attr] = value
        end
        local d = { type = "mulligan", player_key = "player2", context = { mulligan_count = 0, hand = {} } }
        State.pending_decision = d
        UI_Decision.show(d)
        assert.are_not.equal("Blue (Bot, Normal) is thinking...", attrs["enginePromptText.text"])
        assert.are.equal("true", attrs["enginePromptBtn1.active"])
    end)

    it("a bot prompt's picker panel is taken down (it would list the bot's hand)", function()
        State.bot_players = { player2 = true }
        local attrs = {}
        _G.UI.setAttribute = function(id, attr, value)
            attrs[id .. "." .. attr] = value
        end
        local d = {
            type = "swift_reaction",
            player_key = "player2",
            context = { available_swifts = { "Drown in Oblivion" }, window_type = "spell_play", trigger_context = {} },
        }
        State.pending_decision = d
        assert.is_true(UI_Decision.show(d))
        assert.are.equal("false", attrs["engineSwiftReaction.active"])
        assert.are.equal("Blue (Bot, Normal) is thinking...", attrs["enginePromptText.text"])
    end)

    it("the bot's placement turn banner reads as the bot thinking", function()
        State.bot_players = { player2 = true }
        local attrs = {}
        _G.UI.setAttribute = function(id, attr, value)
            attrs[id .. "." .. attr] = value
        end
        State.placement = { stage = "husks", turn = 2, _drops_open = true, skip_request = {} }
        UI_Decision._show_placement_stage_banner()
        assert.are.equal("Blue (Bot, Normal) is thinking...", attrs["enginePromptText.text"])
        State.placement.turn = 1
        UI_Decision._show_placement_stage_banner()
        assert.are_not.equal("Blue (Bot, Normal) is thinking...", attrs["enginePromptText.text"])
    end)

    it("a human's Activate click on a bot's unit is ignored; a scripted click is not", function()
        State.current_phase = "action"
        State.bot_players = { player2 = true }
        State.add_test_unit({ unit_id = "b1", owner = "player2", position = { 0, 1, 0 } })
        local got = {}
        State.set_pending_decision({
            type = "action_select_unit",
            player_key = "player2",
            context = {},
            callback = function(c)
                table.insert(got, c)
            end,
        })
        local obj = {
            getGUID = function()
                return "guid_b1"
            end,
        }
        -- A stale painted owner (Red's last placement banner) must not be the
        -- seat the refusal names: the line names the DECISION's seat.
        State.placement = { stage = "husks", turn = 1, _drops_open = true, skip_request = {} }
        UI_Decision._show_placement_stage_banner()
        State.placement.stage = "done"
        onUnitActivateClick(obj, "Red")
        assert.are.same({}, got)
        assert.are.equal(1, #lines_with("belongs to Blue (Bot)"))
        onUnitActivateClick(obj, nil)
        assert.are.same({ { unit_id = "b1" } }, got)
    end)
end)
