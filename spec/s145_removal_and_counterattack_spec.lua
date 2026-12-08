-- S145 -- a defeated unit is deregistered; Counterattack / Riposte answer free
-- and granted attacks.
--
-- 1. July 2026 rulebook p16: a removed model's "abilities cease to be in
--    effect". combat.lua _after_defeat_window now calls
--    EffectRegistry.deregister_unit (Events.off(unit_id) matched no
--    "<uid>:<skill>" source). The bearer's OWN death triggers fire in the
--    on_unit_defeated pass before removal and must still fire exactly once.
-- 2. SKILL_DB "Counterattack": "Whenever a hit is scored against this unit, it
--    may retaliate after the damage resolves."; "Riposte": "Whenever a graze is
--    scored against this unit, it may retaliate after the damage resolves."
--    July 2026 FAQ p15 ANDRAVON: a granted attack against "a unit with the
--    Counterattack and/or Riposte abilities would trigger that unit's
--    respective ability? A: Yes." Actions._resolve_free_attack now drains the
--    retaliators for every free attack. The counter-swing is a retaliation
--    (game_rules 6.6: "Cannot trigger further retaliations"), and a swing that
--    defeats the granted attacker / the Overwatch shooter must leave the grant
--    drain / the mover's resume completing exactly once.
--
-- Every unit a REAL CARD_DB row.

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
require("effects.pack_spells_a")
require("effects.pack_spells_b")
require("effects.nartak_spells")
require("effects.jonru_spells")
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
require("test_harness")
require("main")
require("bot")

local PRISTINE_EVENTS = Events.snapshot()

local REVENANT = "Armored Revenant" -- Cleave, Counterattack
local AURIC = "Auric Evenhand" -- Counterattack
local CUSTODIAN = "Brighthold Custodian" -- Distract, Riposte
local RAIDER = "Boneclaw Raider"
local XBOW = "Citadel Crossbowman"
local COMMANDER = "Warfront Commander"
local WATCHER = "Arcane Sentinel" -- Overwatch
local HERALD = "Herald of Salvation" -- Martyr's Blessing 5
local FLESHRIPPER = "Fleshripper" -- Death Throes 4

local function reset_all()
    State.init()
    Events.restore(PRISTINE_EVENTS)
    EffectRegistry.reset()
    Engagement.reset()
    Combat.reset()
    Actions.reset()
    Templates.reset()
    Terrain.reset()
    Spells.reset()
    SpellsSwift.reset()
    if APSkills and APSkills.reset then
        APSkills.reset()
    end
    if Legacies and Legacies.reset then
        Legacies.reset()
    end
    ResolutionStack.reset()
    Flow._record = nil
    Phases._move_continuation = nil
    Phases._action_mode = nil
    State.current_phase = "action"
    State.initiative = "player1"
    State.active_player = "player1"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    Combat._die_override = nil
    Combat._die_override_persist = false
end

local real_print, real_ret, real_resume
local chat_lines = {}
local swings = {}
local resumes = 0
before_each(function()
    _tts_mock.snapshot()
    reset_all()
    real_print = _G.printToAll
    chat_lines = {}
    _G.printToAll = function(m)
        table.insert(chat_lines, tostring(m))
    end
    swings = {}
    real_ret = Combat.resolve_retaliation
    Combat.resolve_retaliation = function(rid, tid, cb, kind, opts)
        table.insert(swings, { rid = rid, tid = tid, kind = kind or "retaliation" })
        return real_ret(rid, tid, cb, kind, opts)
    end
    resumes = 0
    real_resume = Phases._resume_after_move
    Phases._resume_after_move = function()
        resumes = resumes + 1
    end
end)

after_each(function()
    Combat.resolve_retaliation = real_ret
    Phases._resume_after_move = real_resume
    _G.printToAll = real_print
    Combat._die_override = nil
    Combat._die_override_persist = false
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.pending_decision = nil
    State._decision_queue = {}
    State.bot_players = {}
    Phases._action_mode = nil
    Terrain.reset()
    Events.restore(PRISTINE_EVENTS)
    _tts_mock.restore()
end)

