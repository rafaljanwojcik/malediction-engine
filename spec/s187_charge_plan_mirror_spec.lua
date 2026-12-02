-- luacheck: ignore
-- S187 fix round 3: the other seat's stale charge plan and the agent mirror. The fault (test_mirror.py
-- test_fidelity, seed 3, decision 98): Red's (player1) charge plan of round 3 (Bot._charge_plan = { unit_id =
-- its knight, target_id = ... }) was still set when Blue's (player2, the agent seat) own charge raised
-- action_charge_pick_target. Nothing clears that plan between activations (only Bot start does), the snapshot
-- withholds it from Blue (a "slot" field that is not Blue's, agent_snapshot.lua SN.slot_owned), and the answer
-- builder read the field: a trap in the mirror ("a field the snapshot did not ship: Bot._charge_plan"), the decision
-- then built on the slow live path. The builder now reads it through Bot._plan_read, as the cast / skill plan readers
-- do: a withheld plan reads nil in the mirror without touching the field; in TTS (nothing withheld) it is the field.
-- Exact: the builder uses the plan only when plan.unit_id == context.unit_id, the charging unit, whose owner is the
-- decision's seat (phases.lua: player_key = unit.owner); a withheld plan's unit is provably not that seat's.
-- The mirror's load is simulated on this VM as spec/s187_mirror_spec.lua does: a capture's traps installed on the
-- live tables (as SN.restore installs them), metatables put back after.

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
local RAIDER = "Boneclaw Raider"
local MARK = "S187-FOREIGN-CHARGE-PLAN-MARK"

local function card_unit(id, owner, pos)
    local card = CARD_DB[RAIDER]
    assert(card, "fixture drift: no CARD_DB row for " .. RAIDER)
    local stats = Bridge._map_card_stats(card)
    local skills = {}
    for _, s in ipairs(card.skills or {}) do
        table.insert(skills, { name = s.name, level = s.level })
    end
    State.add_test_unit({
        unit_id = id,
        owner = owner,
        card_name = RAIDER,
        position = pos,
        stats = stats,
        skills = skills,
        max_health = stats.hp,
        health = stats.hp,
    })
    EffectRegistry.register_unit_skills(id)
end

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

---The board: Blue's B (the charger, its activation under way), Red's R1 / R2 (the two enemies the landing touches)
---and K (the unit of Red's earlier charge). The pick decision of `pk`'s unit `uid`, raised as phases.lua raises it
---(no destination: every candidate is a fallback, the plan alone orders them).
local function board(pk, uid)
    card_unit("B", "player2", { 0, 1, 0 })
    card_unit("R1", "player1", { 2, 1, 0 })
    card_unit("R2", "player1", { -2, 1, 0 })
    card_unit("K", "player1", { -20, 1, -20 })
    card_unit("B2", "player2", { 20, 1, 20 })
    State.activation_order = { last_player = pk == "player2" and "player1" or "player2" }
    State.active_player = pk
    State.initiative = pk
    Engagement.update()
    local res = Actions.begin_activation(uid)
    assert(res and res.valid, "fixture: the activation refused: " .. tostring(res and res.reason))
    local cands = pk == "player2" and { "R1", "R2" } or { "B", "B2" }
    local d = { type = "action_charge_pick_target", player_key = pk, context = { unit_id = uid, candidates = cands } }
    State.pending_decision = d
    return d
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

local function has(list, x)
    for _, v in ipairs(list or {}) do
        if v == x then
            return true
        end
    end
    return false
end

describe("S187 a stale charge plan of the other seat and the agent mirror", function()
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
        SN.withheld_now = nil
    end)
    after_each(function()
        Bot._charge_plan = nil
        Bot._tried = nil
        SN.withheld_now = nil
        State.pending_decision = nil
        State.current_activation = nil
        _tts_mock.restore()
    end)

    it("CP1. Red's stale plan naming a candidate: Blue's pick is served, byte-equal, nothing trapped", function()
        local d = board("player2", "B")
        -- Red's round-3 charge, as its menu answer's recipe left it (bot.lua Bot.RECIPES.charge_before)
        Bot.recipe("charge_before", "K", "R2")()
        assert.are.same({ unit_id = "K", target_id = "R2" }, Bot._charge_plan, "fixture: Red's plan")
        local local_text = ser(Bot.decision_answers(d))
        local mirror_text, trapped, withheld, snap = mirrored(d, "player2")
        assert.is_true(has(withheld, "Bot._charge_plan"), "fixture: the snapshot withholds Red's plan")
        assert.is_nil(SN.decode(snap).roots["Bot._charge_plan"], "Red's plan never ships")
        assert.are.same({}, trapped, "trapped: " .. table.concat(trapped, ","))
        assert.are.equal(local_text, mirror_text)
        -- Red's plan orders nothing for Blue: the candidates in the decision's own order
        local a = Bot.decision_answers(d)
        assert.are.equal("R1", a[1].value.target_id)
        assert.are.equal("R2", a[2].value.target_id)
    end)

    it("CP2. Red's plan's content reaches nothing Blue's seat reads (a marker as its target)", function()
        local d = board("player2", "B")
        Bot._charge_plan = { unit_id = "K", target_id = MARK }
        local local_text = ser(Bot.decision_answers(d))
        local mirror_text, trapped, _, snap = mirrored(d, "player2")
        assert.are.same({}, trapped)
        assert.are.equal(local_text, mirror_text)
        assert.is_nil(snap:find(MARK, 1, true), "the plan's target is in Blue's snapshot")
        assert.is_nil(mirror_text:find(MARK, 1, true), "the plan's target is in Blue's answers")
        assert.is_nil(local_text:find(MARK, 1, true))
    end)

    it("CP3. a plan naming a unit no longer on the board (withheld: nobody's provably): the same", function()
        local d = board("player2", "B")
        Bot._charge_plan = { unit_id = "gone_unit", target_id = "R2" }
        local local_text = ser(Bot.decision_answers(d))
        local mirror_text, trapped, withheld = mirrored(d, "player2")
        assert.is_true(has(withheld, "Bot._charge_plan"))
        assert.are.same({}, trapped)
        assert.are.equal(local_text, mirror_text)
    end)

    it("CP4. Blue's OWN plan ships and still leads Blue's pick, in TTS and in the mirror alike", function()
        local d = board("player2", "B")
        Bot.recipe("charge_before", "B", "R2")()
        local a = Bot.decision_answers(d)
        assert.are.equal("R2", a[1].value.target_id, "the planned target first")
        local local_text = ser(a)
        local mirror_text, trapped, withheld, snap = mirrored(d, "player2")
        assert.is_false(has(withheld, "Bot._charge_plan"), "the seat's own plan is not withheld")
        assert.is_not_nil(SN.decode(snap).roots["Bot._charge_plan"], "the seat's own plan ships")
        assert.are.same({}, trapped)
        assert.are.equal(local_text, mirror_text)
    end)

    it("CP5. the bot's own pick (Red, in TTS: nothing withheld) follows its own plan", function()
        local d = board("player1", "K")
        Bot.recipe("charge_before", "K", "B2")()
        assert.is_nil(SN.withheld_now, "fixture: TTS, no mirror load")
        local a = Bot.decision_answers(d)
        assert.are.equal("B2", a[1].value.target_id, "Red's planned target first")
        assert.are.equal("charge B2", a[1].label)
        -- and with a stale plan of another of its units, the decision's own order
        Bot._charge_plan = { unit_id = "R1", target_id = "B2" }
        a = Bot.decision_answers(d)
        assert.are.equal("B", a[1].value.target_id)
    end)
end)
