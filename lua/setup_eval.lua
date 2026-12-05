-- SetupEval (S192 Stage A): judging deployment corners at setup by real path
-- reach -- after terrain and husks are down, before any unit exists.
-- Depends on: Config, State, Movement (Movement._find_path_predicates, the
-- move search's own waypoint predicate), Terrain (region reads), Placement
-- (HUSK_BASE_RADIUS). Pure reads of State: nothing here writes the board.
--
-- Corners are Config.DEPLOYMENT_CORNERS (1..4), each the centre of a
-- DEPLOYMENT_ZONE_RADIUS quarter-circle; the setup bid's loser gets the
-- opposite corner (SetupEval.opposite, the same pairing as bidding.lua's
-- OPPOSITE_ZONE).
--
-- THE REACH FIELD. Dijkstra over a GRID-inch lattice covering the
-- battlefield, 8-connected (orthogonal step GRID, diagonal GRID * sqrt 2),
-- seeded at distance 0 from every legal cell where a base of `radius` lies
-- WHOLLY inside the corner's zone (centre within DEPLOYMENT_ZONE_RADIUS -
-- radius: deployment's own test, bridge.lua's zone check; S192 fix round R6
-- -- it seeded every cell whose centre was inside before, which read every
-- path up to `radius` inches short). A cell is legal when a base of
-- `radius` centred there is a legal waypoint of the move search
-- (Movement._find_path_predicates' waypoint_ok: base on the battlefield,
-- off every tall/short region, off every model and husk).
-- EDGES: an orthogonal edge is accepted when both cells are legal; a
-- diagonal edge when both cells AND both orthogonal cells it cuts past are
-- legal. For any base of radius >= GRID / 2 the two legal discs of an
-- orthogonal edge overlap and cover the segment between them, and the four
-- legal discs of a diagonal step cover its square, so an obstacle cannot sit
-- wholly between them. S192 fix round R8: that lattice alone missed gaps a
-- hair wider than the base (their legal centres a sliver no cell lands in)
-- and steps past a cut corner -- a harness board read a corner sealed that
-- was not -- so wherever the lattice's own steps between two legal cells
-- are blocked, the straight move between them (the four diagonals and the
-- eight knight steps) is judged by the move search's own SEGMENT predicate
-- and, when it passes, is an edge of its length (see "the extra edges").
-- A gap open only along a direction none of those 16 takes is still missed.
-- The field reads PATH inches for a base moving freely (no SPD, no
-- activations); it is a planning measure, not a move validation.
--
-- Caches: per board signature (the live board, plus a small ring of
-- hypothetical boards: SetupEval.HYP_GUID) -- the legality grid (with its
-- extra edges) per radius, shared by the corners; each field per (corner,
-- radius); the husk race, each corner's lines and the snapshot per their
-- inputs. Every read below serves from them.
--
-- COSTS (S192 fix round; plain Lua 5.4 on the PC, os.clock over repeated
-- calls). Every grid and field is built by ONE resumable job
-- (SetupEval.job / job_step, in work units ~ one lattice waypoint_ok, ~2 us:
-- SetupEval.COST), so a caller can spread it over frames; the synchronous
-- reads run the same job to its end. One cold large-base grid (961 cells)
-- ~2 ms plus its extra edges (a segment test ~0.03 ms each: 0 on an empty
-- board, ~500 on an 8-piece harness board, ~15 ms); one Dijkstra ~1 ms; the
-- race 0.1 ms a husk, a corner's lines ~0.15 ms. A cold snapshot of a busy
-- board is therefore ~20 ms plain -- tens of times that under MoonSharp --
-- so the bot never reads one cold inside a frame: it builds the board with
-- the job, a frame budget at a time (Bot._setup_job_pending, the terrain
-- search's purpose stage), and only then reads. A synchronous cold read is
-- for the API, the specs and the headless harness.

SetupEval = {}

---Lattice pitch, inches.
SetupEval.GRID = 1.0
---The largest shipped base: standee scale 2.4 x 0.4925"/scale = 1.18"
---(scripts/bot_match/seeker_decks.lua base_scales; the measured mesh ratio is
---scripts/bot_match/game.lua BASE_PER_SCALE). Bases are 1.2 (0.59"), 1.8
---(0.89") and 2.4 (1.18") scale -- 32 / 30 / 12 of the shipped unit cards.
SetupEval.LARGE_BASE = 1.2
---The smallest shipped base (scale 1.2: 0.59").
SetupEval.SMALL_BASE = 0.6
---The middle size (scale 1.8: 0.89"), for callers that want it.
SetupEval.MEDIUM_BASE = 0.9
---Exit room counts reachable cells within this many path inches of the zone.
SetupEval.EXIT_RANGE = 10
---Hold: terrain within this many inches of the husk's rim.
SetupEval.HOLD_RANGE = 3
---Hold: the nearest point of the region must lie within this cosine of the
---direction from the husk to the corner centre (0.5 = within 60 degrees).
SetupEval.HOLD_COS = 0.5

---corner_value weights. The terms (each numeric, in SetupEval.corner_value's
---`terms`):
---  race  = W.race * sum over husks of clamp(race[c], -W.race_cap, W.race_cap)
---          -- path inches by which corner c beats its opposite to each husk
---          (a husk one side cannot reach counts W.race_cap for the other).
---  hold  = W.hold * sum over husks of (hold[c] and 1 or 0) - (hold[opp] and 1 or 0)
---          -- tall/short terrain next to the husk on our side to fight from.
---  exit  = W.exit * (exit_room(c) - exit_room(opp)) / exit_norm
---          -- how open the corner is for the base (reachable cells within
---          EXIT_RANGE path inches), normalised by the open-board count.
---  lines = W.lines * (#lines(c).blocked_husks - #lines(opp).blocked_husks)
---          -- husks the opposite corner cannot see in a straight line (tall
---          terrain) minus the ones we cannot see.
---Every term is a difference against the opposite corner, so
---corner_value(c) = -corner_value(opposite(c)): the value of choosing c over
---the corner the bid's loser then gets.
SetupEval.W = {
    race = 1.0,
    race_cap = 8,
    hold = 3.0,
    exit = 4.0,
    lines = 1.5,
}

local OPPOSITE = { 4, 3, 2, 1 }
local SQRT2 = math.sqrt(2)
local KIND_TALL = { tall = true }

---@param c integer
---@return integer|nil
function SetupEval.opposite(c)
    return OPPOSITE[c]
end

-- =========================================================
-- Board signature and cache
-- =========================================================

---S192 fix round: the guid a hypothetical terrain piece is registered under
---(Bot.setup_with_piece). A board signature holding it is a HYPOTHETICAL
---board: its cache entry goes to a small ring of its own (HYP_KEEP), so a
---search over many hypothetical boards never evicts the live board's entry.
SetupEval.HYP_GUID = "__bot_setup_hyp__"
SetupEval.HYP_KEEP = 2

-- One entry per board signature: { sig, legal = { [radius key] = grid },
-- fields = { [corner|radius] = field }, snaps = { [radius key] = snapshot } }.
-- `live` is the last real board's entry, `hyp` the newest HYP_KEEP
-- hypothetical boards' entries, oldest first.
local _cache = { live = nil, hyp = {} }

function SetupEval.clear_cache()
    _cache = { live = nil, hyp = {} }
end

local function _xz(p)
    if type(p) ~= "table" then
        return nil, nil
    end
    return p[1] or p.x, p[3] or p.z
end

local function _f(v)
    if type(v) == "number" then
        return string.format("%.3f", v)
    end
    return tostring(v)
end

local function _sorted_keys(t)
    local ks = {}
    for k in pairs(t or {}) do
        ks[#ks + 1] = k
    end
    table.sort(ks, function(a, b)
        return tostring(a) < tostring(b)
    end)
    return ks
end

---Everything the fields depend on, as a string: the bounds, the zone radius,
---the grid, every terrain piece (guid, position, footprint rotation, each
---region's kind, vertex count and first vertex -- so a re-registered piece in
---a new pose differs even when its entry lacks a rotation), every husk and
---unit (position, active, guid, radius override, Bridge's cached radius).
---Mirrors the idea of Movement._path_env with values, not identities.
---@return string
function SetupEval.board_signature()
    local p = {}
    local bb = Config.BATTLEFIELD_BOUNDS
    p[#p + 1] = _f(bb.min_x) .. "," .. _f(bb.max_x) .. "," .. _f(bb.min_z) .. "," .. _f(bb.max_z)
    p[#p + 1] = _f(Config.DEPLOYMENT_ZONE_RADIUS)
        .. ","
        .. _f(SetupEval.GRID)
        .. ","
        .. _f(Config.SCALE_FACTOR)
        .. ","
        .. tostring(SetupEval.EXTRA_EDGES)
    p[#p + 1] = _f(Placement and Placement.HUSK_BASE_RADIUS)
    p[#p + 1] = "T"
    for _, e in ipairs(State.terrain_pieces or {}) do
        local x, z = _xz(e.position)
        local fp = e.footprint
        p[#p + 1] = tostring(e.guid) .. "@" .. _f(x) .. "," .. _f(z) .. "," .. _f(fp and fp.rotation_y)
        for _, r in ipairs(e.regions or {}) do
            local v = r.polygon and r.polygon[1]
            p[#p + 1] = tostring(r.kind)
                .. ":"
                .. tostring(r.polygon and #r.polygon)
                .. ":"
                .. _f(v and v[1])
                .. ","
                .. _f(v and v[2])
        end
    end
    local cache = Bridge and type(Bridge._base_radius_cache) == "table" and Bridge._base_radius_cache or nil
    for _, tag in ipairs({ "H", "U" }) do
        local t = (tag == "H") and State.husks or State.units
        p[#p + 1] = tag
        for _, id in ipairs(_sorted_keys(t)) do
            local m = t[id]
            if type(m) == "table" then
                local x, z = _xz(m.position)
                p[#p + 1] = tostring(id)
                    .. "@"
                    .. _f(x)
                    .. ","
                    .. _f(z)
                    .. ","
                    .. tostring(m.active)
                    .. ","
                    .. tostring(m.guid)
                    .. ","
                    .. _f(m.base_radius)
                    .. ","
                    .. _f(cache and m.guid and cache[m.guid])
            end
        end
    end
    return table.concat(p, "|")
end

local function _is_hyp(sig)
    return string.find(sig, SetupEval.HYP_GUID, 1, true) ~= nil
end

---(Re)file entry `e` under its signature.
local function _put(e)
    if _is_hyp(e.sig) then
        local h = _cache.hyp
        for i = #h, 1, -1 do
            if h[i].sig == e.sig then
                table.remove(h, i)
            end
        end
        h[#h + 1] = e
        while #h > SetupEval.HYP_KEEP do
            table.remove(h, 1)
        end
    else
        _cache.live = e
    end
end

---The cache entry of board signature `sig` (a new, empty one when none).
local function _entry(sig)
    local l = _cache.live
    if l and l.sig == sig then
        return l
    end
    for _, e in ipairs(_cache.hyp) do
        if e.sig == sig then
            return e
        end
    end
    local e = { sig = sig, legal = {}, fields = {}, snaps = {}, races = {}, lines = {} }
    _put(e)
    return e
end

local function _sync_cache()
    return _entry(SetupEval.board_signature())
end

-- =========================================================
-- The lattice
-- =========================================================

---Lattice shape: origin, size and cell count.
local function _lattice()
    local bb = Config.BATTLEFIELD_BOUNDS
    local g = SetupEval.GRID
    local nx = math.floor((bb.max_x - bb.min_x) / g + 0.5) + 1
    local nz = math.floor((bb.max_z - bb.min_z) / g + 0.5) + 1
    return bb.min_x, bb.min_z, g, nx, nz
end

-- =========================================================
-- The resumable builder (S192 fix round)
-- =========================================================
--
-- Every legality grid and reach field is built by ONE resumable job, so the
-- synchronous reads (SetupEval.reach_field and everything above it) and the
-- bot's frame-sliced searches compute exactly the same numbers. A job is
-- advanced by SetupEval.job_step(job, ops) in WORK UNITS ("ops", about one
-- waypoint_ok call of the lattice each in plain Lua; SetupEval.COST) and
-- stops at the first unit that would pass the budget -- never before its
-- first unit, so every step makes progress.
--
-- A hypothetical board (a piece added by `opts.enter`, Bot.setup_with_piece)
-- with `opts.base_legal` (the board WITHOUT the piece's grids) recomputes
-- only the lattice cells near the piece's regions: a cell's waypoint_ok
-- reads bounds, models and the tall / short regions it overlaps, and adding
-- a piece only adds regions, so a cell whose base cannot reach the new
-- regions' box keeps its answer exactly.

local _edges_run

---Work units per primitive (plain Lua 5.4, os.clock, S192 fix round): one
---lattice waypoint_ok ~1.6 us = 1 op; one Dijkstra pop with its eight
---relaxations ~1.3 us; one seed-scan cell ~0.15 us; a board signature (two
---pieces) ~16 us; one entry to a hypothetical scope (the copied list, the
---registered piece, the predicates) ~70 us; copying a base grid ~25 us.
SetupEval.COST = { cell = 1, pop = 0.8, seed = 0.1, sig = 10, enter = 45, copy = 15, edge = 0.1, seg = 15 }

---Counters for probes and the per-slice cost specs (never reset by the
---evaluator itself).
SetupEval.stats = {
    cells = 0,
    pops = 0,
    seeds = 0,
    sigs = 0,
    enters = 0,
    jobs = 0,
    segs = 0,
    -- reads computed (memo misses): husk races, lines, snapshots
    races = 0,
    lines = 0,
    snaps = 0,
}

local function _grid_key(radius)
    return _f(radius)
end

local function _field_key(corner, radius)
    return tostring(corner) .. "|" .. _f(radius)
end

---The box of the hypothetical piece's regions (every vertex of every
---region), or false when the piece has no region (nothing to patch), or nil
---when no hypothetical piece is registered.
local function _hyp_box()
    local box = nil
    for _, e in ipairs(State.terrain_pieces or {}) do
        if e.guid == SetupEval.HYP_GUID then
            box = false
            for _, r in ipairs(e.regions or {}) do
                for _, v in ipairs(r.polygon or {}) do
                    if not box then
                        box = { x0 = v[1], x1 = v[1], z0 = v[2], z1 = v[2] }
                    else
                        box.x0, box.x1 = math.min(box.x0, v[1]), math.max(box.x1, v[1])
                        box.z0, box.z1 = math.min(box.z0, v[2]), math.max(box.z1, v[2])
                    end
                end
            end
        end
    end
    return box
end

---The reach field object over `dist` (see SetupEval.reach_field).
local function _make_field(corner_idx, radius, dist)
    local x0, z0, g, nx, nz = _lattice()
    local reached = 0
    for _ in pairs(dist) do
        reached = reached + 1
    end
    local field = {
        corner = corner_idx,
        radius = radius,
        dist = dist,
        reached = reached,
        x0 = x0,
        z0 = z0,
        grid = g,
        nx = nx,
        nz = nz,
    }
    function field.at(x, z)
        if type(x) ~= "number" or type(z) ~= "number" then
            return nil
        end
        local fx, fz = (x - x0) / g, (z - z0) / g
        local ix0, iz0 = math.floor(fx), math.floor(fz)
        local best = nil
        for iz = iz0, iz0 + 1 do
            if iz >= 0 and iz < nz then
                for ix = ix0, ix0 + 1 do
                    if ix >= 0 and ix < nx then
                        local d = dist[iz * nx + ix + 1]
                        if d then
                            local ex, ez = (fx - ix) * g, (fz - iz) * g
                            local v = d + math.sqrt(ex * ex + ez * ez)
                            if best == nil or v < best then
                                best = v
                            end
                        end
                    end
                end
            end
        end
        return best
    end
    return field
end

-- ---- the extra edges (S192 fix round, R8) ----
--
-- The 8-connected lattice misses a gap a hair wider than the base: the
-- legal centres in it form a sliver narrower than the lattice, so no cell
-- lands in it, and a diagonal step past an illegal corner cell is refused
-- even when the base's sweep clears the corner. So, wherever the lattice's
-- own steps between two legal cells are blocked, the straight move between
-- them is judged by the engine's own move predicate (the segment predicate
-- of Movement._find_path_predicates: line of effect and the swept base,
-- exactly what a move's path is held to), for the four diagonals and the
-- eight knight steps (16 directions with the orthogonals). A segment that
-- passes is an edge of its length. Only cells next to an obstacle need a
-- test: where every cell between the two is legal the lattice already
-- connects them (by at most 8% more).

---The extra edges on (false: the plain 8-connected lattice, before R8).
SetupEval.EXTRA_EDGES = true

local EDGE_DIRS = {
    { 1, 1 },
    { 1, -1 },
    { -1, 1 },
    { -1, -1 },
    { 1, 2 },
    { 2, 1 },
    { 2, -1 },
    { 1, -2 },
    { -1, -2 },
    { -2, -1 },
    { -2, 1 },
    { -1, 2 },
}

---Advance grid `G`'s edge pass (cursor G.ek over G.ecells or every cell,
---direction G.ed) from `spent` units up to `ops`, inside the board's scope.
---Returns the units spent.
_edges_run = function(G, r, ops, spent)
    local C = SetupEval.COST
    local S = SetupEval.stats
    local x0, z0, g, nx, nz = _lattice()
    local legal, edges, ecells = G.legal, G.edges, G.ecells
    local total = ecells and #ecells or nx * nz
    local seg_ok = nil
    while G.ek <= total do
        local idx = ecells and ecells[G.ek] or G.ek
        if legal[idx] then
            local i0 = idx - 1
            local ix, iz = i0 % nx, math.floor(i0 / nx)
            while G.ed <= #EDGE_DIRS do
                if spent > 0 and spent + C.edge + C.seg > ops then
                    return spent
                end
                local dir = EDGE_DIRS[G.ed]
                G.ed = G.ed + 1
                spent = spent + C.edge
                local dx, dz = dir[1], dir[2]
                local jx, jz = ix + dx, iz + dz
                if jx >= 0 and jx < nx and jz >= 0 and jz < nz and legal[jz * nx + jx + 1] then
                    -- every cell of the box between the two, the ends aside
                    local open = true
                    local sx, sz = (dx > 0) and 1 or -1, (dz > 0) and 1 or -1
                    for ax = 0, dx * sx do
                        for az = 0, dz * sz do
                            if not ((ax == 0 and az == 0) or (ax == dx * sx and az == dz * sz)) then
                                if not legal[(iz + az * sz) * nx + ix + ax * sx + 1] then
                                    open = false
                                end
                            end
                        end
                    end
                    if not open then
                        if not seg_ok then
                            seg_ok = Movement._find_path_predicates(r, nil, {})
                        end
                        spent = spent + C.seg
                        S.segs = S.segs + 1
                        if seg_ok({ x0 + ix * g, 0, z0 + iz * g }, { x0 + jx * g, 0, z0 + jz * g }) then
                            local e = edges[idx]
                            if not e then
                                e = {}
                                edges[idx] = e
                            end
                            e[#e + 1] = jz * nx + jx + 1
                            e[#e + 1] = g * math.sqrt(dx * dx + dz * dz)
                        end
                    end
                end
            end
        else
            spent = spent + C.edge
        end
        G.ed = 1
        G.ek = G.ek + 1
    end
    return spent
end

-- ---- the resumable Dijkstra (flat binary heap, lazy deletion) ----

local function _heap_push(D, k, v)
    local hk, hv = D.hk, D.hv
    D.hn = D.hn + 1
    local i = D.hn
    while i > 1 do
        local pi = math.floor(i / 2)
        if hk[pi] <= k then
            break
        end
        hk[i], hv[i] = hk[pi], hv[pi]
        i = pi
    end
    hk[i], hv[i] = k, v
end

local function _heap_pop(D)
    local hk, hv, hn = D.hk, D.hv, D.hn
    local k, v = hk[1], hv[1]
    local lk, lv = hk[hn], hv[hn]
    hk[hn], hv[hn] = nil, nil
    hn = hn - 1
    D.hn = hn
    if hn > 0 then
        local i = 1
        while true do
            local l = 2 * i
            if l > hn then
                break
            end
            local r = l + 1
            if r <= hn and hk[r] < hk[l] then
                l = r
            end
            if hk[l] >= lk then
                break
            end
            hk[i], hv[i] = hk[l], hv[l]
            i = l
        end
        hk[i], hv[i] = lk, lv
    end
    return k, v
end

---A Dijkstra of `corner`'s zone over grid `legal`, not yet run. Seeds: every
---legal cell where a base of `radius` lies WHOLLY inside the zone (centre
---within DEPLOYMENT_ZONE_RADIUS - radius of the corner: deployment's own
---test, Bridge's zone check), at distance 0.
local function _dij_new(corner, radius, grid)
    local cc = Config.DEPLOYMENT_CORNERS[corner]
    local lim = Config.DEPLOYMENT_ZONE_RADIUS - radius
    return {
        legal = grid.legal,
        edges = grid.edges or {},
        dist = {},
        hk = {},
        hv = {},
        hn = 0,
        k = 1,
        seeding = cc ~= nil and lim >= 0,
        cx = cc and cc[1],
        cz = cc and cc[3],
        lim2 = (lim >= 0) and (lim * lim + 1e-9) or -1,
    }
end

---Advance Dijkstra `D` from `used` units spent in this step up to `ops`
---(at least one unit when `used` is 0). Returns the units spent and whether
---it is finished.
local function _dij_run(D, ops, used)
    local C = SetupEval.COST
    local S = SetupEval.stats
    local x0, z0, g, nx, nz = _lattice()
    local legal, dist, edges = D.legal, D.dist, D.edges
    if D.seeding then
        local n = nx * nz
        while D.k <= n do
            if used > 0 and used + C.seed > ops then
                return used, false
            end
            local idx = D.k
            D.k = idx + 1
            used = used + C.seed
            S.seeds = S.seeds + 1
            if legal[idx] then
                local i0 = idx - 1
                local dx, dz = x0 + (i0 % nx) * g - D.cx, z0 + math.floor(i0 / nx) * g - D.cz
                if dx * dx + dz * dz <= D.lim2 then
                    dist[idx] = 0
                    _heap_push(D, 0, idx)
                end
            end
        end
        D.seeding = false
    end
    local diag = g * SQRT2
    while D.hn > 0 do
        if used > 0 and used + C.pop > ops then
            return used, false
        end
        used = used + C.pop
        S.pops = S.pops + 1
        local d, idx = _heap_pop(D)
        if d <= dist[idx] then
            local i0 = idx - 1
            local ix = i0 % nx
            local iz = math.floor(i0 / nx)
            for ddz = -1, 1 do
                local jz = iz + ddz
                if jz >= 0 and jz < nz then
                    for ddx = -1, 1 do
                        local jx = ix + ddx
                        if (ddx ~= 0 or ddz ~= 0) and jx >= 0 and jx < nx then
                            local j = jz * nx + jx + 1
                            if legal[j] then
                                local step = g
                                local ok = true
                                if ddx ~= 0 and ddz ~= 0 then
                                    step = diag
                                    ok = legal[iz * nx + jx + 1] and legal[jz * nx + ix + 1]
                                end
                                if ok then
                                    local nd = d + step
                                    local old = dist[j]
                                    if old == nil or nd < old - 1e-12 then
                                        dist[j] = nd
                                        _heap_push(D, nd, j)
                                    end
                                end
                            end
                        end
                    end
                end
            end
            local sp = edges[idx]
            if sp then
                for k = 1, #sp, 2 do
                    local j = sp[k]
                    local nd = d + sp[k + 1]
                    local old = dist[j]
                    if old == nil or nd < old - 1e-12 then
                        dist[j] = nd
                        _heap_push(D, nd, j)
                    end
                end
            end
        end
    end
    return used, true
end

---A job that builds the reach fields `want` ({ {corner, radius}... }) and
---the legality grids they need, on the board `opts.enter` shows (nil: the
---board as it stands). `opts.enter(fn)` runs `fn` with the board in place
---and returns its results, raising on a fault. `opts.base_legal` ({ [radius
---key] = grid }, a SetupEval.job's `entry.legal` for the board without the
---hypothetical piece) turns on the patch. Run it with SetupEval.job_step;
---once done, `job.entry` is the board's cache entry (fields, legal grids).
---@param want table[]
---@param opts table|nil { enter, base_legal }
---@return table job
function SetupEval.job(want, opts)
    opts = opts or {}
    SetupEval.stats.jobs = SetupEval.stats.jobs + 1
    return { want = want, enter = opts.enter, base_legal = opts.base_legal, stage = "sig", spent = 0 }
end

---The largest work a job step can do before it checks its budget (a
---scope entry plus a signature, or a grid copy plus a scope entry and a cell).
---@return number
function SetupEval.max_unit()
    local C = SetupEval.COST
    return C.enter + math.max(C.sig, C.copy + C.cell)
end

local function _in_scope(job, fn)
    if job.enter then
        SetupEval.stats.enters = SetupEval.stats.enters + 1
        return job.enter(fn)
    end
    return fn()
end

---Advance `job` by at most `ops` work units (always at least one unit of
---progress; the largest single unit is SetupEval.max_unit(), so a caller
---that steps a job only with that much room never passes its own budget).
---Returns done, units used. Faults (in `enter` or the readers) propagate:
---the caller's pcall decides what a fault means.
---@param job table from SetupEval.job
---@param ops number
---@return boolean done
---@return number spent
function SetupEval.job_step(job, ops)
    local C = SetupEval.COST
    local S = SetupEval.stats
    local spent = 0
    local function room(cost)
        return spent == 0 or spent + cost <= ops
    end
    while job.stage ~= "done" do
        local stage = job.stage
        if stage == "sig" then
            local cost = C.sig + (job.enter and C.enter or 0)
            if not room(cost) then
                break
            end
            _in_scope(job, function()
                job.sig = SetupEval.board_signature()
                if job.enter and job.base_legal then
                    job.box = _hyp_box()
                end
            end)
            S.sigs = S.sigs + 1
            spent = spent + cost
            job.entry = _entry(job.sig)
            local radii, rseen, fneed, fseen = {}, {}, {}, {}
            for _, w in ipairs(job.want) do
                local fk = _field_key(w[1], w[2])
                if not job.entry.fields[fk] and not fseen[fk] then
                    fseen[fk] = true
                    fneed[#fneed + 1] = { corner = w[1], radius = w[2], key = fk }
                    local rk = _grid_key(w[2])
                    if not job.entry.legal[rk] and not rseen[rk] then
                        rseen[rk] = true
                        radii[#radii + 1] = w[2]
                    end
                end
            end
            job.radii, job.ri, job.fneed, job.fi = radii, 1, fneed, 1
            job.stage = "legal"
        elseif stage == "legal" then
            local r = job.radii[job.ri]
            if r == nil then
                job.stage = "dij"
            else
                local x0, z0, g, nx, nz = _lattice()
                local G = job.G
                if not G then
                    if not room(C.copy + C.cell + (job.enter and C.enter or 0)) then
                        break
                    end
                    G = { radius = r, rk = _grid_key(r), legal = {}, k = 1 }
                    local base = job.base_legal and job.base_legal[G.rk]
                    if base and job.box ~= nil and base.nx == nx and base.nz == nz then
                        for i = 1, nx * nz do
                            G.legal[i] = base.legal[i]
                        end
                        spent = spent + C.copy
                        local cells = {}
                        local b = job.box
                        if b then
                            local m = r + g
                            local ix_lo = math.max(0, math.floor((b.x0 - m - x0) / g))
                            local ix_hi = math.min(nx - 1, math.ceil((b.x1 + m - x0) / g))
                            local iz_lo = math.max(0, math.floor((b.z0 - m - z0) / g))
                            local iz_hi = math.min(nz - 1, math.ceil((b.z1 + m - z0) / g))
                            for iz = iz_lo, iz_hi do
                                for ix = ix_lo, ix_hi do
                                    cells[#cells + 1] = iz * nx + ix + 1
                                end
                            end
                        end
                        G.cells = cells
                    end
                    job.G = G
                end
                local total = G.cells and #G.cells or nx * nz
                if G.k <= total then
                    if not room(C.cell + (job.enter and C.enter or 0)) then
                        break
                    end
                    spent = spent + (job.enter and C.enter or 0)
                    _in_scope(job, function()
                        local _, waypoint_ok = Movement._find_path_predicates(r, nil, {})
                        local p = { 0, 0, 0 }
                        local cells = G.cells
                        while G.k <= total do
                            if spent > 0 and spent + C.cell > ops then
                                break
                            end
                            local idx = cells and cells[G.k] or G.k
                            local i0 = idx - 1
                            p[1] = x0 + (i0 % nx) * g
                            p[3] = z0 + math.floor(i0 / nx) * g
                            G.legal[idx] = waypoint_ok(p) and true or false
                            G.k = G.k + 1
                            spent = spent + C.cell
                            S.cells = S.cells + 1
                        end
                    end)
                end
                if G.k <= total then
                    break
                end
                -- the extra edges (R8): set up once the grid is complete
                if G.ecells == nil then
                    local base = job.base_legal and job.base_legal[G.rk]
                    G.edges, G.ek, G.ed = {}, 1, 1
                    if G.cells and base and base.edges then
                        for i, e in pairs(base.edges) do
                            G.edges[i] = e
                        end
                        local ecells = {}
                        local b = job.box
                        if b then
                            local m = r + 3 * g
                            local ix_lo = math.max(0, math.floor((b.x0 - m - x0) / g))
                            local ix_hi = math.min(nx - 1, math.ceil((b.x1 + m - x0) / g))
                            local iz_lo = math.max(0, math.floor((b.z0 - m - z0) / g))
                            local iz_hi = math.min(nz - 1, math.ceil((b.z1 + m - z0) / g))
                            for iz = iz_lo, iz_hi do
                                for ix = ix_lo, ix_hi do
                                    local idx = iz * nx + ix + 1
                                    ecells[#ecells + 1] = idx
                                    G.edges[idx] = nil
                                end
                            end
                        end
                        G.ecells = ecells
                    else
                        G.ecells = false
                    end
                end
                local etotal = G.ecells and #G.ecells or nx * nz
                if not SetupEval.EXTRA_EDGES then
                    G.ek = etotal + 1
                end
                if G.ek <= etotal then
                    if not room(C.edge + (job.enter and C.enter or 0)) then
                        break
                    end
                    spent = spent + (job.enter and C.enter or 0)
                    _in_scope(job, function()
                        spent = _edges_run(G, r, ops, spent)
                    end)
                end
                if G.ek > etotal then
                    job.entry.legal[G.rk] = { legal = G.legal, nx = nx, nz = nz, edges = G.edges }
                    job.G = nil
                    job.ri = job.ri + 1
                else
                    break
                end
            end
        else -- "dij"
            local w = job.fneed[job.fi]
            if w == nil then
                _put(job.entry)
                job.stage = "done"
            else
                local D = job.D
                if not D then
                    D = _dij_new(w.corner, w.radius, job.entry.legal[_grid_key(w.radius)])
                    job.D = D
                end
                local fin
                spent, fin = _dij_run(D, ops, spent)
                if fin then
                    job.entry.fields[w.key] = _make_field(w.corner, w.radius, D.dist)
                    job.D = nil
                    job.fi = job.fi + 1
                else
                    break
                end
            end
        end
    end
    job.spent = job.spent + spent
    return job.stage == "done", spent
end

---(Re)file a job's finished cache entry `entry` (job.entry) under its
---board signature, so a read on that board is served from it even when
---another reader cycled the cache meanwhile.
---@param entry table
function SetupEval.keep(entry)
    if type(entry) == "table" and type(entry.sig) == "string" then
        _put(entry)
    end
end

---Are the fields `want` ({ {corner, radius}... }) of the board as it stands
---already built (a read serves them from the cache)?
---@param want table[]
---@return boolean
function SetupEval.ready(want)
    local e = _sync_cache()
    for _, w in ipairs(want) do
        if not e.fields[_field_key(w[1], w[2])] then
            return false
        end
    end
    return true
end

---The reach field of `corner_idx` for a base of `radius` (default LARGE_BASE).
---field.at(x, z) -> path inches from the zone to (x, z), or nil when no
---reached lattice cell surrounds it: the least of (cell distance + straight
---inches from the cell to the point) over the up-to-four cells around the
---point. A point on a lattice cell reads that cell exactly. The point's own
---legality is NOT judged off-grid. Also field.dist (index -> inches),
---field.nx / nz / x0 / z0 / grid, field.reached (cells with a distance).
---@param corner_idx integer
---@param radius number|nil
---@return table field
function SetupEval.reach_field(corner_idx, radius)
    radius = radius or SetupEval.LARGE_BASE
    local key = _field_key(corner_idx, radius)
    local field = _sync_cache().fields[key]
    if field then
        return field
    end
    local job = SetupEval.job({ { corner_idx, radius } })
    SetupEval.job_step(job, math.huge)
    return job.entry.fields[key]
end

-- =========================================================
-- Husks
-- =========================================================

---A husk's radius as the move predicates read it (a guid-less husk is
---Placement.HUSK_BASE_RADIUS; one with a guid goes through
---Movement.base_radius_of, as Movement._search_predicates does).
local function _husk_radius(h)
    if h.guid and h.guid ~= "" then
        return Movement.base_radius_of(h)
    end
    return (Placement and Placement.HUSK_BASE_RADIUS) or 0.4
end

---Path inches from the field's zone to the point where the base's rim
---touches the husk's rim: least over the cells near the husk of (cell
---distance + the straight inches still to close to touching).
local function _reach_husk(field, hx, hz, reach)
    local g = field.grid
    local span = reach + 1.5 * g
    local ix_lo = math.max(0, math.floor((hx - span - field.x0) / g))
    local ix_hi = math.min(field.nx - 1, math.ceil((hx + span - field.x0) / g))
    local iz_lo = math.max(0, math.floor((hz - span - field.z0) / g))
    local iz_hi = math.min(field.nz - 1, math.ceil((hz + span - field.z0) / g))
    local best = nil
    local dist, nx = field.dist, field.nx
    for iz = iz_lo, iz_hi do
        for ix = ix_lo, ix_hi do
            local d = dist[iz * nx + ix + 1]
            if d then
                local ex, ez = field.x0 + ix * g - hx, field.z0 + iz * g - hz
                local gap = math.sqrt(ex * ex + ez * ez)
                if gap <= span then
                    local v = d + math.max(0, gap - reach)
                    if best == nil or v < best then
                        best = v
                    end
                end
            end
        end
    end
    return best
end

---Nearest point of polygon `poly` ({{x, z}...}) to (px, pz), and the
---distance (0 inside).
local function _nearest_on_polygon(poly, px, pz)
    local n = #poly
    if n == 0 then
        return nil
    end
    local inside = false
    local bx, bz, bd = nil, nil, math.huge
    for i = 1, n do
        local a, b = poly[i], poly[(i % n) + 1]
        local ax, az, qx, qz = a[1], a[2], b[1], b[2]
        if (az > pz) ~= (qz > pz) and px < (qx - ax) * (pz - az) / (qz - az) + ax then
            inside = not inside
        end
        local dx, dz = qx - ax, qz - az
        local len2 = dx * dx + dz * dz
        local t = 0
        if len2 > 0 then
            t = ((px - ax) * dx + (pz - az) * dz) / len2
            t = math.max(0, math.min(1, t))
        end
        local cx, cz = ax + t * dx, az + t * dz
        local d = math.sqrt((cx - px) ^ 2 + (cz - pz) ^ 2)
        if d < bd then
            bx, bz, bd = cx, cz, d
        end
    end
    if inside then
        return px, pz, 0
    end
    return bx, bz, bd
end

---hold[c] for one husk: a tall or short region (the kinds a base cannot
---stand on and that the rules treat as terrain to fight from -- the engine
---has no separate "cover" kind: regions are only "tall" or "short",
---terrain.lua Terrain._world_regions_from_card / movement.lua KIND_TALL_OR_SHORT)
---whose nearest point is within HOLD_RANGE of the husk's rim and lies within
---HOLD_COS of the direction from the husk to corner c's centre.
local function _hold(hx, hz, hr)
    local out = { [1] = false, [2] = false, [3] = false, [4] = false }
    local limit = SetupEval.HOLD_RANGE + hr
    for _, e in ipairs(State.terrain_pieces or {}) do
        for _, r in ipairs(e.regions or {}) do
            if (r.kind == "tall" or r.kind == "short") and type(r.polygon) == "table" then
                local qx, qz, d = _nearest_on_polygon(r.polygon, hx, hz)
                if qx and d <= limit and d > 0 then
                    local vx, vz = (qx - hx) / d, (qz - hz) / d
                    for c, cc in ipairs(Config.DEPLOYMENT_CORNERS) do
                        local wx, wz = cc[1] - hx, cc[3] - hz
                        local wl = math.sqrt(wx * wx + wz * wz)
                        if wl > 0 and (vx * wx + vz * wz) / wl >= SetupEval.HOLD_COS then
                            out[c] = true
                        end
                    end
                end
            end
        end
    end
    return out
end

---The active husks on the table, sorted by id: { id, x, z, r, h }.
local function _husks()
    local out = {}
    for _, id in ipairs(_sorted_keys(State.husks)) do
        local h = State.husks[id]
        if type(h) == "table" and h.active ~= false then
            local x, z = _xz(h.position)
            if type(x) == "number" and type(z) == "number" then
                out[#out + 1] = { id = id, x = x, z = z, r = _husk_radius(h), h = h }
            end
        end
    end
    return out
end

local _husk_race

---One row per active husk (State.husks, sorted by id):
---{ id, pos = {x, z}, dist = { [c] = path inches from corner c's zone to
---the base touching the husk, or nil }, first = the corner with the least
---dist (lowest index on a tie; nil when none reaches), margin = second-best
---minus best (nil when fewer than two reach), race = { [c] = dist[opp] -
---dist[c] (positive: c gets there first; +/- W.race_cap when only one side
---reaches, 0 when neither) }, hold = { [c] = bool } }.
---@param opts table|nil { radius = base radius (default LARGE_BASE) }
---@return table[]
function SetupEval.husk_race(opts)
    opts = opts or {}
    local radius = opts.radius or SetupEval.LARGE_BASE
    -- S192 fix round: memoised per board, radius and the weights it reads;
    -- every caller gets its own copy of the rows.
    local e = _sync_cache()
    local mk = table.concat({
        _grid_key(radius),
        _f(SetupEval.W.race_cap),
        _f(SetupEval.HOLD_RANGE),
        _f(SetupEval.HOLD_COS),
    }, ",")
    if not e.races[mk] then
        SetupEval.stats.races = SetupEval.stats.races + 1
        e.races[mk] = _husk_race(radius)
    end
    local out = {}
    for i, row in ipairs(e.races[mk]) do
        local c = {}
        for k, v in pairs(row) do
            if type(v) == "table" then
                local t = {}
                for k2, v2 in pairs(v) do
                    t[k2] = v2
                end
                c[k] = t
            else
                c[k] = v
            end
        end
        out[i] = c
    end
    return out
end

_husk_race = function(radius)
    local fields = {}
    for c = 1, #Config.DEPLOYMENT_CORNERS do
        fields[c] = SetupEval.reach_field(c, radius)
    end
    local cap = SetupEval.W.race_cap
    local rows = {}
    for _, hk in ipairs(_husks()) do
        local reach = radius + hk.r
        local dist = {}
        local first, best, second = nil, nil, nil
        for c = 1, #fields do
            local d = _reach_husk(fields[c], hk.x, hk.z, reach)
            dist[c] = d
            if d ~= nil then
                if best == nil or d < best then
                    second = best
                    best, first = d, c
                elseif second == nil or d < second then
                    second = d
                end
            end
        end
        local race = {}
        for c = 1, #fields do
            local mine, theirs = dist[c], dist[OPPOSITE[c]]
            if mine and theirs then
                race[c] = theirs - mine
            elseif mine then
                race[c] = cap
            elseif theirs then
                race[c] = -cap
            else
                race[c] = 0
            end
        end
        rows[#rows + 1] = {
            id = hk.id,
            pos = { x = hk.x, z = hk.z },
            dist = dist,
            first = first,
            margin = (best and second) and (second - best) or nil,
            race = race,
            hold = _hold(hk.x, hk.z, hk.r),
        }
    end
    return rows
end

-- =========================================================
-- Lines and exit room
-- =========================================================

local _exit_norm = {}

---The open-board exit room: lattice cells within ZONE + EXIT_RANGE straight
---inches of corner 1's centre and inside the bounds (radius ignored). The
---normaliser for the exit term.
function SetupEval.exit_norm()
    local x0, z0, g, nx, nz = _lattice()
    local key = _f(x0) .. _f(z0) .. _f(g) .. nx .. "x" .. nz .. _f(SetupEval.EXIT_RANGE)
    if _exit_norm[key] then
        return _exit_norm[key]
    end
    local cc = Config.DEPLOYMENT_CORNERS[1]
    local lim = Config.DEPLOYMENT_ZONE_RADIUS + SetupEval.EXIT_RANGE
    local n = 0
    for iz = 0, nz - 1 do
        for ix = 0, nx - 1 do
            local dx, dz = x0 + ix * g - cc[1], z0 + iz * g - cc[3]
            if dx * dx + dz * dz <= lim * lim then
                n = n + 1
            end
        end
    end
    _exit_norm[key] = math.max(1, n)
    return _exit_norm[key]
end

local _lines

---{ blocked_husks = { husk ids whose straight line from the OPPOSITE
---corner's centre to the husk centre crosses tall terrain
---(Terrain.segment_blocked_by_region, kinds { tall }, the line-of-effect
---region kind) }, exit_room = reachable lattice cells within EXIT_RANGE path
---inches of corner_idx's zone (zone cells included) for a base of
---opts.radius (default LARGE_BASE) }.
---@param corner_idx integer
---@param opts table|nil { radius }
---@return table
function SetupEval.lines(corner_idx, opts)
    opts = opts or {}
    local radius = opts.radius or SetupEval.LARGE_BASE
    -- S192 fix round: memoised per board, corner, radius and EXIT_RANGE; a copy each call.
    local e = _sync_cache()
    local mk = tostring(corner_idx) .. "," .. _grid_key(radius) .. "," .. _f(SetupEval.EXIT_RANGE)
    local m = e.lines[mk]
    if not m then
        SetupEval.stats.lines = SetupEval.stats.lines + 1
        m = _lines(corner_idx, radius)
        e.lines[mk] = m
    end
    local blocked = {}
    for i, id in ipairs(m.blocked_husks) do
        blocked[i] = id
    end
    return { blocked_husks = blocked, exit_room = m.exit_room }
end

_lines = function(corner_idx, radius)
    local blocked = {}
    local oc = Config.DEPLOYMENT_CORNERS[OPPOSITE[corner_idx] or 0]
    if oc and Terrain and Terrain.segment_blocked_by_region then
        local a = { oc[1], 0, oc[3] }
        for _, hk in ipairs(_husks()) do
            if Terrain.segment_blocked_by_region(a, { hk.x, 0, hk.z }, KIND_TALL) then
                blocked[#blocked + 1] = hk.id
            end
        end
    end
    local field = SetupEval.reach_field(corner_idx, radius)
    local room = 0
    local lim = SetupEval.EXIT_RANGE + 1e-9
    for _, d in pairs(field.dist) do
        if d <= lim then
            room = room + 1
        end
    end
    return { blocked_husks = blocked, exit_room = room }
end

-- =========================================================
-- Corner value
-- =========================================================

---The value of deploying at `corner_idx` (higher = better), with its terms
---(see SetupEval.W for each). opts: { radius = base radius (default
---LARGE_BASE), race = a SetupEval.husk_race result to reuse }.
---@param corner_idx integer
---@param opts table|nil
---@return number value
---@return table terms { race, hold, exit, lines, exit_room, exit_room_opp, blocked, blocked_opp }
function SetupEval.corner_value(corner_idx, opts)
    opts = opts or {}
    local W = SetupEval.W
    local opp = OPPOSITE[corner_idx]
    local rows = opts.race or SetupEval.husk_race({ radius = opts.radius })
    local race, hold = 0, 0
    for _, r in ipairs(rows) do
        local v = r.race[corner_idx] or 0
        race = race + math.max(-W.race_cap, math.min(W.race_cap, v))
        hold = hold + ((r.hold[corner_idx] and 1) or 0) - ((opp and r.hold[opp] and 1) or 0)
    end
    local mine = SetupEval.lines(corner_idx, { radius = opts.radius })
    local theirs = opp and SetupEval.lines(opp, { radius = opts.radius }) or { blocked_husks = {}, exit_room = 0 }
    local terms = {
        race = W.race * race,
        hold = W.hold * hold,
        exit = W.exit * (mine.exit_room - theirs.exit_room) / SetupEval.exit_norm(),
        lines = W.lines * (#mine.blocked_husks - #theirs.blocked_husks),
        exit_room = mine.exit_room,
        exit_room_opp = theirs.exit_room,
        blocked = #mine.blocked_husks,
        blocked_opp = #theirs.blocked_husks,
    }
    local value = terms.race + terms.hold + terms.exit + terms.lines
    return value, terms
end

local function _snap_key(radius)
    local W = SetupEval.W
    return table.concat({
        _grid_key(radius or SetupEval.LARGE_BASE),
        _f(W.race),
        _f(W.race_cap),
        _f(W.hold),
        _f(W.exit),
        _f(W.lines),
        _f(SetupEval.EXIT_RANGE),
        _f(SetupEval.HOLD_RANGE),
        _f(SetupEval.HOLD_COS),
    }, ",")
end

---The memoised SetupEval.snapshot of the board as it stands, or nil when
---none is built yet (a cheap check: one board signature).
---@param opts table|nil { radius }
---@return table|nil
function SetupEval.cached_snapshot(opts)
    return _sync_cache().snaps[_snap_key((opts or {}).radius)]
end

---{ corners = { [1..4] = { value, terms } }, husks = SetupEval.husk_race }.
---@param opts table|nil { radius }
---@return table
function SetupEval.snapshot(opts)
    opts = opts or {}
    -- S192 fix round: memoised per board and radius (the bot reads it at
    -- every setup decision); the result is shared -- read it, never write it.
    local e = _sync_cache()
    local sk = _snap_key(opts.radius)
    if e.snaps[sk] then
        return e.snaps[sk]
    end
    SetupEval.stats.snaps = SetupEval.stats.snaps + 1
    local rows = SetupEval.husk_race({ radius = opts.radius })
    local corners = {}
    for c = 1, #Config.DEPLOYMENT_CORNERS do
        local v, t = SetupEval.corner_value(c, { radius = opts.radius, race = rows })
        corners[c] = { value = v, terms = t }
    end
    local snap = { corners = corners, husks = rows }
    e.snaps[sk] = snap
    return snap
end
