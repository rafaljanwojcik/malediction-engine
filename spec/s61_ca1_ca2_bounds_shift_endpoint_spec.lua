-- S61 / audit CA-1 + CA-2: the battlefield edge is a tall obstacle for a
-- move, a shift, a charge landing and a reinforcement; a shift may not END
-- on a model.
--
-- WHAT WAS WRONG (CA-1). game_rules.md §9.1: "Anything outside the
-- battlefield is a tall obstacle." Config.BATTLEFIELD_BOUNDS (±15) was read by
-- the round-1 deploy door, the husk placement rule, the generic spell
-- position slot and the forced-move centre clamp -- and by NONE of
-- Movement.validate_move, validate_shift, validate_charge_destination or
-- validate_reinforcement. A unit could move, shift or charge so that its base
-- hung off the mat, and a round-2+ reinforcement dropped 2" over the edge
-- beside an edge anchor deployed off-board (the rim rule was the whole test).
--
-- WHAT WAS WRONG (CA-2). validate_shift tested speed, the terrain-only shift
-- line (has_shift_los skips units and husks on purpose -- §6.5 lets a shift
-- squeeze) and the base-vs-region at the destination. Nothing tested the
-- destination against MODELS, so validate_shift(uid, enemy.position) answered
-- {valid=true}. Live, the door's Bridge.clamp_to_no_overlap stopped deep
-- stacks before the predicate; headless and for a bot the predicate lied.
--
-- WHAT THIS PINS.
--   A. Movement.base_in_bounds / clamp_base_to_bounds: the strict full-base
--      test (NaN reads outside) and the deploy-door envelope (an overhang up
--      to the autocorrect tolerance is pulled in; a deeper one is left for
--      the predicate to refuse).
--   V. The four predicates refuse a destination whose base is not fully on
--      the battlefield -- walkers and flyers alike; the edge is a TALL
--      obstacle, and §15's flyer "never ends on" anything. Trample Through's
--      two layers (filter and resolver) agree with them.
--   S. validate_shift refuses a destination on a unit or a husk; a
--      base-touching stop and a line ACROSS a unit stay legal (S-8).
--   D. The three doors pull a small overhang in (one cyan line each), refuse
--      a deep one through the predicate, and the charge commits its pull
--      only after the landing predicate accepts.
--   F. Source fences so none of it can quietly grow back.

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
require("test_harness")
require("main")

local PRISTINE_EVENTS = Events.snapshot()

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
    if ResolutionStack and ResolutionStack.reset then
        ResolutionStack.reset()
    end
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    Combat._die_override = 20
    Combat._die_override_persist = true
    Phases._action_mode = nil
    Phases._move_continuation = nil
    Actions._saved_activation = nil
    Phases.reset_reprompt_bounds()
    Bridge._base_radius_cache = {}
    State.current_phase = "action"
    State.initiative = "player1"
    State.active_player = "player1"
    State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
end

before_each(function()
    _tts_mock.snapshot()
    reset_all()
end)

after_each(function()
    Combat._die_override = nil
    Combat._die_override_persist = false
    _tts_mock.restore()
end)

local SOLDIER = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 20 }
local FLYING = { { name = "Flying", level = 1 } }
local R = 0.75
local MAX = Config.BATTLEFIELD_BOUNDS.max_x -- 15
local MIN = Config.BATTLEFIELD_BOUNDS.min_z -- -15
local OFF = "destination off the battlefield"

---@param id string
---@param owner string
---@param pos table
---@param opts table|nil
local function unit(id, owner, pos, opts)
    opts = opts or {}
    State.add_test_unit({
        unit_id = id,
        card_name = opts.card_name or id,
        owner = owner,
        position = pos,
        guid = opts.guid or ("standee_" .. id),
        max_health = opts.max_health or 20,
        health = opts.health or 20,
        stats = opts.stats or SOLDIER,
        skills = opts.skills or {},
        base_radius = opts.base_radius,
        deployed_this_round = opts.deployed_this_round,
    })
    EffectRegistry.register_unit_skills(id)
    return id
end

---Every guid measures `radius`.
local function stub_bridge_radius(radius)
    Bridge.get_base_radius = function()
        return radius
    end
end

