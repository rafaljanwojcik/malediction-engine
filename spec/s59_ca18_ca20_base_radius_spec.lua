-- S59 / audit CA-18 + CA-20: ONE base-radius accessor, and a charge that
-- cannot land its base inside a rock.
--
-- WHAT WAS WRONG (CA-18). `Terrain.is_on_terrain` -- the predicate under
-- EVERY terrain skill (Boosting's stat, both Hazardous ticks, Obscuring's
-- origin exemption, Arcane's echo discount via get_terrain_with_skill) --
-- measured a 0.4" base: `unit.base_radius or 0.4`, and `unit.base_radius`
-- had no production writer (State.add_test_unit dropped the key too, so even
-- the one spec that set it was silently reading the default). Live standees
-- read 1.15" (the Priest class) and 1.309" (the Revenant) through
-- Bridge.get_base_radius, which nineteen OTHER sites already consulted with a
-- 0.75" fallback. Two-thirds of a real base's rim was invisible to terrain.
--
-- WHAT WAS WRONG (CA-20). `Phases._action_charge_execute` tested the
-- straight-line swept path and the unit/husk overlap at the landing point,
-- but never the charger's BASE against a tall/short region at the
-- destination -- the clause `validate_move` and `validate_shift` both have.
-- A charge could legally end with its base inside a rock. `can_charge_any`
-- (Frenzied's "if able") mirrored the executor's path test by hand and
-- inherited the gap.
--
-- WHAT THIS PINS.
--   A. `Movement.base_radius_of(entity, headless_default)` is THE accessor:
--      an explicit positive `base_radius` on the entity wins; else, with
--      Bridge loaded, Bridge.get_base_radius(entity.guid) decides -- a zero
--      read is honoured, a nil / non-number / negative read is 0.75", and a
--      nil guid is Bridge's own case (0.75"); without Bridge, or for an
--      unknown entity, `headless_default` (0.75" unless the caller says
--      otherwise). Takes a unit id or an entity table. `State.add_test_unit`
--      keeps an explicit `base_radius`. The husk sweep keeps its own rule for
--      a husk WITHOUT a standee (Placement.HUSK_BASE_RADIUS, 0.4") so it
--      agrees with Bridge.worst_overlap's husk loop.
--   B. `Terrain.is_on_terrain` and `Terrain.can_deploy_on_concealing` measure
--      that radius; the 0.4" literal is gone. Hazardous ticks through the real
--      handler at a position only a real-sized base reaches.
--   C. `Movement.validate_charge_destination(unit_id, target_id, dest)` is
--      ONE predicate for the landing point: the swept path (as before) AND the
--      base-vs-region overlap (new). The executor and `can_charge_any` both
--      call it; the executor refuses BEFORE AP is spent, snaps back, re-prompts.
--   D. A source-scan fence: outside bridge.lua and the accessor itself, no
--      production file calls Bridge.get_base_radius directly, so the inline
--      "(Bridge and Bridge.get_base_radius and ...) or 0.75" idiom cannot
--      grow back with a fourth fallback value.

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
        guid = opts.guid,
        max_health = opts.max_health or 20,
        health = opts.health or 20,
        stats = opts.stats or SOLDIER,
        skills = opts.skills or {},
        base_radius = opts.base_radius,
    })
    EffectRegistry.register_unit_skills(id)
    return id
end

---Stand in for the standee read: every guid measures `radius`, and the
---count makes the stand-in impossible to bypass silently.
---@param radius number
---@return table spy { calls = n }
local function stub_bridge_radius(radius)
    local spy = { calls = 0, guids = {} }
    Bridge.get_base_radius = function(guid)
        spy.calls = spy.calls + 1
        table.insert(spy.guids, guid)
        return radius
    end
    return spy
end

---A square terrain piece centred at (cx, cz) with half-width h; `kind` makes
---it an obstacle region (tall / short), nil leaves it unauthored.
---@param opts table { guid, card_name, center = {cx, cz}, half, kind, skills }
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
        skills = opts.skills or {},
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

---Wrap Phases._prompt_action: count, call through.
local function count_prompts()
    local spy = { calls = 0 }
    local orig = Phases._prompt_action
    Phases._prompt_action = function(opts)
        spy.calls = spy.calls + 1
        return orig(opts)
    end
    return spy
end

---Record every standee snap target (the S50 snap-back shape).
local function capture_snaps()
    local smooth = {}
    local saved_get = getObjectFromGUID
    _G.getObjectFromGUID = function(guid) -- luacheck: ignore 122
        local obj = saved_get(guid)
        if obj then
            obj.setPositionSmooth = function(p)
                smooth[guid] = p
            end
            obj.setPosition = function(p)
                smooth[guid] = p
            end
        end
        return obj
    end
    return smooth
end

-- =========================================================================
-- A. The accessor
-- =========================================================================

describe("S59 CA-18 A: Movement.base_radius_of is THE base-radius read", function()
    it("A1. an explicit base_radius on the unit wins over the standee read", function()
        unit("u", "player1", { 0, 1, 0 }, { base_radius = 1.4 })
        local spy = stub_bridge_radius(1.15)
        assert.is_near(1.4, Movement.base_radius_of("u"), 0.0001)
        assert.are.equal(0, spy.calls, "an explicit override must not consult the standee")
    end)

    it("A2. without an override the standee's measured radius is the answer, by unit id or entity table", function()
        unit("u", "player1", { 0, 1, 0 }, { guid = "standee_u" })
        local spy = stub_bridge_radius(1.15)
        assert.is_near(1.15, Movement.base_radius_of("u"), 0.0001)
        assert.is_near(1.15, Movement.base_radius_of(State.units.u), 0.0001)
        assert.are.equal("standee_u", spy.guids[1], "the read must be keyed by the unit's standee guid")
    end)

    it("A3. a nil standee read falls back to 0.75; a ZERO read is honoured (zero-width-base fixtures)", function()
        unit("u", "player1", { 0, 1, 0 })
        Bridge.get_base_radius = function()
            return nil
        end
        assert.is_near(0.75, Movement.base_radius_of("u"), 0.0001)
        -- s43_ca50_*_spec and s44_tails_spec stub the read to 0 so their
        -- positions are the inches the rim checks read; every inlined site
        -- honoured that (0 is truthy in Lua), and so must the accessor.
        stub_bridge_radius(0)
        assert.are.equal(0, Movement.base_radius_of("u"))
    end)

    it("A3b. with Bridge loaded a guid-less unit gets BRIDGE's fallback, not the caller's headless value", function()
        unit("u", "player1", { 0, 1, 0 })
        State.units.u.guid = nil
        local spy = stub_bridge_radius(0.75)
        -- endgame_spec pins this for the claim dump: "a nil/empty guid yields
        -- FALLBACK_BASE_RADIUS_INCHES (0.75), never a smaller local default".
        assert.is_near(0.75, Movement.base_radius_of("u", 0), 0.0001)
        assert.are.equal(1, spy.calls, "Bridge is asked even for a nil guid -- it owns that case")
    end)

    it("A4. without Bridge the answer is headless_default, 0.75 when omitted", function()
        unit("u", "player1", { 0, 1, 0 })
        local saved = _G.Bridge
        _G.Bridge = nil
        local r_default = Movement.base_radius_of("u")
        local r_zero = Movement.base_radius_of("u", 0)
        local r_custom = Movement.base_radius_of(State.units.u, 0.4)
        _G.Bridge = saved
        assert.is_near(0.75, r_default, 0.0001)
        assert.are.equal(0, r_zero)
        assert.is_near(0.4, r_custom, 0.0001)
    end)

    it("A5. an unknown id or a nil entity answers the fallback, never throws", function()
        assert.is_near(0.75, Movement.base_radius_of("nobody"), 0.0001)
        assert.is_near(0.75, Movement.base_radius_of(nil), 0.0001)
        assert.are.equal(0, Movement.base_radius_of(nil, 0))
    end)

    it("A6. State.add_test_unit keeps an explicit base_radius (it used to drop the key)", function()
        local uid = State.add_test_unit({ base_radius = 0.4 })
        assert.are.equal(0.4, State.units[uid].base_radius)
        local plain = State.add_test_unit({})
        assert.is_nil(State.units[plain].base_radius, "no override unless asked for")
    end)

    it("A8. a husk WITHOUT a standee sweeps at Placement.HUSK_BASE_RADIUS even with Bridge loaded", function()
        -- Endgame.spawn_husk can mint a guid-less husk when the tray is empty;
        -- Bridge.worst_overlap's husk loop reads 0.4 for it, and so must the
        -- path sweep, or the two readers disagree about the same husk.
        -- Charger 0.75 along z = 0; the husk's centre sits 1.3 off the line:
        -- clear at 0.75 + 0.4 = 1.15, BLOCKED at 0.75 + 0.75 = 1.5.
        stub_bridge_radius(0.75)
        State.add_test_husk({ husk_id = "h1", position = { 3, 1, 1.3 } })
        State.husks.h1.guid = nil
        local clear, blocker = Movement.has_clear_charge_path({ 0, 1, 0 }, { 6, 1, 0 }, 0.75, { charger = true })
        assert.is_true(clear, "a guid-less husk must sweep at 0.4, got blocked by " .. tostring(blocker))
        -- With a standee it is the standee's base.
        State.husks.h1.guid = "husk_standee"
        clear = Movement.has_clear_charge_path({ 0, 1, 0 }, { 6, 1, 0 }, 0.75, { charger = true })
        assert.is_false(clear, "a husk with a standee sweeps at its measured 0.75")
    end)

    it("A9. Rush of Salvation's candidate filter reads the DEFENDER's base as 0 headless (mirrors A7)", function()
        -- Verifier M17 (S59): the `, 0` on the defender read had no cover.
        -- Headless reach slack = ENGAGEMENT_RANGE 1 + defender 0 + absorber
        -- 0.75 + 0.001 = 1.751"; with a 0.75 defender it would be 2.501".
        -- SPD 4 -> max_move 8"; a candidate 10.0" away sits between the two.
        unit("d1", "player2", { 0, 1, 0 })
        unit("e1", "player1", { 0, 1, 2 })
        unit("a1", "player2", { 10.0, 1, 0 })
        local cf = Spells.DEFINITIONS["Rush of Salvation"].target_slots[1].candidate_filter
        local ctx = { target_id = "d1", attacker_id = "e1", attack_type = "melee" }
        local saved = _G.Bridge
        _G.Bridge = nil
        local far = cf("a1", {}, {}, "player2", ctx) and true or false
        State.units.a1.position = { 9.7, 1, 0 }
        local near = cf("a1", {}, {}, "player2", ctx) and true or false
        _G.Bridge = saved
        assert.is_false(far, '10.0" is outside the headless reach (8 + 1.751)')
        assert.is_true(near, '9.7" is inside it -- the example is at the boundary, not vacuous')
    end)

    it("A7. rim_distance_position still reads 0 for the unit's own base without Bridge (G26)", function()
        unit("u", "player1", { 0, 1, 0 })
        local saved = _G.Bridge
        _G.Bridge = nil
        local rim, own = Movement.rim_distance_position("u", { 3, 1, 0 })
        _G.Bridge = saved
        assert.are.equal(0, own)
        assert.is_near(3, rim, 0.0001)
    end)
end)

-- =========================================================================
-- B. Terrain measures the real base
-- =========================================================================

describe("S59 CA-18 B: terrain predicates measure the real base", function()
    -- A 2"-square piece centred at (10, 10): edge at x = 9. A unit centred at
    -- x = 8 has its rim 1" from the edge: ON the piece with a 1.15" base,
    -- OFF it with the old 0.4" and with the 0.75" fallback.
    local function piece(skills)
        return register_square_terrain({
            guid = "haz",
            card_name = "Noxious Test",
            center = { 10, 10 },
            half = 1,
            skills = skills or {},
        })
    end

    it('B1. a unit whose centre is 1" outside the footprint IS on it when its standee measures 1.15"', function()
        local entry = piece()
        unit("u", "player1", { 8, 1, 10 })
        stub_bridge_radius(1.15)
        assert.is_true(Terrain.is_on_terrain("u", entry))
        stub_bridge_radius(0.75)
        assert.is_false(Terrain.is_on_terrain("u", entry), 'the same centre with a 0.75" base is clear')
    end)

    it("B2. an explicit base_radius override is honoured by is_on_terrain", function()
        local entry = piece()
        unit("u", "player1", { 8, 1, 10 }, { base_radius = 1.15 })
        stub_bridge_radius(0.4)
        assert.is_true(Terrain.is_on_terrain("u", entry))
    end)

    it('B3. headless (no Bridge) the base is 0.75", not 0.4"', function()
        local entry = piece()
        -- centre 0.6" outside: on with 0.75, off with 0.4
        unit("u", "player1", { 8.4, 1, 10 })
        local saved = _G.Bridge
        _G.Bridge = nil
        local on = Terrain.is_on_terrain("u", entry)
        _G.Bridge = saved
        assert.is_true(on)
    end)

    it("B4. Hazardous ticks through the real on_move_resolved handler at a rim-only overlap", function()
        piece({ { name = "Hazardous", level = 3 } })
        unit("u", "player1", { 0, 1, 10 }, { health = 20, max_health = 20 })
        stub_bridge_radius(1.15)
        State.current_activation = { unit_id = "u", ap = 2, skill_usage = {}, hazardous_applied = {} }
        State.units.u.position = { 8, 1, 10 }
        Events.fire("on_move_resolved", { unit_id = "u" })
        assert.are.equal(17, State.units.u.health, "3 Hazardous damage must land at the rim-only overlap")
    end)

    it('B5. Hazardous does NOT tick at the same centre when the base is the 0.75" fallback', function()
        piece({ { name = "Hazardous", level = 3 } })
        unit("u", "player1", { 0, 1, 10 }, { health = 20, max_health = 20 })
        stub_bridge_radius(0.75)
        State.current_activation = { unit_id = "u", ap = 2, skill_usage = {}, hazardous_applied = {} }
        State.units.u.position = { 8, 1, 10 }
        Events.fire("on_move_resolved", { unit_id = "u" })
        assert.are.equal(20, State.units.u.health)
    end)

    it("B6. can_deploy_on_concealing measures the same base (an Ambush unit at a rim-only overlap)", function()
        -- Concealing needs the base FULLY inside the piece: a 4" square with
        -- its right edge at x = 12. A centre at x = 10.9 fits a 0.4" base
        -- (rim 11.3) and overhangs with a 1.15" base (rim 12.05).
        register_square_terrain({
            guid = "fog",
            card_name = "Fog",
            center = { 10, 10 },
            half = 2,
            skills = { { name = "Concealing", level = 1 } },
        })
        unit("u", "player1", { 0, 1, 0 }, { skills = { { name = "Ambush", level = 1 } } })
        assert.is_truthy(EffectRegistry.has_skill("u", "Ambush"), "PRECONDITION: Ambush registered")
        local drop = { 10.9, 1, 10 }
        stub_bridge_radius(1.15)
        local ok_big = Terrain.can_deploy_on_concealing("u", drop)
        stub_bridge_radius(0.4)
        local ok_small = Terrain.can_deploy_on_concealing("u", drop)
        assert.is_false(ok_big, 'a 1.15" base overhangs the piece')
        assert.is_true(ok_small, 'a 0.4" base fits -- the old literal would have said yes to every real standee')
    end)
end)

-- =========================================================================
-- C. The charge landing point
-- =========================================================================

describe("S59 CA-20 C: a charge cannot land its base inside a region", function()
    -- Charger A at origin, target F at x = 7 (rim 5.5" with 0.75 bases).
    -- A tall 2"-square rock centred at (5, -1.8): its top edge is z = -0.8.
    -- The CENTRE LINE from (0,0) to (5,-0.3) never touches the rock; a landing
    -- at (5, -0.3) puts the charger's 0.75" rim at z = -1.05 -- 0.25" inside
    -- the rock. (S59 tested regions on the centre line; since S60 -- CA-16 --
    -- the swept band would see that clip too, so the destination clause runs
    -- S128 amendment (owner call 2026-11-15, RB p12 Charge Example 2: no landing
    -- off the traced LoS trajectory): the point moved from (5,-0.6) -- off the
    -- line to any point of F's base -- to (5,-0.3), and the rock up by 0.3.
    -- FIRST and these examples pin its reason and its order.)
    local function fixture()
        unit("A", "player1", { 0, 1, 0 }, { guid = "standee_A" })
        unit("F", "player2", { 7, 1, 0 }, { guid = "standee_F" })
        stub_bridge_radius(0.75)
    end

    local function rock()
        register_square_terrain({
            guid = "rock",
            card_name = "Basalt Spur",
            center = { 5, -1.8 },
            half = 1,
            kind = "tall",
        })
    end

    it(
        "C1. validate_charge_destination refuses a landing whose RIM clips a tall region the centre line never touches",
        function()
            fixture()
            rock()
            -- PRECONDITION: the CENTRE LINE to this point is clear by itself
            -- (S60 widened the path sweep to the base, so the band now sees
            -- the same rim clip at the end of the capsule; the line is what
            -- shows the rim, not the centre, is what clips).
            local line_blocked = Terrain.segment_blocked_by_region(
                { 0, 1, 0 },
                { 5, 1, -0.3 },
                { tall = true, short = true }
            )
            assert.is_false(line_blocked, "PRECONDITION: the centre line alone accepts this point")
            local res = Movement.validate_charge_destination("A", "F", { 5, 1, -0.3 })
            assert.is_false(res.valid)
            assert.is_truthy(string.find(res.reason or "", "destination overlaps obstacle", 1, true), res.reason)
            assert.is_truthy(string.find(res.reason or "", "Basalt Spur", 1, true), "the refusal names the piece")
        end
    )

    it("C2. the same landing with no terrain is accepted", function()
        fixture()
        local res = Movement.validate_charge_destination("A", "F", { 5, 1, -0.3 })
        assert.is_true(res.valid, res.reason)
    end)

    it("C3. a short region refuses the landing too (short blocks movement, §3.7)", function()
        fixture()
        register_square_terrain({
            guid = "rock",
            card_name = "Low Wall",
            center = { 5, -1.8 },
            half = 1,
            kind = "short",
        })
        local res = Movement.validate_charge_destination("A", "F", { 5, 1, -0.3 })
        assert.is_false(res.valid)
    end)

    it("C4. a blocked straight line keeps its own reason and blocker (the executor's old text)", function()
        fixture()
        unit("B", "player2", { 2.5, 1, 0 }, { guid = "standee_B" })
        local res = Movement.validate_charge_destination("A", "F", { 5, 1, 0 })
        assert.is_false(res.valid)
        assert.are.equal("B", res.blocker)
        assert.is_truthy(string.find(res.reason or "", "could not draw straight line", 1, true), res.reason)
    end)

    it("C4b. the executor prints the path-blocked line byte-identical to the pre-S59 text", function()
        -- Verifier gap (S59): C4 pinned the predicate's reason, nothing pinned
        -- the line a PLAYER reads through the executor.
        fixture()
        -- S65 (CA-14): B stands 0.6" off the line so a rim point of F stays
        -- visible (units screen LoS at declaration now) while the charger's
        -- 1.5"-wide swept base still clips B on the way.
        unit("B", "player2", { 2.5, 1, 0.6 }, { guid = "standee_B" })
        -- S246: a charge may sidestep inside its traced line; B2, clear of the
        -- straight lane, closes the gap below B
        unit("B2", "player2", { 2.5, 1, -1.6 }, { guid = "standee_B2" })
        open_activation("A")
        local lines = capture_prints()
        Phases._action_charge_execute("A", "F", { 5, 1, 0 })
        local expected = "Invalid charge: could not draw straight line to the point you chose (blocked by B)"
        local hit = false
        for _, l in ipairs(lines) do
            if l == expected then
                hit = true
            end
        end
        assert.is_true(hit, "expected the exact line; got:\n" .. table.concat(lines, "\n"))
    end)

    it("C5. the landing radius is the charger's measured base, not a literal", function()
        fixture()
        rock()
        -- With a 0.45" base the rim at (5, -0.3) ends at z = -0.75, 0.05"
        -- short of the rock's edge (the overlap test counts a touching rim
        -- as overlap -- Geometry.circle_overlaps_footprint uses <= -- so the
        -- example stays clear of the boundary itself).
        stub_bridge_radius(0.45)
        local res = Movement.validate_charge_destination("A", "F", { 5, 1, -0.3 })
        assert.is_true(res.valid, res.reason)
    end)

    it("C6. the executor refuses BEFORE AP is spent, prints the obstacle line, snaps back and re-prompts", function()
        fixture()
        rock()
        open_activation("A")
        local ap_before = State.current_activation.ap
        local lines = capture_prints()
        local prompts = count_prompts()
        local snaps = capture_snaps()

        Phases._action_charge_execute("A", "F", { 5, 1, -0.3 })

        assert.are.equal(1, count_lines(lines, "Invalid charge"), table.concat(lines, "\n"))
        assert.are.equal(1, count_lines(lines, "Basalt Spur"), "the refusal names the piece")
        assert.is_not_nil(State.current_activation, "the activation is still open")
        assert.are.equal(ap_before, State.current_activation.ap, "no AP spent on a refused charge")
        assert.is_not_true(State.current_activation.charged_this_activation, "a refused charge is not a charge")
        assert.are.equal(0, State.units.A.position[1], "the logical position did not move")
        assert.is_not_nil(snaps.standee_A, "the dragged standee snaps back")
        assert.is_near(0, snaps.standee_A[1] or snaps.standee_A.x, 0.0001)
        assert.is_true(prompts.calls >= 1, "the menu is re-raised")
    end)

    it("C7. the executor still completes the charge when the landing is clear", function()
        fixture()
        open_activation("A")
        local attacks = 0
        local orig = Actions.perform_attack
        Actions.perform_attack = function(a, t, kind, cb, opts)
            attacks = attacks + 1
            return orig(a, t, kind, cb, opts)
        end
        Phases._action_charge_execute("A", "F", { 5, 1, -0.3 })
        assert.are.equal(1, attacks, "the charge attack lands when nothing refuses the point")
        assert.is_near(5, State.units.A.position[1], 0.0001)
    end)

    it("C8. can_charge_any is false when the direct landing clips a region, true without it (geometry)", function()
        fixture()
        -- The direct approach from (0,0) on F at (7,0) stops at rim 1":
        -- centre x = 7 - 0.75 - 0.75 - 1 = 4.5. Regions are tested against
        -- the centre line only (CA-16), so a rock whose top edge is z = -0.6
        -- never meets the line z = 0 -- but the landing rim reaches z = -0.75.
        assert.is_true(Movement.validate_charge("A", "F").valid, "PRECONDITION: F is a valid charge target")
        assert.is_true(Movement.can_charge_any("A"), "PRECONDITION: able with no terrain")
        register_square_terrain({
            guid = "rock",
            card_name = "Basalt Spur",
            center = { 4.5, -1.6 },
            half = 1,
            kind = "tall",
        })
        -- S172 (review16a U1), amended: Frenzied's "if able" is ANY landing the door accepts
        -- (Movement.charge_door_landing_any), not the direct one alone. The direct landing still clips the rock;
        -- "able" now follows whether another on-trajectory landing passes the door.
        assert.is_nil(Movement.charge_door_landing("A", "F"), "the direct landing clips the rock")
        local other = Movement.charge_door_landing_any("A", "F")
        assert.are.equal(other ~= nil, Movement.can_charge_any("A"))
        if other then
            assert.is_true(Movement.validate_charge_destination("A", "F", other).valid)
        end
    end)

    it(
        "C8b. can_charge_any goes THROUGH the landing predicate (a spy, so a second copy of the rule cannot pass)",
        function()
            fixture()
            local calls = 0
            local orig = Movement.validate_charge_destination
            Movement.validate_charge_destination = function(uid, tid, dest)
                calls = calls + 1
                return orig(uid, tid, dest)
            end
            assert.is_true(Movement.can_charge_any("A"))
            assert.is_true(calls >= 1, "can_charge_any must go through the landing predicate")
            Movement.validate_charge_destination = function()
                return { valid = false, reason = "destination overlaps obstacle Test" }
            end
            assert.is_false(Movement.can_charge_any("A"), "a refused landing is not 'able'")
            Movement.validate_charge_destination = orig
        end
    )

    it(
        "C9. a landing the overlap NUDGE would push into a region is refused -- the predicate runs on the nudged point",
        function()
            -- Review finding (lenses A and B, S59): the executor used to run the
            -- region check on the RAW drop, then Bridge.clamp_to_no_overlap nudged
            -- the point up to 0.5" away from the target with no re-check, so a
            -- charge could still end inside a rock. Move and shift nudge FIRST.
            -- Geometry (lens B): A (0,0), F (7,0), 0.75 bases; a tall 2" square
            -- centred (6.5, -2.8) has its top edge at z = -1.8. The drop (6.28,
            -- -0.96) overlaps F (centre distance 1.2 < 1.5) and its rim sits at
            -- z = -1.71, clear by 0.09; the nudge pushes it 0.3 away from F to
            -- (6.1, -1.2), where the rim reaches z = -1.95: inside the rock.
            fixture()
            register_square_terrain({
                guid = "rock",
                card_name = "Basalt Spur",
                center = { 6.5, -2.8 },
                half = 1,
                kind = "tall",
            })
            -- S60 (CA-19): the raw drop overlaps F, and since S60 the TARGET is in
            -- the sweep, so the full predicate refuses the raw point by clause 1.
            -- The precondition that matters here is clause 2 alone -- the raw
            -- rim is clear of the rock -- so the executor's refusal below can
            -- only come from judging the NUDGED point.
            assert.is_false(
                Terrain.circle_overlaps_region({ 6.28, 1, -0.96 }, 0.75, { tall = true, short = true }),
                "PRECONDITION: the raw drop's rim is clear of the rock"
            )
            local nudged = Bridge.clamp_to_no_overlap({ 6.28, 1, -0.96 }, getObjectFromGUID("standee_A"))
            assert.is_not_nil(nudged, "PRECONDITION: the clamp nudges rather than refuses")
            assert.is_true(
                Terrain.circle_overlaps_region(nudged, 0.75, { tall = true, short = true }),
                "PRECONDITION: the nudged point clips the rock"
            )
            open_activation("A")
            local ap_before = State.current_activation.ap
            local lines = capture_prints()

            Phases._action_charge_execute("A", "F", { 6.28, 1, -0.96 })

            assert.are.equal(
                1,
                count_lines(lines, "destination overlaps obstacle Basalt Spur"),
                table.concat(lines, "\n")
            )
            assert.are.equal(0, count_lines(lines, "Charge nudged"), "a refused landing is not announced as nudged")
            assert.are.equal(ap_before, State.current_activation.ap, "no AP spent")
            assert.are.equal(0, State.units.A.position[1], "the charger did not move")
            assert.is_false(
                Terrain.circle_overlaps_region(State.units.A.position, 0.75, { tall = true, short = true }),
                "the charger's base is not inside the rock"
            )
        end
    )
end)

-- =========================================================================
-- D. The fence
-- =========================================================================

describe("S59 D: no production file reads Bridge.get_base_radius around the accessor", function()
    local function must_read(path)
        local fh = io.open(path, "r")
        assert.is_not_nil(fh, "could not read " .. path .. " -- the scan cannot run, so it must not pass")
        local src = fh:read("*a")
        fh:close()
        return src
    end

    ---Every production module in the build, from the build order itself, so a
    ---file added later is fenced the day it is listed. bridge.lua IS the
    ---source and is exempt.
    ---@return string[] paths
    local function production_files()
        local order = must_read("lua/_build_order.txt")
        local files = {}
        for name in order:gmatch("[^\r\n]+") do
            name = name:gsub("^%s+", ""):gsub("%s+$", "")
            if name ~= "" and name ~= "bridge.lua" then
                table.insert(files, "lua/" .. name)
            end
        end
        assert.is_true(#files > 20, "the build order must list the engine; got " .. #files)
        return files
    end

    ---A line that is only a comment. The fence deliberately does NOT strip a
    ---trailing `-- comment` off a code line: `gsub("%-%-.*$", "")` also cuts
    ---at a `--` inside a string, which let `print("a -- b", Bridge.get_base_radius(g))`
    ---through (review lens C). A code line is judged whole.
    ---@param line string
    ---@return boolean
    local function is_comment_line(line)
        return line:find("^%s*%-%-") ~= nil
    end

    it("D1. every get_base_radius mention outside bridge.lua lives inside Movement.base_radius_of", function()
        local offenders = {}
        for _, path in ipairs(production_files()) do
            local src = must_read(path)
            local line_no = 0
            local inside_accessor = false
            for line in (src .. "\n"):gmatch("(.-)\n") do
                line_no = line_no + 1
                if line:find("^function Movement%.base_radius_of") then
                    inside_accessor = true
                elseif inside_accessor and line:find("^end") then
                    inside_accessor = false
                end
                -- Any mention on a code line, not only a call: the pre-S59
                -- skills.lua shape was `pcall(Bridge.get_base_radius, guid)`.
                if not is_comment_line(line) and line:find("get_base_radius") and not inside_accessor then
                    table.insert(offenders, path .. ":" .. line_no .. "  " .. line)
                end
            end
        end
        assert.are.same(
            {},
            offenders,
            "inline radius reads must go through Movement.base_radius_of:\n" .. table.concat(offenders, "\n")
        )
    end)

    it("D2. terrain.lua carries no 0.4 radius literal any more", function()
        local src = must_read("lua/terrain.lua")
        local hits = {}
        local line_no = 0
        for line in (src .. "\n"):gmatch("(.-)\n") do
            line_no = line_no + 1
            if not is_comment_line(line) and line:find("radius") and line:find("0%.4") then
                table.insert(hits, line_no .. "  " .. line)
            end
        end
        assert.are.same({}, hits, table.concat(hits, "\n"))
    end)
end)
