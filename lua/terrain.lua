-- Terrain: terrain state tracking, "on terrain" queries, and terrain skill handlers.
-- Depends on: Config, State, Events, Movement, Combat, EffectRegistry.
-- Phase 2D-3: Boosting, Arcane, Hazardous, Concealing, Obscuring.

Terrain = {}

-- =========================================================
-- Registration
-- =========================================================

-- Default size-category radii (game inches) for legacy `radius=` and `size=` callers
-- when no explicit footprint is provided. Polygon-aware code paths bypass this.
local LEGACY_SIZE_RADIUS = { large = 8.5, medium = 6.5, small = 3.5 }
local LEGACY_DEFAULT_RADIUS = 6.5

---Build a Footprint from a circular-radius approximation centered at `position`.
---Used by legacy callers that pass `radius=` instead of an explicit footprint.
---@param position table {x, y, z}
---@param radius number
---@return Footprint
local function _square_footprint_from_radius(position, radius)
    local r_tts = Movement.to_tts(radius)
    local x, z = position[1], position[3]
    return Geometry.make_footprint({
        { { x - r_tts, z - r_tts }, { x + r_tts, z - r_tts }, { x + r_tts, z + r_tts }, { x - r_tts, z + r_tts } },
    }, { x, z }, 0)
end

---Build a footprint for a terrain piece. Tries probe → OBB fallback → size-default square.
---@param guid string
---@param position table {x, y, z}
---@param size string|nil
---@return Footprint
function Terrain._compute_footprint(guid, position, size)
    local fp = Geometry.probe_footprint(guid, { resolution = 0.25 })
    if fp then
        return fp
    end
    local obj = getObjectFromGUID(guid)
    if obj and obj.getBoundsNormalized then
        local bounds = obj.getBoundsNormalized()
        if bounds and bounds.size and bounds.center then
            local rot = obj.getRotation and obj.getRotation() or { y = 0 }
            return Geometry.obb_footprint(bounds.center, bounds.size, rot.y or 0)
        end
    end
    local r = (size and LEGACY_SIZE_RADIUS[size]) or LEGACY_DEFAULT_RADIUS
    return _square_footprint_from_radius(position or { 0, 0, 0 }, r)
end

---Resolve the regions list for a placed terrain prefab. Card DB schema:
---each terrain card may carry a `texture_variants` list, where each
---variant has `texture_url` + `regions` ({kind, polygon=[[u,v],...]}).
---When a variant's URL matches the placed prefab, its regions are used.
---Returns nil when no variant matches; caller should fall back to
---synthetic regions or pass-through.
---@param card_name string|nil
---@param texture_url string|nil
---@return table|nil regions Variant's normalized region list, or nil.
function Terrain._lookup_card_regions(card_name, texture_url)
    if not CARD_DB or not card_name then
        return nil
    end
    local card = CARD_DB[card_name]
    if not card or card.card_type ~= "terrain" then
        return nil
    end
    local variants = card.texture_variants
    if not variants or not texture_url or texture_url == "" then
        return nil
    end
    for _, variant in ipairs(variants) do
        if variant.texture_url == texture_url and variant.regions and #variant.regions > 0 then
            return variant.regions
        end
    end
    return nil
end

---Resolve the skill list for a terrain card by name only (skills are not
---variant-specific).
---@param card_name string|nil
---@return table|nil skills
function Terrain._lookup_card_skills(card_name)
    if not CARD_DB or not card_name then
        return nil
    end
    local card = CARD_DB[card_name]
    if not card then
        return nil
    end
    return card.skills
end

---Build region polygons in world space from a card's authored normalized
---polygons. Image-space `(u, v)` (origin top-left, x→right, y→down) maps
---to TTS-local `(x, z)` via `x = (u-0.5)*size_x`, `z = (0.5-v)*size_z`.
---Then rotate by piece rotation_y and translate by piece position.
---@param card_regions table[] List of {kind, polygon=[[u,v],...]} from CARD_DB.
---@param size_x number TTS-space x extent of the prefab (inches).
---@param size_z number TTS-space z extent of the prefab (inches).
---@param position table {x, y, z}
---@param rotation_y number Degrees
---@return table[] regions Each {kind, polygon=[[wx,wz],...]} in world coords.
function Terrain._world_regions_from_card(card_regions, size_x, size_z, position, rotation_y)
    if not card_regions or #card_regions == 0 then
        return {}
    end
    local rad = math.rad(rotation_y or 0)
    local cos_r, sin_r = math.cos(rad), math.sin(rad)
    local px, pz = position[1], position[3]
    local out = {}
    for _, region in ipairs(card_regions) do
        local poly = {}
        for _, uv in ipairs(region.polygon or {}) do
            -- Image space → prefab-local XZ. Texture image is mounted on the
            -- flat prefab face such that image-right → -X and image-down →
            -- +Z (when the prefab is at rotation_y = 0 it presents to the
            -- player upside-down relative to the raw image orientation).
            -- Empirically derived from in-TTS verification on Astarian
            -- Pathways pieces — without the negation polygons land 180°
            -- across the piece center.
            local lx = (0.5 - uv[1]) * size_x
            local lz = (uv[2] - 0.5) * size_z
            -- TTS yaw: (lx, lz) -> (lx*cos + lz*sin, -lx*sin + lz*cos)
            local rx = lx * cos_r + lz * sin_r
            local rz = -lx * sin_r + lz * cos_r
            table.insert(poly, { rx + px, rz + pz })
        end
        if #poly >= 3 then
            table.insert(out, {
                kind = region.kind,
                polygon = poly,
                footprint = Geometry.make_footprint({ poly }, { px, pz }, 0),
            })
        end
    end
    return out
end

---Build a synthetic region covering the entire footprint with the given
---kind. Used when a piece carries a `tall_obstacle`/`short_obstacle` TTS
---tag but no card-authored regions — the whole footprint becomes a single
---region of that kind. Returns an empty list when no footprint or kind.
---@param footprint table|nil
---@param kind string|nil "tall" or "short"
---@return table[]
function Terrain._synthetic_region_from_footprint(footprint, kind)
    if not footprint or not footprint.polygons or not kind then
        return {}
    end
    local out = {}
    local origin = footprint.origin or { 0, 0 }
    for _, poly in ipairs(footprint.polygons) do
        local copy = {}
        for _, v in ipairs(poly) do
            table.insert(copy, { v[1], v[2] })
        end
        if #copy >= 3 then
            table.insert(out, {
                kind = kind,
                polygon = copy,
                footprint = Geometry.make_footprint({ copy }, { origin[1], origin[2] }, 0),
            })
        end
    end
    return out
end

---Register a terrain piece in game state and set up skill handlers.
---Accepts either an explicit `footprint` (preferred) or a legacy `radius=` /
---`size=` shape that gets converted to a circle-equivalent square footprint.
---Region resolution priority:
---  1. Explicit `opts.regions` (test fixtures, manual injection)
---  2. Card-DB regions for `opts.card_name` / `opts.texture_url`
---  3. Synthetic full-footprint region from `opts.tag_kind`
---  4. None (pass-through; arbitrated at placement time)
---@param opts table See module doc; supports `regions`, `tag_kind`, `texture_url`, `rotation_y` plus the legacy fields.
function Terrain.register_terrain(opts)
    if not opts or not opts.guid then
        return
    end

    local skills = opts.skills
    if not skills then
        skills = Terrain._lookup_card_skills(opts.card_name)
    end

    local position = opts.position or { 0, 0, 0 }
    local footprint = opts.footprint
    local radius = opts.radius
    if not footprint then
        if radius then
            footprint = _square_footprint_from_radius(position, radius)
        elseif opts.size and LEGACY_SIZE_RADIUS[opts.size] then
            radius = LEGACY_SIZE_RADIUS[opts.size]
            footprint = _square_footprint_from_radius(position, radius)
        else
            footprint = Terrain._compute_footprint(opts.guid, position, opts.size)
            -- Surface a derived radius so legacy callers / specs that read
            -- `entry.radius` keep working when the footprint came from probe/OBB.
            local b = footprint.bounds
            local half_x = (b.max_x - b.min_x) / 2
            local half_z = (b.max_z - b.min_z) / 2
            radius = Movement.from_tts(math.max(half_x, half_z))
        end
    end

    -- Region resolution.
    local regions = opts.regions
    if not regions then
        local card_regions = Terrain._lookup_card_regions(opts.card_name, opts.texture_url)
        if card_regions then
            -- The (u,v) mapping needs the PREFAB's extents, and `footprint`
            -- is world-space: `Geometry.make_footprint` caches the AABB of
            -- already-rotated polygons, so `bounds` on a 16" square turned 45
            -- degrees reads 22.63". Reading that as the prefab size scaled
            -- every authored polygon by the piece's own rotation -- measured
            -- at 40 of Deathshroud Mire's 64 region vertices landing OFF the
            -- piece at 45 degrees, versus 1 at 0 degrees. `placement.lua`
            -- reads the live `obj.getRotation().y`, so a player who spins a
            -- piece while dropping it hits this.
            --
            -- The angle to undo is the footprint's OWN `rotation_y` -- the one
            -- actually baked into its polygons by `probe_footprint` /
            -- `obb_footprint` -- not `opts.rotation_y`, which is only what the
            -- regions get rotated BY. Every production caller passes the same
            -- number for both (placement.lua probes at the drop and re-reads the
            -- live rotation at confirm; debug_overlay probes live), but a
            -- legacy `radius=` square is axis-aligned with rotation_y = 0 no
            -- matter how the piece is turned, and un-rotating that by the
            -- piece's angle would inflate it exactly the way this fix removes.
            local rotation_y = opts.rotation_y or 0
            local baked_rotation = type(footprint.rotation_y) == "number" and footprint.rotation_y or rotation_y
            local size_x, size_z = Geometry.unrotated_extents(footprint, baked_rotation)
            if size_x <= 0 or size_z <= 0 then
                -- Degenerate footprint (no vertices). Fall back to the raw
                -- bounds rather than mapping every polygon onto a point.
                local b = footprint.bounds
                size_x = b.max_x - b.min_x
                size_z = b.max_z - b.min_z
            end
            regions = Terrain._world_regions_from_card(card_regions, size_x, size_z, position, rotation_y)
        end
    end
    if not regions and opts.tag_kind then
        regions = Terrain._synthetic_region_from_footprint(footprint, opts.tag_kind)
    end

    local entry = {
        guid = opts.guid,
        card_name = opts.card_name or "",
        owner = opts.owner or "",
        position = position,
        footprint = footprint,
        radius = radius,
        size = opts.size or nil,
        regions = regions or {},
        texture_url = opts.texture_url or nil,
        skills = skills or {},
    }

    table.insert(State.terrain_pieces, entry)

    -- Register event handlers for terrain skills
    Terrain._register_skill_handlers(entry)
end

-- =========================================================
-- Core queries
-- =========================================================

---Lazily build a square footprint from the legacy `radius` field if a terrain
---entry was registered (or stubbed by tests) without one. Cached on the entry
---so subsequent reads don't reallocate.
---@param entry table
---@return table|nil footprint
function Terrain._ensure_footprint(entry)
    if not entry then
        return nil
    end
    if entry.footprint then
        return entry.footprint
    end
    if entry.radius and entry.position then
        local r_tts = Movement.to_tts(entry.radius)
        local x, z = entry.position[1], entry.position[3]
        entry.footprint = Geometry.make_footprint({
            {
                { x - r_tts, z - r_tts },
                { x + r_tts, z - r_tts },
                { x + r_tts, z + r_tts },
                { x - r_tts, z + r_tts },
            },
        }, { x, z }, 0)
        return entry.footprint
    end
    return nil
end

---2D point for Geometry, or nil when the position is missing/unreadable.
---EVERY reader of a caller-supplied position in this module must go through
---here: terrain.lua is the one module that used to index positions raw
---(`pos[1]` / `pos[3]`), so a single unfixed reader is enough to turn any
---Knockback / Pull / Teleport into a hard Lua error the next time LoS, LoE,
---Obscuring or a deploy check touches the moved unit — including while merely
---rendering the action prompt, which validates a ranged attack against every
---enemy on the board.
---Delegates to Movement.xz_point (the shared accessor every raw position
---reader in the engine should route through) — kept as a thin wrapper, not
---inlined, as a second line of defence for this module specifically (item 1,
---code review follow-up to A3: this used to re-implement the nil-check
---locally instead of actually delegating, leaving Movement.xz_point with no
---engine caller).
---@param pos table|nil
---@return table|nil xz {x, z} or nil
local function _xz_point(pos)
    return Movement.xz_point(pos)
end

---Check if a unit is on a specific terrain piece (polygon footprint vs unit base circle).
---@param unit_id string
---@param terrain_entry table A terrain piece from State.terrain_pieces
---@return boolean
function Terrain.is_on_terrain(unit_id, terrain_entry)
    local unit = State.units[unit_id]
    if not unit or not terrain_entry then
        return false
    end
    local fp = Terrain._ensure_footprint(terrain_entry)
    if not fp then
        return false
    end
    -- Accept both position shapes: a Knockback push or Teleport leaves the
    -- unit with a keyed {x,y,z} table, and reading only [1]/[3] would hand
    -- Geometry a {nil, nil} centre and throw mid-on_move_resolved.
    local center = _xz_point(unit.position)
    if not center then
        return false
    end
    -- S59 (CA-18): the real base. This used to be `unit.base_radius or 0.4`
    -- with no production writer of base_radius -- two thirds of a live
    -- standee's rim (1.15"-1.31") was invisible to every terrain skill.
    -- Inches -> TTS units like the module's sibling readers
    -- (circle_overlaps_region, concealing_deploy_ok); inert at SCALE_FACTOR 1.
    local radius = Movement.base_radius_of(unit)
    local r_tts = (Movement.to_tts and Movement.to_tts(radius)) or radius
    return Geometry.circle_overlaps_footprint(center, r_tts, fp)