---A square terrain piece centred at (cx, cz) with half-width h; `kind` makes
---it an obstacle region (tall / short).
---@param opts table { guid, card_name, center = {cx, cz}, half, kind }
local function register_square_terrain(opts)
    local cx, cz = opts.center[1], opts.center[2]
    local h = opts.half or 1.0
    local poly = { { cx - h, cz - h }, { cx + h, cz - h }, { cx + h, cz + h }, { cx - h, cz + h } }
    local fp = Geometry.make_footprint({ poly }, { cx, cz }, 0)
    local regions = nil
    if opts.kind then
        regions = { { kind = opts.kind, polygon = poly } }
    end
    Terrain.register_terrain({
        guid = opts.guid or "tt",
        card_name = opts.card_name or "Test Terrain",
        position = { cx, 0, cz },
        footprint = fp,
        regions = regions,
        skills = {},
    })
    return State.terrain_pieces[#State.terrain_pieces]
end

local function open_activation(id)
    local res = Actions.begin_activation(id)
    assert.is_true(res and res.valid or false, "fixture: the activation must open: " .. tostring(res and res.reason))
end

local function capture_prints()
    local lines = {}
    _G.printToAll = function(msg)
        table.insert(lines, tostring(msg))
    end
    return lines
end

local function count_lines(lines, needle)
    local n = 0
    for _, l in ipairs(lines) do
        if string.find(l, needle, 1, true) then
            n = n + 1
        end
    end
    return n
end

local function count_attacks()
    local spy = { calls = 0 }
    local orig = Actions.perform_attack
    Actions.perform_attack = function(a, t, kind, cb, opts)
        spy.calls = spy.calls + 1
        return orig(a, t, kind, cb, opts)
    end
    return spy
end

-- =========================================================================
-- A. The two primitives
-- =========================================================================

describe("S61 CA-1 A: base_in_bounds and clamp_base_to_bounds", function()
    it("A1. a base fully inside reads inside with zero overhang", function()
        local inside, over = Movement.base_in_bounds({ 0, 1, 0 }, R)
        assert.is_true(inside)
        assert.are.equal(0, over)
    end)

    it("A2. a base straddling the east edge reads outside, overhang = the excess in inches", function()
        local inside, over = Movement.base_in_bounds({ MAX - 0.5, 1, 0 }, R)
        assert.is_false(inside)
        assert.is_near(0.25, over, 0.0001)
    end)

    it("A3. a NaN coordinate reads OUTSIDE, never inside", function()
        local inside = Movement.base_in_bounds({ 0 / 0, 1, 0 }, R)
        assert.is_false(inside)
        local keyed = Movement.base_in_bounds({ x = 0, y = 1, z = 0 / 0 }, R)
        assert.is_false(keyed)
    end)

    it("A4. an overhang within the tolerance is pulled to exactly edge - radius", function()
        local pulled, was = Movement.clamp_base_to_bounds({ MAX - 0.5, 1, 2 }, R, 0.5)
        assert.is_true(was)
        assert.is_near(MAX - R, pulled[1], 0.0001)
        assert.are.equal(1, pulled[2])
        assert.are.equal(2, pulled[3])
    end)

    it("A5. an overhang beyond the tolerance is left UNCHANGED (the predicate refuses it)", function()
        local same, was = Movement.clamp_base_to_bounds({ MAX + 0.3, 1, 2 }, R, 0.5)
        assert.is_false(was)
        assert.is_near(MAX + 0.3, same[1], 0.0001)
        assert.are.equal(2, same[3])
    end)

    it("A6. a corner overhang is pulled on both axes", function()
        local pulled, was = Movement.clamp_base_to_bounds({ MAX - 0.5, 1, MIN + 0.4 }, R, 0.5)
        assert.is_true(was)
        assert.is_near(MAX - R, pulled[1], 0.0001)
        assert.is_near(MIN + R, pulled[3], 0.0001)
    end)

    it("A7. a base already inside is returned as is, not clamped", function()
        local same, was = Movement.clamp_base_to_bounds({ 3, 1, -4 }, R, 0.5)
        assert.is_false(was)
        assert.are.same({ 3, 1, -4 }, same)
    end)
end)

-- =========================================================================
-- V. The predicates
-- =========================================================================

describe("S61 CA-1 V: every destination predicate treats the edge as a tall obstacle", function()
    it("V1. validate_move refuses a walker whose base would overhang the edge", function()
        unit("A", "player1", { MAX - 2, 1, 0 })
        stub_bridge_radius(R)
        local res = Movement.validate_move("A", { MAX - 0.5, 1, 0 })
        assert.is_false(res.valid)
        assert.are.equal(OFF, res.reason)
    end)

    it("V2. validate_move refuses a FLYER the same way (§15: pass over, never end on)", function()
        unit("A", "player1", { MAX - 2, 1, 0 }, { skills = FLYING })
        stub_bridge_radius(R)
        assert.is_true(Movement.is_flying("A"), "fixture")
        local res = Movement.validate_move("A", { MAX - 0.5, 1, 0 })
        assert.is_false(res.valid)
        assert.are.equal(OFF, res.reason)
    end)

    it("V3. a base exactly on the edge (centre at edge - radius) is still valid", function()
        unit("A", "player1", { MAX - 2, 1, 0 })
        stub_bridge_radius(R)
        local res = Movement.validate_move("A", { MAX - R, 1, 0 })
        assert.is_true(res.valid, res.reason)
    end)

    it("V4. validate_shift refuses an off-board destination", function()
        unit("A", "player1", { MAX - 2, 1, 0 })
        stub_bridge_radius(R)
        local res = Movement.validate_shift("A", { MAX - 0.5, 1, 0 })
        assert.is_false(res.valid)
        assert.are.equal(OFF, res.reason)
    end)

    it("V5. validate_charge_destination refuses an off-board landing (clause 0), an inside one passes", function()
        -- S128 amendment (owner call 2026-11-15; RB p12 Charge Example 2: no
        -- landing off the traced LoS trajectory): the charger stands straight
        -- above T so the edge landing is on a line to T's base, not a flank.
        unit("A", "player1", { MAX - 0.8, 1, 5 })
        unit("T", "player2", { MAX - 0.8, 1, 0 })
        stub_bridge_radius(R)
        local off = Movement.validate_charge_destination("A", "T", { MAX - 0.5, 1, 2.2 })
        assert.is_false(off.valid)
        assert.are.equal(OFF, off.reason)
        assert.is_nil(off.blocker)
        local inside = Movement.validate_charge_destination("A", "T", { MAX - 0.8, 1, 2.2 })
        assert.is_true(inside.valid, inside.reason)
    end)

    it("V6. validate_reinforcement refuses a point whose base is off the board, anchor or no anchor", function()
        unit("anchor", "player1", { MAX - R, 1, 5 }, { deployed_this_round = false })
        stub_bridge_radius(R)
        -- Rim to the anchor 0.47" (inside the 1" band); the base hangs 0.5" over.
        local res = Movement.validate_reinforcement({ MAX - 0.25, 1, 6.9 }, "player1", R)
        assert.is_false(res.valid)
        assert.are.equal("standee base not fully on the battlefield", res.reason)
    end)

    it("V7. the same reinforcement pulled onto the board beside its anchor is valid", function()
        unit("anchor", "player1", { MAX - R, 1, 5 }, { deployed_this_round = false })
        stub_bridge_radius(R)
        local res = Movement.validate_reinforcement({ MAX - R, 1, 7.0 }, "player1", R)
        assert.is_true(res.valid, res.reason)
    end)

    it(
        "V8. Trample Through: the filter refuses an off-board ally destination and the resolver leaves it unmoved",
        function()
            unit("tt", "player1", { MAX - 2, 1, 0 })
            stub_bridge_radius(R)
            local def = Spells.DEFINITIONS["Trample Through"]
            local pf = def.target_slots[2].position_filter
            local off = { MAX - 0.5, 1, 0 }
            local ok, reason = pf(off, { "tt" }, { { "tt" } }, "player1", nil)
            assert.is_false(ok and true or false)
            assert.is_truthy(
                type(reason) == "string" and reason:find("off the battlefield", 1, true),
                "the reason names the edge: " .. tostring(reason)
            )
            Spells._resolvers["trample_through"](def, { "tt", off }, "player1", function() end)
            assert.are.same({ MAX - 2, 1, 0 }, State.units.tt.position, "filter-refuse implies resolver no-op")
            -- Control: the same shift stopping with its base on the edge is accepted by both layers.
            local on = { MAX - R, 1, 0 }
            assert.is_true(pf(on, { "tt" }, { { "tt" } }, "player1", nil) and true or false)
            Spells._resolvers["trample_through"](def, { "tt", on }, "player1", function() end)
            assert.are.same(on, State.units.tt.position, "filter-accept implies resolver-effect")
        end
    )
end)

