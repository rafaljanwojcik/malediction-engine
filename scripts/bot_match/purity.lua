-- Learned policy stage 0: the recorder purity check (scripts/bot_match.py --purity-check N).
--
-- Plays each listed game THREE times in this one process, deterministic
-- (Game.set_deterministic: the spells.lua id clock and the terrain slice clock
-- off; the dice seeded per game): plain, plain again, and recorded (explore 0).
-- Every answer a bot seat delivers is one trace step: seat, decision, answer,
-- active unit and Bot.fingerprint() of the state it was delivered in, plus a
-- deep digest of every bot memory (Recorder.memory_digest). Memories that
-- differ between the two PLAIN runs at a step are per-game counters (Bot._gen,
-- the attention epoch) and are left out; any other memory that differs
-- between plain and recorded is a divergence, even when play has not (yet)
-- changed. Prints
-- one JSON line per game with the first step at which plain differs from plain
-- (the harness's own noise, expected none) and plain from recorded (the
-- recorder changing play). Same worker shape as game.lua:
--   lua scripts/bot_match/purity.lua games=FILE [max_rounds=N deadline=S]

local here = debug.getinfo(1, "S").source:gsub("^@", ""):gsub("\\", "/"):match("^(.*)/[^/]*$") or "."
local Game = dofile(here .. "/game.lua")
Game.load_engine(here .. "/../..")
Game.set_deterministic(true)

local function shape(ans)
    local v = ans and ans.value
    if type(v) == "table" then
        local dest = type(v.destination) == "table"
                and string.format("%.4f,%.4f", tonumber(v.destination[1]) or 0, tonumber(v.destination[3]) or 0)
            or ""
        v = tostring(v.action)
            .. "|"
            .. tostring(v.target_id)
            .. "|"
            .. tostring(v.skill_name)
            .. "|"
            .. tostring(v.card_name)
            .. "|"
            .. dest
    end
    return tostring(ans and ans.label) .. "=" .. tostring(v)
end

---One game, traced. `on_step(i, digest)` sees each step's memory digest
---(flat: leaf path -> value) and is never stored here.
local function trace_game(job, record, base, on_step)
    local tr = {}
    Game.Recorder.mark_stale() -- the finished game's tables read "<old-state>"
    local real_act = Bot._act
    Bot._act = function(item, ans, ...)
        local d = item and item.decision
        local act = State.current_activation
        tr[#tr + 1] = table.concat({
            tostring(item and item.pk),
            tostring(d and d.type or (item and item.kind)),
            shape(ans),
            tostring(act and act.unit_id),
            Bot.fingerprint(),
        }, " ; ")
        on_step(#tr, Game.Recorder.memory_digest())
        return real_act(item, ans, ...)
    end
    local o = { seed = job.seed, p1 = job.p1, p2 = job.p2 }
    for k, v in pairs(base) do
        o[k] = v
    end
    local rows = 0
    if record then
        o.record = {
            sink = function()
                rows = rows + 1
            end,
            run = "purity",
            game = job.id,
        }
        o.explore = 0
    end
    local ok, r = pcall(Game.play_one, o)
    Bot._act = real_act
    if not ok then
        r = { outcome = "error", reason = tostring(r) }
    end
    return tr, r, rows
end

local function first_div(x, y)
    for i = 1, math.max(#x, #y) do
        if x[i] ~= y[i] then
            return i
        end
    end
    return nil
end

local function brief(r)
    return { outcome = r.outcome, winner = r.winner, round = r.round, reason = r.reason }
end

local function parse_seat(s)
    local seeker, level = tostring(s):match("^([%w_]+):?([%w_]*)")
    return { seeker = seeker, level = (level ~= "" and level) or "normal" }
end

local a = {}
for _, kv in ipairs(arg or {}) do
    local k, v = kv:match("^([%w_]+)=(.*)$")
    if k then
        a[k] = v
    end
end
local base = {
    max_rounds = tonumber(a.max_rounds),
    deadline_s = tonumber(a.deadline),
}
local f = assert(io.open(a.games, "r"))
local jobs = {}
for line in f:lines() do
    local id, seed, s1, s2 = line:match("^(%S+)%s+(%S+)%s+(%S+)%s+(%S+)")
    if id then
        table.insert(jobs, { id = id, seed = tonumber(seed), p1 = parse_seat(s1), p2 = parse_seat(s2) })
    end
end
f:close()
for _, job in ipairs(jobs) do
    -- memories: plain 1 kept, plain 2 compared with it as it plays (the paths
    -- that differ there are per-game noise, step by step) and kept in its place,
    -- the recorded run compared with plain 2 outside those paths
    local m1, m2, noise = {}, {}, {}
    local dm, dm_key = nil, nil
    local t1, r1 = trace_game(job, false, base, function(i, m)
        m1[i] = m
    end)
    local t2, r2 = trace_game(job, false, base, function(i, m)
        local a1, nz = m1[i] or {}, {}
        for k, v in pairs(m) do
            if a1[k] ~= v then
                nz[k] = true
            end
        end
        for k in pairs(a1) do
            if m[k] == nil then
                nz[k] = true
            end
        end
        noise[i], m1[i], m2[i] = nz, nil, m
    end)
    m1 = nil
    local t3, r3, rows = trace_game(job, true, base, function(i, m)
        local b, nz = m2[i], noise[i] or {}
        if b and not dm then
            local keys = {}
            for k, v in pairs(m) do
                if b[k] ~= v and not nz[k] then
                    keys[#keys + 1] = k
                end
            end
            for k in pairs(b) do
                if m[k] == nil and not nz[k] then
                    keys[#keys + 1] = k
                end
            end
            if #keys > 0 then
                table.sort(keys)
                dm, dm_key = i, keys[1]
            end
        end
        m2[i] = nil
    end)
    local d12, d13 = first_div(t1, t2), first_div(t1, t3)
    if dm and d13 and dm >= d13 then
        dm, dm_key = nil, nil -- after play diverged, memories differ anyway
    end
    local out = {
        id = job.id,
        seed = job.seed,
        p1 = job.p1.seeker .. ":" .. job.p1.level,
        p2 = job.p2.seeker .. ":" .. job.p2.level,
        steps = { #t1, #t2, #t3 },
        plain_vs_plain = d12 or 0,
        plain_vs_recorded = d13 or 0,
        memory_vs_recorded = dm or 0,
        memory_key = dm_key,
        results = { brief(r1), brief(r2), brief(r3) },
        rows = rows,
        record_faults = r3.record and r3.record.faults or nil,
        record_decisions = r3.record and r3.record.decisions or nil,
    }
    if d13 then
        out.at_plain = t1[d13]
        out.at_recorded = t3[d13]
        out.before = d13 > 1 and t1[d13 - 1] or nil
    end
    if d12 then
        out.at_plain2 = t2[d12]
    end
    io.stdout:write(Game.json(out), "\n")
    io.stdout:flush()
end
