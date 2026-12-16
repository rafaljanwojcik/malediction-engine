-- S250 fix round (independent review, finding 1): the charge aid's memo and the agent mirror.
--
-- WHAT WAS WRONG. Bot._side_memo (the charge aid's answers per board, S250) was a new top-level Bot data field with no
-- owner rule (agent_snapshot SN.BOT_OWNER) and no cache entry (SN.CACHES.Bot), and it stayed set after the query memo
-- it belongs to closed (only H.reset cleared it). The next capture listed it as skipped, SN.install_traps trapped it,
-- and a mirrored build that reached the aid read it: refused ("a field the snapshot did not ship"), the decision
-- then built on the slow live path. The fault class S187 fixed for Bot._charge_plan.
--
-- WHAT THIS PINS. M1: after a live Bot.decision_answers the memo is gone (Bot._query_close drops it with the query
-- memo), and the mirrored build of the same decision traps nothing and answers the same. M2: a memo left set anyway
-- (a query memo opened and closed by someone else) is a cache: not shipped, not trapped.
--
-- The mirror's load is simulated on this VM as spec/s187_mirror_spec.lua does: a capture's traps installed on the
-- live tables (as SN.restore installs them), metatables put back after. Every unit is a REAL CARD_DB row; PLACED.

require("config")
require("cards")
require("state")
require("events")
require("effects.registry")
require("effects.stat_mods")
require("phases")
require("bidding")
require("movement")
require("geometry")
require("engagement")
require("combat")
require("effects.templates")
require("effects.resolution")
require("actions")
require("endgame")
require("effects.spells")
require("effects.spells_swift")
require("effects.legacies")
require("effects.skills")
require("terrain")
require("placement")
require("hud_compat")
require("bridge")
require("ui")
require("setup")
require("setup_compat")
require("flow")
require("main")
require("bot")
require("agent_view")
require("agent_link")
require("agent_snapshot")

local SN = AgentSnapshot
local PRISTINE_EVENTS = Events.snapshot()

---The text of an answer list: every field but the deliveries, keys sorted.
local function ser(v)
    local t = type(v)
    if t == "string" then
        return string.format("%q", v)
    elseif t ~= "table" then
        return tostring(v)
    end
    local keys = {}
    for k, x in pairs(v) do
        if type(x) ~= "function" then
            keys[#keys + 1] = k
        end
    end
    table.sort(keys, function(a, b)
        return tostring(a) < tostring(b)
    end)
    local parts = {}
    for _, k in ipairs(keys) do
        parts[#parts + 1] = tostring(k) .. "=" .. ser(v[k])
    end
    return "{" .. table.concat(parts, ",") .. "}"
end

---The decision's answers built as the mirror builds them: the capture's traps installed on this VM. Returns the
---text, the trapped field names (sorted) and the withheld list.
local function mirrored(d, seat)
    local text = SN.capture({ seat = seat })
    local g = SN.decode(text)
    local vals = SN.materialize(g)
    local saved = {}
    local function keep(t)
        if type(t) == "table" and saved[t] == nil then
            saved[t] = getmetatable(t) or false
        end
    end
    for gname, t in pairs(_G) do
        if type(gname) == "string" and type(t) == "table" and gname ~= "_G" and gname ~= "package" then
            keep(t)
        end
    end
    for _, t in pairs(Bot) do
        keep(t)
    end
    local live_plan = rawget(Bot, "_charge_plan")
    local out, names = nil, {}
    local ok, err = pcall(function()
        SN.install_traps(g, vals)
        SN.install_nested_traps(vals)
        State._decision_resolve_count = 1
        out = ser(Bot.decision_answers(d))
        for k in pairs(SN.trapped) do
            names[#names + 1] = k
        end
        table.sort(names)
    end)
    SN.install_traps({ skipped = {} }, { ["~withheld"] = {} })
    SN.withheld_now = nil
    SN._traps, SN.trapped, SN.trap_hits = {}, {}, 0
    for t, mt in pairs(saved) do
        setmetatable(t, mt or nil)
    end
    rawset(Bot, "_charge_plan", live_plan)
    assert(ok, err)
    return out, names, vals["~withheld"] or {}, text
end

---A REAL CARD_DB unit, PLACED.
local function cu(id, owner, name, x, z)
    local card = CARD_DB[name]
    local stats = Bridge._map_card_stats(card)
    local skills = {}
    for _, s in ipairs(card.skills or {}) do
        table.insert(skills, { name = s.name, level = s.level })
    end
    State.add_test_unit({
        unit_id = id,
        owner = owner,
        card_name = name,
        position = { x, 1, z },
        stats = stats,
        skills = skills,
        max_health = stats.hp,
        health = stats.hp,
        base_radius = 0.75,
    })
    EffectRegistry.register_unit_skills(id)
end

---The S250 wall board (spec/s250_bot_side_charge_spec.lua A): a Cabra Mauler 8" from a Knight of Astaris, a low
---wall under the straight-in landing only, a far enemy; player1's Mauler active, Normal. Returns its decision.
local function wall_board()
    cu("me", "player1", "Cabra Mauler", 0, 0)
    cu("tg", "player2", "Knight of Astaris", 8, 0)
    cu("far", "player2", "Cabra Mauler", 14, 14)
    local poly = { { 6.0, -0.3 }, { 6.6, -0.3 }, { 6.6, 0.3 }, { 6.0, 0.3 } }
    Terrain.register_terrain({
        guid = "W",
        card_name = "S250 W",
        position = { 6.3, 0, 0 },
        footprint = Geometry.make_footprint({ poly }, { 6.3, 0 }, 0),
        regions = { { kind = "short", polygon = poly } },
        skills = {},
    })
    State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
    State.active_player = "player1"
    State.initiative = "player1"
    Engagement.update()
    assert(Actions.begin_activation("me").valid)
    Bot.set_level("player1", "normal")
    local d = {
        type = "action_choose_action",
        player_key = "player1",
        context = { unit_id = "me", ap = State.current_activation.ap },
    }
    State.pending_decision = d
    return d
end

describe("S250 fix round: the charge aid's memo and the agent mirror", function()
    before_each(function()
        _tts_mock.snapshot()
        State.init()
        Events.restore(PRISTINE_EVENTS)
        EffectRegistry.reset()
        Engagement.reset()
        Combat.reset()
        Actions.reset()
        Terrain.reset()
        Spells.reset()
        ResolutionStack.reset()
        State.current_phase = "action"
        State.round = 3
        Bot._levels = {}
        Bot.vs_bot = false
        State.bot_players = {}
        State.remote_players = {}
        Bot._charge_plan = nil
        Bot._side_memo = nil
        SN.withheld_now = nil
    end)
    after_each(function()
        Bot._side_memo = nil
        Movement.query_memo_close()
        State.pending_decision = nil
        State.current_activation = nil
        _tts_mock.restore()
    end)

    it("M1. after a live decision the memo is gone, and the mirrored build traps nothing", function()
        local d = wall_board()
        local live_list = Bot.decision_answers(d)
        assert.are.equal("charge tg", live_list[1] and live_list[1].label, "fixture: the side charge leads")
        assert.is_nil(Bot._side_memo, "the memo goes with the decision's query memo")
        local live = ser(live_list)
        local mtext, trapped = mirrored(d, "player1")
        assert.are.equal(0, #trapped, "trapped: " .. table.concat(trapped, ","))
        assert.are.equal(live, mtext)
    end)

    it("M2. a memo left set by a query memo someone else closed is a cache: not shipped, not trapped", function()
        local d = wall_board()
        local live = ser(Bot.decision_answers(d))
        -- a query memo opened and closed outside the bot (the charge aid's own Movement.pure_query does this)
        assert.is_true(Movement.query_memo_open())
        assert.is_table((Bot.charge_landing("me", "tg")))
        Movement.query_memo_close()
        assert.is_table(Bot._side_memo, "fixture: the memo is left set")
        -- (a cache may be listed as skipped; SN.install_traps never traps one)
        local mtext, trapped = mirrored(d, "player1")
        assert.are.equal(0, #trapped, "trapped: " .. table.concat(trapped, ","))
        assert.are.equal(live, mtext)
    end)

    it("K2. the agent view's reach of the active unit never asks the charge aid (its own flank search does)", function()
        wall_board()
        local calls = 0
        local real = Movement.charge_aid_landing
        Movement.charge_aid_landing = function(...)
            calls = calls + 1
            return real(...)
        end
        local saved_rc = AgentView._rc
        AgentView._rc = nil
        local ok, c = pcall(AgentView.reach_ctx, "me")
        AgentView._rc = saved_rc
        Movement.charge_aid_landing = real
        assert(ok, c)
        assert.are.equal(0, calls)
        -- the charge is still there, by the view's own search (a flank landing)
        assert.is_table(c.chg.tg)
        assert.is_true(c.flank and c.flank.tg)
    end)
end)
