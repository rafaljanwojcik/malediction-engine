-- luacheck: globals _tts_mock
-- Learned policy: can the harness TRY a candidate and ROLL BACK? A proof, not a tool.
--
--   lua scripts/bot_match/branch_probe.lua [seed=7] [p1=sigrith:hard] [p2=thundersteps:hard] [menu=6] [rounds=3]
--
-- A full in-process snapshot: every table reachable from _G (package.loaded included) is copied shallowly, its
-- metatable kept, and every upvalue of every reachable Lua function recorded by upvalue id; a restore writes
-- the copies back INTO THE SAME tables (identity kept, so closures and pending callbacks that hold a table see
-- it restored) and the upvalues back with debug.setupvalue. The dice: math.random / math.randomseed are
-- replaced, BEFORE the engine loads, by a Lua generator whose state is a table (so the snapshot holds the RNG
-- position); every run here uses it, the baseline included.
--
-- The proof, in one process, deterministic (Game.set_deterministic):
--   baseline   the game played plain; every delivered answer traced (seat, decision, answer, unit,
--              Bot.fingerprint)
--   probe      the same game; at the `menu`-th action menu of a bot seat: snapshot; candidate A (the bot's own
--              first answer) played to the end of that unit's activation, the bot answering every prompt of
--              both seats, dice from the stream; the end state digested; restore; the menu's digest compared
--              with the original; the same for candidate B (another move of the list); restore; then the game
--              continues with the bot's own answer, and its trace must equal the baseline's step for step.
-- Prints one JSON line.

local real_clock = os.clock
local A = {}
for i = 1, #arg do
    local k, v = arg[i]:match("^([%w_]+)=(.*)$")
    if k then
        A[k] = v
    end
end

-- the RNG, as a table the snapshot can hold
local RNG = { s = 1 }
local M64 = 6364136223846793005
local INC = 1442695040888963407
local function nextu()
    RNG.s = RNG.s * M64 + INC
    return (RNG.s >> 11) & ((1 << 53) - 1)
end
math.randomseed = function(x) -- luacheck: ignore 122
    RNG.s = math.floor((tonumber(x) or 0) * 1000003) -- Lua 5.4 integers (the harness is 5.4)
    for _ = 1, 4 do
        nextu()
    end
end
math.random = function(m, n) -- luacheck: ignore 122
    local f = nextu() / (1 << 53)
    if m == nil then
        return f
    end
    if n == nil then
        m, n = 1, m
    end
    return m + math.floor(f * (n - m + 1))
end

local here = debug.getinfo(1, "S").source:gsub("^@", ""):gsub("\\", "/"):match("^(.*)/[^/]*$") or "."
local Game = dofile(here .. "/game.lua")
Game.load_engine(here .. "/../..")
Game.set_deterministic(true)

-- ---------------------------------------------------------------------------
-- The snapshot.
-- ---------------------------------------------------------------------------

local Snap = {}

