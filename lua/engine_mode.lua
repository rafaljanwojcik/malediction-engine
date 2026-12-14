-- EngineMode: the official mod's author Global and this engine, side by side
-- (S95 Stage A, docs/progress/phase_3g.md rulings R-1..R-7).
--
-- The build no longer replaces the author's Global script. It ships it
-- VERBATIM (mod_extracts/global_script.lua) right after this module, as
--
--     do local _ENV = EngineMode.author_env()
--     <author text>
--     end
--
-- so every global the author writes lands in `EngineMode.author` instead of
-- `_G`, while its reads fall through to `_G` (TTS APIs, Wait, UI ...). Right
-- after that block the build calls `EngineMode.export_author()`, which binds the
-- author's names in `_G` before any engine module can fail to load. The last
-- line of the build is `EngineMode.install()`, which captures the engine's own
-- `_G` callbacks and rebinds every shared name and every TTS event to a
-- dispatcher that consults `EngineMode.enabled` (default `EngineMode.DEFAULT_ENABLED`).
--
-- Nothing here runs at module load but table definitions, so this file has no
-- load-order dependency: install() reads whatever the engine defined by then.
--
-- 🔴 One top-level local budget is shared by the whole concatenated build
-- (ui.lua's C#7 note). This module spends none: everything is a field.

EngineMode = {}

do
    ---What a table with no saved switch starts as. ON since the owner's call of
    ---2026-12-03 (it was OFF, release ruling R-3): the item is published as the
    ---rules engine, so a fresh table opens with it. A table saved with the
    ---switch off still loads with it off, and a non-Clash mode turns it off.
    EngineMode.DEFAULT_ENABLED = true

    ---Frames after onLoad at which the menu switch is painted again (see on_load).
    EngineMode.REPAINT_FRAMES = 30
    EngineMode.REPAINT_TIMEOUT_SECONDS = 60

    ---The switch. false = the official mod, unchanged; true = Clash 1v1 on the
    ---engine. Saved by onSave, restored by onLoad.
    EngineMode.enabled = EngineMode.DEFAULT_ENABLED

    ---The author's globals (its functions and its variables). Filled by the
    ---author block through the proxy author_env() returns.
    EngineMode.author = {}

    ---The engine's `_G` callbacks as they stood when install() ran, by name.
    EngineMode.engine = {}

    ---Author function names that the engine also defines but the routing table
    ---does not list -- a collision the measurement missed. Routed enabled ->
    ---engine, else author, and listed here for a probe. Empty when measured
    ---(2026-11-08, v14.2.2).
    EngineMode.collisions = {}

    ---Author globals mirrored into `_G` on every write, because something
    ---outside the author's script reads them there: 18 object scripts call
    ---`Global.getVar("dialogBoxVersion")`, and Global.getVar reads `_G`.
    EngineMode.MIRROR = { dialogBoxVersion = true }

    ---Route classes (R-4):
    ---  lifecycle    -- onLoad / onSave: the combined save, both sides;
    ---  both         -- the author's, then the engine's, whatever the switch;
    ---  author_then_engine -- the author's always, then the engine's only
    ---                  when enabled (onPlayerConnect: with the engine off the
    ---                  official mod prints no "[Engine]" line), then the
    ---                  bot-seat guard (`unseat_bot_colours`);
    ---  author       -- the author's always;
    ---  mode         -- a non-Clash mode: switch off (R-5), hide the vs-bot
    ---                  panel the author knows nothing of, then the author's;
    ---  intro_check  -- the Intro button: `mode` when both Red and Blue are
    ---                  seated (the author starts the intro at once); else only
    ---                  the vs-bot panel hide and the author's, which opens its
    ---                  solo-play confirm -- the switch goes off in
    ---                  confirmSoloPlay (`mode`), so Cancel leaves it as it was;
    ---  switch       -- enabled -> engine, else author;
    ---  engine_event -- the engine's when enabled, else nothing;
    ---  author_event -- the author's when disabled, else nothing;
    ---  engine_on    -- an engine-only button that starts an engine game: the
    ---                  switch goes on first, then the engine's.
    ---A route whose class names one side, with only the OTHER side defined,
    ---gets that other side ("a name with one side gets that side"); the event
    ---classes are the exception, they are what their name says.
    EngineMode.ROUTES = {
        onLoad = "lifecycle",
        onSave = "lifecycle",
        onPlayerConnect = "author_then_engine",
        closeMainMenuMenu = "both",
        cancelSoloPlay = "both",

        hideSplash = "author",
        hideTooltip = "author",
        learnRules = "author",
        learnTTS = "author",
        nextDialogBox = "author",
        skipDialogBox = "author",
        onPreconSelection = "author",

        setupIntroCheck = "intro_check",
        confirmSoloPlay = "mode",
        preconSelection = "mode",
        setupPrecon = "mode",
        setupAllegiance = "mode",
        setupNemesis = "mode",
        setupDominion = "mode",

        setupVeteran = "switch",
        showDeckSpawner = "switch",
        showNewDeckSpawner = "switch",
        playAgain = "switch",
        confirmPlayAgain = "switch",
        cancelPlayAgain = "switch",
        endRound = "switch",
        onObjectEnterZone = "switch",

        onChat = "engine_event",
        onObjectPickUp = "engine_event",
        onObjectDrop = "engine_event",
        onObjectRandomize = "engine_event",
        -- S193 review R-S2 (F1): a number typed on an engine die is refused
        -- for a non-owner online.
        onObjectNumberTyped = "engine_event",
        onPlayerChangeColor = "engine_event",
        onPlayerDisconnect = "engine_event",

        onObjectLeaveZone = "author_event",
        onUpdate = "author_event",

        setupVsBot = "engine_on",
        setupVsBotEasy = "engine_on",
        setupVsBotHard = "engine_on",
        setupTutorial = "engine_on",
        setupLessons = "engine_on", -- S244
    }

    ---Keys whose presence marks a decoded save as the official mod's own state
    ---(the author's onSave format: the mod file ships one in LuaScriptState).
    EngineMode.AUTHOR_SAVE_KEYS = {
        "saved_main_menu",
        "saved_round_tracker_panel",
        "saved_tooltip_window",
        "saved_play_again_panel",
        "saved_current_round",
    }

    ---Dispatchers install() has put in `_G`, so a second install() never
    ---captures one of its own as "the engine's".
    EngineMode._dispatchers = setmetatable({}, { __mode = "k" })

    ---A fresh author environment. Reads: the author's store, then `_G`.
    ---Writes: the store, and also `_G` for MIRROR keys. The proxy itself stays
    ---EMPTY so that every write, a repeated one included, reaches __newindex.
    ---@return table proxy to use as the author block's `_ENV`
    function EngineMode.author_env()
        local store = {}
        EngineMode.author = store
        return setmetatable({}, {
            __index = function(_, k)
                local v = store[k]
                if v ~= nil then
                    return v
                end
                return _G[k]
            end,
            __newindex = function(_, k, v)
                store[k] = v
                if EngineMode.MIRROR[k] then
                    _G[k] = v
                end
            end,
        })
    end

    ---The vs-bot panel is engine XML the author's menu code cannot see.
    ---@param on boolean
    function EngineMode._vs_bot_menu(on)
        if UI_Engine and UI_Engine.set_vs_bot_menu then
            UI_Engine.set_vs_bot_menu(on)
        end
    end

    ---Keep the Global variable `engineEnabled` (R-6) in step with the flag, for
    ---object scripts that read it with Global.getVar, and paint the menu switch.
    function EngineMode.refresh_ui()
        _G.engineEnabled = EngineMode.enabled == true
        if UI_Engine and UI_Engine.set_engine_switch then
            UI_Engine.set_engine_switch(EngineMode.enabled == true)
        end
    end

    ---The author's menu code shows and hides `mainMenu` but cannot see the
    ---engine's switch panel under it. These author-routed calls move the menu,
    ---so the panel follows: setupVeteran starts a hand-played Clash (hide), the
    ---author's confirmPlayAgain brings the menu back (show).
    EngineMode.AUTHOR_MENU_FOLLOW = { setupVeteran = false, confirmPlayAgain = true }

    ---Frames the author's confirmPlayAgain loading bar stays up (updateLoadingBar
    ---counts 1..100 one frame apart, then hides 5 frames later), plus a margin.
    EngineMode.AUTHOR_LOADING_FRAMES = 115

    ---Turn the engine on or off for this session. Switching on after a quiet
    ---(disabled) onLoad needs nothing more: the engine XML is always installed.
    ---@param on any truthy = on
    function EngineMode.set_enabled(on)
        local was = EngineMode.enabled == true
        EngineMode.enabled = on and true or false
        if EngineMode.enabled then
            -- A new engine game (the menu switch, a vs-bot button) is the only
            -- way back after a hand-over; the HUD may show again.
            EngineMode.handed_over = false
        end
        EngineMode.refresh_ui()
        if EngineMode.enabled and not was then
            EngineMode._on_switched_on()
        end
    end

    ---True once ModIntegrity.check_all has been scheduled in this session
    ---(main.lua's engine-on onLoad, or the first switch-on). Not saved.
    EngineMode.integrity_checked = false

    ---The switch went off -> on. A quiet (engine-off) onLoad skipped two things
    ---the engine needs: the live hot-seat map (Bridge.refresh_hot_seat, which
    ---prints an "[Engine]" line on a change) and, once per session, the
    ---mod-patch check -- deferred a frame as main.lua's onLoad does.
    function EngineMode._on_switched_on()
        local bridge = rawget(_G, "Bridge")
        if type(bridge) == "table" and type(bridge.refresh_hot_seat) == "function" then
            pcall(bridge.refresh_hot_seat)
        end
        local mi = rawget(_G, "ModIntegrity")
        -- Not in a release build (main.lua's onLoad says why, 2026-12-07).
        if
            rawget(_G, "MALEDICTION_RELEASE") ~= true
            and not EngineMode.integrity_checked
            and type(mi) == "table"
            and type(mi.check_all) == "function"
        then
            EngineMode.integrity_checked = true
            local function check()
                pcall(mi.check_all)
            end
            if Wait and Wait.frames then
                Wait.frames(check, 1)
            else
                check()
            end
        end
    end

    ---The colours of the seats the bot drives (`State.is_bot`, the roster every
    ---engine gate reads), by `State.players[pk].color`.
    ---@return table<string, boolean>
    function EngineMode.bot_colours()
        local out = {}
        local st = rawget(_G, "State")
        if type(st) ~= "table" or type(st.is_bot) ~= "function" or type(st.players) ~= "table" then
            return out
        end
        for _, pk in ipairs({ "player1", "player2" }) do
            local p = st.players[pk]
            if st.is_bot(pk) and type(p) == "table" and type(p.color) == "string" then
                out[p.color] = true
            end
        end
        return out
    end

    ---The chat line `unseat_bot_colours` prints.
    EngineMode.UNSEAT_CHAT = "[Engine] That seat is played by the bot, so you have been moved to Grey (spectator)."

    ---With the engine ON, the author's seating code (its onLoad and
    ---onPlayerConnect) seats a newcomer at any empty Red / Blue -- the bot's
    ---seat included, whose hand is the bot's (S81 F-8). Move every human found
    ---at a bot seat's colour to Grey and say so once. Never throws.
    ---@return integer moved
    function EngineMode.unseat_bot_colours()
        if EngineMode.enabled ~= true then
            return 0
        end
        local colours = EngineMode.bot_colours()
        if next(colours) == nil then
            return 0
        end
        local ok, players = pcall(function()
            return Player.getPlayers()
        end)
        if not ok or type(players) ~= "table" then
            return 0
        end
        local moved = 0
        for _, p in ipairs(players) do
            local okc, colour = pcall(function()
                return p.color
            end)
            if okc and colours[colour] and pcall(function()
                p.changeColor("Grey")
            end) then
                moved = moved + 1
            end
        end
        if moved > 0 and printToAll then
            printToAll(EngineMode.UNSEAT_CHAT, { r = 1, g = 0.7, b = 0.4 })
        end
        return moved
    end

    ---Both Red and Blue seated (the author's own setupIntroCheck test). False
    ---when the seat map cannot be read.
    ---@return boolean
    function EngineMode._both_seated()
        local ok, both = pcall(function()
            return Player.Blue.seated == true and Player.Red.seated == true
        end)
        return ok and both == true
    end

    -- =====================================================================
    -- S95 B2 (ruling R-9): hand a game in progress over to manual play.
    -- One-way, two humans only, behind the HUD's confirm (ui.lua).
    -- =====================================================================

    ---True from a hand-over until the engine is switched on again. While set
    ---(and the switch is off) UI_Engine.show refuses, so a deferred engine tail
    ---that outlived the reset cannot bring the HUD back over a hand-played game.
    EngineMode.handed_over = false

    ---The chat line for each refusal. A refusal shows nothing else.
    EngineMode.HANDOVER_REFUSALS = {
        engine_off = "[Engine] The rules engine is already off.",
        not_in_game = "[Engine] There is no engine game in progress to switch to manual play.",
        bot = "[Engine] Manual play is for two human players. Switch the bot seat back to Human first.",
        game_over = "[Engine] This game is over, so there is nothing left to switch.",
        in_setup = "[Engine] Manual play is available once the game has started.",
    }

    ---True when any seat is driven by the bot: the roster (`State.is_bot`,
    ---the predicate every engine gate reads) or the vs-Bot MODE flag.
    ---@return boolean
    function EngineMode.any_bot_seat()
        local st = rawget(_G, "State")
        if type(st) == "table" and type(st.is_bot) == "function" then
            if st.is_bot("player1") or st.is_bot("player2") then
                return true
            end
        end
        local bot = rawget(_G, "Bot")
        return type(bot) == "table" and bot.vs_bot == true
    end

    ---Why a hand-over cannot happen right now, or nil when it can. One of the
    ---HANDOVER_REFUSALS keys. Every in-flight thing a click can meet (a pending
    ---prompt, a die waiter, a confirm dialog, an open resolution frame) is
    ---dropped cleanly by the logical reset. There is deliberately NO
    ---"mid-resolution" refusal (S95 review F1): a click runs between frames, so
    ---it can never meet a live synchronous drain, and the only way to read
    ---`State._draining_decision_queue == true` from a click is a latch a CLR
    ---fault stranded -- the soft-lock a hand-over is the way out of (its
    ---State.init clears the latch). The setup phase is refused (F11): the
    ---author's flow has no way back into the engine's late zone pick.
    ---@return string|nil
    function EngineMode.handover_refusal()
        if EngineMode.enabled ~= true then
            return "engine_off"
        end
        local ui = rawget(_G, "UI_Engine")
        if not (type(ui) == "table" and ui.engine_game_in_progress and ui.engine_game_in_progress()) then
            return "not_in_game"
        end
        if EngineMode.any_bot_seat() then
            return "bot"
        end
        local st = rawget(_G, "State")
        if type(st) ~= "table" then
            return "not_in_game"
        end
        if st.game_result ~= nil then
            return "game_over"
        end
        if st.current_phase == nil or st.current_phase == "setup" then
            return "in_setup"
        end
        return nil
    end

    ---Print a refusal's chat line.
    ---@param why string
    function EngineMode.say_refusal(why)
        if printToAll then
            printToAll(EngineMode.HANDOVER_REFUSALS[why] or ("[Engine] " .. tostring(why)), { r = 1, g = 0.7, b = 0.4 })
        end
    end

    ---Write one author global the way the author block's own `_ENV` does:
    ---into the store, and into `_G` too for a MIRROR key. There is no lasting
    ---handle on the proxy (author_env() makes a new store each call), so this
    ---repeats its __newindex rather than calling it.
    ---@param k string
    ---@param v any
    function EngineMode.set_author_var(k, v)
        EngineMode.author[k] = v
        if EngineMode.MIRROR[k] then
            _G[k] = v
        end
    end

    ---The chat line a hand-over prints.
    ---@param round integer
    ---@return string
    function EngineMode.handover_chat(round)
        return "[Engine] Rules engine switched off: this game continues by hand from round "
            .. tostring(round)
            .. ". HP bars, trackers and End Round now work by hand."
    end

    ---Hand the game in progress over to the author's hand-played Clash. Refuses
    ---(one chat line, nothing else) per `handover_refusal`. On success: the
    ---engine's layer and logical state go (`Setup.handover_to_manual`), the
    ---author's variables and round tracker are set so its End Round and onSave
    ---carry on from this round, and the switch goes off.
    ---@return boolean ok
    ---@return string|nil why the refusal key when not ok
    function EngineMode.handover_to_manual()
        local why = EngineMode.handover_refusal()
        if not why and not (Setup and Setup.handover_to_manual) then
            why = "not_in_game"
        end
        if why then
            EngineMode.say_refusal(why)
            return false, why
        end
        -- S193 (6.4): "RSS_Model" back on every standee for the author's
        -- scripts, while State.units still names them (the hand-over resets it).
        if Bridge and Bridge.unlabel_all_standees then
            pcall(Bridge.unlabel_all_standees)
        end
        local res = Setup.handover_to_manual()
        local round = res.round or 1
        local red = res.trackers and res.trackers.Red or nil
        local blue = res.trackers and res.trackers.Blue or nil
        local function guid_of(obj)
            if not obj then
                return nil
            end
            local ok, g = pcall(function()
                return obj.getGUID()
            end)
            return ok and g or nil
        end

        -- What the author's setupVeteran / setupBasic set, and what its
        -- endRound (currentRound, the two trackers, dialogBoxVersion) and
        -- onSave (currentRound, the two tracker GUIDs) read.
        EngineMode.set_author_var("currentRound", round)
        EngineMode.set_author_var("dialogBoxVersion", "veteran")
        EngineMode.set_author_var("red_tracker", red)
        EngineMode.set_author_var("blue_tracker", blue)
        EngineMode.set_author_var("red_tracker_guid", guid_of(red))
        EngineMode.set_author_var("blue_tracker_guid", guid_of(blue))
        EngineMode.set_author_var("main_menu_status", "false")
        if type(EngineMode.author.clonedObjects) ~= "table" then
            EngineMode.set_author_var("clonedObjects", {})
        end

        -- The author's hand-played Clash UI, as setupVeteran leaves it: the
        -- round tracker (End Round), Play Again, the deck importer, and the
        -- tooltip window collapsed by its own hideTooltip.
        if UI and UI.setAttribute then
            pcall(UI.setAttribute, "roundNumber", "text", tostring(round))
            pcall(UI.setAttribute, "roundTrackerPanel", "active", "true")
            pcall(UI.setAttribute, "playAgainPanel", "active", "true")
            pcall(UI.setAttribute, "deckNewSpawnerPanel", "active", "true")
            pcall(UI.setAttribute, "tooltipWindow", "active", "true")
        end
        if type(EngineMode.author.hideTooltip) == "function" then
            pcall(EngineMode.author.hideTooltip)
        end

        EngineMode.set_enabled(false)
        EngineMode.handed_over = true
        EngineMode.replay_author_zone_entries()
        if printToAll then
            printToAll(EngineMode.handover_chat(round), { r = 0.9, g = 0.8, b = 0.4 })
        end
        return true
    end

    ---The author's main scripting zone: its onObjectEnterZone gives every mini
    ---entering it the "Save State" context menu.
    EngineMode.AUTHOR_MAIN_ZONE = "fa3e78"

    ---During an engine game onObjectEnterZone is routed to the engine, so the
    ---standees already on the board never got the author's "Save State" item.
    ---Replay the author's handler for each object in the zone now. Every call
    ---is pcall'd; never throws.
    ---@return integer replayed
    function EngineMode.replay_author_zone_entries()
        local fn = EngineMode.author.onObjectEnterZone
        if type(fn) ~= "function" or not getObjectFromGUID then
            return 0
        end
        local okz, zone = pcall(getObjectFromGUID, EngineMode.AUTHOR_MAIN_ZONE)
        if not okz or not zone then
            return 0
        end
        local oko, objects = pcall(function()
            return zone.getObjects()
        end)
        if not oko or type(objects) ~= "table" then
            return 0
        end
        local n = 0
        for _, o in ipairs(objects) do
            if pcall(fn, zone, o) then
                n = n + 1
            end
        end
        return n
    end

    ---Decode a saved string into (enabled, engine_data, author_data). Never
    ---throws. Detection order: an `engine_mode` key (the combined format) ->
    ---an author key (the official mod's own state: the default with its menu open,
    ---disabled with it closed) -> `round` /
    ---`current_phase` (a pre-S95 engine save: enabled) -> nothing usable.
    ---@param saved string|nil
    ---@return boolean enabled
    ---@return string engine_data
    ---@return string author_data
    function EngineMode.decode_saved(saved)
        if type(saved) ~= "string" or saved == "" then
            return EngineMode.DEFAULT_ENABLED, "", ""
        end
        local ok, data = pcall(JSON.decode, saved)
        if not ok or type(data) ~= "table" then
            return EngineMode.DEFAULT_ENABLED, "", ""
        end
        if type(data.engine_mode) == "table" then
            local e = type(data.engine) == "string" and data.engine or ""
            local a = type(data.author) == "string" and data.author or ""
            return data.engine_mode.enabled == true, e, a
        end
        for _, k in ipairs(EngineMode.AUTHOR_SAVE_KEYS) do
            if data[k] ~= nil then
                -- The author's own state and no switch saved. With its main menu
                -- open this is the release as built (or a table nobody has started):
                -- the default applies. With the menu closed it is a hand-played game
                -- in progress, which must not wake up with the engine on.
                local menu_open = string.lower(tostring(data.saved_main_menu)) == "true"
                return menu_open and EngineMode.DEFAULT_ENABLED or false, "", saved
            end
        end
        if data.round ~= nil or data.current_phase ~= nil then
            return true, saved, ""
        end
        return EngineMode.DEFAULT_ENABLED, "", ""
    end

    ---The combined onLoad: set the flag, run the engine's onLoad (quiet when
    ---disabled -- main.lua reads the flag), then the author's, then refresh.
    ---The engine's runs under pcall so a throw cannot keep the base mod from
    ---loading; the author's is not wrapped, exactly as the official mod.
    ---@param saved string|nil
    function EngineMode.on_load(saved)
        local enabled, engine_data, author_data = EngineMode.decode_saved(saved)
        EngineMode.enabled = enabled
        _G.engineEnabled = enabled
        local eng = EngineMode.engine.onLoad
        if eng then
            local ok, err = pcall(eng, engine_data)
            if not ok then
                printToAll("[Engine] onLoad threw: " .. tostring(err), { r = 1, g = 0.3, b = 0.3 })
            end
        end
        local auth = EngineMode.author.onLoad
        if auth then
            auth(author_data)
        end
        -- The author's onLoad seats players; never at the bot's colour.
        EngineMode.unseat_bot_colours()
        -- A game saved with the menu closed (hand-played, or an engine game
        -- saved before Start the Game): the switch panel stays closed with it
        -- (the XML declares it open, like mainMenu), whatever the switch says.
        if author_data ~= "" then
            local ok_a, a = pcall(JSON.decode, author_data)
            if ok_a and type(a) == "table" and a.saved_main_menu == "false" then
                EngineMode._vs_bot_menu(false)
            end
        end
        EngineMode.refresh_ui()
        -- AND AGAIN ONCE THE XML IS IN. The engine installs its panels with
        -- UI.setXml during this same onLoad, and TTS applies that some frames
        -- later: an attribute written before then is overwritten by the state
        -- the XML declares (the switch OFF, the bot buttons hidden). Seen live,
        -- 2026-12-03, on the first fresh load with the engine on by default. The
        -- repaint reads the flag when it runs, so a click in between is kept.
        local wait = rawget(_G, "Wait")
        -- NOT `type(wait) == "table"`: in TTS these API objects are userdata, and
        -- that guard skipped the whole repaint (measured live).
        if wait ~= nil and wait.frames then
            wait.frames(function()
                -- Thirty frames was not enough live: the menu's images were still
                -- loading and the declared state came back after the paint. TTS
                -- says when the document is in (`UI.loading`); wait for that, and
                -- paint anyway after the timeout.
                local ui = rawget(_G, "UI")
                if wait.condition and ui ~= nil then
                    wait.condition(EngineMode.refresh_ui, function()
                        local live = rawget(_G, "UI")
                        return live == nil or live.loading ~= true
                    end, EngineMode.REPAINT_TIMEOUT_SECONDS, EngineMode.refresh_ui)
                else
                    EngineMode.refresh_ui()
                end
            end, EngineMode.REPAINT_FRAMES)
        end
    end

    ---The combined onSave. The engine's state is written only while enabled.
    ---Neither side is pcall'd: a throw stays as visible as it was before S95.
    ---@return string
    function EngineMode.on_save()
        local auth = EngineMode.author.onSave
        local eng = EngineMode.engine.onSave
        local author_data = auth and auth() or nil
        local engine_data = nil
        if EngineMode.enabled and eng then
            engine_data = eng()
        end
        -- S99: wrapping the engine's 40 000-character string (every quote in it
        -- escaped) cost 0.060 s of each save, about every 10 s. While neither
        -- side's string nor the switch changed, the last text is the text.
        local enabled = EngineMode.enabled == true
        local memo = EngineMode._save_memo
        if
            memo
            and memo.enabled == enabled
            and memo.author == author_data
            and memo.engine == engine_data
            and type(memo.out) == "string"
        then
            return memo.out
        end
        local out = JSON.encode({
            engine_mode = { enabled = enabled },
            author = author_data,
            engine = engine_data,
        })
        EngineMode._save_memo = { enabled = enabled, author = author_data, engine = engine_data, out = out }
        return out
    end

    ---Build the `_G` dispatcher for one routed name. Both sides are looked up
    ---at CALL time, so a store entry replaced later is the one that runs.
    ---@param name string
    ---@param class string
    ---@return function|nil nil when neither side defines the name
    function EngineMode._dispatcher(name, class)
        local author = EngineMode.author
        local engine = EngineMode.engine
        if class == "lifecycle" then
            if name == "onLoad" then
                return EngineMode.on_load
            end
            return EngineMode.on_save
        end
        if author[name] == nil and engine[name] == nil then
            return nil
        end
        local function either(first, second, ...)
            local fn = first[name] or second[name]
            if fn then
                return fn(...)
            end
        end
        if class == "both" then
            return function(...)
                local a, e = EngineMode.author[name], EngineMode.engine[name]
                local r = nil
                if a then
                    r = a(...)
                end
                if e then
                    r = e(...)
                end
                return r
            end
        elseif class == "author_then_engine" then
            return function(...)
                local a, e = EngineMode.author[name], EngineMode.engine[name]
                local r = nil
                if a then
                    r = a(...)
                end
                if EngineMode.enabled and e then
                    r = e(...)
                end
                EngineMode.unseat_bot_colours()
                return r
            end
        elseif class == "author" then
            return function(...)
                return either(EngineMode.author, EngineMode.engine, ...)
            end
        elseif class == "intro_check" then
            return function(...)
                if EngineMode._both_seated() then
                    EngineMode.set_enabled(false)
                end
                EngineMode._vs_bot_menu(false)
                return either(EngineMode.author, EngineMode.engine, ...)
            end
        elseif class == "mode" then
            return function(...)
                EngineMode.set_enabled(false)
                EngineMode._vs_bot_menu(false)
                return either(EngineMode.author, EngineMode.engine, ...)
            end
        elseif class == "switch" then
            return function(...)
                if EngineMode.enabled then
                    return either(EngineMode.engine, EngineMode.author, ...)
                end
                local r = either(EngineMode.author, EngineMode.engine, ...)
                local follow = EngineMode.AUTHOR_MENU_FOLLOW[name]
                if follow == false then
                    EngineMode._vs_bot_menu(false)
                elseif follow then
                    -- The author's play-again shows a loading bar first (100
                    -- frames, then hides it 5 later). Engine XML draws above the
                    -- author's, so the panel waits for the bar to finish.
                    local function show()
                        EngineMode._vs_bot_menu(true)
                        EngineMode.refresh_ui()
                    end
                    if Wait and Wait.frames then
                        EngineMode._vs_bot_menu(false)
                        Wait.frames(show, EngineMode.AUTHOR_LOADING_FRAMES)
                    else
                        show()
                    end
                end
                return r
            end
        elseif class == "engine_event" then
            return function(...)
                local e = EngineMode.engine[name]
                if EngineMode.enabled and e then
                    return e(...)
                end
            end
        elseif class == "author_event" then
            return function(...)
                local a = EngineMode.author[name]
                if not EngineMode.enabled and a then
                    return a(...)
                end
            end
        elseif class == "engine_on" then
            return function(...)
                EngineMode.set_enabled(true)
                return either(EngineMode.engine, EngineMode.author, ...)
            end
        end
        return nil
    end

    ---The `_G` export for an author-only name: the store is read at call time.
    ---@param name string
    ---@return function
    function EngineMode._export(name)
        return function(...)
            return EngineMode.author[name](...)
        end
    end

    ---Bind every author function in `_G` right after the author block (S95
    ---review F7), before any engine module loads, so a load-time error further
    ---down cannot take the official mod's XmlUI handlers with it. A routed name
    ---gets its dispatcher (the engine side is still empty, so it runs the
    ---author's -- and onLoad / onSave are the combined pair); any other name an
    ---export. Every binding is marked as a dispatcher, so install() later
    ---captures only what an engine module defined over it. A name already
    ---bound is left alone, so a repeat changes nothing.
    function EngineMode.export_author()
        for name, fn in pairs(EngineMode.author) do
            if type(fn) == "function" and rawget(_G, name) == nil then
                local class = EngineMode.ROUTES[name]
                local d = class and EngineMode._dispatcher(name, class) or EngineMode._export(name)
                if d then
                    EngineMode._dispatchers[d] = true
                    _G[name] = d
                end
            end
        end
    end

    ---Capture the engine's callbacks, then rebind every routed name to its
    ---dispatcher and export the author's remaining functions (R-2). Runs ONCE,
    ---as the build's last statement; a repeat keeps the first capture. The
    ---build calls export_author() first, right after the author block.
    function EngineMode.install()
        -- Capture before rebinding.
        for name in pairs(EngineMode.ROUTES) do
            local cur = rawget(_G, name)
            if cur ~= nil and not EngineMode._dispatchers[cur] then
                EngineMode.engine[name] = cur
            end
        end
        -- Exports: author functions the routing table does not list.
        local collisions = {}
        for name, fn in pairs(EngineMode.author) do
            if type(fn) == "function" and EngineMode.ROUTES[name] == nil then
                local cur = rawget(_G, name)
                if cur ~= nil and not EngineMode._dispatchers[cur] then
                    EngineMode.engine[name] = cur
                    collisions[#collisions + 1] = name
                elseif cur == nil then
                    local export = function(...)
                        return EngineMode.author[name](...)
                    end
                    EngineMode._dispatchers[export] = true
                    _G[name] = export
                end
            end
        end
        table.sort(collisions)
        for _, name in ipairs(collisions) do
            EngineMode.collisions[#EngineMode.collisions + 1] = name
            local d = EngineMode._dispatcher(name, "switch")
            EngineMode._dispatchers[d] = true
            _G[name] = d
        end
        -- Routes.
        for name, class in pairs(EngineMode.ROUTES) do
            local d = EngineMode._dispatcher(name, class)
            if d then
                EngineMode._dispatchers[d] = true
                _G[name] = d
            end
        end
        EngineMode.refresh_ui()
    end
end
