-- S92 (Stage 3 milestone 5, owner ruling 2): Geometry.probe_footprint caches
-- its raycast result per piece per game. A piece's footprint is rigid, so the
-- second probe of the same piece re-poses the stored footprint
-- (Geometry.transform_footprint) instead of raycasting the ~400-cell grid
-- again -- the ~1.3 s freeze on every terrain drop. Re-probed when the piece
-- is rescaled, its model changes, it is tilted, or the cache is cleared (each
-- new game: Placement.start()).

require("config")
require("state")
require("events")
require("movement")
require("geometry")
require("terrain")
require("placement")

local CELL = 0.25

local saved_get, saved_cast
local casts = 0

---A fake piece: a 2" x 1" rectangle (x half 1, z half 0.5) in its LOCAL
---frame, times its scale, rotated by TTS yaw about its position.
local piece = nil

local function new_piece()
    piece = {
        guid = "p1",
        pos = { x = 0, y = 1, z = 0 },
        rot = { x = 0, y = 0, z = 0 },
        scale = { x = 1, y = 1, z = 1 },
        name = "Custom_Model",
        custom = { mesh = "m1.obj", diffuse = "d1.png", collider = "c1.obj" },
        -- the local-frame rectangle; P2b swaps in a pivot-offset, asymmetric one
        shape = { x0 = -1, x1 = 1, z0 = -0.5, z1 = 0.5 },
        bsize = 3,
    }
    local obj = {
        getGUID = function()
            return piece.guid
        end,
        getPosition = function()
            return { x = piece.pos.x, y = piece.pos.y, z = piece.pos.z }
        end,
        getRotation = function()
            return { x = piece.rot.x, y = piece.rot.y, z = piece.rot.z }
        end,
        getScale = function()
            return { x = piece.scale.x, y = piece.scale.y, z = piece.scale.z }
        end,
        getName = function()
            return piece.name
        end,
        getCustomObject = function()
            return { mesh = piece.custom.mesh, diffuse = piece.custom.diffuse, collider = piece.custom.collider }
        end,
        getBoundsNormalized = function()
            -- rotation-free, generous enough for any yaw of the rectangle
            local s = piece.bsize * piece.scale.x
            return { center = { x = piece.pos.x, y = piece.pos.y, z = piece.pos.z }, size = { x = s, y = 1, z = s } }
        end,
    }
    piece.obj = obj
    return obj
end

local function hit(sx, sz)
    local dx, dz = sx - piece.pos.x, sz - piece.pos.z
    local rad = math.rad(piece.rot.y)
    local c, s = math.cos(rad), math.sin(rad)
    -- inverse of transform_footprint's yaw: world = (lx c + lz s, -lx s + lz c)
    local lx = dx * c - dz * s
    local lz = dx * s + dz * c
    local sh = piece.shape
    return lx >= sh.x0 * piece.scale.x
        and lx <= sh.x1 * piece.scale.x
        and lz >= sh.z0 * piece.scale.z
        and lz <= sh.z1 * piece.scale.z
end

local function bounds_of(fp)
    return fp.bounds
end

local function near_bounds(a, b, tol, what)
    for _, k in ipairs({ "min_x", "min_z", "max_x", "max_z" }) do
        assert.is_true(math.abs(a[k] - b[k]) <= tol, (what or "") .. " " .. k .. ": " .. a[k] .. " vs " .. b[k])
    end
end

before_each(function()
    saved_get = _G.getObjectFromGUID
    saved_cast = Physics.cast
    casts = 0
    local obj = new_piece()
    _G.getObjectFromGUID = function(g)
        if g == piece.guid then
            return obj
        end
        return nil
    end
    Physics.cast = function(o)
        casts = casts + 1
        if hit(o.origin[1], o.origin[3]) then
            return { { hit_object = obj } }
        end
        return {}
    end
    Geometry.clear_footprint_cache()
end)

after_each(function()
    _G.getObjectFromGUID = saved_get
    Physics.cast = saved_cast
    Geometry.clear_footprint_cache()
end)

