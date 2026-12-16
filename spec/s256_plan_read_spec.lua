-- luacheck: ignore
-- S256: the other seat's stale M6 plan (Bot._m6_plan, read by S2.plan) and tether plan (Bot._tether_plan, read by
-- M5.tether_plan) and the agent mirror. Neither is cleared between activations, the snapshot withholds the other
-- seat's (a "slot" field, SN.slot_owned), and the readers read the field directly: a trap in the mirror, the
-- decision then built on the slow live path. Modelled on spec/s187_charge_plan_mirror_spec.lua.
-- The fix reads through Bot._plan_read, but ONLY when the asking seat owns the active unit (Bot._own_act). Then a
-- withheld plan cannot be this activation's (its unit is not the seat's, the active unit is), so the reader's own
-- activation check refuses it in TTS too: nil both ways. In the other seat's activation the field is read as before
-- (an Everkeep offer to the attack's target: the attacker's plan of this activation does lead in TTS).
-- Bot._tether_plan is not in SN.ALLOW.Bot (agent_snapshot.lua), so today it never ships at all; the tether cases
-- add it to the allowlist for their run, to show the read is exact once it ships.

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
local MARK = "S256-FOREIGN-PLAN-MARK"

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

---The board: Blue's B and B2, Red's K and R1. `uid`'s activation under way (its seat active).
local function board(pk, uid)
    card_unit("B", "player2", { 0, 1, 0 })
    card_unit("B2", "player2", { 20, 1, 20 })
    card_unit("K", "player1", { -20, 1, -20 })
    card_unit("R1", "player1", { 2, 1, 0 })
    State.activation_order = { last_player = pk == "player2" and "player1" or "player2" }
    State.active_player = pk
    State.initiative = pk
    Engagement.update()
    local res = Actions.begin_activation(uid)
    assert(res and res.valid, "fixture: the activation refused: " .. tostring(res and res.reason))
end

---Necromancy's pick (S2.necromancy: the planned unit when listed, else nothing).
local function necro(pk, uid)
    local d = {
        type = "action_select_skill_necromancy",
        player_key = pk,
        context = { unit_id = uid, skill_name = "Necromancy", valid_cards = { { name = RAIDER } } },
    }
    State.pending_decision = d
    return d
end

---Soul Tethering's step 2 (M5.soul_tethering_ally: the planned ally, else nothing).
local function tether_ally(pk, allies)
    local d = { type = "soul_tethering_ally", player_key = pk, context = { card_name = RAIDER, allies = allies } }
    State.pending_decision = d
    return d
end

---The decision's answers built as the mirror builds them: the capture's traps installed on this VM. Returns the
---text, the trapped field names (sorted), the withheld list and the snapshot text.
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
    local live_m6, live_tether = rawget(Bot, "_m6_plan"), rawget(Bot, "_tether_plan")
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
    rawset(Bot, "_m6_plan", live_m6)
    rawset(Bot, "_tether_plan", live_tether)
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

local function reset()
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
    Bot._m6_plan = nil
    Bot._tether_plan = nil
    SN.withheld_now = nil
end

local function cleanup()
    Bot._m6_plan = nil
    Bot._tether_plan = nil
    Bot._tried = nil
    SN.withheld_now = nil
    State.pending_decision = nil
    State.current_activation = nil
    _tts_mock.restore()
end