-- =========================================================================
-- S. CA-2: a shift may not END on a model
-- =========================================================================

describe("S61 CA-2 S: validate_shift's destination vs models", function()
    it("S1. a shift onto an enemy's centre is refused, naming the unit", function()
        unit("A", "player1", { 0, 1, 0 })
        unit("B", "player2", { 3, 1, 0 })
        stub_bridge_radius(R)
        local res = Movement.validate_shift("A", { 3, 1, 0 })
        assert.is_false(res.valid)
        assert.are.equal("destination overlaps B", res.reason)
    end)

    it("S2. a shift onto a husk is refused", function()
        unit("A", "player1", { 0, 1, 0 })
        State.husks["h1"] = { guid = "husk_guid_1", position = { 3, 1, 0 }, active = true }
        stub_bridge_radius(R)
        local res = Movement.validate_shift("A", { 3, 1, 0 })
        assert.is_false(res.valid)
        assert.is_truthy(
            type(res.reason) == "string" and res.reason:find("destination overlaps", 1, true),
            tostring(res.reason)
        )
    end)

    it("S3. a base-touching stop beside an enemy is valid (rim-to-rim 0)", function()
        unit("A", "player1", { 0, 1, 0 })
        unit("B", "player2", { 3, 1, 0 })
        stub_bridge_radius(R)
        local res = Movement.validate_shift("A", { 3, 1, 1.5 })
        assert.is_true(res.valid, res.reason)
    end)

    it("S4. a shift LINE across an enemy to a clear point stays valid (S-8, §6.5's squeeze)", function()
        unit("A", "player1", { 0, 1, 0 })
        unit("B", "player2", { 2, 1, 0 })
        stub_bridge_radius(R)
        local res = Movement.validate_shift("A", { 4, 1, 0 })
        assert.is_true(res.valid, res.reason)
    end)
end)

