-- S92 (Stage 3 milestone 5, owner ruling 1): a charge whose LANDING has no
-- line of effect to its target is refused like every other illegal landing.
-- Movement.validate_charge_destination gained clause 5 (LoE from the landing
-- to ANY point of the target's base, the two standees excluded -- the trace
-- the charge's melee attack makes in Combat.validate_attack_geometry), and
-- everything that composes the predicate inherits it: the drag charge's door
-- (Phases._charge_landing), Frenzied's "if able" (Movement.can_charge_any ->
-- Actions.frenzied_charge_required / end_activation), the reactive charges
-- (Sentinel / Unleash through Movement.charge_landing_point) and the bot.
--
-- Board (the S91 review's repro, real CARD_DB units): a thin TALL wall in the
-- last inch before the target (x 6.9..7.15", |z| <= 0.55"), the target 8" off.
-- The melee-reach stop at x 5.5 is clear of the wall and in reach, but every
-- line from it to the target's base crosses the wall.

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

local RAIDER = "Boneclaw Raider" -- SPD 6, no Frenzied
local GOREHORN = "Paxos Gorehorn" -- SPD 8, Frenzied 1
local SENTRIES = "Gilded Sentries" -- Sentinel 1, SPD 5

local WALL_POLY = { { 6.9, -0.55 }, { 7.15, -0.55 }, { 7.15, 0.55 }, { 6.9, 0.55 } }
local STOP = { 5.5, 1, 0 } -- rim gap to t: 8 - 5.5 - 0.75 - 0.75 = 1.0 (melee reach)

local saved = {}
local said = {}

local function stub(tbl, key, fn)
    table.insert(saved, { tbl = tbl, key = key, val = tbl[key] })
    tbl[key] = fn
end

local function card_unit(id, owner, pos, card_name)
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
        health = stats.hp,
    })
    EffectRegistry.register_unit_skills(id)
    return id
end

local function wall()
    Terrain.register_terrain({
        guid = "wall",
        card_name = "Wall",
        position = { 7.0, 0, 0 },
        footprint = Geometry.make_footprint({ WALL_POLY }, { 7.0, 0 }, 0),
        regions = { { kind = "tall", polygon = WALL_POLY } },
        skills = {},
    })
end

---S248: two LOW walls (movement obstacles, transparent to sight) either side of
---the straight lane, x 4.9..7.15, |z| 0.8..2.3. The landing rule is now the
---rulebook's (the charger's BASE stays on a traced line:
---Movement.charge_base_on_traced_line), so behind the tall wall alone the
---charger may land ~10 degrees off the lane, its base still on the clear line
---past the wall's edge to t's rim, with line of effect round the wall -- a legal
---charge. These pens fill that room: every landing in melee reach that keeps
---the base on a line now overlaps a wall or (the straight-in stop) has no line
---of effect, so "only a no-LoE charge" is again the board's truth.
local function pens()
    for i, z in ipairs({ 1, -1 }) do
        local z0, z1 = math.min(0.8 * z, 2.3 * z), math.max(0.8 * z, 2.3 * z)
        local poly = { { 4.9, z0 }, { 7.15, z0 }, { 7.15, z1 }, { 4.9, z1 } }
        Terrain.register_terrain({
            guid = "pen" .. i,
            card_name = "Pen " .. i,
            position = { 6.025, 0, (z0 + z1) / 2 },
            footprint = Geometry.make_footprint({ poly }, { 6.025, (z0 + z1) / 2 }, 0),
            regions = { { kind = "short", polygon = poly } },
            skills = {},
        })
    end
end

---@param opts table|nil { charger = card, no_wall = bool, owner_active = bool, pens = bool }
local function board(opts)
    opts = opts or {}
    Bridge._base_radius_cache = {}
    stub(Bridge, "get_base_radius", function()
        return 0.75
    end)
    card_unit("c", "player1", { 0, 1, 0 }, opts.charger or RAIDER)
    card_unit("t", "player2", { 8, 1, 0 }, RAIDER)
    if not opts.no_wall then
        wall()
    end
    if opts.pens then
        pens()
    end
    Engagement.update()
end

