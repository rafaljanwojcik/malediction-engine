-- S65 / audit CA-14: units and husks block LINE OF SIGHT -- a GEOMETRIC model
-- layer under Movement.has_los; the tagged Physics.cast ray layer is deleted.
--
-- WHAT WAS WRONG. Movement.has_los got its unit / husk blockers from
-- _cast_ray -> _classify_hit, which gated every Physics.cast hit on a TTS tag
-- (`tall_obstacle` / `short_obstacle` / `Unit` / `Husk`). Nothing on the
-- table carries those tags (the mod's only tags are `CasterSocietyCard` and
-- the two tray tags), so in production the layer returned nothing: a shot
-- through three friendly models was legal, Pinpoint could never change an
-- outcome, and validate_charge's declaration LoS was model-blind while
-- has_clear_charge_path (the execution path) was not. game_rules.md section
-- 8: LoS is "blocked by: other units, husks, tall obstacles"; section 9.1:
-- "units block LoS but not LoE; husks block LoS but not LoE"; SKILL_DB
-- Pinpoint: "This unit can trace line of sight through other units."
--
-- OWNER DECISIONS (S65 plan mode): the geometric layer is the source of
-- truth -- a unit or husk blocks a line when the segment passes through its
-- base disc, read from State like has_clear_charge_path / forced_move_stop;
-- the ray layer is deleted (every Physics.cast in movement.lua); Pinpoint
-- sees through UNITS only, husks still block it; range-keyed auras keep
-- ignoring LoE (register D-20, recorded).
--
-- WHAT THIS PINS.
--   L. The layer: a unit / husk disc on the line blocks has_los; never
--      has_loe or has_shift_los; the exclude list by guid or id; a disc
--      holding either endpoint never blocks; the Pinpoint opts; the radius
--      sources; Physics.cast is never reached.
--   C. The callers: the ranged validator, Pinpoint, the charge declaration,
--      the Target-button enumerator, the Shifting Winds redirect filter.
--   F. Source fences.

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

-- Every standee measures R unless RADII names its guid (Bridge.get_base_radius
-- is what Movement.base_radius_of reads for a unit or a husk with a guid).
local R = 0.5
local RADII = {}
local ORIG_GET_BASE_RADIUS = Bridge.get_base_radius

before_each(function()
    _tts_mock.snapshot()
    reset_all()
    RADII = {}
    Bridge.get_base_radius = function(guid)
        return RADII[guid] or R
    end
end)

after_each(function()
    Combat._die_override = nil
    Combat._die_override_persist = false
    Bridge.get_base_radius = ORIG_GET_BASE_RADIUS
    _tts_mock.restore()
end)

local SOLDIER = { acc = 0, pow = "2/1", rng = 0, spd = 4, def = 3, hp = 20 }
local SHOOTER = { acc = 0, pow = "2/1", rng = 10, spd = 4, def = 3, hp = 20 }

---@param id string
---@param owner string
---@param pos table
---@param opts table|nil
local function unit(id, owner, pos, opts)
    opts = opts or {}
    local r = opts.radius or R
    local guid = opts.guid or ("standee_" .. id)
    RADII[guid] = r
    State.add_test_unit({
        unit_id = id,
        card_name = opts.card_name or id,
        owner = owner,
        position = pos,
        guid = guid,
        max_health = opts.max_health or 20,
        health = opts.health or opts.max_health or 20,
        stats = opts.stats or SOLDIER,
        skills = opts.skills or {},
        base_radius = r,
    })
    EffectRegistry.register_unit_skills(id)
    return id
end

