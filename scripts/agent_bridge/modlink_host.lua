-- luacheck: globals WebRequest AgentLink AgentView Bot State printToAll broadcastToAll setupVsAgent
-- luacheck: globals onAgentCodeChanged onAgentPair _tts_mock
-- The mod-link regression probe's game host (scripts/agent_bridge/tests/test_modlink_probe.py, S173).
--
-- The headless engine (scripts/bot_match/game.lua) plus the MOD's own link Lua: lua/agent_view.lua and
-- lua/agent_link.lua, loaded as the TTS build loads them (one copy, globals AgentView / AgentLink). The agent seat
-- (Blue) is a remote seat driven by AgentLink's sink, exactly as in TTS. What is stubbed, and only this:
--   * WebRequest.custom: the request is handed to the Python probe, which sends it over real HTTP to the bridge's
--     ModServer (scripts/agent_bridge/http_adapter.py) and hands the reply back (status, body text);
--   * Bot.setup_vs_bot, while pairing only: the menu chain (Setup.start_standard) cannot run headless; the game is
--     started by Game.play_one (its declared headless seed) and the link pairs before Phases.start_game, as the
--     player pairs before START GAME in TTS;
--   * the timers: AgentLink's Wait.time callbacks park (the busted mock runs them inline) and the probe fires them
--     once per real second (AgentLink.run_parked), the pump's own period.
-- Protocol: one JSON request per stdin line; one reply line on stdout prefixed "@@HOST@@ " (the engine may print).
--   {op="step", replies=[{rid, status, text}], timers=bool} -> deliver replies, fire timers, run the game on
--   {op="pair", code="123456"}  -> the panel's typed code and its Pair button (onAgentCodeChanged, onAgentPair)
--   {op="reload"}               -> the link half of a reload: Bot.after_load(Bot.save_fields(), true)
--   {op="eval", src="return ..."} -> a probe read (test only)
-- Each reply: { status, requests = [{rid, route, body, auth}], link, remote, pending, log, over, error }.

local ROOT = arg[1]
local A = {}
for i = 2, #arg do
    local k, v = arg[i]:match("^([%w_]+)=(.*)$")
    if k then
        A[k] = v
    end
end