local function card_unit(id, owner, pos, card_name, health)
    local card = CARD_DB[card_name]
    assert(card, "fixture drift: no CARD_DB row for " .. card_name)
    local stats = Bridge._map_card_stats(card)
    local skills = {}
    for _, s in ipairs(card.skills or {}) do
        table.insert(skills, { name = s.name, level = s.level })
    end
    State.add_test_unit({
        unit_id = id,
        owner = owner,
        card_name = card_name,
        position = pos,
        stats = stats,
        skills = skills,
        max_health = stats.hp,
        health = health or stats.hp,
    })
    State.units[id].guid = "g_" .. id
    EffectRegistry.register_unit_skills(id)
    return id
end

local function activate(uid)
    State.activation_order = {
        last_player = (State.units[uid].owner == "player1") and "player2" or "player1",
        player1_done = false,
        player2_done = false,
    }
    State.active_player = State.units[uid].owner
    Engagement.update()
    Actions.begin_activation(uid)
end

local function die(n)
    Combat._die_override = n
    Combat._die_override_persist = true
end

local function chat()
    return table.concat(chat_lines, " | ")
end

local function counters(rid, tid)
    local n = 0
    for _, s in ipairs(swings) do
        if s.rid == rid and s.tid == tid and s.kind == "retaliation" then
            n = n + 1
        end
    end
    return n
end

local function drive()
    State._decision_auto_resolver = function()
        return {}
    end
end

