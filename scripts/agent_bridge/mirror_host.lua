-- luacheck: globals _tts_mock onLoad AgentView AgentSnapshot Bot State EffectRegistry Terrain Engagement Spells
-- luacheck: globals Game EngineMode CARD_ID_MAP Mirror
-- The agent mirror (S178 stage 3 phase I, docs/progress/phase_4l.md "Stage 3"): a second Lua state holding the
-- SAME engine code as the mod (lua/_build_order.txt, in that order), loaded from the snapshot the mod took at a remote
-- decision (lua/agent_snapshot.lua), that builds the /decision body and query results at native speed. TTS stays the
-- only authority: what these builds change in the view's and the bot's memory goes back as a write-back.
--
-- Driven by scripts/agent_bridge/mirror.py (lupa.lua52, one runtime per game):
--   Mirror.boot(root, { world = "facts" | "botmatch", seekers = {...} })   -- once
--   Mirror.load(text)        -- one decision's snapshot (a new decision replaces the last)
--   Mirror.payload()         -- body json, write-back json|nil, stub calls
--   Mirror.query(req_json)   -- result json, write-back json|nil, stub calls
-- A build that called a closure of the live engine (a stub) is refused: the mod builds that decision itself.
Mirror = {}

local function now()
    return os.clock()
end

---Tests and the fidelity harness only: `pairs` in sorted key order (so two Lua states that built their tables in a
---different order iterate them alike). The mod never runs this; the bridge's mirror does not either.
function Mirror.det_pairs(mode)
    local raw_next, tsort, raw_pairs = next, table.sort, pairs
    local RANK = { number = 1, string = 2, boolean = 3 }
    local function before(a, b)
        local ta, tb = type(a), type(b)
        if ta ~= tb then
            return (RANK[ta] or 4) < (RANK[tb] or 4)
        end
        if ta == "number" or ta == "string" then
            return a < b
        end
        if ta == "boolean" then
            return (not a) and b
        end
        return tostring(a) < tostring(b)
    end
    pairs = function(t) -- luacheck: ignore 121
        local mt = getmetatable(t)
        if (mt and mt.__pairs) or type(t) ~= "table" then
            return raw_pairs(t)
        end
        local keys, n = {}, 0
        for k in raw_next, t do
            n = n + 1
            keys[n] = k
        end
        if n > 1 then
            -- (review 5B) mode "rev": the reversed order (an order-independence test against a det=1 control)
            tsort(keys, (mode == "rev") and function(a, b)
                return before(b, a)
            end or before)
        end
        local i = 0
        return function()
            while i < n do
                i = i + 1
                local k = keys[i]
                local v = rawget(t, k)
                if v ~= nil then
                    return k, v
                end
            end
            return nil
        end,
            t,
            nil
    end
end