-- (round 5) det=1: pairs in sorted key order in the host (the fidelity harness's mirror/fid_common.lua), so a control
-- and a mirror game of the same seed are the same game (the opponent bot has pairs-order tie-breaks: round 4, GB0)
if A.det == "1" then
    dofile(ROOT .. "/mirror/fid_common.lua").det_pairs("1")
end
local Game = dofile(ROOT .. "/scripts/bot_match/game.lua")
-- S178 round 5: world=tts, the TTS-like world (the engine's own footprint probe and its cache with only the raycast
-- served, terrain pieces that are custom tokens, standee models whose base is not the card's nominal one): what a live
-- table gives the mod and the bridge's mirror never saw in the headless world
if A.world == "tts" then
    Game.world_opts = {
        raw_probe = true,
        model_scale = function()
            return tonumber(A.model_scale) or 1.2
        end,
    }
end
if _VERSION == "Lua 5.2" then
    Game.Branch = {} -- (scripts/bot_match/branch.lua is Lua 5.3+: the fidelity harness's own switch)
end
Game.load_engine(ROOT)
Game.set_deterministic(true)
require("agent_view")
require("agent_link")
-- S178 phase I: stamp=<code stamp> loads the snapshot module with that stamp (the mod's build writes it), so the
-- link sends snapshots to a bridge whose mirror has the same code
if A.stamp and A.stamp ~= "" then
    dofile(ROOT .. "/lua/agent_snapshot.lua")
    AgentSnapshot.CODE = A.stamp
    -- the load-time function fields, as the mod's onLoad takes them (review B: the host never took them)
    AgentSnapshot.baseline()
end

-- (round 5, L5) the link's timers on a fine clock (os.clock: CPU seconds of this process): native costs, measured
if AgentLink and os and os.clock then
    AgentLink.perf_clock = os.clock
end
-- (round 6, P1) under lua52_host.py: its fine wall clock (os.clock ticks in whole ms there on Windows)
do
    local hc = rawget(_G, "__hires_clock")
    if AgentLink and hc ~= nil and pcall(hc) then
        AgentLink.perf_clock = function()
            return hc()
        end
    end
    -- (round 6, P1) every timed step kept too (the probe reads median / p90 / max per step: AgentLink._samples)
    if AgentLink and AgentLink.perf_add then
        local real_add = AgentLink.perf_add
        AgentLink._samples = {}
        AgentLink.perf_add = function(name, ms, what)
            local l = AgentLink._samples[name]
            if not l then
                l = {}
                AgentLink._samples[name] = l
            end
            l[#l + 1] = ms
            return real_add(name, ms, what)
        end
    end
end

local JSON = Game.Intent.json_decode
local ENC = Game.json

-- The chat lines (the engine's and the link's), read by the probe.
local LOG, LOG_SEEN = {}, 0
local real_install = Game.World.install
-- review B: with frames=1 (the probe sets it with a stamp) Wait.frames is a real frame queue -- one queued step runs
-- per game tick, Bot.tick between them -- so a sliced capture crosses frames as in TTS (the busted mock runs it inline)
local FRAMES = (A.frames == "1") and {} or nil
Game.World.install = function(o)
    local w = real_install(o)
    if FRAMES and Wait then
        Wait.frames = function(fn) -- luacheck: ignore 122
            FRAMES[#FRAMES + 1] = fn
        end
    end
    for _, name in ipairs({ "printToAll", "broadcastToAll" }) do
        local f = _G[name]
        _G[name] = function(msg, color)
            LOG[#LOG + 1] = tostring(msg)
            return f(msg, color)
        end
    end
    return w
end

-- The WebRequest relay (the only transport stub).
local WEB = { seq = 0, out = {}, cbs = {} }
WebRequest.custom = function(url, method, _download, data, headers, cb)
    WEB.seq = WEB.seq + 1
    local rid = WEB.seq
    WEB.cbs[rid] = cb
    WEB.out[#WEB.out + 1] = {
        rid = rid,
        route = tostring(url):match("^https?://[^/]+(/.*)$") or tostring(url),
        method = method,
        body = data,
        auth = headers and headers.Authorization or nil,
        ctype = headers and headers["Content-Type"] or nil,
    }
end

local function deliver(rep)
    local cb = WEB.cbs[rep.rid]
    WEB.cbs[rep.rid] = nil
    if cb then
        cb({ response_code = tonumber(rep.status) or 0, text = rep.text, is_error = (tonumber(rep.status) or 0) == 0 })
    end
end

local AL = AgentLink

local function remote_waiting()
    local cur = Bot._remote and Bot._remote.cur
    return cur ~= nil and cur.sent and not cur.delivered
end

-- The pairing (before Phases.start_game, as in TTS): the menu's Hard button, then the panel waits for the code.
Game.tweak_fn = function()
    local real = Bot.setup_vs_bot
    Bot.setup_vs_bot = function() end
    setupVsAgent(nil)
    repeat
        coroutine.yield("pairing")
    until AL.hello_done or AL.state == "off"
    Bot.setup_vs_bot = real
end

local result = nil
local co = coroutine.create(function()
    result = Game.play_one({
        root = ROOT,
        seed = tonumber(A.seed) or 3,
        p1 = { seeker = A.p1 or "sigrith", level = "hard" },
        p2 = { seeker = A.p2 or "thundersteps", level = "hard" },
        deadline_s = 1e9,
        max_ticks = 1e9,
        no_act_ticks = 1e9,
        idle_ticks = 400,
        max_rounds = tonumber(A.max_rounds) or 40,
        freeze = function(ticks)
            if FRAMES and #FRAMES > 0 then
                local fn = table.remove(FRAMES, 1)
                local ok = pcall(fn)
                if not ok then
                    LOG[#LOG + 1] = "[host] a frame step failed"
                end
            end
            if #WEB.out > 0 or remote_waiting() or ticks % 25 == 0 then
                coroutine.yield("tick")
            end
            return false
        end,
    })
    return "over"
end)

local status = "start"
local function resume()
    if coroutine.status(co) == "dead" then
        status = "over"
        return
    end
    local ok, what = coroutine.resume(co)
    if not ok then
        status = "error"
        LOG[#LOG + 1] = "HOST COROUTINE ERROR: " .. tostring(what)
        return
    end
    status = what or "over"
end

local function snapshot(extra)
    local out = WEB.out
    WEB.out = {}
    local log = {}
    for i = LOG_SEEN + 1, #LOG do
        log[#log + 1] = LOG[i]
    end
    LOG_SEEN = #LOG
    local d = State and State.pending_decision
    local st = Bot.remote_status and Bot.remote_status() or {}
    local r = {
        status = status,
        requests = out,
        link = { state = AL.state, hello_done = AL.hello_done, game_id = AL.game_id, reason = AL.reason },
        remote = { id = st.id, type = st.type, sent = st.sent, refusals = st.refusals, gen = st.gen },
        pending = d and { type = d.type, pk = d.player_key } or nil,
        round = State and State.round,
        phase = State and State.current_phase,
        log = log,
        over = result and { outcome = result.outcome, winner = result.winner, reason = result.reason } or nil,
    }
    for k, v in pairs(extra or {}) do
        r[k] = v
    end
    return r
end

local function handle(req)
    if req.op == "step" then
        for _, rep in ipairs(req.replies or {}) do
            deliver(rep)
        end
        if req.timers then
            AL.run_parked()
        end
        resume()
        return snapshot()
    elseif req.op == "pair" then
        onAgentCodeChanged(nil, req.code)
        onAgentPair(nil)
        return snapshot()
    elseif req.op == "reload" then
        Bot.after_load(Bot.save_fields(), true)
        return snapshot()
    elseif req.op == "eval" then
        local f = assert(load(req.src, "=probe"))
        return snapshot({ value = f() })
    end
    return snapshot({ error = "unknown op" })
end

io.stdout:setvbuf("no")
for line in io.lines() do
    local ok, rep = pcall(function()
        return handle(JSON(line))
    end)
    if not ok then
        rep = { error = tostring(rep), status = status, requests = {} }
    end
    local okj, text = pcall(ENC, rep)
    if not okj then
        text = ENC({ error = "encode: " .. tostring(text), status = status, requests = {} })
    end
    io.stdout:write("@@HOST@@ " .. text .. "\n")
end
