-- luacheck: ignore
-- Test fixture for tests/test_mirror.py (S178 phase I): a headless game (scripts/bot_match/game.lua, seed given) with
-- Blue a remote seat served by the mod's own AgentView. At each of Blue's first N decisions: the snapshot the mod
-- would post (AgentSnapshot.capture, stamp STAMP), then the body and a `view` query built in-process as AgentLink
-- does today; the decision is answered with the bot's first answer. Returns a list of { text, payload, view, type }.
-- review B: only decision types the mod mirrors (never a placement, which AgentLink builds itself), at most two of
-- each of the wanted kinds -- the setup bid, a mulligan, deploy picks and points, the action menu, a unit pick, a
-- reaction (Relentless Surge), a granted move -- until `want` decisions are recorded.
local root, stamp, want, seed = ...
want = tonumber(want) or 6
local KINDS = {
    setup_bid = 2,
    mulligan = 1,
    deploy_select = 2,
    deploy_place = 2,
    action_choose_action = 3,
    action_select_unit = 1,
    initiative_bid_holder = 1,
    deploy_order = 1,
    relentless_surge = 1,
    action_granted_move = 1,
}
local seen = {}
-- (round 4, F-D) the view's memory is the mirror's own: it must build EVERY decision in order to read what TTS reads,
-- so every decision up to the last wanted one is recorded (`kind` marks the wanted ones)
local kinds_n = 0
local Game = dofile(root .. "/scripts/bot_match/game.lua")
if _VERSION == "Lua 5.2" then
    Game.Branch = {}
end
local M = dofile(root .. "/scripts/agent_bridge/mirror_host.lua")
M.det_pairs()
Game.load_engine(root)
Game.set_deterministic(true)
require("agent_view")
require("agent_link")
dofile(root .. "/lua/agent_snapshot.lua")
AgentSnapshot.CODE = stamp
local AV = AgentView
local out = {}
local queue = {}
local function handle(p)
    local cur = Bot._remote.cur
    if p.final or not cur or cur.id ~= p.id or kinds_n >= want then
        queue[#queue + 1] = { id = p.id, gen = p.gen }
        return
    end
    local ty = tostring(p.type)
    local wanted = KINDS[ty] and (seen[ty] or 0) < KINDS[ty]
    if wanted then
        seen[ty] = (seen[ty] or 0) + 1
        kinds_n = kinds_n + 1
    end
    -- (round 4, F-D) as the mod captures with the mirror on: BEFORE the rows are built (they are the mirror's), then
    -- the rows and the body built here in-process (the control)
    local text = AgentSnapshot.capture({ seat = "player2" })
    if p.rows_pending then
        local rows = AV.rows(cur.item, "local")
        assert(Bot.remote_set_options(p.id, p.gen, rows))
        p = Bot._RM.packet(Bot._remote.cur)
    end
    local ok, body = pcall(AV.payload, p)
    AV.C.me = "player2"
    AV._ext_memo, AV._rc = {}, {}
    local okq, res = pcall(AV.query, { op = "view" })
    AV._ext_memo, AV._rc = nil, nil
    pcall(Engagement.update)
    out[#out + 1] = {
        text = text,
        payload = AV.json(ok and body or { fault = "x" }),
        view = AV.json(okq and res or { error = "the query failed" }),
        type = tostring(p.type),
        kind = wanted or nil,
        id = p.id,
        gen = p.gen,
    }
    queue[#queue + 1] = { id = p.id, gen = p.gen }
end
Game.tweak_fn = function()
    Bot.REMOTE_SEATS = { player2 = true }
    AgentSnapshot.baseline()
    AV.install("player2")
    assert(Bot.set_remote("player2", true))
    Bot.set_remote_sink(handle)
    AV.rows_defer = function()
        return true
    end
    Bot.set_remote_rows_busy(function()
        return true
    end)
end
Game.play_one({
    root = root,
    seed = tonumber(seed) or 3,
    p1 = { seeker = "sigrith", level = "hard" },
    p2 = { seeker = "thundersteps", level = "hard" },
    deadline_s = 1e9,
    max_ticks = 1e9,
    no_act_ticks = 1e9,
    idle_ticks = 400,
    max_rounds = 3,
    freeze = function()
        while #queue > 0 do
            local a = table.remove(queue, 1)
            Bot.remote_answer(a.id, a.gen, { code = "1" })
        end
        return kinds_n >= want
    end,
})
return out
