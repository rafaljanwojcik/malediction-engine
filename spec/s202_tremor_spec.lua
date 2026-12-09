-- S202 -- Nar'Tak stage 5: the unit Anga Pummeler and its action ability Tremor.
--
-- Card text: Anga Pummeler (Unit, Basic, 4 echo; ACC 2, POW 4/2, RNG 0, SPD 6, DEF 11, HP 12): "Tremor 2 (1AP):
-- Deal 2 damage to each other unit nearby this unit. It pushes those units 2"."
--
-- Builder's rulings of 2026-12-08 (docs/decisions.md, "Nar'Tak", the owner may overturn):
--   1. "Each other unit nearby": every unit but the Pummeler that is nearby (rulebook: within 1" and in line of
--      effect; Movement.is_nearby), allies and enemies alike.
--   2. The damage is dealt by the Pummeler (`source_unit_id`, as Relocate's "each other nearby unit"): Relentless
--      reads it, and the Pummeler is credited with a defeat.
--   3. All the damage first, in the order the Pummeler's owner picks (the Cataclysmic Blast pick,
--      Spells._damage_in_caster_order, asked while two or more victims remain), then the pushes. A unit defeated by
--      the damage is not pushed.
--   4. Each survivor is pushed exactly 2" directly away from the Pummeler (Movement.force_push: stops at a wall, a
--      model or the edge), the farthest first.
--   5. Tremor N deals N damage; the push is the printed 2".
--   6. Usable with no other unit nearby (1 AP, nothing happens), as Relocate's blast and a Curse that reaches nobody.
--
-- Every unit is a REAL CARD_DB row.

require("config")
require("cards")
require("card_id_map")
require("card_id_map_overrides")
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
require("effects.pack_spells_a")
require("terrain")
require("placement")
require("hud_compat")
require("bridge")
require("ui")
require("setup")
require("test_harness")
require("flow")
require("main")
require("game_log")

local PRISTINE_EVENTS = Events.snapshot()

local PUMMELER = "Anga Pummeler"
local RAIDER = "Boneclaw Raider" -- HP 12, no damage reduction
local SHIELDMAGE = "Akhenzan Shieldmage" -- Protection 1, Resistance 1, HP 12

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
    APSkills.reset()
    Legacies.reset()
    ResolutionStack.reset()
    Bridge._pending_spell_drop = nil
    Phases._move_continuation = nil
    Phases._action_mode = nil
    Phases._charge_skill_armed = nil
    Flow._record = nil
    State.current_phase = "action"
    State.round = 2
    State.initiative = "player1"
    State.active_player = "player1"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    State.players.player1.hand = {}
    State.players.player2.hand = {}
    Combat._die_override = nil
    Combat._die_override_persist = false
end

local said
local real_print

