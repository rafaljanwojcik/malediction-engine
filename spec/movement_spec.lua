require("spec.tts_mock")
require("lua.config")
require("lua.state")
require("lua.events")
require("effects.registry")
require("lua.movement")
require("lua.geometry")
require("lua.engagement")
require("lua.terrain")

-- Test isolation. busted insulates spec FILES from one another but not the
-- individual tests inside a file, and every engine module is a mutable _G
-- table. Without these two hooks a stub left on Combat/Bridge/State/... by one
-- test survives into every later test in this file, and `busted
-- --shuffle-tests` goes red on most seeds. Contract: spec/tts_mock.lua.
before_each(function()
    _tts_mock.snapshot()
end)

after_each(function()
    _tts_mock.restore()
end)

-- S65 (audit CA-14): the tagged Physics.cast ray layer is gone. Terrain
-- regions (always geometric) and, now, unit / husk base discs read from State
-- are the blockers. Every example below that used to stub Physics.cast now
-- registers a region or stands a unit on the line instead.
local function region_rect(cx, cz, hx, hz, kind)
    local poly = { { cx - hx, cz - hz }, { cx + hx, cz - hz }, { cx + hx, cz + hz }, { cx - hx, cz + hz } }
    Terrain.register_terrain({
        guid = kind .. "_region",
        card_name = (kind == "tall") and "Tall Wall" or "Low Rock",
        position = { cx, 0, cz },
        footprint = Geometry.make_footprint({ poly }, { cx, cz }, 0),
        regions = { { kind = kind, polygon = poly } },
        skills = {},
    })
end

local function region_square(cx, cz, half, kind)
    region_rect(cx, cz, half, half, kind)
end

