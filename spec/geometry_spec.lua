require("config")
require("movement")
require("geometry")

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

describe("Geometry", function()
    describe("make_footprint", function()
        it("computes AABB bounds from polygons", function()
            local fp = Geometry.make_footprint({
                { { 0, 0 }, { 4, 0 }, { 4, 2 }, { 0, 2 } },
            }, { 2, 1 }, 0)
            assert.are.equal(0, fp.bounds.min_x)
            assert.are.equal(4, fp.bounds.max_x)
            assert.are.equal(0, fp.bounds.min_z)
            assert.are.equal(2, fp.bounds.max_z)
        end)
    end)

    describe("point_in_polygon", function()
        local square = { { 0, 0 }, { 4, 0 }, { 4, 4 }, { 0, 4 } }

        it("returns true for a point clearly inside", function()
            assert.is_true(Geometry.point_in_polygon({ 2, 2 }, square))
        end)

        it("returns false for a point clearly outside", function()
            assert.is_false(Geometry.point_in_polygon({ 5, 2 }, square))
        end)

        it("returns false for points to the left of the polygon", function()
            assert.is_false(Geometry.point_in_polygon({ -1, 2 }, square))
        end)

        it("handles concave L-shape", function()
            local l = { { 0, 0 }, { 4, 0 }, { 4, 2 }, { 2, 2 }, { 2, 4 }, { 0, 4 } }
            assert.is_true(Geometry.point_in_polygon({ 1, 3 }, l))
            assert.is_false(Geometry.point_in_polygon({ 3, 3 }, l))
        end)
    end)

    describe("point_in_footprint", function()
        it("returns false on AABB miss without scanning polygons", function()
            local fp = Geometry.make_footprint({ { { 0, 0 }, { 4, 0 }, { 4, 4 }, { 0, 4 } } }, { 2, 2 }, 0)
            assert.is_false(Geometry.point_in_footprint({ 100, 100 }, fp))
        end)

        it("returns true for any polygon containing the point", function()
            local fp = Geometry.make_footprint({
                { { 0, 0 }, { 2, 0 }, { 2, 2 }, { 0, 2 } },
                { { 5, 5 }, { 7, 5 }, { 7, 7 }, { 5, 7 } },
            }, { 3.5, 3.5 }, 0)
            assert.is_true(Geometry.point_in_footprint({ 1, 1 }, fp))
            assert.is_true(Geometry.point_in_footprint({ 6, 6 }, fp))
            assert.is_false(Geometry.point_in_footprint({ 3.5, 3.5 }, fp))
        end)
    end)

    describe("circle_overlaps_footprint", function()
        local fp = Geometry.make_footprint({ { { 0, 0 }, { 4, 0 }, { 4, 4 }, { 0, 4 } } }, { 2, 2 }, 0)

        it("returns true when center is inside polygon", function()
            assert.is_true(Geometry.circle_overlaps_footprint({ 2, 2 }, 0.5, fp))
        end)

        it("returns true when center is outside but circle grazes edge", function()
            assert.is_true(Geometry.circle_overlaps_footprint({ 4.4, 2 }, 0.5, fp))
        end)

        it("returns false when center is outside and circle does not reach", function()
            assert.is_false(Geometry.circle_overlaps_footprint({ 6, 2 }, 0.5, fp))
        end)

        it("AABB rejects clearly distant circles", function()
            assert.is_false(Geometry.circle_overlaps_footprint({ 100, 100 }, 1, fp))
        end)
    end)

    describe("polygon_min_distance", function()
        local function unit_square_at(cx, cz)
            return Geometry.make_footprint({
                { { cx - 1, cz - 1 }, { cx + 1, cz - 1 }, { cx + 1, cz + 1 }, { cx - 1, cz + 1 } },
            }, { cx, cz }, 0)
        end

        it("returns straight-line gap between separated squares", function()
            local a = unit_square_at(0, 0)
            local b = unit_square_at(5, 0)
            assert.is_true(math.abs(Geometry.polygon_min_distance(a, b) - 3) < 1e-6)
        end)

        it("returns 0 for overlapping squares", function()
            local a = unit_square_at(0, 0)
            local b = unit_square_at(0.5, 0)
            assert.are.equal(0, Geometry.polygon_min_distance(a, b))
        end)

        it("returns 0 for touching squares", function()
            local a = unit_square_at(0, 0)
            local b = unit_square_at(2, 0)
            assert.is_true(Geometry.polygon_min_distance(a, b) <= 1e-6)
        end)

        it("returns 0 when one footprint contains the other", function()
            local outer = Geometry.make_footprint({
                { { -5, -5 }, { 5, -5 }, { 5, 5 }, { -5, 5 } },
            }, { 0, 0 }, 0)
            local inner = unit_square_at(0, 0)
            assert.are.equal(0, Geometry.polygon_min_distance(outer, inner))
        end)
    end)

    describe("segment_intersects_footprint", function()
        local fp = Geometry.make_footprint({ { { 0, 0 }, { 4, 0 }, { 4, 4 }, { 0, 4 } } }, { 2, 2 }, 0)

        it("true when segment crosses polygon", function()
            assert.is_true(Geometry.segment_intersects_footprint({ -1, 2 }, { 5, 2 }, fp))
        end)

        it("true when one endpoint inside polygon", function()
            assert.is_true(Geometry.segment_intersects_footprint({ 2, 2 }, { 10, 10 }, fp))
        end)

        it("false when segment passes alongside without crossing", function()
            assert.is_false(Geometry.segment_intersects_footprint({ -1, -1 }, { 5, -1 }, fp))
        end)

        it("false when both endpoints far away on same side", function()
            assert.is_false(Geometry.segment_intersects_footprint({ 10, 10 }, { 20, 20 }, fp))
        end)
    end)

    describe("footprint_inside_rect", function()
        local rect = { min_x = -10, max_x = 10, min_z = -10, max_z = 10 }

        it("true when all vertices inside", function()
            local fp = Geometry.make_footprint({
                { { -5, -5 }, { 5, -5 }, { 5, 5 }, { -5, 5 } },
            }, { 0, 0 }, 0)
            assert.is_true(Geometry.footprint_inside_rect(fp, rect))
        end)

        it("false when any vertex outside", function()
            local fp = Geometry.make_footprint({
                { { -5, -5 }, { 12, -5 }, { 12, 5 }, { -5, 5 } },
            }, { 0, 0 }, 0)
            assert.is_false(Geometry.footprint_inside_rect(fp, rect))
        end)
    end)

    describe("transform_footprint", function()
        it("identity transform returns equivalent footprint", function()
            local fp = Geometry.make_footprint({ { { 0, 0 }, { 2, 0 }, { 2, 2 }, { 0, 2 } } }, { 1, 1 }, 0)
            local out = Geometry.transform_footprint(fp, { 1, 1 }, 0)
            assert.is_true(math.abs(out.polygons[1][1][1] - 0) < 1e-6)
            assert.is_true(math.abs(out.polygons[1][3][2] - 2) < 1e-6)
        end)

        it("translates by delta from origin", function()
            local fp = Geometry.make_footprint({ { { 0, 0 }, { 2, 0 }, { 2, 2 }, { 0, 2 } } }, { 1, 1 }, 0)
            local out = Geometry.transform_footprint(fp, { 11, 11 }, 0)
            assert.is_true(math.abs(out.polygons[1][1][1] - 10) < 1e-6)
            assert.is_true(math.abs(out.polygons[1][3][1] - 12) < 1e-6)
        end)

        it("rotates 90deg around new origin", function()
            local fp = Geometry.make_footprint({ { { 0, 0 }, { 2, 0 }, { 2, 1 }, { 0, 1 } } }, { 1, 0.5 }, 0)
            local out = Geometry.transform_footprint(fp, { 1, 0.5 }, 90)
            assert.is_true(math.abs(out.polygons[1][1][1] - 0.5) < 1e-6)
            assert.is_true(math.abs(out.polygons[1][1][2] - 1.5) < 1e-6)
        end)
    end)

    describe("obb_footprint", function()
        it("axis-aligned box yields rectangle polygon", function()
            local fp = Geometry.obb_footprint({ x = 0, y = 0, z = 0 }, { x = 4, y = 1, z = 2 }, 0)
            assert.are.equal(1, #fp.polygons)
            assert.are.equal(4, #fp.polygons[1])
            assert.are.equal(-2, fp.bounds.min_x)
            assert.are.equal(2, fp.bounds.max_x)
            assert.are.equal(-1, fp.bounds.min_z)
            assert.are.equal(1, fp.bounds.max_z)
        end)

        it("rotated 90deg swaps width and depth", function()
            local fp = Geometry.obb_footprint({ x = 0, y = 0, z = 0 }, { x = 4, y = 1, z = 2 }, 90)
            assert.is_true(math.abs(fp.bounds.max_x - 1) < 1e-6)
            assert.is_true(math.abs(fp.bounds.max_z - 2) < 1e-6)
        end)
    end)

    describe("probe_footprint", function()
        local saved_get, saved_cast

        before_each(function()
            saved_get = _G.getObjectFromGUID
            saved_cast = _G.Physics and _G.Physics.cast
            _G.Physics = _G.Physics or {}
            -- S92: probe_footprint caches per guid, and every example here
            -- reuses "fake_t1" with a different shape.
            Geometry.clear_footprint_cache()
        end)

        after_each(function()
            _G.getObjectFromGUID = saved_get
            if _G.Physics then
                _G.Physics.cast = saved_cast
            end
        end)

        local function fake_obj(center, size, rot_y)
            return {
                getGUID = function()
                    return "fake_t1"
                end,
                getPosition = function()
                    return center
                end,
                getRotation = function()
                    return { x = 0, y = rot_y or 0, z = 0 }
                end,
                getBoundsNormalized = function()
                    return { center = center, size = size }
                end,
            }
        end

        it("returns nil when no rays hit the piece", function()
            _G.getObjectFromGUID = function()
                return fake_obj({ x = 0, y = 1, z = 0 }, { x = 2, y = 1, z = 2 }, 0)
            end
            _G.Physics.cast = function()
                return {}
            end
            local fp = Geometry.probe_footprint("fake_t1", { resolution = 0.5 })
            assert.is_nil(fp)
        end)

        it("returns a footprint when a 2x2 inch region of rays all hit", function()
            _G.getObjectFromGUID = function()
                return fake_obj({ x = 0, y = 1, z = 0 }, { x = 2, y = 1, z = 2 }, 0)
            end
            _G.Physics.cast = function(opts)
                local x, z = opts.origin[1], opts.origin[3]
                if x >= -1 and x <= 1 and z >= -1 and z <= 1 then
                    return {
                        {
                            hit_object = {
                                getGUID = function()
                                    return "fake_t1"
                                end,
                            },
                        },
                    }
                end
                return {}
            end
            local fp = Geometry.probe_footprint("fake_t1", { resolution = 0.25 })
            assert.is_not_nil(fp)
            assert.is_true(#fp.polygons >= 1)
            assert.is_true(fp.bounds.max_x >= 0.5)
            assert.is_true(fp.bounds.min_x <= -0.5)
        end)
    end)
end)
