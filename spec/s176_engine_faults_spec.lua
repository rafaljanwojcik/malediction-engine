-- S176: engine faults reported by the pilots of the f/g agent games.
--
-- UR (game f11, player2, R7): Unstoppable Rush on a Bloodfrenzy Berserker whose only charge on E9 was a FLANK landing
--   (the action menu listed "charge E9 (flank landing)") offered no charge: Phases._granted_charge_shift_offer listed
--   only enemies with a STRAIGHT-IN landing (Movement.charge_door_landing), while the charge door and the ordinary
--   menu accept any on-trajectory landing (Movement.charge_door_landing_any, S172). The texts:
--     Unstoppable Rush: "An ally performs an action or uses an ability that costs up to 2AP."
--     game_rules.md 6.7 (owner ruling 2026-11-20): a charge counts as such an action for Unstoppable Rush.
--
-- DR (game f01, player1, R8): the enemy's Divine Retribution attack (3 damage) was fully prevented by the seat's
--   Andravon's Protection and the seat's own Divine Retribution stayed silent: the Divine Retribution attack's damage
--   was tagged `source = "legacy"`, and Divine Retribution reads only attack damage. The texts:
--     Divine Retribution: "Whenever you fully prevent the damage that would be dealt by an enemy attack against an
--     ally you own, that ally may perform an attack against that enemy."
--     Andravon's Protection: "... you may discard a card to prevent up to 3 damage from that source."
--     July 2026 FAQ, ANDRAVON: "Q: Is the attack granted by Divine Retribution a retaliation? A: No." and "... would
--     trigger that unit's respective ability [Counterattack / Riposte]? A: Yes." -- it is an attack.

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
require("test_harness")
require("main")
require("bot")

local PRISTINE_EVENTS = Events.snapshot()
local R = 0.75
local RAIDER = "Boneclaw Raider" -- ACC 2, DEF 12, HP 12, POW 4/2
local KINSHIP = "Disgraced Kinship" -- basic Fallen, spd 6, no Frenzied / Single Minded

local saved = {}
local said = {}

local function stub(tbl, key, fn)
    table.insert(saved, { tbl = tbl, key = key, val = tbl[key] })
    tbl[key] = fn
end

local function reset_all()
    State.init()
    Events.restore(PRISTINE_EVENTS)
    EffectRegistry.reset()
    Engagement.reset()
    Combat.reset()
    Actions.reset()
    for _, m in ipairs({ Templates, Terrain, Spells, SpellsSwift, APSkills, Legacies, ResolutionStack }) do
        if m and m.reset then
            m.reset()
        end
    end
    Bridge._pending_spell_drop = nil
    Phases._move_continuation = nil
    Phases._action_mode = nil
    Phases._reactive_chargers = {}
    Phases.reset_reprompt_bounds()
    Actions._saved_activation = nil
    State.current_phase = "action"
    State.round = 3
    State.initiative = "player1"
    State.active_player = "player1"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    Combat._die_override = nil
    Combat._die_override_persist = false
end

before_each(function()
    _tts_mock.snapshot()
    reset_all()
    said = {}
    Bridge._base_radius_cache = {}
    stub(Bridge, "get_base_radius", function()
        return R
    end)
    stub(_G, "printToAll", function(m)
        table.insert(said, tostring(m))
    end)
    stub(Bridge, "show_attack_target_buttons", function() end)
    stub(Bridge, "clear_unit_buttons", function() end)
end)

after_each(function()
    for i = #saved, 1, -1 do
        saved[i].tbl[saved[i].key] = saved[i].val
    end
    saved = {}
    Combat._die_override = nil
    Combat._die_override_persist = false
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.pending_decision = nil
    State._decision_queue = {}
    State.bot_players = {}
    Terrain.reset()
    Events.restore(PRISTINE_EVENTS)
    _tts_mock.restore()
end)

local function chat()
    return table.concat(said, "\n")
end

local function card_unit(id, owner, x, z, card_name, health)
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
        position = { x, 1, z },
        stats = stats,
        skills = skills,
        max_health = stats.hp,
        health = health or stats.hp,
        base_radius = R,
    })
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
    local res = Actions.begin_activation(uid)
    assert(res and res.valid, "fixture: the activation must open: " .. tostring(res and res.reason))