---S248: no landing within melee reach of t is legal (a sweep of the charge
---door, Phases._charge_landing, every 5 degrees x 0.1" round t), so "not able"
---is the board's truth and not a gap in Movement.can_charge_any's search.
local function assert_no_landing()
    for step = 0, 10 do
        for deg = 0, 355, 5 do
            local a, r = math.rad(deg), 1.501 + step * 0.0999
            local p = { 8 + math.cos(a) * r, 1, math.sin(a) * r }
            assert.is_false(
                Phases._charge_landing("c", "t", p).valid,
                ("a legal landing at %.2f, %.2f"):format(p[1], p[3])
            )
        end
    end
end

local function activate(uid)
    local owner = State.units[uid].owner
    State.initiative = owner
    State.active_player = owner
    State.activation_order = {
        last_player = (owner == "player1") and "player2" or "player1",
        player1_done = false,
        player2_done = false,
    }
    Engagement.update()
    local r = Actions.begin_activation(uid)
    assert(r and r.valid, "activation refused: " .. tostring(r and r.reason))
end

local function lines_with(needle)
    local n = 0
    for _, l in ipairs(said) do
        if string.find(l, needle, 1, true) then
            n = n + 1
        end
    end
    return n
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
    State.round = 2
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    State.husks = {}
    Bot.stop()
    UI_Decision.hide()
    Combat._die_override = nil
    Combat._die_override_persist = false
    Bot.eval_reset()
    Bot._levels = {}
    said = {}
    stub(_G, "printToAll", function(msg)
        table.insert(said, tostring(msg))
    end)
    stub(Bridge, "show_attack_target_buttons", function() end)
    stub(Bridge, "clear_unit_buttons", function() end)
end)

after_each(function()
    for i = #saved, 1, -1 do
        saved[i].tbl[saved[i].key] = saved[i].val
    end
    saved = {}
    Bot.stop()
    Bot._running = false
    Bot._levels = {}
    State.bot_players = {}
    State.pending_decision = nil
    Combat._die_override = nil
    Combat._die_override_persist = false
    _tts_mock.restore()
end)

-- =========================================================================
describe("S92 L -- clause 5 of Movement.validate_charge_destination", function()
    it("L1. a landing with no LoE to the target's base is refused, naming the target", function()
        board()
        -- fixture: the declaration validates and the landing fails ONLY on LoE
        assert.is_true(Movement.validate_charge("c", "t").valid, "fixture: the charge itself validates")
        assert.is_false(
            Movement.has_loe_to_base(STOP, State.units.t.position, 0.75, {}).clear,
            "fixture: no LoE from the stop"
        )
        local res = Movement.validate_charge_destination("c", "t", STOP)
        assert.is_false(res.valid)
        assert.are.equal("no line of effect to Boneclaw Raider from the landing", res.reason)
        assert.are.equal("t", res.blocker)
    end)

    it("L2. the same landing without the wall is legal (the clause is the LoE, nothing else)", function()
        board({ no_wall = true })
        assert.is_true(Movement.validate_charge_destination("c", "t", STOP).valid)
    end)

    it("L3. clause 5 is LAST: a landing that is also in an obstacle keeps the obstacle reason", function()
        board()
        -- the base at x 6.3 (rim to 7.05) overlaps the wall itself
        local res = Movement.validate_charge_destination("c", "t", { 6.3, 1, 0 })
        assert.is_false(res.valid)
        assert.is_truthy(res.reason:find("destination overlaps obstacle", 1, true), res.reason)
    end)

    it("L4. the trace: from the landing, to the target's position, its OWN radius, the two guids excluded", function()
        board({ no_wall = true })
        State.units.t.base_radius = 1.1 -- not the 0.75 default: a wrong radius SOURCE shows
        State.units.c.guid = "g_c"
        State.units.t.guid = "g_t"
        local land = { 5.2, 1, 0.1 }
        local seen = nil
        local real = Movement.has_loe_to_base
        stub(Movement, "has_loe_to_base", function(o, tp, r, ex)
            seen = { o = o, tp = tp, r = r, ex = ex }
            return real(o, tp, r, ex)
        end)
        Movement.validate_charge_destination("c", "t", land)
        assert.is_table(seen, "clause 5 traced")
        assert.are.equal(land, seen.o, "from the landing")
        assert.are.equal(State.units.t.position, seen.tp)
        assert.are.equal(1.1, seen.r)
        assert.are.same({ "g_c", "g_t" }, seen.ex)
    end)

    it("L5. no target id: the clause has nothing to trace to and does not refuse", function()
        board()
        assert.is_true(Movement.validate_charge_destination("c", nil, STOP).valid)
    end)
end)

