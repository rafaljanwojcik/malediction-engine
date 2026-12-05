-- TTS API mock layer for busted tests
--
-- Loaded automatically before every spec via .busted helper config.
-- Provides enough of the TTS runtime globals for engine modules to
-- load and execute without errors. Individual tests can override
-- specific stubs with spy/stub/mock as needed.
--
-- This file intentionally sets _G globals — luacheck knows about it
-- via the .luacheckrc override for spec/tts_mock.lua.

-- ============================================================
-- Utility: minimal object stub
-- ============================================================

local function make_object(overrides)
    overrides = overrides or {}
    local guid_value = overrides.guid or "000000"
    local obj = {
        guid = guid_value,
        -- Closure-based getGUID so `obj.getGUID()` works without self. The
        -- engine calls `obj.getGUID()` (no colon) throughout; matching that
        -- convention in the mock keeps tests honest.
        getGUID = function()
            return guid_value
        end,
        getName = function()
            return ""
        end,
        getNickname = function()
            return ""
        end,
        setName = function() end,
        getDescription = function()
            return ""
        end,
        setDescription = function() end,
        getPosition = function()
            return { x = 0, y = 0, z = 0 }
        end,
        setPosition = function() end,
        setPositionSmooth = function() end,
        getRotation = function()
            return { x = 0, y = 0, z = 0 }
        end,
        setRotation = function() end,
        getScale = function()
            return { x = 1, y = 1, z = 1 }
        end,
        setScale = function() end,
        getColorTint = function()
            return { r = 1, g = 1, b = 1, a = 1 }
        end,
        setColorTint = function() end,
        lock = function() end,
        unlock = function() end,
        destruct = function() end,
        clone = function(s)
            return make_object(s)
        end,
        getData = function()
            local d = {}
            if overrides._card_id then
                d.CardID = overrides._card_id
            end
            if overrides._contained_objects then
                d.ContainedObjects = overrides._contained_objects
            end
            return d
        end,
        getVar = function()
            return nil
        end,
        setVar = function() end,
        call = function()
            return nil
        end,
        createButton = function() end,
        editButton = function() end,
        removeButton = function() end,
        getButtons = function()
            return {}
        end,
        addTag = function() end,
        hasTag = function()
            return false
        end,
        hasAnyTag = function()
            return false
        end,
        getTags = function()
            return {}
        end,
        getAttachments = function()
            return {}
        end,
        addAttachment = function() end,
        removeAttachment = function() end,
        setCustomObject = function() end,
        setLuaScript = function() end,
        getObjects = function()
            if overrides._contained_objects then
                local out = {}
                for i, c in ipairs(overrides._contained_objects) do
                    table.insert(out, {
                        index = i - 1,
                        guid = c.GUID or "",
                        name = c.Name or "Card",
                        nickname = c.Nickname or "",
                        description = c.Description or "",
                    })
                end
                return out
            end
            return {}
        end,
        takeObject = function()
            return make_object()
        end,
        UI = {
            setAttribute = function() end,
            getAttribute = function()
                return ""
            end,
            setXml = function() end,
            setAttributes = function() end,
            show = function() end,
            hide = function() end,
            setCustomAssets = function() end,
        },
    }
    if overrides then
        for k, v in pairs(overrides) do
            obj[k] = v
        end
    end
    return obj
end

-- ============================================================
-- TTS global objects / namespaces
-- ============================================================

_G.JSON = {
    encode = function(val)
        -- Minimal: only handles nil → "null"
        if val == nil then
            return "null"
        end
        if type(val) == "string" then
            return '"' .. val .. '"'
        end
        if type(val) == "number" or type(val) == "boolean" then
            return tostring(val)
        end
        -- Tables: fall back to a placeholder
        return "{}"
    end,
    decode = function(str)
        if str == nil or str == "" or str == "null" then
            return nil
        end
        -- Minimal: doesn't actually parse — tests that need real JSON
        -- decoding should stub this with a proper implementation.
        return {}
    end,
}