describe("S256 a stale M6 plan of the other seat and the agent mirror", function()
    before_each(reset)
    after_each(cleanup)

    it("M1. Red's stale plan: Blue's own Necromancy pick is served, byte-equal, nothing trapped", function()
        board("player2", "B")
        -- Red's plan of an earlier activation (its unit K), never cleared
        Bot._m6_plan = { act = {}, unit_id = "K", kind = "necromancy", card_name = RAIDER }
        local d = necro("player2", "B")
        local local_text = ser(Bot.decision_answers(d))
        local mirror_text, trapped, withheld, snap = mirrored(d, "player2")
        assert.is_true(has(withheld, "Bot._m6_plan"), "fixture: the snapshot withholds Red's plan")
        assert.is_nil(SN.decode(snap).roots["Bot._m6_plan"], "Red's plan never ships")
        assert.are.same({}, trapped, "trapped: " .. table.concat(trapped, ","))
        assert.are.equal(local_text, mirror_text)
        assert.is_nil(local_text:find("raise ", 1, true), "Red's plan picks nothing for Blue")
    end)

    it("M2. Red's plan's content reaches nothing Blue's seat reads (a marker as its card)", function()
        board("player2", "B")
        Bot._m6_plan = { act = {}, unit_id = "K", kind = "necromancy", card_name = MARK }
        local d = necro("player2", "B")
        local local_text = ser(Bot.decision_answers(d))
        local mirror_text, trapped, _, snap = mirrored(d, "player2")
        assert.are.same({}, trapped)
        assert.are.equal(local_text, mirror_text)
        assert.is_nil(snap:find(MARK, 1, true), "the plan's card is in Blue's snapshot")
        assert.is_nil(mirror_text:find(MARK, 1, true))
    end)

    it("M3. Blue's OWN plan of this activation ships and leads its pick, in TTS and in the mirror alike", function()
        board("player2", "B")
        Bot.recipe("s2_arm", "necromancy", "skill:Necromancy@2", { card_name = RAIDER })()
        local d = necro("player2", "B")
        local a = Bot.decision_answers(d)
        assert.are.equal("raise " .. RAIDER, a[1].label, "the planned unit first")
        local local_text = ser(a)
        local mirror_text, trapped, withheld, snap = mirrored(d, "player2")
        assert.is_false(has(withheld, "Bot._m6_plan"), "the seat's own plan is not withheld")
        assert.is_not_nil(SN.decode(snap).roots["Bot._m6_plan"], "the seat's own plan ships")
        assert.are.same({}, trapped)
        assert.are.equal(local_text, mirror_text)
    end)

    it("M4. Red's activation, Red's Everkeep plan, Everkeep offered to Blue's target: still read (trapped)", function()
        board("player1", "K")
        Bot.recipe("s2_arm", "everkeep", "relic:everkeep@2", { relic_name = "Fang of the Damned" })()
        -- the mid-attack offer to the target's bearer (Actions.everkeep_attack_offers): Blue's prompt
        local d = {
            type = "everkeep_reliquary",
            player_key = "player2",
            context = {
                unit_id = "B",
                relic_name = "Everkeep Reliquary",
                available_relics = { "Spelleater Mask", "Fang of the Damned" },
                step = "attack",
            },
        }
        State.pending_decision = d
        local a = Bot.decision_answers(d)
        -- in TTS the attacker's plan of this activation leads Blue's answer: a nil read would change it
        assert.are.equal("everkeep Fang of the Damned", a[1].label)
        local _, trapped, withheld = mirrored(d, "player2")
        assert.is_true(has(withheld, "Bot._m6_plan"), "fixture: Red's plan is withheld from Blue")
        assert.is_true(has(trapped, "Bot._m6_plan"), "the slow path is kept, never a different answer")
    end)

    it("M5. the bot's own pick (Red, in TTS: nothing withheld) follows its own plan, a stale one is ignored", function()
        board("player1", "K")
        Bot.recipe("s2_arm", "necromancy", "skill:Necromancy@2", { card_name = RAIDER })()
        assert.is_nil(SN.withheld_now, "fixture: TTS, no mirror load")
        local d = necro("player1", "K")
        local a = Bot.decision_answers(d)
        assert.are.equal("raise " .. RAIDER, a[1].label)
        Bot._m6_plan = { act = {}, unit_id = "K", kind = "necromancy", card_name = RAIDER }
        a = Bot.decision_answers(d)
        assert.is_nil(ser(a):find("raise ", 1, true))
    end)
end)

describe("S256 a stale tether plan of the other seat and the agent mirror", function()
    local had_allow = nil
    before_each(function()
        reset()
        -- the field is not on the allowlist today (agent_snapshot.lua): add it for the run
        had_allow = rawget(SN.ALLOW.Bot, "_tether_plan")
        SN.ALLOW.Bot._tether_plan = true
        if SN.class_memo_reset then
            SN.class_memo_reset()
        end
    end)
    after_each(function()
        SN.ALLOW.Bot._tether_plan = had_allow
        if SN.class_memo_reset then
            SN.class_memo_reset()
        end
        cleanup()
    end)

    it("T1. Red's stale tether plan: Blue's own step 2 is served, byte-equal, nothing trapped", function()
        board("player2", "B")
        Bot._tether_plan = { act = {}, unit_id = "K", card_name = RAIDER, skill_name = "x" }
        local d = tether_ally("player2", { "B", "B2" })
        local local_text = ser(Bot.decision_answers(d))
        local mirror_text, trapped, withheld, snap = mirrored(d, "player2")
        assert.is_true(has(withheld, "Bot._tether_plan"), "fixture: the snapshot withholds Red's plan")
        assert.is_nil(SN.decode(snap).roots["Bot._tether_plan"], "Red's plan never ships")
        assert.are.same({}, trapped, "trapped: " .. table.concat(trapped, ","))
        assert.are.equal(local_text, mirror_text)
        assert.is_nil(local_text:find("tether onto", 1, true), "Red's plan picks nothing for Blue")
    end)

    it("T2. Blue's OWN tether plan ships and leads step 2, in TTS and in the mirror alike", function()
        board("player2", "B")
        local skill = CARD_DB[RAIDER].skills[1].name
        Bot.recipe("tether_plan", "B", RAIDER, skill)()
        local d = tether_ally("player2", { "B2", "B" })
        local a = Bot.decision_answers(d)
        assert.are.equal("tether onto B", a[1].label)
        local local_text = ser(a)
        local mirror_text, trapped, withheld = mirrored(d, "player2")
        assert.is_false(has(withheld, "Bot._tether_plan"))
        assert.are.same({}, trapped)
        assert.are.equal(local_text, mirror_text)
    end)

    it("T3. the bot's own step 2 (Red, in TTS) follows its own plan, a stale one is ignored", function()
        board("player1", "K")
        Bot.recipe("tether_plan", "K", RAIDER, "x")()
        local d = tether_ally("player1", { "R1", "K" })
        assert.are.equal("tether onto K", Bot.decision_answers(d)[1].label)
        Bot._tether_plan = { act = {}, unit_id = "K", card_name = RAIDER, skill_name = "x" }
        assert.is_nil(ser(Bot.decision_answers(d)):find("tether onto", 1, true))
    end)
end)