---Load the engine in the mod's own order (lua/_build_order.txt) on top of the TTS mock.
function Mirror.boot(root, opts)
    opts = opts or {}
    local t0 = now()
    Mirror.root = root
    Mirror.opts = opts
    package.path = root .. "/lua/?.lua;" .. root .. "/lua/?/init.lua;" .. package.path
    if opts.det and opts.det ~= "0" then
        Mirror.det_pairs(opts.det)
    end
    -- (round 3) the stamped bytes (the bridge read them once: mirror.py sources); a file only without them (tools)
    local srcs = type(opts.sources) == "table" and opts.sources or nil
    local function run(rel)
        local src = srcs and srcs[rel]
        if src then
            -- (security review) as text only, in the global (sandboxed) environment: mirror.py _BOOT
            return assert(load(src, "@" .. rel, "t"))()
        end
        assert(srcs == nil, "agent mirror: a source the stamp does not cover: " .. rel)
        return dofile(root .. "/" .. rel)
    end
    if not rawget(_G, "_tts_mock") then
        run("spec/tts_mock.lua")
    end
    local order = {}
    if type(opts.files) == "string" and opts.files ~= "" then
        -- the bridge's list (scripts/build_lua.py mirror_files: the build order minus the dev modules), the files
        -- its code stamp covers
        for line in opts.files:gmatch("[^\n]+") do
            order[#order + 1] = line
        end
    else
        local f = assert(io.open(root .. "/lua/_build_order.txt", "r"))
        for line in f:lines() do
            line = line:gsub("%s+$", "")
            if line ~= "" and not line:find("^#") then
                order[#order + 1] = line
            end
        end
        f:close()
    end
    for _, name in ipairs(order) do
        run("lua/" .. name)
    end
    if not rawget(_G, "AgentSnapshot") then
        run("lua/agent_snapshot.lua")
    end
    if opts.world == "botmatch" then
        -- the headless harness's world (the fidelity test only)
        Game = dofile(root .. "/scripts/bot_match/game.lua")
        Game.World = dofile(root .. "/scripts/bot_match/world.lua")
        Game.DECKS = dofile(root .. "/scripts/bot_match/seeker_decks.lua")
        Game.TERRAIN = dofile(root .. "/scripts/bot_match/terrain_fixture.lua")
        Game._loaded = true
    end
    if EngineMode then
        EngineMode.enabled = true
    end
    -- (round 3, group 3) a footprint probe is TTS's physics: here only the probes the snapshot carries
    -- (Geometry._footprint_cache, re-posed) are served; a raw one counts as a closure of the live engine (the build
    -- is refused) and gives nothing
    if Geometry and Geometry.probe_footprint_raw then
        Geometry.probe_footprint_raw = Mirror.raw_probe
    end
    Mirror.order = order
    Mirror.t_boot = now() - t0
    return Mirror.t_boot
end

local function xyz(x, y, z)
    return { x = x or 0, y = y or 0, z = z or 0 }
end

---(round 3, group 3; round 5, L2) the footprint probe's raycast: TTS's physics. Served only from TTS's own record of
---a raw probe of that piece at that very pose (Geometry._raw_probes, shipped: a tilted piece, or one the cache could
---not keep); anything else counts as a closure of the live engine (the build is refused) and gives nothing.
function Mirror.raw_probe(guid, popts)
    local rec = Geometry and type(Geometry._raw_probes) == "table" and Geometry._raw_probes[guid]
    local obj = getObjectFromGUID and getObjectFromGUID(guid)
    if type(rec) == "table" and type(rec.fp) == "table" and obj and Geometry.probe_pose_key then
        local res = (popts and popts.resolution) or 0.25
        if rec.key == Geometry.probe_pose_key(obj, res) then
            Mirror.raw_served = (Mirror.raw_served or 0) + 1
            local fp = rec.fp
            local polys = {}
            for _, poly in ipairs(fp.polygons or {}) do
                local p = {}
                for _, v in ipairs(poly) do
                    p[#p + 1] = { v[1], v[2] }
                end
                polys[#polys + 1] = p
            end
            return Geometry.make_footprint(polys, { fp.origin[1], fp.origin[2] }, fp.rotation_y)
        end
    end
    AgentSnapshot.closure_calls = (AgentSnapshot.closure_calls or 0) + 1
    Mirror.raw_probes = (Mirror.raw_probes or 0) + 1
    return nil
end

---A stand-in object answering the reads a fact recorded (AgentSnapshot.world_facts' array).
local function fact_object(f)
    local o = { type = f[3], loading_custom = f[30] }
    o.guid = f[1]
    o.getGUID = function()
        return f[1]
    end
    o.getName = function()
        return f[2]
    end
    o.getNickname = o.getName
    o.getPosition = function()
        return xyz(f[4], f[5], f[6])
    end
    o.getRotation = function()
        return xyz(f[7], f[8], f[9])
    end
    o.getScale = function()
        return xyz(f[10], f[11], f[12])
    end
    o.getBoundsNormalized = function()
        return { size = xyz(f[13], f[14], f[15]), center = xyz(f[16], f[17], f[18]), offset = xyz(0, 0, 0) }
    end
    o.getBounds = function()
        return { size = xyz(f[19], f[20], f[21]), center = xyz(f[22], f[23], f[24]), offset = xyz(0, 0, 0) }
    end
    o.isDestroyed = function()
        return f[25] == true
    end
    o.getGMNotes = function()
        return f[26] or ""
    end
    o.getCustomObject = function()
        if f[32] ~= nil then
            -- (round 5, L2) as TTS gave it: no table, or a table whose parts read as TTS's did (a custom token has
            -- no mesh: tostring(nil) on both sides, so the footprint cache's signature is the same text)
            if f[32] ~= true then
                return nil
            end
            local function part(x)
                if x == false then
                    return nil
                end
                return x
            end
            -- (S192 B2 fix round, A1) a terrain piece's image too: its regions are resolved by it (CARD_DB texture
            -- variants), as placement.lua reads it live
            return { mesh = part(f[27]), diffuse = part(f[28]), collider = part(f[29]), image = part(f[33]) }
        end
        if f[27] == "" and f[28] == "" then
            return nil
        end
        return { mesh = f[27], diffuse = f[28], collider = f[29] }
    end
    -- (S192 B2 fix round, A1) a terrain piece's obstacle tag as the facts recorded it (f[34]: "tall" / "short")
    o.hasTag = function(t)
        return (t == "tall_obstacle" and f[34] == "tall") or (t == "short_obstacle" and f[34] == "short")
    end
    return setmetatable(o, {
        __index = function(_, k)
            if type(k) == "string" and k:find("^%l+%u") then
                return function() end
            end
            return nil
        end,
    })
end

Mirror.fact_object = fact_object

---A plain deep copy (tables of data; a metatable is kept by reference).
function Mirror.deep_copy(v, seen)
    if type(v) ~= "table" then
        return v
    end
    seen = seen or {}
    if seen[v] then
        return seen[v]
    end
    local c = {}
    seen[v] = c
    for k, x in pairs(v) do
        c[Mirror.deep_copy(k, seen)] = Mirror.deep_copy(x, seen)
    end
    return setmetatable(c, getmetatable(v))
end

local function fresh_world()
    -- the mock's pending Waits are dropped (its snapshot does that); the frame it pushes is popped again at once, or
    -- every load would keep one (review B M3: 9.8 -> 58.5 MB over 61 loads)
    _tts_mock.snapshot()
    _tts_mock.restore()
    if Mirror.opts.world == "botmatch" then
        local seats = Mirror.opts.seekers or { player1 = "sigrith", player2 = "thundersteps" }
        local bag_positions = nil
        if Setup and Setup._asset_positions then
            local ap = Setup._asset_positions()
            bag_positions = {
                player1 = ap.Red and ap.Red.terrain_bag and ap.Red.terrain_bag.position,
                player2 = ap.Blue and ap.Blue.terrain_bag and ap.Blue.terrain_bag.position,
            }
        end
        Mirror.world = Game.World.install({
            husks = true,
            terrain = { player1 = Game.terrain_of(seats.player1), player2 = Game.terrain_of(seats.player2) },
            bag_positions = bag_positions,
            base_radius_of = Game.base_radius_of,
        })
    end
    if not Mirror._booted then
        onLoad("")
        Mirror._booted = true
        -- the function fields this state has after its load (the snapshot names only the ones that differ)
        AgentSnapshot.baseline()
        -- (round 4, F-D) the boot values of the memories this runtime keeps itself (a TTS load starts them again)
        AgentSnapshot.owned_boot()
        -- what each unshipped cache is in a fresh runtime (a load puts it back)
        Mirror.cache_init = {}
        for g, fields in pairs(AgentSnapshot.CACHES) do
            local mt = rawget(_G, g)
            for k in pairs(fields) do
                local v = type(mt) == "table" and rawget(mt, k) or nil
                -- the boot value itself, copied (Bot._last_eval boots as { profiles = 0, cache_hits = 0, ... }: an
                -- empty table there breaks the bot's evaluator, measured in the first phase II run)
                Mirror.cache_init[g .. "." .. k] = { v = Mirror.deep_copy(v) }
            end
        end
    end
end

---The world of one snapshot (its facts).
local function install_world(facts)
    facts = facts or {}
    if Mirror.opts.world == "botmatch" and Mirror.world then
        local w = Mirror.world
        for _, f in ipairs(facts) do
            local o = w.objects[f[1]]
            if o then
                o.pos = xyz(f[4], f[5], f[6])
                o.rot = xyz(f[7], f[8], f[9])
                o.destroyed = f[25] == true
            elseif f[31] then
                local p = w.piece(f[1], f[2], { f[4], f[5], f[6] }, { f[19], f[21] }, { type = f[3] })
                if f[26] and f[26] ~= "" and p.setGMNotes then
                    p.setGMNotes(f[26])
                end
                local fo = fact_object(f)
                p.getBoundsNormalized = fo.getBoundsNormalized
                p.getBounds = fo.getBounds
            end
        end
        return
    end
    local by, order = {}, {}
    for _, f in ipairs(facts) do
        local o = fact_object(f)
        by[f[1]] = o
        if f[31] then
            order[#order + 1] = o
        end
    end
    _G.getObjectFromGUID = function(g)
        return by[g]
    end
    _G.getAllObjects = function()
        local out = {}
        for i, o in ipairs(order) do
            out[i] = o
        end
        return out
    end
end

---Load one snapshot. Returns timings, the terrain signature this runtime now holds, missing function names.
function Mirror.load(text)
    local t0 = now()
    -- (round 5, H-I) the recipes of the decision before are never read again
    if Bot and Bot.recipe_reset then
        Bot.recipe_reset()
    end
    fresh_world()
    local g = AgentSnapshot.decode(text)
    local t1 = now()
    local missing = AgentSnapshot.restore(g)
    install_world(AgentSnapshot._last and AgentSnapshot._last.world)
    local t2 = now()
    -- (round 3, game D of the chained runs) the activation-scoped spell effects an EARLIER decision's rehydrate
    -- registered here are dropped first: TTS ended them with their activation, and the state this snapshot carries
    -- names the live ones (a +3 ACC buff of the last activation was still counted here: the body read ACC 6, TTS 3)
    if Spells and type(Spells._activation_effects) == "table" then
        for _, sid in ipairs(Spells._activation_effects) do
            Events.off(sid)
        end
        Spells._activation_effects = {}
    end
    -- (round 3, game D) and the handlers of a unit an earlier snapshot held that this one no longer does (defeated,
    -- removed): TTS dropped them with the unit; the rehydrate below registers the live units' own again
    Mirror.seen_units = Mirror.seen_units or {}
    local gone = {}
    for sid in pairs(type(Events._handlers_by_source) == "table" and Events._handlers_by_source or {}) do
        local u = type(sid) == "string" and sid:match("^([^:]+):") or nil
        if u and Mirror.seen_units[u] and not (State.units and State.units[u]) then
            gone[#gone + 1] = sid
        end
    end
    table.sort(gone)
    for _, sid in ipairs(gone) do
        Events.off(sid)
    end
    for uid in pairs(State.units or {}) do
        Mirror.seen_units[uid] = true
    end
    if EffectRegistry and EffectRegistry.rehydrate_after_load then
        EffectRegistry.rehydrate_after_load()
    end
    if Terrain and Terrain.rehydrate_after_load then
        Terrain.rehydrate_after_load()
    end
    if Spells and Spells.rehydrate_activation_effects then
        pcall(Spells.rehydrate_activation_effects)
    end
    Bot._clock = nil
    -- the single fields a rehydrate resets (EffectRegistry._suspended / _open_loans) are the live ones again
    AgentSnapshot.apply_single_fields()
    -- the caches the snapshot does not ship start empty, as in a fresh runtime: one kept from the last decision's
    -- builds answers differently (measured: the chained fidelity run, decision 16 of seed 3)
    for gname, fields in pairs(AgentSnapshot.CACHES) do
        local mt = rawget(_G, gname)
        if type(mt) == "table" then
            for k in pairs(fields) do
                local init = Mirror.cache_init[gname .. "." .. k]
                mt[k] = init and Mirror.deep_copy(init.v) or nil
            end
        end
    end
    for _, s in ipairs(AgentSnapshot.SUBSKIP) do
        local t = AgentSnapshot.path_get(s[1])
        if type(t) == "table" and type(t[s[2]]) == "table" then
            t[s[2]] = {}
        end
    end
    -- the rehydrate wrote nothing a write-back should carry: the baseline is taken after it
    AgentSnapshot.wb_begin()
    AgentSnapshot.closure_calls = 0
    local t3 = now()
    Mirror.cur = Bot._remote and Bot._remote.cur
    -- a handler TTS holds on a value event that this runtime did not rebuild (a skill's transient closure): this
    -- decision's builds would read other numbers, so it is refused (the body is built in TTS)
    Mirror.lacking = nil
    -- (round 3, group 3) the handlers TTS made from a name and data (a skill's transient modifier): registered here
    -- again, the previous load's dropped; one that cannot be made the same refuses the decision as a lacking one
    local okn, nwhy = AgentSnapshot.install_named(AgentSnapshot._last and AgentSnapshot._last.vals["~named"])
    if not okn then
        Mirror.lacking = nwhy
    end
    -- (round 4, F-E) every handler (rehydrated or named) takes its place in TTS's own order
    AgentSnapshot.apply_handler_order(AgentSnapshot._last and AgentSnapshot._last.vals["~order"])
    local want = type(g.roots["~handlers"]) == "table" and AgentSnapshot._last and AgentSnapshot._last.vals["~handlers"]
    if type(want) == "table" then
        local have = {}
        for _, h in ipairs(AgentSnapshot.value_handlers()) do
            have[h] = true
        end
        for _, h in ipairs(want) do
            if not have[h] then
                Mirror.lacking = h
                break
            end
        end
        -- (round 3) and one this runtime holds that TTS does not (a handler left from an earlier decision): the same
        local wanted = {}
        for _, h in ipairs(want) do
            wanted[h] = true
        end
        for h in pairs(have) do
            if not wanted[h] and not Mirror.lacking then
                Mirror.lacking = h
            end
        end
    end
    local m = {}
    for k in pairs(missing or {}) do
        m[#m + 1] = k
    end
    table.sort(m)
    Mirror.loaded = true
    return (t1 - t0) * 1000, (t2 - t1) * 1000, (t3 - t2) * 1000, tostring(g.roots["~tsig"] or ""), table.concat(m, ",")
end

---Phase II: the rows of a decision whose snapshot came before them (cur.rows_pending), built here as the provider
---builds them in TTS, and their recipes (AgentView.recipes). nil and the reason when a row cannot travel.
function Mirror.rows(cur)
    local AV = AgentView
    local ok, rows = pcall(AV.rows, cur.item, "local")
    if not ok or type(rows) ~= "table" then
        return nil, "the rows build failed"
    end
    local rec, why = AV.recipes()
    if not rec then
        return nil, why
    end
    local out = {}
    for _, a in ipairs(rows) do
        if type(a) == "table" and not a.tried then
            out[#out + 1] = a
        end
    end
    if #out ~= #rows then
        return nil, "a row is marked tried"
    end
    if #out == 0 then
        -- a decision always has an option: none here is a build that read something it lacks
        return nil, "no rows"
    end
    -- the item as Bot.remote_set_options leaves it in TTS (Bot._remote is never written back: TTS installs its own)
    cur.options = out
    cur.rows_pending = nil
    return rec
end

---The /decision body for the decision in the snapshot (phase I: its rows were built in TTS and shipped; phase II:
---built here first, and their recipes returned as the fifth value).
function Mirror.payload()
    local AV = AgentView
    local cur = Mirror.cur
    if not (Mirror.loaded and cur) then
        return AV.json({ error = "no decision" }), nil, -1
    end
    local before = AgentSnapshot.closure_calls
    -- (round 5, REVIEW5B H-D) the build's changes to the mirror's own memory can be taken back (Mirror.rollback_build)
    -- when the agent never sees this build (dropped, refused, a stub, a trap)
    Mirror.build_cp = AgentSnapshot.owned_checkpoint(AV.C and AV.C.me or nil)
    if Mirror.lacking then
        return AV.json({ none = "a value handler this runtime lacks: " .. tostring(Mirror.lacking) }), nil, 0, false
    end
    -- (round 3, design 3) a field the snapshot did not ship reads as a trap: a build that read one is refused
    local traps0 = AgentSnapshot.trap_hits
    local rows = nil
    if cur.rows_pending then
        local rec, rwhy = Mirror.rows(cur)
        if not rec then
            return AV.json({ none = "rows: " .. tostring(rwhy) }), nil, AgentSnapshot.closure_calls - before, false
        end
        rows = rec
    end
    local p = Bot._RM.packet(cur)
    local ok, body, why = pcall(AV.payload, p)
    local out = ok and (body or { none = why }) or { fault = tostring(body) }
    local stubs = AgentSnapshot.closure_calls - before
    if AgentSnapshot.trap_hits ~= traps0 then
        Mirror.trapped_builds = (Mirror.trapped_builds or 0) + 1
        return AV.json({ none = "a field the snapshot did not ship: " .. Mirror.trap_names() }), nil, 0, false
    end
    -- (round 3, design 1) the rows ride in the write-back as data (their deliveries as recipe names and arguments)
    local wb, wwhy = AgentSnapshot.writeback(rows)
    if rows ~= nil and wb == nil then
        return AV.json({ none = "rows: " .. tostring(wwhy) }), nil, stubs, false
    end
    return AV.json(out), wb, stubs, ok and body ~= nil, rows and "rows" or nil
end

---(round 5, H-D) the last build's memory changes taken back (the agent never saw it).
function Mirror.rollback_build()
    if Mirror.build_cp then
        AgentSnapshot.owned_rollback(Mirror.build_cp)
        Mirror.build_cp = nil
    end
end

---(round 5, H-E) the built-in bot took a decision of the agent seat: the plan memories start again.
function Mirror.after_handover()
    Mirror.build_cp = nil
    AgentSnapshot.owned_reset_plans()
end

---(round 3, design 3) the names of the fields the last builds read as traps (no values: names only), sorted.
function Mirror.trap_names()
    local out = {}
    for k in pairs(AgentSnapshot.trapped or {}) do
        out[#out + 1] = k
    end
    table.sort(out)
    return table.concat(out, ",")
end

---A query's CPU budget (seconds) in the mirror.
Mirror.QUERY_BUDGET_S = 20

---One query for the open decision, in AgentLink._query's frame.
function Mirror.query(req_json, seat)
    local AV = AgentView
    local okd, req = pcall(AgentSnapshot.decode, req_json)
    if not okd or type(req) ~= "table" then
        return AV.json({ error = "unknown query" }), nil, 0
    end
    local before = AgentSnapshot.closure_calls
    if Mirror.lacking then
        -- (as a stub call: the bridge sends this query to TTS)
        return AV.json({ error = "the query failed" }), nil, 1
    end
    local traps0 = AgentSnapshot.trap_hits
    AV.C.me = seat
    AV._ext_memo, AV._rc = {}, {}
    -- review B minor: a query has a budget (Mirror.QUERY_BUDGET_S of CPU); past it the build is stopped and the
    -- agent is told so in fixed words (TTS would take far longer: it is never routed there). The next build's entry
    -- puts back what a stopped probe left (AgentView's entry wrapper: AV.probe_recover).
    local deadline = os.clock() + Mirror.QUERY_BUDGET_S
    local timed_out = false
    local function hook()
        if timed_out or os.clock() > deadline then
            if not timed_out then
                timed_out = true
                -- an engine pcall may catch it: from here every few instructions, so the build unwinds quickly
                debug.sethook(hook, "", 1000)
            end
            error("the mirror's query budget", 0)
        end
    end
    -- (round 3) a query stopped by its budget leaves no change: its write-back is none, its changes are taken back
    local cp = AgentSnapshot.wb_checkpoint()
    -- (round 4, F-H) and the memories this runtime keeps itself (F-D): a query cut short leaves none of its changes
    local ocp = AgentSnapshot.owned_checkpoint(seat)
    -- (REVIEW3B m4) LuaJIT runs compiled traces without count hooks: the budget holds only interpreted, so a query
    -- runs with the JIT off there (and its traces flushed)
    local jit_ = rawget(_G, "jit")
    if type(jit_) == "table" and jit_.off then
        jit_.off()
        jit_.flush()
    end
    debug.sethook(hook, "", 100000)
    if Engagement and Engagement.quiet_heal then
        Engagement.quiet_heal() -- (S186 cover round: an outside entry)
    end
    local ok, res = pcall(AV.query, req)
    debug.sethook()
    if type(jit_) == "table" and jit_.on then
        jit_.on()
    end
    AV._ext_memo, AV._rc = nil, nil
    -- (S186 fix round, review M4c: no engagement recompute after a query -- AV.query's entry puts the pairs back)
    if timed_out then
        Mirror.timeouts = (Mirror.timeouts or 0) + 1
        AgentSnapshot.wb_rollback(cp)
        AgentSnapshot.owned_rollback(ocp)
        return AV.json({
            error = "this query took more than "
                .. Mirror.QUERY_BUDGET_S
                .. " s to compute and was stopped: ask about fewer units or a narrower question",
        }),
            nil,
            0
    end
    if AgentSnapshot.trap_hits ~= traps0 then
        -- (round 3, design 3) the query read a field the snapshot did not ship: as a stub call (refused here)
        Mirror.trapped_builds = (Mirror.trapped_builds or 0) + 1
        return AV.json({ error = "the query failed", trapped = Mirror.trap_names() }), nil, 1
    end
    local result = (ok and type(res) == "table") and res or { error = "the query failed" }
    return AV.json(result), AgentSnapshot.writeback(), AgentSnapshot.closure_calls - before
end

return Mirror