end

---Test whether the segment from `pos_a` to `pos_b` crosses a terrain piece.
---@param pos_a table {x, y, z}
---@param pos_b table {x, y, z}
---@param terrain_entry table
---@return boolean
function Terrain.segment_crosses_terrain(pos_a, pos_b, terrain_entry)
    local fp = Terrain._ensure_footprint(terrain_entry)
    if not fp then
        return false
    end
    local a = _xz_point(pos_a)
    local b = _xz_point(pos_b)
    if not a or not b then
        return false
    end
    return Geometry.segment_intersects_footprint(a, b, fp)
end

---Find the first registered terrain piece with a region of one of the
---accepted `kinds` whose polygon crosses the segment. Pieces whose
---footprint contains either endpoint are skipped (a unit on the piece is
---not blocked by it — mirrors Obscuring's rule). `kinds` is a set like
---`{tall=true}` or `{tall=true, short=true}`.
---@param pos_a table {x, y, z}
---@param pos_b table {x, y, z}
---@param kinds table<string, boolean> Region kinds that count as blockers.
---@return boolean blocked
---@return table|nil entry The first blocking entry, or nil.
---Lazily build (and cache) a Footprint for a region from its raw polygon.
---Test fixtures and snapshot/restore lose the cached `region.footprint`,
---so this synthesises one on first read.
---@param region table {kind, polygon, footprint?}
---@return table|nil footprint
function Terrain._ensure_region_footprint(region)
    if not region or not region.polygon or #region.polygon < 3 then
        return nil
    end
    if region.footprint and region.footprint.bounds then
        return region.footprint
    end
    region.footprint = Geometry.make_footprint({ region.polygon }, { region.polygon[1][1], region.polygon[1][2] }, 0)
    return region.footprint
end

---S101: the stock _ensure_region_footprint, so the region loops can tell a
---replaced one (always honoured: they then call it for every region).
Terrain._stock_ensure_region_footprint = Terrain._ensure_region_footprint

---S101 (under Terrain.BROAD_PHASE): may a region loop read
---_ensure_region_footprint's cache hit inline? Its hit is exactly "polygon
---with 3+ vertices and a footprint with bounds -> that footprint"; anything
---else still calls it (and gets the nil or the rebuild it always got).
---@return boolean
function Terrain._ensure_memo_inline()
    return Terrain.BROAD_PHASE and Terrain._ensure_region_footprint == Terrain._stock_ensure_region_footprint or false
end

---S182 speed fix: the region index -- the region loops' skeleton read once.
---The three region loops below (circle_overlaps_region, segment_blocked_by_region,
---band_blocked_by_region) walk every piece and region, reading the kind, the
---footprint (the inline _ensure_region_footprint hit) and the footprint's box,
---for every question. Inside an open Movement query memo (Bot.legal_actions /
---Bot.unit_order: one synchronous bot query, which never registers, moves or
---edits terrain), those reads are taken once: a flat list, in the loops' own
---order, of each region's entry, kind, footprint and box numbers. Built only
---when every region already has the footprint the inline hit returns (so
---building it creates nothing and the loops' answers come from the very
---tables they would read) and every box bound is a number; re-checked at each
---use against the terrain list's identity and length and the decision resolve
---count (the terrain memo's stamp); dropped with the memo. Outside a memo, or
---without the stock _ensure_region_footprint / the broad phase, the loops run
---as before.
Terrain.REGION_INDEX = true

---@return table|nil index { n, E, K, F, X0, X1, Z0, Z1 }
function Terrain._region_index()
    if not Terrain.REGION_INDEX then
        return nil
    end
    local M = Movement and Movement._query_memo
    if type(M) ~= "table" then
        return nil
    end
    local tp = State.terrain_pieces
    if type(tp) ~= "table" or not Terrain._ensure_memo_inline() then
        return nil
    end
    local rc = State._decision_resolve_count
    local ntp = #tp
    local ix = M.rindex
    if ix ~= nil and ix.tp == tp and ix.ntp == ntp and ix.rc == rc then
        return ix.ok and ix or nil
    end
    ix = { tp = tp, ntp = ntp, rc = rc, ok = false, n = 0, E = {}, K = {}, F = {}, X0 = {}, X1 = {}, Z0 = {}, Z1 = {} }
    M.rindex = ix
    local n = 0
    for _, entry in ipairs(tp) do
        if entry.regions and #entry.regions > 0 then
            for _, region in ipairs(entry.regions) do
                local rfp = region.footprint
                local poly = region.polygon
                if not (poly and #poly >= 3 and rfp and rfp.bounds) then
                    -- a footprint not built yet: the loops build it (not ok until the stamp moves)
                    return nil
                end
                local bb = rfp.bounds
                local x0, x1, z0, z1 = bb.min_x, bb.max_x, bb.min_z, bb.max_z
                if type(x0) ~= "number" or type(x1) ~= "number" or type(z0) ~= "number" or type(z1) ~= "number" then
                    return nil
                end
                n = n + 1
                ix.E[n], ix.K[n], ix.F[n] = entry, region.kind, rfp
                ix.X0[n], ix.X1[n], ix.Z0[n], ix.Z1[n] = x0, x1, z0, z1
            end
        end
    end
    ix.n = n
    ix.ok = true
    return ix
end

---True when a circle of `radius` centered at `pos` overlaps any registered
---terrain region whose `kind` is in `kinds`. Used to reject move/charge/
---shift destinations whose base circle would clip an obstacle even when
---the centre point itself sits outside the polygon.
---@param pos table {x, y, z}
---@param radius number Inches.
---@param kinds table<string, boolean>
---@return boolean overlaps
---@return table|nil entry The first overlapping entry, or nil.
local function _circle_overlaps_region(pos, radius, kinds)
    if not State.terrain_pieces then
        return false, nil
    end
    local r_tts = (Movement and Movement.to_tts) and Movement.to_tts(radius) or radius
    local center = _xz_point(pos)
    if not center then
        return false, nil
    end
    local broad = Terrain.BROAD_PHASE
    local memo = Terrain._ensure_memo_inline()
    -- S182: the region index (the same regions, order, footprints and boxes)
    local ix = Terrain._region_index()
    if ix then
        local K, F, X0, X1, Z0, Z1 = ix.K, ix.F, ix.X0, ix.X1, ix.Z0, ix.Z1
        for i = 1, ix.n do
            if kinds[K[i]] then
                if
                    not (
                        center[1] + r_tts < X0[i]
                        or center[1] - r_tts > X1[i]
                        or center[2] + r_tts < Z0[i]
                        or center[2] - r_tts > Z1[i]
                    ) and Geometry.circle_overlaps_footprint(center, r_tts, F[i])
                then
                    return true, ix.E[i]
                end
            end
        end
        return false, nil
    end
    for _, entry in ipairs(State.terrain_pieces) do
        if entry.regions and #entry.regions > 0 then
            for _, region in ipairs(entry.regions) do
                if kinds[region.kind] then
                    -- S101: _ensure_region_footprint's own cache hit, read inline
                    local rfp = region.footprint
                    local poly = region.polygon
                    if not (memo and poly and #poly >= 3 and rfp and rfp.bounds) then
                        rfp = Terrain._ensure_region_footprint(region)
                    end
                    -- S101 broad phase: the exact box reject that opens
                    -- Geometry.circle_overlaps_footprint, the same expressions
                    -- on the same values, so a region it rejects is skipped
                    -- without the call; everything else runs the full test.
                    if rfp and broad then
                        local bb = rfp.bounds
                        if
                            center[1] + r_tts < bb.min_x
                            or center[1] - r_tts > bb.max_x
                            or center[2] + r_tts < bb.min_z
                            or center[2] - r_tts > bb.max_z
                        then
                            rfp = nil
                        end
                    end
                    if rfp and Geometry.circle_overlaps_footprint(center, r_tts, rfp) then
                        return true, entry
                    end
                end
            end
        end
    end
    return false, nil
end

---S101: switch for the exact box rejects in circle_overlaps_region and
---segment_blocked_by_region (a PURE speedup: each reject is the very test
---the skipped Geometry call opens with, so it can only skip a call whose
---answer was already "no"). false = the pre-S101 path.
Terrain.BROAD_PHASE = true

local function _segment_blocked_by_region(pos_a, pos_b, kinds)
    if not State.terrain_pieces then
        return false, nil
    end
    local a = _xz_point(pos_a)
    local b = _xz_point(pos_b)
    if not a or not b then
        return false, nil
    end
    -- Numbers only: a non-number coordinate makes the full test throw (or
    -- coerce) at point_in_footprint, so the reject must not answer first.
    local broad = Terrain.BROAD_PHASE
        and type(a[1]) == "number"
        and type(a[2]) == "number"
        and type(b[1]) == "number"
        and type(b[2]) == "number"
    local memo = Terrain._ensure_memo_inline()
    -- S182: the stock geometry pair split (Geometry._splits_ok): point_in_footprint(a) once per region
    local split = Geometry._splits_ok()
    -- the segment's box, computed exactly as segment_intersects_footprint does
    local sx0, sx1, sz0, sz1 = 0, 0, 0, 0
    if broad then
        sx0, sx1 = math.min(a[1], b[1]), math.max(a[1], b[1])
        sz0, sz1 = math.min(a[2], b[2]), math.max(a[2], b[2])
    end
    -- S182: the region index (the same regions, order, footprints and boxes)
    local ix = Terrain._region_index()
    if ix then
        local K, F, X0, X1, Z0, Z1 = ix.K, ix.F, ix.X0, ix.X1, ix.Z0, ix.Z1
        for i = 1, ix.n do
            if kinds[K[i]] then
                if not (broad and (sx1 < X0[i] or sx0 > X1[i] or sz1 < Z0[i] or sz0 > Z1[i])) then
                    local rfp = F[i]
                    if split then
                        if
                            not Geometry.point_in_footprint(a, rfp)
                            and Geometry._segment_intersects_a_out(a, b, rfp, broad)
                        then
                            return true, ix.E[i]
                        end
                    elseif not Geometry.point_in_footprint(a, rfp) then
                        if Geometry.segment_intersects_footprint(a, b, rfp) then
                            return true, ix.E[i]
                        end
                    end
                end
            end
        end
        return false, nil
    end
    for _, entry in ipairs(State.terrain_pieces) do
        if entry.regions and #entry.regions > 0 then
            for _, region in ipairs(entry.regions) do
                if kinds[region.kind] then
                    -- S101: _ensure_region_footprint's own cache hit, read inline
                    local rfp = region.footprint
                    local poly = region.polygon
                    if not (memo and poly and #poly >= 3 and rfp and rfp.bounds) then
                        rfp = Terrain._ensure_region_footprint(region)
                    end
                    -- S101 broad phase: Geometry.segment_intersects_footprint's
                    -- own opening box reject, the same expressions. When it
                    -- rejects, that call is false whatever point_in_footprint
                    -- says (both are pure), so the region cannot block.
                    if
                        rfp
                        and broad
                        and (
                            sx1 < rfp.bounds.min_x
                            or sx0 > rfp.bounds.max_x
                            or sz1 < rfp.bounds.min_z
                            or sz0 > rfp.bounds.max_z
                        )
                    then
                        rfp = nil
                    end
                    if rfp then
                        -- Origin-inside exemption only: a unit already
                        -- standing inside the obstacle region can leave
                        -- (move/shoot OUT of it). Destination-inside is
                        -- NOT exempted — moving INTO a tall/short region
                        -- must be rejected. A unit on the passable part
                        -- of the prefab — outside this region but inside
                        -- the piece's footprint — is still blocked by
                        -- the region next to it.
                        if split then
                            -- S182: segment_intersects_footprint without its own point_in_footprint(a) (just
                            -- found false) and, when the broad phase ran, without its box test (that very test,
                            -- passed above)
                            if
                                not Geometry.point_in_footprint(a, rfp)
                                and Geometry._segment_intersects_a_out(a, b, rfp, broad)
                            then
                                return true, entry
                            end
                        elseif not Geometry.point_in_footprint(a, rfp) then
                            if Geometry.segment_intersects_footprint(a, b, rfp) then
                                return true, entry
                            end
                        end
                    end
                end
            end
        end
    end
    return false, nil
end

---Squared distance from a point to the nearest edge of any polygon in `fp`
---(S62: the forced-move stop's "has the clip got deeper" read).
---@param p table {x, z}
---@param fp Footprint
---@return number
local function _point_to_footprint_distance_sq(p, fp)
    local min_sq = math.huge
    for _, poly in ipairs(fp.polygons) do
        local n = #poly
        for i = 1, n do
            local j = (i % n) + 1
            local d = Geometry._point_to_segment_distance_sq(p, poly[i], poly[j])
            if d < min_sq then
                min_sq = d
            end
        end
    end
    return min_sq
end

---Minimum distance from segment a-b to any edge of `fp`, squared. Exact
---only when the segment does not intersect the footprint (the caller tests
---that first with Geometry.segment_intersects_footprint).
---@param a table {x, z}
---@param b table {x, z}
---@param fp table Footprint
---@return number
local function _segment_to_footprint_distance_sq(a, b, fp)
    local min_sq = math.huge
    for _, poly in ipairs(fp.polygons) do
        local n = #poly
        for i = 1, n do
            local j = (i % n) + 1
            local d = Geometry._segment_to_segment_distance_sq(a, b, poly[i], poly[j])
            if d < min_sq then
                min_sq = d
            end
        end
    end
    return min_sq
end

---S193 (owner ruling 2026-12-05): the slack, in squared TTS units, of "the
---clip may not get DEEPER" -- a centre whose squared distance to the region
---falls below the origin's by more than this has deepened the clip. Shared by
---the band's exemption 2 and Terrain.first_region_contact's, so the move /
---charge predicates and the forced-move stop agree.
Terrain.CLIP_DEPTH_EPS_SQ = 1e-9

---S193: true when a base whose origin `a` already clips `fp` (centre outside)
---goes DEEPER along the segment a-b: the closest approach of the centre line
---to the polygon is nearer than the origin's distance (beyond
---CLIP_DEPTH_EPS_SQ). The caller has already found that the centre line does
---not cross `fp`, so the segment-to-edges distance is the centre's closest
---approach. Along an edge (same distance) or away from it is not deeper.
---@param a table {x, z}
---@param b table {x, z}
---@param fp table Footprint
---@return boolean
local function _segment_deepens_clip(a, b, fp)
    local lim = _point_to_footprint_distance_sq(a, fp) - Terrain.CLIP_DEPTH_EPS_SQ
    if lim ~= lim or lim <= 0 then
        return false
    end
    return _segment_to_footprint_distance_sq(a, b, fp) < lim
end

---S101b: switch for the pruned edge walk below (a PURE speedup). false =
---every caller runs _segment_to_footprint_distance_sq in full, as before.
Terrain.EDGE_PRUNE = true

---The absolute slack (TTS units) of the prune's box test: far above any
---rounding the distance arithmetic can do on board coordinates (about
---1e-13 at |x| <= 200), so a pruned edge is always one whose computed
---distance exceeds the threshold.
Terrain.EDGE_PRUNE_SLACK = 1e-6

---The stock Geometry distance readers the prune's bound is proved against;
---a replaced one is always honoured (the full walk then runs).
Terrain._stock_edge_dist = {
    seg = Geometry and Geometry._segment_to_segment_distance_sq,
    pt = Geometry and Geometry._point_to_segment_distance_sq,
}

---S101b: `_segment_to_footprint_distance_sq(a, b, fp) <= r_sq`, the only
---way the two callers read it, without computing the edges that cannot
---decide it. Exact because:
---  * an edge whose box is more than r_tts + EDGE_PRUNE_SLACK from the
---    segment's box on one axis has every point that far from every point of
---    the segment, so each of the four point-to-segment distances
---    _segment_to_segment_distance_sq takes the minimum of is that far too,
---    and its computed square (rounding about 1e-13) is still > r_sq: such
---    an edge can never be the one that makes the minimum <= r_sq. A NaN
---    anywhere fails the box test, so that edge is computed as before;
---  * the running minimum only falls, so once it is <= r_sq the answer is
---    true whatever the remaining edges hold.
---@param a table {x, z}
---@param b table {x, z}
---@param fp table Footprint
---@param r_tts number the capsule radius (TTS units, finite, >= 0)
---@param r_sq number r_tts * r_tts
---@return boolean
function Terrain._segment_within_footprint(a, b, fp, r_tts, r_sq)
    local stock = Terrain._stock_edge_dist
    if
        not Terrain.EDGE_PRUNE
        or Geometry._segment_to_segment_distance_sq ~= stock.seg
        or Geometry._point_to_segment_distance_sq ~= stock.pt
        or type(r_tts) ~= "number"
        or type(r_sq) ~= "number"
        or type(a[1]) ~= "number"
        or type(a[2]) ~= "number"
        or type(b[1]) ~= "number"
        or type(b[2]) ~= "number"
        or a[1] ~= a[1]
        or a[2] ~= a[2]
        or b[1] ~= b[1]
        or b[2] ~= b[2]
    then
        return _segment_to_footprint_distance_sq(a, b, fp) <= r_sq
    end
    local reach = r_tts + Terrain.EDGE_PRUNE_SLACK
    local ax, az, bx, bz = a[1], a[2], b[1], b[2]
    local sx0, sx1 = math.min(ax, bx), math.max(ax, bx)
    local sz0, sz1 = math.min(az, bz), math.max(az, bz)
    local min_sq = math.huge
    for _, poly in ipairs(fp.polygons) do
        local n = #poly
        -- a polygon with a vertex that is not a pair of numbers is never
        -- pruned (its edges are all measured, as before). A NaN needs no
        -- check: every comparison with it is false, so it can never make an
        -- edge "far", and any distance it enters is NaN (ignored by the
        -- minimum, as before).
        local numeric = true
        for i = 1, n do
            local v = poly[i]
            if type(v) ~= "table" or type(v[1]) ~= "number" or type(v[2]) ~= "number" then
                numeric = false
                break
            end
        end
        for i = 1, n do
            local j = (i % n) + 1
            local p, q = poly[i], poly[j]
            local far = false
            if numeric then
                local ex0, ex1, ez0, ez1 = p[1], q[1], p[2], q[2]
                if ex1 < ex0 then
                    ex0, ex1 = ex1, ex0
                end
                if ez1 < ez0 then
                    ez0, ez1 = ez1, ez0
                end
                far = ex0 - sx1 > reach or sx0 - ex1 > reach or ez0 - sz1 > reach or sz0 - ez1 > reach
            end
            if not far then
                -- S182: with numbers throughout, _segment_to_segment_distance_sq's stock body (checked above): the
                -- four squares of Geometry._p2s4, their minimum by math.min (a number: never false)
                local d = numeric and math.min(Geometry._p2s4(ax, az, bx, bz, p[1], p[2], q[1], q[2]))
                    or Geometry._segment_to_segment_distance_sq(a, b, p, q)
                if d < min_sq then
                    min_sq = d
                    if min_sq <= r_sq then
                        return true
                    end
                end
            end
        end
    end
    return min_sq <= r_sq
end

---True when a base of `radius` swept along the straight line from `pos_a`
---to `pos_b` -- a capsule -- overlaps any registered region whose kind is
---in `kinds`. S60 (audit CA-16): §6.2 "cannot squeeze through gaps narrower
---than its base" -- `segment_blocked_by_region` above is the CENTRE LINE and
---let a 1.5"-wide base thread a 1" gap between two tall blocks. Shift keeps
---the line (§6.5 grants a shift exactly that squeeze); move and charge paths
---use this.
---
---Per region: two origin exemptions, then the capsule. Each exemption is
---never looser than the line test it replaces. Boundaries: a TOUCHING base
---counts as overlap here as it does in Geometry.circle_overlaps_footprint
---(`<=`), so the origin, the path and the landing agree about a tangent.
---  1. origin CENTRE inside the region -> the region is skipped (the
---     unit can leave; unchanged from `segment_blocked_by_region`);
---  2. else origin BASE overlaps the region (a deploy or a forced move --
---     CA-17 -- can leave a rim clipping a block) -> the unit must still be
---     able to leave, so that region is tested with the centre-line rule
---     and (S193, owner ruling 2026-12-05) the clip may not get DEEPER: the
---     segment is refused when the centre comes nearer the polygon than at
---     the origin (Terrain.first_region_contact's exemption 2 measure, the
---     same CLIP_DEPTH_EPS_SQ slack). Along the edge or out stays free, so
---     the unit is never stuck.
---  3. else the capsule: the centre line crosses the region, OR the closest
---     approach of the segment to the region's boundary is under `radius`.
---@param pos_a table {x, y, z} or {x=, y=, z=}
---@param pos_b table
---@param radius number inches
---@param kinds table<string, boolean>
---@return boolean blocked
---@return table|nil entry The first blocking entry, or nil.
local function _band_blocked_by_region(pos_a, pos_b, radius, kinds)
    if not State.terrain_pieces then
        return false, nil
    end
    local a = _xz_point(pos_a)
    local b = _xz_point(pos_b)
    if not a or not b then
        return false, nil
    end
    local r_tts = (Movement and Movement.to_tts) and Movement.to_tts(radius) or radius
    if type(r_tts) ~= "number" or r_tts ~= r_tts or r_tts < 0 then
        r_tts = 0
    end
    local r_sq = r_tts * r_tts
    local memo = Terrain._ensure_memo_inline()
    -- S182: the stock geometry pair split (Geometry._splits_ok): point_in_footprint(a) once per region
    local split = Geometry._splits_ok()
    -- The capsule's AABB, for a cheap per-region reject.
    local min_x = math.min(a[1], b[1]) - r_tts
    local max_x = math.max(a[1], b[1]) + r_tts
    local min_z = math.min(a[2], b[2]) - r_tts
    local max_z = math.max(a[2], b[2]) + r_tts
    -- S182: the region index (the same regions, order, footprints and boxes)
    local ix = Terrain._region_index()
    if ix and split then
        local K, F, X0, X1, Z0, Z1 = ix.K, ix.F, ix.X0, ix.X1, ix.Z0, ix.Z1
        for i = 1, ix.n do
            if kinds[K[i]] then
                if not (max_x < X0[i] or min_x > X1[i] or max_z < Z0[i] or min_z > Z1[i]) then
                    local rfp = F[i]
                    if not Geometry.point_in_footprint(a, rfp) then
                        local co = Geometry._circle_overlaps_c_out(a, r_tts, rfp)
                        if Geometry._segment_intersects_a_out(a, b, rfp, false) then
                            return true, ix.E[i]
                        end
                        if co then
                            -- exemption 2 (S193): the clip may not get deeper
                            if _segment_deepens_clip(a, b, rfp) then
                                return true, ix.E[i]
                            end
                        elseif Terrain._segment_within_footprint(a, b, rfp, r_tts, r_sq) then
                            return true, ix.E[i]
                        end
                    end
                end
            end
        end
        return false, nil
    end
    for _, entry in ipairs(State.terrain_pieces) do
        if entry.regions and #entry.regions > 0 then
            for _, region in ipairs(entry.regions) do
                if kinds[region.kind] then
                    -- S101: _ensure_region_footprint's own cache hit, read inline
                    local rfp = region.footprint
                    local poly = region.polygon
                    if not (memo and poly and #poly >= 3 and rfp and rfp.bounds) then
                        rfp = Terrain._ensure_region_footprint(region)
                    end
                    local bb = rfp and rfp.bounds
                    local in_box = bb
                        and not (max_x < bb.min_x or min_x > bb.max_x or max_z < bb.min_z or min_z > bb.max_z)
                    -- exemption 1: leaving from inside -- the region is skipped
                    if in_box and split then
                        -- S182: the same three questions, each without the point_in_footprint(a) it opens with
                        -- (found false here first, as before), in the same order; their answers are the stock ones
                        if not Geometry.point_in_footprint(a, rfp) then
                            local co = Geometry._circle_overlaps_c_out(a, r_tts, rfp)
                            if Geometry._segment_intersects_a_out(a, b, rfp, false) then
                                return true, entry
                            end
                            if co then
                                -- exemption 2 (S193): the clip may not get deeper
                                if _segment_deepens_clip(a, b, rfp) then
                                    return true, entry
                                end
                            elseif Terrain._segment_within_footprint(a, b, rfp, r_tts, r_sq) then
                                return true, entry
                            end
                        end
                    elseif in_box and not Geometry.point_in_footprint(a, rfp) then
                        if Geometry.circle_overlaps_footprint(a, r_tts, rfp) then
                            -- exemption 2: the rim already clips it; the
                            -- centre line still may not cross it, and (S193)
                            -- the clip may not get deeper
                            if Geometry.segment_intersects_footprint(a, b, rfp) then
                                return true, entry
                            end
                            if _segment_deepens_clip(a, b, rfp) then
                                return true, entry
                            end
                        elseif Geometry.segment_intersects_footprint(a, b, rfp) then
                            return true, entry
                        elseif Terrain._segment_within_footprint(a, b, rfp, r_tts, r_sq) then
                            return true, entry
                        end
                    end
                end
            end
        end
    end
    return false, nil
end

-- =========================================================
-- S178 speed fix: the per-build memo of the three terrain questions
-- =========================================================
-- circle_overlaps_region, segment_blocked_by_region and band_blocked_by_region
-- read only their arguments (each position through Movement.xz_point, the
-- radius, the kinds set as truth values) and the terrain: State.terrain_pieces,
-- its regions and their footprints, and the inch scale (Movement.to_tts). No
-- unit, no activation. Inside one agent-view build (AgentView's entry points
-- call query_memo_begin / query_memo_end) the same question is asked many
-- times -- game E decision 164: 320,711 segment questions, 106,036 distinct;
-- 120,155 band questions, 20,028 distinct; 159,252 circle questions, 16,374
-- distinct -- so an answer is kept under the whole question and handed out
-- again (the same boolean and the same blocking entry table).
--
-- Exact because: the key is the coordinates and the radius THEMSELVES (nested
-- tables indexed by the numbers: equal keys are equal doubles; -0, which a
-- table key cannot tell from 0, is never kept), the kinds set by its truthy
-- string keys, and the memo is stamped with the terrain state (the list's
-- identity and length, State._decision_resolve_count, the scale and
-- Movement.to_tts): a different stamp empties it. Only finite numbers, plain
-- tables read through the stock Movement.xz_point, and string kind keys are
-- kept; anything else is asked fresh, as before. Nothing is kept outside a
-- build (Terrain._q_memo is nil). (A string key built with %.17g was tried
-- first: its formatting cost as much as the questions it saved.)
Terrain.QUERY_MEMO = true
---At most this many answers per build (past it, questions are asked fresh).
Terrain.QUERY_MEMO_MAX = 300000
Terrain._q_memo = nil

local function _q_stamp(m)
    local tp = State and State.terrain_pieces
    m.tp = tp
    m.n = type(tp) == "table" and #tp or -1
    m.rc = State and State._decision_resolve_count
    m.sf = Config and Config.SCALE_FACTOR
    m.tt = Movement and Movement.to_tts
end

---Start a build's memo (replacing any memo left by a build cut short).
---@return table|nil memo
function Terrain.query_memo_begin()
    if not Terrain.QUERY_MEMO then
        Terrain._q_memo = nil
        return nil
    end
    local m = { v = {}, size = 0, hits = 0, misses = 0 }
    _q_stamp(m)
    Terrain._q_memo = m
    return m
end

---End the build's memo: nothing is kept.
function Terrain.query_memo_end()
    Terrain._q_memo = nil
end

-- the stock position readers the keys read through (a replaced one: nothing is kept)
local _Q_XZ_POINT = Movement and Movement.xz_point
local _Q_XZ = Movement and Movement.xz
local _Q_ENSURE_FOOTPRINT = Terrain._ensure_footprint
local _Q_HUGE = math.huge

---The build's memo, emptied and re-stamped when the terrain state moved; nil outside a build (or when a position
---reader was replaced: the keys could not be read as the questions read them).
local function _q_memo()
    local m = Terrain._q_memo
    if type(m) ~= "table" then
        return nil
    end
    local tp = State and State.terrain_pieces
    if
        m.tp ~= tp
        or m.rc ~= (State and State._decision_resolve_count)
        or m.sf ~= (Config and Config.SCALE_FACTOR)
        or m.tt ~= (Movement and Movement.to_tts)
        or m.n ~= (type(tp) == "table" and #tp or -1)
    then
        m.v, m.size = {}, 0
        _q_stamp(m)
    end
    if _Q_XZ == nil or Movement.xz_point ~= _Q_XZ_POINT or Movement.xz ~= _Q_XZ then
        return nil
    end
    return m
end

---A number a key may hold as itself: finite, and not -0 (a table key cannot tell -0 from 0, and the questions
---are not proved to read them the same, so -0 is asked fresh).
local function _q_ok(v)
    return type(v) == "number" and v == v and v ~= _Q_HUGE and v ~= -_Q_HUGE and (v ~= 0 or 1 / v > 0)
end

---A position as the questions read it (Movement.xz_point -> Movement.xz): x, z; nil = not kept.
local function _q_xz(pos)
    if type(pos) ~= "table" or getmetatable(pos) ~= nil then
        return nil
    end
    local x, z = _Q_XZ(pos)
    if
        type(x) == "number"
        and type(z) == "number"
        and x == x
        and z == z
        and x ~= _Q_HUGE
        and x ~= -_Q_HUGE
        and z ~= _Q_HUGE
        and z ~= -_Q_HUGE
        and (x ~= 0 or 1 / x > 0)
        and (z ~= 0 or 1 / z > 0)
    then
        return x, z
    end
    return nil
end

---The kinds set as the region loops read it (kinds[region.kind] as a truth value): its truthy string keys. Returns
---the namespace (0 = none, 1 = one kind, 2 = several) and the key in it (the kind itself, or the length-prefixed
---kinds sorted and joined); nil = not kept. (raw `next`: a plain table, so the same entries `pairs` would give)
local function _q_kinds(kinds)
    if type(kinds) ~= "table" or getmetatable(kinds) ~= nil then
        return nil
    end
    local one, ks, n = nil, nil, 0
    local k, v = next(kinds)
    while k ~= nil do
        if type(k) ~= "string" then
            return nil
        end
        if v then
            n = n + 1
            if n == 1 then
                one = k
            else
                if n == 2 then
                    ks = { #one .. ":" .. one }
                end
                ks[n] = #k .. ":" .. k
            end
        end
        k, v = next(kinds, k)
    end
    if n == 0 then
        return 0, ""
    elseif n == 1 then
        return 1, one
    end
    table.sort(ks)
    return 2, table.concat(ks, ";")
end

---The node under `t[k]`, made when missing.
local function _q_at(t, k)
    local s = t[k]
    if s == nil then
        s = {}
        t[k] = s
    end
    return s
end

local function _q_keep(m, leaf, k, a, b)
    if m.size < Terrain.QUERY_MEMO_MAX then
        leaf[k] = { a, b }
        m.size = m.size + 1
    end
    m.misses = m.misses + 1
end

-- The memo's tree: m.v[question][kinds namespace][kinds key][radius][x][z]...[last coordinate] = { answer, entry }.
-- A hit is read down the tree without making nodes; a miss makes them.

---True when a circle of `radius` centered at `pos` overlaps any registered
---terrain region whose `kind` is in `kinds` (the body above; kept for the
---build when a memo is on).
---@param pos table {x, y, z}
---@param radius number Inches.
---@param kinds table<string, boolean>
---@return boolean overlaps
---@return table|nil entry The first overlapping entry, or nil.
function Terrain.circle_overlaps_region(pos, radius, kinds)
    local m = Terrain._q_memo and _q_memo()
    if m and _q_ok(radius) then
        local x, z = _q_xz(pos)
        local ns, kk = nil, nil
        if x then
            ns, kk = _q_kinds(kinds)
        end
        if ns then
            local t = m.v.c
            t = t and t[ns]
            t = t and t[kk]
            t = t and t[radius]
            t = t and t[x]
            local hit = t and t[z]
            if hit then
                m.hits = m.hits + 1
                return hit[1], hit[2]
            end
            local a, b = _circle_overlaps_region(pos, radius, kinds)
            _q_keep(m, t or _q_at(_q_at(_q_at(_q_at(_q_at(m.v, "c"), ns), kk), radius), x), z, a, b)
            return a, b
        end
    end
    return _circle_overlaps_region(pos, radius, kinds)
end

---The first registered terrain piece with a region of one of the accepted
---`kinds` whose polygon the segment crosses, the origin-inside exemption
---applied (the body above; kept for the build when a memo is on).
---@param pos_a table {x, y, z}
---@param pos_b table {x, y, z}
---@param kinds table<string, boolean>
---@return boolean blocked
---@return table|nil entry
function Terrain.segment_blocked_by_region(pos_a, pos_b, kinds)
    local m = Terrain._q_memo and _q_memo()
    if m then
        local ax, az = _q_xz(pos_a)
        local bx, bz = nil, nil
        if ax then
            bx, bz = _q_xz(pos_b)
        end
        local ns, kk = nil, nil
        if bx then
            ns, kk = _q_kinds(kinds)
        end
        if ns then
            local t = m.v.s
            t = t and t[ns]
            t = t and t[kk]
            t = t and t[ax]
            t = t and t[az]
            t = t and t[bx]
            local hit = t and t[bz]
            if hit then
                m.hits = m.hits + 1
                return hit[1], hit[2]
            end
            local a, b = _segment_blocked_by_region(pos_a, pos_b, kinds)
            _q_keep(m, t or _q_at(_q_at(_q_at(_q_at(_q_at(_q_at(m.v, "s"), ns), kk), ax), az), bx), bz, a, b)
            return a, b
        end
    end
    return _segment_blocked_by_region(pos_a, pos_b, kinds)
end

---S182: the stock segment_blocked_by_region (Terrain._fan_new honours a replaced one: it then never runs).
Terrain._stock_segment_blocked_by_region = Terrain.segment_blocked_by_region

-- =========================================================
-- S182 speed fix: a fan of centre lines from one origin
-- =========================================================
-- Movement's rim traces (has_loe_to_base, the hoisted has_los_to_base) ask
-- segment_blocked_by_region(origin, sample, kinds) for up to 32 samples on a
-- target's rim and read only whether each is blocked. A fan answers exactly
-- that ("does any region of `kinds` block origin -> sample", the boolean
-- segment_blocked_by_region returns) with the work that does not depend on
-- the sample done once:
--   * the region list: the regions the loop would reach (kind in `kinds`, the
--     footprint _ensure_region_footprint gives -- the same inline cache hit --
--     in the loop's order), minus every region whose box misses the box of
--     the origin and the rim's square (centre +/- |r|). Every sample lies in
--     that square (|r cos|, |r sin| <= |r| and rounding is monotone), so each
--     sample segment's box is inside it, and the loop's own broad-phase reject
--     -- the same expressions -- would skip that region for every sample;
--   * point_in_footprint(origin, region), asked once per region (pure);
--   * the answer is a boolean over pure tests, so the regions may be asked in
--     any order: the region that blocked the last sample is asked first. Only
--     when every listed footprint is numbers throughout (no test can throw,
--     so no reordering can skip or move a throw); otherwise the loop's order.
-- Used only while segment_blocked_by_region, the Geometry pair
-- (Geometry._splits_ok), the position readers and _ensure_region_footprint
-- are the stock ones, the broad phase is on, no query memo is open (its
-- answers are the same; it is simply left to answer), and the origin and the
-- rim are numbers. Otherwise _fan_new returns nil and the caller asks
-- segment_blocked_by_region per sample, as before.
Terrain.FAN = true

---@param origin_pos table
---@param cx number the rim's centre x (TTS)
---@param cz number
---@param r_tts number the rim's radius (TTS)
---@param kinds table<string, boolean>
---@return table|nil fan
function Terrain._fan_new(origin_pos, cx, cz, r_tts, kinds)
    if
        not Terrain.FAN
        or Terrain.segment_blocked_by_region ~= Terrain._stock_segment_blocked_by_region
        or Terrain._q_memo ~= nil
        or not Terrain.BROAD_PHASE
        or not Terrain._ensure_memo_inline()
        or not Geometry._splits_ok()
        or _Q_XZ == nil
        or Movement.xz_point ~= _Q_XZ_POINT
        or Movement.xz ~= _Q_XZ
    then
        return nil
    end
    local tp = State.terrain_pieces
    if not tp then
        return nil
    end
    local a = _xz_point(origin_pos)
    if not a then
        return nil
    end
    local ax, az = a[1], a[2]
    if
        type(ax) ~= "number"
        or type(az) ~= "number"
        or type(cx) ~= "number"
        or type(cz) ~= "number"
        or type(r_tts) ~= "number"
    then
        return nil
    end
    -- finite only (a NaN would make the square's math.min / math.max VM-dependent; an infinity is never needed)
    local H = math.huge
    if
        ax ~= ax
        or az ~= az
        or cx ~= cx
        or cz ~= cz
        or r_tts ~= r_tts
        or ax == H
        or ax == -H
        or az == H
        or az == -H
        or cx == H
        or cx == -H
        or cz == H
        or cz == -H
        or r_tts == H
        or r_tts == -H
    then
        return nil
    end
    local R = math.abs(r_tts)
    local ux0, ux1 = math.min(ax, cx - R), math.max(ax, cx + R)
    local uz0, uz1 = math.min(az, cz - R), math.max(az, cz + R)
    local list, n, numeric = {}, 0, true
    for _, entry in ipairs(tp) do
        if entry.regions and #entry.regions > 0 then
            for _, region in ipairs(entry.regions) do
                if kinds[region.kind] then
                    -- _ensure_region_footprint's own cache hit, read inline (as the loop does)
                    local rfp = region.footprint
                    local poly = region.polygon
                    if not (poly and #poly >= 3 and rfp and rfp.bounds) then
                        rfp = Terrain._ensure_region_footprint(region)
                    end
                    if rfp then
                        local bb = rfp.bounds
                        if not (ux1 < bb.min_x or ux0 > bb.max_x or uz1 < bb.min_z or uz0 > bb.max_z) then
                            n = n + 1
                            list[n] = { entry, rfp, nil }
                            if numeric then
                                numeric = type(bb.min_x) == "number"
                                    and type(bb.max_x) == "number"
                                    and type(bb.min_z) == "number"
                                    and type(bb.max_z) == "number"
                                    and type(rfp.polygons) == "table"
                                if numeric then
                                    for _, p in ipairs(rfp.polygons) do
                                        if type(p) ~= "table" or not Geometry._numeric_poly(p) then
                                            numeric = false
                                            break
                                        end
                                    end
                                end
                            end
                        end
                    end
                end
            end
        end
    end
    return { a = a, list = list, n = n, numeric = numeric, last = nil }
end

---Does any listed region block the centre line from the fan's origin to `b`
---({x, z}, numbers)? segment_blocked_by_region's boolean for that segment.
---@param fan table Terrain._fan_new
---@param b table {x, z}
---@return boolean
function Terrain._fan_blocked(fan, b)
    local a = fan.a
    local sx0, sx1 = math.min(a[1], b[1]), math.max(a[1], b[1])
    local sz0, sz1 = math.min(a[2], b[2]), math.max(a[2], b[2])
    local list = fan.list
    local first = fan.numeric and fan.last or nil
    for k = (first and 0 or 1), fan.n do
        local i = (k == 0) and first or k
        if k == 0 or i ~= first then
            local c = list[i]
            local rfp = c[2]
            local bb = rfp.bounds
            -- the loop's broad-phase reject, the same expressions
            if not (sx1 < bb.min_x or sx0 > bb.max_x or sz1 < bb.min_z or sz0 > bb.max_z) then
                local a_in = c[3]
                if a_in == nil then
                    a_in = Geometry.point_in_footprint(a, rfp) and true or false
                    c[3] = a_in
                end
                if not a_in and Geometry._segment_intersects_a_out(a, b, rfp, true) then
                    fan.last = i
                    return true
                end
            end
        end
    end
    return false
end

---A base of `radius` swept from `pos_a` to `pos_b` against the regions of
---`kinds` (the body above; kept for the build when a memo is on).
---@param pos_a table
---@param pos_b table
---@param radius number inches
---@param kinds table<string, boolean>
---@return boolean blocked
---@return table|nil entry
function Terrain.band_blocked_by_region(pos_a, pos_b, radius, kinds)
    local m = Terrain._q_memo and _q_memo()
    if m and _q_ok(radius) then
        local ax, az = _q_xz(pos_a)
        local bx, bz = nil, nil
        if ax then
            bx, bz = _q_xz(pos_b)
        end
        local ns, kk = nil, nil
        if bx then
            ns, kk = _q_kinds(kinds)
        end
        if ns then
            local t = m.v.b
            t = t and t[ns]
            t = t and t[kk]
            t = t and t[radius]
            t = t and t[ax]
            t = t and t[az]
            t = t and t[bx]
            local hit = t and t[bz]
            if hit then
                m.hits = m.hits + 1
                return hit[1], hit[2]
            end
            local a, b = _band_blocked_by_region(pos_a, pos_b, radius, kinds)
            local leaf = t or _q_at(_q_at(_q_at(_q_at(_q_at(_q_at(_q_at(m.v, "b"), ns), kk), radius), ax), az), bx)
            _q_keep(m, leaf, bz, a, b)
            return a, b
        end
    end
    return _band_blocked_by_region(pos_a, pos_b, radius, kinds)
end

---S63 (CA-22): true when a base of `radius` (inches) swept along the straight
---chord from `pos_a` to `pos_b` overlaps the piece's FOOTPRINT at some point
---where it did not at the origin -- the unit ENTERED the piece on the way.
---SKILL_DB["Hazardous"] keys on "entering", and until S63 both Hazardous
---handlers read presence at one instant (Terrain.is_on_terrain), so a run
---straight across a piece that ended on clear ground was free.
---
---The whole-piece footprint (the card polygon, `_ensure_footprint`), not its
---regions: Hazardous is a skill of the piece, and `is_on_terrain` reads the
---same polygon, so the endpoint rule and the path rule agree about a rim.
---Judged PER POLYGON (S63 review, lens A: a probed footprint is one convex
---hull per flood-fill blob, so a piece can be several disjoint polygons, and
---a rim clipping blob 1 at the origin must not exempt a sweep through blob 2):
---  0. the origin base already overlaps THIS polygon -> not entering it (a
---     unit standing on or clipping the piece is leaving or shuffling, not
---     entering; the move handler applies the same rule to the landing);
---  1. else the chord intersects the polygon, or
---  2. the chord's closest approach to any of its edges is within `radius`
---     (a rim dragged across a corner; a tangent counts, as it does in
---     Geometry.circle_overlaps_footprint). A destination base overlapping
---     the polygon is always one of these two (the centre is inside, or the
---     segment ends within r of an edge), so there is no third clause.
---Owner ruling R-S63-1 (S63): the sweeping emitters (move, charge, granted
---moves, forced slides, Rush of Salvation) call this through the Hazardous
---move handler with `traversal = "base"`; a shift -- Trample Through included,
---its card prints "performs a shift" -- a teleport and a swap are hops
---(`traversal = "none"`) and are judged at the landing point only. Nil / NaN
---positions or a piece without a footprint read false.
---One footprint per polygon of the piece's footprint, cached on the entry
---(a fixture or a snapshot restore may hand us a fresh entry table; rebuilt
---when the footprint object changes).
---@param entry table
---@param fp table the entry's footprint
---@return table[] blob footprints
local function _blob_footprints(entry, fp)
    local blobs = entry._blob_footprints
    if not blobs or blobs._of ~= fp then
        blobs = { _of = fp }
        for i, poly in ipairs(fp.polygons or {}) do
            blobs[i] = Geometry.make_footprint({ poly }, fp.origin, fp.rotation_y or 0)
        end
        entry._blob_footprints = blobs
    end
    return blobs
end

---Radius in TTS units, 0 for a NaN / negative / non-number.
local function _r_tts(radius)
    local r_tts = (Movement and Movement.to_tts) and Movement.to_tts(radius) or radius
    if type(r_tts) ~= "number" or r_tts ~= r_tts or r_tts < 0 then
        return 0
    end
    return r_tts
end

---S63 (CA-22): the LANDING half of "entering", for a hop or for a landing
---the handler already knows is on the piece: true when the base at `pos_b`
---overlaps a polygon of the piece that the base at `pos_a` did not overlap.
---Judged per polygon like base_path_enters_terrain (S63 verifier: a unit
---standing on blob 1 that HOPS onto blob 2 entered blob 2; the whole-footprint
---exemption read it as a shuffle). A nil origin reads as "entered" (the
---endpoint rule for a bare payload is the caller's; this read wants both).
---@param pos_a table where the unit came from
---@param pos_b table where it stopped
---@param radius number inches
---@param entry table
---@return boolean entered
function Terrain.base_lands_entering_terrain(pos_a, pos_b, radius, entry)
    local fp = Terrain._ensure_footprint(entry)
    if not fp then
        return false
    end
    local a = _xz_point(pos_a)
    local b = _xz_point(pos_b)
    if not b then
        return false
    end
    local r_tts = _r_tts(radius)
    for _, bfp in ipairs(_blob_footprints(entry, fp)) do
        if Geometry.circle_overlaps_footprint(b, r_tts, bfp) then
            if not a or not Geometry.circle_overlaps_footprint(a, r_tts, bfp) then
                return true
            end
        end
    end
    return false
end

---@param pos_a table {x, y, z} or {x=, y=, z=} -- where the unit came from
---@param pos_b table where it stopped
---@param radius number inches
---@param entry table a State.terrain_pieces entry
---@return boolean entered
local function _base_path_enters_terrain(pos_a, pos_b, radius, entry)
    local fp = Terrain._ensure_footprint(entry)
    if not fp then
        return false
    end
    local a = _xz_point(pos_a)
    local b = _xz_point(pos_b)
    if not a or not b then
        return false
    end
    if a[1] ~= a[1] or a[2] ~= a[2] or b[1] ~= b[1] or b[2] ~= b[2] then
        return false
    end
    local r_tts = _r_tts(radius)
    -- the swept box, for a cheap reject
    local bb = fp.bounds
    if bb then
        local min_x = math.min(a[1], b[1]) - r_tts
        local max_x = math.max(a[1], b[1]) + r_tts
        local min_z = math.min(a[2], b[2]) - r_tts
        local max_z = math.max(a[2], b[2]) + r_tts
        if max_x < bb.min_x or min_x > bb.max_x or max_z < bb.min_z or min_z > bb.max_z then
            return false
        end
    end
    local blobs = _blob_footprints(entry, fp)
    local r_sq = r_tts * r_tts
    -- S182: a false circle_overlaps_footprint(a) means point_in_footprint(a) is false (outside the box grown by
    -- r_tts >= 0 is outside the box; else it was asked and said no), so the stock split serves the crossing test
    local split = Geometry._splits_ok()
    for _, bfp in ipairs(blobs) do
        -- clause 0: not entering what it already stands on
        if not Geometry.circle_overlaps_footprint(a, r_tts, bfp) then
            if split then
                if Geometry._segment_intersects_a_out(a, b, bfp, false) then
                    return true
                end
            elseif Geometry.segment_intersects_footprint(a, b, bfp) then
                return true
            end
            if Terrain._segment_within_footprint(a, b, bfp, r_tts, r_sq) then
                return true
            end
        end
    end
    return false
end

---S63 (CA-22): does a base of `radius` swept from `pos_a` to `pos_b` ENTER
---`entry` (the body above)? S178 speed fix: kept for the build when a memo is
---on (Terrain.QUERY_MEMO), under the entry AND its footprint table as well as
---the positions and the radius -- the body reads the entry only through
---Terrain._ensure_footprint (that table, once it exists) and the blob split
---cached on it (rebuilt whenever the footprint is another table). An entry
---with no footprint yet (one built from its radius on the first read) is
---asked fresh.
---@param pos_a table {x, y, z} or {x=, y=, z=} -- where the unit came from
---@param pos_b table where it stopped
---@param radius number inches
---@param entry table a State.terrain_pieces entry
---@return boolean entered
function Terrain.base_path_enters_terrain(pos_a, pos_b, radius, entry)
    local m = Terrain._q_memo and _q_memo()
    if m and type(entry) == "table" and getmetatable(entry) == nil then
        local fp = entry.footprint
        local ax, az = nil, nil
        if type(fp) == "table" and Terrain._ensure_footprint == _Q_ENSURE_FOOTPRINT and _q_ok(radius) then
            ax, az = _q_xz(pos_a)
        end
        local bx, bz = nil, nil
        if ax then
            bx, bz = _q_xz(pos_b)
        end
        if bx then
            local t = m.v.p
            t = t and t[entry]
            t = t and t[fp]
            t = t and t[radius]
            t = t and t[ax]
            t = t and t[az]
            t = t and t[bx]
            local hit = t and t[bz]
            if hit then
                m.hits = m.hits + 1
                return hit[1]
            end
            local a = _base_path_enters_terrain(pos_a, pos_b, radius, entry)
            local leaf = t or _q_at(_q_at(_q_at(_q_at(_q_at(_q_at(_q_at(m.v, "p"), entry), fp), radius), ax), az), bx)
            _q_keep(m, leaf, bz, a, nil)
            return a
        end
    end
    return _base_path_enters_terrain(pos_a, pos_b, radius, entry)
end

---S128 (owner call 2026-11-15): does the line traced for a SHIFT from `pos_a`
---to `pos_b` cross through `entry`? July 2026 rulebook p13, Shift: "Terrain
---effects will only apply to a shifting unit if the line traced for the shift
---crosses through the terrain." The traced line is the centre segment (the
---shift's own LoS line, Movement.has_shift_los), judged per polygon of the
---piece's footprint. Owner: a shift that merely STARTS on a piece does not
---cross it -- a polygon the origin BASE already overlaps is exempt (clause 0 of
---base_path_enters_terrain). A line that ends inside a polygon has crossed into
---it. Overrides ruling R-S63-1 (a shift judged at the landing only) for shifts;
---ordinary moves keep "entering" (base_path_enters_terrain).
---@param pos_a table origin
---@param pos_b table destination
---@param radius number the shifter's base radius, inches (the origin exemption)
---@param entry table a State.terrain_pieces entry
---@return boolean crossed
function Terrain.shift_line_crosses_terrain(pos_a, pos_b, radius, entry)
    local fp = Terrain._ensure_footprint(entry)
    if not fp then
        return false
    end
    local a = _xz_point(pos_a)
    local b = _xz_point(pos_b)
    if not a or not b then
        return false
    end
    if a[1] ~= a[1] or a[2] ~= a[2] or b[1] ~= b[1] or b[2] ~= b[2] then
        return false
    end
    local r_tts = _r_tts(radius)
    for _, bfp in ipairs(_blob_footprints(entry, fp)) do
        if not Geometry.circle_overlaps_footprint(a, r_tts, bfp) then
            if Geometry.segment_intersects_footprint(a, b, bfp) then
                return true
            end
        end
    end
    return false
end

---S62 (CA-17): the first contact of a base of `r_tts` sliding from `a` along
---the unit direction (dx, dz) for at most `max_tts`, against every region whose
---kind is in `kinds`. Returns the travel (TTS units) at which the base first
---overlaps a region and that region's entry, or nil when the whole run is
---clear. The forced-move stop reads this; nothing else should (the move /
---charge predicates judge a whole segment with band_blocked_by_region).
---
---Per region, the band's two origin exemptions, in the stop's own terms
---(S62 review, lens A: 58 of the 69 shipped region polygons are concave --
---Astarian Pathways' arms -- so neither exemption may let a base slide into
---ANOTHER arm of the same region):
---  1. origin CENTRE inside the region -> the region is ignored only until the
---     base first CLEARS it (the unit can be pushed out of a block it was
---     deployed into); from then on the base test applies, so a U's other arm
---     still stops it. A base that never clears it is ignored for the run;
---  2. else origin BASE already clipping or touching the region (a deploy or
---     an earlier forced move left a rim over a face) -> the clip may not get
---     DEEPER: the stop is the first travel at which the centre's distance to
---     the polygon is less than at the origin, or the centre enters it. Pushed
---     into the face that stops at once; along or away from it is free; into a
---     second arm it stops where that arm is as deep as the first was;
---  3. else the base: the first travel at which circle_overlaps_footprint is
---     true (a touching rim counts, as it does everywhere else).
---The first contact is found by a 0.05" scan then 12 bisection steps (about
---1e-5"). The base test cannot step over a region (its overlap interval along
---the ray is the region's thickness plus 2r); only exemption 2's centre /
---distance test could miss a grazing clip under about 0.0004".
---@param a table {x, z} TTS units
---@param dx number unit direction x
---@param dz number unit direction z
---@param max_tts number
---@param r_tts number
---@param kinds table<string, boolean>
---@return number|nil t_tts
---@return table|nil entry
function Terrain.first_region_contact(a, dx, dz, max_tts, r_tts, kinds)
    if not State.terrain_pieces or not a or not max_tts or max_tts <= 0 then
        return nil, nil
    end
    if type(r_tts) ~= "number" or r_tts ~= r_tts or r_tts < 0 then
        r_tts = 0
    end
    local step = (Movement and Movement.to_tts) and Movement.to_tts(0.05) or 0.05
    local bx, bz = a[1] + dx * max_tts, a[2] + dz * max_tts
    local min_x = math.min(a[1], bx) - r_tts
    local max_x = math.max(a[1], bx) + r_tts
    local min_z = math.min(a[2], bz) - r_tts
    local max_z = math.max(a[2], bz) + r_tts
    local best_t, best_entry = nil, nil
    local function at(t)
        return { a[1] + dx * t, a[2] + dz * t }
    end
    for _, entry in ipairs(State.terrain_pieces) do
        if entry.regions and #entry.regions > 0 then
            for _, region in ipairs(entry.regions) do
                if kinds[region.kind] then
                    local rfp = Terrain._ensure_region_footprint(region)
                    local bb = rfp and rfp.bounds
                    local in_box = bb
                        and not (max_x < bb.min_x or min_x > bb.max_x or max_z < bb.min_z or min_z > bb.max_z)
                    if in_box then
                        local limit = best_t or max_tts
                        local pred
                        local function base_at(t)
                            return Geometry.circle_overlaps_footprint(at(t), r_tts, rfp)
                        end
                        if Geometry.point_in_footprint(a, rfp) then
                            -- exemption 1: the centre starts inside. Ignore
                            -- the region until the base first clears it, then
                            -- judge the base as usual.
                            local t_clear = nil
                            local tc = step
                            while tc <= limit do
                                if not base_at(tc) then
                                    t_clear = tc
                                    break
                                end
                                tc = tc + step
                            end
                            if t_clear ~= nil then
                                pred = function(t)
                                    return t > t_clear and base_at(t)
                                end
                            end
                        elseif base_at(0) then
                            -- exemption 2: the rim already clips (or touches)
                            -- it; the clip may not get deeper.
                            local d0 = _point_to_footprint_distance_sq(a, rfp)
                            pred = function(t)
                                local p = at(t)
                                return Geometry.point_in_footprint(p, rfp)
                                    or _point_to_footprint_distance_sq(p, rfp) < d0 - Terrain.CLIP_DEPTH_EPS_SQ
                            end
                        else
                            pred = base_at
                        end
                        local lo, hi = 0, nil
                        if pred ~= nil then
                            local t = step
                            while t < limit do
                                if pred(t) then
                                    hi = t
                                    break
                                end
                                lo = t
                                t = t + step
                            end
                            if hi == nil and pred(limit) then
                                hi = limit
                            end
                        end
                        if hi ~= nil then
                            for _ = 1, 12 do
                                local mid = (lo + hi) / 2
                                if pred(mid) then
                                    hi = mid
                                else
                                    lo = mid
                                end
                            end
                            if best_t == nil or hi < best_t then
                                best_t, best_entry = hi, entry
                            end
                        end
                    end
                end
            end
        end
    end
    return best_t, best_entry
end

---Get all terrain pieces a unit is on.
---@param unit_id string
---@return table[] Array of terrain entries
function Terrain.get_terrain_at(unit_id)
    local result = {}
    for _, entry in ipairs(State.terrain_pieces) do
        if Terrain.is_on_terrain(unit_id, entry) then
            table.insert(result, entry)
        end
    end
    return result
end

---Get the first terrain piece at a unit's position with a given skill.
---@param unit_id string
---@param skill_name string
---@return table|nil The terrain entry, or nil
function Terrain.get_terrain_with_skill(unit_id, skill_name)
    for _, entry in ipairs(State.terrain_pieces) do
        if Terrain.is_on_terrain(unit_id, entry) then
            for _, skill in ipairs(entry.skills) do
                local sname = type(skill) == "table" and skill.name or skill
                if sname == skill_name then
                    return entry
                end
            end
        end
    end
    return nil
end

---Check if a terrain entry has a specific skill.
---@param terrain_entry table
---@param skill_name string
---@return number|false level or false
function Terrain._has_skill(terrain_entry, skill_name)
    if not terrain_entry or not terrain_entry.skills then
        return false
    end
    for _, skill in ipairs(terrain_entry.skills) do
        if type(skill) == "table" and skill.name == skill_name then
            return skill.level or 1
        elseif type(skill) == "string" and skill == skill_name then
            return 1
        end
    end
    return false
end

-- =========================================================
-- Skill handlers
-- =========================================================

---Every Events source id a terrain entry's skill handlers can occupy (S27-D2).
---
---Single list so the three teardown/idempotency sites cannot drift apart:
---`Terrain.reset`, `Terrain._unregister_skill_handlers`, and (through the
---latter) `Terrain.rehydrate_after_load`. Deliberately returns the ids for
---ALL skills regardless of what this entry actually has -- `Events.off` on an
---unknown source id is a no-op (events.lua:49), and an over-broad sweep is
---correct while a missed one leaks a listener.
---@param entry table Terrain entry
---@return string[]|nil source_ids nil when the entry has no guid to key on
function Terrain._skill_handler_source_ids(entry)
    if type(entry) ~= "table" or not entry.guid then
        return nil
    end
    local source_id = "terrain:" .. tostring(entry.guid)
    return {
        source_id .. ":boosting",
        source_id .. ":hazardous_activate",
        source_id .. ":hazardous_move",
    }
end

---Drop every skill handler this terrain entry registered.
---@param entry table Terrain entry
function Terrain._unregister_skill_handlers(entry)
    local ids = Terrain._skill_handler_source_ids(entry)
    if not ids then
        return
    end
    for _, source_id in ipairs(ids) do
        Events.off(source_id)
    end
end

---S27-D2: re-register terrain skill handlers for every restored piece.
---
---`_register_skill_handlers` has exactly ONE other production caller,
---`Terrain.register_terrain`, and that only runs at DROP time via
---`Placement.confirm_pending`. The Events subscriptions live in the Lua VM
---and die with it on a save reload / Global-script re-push, while
---`State.terrain_pieces` -- skills and all -- deserializes fine. Verified
---live: terrain listeners 1 -> 0 across a reload with the Boosting piece
---still in state. So without this call on the load path, Boosting and
---Hazardous are silently inert for the rest of the session.
---
---BLAST RADIUS (corrects docs/architecture/game_sequence.md, which lists
---Obscuring as affected): only Boosting (one `on_compute_stat` listener) and
---Hazardous (`on_activation_start` + `on_move_resolved`) register listeners
---at all -- three, matching `Terrain.reset`'s three `Events.off` calls.
---Obscuring is POLLED via `Terrain.check_obscuring`, Arcane via
---`Spells.get_echo_cost`, Concealing via deployment validation; none of the
---three holds a subscription, so none of them was ever broken by a reload.
---
---IDEMPOTENT: `Events.on` appends unconditionally and does NOT dedupe by
---`source_id` (events.lua:17-39 -- the by-source index is a set of event
---NAMES, used only for fast `off`). A second call would therefore stack a
---second Boosting handler (+4 SPD) and a second Hazardous tick. Each entry's
---source ids are swept with `Events.off` before re-registering, which makes
---the function safe to re-run and also safe to call on a WARM VM where the
---handlers are still live.
---
---Tolerant of malformed entries: this runs on the load path, where a throw
---would take down everything queued behind it in `onLoad`.
function Terrain.rehydrate_after_load()
    for _, entry in ipairs(State.terrain_pieces or {}) do
        if type(entry) == "table" and entry.guid then
            Terrain._unregister_skill_handlers(entry)
            Terrain._register_skill_handlers(entry)
        end
    end
end

---Register event handlers for a terrain piece's skills.
---@param entry table Terrain entry
function Terrain._register_skill_handlers(entry)
    local source_id = "terrain:" .. entry.guid

    -- `or {}`: register_terrain always sets `skills`, but rehydrate walks
    -- whatever deserialize/tests put in State.terrain_pieces, and a piece with
    -- no skills at all must be a no-op rather than a throw on the load path.
    for _, skill in ipairs(entry.skills or {}) do
        local sname = type(skill) == "table" and skill.name or skill
        local slevel = type(skill) == "table" and (skill.level or 1) or 1

        if sname == "Boosting" then
            Terrain._register_boosting(entry, source_id, slevel)
        elseif sname == "Hazardous" then
            Terrain._register_hazardous(entry, source_id, slevel)
        end
        -- Arcane: handled in Spells.get_echo_cost() via Terrain.get_terrain_with_skill()
        -- Concealing: handled in deployment validation
        -- Obscuring: handled in Terrain.check_obscuring()
    end
end

---Boosting: +2 SPD for units on the terrain.
---@param entry table Terrain entry
---@param source_id string
---@param _level number Skill level (unused, always +2)
function Terrain._register_boosting(entry, source_id, _level)
    Events.on("on_compute_stat", function(payload)
        if payload.stat_name ~= "spd" then
            return
        end
        if Terrain.is_on_terrain(payload.unit_id, entry) then
            -- S66 (G1): by NAME -- a base on two Boosting pieces gets +2 once.
            if StatMods and StatMods.contribute then
                StatMods.contribute(payload, "Boosting", 2)
            else
                payload.value = payload.value + 2
            end
        end
    end, {
        source_id = source_id .. ":boosting",
        priority = 3,
    })
end

---Claim the once-per-activation Hazardous ledger slot for a (piece, unit) pair.
---Hazardous hits a unit once per piece per activation, but two triggers can fire
---for the same piece in one activation (the activation-start tick and any number
---of on_move_resolved ticks as the unit leaves, re-enters, or shuffles within the
---footprint), so both sites share one ledger. The key carries the unit as well as
---the piece: SKILL_DB["Hazardous"] scopes the limit to each *unit* entering, and
---more than one unit can touch a piece inside a single activation (the active
---unit plus anything it force-moves or grants a move to). Keying on the GUID
---alone would let the first arrival eat the slot for everyone else. Outside an
---activation there is no ledger to dedup against (e.g. a Knockback push during
---the opponent's turn), so the hit always lands.
---@param guid string Terrain piece GUID
---@param unit_id string Unit taking the tick
---@return boolean claimed True if the damage should be applied
local function claim_hazardous_tick(guid, unit_id)
    local act = State.current_activation
    if not act then
        return true
    end
    local key = tostring(guid) .. ":" .. tostring(unit_id)
    if act.hazardous_applied[key] then
        return false
    end
    act.hazardous_applied[key] = true
    return true
end

-- A deeper amber than the refusal amber ({1, 0.7, 0.4}, phases.lua
-- REFUSAL_AMBER / spells.lua _REFUSE_COLOR): a damage tick must not read as a
-- refused action (S63 review, lenses A and C).
local HAZARD_LINE_COLOR = { r = 1, g = 0.6, b = 0.2 }

---S63 (CA-22): the one chat line a Hazardous tick prints -- the tick printed
---nothing before S63, and once a CROSSING can tick, a player would see HP drop
---on a unit that ended on clear ground with no visible reason.
---"<card> crosses <piece> — Hazardous 3" / "… enters …" / "… starts its
---activation on …". Printed before Combat.apply_damage so the line sits above
---the reaction prompts (Protection / Persist) the damage may raise.
---@param unit_id string
---@param entry table Terrain entry
---@param level number
---@param how string|nil "crosses" | "enters" | "starts its activation on"
local function hazard_line(unit_id, entry, level, how)
    if not printToAll then
        return
    end
    local unit = State.units[unit_id]
    local name = (unit and unit.card_name) or unit_id
    local piece = (entry.card_name and entry.card_name ~= "" and entry.card_name) or tostring(entry.guid)
    printToAll(
        tostring(name) .. " " .. (how or "enters") .. " " .. piece .. " — Hazardous " .. tostring(level),
        HAZARD_LINE_COLOR
    )
end

---Apply one Hazardous tick and run the defeat pipeline, SYNCHRONOUSLY.
---Combat.apply_damage only zeroes health; without check_defeat/process_defeat the
---unit lingers as a 0-HP ghost (no mastery, no discard, no activation teardown).
---
---This is the sync fallback of the dual-mode tick. It uses the 3-arg form, so
---Combat.apply_damage never seeds payload.continuations and the defer-pattern
---reactive skills — Persist, Protection, Distract — short-circuit
---(effects/templates.lua Persist :822, Protection :893) and cannot fire. That is
---correct here: the caller has no way to WAIT for a prompt, and queueing one
---silently would let the flow race past it.
---
---Switching to the async 4-arg form is not safe on its own — apply_damage
---returns while the survive prompt is still open, so the surrounding
---Events.fire returns to the emitter's tail, which raises the normal action
---prompt over the survive prompt and strands the drain, dropping the damage
---entirely. What makes async safe is the opt-in `continuations` channel
---(Events.drain_continuations, events.lua): the emitter offers a queue, the move
---handler defers onto it, and the emitter drains it BEFORE running its tail.
---
---COVERAGE, S24 Stage 5 (which emitter takes which path):
---  * ASYNC (offers `continuations`, so Persist / Protection / Distract can fire)
---    — the seven non-forced on_move_resolved emitters: phases.lua _action_move,
---    _action_charge_execute, _action_shift; actions.lua execute_granted_move and
---    execute_granted_ap_action's move branch; effects/spells.lua Trample Through;
---    since S72 effects/spells_swift.lua Rush of Salvation's run (register S-20);
---    and since S71 on_activation_start from actions.lua begin_activation's
---    ASYNC arm (Phases._action_activate), which drains before its tail.
---  * SYNC (still lands here) — on_activation_start from a BARE
---    begin_activation (the test harness, specs) or a direct fire;
---    Movement.force_push / force_pull / teleport_unit, whose call sites run
---    on synchronously (two read `{moved, reason}` -- the Teleport skill and
---    Telekinesis; the pushes ignore the return) and would all have to move
---    into callbacks (deliberately deferred, not bundled -- register D-5);
---    since S63 the two Swaps (Movement.fire_swap_moves, from Amblis
---    Transposition and Swap Spellbound), same sync shape; and every spec /
---    harness call that fires on_move_resolved with a bare payload. Rush of
---    Salvation's run was on this list from S63 to S72; it now seeds
---    `continuations` and drains (register S-20, the Trample Through shape).
---
---Note: the active unit is already exhausted at begin_activation (actions.lua),
---so Persist can never pay its cost on the activation-start tick even on the
---async arm -- but an ally's Protection, the Vexillum absorb and the
---damage_about_to_be_dealt window can answer it there (S71). The reachable
---async Persist cases are a granted or spell-driven move by a still-refreshed
---unit; a Knockback push onto
---a hazard remains sync until the forced-move emitters are converted.
---@param unit_id string
---@param entry table Terrain entry
---@param level number Damage amount
---@param how string|nil the verb for the chat line (see hazard_line)
local function apply_hazardous_damage(unit_id, entry, level, how)
    hazard_line(unit_id, entry, level, how)
    Combat.apply_damage(unit_id, level, { source = "terrain", source_context = { terrain_guid = entry.guid } })
    if State.units[unit_id] and Combat.check_defeat(unit_id) then
        Combat.process_defeat(unit_id, nil) -- no killer; opponent scores via the mastery rule
    end
end

---The ASYNC Hazardous tick: queue one thunk on the emitter's `continuations`
---that announces the tick, applies it through the 4-arg Combat.apply_damage
---(so Persist / Protection / Distract can answer) and threads `done` through
---the defeat. Shared by the activation-start and the move ticks (S71).
---@param data table the event payload (carries `continuations`)
---@param unit_id string
---@param entry table Terrain entry
---@param level number Damage amount
---@param how string the verb for the chat line (see hazard_line)
local function queue_hazard_tick(data, unit_id, entry, level, how)
    table.insert(data.continuations, function(done)
        -- S63 review (lens C): the queue is built at fire time, one
        -- entry per piece; an earlier entry's lethal tick may already
        -- have defeated the unit, so do not announce a tick on a
        -- unit that is gone (apply_damage would no-op anyway).
        if not State.units[unit_id] then
            done()
            return
        end
        local ctx = { source = "terrain", source_context = { terrain_guid = entry.guid } }
        hazard_line(unit_id, entry, level, how)
        Combat.apply_damage(unit_id, level, ctx, function()
            if State.units[unit_id] and Combat.check_defeat(unit_id) then
                -- 3-arg: threads done() so the emitter's tail waits for
                -- the whole defeat (Death Throes and its own deferred
                -- prompts included). Killer stays nil on a terrain kill —
                -- the opponent scores via the mastery rule.
                Combat.process_defeat(unit_id, nil, done)
            else
                done()
            end
        end)
    end)
end

---S80 (CA-15, ruling CP-g): the witness path an on_move_resolved payload
---carries (`data.path`, from Movement.validate_move or Overrun's search), or nil when it has none
---the Hazardous handler can trust -- not a list of at least two finite
---positions, or not starting at `data.origin` and ending at
---`data.destination` (0.001 TTS units), e.g. an emitter that moved the unit
---somewhere other than where the validated path went. nil keeps the chord.
---@param data table the payload
---@return table|nil path
function Terrain._payload_path(data)
    local path = data and data.path
    if type(path) ~= "table" or #path < 2 or not data.origin then
        return nil
    end
    for _, p in ipairs(path) do
        if not Movement.finite_xz(p) then
            return nil
        end
    end
    local function same(a, b)
        local ax, az = Movement.xz(a)
        local bx, bz = Movement.xz(b)
        return math.abs(ax - bx) <= 0.001 and math.abs(az - bz) <= 0.001
    end
    if not Movement.finite_xz(data.origin) or not same(path[1], data.origin) then
        return nil
    end
    if data.destination and Movement.finite_xz(data.destination) and not same(path[#path], data.destination) then
        return nil
    end
    return path
end

---Hazardous: deal damage to non-flying units activating on or moving onto terrain.
---@param entry table Terrain entry
---@param source_id string
---@param level number Damage amount
function Terrain._register_hazardous(entry, source_id, level)
    -- On activation start: damage if unit is on Hazardous terrain
    Events.on("on_activation_start", function(data)
        local unit_id = data.unit_id
        if not Terrain.is_on_terrain(unit_id, entry) then
            return
        end
        -- Flying units are immune
        if EffectRegistry and EffectRegistry.has_skill(unit_id, "Flying") then
            return
        end
        if not claim_hazardous_tick(entry.guid, unit_id) then
            return
        end
        -- S71: DUAL-MODE like the move tick below. Actions.begin_activation's
        -- async arm seeds `continuations` and drains it before its tail, so the
        -- tick queues (UNOWNED, so Events.fire_ordered never captures it: it
        -- runs after every owned trigger, section 14.4 "terrain last") and
        -- goes through the 4-arg apply_damage. A bare begin_activation or a
        -- direct fire offers no table and keeps the inline tick.
        if data.continuations then
            queue_hazard_tick(data, unit_id, entry, level, "starts its activation on")
        else
            apply_hazardous_damage(unit_id, entry, level, "starts its activation on")
        end
    end, {
        source_id = source_id .. ":hazardous_activate",
        priority = 3,
    })

    -- On move resolved: damage if unit moved onto Hazardous terrain.
    -- DUAL-MODE (S24 Stage 5). An emitter that offers `data.continuations` is
    -- promising to drain that queue before running its own tail, so the tick can
    -- go async and the defer-pattern reactions (Persist / Protection / Distract)
    -- become reachable. An emitter that offers no queue gets the old inline path,
    -- bit-identical to before. See apply_hazardous_damage's doc block for which
    -- emitter is on which side.
    Events.on("on_move_resolved", function(data)
        local unit_id = data.unit_id
        -- S63 (CA-22): "entering" is the landing point OR the path. A payload
        -- that says where the unit came from (`origin`) and that the base
        -- physically swept its way there (`traversal = "base"` -- move, charge,
        -- granted moves, Trample Through, forced slides) is judged along the
        -- chord with Terrain.base_path_enters_terrain -- or, since S80, along
        -- the payload's witness `path` when it carries one; a hop (`"none"`: shift
        -- by ruling R-S63-1, teleport, swap) and a bare payload are judged at
        -- the landing point only, as before S63.
        local how = "enters"
        local unit = State.units[unit_id]
        local entered = Terrain.is_on_terrain(unit_id, entry)
        if data.traversal == "line" and data.origin and unit then
            -- S128 (owner call 2026-11-15; RB p13 "Terrain effects will only
            -- apply to a shifting unit if the line traced for the shift crosses
            -- through the terrain."): a SHIFT is judged along its traced line
            -- (Terrain.shift_line_crosses_terrain), not at the landing.
            local dest = data.destination or unit.position
            local crossed = Terrain.shift_line_crosses_terrain(data.origin, dest, Movement.base_radius_of(unit), entry)
            if crossed and not entered then
                how = "crosses"
            end
            entered = crossed
        elseif entered and data.origin and unit then
            -- S63 review (lens A): a unit whose base ALREADY overlapped the
            -- piece where it started is not entering it -- a push that
            -- shuffles it within the piece is free, exactly as a push that
            -- carries it off is. Judged per polygon (S63 verifier): a hop from
            -- one blob of the piece onto another DID enter the second. (A bare
            -- payload has no origin and keeps the endpoint rule; the ledger
            -- made this moot inside an activation.)
            local dest = data.destination or unit.position
            local radius = Movement.base_radius_of(unit)
            entered = Terrain.base_lands_entering_terrain(data.origin, dest, radius, entry)
            -- S80 verifier (V-2, ruling CP-g's "leaving and coming back IS
            -- entering"): a CURVED move that started on the piece, left it and
            -- came back onto it entered it on the way back. HZ-b (S80): a
            -- straight sweep is read the same way, so a chord that starts on
            -- one blob of a multi-polygon piece, crosses another and lands
            -- back on the first entered the one it crossed -- as a hop onto
            -- it already does (per polygon, above).
            local path = nil
            if not entered and data.traversal == "base" then
                path = Terrain._payload_path(data) or { data.origin, dest }
            end
            if path then
                for i = 1, #path - 1 do
                    if Terrain.base_path_enters_terrain(path[i], path[i + 1], radius, entry) then
                        entered = true
                        break
                    end
                end
            end
        elseif not entered and data.traversal == "base" and data.origin then
            local dest = data.destination or (unit and unit.position)
            if unit and dest then
                local radius = Movement.base_radius_of(unit)
                local path = Terrain._payload_path(data)
                if path then
                    -- S80 (CA-15, ruling CP-g): a CURVED move did not sweep
                    -- the chord -- its base went along the witness path
                    -- Movement.validate_move returned. Judged per segment: a
                    -- segment that starts on the piece is exempt (clause 0),
                    -- so leaving and coming back IS entering.
                    entered = false
                    for i = 1, #path - 1 do
                        if Terrain.base_path_enters_terrain(path[i], path[i + 1], radius, entry) then
                            entered = true
                            break
                        end
                    end
                else
                    entered = Terrain.base_path_enters_terrain(data.origin, dest, radius, entry)
                end
                how = "crosses"
            end
        end
        if not entered then
            return
        end
        -- Flying units are immune
        if EffectRegistry and EffectRegistry.has_skill(unit_id, "Flying") then
            return
        end
        -- Claimed BEFORE the branch, so dedup semantics are identical on both
        -- paths. Accepted consequence: if the queued continuation is later
        -- dropped wholesale (Phases._resume_after_move discards a stashed
        -- continuation when the activation ended — the mover died to an Overwatch
        -- shot) the (piece, unit) slot is burned for the rest of the activation
        -- without any damage landing. The mover is dead, so that is fine — but it
        -- makes "a queued continuation may never execute" a LEGAL outcome, and
        -- nothing below may hold state that only done() releases.
        if not claim_hazardous_tick(entry.guid, unit_id) then
            return
        end
        if data.continuations then
            queue_hazard_tick(data, unit_id, entry, level, how)
        else
            apply_hazardous_damage(unit_id, entry, level, how)
        end
    end, {
        source_id = source_id .. ":hazardous_move",
        priority = 3,
    })
end

-- =========================================================
-- Obscuring: LoS wrapper
-- =========================================================

--- S142 fix round (m4): the screening list is reused, emptied by count, so a
--- trace allocates nothing for it. `_screens_busy` guards a nested trace (a
--- replaced Movement.has_los that asks again): that one gets fresh tables.
local _scr_fps, _scr_entries = {}, {}
local _screens_busy = false

---Is a base of `r_tts` (TTS units; 0 = a bare point) at `xz` on footprint `fp`?
local function _origin_on(xz, r_tts, fp)
    if r_tts > 0 then
        return Geometry.circle_overlaps_footprint(xz, r_tts, fp)
    end
    return Geometry.point_in_footprint(xz, fp)
end

---S142: the footprints of every Obscuring piece that screens a line traced
---from a base of `origin_radius` inches centred at `origin_xz`, i.e. every
---Obscuring piece that base is NOT on. SKILL_DB "Obscuring": "Only units on
---this terrain can trace line of sight through it." -- "on" is game_rules
---§9.2's "any part of its base is inside the flat area" (the read
---Terrain.is_on_terrain makes: Geometry.circle_overlaps_footprint; a bare
---point is "on" when it is inside). Returns the count (0 = nothing screens:
---no Obscuring piece on the table, or the origin stands on every one, and the
---callers return before any trace) and the two parallel lists.
---@param origin_xz table {x, z}
---@param origin_radius number|nil inches; nil / non-positive = a bare point
---@return integer n
---@return table fps
---@return table entries
local function _obscuring_screens(origin_xz, origin_radius)
    local fps, entries = _scr_fps, _scr_entries
    if _screens_busy then
        fps, entries = {}, {}
    end
    local n = 0
    local r_tts = 0
    if type(origin_radius) == "number" and origin_radius > 0 then
        r_tts = (Movement and Movement.to_tts) and Movement.to_tts(origin_radius) or origin_radius
    end
    for _, entry in ipairs(State.terrain_pieces or {}) do
        if Terrain._has_skill(entry, "Obscuring") then
            local fp = Terrain._ensure_footprint(entry)
            if fp then
                if not _origin_on(origin_xz, r_tts, fp) then
                    n = n + 1
                    fps[n] = fp
                    entries[n] = entry
                end
            end
        end
    end
    return n, fps, entries
end

---Does the segment o -> p meet the interior of any of the first `n`
---footprints? The origin is outside every one of them (the waiver above
---dropped any piece it is on), so its inside test is hoisted out (m4).
---Geometry.segment_meets_footprint_interior is true when `p` is inside, so a
---point inside the mire is never seen from outside it (FAQ p18, DEATHSHROUD
---MIRE: "It cannot trace Los to any part of the unit through the mire"), and
---it catches a chord that crosses the inside through two vertices (m3).
local function _crosses_any(o, p, n, fps)
    for i = 1, n do
        if Geometry.segment_meets_footprint_interior(o, p, fps[i], true) then
            return i
        end
    end
    return nil
end

---S142: is the line of SIGHT from `origin_pos` to the bare point `point_pos`
---screened by Obscuring? The position form of Terrain.check_obscuring, for a
---line that ends at a point, not at a unit (a shift's destination: game_rules
---§6.5 "Trace LoS to a chosen destination point"). SKILL_DB "Obscuring":
---"Only units on this terrain can trace line of sight through it." -- a piece
---the tracing unit's base (`origin_radius` inches at `origin_pos`) stands on
---is waived. July 2026 FAQ p18: "Q: Does the Obscuring ability block LoS for
---abilities and spells? A: Yes."
---@param origin_pos table {x,y,z} or {x=,y=,z=}
---@param point_pos table
---@param origin_radius number|nil inches; nil = a bare point (no waiver by base)
---@return boolean blocked
---@return table|nil entry the first screening piece (for the blocker record)
function Terrain.obscuring_blocks_point(origin_pos, point_pos, origin_radius)
    if not State.terrain_pieces or #State.terrain_pieces == 0 then
        return false, nil
    end
    local o = _xz_point(origin_pos)
    local p = _xz_point(point_pos)
    if not o or not p then
        return false, nil
    end
    local n, fps, entries = _obscuring_screens(o, origin_radius)
    if n == 0 then
        return false, nil
    end
    local hit = _crosses_any(o, p, n, fps)
    if hit then
        return true, entries[hit]
    end
    return false, nil
end

---Check if Obscuring terrain blocks LoS between two units.
---Returns true if LoS is BLOCKED by obscuring terrain.
---A unit ON the obscuring terrain is not blocked by it.
---
---S142 (owner ruling 2026-11-16, over the July 2026 FAQ p18, DEATHSHROUD MIRE:
---"Q: Can a unit outside of this terrain trace LoS to another unit that is
---only halfway inside? A: It cannot trace Los to any part of the unit through
---the mire."): the target is seen when a line from the centre of the origin's
---base to ANY point of the target's base crosses no Obscuring piece the
---origin is not on (a line that crosses the mire does not count). Traced
---exactly as game_rules §8 / RB p11 and Movement.has_los_to_base trace: the
---centre line first, then the same Movement.LOS_RIM_SAMPLES rim points at the
---same angles; the rim is the whole search space (Movement's _trace_to_base:
---the ray to any interior point of the base passes the near rim first).
---
---`los` (S142 fix round, M1): `{ exclude = {...}, opts = {...} }`, the very
---arguments the caller's Movement.has_los_to_base got. With it, a sample
---counts only when its ONE line is clear of the mire AND of every LoS blocker
---(Movement.has_los on that line, the Pinpoint opts included) -- so a target
---whose only mire-free lines are screened by a unit is not seen through some
---other, mire-crossing line. Call it after the caller's own LoS trace
---succeeded: then "blocked" means the mire is what hides it. Without `los`
---(every other reader) the answer is the mire alone, as before.
---@param origin_id string Attacker/origin unit ID
---@param target_id string Target unit ID
---@param los table|nil {exclude=table, opts=table|nil}
---@return boolean blocked True if obscuring terrain blocks LoS
function Terrain.check_obscuring(origin_id, target_id, los)
    local origin = State.units[origin_id]
    local target = State.units[target_id]
    if not origin or not target then
        return false
    end
    -- Per SKILL_DB["Obscuring"]: "Only units ON this terrain can trace line
    -- of sight through it." The shooter (origin) is the one tracing LoS, so
    -- only their location waives the block (Terrain.is_on_terrain's read).
    -- The target's radius is read only once the centre line is screened.
    return Terrain.obscuring_blocks_base(origin.position, origin, target.position, target, los)
end

---Is one sample line clear: of the mire, and (with `los`) of every LoS blocker?
local function _sample_clear(o, p, n, fps, los, origin_pos, py)
    if _crosses_any(o, p, n, fps) then
        return false
    end
    if not los then
        return true
    end
    return Movement.has_los(origin_pos, { p[1], py, p[2] }, los.exclude, los.opts).clear == true
end

---The centre line, then the rim (see check_obscuring). A plain function of
---its inputs, so no closure is built per call.
local function _trace_base(o, t, n, fps, los, origin_pos, target_pos, target_radius)
    local ty = target_pos[2] or target_pos.y or 0
    if _sample_clear(o, t, n, fps, los, origin_pos, ty) then
        return false
    end
    local radius = target_radius
    if type(radius) == "table" then
        radius = Movement.base_radius_of(radius)
    end
    if type(radius) ~= "number" or radius ~= radius or radius <= 0 then
        return true
    end
    local r_tts = Movement.to_tts(radius)
    -- A PURE speedup: a base wholly inside a screening piece (with a hair of
    -- margin, so no rim sample can sit on an edge) has every rim sample inside
    -- it, and a line ending inside a footprint crosses it -- the loop below
    -- would answer "blocked" after all its samples.
    for i = 1, n do
        if Geometry.circle_inside_footprint(t, r_tts + 1e-6, fps[i]) then
            return true
        end
    end
    local count = Movement.LOS_RIM_SAMPLES or 32
    local p = { 0, 0 }
    for k = 0, count - 1 do
        local ang = (2 * math.pi * k) / count
        p[1] = t[1] + r_tts * math.cos(ang)
        p[2] = t[2] + r_tts * math.sin(ang)
        if _sample_clear(o, p, n, fps, los, origin_pos, ty) then
            return false
        end
    end
    return true
end

---S142: the POSITION form of Terrain.check_obscuring -- for a reader that
---asks about a base standing somewhere it is not yet (the bot's fire-post
---search). Same trace, same waiver, same samples, same `los`.
---@param origin_pos table the tracing unit's base centre
---@param origin_radius number|table|nil inches, or a unit table (its base_radius_of)
---@param target_pos table the target base centre
---@param target_radius number|table|nil inches, or a unit table (read lazily)
---@param los table|nil {exclude=table, opts=table|nil} (see check_obscuring)
---@return boolean blocked
function Terrain.obscuring_blocks_base(origin_pos, origin_radius, target_pos, target_radius, los)
    if not State.terrain_pieces or #State.terrain_pieces == 0 then
        return false
    end
    local o = _xz_point(origin_pos)
    local t = _xz_point(target_pos)
    if not o or not t then
        return false
    end
    if type(origin_radius) == "table" then
        origin_radius = Movement.base_radius_of(origin_radius)
    end
    local outer = _screens_busy
    local n, fps = _obscuring_screens(o, origin_radius)
    if n == 0 then
        return false
    end
    _screens_busy = true
    local blocked = _trace_base(o, t, n, fps, los, origin_pos, target_pos, target_radius)
    _screens_busy = outer
    return blocked
end

-- =========================================================
-- Concealing: deployment check
-- =========================================================

---Is `position` legal ground for an Ambush deploy? POSITION-BASED on purpose:
---`SKILL_DB["Concealing"]` is consulted while validating a STAGED card, and
---the unit does not exist yet at that moment -- so the caller has a card name
---and a base radius, never a `unit_id`. `Bridge.validate_placement` is the
---only production caller; `Terrain.can_deploy_on_concealing` below delegates
---here rather than keeping its own copy of the geometry.
---
---TWO conditions, both required:
---
---  1. **The whole base is inside the Concealing footprint.**
---     `game_rules.md:515` -- "**Ambush**: Can deploy on concealing terrain.
---     Can deploy engaged. Cannot deploy partially inside terrain." Hence
---     `circle_inside_footprint`, not `circle_overlaps_footprint`.
---
---  2. **The base is clear of every tall AND short region.** Deathshroud Mire
---     -- the only Concealing card in CARD_DB -- ships `tall` region polygons
---     INSIDE its own footprint, so condition 1 alone puts the ambusher in the
---     rocks. The obstacle predicate is `Placement._is_obstacle_region`, NOT a
---     second `kind == "tall" or kind == "short"` list: placement.lua's own
---     comment records what happened the last time two copies existed ("the
---     overlay lied about where a husk could go"). Regions of ALL registered
---     pieces count, not just the Concealing one -- a base can sit inside the
---     mire and still clip the boulder on the piece next to it.
---
---Note the asymmetry with the ordinary deployment-zone path, which does NOT
---region-test at all: a unit may be deployed into a rock inside its own zone.
---That is a pre-existing gap in `Bridge.validate_placement` and deliberately
---not changed here -- widening it would alter every normal deploy.
---@param position table {x, y, z} or {x=,y=,z=}
---@param radius number Base radius in GAME INCHES (converted internally).
---@return boolean ok
---@return string|nil reason Diagnostic when false.
function Terrain.concealing_deploy_ok(position, radius)
    local p = _xz_point(position)
    if not p then
        return false, "unreadable position"
    end
    local r_tts = (Movement and Movement.to_tts) and Movement.to_tts(radius or 0) or (radius or 0)

    -- `grazed` exists so the caller can tell "the player was aiming at the
    -- mire and overhung it" from "the player is nowhere near any Concealing
    -- terrain". Only the first deserves a message about terrain; the second is
    -- an ordinary missed-the-deployment-zone drop and must not be dressed up
    -- as an Ambush failure.
    local host, grazed = nil, nil
    for _, entry in ipairs(State.terrain_pieces or {}) do
        if Terrain._has_skill(entry, "Concealing") then
            local fp = Terrain._ensure_footprint(entry)
            if fp then
                if Geometry.circle_inside_footprint(p, r_tts, fp) then
                    host = entry
                    break
                elseif not grazed and Geometry.circle_overlaps_footprint(p, r_tts, fp) then
                    grazed = entry
                end
            end
        end
    end
    if not host then
        if grazed then
            return false, "base only partly inside " .. (grazed.card_name or "terrain")
        end
        return false, nil
    end

    for _, entry in ipairs(State.terrain_pieces or {}) do
        for _, region in ipairs(entry.regions or {}) do
            if Placement and Placement._is_obstacle_region and Placement._is_obstacle_region(region) then
                local rfp = Terrain._ensure_region_footprint(region)
                if rfp and Geometry.circle_overlaps_footprint(p, r_tts, rfp) then
                    return false, "inside obstacle on " .. (entry.card_name or "terrain")
                end
            end
        end
    end

    return true, nil
end

---Check if a unit can deploy on concealing terrain (requires Ambush skill).
---
---Kept as the unit-id-shaped entry point for callers that DO have a unit --
---the Stage 3 bot asking "could this unit have deployed there?" after the
---fact, and terrain_spec's coverage. It DELEGATES to
---`Terrain.concealing_deploy_ok` so there is one copy of the geometry; it is
---no longer the dead decoy it was for its whole life before S28 Stage D.
---@param unit_id string
---@param position table {x, y, z}
---@return boolean
function Terrain.can_deploy_on_concealing(unit_id, position)
    -- Unit must have Ambush skill
    if not EffectRegistry or not EffectRegistry.has_skill(unit_id, "Ambush") then
        return false
    end
    local unit = State.units and State.units[unit_id]
    -- The same base Terrain.is_on_terrain measures (S59, CA-18).
    local radius = Movement.base_radius_of(unit)
    local ok = Terrain.concealing_deploy_ok(position, radius)
    return ok
end

-- =========================================================
-- Reset (for testing)
-- =========================================================

function Terrain.reset()
    -- `or {}` is load-bearing. State.terrain_pieces is created by State.init()
    -- (state.lua:71), and reset() is called from paths that can run before it
    -- ever has in this VM -- Placement.reset (placement.lua:866) and the
    -- test_harness sandbox wrappers. In the wrappers the call sits OUTSIDE the
    -- wrapper's own pcall, so a throw here does not fail one line: it aborts
    -- the whole teardown, skipping the snapshot / hot-seat / seat restores that
    -- keep a live session usable. Nothing here needs the field to exist -- the
    -- post-condition is an empty list either way.
    for _, entry in ipairs(State.terrain_pieces or {}) do
        -- S27-D2: the id list moved to Terrain._skill_handler_source_ids so
        -- this teardown and rehydrate's idempotency sweep share one source of
        -- truth. A skill that starts registering a listener has to be added in
        -- exactly one place or reset silently starts leaking it.
        Terrain._unregister_skill_handlers(entry)
    end
    State.terrain_pieces = {}
end