---Every handler entry registered by `uid` ("<uid>:<skill>" or unit_id).
local function handlers_of(uid)
    local n = 0
    for _, list in pairs(Events._handlers) do
        for _, e in ipairs(list) do
            local sid = e.source_id
            if e.unit_id == uid or (type(sid) == "string" and sid:sub(1, #uid + 1) == uid .. ":") then
                n = n + 1
            end
        end
    end
    return n
end

describe("S145 (1) -- a defeated unit is deregistered; its own death triggers fire once", function()
    it("D1. Martyr's Blessing heals the nearby ally exactly once, and the bearer is deregistered", function()
        card_unit("h", "player1", { 0, 1, 0 }, HERALD)
        card_unit("ally", "player1", { 1.6, 1, 0 }, XBOW)
        card_unit("foe", "player2", { -6, 1, 0 }, RAIDER)
        State.units.ally.health = 1
        assert.is_true(handlers_of("h") > 0, "fixture: the Herald's handlers are registered")
        State.units.h.health = 0
        Combat.process_defeat("h", "foe", function() end)
        assert.is_nil(State.units.h)
        assert.are.equal(math.min(1 + 5, State.units.ally.max_health), State.units.ally.health, chat())
        assert.are.equal(0, handlers_of("h"))
        assert.is_nil(EffectRegistry._by_unit.h)
    end)

    it("D2. Death Throes deals its 4 once to the neighbour, and the bearer is deregistered", function()
        card_unit("fr", "player1", { 0, 1, 0 }, FLESHRIPPER)
        card_unit("n", "player2", { 1.6, 1, 0 }, AURIC)
        local hp = State.units.n.health
        State.units.fr.health = 0
        Combat.process_defeat("fr", "n", function() end)
        assert.is_nil(State.units.fr)
        assert.are.equal(hp - 4, State.units.n.health, chat())
        assert.are.equal(0, handlers_of("fr"))
    end)

    it("D3. the retaliation-kill force-clean (process_defeat threw) deregisters too", function()
        card_unit("rv", "player2", { 0, 1, 0 }, REVENANT)
        card_unit("v", "player1", { 1.6, 1, 0 }, AURIC, 1)
        activate("v")
        die(15)
        local real_pd = Combat.process_defeat
        Combat.process_defeat = function()
            error("forced throw")
        end
        local ok = pcall(Combat.resolve_retaliation, "rv", "v", function() end, "free_hit")
        Combat.process_defeat = real_pd
        assert.is_true(ok, chat())
        assert.is_nil(State.units.v)
        assert.are.equal(0, handlers_of("v"))
        assert.is_nil(EffectRegistry._by_unit.v)
    end)
end)

describe("S145 (2) -- Counterattack / Riposte answer free and granted attacks", function()
    local function granted_board(attacker_card, attacker_hp, target_card, target_hp)
        card_unit("cmd", "player1", { -6, 1, 0 }, COMMANDER)
        card_unit("xb", "player1", { 0, 1, 0 }, attacker_card or XBOW, attacker_hp)
        card_unit("rev", "player2", { 1.6, 1, 0 }, target_card or REVENANT, target_hp)
        activate("cmd")
    end
    local function grant()
        local entry = { unit_id = "xb", action = "attack" }
        table.insert(State.current_activation.granted_actions, entry)
        return entry
    end

    it("G1. the counter-swing defeats the granted attacker: the grant drain completes ONCE", function()
        granted_board(XBOW, 1)
        grant()
        grant() -- a second grant for the same unit: skipped once it is gone
        die(15)
        local done = 0
        Phases._drain_granted_actions(function()
            done = done + 1
        end)
        drive()
        State.resolve_decision({ target_id = "rev", attack_type = "melee" })
        assert.are.equal(1, counters("rev", "xb"), chat())
        assert.is_nil(State.units.xb, "the counter-swing defeated the granted attacker: " .. chat())
        assert.are.equal(1, done, chat())
        assert.is_truthy(State.current_activation, "the granting unit's activation is intact")
        assert.are.equal("cmd", State.current_activation.unit_id)
    end)

    it("G2. a bearer the granted hit defeats does not swing", function()
        granted_board(XBOW, nil, REVENANT, 1)
        grant()
        die(15)
        Phases._drain_granted_actions(function() end)
        drive()
        State.resolve_decision({ target_id = "rev", attack_type = "melee" })
        assert.is_nil(State.units.rev, chat())
        assert.are.equal(0, #swings, chat())
    end)

    it("G3. two Counterattack units: the answer is not answered back (one swing)", function()
        granted_board(REVENANT, nil, AURIC)
        grant()
        die(15) -- Revenant ACC 2: 17 vs Auric DEF 13, a hit
        Phases._drain_granted_actions(function() end)
        drive()
        State.resolve_decision({ target_id = "rev", attack_type = "melee" })
        assert.are.equal(1, counters("rev", "xb"), chat())
        assert.are.equal(0, counters("xb", "rev"), chat())
        assert.are.equal(1, #swings, chat())
    end)

    it("G4. Riposte answers a granted GRAZE", function()
        granted_board(XBOW, nil, CUSTODIAN)
        grant()
        die(2) -- 2 + 3 under the Custodian's DEF: a graze
        Phases._drain_granted_actions(function() end)
        drive()
        State.resolve_decision({ target_id = "rev", attack_type = "melee" })
        assert.is_truthy(chat():find("graze", 1, true), chat())
        assert.are.equal(1, counters("rev", "xb"), chat())
    end)

    it("G5. the counter-swing defeats the Overwatch shooter: the mover resumes ONCE", function()
        card_unit("w", "player1", { 0, 1, 0 }, WATCHER, 1)
        card_unit("rev", "player2", { 1.6, 1, 0 }, REVENANT)
        Engagement.update()
        die(15)
        Events.fire("on_move_resolved", { unit_id = "rev", destination = State.units.rev.position })
        assert.are.equal("overwatch", State.pending_decision and State.pending_decision.type, chat())
        drive()
        State.resolve_decision({ overwatch = true })
        assert.are.equal(1, counters("rev", "w"), chat())
        assert.is_nil(State.units.w, "the counter-swing defeated the shooter: " .. chat())
        assert.are.equal(1, resumes, chat())
        assert.is_nil(Events._handlers_by_source["overwatch_pow:w"], "the +2 POW listener was dropped")
    end)
end)
