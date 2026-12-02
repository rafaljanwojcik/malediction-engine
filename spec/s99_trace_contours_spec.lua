-- S99 backlog item 5 (compute cost). Profiled live in a bot-vs-bot game (989
-- engine functions wrapped with os.clock): Geometry._trace_contours was the
-- largest single cost of a game -- 8 calls (one per terrain piece), 12.9 s in
-- all, the worst ONE call 4.5 s with the game frozen. It pushed every occupied
-- cell once per neighbour (24 of them), each push a fresh table, and then fed
-- four corners of EVERY cell to the convex hull (9000 points to sort for a
-- large piece).
--
-- The rewrite marks a cell when it is pushed (one push per cell, integers, no
-- tables) and gives the hull only each column's lowest and highest cell: every
-- other cell of the column lies between those two, so the hull is the same.
--
-- "The same" is the contract, so the old implementation is kept HERE as the
-- reference and the new one is compared with it polygon for polygon.
require("config")
require("geometry")

---The S98 implementation, verbatim (the reference).
local function reference_trace(grid)
    local visited = {}
    for i = 1, grid.cells_x do
        visited[i] = {}
    end
    local components = {}
    local reach = Geometry.PROBE_SEAM_REACH or 1
    for i = 1, grid.cells_x do
        for j = 1, grid.cells_z do
            if grid.cells[i][j] and not visited[i][j] then
                local stack = { { i, j } }
                local comp = {}
                while #stack > 0 do
                    local cur = table.remove(stack)
                    local ci, cj = cur[1], cur[2]
                    if
                        ci >= 1
                        and ci <= grid.cells_x
                        and cj >= 1
                        and cj <= grid.cells_z
                        and grid.cells[ci][cj]
                        and not visited[ci][cj]
                    then
                        visited[ci][cj] = true
                        table.insert(comp, { ci, cj })
                        for ni = math.max(1, ci - reach), math.min(grid.cells_x, ci + reach) do
                            local col, seen = grid.cells[ni], visited[ni]
                            for nj = math.max(1, cj - reach), math.min(grid.cells_z, cj + reach) do
                                if col[nj] and not seen[nj] then
                                    table.insert(stack, { ni, nj })
                                end
                            end
                        end
                    end
                end
                table.insert(components, comp)
            end
        end
    end
    local polygons = {}
    for _, comp in ipairs(components) do
        local pts = {}
        for _, cell in ipairs(comp) do
            local i, j = cell[1], cell[2]
            local x0 = grid.min_x + (i - 1) * grid.cell_size
            local x1 = grid.min_x + i * grid.cell_size
            local z0 = grid.min_z + (j - 1) * grid.cell_size
            local z1 = grid.min_z + j * grid.cell_size
            table.insert(pts, { x0, z0 })
            table.insert(pts, { x1, z0 })
            table.insert(pts, { x1, z1 })
            table.insert(pts, { x0, z1 })
        end
        local hull = Geometry._convex_hull(pts)
        if #hull >= 3 then
            table.insert(polygons, hull)
        end
    end
    return polygons
end

---A deterministic pseudo-random stream (no math.random: --shuffle reseeds it).
local function lcg(seed)
    local s = seed
    return function()
        s = (s * 1103515245 + 12345) % 2147483648
        return s / 2147483648
    end
end

local function grid_from(cells_x, cells_z, filled, min_x, min_z, cell_size)
    local cells = {}
    for i = 1, cells_x do
        cells[i] = {}
        for j = 1, cells_z do
            cells[i][j] = filled(i, j) and true or false
        end
    end
    return {
        cells = cells,
        cells_x = cells_x,
        cells_z = cells_z,
        min_x = min_x or -3.25,
        min_z = min_z or 1.5,
        cell_size = cell_size or 0.25,
    }
end

