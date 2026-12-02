-- S99 backlog item 5 (compute cost): Geometry.offset_polygon is remembered.
-- Profiled live: 262 calls in one bot-vs-bot game, 7.2 s (27 ms each), for a
-- few dozen distinct (ring, delta) pairs; drawing a husk's keep-out lines froze
-- the game for about a second. The memo must be invisible: the same rings as
-- the uncached function, fresh tables on every call, refusals remembered.
require("config")
require("geometry")

describe("S99 -- Geometry.offset_polygon is remembered", function()
    local real, computed

    before_each(function()
        Geometry._offset_cache, Geometry._offset_cache_n = {}, 0
        real = Geometry._offset_polygon_uncached
        computed = 0
        Geometry._offset_polygon_uncached = function(poly, delta)
            computed = computed + 1
            return real(poly, delta)
        end
    end)

    after_each(function()
        Geometry._offset_polygon_uncached = real
        Geometry._offset_cache, Geometry._offset_cache_n = {}, 0
    end)

    local RINGS = {
        square = { { 0, 0 }, { 4, 0 }, { 4, 4 }, { 0, 4 } },
        clockwise = { { 0, 4 }, { 4, 4 }, { 4, 0 }, { 0, 0 } },
        ell = { { 0, 0 }, { 6, 0 }, { 6, 2 }, { 2, 2 }, { 2, 6 }, { 0, 6 } },
        hex = { { 2, 0 }, { 4, 1 }, { 4, 3 }, { 2, 4 }, { 0, 3 }, { 0, 1 } },
        offset_board = { { -7.25, 3.5 }, { -2.75, 3.5 }, { -2.75, 9.125 }, { -7.25, 9.125 } },
    }
    local DELTAS = { 3, 1, 0.5, 0, -0.5, -1.5, -5 }

    it("gives the uncached answer for every ring and delta, the first time and the second", function()
        for name, ring in pairs(RINGS) do
            for _, delta in ipairs(DELTAS) do
                local want = real(ring, delta)
                for pass = 1, 2 do
                    local got = Geometry.offset_polygon(ring, delta)
                    assert.are.same(want, got, string.format("%s delta %s pass %d", name, delta, pass))
                end
            end
        end
    end)

    it("computes a (ring, delta) pair once", function()
        for _ = 1, 5 do
            Geometry.offset_polygon(RINGS.ell, 1)
        end
        assert.are.equal(1, computed)
        Geometry.offset_polygon(RINGS.ell, 1.5)
        Geometry.offset_polygon(RINGS.hex, 1)
        assert.are.equal(3, computed)
    end)

    it("an equal ring built again (other tables, same numbers) is the same entry", function()
        Geometry.offset_polygon({ { 0, 0 }, { 4, 0 }, { 4, 4 }, { 0, 4 } }, 1)
        Geometry.offset_polygon({ { 0, 0 }, { 4, 0 }, { 4, 4 }, { 0, 4 } }, 1)
        assert.are.equal(1, computed)
    end)

    it("a ring that differs in one coordinate, or in vertex order, is its own entry", function()
        Geometry.offset_polygon(RINGS.square, 1)
        Geometry.offset_polygon({ { 0, 0 }, { 4, 0 }, { 4, 4.001 }, { 0, 4 } }, 1)
        Geometry.offset_polygon(RINGS.clockwise, 1)
        assert.are.equal(3, computed)
    end)

    it("hands out fresh tables: editing one answer changes no later answer", function()
        local first = Geometry.offset_polygon(RINGS.square, 1)
        local want = real(RINGS.square, 1)
        first[1][1] = 999
        first[2] = nil
        assert.are.same(want, Geometry.offset_polygon(RINGS.square, 1))
        local second = Geometry.offset_polygon(RINGS.square, 1)
        assert.are_not.equal(second, Geometry.offset_polygon(RINGS.square, 1))
    end)

    it("does not keep the caller's ring: editing the input afterwards changes no cached answer", function()
        local ring = { { 0, 0 }, { 4, 0 }, { 4, 4 }, { 0, 4 } }
        local want = real(ring, 0)
        Geometry.offset_polygon(ring, 0)
        ring[1][1] = -50
        assert.are.same(want, Geometry.offset_polygon({ { 0, 0 }, { 4, 0 }, { 4, 4 }, { 0, 4 } }, 0))
    end)

    it("remembers a refusal as a refusal", function()
        -- eroding a 4 x 4 square by 5 leaves nothing
        assert.is_nil(real(RINGS.square, -5))
        assert.is_nil(Geometry.offset_polygon(RINGS.square, -5))
        assert.is_nil(Geometry.offset_polygon(RINGS.square, -5))
        assert.are.equal(1, computed)
    end)

    it("bad input is answered as before, and never cached", function()
        assert.is_nil(Geometry.offset_polygon(nil, 1))
        assert.is_nil(Geometry.offset_polygon(RINGS.square, "1"))
        assert.are.equal(0, Geometry._offset_cache_n)
        -- a vertex that is not a number pair goes straight through to the
        -- uncached function, which throws on it today as it always did
        local odd = { { 0, 0 }, { 4, 0 }, "x" }
        assert.has_error(function()
            real(odd, 1)
        end)
        assert.has_error(function()
            Geometry.offset_polygon(odd, 1)
        end)
        assert.are.equal(0, Geometry._offset_cache_n)
    end)

    it("is emptied when it reaches its size limit, and still answers", function()
        local keep = Geometry.OFFSET_CACHE_MAX
        Geometry.OFFSET_CACHE_MAX = 4
        for i = 1, 9 do
            Geometry.offset_polygon(RINGS.square, 0.1 * i)
        end
        Geometry.OFFSET_CACHE_MAX = keep
        assert.is_true(Geometry._offset_cache_n <= 4)
        assert.are.same(real(RINGS.square, 0.1), Geometry.offset_polygon(RINGS.square, 0.1))
    end)
end)
