-- S172 (agent bridge round 18c item 8, review16a U1, game v41 R11): a Frenzied unit offered a charge at a landing
-- off the straight centre line (the agent menu's "charge E10 (flank landing)", one the charge door accepts) moved
-- first and ended with 1 AP. The compulsion test (Movement.can_charge_any) tried only the straight-in landing
-- (Movement.charge_door_landing), while the door accepts any on-trajectory landing.
--
-- The texts:
--   SKILL_DB Frenzied: "This unit must be activated before allies you own without Frenzied. During its activation,
--   if this unit is not engaged, it must charge an enemy if able."
--   July 2026 FAQ, FRENZIED (docs/reference/faq_july2026.md): "Q: If a unit with Frenzied is able to charge during
--   its activation, can I play Channels before charging? A: Yes." / "Follow-up Question: If a unit with Frenzied is
--   able to charge during its activation, can that unit perform a free action from an ability (such as Dash) before
--   charging? A: No"
--
-- Fix: ONE predicate for "a charge is possible", Movement.charge_door_landing_any (the straight-in landing, else a
-- point round the target that the landing predicate -- clause 3b keeps it on the traced trajectory, RB p12 -- and the
-- door accept). can_charge_any, a compelled bot's charges and the agent bridge's charge rows read it.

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
local PP = Bot._PP
local H = Bot._H

local R = 0.75
local LEVELS = { "easy", "normal", "hard" }

local saved = {}
local said = {}

local function stub(tbl, key, fn)
    table.insert(saved, { tbl = tbl, key = key, val = tbl[key] })
    tbl[key] = fn
end

local function card_unit(id, owner, card_name, x, z, opts)
    opts = opts or {}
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
        health = opts.health or stats.hp,
        exhausted = opts.exhausted or false,
        base_radius = R,
    })
    State.units[id].rank = card.rank
    EffectRegistry.register_unit_skills(id)
    return id
end

local function activate(uid)
    local owner = State.units[uid].owner
    State.activation_order = {
        last_player = (owner == "player1") and "player2" or "player1",
        player1_done = false,
        player2_done = false,
    }
    State.active_player = owner
    Engagement.update()
    local r = Actions.begin_activation(uid)
    assert(r and r.valid, "activation refused: " .. tostring(r and r.reason))
end

local function low_wall(guid, x0, z0, x1, z1)
    local poly = { { x0, z0 }, { x1, z0 }, { x1, z1 }, { x0, z1 } }
    Terrain.register_terrain({
        guid = guid,
        card_name = "S129 Wall " .. guid,
        position = { (x0 + x1) / 2, 0, (z0 + z1) / 2 },
        footprint = Geometry.make_footprint({ poly }, { (x0 + x1) / 2, (z0 + z1) / 2 }, 0),
        regions = { { kind = "short", polygon = poly } },
        skills = {},
    })
end

local function charges(uid)
    local out = {}
    for _, a in ipairs(Bot.legal_actions(uid, { moves = false })) do
        if a.kind == "charge" then
            table.insert(out, a)
        end
    end
    return out
end

before_each(function()
    _tts_mock.snapshot()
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
    Phases._action_mode = nil
    State.current_phase = "action"
    State.round = 3
    State.initiative = "player1"
    State.active_player = "player1"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    State.husks = {}
    Bot.stop()
    Bot.eval_reset()
    Bot._levels = {}
    Bot.TUNE_OFF = {}
    PP.reset_game_state()
    H.reset()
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
    UI_Decision.hide()
end)

after_each(function()
    for i = #saved, 1, -1 do
        saved[i].tbl[saved[i].key] = saved[i].val
    end
    saved = {}
    Bot.stop()
    Bot._running = false
    Bot._levels = {}
    Bot.TUNE_OFF = {}
    Bot._barter_found = nil
    H.reset()
    PP.reset_game_state()
    State.bot_players = {}
    State.pending_decision = nil
    _tts_mock.restore()
end)

-- the straight-in contact landing sits on a low wall; a landing beside it, still on a line from the charger to the
-- target's base, is free (found by a grid over wall placements; 0.75" bases, s129's stub)
local function flank_only_board()
    card_unit("c", "player1", "Paxos Gorehorn", 0, 0)
    card_unit("tg", "player2", "Knight of Astaris", 8, 0)
    low_wall("W", 6.2, 0.2, 6.4, 0.4)