function Snap.take(roots, skip)
    local tables, ups, seen, stack = {}, {}, {}, {}
    local n_tab, n_fn, n_c, n_thr, n_ud, n_ups = 0, 0, 0, 0, 0, 0
    local function visit(v)
        local t = type(v)
        if (t == "table" or t == "function" or t == "thread" or t == "userdata") and not seen[v] and not skip[v] then
            seen[v] = true
            stack[#stack + 1] = v
        end
    end
    for _, r in ipairs(roots) do
        visit(r)
    end
    while #stack > 0 do
        local v = stack[#stack]
        stack[#stack] = nil
        local t = type(v)
        if t == "table" then
            n_tab = n_tab + 1
            local copy = {}
            for k, x in next, v do
                copy[k] = x
                visit(k)
                visit(x)
            end
            local mt = debug.getmetatable(v)
            if mt then
                visit(mt)
            end
            tables[v] = { copy, mt }
        elseif t == "function" then
            local info = debug.getinfo(v, "Su")
            if info.what == "C" then
                n_c = n_c + 1
            else
                n_fn = n_fn + 1
                for i = 1, info.nups do
                    local _, x = debug.getupvalue(v, i)
                    local id = debug.upvalueid(v, i)
                    if not ups[id] then
                        ups[id] = { v, i, x }
                        n_ups = n_ups + 1
                    end
                    visit(x)
                end
            end
        elseif t == "thread" then
            n_thr = n_thr + 1
        else
            n_ud = n_ud + 1
            local mt = debug.getmetatable(v)
            if mt then
                visit(mt)
            end
        end
    end
    return {
        tables = tables,
        ups = ups,
        stats = {
            tables = n_tab,
            lua_functions = n_fn,
            c_functions = n_c,
            threads = n_thr,
            userdata = n_ud,
            upvalues = n_ups,
        },
    }
end

function Snap.restore(s)
    for t, rec in next, s.tables do
        local copy = rec[1]
        local k = next(t)
        while k ~= nil do
            local nk = next(t, k)
            if copy[k] == nil then
                rawset(t, k, nil)
            end
            k = nk
        end
        for kk, x in next, copy do
            if rawget(t, kk) ~= x then
                rawset(t, kk, x)
            end
        end
        if debug.getmetatable(t) ~= rec[2] then
            debug.setmetatable(t, rec[2])
        end
    end
    for _, u in next, s.ups do
        debug.setupvalue(u[1], u[2], u[3])
    end
end

-- ---------------------------------------------------------------------------
-- Digests.
-- ---------------------------------------------------------------------------

local function state_digest()
    local parts = { Bot.fingerprint(), "rng=" .. tostring(RNG.s) }
    local ids = {}
    for uid in pairs(State.units or {}) do
        ids[#ids + 1] = uid
    end
    table.sort(ids)
    for _, uid in ipairs(ids) do
        local u = State.units[uid]
        local p = u.position or {}
        parts[#parts + 1] = string.format(
            "%s:%s:%.4f,%.4f:%s:%s",
            uid,
            tostring(u.owner),
            tonumber(p[1] or p.x) or 0,
            tonumber(p[3] or p.z) or 0,
            tostring(u.health),
            tostring(u.exhausted)
        )
    end
    local mem = Game.Recorder.memory_digest()
    local mk = {}
    for k in pairs(mem) do
        mk[#mk + 1] = k
    end
    table.sort(mk)
    for _, k in ipairs(mk) do
        parts[#parts + 1] = k .. "=" .. tostring(mem[k])
    end
    return table.concat(parts, "|")
end

local function positions()
    local t = {}
    for uid, u in pairs(State.units or {}) do
        local p = u.position or {}
        t[uid] = { tonumber(p[1] or p.x) or 0, tonumber(p[3] or p.z) or 0, u.health }
    end
    return t
end

local function shape(ans)
    local v = ans and ans.value
    if type(v) == "table" then
        local d = type(v.destination) == "table" and string.format("%.4f,%.4f", v.destination[1], v.destination[3])
            or ""
        v = tostring(v.action) .. "|" .. tostring(v.target_id) .. "|" .. d
    end
    return tostring(ans and ans.label) .. "=" .. tostring(v)
end

-- ---------------------------------------------------------------------------
-- One game.
-- ---------------------------------------------------------------------------

local seed = tonumber(A.seed) or 7
local function seat(s)
    local sk, lv = s:match("^([%w_]+):?([%w_]*)")
    return { seeker = sk, level = lv ~= "" and lv or "hard" }
end
local P1, P2 = seat(A.p1 or "sigrith:hard"), seat(A.p2 or "thundersteps:hard")
local MENU = tonumber(A.menu) or 6
local ROUNDS = tonumber(A.rounds) or 3

local function run(probe)
    local trace, out = {}, {}
    Game.Recorder.mark_stale()
    local real_act = Bot._act
    local tracing = true
    Bot._act = function(item, ans, ...)
        if tracing then
            local d = item and item.decision
            local act = State.current_activation
            trace[#trace + 1] = table.concat({
                tostring(item and item.pk),
                tostring(d and d.type or (item and item.kind)),
                shape(ans),
                tostring(act and act.unit_id),
                Bot.fingerprint(),
            }, " ; ")
        end
        return real_act(item, ans, ...)
    end
    local menus, done = 0, false
    local last_d = nil
    local function freeze()
        if done or not probe then
            return false
        end
        local d = State.pending_decision
        if not (d and d.type == "action_choose_action" and State.bot_players and State.bot_players[d.player_key]) then
            return false
        end
        if d == last_d then
            return false
        end
        last_d = d
        menus = menus + 1
        if menus < MENU then
            return false
        end
        local act = State.current_activation
        local uid = act and act.unit_id
        local item = { kind = "decision", decision = d, pk = d.player_key }
        -- the candidates: the bot's own first answer and another move of its list (inside a snapshot: asking
        -- for the list is itself restored)
        local skip = { [trace] = true, [out] = true }
        local t0 = real_clock()
        local s0 = Snap.take({ _G, debug.getregistry(), Game }, skip)
        out.snapshot_ms = math.floor((real_clock() - t0) * 1e6) / 1e3
        out.snapshot_stats = s0.stats
        local menu_digest = state_digest()
        local list = Bot.answers(item)
        Snap.restore(s0)
        local moves = {}
        for i, a in ipairs(list) do
            if type(a.value) == "table" and a.value.action == "move" then
                moves[#moves + 1] = i
            end
        end
        if #moves < 2 then
            menus = menus - 1 -- not a menu with two moves: try the next one
            return false
        end
        local picks = { A = moves[1], B = moves[#moves] }
        out.unit = uid
        out.branches = {}
        picks.A2 = picks.A
        picks.A_seed2, picks.A_seed3 = picks.A, picks.A
        for _, name in ipairs({ "A", "B", "A2", "A_seed2", "A_seed3" }) do
            tracing = false
            local idx = picks[name]
            if name == "A_seed2" or name == "A_seed3" then
                -- the same branch under another dice stream (an average over seeds would repeat this)
                RNG.s = RNG.s + (name == "A_seed2" and 1 or 2) * 7919
            end
            local real_answers = Bot.answers
            Bot.answers = function(it)
                local l = real_answers(it)
                if it and it.decision == d then
                    local first = l[idx]
                    local rest = { first }
                    for j, a in ipairs(l) do
                        if j ~= idx then
                            rest[#rest + 1] = a
                        end
                    end
                    return rest
                end
                return l
            end
            local tb = real_clock()
            local ticks, words = 0, {}
            while ticks < 2000 do
                ticks = ticks + 1
                local ok, w = pcall(Bot.tick)
                w = ok and w or ("error " .. tostring(w))
                words[w] = (words[w] or 0) + 1
                if w == "idle" and _tts_mock.wait_pending() > 0 then
                    _tts_mock.wait_settle()
                    _tts_mock.wait_timeout()
                end
                local a2 = State.current_activation
                if State.game_result or not a2 or a2.unit_id ~= uid then
                    break
                end
            end
            Bot.answers = real_answers
            local br = {
                answer = shape(list[idx]),
                ticks = ticks,
                ms = math.floor((real_clock() - tb) * 1e6) / 1e3,
                end_digest_len = #state_digest(),
                words = words,
            }
            local pos = positions()
            br.unit_end = pos[uid]
            br.positions = pos
            br.digest = state_digest()
            local tr = real_clock()
            Snap.restore(s0)
            br.restore_ms = math.floor((real_clock() - tr) * 1e6) / 1e3
            br.menu_digest_equal = (state_digest() == menu_digest)
            out.branches[name] = br
            tracing = true
        end
        out.at_trace_step = #trace
        done = true
        return false
    end
    local r = Game.play_one({
        seed = seed,
        p1 = P1,
        p2 = P2,
        max_rounds = ROUNDS,
        freeze = probe and freeze or nil,
    })
    Bot._act = real_act
    out.outcome = r.outcome
    return trace, out
end

local t0 = real_clock()
local base = run(false)
local base2 = run(false)
local t1 = real_clock()
local probe_trace, info = run(true)
local res = {
    seed = seed,
    steps = #base,
    game_s = math.floor((t1 - t0) / 2 * 1000) / 1000,
    plain_vs_plain = (table.concat(base, "\n") == table.concat(base2, "\n")),
}
local first = nil
for i = 1, math.max(#base, #probe_trace) do
    if base[i] ~= probe_trace[i] then
        first = i
        break
    end
end
res.probe_vs_plain_first_divergence = first or 0
res.probe_steps = #probe_trace
res.snapshot_ms = info.snapshot_ms
res.snapshot_stats = info.snapshot_stats
res.unit = info.unit
res.at_step = info.at_trace_step
if info.branches then
    local a, b = info.branches.A, info.branches.B
    res.A = {
        answer = a.answer,
        ticks = a.ticks,
        ms = a.ms,
        restore_ms = a.restore_ms,
        menu_equal = a.menu_digest_equal,
        unit_end = a.unit_end,
        words = a.words,
    }
    res.B = {
        answer = b.answer,
        ticks = b.ticks,
        ms = b.ms,
        restore_ms = b.restore_ms,
        menu_equal = b.menu_digest_equal,
        unit_end = b.unit_end,
        words = b.words,
    }
    res.end_states_differ = a.digest ~= b.digest
    local moved = 0
    for uid, p in pairs(a.positions) do
        local q = b.positions[uid]
        if not q or math.abs(p[1] - q[1]) > 1e-6 or math.abs(p[2] - q[2]) > 1e-6 or p[3] ~= q[3] then
            moved = moved + 1
        end
    end
    res.units_differing_A_vs_B = moved
    res.A_repeat_identical = (info.branches.A2.digest == a.digest)
    res.A_other_seeds = {
        { unit_end = info.branches.A_seed2.unit_end, same_as_A = info.branches.A_seed2.digest == a.digest },
        { unit_end = info.branches.A_seed3.unit_end, same_as_A = info.branches.A_seed3.digest == a.digest },
    }
end
local enc = Game.Recorder.json
io.stdout:write(enc(res), "\n")