before_each(function()
    _tts_mock.snapshot()
    reset_all()
    said = {}
    real_print = _G.printToAll
    _G.printToAll = function(m)
        said[#said + 1] = tostring(m)
    end
end)

after_each(function()
    _G.printToAll = real_print
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.pending_decision = nil
    State._decision_queue = {}
    State.bot_players = {}
    Phases._action_mode = nil
    Flow._record = nil
    Terrain.reset()
    Events.restore(PRISTINE_EVENTS)
    _tts_mock.restore()
end)

local function chat()
    return table.concat(said, "\n")
end

---A unit from its real CARD_DB row; `o.extra` appends skills, `o.drop` names printed skills left out, `o.r` a
---base radius (inches), `o.health` its health.
local function card_unit(id, owner, pos, card_name, o)
    o = o or {}
    local card = CARD_DB[card_name]
    assert(card, "fixture drift: no CARD_DB row for " .. card_name)
    local stats = Bridge._map_card_stats(card)
    local skills = {}
    for _, s in ipairs(card.skills or {}) do
        if not (o.drop and o.drop[s.name]) then
            table.insert(skills, { name = s.name, level = s.level })
        end
    end
    for _, s in ipairs(o.extra or {}) do
        table.insert(skills, s)
    end
    State.add_test_unit({
        unit_id = id,
        owner = owner,
        card_name = card_name,
        position = pos,
        stats = stats,
        skills = skills,
        max_health = stats.hp,
        health = o.health or stats.hp,
        base_radius = o.r,
    })
    EffectRegistry.register_unit_skills(id)
    return id
end

local function pending_type()
    return State.pending_decision and State.pending_decision.type or nil
end

local function ap()
    return State.current_activation and State.current_activation.ap
end

local function hp(id)
    return State.units[id] and State.units[id].health
end

local function xz(id)
    local p = State.units[id].position
    return p[1] or p.x, p[3] or p.z
end

local function activate_door(uid)
    State.activation_order = {
        last_player = (State.units[uid].owner == "player1") and "player2" or "player1",
        player1_done = false,
        player2_done = false,
    }
    State.active_player = State.units[uid].owner
    Engagement.update()
    Phases._action_activate(State.units[uid].owner, uid)
    assert.are.equal("action_choose_action", pending_type(), chat())
end

local function is_order_prompt()
    local d = State.pending_decision
    return d
        and d.type == "action_select_spell_target"
        and tostring(d.context and d.context.prompt or ""):find("choose the next unit to damage", 1, true) ~= nil
end

---The seat's route: the Tremor button in the skills panel (no target), then the damage-order picks in `order`
---(each answered while an order prompt is up).
local function tremor_by_seat(order)
    State.resolve_decision({ action = "skill", skill_name = "Tremor" })
    for _, id in ipairs(order or {}) do
        if is_order_prompt() then
            State.resolve_decision({ target_id = id })
        end
    end
end

local function near(a, b, eps)
    return math.abs(a - b) <= (eps or 0.02)
end

-- ===========================================================================
describe("S202 T0 -- Anga Pummeler and Tremor are supported", function()
    it("Anga Pummeler is a CARD_DB basic unit with its printed stats and Tremor 2", function()
        local cd = CARD_DB[PUMMELER]
        assert.is_table(cd, "Anga Pummeler is in CARD_DB")
        assert.are.equal("unit", cd.card_type)
        assert.are.equal("basic", cd.rank)
        assert.are.equal(4, cd.echo_cost)
        local s = Bridge._map_card_stats(cd)
        assert.are.same({ 2, "4/2", 6, 11, 12 }, { s.acc, s.pow, s.spd, s.def, s.hp })
        assert.are.same({ { "Tremor", 2 } }, { { cd.skills[1].name, cd.skills[1].level } })
    end)

    it("Tremor is a 1 AP action ability with no target", function()
        assert.is_table(SKILL_DB["Tremor"], "Tremor is in SKILL_DB")
        local def = APSkills.DEFINITIONS["Tremor"]
        assert.is_table(def)
        assert.are.equal(1, def.ap_cost)
        assert.are.equal(2, def.push)
        assert.is_false(Phases._skill_needs_target(def), "one click, no target")
        assert.is_true(EffectRegistry.is_skill_implemented("Tremor"))
    end)

    it("the skills panel lists Tremor at 1 AP, and a use costs 1 AP", function()
        card_unit("P", "player1", { 0, 1, 0 }, PUMMELER)
        activate_door("P")
        local listed = nil
        for _, s in ipairs(State.pending_decision.context.available_skills or {}) do
            if s.skill_name == "Tremor" then
                listed = s
            end
        end
        assert.is_table(listed, "Tremor is in the panel")
        assert.are.equal(1, listed.ap_cost)
        assert.are.equal(2, ap())
        tremor_by_seat()
        assert.are.equal(1, ap(), chat())
        assert.are.equal("action_choose_action", pending_type(), chat())
    end)
end)

-- ===========================================================================
describe("S202 T1 -- the victims: every other unit nearby, allies included", function()
    it("2 damage to each nearby unit (enemies and an ally, the 1-inch boundary in), none to one 1.1 away", function()
        card_unit("P", "player1", { 0, 1, 0 }, PUMMELER)
        card_unit("E1", "player2", { 2.3, 1, 0 }, RAIDER) -- rim 0.8
        card_unit("A1", "player1", { -2.3, 1, 0 }, RAIDER) -- an ally, rim 0.8
        card_unit("E3", "player2", { 0, 1, -2.5 }, RAIDER) -- rim exactly 1.0
        card_unit("E2", "player2", { 0, 1, 2.6 }, RAIDER) -- rim 1.1: not nearby
        activate_door("P")
        tremor_by_seat({ "E1", "A1", "E3" })
        assert.are.equal("action_choose_action", pending_type(), chat())
        assert.are.equal(10, hp("E1"))
        assert.are.equal(10, hp("A1"), "an ally is hit too")
        assert.are.equal(10, hp("E3"), "1 inch is nearby")
        assert.are.equal(12, hp("E2"), "1.1 inches is not")
        assert.are.equal(12, hp("P"), "not the Pummeler itself")
        local ex2, ez2 = xz("E2")
        assert.is_true(near(ex2, 0) and near(ez2, 2.6), "E2 is not pushed either")
    end)

    it("a unit within 1 inch behind a tall wall (no line of effect) is not nearby", function()
        card_unit("P", "player1", { 0, 1, 0 }, PUMMELER)
        card_unit("E1", "player2", { 2.4, 1, 0 }, RAIDER) -- rim 0.9, the wall between
        local poly = { { 0.95, -2 }, { 1.05, -2 }, { 1.05, 2 }, { 0.95, 2 } }
        Terrain.register_terrain({
            guid = "wall",
            card_name = "Wall",
            position = { 1, 0, 0 },
            footprint = Geometry.make_footprint({ poly }, { 1, 0 }, 0),
            regions = { { kind = "tall", polygon = poly } },
            skills = {},
        })
        activate_door("P")
        tremor_by_seat()
        assert.are.equal(12, hp("E1"), chat())
        assert.are.equal(1, ap())
    end)

    it("Tremor N deals N damage (a Tremor 3), and the push stays 2 inches", function()
        card_unit(
            "P",
            "player1",
            { 0, 1, 0 },
            PUMMELER,
            { drop = { Tremor = true }, extra = { { name = "Tremor", level = 3 } } }
        )
        card_unit("E1", "player2", { 2.3, 1, 0 }, RAIDER)
        activate_door("P")
        tremor_by_seat()
        assert.are.equal(9, hp("E1"), chat())
        local x = xz("E1")
        assert.is_true(near(x, 4.3), "pushed 2: " .. tostring(x))
    end)

    it("no other unit nearby: usable, 1 AP spent, nothing happens", function()
        card_unit("P", "player1", { 0, 1, 0 }, PUMMELER)
        card_unit("E2", "player2", { 0, 1, 5 }, RAIDER)
        activate_door("P")
        tremor_by_seat()
        assert.are.equal("action_choose_action", pending_type(), chat())
        assert.are.equal(1, ap())
        assert.are.equal(12, hp("E2"))
    end)

    it("playtest fix: a Tremor says so in chat -- the victims named, or that nobody is nearby", function()
        card_unit("P", "player1", { 0, 1, 0 }, PUMMELER)
        card_unit("E2", "player2", { 0, 1, 5 }, RAIDER)
        activate_door("P")
        tremor_by_seat()
        assert.truthy(chat():find("[Tremor] Anga Pummeler: no other unit is nearby", 1, true), chat())
    end)

    it("playtest fix: the Tremor line names the victims; the damage stays a log line", function()
        card_unit("P", "player1", { 0, 1, 0 }, PUMMELER)
        card_unit("E1", "player2", { 2.3, 1, 0 }, RAIDER)
        activate_door("P")
        tremor_by_seat({ "E1" })
        assert.truthy(chat():find("[Tremor] Anga Pummeler deals 2 damage", 1, true), chat())
        assert.truthy(chat():find(RAIDER, 1, true), chat())
    end)
end)

-- ===========================================================================
describe("S202 T2 -- the damage is dealt by the Pummeler", function()
    it("a Pummeler with Relentless deals its full 2 through Resistance", function()
        card_unit("P", "player1", { 0, 1, 0 }, PUMMELER, { extra = { { name = "Relentless", level = 1 } } })
        card_unit("S", "player2", { 2.3, 1, 0 }, SHIELDMAGE)
        activate_door("P")
        tremor_by_seat()
        assert.are.equal(10, hp("S"), chat())
    end)

    it("control: without Relentless, Resistance 1 takes 1 off", function()
        card_unit("P", "player1", { 0, 1, 0 }, PUMMELER)
        card_unit("S", "player2", { 2.3, 1, 0 }, SHIELDMAGE)
        activate_door("P")
        tremor_by_seat()
        assert.are.equal(11, hp("S"), chat())
    end)

    it("a unit defeated by Tremor is credited to the Pummeler", function()
        card_unit("P", "player1", { 0, 1, 0 }, PUMMELER)
        card_unit("E1", "player2", { 2.3, 1, 0 }, RAIDER, { health = 2 })
        local killer = "none"
        Events.on("on_unit_defeated", function(data)
            if data.unit_id == "E1" then
                killer = data.killer_id
            end
        end, { source_id = "s202_killer_probe" })
        activate_door("P")
        tremor_by_seat()
        assert.is_nil(State.units.E1, chat())
        assert.are.equal("P", killer)
    end)
end)

-- ===========================================================================
describe("S202 T3 -- the pushes", function()
    it("each survivor goes 2 inches straight away from the Pummeler; a defeated one is not pushed", function()
        card_unit("P", "player1", { 0, 1, 0 }, PUMMELER)
        card_unit("D", "player2", { 1.7, 1, 1.7 }, RAIDER) -- diagonal, rim 0.90
        card_unit("K", "player2", { -2.3, 1, 0 }, RAIDER, { health = 2 }) -- defeated by the damage
        local pushed = {}
        Events.on("on_move_resolved", function(data)
            if data.forced then
                pushed[#pushed + 1] = data.unit_id
            end
        end, { source_id = "s202_push_probe" })
        activate_door("P")
        tremor_by_seat({ "D", "K" })
        assert.are.equal("action_choose_action", pending_type(), chat())
        assert.is_nil(State.units.K, "K was defeated")
        assert.are.same({ "D" }, pushed, "only the survivor is pushed")
        local x, z = xz("D")
        local d = 2.404163 + 2
        assert.is_true(near(x, d / math.sqrt(2)) and near(z, d / math.sqrt(2)), x .. "," .. z)
    end)

    it("all damage lands before any push (a push never moves a unit out of a later damage)", function()
        card_unit("P", "player1", { 0, 1, 0 }, PUMMELER)
        card_unit("E1", "player2", { 2.3, 1, 0 }, RAIDER)
        card_unit("E3", "player2", { 0, 1, -2.5 }, RAIDER)
        local log = {}
        Events.on("on_move_resolved", function(data)
            if data.forced then
                log[#log + 1] = "push " .. data.unit_id
            end
        end, { source_id = "s202_order_probe" })
        Events.on("on_damage_dealt", function(data)
            log[#log + 1] = "dmg " .. tostring(data.target_id or data.unit_id)
        end, { source_id = "s202_order_probe2" })
        activate_door("P")
        tremor_by_seat({ "E3", "E1" })
        assert.are.equal("dmg E3", log[1], table.concat(log, ", "))
        assert.are.equal("dmg E1", log[2], table.concat(log, ", "))
        assert.are.equal("push", (log[3] or ""):sub(1, 4), table.concat(log, ", "))
    end)

    it("the farthest is pushed first, so two units in line both move 2", function()
        card_unit("P", "player1", { 0, 1, 0 }, PUMMELER)
        card_unit("VI", "player2", { 1.2, 1, 0 }, RAIDER, { r = 0.4 }) -- rim 0.05
        card_unit("VO", "player2", { 2.05, 1, 0 }, RAIDER, { r = 0.4 }) -- rim 0.9, 0.05 beyond VI
        activate_door("P")
        tremor_by_seat({ "VI", "VO" })
        local xi = xz("VI")
        local xo = xz("VO")
        assert.is_true(near(xo, 4.05), "VO: " .. xo)
        assert.is_true(near(xi, 3.2), "VI moved its full 2 too: " .. xi)
    end)

    it("a push stops at a tall wall", function()
        card_unit("P", "player1", { 0, 1, 0 }, PUMMELER)
        card_unit("E1", "player2", { 2.3, 1, 0 }, RAIDER)
        local poly = { { 4.0, -2 }, { 4.3, -2 }, { 4.3, 2 }, { 4.0, 2 } }
        Terrain.register_terrain({
            guid = "wall2",
            card_name = "Wall",
            position = { 4.15, 0, 0 },
            footprint = Geometry.make_footprint({ poly }, { 4.15, 0 }, 0),
            regions = { { kind = "tall", polygon = poly } },
            skills = {},
        })
        activate_door("P")
        tremor_by_seat()
        local x = xz("E1")
        assert.is_true(x > 2.3 + 0.5 and x <= 4.0 - 0.75 + 0.02, "stopped at the wall: " .. x)
    end)

    it("a push stops at another model (not a victim) and leaves it where it is", function()
        card_unit("P", "player1", { 0, 1, 0 }, PUMMELER)
        card_unit("E1", "player2", { 2.3, 1, 0 }, RAIDER)
        card_unit("B", "player2", { 5.0, 1, 0 }, RAIDER) -- rim 3.5 from P: not hit
        activate_door("P")
        tremor_by_seat()
        local x = xz("E1")
        assert.is_true(x > 2.3 + 0.5 and x <= 3.5 + 0.02, "stopped at B: " .. x)
        local bx = xz("B")
        assert.are.equal(5.0, bx)
        assert.are.equal(12, hp("B"))
    end)

    it("a push stops at the battlefield edge", function()
        card_unit("P", "player1", { 11.5, 1, 0 }, PUMMELER)
        card_unit("E1", "player2", { 13.8, 1, 0 }, RAIDER)
        activate_door("P")
        tremor_by_seat()
        local x = xz("E1")
        assert.is_true(x > 13.8 and x <= 15 - 0.75 + 0.02, "stopped at the edge: " .. x)
    end)
end)

-- ===========================================================================
describe("S202 T4 -- the owner's order, and prompts between victims", function()
    it("two or more victims: the Pummeler's owner picks the next one (compelled), naming Tremor", function()
        card_unit("P", "player1", { 0, 1, 0 }, PUMMELER)
        card_unit("E1", "player2", { 2.3, 1, 0 }, RAIDER)
        card_unit("E3", "player2", { 0, 1, -2.5 }, RAIDER)
        activate_door("P")
        State.resolve_decision({ action = "skill", skill_name = "Tremor" })
        assert.is_true(is_order_prompt(), tostring(pending_type()))
        local d = State.pending_decision
        assert.are.equal("player1", d.player_key)
        assert.is_true(d.context.mandatory)
        assert.is_truthy(tostring(d.context.prompt):find("Tremor", 1, true))
        local ids = {}
        for _, t in ipairs(d.context.valid_targets) do
            ids[#ids + 1] = t.unit_id
        end
        table.sort(ids)
        assert.are.same({ "E1", "E3" }, ids)
        assert.are.same({ source = "Tremor", damage = 2 }, d.context.order_pick)
        State.resolve_decision({ target_id = "E3" })
        assert.are.equal("action_choose_action", pending_type(), "one left: no second pick")
        assert.are.equal(10, hp("E1"))
        assert.are.equal(10, hp("E3"))
    end)

    it("a Protection absorb prompt between victims loses no later victim and no push", function()
        card_unit("P", "player1", { 0, 1, 0 }, PUMMELER)
        card_unit("E1", "player2", { 2.3, 1, 0 }, RAIDER)
        card_unit("E3", "player2", { 0, 1, -2.5 }, RAIDER)
        card_unit("G", "player2", { 3.8, 1, 1.6 }, SHIELDMAGE) -- nearby E1, not nearby P
        assert.is_false(Movement.is_nearby("P", "G"), "fixture: G is not a victim")
        assert.is_true(Movement.is_nearby("E1", "G"), "fixture: G guards E1")
        activate_door("P")
        tremor_by_seat({ "E1" })
        assert.are.equal("damage_absorb", pending_type(), chat())
        assert.are.equal("player2", State.pending_decision.player_key)
        State.resolve_decision({ absorb = true })
        assert.are.equal("action_choose_action", pending_type(), chat())
        assert.are.equal(12, hp("E1"), "absorbed")
        assert.is_true(hp("G") < 12, "G took it")
        assert.are.equal(10, hp("E3"), "the later victim was still hit")
        local x1 = xz("E1")
        local _, z3 = xz("E3")
        assert.is_true(near(x1, 4.3), "E1 pushed: " .. x1)
        assert.is_true(near(z3, -4.5), "E3 pushed: " .. z3)
    end)

    it("a reload at the order prompt: the activation goes on (class B), the menu is raised", function()
        local store = {}
        local n = 0
        local function deep(v)
            if type(v) ~= "table" then
                return v
            end
            local out = {}
            for k, x in pairs(v) do
                out[k] = deep(x)
            end
            return out
        end
        _G.JSON.encode = function(v)
            n = n + 1
            local key = "S202JSON#" .. n
            store[key] = deep(v)
            return key
        end
        _G.JSON.decode = function(s)
            return store[s] ~= nil and deep(store[s]) or nil
        end
        card_unit("P", "player1", { 0, 1, 0 }, PUMMELER)
        card_unit("E1", "player2", { 2.3, 1, 0 }, RAIDER)
        card_unit("E3", "player2", { 0, 1, -2.5 }, RAIDER)
        activate_door("P")
        State.resolve_decision({ action = "skill", skill_name = "Tremor" })
        assert.is_true(is_order_prompt())
        assert.are.equal("B", Flow.CLASS.action_select_spell_target)
        local saved = onSave()
        Actions._saved_activation = nil
        Phases._move_continuation = nil
        Phases._action_mode = nil
        SpellsSwift.clear_open_reaction()
        Combat._roll_waiters = {}
        Spells._activation_effects = {}
        Flow._record = nil
        Events.restore(PRISTINE_EVENTS)
        EffectRegistry.reset()
        State._on_pending_decision = nil
        State.init()
        onLoad(saved)
        State._on_pending_decision = nil
        assert.are.equal("action_choose_action", pending_type(), chat())
        assert.are.equal("P", State.current_activation.unit_id)
        assert.are.equal(1, ap(), "the AP stays spent")
        -- fix round (F6): the reload notice names Tremor's damage order, never "spell cast"
        local c = chat()
        assert.truthy(c:find("Tremor damage order was abandoned", 1, true), c)
        assert.is_nil(c:lower():find("spell", 1, true), c)
    end)
end)

-- ===========================================================================
describe("S202 T3b -- the Pummeler defeated during its own Tremor's damage", function()
    it("a victim's Death Throes defeats the Pummeler: the surviving victim is still pushed", function()
        card_unit("P", "player1", { 0, 1, 0 }, PUMMELER, { health = 2 })
        card_unit("K", "player2", { 2.3, 1, 0 }, "Cursehost Boar", { health = 2 }) -- Death Throes 3
        card_unit("E1", "player2", { 0, 1, -2.5 }, RAIDER)
        activate_door("P")
        tremor_by_seat({ "K" })
        assert.is_nil(State.units.K, "K defeated by Tremor: " .. chat())
        assert.is_nil(State.units.P, "P defeated by K's Death Throes: " .. chat())
        assert.is_true(hp("E1") < 12, chat())
        local _, z1 = xz("E1")
        assert.is_true(near(z1, -4.5), "E1 still pushed 2 inches: " .. z1 .. "\n" .. chat())
    end)
end)

-- ===========================================================================
describe("S202 T6 -- Tremor through a granted AP action (a 1 AP ability with no target)", function()
    it("offered on the granted prompt and resolved there: the damage, the order pick and the pushes", function()
        card_unit("P", "player1", { 0, 1, 0 }, PUMMELER)
        card_unit("E1", "player2", { 2.3, 1, 0 }, RAIDER)
        card_unit("E3", "player2", { 0, 1, -2.5 }, RAIDER)
        card_unit("G", "player1", { -12, 1, 0 }, RAIDER) -- the activation that holds the grant
        activate_door("G")
        local entry = { unit_id = "P", action = "ap_action", ap_budget = 1 }
        State.current_activation.granted_actions = State.current_activation.granted_actions or {}
        table.insert(State.current_activation.granted_actions, entry)
        local continued = 0
        Phases._run_granted_ap_action(entry, function()
            continued = continued + 1
        end)
        local d = State.pending_decision
        assert.are.equal("action_granted_ap_choose", d and d.type, chat())
        local names = {}
        for _, s in ipairs(d.context.available_skills or {}) do
            names[#names + 1] = s.skill_name
        end
        assert.are.same({ "Tremor" }, names)
        State.resolve_decision({ action = "skill", skill_name = "Tremor" })
        assert.is_true(is_order_prompt(), tostring(pending_type()) .. "\n" .. chat())
        State.resolve_decision({ target_id = "E1" })
        assert.are.equal(10, hp("E1"), chat())
        assert.are.equal(10, hp("E3"), chat())
        local x1 = xz("E1")
        assert.is_true(near(x1, 4.3), "E1 pushed: " .. x1)
        assert.are.equal(1, continued, "the grant closed after its one action")
    end)
end)

-- ===========================================================================
describe("S202 T5 -- what the seats read at the order prompt (fix round F6)", function()
    local function order_prompt_up()
        card_unit("P", "player1", { 0, 1, 0 }, PUMMELER)
        card_unit("E1", "player2", { 2.3, 1, 0 }, RAIDER)
        card_unit("E3", "player2", { 0, 1, -2.5 }, RAIDER)
        activate_door("P")
        State.resolve_decision({ action = "skill", skill_name = "Tremor" })
        assert.is_true(is_order_prompt(), tostring(pending_type()))
    end

    it("the HUD line names Tremor and no spell", function()
        order_prompt_up()
        local text
        local real = _G.UI.setAttribute
        _G.UI.setAttribute = function(id, attr, val)
            if id == "enginePromptText" and attr == "text" then
                text = val
            end
        end
        local ok, err = pcall(UI_Decision._show_action_select_spell_target, State.pending_decision)
        _G.UI.setAttribute = real
        assert(ok, err)
        text = tostring(text)
        assert.truthy(text:find("Tremor — choose the next unit to damage", 1, true), text)
        assert.is_nil(text:lower():find("spell", 1, true), text)
        assert.is_nil(text:lower():find("cast", 1, true), text)
        assert.is_nil(text:find(PUMMELER, 1, true), "the prompt names the ability, not the card: " .. text)
    end)

    it("the other seat's waiting line says the Pummeler is activating", function()
        order_prompt_up()
        local w = tostring(UI_Decision.waiting_text("player1"))
        assert.truthy(w:find("is activating " .. PUMMELER, 1, true), w)
        assert.is_nil(w:lower():find("spell", 1, true), w)
    end)

    it("the game log names Tremor and the Pummeler, never a spell or a cast", function()
        GameLog.register()
        GameLog.reset()
        order_prompt_up()
        State.resolve_decision({ target_id = "E3" })
        local log = GameLog.text()
        assert.truthy(log:find(PUMMELER .. " uses Tremor", 1, true), log)
        assert.truthy(log:find("(Tremor) from " .. PUMMELER, 1, true), log)
        assert.is_nil(log:lower():find("spell", 1, true), log)
        assert.is_nil(log:lower():find("cast", 1, true), log)
    end)
end)
