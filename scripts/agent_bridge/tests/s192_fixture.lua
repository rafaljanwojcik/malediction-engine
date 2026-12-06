-- luacheck: ignore
-- Test fixture for tests/test_s192.py (S192 B2 fix round, A1): a headless game (scripts/bot_match/game.lua, seed
-- given) with Blue a remote seat served by the mod's own AgentView, as tests/mirror_fixture.lua runs it. At Blue's
-- first terrain placement turn with terrain already down, and at its first husk turn: the snapshot the mod would post
-- (AgentSnapshot.capture, stamp STAMP, taken BEFORE the rows as the mod does with the mirror on), then the rows and the
-- body built in-process (the control). Every other decision is answered with option 1.
-- Returns a list of { text, payload, stage }.
local root, stamp, seed = ...
local Game = dofile(root .. "/scripts/bot_match/game.lua")
-- the TTS-like world (scripts/agent_bridge/modlink_host.lua world=tts): the engine's own footprint probe and its
-- cache, only the raycast served -- the probe cache a live snapshot carries, so the facts mirror re-poses it
Game.world_opts = { raw_probe = true }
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
local got = {}
local function handle(p)
    local cur = Bot._remote.cur
    if p.final or not cur or cur.id ~= p.id then
        queue[#queue + 1] = { id = p.id, gen = p.gen }
        return
    end
    local item = cur.item
    local want = nil
    if item.kind == "placement" and item.stage == "husks" and not got.husks then
        want = "husks"
    elseif
        item.kind == "placement"
        and item.stage ~= "husks"
        and item.stage ~= "done"
        and #(State.terrain_pieces or {}) >= 1
        and not got.terrain
    then
        want = "terrain"
    end
    local text = want and AgentSnapshot.capture({ seat = "player2" }) or nil
    if p.rows_pending then
        local rows = AV.rows(item, "local")
        assert(Bot.remote_set_options(p.id, p.gen, rows))
        p = Bot._RM.packet(Bot._remote.cur)
    end
    if want then
        got[want] = true
        local ok, body = pcall(AV.payload, p)
        out[#out + 1] = { text = text, payload = AV.json(ok and body or { fault = tostring(body) }), stage = want }
    end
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
    max_rounds = 1,
    freeze = function()
        while #queue > 0 do
            local a = table.remove(queue, 1)
            Bot.remote_answer(a.id, a.gen, { code = "1" })
        end
        return got.terrain and got.husks
    end,
})
return out
