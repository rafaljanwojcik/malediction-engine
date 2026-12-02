-- luacheck: ignore
-- Replay a play-console game's command files in ONE process (scripts/play_console/console.lua as a library).
--
--   lua scripts/play_console/replay.lua <root> <work dir> <cmd dir> mode=check|once p1=.. p2=.. me=.. seed=.. [pilot=..]
--
-- mode=once  : play the commands once with the decision record on; <work dir> gets decisions.jsonl (the S119
--              console record) and decisions/game_0.jsonl (the harness record). Prints one JSON line.
-- mode=check : the console purity check -- deterministic (Game.set_deterministic), the commands played three
--              times after a warm-up game: record off, off again, on. Every chunk's printed output and every delivered answer of
--              either seat (with Bot.fingerprint) must match between the first two (the replay is sound) and
--              between them and the recorded run (the recorder changed nothing the pilot or the bot sees).
--              Prints one JSON line: steps, first divergence (chunk / answer), and the recorded run's row count.

local root, work, cmd_dir = arg[1], arg[2], arg[3]
local kv = {}
for i = 4, #arg do
    local k, v = arg[i]:match("^([%w_]+)=(.*)$")
    if k then
        kv[k] = v
    end
end
local mode = kv.mode or "check"
-- console.lua reads <root> <dir> k=v ...
local cargs = { root, work }
for k, v in pairs(kv) do
    if k ~= "mode" then
        cargs[#cargs + 1] = k .. "=" .. v
    end
end
arg = cargs
CONSOLE_LIB = true
local C = dofile(root .. "/scripts/play_console/console.lua")
local Game = C.game

local files = {}
do
    local list = 'ls -1 "' .. cmd_dir .. '"'
    if package.config:sub(1, 1) == "\\" then
        list = 'dir /b "' .. cmd_dir:gsub("/", "\\") .. '"'
    end
    local p = io.popen(list)
    for name in p:lines() do
        local n = name:match("^(%d+)%.lua$")
        if n then
            files[#files + 1] = { n = tonumber(n), path = cmd_dir .. "/" .. name }
        end
    end
    p:close()
    table.sort(files, function(a, b)
        return a.n < b.n
    end)
end

local function shape(ans)
    local v = ans and ans.value
    if type(v) == "table" then
        local d = type(v.destination) == "table"
                and string.format("%.4f,%.4f", tonumber(v.destination[1]) or 0, tonumber(v.destination[3]) or 0)
            or ""
        v = tostring(v.action) .. "|" .. tostring(v.target_id) .. "|" .. tostring(v.card_name) .. "|" .. d
    end
    return tostring(ans and ans.label) .. "=" .. tostring(v)
end

local function run(record)
    os.remove(work .. "/decisions.jsonl")
    local trace = {}
    local real = Bot._act
    Bot._act = function(item, ans, ...)
        local d = item and item.decision
        trace[#trace + 1] = tostring(item.pk)
            .. " ; "
            .. tostring(d and d.type or item.kind)
            .. " ; "
            .. shape(ans)
            .. " ; "
            .. Bot.fingerprint()
        return real(item, ans, ...)
    end
    C.new_game(record)
    local outs = {}
    for i, f in ipairs(files) do
        -- (the reset's teardown line reports the PREVIOUS game's leftovers, not this game)
        outs[i] = C.run_chunk(f.path):gsub("  | %[Setup%] Teardown of the previous game:[^\n]*\n?", "")
    end
    Bot._act = real
    return outs, trace
end

local function first_div(a, b)
    for i = 1, math.max(#a, #b) do
        if a[i] ~= b[i] then
            return i
        end
    end
    return nil
end

local res = { chunks = #files, mode = mode }
if mode == "once" then
    local outs, trace = run(true)
    res.answers = #trace
    res.over = C.result and C.result.outcome or nil
    res.record = C.result and C.result.record or nil
else
    Game.set_deterministic(true)
    run(false) -- warm-up: the first game of a process boots (onLoad) and prints differently
    local o1, t1 = run(false)
    local o2, t2 = run(false)
    local o3, t3 = run(true)
    res.answers = { #t1, #t2, #t3 }
    res.plain_vs_plain = { chunk = first_div(o1, o2) or 0, answer = first_div(t1, t2) or 0 }
    res.plain_vs_recorded = { chunk = first_div(o1, o3) or 0, answer = first_div(t1, t3) or 0 }
    local function first_line(a, b)
        local la, lb = {}, {}
        for l in ((a or "") .. "\n"):gmatch("(.-)\n") do
            la[#la + 1] = l
        end
        for l in ((b or "") .. "\n"):gmatch("(.-)\n") do
            lb[#lb + 1] = l
        end
        for i = 1, math.max(#la, #lb) do
            if la[i] ~= lb[i] then
                return { line = i, a = la[i], b = lb[i] }
            end
        end
    end
    if res.plain_vs_plain.chunk > 0 then
        res.plain_diff = first_line(o1[res.plain_vs_plain.chunk], o2[res.plain_vs_plain.chunk])
    end
    local c = res.plain_vs_recorded.chunk
    if c > 0 then
        res.recorded_diff = first_line(o1[c], o3[c])
        res.at_plain = (o1[c] or ""):sub(1, 400)
        res.at_recorded = (o3[c] or ""):sub(1, 400)
    end
    res.record = C.result and C.result.record or nil
end
-- (an unfinished game has no result summary: the rows written so far)
res.finished = C.result ~= nil
res.rows_so_far = C.rec_h and C.rec_h.rows or nil
res.decisions_so_far = C.rec_h and C.rec_h.decisions or nil
io.stdout:write(Game.json(res), "\n")
