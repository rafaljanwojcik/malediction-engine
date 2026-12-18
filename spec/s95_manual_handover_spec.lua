-- S95 B2 (docs/progress/phase_3g.md, ruling R-9): "Switch to manual play".
--
-- A one-way, mid-game hand-over from the rules engine to the official mod's
-- hand-played Clash, for two-human games only. What each block pins, and the
-- production change that turns it red:
--   (a) visibility   -- the button shown with a bot seat (drop the bot term of
--                       EngineMode.handover_refusal) or with no game (drop the
--                       engine_game_in_progress term);
--   (b) refusals     -- each refusal key, and a refusal that opens the confirm
--                       or hands over anyway;
--   (c) the confirm  -- the question text, Keep the engine changes nothing;
--   (d) the hand-over -- each observable effect, one removal class per example,
--                       and no game piece destroyed;
--   (e) the author   -- the REAL mod_extracts/global_script.lua: its onSave
--                       and its endRound carry on from the handed-over round.
require("spec.tts_mock")
require("lua.config")
require("lua.cards")
require("lua.state")
require("lua.events")
require("lua.effects.registry")
require("lua.effects.stat_mods")
require("lua.phases")
require("lua.movement")
require("lua.geometry")
require("lua.engagement")
require("lua.combat")
require("lua.effects.templates")
require("lua.effects.resolution")
require("lua.actions")
require("lua.endgame")
require("lua.effects.spells")
require("lua.effects.spells_swift")
require("lua.effects.legacies")
require("lua.terrain")
require("lua.placement")
require("lua.bridge")
require("lua.bidding")
require("lua.hud_compat")
require("lua.ui")
require("lua.setup")

local ENGINE_MODE_PATH = "lua/engine_mode.lua"
local AUTHOR_PATH = "mod_extracts/global_script.lua"
local BLOCK_HEAD = "do local _ENV = EngineMode.author_env()\n"
local BLOCK_TAIL = "\nend"

local CHAT_R3 = "[Engine] Rules engine switched off: this game continues by hand from round 3. "
    .. "HP bars, trackers and End Round now work by hand."
local CONFIRM_R3 = "Switch this game to manual play? The rules engine turns off and you continue by hand "
    .. "from round 3. This cannot be undone."

local function read_file(path)
    local f = assert(io.open(path, "rb"), "cannot open " .. path)
    local s = f:read("*a")
    f:close()
    return s
end

-- Globals this file writes that the mock's snapshot does not cover.
local TOUCHED = { "EngineMode", "engineEnabled", "dialogBoxVersion" }
local saved_globals

-- ---------------------------------------------------------------------------
-- A recording world
-- ---------------------------------------------------------------------------
local world, destroyed, attrs, said, vector_calls