-- =========================================================================
describe("S92 D -- the drag charge's refusal arm", function()
    it("D1. a drop at the no-LoE stop: refused, no AP, not a charge, snapped back, re-prompted", function()
        board()
        activate("c")
        local ap_before = State.current_activation.ap
        local snaps = {}
        stub(Phases, "_snap_standee_to", function(_standee, pos)
            table.insert(snaps, pos)
        end)
        local prompts = 0
        local real_prompt = Phases._prompt_action
        stub(Phases, "_prompt_action", function(o)
            prompts = prompts + 1
            return real_prompt(o)
        end)
        State.units.c.guid = "g_c"
        stub(_G, "getObjectFromGUID", function(g)
            if g == "g_c" then
                return {
                    getGUID = function()
                        return g
                    end,
                    setPositionSmooth = function() end,
                    setPosition = function() end,
                    getPosition = function()
                        return { x = 0, y = 1, z = 0 }
                    end,
                }
            end
            return nil
        end)
        stub(Bridge, "clamp_to_no_overlap", function(d)
            return d, false
        end)
        Phases._action_charge_drag("c", { 5.5, 1, 0 })
        assert.are.equal(
            1,
            lines_with("Invalid charge: no line of effect to Boneclaw Raider from the landing"),
            table.concat(said, "\n")
        )
        assert.are.equal(0, lines_with("must land adjacent"), "never the misleading adjacency line")
        assert.is_not_nil(State.current_activation, "the activation is still open")
        assert.are.equal(ap_before, State.current_activation.ap, "no AP spent")
        assert.is_not_true(State.current_activation.charged_this_activation)
        assert.is_not_true(State.current_activation.is_charging)
        assert.are.equal(0, State.units.c.position[1], "the logical position did not move")
        assert.are.equal(1, #snaps, "the standee snapped back once")
        assert.are.equal(State.units.c.position, snaps[1])
        assert.is_true(prompts >= 1, "the menu is re-raised")
    end)

    it("D2. the same drop with no wall goes through (2 AP spent, charger moved)", function()
        board({ no_wall = true })
        activate("c")
        stub(Bridge, "clamp_to_no_overlap", function(d)
            return d, false
        end)
        Combat._die_override = 1
        Phases._action_charge_drag("c", { 5.5, 1, 0 })
        assert.are.equal(0, lines_with("Invalid charge"), table.concat(said, "\n"))
        assert.is_near(5.5, State.units.c.position[1], 1e-6)
    end)
end)

-- =========================================================================
-- Fix round m3: the human multi-candidate pick. The drop at the stop (5.5, 0)
-- is adjacent to BOTH t (behind the x~7 wall) and u2 at (5.5, -2) (rim 0.5).
-- A second thin wall at z -0.95 (x 4.5..6.5) can cut u2 off too; it stays
-- clear of the charger's swept base (|z| <= 0.75) and of the declaration LoS.
local WALL2_POLY = { { 4.5, -1.0 }, { 6.5, -1.0 }, { 6.5, -0.9 }, { 4.5, -0.9 } }

local function wall2()
    Terrain.register_terrain({
        guid = "wall2",
        card_name = "Wall 2",
        position = { 5.5, 0, -0.95 },
        footprint = Geometry.make_footprint({ WALL2_POLY }, { 5.5, -0.95 }, 0),
        regions = { { kind = "tall", polygon = WALL2_POLY } },
        skills = {},
    })
end

local function pick_board(opts)
    opts = opts or {}
    board({ no_wall = opts.no_wall })
    card_unit("u2", "player2", { 5.5, 1, -2 }, RAIDER)
    -- S128 amendment (owner call 2026-11-15; RB p12 Charge Example 2, no flank
    -- landing): the drop (5.5, 0) is a FLANK landing for u2 (off every line from
    -- c to u2's base), which S128 refuses. This block pins the LoE filter of the
    -- multi-candidate pick, not the trajectory clause (spec/s128 item 3), so the
    -- trajectory clause is stubbed open here.
    stub(Movement, "on_charge_trajectory", function()
        return true
    end)
    if opts.wall2 then
        wall2()
    end
    Engagement.update()
    activate("c")
    stub(Bridge, "clamp_to_no_overlap", function(d)
        return d, false
    end)
    Combat._die_override = 1
end

describe("S92 P -- the human multi-candidate pick drops targets refused for LoE", function()
    it("P1. two adjacent targets, t has no LoE: no prompt, u2 is charged directly", function()
        pick_board()
        assert.is_true(Movement.validate_charge("c", "u2").valid, "fixture: u2 declares")
        assert.is_true(Movement.validate_charge_destination("c", "u2", STOP).valid, "fixture: u2's landing is legal")
        Phases._action_charge_drag("c", { 5.5, 1, 0 })
        local pd = State.pending_decision
        assert.is_false(pd ~= nil and pd.type == "action_charge_pick_target", "no pick prompt")
        assert.are.equal(0, lines_with("Invalid charge"), table.concat(said, "\n"))
        assert.is_near(5.5, State.units.c.position[1], 1e-6, "the charge went through")
    end)

    it("P2. both adjacent targets have no LoE: refused with the LoE reason, never 'must land adjacent'", function()
        pick_board({ wall2 = true })
        assert.is_true(Movement.validate_charge("c", "u2").valid, "fixture: u2 declares")
        assert.is_false(Movement.validate_charge_destination("c", "u2", STOP).valid, "fixture: u2 cut off")
        local ap_before = State.current_activation.ap
        Phases._action_charge_drag("c", { 5.5, 1, 0 })
        local pd = State.pending_decision
        assert.is_false(pd ~= nil and pd.type == "action_charge_pick_target", "no pick prompt")
        assert.are.equal(1, lines_with("Invalid charge: no line of effect to"), table.concat(said, "\n"))
        assert.are.equal(0, lines_with("must land adjacent"))
        assert.are.equal(ap_before, State.current_activation.ap, "no AP spent")
        assert.are.equal(0, State.units.c.position[1], "the charger did not move")
    end)

    it("P4. only LoE refusals are filtered: a target refused for another reason keeps its own line", function()
        pick_board()
        local real = Phases._charge_landing
        stub(Phases, "_charge_landing", function(uid, cid, dest)
            if cid == "u2" then
                return { valid = false, reason = "blocked (test)" }
            end
            return real(uid, cid, dest)
        end)
        Phases._action_charge_drag("c", { 5.5, 1, 0 })
        assert.are.equal(1, lines_with("Invalid charge: blocked (test)"), table.concat(said, "\n"))
        assert.are.equal(0, lines_with("no line of effect"))
    end)

    it("P3. both adjacent targets have LoE: the pick prompt still lists both", function()
        pick_board({ no_wall = true })
        Phases._action_charge_drag("c", { 5.5, 1, 0 })
        local pd = State.pending_decision
        assert.is_table(pd)
        assert.are.equal("action_charge_pick_target", pd.type)
        assert.are.same({ "t", "u2" }, pd.context.candidates)
    end)
end)

describe("S92 F -- Frenzied is not compelled into a refused charge", function()
    it("F1. only a no-LoE charge: not able, not compelled, may End", function()
        -- S248: pens -- see pens(); without them a landing ~10 degrees off the
        -- lane is legal under the rulebook's base-on-the-line test.
        board({ charger = GOREHORN, pens = true })
        assert.is_true(EffectRegistry.has_skill("c", "Frenzied") and true, "fixture: Frenzied")
        assert.is_true(Movement.validate_charge("c", "t").valid, "fixture: the charge declares")
        assert_no_landing()
        assert.is_false(Movement.can_charge_any("c"))
        activate("c")
        assert.is_false(State.current_activation.frenzied_must_charge)
        assert.is_false(Actions.frenzied_charge_required("c"))
        local r = Actions.end_activation()
        assert.is_true(r.valid, tostring(r.reason))
    end)

    it("F2. the same unit with LoE IS compelled and may not End (the gate is live)", function()
        board({ charger = GOREHORN, no_wall = true })
        assert.is_true(Movement.can_charge_any("c"))
        activate("c")
        assert.is_true(Actions.frenzied_charge_required("c"))
        assert.is_false(Actions.end_activation().valid)
    end)

    it("F3. the snapshot holds but the wall appears mid-activation: compulsion lifts, End allowed", function()
        -- S248: pens (see F1); the straight lane between them stays open.
        board({ charger = GOREHORN, no_wall = true, pens = true })
        activate("c")
        assert.is_true(State.current_activation.frenzied_must_charge)
        wall()
        assert.is_false(Actions.frenzied_charge_required("c"))
        assert.is_true(Actions.end_activation().valid)
    end)

    it("F4. the within-reach shortcut: already in melee reach behind a wall is not 'able'", function()
        -- The declaration's LoS (validate_charge) traces the same tall
        -- terrain from the same origin, so this holds through it; pinned so a
        -- change to either keeps the zero-length charge LoE-honest.
        board({ charger = GOREHORN, no_wall = true })
        State.units.c.position = { 5.5, 1, 0 }
        wall()
        Engagement.update()
        assert.is_false(Movement.can_charge_any("c"))
    end)
end)

-- =========================================================================
describe("S92 R -- the reactive charges never offer a refused landing", function()
    it("R1. Sentinel / Unleash: the no-LoE stop is never the landing offered", function()
        Bridge._base_radius_cache = {}
        stub(Bridge, "get_base_radius", function()
            return 0.75
        end)
        card_unit("gs", "player2", { 0, 1, 0 }, SENTRIES)
        card_unit("ra", "player1", { 8, 1, 0 }, RAIDER)
        wall()
        Engagement.update()
        assert.is_true(Movement.validate_charge("gs", "ra").valid, "fixture: the charge declares")
        local dest, why = Movement.charge_landing_point("gs", "ra")
        assert.is_nil(dest)
        assert.are.equal("no line of effect to Boneclaw Raider from the landing", why)
        -- AMENDED S255: the reactive charges read the ordinary charge's set
        -- (Movement.charge_door_landing_any), so on this board they follow it:
        -- the stop behind the wall is still never offered, and a landing is
        -- offered only when the door accepts it (line of effect included).
        local any = Movement.charge_door_landing_any("gs", "ra")
        assert.are.equal(Movement.can_charge_any("gs"), any ~= nil, "one set for the ordinary and the reactive charge")
        assert.are.equal(any ~= nil, Phases.reactive_charge_able("gs", "ra"))
        local list = Phases.reactive_charge_targets("gs")
        assert.are.equal(any and 1 or 0, #list)
        for _, row in ipairs(list) do
            assert.is_true(Phases._charge_landing("gs", "ra", row.dest).valid)
            assert.is_true(Movement.validate_charge_destination("gs", "ra", row.dest).valid)
        end
        assert.is_not_nil(any, "fixture: this board has a landing beside the wall")
    end)

    it("R1b. with no door-accepted landing anywhere the reactive charge is not offered", function()
        Bridge._base_radius_cache = {}
        stub(Bridge, "get_base_radius", function()
            return 0.75
        end)
        card_unit("gs", "player2", { 0, 1, 0 }, SENTRIES)
        card_unit("ra", "player1", { 8, 1, 0 }, RAIDER)
        wall()
        Engagement.update()
        stub(Movement, "_charge_ring_landing", function()
            return nil
        end)
        assert.is_false(Phases.reactive_charge_able("gs", "ra"))
        assert.are.equal(0, #Phases.reactive_charge_targets("gs"))
    end)

    it("R2. the same board without the wall offers the reactive charge", function()
        Bridge._base_radius_cache = {}
        stub(Bridge, "get_base_radius", function()
            return 0.75
        end)
        card_unit("gs", "player2", { 0, 1, 0 }, SENTRIES)
        card_unit("ra", "player1", { 8, 1, 0 }, RAIDER)
        Engagement.update()
        assert.is_true(Phases.reactive_charge_able("gs", "ra"))
        assert.are.equal(1, #Phases.reactive_charge_targets("gs"))
    end)
end)

-- =========================================================================
describe("S92 B -- the bot reads the engine's door", function()
    local function charges(uid)
        local out = {}
        for _, a in ipairs(Bot.legal_actions(uid, { moves = false })) do
            if a.kind == "charge" then
                table.insert(out, a)
            end
        end
        return out
    end

    it("B1. a Frenzied bot unit with only a no-LoE charge is offered no charge and may end", function()
        -- S248: pens (see F1), so the only charge is the no-LoE one.
        board({ charger = GOREHORN, pens = true })
        activate("c")
        assert.are.equal(0, #charges("c"))
        assert.is_false(Bot.frenzied("c"))
        local kinds = {}
        for _, a in ipairs(Bot.legal_actions("c", { moves = false })) do
            kinds[a.kind] = true
        end
        assert.is_true(kinds["end"] == true, "End is offered")
    end)

    it("B2. the pick-target fallbacks drop a candidate the engine door refuses on LoE", function()
        board()
        activate("c")
        local d = {
            type = "action_charge_pick_target",
            player_key = "player1",
            context = { unit_id = "c", candidates = { "t" }, destination = STOP },
        }
        Bot._charge_plan = nil
        for _, a in ipairs(Bot.decision_answers(d)) do
            assert.are_not.equal("charge t", a.label)
        end
        Terrain.reset()
        local found = false
        for _, a in ipairs(Bot.decision_answers(d)) do
            if a.label == "charge t" then
                found = true
            end
        end
        assert.is_true(found, "without the wall the fallback offers it")
    end)
end)