describe("S92 P -- the probe cache", function()
    it("P1. the second probe of the same piece casts no ray and returns the same footprint", function()
        local a = Geometry.probe_footprint("p1", { resolution = CELL })
        assert.is_table(a)
        assert.is_true(casts > 100, "fixture: the first probe raycasts the grid (" .. casts .. ")")
        casts = 0
        local b = Geometry.probe_footprint("p1", { resolution = CELL })
        assert.are.equal(0, casts, "a cache hit casts no ray")
        near_bounds(bounds_of(a), bounds_of(b), 1e-9, "same pose")
    end)

    it("P2. moved and turned 90: no ray, and the re-posed footprint matches a fresh probe within a cell", function()
        Geometry.probe_footprint("p1", { resolution = CELL })
        piece.pos = { x = 5, y = 1, z = -3 }
        piece.rot = { x = 0, y = 90, z = 0 }
        casts = 0
        local cached = Geometry.probe_footprint("p1", { resolution = CELL })
        assert.are.equal(0, casts)
        assert.are.same({ 5, -3 }, cached.origin)
        assert.are.equal(90, cached.rotation_y)
        Geometry.clear_footprint_cache()
        local fresh = Geometry.probe_footprint("p1", { resolution = CELL })
        assert.is_true(casts > 100, "the fresh probe raycast")
        near_bounds(bounds_of(cached), bounds_of(fresh), CELL, "re-posed vs fresh")
        -- and it really is turned: 1" wide in x, 2" deep in z (+ cell slack)
        local bx = cached.bounds.max_x - cached.bounds.min_x
        local bz = cached.bounds.max_z - cached.bounds.min_z
        assert.is_true(bz > bx + 0.5, "turned: " .. bx .. " x " .. bz)
    end)

    -- Fix round M1: the first probe at a NON-zero yaw, re-posed to another
    -- yaw, against a shape whose centre is off the pivot and which is not
    -- symmetric -- so a wrong stored yaw or a mirrored re-pose moves it.
    for _, case in ipairs({
        { from = { x = 3, z = 2, yaw = 90 }, to = { x = -4, z = 1, yaw = 200 } },
        { from = { x = 0, z = 0, yaw = 30 }, to = { x = 2, z = -3, yaw = 120 } },
    }) do
        local f, t = case.from, case.to
        it(
            "P2b. probed at yaw " .. f.yaw .. ", re-posed at yaw " .. t.yaw .. ": matches a fresh probe within a cell",
            function()
                piece.shape = { x0 = 0.5, x1 = 2.5, z0 = -0.5, z1 = 0.25 }
                piece.bsize = 6
                piece.pos = { x = f.x, y = 1, z = f.z }
                piece.rot = { x = 0, y = f.yaw, z = 0 }
                Geometry.probe_footprint("p1", { resolution = CELL })
                piece.pos = { x = t.x, y = 1, z = t.z }
                piece.rot = { x = 0, y = t.yaw, z = 0 }
                casts = 0
                local cached = Geometry.probe_footprint("p1", { resolution = CELL })
                assert.are.equal(0, casts, "a hit")
                Geometry.clear_footprint_cache()
                local fresh = Geometry.probe_footprint("p1", { resolution = CELL })
                assert.is_true(casts > 100, "the fresh probe raycast")
                near_bounds(bounds_of(cached), bounds_of(fresh), CELL, "re-posed vs fresh")
            end
        )
    end

    it("P3. a rescale re-raycasts, and the new footprint is the new size", function()
        local a = Geometry.probe_footprint("p1", { resolution = CELL })
        piece.scale = { x = 2, y = 1, z = 2 }
        casts = 0
        local b = Geometry.probe_footprint("p1", { resolution = CELL })
        assert.is_true(casts > 0, "a rescaled piece is probed again")
        local wa = a.bounds.max_x - a.bounds.min_x
        local wb = b.bounds.max_x - b.bounds.min_x
        assert.is_true(wb > wa + 1.5, "twice the size: " .. wa .. " -> " .. wb)
        casts = 0
        Geometry.probe_footprint("p1", { resolution = CELL })
        assert.are.equal(0, casts, "and the new scale is cached in turn")
    end)

    it("P4. a model change (mesh, diffuse, or name) re-raycasts", function()
        Geometry.probe_footprint("p1", { resolution = CELL })
        piece.custom.mesh = "m2.obj"
        casts = 0
        Geometry.probe_footprint("p1", { resolution = CELL })
        assert.is_true(casts > 0, "mesh")
        piece.custom.diffuse = "d2.png"
        casts = 0
        Geometry.probe_footprint("p1", { resolution = CELL })
        assert.is_true(casts > 0, "diffuse")
        piece.name = "Custom_Tile"
        casts = 0
        Geometry.probe_footprint("p1", { resolution = CELL })
        assert.is_true(casts > 0, "name")
    end)

    it("P4b. a collider change, and a 5% rescale, each re-raycast", function()
        Geometry.probe_footprint("p1", { resolution = CELL })
        piece.custom.collider = "c2.obj"
        casts = 0
        Geometry.probe_footprint("p1", { resolution = CELL })
        assert.is_true(casts > 0, "collider")
        piece.scale = { x = 1.05, y = 1, z = 1.05 }
        casts = 0
        Geometry.probe_footprint("p1", { resolution = CELL })
        assert.is_true(casts > 0, "scale 1.0 -> 1.05")
        piece.scale = { x = 1.05, y = 1.05, z = 1.05 }
        casts = 0
        Geometry.probe_footprint("p1", { resolution = CELL })
        assert.is_true(casts > 0, "scale y alone")
    end)

    it("P4c. a probe while the model is loading is not stored; a moving piece IS stored (M5-ctl-7)", function()
        piece.obj.loading_custom = true
        Geometry.probe_footprint("p1", { resolution = CELL })
        piece.obj.loading_custom = false
        casts = 0
        Geometry.probe_footprint("p1", { resolution = CELL })
        assert.is_true(casts > 0, "the loading probe was not cached")
        casts = 0
        Geometry.probe_footprint("p1", { resolution = CELL })
        assert.are.equal(0, casts, "loading_custom == false caches")
        Geometry.clear_footprint_cache()
        piece.obj.resting = false
        Geometry.probe_footprint("p1", { resolution = CELL })
        piece.obj.resting = true
        casts = 0
        Geometry.probe_footprint("p1", { resolution = CELL })
        assert.are.equal(0, casts, "the probe taken at release (moving) is cached")
    end)

    it("P4d. a cached entry is still SERVED to a moving piece (only the store is gated)", function()
        Geometry.probe_footprint("p1", { resolution = CELL })
        piece.obj.resting = false
        casts = 0
        Geometry.probe_footprint("p1", { resolution = CELL })
        assert.are.equal(0, casts)
    end)

    it("P5. a probe at another resolution is its own entry", function()
        Geometry.probe_footprint("p1", { resolution = CELL })
        casts = 0
        Geometry.probe_footprint("p1", { resolution = 0.5 })
        assert.is_true(casts > 0)
    end)

    it("P6. a nil (zero-hit) result is never cached", function()
        local real_cast = Physics.cast
        Physics.cast = function()
            casts = casts + 1
            return {}
        end
        assert.is_nil(Geometry.probe_footprint("p1", { resolution = CELL }))
        Physics.cast = real_cast
        casts = 0
        local fp = Geometry.probe_footprint("p1", { resolution = CELL })
        assert.is_true(casts > 0, "probed again after a miss")
        assert.is_table(fp)
    end)

    it("P7. a tilted piece is probed raw: never served from the cache, never stored", function()
        Geometry.probe_footprint("p1", { resolution = CELL }) -- flat, cached
        piece.rot = { x = 30, y = 0, z = 0 }
        casts = 0
        Geometry.probe_footprint("p1", { resolution = CELL })
        assert.is_true(casts > 0, "tilted x: raw")
        piece.rot = { x = 0, y = 0, z = -20 }
        casts = 0
        Geometry.probe_footprint("p1", { resolution = CELL })
        assert.is_true(casts > 0, "tilted z: raw")
        -- a tilt of 359 degrees is flat (TTS reports 0..360)
        piece.rot = { x = 359, y = 0, z = 1 }
        casts = 0
        Geometry.probe_footprint("p1", { resolution = CELL })
        assert.are.equal(0, casts, "359 / 1 degrees read as flat")
        -- a probe taken while tilted is not stored
        Geometry.clear_footprint_cache()
        piece.rot = { x = 30, y = 0, z = 0 }
        Geometry.probe_footprint("p1", { resolution = CELL })
        piece.rot = { x = 0, y = 0, z = 0 }
        casts = 0
        Geometry.probe_footprint("p1", { resolution = CELL })
        assert.is_true(casts > 0, "the tilted probe was not cached")
    end)

    it("P8. every return is a FRESH table: a caller mutating it cannot corrupt the cache", function()
        local a = Geometry.probe_footprint("p1", { resolution = CELL })
        local saved_min = a.bounds.min_x
        a.polygons[1][1][1] = -999 -- a MIN vertex: the next bounds would read it
        a.bounds.min_x = 999
        local b = Geometry.probe_footprint("p1", { resolution = CELL })
        assert.are_not.equal(a, b)
        assert.are.equal(saved_min, b.bounds.min_x, "the miss's result was not the stored table")
        b.polygons[1][1][1] = -555
        local c = Geometry.probe_footprint("p1", { resolution = CELL })
        assert.are_not.equal(b, c)
        assert.are_not.equal(-555, c.polygons[1][1][1], "a hit's result is not the stored table")
    end)

    it("P9. clear_footprint_cache and Placement.start() both forget every piece", function()
        Geometry.probe_footprint("p1", { resolution = CELL })
        Geometry.clear_footprint_cache()
        casts = 0
        Geometry.probe_footprint("p1", { resolution = CELL })
        assert.is_true(casts > 0, "clear_footprint_cache")
        casts = 0
        Geometry.probe_footprint("p1", { resolution = CELL })
        assert.are.equal(0, casts, "fixture: cached again")
        State.init()
        Placement.start()
        casts = 0
        Geometry.probe_footprint("p1", { resolution = CELL })
        assert.is_true(casts > 0, "Placement.start() clears the cache for the new game")
    end)

    it("P10. another piece is its own entry", function()
        Geometry.probe_footprint("p1", { resolution = CELL })
        local obj = piece.obj
        _G.getObjectFromGUID = function()
            return obj
        end
        piece.guid = "p2"
        casts = 0
        Geometry.probe_footprint("p2", { resolution = CELL })
        assert.is_true(casts > 0)
    end)
end)