end

-- s172b's flank-only wall: the straight-in contact landing sits on a low wall; a landing beside it, still on a line
-- from the charger to the target's base, is free (0.75" bases)
local function low_wall(guid, x0, z0, x1, z1)
    local poly = { { x0, z0 }, { x1, z0 }, { x1, z1 }, { x0, z1 } }
    Terrain.register_terrain({
        guid = guid,
        card_name = "S176 Wall " .. guid,
        position = { (x0 + x1) / 2, 0, (z0 + z1) / 2 },
        footprint = Geometry.make_footprint({ poly }, { (x0 + x1) / 2, (z0 + z1) / 2 }, 0),
        regions = { { kind = "short", polygon = poly } },
        skills = {},
    })
end

local function grant_of(uid)
    for _, ga in ipairs(State.current_activation.granted_actions or {}) do
        if ga.unit_id == uid then
            return ga
        end
    end
end

-- The Unstoppable Rush board: Red's active Raider "rc" far away casts it on Red's Disgraced Kinship "c" at the
-- origin; Blue's Raider "tg" stands 8" along x; a low wall blocks the straight-in landing only.
local function rush_flank_board()
    card_unit("rc", "player1", -10, -10, RAIDER)
    card_unit("c", "player1", 0, 0, KINSHIP)
    card_unit("tg", "player2", 8, 0, RAIDER)
    low_wall("W", 6.2, 0.2, 6.4, 0.4)
    activate("rc")
    table.insert(State.players.player1.hand, "Unstoppable Rush")
    State.players.player1.echo = 20
    Spells.play_spell("player1", "Unstoppable Rush", { "c" })
    return grant_of("c")
end

describe("S176 UR -- Unstoppable Rush offers a charge the door accepts at a flank landing", function()
    it("UR0. the fixture: no straight-in landing, a door-accepted flank landing", function()
        rush_flank_board()
        Engagement.update()
        assert.is_nil(Movement.charge_door_landing("c", "tg"))
        local dest, flank = Movement.charge_door_landing_any("c", "tg")
        assert.is_table(dest, chat())
        assert.is_true(flank)
    end)

    it("UR1. the grant's offer lists the flank charge, at a landing the door accepts", function()
        local entry = rush_flank_board()
        assert.is_table(entry, "the grant was made: " .. chat())
        assert.is_true(entry.allow_charge == true)
        Phases._run_granted_ap_action(entry, function() end)
        local d = State.pending_decision
        assert.are.equal("action_granted_ap_choose", d and d.type, chat())
        local listed = nil
        for _, ct in ipairs(d.context.charge_targets or {}) do
            if ct.target_id == "tg" then
                listed = ct
            end
        end
        assert.is_table(listed, "tg is a charge target")
        assert.is_true(Phases._charge_landing("c", "tg", listed.dest).valid)
    end)

    it("UR2. the charge answer is carried out: the ally lands in melee and the grant is used", function()
        local entry = rush_flank_board()
        Combat._die_override = 15
        Combat._die_override_persist = true
        Phases._run_granted_ap_action(entry, function() end)
        State.resolve_decision({ action = "charge", target_id = "tg" })
        local c, t = State.units.c, State.units.tg
        local dx, dz = c.position[1] - t.position[1], c.position[3] - t.position[3]
        local rim = math.sqrt(dx * dx + dz * dz) - 2 * R
        assert.is_true(rim <= (Config.MELEE_RANGE or 1) + 0.01, "in melee reach after the charge: " .. rim)
        assert.is_true(entry.consumed == true or entry.ap_budget == 0, chat())
        assert.is_true(t.health < 12, "the charge attack was made: " .. chat())
    end)
end)

describe("S176 UR (bridge) -- the agent's pre-cast grant note reads the same offer", function()
    it("UR3. AB.grant_use names the flank charge for Unstoppable Rush", function()
        card_unit("rc", "player1", -10, -10, RAIDER)
        card_unit("c", "player1", 0, 0, KINSHIP)
        card_unit("tg", "player2", 8, 0, RAIDER)
        low_wall("W", 6.2, 0.2, 6.4, 0.4)
        activate("rc")
        dofile("lua/agent_view.lua")
        local AB = AgentView
        local w, note = AB.grant_use("c", Spells.DEFINITIONS["Unstoppable Rush"])
        rawset(_G, "AgentView", nil)
        assert.is_nil(w)
        assert.is_truthy(tostring(note):find("a charge", 1, true), tostring(note))
    end)
end)

