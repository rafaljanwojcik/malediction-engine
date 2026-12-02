-- luacheck: ignore
-- Test fixture for tests/test_s180.py (S180-B, the mirror-on half of spec/s180_numbering_spec.lua D1): in the
-- headless engine, Blue (a remote seat served by the mod's AgentView, rows deferred as with the mirror on) answers
-- its action menu; the engine takes the answer, in the variant first asks Red (a human seat) a hand-gated question
-- that Red declines out of Blue's sight, then asks Blue the same question again. For each packet Blue's sink gets:
-- the snapshot the mod would post (AgentSnapshot.capture, stamp STAMP, before the rows) and the body built here
-- in-process (the mirror-off body). Returns { { text, payload, refused, id } ... }.
local root, stamp, variant = ...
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
local ty = (variant ~= nil and variant ~= "") and variant or nil

State.init()
State.current_phase = "action"
State.round = 2
local function card_unit(id, owner, pos, card_name)
    local card = assert(CARD_DB[card_name], card_name)
    local stats = Bridge._map_card_stats(card)
    local skills = {}
    for _, s in ipairs(card.skills or {}) do
        skills[#skills + 1] = { name = s.name, level = s.level }
    end
    State.add_test_unit({
        unit_id = id,
        owner = owner,
        card_name = card_name,
        position = pos,
        stats = stats,
        skills = skills,
        max_health = stats.hp,
        health = stats.hp,
    })
    EffectRegistry.register_unit_skills(id)
end
card_unit("T", "player2", { 0, 1, 0 }, "Boneclaw Raider")
card_unit("R", "player1", { -20, 1, -20 }, "Boneclaw Raider")
State.players.player1.hand = { "Healing Light" }
State.players.player1.deck = { "Diehard" }
State.activation_order = { last_player = "player1", player1_done = false, player2_done = false }
State.active_player = "player2"
State.initiative = "player2"
State.bot_players = {}
State.remote_players = {}
Engagement.update()

Bot.REMOTE_SEATS = { player2 = true }
AgentSnapshot.baseline()
AV.install("player2")
assert(Bot.set_remote("player2", true))
AV.rows_defer = function()
    return true
end
Bot.set_remote_rows_busy(function()
    return true
end)
local out = {}
Bot.set_remote_sink(function(p)
    local cur = Bot._remote.cur
    local text = AgentSnapshot.capture({ seat = "player2" })
    if p.rows_pending then
        local rows = AV.rows(cur.item, "local")
        assert(Bot.remote_set_options(p.id, p.gen, rows))
        p = Bot._RM.packet(Bot._remote.cur)
    end
    local ok, body = pcall(AV.payload, p)
    out[#out + 1] = {
        text = text,
        payload = AV.json(ok and body or { fault = tostring(body) }),
        refused = p.refused and true or false,
        id = p.id,
    }
end)
local function tick(n)
    for _ = 1, n or 1 do
        Bot._cooldown = 0
        Bot.tick()
    end
end

assert(Actions.begin_activation("T").valid)
Phases._prompt_action()
local d1 = State.pending_decision
assert(d1 and d1.type == "action_choose_action" and d1.player_key == "player2")
tick()
assert(#out == 1, "Blue's menu sent")
d1.callback = function()
    if ty then
        State.set_pending_decision({
            type = ty,
            player_key = "player1",
            context = { unit_id = "R" },
            callback = function() end,
        })
    end
end
local real_act = Bot._act
Bot._act = function()
    State.resolve_decision("staged")
    return true
end
local cur = Bot._remote.cur
assert(Bot.remote_answer(cur.id, Bot._remote.gen, { code = "1", seq = 1 }))
Bot._act = real_act
tick(2)
if ty then
    assert(State.pending_decision and State.pending_decision.type == ty)
    local resolve = (UI_Decision and UI_Decision.resolve) or State.resolve_decision
    resolve("decline")
end
Phases._prompt_action()
tick()
assert(#out == 2, "the re-ask sent")
return out