local function same(a, b, label)
    assert.are.equal(#a, #b, label .. ": number of polygons")
    for p = 1, #a do
        assert.are.equal(#a[p], #b[p], label .. ": vertices of polygon " .. p)
        for v = 1, #a[p] do
            assert.is_true(
                math.abs(a[p][v][1] - b[p][v][1]) < 1e-9 and math.abs(a[p][v][2] - b[p][v][2]) < 1e-9,
                string.format("%s: polygon %d vertex %d", label, p, v)
            )
        end
    end
end

describe("S99 -- Geometry._trace_contours gives the S98 outline", function()
    it("a full rectangle", function()
        local g = grid_from(12, 9, function()
            return true
        end)
        same(reference_trace(g), Geometry._trace_contours(g), "rectangle")
    end)

    it("an empty grid gives no polygon", function()
        local g = grid_from(6, 6, function()
            return false
        end)
        assert.are.equal(0, #Geometry._trace_contours(g))
    end)

    it("a disc, an L and a ring", function()
        local shapes = {
            disc = function(i, j)
                return (i - 15) ^ 2 + (j - 15) ^ 2 <= 144
            end,
            ell = function(i, j)
                return i <= 6 or j <= 5
            end,
            ring = function(i, j)
                local d = (i - 15) ^ 2 + (j - 15) ^ 2
                return d <= 169 and d >= 64
            end,
        }
        for name, f in pairs(shapes) do
            local g = grid_from(30, 30, f)
            same(reference_trace(g), Geometry._trace_contours(g), name)
        end
    end)

    it("one empty column is a seam (one polygon); two empty columns split the piece (two)", function()
        local seam = grid_from(20, 10, function(i)
            return i ~= 10
        end)
        local split = grid_from(20, 10, function(i)
            return i ~= 10 and i ~= 11
        end)
        assert.are.equal(1, #Geometry._trace_contours(seam))
        assert.are.equal(2, #Geometry._trace_contours(split))
        same(reference_trace(seam), Geometry._trace_contours(seam), "seam")
        same(reference_trace(split), Geometry._trace_contours(split), "split")
    end)

    it("forty random grids at three densities, polygon for polygon and in the same order", function()
        local rnd = lcg(20261113)
        for n = 1, 40 do
            local density = ({ 0.15, 0.45, 0.8 })[(n % 3) + 1]
            local cx, cz = 8 + math.floor(rnd() * 30), 8 + math.floor(rnd() * 30)
            local g = grid_from(cx, cz, function()
                return rnd() < density
            end, -10 + rnd() * 5, -4 + rnd() * 9, 0.25)
            same(reference_trace(g), Geometry._trace_contours(g), "random grid " .. n)
        end
    end)

    it("PROBE_SEAM_REACH = 1 (plain 8-neighbour joining) still matches", function()
        local keep = Geometry.PROBE_SEAM_REACH
        Geometry.PROBE_SEAM_REACH = 1
        local rnd = lcg(7)
        local g = grid_from(24, 24, function()
            return rnd() < 0.4
        end)
        local ok, err = pcall(same, reference_trace(g), Geometry._trace_contours(g), "reach 1")
        Geometry.PROBE_SEAM_REACH = keep
        assert.is_true(ok, tostring(err))
    end)

    it("does the work once per cell: a 48 x 48 piece builds no per-neighbour tables", function()
        -- The cost that froze the game: the old flood fill pushed a table per
        -- (cell, neighbour) pair, about 24 per cell, and the hull sorted four
        -- points per cell. Counted here through the hull's input.
        local g = grid_from(48, 48, function()
            return true
        end)
        local real = Geometry._convex_hull
        local fed = 0
        Geometry._convex_hull = function(pts)
            fed = fed + #pts
            return real(pts)
        end
        local ok, err = pcall(Geometry._trace_contours, g)
        Geometry._convex_hull = real
        assert.is_true(ok, tostring(err))
        assert.is_true(fed <= 48 * 8, "the hull is fed two cells per column, not every cell: " .. fed)
    end)
end)
