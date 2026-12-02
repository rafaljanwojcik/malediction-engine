-- luacheck: globals _tts_mock
-- Learned policy: try a candidate and roll back (scripts/bot_match/branch_probe.lua is the proof it grew from).
--
-- B.install_rng()     replaces math.random / math.randomseed by a Lua generator whose state is a table (so a
--                     snapshot holds the dice position). MUST run before the engine loads; a harness flag
--                     (game.lua rng=lua, implied by a look-ahead seat), off by default.
-- B.take(skip)        a full in-process snapshot: every table reachable from _G, the registry and the extra
--                     roots, copied shallowly with its metatable, and every upvalue of every reachable Lua
--                     function by upvalue id. Tables in B.STATIC (pure data, never written after load) are
--                     not walked after the first snapshot.
-- B.restore(s)        writes the copies back INTO THE SAME tables (identity kept) and the upvalues back.
-- B.play_to_end(uid)  runs the bot's own ticks (both seats answered by the bot) until unit uid's activation
--                     ends, the game ends, or a tick cap; returns ticks and the tick words.
-- B.play_to_reply(me) depth 2: on through the opponent's next activation (B.play_to_reply's comment).
-- B.digest()          a state digest: Bot.fingerprint, the dice position, every unit's place, health, flags.

local B = {}

B.RNG = { s = 1, draws = 0 }
local M64 = 6364136223846793005
local INC = 1442695040888963407

local function nextu()
    local r = B.RNG
    r.s = r.s * M64 + INC
    r.draws = r.draws + 1
    return (r.s >> 11) & ((1 << 53) - 1)
end

function B.install_rng()
    if B.installed then
        return
    end
    B.installed = true
    math.randomseed = function(x) -- luacheck: ignore 122
        B.RNG.s = math.floor((tonumber(x) or 0) * 1000003)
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
end

---Offset the dice stream (a branch under another seed).
function B.offset(k)
    B.RNG.s = B.RNG.s + k * 7919
end

-- Pure data, written once at load: walked once, then skipped (B.STATIC_NAMES are global names).
B.STATIC_NAMES = { "CARD_DB", "CARD_ID_MAP" }

function B.take(roots, skip)
    local tables, ups, seen, stack = {}, {}, {}, {}
    local stats = { tables = 0, lua_functions = 0, c_functions = 0, threads = 0, upvalues = 0, skipped_static = 0 }
    skip = skip or {}
    if B.static_ok then
        for _, n in ipairs(B.STATIC_NAMES) do
            local t = rawget(_G, n)
            if type(t) == "table" then
                skip[t] = true
                stats.skipped_static = stats.skipped_static + 1
            end
        end
    end
    local function visit(v)
        local t = type(v)
        if (t == "table" or t == "function" or t == "thread" or t == "userdata") and not seen[v] and not skip[v] then
            seen[v] = true
            stack[#stack + 1] = v
        end
    end
    visit(_G)
    visit(debug.getregistry())
    for _, r in ipairs(roots or {}) do
        visit(r)
    end
    while #stack > 0 do
        local v = stack[#stack]
        stack[#stack] = nil
        local t = type(v)
        if t == "table" then
            stats.tables = stats.tables + 1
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
                stats.c_functions = stats.c_functions + 1
            else
                stats.lua_functions = stats.lua_functions + 1
                for i = 1, info.nups do
                    local _, x = debug.getupvalue(v, i)
                    local id = debug.upvalueid(v, i)
                    if not ups[id] then
                        ups[id] = { v, i, x }
                        stats.upvalues = stats.upvalues + 1
                    end
                    visit(x)
                end
            end
        elseif t == "thread" then
            stats.threads = stats.threads + 1
        else
            local mt = debug.getmetatable(v)
            if mt then
                visit(mt)
            end
        end
    end
    return { tables = tables, ups = ups, stats = stats }
end

function B.restore(s)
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

function B.digest()
    local parts = { Bot.fingerprint(), "rng=" .. tostring(B.RNG.s) }
    local ids = {}
    for uid in pairs(State.units or {}) do
        ids[#ids + 1] = uid
    end
    table.sort(ids)
    for _, uid in ipairs(ids) do
        local u = State.units[uid]
        local p = u.position or {}
        parts[#parts + 1] = string.format(
            "%s:%s:%.5f,%.5f:%s:%s",
            uid,
            tostring(u.owner),
            tonumber(p[1] or p.x) or 0,
            tonumber(p[3] or p.z) or 0,
            tostring(u.health),
            tostring(u.exhausted)
        )
    end
    for _, pk in ipairs({ "player1", "player2" }) do
        local pl = State.players and State.players[pk] or {}
        parts[#parts + 1] = pk .. ":" .. tostring(pl.mastery) .. ":" .. tostring(pl.echo) .. ":" .. #(pl.hand or {})
    end
    return table.concat(parts, "|")
end

---The bot's own ticks until unit uid's activation ends (or the game ends, or `cap` ticks).
function B.play_to_end(uid, cap)
    local ticks, words = 0, {}
    cap = cap or 2000
    while ticks < cap do
        ticks = ticks + 1
        local ok, w = pcall(Bot.tick)
        w = ok and w or "error"
        words[w] = (words[w] or 0) + 1
        if w == "idle" and _tts_mock.wait_pending() > 0 then
            _tts_mock.wait_settle()
            _tts_mock.wait_timeout()
        end
        if w == "stuck" then
            break
        end
        local a = State.current_activation
        if State.game_result or not a or a.unit_id ~= uid then
            break
        end
    end
    return ticks, words
end

---Depth 2: after the seat's own activation, the bot's ticks (both seats) until the OPPONENT's next
---activation has ended -- or the action phase, the round or the game ends, or an activation of seat `me`
---starts first (the opponent had nothing to activate). Returns ticks and whether an opponent activation was
---played.
function B.play_to_reply(me, cap)
    local r0 = State.round
    local opp_uid = nil
    local ticks, words = 0, {}
    cap = cap or 4000
    while ticks < cap do
        -- the round's action phase is over (the end phase, refresh, the next deploy): stop there
        if State.game_result or State.round ~= r0 or State.current_phase ~= "action" then
            break
        end
        local a = State.current_activation
        if a then
            local u = State.units and State.units[a.unit_id]
            local owner = u and u.owner
            if opp_uid then
                if a.unit_id ~= opp_uid then
                    break
                end
            elseif owner == me then
                break
            elseif owner then
                opp_uid = a.unit_id
            end
        elseif opp_uid then
            break
        end
        ticks = ticks + 1
        local ok, w = pcall(Bot.tick)
        w = ok and w or "error"
        words[w] = (words[w] or 0) + 1
        if w == "idle" and _tts_mock.wait_pending() > 0 then
            _tts_mock.wait_settle()
            _tts_mock.wait_timeout()
        end
        if w == "stuck" then
            break
        end
    end
    return ticks, opp_uid ~= nil, words
end

return B