-- =========================================================================
-- D. The doors
-- =========================================================================

describe("S61 CA-1 D: the doors pull a small overhang in and refuse a deep one", function()
    local function edge_unit(opts)
        unit("A", "player1", { MAX - 2, 1, 0 }, opts)
        stub_bridge_radius(R)
        open_activation("A")
        return State.current_activation.ap, capture_prints()
    end

    it("D1. move: an overhang within tolerance is pulled onto the board, one cyan line, AP spent", function()
        local ap, lines = edge_unit()
        Phases._action_move("A", { MAX - 0.5, 1, 0 })
        assert.are.equal(1, count_lines(lines, "Move pulled onto the battlefield"), table.concat(lines, "\n"))
        assert.are.equal(0, count_lines(lines, "Invalid move"), table.concat(lines, "\n"))
        assert.is_near(MAX - R, State.units.A.position[1], 0.0001)
        assert.are.equal(ap - Config.AP_COST_MOVE, State.current_activation and State.current_activation.ap or -1)
    end)

    it("D2. move: a deep overhang is refused by the predicate, unit unmoved, AP intact", function()
        local ap, lines = edge_unit()
        Phases._action_move("A", { MAX + 0.3, 1, 0 })
        assert.are.equal(1, count_lines(lines, "Invalid move: " .. OFF), table.concat(lines, "\n"))
        assert.are.equal(0, count_lines(lines, "pulled onto the battlefield"))
        assert.are.equal(MAX - 2, State.units.A.position[1])
        assert.are.equal(ap, State.current_activation.ap)
    end)

    it("D3. shift: an overhang within tolerance is pulled onto the board", function()
        local ap, lines = edge_unit()
        Phases._action_shift("A", { MAX - 0.5, 1, 0 })
        assert.are.equal(1, count_lines(lines, "Shift pulled onto the battlefield"), table.concat(lines, "\n"))
        assert.are.equal(0, count_lines(lines, "Invalid shift"), table.concat(lines, "\n"))
        assert.is_near(MAX - R, State.units.A.position[1], 0.0001)
        assert.are.equal(ap - Config.AP_COST_SHIFT, State.current_activation and State.current_activation.ap or -1)
    end)

    it("D4. shift: a deep overhang is refused, unit unmoved, AP intact", function()
        local ap, lines = edge_unit()
        Phases._action_shift("A", { MAX + 0.3, 1, 0 })
        assert.are.equal(1, count_lines(lines, "Invalid shift: " .. OFF), table.concat(lines, "\n"))
        assert.are.equal(MAX - 2, State.units.A.position[1])
        assert.are.equal(ap, State.current_activation.ap)
    end)

    local function charge_fixture()
        -- S128 amendment (owner call 2026-11-15; RB p12 Charge Example 2: no
        -- landing off the traced LoS trajectory): the charger stands straight
        -- above T so the edge landing is on a line to T's base, not a flank.
        unit("A", "player1", { MAX - 0.8, 1, 5 })
        unit("T", "player2", { MAX - 0.8, 1, 0 })
        stub_bridge_radius(R)
        open_activation("A")
        return State.current_activation.ap, capture_prints(), count_attacks()
    end

    it("D5. charge: a landing overhanging within tolerance is pulled in, the line printed, the attack lands", function()
        local ap, lines, attacks = charge_fixture()
        Phases._action_charge_execute("A", "T", { MAX - 0.5, 1, 2.2 })
        assert.are.equal(1, count_lines(lines, "Charge pulled onto the battlefield"), table.concat(lines, "\n"))
        assert.are.equal(0, count_lines(lines, "Invalid charge"), table.concat(lines, "\n"))
        assert.are.equal(1, attacks.calls)
        assert.is_near(MAX - R, State.units.A.position[1], 0.0001)
        assert.are.equal(ap - Config.AP_COST_SHIFT, State.current_activation and State.current_activation.ap or -1)
    end)

    it("D6. charge: a deep overhang is refused, charger unmoved, no attack, no AP", function()
        local ap, lines, attacks = charge_fixture()
        Phases._action_charge_execute("A", "T", { MAX + 0.3, 1, 2.0 })
        assert.are.equal(1, count_lines(lines, "Invalid charge: " .. OFF), table.concat(lines, "\n"))
        assert.are.equal(0, attacks.calls)
        assert.is_near(MAX - 0.8, State.units.A.position[1], 0.0001)
        assert.are.equal(ap, State.current_activation.ap)
    end)

    it(
        "D7. charge: the pull is COMMITTED only after the landing predicate accepts -- a refused point prints no pull",
        function()
            -- A tall block over x [13, 15], z [2, 4]: the pulled point (14.25, 2.2)
            -- still has its base inside it, so clause 1 refuses the landing.
            register_square_terrain({
                guid = "block",
                card_name = "Edge Block",
                center = { MAX - 1, 3 },
                kind = "tall",
            })
            local ap, lines, attacks = charge_fixture()
            -- S128: the block would screen T from the fixture's charger above T;
            -- clause 1 (judged before the trajectory clause) is under test, so
            -- the charger stands at (10, 0) as before S128.
            State.units.A.position = { 10, 1, 0 }
            Phases._action_charge_execute("A", "T", { MAX - 0.5, 1, 2.2 })
            assert.are.equal(
                1,
                count_lines(lines, "Invalid charge: destination overlaps obstacle Edge Block"),
                table.concat(lines, "\n")
            )
            assert.are.equal(0, count_lines(lines, "pulled onto the battlefield"), table.concat(lines, "\n"))
            assert.are.equal(0, attacks.calls)
            assert.are.equal(10, State.units.A.position[1])
            assert.are.equal(ap, State.current_activation.ap)
        end
    )

    it("D8. a granted run (max_inches) through _apply_move_clamps gets the same pull", function()
        unit("A", "player1", { MAX - 2, 1, 0 })
        stub_bridge_radius(R)
        local lines = capture_prints()
        local dest = Phases._apply_move_clamps("A", { MAX - 0.5, 1, 0 }, 3)
        assert.is_not_nil(dest)
        assert.is_near(MAX - R, dest[1], 0.0001)
        assert.are.equal(1, count_lines(lines, "Move pulled onto the battlefield"), table.concat(lines, "\n"))
    end)
end)