describe("Movement", function()
    before_each(function()
        State.init()
        State.current_phase = "action"
        Events.reset()
        Engagement.reset()
        EffectRegistry.reset()
        Terrain.reset()
    end)

    -- Helper: register a terrain piece with an explicit square footprint.
    -- center/half are in TTS units. `kind` synthesises a single full-footprint
    -- region of that kind ("tall", "short", or nil = unauthored pass-through).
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
    end

    -- =========================================================
    -- Distance functions
    -- =========================================================

    describe("distance", function()
        it("calculates distance between array positions", function()
            local d = Movement.distance({ 0, 1, 0 }, { 3, 1, 4 })
            assert.is_near(5.0, d, 0.001)
        end)

        it("calculates distance between named positions", function()
            local d = Movement.distance({ x = 0, y = 1, z = 0 }, { x = 3, y = 1, z = 4 })
            assert.is_near(5.0, d, 0.001)
        end)

        it("calculates distance between mixed formats", function()
            local d = Movement.distance({ 0, 1, 0 }, { x = 3, y = 1, z = 4 })
            assert.is_near(5.0, d, 0.001)
        end)

        it("returns zero for same position", function()
            local d = Movement.distance({ 5, 1, 5 }, { 5, 1, 5 })
            assert.are.equal(0, d)
        end)

        it("ignores Y axis", function()
            local d = Movement.distance({ 0, 0, 0 }, { 0, 100, 0 })
            assert.are.equal(0, d)
        end)

        it("handles negative coordinates", function()
            local d = Movement.distance({ -3, 1, 0 }, { 0, 1, 4 })
            assert.is_near(5.0, d, 0.001)
        end)
    end)

    describe("is_nearby", function()
        it("returns true when units within 1 inch", function()
            State.add_test_unit({ unit_id = "u1", position = { 0, 1, 0 } })
            State.add_test_unit({ unit_id = "u2", position = { 0.5, 1, 0.5 } })
            assert.is_true(Movement.is_nearby("u1", "u2"))
        end)

        it("returns true at exactly 1 inch", function()
            State.add_test_unit({ unit_id = "u1", position = { 0, 1, 0 } })
            State.add_test_unit({ unit_id = "u2", position = { 1, 1, 0 } })
            assert.is_true(Movement.is_nearby("u1", "u2"))
        end)

        it("returns false when units beyond 1 inch", function()
            State.add_test_unit({ unit_id = "u1", position = { 0, 1, 0 } })
            State.add_test_unit({ unit_id = "u2", position = { 1.5, 1, 0 } })
            assert.is_false(Movement.is_nearby("u1", "u2"))
        end)

        it("returns false for nonexistent unit", function()
            State.add_test_unit({ unit_id = "u1", position = { 0, 1, 0 } })
            assert.is_false(Movement.is_nearby("u1", "ghost"))
        end)
    end)

    describe("is_within", function()
        it("returns true when within range", function()
            State.add_test_unit({ unit_id = "u1", position = { 0, 1, 0 } })
            State.add_test_unit({ unit_id = "u2", position = { 4, 1, 3 } })
            assert.is_true(Movement.is_within("u1", "u2", 6))
        end)

        it("returns false when beyond range", function()
            State.add_test_unit({ unit_id = "u1", position = { 0, 1, 0 } })
            State.add_test_unit({ unit_id = "u2", position = { 4, 1, 3 } })
            assert.is_false(Movement.is_within("u1", "u2", 4))
        end)
    end)

    -- =========================================================
    -- is_within_position (A7 -- the one-sided rim primitive)
    -- =========================================================
    --
    -- This file deliberately does NOT require "bridge": the is_within tests
    -- above read centre-to-centre and would flip if it did. The rim path is
    -- therefore exercised through a minimal stand-in that returns bridge.lua's
    -- own FALLBACK_BASE_RADIUS_INCHES -- which is exactly what the real
    -- Bridge.get_base_radius returns under busted anyway, since the mock
    -- standee has no getBoundsNormalized. `radius_calls` exists so the
    -- stand-in cannot be a silent no-op: if the engine stopped consulting it
    -- the count would stay at 0 and these tests would be green for the wrong
    -- reason.
    describe("is_within_position", function()
        local FULL_BASE_RADIUS = 0.75
        local radius_calls

        before_each(function()
            radius_calls = 0
            _G.Bridge = {
                get_base_radius = function()
                    radius_calls = radius_calls + 1
                    return FULL_BASE_RADIUS
                end,
            }
            -- No teardown: the file-level after_each's _tts_mock.restore()
            -- puts Bridge back to absent (it was never required here).
        end)

        it("subtracts ONE radius -- inside the rim range while outside the centre range", function()
            State.add_test_unit({ unit_id = "u1", position = { 0, 1, 0 } })
            local pos = { 3.5, 1, 0 }
            assert.is_true(Movement.is_within_position("u1", pos, 3))
            assert.is_true(radius_calls > 0, "the rim path must consult Bridge.get_base_radius")
            -- The only geometry that tells the rim read apart from the centre
            -- read. Asserted against the centre form itself rather than a
            -- literal, so it cannot agree with the implementation by accident.
            assert.is_false(
                Movement.distance(State.units.u1.position, pos) <= Movement.to_tts(3),
                "the centre read must DISagree here, or this test proves nothing"
            )
        end)

        it("does not subtract TWO radii -- one rim radius past the range still misses", function()
            State.add_test_unit({ unit_id = "u1", position = { 0, 1, 0 } })
            -- Centre 4.0" -> one-sided rim 3.25" > 3". A two-sided read
            -- (4.0 - 0.75 - 0.75 = 2.5") would wrongly accept it.
            assert.is_false(Movement.is_within_position("u1", { 4, 1, 0 }, 3))
        end)

        it("extra_radius makes it two-sided (a unit standing at the position)", function()
            State.add_test_unit({ unit_id = "u1", position = { 0, 1, 0 } })
            -- Centre 2.4": one-sided rim 1.65" > 1", two-sided rim 0.9" <= 1".
            -- Two full bases 2.4" apart are adjacent-but-not-overlapping -- the
            -- Rush of Salvation geometry, a drop a player can actually make.
            local pos = { 2.4, 1, 0 }
            assert.is_false(Movement.is_within_position("u1", pos, 1))
            assert.is_true(Movement.is_within_position("u1", pos, 1, FULL_BASE_RADIUS))
        end)

        it("accepts a rim distance of exactly the range", function()
            State.add_test_unit({ unit_id = "u1", position = { 0, 1, 0 } })
            -- Centre 3.75" -> rim exactly 3.0".
            assert.is_true(Movement.is_within_position("u1", { 3.75, 1, 0 }, 3))
        end)

        it("clamps an overlapping base to rim 0 instead of going negative", function()
            State.add_test_unit({ unit_id = "u1", position = { 0, 1, 0 } })
            assert.is_true(Movement.is_within_position("u1", { 0, 1, 0 }, 0))
        end)

        it("returns false for an unknown unit or a missing position", function()
            State.add_test_unit({ unit_id = "u1", position = { 0, 1, 0 } })
            assert.is_false(Movement.is_within_position("ghost", { 0, 1, 0 }, 6))
            assert.is_false(Movement.is_within_position("u1", nil, 6))
        end)

        it("falls back to centre-to-centre when Bridge is absent (mirrors is_within)", function()
            _G.Bridge = nil
            State.add_test_unit({ unit_id = "u1", position = { 0, 1, 0 } })
            assert.is_false(Movement.is_within_position("u1", { 3.5, 1, 0 }, 3))
            assert.is_true(Movement.is_within_position("u1", { 3.5, 1, 0 }, 4))
        end)

        -- The Bridge-absent arm used to drop `extra_radius` on the floor, which
        -- made a TWO-SIDED caller STRICTER headless than it is in play rather
        -- than merely less precise. The unit's own radius genuinely cannot be
        -- read without Bridge; `extra_radius` was handed in by the caller and
        -- needs nothing to be readable, so the two arms must agree on it.
        it("still subtracts extra_radius when Bridge is absent", function()
            _G.Bridge = nil
            State.add_test_unit({ unit_id = "u1", position = { 0, 1, 0 } })
            local pos = { 1.5, 1, 0 }
            -- One-sided/bare: 1.5" centre, nothing to subtract -> outside 1".
            assert.is_false(Movement.is_within_position("u1", pos, 1))
            -- Two-sided: 1.5 - 0.75 = 0.75" <= 1" -> inside, same verdict the
            -- Bridge arm gives (which subtracts the unit's 0.75" as well and so
            -- is only ever MORE permissive, never less).
            assert.is_true(Movement.is_within_position("u1", pos, 1, 0.75))
        end)

        it("extra_radius alone cannot push the fallback past the range", function()
            _G.Bridge = nil
            State.add_test_unit({ unit_id = "u1", position = { 0, 1, 0 } })
            -- 2.5 - 0.75 = 1.75" > 1": still a bounded range, not a blanket
            -- accept. Pins that the fallback subtracts ONE radius, not two.
            assert.is_false(Movement.is_within_position("u1", { 2.5, 1, 0 }, 1, 0.75))
        end)

        -- rim_distance_position is the measurement half, exposed so a caller
        -- that must PRINT the number a decision was made on (endgame.lua's
        -- no-valid-claims dump) cannot hand-roll a second formula and drift.
        describe("rim_distance_position", function()
            it("returns the exact number is_within_position compares", function()
                State.add_test_unit({ unit_id = "u1", position = { 0, 1, 0 } })
                local pos = { 2.4, 1, 0 }
                local rim, unit_r = Movement.rim_distance_position("u1", pos, FULL_BASE_RADIUS)
                -- 2.4 - 0.75 (unit) - 0.75 (extra) = 0.9"
                assert.is_true(math.abs(rim - 0.9) < 1e-9)
                assert.are.equal(FULL_BASE_RADIUS, unit_r)
                -- Straddle the verdict either side of the returned rim: the
                -- boolean must flip exactly at that number, so the dump and the
                -- decision cannot disagree.
                assert.is_true(Movement.is_within_position("u1", pos, rim, FULL_BASE_RADIUS))
                assert.is_false(Movement.is_within_position("u1", pos, rim - 0.01, FULL_BASE_RADIUS))
            end)

            it("clamps overlapping bases to 0 and reports 0 unit radius headless", function()
                State.add_test_unit({ unit_id = "u1", position = { 0, 1, 0 } })
                assert.are.equal(0, Movement.rim_distance_position("u1", { 0.1, 1, 0 }, FULL_BASE_RADIUS))
                _G.Bridge = nil
                local rim, unit_r = Movement.rim_distance_position("u1", { 1.5, 1, 0 }, 0.75)
                assert.is_true(math.abs(rim - 0.75) < 1e-9)
                assert.are.equal(0, unit_r)
            end)

            it("returns nil for an unknown unit or a missing position", function()
                State.add_test_unit({ unit_id = "u1", position = { 0, 1, 0 } })
                assert.is_nil(Movement.rim_distance_position("ghost", { 0, 1, 0 }))
                assert.is_nil(Movement.rim_distance_position("u1", nil))
            end)
        end)
    end)

    -- =========================================================
    -- LoS / LoE
    -- =========================================================

    describe("has_los", function()
        it("returns clear when no obstacles (default mock)", function()
            local result = Movement.has_los({ 0, 1, 0 }, { 5, 1, 5 })
            assert.is_true(result.clear)
            assert.are.equal(0, #result.blockers)
        end)

        it("returns blocked when tall obstacle in path", function()
            region_square(2.4, 2.6, 0.5, "tall") -- straddles the diagonal, no corner touch
            local result = Movement.has_los({ 0, 1, 0 }, { 5, 1, 5 })
            assert.is_false(result.clear)
            assert.are.equal(1, #result.blockers)
        end)

        it("returns blocked when unit in path", function()
            State.add_test_unit({ unit_id = "blocker", position = { 2.5, 1, 2.5 } })
            local result = Movement.has_los({ 0, 1, 0 }, { 5, 1, 5 })
            assert.is_false(result.clear)
            assert.are.equal("blocker", result.blockers[1].id)
        end)

        it("excludes specified GUIDs from blocking", function()
            State.add_test_unit({ unit_id = "self", guid = "self_guid", position = { 2.5, 1, 2.5 } })
            assert.is_false(Movement.has_los({ 0, 1, 0 }, { 5, 1, 5 }).clear, "fixture: the unit screens the line")
            local result = Movement.has_los({ 0, 1, 0 }, { 5, 1, 5 }, { "self_guid" })
            assert.is_true(result.clear)
        end)
    end)

    describe("has_loe", function()
        it("returns clear when no obstacles", function()
            local result = Movement.has_loe({ 0, 1, 0 }, { 5, 1, 5 })
            assert.is_true(result.clear)
        end)

        it("returns clear when unit in path (units dont block LoE)", function()
            State.add_test_unit({ unit_id = "blocker", position = { 2.5, 1, 2.5 } })
            local result = Movement.has_loe({ 0, 1, 0 }, { 5, 1, 5 })
            assert.is_true(result.clear)
        end)

        it("returns blocked by tall obstacle", function()
            region_square(2.4, 2.6, 0.5, "tall") -- straddles the diagonal, no corner touch
            local result = Movement.has_loe({ 0, 1, 0 }, { 5, 1, 5 })
            assert.is_false(result.clear)
        end)
    end)

    describe("has_shift_los", function()
        it("returns clear when no obstacles", function()
            local result = Movement.has_shift_los({ 0, 1, 0 }, { 3, 1, 0 })
            assert.is_true(result.clear)
        end)

        it("returns blocked by short obstacle", function()
            region_square(1.5, 0, 0.5, "short")
            local result = Movement.has_shift_los({ 0, 1, 0 }, { 3, 1, 0 })
            assert.is_false(result.clear)
        end)

        it("returns blocked by tall obstacle", function()
            region_square(1.5, 0, 0.5, "tall")
            local result = Movement.has_shift_los({ 0, 1, 0 }, { 3, 1, 0 })
            assert.is_false(result.clear)
        end)

        it("is NOT blocked by units", function()
            State.add_test_unit({ unit_id = "blocker", position = { 1.5, 1, 0 } })
            local result = Movement.has_shift_los({ 0, 1, 0 }, { 3, 1, 0 })
            assert.is_true(result.clear)
        end)
    end)

    -- =========================================================
    -- Terrain footprints as LoS/LoE blockers (Phase 2H-28)
    -- =========================================================
    -- Mod terrain tiles are flat textured prefabs that Physics.cast
    -- doesn't hit, so the tag-based classifier alone misses them.
    -- _cast_ray now also consults State.terrain_pieces.
    describe("LoS/LoE: terrain footprint blockers", function()
        it("has_loe is blocked when a tall terrain footprint crosses the segment", function()
            register_square_terrain({ guid = "wall", center = { 5, 0 }, half = 1, kind = "tall" })
            local result = Movement.has_loe({ 0, 1, 0 }, { 10, 1, 0 })
            assert.is_false(result.clear)
            assert.are.equal(1, #result.blockers)
        end)

        it("has_los is blocked when a tall terrain footprint crosses the segment", function()
            register_square_terrain({ guid = "wall", center = { 5, 0 }, half = 1, kind = "tall" })
            local result = Movement.has_los({ 0, 1, 0 }, { 10, 1, 0 })
            assert.is_false(result.clear)
        end)

        it("has_loe is NOT blocked by a SHORT terrain footprint", function()
            register_square_terrain({ guid = "rock", center = { 5, 0 }, half = 1, kind = "short" })
            local result = Movement.has_loe({ 0, 1, 0 }, { 10, 1, 0 })
            assert.is_true(result.clear)
        end)

        it("has_shift_los is blocked by a SHORT terrain footprint", function()
            register_square_terrain({ guid = "rock", center = { 5, 0 }, half = 1, kind = "short" })
            local result = Movement.has_shift_los({ 0, 1, 0 }, { 10, 1, 0 })
            assert.is_false(result.clear)
        end)

        it("has_loe is NOT blocked by an unauthored (no regions) terrain footprint", function()
            register_square_terrain({ guid = "unknown", center = { 5, 0 }, half = 1, kind = nil })
            local result = Movement.has_loe({ 0, 1, 0 }, { 10, 1, 0 })
            assert.is_true(result.clear)
        end)

        it("does not block when the origin endpoint is inside the terrain footprint", function()
            -- Origin at (5,0) sits inside a 4x4 piece at (5,0). Shooter is on
            -- top of the obstacle; the obstacle should not block their LoE off it.
            register_square_terrain({ guid = "platform", center = { 5, 0 }, half = 2, kind = "tall" })
            local result = Movement.has_loe({ 5, 1, 0 }, { 20, 1, 0 })
            assert.is_true(result.clear)
        end)

        it("BLOCKS when the target endpoint is inside the tall region (no shooting INTO obstacle)", function()
            register_square_terrain({ guid = "platform", center = { 15, 0 }, half = 2, kind = "tall" })
            local result = Movement.has_loe({ 0, 1, 0 }, { 15, 1, 0 })
            assert.is_false(result.clear)
        end)

        it("clear when the segment passes wide of the footprint", function()
            register_square_terrain({ guid = "wall", center = { 5, 0 }, half = 1, kind = "tall" })
            -- Segment runs at z = 5 — well clear of the (5,0) ± 1 footprint
            -- (whose authored region matches its bounds in this fixture).
            local result = Movement.has_loe({ 0, 1, 5 }, { 10, 1, 5 })
            assert.is_true(result.clear)
        end)
    end)

    -- =========================================================
    -- Charge path: terrain footprint sweep (Phase 2H-28)
    -- =========================================================
    describe("has_clear_charge_path: terrain footprints", function()
        it("blocks when a tall terrain footprint intersects the swept path", function()
            register_square_terrain({ guid = "wall", center = { 5, 0 }, half = 1, kind = "tall" })
            local clear, blocker = Movement.has_clear_charge_path({ 0, 1, 0 }, { 10, 1, 0 }, 0.75, { charger = true })
            assert.is_false(clear)
            -- S60: a region blocker is named by its CARD (the fixture's
            -- default card_name), not its guid -- the player reads the line.
            assert.are.equal("Test Terrain", blocker)
        end)

        it("BLOCKS when a short terrain region intersects the swept path (short blocks movement per §3.7)", function()
            register_square_terrain({ guid = "rock", center = { 5, 0 }, half = 1, kind = "short" })
            local clear, blocker = Movement.has_clear_charge_path({ 0, 1, 0 }, { 10, 1, 0 }, 0.75, { charger = true })
            assert.is_false(clear)
            assert.are.equal("Test Terrain", blocker)
        end)

        it("does NOT block when an unauthored (no regions) terrain footprint is in path", function()
            register_square_terrain({ guid = "unknown", center = { 5, 0 }, half = 1, kind = nil })
            local clear = Movement.has_clear_charge_path({ 0, 1, 0 }, { 10, 1, 0 }, 0.75, { charger = true })
            assert.is_true(clear)
        end)

        it("clear when a tall terrain piece sits well off the swept path", function()
            register_square_terrain({ guid = "wall", center = { 5, 20 }, half = 1, kind = "tall" })
            local clear = Movement.has_clear_charge_path({ 0, 1, 0 }, { 10, 1, 0 }, 0.75, { charger = true })
            assert.is_true(clear)
        end)
    end)

    -- =========================================================
    -- Move validation

    describe("validate_move", function()
        it("accepts move within speed", function()
            State.add_test_unit({ unit_id = "u1", position = { 0, 1, 0 }, stats = { spd = 4 } })
            local result = Movement.validate_move("u1", { 3, 1, 0 })
            assert.is_true(result.valid)
        end)

        it("accepts move at exact speed", function()
            State.add_test_unit({ unit_id = "u1", position = { 0, 1, 0 }, stats = { spd = 5 } })
            local result = Movement.validate_move("u1", { 3, 1, 4 })
            assert.is_true(result.valid)
        end)

        it("rejects move exceeding speed", function()
            State.add_test_unit({ unit_id = "u1", position = { 0, 1, 0 }, stats = { spd = 3 } })
            local result = Movement.validate_move("u1", { 4, 1, 0 })
            assert.is_false(result.valid)
            assert.are.equal("exceeds speed", result.reason)
        end)

        it("rejects null speed stat", function()
            State.add_test_unit({ unit_id = "u1", position = { 0, 1, 0 }, stats = { spd = "-" } })
            local result = Movement.validate_move("u1", { 1, 1, 0 })
            assert.is_false(result.valid)
            assert.are.equal("null speed stat", result.reason)
        end)

        it("rejects nil speed stat", function()
            State.add_test_unit({ unit_id = "u1", position = { 0, 1, 0 }, stats = {} })
            local result = Movement.validate_move("u1", { 1, 1, 0 })
            assert.is_false(result.valid)
            assert.are.equal("null speed stat", result.reason)
        end)

        it("rejects nonexistent unit", function()
            local result = Movement.validate_move("ghost", { 1, 1, 0 })
            assert.is_false(result.valid)
            assert.are.equal("unit not found", result.reason)
        end)

        it("rejects move blocked by tall obstacle", function()
            -- a 0.6"-thick tall wall at x 1.2..1.8 across the line; neither
            -- base (0.75") overlaps it. S80 (CA-15): the wall runs z -10..10
            -- (it was a 0.6" post) -- a move may now CURVE round a post, so
            -- only a wall no detour within SPD can pass still refuses.
            region_rect(1.5, 0, 0.3, 10, "tall")
            State.add_test_unit({ unit_id = "u1", position = { 0, 1, 0 }, stats = { spd = 10 } })
            local result = Movement.validate_move("u1", { 3, 1, 0 })
            assert.is_false(result.valid)
            assert.are.equal('path blocked -- no path within 10"', result.reason)
        end)

        it("allows Flying unit through obstacle", function()
            region_rect(1.5, 0, 0.3, 0.3, "tall")
            State.add_test_unit({
                unit_id = "flyer",
                position = { 0, 1, 0 },
                stats = { spd = 10 },
                skills = { "Flying" },
            })
            local result = Movement.validate_move("flyer", { 3, 1, 0 })
            assert.is_true(result.valid)
        end)
    end)

    -- =========================================================
    -- Charge validation
    -- =========================================================

    describe("validate_charge", function()
        it("accepts valid charge in range with LoS", function()
            State.add_test_unit({
                unit_id = "charger",
                owner = "player1",
                position = { 0, 1, 0 },
                stats = { spd = 4 },
            })
            State.add_test_unit({
                unit_id = "target",
                owner = "player2",
                position = { 7, 1, 0 },
            })
            local result = Movement.validate_charge("charger", "target")
            assert.is_true(result.valid)
        end)

        it("rejects target beyond 2x speed + melee reach", function()
            State.add_test_unit({
                unit_id = "charger",
                owner = "player1",
                position = { 0, 1, 0 },
                stats = { spd = 3 },
            })
            -- S128 amendment (owner call 2026-11-15; RB p22 CHARGE step 2 "able
            -- to get in melee reach with 2x [SPD]"): the limit is 2x SPD + melee
            -- reach (1"), so the target moves from 7 to 8 (rim well past 7).
            State.add_test_unit({
                unit_id = "target",
                owner = "player2",
                position = { 8, 1, 0 },
            })
            local result = Movement.validate_charge("charger", "target")
            assert.is_false(result.valid)
            assert.are.equal("target out of charge range", result.reason)
        end)

        it("rejects charge without LoS", function()
            -- a 0.2" x 4" tall wall at x = 2.5 blocks every line to the
            -- target's base (the S64 any-point trace)
            region_rect(2.5, 0, 0.1, 2.0, "tall")
            State.add_test_unit({
                unit_id = "charger",
                owner = "player1",
                position = { 0, 1, 0 },
                stats = { spd = 10 },
            })
            State.add_test_unit({
                unit_id = "target",
                owner = "player2",
                position = { 5, 1, 0 },
            })
            local result = Movement.validate_charge("charger", "target")
            assert.is_false(result.valid)
            assert.are.equal("no line of sight to target", result.reason)
        end)

        it("rejects charge against already-engaged target", function()
            State.add_test_unit({
                unit_id = "charger",
                owner = "player1",
                position = { 0, 1, 0 },
                stats = { spd = 10 },
            })
            State.add_test_unit({
                unit_id = "target",
                owner = "player2",
                position = { 0.5, 1, 0 },
            })
            -- Update engagement so they become engaged
            Engagement.update()
            local result = Movement.validate_charge("charger", "target")
            assert.is_false(result.valid)
            assert.are.equal("already engaged with target", result.reason)
        end)

        it("rejects null speed stat", function()
            State.add_test_unit({
                unit_id = "charger",
                position = { 0, 1, 0 },
                stats = { spd = "-" },
            })
            State.add_test_unit({ unit_id = "target", position = { 3, 1, 0 } })
            local result = Movement.validate_charge("charger", "target")
            assert.is_false(result.valid)
            assert.are.equal("null speed stat", result.reason)
        end)
    end)

    -- =========================================================
    -- Straight-line charge path (rim-swept obstruction)
    -- =========================================================

    describe("has_clear_charge_path", function()
        it("clear path when nothing between origin and dest", function()
            State.add_test_unit({ unit_id = "charger", position = { 0, 1, 0 } })
            local clear, blocker = Movement.has_clear_charge_path({ 0, 1, 0 }, { 10, 1, 0 }, 0.75, { charger = true })
            assert.is_true(clear)
            assert.is_nil(blocker)
        end)

        it("rejects when non-excluded unit sits on the line", function()
            State.add_test_unit({ unit_id = "charger", position = { 0, 1, 0 } })
            State.add_test_unit({ unit_id = "blocker", position = { 5, 1, 0 } })
            local clear, blocker = Movement.has_clear_charge_path({ 0, 1, 0 }, { 10, 1, 0 }, 0.75, { charger = true })
            assert.is_false(clear)
            assert.are.equal("blocker", blocker)
        end)

        it("rejects when unit is off-axis but within rim sweep", function()
            State.add_test_unit({ unit_id = "charger", position = { 0, 1, 0 } })
            -- Blocker sits 1" off-line; with charger_radius=0.75 + blocker_radius=0.75=1.5",
            -- perpendicular distance 1" < 1.5" so the rim-swept path clips it.
            State.add_test_unit({ unit_id = "blocker", position = { 5, 1, 1 } })
            local clear = Movement.has_clear_charge_path({ 0, 1, 0 }, { 10, 1, 0 }, 0.75, { charger = true })
            assert.is_false(clear)
        end)

        it("allows unit that is off-axis beyond the rim sweep", function()
            State.add_test_unit({ unit_id = "charger", position = { 0, 1, 0 } })
            -- Perpendicular distance 2.0" > 1.5" — clearance.
            State.add_test_unit({ unit_id = "blocker", position = { 5, 1, 2 } })
            local clear = Movement.has_clear_charge_path({ 0, 1, 0 }, { 10, 1, 0 }, 0.75, { charger = true })
            assert.is_true(clear)
        end)

        it("ignores excluded units (charger and target)", function()
            State.add_test_unit({ unit_id = "charger", position = { 0, 1, 0 } })
            State.add_test_unit({ unit_id = "target", position = { 10, 1, 0 } })
            -- Both would otherwise block, but both are excluded.
            local clear = Movement.has_clear_charge_path(
                { 0, 1, 0 },
                { 10, 1, 0 },
                0.75,
                { charger = true, target = true }
            )
            assert.is_true(clear)
        end)

        it("ignores units past the destination (segment, not infinite line)", function()
            State.add_test_unit({ unit_id = "charger", position = { 0, 1, 0 } })
            -- Past dest along the same line — not an obstacle.
            State.add_test_unit({ unit_id = "behind", position = { 20, 1, 0 } })
            local clear = Movement.has_clear_charge_path({ 0, 1, 0 }, { 10, 1, 0 }, 0.75, { charger = true })
            assert.is_true(clear)
        end)

        it("friendly (same-owner) units block just like enemies", function()
            State.add_test_unit({ unit_id = "charger", position = { 0, 1, 0 }, owner = "player1" })
            State.add_test_unit({ unit_id = "ally", position = { 5, 1, 0 }, owner = "player1" })
            local clear = Movement.has_clear_charge_path({ 0, 1, 0 }, { 10, 1, 0 }, 0.75, { charger = true })
            assert.is_false(clear)
        end)
    end)

    -- =========================================================
    -- Shift validation
    -- =========================================================

    describe("validate_shift", function()
        it("accepts valid shift within speed on clear line", function()
            State.add_test_unit({ unit_id = "u1", position = { 0, 1, 0 }, stats = { spd = 4 } })
            local result = Movement.validate_shift("u1", { 3, 1, 0 })
            assert.is_true(result.valid)
        end)

        it("rejects shift exceeding speed", function()
            State.add_test_unit({ unit_id = "u1", position = { 0, 1, 0 }, stats = { spd = 2 } })
            local result = Movement.validate_shift("u1", { 3, 1, 0 })
            assert.is_false(result.valid)
            assert.are.equal("exceeds speed", result.reason)
        end)

        it("rejects shift blocked by short obstacle", function()
            region_rect(1.5, 0, 0.3, 0.3, "short")
            State.add_test_unit({ unit_id = "u1", position = { 0, 1, 0 }, stats = { spd = 10 } })
            local result = Movement.validate_shift("u1", { 3, 1, 0 })
            assert.is_false(result.valid)
            assert.are.equal("obstacle on shift line", result.reason)
        end)

        it("rejects null speed stat", function()
            State.add_test_unit({ unit_id = "u1", position = { 0, 1, 0 }, stats = { spd = "-" } })
            local result = Movement.validate_shift("u1", { 1, 1, 0 })
            assert.is_false(result.valid)
            assert.are.equal("null speed stat", result.reason)
        end)
    end)

    -- =========================================================
    -- Deployment zone validation
    --
    -- READ THIS BEFORE TRUSTING ANYTHING BELOW AS DEPLOY COVERAGE.
    -- Movement.is_in_deployment_zone and Movement.validate_deployment have NO
    -- production caller: `grep -rn is_in_deployment_zone lua/` finds only each
    -- other and lua/test_harness.lua. The gate a real drop passes through is
    -- Bridge.validate_placement -> _full_base_in_zone (bridge.lua), reached
    -- from ui.lua's place-confirm dialog and Bridge.place_unit, and it is a
    -- SEPARATE implementation of the same rule -- same anchor and radius, plus
    -- the base-radius inset that game_rules.md:129's "FULLY within" demands.
    --
    -- So everything in this section CHARACTERISES AN UNUSED HELPER. It can be
    -- green while deployment is broken on the table, and on 2026-08-08 it was:
    -- two mutations of the real gate's reach line (5.30" reach restored;
    -- `return false` so nothing is ever in a zone) left the whole suite at
    -- 3771 successes / 0 failures. The specs that actually pin the gate are
    -- "Bridge.validate_placement deployment gate [DEPLOYGATE]" in
    -- spec/bridge_spec.lua -- change the rule there, not only here.
    -- =========================================================

    describe("is_in_deployment_zone (unused helper; the real gate lives in bridge_spec)", function()
        it("returns true for position near corner 1", function()
            -- Corner 1 is {15, 0.95, 15} — position at {14, 1, 14} is 1.41" from it, well inside 6"
            local corner = Config.DEPLOYMENT_CORNERS[1]
            local pos = { corner[1] - 1, 1, corner[3] - 1 }
            assert.is_true(Movement.is_in_deployment_zone(pos, 1))
        end)

        it("returns false for position far from corner", function()
            assert.is_false(Movement.is_in_deployment_zone({ 0, 1, 0 }, 1))
        end)

        it("returns false for position outside battlefield bounds", function()
            -- Position at corner but beyond battlefield bounds
            assert.is_false(Movement.is_in_deployment_zone({ 20, 1, 20 }, 1))
        end)

        it("returns false for invalid zone id", function()
            assert.is_false(Movement.is_in_deployment_zone({ 0, 1, 0 }, 5))
        end)

        it("works for each corner", function()
            for i = 1, 4 do
                local corner = Config.DEPLOYMENT_CORNERS[i]
                -- Position just 1 unit inside the corner (clamped to battlefield)
                local px =
                    math.max(Config.BATTLEFIELD_BOUNDS.min_x, math.min(Config.BATTLEFIELD_BOUNDS.max_x, corner[1]))
                local pz =
                    math.max(Config.BATTLEFIELD_BOUNDS.min_z, math.min(Config.BATTLEFIELD_BOUNDS.max_z, corner[3]))
                assert.is_true(Movement.is_in_deployment_zone({ px, 1, pz }, i))
            end
        end)

        it("rejects position beyond 6 inch radius", function()
            -- Corner 1 is at {15, 0.95, 15}: the fixture walks 7" back along the
            -- z=15 board edge, so it is 7" from the corner and exceeds the 6"
            -- radius. NOTE this only became a radius test when the anchor moved
            -- to the tile corner -- under the old {15.7, .., 15.7} anchor the
            -- fixture inherited z=15.7, which is OFF the 30x30 mat, so
            -- is_in_deployment_zone rejected it on BOUNDS and the radius branch
            -- was never reached. It passed for the wrong reason.
            local corner = Config.DEPLOYMENT_CORNERS[1]
            local pos = { corner[1] - 7, 1, corner[3] }
            assert.is_false(Movement.is_in_deployment_zone(pos, 1))
        end)
    end)

    -- =========================================================
    -- DEPZONEARC -- the arc's GEOMETRY, not the anchor constant.
    --
    -- Scope: this measures Movement.is_in_deployment_zone, the UNUSED helper
    -- (see the section header above). It pins the shared CONSTANTS --
    -- DEPLOYMENT_CORNERS sitting on the tile corners, and a 6" reach from them
    -- -- which is genuinely worth holding, since bridge.lua's real gate reads
    -- the same two Config values. It does NOT cover the gate: the gate adds
    -- the base-radius inset and is reachable only through
    -- Bridge.validate_placement. [DEPLOYGATE] in spec/bridge_spec.lua is the
    -- block that fails when the gate breaks; this one does not.
    --
    -- The deployment zone is a 6" quarter-circle struck from the player's
    -- corner (game_rules.md:129). The battlefield tile is a 30x30 square
    -- centred on the world origin, so its corners are (+/-15, +/-15), and the
    -- quarter-circles printed on the board texture are centred exactly there
    -- (fitted independently in all four corners at 155 px/in, 2026-08-08:
    -- radius 6.32", spread +/-0.02").
    --
    -- These tests measure the zone's REACH along a board edge rather than
    -- asserting the anchor value, because an anchor is not observable from a
    -- seat -- the reach is. An anchor 0.7" diagonally outside the corner still
    -- produces a corner-shaped arc, but one that meets each edge 5.30" from
    -- the corner instead of 6.00": every fixture below is chosen where the two
    -- anchors DISAGREE, so it cannot pass under both.
    -- =========================================================
    describe("deployment zone arc geometry [DEPZONEARC]", function()
        local B = Config.BATTLEFIELD_BOUNDS
        local R = Config.DEPLOYMENT_ZONE_RADIUS

        ---A point `d` inches from zone `zone_id`'s corner of the battlefield
        ---tile, walked along one of the two board edges that meet there.
        ---Derived from BATTLEFIELD_BOUNDS and the corner's SIGNS only, so the
        ---fixture is independent of the anchor under test.
        ---@param zone_id integer
        ---@param axis string "x" or "z" -- which coordinate walks
        ---@param d number inches from the tile corner
        ---@return table position
        local function along_edge(zone_id, axis, d)
            local corner = Config.DEPLOYMENT_CORNERS[zone_id]
            local x = (corner[1] > 0) and B.max_x or B.min_x
            local z = (corner[3] > 0) and B.max_z or B.min_z
            if axis == "x" then
                x = x + ((corner[1] > 0) and -d or d)
            else
                z = z + ((corner[3] > 0) and -d or d)
            end
            return { x, 1, z }
        end

        it("anchors every zone on a corner of the battlefield tile", function()
            for zone_id, corner in ipairs(Config.DEPLOYMENT_CORNERS) do
                local x = (corner[1] > 0) and B.max_x or B.min_x
                local z = (corner[3] > 0) and B.max_z or B.min_z
                assert.are.equal(x, corner[1], "zone " .. zone_id .. " x is off the battlefield edge")
                assert.are.equal(z, corner[3], "zone " .. zone_id .. " z is off the battlefield edge")
            end
        end)

        it("puts a point 6.00 inches along a board edge ON the boundary, 6.30 outside", function()
            for zone_id = 1, 4 do
                for _, axis in ipairs({ "x", "z" }) do
                    local where = "zone " .. zone_id .. ", " .. axis .. " edge: "
                    assert.is_true(
                        Movement.is_in_deployment_zone(along_edge(zone_id, axis, R), zone_id),
                        where .. 'a model exactly 6.00" along the edge is on the arc, which is inside'
                    )
                    assert.is_false(
                        Movement.is_in_deployment_zone(along_edge(zone_id, axis, R + 0.3), zone_id),
                        where .. '6.30" along the edge is past the arc'
                    )
                end
            end
        end)

        it("reaches exactly the zone radius along both board edges, from all four corners", function()
            for zone_id = 1, 4 do
                for _, axis in ipairs({ "x", "z" }) do
                    -- Bisect the predicate itself for the furthest accepted
                    -- offset. Distance to any fixed anchor grows monotonically
                    -- as we walk the edge, so the boundary is a single point.
                    local lo, hi = 0, 12
                    for _ = 1, 40 do
                        local mid = (lo + hi) / 2
                        if Movement.is_in_deployment_zone(along_edge(zone_id, axis, mid), zone_id) then
                            lo = mid
                        else
                            hi = mid
                        end
                    end
                    assert.is_true(
                        math.abs(lo - R) < 0.01,
                        string.format(
                            'zone %d, %s edge: zone reaches %.2f" from the tile corner, expected %.2f"',
                            zone_id,
                            axis,
                            lo,
                            R
                        )
                    )
                end
            end
        end)
    end)

    describe("validate_deployment", function()
        it("accepts valid deployment", function()
            local corner = Config.DEPLOYMENT_CORNERS[1]
            local pos = { corner[1] - 1, 1, corner[3] - 1 }
            local result = Movement.validate_deployment(pos, 1)
            assert.is_true(result.valid)
        end)

        it("rejects deployment outside zone", function()
            local result = Movement.validate_deployment({ 0, 1, 0 }, 1)
            assert.is_false(result.valid)
            assert.are.equal("outside deployment zone", result.reason)
        end)

        it("rejects invalid zone id", function()
            local result = Movement.validate_deployment({ 0, 1, 0 }, 99)
            assert.is_false(result.valid)
            assert.are.equal("invalid zone id", result.reason)
        end)
    end)

    -- =========================================================
    -- Reinforcement validation
    -- =========================================================

    describe("validate_reinforcement", function()
        it("accepts when near unengaged ally from prior round", function()
            State.add_test_unit({
                unit_id = "anchor",
                owner = "player1",
                position = { 5, 1, 5 },
                deployed_this_round = false,
            })
            -- S58 (CA-21): rim-to-rim. This file loads no Bridge, so the
            -- anchor's base reads 0 (rim_distance_position's headless
            -- convention: stricter, never looser) and only the placed 0.75"
            -- comes off: 1.7" centre is rim 0.95. The centre rule refused
            -- this; live, with two ~1.15" bases, it is 0.
            local result = Movement.validate_reinforcement({ 6.7, 1, 5 }, "player1")
            assert.is_true(result.valid)
        end)

        it("rejects when no ally nearby", function()
            State.add_test_unit({
                unit_id = "anchor",
                owner = "player1",
                position = { 5, 1, 5 },
                deployed_this_round = false,
            })
            local result = Movement.validate_reinforcement({ 0, 1, 0 }, "player1")
            assert.is_false(result.valid)
        end)

        it("rejects when nearby ally is engaged", function()
            State.add_test_unit({
                unit_id = "anchor",
                owner = "player1",
                position = { 5, 1, 5 },
                deployed_this_round = false,
            })
            State.add_test_unit({
                unit_id = "enemy",
                owner = "player2",
                position = { 5.5, 1, 5 },
            })
            Engagement.update()
            local result = Movement.validate_reinforcement({ 5, 1, 5.5 }, "player1")
            assert.is_false(result.valid)
        end)

        it("rejects when nearby ally deployed this round", function()
            State.add_test_unit({
                unit_id = "new_ally",
                owner = "player1",
                position = { 5, 1, 5 },
                deployed_this_round = true,
            })
            local result = Movement.validate_reinforcement({ 5.5, 1, 5 }, "player1")
            assert.is_false(result.valid)
        end)

        it("rejects when nearby unit is enemy", function()
            State.add_test_unit({
                unit_id = "enemy_near",
                owner = "player2",
                position = { 5, 1, 5 },
                deployed_this_round = false,
            })
            local result = Movement.validate_reinforcement({ 5.5, 1, 5 }, "player1")
            assert.is_false(result.valid)
        end)
    end)

    -- =========================================================
    -- Scale conversion
    -- =========================================================

    describe("scale conversion", function()
        it("to_inches converts correctly", function()
            assert.are.equal(5, Movement.to_inches(5))
        end)

        it("to_tts converts correctly", function()
            assert.are.equal(5, Movement.to_tts(5))
        end)
    end)

    -- =========================================================
    -- Forced movement (Phase 2E-2)
    -- =========================================================

    -- S62 (CA-17): the `clamp_to_bounds` describe that stood here is gone with
    -- the function -- a forced move stops at the edge (forced_move_stop) and
    -- a place is refused by it (place_point_ok); spec/s62_ca17_forced_movement_spec
    -- pins both, and its F1 fences the old centre clamp out of lua/.

    -- Task B3 piece 3: hard cap for a fixed movement grant ("moves up to N
    -- inches"). Unlike clamp_to_speed, this ALWAYS projects onto the
    -- max_inches circle when exceeded -- no small-overshoot tolerance, no
    -- nil-reject for a caller to validate/snap-back separately.
    describe("clamp_to_max_distance", function()
        it("leaves the destination unchanged when already within max_inches", function()
            local dest, was_clamped = Movement.clamp_to_max_distance({ 0, 1, 0 }, { 2, 1, 0 }, 3)
            assert.are.same({ 2, 1, 0 }, dest)
            assert.is_false(was_clamped)
        end)

        it("hard-projects a large overshoot onto the max_inches circle (no tolerance band)", function()
            local dest, was_clamped = Movement.clamp_to_max_distance({ 0, 1, 0 }, { 10, 1, 0 }, 3)
            assert.is_true(was_clamped)
            assert.is_near(3, dest[1], 0.001)
            assert.is_near(0, dest[3], 0.001)
        end)

        it("preserves the requested direction when projecting", function()
            local dest = Movement.clamp_to_max_distance({ 0, 1, 0 }, { 0, 1, 8 }, 4)
            assert.is_near(0, dest[1], 0.001)
            assert.is_near(4, dest[3], 0.001)
        end)

        it("accepts the keyed {x=,y=,z=} shape for origin and destination", function()
            local dest = Movement.clamp_to_max_distance({ x = 0, y = 1, z = 0 }, { x = 6, y = 1, z = 0 }, 3)
            assert.is_near(3, dest[1], 0.001)
        end)

        it("a destination exactly at max_inches is not reported as clamped", function()
            local dest, was_clamped = Movement.clamp_to_max_distance({ 0, 1, 0 }, { 3, 1, 0 }, 3)
            assert.are.same({ 3, 1, 0 }, dest)
            assert.is_false(was_clamped)
        end)
    end)

    describe("distance_to_position", function()
        it("returns distance from unit to a point", function()
            State.add_test_unit({ unit_id = "u1", position = { 0, 1, 0 } })
            local d = Movement.distance_to_position("u1", { 3, 1, 4 })
            assert.is_near(5.0, d, 0.001)
        end)

        it("returns math.huge for nonexistent unit", function()
            assert.are.equal(math.huge, Movement.distance_to_position("ghost", { 0, 1, 0 }))
        end)
    end)

    describe("force_push", function()
        it("pushes unit away from a point by the given distance", function()
            State.add_test_unit({ unit_id = "u1", position = { 0, 1, 0 } })
            local result = Movement.force_push("u1", { -3, 1, 0 }, 5)
            assert.is_true(result.moved)
            -- Pushed in +x direction (away from -3,0)
            assert.is_near(5, result.new_position[1], 0.01)
            assert.is_near(0, result.new_position[3], 0.01)
        end)

        -- S62 (CA-17): the edge is a tall obstacle (§9.1, §14.5) -- the push
        -- STOPS with the base on the mat (edge - the 0.75" headless radius),
        -- where it used to clamp the centre to 15 and leave the base hanging.
        it("stops a push at the battlefield edge with the base on the mat", function()
            State.add_test_unit({ unit_id = "u1", position = { 13, 1, 0 } })
            local result = Movement.force_push("u1", { 0, 1, 0 }, 10)
            assert.is_true(result.moved)
            assert.is_near(15 - 0.75, result.new_position[1], 0.002)
            assert.are.equal("edge", result.stopped_kind)
        end)

        -- A3 (S22 carry-over): this is the failing-first spec for the
        -- position-shape bug. Movement.clamp_to_bounds used to return the
        -- keyed {x=,y=,z=} shape and force_push assigned it straight onto
        -- unit.position with no normalisation back to the array shape —
        -- every raw pos[1]/pos[3] reader downstream (combat.lua, skills.lua,
        -- legacies.lua) then read nil off a force-pushed unit's position.
        it("leaves unit.position raw-array-readable after the push", function()
            State.add_test_unit({ unit_id = "u1", position = { 0, 1, 0 } })
            Movement.force_push("u1", { -3, 1, 0 }, 5)
            assert.is_near(5, State.units["u1"].position[1], 0.01)
            assert.is_near(0, State.units["u1"].position[3], 0.01)
        end)

        -- A3: de-alias unit.position, the on_move_resolved payload's
        -- `destination`, and the returned `new_position` — they used to be
        -- the literal same table, so mutating any one silently mutated the
        -- others.
        it("does not alias unit.position with the event payload or the return value", function()
            State.add_test_unit({ unit_id = "u1", position = { 0, 1, 0 } })
            local fired
            Events.on("on_move_resolved", function(payload)
                fired = payload
            end, { source_id = "test_push_alias" })

            local result = Movement.force_push("u1", { -3, 1, 0 }, 5)
            Events.off("test_push_alias")

            assert.is_not_nil(fired)
            assert.is_near(5, fired.destination[1], 0.01)
            assert.is_near(5, result.new_position[1], 0.01)
            assert.is_near(5, State.units["u1"].position[1], 0.01)

            -- Mutating the event payload must not leak into unit.position or
            -- the returned new_position.
            fired.destination[1] = -111
            assert.is_near(5, State.units["u1"].position[1], 0.01)
            assert.is_near(5, result.new_position[1], 0.01)

            -- Mutating the returned new_position must not leak into
            -- unit.position.
            result.new_position[1] = -222
            assert.is_near(5, State.units["u1"].position[1], 0.01)

            -- Mutating unit.position afterwards must not leak into the
            -- already-independent fired.destination / result.new_position
            -- tables above.
            State.units["u1"].position[1] = -333
            assert.are_not.equal(-333, fired.destination[1])
            assert.are_not.equal(-333, result.new_position[1])
        end)

        it("updates engagement after push", function()
            State.add_test_unit({
                unit_id = "pushed",
                owner = "player1",
                position = { 0, 1, 0 },
            })
            State.add_test_unit({
                unit_id = "enemy",
                owner = "player2",
                position = { 0.5, 1, 0 },
            })
            Engagement.update()
            assert.is_true(Engagement.is_engaged("pushed"))

            Movement.force_push("pushed", { 0.5, 1, 0 }, 5)
            -- After push, should no longer be engaged
            assert.is_false(Engagement.is_engaged("pushed"))
        end)

        it("fires on_move_resolved with forced=true", function()
            State.add_test_unit({ unit_id = "u1", position = { 0, 1, 0 } })
            local fired = nil
            Events.on("on_move_resolved", function(payload)
                fired = payload
            end, { source_id = "test_push_event" })

            Movement.force_push("u1", { -1, 1, 0 }, 2)
            assert.is_not_nil(fired)
            assert.is_true(fired.forced)
            assert.are.equal("push", fired.force_type)
            Events.off("test_push_event")
        end)
    end)

    describe("force_pull", function()
        it("pulls unit toward a point by the given distance", function()
            State.add_test_unit({ unit_id = "u1", position = { 10, 1, 0 } })
            local result = Movement.force_pull("u1", { 0, 1, 0 }, 3)
            assert.is_true(result.moved)
            assert.is_near(7, result.new_position[1], 0.01)
            assert.is_near(0, result.new_position[3], 0.01)
        end)

        it("does not overshoot the target point", function()
            State.add_test_unit({ unit_id = "u1", position = { 2, 1, 0 } })
            -- Pull 10" toward origin, but only 2" away — should stop at origin
            local result = Movement.force_pull("u1", { 0, 1, 0 }, 10)
            assert.is_true(result.moved)
            assert.is_near(0, result.new_position[1], 0.01)
            assert.is_near(0, result.new_position[3], 0.01)
        end)

        it("returns moved=false when already at target", function()
            State.add_test_unit({ unit_id = "u1", position = { 5, 1, 5 } })
            local result = Movement.force_pull("u1", { 5, 1, 5 }, 3)
            assert.is_false(result.moved)
        end)

        it("stops at min_distance_inches from the target point", function()
            State.add_test_unit({ unit_id = "u1", position = { 5, 1, 0 } })
            -- Pull 10" toward origin, but stop 1" short → ends at (1,_,0)
            local result = Movement.force_pull("u1", { 0, 1, 0 }, 10, 1)
            assert.is_true(result.moved)
            assert.is_near(1, result.new_position[1], 0.01)
            assert.is_near(0, result.new_position[3], 0.01)
        end)

        it("does not move when already within min_distance", function()
            State.add_test_unit({ unit_id = "u1", position = { 0.5, 1, 0 } })
            -- Already 0.5" away, min_distance 1": no movement
            local result = Movement.force_pull("u1", { 0, 1, 0 }, 10, 1)
            assert.is_false(result.moved)
        end)

        -- A3 (S22 carry-over): same raw-array-readability guarantee as
        -- force_push, for the pull writer.
        it("leaves unit.position raw-array-readable after the pull", function()
            State.add_test_unit({ unit_id = "u1", position = { 10, 1, 0 } })
            Movement.force_pull("u1", { 0, 1, 0 }, 3)
            assert.is_near(7, State.units["u1"].position[1], 0.01)
            assert.is_near(0, State.units["u1"].position[3], 0.01)
        end)
    end)

    describe("teleport_unit", function()
        it("places unit at destination", function()
            State.add_test_unit({ unit_id = "u1", position = { 0, 1, 0 } })
            local result = Movement.teleport_unit("u1", { 10, 1, 10 })
            assert.is_true(result.moved)
            assert.are.equal(10, result.new_position[1])
            assert.are.equal(10, result.new_position[3])
        end)

        -- S62 (CA-17): a PLACE needs room (§14.5) -- an off-board destination
        -- is REFUSED with a reason, where it used to be clamped to the corner.
        it("refuses a destination off the battlefield instead of clamping it", function()
            State.add_test_unit({ unit_id = "u1", position = { 0, 1, 0 } })
            local result = Movement.teleport_unit("u1", { 50, 1, 50 })
            assert.is_false(result.moved)
            assert.are.equal("destination off the battlefield", result.reason)
            assert.are.equal(0, State.units["u1"].position[1])
        end)

        -- A3 (S22 carry-over): same raw-array-readability guarantee as
        -- force_push, for the teleport writer.
        it("leaves unit.position raw-array-readable after the teleport", function()
            State.add_test_unit({ unit_id = "u1", position = { 0, 1, 0 } })
            Movement.teleport_unit("u1", { 10, 1, 10 })
            assert.are.equal(10, State.units["u1"].position[1])
            assert.are.equal(10, State.units["u1"].position[3])
        end)

        it("updates engagement after teleport", function()
            -- S62 (CA-17): the destination used to be the enemy's own centre; a
            -- place now needs room. Bridge is not loaded here, so engagement
            -- falls back to CENTRE distance <= 1" -- two 0.75" bases cannot be
            -- that close without overlapping, hence the 0.4" bases and a
            -- landing 0.9" away (fits, engaged).
            State.add_test_unit({
                unit_id = "tp_unit",
                owner = "player1",
                position = { 0, 1, 0 },
                base_radius = 0.4,
            })
            State.add_test_unit({
                unit_id = "enemy",
                owner = "player2",
                position = { 10, 1, 10 },
                base_radius = 0.4,
            })
            Engagement.update()
            assert.is_false(Engagement.is_engaged("tp_unit"))

            local res = Movement.teleport_unit("tp_unit", { 10.9, 1, 10 })
            assert.is_true(res.moved, tostring(res.reason))
            assert.is_true(Engagement.is_engaged("tp_unit"))
        end)
    end)

    -- =========================================================
    -- A3 (S22 carry-over): Movement.xz / Movement.xyz / Movement.xz_point —
    -- the shape-tolerant accessors every raw position reader in the engine
    -- (combat.lua, skills.lua, legacies.lua) should route through instead of
    -- indexing pos[1]/pos.x directly.
    -- =========================================================

    describe("xz / xyz / xz_point accessors", function()
        it("xz reads the array shape", function()
            local x, z = Movement.xz({ 3, 1, 7 })
            assert.are.equal(3, x)
            assert.are.equal(7, z)
        end)

        it("xz reads the keyed shape", function()
            local x, z = Movement.xz({ x = 3, y = 1, z = 7 })
            assert.are.equal(3, x)
            assert.are.equal(7, z)
        end)

        it("xyz reads the array shape", function()
            local x, y, z = Movement.xyz({ 3, 1, 7 })
            assert.are.equal(3, x)
            assert.are.equal(1, y)
            assert.are.equal(7, z)
        end)

        it("xyz reads the keyed shape", function()
            local x, y, z = Movement.xyz({ x = 3, y = 1, z = 7 })
            assert.are.equal(3, x)
            assert.are.equal(1, y)
            assert.are.equal(7, z)
        end)

        it("xyz is safe against a nil position", function()
            local x, y, z = Movement.xyz(nil)
            assert.is_nil(x)
            assert.is_nil(y)
            assert.is_nil(z)
        end)

        it("xz_point returns a {x,z} array from either shape", function()
            assert.are.same({ 3, 7 }, Movement.xz_point({ 3, 1, 7 }))
            assert.are.same({ 3, 7 }, Movement.xz_point({ x = 3, y = 1, z = 7 }))
        end)

        it("xz_point returns nil for a missing position", function()
            assert.is_nil(Movement.xz_point(nil))
        end)

        it("xyz reads a force-pushed unit's position correctly (the real crash site)", function()
            State.add_test_unit({ unit_id = "u1", position = { 0, 1, 0 } })
            Movement.force_push("u1", { -3, 1, 0 }, 5)
            local x, y, z = Movement.xyz(State.units["u1"].position)
            assert.is_near(5, x, 0.01)
            assert.are.equal(1, y)
            assert.is_near(0, z, 0.01)
        end)
    end)

    -- =========================================================
    -- Phase 2H-16: husks block the rim-swept path too (§9.1).
    -- has_clear_charge_path originally iterated only State.units; husks
    -- were pass-through for both move and charge. Rules say units AND
    -- husks block movement.
    -- =========================================================

    describe("has_clear_charge_path (husks)", function()
        it("rejects when a husk sits on the charger's line", function()
            State.add_test_unit({ unit_id = "charger", position = { 0, 1, 0 } })
            State.add_test_husk({ husk_id = "h1", position = { 5, 1, 0 } })
            local clear, blocker = Movement.has_clear_charge_path({ 0, 1, 0 }, { 10, 1, 0 }, 0.75, { charger = true })
            assert.is_false(clear)
            assert.are.equal("h1", blocker)
        end)

        it("allows path when husk is off-axis beyond the rim sweep", function()
            State.add_test_unit({ unit_id = "charger", position = { 0, 1, 0 } })
            -- 2.0" off-line is beyond radii sum 1.15" (0.75 + 0.4) — clearance.
            State.add_test_husk({ husk_id = "h1", position = { 5, 1, 2 } })
            local clear = Movement.has_clear_charge_path({ 0, 1, 0 }, { 10, 1, 0 }, 0.75, { charger = true })
            assert.is_true(clear)
        end)

        -- Phase 2H-29: husk radius is Placement.HUSK_BASE_RADIUS = 0.4, NOT
        -- the unit-base 0.75 the original 2H-16 patch hardcoded. Distinguish
        -- the two with an off-axis husk that's clear under 0.4 but blocked
        -- under the old 0.75. (1.2 < 0.75+0.75=1.5 → blocked under old, but
        -- 1.2 > 0.75+0.4=1.15 → clear under fixed.)
        it("allows path when husk is just past the 0.4-radius rim sweep", function()
            State.add_test_unit({ unit_id = "charger", position = { 0, 1, 0 } })
            State.add_test_husk({ husk_id = "h1", position = { 5, 1, 1.2 } })
            local clear = Movement.has_clear_charge_path({ 0, 1, 0 }, { 10, 1, 0 }, 0.75, { charger = true })
            assert.is_true(clear)
        end)

        it("blocks path when husk is just inside the 0.4-radius rim sweep", function()
            State.add_test_unit({ unit_id = "charger", position = { 0, 1, 0 } })
            -- 1.0 off-line < 0.75 + 0.4 = 1.15 → blocked.
            State.add_test_husk({ husk_id = "h1", position = { 5, 1, 1.0 } })
            local clear, blocker = Movement.has_clear_charge_path({ 0, 1, 0 }, { 10, 1, 0 }, 0.75, { charger = true })
            assert.is_false(clear)
            assert.are.equal("h1", blocker)
        end)
    end)

    -- =========================================================
    -- Phase 2H-16: validate_move — unit / husk pass-through blocking (§6.2).
    -- Previously only tall obstacles blocked a move; other units / husks
    -- along the straight line were treated as invisible, letting standees
    -- walk through each other. Flying still bypasses.
    -- =========================================================

    describe("validate_move (pass-through)", function()
        it("rejects a move whose straight line clips another unit", function()
            -- S80 (CA-15): SPD 6 = the chord, so no curve round the blocker
            -- fits (at SPD 10 the detour is legal -- s80_ca15_spec).
            State.add_test_unit({ unit_id = "u1", position = { 0, 1, 0 }, stats = { spd = 6 } })
            State.add_test_unit({ unit_id = "blocker", position = { 3, 1, 0 } })
            local result = Movement.validate_move("u1", { 6, 1, 0 })
            assert.is_false(result.valid)
            assert.is_true(
                result.reason:find("path") ~= nil,
                "rejection reason should mention path: got " .. tostring(result.reason)
            )
        end)

        it("rejects a move whose straight line clips a husk", function()
            -- S80 (CA-15): SPD 6 = the chord, so no curve round the husk fits.
            State.add_test_unit({ unit_id = "u1", position = { 0, 1, 0 }, stats = { spd = 6 } })
            State.add_test_husk({ husk_id = "h1", position = { 3, 1, 0 } })
            local result = Movement.validate_move("u1", { 6, 1, 0 })
            assert.is_false(result.valid)
        end)

        it("allows move when blocker is off-axis beyond the rim sweep", function()
            State.add_test_unit({ unit_id = "u1", position = { 0, 1, 0 }, stats = { spd = 10 } })
            -- 3" off the line with radii 0.75 each: far clear of the 1.5" rim sweep.
            State.add_test_unit({ unit_id = "blocker", position = { 3, 1, 3 } })
            local result = Movement.validate_move("u1", { 6, 1, 0 })
            assert.is_true(result.valid)
        end)

        it("Flying bypasses unit pass-through just like it bypasses obstacles", function()
            State.add_test_unit({
                unit_id = "flyer",
                position = { 0, 1, 0 },
                stats = { spd = 10 },
                skills = { "Flying" },
            })
            State.add_test_unit({ unit_id = "blocker", position = { 3, 1, 0 } })
            local result = Movement.validate_move("flyer", { 6, 1, 0 })
            assert.is_true(result.valid)
        end)
    end)

    -- =========================================================
    -- can_charge_any (Frenzied "if able" feasibility)
    -- =========================================================
    -- Must be consistent with what _action_charge_execute actually
    -- requires (validate_charge AND a clear straight-line approach), not
    -- just validate_charge — otherwise an enemy in range with a blocked
    -- approach would report "able" and soft-lock the player.

    describe("can_charge_any", function()
        it("true when an enemy is reachable with a clear straight path", function()
            State.add_test_unit({
                unit_id = "charger",
                owner = "player1",
                position = { 0, 1, 0 },
                stats = { spd = 4 },
            })
            State.add_test_unit({ unit_id = "enemy", owner = "player2", position = { 5, 1, 0 } })
            assert.is_true(Movement.can_charge_any("charger"))
        end)

        it("false when the only enemy is out of charge range", function()
            State.add_test_unit({
                unit_id = "charger",
                owner = "player1",
                position = { 0, 1, 0 },
                stats = { spd = 4 },
            })
            -- 20" > 2x SPD (8") — validate_charge rejects on range.
            State.add_test_unit({ unit_id = "enemy", owner = "player2", position = { 20, 1, 0 } })
            assert.is_false(Movement.can_charge_any("charger"))
        end)

        it("false when enemy is in range but the straight line is blocked (soft-lock guard)", function()
            State.add_test_unit({
                unit_id = "charger",
                owner = "player1",
                position = { 0, 1, 0 },
                stats = { spd = 4 },
            })
            -- Enemy within 2x SPD (validate_charge would pass)...
            State.add_test_unit({ unit_id = "enemy", owner = "player2", position = { 6, 1, 0 } })
            -- ...but an ally squarely on the direct approach blocks the
            -- straight-line path, so no charge is actually completable.
            State.add_test_unit({ unit_id = "wall", owner = "player1", position = { 2, 1, 0 } })
            assert.is_false(Movement.can_charge_any("charger"))
        end)
    end)
end)

-- =========================================================
-- D13: the 0.5" auto-nudge tolerance was duplicated in three places
-- (placement.lua, bridge.lua, here). Config.PLACEMENT_AUTOCORRECT_TOLERANCE is
-- now the single source of truth. These tests MUTATE that Config value and
-- require clamp_to_speed's accept/reject boundary to move with it, so they
-- cannot pass against a hardcoded 0.5.
--
-- The 0.001" epsilon on the "already inside SPD" fast path is a separate
-- float-comparison guard, not a player-facing nudge allowance, and is left
-- alone deliberately.
-- =========================================================
describe("Movement speed-clamp tolerance is read from Config", function()
    local SPD = 6

    ---A destination `overshoot` inches past the SPD circle, on the +x axis.
    local function dest_overshooting(overshoot)
        return { SPD + overshoot, 1, 0 }
    end

    it("rejects a 1.0 inch overshoot at the default tolerance", function()
        local out, clamped = Movement.clamp_to_speed({ 0, 1, 0 }, dest_overshooting(1.0), SPD)
        assert.is_nil(out)
        assert.is_false(clamped)
    end)

    it("accepts that same 1.0 inch overshoot when Config raises the tolerance", function()
        Config.PLACEMENT_AUTOCORRECT_TOLERANCE = 1.5
        local out, clamped = Movement.clamp_to_speed({ 0, 1, 0 }, dest_overshooting(1.0), SPD)
        assert.is_not_nil(out, "a raised Config tolerance must widen the clamp window")
        assert.is_true(clamped)
        assert.is_true(math.abs(out[1] - SPD) < 0.001, "projected onto the SPD circle")
    end)

    it("rejects a 0.3 inch overshoot when Config lowers the tolerance below it", function()
        Config.PLACEMENT_AUTOCORRECT_TOLERANCE = 0.1
        local out = Movement.clamp_to_speed({ 0, 1, 0 }, dest_overshooting(0.3), SPD)
        assert.is_nil(out, "a lowered Config tolerance must narrow the clamp window")
    end)

    it("still clamps a 0.3 inch overshoot with no Config value present (fallback)", function()
        Config.PLACEMENT_AUTOCORRECT_TOLERANCE = nil
        local out, clamped = Movement.clamp_to_speed({ 0, 1, 0 }, dest_overshooting(0.3), SPD)
        assert.is_not_nil(out)
        assert.is_true(clamped)
    end)
end)
