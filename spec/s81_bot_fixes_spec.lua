-- S81 fix round F1 (Stage 3 milestone 1, "Clash vs Bot"): one regression
-- describe per finding F-1 .. F-17 from the two reviews and the live test.
-- Each block names the finding; every assertion here was watched going RED
-- against a wrong-value revert of its fix (the fix round's report lists them).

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

local RAIDER = "Boneclaw Raider" -- unit, not unique
local UNIQUE = "Athan, Prime Decimator" -- unit, rank "unique"
local SEEKER = "Auric Evenhand" -- seeker, 10 echo

local said
local saved_print
local saved = {}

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

---Stub `tbl[key]` for this example; after_each puts it back.
local function stub(tbl, key, fn)
    table.insert(saved, { tbl = tbl, key = key, val = tbl[key] })
    tbl[key] = fn
end

---A bot-owned decision whose callback records what it was answered with and
---then runs `after` (which may raise the next decision).
local function raise(ty, pk, got, opts)
    opts = opts or {}
    local d
    d = {
        type = ty,
        player_key = pk,
        unit_id = opts.unit_id,
        context = opts.context or {},
        callback = function(choice)
            table.insert(got, choice == nil and "<nil>" or choice)
            if opts.reraise == "same" then
                State.set_pending_decision(d)
            elseif opts.after then
                opts.after(choice)
            end
        end,
    }
    State.set_pending_decision(d)
    return d
end

---Record every UI.setAttribute as attrs["id.attr"] = value.
local function capture_attrs()
    local attrs = {}
    stub(_G.UI, "setAttribute", function(id, attr, value)
        attrs[id .. "." .. attr] = value
    end)
    return attrs
end

before_each(function()
    _tts_mock.snapshot()
    -- S109: this file pins the S81 / S89 deploy answers (staging list and
    -- placement points): the S109 deploy / buy plans are off here.
    Bot.TUNE_OFF =
        { player1 = { buy_plan = true, deploy_plan = true }, player2 = { buy_plan = true, deploy_plan = true } }
    State.init()
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    Bot.stop()
    Bot.start()
    Bot.stop()
    Bot.vs_bot = false
    Bot.PACE_TICKS = 0
    UI_Decision.hide()
    UI_Decision.reset_seat_cue()
    UI_Decision._bot_click_noted = nil
    said = {}
    saved_print = _G.printToAll
    _G.printToAll = function(msg)
        table.insert(said, tostring(msg))
    end
end)

after_each(function()
    Bot.TUNE_OFF = {}
    for i = #saved, 1, -1 do
        saved[i].tbl[saved[i].key] = saved[i].val
    end
    saved = {}
    _G.printToAll = saved_print
    Bot.stop()
    Bot.vs_bot = false
    State.bot_players = {}
    State.pending_decision = nil
    _tts_mock.restore()
end)

-- =========================================================================
describe("S81 F-1 -- a staged seeker cannot be staged twice", function()
    local function deploy_state()
        State.current_phase = "deploy"
        State.deploy_state = { sub_phase = "staging", staged = { player1 = {}, player2 = {} } }
        State.players.player2.seeker_card = SEEKER
        State.players.player2.echo = 30
    end

    it("the engine refuses the second stage and the lister stops offering it", function()
        deploy_state()
        local listed = function()
            for _, e in ipairs(Bridge.get_deployable_cards("player2")) do
                if e.card_name == SEEKER then
                    return true
                end
            end
            return false
        end
        assert.is_true(listed(), "PRECONDITION: an unstaged seeker is deployable")
        assert.is_true(Bridge.stage_unit("player2", SEEKER).valid)
        local again = Bridge.stage_unit("player2", SEEKER)
        assert.is_false(again.valid)
        assert.are.equal("seeker already staged", again.reason)
        assert.are.equal(1, #State.deploy_state.staged.player2, "one entry, not two")
        assert.are.equal(20, State.players.player2.echo, "the echo was paid once")
        assert.is_false(listed(), "a staged seeker is not offered again")
    end)

    it("the bot never stages a unique card it already staged, whatever the lister says", function()
        deploy_state()
        State.deploy_state.staged.player2 = {
            { card_name = SEEKER },
            { card_name = UNIQUE },
            { card_name = RAIDER },
        }
        local d = {
            type = "deploy_select",
            player_key = "player2",
            context = {
                deployable = {
                    { card_name = SEEKER, echo_cost = 10 },
                    { card_name = UNIQUE, echo_cost = 8 },
                    { card_name = RAIDER, echo_cost = 6 },
                },
            },
        }
        local labels = {}
        for _, a in ipairs(Bot.decision_answers(d)) do
            table.insert(labels, a.label)
        end
        assert.are.equal("stage " .. RAIDER, labels[1], "a second non-unique copy is still fine")
        for _, l in ipairs(labels) do
            assert.are_not.equal("stage " .. SEEKER, l)
            assert.are_not.equal("stage " .. UNIQUE, l)
        end
    end)
end)

-- =========================================================================
describe("S81 F-2 -- distinct prompts of one type are not a re-raise", function()
    before_each(function()
        State.bot_players = { player2 = true }
    end)

    it("two swift windows of one attack: both are passed, neither escalates", function()
        local got = {}
        raise("swift_reaction", "player2", got, {
            context = { window_type = "attack_declared", available_swifts = { "Drown in Oblivion" } },
            after = function()
                raise("swift_reaction", "player2", got, {
                    context = { window_type = "after_attack_roll", available_swifts = { "Drown in Oblivion" } },
                })
            end,
        })
        assert.are.equal("acted", Bot.tick())
        assert.are.equal("acted", Bot.tick())
        assert.are.same({ "<nil>", "<nil>" }, got)
        assert.are.equal(0, #lines_with("[Bot] stuck"))
    end)

    it("three bot retaliators in a row: all three swing, the third is not 'stuck'", function()
        local got = {}
        local function offer(n)
            raise("retaliation_offer", "player2", got, {
                unit_id = "r" .. n,
                context = { kind = "melee", target_id = "attacker" },
                after = function()
                    if n < 3 then
                        offer(n + 1)
                    end
                end,
            })
        end
        offer(1)
        for _ = 1, 3 do
            assert.are.equal("acted", Bot.tick())
        end
        assert.are.same({ { retaliate = true }, { retaliate = true }, { retaliate = true } }, got)
        assert.are.equal(0, #lines_with("[Bot] stuck"))
    end)

    -- One example per key term, each on a NON-repeatable answer (deaths_whisper:
    -- top, then bottom), so the repeatable rule cannot mask a missing term.
    for _, case in ipairs({
        { "the decision's own unit_id", { unit_id = "a" }, { unit_id = "b" } },
        { "context.window_type", { context = { window_type = "w1" } }, { context = { window_type = "w2" } } },
        { "context.unit_id", { context = { unit_id = "a" } }, { context = { unit_id = "b" } } },
        { "context.target_id", { context = { target_id = "a" } }, { context = { target_id = "b" } } },
        { "context.kind", { context = { kind = "melee" } }, { context = { kind = "ranged" } } },
    }) do
        it("the key tells two instances apart by " .. case[1], function()
            local got = {}
            local first = case[2]
            first.after = function()
                raise("deaths_whisper", "player2", got, case[3])
            end
            raise("deaths_whisper", "player2", got, first)
            assert.are.equal("acted", Bot.tick())
            assert.are.equal("acted", Bot.tick())
            assert.are.same({ { place = "top" }, { place = "top" } }, got, "the second instance got answer #1")
        end)
    end

    it("the same question after ANOTHER decision was answered in between is answered afresh", function()
        local got = {}
        raise("deaths_whisper", "player2", got, {
            after = function()
                -- The human's prompt, answered by the human; ITS callback
                -- raises the bot's next deaths_whisper (same key).
                State.set_pending_decision({
                    type = "mulligan",
                    player_key = "player1",
                    context = {},
                    callback = function()
                        raise("deaths_whisper", "player2", got)
                    end,
                })
            end,
        })
        assert.are.equal("acted", Bot.tick())
        assert.are.equal("idle", Bot.tick(), "the human's prompt is not the bot's")
        State.resolve_decision("keep")
        assert.are.equal("acted", Bot.tick())
        assert.are.same({ { place = "top" }, { place = "top" } }, got)
    end)

    it("a re-raise that follows DIRECTLY from the bot's answer is the engine refusing it", function()
        -- The rewritten driver-spec contract: no other decision answered in
        -- between, same key -> the next fallback, then one stuck line.
        local got = {}
        local function again()
            raise("deaths_whisper", "player2", got, { after = again })
        end
        again()
        assert.are.equal("acted", Bot.tick())
        assert.are.equal("acted", Bot.tick())
        assert.are.same({ { place = "top" }, { place = "bottom" } }, got)
        assert.are.equal("stuck", Bot.tick())
        assert.are.equal(1, #lines_with("[Bot] stuck on deaths_whisper"))
    end)

    it("a decline re-asked directly is declined again (repeatable), up to REPEAT_CAP, then given up", function()
        -- S92 (M5-ctl-5): the example was Persist, which the bot now always
        -- ACCEPTS; Distract (no target in the context -> its generic decline)
        -- is the same one-key-"no" shape.
        local got = {}
        local function again()
            raise("distract", "player2", got, { after = again })
        end
        again()
        for i = 1, 1 + Bot.REPEAT_CAP do
            assert.are.equal("acted", Bot.tick(), "send " .. i)
        end
        for _, v in ipairs(got) do
            assert.are.same({ distract = false }, v)
        end
        assert.are.equal(1 + Bot.REPEAT_CAP, #got)
        assert.are.equal("stuck", Bot.tick())
    end)

    it("retaliate is repeatable: a direct re-offer swings again", function()
        local got = {}
        local function again()
            raise("retaliation_offer", "player2", got, { unit_id = "r1", after = again })
        end
        again()
        assert.are.equal("acted", Bot.tick())
        assert.are.equal("acted", Bot.tick())
        assert.are.same({ { retaliate = true }, { retaliate = true } }, got)
    end)

    it("the decline-shape reader: one-key 'no', pass / cancel / auto, and the decline words", function()
        assert.is_true(Bot._is_decline({ persist = false }))
        assert.is_true(Bot._is_decline({ pass = true }))
        assert.is_true(Bot._is_decline("decline"))
        assert.is_true(Bot._is_decline(Bot.NIL))
        assert.is_false(Bot._is_decline({ place = "top" }))
        assert.is_false(Bot._is_decline({ play = true }))
        assert.is_false(Bot._is_decline("start_game"))
    end)
end)

-- =========================================================================
describe("S81 F-3 -- the engine's give-up is reported, and the stuck line names the toggle", function()
    before_each(function()
        State.bot_players = { player2 = true }
    end)

    it("a give-up on the type the bot just answered prints ONE line naming the HUD toggle", function()
        local got = {}
        raise("deaths_whisper", "player2", got)
        assert.are.equal("acted", Bot.tick())
        State.note_decision_gave_up("deaths_whisper", "unrecognised_answer_streak")
        Bot.tick()
        Bot.tick()
        local l = lines_with("gave up on Blue (Bot)'s deaths_whisper")
        assert.are.equal(1, #l)
        assert.is_truthy(l[1]:find('HUD "Blue: Bot" toggle', 1, true))
    end)

    it("a give-up on some other type says nothing", function()
        local got = {}
        raise("deaths_whisper", "player2", got)
        assert.are.equal("acted", Bot.tick())
        State.note_decision_gave_up("action_select_unit", "unrecognised_answer_streak")
        Bot.tick()
        assert.are.equal(0, #lines_with("gave up"))
    end)

    it("the stuck line names the HUD toggle as the way out", function()
        local got = {}
        raise("deaths_whisper", "player2", got, { reraise = "same" })
        for _ = 1, 3 * Bot.WATCH_TICKS do
            Bot.tick()
        end
        local l = lines_with("[Bot] stuck on deaths_whisper")
        assert.are.equal(1, #l)
        assert.is_truthy(l[1]:find('HUD "Blue: Bot" toggle', 1, true))
    end)
end)

-- =========================================================================
describe("S81 F-4 -- a bot prompt is not a seat hand-off", function()
    local function show_mulligan(attrs, casts)
        stub(_G, "broadcastToAll", function(msg)
            table.insert(casts, msg)
        end)
        local d = { type = "mulligan", player_key = "player2", context = { mulligan_count = 0, hand = {} } }
        State.pending_decision = d
        UI_Decision.show(d)
        return attrs
    end

    it("a BOT seat's prompt: badge 'P2 Blue (Bot)', no SEAT HAND-OFF broadcast", function()
        State.bot_players = { player2 = true }
        local casts = {}
        local attrs = show_mulligan(capture_attrs(), casts)
        assert.are.equal("P2 Blue (Bot)", attrs["enginePromptOwner.text"])
        assert.are.equal("P2 Blue (Bot)", UI_Decision.get_seat_badge())
        for _, m in ipairs(casts) do
            assert.is_nil(m:find("SEAT HAND-OFF", 1, true), m)
        end
    end)

    it("the same prompt for a HUMAN seat still hands off (the control)", function()
        local casts = {}
        local attrs = show_mulligan(capture_attrs(), casts)
        assert.are.equal("P2 Blue", attrs["enginePromptOwner.text"])
        assert.are.equal(1, #casts)
        assert.is_truthy(casts[1]:find("SEAT HAND-OFF", 1, true))
    end)
end)

-- =========================================================================
describe("S81 F-5 -- the menu button and toggle attribute writes", function()
    it("onLoad of a game in progress hides the Clash vs Bot button", function()
        local attrs = capture_attrs()
        stub(_G.JSON, "decode", function()
            return { current_phase = "action", round = 2 }
        end)
        onLoad("SAVED")
        assert.are.equal("false", attrs["engineVsBotMenu.active"])
    end)

    it("UI_Engine.update paints the toggle from the roster", function()
        local attrs = capture_attrs()
        State.bot_players = { player2 = true }
        UI_Engine.update()
        assert.are.equal("Blue: Bot (Normal)", attrs["engineBotToggleBtn.text"])
        State.bot_players = {}
        UI_Engine.update()
        assert.are.equal("Blue: Human", attrs["engineBotToggleBtn.text"])
    end)

    it("the toggle repaints its own label", function()
        _tts_mock.wait_time_defer(true)
        local attrs = capture_attrs()
        onBotSeatToggle()
        assert.are.equal("Blue: Bot (Normal)", attrs["engineBotToggleBtn.text"])
        onBotSeatToggle()
        assert.are.equal("Blue: Human", attrs["engineBotToggleBtn.text"])
    end)

    it("cancelSoloPlay brings the button back with the menu", function()
        local attrs = capture_attrs()
        cancelSoloPlay()
        assert.are.equal("true", attrs["engineVsBotMenu.active"])
    end)
end)

-- =========================================================================
describe("S81 F-6 -- who may flip the Blue toggle", function()
    before_each(function()
        _tts_mock.wait_time_defer(true)
    end)

    it("with two humans seated, Red cannot hand Blue's seat to the bot", function()
        State.hot_seat = false
        onBotSeatToggle({ color = "Red" })
        assert.is_false(State.is_bot("player2"))
        assert.are.equal(1, #lines_with("Only Blue can switch"))
        onBotSeatToggle({ color = "Blue" })
        assert.is_true(State.is_bot("player2"), "Blue may")
    end)

    it("...nor take it back from them", function()
        State.hot_seat = false
        State.bot_players = { player2 = true }
        onBotSeatToggle({ color = "Red" })
        assert.is_true(State.is_bot("player2"))
    end)

    it("one human at the table (hot seat) may flip it from Red", function()
        State.hot_seat = true
        onBotSeatToggle({ color = "Red" })
        assert.is_true(State.is_bot("player2"))
    end)

    it("the plain Clash button disarms a roster the TOGGLE armed", function()
        stub(Setup, "start_standard", function() end)
        onBotSeatToggle()
        assert.is_true(State.is_bot("player2"))
        setupVeteran()
        assert.is_false(State.is_bot("player2"))
        assert.is_false(Bot.vs_bot)
    end)
end)

-- =========================================================================
describe("S81 F-7 -- a vs-Bot save reloads as one; nothing else is saved", function()
    local function capture_save()
        local out = nil
        stub(_G.JSON, "encode", function(v)
            out = v
            return "ENC"
        end)
        onSave()
        return out
    end

    it("onSave writes the MODE flag beside State, never the roster", function()
        _tts_mock.wait_time_defer(true)
        Bot.set_mode(true)
        local data = capture_save()
        assert.is_true(data.vs_bot)
        assert.is_nil(data.bot_players)
        assert.is_nil(State.serialize().vs_bot, "not in the undo snapshot")
    end)

    it("S98: onSave carries the bot's in-flight piece record (Bot.after_load puts it back)", function()
        local rec = { guid = "abc123", kind = "carry", at = { 1, 2, 3 } }
        local real = Bot._flying_record
        Bot._flying_record = function()
            return rec
        end
        local data = capture_save()
        Bot._flying_record = real
        assert.are.same(rec, data.bot_flying)
    end)

    it("a hand-marked roster (the soak recipe) is not saved as a vs-Bot game", function()
        State.bot_players = { player1 = true, player2 = true }
        local data = capture_save()
        assert.is_nil(data.vs_bot)
        assert.is_true(data.bot_seats)
    end)

    it("onLoad of a vs-Bot game in progress re-arms Blue and the loop, and the bot answers the re-raise", function()
        _tts_mock.wait_time_defer(true)
        stub(_G.JSON, "decode", function()
            return { current_phase = "action", round = 2, vs_bot = true }
        end)
        onLoad("SAVED")
        assert.is_true(State.is_bot("player2"))
        assert.is_false(State.is_bot("player1"))
        assert.is_true(Bot._running)
        assert.is_true(Bot.vs_bot)
        assert.are.equal(1, #lines_with("Reloaded a Clash vs Bot game"))
        -- The reload's re-raise of Blue's step is the bot's to answer.
        local got = {}
        State.pending_decision = nil
        raise("mulligan", "player2", got)
        Bot._cooldown = 0
        assert.are.equal("acted", Bot.tick())
        assert.are.same({ "keep" }, got)
    end)

    it("a save that only had a hand-marked bot says the seats are off", function()
        stub(_G.JSON, "decode", function()
            return { current_phase = "action", round = 2, bot_seats = true }
        end)
        onLoad("SAVED")
        assert.is_false(State.is_bot("player2"))
        assert.are.equal(1, #lines_with("bot seats are off after a reload; use the HUD Blue toggle to re-arm"))
    end)

    it("a vs-Bot save from before Start the Game re-arms nothing", function()
        stub(_G.JSON, "decode", function()
            return { current_phase = "setup", setup_started = false, vs_bot = true }
        end)
        onLoad("SAVED")
        assert.is_false(State.is_bot("player2"))
    end)
end)

-- =========================================================================
describe("S81 F-8 -- the lone human is seated at Red", function()
    before_each(function()
        _tts_mock.wait_time_defer(true)
        stub(Setup, "start_standard", function() end)
    end)

    it("a click from Blue moves the human to Red through the engine's seat switch", function()
        local calls = {}
        stub(Bridge, "switch_seat_for_player", function(pk)
            table.insert(calls, pk)
        end)
        setupVsBot({ color = "Blue" })
        assert.are.same({ "player1" }, calls)
    end)

    it("a click from Red moves nobody", function()
        local calls = {}
        stub(Bridge, "switch_seat_for_player", function(pk)
            table.insert(calls, pk)
        end)
        setupVsBot({ color = "Red" })
        assert.are.same({}, calls)
    end)

    it("Red already taken: nobody is moved, one amber warning", function()
        local calls = {}
        stub(Bridge, "switch_seat_for_player", function(pk)
            table.insert(calls, pk)
        end)
        stub(
            _G,
            "Player",
            setmetatable({}, {
                __index = function(_, color)
                    return { color = color, seated = (color == "Red"), changeColor = function() end }
                end,
            })
        )
        setupVsBot({ color = "Blue" })
        assert.are.same({}, calls)
        assert.are.equal(1, #lines_with("never sit at Blue"))
    end)
end)

-- =========================================================================
describe("S81 F-9 -- run_test stops a live bot loop and restores it", function()
    it("the loop is off inside the run and back on after", function()
        _tts_mock.wait_time_defer(true)
        Bot.start()
        local inside = nil
        TestRunner.register("_s81_f9_probe", function()
            inside = Bot._running
        end)
        TestRunner.run("_s81_f9_probe")
        TestRunner._tests["_s81_f9_probe"] = nil
        assert.is_false(inside)
        assert.is_true(Bot._running)
    end)

    it("a loop that was not running stays off", function()
        TestRunner.register("_s81_f9_probe", function() end)
        TestRunner.run("_s81_f9_probe")
        TestRunner._tests["_s81_f9_probe"] = nil
        assert.is_false(Bot._running)
    end)
end)

-- =========================================================================
describe("S81 F-10 -- refusal lines: one per drag, one per bot placement turn", function()
    it("a human dragging the bot's active unit gets ONE line, not two", function()
        State.current_phase = "action"
        State.bot_players = { player2 = true }
        State.add_test_unit({ unit_id = "b1", owner = "player2", position = { 0, 1, 0 } })
        State.units.b1.guid = "g_b1"
        State.current_activation = { unit_id = "b1", ap = 2 }
        State.pending_decision = {
            type = "action_choose_action",
            player_key = "player2",
            context = { unit_id = "b1", ap = 2 },
            callback = function() end,
        }
        local obj = {
            type = "Figurine",
            getGUID = function()
                return "g_b1"
            end,
            getPosition = function()
                return { x = 3, y = 1, z = 0 }
            end,
            setPositionSmooth = function() end,
            setPosition = function() end,
            getName = function()
                return "b1"
            end,
        }
        onObjectDrop("Red", obj)
        local bot_lines = lines_with("Blue (Bot)")
        assert.are.equal(1, #bot_lines, table.concat(said, " // "))
        assert.are.equal(0, #lines_with("belongs to Blue (Bot)"))
    end)

    it("every bot placement turn gets its own line", function()
        State.bot_players = { player2 = true }
        State.placement = { stage = "husks", turn = 2, _stage_placements = 0, _drops_open = true }
        UI_Decision.note_bot_click("player2")
        UI_Decision.note_bot_click("player2")
        assert.are.equal(1, #lines_with("belongs to Blue (Bot)"), "one line per turn")
        -- Red places, then it is the bot's turn again: the count moved.
        State.placement._stage_placements = 2
        UI_Decision.note_bot_click("player2")
        assert.are.equal(2, #lines_with("belongs to Blue (Bot)"))
    end)
end)

-- =========================================================================
describe("S81 F-11 -- a Frenzied unit offers its charge first", function()
    it("charge ahead of an attack, and even below the menu's AP gate", function()
        State.current_phase = "action"
        State.add_test_unit({ unit_id = "fz", owner = "player2", position = { 0, 1, 0 }, stats = { spd = 6 } })
        State.add_test_unit({ unit_id = "en", owner = "player1", position = { 1.5, 1, 0 } })
        State.current_activation = { unit_id = "fz", ap = 1 }
        stub(Actions, "frenzied_charge_required", function(uid)
            return uid == "fz"
        end)
        stub(Actions, "has_ap", function(n)
            return (State.current_activation.ap or 0) >= n
        end)
        stub(Phases, "_get_valid_attack_targets", function()
            return { { unit_id = "en", attack_type = "melee" } }
        end)
        stub(Engagement, "is_engaged", function()
            return false
        end)
        stub(Engagement, "update", function() end)
        stub(Movement, "validate_charge", function()
            return { valid = true }
        end)
        -- S89 fixture amendment: the landing point below is a stub (not a
        -- point the real charge door would accept from here), and since S89
        -- the bot also asks that door (Phases._charge_landing) before it
        -- offers a charge -- so the door is stubbed to agree with the stub.
        stub(Phases, "_charge_landing", function()
            return { valid = true }
        end)
        stub(Movement, "charge_landing_point", function()
            return { 1, 1, 0 }
        end)
        local d = { type = "action_choose_action", player_key = "player2", context = { unit_id = "fz", ap = 1 } }
        local answers = Bot.action_answers(d)
        assert.are.equal("charge", answers[1].value.action)
        assert.are.equal("charge en", answers[1].label)
    end)
end)

-- =========================================================================
describe("S81 F-12 -- the move sampler's cost", function()
    local function menu_with(targets)
        State.current_phase = "action"
        State.add_test_unit({ unit_id = "u", owner = "player2", position = { 0, 1, 0 }, stats = { spd = 6 } })
        State.add_test_unit({ unit_id = "e", owner = "player1", position = { 10, 1, 0 } })
        State.current_activation = { unit_id = "u", ap = 2 }
        stub(Phases, "_get_valid_attack_targets", function()
            return targets
        end)
        stub(Engagement, "is_engaged", function()
            return false
        end)
        local n = 0
        stub(Bot, "sample_moves", function()
            n = n + 1
            return {}
        end)
        Bot.action_answers({
            type = "action_choose_action",
            player_key = "player2",
            context = { unit_id = "u", ap = 2 },
        })
        return n
    end

    it("no sampling when an attack is legal (the menu takes the attack)", function()
        assert.are.equal(0, menu_with({ { unit_id = "e", attack_type = "ranged" } }))
    end)

    it("...and sampling when none is (the control)", function()
        assert.are.equal(1, menu_with({}))
    end)

    it("a watchdog attempt on the SAME table reuses that table's answers", function()
        State.bot_players = { player2 = true }
        local n = 0
        local real = Bot.answers
        stub(Bot, "answers", function(item)
            n = n + 1
            return real(item)
        end)
        local got = {}
        raise("deaths_whisper", "player2", got, { reraise = "same" })
        assert.are.equal("acted", Bot.tick())
        for _ = 1, Bot.WATCH_TICKS - 1 do
            Bot.tick()
        end
        assert.are.equal("acted", Bot.tick())
        assert.are.equal(2, #got)
        assert.are.equal(1, n, "computed once for the table")
    end)
end)

-- =========================================================================
describe("S81 F-13 -- deploy points are re-checked with the real standee", function()
    local placed, returned, standee_moves

    before_each(function()
        State.current_phase = "deploy"
        State.round = 1
        State.bot_players = { player2 = true }
        State.deployment_zone = { player1 = 4, player2 = 1 }
        State.deploy_state = { sub_phase = "placing", staged = { player1 = {}, player2 = { { card_name = RAIDER } } } }
        placed, returned, standee_moves = {}, {}, {}
        local standee = {
            getGUID = function()
                return "g_std"
            end,
            setPosition = function(p)
                table.insert(standee_moves, p)
            end,
        }
        stub(Bridge, "claim_standee_for_card", function(_, _, _, cb)
            cb(true, "g_std")
        end)
        stub(_G, "getObjectFromGUID", function(g)
            return g == "g_std" and standee or nil
        end)
        stub(Bridge, "return_standee_to_origin", function(g)
            table.insert(returned, g)
            return true
        end)
    end)

    local function pending_place(bind)
        local d
        d = {
            type = "deploy_place",
            player_key = "player2",
            context = {},
            callback = function(choice)
                table.insert(placed, choice)
                if bind then
                    State.add_test_unit({ unit_id = "dep", owner = "player2", position = choice.position })
                    State.units.dep.guid = "g_std"
                end
            end,
        }
        State.pending_decision = d
        return d
    end

    it("a point the real base does not fit moves the standee to one it does", function()
        local first = Bot.deploy_points("player2", RAIDER, 1)[1]
        assert.is_truthy(first, "PRECONDITION: a legal point with the fallback base")
        local real_validate = Bridge.validate_placement
        stub(Bridge, "validate_placement", function(pk, p, obj, name)
            if obj and p[1] == first[1] and p[3] == first[3] then
                return false, "spec: the real base overhangs"
            end
            return real_validate(pk, p, obj, name)
        end)
        local d = pending_place(true)
        local ans = Bot.decision_answers(d)[1]
        ans.deliver(d)
        assert.are.equal(1, #placed)
        assert.is_false(placed[1].position[1] == first[1] and placed[1].position[3] == first[3])
        assert.are.equal(1, #standee_moves, "the standee went to the new point")
        assert.are.same({}, returned, "a bound standee stays")
    end)

    it("S98 fix round (drift 2): a claim flight still in the air is REDIRECTED, never teleported", function()
        local first = Bot.deploy_points("player2", RAIDER, 1)[1]
        local real_validate = Bridge.validate_placement
        stub(Bridge, "validate_placement", function(pk, p, obj, name)
            if obj and p[1] == first[1] and p[3] == first[3] then
                return false, "spec: the real base overhangs"
            end
            return real_validate(pk, p, obj, name)
        end)
        for _, flying in ipairs({ true, false }) do
            placed, standee_moves = {}, {}
            local redirected = {}
            stub(Bridge, "retarget_claimed_standee", function(g, p)
                table.insert(redirected, { g, p[1], p[3] })
                return flying
            end)
            local d = pending_place(false)
            Bot.decision_answers(d)[1].deliver(d)
            assert.are.equal(1, #placed)
            local at = placed[1].position
            assert.are.same({ { "g_std", at[1], at[3] } }, redirected, "asked to redirect to the new point")
            -- in the air: the flight goes there; no flight: set directly
            assert.are.equal(flying and 0 or 1, #standee_moves, "flying=" .. tostring(flying))
        end
    end)

    it("no point fits the real base: the standee goes back and nothing is sent", function()
        stub(Bridge, "validate_placement", function(_, _, obj)
            return obj == nil, "spec"
        end)
        local d = pending_place(true)
        Bot.decision_answers(d)[1].deliver(d)
        assert.are.same({}, placed)
        assert.are.same({ "g_std" }, returned)
    end)

    it("a placement the engine did not bind sends the standee back", function()
        stub(Bridge, "validate_placement", function()
            return true
        end)
        local d = pending_place(false)
        Bot.decision_answers(d)[1].deliver(d)
        assert.are.equal(1, #placed)
        assert.are.same({ "g_std" }, returned)
    end)
end)

-- =========================================================================
describe("S81 F-14 -- the same table is never re-sent answer #1", function()
    it("after WATCH_TICKS with the fingerprint moved, the next answer is #2", function()
        State.bot_players = { player2 = true }
        local got = {}
        raise("deaths_whisper", "player2", got, { reraise = "same" })
        assert.are.equal("acted", Bot.tick())
        State.players.player1.echo = State.players.player1.echo + 2 -- an async claim landed
        for _ = 1, Bot.WATCH_TICKS - 1 do
            assert.are.equal("waiting", Bot.tick())
        end
        assert.are.equal("acted", Bot.tick())
        assert.are.same({ { place = "top" }, { place = "bottom" } }, got)
    end)
end)

-- =========================================================================
describe("S81 F-15 -- a die table that stays pending", function()
    it("gets DIE_REROLL_CAP re-rolls, then ONE stop line and no more rolls", function()
        State.bot_players = { player2 = true }
        local got = {}
        raise("die_roll", "player2", got, { reraise = "same" })
        assert.are.equal("acted", Bot.tick())
        for _ = 1, Bot.DIE_REROLL_CAP do
            for _ = 1, Bot.WATCH_TICKS - 1 do
                assert.are.equal("waiting", Bot.tick())
            end
            assert.are.equal("acted", Bot.tick())
        end
        for _ = 1, Bot.WATCH_TICKS - 1 do
            Bot.tick()
        end
        assert.are.equal("stuck", Bot.tick())
        for _ = 1, 20 do
            Bot.tick()
        end
        assert.are.equal(1 + Bot.DIE_REROLL_CAP, #got)
        local l = lines_with("[Bot] stuck on die_roll")
        assert.are.equal(1, #l)
        assert.is_truthy(l[1]:find("d20 was rolled", 1, true))
    end)
end)

-- =========================================================================
describe("S81 F-16 -- the bid card", function()
    it("is placed face-down, and its GUID is remembered as the bot's own", function()
        State.bot_players = { player2 = true }
        State.players.player2.hand = { "Drown in Oblivion" }
        local rot, rot_at_enter = nil, nil
        local card = {
            type = "Card",
            getGUID = function()
                return "g_bid"
            end,
            setRotation = function(r)
                rot = r
            end,
            setPosition = function() end,
        }
        stub(Bot, "find_card_object", function()
            return card
        end)
        stub(Bridge, "_bid_zone_guids", { player1 = "g_zone" })
        -- S98: the card is carried (Bot._fly re-resolves its GUID before
        -- every write), so it resolves like a live card.
        stub(_G, "getObjectFromGUID", function(g)
            if g == "g_bid" then
                return card
            end
            return g == "g_zone" and {} or nil
        end)
        stub(_G, "onObjectEnterZone", function()
            rot_at_enter = rot
        end)
        local got = {}
        local d = raise("setup_bid", "player2", got)
        Bot.decision_answers(d)[1].deliver(d)
        assert.is_truthy(rot_at_enter, "rotated before the zone event")
        assert.are.equal(180, rot_at_enter[3] or rot_at_enter.z)
        assert.is_true(Bot.is_own_bid_card(card))
    end)

    it("the zone's later event for the bot's own card prints no 'not your card'", function()
        State.bot_players = { player2 = true }
        local card = {
            type = "Card",
            getGUID = function()
                return "g_bid"
            end,
        }
        local zone = {
            getGUID = function()
                return "g_zone"
            end,
        }
        stub(Bridge, "get_bid_zone_player", function()
            return "player1"
        end)
        stub(Bridge, "detect_zone_card", function()
            return "Drown in Oblivion", "player2"
        end)
        State.pending_decision = { type = "setup_bid", player_key = "player1", context = {}, callback = function() end }
        onObjectEnterZone(zone, card)
        assert.are.equal(1, #lines_with("not your card"), "PRECONDITION: a card the bot did not bid is refused")
        Bot._own_bid_guids = { g_bid = "player2" }
        onObjectEnterZone(zone, card)
        assert.are.equal(1, #lines_with("not your card"), "the bot's own card is silent")
    end)
end)

-- =========================================================================
describe("S81 F-17 -- tidy-up", function()
    it("Cleave's free attack is taken at the best listed target, decline behind it", function()
        local d = {
            type = "cleave_attack",
            player_key = "player2",
            context = { unit_id = "a", targets = { { unit_id = "t1", attack_type = "melee" } } },
        }
        assert.are.same({ target_id = "t1", attack_type = "melee" }, Bot.choose(d))
        local answers = Bot.decision_answers(d)
        assert.are.equal("decline", answers[2].value)
    end)

    it("concurrent_trigger_side has no dead SPECIFIC answer; the census entry is generic", function()
        assert.is_nil(Bot.SPECIFIC.concurrent_trigger_side)
        assert.is_truthy(Bot.GENERIC.concurrent_trigger_side)
        assert.is_truthy(Bot.GENERIC.proactive_swift_window)
    end)
end)