describe("S176 DR -- a fully prevented Divine Retribution attack triggers the defender's Divine Retribution", function()
    local function board()
        -- both seats hold Divine Retribution; only player1 holds Andravon's Protection (so the chain ends)
        Legacies.register("player1", "Divine Retribution")
        Legacies.register("player1", "Andravon's Protection")
        Legacies.register("player2", "Divine Retribution")
        card_unit("a", "player1", 0, 0, RAIDER)
        card_unit("b", "player2", 1.6, 0, RAIDER)
        State.players.player1.hand = { "Great Shield" }
        local offers = { player1 = 0, player2 = 0 }
        local protects = 0
        State._decision_auto_resolver = function(entry)
            if entry.type == "divine_retribution" then
                offers[entry.player_key] = offers[entry.player_key] + 1
                return { attack = true }
            end
            if entry.type == "andravons_protection" then
                protects = protects + 1
                return { card_name = "Great Shield" }
            end
            return {}
        end
        return offers, function()
            return protects
        end
    end

    it("DR1. the DR attack's damage is attack damage", function()
        board()
        local seen = {}
        Events.on("on_damage_about_to_be_dealt", function(p)
            seen[#seen + 1] = { target = p.target_id, source = p.source }
        end, { source_id = "s176_spy", priority = 1 })
        Combat._die_override = 5 -- 5 + 2 = 7 vs DEF 12: a graze, POW 2
        Combat._die_override_persist = true
        Events.fire(
            "on_damage_prevented",
            { target_id = "b", original_amount = 4, source = "attack", source_unit_id = "a" }
        )
        assert.is_true(#seen >= 1, chat())
        assert.are.equal("a", seen[1].target)
        assert.are.equal("attack", seen[1].source)
    end)

    it("DR2. Andravon's Protection fully prevents the DR graze (2): player1's Divine Retribution is offered", function()
        local offers, protects = board()
        Combat._die_override = 5
        Combat._die_override_persist = true
        -- player1's attack on b was fully prevented: player2's Divine Retribution swings b at a
        Events.fire(
            "on_damage_prevented",
            { target_id = "b", original_amount = 4, source = "attack", source_unit_id = "a" }
        )
        assert.are.equal(1, offers.player2, chat())
        assert.are.equal(1, protects(), "player1 discarded to prevent the 2: " .. chat())
        assert.are.equal(12, State.units.a.health, "fully prevented")
        assert.are.equal(1, offers.player1, "player1's Divine Retribution answered the prevented attack: " .. chat())
        assert.are.equal(12 - 2, State.units.b.health, "a's Divine Retribution graze landed on b")
    end)

    -- the DR attack fires no on_attack_resolved, so Hit and Run ("Whenever this unit defeats an enemy, it may perform a
    -- free move.") must still offer a kill it makes at the removal, as under the old "legacy" tag
    it("DR3. a Hit and Run bearer's Divine Retribution kill still offers its move", function()
        Legacies.register("player2", "Divine Retribution")
        card_unit("s", "player2", 0, 0, "Twinblades Skirmisher")
        card_unit("en", "player1", 1.6, 0, RAIDER, 1)
        assert.truthy(EffectRegistry.has_skill("s", "Hit and Run"), "fixture: Hit and Run")
        local offered = 0
        stub(Templates, "offer_hit_and_run", function(_bid, done)
            offered = offered + 1
            done()
        end)
        State._decision_auto_resolver = function(entry)
            if entry.type == "divine_retribution" then
                return { attack = true }
            end
            return {}
        end
        Combat._die_override = 15
        Combat._die_override_persist = true
        Events.fire(
            "on_damage_prevented",
            { target_id = "s", original_amount = 4, source = "attack", source_unit_id = "en" }
        )
        assert.is_nil(State.units.en, "the DR attack defeated en: " .. chat())
        assert.are.equal(1, offered, chat())
    end)
end)