-- =========================================================================
-- F. Fences
-- =========================================================================

describe("S61 F: the clauses cannot quietly grow back", function()
    local function must_read(path)
        local fh = io.open(path, "r")
        assert.is_not_nil(fh, "could not read " .. path)
        local src = fh:read("*a")
        fh:close()
        return src
    end

    local function is_comment_line(line)
        return line:find("^%s*%-%-") ~= nil
    end

    ---The code lines of one top-level `function <module>.<name>` body.
    local function function_lines(src, module, name)
        local lines = {}
        local inside = false
        local head = "^function " .. module .. "%." .. name:gsub("%p", "%%%0") .. "%("
        for line in (src .. "\n"):gmatch("(.-)\n") do
            if line:find(head) then
                inside = true
            elseif inside and line:find("^end") then
                break
            elseif inside and not is_comment_line(line) then
                table.insert(lines, line)
            end
        end
        assert.is_true(#lines > 5, "could not find " .. module .. "." .. name)
        return lines
    end

    local function contains(lines, needle)
        for _, line in ipairs(lines) do
            if line:find(needle, 1, true) then
                return true
            end
        end
        return false
    end

    it("F1. each of the four destination predicates reads base_in_bounds", function()
        local src = must_read("lua/movement.lua")
        for _, name in ipairs({
            "validate_move",
            "validate_shift",
            "validate_charge_destination",
            "validate_reinforcement",
        }) do
            assert.is_true(contains(function_lines(src, "Movement", name), "base_in_bounds"), name)
        end
    end)

    it("F2. validate_shift reads position_blocked_by_model", function()
        local src = must_read("lua/movement.lua")
        assert.is_true(contains(function_lines(src, "Movement", "validate_shift"), "position_blocked_by_model"))
    end)

    it("F3. the three doors call clamp_base_to_bounds", function()
        local src = must_read("lua/phases.lua")
        -- S77 B1: the charge door's landing checks moved into the shared
        -- Phases._charge_landing (the drag charge and the reactive charge both
        -- call it), so the charge door is read there.
        -- S151: the shift door's clamps moved into the shared Phases._shift_run
        -- (the active shift and the granted shift both call it).
        for _, name in ipairs({ "_apply_move_clamps", "_shift_run", "_charge_landing" }) do
            assert.is_true(contains(function_lines(src, "Phases", name), "clamp_base_to_bounds"), name)
        end
    end)

    it("F4. Trample Through's two layers and Answer the Call's point predicate read the clauses", function()
        local src = must_read("lua/effects/spells.lua")
        local n_bounds, n_model = 0, 0
        for line in (src .. "\n"):gmatch("(.-)\n") do
            if not is_comment_line(line) then
                if line:find("base_in_bounds", 1, true) then
                    n_bounds = n_bounds + 1
                end
                if line:find("position_blocked_by_model", 1, true) then
                    n_model = n_model + 1
                end
            end
        end
        assert.is_true(n_bounds >= 3, "Trample filter + resolver + Answer the Call: " .. n_bounds)
        assert.is_true(n_model >= 2, "Trample filter + resolver: " .. n_model)
    end)
end)

-- =========================================================================
-- R. The review round (S61): reach after the pull, the shift twins, NaN,
--    the uncovered sides, the UI reinforcement pull
-- =========================================================================

describe("S61 R: the review round's findings", function()
    it("R1. base_in_bounds pins every side: west, south and north overhangs read outside", function()
        local inside = Movement.base_in_bounds({ -MAX + 0.5, 1, 0 }, R)
        assert.is_false(inside, "west")
        inside = Movement.base_in_bounds({ 0, 1, MIN + 0.5 }, R)
        assert.is_false(inside, "south")
        inside = Movement.base_in_bounds({ 0, 1, -MIN - 0.5 }, R)
        assert.is_false(inside, "north")
    end)

    it("R2. clamp_base_to_bounds leaves a DEEP west overhang unchanged and pulls a small one", function()
        local same, was = Movement.clamp_base_to_bounds({ -MAX - 0.3, 1, 2 }, R, 0.5)
        assert.is_false(was)
        assert.is_near(-MAX - 0.3, same[1], 0.0001)
        local pulled, was2 = Movement.clamp_base_to_bounds({ -MAX + 0.5, 1, 2 }, R, 0.5)
        assert.is_true(was2)
        assert.is_near(-MAX + R, pulled[1], 0.0001)
    end)

    it("R3. clamp_base_to_bounds never reports a pull on a NaN coordinate (array or keyed)", function()
        local same, was = Movement.clamp_base_to_bounds({ 0 / 0, 1, 3 }, R, 0.5)
        assert.is_false(was)
        assert.is_true(same[1] ~= same[1], "the point comes back untouched")
        local keyed, was2 = Movement.clamp_base_to_bounds({ x = 3, y = 1, z = 0 / 0 }, R, 0.5)
        assert.is_false(was2)
        assert.is_true(keyed.z ~= keyed.z)
    end)

    it("R4. a keyed position is pulled and comes back in the array shape", function()
        local pulled, was = Movement.clamp_base_to_bounds({ x = MAX - 0.5, y = 1, z = 2 }, R, 0.5)
        assert.is_true(was)
        assert.is_near(MAX - R, pulled[1], 0.0001)
        assert.are.equal(2, pulled[3])
    end)

    it(
        "R5. a NaN destination is refused as 'not a position' by validate_shift and validate_charge_destination",
        function()
            unit("A", "player1", { 0, 1, 0 })
            unit("T", "player2", { 5, 1, 0 })
            stub_bridge_radius(R)
            local s = Movement.validate_shift("A", { 0 / 0, 1, 0 })
            assert.is_false(s.valid)
            assert.are.equal("not a position", s.reason)
            local c = Movement.validate_charge_destination("A", "T", { 3, 1, 0 / 0 })
            assert.is_false(c.valid)
            assert.are.equal("not a position", c.reason)
        end
    )

    it(
        "R6. validate_reinforcement refuses an off-board point even with NO eligible anchor, by the bounds reason",
        function()
            stub_bridge_radius(R)
            local res = Movement.validate_reinforcement({ MAX - 0.25, 1, 6.9 }, "player1", R)
            assert.is_false(res.valid)
            assert.are.equal("standee base not fully on the battlefield", res.reason)
        end
    )

    it(
        "R7. Trample Through: the filter refuses a destination ON a unit and ON a husk; the resolver changes nothing",
        function()
            unit("tt", "player1", { 0, 1, 0 })
            unit("E", "player2", { 3, 1, 0 })
            State.husks["h1"] = { guid = "husk_guid_1", position = { 0, 1, 3 }, active = true }
            stub_bridge_radius(R)
            local def = Spells.DEFINITIONS["Trample Through"]
            local pf = def.target_slots[2].position_filter
            local ok, reason = pf({ 3, 1, 0 }, { "tt" }, { { "tt" } }, "player1", nil)
            assert.is_false(ok and true or false)
            assert.is_truthy(
                type(reason) == "string" and reason:find("another model", 1, true),
                "the reason names the endpoint clause: " .. tostring(reason)
            )
            local ok2 = pf({ 0, 1, 3 }, { "tt" }, { { "tt" } }, "player1", nil)
            assert.is_false(ok2 and true or false, "a husk at the destination")
            Spells._resolvers["trample_through"](def, { "tt", { 3, 1, 0 } }, "player1", function() end)
            assert.are.same({ 0, 1, 0 }, State.units.tt.position, "filter-refuse implies resolver no-op")
            assert.are.equal(20, State.units.E.health, "nothing was trampled")
        end
    )

    it("R8. Answer the Call's point predicate refuses a point whose base is off the board", function()
        unit("al", "player1", { MAX - R, 1, 0 })
        stub_bridge_radius(R)
        local ok, why = Spells._answer_the_call_point_ok("al", { MAX, 1, 1.5 })
        assert.is_false(ok and true or false)
        assert.is_truthy(type(why) == "string" and why:find("battlefield", 1, true), tostring(why))
        local ok2, why2 = Spells._answer_the_call_point_ok("al", { MAX - R, 1, 1.6 })
        assert.is_true(ok2 and true or false, tostring(why2))
    end)

    it(
        "R9. charge through the drag handler: a pull that takes the charger out of melee reach is refused before AP",
        function()
            -- A big charger beside a small target on the same edge: the pull to
            -- edge - 1.5 moves the charger AWAY from the target.
            -- S128 amendment (RB p12 Charge Example 2, no flank landing): the
            -- charger stands on the line from T's centre through the drop, so
            -- the raw drop and the pulled point stay on the traced trajectory.
            unit("A", "player1", { 13.45, 1, 6.4 }, { base_radius = 1.5 })
            unit("T", "player2", { MAX - R, 1, 0 })
            stub_bridge_radius(R)
            open_activation("A")
            local ap = State.current_activation.ap
            local lines = capture_prints()
            local attacks = count_attacks()
            -- Raw rim to T 0.975 (a candidate); overhang 0.35 -> pulled to x = 13.5, rim 1.037.
            Phases._action_charge_drag("A", { MAX - 1.15, 1, 3.2 })
            assert.are.equal(
                1,
                count_lines(lines, "Invalid charge: the landing is out of melee reach"),
                table.concat(lines, "\n")
            )
            assert.are.equal(0, count_lines(lines, "Charge attack failed"), table.concat(lines, "\n"))
            assert.are.equal(0, count_lines(lines, "pulled onto the battlefield"))
            assert.are.equal(0, attacks.calls)
            assert.are.equal(13.45, State.units.A.position[1], "the charger did not move")
            assert.are.equal(ap, State.current_activation.ap, "no AP spent")
        end
    )

    it("R10. charge through the drag handler: a pull that lengthens the run past 2xSPD is refused before AP", function()
        -- The charger's ORIGIN overhangs the edge (a forced move left it
        -- there): the pull moves the landing away from the origin.
        unit(
            "A",
            "player1",
            { MAX + 0.4, 1, 0 },
            { stats = { acc = 0, pow = "2/1", rng = 0, spd = 3, def = 3, hp = 20 } }
        )
        -- S128 amendment (RB p12 Charge Example 2, no flank landing): T sits on
        -- the line from the origin through the pulled point, 1.79" beyond it.
        unit("T", "player2", { 13.909, 1, 7.687 })
        stub_bridge_radius(R)
        open_activation("A")
        local ap = State.current_activation.ap
        local lines = capture_prints()
        local attacks = count_attacks()
        -- T is 7.30" from the origin (rim 5.80 <= 2xSPD 6). Drop (14.5, 5.93):
        -- 5.997" from the origin, rim to T 0.29; pulled to (14.25, 5.93) it is
        -- 6.04" from the origin with T still in reach (rim 0.08).
        Phases._action_charge_drag("A", { MAX - 0.5, 1, 5.93 })
        assert.are.equal(1, count_lines(lines, "Invalid charge: the landing exceeds 2xSPD"), table.concat(lines, "\n"))
        assert.are.equal(0, attacks.calls)
        assert.is_near(MAX + 0.4, State.units.A.position[1], 0.0001, "the charger did not move")
        assert.are.equal(ap, State.current_activation.ap, "no AP spent")
    end)

    it("R11. the charge door never snaps the standee to a pulled point the predicate then refuses", function()
        register_square_terrain({
            guid = "block",
            card_name = "Edge Block",
            center = { MAX - 1, 3 },
            kind = "tall",
        })
        unit("A", "player1", { 10, 1, 0 })
        unit("T", "player2", { MAX - 0.8, 1, 0 })
        stub_bridge_radius(R)
        open_activation("A")
        local snaps = {}
        local orig = Phases._snap_standee_to
        Phases._snap_standee_to = function(standee, pos)
            table.insert(snaps, pos)
            return orig(standee, pos)
        end
        capture_prints()
        Phases._action_charge_execute("A", "T", { MAX - 0.5, 1, 2.2 })
        Phases._snap_standee_to = orig
        for _, pos in ipairs(snaps) do
            local x = pos[1] or pos.x
            assert.is_true(x <= 10.0001, "snapped to the pulled point before the refusal: x=" .. tostring(x))
        end
        assert.is_true(#snaps >= 1, "the snap-back to the origin happened")
    end)

    it(
        "R12. UI place-confirm in round 2+: a reinforcement overhanging within tolerance is pulled onto the board",
        function()
            State.round = 2
            State.current_phase = "deploy"
            unit("anchor", "player1", { 8.4, 1, MAX - R }, { deployed_this_round = false })
            stub_bridge_radius(R)
            local standee = _tts_mock.make_object({ guid = "standee-r12" })
            standee.getPosition = function()
                return { x = 10, y = 1, z = MAX - 0.5 } -- overhang 0.25"
            end
            local captured = nil
            State.set_pending_decision({
                type = "deploy_place",
                player_key = "player1",
                context = {},
                callback = function(choice)
                    captured = choice
                end,
            })
            local lines = capture_prints()
            UI_Decision.show_place_confirm("player1", 1, "Unit", standee)
            UI_Decision.resolve_place_confirm("confirm")
            assert.is_not_nil(captured, "the placement was forwarded: " .. table.concat(lines, "\n"))
            assert.is_near(MAX - R, captured.position[3], 0.0001, "pulled to edge - radius")
            assert.are.equal(1, count_lines(lines, "Placement pulled onto the battlefield"), table.concat(lines, "\n"))
        end
    )
end)

-- =========================================================================
-- Rv. The verifier round (S61): the pull reads the REAL radius at every
--     door, a short shift is legal, the round-1 placement is not pulled
-- =========================================================================

describe("S61 Rv: the verifier's cover gaps", function()
    -- Every earlier door example stubbed the Bridge radius at 0.75, the
    -- headless default -- a door pulling with the WRONG radius source was
    -- invisible (verifier X18-X20). A 1.5" base dropped 0.25" over the edge
    -- must be pulled to edge - 1.5, not edge - 0.75 (which still overhangs
    -- by 0.75 and bounces).
    local BIG = 1.5

    it("Rv1. the move door pulls by the unit's OWN radius", function()
        unit("A", "player1", { MAX - 3, 1, 0 }, { base_radius = BIG })
        stub_bridge_radius(R)
        open_activation("A")
        local ap = State.current_activation.ap
        local lines = capture_prints()
        Phases._action_move("A", { MAX - 1.25, 1, 0 })
        assert.are.equal(1, count_lines(lines, "Move pulled onto the battlefield"), table.concat(lines, "\n"))
        assert.are.equal(0, count_lines(lines, "Invalid move"), table.concat(lines, "\n"))
        assert.is_near(MAX - BIG, State.units.A.position[1], 0.0001)
        assert.are.equal(ap - Config.AP_COST_MOVE, State.current_activation and State.current_activation.ap or -1)
    end)

    it("Rv2. the shift door pulls by the unit's OWN radius", function()
        unit("A", "player1", { MAX - 3, 1, 0 }, { base_radius = BIG })
        stub_bridge_radius(R)
        open_activation("A")
        local lines = capture_prints()
        Phases._action_shift("A", { MAX - 1.25, 1, 0 })
        assert.are.equal(1, count_lines(lines, "Shift pulled onto the battlefield"), table.concat(lines, "\n"))
        assert.are.equal(0, count_lines(lines, "Invalid shift"), table.concat(lines, "\n"))
        assert.is_near(MAX - BIG, State.units.A.position[1], 0.0001)
    end)

    it("Rv3. the UI round-2 pull reads the STAGED standee's radius, not another guid's", function()
        State.round = 2
        State.current_phase = "deploy"
        unit("anchor", "player1", { 8.0, 1, MAX - 1.0 }, { deployed_this_round = false })
        Bridge.get_base_radius = function(guid)
            if guid == "standee-rv3" then
                return 1.0
            end
            return R
        end
        local standee = _tts_mock.make_object({ guid = "standee-rv3" })
        standee.getPosition = function()
            return { x = 10, y = 1, z = MAX - 0.75 } -- a 1.0" base: overhang 0.25"
        end
        local captured = nil
        State.set_pending_decision({
            type = "deploy_place",
            player_key = "player1",
            context = {},
            callback = function(choice)
                captured = choice
            end,
        })
        local lines = capture_prints()
        UI_Decision.show_place_confirm("player1", 1, "Unit", standee)
        UI_Decision.resolve_place_confirm("confirm")
        assert.is_not_nil(captured, "the placement was forwarded: " .. table.concat(lines, "\n"))
        assert.is_near(MAX - 1.0, captured.position[3], 0.0001, "pulled to edge - the standee's 1.0 radius")
    end)

    it("Rv4. a shift shorter than one base diameter on open ground is legal (the mover excludes itself)", function()
        unit("A", "player1", { 0, 1, 0 })
        stub_bridge_radius(R)
        local res = Movement.validate_shift("A", { 0.5, 1, 0 })
        assert.is_true(res.valid, res.reason)
    end)

    it("Rv5. the round-1 place-confirm is NOT pulled by the reinforcement arm (the zone clamp owns round 1)", function()
        State.round = 1
        State.current_phase = "deploy"
        stub_bridge_radius(R)
        local standee = _tts_mock.make_object({ guid = "standee-rv5" })
        standee.getPosition = function()
            return { x = 10, y = 1, z = MAX - 0.5 }
        end
        local captured = nil
        State.set_pending_decision({
            type = "deploy_place",
            player_key = "player1",
            context = {},
            callback = function(choice)
                captured = choice
            end,
        })
        local lines = capture_prints()
        UI_Decision.show_place_confirm("player1", 1, "Unit", standee)
        UI_Decision.resolve_place_confirm("confirm")
        assert.are.equal(0, count_lines(lines, "Placement pulled onto the battlefield"), table.concat(lines, "\n"))
        assert.is_nil(captured, "no zone chosen: the round-1 door refuses, it does not forward")
        assert.are.equal(1, count_lines(lines, "Cannot place Unit"), table.concat(lines, "\n"))
    end)
end)