end

describe("S172 Frenzied is compelled by any landing the charge door accepts", function()
    it("FF1. the fixture: no straight-in landing, a door-accepted landing beside it", function()
        flank_only_board()
        Engagement.update()
        assert.truthy(EffectRegistry.has_skill("c", "Frenzied"), "fixture: Frenzied")
        assert.is_nil(Movement.charge_door_landing("c", "tg"))
        local dest, flank = Movement.charge_door_landing_any("c", "tg")
        assert.is_table(dest)
        assert.is_true(flank)
        assert.is_true(Phases._charge_landing("c", "tg", dest).valid)
        assert.is_true(Movement.validate_charge_destination("c", "tg", dest).valid)
    end)

    for _, level in ipairs(LEVELS) do
        it(
            "FF2. compelled: a move and End are refused, the charge is offered at that landing (" .. level .. ")",
            function()
                flank_only_board()
                Bot.set_level("player1", level)
                activate("c")
                assert.is_true(Movement.can_charge_any("c"))
                assert.is_true(State.current_activation.frenzied_must_charge)
                assert.is_true(Actions.frenzied_charge_required("c"))
                assert.is_true(Bot.frenzied("c"))
                local why, kind = Phases.action_gate_refusal("c", "move")
                assert.are.equal("frenzied", kind, tostring(why))
                local r = Actions.end_activation()
                assert.is_false(r.valid)
                H.reset()
                local list = charges("c")
                assert.are.equal(1, #list)
                assert.are.equal("tg", list[1].target_id)
                assert.is_true(Phases._charge_landing("c", "tg", list[1].destination).valid)
            end
        )
    end

    it("FF3. no landing at all (the S129 FZ1 wall): free, End accepted", function()
        card_unit("c", "player1", "Paxos Gorehorn", 0, 0)
        card_unit("tg", "player2", "Knight of Astaris", 8, 0)
        low_wall("W", 6.0, -0.3, 6.6, 0.3)
        -- S248 (owner call 2026-12-15, the rulebook's test: the BASE stays on a
        -- traced line, Movement.charge_base_on_traced_line): with W alone the
        -- landings up to ~90 degrees round tg keep the base on a line and are
        -- legal; the S129 FZ1 board now carries two more low walls filling
        -- that room either side of the lane (see s129 FZ1).
        low_wall("P1", 4.9, 0.8, 7.15, 2.3)
        low_wall("P2", 4.9, -2.3, 7.15, -0.8)
        activate("c")
        assert.is_true(Movement.validate_charge("c", "tg").valid, "fixture: declarable")
        assert.is_nil(Movement.charge_door_landing_any("c", "tg"))
        assert.is_false(Movement.can_charge_any("c"))
        assert.is_false(Actions.frenzied_charge_required("c"))
        local r = Actions.end_activation()
        assert.is_true(r == nil or r.valid ~= false, tostring(r and r.reason))
    end)

    it("FF4. the agent bridge's charge row and the compulsion read the same landing", function()
        flank_only_board()
        activate("c")
        dofile("lua/agent_view.lua")
        local AV = AgentView
        local dest, flank = AV.charge_landing("c", "tg")
        local d2 = Movement.charge_door_landing_any("c", "tg")
        assert.is_true(flank)
        assert.are.same(d2, dest)
        rawset(_G, "AgentView", nil)
    end)
end)

-- S255 (2026-12-16): the reactive charges (Sentinel, Unleash) and a granted charge with no destination tried only
-- the straight-in landing (Movement.charge_landing_point), so a model or terrain on the direct line refused a charge
-- the ordinary charge makes round the side. They read the same set now (Movement.charge_door_landing_any).
describe("S255 reactive and granted charges take a landing beside a blocked centre line", function()
    local runs

    before_each(function()
        flank_only_board()
        Engagement.update()
        runs = {}
        stub(Phases, "_charge_run", function(uid, target_id, dest)
            runs[#runs + 1] = { uid = uid, target_id = target_id, dest = dest }
        end)
    end)

    it("RC1. the fixture has no straight-in landing", function()
        assert.is_nil(Movement.charge_landing_point("c", "tg"))
    end)

    it("RC2. reactive_charge_able says yes", function()
        assert.is_true(Phases.reactive_charge_able("c", "tg"))
    end)

    it("RC3. reactive_charge_targets lists the target with a landing the door accepts", function()
        local list = Phases.reactive_charge_targets("c")
        assert.are.equal(1, #list)
        assert.are.equal("tg", list[1].target_id)
        assert.is_true(Phases._charge_landing("c", "tg", list[1].dest).valid)
    end)

    it("RC4. reactive_charge runs the charge to that landing", function()
        local result
        Phases.reactive_charge("c", "tg", function(r)
            result = r
        end, { label = "Sentinel" })
        assert.is_nil(result, "refused: " .. tostring(result and result.reason))
        assert.are.equal(1, #runs)
        assert.are.equal("tg", runs[1].target_id)
        local want = Movement.charge_door_landing_any("c", "tg")
        assert.is_true(Movement.to_inches(Movement.distance(runs[1].dest, want)) < 0.5)
    end)

    it("RC5. a granted charge with no destination runs too", function()
        local result
        local refunded = false
        Actions._granted_charge("c", "tg", nil, function()
            refunded = true
        end, function(r)
            result = r
        end)
        assert.is_false(refunded, "refused: " .. tostring(result and result.reason))
        assert.are.equal(1, #runs)
    end)

    it("RC6. with no landing anywhere both still refuse", function()
        stub(Movement, "charge_door_landing_any", function()
            return nil, nil, "no landing"
        end)
        assert.is_false(Phases.reactive_charge_able("c", "tg"))
        assert.are.equal(0, #Phases.reactive_charge_targets("c"))
        local result
        Phases.reactive_charge("c", "tg", function(r)
            result = r
        end)
        assert.is_false(result.valid)
        assert.are.equal(0, #runs)
    end)
end)

-- S255: the landing search round the target runs a finer second pass (48 directions; contact, half reach, just
-- inside reach) only when the first accepts nothing. Measured on 3,601 random valid charges: charges left with no
-- landing 72 -> 46, of which a 72-direction grid still finds one for 3 (was 23).
describe("S255 the finer second pass of the landing search", function()
    it("FP1. it runs only after the first pass found nothing, and its landing is a flank landing", function()
        flank_only_board()
        Engagement.update()
        local passes = {}
        stub(Movement, "_charge_ring_landing", function(_, _, _, dirs, cap)
            passes[#passes + 1] = { dirs = dirs, cap = cap }
            if dirs == Movement.CHARGE_RING_FINE_DIRS then
                return { 1, 1, 1 }
            end
            return nil
        end)
        local dest, flank = Movement.charge_door_landing_any("c", "tg")
        assert.are.same({ 1, 1, 1 }, dest)
        assert.is_true(flank)
        assert.are.equal(2, #passes)
        assert.is_nil(passes[1].dirs)
        assert.are.equal(Movement.CHARGE_RING_FINE_CAP, passes[2].cap)
    end)

    it("FP2. a landing from the first pass ends the search", function()
        flank_only_board()
        Engagement.update()
        local passes = 0
        stub(Movement, "_charge_ring_landing", function()
            passes = passes + 1
            return { 2, 1, 2 }
        end)
        assert.are.same({ 2, 1, 2 }, (Movement.charge_door_landing_any("c", "tg")))
        assert.are.equal(1, passes)
    end)

    it("FP3. the fine candidates: 48 directions a gap, and the cap bounds the predicate calls", function()
        card_unit("c", "player1", "Paxos Gorehorn", 0, 0)
        card_unit("tg", "player2", "Knight of Astaris", 4, 0)
        Engagement.update()
        local gaps = Movement._charge_ring_fine_gaps("c")
        assert.are.equal(3, #gaps)
        local cands = Movement._charge_ring_candidates("c", "tg", gaps, Movement.CHARGE_RING_FINE_DIRS)
        assert.are.equal(3 * 48, #cands, "fixture: every point within 2xSPD")
        local calls = 0
        stub(Movement, "validate_charge_destination", function()
            calls = calls + 1
            return { valid = false, reason = "spec" }
        end)
        assert.is_nil(Movement._charge_ring_landing("c", "tg", gaps, Movement.CHARGE_RING_FINE_DIRS, 5))
        assert.are.equal(5, calls)
    end)
end)