_G.UI = {
    setAttribute = function() end,
    getAttribute = function()
        return ""
    end,
    setAttributes = function() end,
    getXml = function()
        return ""
    end,
    setXml = function() end,
    setCustomAssets = function() end,
    show = function() end,
    hide = function() end,
    getValue = function()
        return ""
    end,
    setValue = function() end,
}

-- ============================================================
-- Wait scheduling
-- ============================================================
--
-- `frames` still runs its callback IMMEDIATELY. Nearly every spec in the suite
-- is written against that, and a spec that genuinely cares about deferral
-- installs its own recorder over `_G.Wait` -- which snapshot/restore puts back
-- afterwards.
--
-- `time` runs inline TOO, BY DEFAULT -- but a spec can now opt into the real
-- thing:
--
--   _tts_mock.wait_time_defer(true)   -- park every later Wait.time
--   _tts_mock.wait_time_pending()     -- how many are parked
--   _tts_mock.wait_time_seconds(i)    -- the delay registration `i` asked for
--   _tts_mock.wait_time_step()        -- fire the parked callbacks, in order
--
-- WHY OPT-IN AND NOT A GLOBAL FLIP, unlike the `Wait.condition` rewrite below.
-- That rewrite could be global because its new default is BEHAVIOURALLY
-- IDENTICAL for every existing call site: a truthy (or absent) predicate still
-- runs the callback inline, so nothing that was green went red. `Wait.time` has
-- no such identity-preserving default -- deferring is observably different for
-- every one of its callers (lua/phases.lua's card-flight backstops,
-- lua/setup.lua, lua/bidding.lua's reveal pause), and a global flip would
-- silently strand every spec that drives them and never steps the queue. So the
-- default stays inline and the deferral is a per-test opt-in.
--
-- WHY IT EXISTS AT ALL. Running `Wait.time` inline collapses a pause to zero
-- width, which makes "the state the engine settles BEFORE the pause" and "the
-- state it settles after" indistinguishable. That blindness shipped a live
-- regression: Bidding deferred `State.initiative` along with the rest of its
-- reveal tail, so for ~1.5 s the bid was over and the engine had not decided
-- who won. busted was 3555/0 and the in-TTS suite was 106/1 --
-- `s25ui.blind_bid_holder_prompt`, "forfeit hands initiative to the
-- challenger", expected player2, actual player1.
--
-- A callback scheduled from INSIDE a stepped callback lands on the next queue,
-- not the current one -- matching TTS, where a Wait registered during a Wait
-- cannot fire in the same frame.
--
-- `condition` does NOT any more. It used to be
-- `function(func, _condition_func) func() end`: it ran the callback
-- unconditionally, ignored the predicate, and ignored the timeout entirely.
-- That is not a harmless simplification, it is a lie with teeth. It made the
-- "not yet" branch of every `Wait.condition` call site unreachable from a
-- spec, and it hid a live defect -- a reviewer inverted
-- `Bridge.conceal_bid_card`'s release predicate AND blanked its timeoutFunc in
-- a copy of the tree and the suite stayed green at 3511/0.
--
-- New behaviour, matching TTS: the predicate is evaluated. Truthy (or no
-- predicate at all) -> run `toRunFunc` now, which is exactly what every
-- existing spec already relied on. Falsy -> the registration is QUEUED and the
-- spec drives it:
--
--   _tts_mock.wait_pending()  -> how many registrations are still waiting
--   _tts_mock.wait_settle()   -> re-evaluate predicates; fire `toRunFunc` for
--                                each one that is now true, and dequeue it
--   _tts_mock.wait_timeout()  -> expire every pending window; fire
--                                `timeoutFunc` INSTEAD of `toRunFunc`, which
--                                is what TTS does -- it calls one or the
--                                other, never both
--
-- The queue is cleared by _tts_mock.snapshot()/restore(), so a registration
-- left pending by one test can never fire inside another.
local wait_queue = {}
local time_queue = {}
local time_deferred = false
local frames_deferred = false

_G.Wait = {
    time = function(func, seconds)
        if time_deferred then
            table.insert(time_queue, { run = func, seconds = seconds })
            return
        end
        if func then
            func()
        end
    end,
    frames = function(func, frames_count)
        -- S98 round 2: a motion is written every FRAME once the game clock
        -- runs, so a spec that runs the clock opts in to parking frames with
        -- its Wait.time (_tts_mock.wait_frames_defer). A parked frame reports
        -- 1/60 s a frame as its delay.
        if time_deferred and frames_deferred then
            table.insert(time_queue, { run = func, seconds = (frames_count or 1) / 60 })
            return
        end
        if func then
            func()
        end
    end,
    ---TTS signature: Wait.condition(toRunFunc, conditionFunc, timeout, timeoutFunc).
    condition = function(func, condition_func, timeout, timeout_func)
        local satisfied = true
        if condition_func then
            local ok, res = pcall(condition_func)
            satisfied = (ok and res) and true or false
        end
        if satisfied then
            if func then
                func()
            end
            return
        end
        table.insert(wait_queue, {
            run = func,
            cond = condition_func,
            timeout = timeout,
            on_timeout = timeout_func,
        })
    end,
    stop = function() end,
}

---How many Wait.condition registrations are still waiting on their predicate.
---@return integer
local function wait_pending()
    return #wait_queue
end

---Re-evaluate every pending predicate; run and dequeue the ones now true.
---@return integer fired
local function wait_settle()
    local fired = 0
    local keep = {}
    for _, entry in ipairs(wait_queue) do
        local satisfied = true
        if entry.cond then
            local ok, res = pcall(entry.cond)
            satisfied = (ok and res) and true or false
        end
        if satisfied then
            fired = fired + 1
            if entry.run then
                entry.run()
            end
        else
            table.insert(keep, entry)
        end
    end
    wait_queue = keep
    return fired
end

---Let every pending window expire: fire `timeoutFunc` INSTEAD of `toRunFunc`,
---then dequeue.
---
---A registration made WITHOUT a timeout argument survives this call untouched.
---That is not leniency, it is the distinction the spec is measuring: a bare
---two-argument `Wait.condition` has no window to expire and waits on its
---predicate forever, so "the 10 s went by" must leave it still armed.
---@return integer fired How many timeoutFuncs actually ran
local function wait_timeout()
    local fired = 0
    local keep = {}
    for _, entry in ipairs(wait_queue) do
        if entry.timeout then
            if entry.on_timeout then
                fired = fired + 1
                entry.on_timeout()
            end
        else
            table.insert(keep, entry)
        end
    end
    wait_queue = keep
    return fired
end

---Park every later `Wait.time` instead of running it inline, so a spec can
---observe the state of the world DURING a pause. Off by default; see the
---rationale above `_G.Wait`.
---@param on boolean|nil `false` restores the inline default; anything else defers
local function wait_time_defer(on)
    time_deferred = (on ~= false)
end

---S98 round 2: while `Wait.time` is deferred, park `Wait.frames` on the same
---queue too (a spec that runs the game clock, so a motion writes per frame).
---@param on boolean|nil `false` puts frames back inline
local function wait_frames_defer(on)
    frames_deferred = (on ~= false)
end

---How many `Wait.time` registrations are parked, waiting to be stepped.
---@return integer
local function wait_time_pending()
    return #time_queue
end

---The delay (in seconds) parked registration `i` asked for.
---@param i integer|nil defaults to the first
---@return number|nil
local function wait_time_seconds(i)
    local entry = time_queue[i or 1]
    return entry and entry.seconds or nil
end

---Let the parked pauses elapse: fire every callback in registration order and
---dequeue it. A callback that schedules a further `Wait.time` lands on the NEXT
---queue rather than this one, so one `step()` is one frame, not a cascade.
---@return integer fired
local function wait_time_step()
    local due = time_queue
    time_queue = {}
    local fired = 0
    for _, entry in ipairs(due) do
        fired = fired + 1
        if entry.run then
            entry.run()
        end
    end
    return fired
end

---Drop every pending registration without running anything, and put
---`Wait.time` back on its inline default. Both halves matter for isolation: a
---parked pause belongs to the test that scheduled it, and the deferral MODE is
---a file-local upvalue that `snapshot()`/`restore()` cannot reach by walking
---`_G`.
local function wait_reset()
    wait_queue = {}
    time_queue = {}
    time_deferred = false
    frames_deferred = false
end

_G.Timer = {
    create = function() end,
    destroy = function() end,
}

_G.Player = setmetatable({
    getPlayers = function()
        return {}
    end,
    getAvailableColors = function()
        return { "White", "Red", "Blue" }
    end,
    getSpectators = function()
        return {}
    end,
}, {
    -- Player["Red"], Player["Blue"], etc.
    __index = function(_, color)
        return {
            color = color,
            steam_name = "Test_" .. color,
            seated = false,
            host = false,
            promoted = false,
            admin = false,
            promote = function() end,
            changeColor = function() end,
            broadcast = function() end,
            print = function() end,
            pingTable = function() end,
            lookAt = function() end,
        }
    end,
})

_G.Turns = {
    enable = false,
    type = 1,
    order = {},
    turn_color = "",
    pass_turns = true,
}

_G.Physics = {
    cast = function()
        return {}
    end,
    play_area = { x = 0, y = 0, z = 0 },
}

_G.Notes = {
    getNotebookTabs = function()
        return {}
    end,
    addNotebookTab = function()
        return 0
    end,
    editNotebookTab = function() end,
    removeNotebookTab = function() end,
}

_G.WebRequest = {
    get = function(_url, callback)
        if callback then
            callback({ is_error = false, text = "" })
        end
    end,
    put = function() end,
    post = function() end,
    custom = function() end,
}

_G.MusicPlayer = {
    setCurrentAudioclip = function() end,
    getCurrentAudioclip = function()
        return {}
    end,
}

_G.Lighting = {
    apply = function() end,
    ambient_type = 0,
    ambient_intensity = 1,
}

_G.Time = {
    time = 0,
    delta_time = 0.016,
    fixed_delta_time = 0.016,
}

-- ============================================================
-- TTS global functions
-- ============================================================

_G.spawnObject = function(params)
    local obj = make_object(params)
    if params and params.callback_function then
        params.callback_function(obj)
    end
    return obj
end
_G.spawnObjectJSON = function(_params)
    return make_object()
end
_G.spawnObjectData = function(_params)
    return make_object()
end
_G.getObjectFromGUID = function(guid)
    return make_object({ guid = guid })
end
_G.getAllObjects = function()
    return {}
end
_G.destroyObject = function() end
_G.getSeatedPlayers = function()
    return {}
end
_G.startLuaCoroutine = function(_obj, _func_name)
    return 1
end
_G.sendExternalMessage = function() end
_G.printToAll = function() end
_G.printToColor = function() end
_G.broadcastToAll = function() end
_G.broadcastToColor = function() end
_G.log = function() end
_G.logStyle = function() end

-- ============================================================
-- TTS constructors
-- ============================================================

_G.Vector = function(x, y, z)
    return { x = x or 0, y = y or 0, z = z or 0 }
end

_G.Color = setmetatable({
    white = { r = 1, g = 1, b = 1, a = 1 },
    black = { r = 0, g = 0, b = 0, a = 1 },
    red = { r = 1, g = 0, b = 0, a = 1 },
    blue = { r = 0, g = 0, b = 1, a = 1 },
    green = { r = 0, g = 1, b = 0, a = 1 },
}, {
    __call = function(_, r, g, b, a)
        return { r = r or 0, g = g or 0, b = b or 0, a = a or 1 }
    end,
})

-- ============================================================
-- TTS 'self' — represents the object running the script.
-- In Global scripts, self is the Global object.
-- ============================================================

_G.self = make_object({ guid = "global" })

_G.Global = {
    getVar = function()
        return nil
    end,
    setVar = function() end,
    call = function()
        return nil
    end,
    getTable = function()
        return {}
    end,
    setTable = function() end,
    setVectorLines = function() end,
    getVectorLines = function()
        return {}
    end,
    UI = _G.UI,
}

-- ============================================================
-- Export make_object for tests that need custom object stubs
-- ============================================================

_G._tts_mock = {
    make_object = make_object,
    wait_pending = wait_pending,
    wait_settle = wait_settle,
    wait_timeout = wait_timeout,
    wait_reset = wait_reset,
    wait_time_defer = wait_time_defer,
    wait_frames_defer = wait_frames_defer,
    wait_time_pending = wait_time_pending,
    wait_time_seconds = wait_time_seconds,
    wait_time_step = wait_time_step,
}

-- Load the generated CARD_ID_MAP so engine tests see it as a global.
do
    local f = loadfile("lua/card_id_map.lua")
    if f then
        f()
    end
end

-- ============================================================
-- Cross-test isolation: _tts_mock.snapshot() / _tts_mock.restore()
-- ============================================================
--
-- WHY THIS EXISTS
--
-- busted runs the whole suite in one Lua state. It DOES insulate spec
-- *files* from each other (`package.loaded` is snapshotted per file, so
-- every engine module table is rebuilt fresh at each file boundary), but
-- it does NOT insulate individual tests. Every engine module is a mutable
-- `_G` table, so a test that does `Combat.validate_melee_attack = stub`
-- or `_G.Bridge = { one_key = ... }` changes it for every LATER test in
-- the same file. Under the default alphabetical order the suite is green
-- by luck; `busted --shuffle-tests` reorders within each file and any
-- polluter that lands ahead of its victim wins.
--
-- HOW TO USE IT
--
-- In the file's OUTERMOST describe:
--
--     before_each(function()
--         _tts_mock.snapshot()   -- FIRST line
--         ... the file's own setup ...
--     end)
--
--     after_each(function()
--         ... the file's own teardown ...
--         _tts_mock.restore()    -- LAST line
--     end)
--
-- Order matters. `snapshot()` must run before the file's own setup so the
-- snapshot is of the *clean* surface, and `restore()` must run after the
-- file's own teardown so a teardown that puts back a captured-stale value
-- cannot re-pollute after we have cleaned up. busted runs hooks
-- outermost-first for before_each and outermost-last for after_each, so
-- nested describes are wrapped automatically.
--
-- WHAT IT COVERS
--
--   * whole-table replacement — `_G.Combat = { effective_stat = fn }`
--   * method stubs on the real table — `Bridge.clear_unit_buttons = noop`
--   * module constants rebound in place — `Placement.STAGES`
--   * module-internal caches — any `_`-prefixed table field is restored
--     one level deep, which covers `Bridge._bid_zone_guids.player1 = ...`
--     and friends that are mutated in place rather than reassigned
--   * the mock's own `_G` surface — `printToAll` spies, `UI.setAttribute`
--     overrides, `JSON.encode` replacements, `getObjectFromGUID` stubs
--
-- ONE RULE FOR SPEC AUTHORS
--
-- `require` a module at FILE scope, never inside a `before_each` or an `it`.
-- restore() is authoritative: a module global that was absent when the test
-- started is absent again when it ends. Because `require` memoises, a lazy
-- `require("effects.skills")` inside a hook publishes `_G.APSkills` on its
-- first execution only -- every later test in that describe would silently
-- see nil. (That was already true before this helper existed; the helper just
-- stops the first test's side effect from papering over it.)
--
-- WHAT IT DOES NOT COVER
--
-- File-local upvalues inside `lua/` modules are unreachable from a spec
-- (e.g. ui.lua's `_bid_confirm` / `_deploy_confirm` / `_place_confirm` /
-- `_equip_confirm` latches). Those still need an explicit cancel call in
-- the owning spec's after_each.
--
-- Module table IDENTITY is always preserved: engine modules capture each
-- other by reference and feature-detect methods at call time, so restore
-- refills the original table in place rather than swapping in a copy.
-- Same for `_G.UI`, which `_G.Global.UI` aliases.

-- Engine module tables. Mirrors the "Engine module tables" block in
-- .luacheckrc; keep the two in sync when a module is added.
local ISOLATED_MODULES = {
    "ActiveRelics",
    "Actions",
    "APSkills",
    "Bidding",
    "Bridge",
    "CARD_DB",
    "CARD_ID_MAP",
    "CARD_SPAWN_DB",
    "Combat",
    "Config",
    "DebugOverlay",
    "DebugSpawn",
    "EffectRegistry",
    "Endgame",
    "Engagement",
    "Events",
    "Flow",
    -- lua/game_log.lua: the game log (S193 item 6.13).
    "GameLog",
    "Geometry",
    "HudCompat",
    "Legacies",
    -- lua/loading.lua: the loading overlay's session (shown / parts / id).
    "Loading",
    "ModIntegrity",
    "Movement",
    "Phases",
    "Placement",
    "ResolutionStack",
    "Setup",
    "SKILL_DB",
    "Spells",
    "SpellsSwift",
    "State",
    "StatMods",
    "Templates",
    "Terrain",
    "TestRunner",
    "UI_Decision",
    "UI_Engine",
    -- S81: lua/bot.lua's driver state (the roster lives on State).
    "Bot",
}

-- The mock's own globals, installed above. Each is a process-wide
-- singleton shared by every spec.
local ISOLATED_MOCKS = {
    "broadcastToAll",
    "broadcastToColor",
    "Color",
    "destroyObject",
    "getAllObjects",
    "getObjectFromGUID",
    "getSeatedPlayers",
    "Global",
    "group",
    "JSON",
    "Lighting",
    "log",
    "logStyle",
    "MusicPlayer",
    "Notes",
    "Physics",
    "Player",
    "printToAll",
    "printToColor",
    "self",
    "sendExternalMessage",
    "spawnObject",
    "spawnObjectData",
    "spawnObjectJSON",
    "startLuaCoroutine",
    "Time",
    "Timer",
    "Turns",
    "UI",
    "Vector",
    "Wait",
    "WebRequest",
}

local ISOLATED_NAMES = {}
for _, n in ipairs(ISOLATED_MODULES) do
    table.insert(ISOLATED_NAMES, n)
end
for _, n in ipairs(ISOLATED_MOCKS) do
    table.insert(ISOLATED_NAMES, n)
end

---Snapshot one table: every top-level key by value, plus a one-level-deep
---copy of **every** table-valued field. Deeper structures are shared by
---reference — the engine rebuilds those wholesale rather than editing them in
---place.
---
---S24 Stage 4 review (MAJOR): this originally deep-copied only `_`-prefixed
---fields, on the assumption that module-internal caches follow that naming
---convention. They mostly do, but the PUBLIC definition tables do not, and
---specs write into them by key: `Spells.DEFINITIONS`, `APSkills.DEFINITIONS`,
---`StatMods.DEFINITIONS`, `Templates.DEFINITIONS` / `.CARD_SKILL_OVERRIDES` /
---`.EQUIP_EXTRAS` / `.CONDITIONS`.
---
---That gap was measurable and asymmetric: `spec/effects/spells_spec.lua`
---inserts BOTH a `CARD_DB[name]` and a `Spells.DEFINITIONS[name]` and cleans up
---neither, so the `CARD_DB` half was being reverted while the `DEFINITIONS`
---half leaked — leaving later tests running against a spell definition with no
---card behind it. Sharper still, `effects/skills.lua`'s `get_grantable_skills`
---/ `get_available_skills` iterate `pairs(APSkills.DEFINITIONS)` wholesale, so
---one injected fake skill silently changes the grantable list for every later
---test in the file.
---@param t table
---@return table
local function snapshot_table(t)
    local fields = {}
    local nested = nil
    for k, v in pairs(t) do
        fields[k] = v
        if type(v) == "table" then
            local inner = {}
            for k2, v2 in pairs(v) do
                inner[k2] = v2
            end
            nested = nested or {}
            nested[v] = inner
        end
    end
    return { ref = t, fields = fields, nested = nested, meta = getmetatable(t) }
end

---Refill `target` in place so it holds exactly the keys in `fields`.
---@param target table
---@param fields table
local function refill(target, fields)
    for k in pairs(target) do
        if fields[k] == nil then
            target[k] = nil
        end
    end
    for k, v in pairs(fields) do
        target[k] = v
    end
end

local function restore_entry(name, snap)
    if snap.absent then
        _G[name] = nil
        return
    end
    if snap.ref == nil then
        _G[name] = snap.value
        return
    end
    refill(snap.ref, snap.fields)
    setmetatable(snap.ref, snap.meta)
    if snap.nested then
        for tbl, inner in pairs(snap.nested) do
            refill(tbl, inner)
        end
    end
    _G[name] = snap.ref
end

local snapshot_stack = {}

---Record the shared engine-module + mock-global surface. Call as the
---first statement of a spec file's outermost `before_each`.
function _G._tts_mock.snapshot()
    -- A Wait registration that never came due belongs to the test that made
    -- it. Carrying it into the next one would let a closure over a dead card
    -- object fire against fresh state. This also puts Wait.time back on its
    -- inline default, which nothing else here can do: the deferral mode is a
    -- file-local upvalue, not a key on the `_G.Wait` table this walks.
    wait_reset()
    local bridge = rawget(_G, "Bridge")
    if type(bridge) == "table" and type(rawget(bridge, "reset_returning")) == "function" then
        bridge.reset_returning()
    end
    local frame = {}
    for _, name in ipairs(ISOLATED_NAMES) do
        local v = rawget(_G, name)
        if v == nil then
            frame[name] = { absent = true }
        elseif type(v) == "table" then
            frame[name] = snapshot_table(v)
        else
            frame[name] = { value = v }
        end
    end
    -- S193 (item 6.13): the handler LISTS too. The walk above restores
    -- Events._handlers one level deep (event -> list), but Events.on appends to
    -- an existing list IN PLACE, so a handler a test registered on an event
    -- that already had a list at snapshot time (every event a module-load
    -- subscriber watches -- the game log watches on_move_resolved) survived
    -- the restore. Measured: s154 J3 inherited four terrain hazard handlers.
    local ev = rawget(_G, "Events")
    local hs = type(ev) == "table" and rawget(ev, "_handlers") or nil
    if type(hs) == "table" then
        local lists = {}
        for _, list in pairs(hs) do
            if type(list) == "table" then
                local copy = {}
                for i, e in ipairs(list) do
                    copy[i] = e
                end
                lists[list] = copy
            end
        end
        frame["~handler_lists"] = lists
    end
    table.insert(snapshot_stack, frame)
end

---Undo every change made to that surface since the matching `snapshot()`.
---Call as the last statement of a spec file's outermost `after_each`.
---A `restore()` with no matching `snapshot()` is a no-op.
function _G._tts_mock.restore()
    wait_reset()
    -- S180 fix round: a model's "returning" mark is cleared by a Wait
    -- registration, which wait_reset() just dropped; the mark lives in a
    -- bridge.lua block local (not a Bridge field, so the table walk below
    -- cannot give it back), so forget it here too.
    local bridge = rawget(_G, "Bridge")
    if type(bridge) == "table" and type(rawget(bridge, "reset_returning")) == "function" then
        bridge.reset_returning()
    end
    local frame = table.remove(snapshot_stack)
    if not frame then
        return
    end
    for _, name in ipairs(ISOLATED_NAMES) do
        restore_entry(name, frame[name])
    end
    for list, copy in pairs(frame["~handler_lists"] or {}) do
        for i = #list, 1, -1 do
            list[i] = nil
        end
        for i, e in ipairs(copy) do
            list[i] = e
        end
    end
end