local function obj(guid, name, opts)
    opts = opts or {}
    local o = {
        guid = guid,
        _locks = {},
        _vars = {},
        _labels = {},
        _removed = {},
        _cleared = 0,
        _buttons = opts.buttons or {},
        _x = opts.x or 0,
    }
    o.getGUID = function()
        return guid
    end
    o.getName = function()
        return name
    end
    o.getPosition = function()
        return { x = o._x, y = 1, z = 0 }
    end
    o.getGMNotes = function()
        return opts.gm or ""
    end
    o.setLock = function(v)
        table.insert(o._locks, v)
    end
    o.getLock = function()
        return o._locks[#o._locks] == true
    end
    o.setVar = function(k, v)
        o._vars[k] = v
    end
    o.getVar = function(k)
        return o._vars[k]
    end
    o.call = function() end
    o.editButton = function(p)
        o._labels[p.index] = p.label
    end
    o.getButtons = function()
        return o._buttons
    end
    o.removeButton = function(i)
        table.insert(o._removed, i)
    end
    o.clearButtons = function()
        o._cleared = o._cleared + 1
    end
    o.createButton = function() end
    o.isDestroyed = function()
        return false
    end
    o.destruct = function()
        table.insert(destroyed, guid)
    end
    o.setRotationSmooth = function() end
    o.getObjects = function()
        return {}
    end
    o.tag = opts.tag or "Generic"
    o.type = opts.tag or "Generic"
    world[guid] = o
    return o
end

local function install_world()
    world, destroyed, attrs, said, vector_calls = {}, {}, {}, {}, {}
    _G.getObjectFromGUID = function(g)
        return world[g]
    end
    _G.getAllObjects = function()
        local out = {}
        for _, o in pairs(world) do
            table.insert(out, o)
        end
        return out
    end
    _G.destroyObject = function(o)
        local g = o.getGUID()
        table.insert(destroyed, g)
        world[g] = nil
    end
    _G.UI.setAttribute = function(id, attr, value)
        attrs[id .. "." .. attr] = value
    end
    _G.printToAll = function(msg)
        table.insert(said, msg)
    end
    _G.Global.setVectorLines = function(lines)
        table.insert(vector_calls, lines)
    end
end

local function said_line(text)
    for _, s in ipairs(said) do
        if s == text then
            return true
        end
    end
    return false
end

local function was_destroyed(guid)
    for _, g in ipairs(destroyed) do
        if g == guid then
            return true
        end
    end
    return false
end

local function last_lock(guid)
    local o = world[guid]
    return o and o._locks[#o._locks]
end

-- The game pieces of the seeded game, which must all survive.
local PIECES = { "std1", "card1", "att1", "rel1", "husk1", "husk2", "disp1", "tok1", "trR", "trB", "ter1", "bf" }

---A two-human engine game in round 3 with one of everything the hand-over
---reaches. EngineMode is ON.
local function seed_game()
    State.init()
    Setup._pristine_events = Events.snapshot()
    State.round = 3
    State.current_phase = "action"
    State.setup_started = true
    State.players.player1.echo = 14
    State.players.player1.mastery = 3
    State.players.player2.echo = 7
    State.players.player2.mastery = 12

    obj("std1", "Some Unit", {
        buttons = {
            { index = 0, click_function = "onUnitActivateClick" },
            { index = 1, click_function = HudCompat.ACTIVATED_LABEL_CLICK_FN },
        },
    })
    obj("card1", "Some Unit", { tag = "Card" })
    obj("att1", "Some Item", { tag = "Card" })
    obj("rel1", "Some Relic", { tag = "Card" })
    obj("husk1", "Husk")
    obj("husk2", "Husk")
    obj("disp1", "Display Relic", { tag = "Card" })
    obj("tok1", "Initiative")
    obj("trR", "Mastery Tracker (Red)")
    obj("trB", "Mastery Tracker (Blue)")
    obj("ter1", "Terrain", { tag = "Tile" })
    obj("bf", "Battlefield", { tag = "Tile" })
    obj("lbl1", "Discard (Red)")
    obj("zone1", "")

    State.units.u1 = {
        unit_id = "u1",
        owner = "player1",
        card_name = "Some Unit",
        guid = "std1",
        card_guid = "card1",
        attachment_guids = { "att1" },
        relic_card_guid = "rel1",
    }
    State.husks.husk_1 = { guid = "husk1", active = true }
    State.husk_tray = { husk2 = { position = { x = 0, y = 1, z = 0 } } }
    State.relic_display_guids = { ["Display Relic"] = "disp1" }
    State.terrain_pieces = { t1 = { guid = "ter1" } }
    Config.GUIDS.initiative_token_active = "tok1"
    Config.GUIDS.red_tracker_active = "trR"
    Config.GUIDS.blue_tracker_active = "trB"
    Config.GUIDS.battlefield = "bf"
    Bridge._pile_label_guids = { discard_p1 = "lbl1" }
    Bridge._bid_zone_guids = { player1 = "zone1", player2 = "zone1" }
    Bridge._unit_buttons = { { guid = "std1", unit_id = "u1", btn_type = "activate" } }

    State.pending_decision = { type = "mulligan", player_key = "player1" }
    State._decision_queue = { { type = "deploy_order", player_key = "player2" } }
    ResolutionStack._stack = { { type = "spell", source_id = "s1" } }
    Combat._roll_waiters = { player1 = function() end }

    -- A layer _render_overlays draws whatever the reset turns off, so only the
    -- hand-over's own final clear can leave the channel empty.
    _G.DebugOverlay = {
        _render_active_lines = function()
            return { { points = { { 0, 1, 0 }, { 1, 1, 0 } } } }
        end,
    }
    _G.Flow = { _record = { pending = { type = "mulligan" } }, _bid_settled = true, _door_skipped = {} }

    EngineMode.enabled = true
    _G.engineEnabled = true
end

before_each(function()
    _tts_mock.snapshot()
    saved_globals = {}
    for _, n in ipairs(TOUCHED) do
        saved_globals[n] = { v = rawget(_G, n) }
    end
    _G.EngineMode = nil
    dofile(ENGINE_MODE_PATH)
    install_world()
end)

after_each(function()
    local author = EngineMode and EngineMode.author
    for _, n in ipairs(TOUCHED) do
        rawset(_G, n, saved_globals[n].v)
    end
    if author then
        for k in pairs(author) do
            if saved_globals[k] == nil and type(k) == "string" and type(author[k]) == "function" then
                rawset(_G, k, nil)
            end
        end
    end
    _tts_mock.restore()
end)

-- ===========================================================================
describe("S95 B2 manual play: (a) the button's visibility", function()
    it("shows in a two-human engine game (UI_Engine.update paints it on)", function()
        seed_game()
        assert.is_true(UI_Engine.manual_play_available())
        UI_Engine.update()
        assert.are.equal("true", attrs["engineManualToggle.active"])
    end)

    it("hides with a bot seat on the roster", function()
        seed_game()
        State.bot_players.player2 = true
        assert.is_false(UI_Engine.manual_play_available())
        UI_Engine.update()
        assert.are.equal("false", attrs["engineManualToggle.active"])
    end)

    it("hides in vs-Bot mode even before the roster is marked", function()
        seed_game()
        _G.Bot = _G.Bot or {}
        Bot.vs_bot = true
        assert.is_false(UI_Engine.manual_play_available())
    end)

    it("hides with no engine game in progress", function()
        State.init()
        EngineMode.enabled = true
        assert.is_false(UI_Engine.manual_play_available())
        UI_Engine.update()
        assert.are.equal("false", attrs["engineManualToggle.active"])
    end)

    it("hides with the engine off", function()
        seed_game()
        EngineMode.enabled = false
        assert.is_false(UI_Engine.manual_play_available())
    end)

    it("the HUD toggle to Bot hides it at once", function()
        seed_game()
        attrs["engineManualToggle.active"] = "true"
        _G.Bot = nil
        onBotSeatToggle(nil)
        assert.is_true(State.is_bot("player2"))
        assert.are.equal("false", attrs["engineManualToggle.active"])
    end)

    it("is declared as the last row of the left column, hidden, with its handler", function()
        local xml = UI_Engine.get_xml()
        local at = xml:find('<Panel id="engineManualToggle"', 1, true)
        assert.is_truthy(at)
        local panel = xml:sub(at, xml:find("</Panel>", at, true))
        -- S262 follow-up: the four-row layout's last row (spec/s262_cues_spec.lua)
        assert.is_truthy(panel:find('offsetXY="-198 -90"', 1, true))
        assert.is_truthy(panel:find('active="false"', 1, true))
        assert.is_truthy(panel:find('onClick="onManualPlayClick"', 1, true))
        assert.is_function(_G.onManualPlayClick)
        assert.is_function(_G.onManualPlayConfirm)
        assert.is_function(_G.onManualPlayCancel)
    end)
end)

-- ===========================================================================
describe("S95 B2 manual play: (b) the refusals", function()
    it("refuses with a bot seat: one chat line, no confirm, no hand-over", function()
        seed_game()
        State.bot_players.player2 = true
        _G.onManualPlayClick(nil)
        assert.is_true(said_line(EngineMode.HANDOVER_REFUSALS.bot))
        assert.are_not.equal("true", attrs["engineManualConfirm.active"])
        local ok, why = EngineMode.handover_to_manual()
        assert.is_false(ok)
        assert.are.equal("bot", why)
        assert.is_true(EngineMode.enabled)
        assert.is_not_nil(State.pending_decision, "a refusal must change nothing")
    end)

    it("refuses with no game in progress", function()
        State.init()
        EngineMode.enabled = true
        assert.are.equal("not_in_game", EngineMode.handover_refusal())
        _G.onManualPlayClick(nil)
        assert.is_true(said_line(EngineMode.HANDOVER_REFUSALS.not_in_game))
        assert.are_not.equal("true", attrs["engineManualConfirm.active"])
    end)

    it("refuses with the engine already off", function()
        seed_game()
        EngineMode.enabled = false
        assert.are.equal("engine_off", EngineMode.handover_refusal())
    end)

    it("refuses once the game is over", function()
        seed_game()
        State.game_result = { winner = "player1", reason = "mastery" }
        assert.are.equal("game_over", EngineMode.handover_refusal())
    end)

    it("a STUCK drain latch never blocks the hand-over, and the hand-over clears it (F1)", function()
        seed_game()
        State._draining_decision_queue = true
        State._auto_resolve_depth = 1
        assert.is_nil(EngineMode.handover_refusal())
        assert.is_true(UI_Engine.manual_play_available())
        _G.onManualPlayClick(nil)
        assert.are.equal("true", attrs["engineManualConfirm.active"])
        _G.onManualPlayConfirm(nil)
        assert.is_false(EngineMode.enabled)
        assert.is_true(said_line(CHAT_R3))
        assert.is_false(State._draining_decision_queue)
        assert.are.equal(0, State._auto_resolve_depth)
    end)

    it("a nil phase (State not yet past init) also refuses as in_setup (F11, the nil half)", function()
        seed_game()
        State.current_phase = nil
        assert.are.equal("in_setup", EngineMode.handover_refusal())
    end)

    it("refuses during the setup phase, and the button hides (F11)", function()
        seed_game()
        State.current_phase = "setup"
        assert.is_true(UI_Engine.engine_game_in_progress(), "setup_started: a game is in progress")
        assert.are.equal("in_setup", EngineMode.handover_refusal())
        assert.is_false(UI_Engine.manual_play_available())
        UI_Engine.update()
        assert.are.equal("false", attrs["engineManualToggle.active"])
        _G.onManualPlayClick(nil)
        assert.is_true(said_line("[Engine] Manual play is available once the game has started."))
        assert.are_not.equal("true", attrs["engineManualConfirm.active"])
        assert.is_true(EngineMode.enabled)
    end)

    it("a Grey spectator's click or confirm gets one chat line and nothing else (F10)", function()
        seed_game()
        State.hot_seat = false
        local grey = { color = "Grey" }
        _G.onManualPlayClick(grey)
        assert.is_true(said_line(UI_Engine.MANUAL_SEAT_REFUSAL))
        assert.are_not.equal("true", attrs["engineManualConfirm.active"])
        _G.onManualPlayClick({ color = "Red" })
        assert.are.equal("true", attrs["engineManualConfirm.active"])
        said = {}
        _G.onManualPlayConfirm(grey)
        assert.are.same({ UI_Engine.MANUAL_SEAT_REFUSAL }, said)
        assert.is_true(EngineMode.enabled)
        assert.are.equal("true", attrs["engineManualConfirm.active"], "the seated players' confirm stays up")
        _G.onManualPlayConfirm({ color = "Blue" })
        assert.is_false(EngineMode.enabled)
    end)

    it("a spectator is refused in hot seat too: only the two seat colours act (F10)", function()
        seed_game()
        State.hot_seat = true
        _G.onManualPlayClick({ color = "White" })
        assert.is_true(said_line(UI_Engine.MANUAL_SEAT_REFUSAL))
        assert.are_not.equal("true", attrs["engineManualConfirm.active"])
    end)

    it("a new game closes the confirm, and a confirm from an earlier game refuses (F9)", function()
        seed_game()
        _G.onManualPlayClick(nil)
        assert.are.equal("true", attrs["engineManualConfirm.active"])
        Setup.reset_logical_state()
        assert.are.equal("false", attrs["engineManualConfirm.active"])
        -- A Yes still reaching the handler (the panel's attribute lags a frame)
        -- refuses even once the new game is in progress.
        seed_game()
        _G.onManualPlayConfirm(nil)
        assert.is_true(EngineMode.enabled)
        assert.is_true(said_line(UI_Engine.MANUAL_STALE_CONFIRM))
    end)

    it("a confirm opened in one game cannot hand over the next one (epoch, F9)", function()
        seed_game()
        _G.onManualPlayClick(nil)
        State.init() -- a new game: a new State._game_epoch
        State.current_phase = "action"
        State.setup_started = true
        _G.onManualPlayConfirm(nil)
        assert.is_true(EngineMode.enabled)
        assert.is_true(said_line(UI_Engine.MANUAL_STALE_CONFIRM))
    end)

    it("a confirm clicked after Blue became a bot refuses", function()
        seed_game()
        _G.onManualPlayClick(nil)
        assert.are.equal("true", attrs["engineManualConfirm.active"])
        State.bot_players.player2 = true
        _G.onManualPlayConfirm(nil)
        assert.is_true(EngineMode.enabled)
        assert.is_true(said_line(EngineMode.HANDOVER_REFUSALS.bot))
        assert.are.equal("false", attrs["engineManualConfirm.active"])
    end)
end)

-- ===========================================================================
describe("S95 B2 manual play: (c) the confirm", function()
    it("opens with the question naming the round, and Keep the engine changes nothing", function()
        seed_game()
        _G.onManualPlayClick(nil)
        assert.are.equal("true", attrs["engineManualConfirm.active"])
        assert.are.equal(CONFIRM_R3, attrs["engineManualConfirmText.text"])
        _G.onManualPlayCancel(nil)
        assert.are.equal("false", attrs["engineManualConfirm.active"])
        assert.is_true(EngineMode.enabled)
        assert.is_not_nil(State.pending_decision)
        assert.are.equal(0, #destroyed)
    end)

    it("declares the two buttons with their handlers", function()
        local xml = UI_Engine.get_xml()
        local at = xml:find('<Panel id="engineManualConfirm"', 1, true)
        assert.is_truthy(at)
        local panel = xml:sub(at)
        assert.is_truthy(panel:find('text="Switch to manual"%s+onClick="onManualPlayConfirm"'))
        assert.is_truthy(panel:find('text="Keep the engine"%s+onClick="onManualPlayCancel"'))
    end)
end)

-- ===========================================================================
describe("S95 B2 manual play: (d) the hand-over", function()
    local function hand_over()
        seed_game()
        Events.on("on_test_leak", function() end)
        _G.onManualPlayClick(nil)
        _G.onManualPlayConfirm(nil)
    end

    it("switches the engine off and prints the one chat line", function()
        hand_over()
        assert.is_false(EngineMode.enabled)
        assert.is_false(_G.engineEnabled)
        assert.is_true(EngineMode.handed_over)
        assert.is_true(said_line(CHAT_R3))
    end)

    it("clears the pending decision and the queue, and hides the HUD and the confirm", function()
        hand_over()
        assert.is_nil(State.pending_decision)
        assert.are.same({}, State._decision_queue)
        assert.are.equal("false", attrs["engineHud.active"])
        assert.are.equal("false", attrs["enginePrompt.active"])
        assert.are.equal("false", attrs["gameOverOverlay.active"])
        assert.are.equal("false", attrs["engineManualConfirm.active"])
        assert.are.equal("false", attrs["engineManualToggle.active"])
    end)

    it("keeps the HUD down afterwards until the engine is switched on again", function()
        hand_over()
        attrs["engineHud.active"] = nil
        UI_Engine.show()
        assert.is_nil(attrs["engineHud.active"], "a late tail brought the HUD back")
        EngineMode.set_enabled(true)
        assert.is_false(EngineMode.handed_over)
        UI_Engine.show()
        assert.are.equal("true", attrs["engineHud.active"])
    end)

    it("sets the author's variables (dialogBoxVersion mirrored to _G)", function()
        hand_over()
        local a = EngineMode.author
        assert.are.equal(3, a.currentRound)
        assert.are.equal("veteran", a.dialogBoxVersion)
        assert.are.equal("veteran", rawget(_G, "dialogBoxVersion"))
        assert.are.equal(world.trR, a.red_tracker)
        assert.are.equal(world.trB, a.blue_tracker)
        assert.are.equal("trR", a.red_tracker_guid)
        assert.are.equal("trB", a.blue_tracker_guid)
    end)

    it("shows the author's round tracker at the round play continues from", function()
        hand_over()
        assert.are.equal("true", attrs["roundTrackerPanel.active"])
        assert.are.equal("3", attrs["roundNumber.text"])
        assert.are.equal("true", attrs["playAgainPanel.active"])
        assert.are.equal("true", attrs["deckNewSpawnerPanel.active"])
        assert.are.equal("true", attrs["tooltipWindow.active"])
    end)

    it("resets the engine's logical state: no game in progress afterwards", function()
        hand_over()
        assert.is_false(UI_Engine.engine_game_in_progress())
        assert.are.equal(1, State.round)
        assert.is_nil(next(State.units))
        assert.is_nil(next(State.husks))
        assert.are.same({}, State.bot_players)
        assert.are.equal(0, ResolutionStack.depth())
        assert.are.same({}, Combat._roll_waiters)
        assert.is_nil(Events._handlers.on_test_leak and Events._handlers.on_test_leak[1], "Events not restored")
        for _, s in ipairs(said) do
            assert.is_nil(s:find("stranded resolution", 1, true), "an open frame reported as an engine bug")
        end
    end)

    it("removes the engine's buttons: unit buttons, the activated label, the battlefield's", function()
        hand_over()
        local removed = {}
        for _, i in ipairs(world.std1._removed) do
            removed[i] = true
        end
        assert.is_true(removed[0], "the Activate button stayed")
        assert.is_true(removed[1], "the engine's activated label stayed")
        assert.is_true(world.bf._cleared >= 1, "battlefield buttons stayed")
    end)

    it("destroys the engine's helper objects: a pile label and the bid zone", function()
        hand_over()
        assert.is_true(was_destroyed("lbl1"))
        assert.is_true(was_destroyed("zone1"))
        assert.are.same({}, Bridge._pile_label_guids)
        assert.is_nil(Bridge._bid_zone_guids.player1)
    end)

    it("drops the Flow reload record and stops an idle bot loop", function()
        local stopped = 0
        seed_game()
        _G.Bot = { _running = true, vs_bot = false }
        Bot.stop = function()
            stopped = stopped + 1
        end
        assert.is_true(EngineMode.handover_to_manual())
        assert.is_nil(Flow._record)
        assert.is_nil(Flow._bid_settled)
        assert.is_nil(Flow._door_skipped)
        assert.are.equal(1, stopped)
    end)

    it("clears the vector drawings, last", function()
        hand_over()
        assert.is_true(#vector_calls >= 1)
        assert.are.same({}, vector_calls[#vector_calls])
    end)

    it("unlocks what the engine locked: unit card, docked item, relic, display card, husks, token", function()
        -- Park every Wait.frames: the mock runs them inline, and the delayed
        -- second pass would otherwise stand in for a missing first one.
        _G.Wait.frames = function() end
        hand_over()
        for _, g in ipairs({ "card1", "att1", "rel1", "disp1", "husk1", "husk2", "tok1" }) do
            assert.are.equal(false, last_lock(g), g .. " left locked")
        end
        assert.is_nil(last_lock("ter1"), "terrain is the author's lock too and stays")
        assert.is_nil(last_lock("trR"), "trackers are the author's lock too and stay")
    end)

    it("unlocks again after the engine's own deferred relocks have fired", function()
        local deferred = {}
        _G.Wait.frames = function(fn, n)
            table.insert(deferred, { fn = fn, n = n })
        end
        hand_over()
        local pass
        for _, d in ipairs(deferred) do
            if d.n == Setup.HANDOVER_RELOCK_FRAMES then
                pass = d
            end
        end
        assert.is_truthy(pass, "no second unlock pass was scheduled")
        assert.is_true(Setup.HANDOVER_RELOCK_FRAMES > 60)
        world.card1.setLock(true) -- an engine relock 60 frames after a move
        pass.fn()
        assert.are.equal(false, last_lock("card1"))
    end)

    it("writes State's echo and mastery into the physical trackers", function()
        hand_over()
        local r, b = world.trR._vars, world.trB._vars
        assert.are.same(
            { count_left_echo = 1, count_right_echo = 4, count_left_mastery = 0, count_right_mastery = 3 },
            r
        )
        assert.are.same(
            { count_left_echo = 0, count_right_echo = 7, count_left_mastery = 1, count_right_mastery = 2 },
            b
        )
        assert.are.same({ [0] = "1", [1] = "4", [2] = "0", [3] = "3" }, world.trR._labels)
    end)

    it("finds a tracker by name when Config.GUIDS names a stale object (a reload)", function()
        seed_game()
        Config.GUIDS.red_tracker_active = "lbl1" -- resolves, but is not a tracker
        assert.are.equal(world.trR, Setup.find_mastery_tracker("Red"))
    end)

    it("replays the author's zone entry for every object in its zone, so standees get Save State (F12)", function()
        seed_game()
        local zone = obj("fa3e78", "")
        local s1, s2 = world.std1, obj("std2", "Other Unit")
        zone.getObjects = function()
            return { s1, s2 }
        end
        local seen = {}
        EngineMode.author.onObjectEnterZone = function(z, o)
            if o == s2 then
                error("one bad object must not stop the others")
            end
            seen[#seen + 1] = z.getGUID() .. ":" .. o.getGUID() .. ":" .. tostring(EngineMode.enabled)
        end
        _G.onManualPlayClick(nil)
        _G.onManualPlayConfirm(nil)
        assert.are.same({ "fa3e78:std1:false" }, seen)
        assert.is_true(said_line(CHAT_R3), "a throwing replay does not stop the hand-over")
    end)

    it("destroys no game piece", function()
        hand_over()
        for _, g in ipairs(PIECES) do
            assert.is_false(was_destroyed(g), g .. " was destroyed")
            assert.is_not_nil(world[g], g .. " is gone")
        end
    end)
end)

-- ===========================================================================
describe("S95 B2 manual play: (e) the REAL author carries on", function()
    local function load_real_author()
        local text = read_file(AUTHOR_PATH)
        local chunk = assert(load(BLOCK_HEAD .. text .. BLOCK_TAIL, "=global_script.lua", "t", _G))
        chunk()
    end

    local function token_json()
        local store, n = {}, 0
        _G.JSON = {
            encode = function(v)
                n = n + 1
                local tok = "<json#" .. n .. ">"
                store[tok] = v
                return tok
            end,
            decode = function(s)
                return store[s]
            end,
        }
    end

    it("onSave after a hand-over writes enabled = false and the author's round and trackers", function()
        load_real_author()
        token_json()
        seed_game()
        assert.is_true(EngineMode.handover_to_manual())
        local saved = JSON.decode(EngineMode.on_save())
        assert.is_false(saved.engine_mode.enabled)
        assert.is_nil(saved.engine)
        local a = JSON.decode(saved.author)
        assert.are.equal(3, a.saved_current_round)
        assert.are.equal("trR", a.saved_red_tracker_guid)
        assert.are.equal("trB", a.saved_blue_tracker_guid)
    end)

    it("the author's End Round continues from the handed-over round", function()
        load_real_author()
        seed_game()
        assert.is_true(EngineMode.handover_to_manual())
        local echo_calls = 0
        world.trR.call = function(fn)
            if fn == "changeValueRightEcho" then
                echo_calls = echo_calls + 1
            end
        end
        world["87675a"] = nil
        obj("87675a", "")
        obj("c475ba", "")
        EngineMode.author.endRound()
        assert.are.equal(4, EngineMode.author.currentRound)
        assert.are.equal("4", attrs["roundNumber.text"])
        assert.are.equal(8, echo_calls, "round 4 gains min(4 * 2, 10) = 8 echo")
    end)
end)
