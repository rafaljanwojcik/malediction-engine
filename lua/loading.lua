-- Loading: the full-screen loading overlay (owner's request, 2026-12-05).
--
-- Two moments a player could click into a table that is not ready yet:
--
--   "seekers" -- from Confirm Seekers (Setup.confirm_seeker_selection) until
--                the Start the Game prompt (`setup_ready`) is raised, which
--                happens once every deck-unpack callback has fired. The bar is
--                the share of the unpack work done (Setup.unpack_deck_box's
--                on_progress), averaged over the seats being unpacked.
--   "engine"  -- from onLoad until the engine's XmlUI is in (`UI.loading`
--                false, after the same settle EngineMode.on_load waits) and,
--                for a game in progress, until main.lua's 5-frame restore
--                block has run.
--   "decks"   -- S351: the Decks screen's confirm (Setup.confirm_decks) until
--                setup_ready is raised. Its TARGET is "decks": the bar is the
--                one inside the Decks panel (lua/decks_ui.lua), not the
--                full-screen overlay; the session, failsafe and stale-callback
--                logic are the same. Finishing it fills that bar (the panel
--                then shows START THE GAME) instead of hiding anything.
--
-- Only with the engine on: main.lua passes its `engine_on`, and begin() reads
-- EngineMode itself, so the official mod (switch off) never shows it.
--
-- The overlay only covers the screen. Nothing here delays, wraps or reorders
-- the work it waits on. It cannot stay up: every session arms a failsafe
-- (Wait.condition with a timeout) that hides it and prints one chat line.
--
-- XmlUI cannot blur: the overlay is a strong dim (85% black), drawn above every
-- other panel because main.lua appends it LAST in the engine block (later
-- siblings draw on top) and the engine block comes after the mod's own XML.
--
-- 🔴 One top-level local budget is shared by the whole concatenated build
-- (ui.lua's C#7 note). This module spends none: everything is a field.

Loading = {}

do
    Loading.PANEL_ID = "engineLoadingOverlay"
    Loading.TITLE_ID = "engineLoadingTitle"
    Loading.BAR_ID = "engineLoadingBar"
    Loading.HINT_ID = "engineLoadingHint"

    ---ASCII only: these strings go into a UI.setXml document and setAttribute.
    Loading.TITLES = {
        seekers = "Preparing the table...",
        engine = "Loading the engine...",
        decks = "Preparing the table...",
    }

    ---The small line under the bar, per kind (owner, 2026-12-07).
    Loading.HINTS = {
        seekers = "Please wait until the table is ready.",
        engine = "Please wait until the engine code loads.",
        decks = "Unpacking the decks...",
    }

    ---S351: where a session draws. "overlay": the full-screen panel above; "decks": the bar and line inside the
    ---Decks panel (no panel of its own to show or hide, no title: the Decks panel's title says who plays whom).
    Loading.TARGETS = {
        overlay = { panel = Loading.PANEL_ID, title = Loading.TITLE_ID, bar = Loading.BAR_ID, hint = Loading.HINT_ID },
        decks = { panel = nil, title = nil, bar = "engineDecksLoadBar", hint = "engineDecksLoadHint" },
    }
    Loading.target = "overlay"

    ---The element ids of the current session's target.
    ---@return table { panel, title, bar, hint } (any may be nil)
    function Loading._ids()
        return Loading.TARGETS[Loading.target] or Loading.TARGETS.overlay
    end

    ---The "engine" session has nothing to measure while TTS applies the
    ---engine's XmlUI document, so its bar runs on a clock (owner, 2026-12-07):
    ---up to CREEP_MAX percent over CREEP_SECONDS, one step every
    ---CREEP_INTERVAL, and it waits there until the load ends. Measured live on
    ---the release save: the menu is ready 0.6 to 1.4 s after onLoad (the table
    ---is visible about 1.5 s before onLoad, when no script runs, so the bar
    ---stands at 0 for that long). Each step writes the attributes again, so a
    ---document that lands in between cannot leave the bar at the value it
    ---declares.
    Loading.CREEP_MAX = 99
    Loading.CREEP_SECONDS = 1
    Loading.CREEP_INTERVAL = 0.1

    ---Seconds before a session gives up and unlocks the screen.
    Loading.FAILSAFE_SECONDS = 40

    ---Frames onLoad waits before it starts asking UI.loading. The XML set in
    ---onLoad is applied some frames later; before that UI.loading can read
    ---false while the document is not in at all (EngineMode.REPAINT_FRAMES).
    Loading.ONLOAD_SETTLE_FRAMES = 30

    ---S423 (owner, 2026-12-31): the unpack's end is not the table's: TTS still loads the pictures and models of the
    ---objects just spawned (measured live: 5 objects `loading_custom` when setup_ready was raised, 0 two seconds
    ---later; much longer with a cold asset cache). Loading.when_assets_ready waits for that before a "decks" or
    ---"seekers" session ends: a poll every ASSETS_POLL_SECONDS, done after ASSETS_QUIET_POLLS polls in a row with
    ---nothing loading (between two spawns the count can read 0 for a moment), or after ASSETS_MAX_SECONDS anyway (a
    ---dead asset address may load forever; the game must go on). Until the session ends those bars stop at
    ---ASSETS_HOLD_PERCENT, so 100 means the table is ready. ASCII only: the hint goes into setAttribute.
    Loading.ASSETS_POLL_SECONDS = 0.25
    -- (live 2026-12-31, three runs: TTS's own percentage stayed on screen 2.1 to 3.7 s after the last object
    -- stopped loading; 2 quiet polls showed START THE GAME under a 96% indicator, 12 still under a 99% one for
    -- one frame; 16 polls = 4 s)
    Loading.ASSETS_QUIET_POLLS = 16
    Loading.ASSETS_MAX_SECONDS = 30
    Loading.ASSETS_HOLD_PERCENT = 95
    Loading.ASSETS_HINT = "Loading card pictures and models..."
    ---The kinds whose bar holds at ASSETS_HOLD_PERCENT until the session ends (the "engine" bar does not).
    Loading.HOLD_KINDS = { seekers = true, decks = true }

    ---The one chat line a failsafe prints.
    Loading.TIMEOUT_CHAT =
        "[Engine] Loading took too long, so the screen has been unlocked. If something is missing, reload the table."

    ---The current session: an id that grows by one per begin() or cancel(), so
    ---a callback from an older session can never move or hide a newer one.
    Loading._session = 0
    Loading.shown = false
    Loading.kind = nil
    ---key -> fraction done (0..1) for the current session.
    Loading.parts = {}
    Loading.percent = 0

    ---The overlay XML. `show` declares it active: onLoad passes true when the
    ---engine is on, because an attribute written before TTS has applied the
    ---document is overwritten by what the document declares (EngineMode.on_load).
    ---@param show boolean|nil
    ---@param title string|nil
    ---@return string
    function Loading.get_xml(show, title, hint)
        return '<Panel id="'
            .. Loading.PANEL_ID
            .. '" width="100%" height="100%" rectAlignment="MiddleCenter"'
            .. ' color="#000000D9" raycastTarget="true" active="'
            .. (show and "true" or "false")
            .. '">'
            -- Live S192: a VerticalLayout let the ProgressBar take the whole box and the two
            -- Text lines rendered at zero height, so each child is placed explicitly.
            .. '<Panel width="560" height="170" rectAlignment="MiddleCenter" color="#1a1a2eF2"'
            .. ' outline="#C9A23A" outlineSize="2 2">'
            .. '<Text id="'
            .. Loading.TITLE_ID
            .. '" text="'
            .. (title or Loading.TITLES.engine)
            .. '" color="#FFD700" fontSize="30" fontStyle="Bold" alignment="MiddleCenter"'
            .. ' rectAlignment="UpperCenter" width="520" height="44" offsetXY="0 -18" />'
            .. '<ProgressBar id="'
            .. Loading.BAR_ID
            .. '" percentage="0" color="#2a2a3a" fillImageColor="#C9A23A" percentageTextFormat="0"'
            .. ' textColor="#FFFFFF" fontSize="16" rectAlignment="MiddleCenter" width="500" height="28"'
            .. ' offsetXY="0 -4" />'
            .. '<Text id="'
            .. Loading.HINT_ID
            .. '" text="'
            .. (hint or Loading.HINTS.engine)
            .. '" color="#C8C0B8" fontSize="16"'
            .. ' alignment="MiddleCenter" rectAlignment="LowerCenter" width="520" height="24" offsetXY="0 16" />'
            .. "</Panel>"
            .. "</Panel>"
    end

    ---One guarded attribute write. Never throws.
    function Loading._set(id, attr, value)
        local ui = rawget(_G, "UI")
        if ui == nil or ui.setAttribute == nil then
            return
        end
        pcall(ui.setAttribute, id, attr, value)
    end

    ---True when the engine switch is on (or EngineMode is absent: a spec that
    ---never loads it, read as ON exactly as main.lua's onLoad reads it).
    ---@return boolean
    function Loading.engine_on()
        local em = rawget(_G, "EngineMode")
        return type(em) ~= "table" or em.enabled ~= false
    end

    ---@param id integer
    ---@return boolean
    function Loading.is_current(id)
        return id == Loading._session and Loading.shown == true
    end

    ---Show the overlay for a new session. Returns the session id, or nil when
    ---the engine is off (nothing is shown; every later call with nil no-ops).
    ---@param kind string "seekers" | "engine" | "decks"
    ---@param keys string[] the parts the bar is made of, each 0..1
    ---@param target string|nil "overlay" (default) | "decks" (S351: the bar inside the Decks panel)
    ---@return integer|nil
    function Loading.begin(kind, keys, target)
        if not Loading.engine_on() then
            return nil
        end
        target = Loading.TARGETS[target] and target or "overlay"
        -- an overlay session still up gives way to a session drawn elsewhere: its panel goes
        if Loading.shown and Loading.target == "overlay" and target ~= "overlay" then
            Loading._set(Loading.PANEL_ID, "active", "false")
        end
        Loading._session = Loading._session + 1
        Loading.shown = true
        Loading.kind = kind
        Loading.target = target
        Loading.parts = {}
        for _, k in ipairs(keys or {}) do
            Loading.parts[k] = 0
        end
        Loading.percent = 0
        local ids = Loading._ids()
        if ids.title then
            Loading._set(ids.title, "text", Loading.TITLES[kind] or Loading.TITLES.engine)
        end
        Loading._set(ids.hint, "text", Loading.HINTS[kind] or Loading.HINTS.engine)
        Loading._set(ids.bar, "percentage", "0")
        if ids.panel then
            Loading._set(ids.panel, "active", "true")
        end
        return Loading._session
    end

    ---The bar's value: the mean of the parts, as a whole percentage.
    ---@return integer
    function Loading._compute_percent()
        local n, sum = 0, 0
        for _, f in pairs(Loading.parts) do
            n = n + 1
            sum = sum + f
        end
        if n == 0 then
            return 0
        end
        return math.floor(100 * sum / n + 0.5)
    end

    ---Record how far one part is (0..1) and move the bar. The bar never moves
    ---backwards. No-op for a stale or nil session.
    ---@param id integer|nil
    ---@param key string
    ---@param fraction number
    function Loading.set_part(id, key, fraction)
        if not id or not Loading.is_current(id) or Loading.parts[key] == nil then
            return
        end
        local f = tonumber(fraction) or 0
        if f < 0 then
            f = 0
        elseif f > 1 then
            f = 1
        end
        if f < Loading.parts[key] then
            return
        end
        Loading.parts[key] = f
        -- The "engine" bar runs on its clock (creep_step); its parts only say
        -- when it is done, so a part that finishes at once (no game to restore)
        -- does not start the bar at half.
        if Loading.kind == "engine" and not Loading.all_done() then
            return
        end
        local pct = Loading._compute_percent()
        -- S423: the last step to 100 is the session's end (finish), after the game's own loading
        if Loading.HOLD_KINDS[Loading.kind] and pct > Loading.ASSETS_HOLD_PERCENT then
            pct = Loading.ASSETS_HOLD_PERCENT
        end
        if pct > Loading.percent then
            Loading.percent = pct
            Loading._set(Loading._ids().bar, "percentage", tostring(pct))
        end
    end

    ---True when every part of the current session is done.
    ---@return boolean
    function Loading.all_done()
        for _, f in pairs(Loading.parts) do
            if f < 1 then
                return false
            end
        end
        return true
    end

    ---S423: how many of the table's objects TTS is still loading (`loading_custom`: a custom picture, model or
    ---asset bundle; `spawning`: not in the world yet). Each object is read under pcall (a dead handle throws).
    ---No getAllObjects, or one that throws: 0. Never throws.
    ---@return integer
    function Loading.assets_busy()
        local get_all = rawget(_G, "getAllObjects")
        if get_all == nil then
            return 0
        end
        local ok, objs = pcall(get_all)
        if not ok or type(objs) ~= "table" then
            return 0
        end
        local n = 0
        for _, obj in ipairs(objs) do
            local read_ok, is_busy = pcall(function()
                return obj.loading_custom == true or obj.spawning == true
            end)
            if read_ok and is_busy then
                n = n + 1
            end
        end
        return n
    end

    ---S423: run `on_done` once the game's own loading is over (see ASSETS_POLL_SECONDS). Nothing loading at the
    ---first look, a nil or stale id, or no Wait: `on_done` runs now and nothing is written (the caller's own guards
    ---decide what it then does). Otherwise the hint line says so and a self-rescheduling Wait.time polls until
    ---ASSETS_QUIET_POLLS quiet polls in a row or ASSETS_MAX_SECONDS, then runs `on_done` exactly once. A session
    ---that stops being current while it waits (a cancel, a new game, its failsafe) stops the poll and runs nothing.
    ---Nothing stays scheduled after it ends.
    ---@param id integer|nil
    ---@param on_done function
    function Loading.when_assets_ready(id, on_done)
        on_done = on_done or function() end
        local wait = rawget(_G, "Wait")
        if not id or not Loading.is_current(id) or Loading.assets_busy() == 0 or wait == nil or not wait.time then
            on_done()
            return
        end
        Loading._set(Loading._ids().hint, "text", Loading.ASSETS_HINT)
        local max_polls = math.max(1, math.ceil(Loading.ASSETS_MAX_SECONDS / Loading.ASSETS_POLL_SECONDS))
        local polls, quiet = 0, 0
        local function poll()
            if not Loading.is_current(id) then
                return
            end
            polls = polls + 1
            if Loading.assets_busy() == 0 then
                quiet = quiet + 1
            else
                quiet = 0
            end
            if quiet >= Loading.ASSETS_QUIET_POLLS or polls >= max_polls then
                on_done()
                return
            end
            wait.time(poll, Loading.ASSETS_POLL_SECONDS)
        end
        wait.time(poll, Loading.ASSETS_POLL_SECONDS)
    end

    ---Hide the overlay and end the session. No-op (false) for a stale or nil id.
    ---@param id integer|nil
    ---@return boolean hidden
    function Loading.finish(id)
        if not id or not Loading.is_current(id) then
            return false
        end
        Loading._hide()
        return true
    end

    function Loading._hide()
        Loading.shown = false
        Loading.kind = nil
        Loading.parts = {}
        if Loading.target == "decks" then
            -- S351: nothing to hide; the Decks panel's bar is left full (finish) for START THE GAME
            Loading._set(Loading._ids().bar, "percentage", "100")
            Loading.target = "overlay"
            return
        end
        Loading._set(Loading.PANEL_ID, "active", "false")
        Loading._set(Loading.BAR_ID, "percentage", "0")
    end

    ---Hide whatever is showing and invalidate every session in flight (a new
    ---game: Setup.reset_for_new_game). Never throws.
    function Loading.cancel()
        Loading._session = Loading._session + 1
        -- S351: a Decks-panel session is cancelled with its panel (DecksUI.reset); only the overlay is hidden here
        Loading.target = "overlay"
        Loading._hide()
    end

    ---The failsafe: once the session has ended nothing happens; if it is still
    ---up after `seconds`, hide it and print one chat line. Armed after the
    ---synchronous part of a session, so a session that finished inline arms
    ---nothing. `after_timeout` runs after the hide (the onLoad path re-hides
    ---once the XML is in, see on_load).
    ---@param id integer|nil
    ---@param seconds number|nil
    ---@param after_timeout function|nil
    function Loading.arm_failsafe(id, seconds, after_timeout)
        if not id or not Loading.is_current(id) then
            return
        end
        local wait = rawget(_G, "Wait")
        if wait == nil or not wait.condition then
            return
        end
        wait.condition(
            function() end,
            function()
                return not Loading.is_current(id)
            end,
            seconds or Loading.FAILSAFE_SECONDS,
            function()
                Loading._timeout(id, after_timeout)
            end
        )
    end

    ---@param id integer
    ---@param after_timeout function|nil
    function Loading._timeout(id, after_timeout)
        if not Loading.is_current(id) then
            return
        end
        Loading._hide()
        local p = rawget(_G, "printToAll")
        if p then
            pcall(p, Loading.TIMEOUT_CHAT, { r = 1, g = 0.7, b = 0.4 })
        end
        if after_timeout then
            pcall(after_timeout)
        end
    end

    ---One creep step of an "engine" session (see CREEP_MAX): the bar's floor
    ---rises with the steps taken, never above CREEP_MAX and never below what
    ---the parts have reached; the panel, title, hint and bar are written
    ---again. Returns false once the session has ended.
    ---@param id integer|nil
    ---@param step integer steps taken so far, this one included
    ---@return boolean
    function Loading.creep_step(id, step)
        if not id or not Loading.is_current(id) then
            return false
        end
        local steps = math.max(1, math.floor(Loading.CREEP_SECONDS / Loading.CREEP_INTERVAL + 0.5))
        local pct = math.floor(Loading.CREEP_MAX * math.min(1, step / steps))
        if pct > Loading.percent then
            Loading.percent = pct
        end
        Loading._set(Loading.PANEL_ID, "active", "true")
        Loading._set(Loading.TITLE_ID, "text", Loading.TITLES[Loading.kind] or Loading.TITLES.engine)
        Loading._set(Loading.HINT_ID, "text", Loading.HINTS[Loading.kind] or Loading.HINTS.engine)
        Loading._set(Loading.BAR_ID, "percentage", tostring(Loading.percent))
        return true
    end

    ---Run creep_step every CREEP_INTERVAL until the session ends or the bar
    ---has reached CREEP_MAX (it then waits there; nothing is left to write).
    ---@param id integer|nil
    function Loading.start_creep(id)
        local wait = rawget(_G, "Wait")
        if not id or wait == nil or not wait.time then
            return
        end
        local steps = math.max(1, math.floor(Loading.CREEP_SECONDS / Loading.CREEP_INTERVAL + 0.5))
        local step = 0
        local function tick()
            step = step + 1
            if Loading.creep_step(id, step) and step < steps then
                wait.time(tick, Loading.CREEP_INTERVAL)
            end
        end
        wait.time(tick, Loading.CREEP_INTERVAL)
    end

    ---The onLoad half with the engine OFF: the save's own XmlUI may carry the
    ---overlay declared active (the release save does, so it is up from the
    ---first frame), and the document main.lua has just set declares it hidden
    ---but lands some seconds later. Hide it now, and again once that document
    ---is in.
    function Loading.hide_when_off()
        Loading._set(Loading.PANEL_ID, "active", "false")
        local wait = rawget(_G, "Wait")
        if wait ~= nil and wait.frames and wait.condition then
            wait.frames(function()
                wait.condition(function()
                    if not Loading.shown then
                        Loading._set(Loading.PANEL_ID, "active", "false")
                    end
                end, Loading.ui_ready)
            end, Loading.ONLOAD_SETTLE_FRAMES)
        end
    end

    ---True once TTS has the XmlUI document in (UI.loading not true).
    ---@return boolean
    function Loading.ui_ready()
        local ui = rawget(_G, "UI")
        return ui == nil or ui.loading ~= true
    end

    ---The onLoad half. main.lua calls this right after its UI.setXml (which
    ---declared the overlay active when `engine_on`), with `restoring` true
    ---when it is about to schedule its 5-frame restore block -- that block then
    ---calls Loading.restore_done(id) as its last step -- and then
    ---Loading.arm_on_load(id) once everything is scheduled. Returns the id.
    ---@param engine_on boolean
    ---@param restoring boolean
    ---@return integer|nil
    function Loading.on_load(engine_on, restoring)
        if not engine_on then
            -- The XML declared it hidden; drop any session a previous onLoad
            -- in this VM left (a re-push) without painting anything.
            Loading._session = Loading._session + 1
            Loading.shown = false
            Loading.kind = nil
            Loading.parts = {}
            Loading.hide_when_off()
            return nil
        end
        local id = Loading.begin("engine", { "ui", "restore" })
        if not id then
            return nil
        end
        if not restoring then
            Loading.set_part(id, "restore", 1)
        end
        local function ui_in()
            Loading.set_part(id, "ui", 1)
            if Loading.is_current(id) and Loading.all_done() then
                Loading.finish(id)
            end
        end
        local wait = rawget(_G, "Wait")
        -- NOT `type(wait) == "table"`: in TTS the API objects are userdata
        -- (EngineMode.on_load measured it).
        if wait == nil or not wait.frames or not wait.condition then
            ui_in()
            return id
        end
        wait.frames(function()
            wait.condition(ui_in, Loading.ui_ready)
        end, Loading.ONLOAD_SETTLE_FRAMES)
        return id
    end

    ---Arm the onLoad session's failsafe, after main.lua has scheduled all of
    ---its deferred work (so a load that finished inline arms nothing). A
    ---timeout that hid the overlay while the XML was still loading would lose
    ---that write to the document's declared state, so it hides it again once
    ---the document is in.
    ---@param id integer|nil
    function Loading.arm_on_load(id)
        if id and Loading.is_current(id) then
            Loading.start_creep(id)
        end
        Loading.arm_failsafe(id, Loading.FAILSAFE_SECONDS, function()
            local wait = rawget(_G, "Wait")
            if wait ~= nil and wait.condition then
                wait.condition(function()
                    -- A later session (Confirm Seekers) owns the panel now.
                    if not Loading.shown then
                        Loading._set(Loading.PANEL_ID, "active", "false")
                    end
                end, Loading.ui_ready)
            end
        end)
    end

    ---The restore block's last step (main.lua's 5-frame block).
    ---@param id integer|nil
    function Loading.restore_done(id)
        Loading.set_part(id, "restore", 1)
        if id and Loading.is_current(id) and Loading.all_done() then
            Loading.finish(id)
        end
    end
end