---A husk at `pos`. With a guid its radius is the standee's (RADII); without
---one it is Placement.HUSK_BASE_RADIUS (0.4") -- the two-branch read every
---model sweep in movement.lua makes.
local function husk(id, pos, opts)
    opts = opts or {}
    local guid = opts.guid
    if guid then
        RADII[guid] = opts.radius or R
    end
    State.husks[id] = { guid = guid, position = pos, relic_name = nil, active = true }
    return id
end

-- The geometry. Positions are TTS units = inches (Config.SCALE_FACTOR 1); every
-- base is 0.5" unless said otherwise.
--   A at the origin, T at (8, 0): the centre line is z = 0; the lines to T's
--   32 rim points pass x = 4 within |z| <= 0.27.
--   SCREEN at (4, 0): its 0.5" disc covers all of them -- T is fully screened.
--   PEEK at (4, 0.35): the centre line passes 0.35" from it (blocked), the
--   line to T's southern rim point (8, -0.5) passes at z = -0.25, 0.6" away
--   (clear) -- T peeks past it.
--   BESIDE at (4, 0.6): 0.6" from the centre line -- clear at r 0.5, blocked
--   at r 0.75.
local ORIGIN = { 0, 1, 0 }
local T_POS = { 8, 1, 0 }
local SCREEN = { 4, 1, 0 }
local PEEK = { 4, 1, 0.35 }
local BESIDE = { 4, 1, 0.6 }

local function shooter_and_target()
    unit("A", "player1", ORIGIN, { stats = SHOOTER })
    unit("T", "player2", T_POS)
end

local function read_source(rel)
    local f = assert(io.open(rel, "r"))
    local s = f:read("*a")
    f:close()
    return s
end

local function strip_comments(src)
    local out = {}
    for line in (src .. "\n"):gmatch("(.-)\r?\n") do
        local code = line:gsub("%-%-.*$", "")
        table.insert(out, code)
    end
    return table.concat(out, "\n")
end

---The body of `function Movement.<name>(` up to its column-0 `end`.
local function function_body(src, name)
    local s = src:find("\nfunction Movement%." .. name .. "%(")
    assert(s, "function Movement." .. name .. " not found")
    local e = src:find("\nend\n", s, true)
    assert(e, "no end for Movement." .. name)
    return src:sub(s, e + 4)
end

describe("S65 CA-14", function()
    -- =====================================================================
    -- L. The geometric model layer under has_los
    -- =====================================================================
    describe("L. the model layer", function()
        it("L1. a unit's base disc on the centre line blocks has_los, named as the blocker", function()
            shooter_and_target()
            unit("S", "player2", SCREEN)
            local los = Movement.has_los(ORIGIN, T_POS, { "standee_A", "standee_T" })
            assert.is_false(los.clear)
            assert.are.equal(1, #los.blockers)
            assert.are.equal("unit", los.blockers[1].kind)
            assert.are.equal("S", los.blockers[1].id)
        end)

        it("L2. a husk blocks has_los; its radius is the standee's with a guid, 0.4 inch without one", function()
            shooter_and_target()
            -- 0.45" off the line: inside a 0.5" standee disc, outside the 0.4" logical one.
            husk("h1", { 4, 1, 0.45 }, { guid = "husk_standee", radius = 0.5 })
            local los = Movement.has_los(ORIGIN, T_POS, { "standee_A", "standee_T" })
            assert.is_false(los.clear, "a husk with a 0.5 inch standee 0.45 inch off the line blocks")
            assert.are.equal("husk", los.blockers[1].kind)
            assert.are.equal("h1", los.blockers[1].id)
            State.husks.h1 = nil
            assert.are.equal(0.4, Placement.HUSK_BASE_RADIUS, "PRECONDITION: the logical husk radius")
            husk("h2", { 4, 1, 0.45 })
            assert.is_true(
                Movement.has_los(ORIGIN, T_POS, { "standee_A", "standee_T" }).clear,
                "a husk with no guid measures 0.4 inch and misses the line"
            )
            State.husks.h2 = nil
            husk("h3", { 4, 1, 0.35 })
            assert.is_false(Movement.has_los(ORIGIN, T_POS, { "standee_A", "standee_T" }).clear)
        end)

        it("L3. has_loe ignores units and husks (section 9.1)", function()
            shooter_and_target()
            unit("S", "player2", SCREEN)
            husk("h1", { 2, 1, 0 }, { guid = "husk_standee" })
            assert.is_true(Movement.has_loe(ORIGIN, T_POS, { "standee_A", "standee_T" }).clear)
            assert.is_true(
                Movement.has_loe_to_base(ORIGIN, T_POS, R, { "standee_A", "standee_T" }).clear,
                "the any-point LoE is model-blind too"
            )
        end)

        it("L4. has_shift_los ignores units and husks (a shift passes over models)", function()
            shooter_and_target()
            unit("S", "player2", SCREEN)
            husk("h1", { 2, 1, 0 }, { guid = "husk_standee" })
            assert.is_true(Movement.has_shift_los(ORIGIN, T_POS).clear)
        end)

        it("L5. the exclude list matches a guid or a unit / husk id", function()
            shooter_and_target()
            unit("S", "player2", SCREEN)
            husk("h1", { 2, 1, 0 }, { guid = "husk_standee" })
            local by_guid = Movement.has_los(ORIGIN, T_POS, { "standee_A", "standee_T", "standee_S", "husk_standee" })
            assert.is_true(by_guid.clear, "excluded by guid")
            local by_id = Movement.has_los(ORIGIN, T_POS, { "standee_A", "standee_T", "S", "h1" })
            assert.is_true(by_id.clear, "excluded by id")
            local only_unit = Movement.has_los(ORIGIN, T_POS, { "standee_A", "standee_T", "S" })
            assert.is_false(only_unit.clear)
            assert.are.equal("h1", only_unit.blockers[1].id, "the husk still blocks when only the unit is excluded")
        end)

        it("L6. a disc that holds either endpoint never blocks (a position-only call between two centres)", function()
            shooter_and_target()
            local los = Movement.has_los(ORIGIN, T_POS)
            assert.is_true(los.clear, "the origin's and the target's own bases are not blockers")
            -- the near rim point: the segment ENDS on T's rim, so the segment
            -- test (not the endpoint rule) clears T's disc
            assert.is_true(Movement.has_los(ORIGIN, { 7.5, 1, 0 }).clear)
            -- the far rim point with no exclude list: the segment crosses T's
            -- disc and the endpoint is ON the rim, not inside -- blocked by T
            assert.is_false(
                Movement.has_los(ORIGIN, { 8.5, 1, 0 }).clear,
                "a far-side rim point is blocked by the target's own disc unless it is excluded"
            )
        end)

        it("L7. opts.ignore_units (Pinpoint) skips units, not husks", function()
            shooter_and_target()
            unit("S", "player2", SCREEN)
            local ex = { "standee_A", "standee_T" }
            assert.is_false(Movement.has_los(ORIGIN, T_POS, ex).clear, "PRECONDITION: the unit screens")
            assert.is_true(Movement.has_los(ORIGIN, T_POS, ex, { ignore_units = true }).clear)
            State.units.S = nil
            husk("h1", SCREEN, { guid = "husk_standee" })
            local los = Movement.has_los(ORIGIN, T_POS, ex, { ignore_units = true })
            assert.is_false(los.clear, "a husk is not a unit: Pinpoint does not see through it")
            assert.are.equal("husk", los.blockers[1].kind)
        end)

        it("L8. a unit beside the line blocks only when its real radius reaches it", function()
            shooter_and_target()
            unit("S", "player2", BESIDE, { radius = 0.5 })
            local ex = { "standee_A", "standee_T" }
            assert.is_true(Movement.has_los(ORIGIN, T_POS, ex).clear, "0.6 inch off the line, r 0.5: clear")
            RADII.standee_S = 0.75
            State.units.S.base_radius = 0.75
            assert.is_false(Movement.has_los(ORIGIN, T_POS, ex).clear, "the same unit at r 0.75 reaches the line")
        end)

        it("L8b. the segment test's epsilon is 0.001 inch: a disc 0.0005 inch short of the line is clear", function()
            -- The verifier (S2): L8 pins the direction of `< radius - 0.001`
            -- but nothing pinned its size -- `< radius` stayed green.
            shooter_and_target()
            unit("E", "player2", { 4, 1, 0.4995 }, { radius = 0.5 })
            local ex = { "standee_A", "standee_T" }
            assert.is_true(
                Movement.has_los(ORIGIN, T_POS, ex).clear,
                "0.0005 inch inside the radius: within the epsilon"
            )
            State.units.E.position = { 4, 1, 0.498 }
            assert.is_false(Movement.has_los(ORIGIN, T_POS, ex).clear, "0.002 inch inside: past the epsilon, blocks")
        end)

        it("L9. a unit beyond the target or behind the origin never blocks", function()
            shooter_and_target()
            unit("beyond", "player2", { 10, 1, 0 })
            unit("behind", "player2", { -2, 1, 0 })
            assert.is_true(Movement.has_los(ORIGIN, T_POS, { "standee_A", "standee_T" }).clear)
        end)

        it("L10. a unit or husk with no position is skipped", function()
            shooter_and_target()
            unit("S", "player2", SCREEN)
            State.units.S.position = nil
            State.husks.h1 = { guid = "husk_standee", position = nil, active = true }
            assert.is_true(Movement.has_los(ORIGIN, T_POS, { "standee_A", "standee_T" }).clear)
        end)

        it("L11. no line predicate reaches Physics.cast", function()
            shooter_and_target()
            unit("S", "player2", SCREEN)
            _G.Physics.cast = function()
                error("Physics.cast reached")
            end
            local ex = { "standee_A", "standee_T" }
            assert.has_no.errors(function()
                Movement.has_los(ORIGIN, T_POS, ex)
                Movement.has_loe(ORIGIN, T_POS, ex)
                Movement.has_shift_los(ORIGIN, T_POS)
                Movement.has_los_to_base(ORIGIN, T_POS, R, ex)
                Movement.has_loe_to_base(ORIGIN, T_POS, R, ex)
            end)
        end)

        it(
            "L12. the any-point LoS sees a target peeking past a screening unit; fully screened it names the unit",
            function()
                shooter_and_target()
                unit("P", "player2", PEEK)
                local ex = { "standee_A", "standee_T" }
                assert.is_false(Movement.has_los(ORIGIN, T_POS, ex).clear, "PRECONDITION: the centre line is blocked")
                local los = Movement.has_los_to_base(ORIGIN, T_POS, R, ex)
                assert.is_true(los.clear, "a rim point of T is visible past P")
                assert.is_table(los.via)
                State.units.P = nil
                unit("S", "player2", SCREEN)
                local walled = Movement.has_los_to_base(ORIGIN, T_POS, R, ex)
                assert.is_false(walled.clear)
                assert.are.equal("S", walled.blockers[1].id)
            end
        )
    end)

    -- =====================================================================
    -- C. The callers
    -- =====================================================================
    describe("C. the callers", function()
        it("C1. a ranged attack at a target screened by a unit is refused with 'no line of sight'", function()
            shooter_and_target()
            unit("S", "player2", SCREEN)
            local v = Combat.validate_ranged_attack("A", "T")
            assert.is_false(v.valid)
            assert.are.equal("no line of sight", v.reason)
            assert.are.equal("no line of sight", Combat.validate_attack_geometry("A", "T", "ranged").reason)
        end)

        it("C2. the same shot with Pinpoint is valid", function()
            unit("A", "player1", ORIGIN, { stats = SHOOTER, skills = { { name = "Pinpoint", level = 1 } } })
            unit("T", "player2", T_POS)
            unit("S", "player2", SCREEN)
            local v = Combat.validate_ranged_attack("A", "T")
            assert.is_true(v.valid, tostring(v.reason))
        end)

        it("C3. Pinpoint does not see through a husk", function()
            unit("A", "player1", ORIGIN, { stats = SHOOTER, skills = { { name = "Pinpoint", level = 1 } } })
            unit("T", "player2", T_POS)
            husk("h1", SCREEN, { guid = "husk_standee" })
            local v = Combat.validate_ranged_attack("A", "T")
            assert.is_false(v.valid)
            assert.are.equal("no line of sight", v.reason)
        end)

        it("C4. a target peeking past the screen can be shot (any point of its base)", function()
            shooter_and_target()
            unit("P", "player2", PEEK)
            local v = Combat.validate_ranged_attack("A", "T")
            assert.is_true(v.valid, tostring(v.reason))
        end)

        it("C5. a melee attack with Reach across a unit's disc is valid -- LoE ignores models", function()
            unit("A", "player1", ORIGIN, { skills = { { name = "Reach", level = 1 } } })
            unit("T", "player2", { 3, 1, 0 }) -- rim 2.0, within Reach's 3
            unit("S", "player2", { 1.5, 1, 0 })
            local v = Combat.validate_melee_attack("A", "T")
            assert.is_true(v.valid, tostring(v.reason))
        end)

        it("C6. a charge declaration at a screened target is refused; at a peeking one it is valid", function()
            unit("A", "player1", ORIGIN)
            unit("T", "player2", { 6, 1, 0 }) -- rim 5.0, within 2 x SPD 4
            unit("S", "player2", { 3, 1, 0 })
            local v = Movement.validate_charge("A", "T")
            assert.is_false(v.valid)
            assert.are.equal("no line of sight to target", v.reason)
            State.units.S.position = { 3, 1, 0.35 }
            assert.is_true(Movement.validate_charge("A", "T").valid, "a rim point of T is visible past S")
        end)

        it(
            "C6b. a Pinpoint charger may DECLARE a charge through a screening unit (the path still judges the walk)",
            function()
                -- Found live (S65 AFTER L1): Polinore shot Sigrith past a friendly
                -- screen but could not declare a charge at her -- the charge's LoS
                -- trace carried no Pinpoint opts. Pinpoint reads "trace line of
                -- sight through other units": every LoS trace, not the shot alone.
                unit("A", "player1", ORIGIN, { skills = { { name = "Pinpoint", level = 1 } } })
                unit("T", "player2", { 6, 1, 0 })
                unit("S", "player1", { 3, 1, 0 }) -- a FRIENDLY screen: not itself a charge target
                local v = Movement.validate_charge("A", "T")
                assert.is_true(v.valid, tostring(v.reason))
                -- the straight walk is still blocked by S (G28: the swept base)
                assert.is_false(Movement.can_charge_any("A"), "the walker's path is still S's to block")
                State.units.A.skills = {}
                EffectRegistry.reset()
                EffectRegistry.register_unit_skills("A")
                assert.are.equal("no line of sight to target", Movement.validate_charge("A", "T").reason)
            end
        )

        it("C7. the Target-button enumerator omits the screened enemy and lists the screen", function()
            shooter_and_target()
            unit("S", "player2", SCREEN)
            local listed = {}
            for _, t in ipairs(Phases._get_valid_attack_targets("A")) do
                listed[t.unit_id] = t.attack_type
            end
            assert.are.equal("ranged", listed.S)
            assert.is_nil(listed.T, "the screened target is not offered")
        end)

        -- S126: AMENDED BY THE JULY 2026 FAQ p23, SHIFTING WINDS (R-S54-2 overridden):
        -- "Does the new target of the attack have to be within range and LoS from
        -- the attacker? A: No." / "Can I redirect the attack to the attacker? A:
        -- Yes." Only the card's 6 inches of the original target remain.
        it("C8. S126: the Shifting Winds redirect filter OFFERS a redirect the attacker cannot see", function()
            local cf = Spells.DEFINITIONS["Shifting Winds"].target_slots[1].candidate_filter
            unit("A", "player1", ORIGIN, { stats = SHOOTER })
            unit("V", "player2", { 10, 1, 0 })
            unit("W", "player2", { 8, 1, 3 }) -- rim 2.1 from V, 7.0 from A
            local ctx = { attacker_id = "A", target_id = "V", attack_type = "ranged" }
            assert.is_true(cf("W", {}, {}, "player2", ctx) and true or false, "PRECONDITION: offered when visible")
            unit("S", "player1", { 4, 1, 1.5 }) -- on the A -> W line; its own unit, still a screen
            assert.is_true(cf("W", {}, {}, "player2", ctx) and true or false, "LoS no longer matters (FAQ)")
        end)
    end)

    describe("C9. Tempest Scepter (the review's MAJOR, adjudicated)", function()
        it(
            "C9. a Scepter bearer shoots THROUGH a screen -- the relic grants Pinpoint -- and the relic strikes it",
            function()
                -- The review read the Scepter's "each unit through which line of
                -- sight was traced" against a bearer WITHOUT Pinpoint and called the
                -- card unreachable. CARD_DB["Tempest Scepter"] carries Pinpoint, and
                -- equip_attachment grants it: the bearer's centre line passes units,
                -- so the centre line IS the traced line and the handler's centre-
                -- line scan is the right set. (Residual, recorded in G33: when a
                -- tall region blocks the centre line and a rim sample clears, the
                -- handler still scans the centre line.)
                unit("A", "player1", ORIGIN, { stats = SHOOTER })
                unit("T", "player2", T_POS)
                unit("S", "player2", SCREEN)
                assert.are.equal(
                    "no line of sight",
                    Combat.validate_ranged_attack("A", "T").reason,
                    "PRECONDITION: screened without the relic"
                )
                local ok, why = EffectRegistry.equip_attachment("A", "Tempest Scepter")
                assert.is_true(ok and true or false, tostring(why))
                assert.is_truthy(
                    EffectRegistry.has_skill("A", "Pinpoint"),
                    "the relic grants Pinpoint (has_skill returns the level)"
                )
                local v = Combat.validate_ranged_attack("A", "T")
                assert.is_true(v.valid, tostring(v.reason))
                local hp0 = State.units.S.health
                Events.fire("on_attack_resolved", {
                    attacker_id = "A",
                    target_id = "T",
                    attack_type = "ranged",
                    result = { damage = 0, result_type = "miss" },
                })
                assert.is_true(State.units.S.health < hp0, "the screen, on the traced line, is struck by the relic")
            end
        )
    end)

    -- =====================================================================
    -- F. Source fences
    -- =====================================================================
    describe("F. source fences", function()
        it("F1. movement.lua carries no ray layer: no Physics, hasTag, _cast_ray or _classify_hit", function()
            local src = strip_comments(read_source("lua/movement.lua"))
            for _, needle in ipairs({ "Physics", "hasTag", "_cast_ray", "_classify_hit", "hit_object" }) do
                assert.is_nil(src:find(needle, 1, true), "movement.lua still mentions " .. needle)
            end
        end)

        it("F2. has_loe and has_shift_los read no model: neither body touches State.units or State.husks", function()
            local src = strip_comments(read_source("lua/movement.lua"))
            for _, name in ipairs({ "has_loe", "has_shift_los" }) do
                local body = function_body(src, name)
                assert.is_nil(body:find("State.units", 1, true), name .. " reads State.units")
                assert.is_nil(body:find("State.husks", 1, true), name .. " reads State.husks")
                assert.is_nil(body:find("_append_model_blockers", 1, true), name .. " calls the model layer")
            end
            local los = function_body(src, "has_los")
            assert.is_truthy(los:find("_append_model_blockers", 1, true), "has_los calls the model layer")
        end)
    end)
end)
