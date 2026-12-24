-- Movement: distance, LoS/LoE, move/charge/shift validation, deployment zones.
-- Depends on: Config, State, Engagement (for charge/reinforcement checks).

Movement = {}

-- =========================================================
-- Internal helpers
-- =========================================================

---Extract x, z from a position (supports both {x,y,z} arrays and {x=X,y=Y,z=Z} tables).
---@param pos table
---@return number x, number z
local function _get_xz(pos)
    if pos.x then
        return pos.x, pos.z
    end
    return pos[1], pos[3]
end

---Extract x, y, z from a position (supports both formats).
---@param pos table
---@return number x, number y, number z
local function _get_xyz(pos)
    if pos.x then
        return pos.x, pos.y, pos.z
    end
    return pos[1], pos[2], pos[3]
end

---Copy a position into a fresh array-shaped {x, y, z} table (shape-tolerant
---read). Used to de-alias the three forced-move writers (force_push,
---force_pull, teleport_unit): unit.position, the on_move_resolved payload's
---`destination`, and the returned `new_position` must each own their own
---table, or a later mutation of one silently mutates the others.
---@param pos table
---@return table {x, y, z}
local function _copy_xyz(pos)
    local x, y, z = _get_xyz(pos)
    return { x, y, z }
end

---S63 (CA-22): the ONE public position copy for an on_move_resolved
---payload's `origin` (S63 review, lens C: the stage had six private spellings
---of this). Either shape in, the array shape out, y defaulting to 1 (a
---2-D fixture position); a non-table reads nil instead of throwing, so an
---emitter whose unit has no position still fires a bare payload.
---@param pos table|nil
---@return table|nil {x, y, z}
function Movement.copy_xyz(pos)
    if type(pos) ~= "table" then
        return nil
    end
    return { pos.x or pos[1], pos.y or pos[2] or 1, pos.z or pos[3] }
end

---S63 (CA-22): the two on_move_resolved events of a §14.5 Swap (Amblis
---Transposition, Swap Spellbound). Until S63 the swaps fired nothing, so a
---unit swapped ONTO a Hazardous piece never ticked. One event per unit, the
---sync forced shape (no `continuations`, like push / pull -- register D-5),
---`traversal = "none"`: a swap is a hop, judged at the landing point.
---Listeners: the Hazardous tick wakes; Overwatch skips `forced`; Trapjaw
---Chain wants a pull. Lives beside Movement.swap_fit_ok, the one Swap read.
---@param unit_a string
---@param from_a table a's old position
---@param to_a table a's new position
---@param unit_b string
---@param from_b table
---@param to_b table
---@param continuations table|nil S268: a list the caller DRAINS after this
---       returns (Events.drain_continuations) -- both events carry it, so the
---       Hazardous tick queues its async arm there (a lethal tick's defeat,
---       Last Wail's offer included, completes before the caller goes on).
---       nil: the synchronous shape, as before.
function Movement.fire_swap_moves(unit_a, from_a, to_a, unit_b, from_b, to_b, continuations)
    for _, m in ipairs({ { unit_a, from_a, to_a }, { unit_b, from_b, to_b } }) do
        if State.units[m[1]] then
            Events.fire("on_move_resolved", {
                unit_id = m[1],
                origin = Movement.copy_xyz(m[2]),
                destination = Movement.copy_xyz(m[3]),
                forced = true,
                force_type = "swap",
                traversal = "none",
                continuations = continuations,
            })
        end
    end
end

-- =========================================================
-- Public position-shape accessors (A3, S22 carry-over)
-- =========================================================
-- Every raw `pos[1]` / `pos.x` reader in the engine is a latent crash (or,
-- for readers that only build a table rather than doing arithmetic, a
-- silent data-loss bug) waiting for a position that happens to carry the
-- other shape — e.g. a unit that was ever force-pushed/pulled/teleported
-- before the old centre clamp (removed S62) was fixed to return the array
-- shape, or any caller handed a live TTS getPosition() result (always
-- keyed). Route
-- through these instead of indexing positions directly.

---Shape-tolerant x, z accessor (public wrapper around _get_xz).
---@param pos table|nil
---@return number|nil x
---@return number|nil z
function Movement.xz(pos)
    if not pos then
        return nil, nil
    end
    return _get_xz(pos)
end

---Shape-tolerant x, y, z accessor (public wrapper around _get_xyz).
---@param pos table|nil
---@return number|nil x
---@return number|nil y
---@return number|nil z
function Movement.xyz(pos)
    if not pos then
        return nil, nil, nil
    end
    return _get_xyz(pos)
end

---2D {x, z} point array from a position (shape-tolerant), or nil when the
---position is missing/unreadable. Matches the array shape Geometry expects.
---@param pos table|nil
---@return table|nil {x, z}
function Movement.xz_point(pos)
    local x, z = Movement.xz(pos)
    if x == nil or z == nil then
        return nil
    end
    return { x, z }
end

---S50 W5: the x, y, z of a USABLE position, or nil. A usable position is a
---table -- keyed when `.x` is set, else array (the _get_xyz rule, so a drag's
---{x, y, z} array and a getPosition() table both pass) -- whose three
---coordinates are all FINITE numbers. `type(n) == "number"` alone is not
---enough: NaN and +/-inf are numbers, and NaN slips through every `>` test
---(`NaN > limit` is false). The one shape gate for answer-supplied
---destinations: the granted Actions door, the Teleport resolver, and phases'
---destination answers. MUST NOT THROW (decision callbacks call it).
---@param pos any
---@return number|nil x
---@return number|nil y
---@return number|nil z
function Movement.finite_xyz(pos)
    if type(pos) ~= "table" then
        return nil
    end
    local x, y, z
    if pos.x then
        x, y, z = pos.x, pos.y, pos.z
    else
        x, y, z = pos[1], pos[2], pos[3]
    end
    local function finite(n)
        return type(n) == "number" and n == n and n ~= math.huge and n ~= -math.huge
    end
    if finite(x) and finite(y) and finite(z) then
        return x, y, z
    end
    return nil
end

---S61: the x/z half of finite_xyz for the predicates whose callers may
---omit y -- true when BOTH x and z are finite numbers (NaN and +/-inf read
---false). validate_shift and validate_charge_destination refuse a position
---that fails it as "not a position" before any geometric clause can give a
---NaN a misleading reason.
---@param pos any
---@return boolean
function Movement.finite_xz(pos)
    if type(pos) ~= "table" then
        return false
    end
    local x, z = _get_xz(pos)
    local function finite(n)
        return type(n) == "number" and n == n and n ~= math.huge and n ~= -math.huge
    end
    return finite(x) and finite(z)
end

-- =========================================================
-- Scale conversion
-- =========================================================

---Convert TTS distance to game inches.
---@param tts_dist number
---@return number
function Movement.to_inches(tts_dist)
    return tts_dist / Config.SCALE_FACTOR
end

--- Maximum distance (inches) past the SPD limit that we'll silently clamp
--- back onto the speed circle instead of rejecting. Beyond this, the move
--- is considered an overrun and snaps the standee back to its origin.
--- 0.5" leaves precise edge plays intact (drop-on-circle still resolves at
--- exactly SPD) while absorbing TTS physics jiggle.
---
--- D13 (S25 Stage B): this is the same auto-nudge allowance the deploy drop
--- and terrain/husk placement use, so Config.PLACEMENT_AUTOCORRECT_TOLERANCE
--- is the single source of truth. This field stays as the fallback for a
--- build whose Config predates that key.
Movement.SPEED_CLAMP_TOLERANCE_INCHES = 0.5

---Resolve the speed-clamp tolerance in inches. Read at CALL time (not at
---load time) so a Config change takes effect without reloading the module
---tables -- and so a test can prove the constant is actually consulted.
---@return number inches
function Movement.speed_clamp_tolerance()
    local configured = Config and Config.PLACEMENT_AUTOCORRECT_TOLERANCE
    if type(configured) == "number" then
        return configured
    end
    return Movement.SPEED_CLAMP_TOLERANCE_INCHES or 0.5
end

---Project a destination onto the SPD-radius circle around `origin` if the
---requested move overshoots by less than SPEED_CLAMP_TOLERANCE_INCHES. The
---returned destination is at exactly `spd_inches` from origin along the
---same vector (so the player's intended direction is preserved). Returns
---the destination unchanged when no clamping is needed; returns nil when
---the overshoot is too large to clamp.
---@param origin table
---@param destination table
---@param spd_inches number
---@return table|nil clamped_destination
---@return boolean was_clamped
function Movement.clamp_to_speed(origin, destination, spd_inches)
    local ox = origin[1] or origin.x or 0
    local oz = origin[3] or origin.z or 0
    local dx = (destination[1] or destination.x or 0) - ox
    local dz = (destination[3] or destination.z or 0) - oz
    local center_dist = math.sqrt(dx * dx + dz * dz)
    local dist_inches = Movement.to_inches(center_dist)
    if dist_inches <= spd_inches + 0.001 then
        return destination, false
    end
    if dist_inches > spd_inches + Movement.speed_clamp_tolerance() then
        return nil, false
    end
    local target_tts = Movement.to_tts(spd_inches)
    local factor = target_tts / center_dist
    local y = destination[2] or destination.y or (origin[2] or origin.y or 1)
    return { ox + dx * factor, y, oz + dz * factor }, true
end

---Hard-project a destination onto (or inside) the `max_inches`-radius
---circle around `origin` — unlike clamp_to_speed, this ALWAYS caps the
---distance rather than only fixing up small (SPEED_CLAMP_TOLERANCE_INCHES)
---overshoots and leaving larger ones for a caller's separate validate/
---reject step. Intended for a fixed movement grant ("that ally moves up to
---N inches") that has no unit SPD stat of its own to validate against, so
---the cap must be self-enforcing. Center-to-center by design, matching
---clamp_to_speed: this measures the SAME unit's own displacement between
---two of its own positions, not a rim-to-rim gap between two different
---units' bases, so the rim-to-rim convention (Movement.is_within) does not
---apply here — see Task B3 piece 3.
---
---Deliberately copies clamp_to_speed's raw pos[1]/pos.x indexing rather
---than routing through Movement.xyz/Movement.xz (the shape-tolerant
---accessors declared above, ~movement.lua:42-51) — this keeps the two
---clamp functions in lockstep with each other. Do not "fix" this one in
---isolation without updating its sibling too.
---@param origin table
---@param destination table
---@param max_inches number
---@return table clamped_destination Always within max_inches of origin
---@return boolean was_clamped
function Movement.clamp_to_max_distance(origin, destination, max_inches)
    local ox = origin[1] or origin.x or 0
    local oz = origin[3] or origin.z or 0
    local dx = (destination[1] or destination.x or 0) - ox
    local dz = (destination[3] or destination.z or 0) - oz
    local center_dist = math.sqrt(dx * dx + dz * dz)
    local max_tts = Movement.to_tts(max_inches)
    if center_dist <= max_tts + 0.001 then
        return destination, false
    end
    local factor = max_tts / center_dist
    local y = destination[2] or destination.y or (origin[2] or origin.y or 1)
    return { ox + dx * factor, y, oz + dz * factor }, true
end

---Convert game inches to TTS distance.
---@param inches number
---@return number
function Movement.to_tts(inches)
    return inches * Config.SCALE_FACTOR
end

---Convert TTS distance to game inches.
---@param tts_units number
---@return number
function Movement.from_tts(tts_units)
    return tts_units / Config.SCALE_FACTOR
end

-- =========================================================
-- Distance functions
-- =========================================================

---2D Euclidean distance on the XZ plane between two positions.
---@param pos1 table Position {x,y,z} or {x=X,y=Y,z=Z}
---@param pos2 table Position {x,y,z} or {x=X,y=Y,z=Z}
---@return number distance in TTS units (= game inches at 1:1 scale)
function Movement.distance(pos1, pos2)
    local x1, z1 = _get_xz(pos1)
    local x2, z2 = _get_xz(pos2)
    local dx = x1 - x2
    local dz = z1 - z2
    return math.sqrt(dx * dx + dz * dz)
end

---THE engagement predicate: are two units nearby -- within engagement range
---(rim-to-rim) AND in line of effect? Engagement.update applies exactly this
---to every enemy pair.
---
---S123 (owner ruling 2026-11-15, "change it then, according to rulebook";
---"FAQ is above my rulings"): July 2026 RB p11 -- "Nearby enemy units
---(within 1") and line of effect (LoE) are considered engaged in melee
---combat." -- and RB p27 "Nearby: Within 1" and in LoE." So two bases within
---1" across a tall wall are NOT engaged (S64 had made engagement distance-
---only on the January glossary). LoE is Movement.units_in_loe: symmetric,
---centre to ANY point of the other base (G32), tall terrain only. The
---distance term runs first, so a pair out of reach costs no trace.
---@param unit_id1 string
---@param unit_id2 string
---@return boolean
function Movement.is_nearby(unit_id1, unit_id2)
    local u1 = State.units[unit_id1]
    local u2 = State.units[unit_id2]
    if not u1 or not u2 then
        return false
    end
    local in_range
    if Bridge and Bridge.within_rim then
        in_range = Bridge.within_rim(unit_id1, unit_id2, Config.ENGAGEMENT_RANGE)
    else
        in_range = Movement.distance(u1.position, u2.position) <= Movement.to_tts(Config.ENGAGEMENT_RANGE)
    end
    if not in_range then
        return false
    end
    return Movement.units_in_loe(unit_id1, unit_id2)
end

---S203 (Nar'Tak stage 6): Spotter's printed 6 inches.
Movement.SPOTTER_RANGE_INCHES = 6

---S203: does a Spotter of `attacker_id`'s side let it ignore other units for a
---charge or a ranged attack on `target_id`? Hunter's Scenthound: "Allies ignore
---other units when moving or tracing LoS to perform charges and ranged attacks
---against enemies within 6" of this unit." True when the target is an ENEMY of
---the attacker and a living unit of the attacker's owner with Spotter (the
---attacker itself included: "an ally" includes itself) is within 6" of it, rim
---to rim, AND in line of effect (Movement.is_within: July RB p11, "Whenever a
---spell, action, ability, or effect requires a measurement, it also requires
---LoE", as Disruptor and Catalyst read it). Only tall terrain cuts line of
---effect (Movement.units_in_loe), never a unit, so the units being ignored do
---not switch it off. (S203 fix round: the first ruling was distance only, on
---the false premise that those units would cut it.) A unit at 0 health or
---mid-defeat does not count. Read when a charge or a shot is validated.
---@param attacker_id string
---@param target_id string
---@return boolean covered
---@return string|nil spotter_id
function Movement.spotter_covers(attacker_id, target_id)
    local a = attacker_id and State.units[attacker_id]
    local t = target_id and State.units[target_id]
    if not (a and t) or a.owner == nil or t.owner == nil or t.owner == a.owner then
        return false, nil
    end
    if not (EffectRegistry and EffectRegistry.has_skill) then
        return false, nil
    end
    local best = nil
    for uid, u in pairs(State.units) do
        if
            u.owner == a.owner
            and not u._defeating
            and (tonumber(u.health) or 0) > 0
            and EffectRegistry.has_skill(uid, "Spotter")
            and Movement.is_within(uid, target_id, Movement.SPOTTER_RANGE_INCHES)
        then
            if best == nil or uid < best then
                best = uid
            end
        end
    end
    return best ~= nil, best
end

---S203: the line-of-sight opts of a charge's declaration or a ranged attack by
---`attacker_id` on `target_id`: `{ ignore_units = true }` with Pinpoint ("trace
---line of sight through other units") or a covering Spotter
---(Movement.spotter_covers), else nil. The ONE read for combat.lua's ranged
---geometry, the charge declaration and the agent view's blocker texts.
---@param attacker_id string
---@param target_id string
---@return table|nil
function Movement.los_opts_for(attacker_id, target_id)
    if EffectRegistry and EffectRegistry.has_skill and EffectRegistry.has_skill(attacker_id, "Pinpoint") then
        return { ignore_units = true }
    end
    if Movement.spotter_covers(attacker_id, target_id) then
        return { ignore_units = true }
    end
    return nil
end

---Check if a unit is within a given range (in game inches) of a target.
---Uses rim-to-rim distance when Bridge is loaded (production and Bridge-
---aware specs); falls back to center-to-center for legacy specs that
---don't require Bridge.
---@param unit_id string
---@param target_id string
---@param range number Range in game inches
---@return boolean
function Movement.is_within(unit_id, target_id, range)
    if not Movement.is_within_distance(unit_id, target_id, range) then
        return false
    end
    -- S121: July 2026 rulebook p11: "Whenever a spell, action, ability, or
    -- effect requires a measurement, it also requires LoE."; RB p27 "Nearby:
    -- Within 1" and in LoE." Every caller of this predicate is such a
    -- measurement (the S121 call-site walk); the distance-only form is
    -- Movement.is_within_distance.
    return Movement.units_in_loe(unit_id, target_id)
end

---S121: the DISTANCE half of Movement.is_within, with no line of effect --
---for the measurements no July text puts LoE on (deploy-phase attachment
---swaps). Rim-to-rim with Bridge, centre-to-centre without.
---@param unit_id string
---@param target_id string
---@param range number Range in game inches
---@return boolean
function Movement.is_within_distance(unit_id, target_id, range)
    local u1 = State.units[unit_id]
    local u2 = State.units[target_id]
    if not u1 or not u2 then
        return false
    end
    if Bridge and Bridge.within_rim then
        return Bridge.within_rim(unit_id, target_id, range)
    end
    return Movement.distance(u1.position, u2.position) <= Movement.to_tts(range)
end

---S121: is there line of effect between two units? RB p11: LoE is traced
---"from an effect's point of origin or the center of the originating unit's
---base to any point of the target's base". The July text names no origin for
---"nearby", and the callers pass the two units in either order, so this is
---SYMMETRIC: clear when the line from either unit's centre reaches any point
---of the other's base (Movement.has_loe_to_base). Only tall terrain blocks
---it (units and husks never block LoE, §9.1), so a board with no tall
---region always reads true.
---@param unit_a string
---@param unit_b string
---@return boolean
function Movement.units_in_loe(unit_a, unit_b)
    local a = State.units[unit_a]
    local b = State.units[unit_b]
    if not a or not b or not a.position or not b.position then
        return false
    end
    if Movement.has_loe_to_base(a.position, b.position, Movement.base_radius_of(b)).clear then
        return true
    end
    return Movement.has_loe_to_base(b.position, a.position, Movement.base_radius_of(a)).clear == true
end

---S121: line of effect between a unit and a POSITION (a point, or a base of
---`pos_radius` inches standing there). Symmetric like units_in_loe: the unit's
---centre to any point of the thing at `pos`, or `pos` to any point of the
---unit's base.
---@param unit_id string
---@param pos table
---@param pos_radius number|nil
---@return boolean
function Movement.unit_point_in_loe(unit_id, pos, pos_radius)
    local u = State.units[unit_id]
    if not u or not u.position or type(pos) ~= "table" then
        return false
    end
    if Movement.has_loe_to_base(u.position, pos, pos_radius).clear then
        return true
    end
    return Movement.has_loe_to_base(pos, u.position, Movement.base_radius_of(u)).clear == true
end

---Rim distance in game inches from a unit's base edge to a bare POSITION.
---
---The measurement half of Movement.is_within_position, exposed because a caller
---that has to PRINT the number a decision was made on -- endgame.lua's
---no-valid-claims diagnostic dump, which exists precisely to explain a visual
---halo / engine threshold mismatch -- must not hand-roll the arithmetic a second
---time. It did, and drifted: it kept a 0.5" base fallback that this file had
---already corrected to bridge.lua's real FALLBACK_BASE_RADIUS_INCHES (0.75"),
---and it subtracted rims in a branch where the engine compared raw centres, so
---the dump could print a rim inside the threshold beside `valid=false`.
---
---See is_within_position below for what `extra_radius` means and when to pass
---it. Clamped at 0 so overlapping bases read as touching, not negative.
---@param unit_id string
---@param pos table Position {x,y,z} or {x=X,y=Y,z=Z}
---@param extra_radius number|nil Inches to also subtract (radius of the thing at `pos`)
---@return number|nil rim_inches nil when the unit or the position is unreadable
---@return number unit_radius The unit's own radius that was subtracted (0 without Bridge)
function Movement.rim_distance_position(unit_id, pos, extra_radius)
    local unit = State.units[unit_id]
    if not unit or not unit.position or not pos then
        return nil, 0
    end
    local center_inches = Movement.to_inches(Movement.distance(unit.position, pos))
    -- G26: without Bridge the unit's OWN base reads 0 -- stricter, never
    -- looser -- so the headless default here is 0, not the accessor's 0.75.
    local unit_radius = Movement.base_radius_of(unit, 0)
    return math.max(0, center_inches - unit_radius - (extra_radius or 0)), unit_radius
end

--- The engine-wide fallback base radius in inches: bridge.lua's
--- FALLBACK_BASE_RADIUS_INCHES, repeated here because that one is a file-local of bridge.lua.
local FALLBACK_BASE_RADIUS_INCHES = 0.75

---THE base-radius read (S59, audit CA-18). Every geometric predicate that
---needs a unit's or husk's base size goes through here, so there is ONE
---answer to "how big is this base":
---
---  1. an explicit `base_radius` on the entity (a positive number) -- the
---     override specs and headless drivers use;
---  2. with Bridge loaded, the standee: `Bridge.get_base_radius(entity.guid)`
---     -- the per-guid cache Bridge already keeps, so nothing is copied onto
---     the unit and a re-bound standee (Gift of Flesh rewrites `unit.guid`)
---     can never read stale. Bridge decides the no-guid / unreadable case (its
---     own 0.75" FALLBACK_BASE_RADIUS_INCHES), exactly as every inlined site
---     did. A ZERO read is honoured -- the suite's zero-width-base fixtures
---     (s43 / s44) put centres where the rim arithmetic must read them. Only
---     a nil / non-number / negative read falls to 0.75";
---  3. `headless_default` when Bridge is absent (legacy specs), or the
---     entity is nil / unknown. 0.75" unless the caller's documented headless
---     value differs (rim_distance_position and Rush of Salvation's defender:
---     0, per G26; the summon ring: SUMMON.BASE_RADIUS_INCHES).
---
---One rule this does NOT absorb: a HUSK with no standee reads
---Placement.HUSK_BASE_RADIUS (0.4") with or without Bridge -- the husk sweep in
---has_clear_charge_path branches on the guid itself, so it agrees with
---Bridge.worst_overlap's husk loop. And bridge.lua's own rim/overlap readers
---(rim_distance_inches, within_rim, worst_overlap, _check_no_stacking) read the
---standee directly and never see an explicit `base_radius` override -- the
---override is a spec / headless-driver affordance, not a production value.
---
---Before S59 `Terrain.is_on_terrain` measured `unit.base_radius or 0.4` with
---no production writer of `base_radius` -- a 0.4" base against standees that
---read 1.15"-1.31" live -- while nineteen other sites inlined
---`(Bridge and Bridge.get_base_radius and Bridge.get_base_radius(x.guid)) or 0.75`.
---spec/s59_ca18_ca20_base_radius_spec.lua fences the inline shape out.
---@param entity string|table|nil A unit id, or an entity table (unit / husk / anchor) with `.guid`
---@param headless_default number|nil Inches when Bridge is absent or the entity is unknown (default 0.75)
---@return number radius_inches
function Movement.base_radius_of(entity, headless_default)
    if headless_default == nil then
        headless_default = FALLBACK_BASE_RADIUS_INCHES
    end
    if type(entity) == "string" then
        entity = State.units and State.units[entity]
    end
    if type(entity) ~= "table" then
        return headless_default
    end
    local override = entity.base_radius
    if type(override) == "number" and override > 0 then
        return override
    end
    if not (Bridge and Bridge.get_base_radius) then
        return headless_default
    end
    local r = Bridge.get_base_radius(entity.guid)
    if type(r) == "number" and r >= 0 then
        return r
    end
    return FALLBACK_BASE_RADIUS_INCHES
end

---Check if a unit is within a given range (in game inches) of a bare POSITION.
---
---The ONE-SIDED rim form of Movement.is_within. A point on the table has no
---base, so only the unit's own base radius comes off the centre-to-centre
---distance. G6's "within N inches is rim-to-rim" still governs: with a point on
---one side, rim-to-rim IS centre-minus-one-radius. Bridge.within_rim takes two
---unit IDs and cannot express this, which is why several sites hand-rolled it.
---
---`extra_radius` makes it TWO-SIDED. Pass the radius of whatever occupies
---`pos` -- a unit's proposed placement, a husk's base -- and it comes off as
---well. **Omitting it where the position is really a base footprint shrinks the
---range by that radius** (~0.75" for a full-size standee); that is how Rush of
---Salvation became unplayable at every legal drop (effects/spells_swift.lua).
---Classify the site before choosing: bare point => one-sided, something with a
---base standing at `pos` => two-sided.
---
---The unit's OWN base radius needs Bridge loaded; without it (legacy specs that
---don't require "bridge") only `extra_radius` comes off, so the reading is
---stricter than in play but never looser. A spec that means to exercise the
---full rim reading must require "bridge" or stand in for Bridge.get_base_radius.
---@param unit_id string
---@param pos table Position {x,y,z} or {x=X,y=Y,z=Z}
---@param range number Range in game inches
---@param extra_radius number|nil Inches to also subtract (radius of the thing at `pos`)
---@return boolean
function Movement.is_within_position(unit_id, pos, range, extra_radius)
    local rim_inches = Movement.rim_distance_position(unit_id, pos, extra_radius)
    if not rim_inches then
        return false
    end
    -- 0.001" epsilon absorbs float jitter, matching Bridge.within_rim.
    if rim_inches > range + 0.001 then
        return false
    end
    -- S121: July 2026 rulebook p11 "Whenever a spell, action, ability, or
    -- effect requires a measurement, it also requires LoE."; RB p27 "Nearby:
    -- Within 1" and in LoE."; RB p14 (spells measuring from a point): "LoE must
    -- be traced from the origin to any possible subjects of the spell's
    -- effect"; RB p9 reinforcements "nearby (within 1" and in LoE)".
    return Movement.unit_point_in_loe(unit_id, pos, extra_radius)
end

-- =========================================================
-- Line of Sight / Line of Effect
-- =========================================================

-- S65 (audit CA-14, contract G33): the MODEL layer is GEOMETRIC. Units and
-- husks block line of SIGHT when the traced line passes through their base
-- disc, read from State.units / State.husks the way has_clear_charge_path,
-- position_blocked_by_model and forced_move_stop read them. Until S65 the
-- blockers came from a Physics.cast ray classified by TTS tags
-- (`tall_obstacle` / `short_obstacle` / `Unit` / `Husk`) that nothing on the
-- table carried, so no model ever blocked anything in the live game and
-- Pinpoint could never change an outcome. Terrain regions were already
-- geometric (the tiles are flat textured prefabs); no physics ray remains in
-- this module.

---The exclude list as a set: a unit / husk ID or a guid, either spelling.
---@param list table|nil
---@return table<string, boolean>
local function _exclude_set(list)
    local set = {}
    if list then
        -- pairs, not ipairs: a caller's `{ a.guid, b.guid }` with a nil first
        -- guid (a unit with no standee) would stop ipairs before the second.
        for _, key in pairs(list) do
            if key ~= nil and key ~= "" then
                set[key] = true
            end
        end
    end
    return set
end

---Append every unit / husk whose base disc the segment passes through.
---A disc blocks when the centre-to-segment distance is under its radius
---(2D, the 0.001" epsilon every sweep uses); a disc that holds EITHER
---endpoint never blocks -- it is the origin's or the target's own base,
---overlapping bases being illegal (G27 / G29 / G30) -- so a position-only
---call between two centres is judged by what lies BETWEEN them.
---`exclude_set` matches a unit / husk ID or its guid. `opts.ignore_units`
---(Pinpoint: "trace line of sight through other units") skips UNITS; a husk
---is an obstacle, not a unit, and still blocks (owner ruling S65). Units and
---husks never block line of EFFECT (§9.1), so has_loe and has_shift_los do
---not call this.
---@param origin_pos table
---@param target_pos table
---@param exclude_set table<string, boolean>
---@param opts table|nil {ignore_units=bool}
---@param blockers table accumulator (mutated): {kind="unit"|"husk", id, name}
local function _append_model_blockers(origin_pos, target_pos, exclude_set, opts, blockers)
    if Movement.LOS_INLINE then
        return Movement._model_blockers_inline(origin_pos, target_pos, exclude_set, opts, blockers, _get_xz)
    end
    local ox, oz = _get_xz(origin_pos)
    local tx, tz = _get_xz(target_pos)
    if not (ox and oz and tx and tz) then
        return
    end
    local dx, dz = tx - ox, tz - oz
    local len_sq = dx * dx + dz * dz
    local ignore_units = opts and opts.ignore_units

    local function blocks(cx, cz, radius)
        local function holds(px, pz)
            local ex, ez = px - cx, pz - cz
            return Movement.to_inches(math.sqrt(ex * ex + ez * ez)) < radius - 0.001
        end
        if holds(ox, oz) or holds(tx, tz) then
            return false
        end
        local t = 0
        if len_sq > 1e-9 then
            t = ((cx - ox) * dx + (cz - oz) * dz) / len_sq
            if t < 0 then
                t = 0
            elseif t > 1 then
                t = 1
            end
        end
        local px, pz = ox + t * dx, oz + t * dz
        local ex, ez = cx - px, cz - pz
        return Movement.to_inches(math.sqrt(ex * ex + ez * ez)) < radius - 0.001
    end

    if State.units and not ignore_units then
        for uid, u in pairs(State.units) do
            if not exclude_set[uid] and not (u.guid and exclude_set[u.guid]) and u.position then
                local cx, cz = _get_xz(u.position)
                if cx and cz and blocks(cx, cz, Movement.base_radius_of(u)) then
                    table.insert(blockers, { kind = "unit", id = uid, name = u.card_name or uid })
                end
            end
        end
    end
    if State.husks then
        for hid, h in pairs(State.husks) do
            if not exclude_set[hid] and not (h.guid and exclude_set[h.guid]) and h.position then
                local cx, cz = _get_xz(h.position)
                -- The two-branch radius read every model sweep makes: a husk
                -- with a standee measures it, one without keeps the logical
                -- 0.4" (has_clear_charge_path, position_blocked_by_model).
                local hr
                if h.guid and h.guid ~= "" then
                    hr = Movement.base_radius_of(h)
                else
                    hr = (Placement and Placement.HUSK_BASE_RADIUS) or 0.4
                end
                if cx and cz and blocks(cx, cz, hr) then
                    table.insert(blockers, { kind = "husk", id = hid, name = "husk" })
                end
            end
        end
    end
end

---S101: switch for the closure-free model sweep below (a PURE speedup: the
---same reads and the same arithmetic as the closures in
---_append_model_blockers, without allocating a closure per call and per
---model). false = the pre-S101 closures.
Movement.LOS_INLINE = true

---S101: `blocks(cx, cz, radius)` of _append_model_blockers, `holds` inlined,
---as a plain function of its inputs (no upvalues, no closure per call).
---@return boolean
function Movement._disc_blocks_segment(ox, oz, tx, tz, dx, dz, len_sq, cx, cz, radius)
    local ex, ez = ox - cx, oz - cz
    if Movement.to_inches(math.sqrt(ex * ex + ez * ez)) < radius - 0.001 then
        return false
    end
    ex, ez = tx - cx, tz - cz
    if Movement.to_inches(math.sqrt(ex * ex + ez * ez)) < radius - 0.001 then
        return false
    end
    local t = 0
    if len_sq > 1e-9 then
        t = ((cx - ox) * dx + (cz - oz) * dz) / len_sq
        if t < 0 then
            t = 0
        elseif t > 1 then
            t = 1
        end
    end
    local px, pz = ox + t * dx, oz + t * dz
    ex, ez = cx - px, cz - pz
    return Movement.to_inches(math.sqrt(ex * ex + ez * ez)) < radius - 0.001
end

---S101: _append_model_blockers with Movement._disc_blocks_segment in place
---of its closures -- the same filters, the same visiting order, the same
---blocker records. `get_xz` is movement.lua's own position reader.
function Movement._model_blockers_inline(origin_pos, target_pos, exclude_set, opts, blockers, get_xz)
    local ox, oz = get_xz(origin_pos)
    local tx, tz = get_xz(target_pos)
    if not (ox and oz and tx and tz) then
        return
    end
    local dx, dz = tx - ox, tz - oz
    local len_sq = dx * dx + dz * dz
    local ignore_units = opts and opts.ignore_units
    local blocks = Movement._disc_blocks_segment

    if State.units and not ignore_units then
        for uid, u in pairs(State.units) do
            if not exclude_set[uid] and not (u.guid and exclude_set[u.guid]) and u.position then
                local cx, cz = get_xz(u.position)
                if cx and cz and blocks(ox, oz, tx, tz, dx, dz, len_sq, cx, cz, Movement.base_radius_of(u)) then
                    table.insert(blockers, { kind = "unit", id = uid, name = u.card_name or uid })
                end
            end
        end
    end
    if State.husks then
        for hid, h in pairs(State.husks) do
            if not exclude_set[hid] and not (h.guid and exclude_set[h.guid]) and h.position then
                local cx, cz = get_xz(h.position)
                local hr = (Placement and Placement.HUSK_BASE_RADIUS) or 0.4
                if h.guid and h.guid ~= "" then
                    hr = Movement.base_radius_of(h)
                end
                if cx and cz and blocks(ox, oz, tx, tz, dx, dz, len_sq, cx, cz, hr) then
                    table.insert(blockers, { kind = "husk", id = hid, name = "husk" })
                end
            end
        end
    end
end

-- Region kinds: tall = blocks LoS, LoE, shift, and movement (red-striped art).
-- short = blocks shift and movement only (translucent yellow art). Plain art
-- is pass-through (no region authored). Per-piece TTS-tag fallback synthesises
-- a whole-footprint region of the matching kind at placement time.
local KIND_TALL = { tall = true }
local KIND_TALL_OR_SHORT = { tall = true, short = true }

---Append the first registered terrain piece whose region of any kind in
---`kinds` crosses the segment to `blockers`. Skips when Terrain module
---isn't loaded (e.g., movement-only test environments) or when
---State.terrain_pieces is empty. Used by has_los/has_loe/has_shift_los.
---@param origin_pos table
---@param target_pos table
---@param kinds table<string, boolean>
---@param blockers table accumulator (mutated)
local function _append_terrain_blocker(origin_pos, target_pos, kinds, blockers)
    if not (Terrain and Terrain.segment_blocked_by_region) then
        return
    end
    local blocked, entry = Terrain.segment_blocked_by_region(origin_pos, target_pos, kinds)
    if blocked then
        table.insert(blockers, entry)
    end
end

---Check Line of Sight between two positions.
---Blocked by: tall regions, units, husks (the geometric model layer, S65).
---@param origin_pos table
---@param target_pos table
---@param exclude_guids table|nil unit / husk IDs or guids that never block (the two bases)
---@param opts table|nil {ignore_units=bool} -- Pinpoint: skip UNIT blockers (not husks)
---@return table {clear=bool, blockers={}}
function Movement.has_los(origin_pos, target_pos, exclude_guids, opts)
    local blockers = {}
    _append_model_blockers(origin_pos, target_pos, _exclude_set(exclude_guids), opts, blockers)
    _append_terrain_blocker(origin_pos, target_pos, KIND_TALL, blockers)
    return { clear = #blockers == 0, blockers = blockers }
end

---Check Line of Effect between two positions.
---Blocked by: tall regions ONLY (not units, not husks -- §9.1).
---@param origin_pos table
---@param target_pos table
---@param _exclude_guids table|nil accepted for symmetry with has_los; nothing to exclude
---@return table {clear=bool, blockers={}}
function Movement.has_loe(origin_pos, target_pos, _exclude_guids)
    local blockers = {}
    _append_terrain_blocker(origin_pos, target_pos, KIND_TALL, blockers)
    return { clear = #blockers == 0, blockers = blockers }
end

---S182: the stock has_loe (Movement.has_loe_to_base's fan honours a replaced one).
Movement._stock_has_loe = rawget(Movement, "has_loe")

-- =========================================================
-- LoS / LoE to a BASE (S64, audit CA-59, contract G32)
-- =========================================================

--- Rim points traced when the centre line to a target base is blocked: one
--- every 11.25 degrees, about 0.1" of rim on a 1" base. A visible sliver
--- narrower than that may be missed (recorded in G32).
local LOE_RIM_SAMPLES = 32
--- S142: the same count, read by Terrain.check_obscuring so the Obscuring
--- trace samples the very rim points the LoS / LoE traces sample.
Movement.LOS_RIM_SAMPLES = LOE_RIM_SAMPLES

---Trace from `origin_pos` to ANY point of the base of `target_radius` inches
---centred at `target_pos` -- game_rules §8: LoS and LoE are traced "from the
---center of the originating unit's base to ANY point on the target's base".
---The centre line is traced first, so a line that is clear today stays clear
---and no sample is traced; only when it is blocked are LOE_RIM_SAMPLES points
---on the target's rim tried, the first clear one winning. A rim point on the
---far side can never be clear while the near point on the same ray is not
---(the near segment is a prefix of it), so the rim is the whole search space.
---A nil / NaN / non-positive radius is the centre line alone.
---@param tracer function Movement.has_los or Movement.has_loe
---@param origin_pos table
---@param target_pos table
---@param target_radius number|nil inches (Movement.base_radius_of)
---@param ... any the tracer's trailing arguments (exclude_guids[, opts])
---@return table {clear=bool, blockers={}, via={x, z}|nil} `via` is the rim point that cleared
local function _trace_to_base(tracer, origin_pos, target_pos, target_radius, ...)
    local centre = tracer(origin_pos, target_pos, ...)
    if centre.clear then
        return centre
    end
    if type(target_radius) ~= "number" or target_radius ~= target_radius or target_radius <= 0 then
        return centre
    end
    local tx, ty, tz = _get_xyz(target_pos)
    local r_tts = Movement.to_tts(target_radius)
    for k = 0, LOE_RIM_SAMPLES - 1 do
        local ang = (2 * math.pi * k) / LOE_RIM_SAMPLES
        local px = tx + r_tts * math.cos(ang)
        local pz = tz + r_tts * math.sin(ang)
        local sample = tracer(origin_pos, { px, ty, pz }, ...)
        if sample.clear then
            return { clear = true, blockers = {}, via = { px, pz } }
        end
    end
    return centre
end

---Line of Sight from a centre to ANY point of a target base (see _trace_to_base).
---@param origin_pos table
---@param target_pos table
---@param target_radius number|nil inches
---@param exclude_guids table|nil
---@param opts table|nil {ignore_units=bool} -- Pinpoint
---@return table {clear=bool, blockers={}, via=table|nil}
function Movement.has_los_to_base(origin_pos, target_pos, target_radius, exclude_guids, opts)
    -- The hoist replicates the stock has_los with the closure-free sweep
    -- (LOS_INLINE), so it runs only while all three are the stock ones and
    -- that sweep is on; otherwise the pre-S101b path below, exactly. (An
    -- identity test only: s64 F2 allow-lists this line and the registration.)
    if Movement.LOS_BASE_HOIST and Movement.LOS_INLINE and Movement._los_stock_intact() then
        return Movement._los_to_base_hoisted(
            origin_pos,
            target_pos,
            target_radius,
            exclude_guids,
            opts,
            _get_xz,
            _get_xyz
        )
    end
    return _trace_to_base(Movement.has_los, origin_pos, target_pos, target_radius, exclude_guids, opts)
end

---S101b: switch for the hoisted rim trace below (a PURE speedup). false =
---every rim sample runs a whole Movement.has_los, as before.
Movement.LOS_BASE_HOIST = true

---The stock functions the hoist replicates, as an IDENTITY SET (function ->
---its name; nothing here can be called by mistake): the hoist runs only
---while Movement.has_los, Movement._model_blockers_inline and
---Movement._disc_blocks_segment are still these (a replaced one is honoured).
Movement._LOS_STOCK = {
    [rawget(Movement, "has_los")] = "has_los",
    [Movement._model_blockers_inline] = "_model_blockers_inline",
    [Movement._disc_blocks_segment] = "_disc_blocks_segment",
}

---Are the three functions the hoist replicates still the stock ones?
---@return boolean
function Movement._los_stock_intact()
    local stock = Movement._LOS_STOCK
    return stock[rawget(Movement, "has_los")] == "has_los"
        and stock[Movement._model_blockers_inline] == "_model_blockers_inline"
        and stock[Movement._disc_blocks_segment] == "_disc_blocks_segment"
end

---S101b: _trace_to_base(Movement.has_los, ...) with the model sweep HOISTED
---out of the rim samples. The centre trace is has_los itself, spelled out
---(the same filters, pairs order, radius reads, arithmetic -- the
---closure-free _disc_blocks_segment -- blocker records and terrain call),
---and it records each model it visits with the radius it read. A rim sample
---then reuses those records: the same models (the exclude set, Pinpoint's
---opts and the origin are the call's own), the same positions and radii
---(nothing a trace runs writes the board, and every radius was read by the
---centre trace, in the old order, before any sample), the same per-model
---test on the same floats -- so the same "does any model block" answer,
---which is all a sample's result is read for (`clear`). Each sample still
---calls Terrain.segment_blocked_by_region exactly as has_los does (always,
---after the models), so the terrain calls are the old ones too.
---@return table {clear=bool, blockers={}, via=table|nil}
function Movement._los_to_base_hoisted(origin_pos, target_pos, target_radius, exclude_guids, opts, get_xz, get_xyz)
    local blocks = Movement._disc_blocks_segment
    local exclude_set = _exclude_set(exclude_guids)
    local ignore_units = opts and opts.ignore_units
    local blockers = {}
    -- the hoisted models: centre (mx, mz) and radius mr, in visiting order
    local mx, mz, mr, n = {}, {}, {}, 0
    local ox, oz = get_xz(origin_pos)
    local tcx, tcz = get_xz(target_pos)
    local swept = (ox and oz and tcx and tcz) and true or false
    if swept then
        local dx, dz = tcx - ox, tcz - oz
        local len_sq = dx * dx + dz * dz
        if State.units and not ignore_units then
            for uid, u in pairs(State.units) do
                if not exclude_set[uid] and not (u.guid and exclude_set[u.guid]) and u.position then
                    local cx, cz = get_xz(u.position)
                    if cx and cz then
                        local r = Movement.base_radius_of(u)
                        n = n + 1
                        mx[n], mz[n], mr[n] = cx, cz, r
                        if blocks(ox, oz, tcx, tcz, dx, dz, len_sq, cx, cz, r) then
                            table.insert(blockers, { kind = "unit", id = uid, name = u.card_name or uid })
                        end
                    end
                end
            end
        end
        if State.husks then
            for hid, h in pairs(State.husks) do
                if not exclude_set[hid] and not (h.guid and exclude_set[h.guid]) and h.position then
                    local cx, cz = get_xz(h.position)
                    local hr = (Placement and Placement.HUSK_BASE_RADIUS) or 0.4
                    if h.guid and h.guid ~= "" then
                        hr = Movement.base_radius_of(h)
                    end
                    if cx and cz then
                        n = n + 1
                        mx[n], mz[n], mr[n] = cx, cz, hr
                        if blocks(ox, oz, tcx, tcz, dx, dz, len_sq, cx, cz, hr) then
                            table.insert(blockers, { kind = "husk", id = hid, name = "husk" })
                        end
                    end
                end
            end
        end
    end
    _append_terrain_blocker(origin_pos, target_pos, KIND_TALL, blockers)
    local centre = { clear = #blockers == 0, blockers = blockers }
    if centre.clear then
        return centre
    end
    if type(target_radius) ~= "number" or target_radius ~= target_radius or target_radius <= 0 then
        return centre
    end
    local tx, ty, tz = get_xyz(target_pos)
    local r_tts = Movement.to_tts(target_radius)
    local fan = nil -- S182: the samples' terrain fan, made at the first sample (false: none)
    for k = 0, LOE_RIM_SAMPLES - 1 do
        local ang = (2 * math.pi * k) / LOE_RIM_SAMPLES
        local px = tx + r_tts * math.cos(ang)
        local pz = tz + r_tts * math.sin(ang)
        local sample_pos = { px, ty, pz }
        -- has_los(origin_pos, sample_pos, exclude_guids, opts): the models...
        local model_blocked = false
        local sx, sz = get_xz(sample_pos)
        if ox and oz and sx and sz then
            local dx, dz = sx - ox, sz - oz
            local len_sq = dx * dx + dz * dz
            for i = 1, n do
                if blocks(ox, oz, sx, sz, dx, dz, len_sq, mx[i], mz[i], mr[i]) then
                    model_blocked = true
                    break
                end
            end
        end
        -- ...then the terrain, always, as has_los does. S182: through one
        -- Terrain fan when there is one (the same boolean; asked only when no
        -- model blocks, since the sample then fails whatever it says)
        if fan == nil and Movement.LOE_FAN and Terrain and Terrain._fan_new then
            fan = Terrain._fan_new(origin_pos, tx, tz, r_tts, KIND_TALL) or false
        end
        if fan then
            if not model_blocked and not Terrain._fan_blocked(fan, { px, pz }) then
                return { clear = true, blockers = {}, via = { px, pz } }
            end
        else
            local terrain_blockers = {}
            _append_terrain_blocker(origin_pos, sample_pos, KIND_TALL, terrain_blockers)
            if not model_blocked and #terrain_blockers == 0 then
                return { clear = true, blockers = {}, via = { px, pz } }
            end
        end
    end
    return centre
end

---Line of Effect from a centre to ANY point of a target base (see _trace_to_base).
---@param origin_pos table
---@param target_pos table
---@param target_radius number|nil inches
---@param exclude_guids table|nil
---@return table {clear=bool, blockers={}, via=table|nil}
function Movement.has_loe_to_base(origin_pos, target_pos, target_radius, exclude_guids)
    -- S182: the rim samples through one terrain fan (Movement._loe_trace_fan) while has_loe is the stock one
    if Movement.LOE_FAN and rawget(Movement, "has_loe") == Movement._stock_has_loe and Terrain and Terrain._fan_new then
        return Movement._loe_trace_fan(origin_pos, target_pos, target_radius, exclude_guids)
    end
    return _trace_to_base(Movement.has_loe, origin_pos, target_pos, target_radius, exclude_guids)
end

---S182: switch for the fan below (a PURE speedup). false = every rim sample asks Movement.has_loe, as before.
Movement.LOE_FAN = true

---S182: _trace_to_base(Movement.has_loe, ...) with the stock has_loe: the
---centre line is asked of has_loe itself (its result is returned when clear,
---or when no rim is traced, or when no sample clears -- the same table); each
---rim sample (the same points, the same order, the first clear one wins) is
---asked of one Terrain fan (Terrain._fan_new / _fan_blocked: the boolean
---segment_blocked_by_region gives for that line, which is all the stock
---has_loe's `clear` is: no unit or husk blocks line of effect). Without a
---fan (Terrain._fan_new's conditions), each sample asks has_loe, as before.
---@return table {clear=bool, blockers={}, via=table|nil}
function Movement._loe_trace_fan(origin_pos, target_pos, target_radius, exclude_guids)
    local centre = Movement.has_loe(origin_pos, target_pos, exclude_guids)
    if centre.clear then
        return centre
    end
    if type(target_radius) ~= "number" or target_radius ~= target_radius or target_radius <= 0 then
        return centre
    end
    local tx, ty, tz = _get_xyz(target_pos)
    local r_tts = Movement.to_tts(target_radius)
    local fan = Terrain._fan_new(origin_pos, tx, tz, r_tts, KIND_TALL)
    for k = 0, LOE_RIM_SAMPLES - 1 do
        local ang = (2 * math.pi * k) / LOE_RIM_SAMPLES
        local px = tx + r_tts * math.cos(ang)
        local pz = tz + r_tts * math.sin(ang)
        if fan then
            if not Terrain._fan_blocked(fan, { px, pz }) then
                return { clear = true, blockers = {}, via = { px, pz } }
            end
        elseif Movement.has_loe(origin_pos, { px, ty, pz }, exclude_guids).clear then
            return { clear = true, blockers = {}, via = { px, pz } }
        end
    end
    return centre
end

---Check shift LoS: blocked by all TERRAIN, tall and short; units and husks
---are WAIVED. That waiver is load-bearing: normal shifts pass over models by
---rule, and Trample Through 4b reuses this function as exactly the card's "a
---shift that can pass over and trace LoS through any unit" line (spells.lua,
---both Trample layers). Giving this line the model layer (S65) would break
---every normal shift AND the 4b control spec.
---
---S142: Obscuring screens this line too. game_rules §6.5: "Trace LoS to a
---chosen destination point"; July 2026 FAQ p18: "Q: Does the Obscuring
---ability block LoS for abilities and spells? A: Yes."; SKILL_DB "Obscuring":
---"Only units on this terrain can trace line of sight through it." So a piece
---the SHIFTER's base stands on is waived (Terrain.obscuring_blocks_point, the
---position form of Terrain.check_obscuring), and every other Obscuring piece
---the line crosses -- or that holds the destination point -- blocks it. That
---blocker's record is `{ kind = "obscuring", entry = <piece> }`, after any
---region blocker, so a line both refuse keeps its old first blocker.
---`mover` names the shifter (its unit ID): its base, read through
---Movement.base_radius_of, is what "on this terrain" is judged by. Omitted,
---the origin is a bare point -- waived only when the point itself is inside
---the piece. (The line stays model-blind: the ID is read for the shifter's
---own base, never to block -- s65 F2.)
---@param origin_pos table
---@param dest_pos table
---@param mover string|nil the shifter's unit ID
---@return table {clear=bool, blockers={}}
function Movement.has_shift_los(origin_pos, dest_pos, mover)
    local blockers = {}
    _append_terrain_blocker(origin_pos, dest_pos, KIND_TALL_OR_SHORT, blockers)
    if Terrain and Terrain.obscuring_blocks_point then
        local radius = (type(mover) == "string") and Movement.base_radius_of(mover) or nil
        local blocked, entry = Terrain.obscuring_blocks_point(origin_pos, dest_pos, radius)
        if blocked then
            table.insert(blockers, { kind = "obscuring", entry = entry })
        end
    end
    return { clear = #blockers == 0, blockers = blockers }
end

-- =========================================================
-- Move validation
-- =========================================================

---Inches for a chat / refusal line: a whole number bare, else one decimal.
---Shared by the move refusals (validate_move, Overrun) and the forced-move
---lines below.
---@param n number
---@return string
local function _fmt_inches(n)
    if type(n) ~= "number" then
        return tostring(n)
    end
    local rounded = math.floor(n + 0.5)
    if math.abs(n - rounded) < 0.005 then
        return tostring(rounded)
    end
    return string.format("%.1f", n)
end

---S80 (CA-15): the tail a refused searched move adds to its chord reason --
---' -- search limit reached' when the search hit Movement.PATH_NODE_CAP (the
---move may well be legal: the engine stopped looking), else
---' -- no path within N"'.
---@param why string|nil find_move_path's second return
---@param max_inches number the bound searched
---@return string
function Movement.path_refusal_suffix(why, max_inches)
    if why == "node cap" then
        return " -- search limit reached"
    end
    return " -- no path within " .. _fmt_inches(max_inches) .. '"'
end

---S80 (CA-15, rulings CP-h / CP-j): the validate_move opts for a capped grant
---("moves up to N inches"): max_inches = min(cap, the unit's effective SPD).
---max_inches REPLACES the SPD bound in validate_move, so passing the bare cap
---would let a cap larger than SPD widen the reach (and bound a curve by it).
---nil when there is no numeric cap or the unit has no numeric SPD (the
---null-speed clause then refuses on its own). The door
---(Phases._granted_destination) and both executors (Actions.execute_granted_move,
---the granted ap_action's move) read this one helper, so a bot calling an
---executor directly is held to the cap the door would have applied.
---@param unit_id string
---@param cap number|nil
---@return table|nil opts
function Movement.grant_move_opts(unit_id, cap)
    if type(cap) ~= "number" then
        return nil
    end
    local unit = State.units and State.units[unit_id]
    local own = unit and unit.stats and unit.stats.spd
    if type(own) ~= "number" then
        return nil
    end
    own = (Combat and Combat.effective_stat and Combat.effective_stat(unit_id, "spd")) or own
    return { max_inches = math.min(cap, own) }
end

---Validate a move action.
---
---S80 (audit CA-15): §6.2 "Can move in any direction, curves allowed". Until
---S80 this judged the move with ONE straight chord for both the SPD bound and
---the obstruction test, so a legal move round a rock or a base was refused --
---the charge rule (§6.4) applied to ordinary moves. Delegated rulings:
---  CP-a. The fast path is unchanged: when the chord passes the two PATH
---        predicates (has_loe; has_clear_charge_path with the mover's radius)
---        the answer is the one this always gave, and nothing is searched.
---        The DESTINATION clauses -- null speed, the chord length (a lower
---        bound on any path), not-a-position, bounds, the landing overlapping
---        a region, a flyer landing on a model -- are judged first and keep
---        their own reasons. (Before S80 the LoE clause sat between bounds and
---        the region landing, so a blocked chord to a landing ON a region read
---        "path blocked"; it now reads "destination overlaps obstacle ...".)
---        A walker landing ON a model keeps its old reason ("path blocked by
---        <id>", from the chord sweep) and is not searched: no path ends there.
---  CP-b. Only when the chord fails a PATH predicate is a curved path sought
---        (Movement.find_move_path, which says what a legal path is).
---  CP-d. A valid result carries `path` (a polyline of {x, y, z} from the
---        unit's position to `destination`) and `path_inches`; the fast path
---        returns the chord. A refusal after the search keeps the chord's
---        reason as its PREFIX ("path blocked" / "path blocked by <id>") and
---        adds ' -- no path within N"', or ' -- search limit reached' when the
---        search stopped at Movement.PATH_NODE_CAP (S80 F1).
---  CP-e. Every caller inherits this: the paid move door (Phases._action_move),
---        the granted-move door (Phases._granted_destination) and executors
---        (Actions.execute_granted_move, the granted sub-action -- both bounded
---        by Movement.grant_move_opts since S80 F1, CP-j), Rush of Salvation
---        (both layers, `max_inches`). Overrun (effects/skills.lua) calls
---        find_move_path itself with every model excluded (OV-a, S80 F1).
---        Charge, shift and Flying's path are not touched. The executors move
---        the standee along `path` (Bridge.move_standee_along, CP-i).
---@param unit_id string
---@param destination table Target position
---@param opts table|nil S35 4c (ADDITIVE -- nil is byte-identical to the
---two-argument call every existing caller makes). `opts.max_inches` replaces
---the SPD bound, in game inches, for effect-granted runs that are still real
---moves ("perform a move with twice its SPD" -- Rush of Salvation) -- and, since
---S80, bounds the curved path too (its summed length). Every OTHER clause
---applies unchanged: the null-speed sentinel (a stationary unit cannot perform
---a move at any granted length), the destination-overlap check (regions for
---everyone; a FLYER may not end on a model either -- S60 CA-19), the
---battlefield-bounds clause at the destination (S61 CA-1: the base fully on
---the board, for everyone), and the Flying bypass of the PATH. The two PATH
---clauses -- the LoE tall-terrain line and the model/husk/region swept base
---(S60 CA-16) -- are judged on the chord and, when the chord fails them, on
---EVERY SEGMENT of the searched path, whose waypoints must also keep the whole
---base on the board and off every region and model (find_move_path, CP-b).
---Precedent for the shape: _apply_move_clamps' max_inches arm (phases.lua).
---S97: `opts.node_cap` caps the curved-path search (find_move_path's node_cap);
---nil is the PATH_NODE_CAP default every door uses.
---@return table {valid=bool, reason=string|nil, path=table|nil, path_inches=number|nil}
function Movement.validate_move(unit_id, destination, opts)
    local unit = State.units[unit_id]
    if not unit then
        return { valid = false, reason = "unit not found" }
    end

    local base_spd = unit.stats and unit.stats.spd
    if base_spd == nil or base_spd == "-" then
        return { valid = false, reason = "null speed stat" }
    end
    local spd = Combat and Combat.effective_stat(unit_id, "spd") or base_spd
    local max_inches = (opts and opts.max_inches) or spd

    local dist = Movement.to_inches(Movement.distance(unit.position, destination))
    -- S50 W5: written as `not (dist <= limit)` so a NaN distance (a NaN x or z)
    -- is refused -- `NaN > limit` is false, and that comparison used to accept
    -- a move to NaN. Distance is x/z only, so a non-finite y is refused
    -- separately; a MISSING y is deliberately left to the callers' own shape
    -- checks, so this change refuses nothing it did not refuse before except
    -- a non-finite number.
    if not (dist <= max_inches + 0.001) then -- luacheck: ignore 581 (NaN is the point)
        return { valid = false, reason = "exceeds speed" }
    end
    if type(destination) == "table" then
        local dy = destination.x and destination.y or destination[2]
        if type(dy) == "number" and not (dy == dy and dy ~= math.huge and dy ~= -math.huge) then
            return { valid = false, reason = "not a position" }
        end
    end

    -- Flying bypasses the PATH -- tall-obstacle blocking (LoE) and unit /
    -- husk / region pass-through -- and nothing else. Compute once.
    local is_flying = Movement.is_flying(unit_id)
    local mover_radius = Movement.base_radius_of(unit)

    -- S61 (CA-1): the edge is a TALL obstacle (§9.1). The base must end fully
    -- on the battlefield -- flyers too (§15: pass over, never end on). The
    -- door pulls an overhang within the autocorrect tolerance back in before
    -- it asks (Phases._apply_move_clamps); this clause is the strict rule.
    if not Movement.base_in_bounds(destination, mover_radius) then
        return { valid = false, reason = "destination off the battlefield" }
    end

    -- Destination-overlap check, for EVERYONE (S60, CA-19 -- it used to sit
    -- inside the walker branch, so a flyer could end its move with its base
    -- inside a tall block): the unit's BASE at the destination must not
    -- overlap any tall/short region (§6.2 / §15: "pass over", not "end
    -- on"). Judged BEFORE the path so a landing whose only fault is the rim
    -- clipping a region keeps its specific reason (the swept band below
    -- would also see that clip, at the end of the capsule). S80 (CP-a):
    -- before the LoE clause too, so no curve is ever sought to such a landing.
    if Terrain and Terrain.circle_overlaps_region then
        local overlaps, entry = Terrain.circle_overlaps_region(destination, mover_radius, KIND_TALL_OR_SHORT)
        if overlaps then
            return {
                valid = false,
                reason = "destination overlaps obstacle " .. tostring(entry and entry.card_name or ""),
            }
        end
    end

    local from = Movement.copy_xyz(unit.position)
    local chord = { from, Movement.copy_xyz(destination) }

    if is_flying then
        -- S60 (CA-19): a flyer passes OVER models, it does not END on one.
        -- A walker gets this from the clamped sweep below.
        local blocked, id = Movement.position_blocked_by_model(destination, mover_radius, { [unit_id] = true })
        if blocked then
            return { valid = false, reason = "destination overlaps " .. tostring(id) }
        end
        return { valid = true, path = chord, path_inches = dist }
    end

    -- S185 (owner: "walk around it unless the player puts the unit directly
    -- onto it"): the Hazardous pieces this move routes round.
    local avoid = Movement.route_hazards(unit_id, from, destination, mover_radius)

    -- The chord's two PATH predicates. Tall terrain (LoE) first, so a chord
    -- both clauses refuse keeps the reason it always had.
    local chord_reason = nil
    local loe = Movement.has_loe(unit.position, destination, { unit.guid })
    if not loe.clear then
        chord_reason = "path blocked"
    else
        -- §6.2: cannot move through any model or husk, nor squeeze a base
        -- through a terrain gap narrower than it. Rim-swept geometric check
        -- against State.units + State.husks and the region band. Short
        -- obstacles block movement too (§6.2 / §9.1).
        local clear, blocker =
            Movement.has_clear_charge_path(unit.position, destination, mover_radius, { [unit_id] = true })
        if not clear then
            chord_reason = "path blocked by " .. tostring(blocker or "obstacle")
        end
    end
    if chord_reason == nil then
        -- S185 (A): a legal chord that ENTERS a piece in `avoid` is walked only
        -- when no route entering none of them fits the same bound. The cheap
        -- pre-test (Movement.path_enters_any on the chord) keeps a board with
        -- no Hazardous piece, and a chord clear of every one, at the old cost.
        if avoid and #avoid > 0 and Movement.path_enters_any({ from, chord[2] }, mover_radius, avoid) then
            if opts and opts.no_search then
                -- The cheap check (the live preview while the hand moves, a
                -- bot's spent budget): legal, but the route is not known yet.
                return {
                    valid = true,
                    path = chord,
                    path_inches = dist,
                    crosses_hazard = true,
                    route_unsearched = true,
                }
            end
            local found, dry_why = Movement.find_move_path(unit_id, destination, {
                max_inches = max_inches,
                skip_chord = true,
                node_cap = opts and opts.node_cap or nil,
                hazards = avoid,
                dry_only = true,
            })
            if found then
                return { valid = true, path = found.path, path_inches = found.path_inches, routed = true }
            end
            -- S185 fix round (review M1): a search that stopped at its node cap
            -- did not show there is no dry route -- a caller searching with a
            -- smaller cap than the drop (the preview's PREVIEW_NODE_CAP, a
            -- bot's budget) must not read it as "the move will tick".
            -- `route_unknown`: the drop's own search decides.
            return {
                valid = true,
                path = chord,
                path_inches = dist,
                crosses_hazard = true,
                route_unknown = (dry_why == "node cap") or nil,
            }
        end
        return { valid = true, path = chord, path_inches = dist }
    end

    -- CP-a: a landing ON a model has no path at all; the chord's sweep reason
    -- (its clamped end) is the one this always gave.
    if Movement.position_blocked_by_model(destination, mover_radius, { [unit_id] = true }) then
        return { valid = false, reason = chord_reason }
    end

    -- S97 (review MAJOR 3): `opts.no_search` -- the live move preview's cheap
    -- check while the hand is still moving. Every clause above is answered
    -- exactly as always; only the curve search is skipped, and the refusal
    -- says so (`unsearched`) so the caller never mistakes it for a verdict.
    if opts and opts.no_search then
        return { valid = false, reason = chord_reason, unsearched = true }
    end

    -- CP-b: the chord is blocked -- look for a curve within the same bound.
    -- S97: `opts.node_cap` (the live move preview passes Movement.PREVIEW_NODE_CAP)
    -- reaches the search; nil keeps find_move_path's own PATH_NODE_CAP default.
    -- S185: the hazard-free pass avoids `avoid` (every Hazardous piece but the
    -- ones the landing itself enters or this activation already ticked).
    local found, why = Movement.find_move_path(
        unit_id,
        destination,
        { max_inches = max_inches, skip_chord = true, node_cap = opts and opts.node_cap or nil, hazards = avoid }
    )
    if found then
        return { valid = true, path = found.path, path_inches = found.path_inches }
    end
    return { valid = false, reason = chord_reason .. Movement.path_refusal_suffix(why, max_inches) }
end

-- =========================================================
-- Curved move paths (S80, audit CA-15)
-- =========================================================

--- The search grid's pitch in game inches (CP-c). Finer finds tighter
--- routes and costs roughly the square of the refinement.
--- Ruling m3 (S80 F1): the LATTICE SLACK accepted is 5% (PATH_SLACK) -- a
--- returned witness may be up to 1.05 x the true shortest legal path, so a
--- move whose true shortest path lies within that slack of its bound may be
--- refused. Pinned by s80_f1_spec OP1-OP3 (the witness) and BD2 (acceptance
--- at 1.05 x the true shortest) against hand geometry: round a model, round a
--- tall rock, an off-axis detour. See find_move_path for what keeps it there.
Movement.PATH_GRID_INCHES = 0.5
--- The lattice slack (m3): the search explores lattice routes up to this
--- fraction OVER the bound, because a lattice route is longer than the witness
--- it string-pulls and refines to; the witness itself must fit the bound.
Movement.PATH_SLACK = 0.05
--- The hard cap on node expansions per find_move_path CALL, shared by its
--- hazard-free and unrestricted passes (CP-c): it can never hang. A pass
--- expands only nodes whose g + h fits the (slackened) bound, so a legal
--- search stops far short of it -- measured (S80 F1, busted) on the spec
--- fixtures: round one model 17-19 (5 when SPD 4 cannot make it), round a tall
--- rock 22-26, through a wall gap 19-33, the hazard-avoiding detour 24 (29
--- over two passes), the two-bar U route 73 (25 when its bound refuses it),
--- the boxed-in destination of s80_ca15 N2 85 at SPD 8. An unreachable goal
--- at a long bound explores the whole ellipse (N2 at 16": 688).
--- PF-a (S80 live): measured in TTS under MoonSharp a search costs about
--- 50 ms plus 1.5 ms an expansion, so the cap is the worst stall a move can
--- cause: 600 keeps it near one second (4000 per pass was ~6 s, twice that
--- over two passes) with ~7x headroom over the largest legal fixture. A
--- search that hits the cap is refused with " -- search limit reached".
Movement.PATH_NODE_CAP = 600
--- S97: the smaller cap the live MOVE PREVIEW searches with (Bridge.move_preview_*,
--- polled every 0.2 s while a player holds a standee). ~425 ms worst case under
--- MoonSharp at the PF-a measure, against ~950 ms for PATH_NODE_CAP; still ~3x the
--- largest legal spec fixture. A preview search that hits it reads "Long detour:
--- drop to check" -- the DROP searches with the full PATH_NODE_CAP and decides.
Movement.PREVIEW_NODE_CAP = 250
--- What the LAST Movement.find_move_path call cost, for measuring the search
--- live under MoonSharp (S80 F1; TTS has no os.clock): `expansions` summed over
--- its passes, `cap_hit` when a pass hit PATH_NODE_CAP, `passes` the searches
--- run (0 when the chord answered or a guard refused, 2 when the hazard-free
--- pass failed and the unrestricted one ran), `lattice_inches` the raw lattice
--- route of the last pass that reached the goal (before string-pull and
--- refinement). S193: `subcell` the sub-cell fallback's answer ("found" |
--- "no path" | "node cap"), nil when it did not run; its passes count in
--- `passes` and its expansions in `expansions`. Read-only for callers.
Movement._last_path_stats = { expansions = 0, cap_hit = false, passes = 0 }

---One segment of a move's path, judged by the SAME two predicates the chord
---uses (CP-b): line of effect for tall terrain, and the mover's swept base
---against models, husks and tall/short regions.
---@return boolean
local function _path_segment_ok(a, b, radius, guid, exclude_ids)
    if not Movement.has_loe(a, b, { guid }).clear then
        return false
    end
    local clear = Movement.has_clear_charge_path(a, b, radius, exclude_ids)
    return clear and true or false
end

---A waypoint's base (CP-b): fully on the battlefield, off every tall/short
---region, off every model and husk.
---@return boolean
local function _waypoint_ok(p, radius, exclude_ids)
    if not Movement.base_in_bounds(p, radius) then
        return false
    end
    if Terrain and Terrain.circle_overlaps_region then
        if Terrain.circle_overlaps_region(p, radius, KIND_TALL_OR_SHORT) then
            return false
        end
    end
    if Movement.position_blocked_by_model(p, radius, exclude_ids) then
        return false
    end
    return true
end

local function _heap_push(h, f, key, g)
    local n = #h + 1
    h[n] = { f, key, g }
    while n > 1 do
        local p = math.floor(n / 2)
        if h[p][1] <= h[n][1] then
            break
        end
        h[p], h[n] = h[n], h[p]
        n = p
    end
end

local function _heap_pop(h)
    local n = #h
    if n == 0 then
        return nil
    end
    local top = h[1]
    h[1] = h[n]
    h[n] = nil
    n = n - 1
    local i = 1
    while true do
        local l, r, s = 2 * i, 2 * i + 1, i
        if l <= n and h[l][1] < h[s][1] then
            s = l
        end
        if r <= n and h[r][1] < h[s][1] then
            s = r
        end
        if s == i then
            break
        end
        h[s], h[i] = h[i], h[s]
        i = s
    end
    return top
end

---Planar distance between two {x, y, z} ARRAYS the search built. Kept private
---because it is the hot inner loop (every relax, re-parent and refinement
---probe); Movement.distance's shape-tolerant read costs two calls more a pair.
local function _dxz(a, b)
    local dx, dz = a[1] - b[1], a[3] - b[3]
    return math.sqrt(dx * dx + dz * dz)
end

---The Hazardous pieces on the board (ruling HZ-a). Hazardous is a skill of the
---piece, not a region (Terrain._register_hazardous).
---@return table[] entries
local function _hazard_pieces()
    local out = {}
    if not (Terrain and Terrain._has_skill and Terrain.base_path_enters_terrain) then
        return out
    end
    for _, entry in ipairs(State.terrain_pieces or {}) do
        if type(entry) == "table" and Terrain._has_skill(entry, "Hazardous") then
            table.insert(out, entry)
        end
    end
    return out
end

-- =========================================================
-- S185: the default route walks round Hazardous terrain
-- =========================================================

--- S185 master switch (the mutation lever and the harness's old-engine arm):
--- false makes Movement.route_hazards answer {} for every unit.
Movement.HAZARD_ROUTE = true
--- S185 harness-only: nil (every seat routes) or { [seat] = true } -- only the
--- named seats' units route round hazards (scripts/bot_match/game.lua sets it
--- for a new-vs-old game; never set by the mod).
Movement.HAZARD_ROUTE_SEATS = nil

---S185: does any segment of `path` (a list of points) ENTER any piece of
---`entries` (Terrain.base_path_enters_terrain, the move handler's own read)?
---@param path table[]
---@param radius number inches
---@param entries table[]
---@return boolean
function Movement.path_enters_any(path, radius, entries)
    if not (Terrain and Terrain.base_path_enters_terrain) then
        return false
    end
    for _, entry in ipairs(entries) do
        for i = 1, #path - 1 do
            if Terrain.base_path_enters_terrain(path[i], path[i + 1], radius, entry) then
                return true
            end
        end
    end
    return false
end

---S185 (A): the Hazardous pieces a move of `unit_id` from `origin` to
---`destination` routes round -- every Hazardous piece except:
---  * one the LANDING enters (Terrain.base_lands_entering_terrain: the player
---    put the unit onto it; its tick is the move's whatever the route), and
---  * one this activation's ledger already holds for the unit
---    (act.hazardous_applied["<guid>:<unit>"], the once-per-activation slot
---    terrain.lua claims: crossing it again costs nothing).
---Empty for a flyer (immune, and its path is never searched). When the
---master switch is off, or for a seat HAZARD_ROUTE_SEATS leaves out, it
---answers nil (the pre-S185 engine).
---@param unit_id string
---@param origin table
---@param destination table
---@param radius number inches
---@return table[]|nil entries
function Movement.route_hazards(unit_id, origin, destination, radius)
    -- switched off (the old engine): nil -- validate_move then walks a legal
    -- chord as it is and gives a blocked chord's search find_move_path's own
    -- default (every Hazardous piece avoided first), exactly as before S185
    if Movement.HAZARD_ROUTE == false then
        return nil
    end
    local unit = State.units and State.units[unit_id]
    local seats = Movement.HAZARD_ROUTE_SEATS
    if type(seats) == "table" and not (unit and seats[unit.owner]) then
        return nil
    end
    local out = {}
    local pieces = _hazard_pieces()
    if #pieces == 0 or Movement.is_flying(unit_id) then
        return out
    end
    local act = State.current_activation
    local ledger = type(act) == "table" and type(act.hazardous_applied) == "table" and act.hazardous_applied or nil
    local lands = Terrain.base_lands_entering_terrain
    for _, entry in ipairs(pieces) do
        local ticked = ledger ~= nil and ledger[tostring(entry.guid) .. ":" .. tostring(unit_id)] == true
        if not ticked and not (lands and lands(origin, destination, radius, entry)) then
            out[#out + 1] = entry
        end
    end
    return out
end

---S185 (B / E): the Hazardous damage a move of `unit_id` along `path` takes
---as the move handler reads it (terrain.lua `on_move_resolved`, traversal
---"base"): per piece, the landing enters it or a segment does, unless the
---activation's ledger already holds the slot. Flying: none.
---@param unit_id string
---@param path table[] from the unit's position to the destination
---@return number damage
---@return string[] names the pieces' card names, in board order
function Movement.path_hazard_damage(unit_id, path)
    local names = {}
    local unit = State.units and State.units[unit_id]
    if not (unit and type(path) == "table" and #path >= 2) or Movement.is_flying(unit_id) then
        return 0, names
    end
    local pieces = _hazard_pieces()
    if #pieces == 0 then
        return 0, names
    end
    local radius = Movement.base_radius_of(unit)
    local act = State.current_activation
    local ledger = type(act) == "table" and type(act.hazardous_applied) == "table" and act.hazardous_applied or nil
    local total = 0
    for _, entry in ipairs(pieces) do
        local ticked = ledger ~= nil and ledger[tostring(entry.guid) .. ":" .. tostring(unit_id)] == true
        if not ticked then
            local entered = Terrain.base_lands_entering_terrain
                and Terrain.base_lands_entering_terrain(path[1], path[#path], radius, entry)
            if not entered then
                entered = Movement.path_enters_any(path, radius, { entry })
            end
            if entered then
                total = total + (tonumber(Terrain._has_skill(entry, "Hazardous")) or 1)
                names[#names + 1] = tostring(entry.card_name or entry.guid)
            end
        end
    end
    return total, names
end

local GRID_NEIGHBOURS = { { 1, 0 }, { -1, 0 }, { 0, 1 }, { 0, -1 }, { 1, 1 }, { 1, -1 }, { -1, 1 }, { -1, -1 } }
local GRID_OFFSET = 4096
local GOAL_KEY = -1
--- The refinement's probe steps, as fractions of the grid pitch (m3).
local REFINE_FRACTIONS = { 0.5, 0.25, 0.125 }
--- S193: the sub-cell offsets a lattice node that is not a legal waypoint
--- probes, as fractions of the pitch: step/4 spacing, |di|, |dj| <= step/2,
--- the centre left out, nearest first (ties by dj, then di -- a fixed order,
--- so the search stays deterministic). See _theta_search's node_ok.
local SUBCELL_OFFSETS = {}
for dj = -2, 2 do
    for di = -2, 2 do
        if di ~= 0 or dj ~= 0 then
            SUBCELL_OFFSETS[#SUBCELL_OFFSETS + 1] = { di / 4, dj / 4, di * di + dj * dj, dj, di }
        end
    end
end
table.sort(SUBCELL_OFFSETS, function(a, b)
    if a[3] ~= b[3] then
        return a[3] < b[3]
    end
    if a[4] ~= b[4] then
        return a[4] < b[4]
    end
    return a[5] < b[5]
end)
--- S193: the farthest a sub-cell offset lies from its lattice point, as a
--- fraction of the pitch (the corner offset, sqrt(0.5^2 + 0.5^2)).
local SUBCELL_REACH = math.sqrt(0.5)

---Pull each interior waypoint of a string-pulled path toward a shorter
---position while both of its segments and its base stay legal (m3): the
---lattice puts a corner's waypoint up to a pitch off the tangent point, and
---this is what keeps the witness within the documented 5% slack. Each probe
---tries the 8 compass offsets at REFINE_FRACTIONS of the pitch, moving the
---waypoint to each one in turn that is strictly shorter and legal (at most 4
---rounds a fraction); a waypoint whose neighbours see each other under a
---legal segment is dropped. Deterministic.
---@param path table the string-pulled path (mutated)
---@param s table the search context
---@param seg_ok function
---@return table path
local function _refine_path(path, s, seg_ok)
    for _, frac in ipairs(REFINE_FRACTIONS) do
        local d = s.step * frac
        local improved = true
        local rounds = 0
        while improved and rounds < 4 do
            improved = false
            rounds = rounds + 1
            local i = 2
            while i < #path do
                local a, p, b = path[i - 1], path[i], path[i + 1]
                if seg_ok(a, b) then
                    table.remove(path, i)
                    improved = true
                else
                    local best = _dxz(a, p) + _dxz(p, b)
                    for _, n in ipairs(GRID_NEIGHBOURS) do
                        local q = { p[1] + n[1] * d, p[2], p[3] + n[2] * d }
                        local len = _dxz(a, q) + _dxz(q, b)
                        if len < best - 1e-6 and s.waypoint_ok(q) and seg_ok(a, q) and seg_ok(q, b) then
                            path[i], p, best = q, q, len
                            improved = true
                        end
                    end
                    i = i + 1
                end
            end
        end
    end
    return path
end

---One search pass (CP-c): lazy Theta* over the lattice, `seg_ok` judging every
---edge. See Movement.find_move_path.
---@param s table the search context (origin, goal, bound = the lattice bound, accept = the witness
---  bound, step, cap, radius, exclude_ids, chord_len, stats)
---@param seg_ok function(a, b) -> boolean
---@return table|nil found { path, path_inches }
---@return string|nil why "no path" | "node cap"
local function _theta_search(s, seg_ok)
    local origin, goal, bound, step = s.origin, s.goal, s.bound, s.step
    local ox, oy, oz = origin[1], origin[2], origin[3]

    local function key_of(i, j)
        return (i + GRID_OFFSET) * (2 * GRID_OFFSET) + (j + GRID_OFFSET)
    end
    local start = key_of(0, 0)
    local pos = { [start] = origin, [GOAL_KEY] = goal }
    local gi, gj = { [start] = 0 }, { [start] = 0 }
    local admissible = { [start] = true }
    local function node_ok(k, i, j)
        local cached = admissible[k]
        if cached ~= nil then
            return cached
        end
        local px, pz = ox + i * step, oz + j * step
        local p = { px, oy, pz }
        pos[k], gi[k], gj[k] = p, i, j
        -- The ellipse |o-p| + |p-d| <= bound: no legal path leaves it. A pure
        -- prune -- the f <= bound test in relax is the binding one.
        local ok = (_dxz(origin, p) + _dxz(p, goal) <= bound) and s.waypoint_ok(p)
        if not ok and s.subcell then
            -- S193 (the fallback pass only, s.subcell -- see find_move_path):
            -- a gap a hair wider than the base leaves a centre slot
            -- narrower than the pitch that no lattice point lands in, and
            -- nothing beyond it was ever expanded. Probe sub-cell offsets,
            -- nearest first, and take the first legal one as this node's
            -- position. Still sound: the node is a legal waypoint and its
            -- edges are judged by seg_ok as before.
            -- The core test is exact, not a heuristic: every offset q lies
            -- within SUBCELL_REACH pitches of p, so a base at q contains the
            -- core base at p (the radius less that reach); when the core is
            -- not a legal waypoint, no offset is, and the probe is skipped.
            local core_checked = false
            for _, o in ipairs(SUBCELL_OFFSETS) do
                local q = { px + o[1] * step, oy, pz + o[2] * step }
                if _dxz(origin, q) + _dxz(q, goal) <= bound then
                    if not core_checked then
                        core_checked = true
                        if s.core_ok and not s.core_ok(p) then
                            break
                        end
                    end
                    if s.waypoint_ok(q) then
                        pos[k], ok = q, true
                        break
                    end
                end
            end
        end
        admissible[k] = ok
        return ok
    end

    local g, parent, closed = { [start] = 0 }, { [start] = start }, {}
    local heap = {}
    _heap_push(heap, s.chord_len, start, 0)

    -- The expanded grid neighbours of `k`, cheapest route first, for re-parenting.
    local function closed_neighbours(k)
        local list = {}
        for _, d in ipairs(GRID_NEIGHBOURS) do
            local nb = key_of(gi[k] + d[1], gj[k] + d[2])
            if closed[nb] then
                table.insert(list, nb)
            end
        end
        table.sort(list, function(a, b)
            local ca, cb = g[a] + _dxz(pos[a], pos[k]), g[b] + _dxz(pos[b], pos[k])
            if ca ~= cb then
                return ca < cb
            end
            return a < b
        end)
        return list
    end

    while true do
        local top = _heap_pop(heap)
        if not top then
            return nil, "no path"
        end
        local k = top[2]
        if not closed[k] and g[k] ~= nil and top[3] == g[k] then
            if k == GOAL_KEY then
                -- Every goal entry's edge was verified when it was pushed.
                local pts = {}
                local at = GOAL_KEY
                while at ~= start do
                    table.insert(pts, 1, pos[at])
                    at = parent[at]
                end
                table.insert(pts, 1, origin)
                -- String-pull: from each kept point, the farthest point a
                -- single legal segment reaches (the tree edge to the next
                -- point is already legal, so this always advances).
                local path = { pts[1] }
                local a = 1
                while a < #pts do
                    local b = #pts
                    while b > a + 1 and not seg_ok(pts[a], pts[b]) do
                        b = b - 1
                    end
                    table.insert(path, pts[b])
                    a = b
                end
                path = _refine_path(path, s, seg_ok)
                local total = 0
                for n = 1, #path - 1 do
                    total = total + _dxz(path[n], path[n + 1])
                end
                s.stats.lattice_inches = Movement.to_inches(g[GOAL_KEY])
                -- The lattice route may run up to PATH_SLACK over the bound
                -- (s.bound); the witness must fit the bound itself (s.accept).
                if total > s.accept then
                    return nil, "no path"
                end
                return { path = path, path_inches = Movement.to_inches(total) }
            end
            local ok = true
            if k ~= start and not seg_ok(pos[parent[k]], pos[k]) then
                ok = false
                for _, nb in ipairs(closed_neighbours(k)) do
                    local cost = g[nb] + _dxz(pos[nb], pos[k])
                    if cost + _dxz(pos[k], goal) > bound then
                        break
                    end
                    if seg_ok(pos[nb], pos[k]) then
                        parent[k], g[k] = nb, cost
                        ok = true
                        break
                    end
                end
                if not ok then
                    g[k] = nil -- not closed: another route may still reach it
                end
            end
            if ok then
                closed[k] = true
                s.stats.expansions = s.stats.expansions + 1
                if s.stats.expansions > s.cap then -- PF-a: the budget spans both passes
                    s.stats.cap_hit = true
                    return nil, "node cap"
                end
                -- m2 (S80 F1): the goal straight from every expanded node, so an
                -- off-lattice goal, or one behind a gap no lattice node fits in,
                -- is reached by a real segment (B1 only relaxed it from nodes
                -- within 1.5 pitches). Verified here, so its pop needs no check;
                -- the chord (from the start) was already judged by the caller.
                -- No bound test: an expanded node's g + h already fits it (the
                -- relax and the re-parent below both refuse more).
                if k ~= start then
                    local cand = g[k] + _dxz(pos[k], goal)
                    if (g[GOAL_KEY] == nil or cand < g[GOAL_KEY] - 1e-9) and seg_ok(pos[k], goal) then
                        g[GOAL_KEY], parent[GOAL_KEY] = cand, k
                        _heap_push(heap, cand, GOAL_KEY, cand)
                    end
                end
                local pk = parent[k]
                for _, d in ipairs(GRID_NEIGHBOURS) do
                    local ni, nj = gi[k] + d[1], gj[k] + d[2]
                    local nb = key_of(ni, nj)
                    if node_ok(nb, ni, nj) and not closed[nb] then
                        local cand = g[pk] + _dxz(pos[pk], pos[nb])
                        local f = cand + _dxz(pos[nb], goal)
                        if f <= bound and (g[nb] == nil or cand < g[nb] - 1e-9) then
                            g[nb], parent[nb] = cand, pk
                            _heap_push(heap, f, nb, cand)
                        end
                    end
                end
            end
        end
    end
end

---S101: find_move_path's segment and waypoint predicates -- the hoisted
---pair (Movement._search_predicates) when Movement.SEARCH_HOIST is on and the
---readers it replicates are stock, else the pre-S101 per-call pair.
---@return function seg_ok(a, b)
---@return function waypoint_ok(p)
function Movement._find_path_predicates(radius, guid, exclude_ids)
    if Movement.SEARCH_HOIST and Movement._search_hoist_ok() then
        return Movement._search_predicates(radius, guid, exclude_ids)
    end
    return function(a, b)
        return _path_segment_ok(a, b, radius, guid, exclude_ids)
    end, function(p)
        return _waypoint_ok(p, radius, exclude_ids)
    end
end

---THE curved-path search (S80, audit CA-15) -- what Movement.validate_move
---runs when the chord is blocked, exposed on its own so Stage 3 can ask for a
---path. It judges the PATH only: the destination clauses (bounds, landing on
---a region or a model) are validate_move's, though a landing whose base is
---not a legal waypoint is answered "destination blocked" here.
---
---CP-b, a legal path: a polyline from the unit's position to `destination`
---whose summed length is at most `max_inches` + 0.001", EVERY segment of which
---passes the two predicates the chord uses (has_loe, has_clear_charge_path
---with the mover's radius, the mover excluded -- one meaning of "blocked"),
---and every waypoint's base of which is on the battlefield and off every
---region, model and husk.
---
---CP-c, the search: lazy Theta* (an any-angle A*) over a grid of
---PATH_GRID_INCHES anchored on the unit, restricted to the ellipse
---|o-p| + |p-d| <= max (no path can leave it). A node is a legal waypoint; an
---edge is accepted only after the real segment predicates pass, checked when
---its far node is expanded (lazy), and a node whose tentative parent cannot
---see it is re-parented from its best expanded neighbour. The goal is tried
---by a real segment from every expanded node (m2). The result is
---string-pulled (each run of waypoints replaced by the farthest segment the
---predicates accept) and then refined (each interior waypoint pulled toward a
---shorter legal position, m3). The lattice is searched up to PATH_SLACK over
---`max_inches` (a lattice route is longer than its witness); the WITNESS must
---fit `max_inches` + 0.001". At most PATH_NODE_CAP expansions over all passes (PF-a).
---S193, the sub-cell FALLBACK: only when the lattice search answers "no path",
---the passes run once more, sharing the cap, with every lattice point that is
---not a legal waypoint probing sub-cell offsets (step/4 spacing, within half
---a pitch, nearest first; the first legal one stands in as that node), so a
---gap a hair wider than the base still gets a node in its slot and a route
---may bend after it. A route the lattice finds is unchanged.
---SOUND, NOT COMPLETE: any path returned is a valid witness; a path that
---exists only through a configuration tighter than the sub-cell probe (a slot
---no step/4 offset lands in, that no expanded node sees straight through), or one
---within the bound by less than the lattice slack (5%, see PATH_GRID_INCHES),
---may be missed and the move refused. Deterministic: the same board gives the
---same path.
---
---HZ-a (S80 F1): when Hazardous pieces are on the board the search runs first
---with every segment that ENTERS one forbidden (Terrain.base_path_enters_terrain,
---the read the Hazardous move handler applies to the same segments, so a
---witness from that pass never ticks), and only when that pass finds nothing
---again without the restriction. find_move_path itself still returns a clear
---chord as it is; S185 moved the "route round a hazard" decision for a legal
---chord to Movement.validate_move, which asks here with `hazards` (the pieces
---to avoid) and `dry_only` (no unrestricted pass: the chord is its fallback).
---@param unit_id string
---@param destination table {x,y,z} or {x=,y=,z=}
---@param opts table|nil { max_inches = n (default effective SPD), grid_inches, node_cap,
---  exclude = { [id] = true } (more models to ignore -- Overrun passes every unit and husk),
---  skip_chord = bool (the caller already knows the chord is blocked),
---  avoid_hazards = false (search unrestricted only),
---  hazards = { entry... } (S185: the pieces the hazard-free pass avoids; nil = every Hazardous piece),
---  dry_only = bool (S185: the hazard-free pass only; nil when it finds nothing) }
---@return table|nil { path = { {x,y,z}... }, path_inches = n, hazard_free = bool|nil }
---@return string|nil why "no path" | "node cap" | "destination blocked" | "unit not found" |
---  "not a position" | "no bound"
function Movement.find_move_path(unit_id, destination, opts)
    opts = opts or {}
    local stats = { expansions = 0, cap_hit = false, passes = 0 }
    Movement._last_path_stats = stats
    local unit = State.units and State.units[unit_id]
    if not unit or not unit.position then
        return nil, "unit not found"
    end
    if not (Movement.finite_xz(unit.position) and Movement.finite_xz(destination)) then
        return nil, "not a position"
    end
    local max_inches = opts.max_inches
    if max_inches == nil then
        local spd = unit.stats and unit.stats.spd
        if type(spd) == "number" then
            max_inches = (Combat and Combat.effective_stat and Combat.effective_stat(unit_id, "spd")) or spd
        end
    end
    if type(max_inches) ~= "number" or not (max_inches >= 0) or max_inches == math.huge then -- luacheck: ignore 581
        return nil, "no bound"
    end

    local radius = Movement.base_radius_of(unit)
    local guid = unit.guid
    local exclude_ids = { [unit_id] = true }
    for id, on in pairs(opts.exclude or {}) do
        if on then
            exclude_ids[id] = true
        end
    end
    local origin = Movement.copy_xyz(unit.position)
    local goal = Movement.copy_xyz(destination)
    local accept = Movement.to_tts(max_inches + 0.001)
    local chord_len = Movement.distance(origin, goal)
    -- The chord is a lower bound on every path: refused before any search.
    if chord_len > accept then
        return nil, "no path"
    end
    -- S101 (Movement.SEARCH_HOIST): the same two predicates with the board's
    -- models read ONCE per call (Movement._search_predicates); the board
    -- cannot change while the search runs, so every answer is the same.
    local plain_ok, waypoint_ok = Movement._find_path_predicates(radius, guid, exclude_ids)
    if Movement.SEARCH_MEMO then
        -- S182: inside an open query memo, the answers are shared with the
        -- other calls made under the same environment (Movement._path_share)
        local slot = Movement.PATH_SHARE and Movement._path_share(radius, guid, exclude_ids) or nil
        plain_ok, waypoint_ok = Movement._memo_predicates(plain_ok, waypoint_ok, slot)
    end
    if not opts.skip_chord and plain_ok(origin, goal) then
        return { path = { origin, goal }, path_inches = Movement.to_inches(chord_len) }
    end
    if not waypoint_ok(goal) then
        return nil, "destination blocked"
    end

    local s = {
        origin = origin,
        goal = goal,
        accept = accept,
        bound = Movement.to_tts(max_inches * (1 + Movement.PATH_SLACK) + 0.001),
        chord_len = chord_len,
        step = Movement.to_tts(opts.grid_inches or Movement.PATH_GRID_INCHES),
        cap = opts.node_cap or Movement.PATH_NODE_CAP,
        radius = radius,
        exclude_ids = exclude_ids,
        stats = stats,
        waypoint_ok = waypoint_ok,
    }
    -- S193: the sub-cell probe's core test (see _theta_search's node_ok): the
    -- waypoint predicate for the radius less the farthest offset, built on
    -- first use. None when that radius is not positive (no pruning). The
    -- 1e-9 keeps rounding on the permissive side (a smaller core prunes less).
    local core_r = radius - Movement.to_inches(s.step) * SUBCELL_REACH - 1e-9
    if core_r > 0 then
        local core_wp = nil
        s.core_ok = function(p)
            if core_wp == nil then
                core_wp = select(2, Movement._find_path_predicates(core_r, guid, exclude_ids))
            end
            return core_wp(p)
        end
    end
    -- S185: `opts.hazards` names the pieces the hazard-free pass avoids (the
    -- move door's Movement.route_hazards); nil keeps every Hazardous piece.
    local hazards = (opts.avoid_hazards == false) and {} or opts.hazards
    if type(hazards) ~= "table" then
        hazards = _hazard_pieces()
    end
    local dry_ok = nil
    if #hazards > 0 then
        dry_ok = function(a, b)
            for _, entry in ipairs(hazards) do
                if Terrain.base_path_enters_terrain(a, b, radius, entry) then
                    return false
                end
            end
            return plain_ok(a, b)
        end
    end
    -- The pre-S193 search: the hazard-free pass, then the unrestricted one.
    local function run()
        if dry_ok then
            stats.passes = stats.passes + 1
            local clean, clean_why = _theta_search(s, dry_ok)
            if clean then
                clean.hazard_free = true
                return clean
            end
            -- S185: the door's chord-legal case asks for the hazard-free route
            -- only; the chord is its fallback, not an unrestricted search.
            if opts.dry_only then
                return nil, clean_why
            end
        end
        stats.passes = stats.passes + 1
        return _theta_search(s, plain_ok)
    end
    local found, why = run()
    if found or why ~= "no path" then
        return found, why
    end
    -- S193: the sub-cell FALLBACK. Only when the lattice search answered "no
    -- path" (never after a success or "node cap") the same passes run once
    -- more with the sub-cell probe (see _theta_search's node_ok), on the
    -- expansions the lattice passes left of the cap. Every route the lattice
    -- finds is returned exactly as before; the fallback can only turn a
    -- refusal into a route. When it finds nothing -- or runs out of the budget
    -- -- the lattice's "no path" stands (and cap_hit stays the lattice's), so
    -- a refusal reads as it did; stats.subcell records the fallback's own
    -- answer ("found" | "no path" | "node cap"; nil when it did not run).
    local lattice_cap_hit = stats.cap_hit
    s.subcell = true
    local sub, sub_why = run()
    stats.subcell = sub and "found" or sub_why
    if sub then
        return sub
    end
    stats.cap_hit = lattice_cap_hit
    return nil, why
end

---THE movement-layer read for "does this unit fly" (S60, CA-19): the move
---door, the charge landing predicate and Frenzied's "if able" all read it, so
---they cannot drift apart on what Flying means for a PATH. (terrain.lua's
---Hazardous immunity and registry.lua's grant guard read the skill directly;
---different semantics, deliberately left.) False for an unknown id and headless.
---@param unit_id string
---@return boolean
function Movement.is_flying(unit_id)
    if not (EffectRegistry and EffectRegistry.has_skill) then
        return false
    end
    return EffectRegistry.has_skill(unit_id, "Flying") and true or false
end

---Does a base of `radius` centred at `pos` overlap any model or husk?
---Circle-vs-circle over State.units + State.husks with the same radius
---sources as the path sweep (the standee through Movement.base_radius_of; a
---guid-less husk at Placement.HUSK_BASE_RADIUS). S60: a flyer's move may
---pass over a model but not END on one (§15); S61 (CA-2): validate_shift's
---endpoint clause and Trample Through's two layers make the same read.
---@param pos table {x,y,z} or {x=,y=,z=}
---@param radius number inches
---@param exclude_uids table<string,boolean>|nil Unit / husk ids to skip (the mover)
---@return boolean blocked
---@return string|nil id The first overlapping model's id
function Movement.position_blocked_by_model(pos, radius, exclude_uids)
    exclude_uids = exclude_uids or {}
    local px = pos[1] or pos.x or 0
    local pz = pos[3] or pos.z or 0
    local function _overlaps(ox, oz, other_radius)
        local dx = ox - px
        local dz = oz - pz
        local dist_inches = Movement.to_inches(math.sqrt(dx * dx + dz * dz))
        return dist_inches < radius + other_radius - 0.001
    end
    for uid, u in pairs(State.units) do
        if not exclude_uids[uid] and u.position then
            local ux = u.position[1] or u.position.x or 0
            local uz = u.position[3] or u.position.z or 0
            if _overlaps(ux, uz, Movement.base_radius_of(u)) then
                return true, uid
            end
        end
    end
    if State.husks then
        for husk_id, husk in pairs(State.husks) do
            if not exclude_uids[husk_id] and husk.position then
                local hx = husk.position[1] or husk.position.x or 0
                local hz = husk.position[3] or husk.position.z or 0
                local husk_r
                if husk.guid and husk.guid ~= "" then
                    husk_r = Movement.base_radius_of(husk)
                else
                    husk_r = (Placement and Placement.HUSK_BASE_RADIUS) or 0.4
                end
                if _overlaps(hx, hz, husk_r) then
                    return true, husk_id
                end
            end
        end
    end
    return false, nil
end

-- =========================================================
-- Straight-line charge path (rim-swept obstruction)
-- =========================================================

---Check whether the straight-line charge path from `origin` to `dest` is
---clear for a charger of the given base radius. A non-excluded unit blocks
---the path when its center lies within `(charger_radius + unit_radius)`
---of the segment: i.e. the charger's swept base would clip the obstacle.
---Geometric test against State.units, no Physics.cast — works in busted
---and enforces the deterministic "straight line from center to dest" rule.
---
---`opts` (S60, CA-19; ADDITIVE -- nil is byte-identical to the four-argument
---call): `opts.fly = true` is the Flying rule -- the mover passes OVER every
---model, husk and region on the way, so all three sweeps are skipped and the
---answer is `true`. §15 / SKILL_DB: "while moving, this unit can pass over
---any obstacle". What a flyer may not do -- END on a model, END on a region,
---cross its charge TARGET -- is judged by the callers (validate_move,
---validate_charge_destination), not here.
---
---A region blocker is reported by its CARD NAME (S60 review: the band makes
---terrain refusals common, and a player reads "path blocked by Astarian
---Pathways", not a GUID); a model or husk by its id.
---@param origin table {x,y,z}
---@param dest table {x,y,z}
---@param charger_radius number inches
---S203: `opts.ignore_units = true` (Spotter) skips the UNIT sweep only; husks
---and regions are swept as before, and the caller judges the landing's room.
---@param exclude_uids table<string,boolean>|nil Unit IDs to skip (charger, target)
---@param opts table|nil { fly = bool, ignore_units = bool }
---@return boolean clear
---@return string|nil blocker Unit / husk id, or the terrain card name
---@return string|nil terrain_guid the blocking terrain piece's guid (S237 round 4)
function Movement.has_clear_charge_path(origin, dest, charger_radius, exclude_uids, opts)
    exclude_uids = exclude_uids or {}
    local fly = opts and opts.fly or false
    local ignore_units = opts and opts.ignore_units or false
    local ox = origin[1] or origin.x or 0
    local oz = origin[3] or origin.z or 0
    local tx = dest[1] or dest.x or 0
    local tz = dest[3] or dest.z or 0
    local dx = tx - ox
    local dz = tz - oz
    local len_sq = dx * dx + dz * dz
    if len_sq < 0.001 then
        return true, nil
    end
    local function _check_obstacle(ox_pos, oz_pos, id, radius)
        -- Project obstacle onto the segment; t=0 is origin, t=1 is dest.
        -- Clamp so we measure distance to the segment endpoints, not the
        -- infinite line (an obstacle past dest is not in the way).
        local t = ((ox_pos - ox) * dx + (oz_pos - oz) * dz) / len_sq
        -- S108: t <= 0 -- the segment's nearest point to the obstacle is its
        -- START, so the swept base never comes closer to it than it already
        -- is. Clear whether or not the two already overlap: a mover that
        -- starts outside it stays outside (identical to the old answer), and
        -- one that already overlaps it (an illegal state, however reached --
        -- play2 G-E1's deploy) may move APART rather than be "path blocked by"
        -- it forever. A segment with t > 0 (toward / past it) is judged as
        -- before. The S101 hoist (Movement._search_predicates) mirrors this.
        if t <= 0 then
            return true, nil
        elseif t > 1 then
            t = 1
        end
        local cx = ox + t * dx
        local cz = oz + t * dz
        local ddx = ox_pos - cx
        local ddz = oz_pos - cz
        local dist_tts = math.sqrt(ddx * ddx + ddz * ddz)
        local dist_inches = Movement.to_inches(dist_tts)
        if dist_inches < charger_radius + radius - 0.001 then
            return false, id
        end
        return true, nil
    end

    for uid, unit in pairs(State.units) do
        if not exclude_uids[uid] and unit.position and not fly and not ignore_units then
            local ux = unit.position[1] or unit.position.x or 0
            local uz = unit.position[3] or unit.position.z or 0
            local unit_radius = Movement.base_radius_of(unit)
            local clear, blocker = _check_obstacle(ux, uz, uid, unit_radius)
            if not clear then
                return false, blocker
            end
        end
    end
    -- Husks block movement (§9.1) just like units. Use the physical base
    -- radius from TTS bounds (Bridge.get_base_radius) so the swept-disc
    -- check matches what the player sees. Placement.HUSK_BASE_RADIUS (0.4")
    -- is a logical placement-time value (keep-out polygons / contested
    -- halos), not the physical collision radius — only fall back to it
    -- when the husk has no GUID.
    if State.husks then
        for husk_id, husk in pairs(State.husks) do
            if not exclude_uids[husk_id] and husk.position and not fly then
                local hx = husk.position[1] or husk.position.x or 0
                local hz = husk.position[3] or husk.position.z or 0
                -- A husk WITHOUT a standee keeps the logical 0.4" whether or
                -- not Bridge is loaded -- Bridge.worst_overlap's husk loop
                -- reads it the same way, and the two must agree about one husk
                -- (S59 review). Endgame.spawn_husk can mint one when the tray
                -- is empty.
                local husk_r
                if husk.guid and husk.guid ~= "" then
                    husk_r = Movement.base_radius_of(husk)
                else
                    husk_r = (Placement and Placement.HUSK_BASE_RADIUS) or 0.4
                end
                local clear, blocker = _check_obstacle(hx, hz, husk_id, husk_r)
                if not clear then
                    return false, blocker
                end
            end
        end
    end
    -- Both tall and short terrain regions block movement and charge paths
    -- (rules §6.2 / §9.1 — neither can be moved through). Use authored region
    -- polygons, not Physics.cast: the mod's terrain tiles are flat textured
    -- prefabs that don't respond to ray hits. S60 (CA-16): the test is the
    -- swept BASE -- a capsule of `charger_radius` along the segment -- not
    -- the centre line, so a base cannot thread a gap narrower than itself
    -- (§6.2). Origin exemptions (a unit inside or clipping a region can
    -- leave it) live in Terrain.band_blocked_by_region. Flyers skip it.
    if not fly and Terrain and Terrain.band_blocked_by_region then
        local blocked, entry = Terrain.band_blocked_by_region(
            { ox, 0, oz },
            { tx, 0, tz },
            charger_radius,
            KIND_TALL_OR_SHORT
        )
        if blocked and entry then
            -- S237 round 4: the piece's guid rides third (the charge aid's outline).
            return false, entry.card_name or entry.guid, entry.guid
        end
    end
    return true, nil
end

-- =========================================================
-- S101: the path search's predicates with the models hoisted
-- =========================================================

---S101: switch for the hoist below (a PURE speedup). false = the pre-S101
---per-node / per-edge calls (_waypoint_ok / _path_segment_ok).
Movement.SEARCH_HOIST = true

---The stock readers the hoist replicates. The hoist is used only while
---every one of them is still the stock function, so a spec or tool that
---replaces one is always honoured (the search then calls it as before).
Movement._stock_search = {
    has_clear_charge_path = Movement.has_clear_charge_path,
    position_blocked_by_model = Movement.position_blocked_by_model,
    to_inches = Movement.to_inches,
}

---May find_move_path use Movement._search_predicates?
---@return boolean
function Movement._search_hoist_ok()
    local stock = Movement._stock_search
    return Movement.has_clear_charge_path == stock.has_clear_charge_path
        and Movement.position_blocked_by_model == stock.position_blocked_by_model
        and Movement.to_inches == stock.to_inches
end

---S101: find_move_path's two predicates for ONE search, answering exactly
---what `_path_segment_ok(a, b, radius, guid, exclude_ids)` and
---`_waypoint_ok(p, radius, exclude_ids)` answer, with the model sweep's
---per-model reads (position, Movement.base_radius_of, the threshold
---`radius + r - 0.001`) taken ONCE instead of once per node and per edge:
---the model list and positions (State tables only) on first use, each
---model's radius on the first visit to THAT model -- so the models whose
---radius is read in one call, and the order of their first reads, are the
---old sweeps' (s101 SH7). Exact because:
---  * nothing the search runs writes State.units / State.husks / Config, so
---    each model's position and radius are the same at every call;
---  * position_blocked_by_model and has_clear_charge_path filter the SAME
---    models (not excluded, has a position; `fly` is nil here) with the same
---    radius rule, and only their boolean is read, so the order the models
---    are visited in cannot matter;
---  * every float is computed by the same expression on the same values
---    (both readers threshold at `mover + r - 0.001`, mover first), and the
---    inch conversion is to_inches' own `tts / Config.SCALE_FACTOR`;
---  * the rest still calls Movement.has_loe, Terrain.band_blocked_by_region,
---    Terrain.circle_overlaps_region and Movement.base_in_bounds through the
---    module tables with the same arguments, as before.
---@param radius number the mover's radius, inches
---@param guid string|nil the mover's guid (has_loe's exclude list, as before)
---@param exclude_ids table<string, boolean>
---@return function seg_ok(a, b) -> boolean
---@return function waypoint_ok(p) -> boolean
function Movement._search_predicates(radius, guid, exclude_ids)
    local n = 0
    -- ent[i] is the model whose radius is still unread (thr[i] == nil); the
    -- radius is read LAZILY, the first time a sweep reaches model i -- the
    -- moment the per-call sweeps would first have read it -- because live,
    -- Movement.base_radius_of reaches Bridge.get_base_radius, which caches
    -- a standee's bounds permanently: an eager read would cache a radius the
    -- old code never read in this call. The list itself (which models, in
    -- pairs order, and their positions) reads only State tables.
    local mx, mz, thr, ent = {}, {}, {}, {}
    local scale = nil
    local built = false
    local function build()
        built = true
        scale = Config.SCALE_FACTOR
        for uid, u in pairs(State.units) do
            if not exclude_ids[uid] and u.position then
                n = n + 1
                mx[n] = u.position[1] or u.position.x or 0
                mz[n] = u.position[3] or u.position.z or 0
                ent[n] = u
            end
        end
        if State.husks then
            for husk_id, husk in pairs(State.husks) do
                if not exclude_ids[husk_id] and husk.position then
                    n = n + 1
                    mx[n] = husk.position[1] or husk.position.x or 0
                    mz[n] = husk.position[3] or husk.position.z or 0
                    if husk.guid and husk.guid ~= "" then
                        ent[n] = husk
                    else
                        thr[n] = radius + ((Placement and Placement.HUSK_BASE_RADIUS) or 0.4) - 0.001
                    end
                end
            end
        end
    end
    -- model i's threshold, its radius read now if this is the first visit
    local function thr_of(i)
        local t = radius + Movement.base_radius_of(ent[i]) - 0.001
        thr[i] = t
        ent[i] = nil
        return t
    end

    -- unchanged: the same call _path_segment_ok makes
    local function loe_clear(a, b)
        return Movement.has_loe(a, b, { guid }).clear
    end

    -- Movement.has_clear_charge_path(a, b, radius, exclude_ids) (no opts)
    local function path_clear(origin, dest)
        local ox = origin[1] or origin.x or 0
        local oz = origin[3] or origin.z or 0
        local tx = dest[1] or dest.x or 0
        local tz = dest[3] or dest.z or 0
        local dx = tx - ox
        local dz = tz - oz
        local len_sq = dx * dx + dz * dz
        if len_sq < 0.001 then
            return true
        end
        if not built then
            build()
        end
        for i = 1, n do
            local th = thr[i]
            if th == nil then
                th = thr_of(i)
            end
            local t = ((mx[i] - ox) * dx + (mz[i] - oz) * dz) / len_sq
            -- S108: t <= 0 is clear (has_clear_charge_path's _check_obstacle:
            -- the segment never comes closer than its start). The radius is
            -- still read above, on the same first visit as before.
            if t > 0 then
                if t > 1 then
                    t = 1
                end
                local ddx = mx[i] - (ox + t * dx)
                local ddz = mz[i] - (oz + t * dz)
                if math.sqrt(ddx * ddx + ddz * ddz) / scale < th then
                    return false
                end
            end
        end
        if Terrain and Terrain.band_blocked_by_region then
            local blocked, entry = Terrain.band_blocked_by_region(
                { ox, 0, oz },
                { tx, 0, tz },
                radius,
                KIND_TALL_OR_SHORT
            )
            if blocked and entry then
                return false
            end
        end
        return true
    end

    local function seg_ok(a, b)
        if not loe_clear(a, b) then
            return false
        end
        return path_clear(a, b) and true or false
    end

    local function waypoint_ok(p)
        if not Movement.base_in_bounds(p, radius) then
            return false
        end
        if Terrain and Terrain.circle_overlaps_region then
            if Terrain.circle_overlaps_region(p, radius, KIND_TALL_OR_SHORT) then
                return false
            end
        end
        -- Movement.position_blocked_by_model(p, radius, exclude_ids)
        if not built then
            build()
        end
        local px = p[1] or p.x or 0
        local pz = p[3] or p.z or 0
        for i = 1, n do
            local th = thr[i]
            if th == nil then
                th = thr_of(i)
            end
            local ddx = mx[i] - px
            local ddz = mz[i] - pz
            if math.sqrt(ddx * ddx + ddz * ddz) / scale < th then
                return false
            end
        end
        return true
    end

    return seg_ok, waypoint_ok
end

---S101: switch for the per-search memo below (a PURE speedup). false = every
---repeated segment / waypoint question is judged again, as before S101.
Movement.SEARCH_MEMO = true

---A memo key for one coordinate: the number itself, except that -0 gets its
---own key (as a table key -0 and +0 are the same), so the memo never hands
---one zero's answer to the other.
---@param v number
---@return number|string
function Movement._memo_coord(v)
    if v == 0 and 1 / v < 0 then
        return "-0"
    end
    return v
end

---S101: find_move_path's two predicates, each answering a question it has
---already answered in THIS call from memory. A search asks the same segment
---or waypoint again (the hazard-free pass and the unrestricted pass walk the
---same lattice; string-pulling and refinement re-ask lattice edges): about a
---third of the questions are repeats. Exact because, for the positions the
---search builds (arrays with numbers at [1] and [3] and no `.x`), every
---reader the two predicates reach -- has_loe, the model sweeps,
---band_blocked_by_region, circle_overlaps_region, base_in_bounds -- reads
---only x = [1] and z = [3] of them, and nothing the search runs writes the
---board, so the same (x, z) gets the same answer for the whole call. The
---memo lives only as long as the call. A position of any other shape, or
---with a NaN coordinate (not a table key), is judged afresh, uncached.
---@param seg_ok function(a, b) -> boolean
---@param waypoint_ok function(p) -> boolean
---@return function seg_ok
---@return function waypoint_ok
function Movement._memo_predicates(seg_ok, waypoint_ok, slot)
    local seg_memo, wp_memo = {}, {}
    -- S182: `slot` (Movement._path_share) -- the trees are the slot's, shared by every find_move_path call made
    -- under the same environment inside one open query memo; an answer is kept while the slot has room
    if slot then
        seg_memo, wp_memo = slot.seg, slot.wp
    end
    local function keyable(p)
        local x, z = p[1], p[3]
        return p.x == nil and type(x) == "number" and type(z) == "number" and x == x and z == z
    end
    local mc = Movement._memo_coord
    local function memo_seg(a, b)
        if not (keyable(a) and keyable(b)) then
            return seg_ok(a, b)
        end
        local k1, k2, k3, k4 = mc(a[1]), mc(a[3]), mc(b[1]), mc(b[3])
        local t1 = seg_memo[k1]
        if not t1 then
            t1 = {}
            seg_memo[k1] = t1
        end
        local t2 = t1[k2]
        if not t2 then
            t2 = {}
            t1[k2] = t2
        end
        local t3 = t2[k3]
        if not t3 then
            t3 = {}
            t2[k3] = t3
        end
        local hit = t3[k4]
        if hit ~= nil then
            return hit
        end
        local ok = seg_ok(a, b)
        if slot == nil then
            t3[k4] = ok
        elseif slot.size < Movement.PATH_SHARE_MAX then
            t3[k4] = ok
            slot.size = slot.size + 1
        end
        return ok
    end
    local function memo_wp(p)
        if not keyable(p) then
            return waypoint_ok(p)
        end
        local k1, k2 = mc(p[1]), mc(p[3])
        local t1 = wp_memo[k1]
        if not t1 then
            t1 = {}
            wp_memo[k1] = t1
        end
        local hit = t1[k2]
        if hit ~= nil then
            return hit
        end
        local ok = waypoint_ok(p)
        if slot == nil then
            t1[k2] = ok
        elseif slot.size < Movement.PATH_SHARE_MAX then
            t1[k2] = ok
            slot.size = slot.size + 1
        end
        return ok
    end
    return memo_seg, memo_wp
end

-- =========================================================
-- S182: find_move_path's predicate answers shared across calls
-- =========================================================

---S182: switch for the shared predicate memo (a PURE speedup). false = each
---find_move_path call keeps only its own memo (Movement.SEARCH_MEMO), as before.
Movement.PATH_SHARE = true
---At most this many answers per slot (past it, new answers are not kept).
Movement.PATH_SHARE_MAX = 250000
---At most this many slots (environments) per open query memo; the oldest goes.
Movement.PATH_SHARE_SLOTS = 4

---S182: everything find_move_path's two (unmemoised) predicates read besides
---the (x, z) of the positions asked, as a flat list of values, or nil when it
---cannot be listed. The predicates (Movement._search_predicates, or the
---per-call pair when the hoist is off) read: the mover's radius; has_loe and
---the three terrain questions (Terrain.segment_blocked_by_region,
---band_blocked_by_region, circle_overlaps_region: the terrain list, each
---piece's regions -- table, kind, polygon, footprint -- the decision resolve
---count their own memo stamps with, the inch scale); base_in_bounds (the
---battlefield bounds); and the model sweeps: every unit and husk in pairs
---order, whether excluded, its position as the sweeps read it
---(`[1] or .x or 0`), and what Movement.base_radius_of reads for it (the
---table, `base_radius`, `guid`, Bridge's radius cache entry for that guid), the
---husk fallback radius. Every function on that path is listed by identity, so
---a replaced one (a spec stub) is a different environment. Two calls whose
---lists are equal value for value (rawequal, so a NaN never matches) ask
---questions whose answers are equal: the predicates are pure functions of
---these values and the positions (nothing a search runs writes any of them).
---A radius read that misses Bridge's cache reads a live standee (or the 0.75"
---fallback) and caches it; the list then differs at the next call (the cache
---entry), so a miss never serves an answer computed before the read.
---@param radius number
---@param guid any
---@param exclude_ids table<string, boolean>
---@return table|nil env
function Movement._path_env(radius, guid, exclude_ids)
    local units, husks = State.units, State.husks
    if type(units) ~= "table" or (husks ~= nil and type(husks) ~= "table") then
        return nil
    end
    local tp = State.terrain_pieces
    if tp ~= nil and type(tp) ~= "table" then
        return nil
    end
    local B = Bridge
    local cache = type(B) == "table" and B._base_radius_cache or nil
    if cache ~= nil and type(cache) ~= "table" then
        return nil
    end
    local bb = Config.BATTLEFIELD_BOUNDS
    local bbt = type(bb) == "table"
    local T, G = Terrain, Geometry
    local e, n = {}, 0
    n = n + 1
    e[n] = radius
    n = n + 1
    e[n] = guid
    n = n + 1
    e[n] = Config.SCALE_FACTOR
    n = n + 1
    e[n] = bb
    n = n + 1
    e[n] = bbt and bb.min_x or nil
    n = n + 1
    e[n] = bbt and bb.max_x or nil
    n = n + 1
    e[n] = bbt and bb.min_z or nil
    n = n + 1
    e[n] = bbt and bb.max_z or nil
    n = n + 1
    e[n] = Placement and Placement.HUSK_BASE_RADIUS
    n = n + 1
    e[n] = State._decision_resolve_count
    n = n + 1
    e[n] = Movement.SEARCH_HOIST
    n = n + 1
    e[n] = Movement._search_hoist_ok()
    n = n + 1
    e[n] = Movement._find_path_predicates
    n = n + 1
    e[n] = Movement._search_predicates
    n = n + 1
    e[n] = rawget(Movement, "has_loe")
    n = n + 1
    e[n] = Movement.has_clear_charge_path
    n = n + 1
    e[n] = Movement.position_blocked_by_model
    n = n + 1
    e[n] = Movement.base_in_bounds
    n = n + 1
    e[n] = Movement.base_radius_of
    n = n + 1
    e[n] = Movement.to_tts
    n = n + 1
    e[n] = Movement.to_inches
    n = n + 1
    e[n] = Movement.xz
    n = n + 1
    e[n] = Movement.xz_point
    n = n + 1
    e[n] = T
    if type(T) == "table" then
        n = n + 1
        e[n] = T.segment_blocked_by_region
        n = n + 1
        e[n] = T.band_blocked_by_region
        n = n + 1
        e[n] = T.circle_overlaps_region
        n = n + 1
        e[n] = T._ensure_region_footprint
        n = n + 1
        e[n] = T._segment_within_footprint
        n = n + 1
        e[n] = T.BROAD_PHASE
        n = n + 1
        e[n] = T.EDGE_PRUNE
        n = n + 1
        e[n] = T.EDGE_PRUNE_SLACK
    end
    n = n + 1
    e[n] = G
    if type(G) == "table" then
        n = n + 1
        e[n] = G.point_in_footprint
        n = n + 1
        e[n] = G.point_in_polygon
        n = n + 1
        e[n] = G.segment_intersects_footprint
        n = n + 1
        e[n] = G.circle_overlaps_footprint
        n = n + 1
        e[n] = G._segments_intersect
        n = n + 1
        e[n] = G._segment_to_segment_distance_sq
        n = n + 1
        e[n] = G._point_to_segment_distance_sq
    end
    n = n + 1
    e[n] = B
    n = n + 1
    e[n] = cache
    n = n + 1
    e[n] = units
    n = n + 1
    e[n] = husks
    n = n + 1
    e[n] = tp
    for uid, u in pairs(units) do
        n = n + 1
        e[n] = uid
        n = n + 1
        e[n] = u
        if type(u) == "table" then
            local p = u.position
            n = n + 1
            e[n] = exclude_ids[uid] and true or false
            n = n + 1
            e[n] = p
            if type(p) == "table" then
                n = n + 1
                e[n] = p[1] or p.x or 0
                n = n + 1
                e[n] = p[3] or p.z or 0
            end
            n = n + 1
            e[n] = u.base_radius
            n = n + 1
            e[n] = u.guid
            if cache and u.guid ~= nil then
                n = n + 1
                e[n] = cache[u.guid]
            end
        end
        n = n + 1
        e[n] = "|"
    end
    n = n + 1
    e[n] = "H"
    for hid, h in pairs(husks or {}) do
        n = n + 1
        e[n] = hid
        n = n + 1
        e[n] = h
        if type(h) == "table" then
            local p = h.position
            n = n + 1
            e[n] = exclude_ids[hid] and true or false
            n = n + 1
            e[n] = p
            if type(p) == "table" then
                n = n + 1
                e[n] = p[1] or p.x or 0
                n = n + 1
                e[n] = p[3] or p.z or 0
            end
            n = n + 1
            e[n] = h.base_radius
            n = n + 1
            e[n] = h.guid
            if cache and h.guid ~= nil then
                n = n + 1
                e[n] = cache[h.guid]
            end
        end
        n = n + 1
        e[n] = "|"
    end
    n = n + 1
    e[n] = "T"
    if tp then
        for i, entry in ipairs(tp) do
            n = n + 1
            e[n] = i
            n = n + 1
            e[n] = entry
            local regions = type(entry) == "table" and entry.regions or nil
            n = n + 1
            e[n] = regions
            if type(regions) == "table" then
                for j, region in ipairs(regions) do
                    n = n + 1
                    e[n] = j
                    n = n + 1
                    e[n] = region
                    if type(region) == "table" then
                        n = n + 1
                        e[n] = region.kind
                        n = n + 1
                        e[n] = region.polygon
                        n = n + 1
                        e[n] = region.footprint
                        local poly = region.polygon
                        n = n + 1
                        e[n] = type(poly) == "table" and #poly or nil
                        local fp = region.footprint
                        n = n + 1
                        e[n] = type(fp) == "table" and fp.bounds or nil
                    end
                end
            end
            n = n + 1
            e[n] = "|"
        end
    end
    e.n = n
    return e
end

---Are two environment lists equal value for value?
---@return boolean
function Movement._path_env_same(x, y)
    if x.n ~= y.n then
        return false
    end
    for i = 1, x.n do
        if not rawequal(x[i], y[i]) then
            return false
        end
    end
    return true
end

---S182: the shared answer slot for a find_move_path call under (radius, guid,
---exclude_ids), or nil (no open query memo, the switch is off, or the
---environment cannot be listed). Lives in the open Movement query memo
---(Bot.legal_actions / Bot.unit_order hold one: one synchronous call, closed
---before it returns) and goes with it; Movement._query_memo_live drops every
---slot when the board it checks has changed. Within the memo, a slot is
---found by its environment list (Movement._path_env), compared in full on
---every call.
---@return table|nil slot { env, seg, wp, size }
function Movement._path_share(radius, guid, exclude_ids)
    if not Movement.PATH_SHARE then
        return nil
    end
    local memo = Movement._query_memo_live()
    if not memo then
        return nil
    end
    local env = Movement._path_env(radius, guid, exclude_ids)
    if not env then
        return nil
    end
    local slots = memo.path
    if type(slots) ~= "table" then
        slots = {}
        memo.path = slots
    end
    for i = 1, #slots do
        if Movement._path_env_same(slots[i].env, env) then
            return slots[i]
        end
    end
    local slot = { env = env, seg = {}, wp = {}, size = 0 }
    if #slots >= Movement.PATH_SHARE_SLOTS then
        table.remove(slots, 1)
    end
    slots[#slots + 1] = slot
    return slot
end

-- =========================================================
-- Charge validation
-- =========================================================

---Validate a charge action.
---@param unit_id string Charging unit
---@param target_id string Charge target
---@return table {valid=bool, reason=string|nil}
function Movement.validate_charge(unit_id, target_id)
    local memo = Movement._query_memo_live()
    if memo and type(unit_id) == "string" and type(target_id) == "string" then
        local row = memo.vc[unit_id]
        if not row then
            row = {}
            memo.vc[unit_id] = row
        end
        local hit = row[target_id]
        if hit then
            memo.hits = memo.hits + 1
            return Movement._copy_flat(hit)
        end
        local res = Movement._validate_charge_raw(unit_id, target_id)
        -- kept in THIS generation's row. The raw gate writes nothing; the
        -- pairs change only between calls (Engagement.update), and every read
        -- compares them with the snapshot the rows were filled under first --
        -- a change flushes the rows (an abandoned row is never read again)
        if type(res) == "table" then
            row[target_id] = Movement._copy_flat(res)
        end
        return res
    end
    return Movement._validate_charge_raw(unit_id, target_id)
end

-- =========================================================
-- S101b: the per-query memo (one Bot.unit_order call)
-- =========================================================

---S101b: switch for the query memo (a PURE speedup). false = it never
---opens, so every validate_charge / Phases._get_valid_attack_targets call is
---computed, as before.
Movement.QUERY_MEMO = true

---The open memo, or nil (closed: every call computes). Opened by the
---OUTERMOST Bot.unit_order and closed before it returns (Bot.tick / H.reset,
---Bot.start, Bot.stop and Bot.set_seat also close it, so nothing survives
---into another call; and a leftover one is harmless anyway: see
---Movement.query_memo_open).
Movement._query_memo = nil

---A shallow copy of a flat result table (no caller can reach the memo's).
---@param t table
---@return table
function Movement._copy_flat(t)
    local c = {}
    for k, v in pairs(t) do
        c[k] = v
    end
    return c
end

---A content snapshot of Engagement._engaged_pairs: key -> { [1], [2] }
---(everything the engagement readers read of it), or false when it holds
---anything else (the memo then never trusts it).
---@return table|boolean
function Movement._pairs_snapshot()
    local cur = Engagement and Engagement._engaged_pairs
    if type(cur) ~= "table" then
        return false
    end
    local snap = {}
    for k, pair in pairs(cur) do
        if type(pair) ~= "table" then
            return false
        end
        snap[k] = { pair[1], pair[2] }
    end
    return snap
end

---Does Engagement._engaged_pairs read the same as `snap` now?
---@return boolean
function Movement._pairs_same(snap)
    if snap == false then
        return false
    end
    local cur = Engagement and Engagement._engaged_pairs
    if type(cur) ~= "table" then
        return false
    end
    local n = 0
    for k, pair in pairs(cur) do
        local s = snap[k]
        if type(pair) ~= "table" or not s or s[1] ~= pair[1] or s[2] ~= pair[2] then
            return false
        end
        n = n + 1
    end
    for _ in pairs(snap) do
        n = n - 1
    end
    return n == 0
end

---S101b fix round: a snapshot of the board the memo's answers read besides
---the engaged pairs -- the State.units / State.husks / State.terrain_pieces
---tables themselves; every unit's table, x, z, health, exhausted flag and
---owner; every husk's table, x, z, active flag and guid; every terrain
---piece's table, x, z and footprint; the activation (its table, unit and
---AP), the round, the phase, the active seat and the effect store's table.
---false when State.units / State.husks is not a table (never trusted).
---@return table|boolean
function Movement._board_snapshot()
    local units, husks, terrain = State.units, State.husks, State.terrain_pieces
    if type(units) ~= "table" or (husks ~= nil and type(husks) ~= "table") then
        return false
    end
    if terrain ~= nil and type(terrain) ~= "table" then
        return false
    end
    local act = State.current_activation
    local snap = {
        units = units,
        husks = husks,
        terrain = terrain,
        act = act,
        act_uid = type(act) == "table" and act.unit_id or nil,
        act_ap = type(act) == "table" and act.ap or nil,
        round = State.round,
        phase = State.current_phase,
        active = State.active_player,
        effects = EffectRegistry and EffectRegistry._effects,
        -- S203: an in-place write of the effect store (a granted Spotter or Pinpoint)
        effects_gen = EffectRegistry and EffectRegistry._gen,
        u = {},
        h = {},
        t = {},
        nu = 0,
        nh = 0,
        nt = 0,
    }
    for id, u in pairs(units) do
        local x, z = nil, nil
        if type(u) == "table" and type(u.position) == "table" then
            x, z = _get_xz(u.position)
        end
        if type(u) == "table" then
            snap.u[id] = { u, x, z, u.health, u.exhausted, u.owner }
        else
            snap.u[id] = { u }
        end
        snap.nu = snap.nu + 1
    end
    for id, h in pairs(husks or {}) do
        local x, z = nil, nil
        if type(h) == "table" and type(h.position) == "table" then
            x, z = _get_xz(h.position)
        end
        if type(h) == "table" then
            snap.h[id] = { h, x, z, h.active, h.guid }
        else
            snap.h[id] = { h }
        end
        snap.nh = snap.nh + 1
    end
    for i, t in ipairs(terrain or {}) do
        local x, z = nil, nil
        if type(t) == "table" and type(t.position) == "table" then
            x, z = _get_xz(t.position)
        end
        snap.t[i] = { t, x, z, type(t) == "table" and t.footprint or nil }
        snap.nt = i
    end
    return snap
end

---Does the board read as `snap` (Movement._board_snapshot) now? A NaN
---coordinate never reads the same (the memo then never trusts it).
---@return boolean
function Movement._board_same(snap)
    if type(snap) ~= "table" then
        return false
    end
    if State.units ~= snap.units or State.husks ~= snap.husks or State.terrain_pieces ~= snap.terrain then
        return false
    end
    local act = State.current_activation
    if act ~= snap.act then
        return false
    end
    if type(act) == "table" and (act.unit_id ~= snap.act_uid or act.ap ~= snap.act_ap) then
        return false
    end
    if State.round ~= snap.round or State.current_phase ~= snap.phase or State.active_player ~= snap.active then
        return false
    end
    if (EffectRegistry and EffectRegistry._effects) ~= snap.effects then
        return false
    end
    if (EffectRegistry and EffectRegistry._gen) ~= snap.effects_gen then
        return false
    end
    local n = 0
    for id, u in pairs(snap.units) do
        local r = snap.u[id]
        if not r or r[1] ~= u then
            return false
        end
        if type(u) == "table" then
            local x, z = nil, nil
            if type(u.position) == "table" then
                x, z = _get_xz(u.position)
            end
            if x ~= r[2] or z ~= r[3] or u.health ~= r[4] or u.exhausted ~= r[5] or u.owner ~= r[6] then
                return false
            end
        end
        n = n + 1
    end
    if n ~= snap.nu then
        return false
    end
    n = 0
    for id, h in pairs(snap.husks or {}) do
        local r = snap.h[id]
        if not r or r[1] ~= h then
            return false
        end
        if type(h) == "table" then
            local x, z = nil, nil
            if type(h.position) == "table" then
                x, z = _get_xz(h.position)
            end
            if x ~= r[2] or z ~= r[3] or h.active ~= r[4] or h.guid ~= r[5] then
                return false
            end
        end
        n = n + 1
    end
    if n ~= snap.nh then
        return false
    end
    n = 0
    for i, t in ipairs(snap.terrain or {}) do
        local r = snap.t[i]
        if not r or r[1] ~= t then
            return false
        end
        local x, z = nil, nil
        if type(t) == "table" and type(t.position) == "table" then
            x, z = _get_xz(t.position)
        end
        if x ~= r[2] or z ~= r[3] or (type(t) == "table" and t.footprint or nil) ~= r[4] then
            return false
        end
        n = i
    end
    return n == snap.nt
end

---S101b fix round: the TTS frame the memo was opened in -- `Time.time`,
---which Unity holds fixed for a whole frame -- or nil where there is no
---clock (headless). Never throws.
---@return number|nil
function Movement._query_frame()
    local clock = Time
    if type(clock) ~= "table" and type(clock) ~= "userdata" then
        return nil
    end
    local t = clock.time
    if type(t) == "number" then
        return t
    end
    return nil
end

---Open a memo when none is open and the switch is on. Exact because, inside
---the one synchronous call that holds it, nothing writes what the two
---memoised questions read (units, husks, terrain, effects, the activation)
---EXCEPT Engagement.update (Phases._charge_landing refreshes the engaged
---pairs, and validate_charge and engagement-conditioned stat handlers read
---them): every read of the memo first compares the pairs' content with the
---snapshot its answers were computed under, and drops every answer when it
---differs.
---S101b fix round: a memo left open (a CLR exception in TTS aborts the
---script call past every pcall, so the opener's close never runs) is
---harmless by construction: every read ALSO compares the board
---(Movement._board_snapshot: positions, health, exhausted, owner, the
---activation and its AP, the tables themselves) and drops every answer when
---it differs, and a memo read in another TTS frame than the one it was
---opened in (Movement._query_frame) is closed on the spot.
---@return boolean opened true when THIS call opened it (it must close it)
function Movement.query_memo_open()
    if not Movement.QUERY_MEMO or Movement._query_memo ~= nil then
        return false
    end
    Movement._query_memo = {
        vc = {},
        vat = {},
        pairs = Movement._pairs_snapshot(),
        board = Movement._board_snapshot(),
        frame = Movement._query_frame(),
        hits = 0,
    }
    return true
end

function Movement.query_memo_close()
    Movement._query_memo = nil
end

---The open memo, its answers dropped first if the engaged pairs or the
---board changed since they were computed; nil when none is open, the switch
---is off, or the memo is from another TTS frame (then it is closed).
---@return table|nil
function Movement._query_memo_live()
    local memo = Movement._query_memo
    if memo == nil or not Movement.QUERY_MEMO then
        return nil
    end
    if memo.frame ~= Movement._query_frame() then
        Movement._query_memo = nil
        return nil
    end
    if not Movement._pairs_same(memo.pairs) or not Movement._board_same(memo.board) then
        memo.vc, memo.vat = {}, {}
        memo.path = nil -- S182: the shared path answers (Movement._path_share) go too
        memo.dodge = nil -- S247: the charge dodge answers go too
        memo.pairs = Movement._pairs_snapshot()
        memo.board = Movement._board_snapshot()
        memo.flushes = (memo.flushes or 0) + 1
    end
    return memo
end

---S193 (item 4.2): a LoS blocker record as a player reads it. A unit is its
---card name, a husk is "a husk", a terrain piece is its card name ("terrain"
---when it has none). nil for no record.
---@param blocker table|nil {kind="unit"|"husk", name} or a State.terrain_pieces entry
---@return string|nil
function Movement.blocker_name(blocker)
    if type(blocker) ~= "table" then
        return nil
    end
    if blocker.kind == "husk" then
        return "a husk"
    end
    if blocker.kind == "unit" then
        return tostring(blocker.name or blocker.id or "a unit")
    end
    local name = blocker.card_name
    if type(name) == "string" and name ~= "" then
        return name
    end
    return "terrain"
end

---S193 (item 4.2): the player-facing text of a charge refusal. A line-of-sight
---refusal names its first blocker -- "no line of sight to target (blocked by
---X)" -- and every other refusal is its `reason` untouched. The `reason` field
---itself never changes (agent_view and specs match on it).
---@param check table|nil a Movement.validate_charge result
---@return string|nil
function Movement.charge_refusal_text(check)
    if type(check) ~= "table" then
        return nil
    end
    if check.reason and check.blocked_by then
        return tostring(check.reason) .. " (blocked by " .. tostring(check.blocked_by) .. ")"
    end
    return check.reason
end

---The charge gate itself (uncached); Movement.validate_charge is the door.
---@param unit_id string
---@param target_id string
---@return table {valid=bool, reason=string|nil, blocked_by=string|nil}
function Movement._validate_charge_raw(unit_id, target_id)
    local unit = State.units[unit_id]
    if not unit then
        return { valid = false, reason = "unit not found" }
    end

    local target = State.units[target_id]
    if not target then
        return { valid = false, reason = "target not found" }
    end

    -- S52 fix round: a charge's step 5 is a melee attack (§6.4), and §5 says a
    -- unit cannot declare an action that uses a stat it lacks. A null-stat or
    -- Ranged Only unit is refused here, before _action_charge_execute spends
    -- AP -- and can_charge_any (the Frenzied "if able" test) inherits it.
    -- Guarded at call time: combat.lua may load after movement.lua.
    if Combat and Combat.melee_eligibility then
        local eligible = Combat.melee_eligibility(unit_id)
        if not eligible.valid then
            return { valid = false, reason = "cannot charge: " .. tostring(eligible.reason) }
        end
    end

    local base_spd = unit.stats and unit.stats.spd
    if base_spd == nil or base_spd == "-" then
        return { valid = false, reason = "null speed stat" }
    end
    local spd = Combat and Combat.effective_stat(unit_id, "spd") or base_spd

    -- Distance check, rim-to-rim. S128 (owner call 2026-11-15, by the July
    -- 2026 rulebook p22 CHARGE step 2: "The player checks if the chosen unit
    -- has any unimpeded paths to enemies not engaged to it, in LoS of it, and
    -- is able to get in melee reach with 2x [SPD]." and step 4: "The chosen
    -- unit must move up to 2x [SPD] along an unimpeded path to become in reach
    -- of performing a melee attack against the target of the charge."): the
    -- charger moves at most 2x SPD and must END within its melee reach
    -- (Combat.melee_reach), so the target's rim may be up to 2x SPD + melee
    -- reach away. Before S128 the limit was a rim distance of 2x SPD.
    local reach = (Combat and Combat.melee_reach and Combat.melee_reach(unit_id)) or Config.MELEE_RANGE or 1
    local max_range = spd * Config.CHARGE_SPEED_MULTIPLIER + reach
    local dist
    if Bridge and Bridge.rim_distance_inches then
        dist = Bridge.rim_distance_inches(unit_id, target_id)
    else
        dist = Movement.to_inches(Movement.distance(unit.position, target.position))
    end
    if dist > max_range + 0.001 then
        return { valid = false, reason = "target out of charge range" }
    end

    -- Target must NOT already be engaged with charger. Judged BEFORE the LoS
    -- trace (S64 review): an engaged target is refused without paying for the
    -- rim samples a blocked centre line now costs.
    if Engagement and Engagement.is_engaged_with then
        if Engagement.is_engaged_with(unit_id, target_id) then
            return { valid = false, reason = "already engaged with target" }
        end
    end

    -- LoS check from charger to target at declaration -- to ANY point of the
    -- target's base (S64, G32): a target peeking past a corner can be charged.
    -- S65 (CA-14, G33): units and husks screen LoS now, so a Pinpoint charger
    -- ("trace line of sight through other units" -- every LoS trace, not the
    -- shot alone) carries the same opts the ranged validator passes; whether
    -- it can WALK past the screen is the path's question (has_clear_charge_path).
    -- S203: a covering Spotter ("ignore other units when ... tracing LoS to
    -- perform charges") gives the same opts (Movement.los_opts_for).
    local exclude = { unit.guid, target.guid }
    local los_opts = Movement.los_opts_for(unit_id, target_id)
    local los =
        Movement.has_los_to_base(unit.position, target.position, Movement.base_radius_of(target), exclude, los_opts)
    if not los.clear then
        -- S193 (online test, item 4.2): `reason` stays the exact text every
        -- reader matches on; the first blocker of the centre line rides beside
        -- it, and Movement.charge_refusal_text puts it in the player's line.
        local first = los.blockers and los.blockers[1]
        return {
            valid = false,
            reason = "no line of sight to target",
            blocked_by = Movement.blocker_name(first),
            -- S237 round 4: a terrain piece's guid, for the charge aid's outline.
            blocked_by_terrain = (type(first) == "table" and first.kind == nil and first.guid) or nil,
        }
    end

    -- S133: Obscuring blocks the charge's LoS too. July 2026 FAQ p18,
    -- DEATHSHROUD MIRE: "Q: Can a unit outside of this terrain charge an enemy
    -- on this terrain? A: Only if it can trace LoS." SKILL_DB "Obscuring":
    -- "Only units on this terrain can trace line of sight through it." The
    -- ranged validator's own term (Terrain.check_obscuring; a charger ON the
    -- piece is waived). Veilpiercer is NOT honoured here: its text is "While
    -- tracing line of sight during a ranged attack". S142 fix round (M1): the
    -- trace above's own arguments go along, so ONE line must be clear of the
    -- models, tall terrain and the mire together.
    if
        Terrain
        and Terrain.check_obscuring
        and Terrain.check_obscuring(unit_id, target_id, { exclude = exclude, opts = los_opts })
    then
        return { valid = false, reason = "obscured by terrain" }
    end

    return { valid = true }
end

---Validate a charge's LANDING POINT (S59 audit CA-20; S60 CA-19 + CA-16;
---S61 CA-1; S92 LoE). ONE predicate, six clauses, in this order:
---
---  0. the charger's BASE at `dest` is fully on the battlefield (S61, CA-1:
---     §9.1 makes the edge a tall obstacle -- for a flyer too);
---  1. the charger's BASE at `dest` does not overlap a tall/short region --
---     the clause validate_move and validate_shift have (§6.2 / §9.1: a
---     unit cannot occupy an obstacle). Judged first so a landing whose only
---     fault is the rim clipping a region keeps its specific reason (the
---     band in clause 2 would see the same clip at the end of the capsule);
---  2. the straight-line rule (Movement.has_clear_charge_path, charger and
---     target excluded): no other model's or husk's base crosses the
---     charger's rim-swept band, and no tall/short region crosses the swept
---     BASE (S60, CA-16: a capsule of the charger's radius, no longer the
---     centre line). A FLYER skips this clause entirely -- §15: it passes
---     over models, husks and obstacles alike. S246: when the straight lane is
---     blocked, a route round the obstacles that keeps the base on a traced
---     line passes instead (Movement.charge_dodge_route; the valid result then
---     carries `path` and `path_inches`); with none, the refusal is unchanged;
---  3. the charger's swept base does not cross its own TARGET's base, for
---     ANY charger (S60, owner's choice): a walker cannot pass through its
---     target (§6.2) and a flyer "cannot end charge behind the target by
---     flying over them" (§15 FAQ). Measured as the closest approach of the
---     target's centre to the segment against r_c + r_t, with
---     Config.PLACEMENT_AUTOCORRECT_TOLERANCE (0.5") of slack: §6.4 allows
---     "minor adjustments around obstacles", the executor nudges by that
---     same tolerance, and without it a base-touching landing BESIDE the
---     target (clip 0.03") was refused (S60 review, lenses A and B).
---     A landing through or past the target does not pass.
---  3b. (S128, owner call by RB p12 + Charge Example 2) the landing centre is
---     on a line traced from the charger's centre to a point of the target's
---     base (Movement.on_charge_trajectory): straight-in landings pass, a
---     flank landing beside the target does not (overrides S60's "flank
---     landings pass");
---  4. a FLYER's base at `dest` does not overlap any model or husk (it passes
---     over, it does not end on -- S60 review BLOCKER: without this a flyer
---     could land deep inside a bystander after a two-pass nudge). A walker
---     gets the same guarantee from clause 2's clamped endpoint.
---  5. (S92, owner ruling 1) line of effect from `dest` to ANY point of the
---     target's base, the charger's and target's standees excluded -- the
---     trace the charge's own melee attack makes. Last, so a landing that is
---     wrong for a placement reason keeps that reason. Every composer of
---     this predicate inherits it: the drag door, can_charge_any (Frenzied),
---     charge_landing_point (Sentinel / Unleash) and the bot.
---
---Pair it with Movement.validate_charge (the per-TARGET gate: eligibility,
---2xSPD rim range, LoS, not already engaged). A bot's legality oracle for a
---charge is BOTH calls; `can_charge_any` composes them for Frenzied -- and
---so Frenzied's "if able" answers false where the direct landing is illegal
---(a flanking landing might still be legal: the conservative side).
---Unit/husk overlap at the landing point is nudged by the executor's
---Bridge.clamp_to_no_overlap (TTS-only), and a small edge overhang pulled in
---by Movement.clamp_base_to_bounds (S61), BEFORE this predicate, so the
---final point is what is judged; the executor then re-measures melee reach
---and 2xSPD on that same point (S61 review) -- neither is a clause here.
---@param unit_id string The charger
---@param target_id string|nil The charge target (clause 3 applies to it; it is excluded from clause 2's sweep)
---@param dest table Proposed landing position {x,y,z} or {x=,y=,z=}
---@return table {valid=bool, reason=string|nil, blocker=string|nil}
function Movement.validate_charge_destination(unit_id, target_id, dest)
    local unit = State.units[unit_id]
    if not unit or not unit.position then
        return { valid = false, reason = "unit not found" }
    end
    if not dest or not Movement.finite_xz(dest) then
        return { valid = false, reason = "not a position" }
    end
    local charger_radius = Movement.base_radius_of(unit)
    local fly = Movement.is_flying(unit_id)
    -- Clause 0 (S61, CA-1): the base at the landing point fully on the
    -- battlefield -- the edge is a tall obstacle (§9.1), for flyers too.
    if not Movement.base_in_bounds(dest, charger_radius) then
        return { valid = false, reason = "destination off the battlefield" }
    end
    -- Clause 1: the base at the landing point vs tall / short regions.
    if Terrain and Terrain.circle_overlaps_region then
        local overlaps, entry = Terrain.circle_overlaps_region(dest, charger_radius, KIND_TALL_OR_SHORT)
        if overlaps then
            return {
                valid = false,
                reason = "destination overlaps obstacle " .. tostring(entry and entry.card_name or ""),
                blocker = entry and entry.guid or nil,
                terrain_blocker = entry and entry.guid or nil,
            }
        end
    end
    -- Clause 2: the swept path (walkers only; a flyer passes over). S203: a
    -- covering Spotter ("ignore other units when moving ... to perform
    -- charges") skips the UNITS only -- husks and regions still block.
    local exclude = { [unit_id] = true }
    if target_id then
        exclude[target_id] = true
    end
    local spotted = (not fly) and target_id ~= nil and Movement.spotter_covers(unit_id, target_id) or false
    local sweep_opts = { fly = fly, ignore_units = spotted }
    local clear, blocker, terrain_guid =
        Movement.has_clear_charge_path(unit.position, dest, charger_radius, exclude, sweep_opts)
    local target = target_id and State.units[target_id]
    if not clear then
        -- The executor's historical wording, kept so the printed line is
        -- byte-identical to what players have read since 2H.
        local reason = "could not draw straight line to the point you chose"
        if blocker then
            reason = reason .. " (blocked by " .. tostring(blocker) .. ")"
        end
        -- S237: `path_blocked` marks the swept-lane clause (the charge aid
        -- outlines a blocking unit / husk only for this one).
        -- Round 4: `terrain_blocker` is the blocking piece's guid (the outline).
        local refusal = {
            valid = false,
            reason = reason,
            blocker = blocker,
            path_blocked = true,
            terrain_blocker = terrain_guid,
        }
        -- S246 (RB p12, Charge: "The charging unit can slightly adjust its
        -- movement along the way to avoid obstacles as long as the unit's base
        -- does not leave the traced LoS trajectory"): the straight lane is
        -- blocked, so look for a route round the blocker whose base keeps
        -- touching a traced line (Movement.charge_dodge_route). Only when the
        -- landing's own clauses (3b, 4, 5) already pass; anything else keeps
        -- the straight refusal above, unchanged.
        if Movement.CHARGE_DODGE and target and target.position then
            if
                Movement._charge_landing_tail(unit_id, unit, target_id, target, dest, charger_radius, fly, spotted)
                == nil
            then
                -- S247: the search is the costliest question here inside Tabletop
                -- Simulator (measured on v20.0.6: 101 ms a search on average, 395 ms
                -- at the worst, about 600 a bot game), and a bot asks the same one
                -- again and again within one decision. Its answer is kept in the
                -- open query memo, which drops every answer when the board changes.
                local memo = Movement._query_memo_live()
                local key = nil
                if memo and type(unit_id) == "string" and type(target_id) == "string" then
                    local dx, dz = _get_xz(dest)
                    key = table.concat({
                        unit_id,
                        target_id,
                        tostring(dx),
                        tostring(dz),
                        tostring(charger_radius),
                        tostring(fly),
                        tostring(spotted),
                    }, "|")
                    if memo.dodge == nil then
                        memo.dodge = {}
                    end
                    local hit = memo.dodge[key]
                    if hit ~= nil then
                        memo.hits = memo.hits + 1
                        if hit == false then
                            return refusal
                        end
                        return {
                            valid = true,
                            path = Movement._copy_path(hit.path),
                            path_inches = hit.len,
                            trace = hit.trace and Movement._copy_path(hit.trace) or nil,
                        }
                    end
                end
                local path, len, line =
                    Movement.charge_dodge_route(unit_id, target_id, dest, charger_radius, exclude, sweep_opts)
                if key then
                    memo.dodge[key] = path
                            and {
                                path = Movement._copy_path(path),
                                len = len,
                                trace = line and Movement._copy_path(line),
                            }
                        or false
                end
                if path then
                    -- S248: `trace` is the traced line of sight the route keeps to (the
                    -- charge's glide shows it: Bridge.charge_flash)
                    return { valid = true, path = path, path_inches = len, trace = line }
                end
            end
        end
        return refusal
    end
    -- Clause 3: never through or past the target, for any charger.
    if target and target.position then
        local approach = Movement.segment_point_distance_inches(unit.position, dest, target.position)
        local tol = (Config and Config.PLACEMENT_AUTOCORRECT_TOLERANCE) or 0.5
        if approach < charger_radius + Movement.base_radius_of(target) - tol - 0.001 then
            return {
                valid = false,
                reason = "cannot end a charge through or behind the target (the straight line crosses " .. tostring(
                    target_id
                ) .. ")",
                blocker = target_id,
            }
        end
    end
    local refusal, trace =
        Movement._charge_landing_tail(unit_id, unit, target_id, target, dest, charger_radius, fly, spotted)
    if refusal then
        return refusal
    end
    -- S248: `trace` only for a landing off every ray through its centre (an
    -- adjusted charge): the traced line its base stays on.
    return { valid = true, trace = trace }
end

---S247: a copy of a route (a list of {x, y, z} points), so a memoised route
---and the one a caller walks are never the same tables.
---@param path table
---@return table
function Movement._copy_path(path)
    local out = {}
    for i, pt in ipairs(path) do
        local c = {}
        for k, v in pairs(pt) do
            c[k] = v
        end
        out[i] = c
    end
    return out
end

---S246: clauses 3b, 4 and 5 of Movement.validate_charge_destination, judged
---at the landing alone (no route enters them): the refusal table, or nil when
---all three pass. Shared by the straight lane and the dodge route, so a dodge
---is only searched for a landing these already accept.
---@param unit_id string
---@param unit table
---@param target_id string|nil
---@param target table|nil
---@param dest table
---@param charger_radius number inches
---@param fly boolean
---@param spotted boolean
---@return table|nil refusal
function Movement._charge_landing_tail(unit_id, unit, target_id, target, dest, charger_radius, fly, spotted)
    local trace = nil
    if target and target.position then
        -- Clause 3b (S128, owner call 2026-11-15, RB p12 and its Charge
        -- Example 2): the landing stays on the traced LoS trajectory -- no
        -- flanking landing. Movement.on_charge_trajectory.
        local on_line, line =
            Movement.charge_base_on_traced_line(unit_id, unit, target_id, target, dest, charger_radius)
        trace = line
        if not on_line then
            return {
                valid = false,
                reason = "the landing leaves the traced line of sight to "
                    .. tostring(target.card_name or target_id)
                    .. " (a charge cannot flank)",
                blocker = target_id,
                off_trajectory = true,
            }
        end
    end
    -- Clause 4: a flyer does not END on a model or husk. S203: nor does a
    -- Spotter charger, whose clause 2 no longer sweeps the units (the target is
    -- left to clause 3's tolerance, as for any walker).
    if fly or spotted then
        local skip = { [unit_id] = true }
        if spotted and target_id then
            skip[target_id] = true
        end
        local blocked, id = Movement.position_blocked_by_model(dest, charger_radius, skip)
        if blocked then
            return { valid = false, reason = "destination overlaps " .. tostring(id), blocker = id }
        end
    end
    -- Clause 5 (S92, owner ruling 1): line of effect from the landing to ANY
    -- point of the target's base -- the trace the charge's melee attack makes
    -- (Combat.validate_attack_geometry: the two standees excluded, the
    -- target's own radius). Without it a landing behind a thin tall wall
    -- validated, spent 2 AP and then failed "Charge attack failed: no line
    -- of effect". LAST, so a landing wrong for a placement reason keeps it.
    if target and target.position then
        local loe = Movement.has_loe_to_base(dest, target.position, Movement.base_radius_of(target), {
            unit.guid,
            target.guid,
        })
        if not loe.clear then
            return {
                valid = false,
                reason = "no line of effect to " .. tostring(target.card_name or target_id) .. " from the landing",
                blocker = target_id,
                no_loe = true,
            }
        end
    end
    return nil, trace
end

-- =========================================================
-- S246: the charge's dodge round an obstacle (RB p12)
-- =========================================================

---S246: switch for the dodge search (false = the straight lane only, as before).
Movement.CHARGE_DODGE = true
---S246: the points P of the target's base a traced line may end at, as
---fractions of the target's radius across it (perpendicular to the line from
---the charger's centre to the target's centre).
Movement.CHARGE_DODGE_POINTS = { 0, 0.5, -0.5, 0.95, -0.95 }
---S246: the corridor grid. Columns every CHARGE_DODGE_STEP inches along the
---traced line; in each, nodes at these fractions of the lateral room (the
---charger's base radius less CHARGE_TRAJECTORY_SLACK) either side of it.
Movement.CHARGE_DODGE_STEP = 0.5
Movement.CHARGE_DODGE_LATERALS = { 0, -0.5, 0.5, -1, 1 }
---S246: a forward edge joins a node to the nodes of the next
---CHARGE_DODGE_REACH columns (1 or 2: a leg 0.5" or 1" along).
Movement.CHARGE_DODGE_REACH = 2
---S246: a safety stop on the edge checks of ONE search (never reached on the
---boards measured in s246_charge_dodge_spec B; past it the straight refusal stands).
Movement.CHARGE_DODGE_SWEEP_CAP = 4000
---S246: what the last search did ({ sweeps, nodes, lines, los, capped }), for specs and probes.
Movement._charge_dodge_last = nil

---S246: a charge ROUTE round obstacles, or nil. July 2026 rulebook p12,
---Charge: "the charging unit must have LoS to any point of the target's base.
---The charging unit can slightly adjust its movement along the way to avoid
---obstacles as long as the unit's base does not leave the traced LoS
---trajectory. If the charging unit's base is unable to reach the target
---without leaving the traced LoS, then the unit cannot make a charge against
---that enemy." Charge Example 1: "Maneuver her unit around the Prowler,
---making sure that Sigrith's base is still inside the traced LoS trajectory."
---
---A route is a polyline from the charger's centre O through any number of
---waypoints to the landing `dest`. It is legal when, for ONE traced line --
---the segment from O to a point P of the target's base with line of sight
---clear along that exact line (Movement.has_los with the declaration's
---exclusions and opts, Movement.los_opts_for, and no Obscuring piece across
---it) --
---  * every vertex is within the charger's base radius
---    (+ CHARGE_TRAJECTORY_SLACK) of that segment: the base touches the traced
---    line all the way (the corridor is convex, so the vertices suffice);
---  * every waypoint's base is on the battlefield and on no model, husk or
---    tall / short region (for a Spotter charger: husks and regions only);
---  * every leg's swept base is clear (Movement.has_clear_charge_path with the
---    caller's exclusions and opts) and no leg passes through the target
---    (clause 3 of Movement.validate_charge_destination, per leg);
---  * the route is at most 2 x SPD long.
---
---The search, per traced line (CHARGE_DODGE_POINTS, 5; a line whose LoS is
---blocked, or that `dest` is not within the corridor of, is skipped): a grid
---in the corridor (columns every CHARGE_DODGE_STEP inches along the line,
---CHARGE_DODGE_LATERALS nodes across), nodes that fail the waypoint test
---dropped; edges only FORWARD, to the next CHARGE_DODGE_REACH columns; the
---shortest route by length over that DAG (each node takes its cheapest
---predecessor whose edge is clear, edges checked cheapest first, so most are
---never checked); nodes that cannot reach `dest` within 2 x SPD pruned; a line
---stops early when CHARGE_DODGE_REACH consecutive columns have no reached
---node (the corridor is closed). The route found is then string-pulled (each
---waypoint skipped while the leg past it stays clear). The shortest route over
---all lines wins. The model sweeps are hoisted: the models' positions and radii
---are read once per search (the same per-model test as has_clear_charge_path,
---used only while that function is the stock one; a replaced one is called).
---Bound: at most 5 lines x (C columns x 5 nodes x 2 x 5 predecessors + the
---string pull) edge checks, C = 2 x SPD / 0.5; measured in the spec.
---@param unit_id string the charger
---@param target_id string the charge target
---@param dest table the landing
---@param charger_radius number inches
---@param exclude table<string,boolean> the sweep's exclusions (charger, target)
---@param sweep_opts table|nil has_clear_charge_path's opts (Spotter's ignore_units)
---@return table|nil path { O, waypoints..., dest } as {x, y, z}
---@return number|nil length inches
---@return table|nil line S248: the traced line the route keeps to, { O, P }
function Movement.charge_dodge_route(unit_id, target_id, dest, charger_radius, exclude, sweep_opts)
    local stats = { sweeps = 0, nodes = 0, lines = 0, los = 0, capped = false }
    Movement._charge_dodge_last = stats
    local unit, target = State.units[unit_id], State.units[target_id]
    if not (unit and unit.position and target and target.position) then
        return nil
    end
    local ox, oy, oz = Movement.xyz(unit.position)
    local dx, _, dz = Movement.xyz(dest)
    local tx, ty, tz = Movement.xyz(target.position)
    if not (ox and oz and dx and dz and tx and tz) then
        return nil
    end
    oy = (type(oy) == "number") and oy or 1
    ty = (type(ty) == "number") and ty or oy
    local ax, az = tx - ox, tz - oz
    local alen = math.sqrt(ax * ax + az * az)
    if alen < 1e-6 then
        return nil
    end
    local nx, nz = -az / alen, ax / alen
    local spd = (Combat and Combat.effective_stat and Combat.effective_stat(unit_id, "spd"))
        or (unit.stats and unit.stats.spd)
    if type(spd) ~= "number" then
        return nil
    end
    local max_run = spd * (Config.CHARGE_SPEED_MULTIPLIER or 2)
    local scale = Config.SCALE_FACTOR
    local rt_in = Movement.base_radius_of(target)
    local rt = Movement.to_tts(rt_in)
    local slack = Movement.CHARGE_TRAJECTORY_SLACK or 0.01
    local tol = (Config and Config.PLACEMENT_AUTOCORRECT_TOLERANCE) or 0.5
    local target_min = charger_radius + rt_in - tol - 0.001
    local ignore_units = sweep_opts and sweep_opts.ignore_units or false
    local origin = { ox, oy, oz }
    local d3 = { dx, oy, dz }

    -- The models, read ONCE: has_clear_charge_path's set (not excluded, with a
    -- position; units skipped for a Spotter) and its threshold r_c + r - 0.001.
    local mx, mz, thr, nm = {}, {}, {}, 0
    if not ignore_units then
        for uid, u in pairs(State.units) do
            if not exclude[uid] and u.position then
                nm = nm + 1
                mx[nm], mz[nm] = Movement.xz(u.position)
                thr[nm] = charger_radius + Movement.base_radius_of(u) - 0.001
            end
        end
    end
    for hid, h in pairs(State.husks or {}) do
        if not exclude[hid] and h.position then
            nm = nm + 1
            mx[nm], mz[nm] = Movement.xz(h.position)
            local hr = (h.guid and h.guid ~= "") and Movement.base_radius_of(h)
                or ((Placement and Placement.HUSK_BASE_RADIUS) or 0.4)
            thr[nm] = charger_radius + hr - 0.001
        end
    end
    local hoist = Movement._stock_search
        and Movement.has_clear_charge_path == Movement._stock_search.has_clear_charge_path
    local band = Terrain and Terrain.band_blocked_by_region
    local overlaps = Terrain and Terrain.circle_overlaps_region

    -- One leg: never through the target (clause 3), then the swept base.
    local function edge_ok(a, b)
        -- clause 3: Movement.segment_point_distance_inches, inline
        do
            local sx, sz = b[1] - a[1], b[3] - a[3]
            local ls = sx * sx + sz * sz
            local u = 0
            if ls > 0 then
                u = ((tx - a[1]) * sx + (tz - a[3]) * sz) / ls
                u = (u < 0) and 0 or ((u > 1) and 1 or u)
            end
            local cx, cz = tx - (a[1] + u * sx), tz - (a[3] + u * sz)
            if math.sqrt(cx * cx + cz * cz) / scale < target_min then
                return false
            end
        end
        if stats.sweeps >= Movement.CHARGE_DODGE_SWEEP_CAP then
            stats.capped = true
            return false
        end
        stats.sweeps = stats.sweeps + 1
        if not hoist then
            return (Movement.has_clear_charge_path(a, b, charger_radius, exclude, sweep_opts)) and true or false
        end
        local x0, z0, x1, z1 = a[1], a[3], b[1], b[3]
        local ex, ez = x1 - x0, z1 - z0
        local len_sq = ex * ex + ez * ez
        if len_sq < 0.001 then
            return true
        end
        for i = 1, nm do
            local t = ((mx[i] - x0) * ex + (mz[i] - z0) * ez) / len_sq
            if t > 0 then
                if t > 1 then
                    t = 1
                end
                local ddx, ddz = mx[i] - (x0 + t * ex), mz[i] - (z0 + t * ez)
                if math.sqrt(ddx * ddx + ddz * ddz) / scale < thr[i] then
                    return false
                end
            end
        end
        if band then
            local blocked, entry = band({ x0, 0, z0 }, { x1, 0, z1 }, charger_radius, KIND_TALL_OR_SHORT)
            if blocked and entry then
                return false
            end
        end
        return true
    end

    -- A waypoint: the base on the battlefield, on no region, on no model.
    local regions = State.terrain_pieces and #State.terrain_pieces > 0
    local function node_ok(p)
        for i = 1, nm do
            local ddx, ddz = mx[i] - p[1], mz[i] - p[3]
            if math.sqrt(ddx * ddx + ddz * ddz) / scale < thr[i] then
                return false
            end
        end
        if not Movement.base_in_bounds(p, charger_radius) then
            return false
        end
        if regions and overlaps and overlaps(p, charger_radius, KIND_TALL_OR_SHORT) then
            return false
        end
        return true
    end

    local function dist_in(a, b)
        local ex, ez = b[1] - a[1], b[3] - a[3]
        return math.sqrt(ex * ex + ez * ez) / scale
    end

    local los_ex = { unit.guid, target.guid }
    local los_opts = Movement.los_opts_for and Movement.los_opts_for(unit_id, target_id) or nil
    local function sight(p)
        stats.los = stats.los + 1
        local los = Movement.has_los(origin, p, los_ex, los_opts)
        if not (los and los.clear) then
            return false
        end
        if Terrain and Terrain.obscuring_blocks_point and Terrain.obscuring_blocks_point(origin, p, charger_radius) then
            return false
        end
        return true
    end

    local step = Movement.to_tts(Movement.CHARGE_DODGE_STEP)
    local room = Movement.to_tts(math.max(0, charger_radius - slack))
    local reach = Movement.CHARGE_DODGE_REACH
    local cu, ce = {}, {}
    local best, best_len, best_line = nil, nil, nil

    for _, f in ipairs(Movement.CHARGE_DODGE_POINTS) do
        if stats.capped then
            break
        end
        local p = { tx + nx * f * rt, ty, tz + nz * f * rt }
        local ux, uz = p[1] - ox, p[3] - oz
        local ulen = math.sqrt(ux * ux + uz * uz)
        if
            ulen > 1e-6
            and Movement.segment_point_distance_inches(origin, p, d3) <= charger_radius + slack
            and sight(p)
        then
            stats.lines = stats.lines + 1
            ux, uz = ux / ulen, uz / ulen
            local mxx, mzz = -uz, ux
            local d_along = (dx - ox) * ux + (dz - oz) * uz
            -- a route no shorter than the best one found on an earlier line is pruned
            local bound = math.min(max_run + 0.001, best_len or math.huge)
            -- columns: cols[0] = { O }, cols[1..C] the grid, cols[C + 1] = { D };
            -- a grid column's nodes are judged only when the search reaches it
            local ncol = 0
            while ncol * step + step < d_along - 1e-6 do
                ncol = ncol + 1
            end
            local cols = { [0] = { { pt = origin, dist = 0 } } }
            local dnode = { pt = d3, dist = nil }
            cols[ncol + 1] = { dnode }
            local closed = false
            for j = 1, ncol + 1 do
                -- the corridor is closed when `reach` columns in a row reached nothing
                local any_before = false
                for i = math.max(0, j - reach), j - 1 do
                    for _, u in ipairs(cols[i]) do
                        if u.dist then
                            any_before = true
                        end
                    end
                end
                if not any_before then
                    closed = true
                    break
                end
                if j <= ncol then
                    local t = j * step
                    local col = {}
                    for _, lf in ipairs(Movement.CHARGE_DODGE_LATERALS) do
                        local q = { ox + ux * t + mxx * lf * room, oy, oz + uz * t + mzz * lf * room }
                        -- in the corridor: within the radius of the segment O -> P (along
                        -- t <= |OP| the distance is the lateral offset, else to P itself)
                        local inside = true
                        if t > ulen then
                            local ex, ez = q[1] - p[1], q[3] - p[3]
                            inside = math.sqrt(ex * ex + ez * ez) / scale <= charger_radius + slack
                        end
                        if inside and node_ok(q) then
                            stats.nodes = stats.nodes + 1
                            col[#col + 1] = { pt = q, dist = nil }
                        end
                    end
                    cols[j] = col
                end
                for _, v in ipairs(cols[j]) do
                    local to_d = (j <= ncol) and dist_in(v.pt, d3) or 0
                    -- the predecessors, cheapest total first (insertion into
                    -- two reused arrays: at most reach x 5 of them)
                    local nc = 0
                    for i = math.max(0, j - reach), j - 1 do
                        if not (i == 0 and j == ncol + 1) then
                            for _, u in ipairs(cols[i]) do
                                if u.dist then
                                    local est = u.dist + dist_in(u.pt, v.pt)
                                    if est + to_d <= bound then
                                        local k = nc
                                        while k > 0 and ce[k] > est do
                                            ce[k + 1], cu[k + 1] = ce[k], cu[k]
                                            k = k - 1
                                        end
                                        ce[k + 1], cu[k + 1] = est, u
                                        nc = nc + 1
                                    end
                                end
                            end
                        end
                    end
                    for k = 1, nc do
                        if edge_ok(cu[k].pt, v.pt) then
                            v.dist, v.prev = ce[k], cu[k]
                            break
                        end
                        if stats.capped then
                            break
                        end
                    end
                end
            end
            if not closed and dnode.dist and (best_len == nil or dnode.dist < best_len) then
                -- the route, then string-pulled
                local rev, n = {}, dnode
                while n do
                    rev[#rev + 1] = n.pt
                    n = n.prev
                end
                local pts = {}
                for i = #rev, 1, -1 do
                    pts[#pts + 1] = rev[i]
                end
                local out = { pts[1] }
                local i = 1
                while i < #pts do
                    local nxt = i + 1
                    for j = #pts, i + 2, -1 do
                        if not (i == 1 and j == #pts) and edge_ok(pts[i], pts[j]) then
                            nxt = j
                            break
                        end
                    end
                    out[#out + 1] = pts[nxt]
                    i = nxt
                end
                local len = 0
                for k = 1, #out - 1 do
                    len = len + dist_in(out[k], out[k + 1])
                end
                if len <= max_run + 0.001 then
                    best, best_len = out, len
                    best_line = { { ox, oy, oz }, { p[1], p[2], p[3] } }
                end
            end
        end
    end
    if best then
        return best, best_len, best_line
    end
    return nil
end

---S246: the route a charge of `unit_id` on `target_id` landing at `dest` takes
----- the dodge route Movement.validate_charge_destination accepted -- or nil
---when it goes straight (or is refused). For the readers that price the run
---(Hazardous terrain) and draw it.
---@param unit_id string
---@param target_id string
---@param dest table
---@return table|nil path { O, waypoints..., dest }
function Movement.charge_route(unit_id, target_id, dest)
    if type(dest) ~= "table" or not State.units[unit_id] then
        return nil
    end
    local ok, res = pcall(Movement.validate_charge_destination, unit_id, target_id, dest)
    if ok and type(res) == "table" and res.valid and type(res.path) == "table" then
        return res.path
    end
    return nil
end

---S128 (owner call 2026-11-15): may a charge from `origin` end at `dest`
---without its base leaving the traced line-of-sight trajectory to `target`?
---
---July 2026 rulebook p12, Charge: "the charging unit must have LoS to any
---point of the target's base. The charging unit can slightly adjust its
---movement along the way to avoid obstacles as long as the unit's base does
---not leave the traced LoS trajectory. If the charging unit's base is unable to
---reach the target without leaving the traced LoS, then the unit cannot make a
---charge against that enemy." Charge Example 1: "1. Trace LoS from Sigrith's
---center to any point on the Deadeye Archer's base. 2. Maneuver her unit around
---the Prowler, making sure that Sigrith's base is still inside the traced LoS
---trajectory." Charge Example 2: "the Mauler needs to get to its final position
---without having its base leave the LoS trajectory. ... while the Mauler can
---make it to the side of the Shieldmage, it cannot be positioned out of the
---traced LoS trajectory for the charge, even if it still finishes in reach of
---the destination point."
---
---THE PREDICATE (the smallest literal version; the text gives the trajectory
---no width beyond the charger's own base): the landing CENTRE lies on a line
---traced from the charger's centre to some point of the target's base -- i.e.
---the ray from `origin` through `dest` meets the target's base disc (closest
---approach of the target's centre to the ray <= the target's radius, in front
---of the origin) and `dest` is no farther along it than the far side of that
---disc. A base centred on that line is inside the base-wide trajectory; a base
---off it to the side (a flank) is not. Clause 2 (the swept base clear of
---models, husks and obstacles) is the "unimpeded path" along it. A landing at
---the origin (no move) is on it. Slack: CHARGE_TRAJECTORY_SLACK (0.01") only,
---for float noise -- the "slight adjustment" around obstacles is the swept
---base's own width, which the text does not widen. Applies to flyers too (the
---text has no exception).
---@param origin table the charger's position
---@param dest table the landing point
---@param target table the target's State.units record
---@return boolean
function Movement.on_charge_trajectory(origin, dest, target)
    local ox, oz = Movement.xz(origin)
    local dx, dz = Movement.xz(dest)
    local tx, tz = Movement.xz(target and target.position)
    if not (ox and oz and dx and dz and tx and tz) then
        return true
    end
    local vx, vz = dx - ox, dz - oz
    local len = math.sqrt(vx * vx + vz * vz)
    if Movement.to_inches(len) < 0.01 then
        return true
    end
    local ux, uz = vx / len, vz / len
    local wx, wz = tx - ox, tz - oz
    local along = wx * ux + wz * uz
    if along <= 0 then
        return false
    end
    local perp = math.abs(wx * uz - wz * ux)
    local rt = Movement.to_tts(Movement.base_radius_of(target))
    local slack = Movement.to_tts(Movement.CHARGE_TRAJECTORY_SLACK)
    if perp > rt + slack then
        return false
    end
    local half = math.sqrt(math.max(0, rt * rt - math.min(perp, rt) ^ 2))
    return len <= along + half + slack
end

---S248 (owner call 2026-12-15: "on par with the rulebook ... checking if the
---base stays on LoS line"): does the charger's BASE at the landing `dest`
---still touch a traced line of sight? July 2026 rulebook p12, Charge: "the
---charging unit must have LoS to any point of the target's base. The charging
---unit can slightly adjust its movement along the way to avoid obstacles as
---long as the unit's base does not leave the traced LoS trajectory." Example 1:
---"making sure that Sigrith's base is still inside the traced LoS trajectory."
---Example 2: the Mauler "cannot be positioned out of the traced LoS
---trajectory".
---
---The text speaks of the BASE, never of the centre. A traced line is a segment
---from the charger's centre O to a point P of the target's base with line of
---sight clear along it (the declaration's exclusions and opts, no Obscuring
---piece across it: the same test as Movement.charge_dodge_route's lines). The
---landing is on the trajectory when its centre is within the charger's base
---radius (+ CHARGE_TRAJECTORY_SLACK) of one such segment: the same corridor a
---dodge route's waypoints are held to, so the route and its landing are judged
---by one rule. A landing whose base is clear of every traced line (a flank,
---Example 2) is refused.
---
---This replaces S128's narrower test at the landing (the landing CENTRE on a
---line: Movement.on_charge_trajectory), which refused landings the text
---allows. Measured in the owner's game of 2026-12-15 (Nar'Tak on Mad Jonru, an
---Abyssal Hybrid 0.37" in front of the target): the landings 35 to 60 degrees
---round were 0.22" to 0.74" off the nearest clear line with a 0.886" base, and
---all refused.
---
---The lines tried: the ray through `dest` when it meets the target's base (the
---S128 case), the two tangent lines, and CHARGE_DODGE_POINTS' lines. Each only
---when `dest` is within the radius of it, nearest first; the first with clear
---line of sight answers.
---@param unit_id string
---@param unit table
---@param target_id string
---@param target table
---@param dest table
---S250 fix round: `geo_only` answers from the geometry alone -- true when
---the centre is on a ray or within reach of one of the lines tried, without
---tracing line of sight (Movement.charge_ring_open's cheap pre-check: false
---there means false here for certain).
---@param charger_radius number inches
---@param geo_only boolean|nil
---@return boolean
---@return table|nil line { O, P }: the traced line, only when the centre is off every ray (an adjusted landing)
function Movement.charge_base_on_traced_line(unit_id, unit, target_id, target, dest, charger_radius, geo_only)
    -- The landing's centre on a traced ray (S128's test) is the common case and
    -- stays as cheap as it was: no line of sight is traced for it here. Its
    -- lane is swept by clause 2 (a clear swept base leaves no model on the
    -- ray), and a dodge route checks its own line's sight.
    if Movement.on_charge_trajectory(unit and unit.position, dest, target) then
        return true
    end
    local ox, oy, oz = Movement.xyz(unit and unit.position)
    local dx, _, dz = Movement.xyz(dest)
    local tx, ty, tz = Movement.xyz(target and target.position)
    if not (ox and oz and dx and dz and tx and tz) then
        return true
    end
    oy = (type(oy) == "number") and oy or 1
    ty = (type(ty) == "number") and ty or oy
    local origin, d3 = { ox, oy, oz }, { dx, oy, dz }
    local ax, az = tx - ox, tz - oz
    local alen = math.sqrt(ax * ax + az * az)
    if alen < 1e-6 then
        return true
    end
    local rt = Movement.to_tts(Movement.base_radius_of(target))
    local slack = Movement.CHARGE_TRAJECTORY_SLACK or 0.01
    local nx, nz = -az / alen, ax / alen
    local points = {}
    -- the ray O -> dest, where it meets the target's base (the nearest point of
    -- the base to that ray's line, when the ray passes within the radius)
    do
        local vx, vz = dx - ox, dz - oz
        local vlen = math.sqrt(vx * vx + vz * vz)
        if vlen < 1e-6 then
            return true -- no move (Movement.on_charge_trajectory answers it first)
        end
        local ux, uz = vx / vlen, vz / vlen
        local along = ax * ux + az * uz
        local perp = math.abs(ax * uz - az * ux)
        if along > 0 and perp <= rt then
            local half = math.sqrt(math.max(0, rt * rt - perp * perp))
            local far = along + half
            points[#points + 1] = { ox + ux * far, ty, oz + uz * far }
        end
    end
    -- the two tangent lines (the widest lines that still reach the base)
    if alen > rt then
        local tlen = math.sqrt(alen * alen - rt * rt)
        local ux, uz = ax / alen, az / alen
        local cosb, sinb = tlen / alen, rt / alen
        for _, sgn in ipairs({ 1, -1 }) do
            local wx = ux * cosb - sgn * uz * sinb
            local wz = uz * cosb + sgn * ux * sinb
            points[#points + 1] = { ox + wx * tlen, ty, oz + wz * tlen }
        end
    end
    for _, f in ipairs(Movement.CHARGE_DODGE_POINTS or {}) do
        points[#points + 1] = { tx + nx * f * rt, ty, tz + nz * f * rt }
    end
    local near = {}
    for _, p in ipairs(points) do
        local dist = Movement.segment_point_distance_inches(origin, p, d3)
        if dist <= charger_radius + slack then
            near[#near + 1] = { p = p, dist = dist }
        end
    end
    if #near == 0 then
        return false
    end
    if geo_only then
        return true
    end
    table.sort(near, function(a, b)
        return a.dist < b.dist
    end)
    local los_ex = { unit.guid, target.guid }
    local los_opts = Movement.los_opts_for and Movement.los_opts_for(unit_id, target_id) or nil
    for _, c in ipairs(near) do
        local los = Movement.has_los(origin, c.p, los_ex, los_opts)
        if los and los.clear then
            local obscured = Terrain
                and Terrain.obscuring_blocks_point
                and Terrain.obscuring_blocks_point(origin, c.p, charger_radius)
            if not obscured then
                return true, { origin, c.p }
            end
        end
    end
    return false
end

---S249 (owner: a refused charge must show there IS a line of sight, and that
---the base cannot follow it): one clear traced line from the charger's centre
---to the target's base, for the refusal's display. CHARGE_DODGE_POINTS' lines
---in their order; nil when none is clear. Never throws.
---@param unit_id string
---@param target_id string
---@return table|nil line { O, P }
function Movement.charge_clear_line(unit_id, target_id)
    local found = nil
    pcall(function()
        local unit, target = State.units[unit_id], State.units[target_id]
        local ox, oy, oz = Movement.xyz(unit and unit.position)
        local tx, ty, tz = Movement.xyz(target and target.position)
        if not (ox and oz and tx and tz) then
            return
        end
        oy = (type(oy) == "number") and oy or 1
        ty = (type(ty) == "number") and ty or oy
        local ax, az = tx - ox, tz - oz
        local alen = math.sqrt(ax * ax + az * az)
        if alen < 1e-6 then
            return
        end
        local rt = Movement.to_tts(Movement.base_radius_of(target))
        local rc = Movement.base_radius_of(unit)
        local nx, nz = -az / alen, ax / alen
        local origin = { ox, oy, oz }
        local los_ex = { unit.guid, target.guid }
        local los_opts = Movement.los_opts_for and Movement.los_opts_for(unit_id, target_id) or nil
        for _, f in ipairs(Movement.CHARGE_DODGE_POINTS or {}) do
            local p = { tx + nx * f * rt, ty, tz + nz * f * rt }
            local los = Movement.has_los(origin, p, los_ex, los_opts)
            if los and los.clear then
                local obscured = Terrain
                    and Terrain.obscuring_blocks_point
                    and Terrain.obscuring_blocks_point(origin, p, rc)
                if not obscured then
                    found = { origin, p }
                    return
                end
            end
        end
    end)
    return found
end

---S128: float slack (inches) of Movement.on_charge_trajectory.
Movement.CHARGE_TRAJECTORY_SLACK = 0.01

---Closest approach, in inches, of `point` to the segment from `a` to `b`
---(x/z only; the projection parameter is clamped to the segment, so a point
---past either end measures to that end). S60: the charge target's clause.
---@param a table {x,y,z} or {x=,y=,z=}
---@param b table
---@param point table
---@return number inches
function Movement.segment_point_distance_inches(a, b, point)
    local ax, az = Movement.xz_point(a)[1], Movement.xz_point(a)[2]
    local bx, bz = Movement.xz_point(b)[1], Movement.xz_point(b)[2]
    local px, pz = Movement.xz_point(point)[1], Movement.xz_point(point)[2]
    local dx, dz = bx - ax, bz - az
    local len_sq = dx * dx + dz * dz
    local t = 0
    if len_sq > 0 then
        t = ((px - ax) * dx + (pz - az) * dz) / len_sq
        if t < 0 then
            t = 0
        elseif t > 1 then
            t = 1
        end
    end
    local cx, cz = ax + t * dx, az + t * dz
    local ddx, ddz = px - cx, pz - cz
    return Movement.to_inches(math.sqrt(ddx * ddx + ddz * ddz))
end

---Check whether `unit_id` has at least one *completable* charge against any
---enemy — the "if able" feasibility test for Frenzied's charge compulsion.
---
---S93 (debug of M6 harness stuck game 66): "completable" is now the charge
---DOOR's verdict, not the landing predicate's alone. Per enemy it asks
---Movement.charge_door_landing -- the ONE per-target question the bot's
---enumerator (Bot.legal_actions) also asks -- so the compulsion and the
---charges a seat (or the bot) can actually complete can no longer disagree.
---Before S93 this judged the melee-reach stop with
---Movement.validate_charge_destination only (and answered "able" outright
---when already within reach). The door also pulls the landing onto the
---battlefield, nudges it off any base it overlaps and re-measures melee reach
---/ 2xSPD on the final point; a stop 0.02" away (under
---has_clear_charge_path's zero-length short-circuit) that overlapped an ally
---touching the charger was nudged out of reach -- compelled by this test,
---refused by the door, and End refused: a soft-lock for a human seat and a
---stuck bot.
---
---S172 (review16a U1, v41 R11: a Frenzied unit offered `charge E10` at a
---landing off the centre line moved first and ended): "able" is now ANY
---landing the door accepts (Movement.charge_door_landing_any: the straight-in
---one, else a point round the target the door's own check takes -- the set a
---drag charge, the menus and the agent bridge offer), not the straight-in
---landing alone. Card text (SKILL_DB Frenzied): "it must charge an enemy if
---able"; July 2026 FAQ, FRENZIED: no free action before that charge.
---@param unit_id string
---@return boolean
function Movement.can_charge_any(unit_id)
    local unit = State.units[unit_id]
    if not unit or not unit.position then
        return false
    end
    for eid, enemy in pairs(State.units) do
        if eid ~= unit_id and Movement.is_charge_enemy(unit, enemy) then
            if Movement.charge_door_landing_any(unit_id, eid) then
                return true
            end
        end
    end
    return false
end

---S93: may `enemy` be charged by `unit` at all -- an enemy model on the table
---and not a defeat still being processed (health 0)? Shared by can_charge_any
---and the bot's enumerator so the two read the same set.
---@param unit table the charger's State.units record
---@param enemy table a State.units record
---@return boolean
function Movement.is_charge_enemy(unit, enemy)
    if type(unit) ~= "table" or type(enemy) ~= "table" then
        return false
    end
    if enemy.owner == nil or enemy.owner == unit.owner or not enemy.position then
        return false
    end
    return type(enemy.health) ~= "number" or enemy.health > 0
end

---S93: the straight-in landing of a charge by `unit_id` on `target_id` that
---the charge DOOR accepts, or nil. The per-target gate
---(Movement.validate_charge), the computed landing
---(Movement.charge_landing_point: contact, else the melee-reach stop), then
---Phases._charge_landing -- the pure check _action_charge_execute runs on a
---drop (edge pull, overlap nudge, landing predicate, reach / 2xSPD
---re-measure). Returns the RAW computed landing (what a seat drops / the bot
---sends; the executor re-runs the door on it). A door that throws reads as
---refused: this backs Actions.end_activation's refusal, which must never
---throw and must never compel a charge nobody can complete. Without Phases
---(a spec that never loads it) the predicate's landing stands.
---@param unit_id string
---@param target_id string
---@param gaps number[]|nil the rim gaps to try (Movement.charge_landing_point; nil = its own)
---@return table|nil dest {x, y, z}
---@return string|nil reason
function Movement.charge_door_landing(unit_id, target_id, gaps)
    local check = Movement.validate_charge(unit_id, target_id)
    if not check.valid then
        return nil, check.reason
    end
    local dest, why = Movement.charge_landing_point(unit_id, target_id, gaps)
    if not dest then
        return nil, why
    end
    if Phases and Phases._charge_landing then
        local ok, land = pcall(Phases._charge_landing, unit_id, target_id, dest)
        if not ok then
            return nil, "charge door failed: " .. tostring(land)
        end
        if type(land) ~= "table" or land.valid ~= true then
            return nil, type(land) == "table" and land.reason or "charge door refused"
        end
    end
    return dest, nil
end

---S172 (review16a U1): a landing of a charge by `unit_id` on `target_id` the
---charge door accepts, also off the centre line: the straight-in one first
---(Movement.charge_door_landing), else a point round the target -- base
---contact and the melee-reach stop, 16 directions, nearest the charger first,
---within 2xSPD -- not on a base (Movement.position_blocked_by_model), passing
---the landing predicate (Movement.validate_charge_destination: clause 3b keeps
---it on a line from the charger to the target's base) and the door
---(Phases._charge_landing). The ONE "a charge is possible" set: Frenzied's
---compulsion (can_charge_any), a compelled bot's charges and the agent bridge
---read it. Returns dest, flank (true when it is not the straight-in landing),
---reason.
---S237 round 5 (owner, 2026-12-13: a click-charge stopped 1" short of
---Thundersteps): `opts.prefer_contact` -- the HUMAN click-to-charge only --
---returns the same verdict (a landing exists iff the default search finds
---one) but prefers a BASE-CONTACT landing when any is accepted: the default
---landing when it is already contact (the straight-in contact point comes
---first there), else the contact ring nearest the charger first; else the
---landing the default search found (a melee-reach stop). The fourth
---return says whether the landing is base contact (prefer_contact only).
---Every other caller (the bot, the agent, Frenzied, the reactive and granted
---charges) passes no opts and gets exactly the old order.
---@param unit_id string
---@param target_id string
---@param opts table|nil { prefer_contact = true }
---@return table|nil dest
---@return boolean|nil flank
---@return string|nil reason
---@return boolean|nil contact
function Movement.charge_door_landing_any(unit_id, target_id, opts)
    if opts and opts.prefer_contact then
        local d0, flank0, why0 = Movement.charge_door_landing_any(unit_id, target_id)
        if not d0 then
            return nil, nil, why0, nil
        end
        -- Already base contact (rim gap 0.01 straight in, 0.05 round the side):
        -- nothing to prefer. Otherwise the straight-in contact point was already
        -- refused (charge_landing_point tries it before the reach stop), so only
        -- the contact ring is left to search.
        local u, e = State.units[unit_id], State.units[target_id]
        local rim = Movement.to_inches(Movement.distance(d0, e.position))
            - Movement.base_radius_of(u)
            - Movement.base_radius_of(e)
        if rim <= 0.05 + 0.01 then
            return d0, flank0, nil, true
        end
        local pr = Movement._charge_ring_landing(unit_id, target_id, { 0.05 })
        if pr then
            return pr, true, nil, true
        end
        return d0, flank0, nil, false
    end
    local dest, why = Movement.charge_door_landing(unit_id, target_id)
    if dest then
        return dest, nil, nil
    end
    local u, e = State.units[unit_id], State.units[target_id]
    if not (u and e and u.position and e.position and Phases and Phases._charge_landing) then
        return nil, nil, why
    end
    if not Movement.validate_charge(unit_id, target_id).valid then
        return nil, nil, why
    end
    local p = Movement._charge_ring_landing(unit_id, target_id, Movement._charge_ring_gaps(unit_id))
    if p then
        return p, true, nil
    end
    -- S255: the finer pass, only when the first accepted nothing.
    p = Movement._charge_ring_landing(
        unit_id,
        target_id,
        Movement._charge_ring_fine_gaps(unit_id),
        Movement.CHARGE_RING_FINE_DIRS,
        Movement.CHARGE_RING_FINE_CAP
    )
    if p then
        return p, true, nil
    end
    return nil, nil, why
end

---The rim gaps (inches) of the landing search round the target that
---Movement.charge_door_landing_any runs after the straight-in landing: base
---contact, then nine tenths of the charger's melee reach. One place, so the
---search and its cheap pre-check (Movement.charge_ring_open) cannot drift.
---@param unit_id string
---@return number[]
function Movement._charge_ring_gaps(unit_id)
    local reach = (Combat and Combat.melee_reach and Combat.melee_reach(unit_id)) or Config.MELEE_RANGE or 1
    return { 0.05, reach * 0.9 }
end

---S255: the second, finer pass of the landing search round the target, run
---only when the first (16 directions, the gaps above) accepts nothing. Measured
---2026-12-16 on 3,601 random valid charges: the first pass left 72 with no
---landing and a 72-direction grid found one for 23 of them, most at the edge
---of 2xSPD where only a stop just inside melee reach is still in range.
Movement.CHARGE_RING_FINE_DIRS = 48
---How many fine candidates may reach the landing predicate and the door: the
---search is nearest-first, and this bounds its cost when no landing exists.
Movement.CHARGE_RING_FINE_CAP = 24

---The rim gaps (inches) of the fine pass: contact, half reach, just inside
---reach.
---@param unit_id string
---@return number[]
function Movement._charge_ring_fine_gaps(unit_id)
    local reach = (Combat and Combat.melee_reach and Combat.melee_reach(unit_id)) or Config.MELEE_RANGE or 1
    return { 0.05, reach * 0.5, reach * 0.98 }
end

---The candidate points of the landing search round the target
---(Movement._charge_ring_landing): at each rim `gap`, 16 directions, within
---2xSPD of the charger, nearest the charger first (then by direction). Each is
---{ x, z, run_inches, direction }. Also returns the landing height and the
---charger's radius the search uses. nil when either unit has no position.
---@param unit_id string
---@param target_id string
---@param gaps number[]
---@param dirs integer|nil directions per gap (nil = 16)
---@return table[]|nil cands
---@return number|nil y
---@return number|nil ru
function Movement._charge_ring_candidates(unit_id, target_id, gaps, dirs)
    dirs = dirs or 16
    local u, e = State.units[unit_id], State.units[target_id]
    if not (u and e and u.position and e.position) then
        return nil
    end
    local ux, _, uz = Movement.xyz(u.position)
    local ex, _, ez = Movement.xyz(e.position)
    local ru = Movement.base_radius_of(u) or 0.75
    local re = Movement.base_radius_of(e) or 0.75
    local spd = (Combat and Combat.effective_stat and Combat.effective_stat(unit_id, "spd"))
        or (u.stats and u.stats.spd)
        or 0
    local max_run = spd * (Config.CHARGE_SPEED_MULTIPLIER or 2)
    local y = u.position[2] or u.position.y or 1.1
    local cands = {}
    for _, gap in ipairs(gaps) do
        local ring = Movement.to_tts(ru + re + gap)
        for k = 0, dirs - 1 do
            local a = 2 * math.pi * k / dirs
            local px, pz = ex + math.cos(a) * ring, ez + math.sin(a) * ring
            local run = Movement.to_inches(math.sqrt((px - ux) ^ 2 + (pz - uz) ^ 2))
            if run <= max_run - 0.01 then
                cands[#cands + 1] = { px, pz, run, k }
            end
        end
    end
    return cands, y, ru
end

---S250 fix round: the charge aid's cheap pre-check. false only when the
---landing search round the target (the one the aid runs once the straight-in
---landing is refused: Movement.charge_door_landing_any's ring, the same gaps
---and candidates) cannot accept any point, for a reason seen with plain
---distance tests -- no candidate within 2xSPD, or every candidate's base is on
---another model or husk (Movement.position_blocked_by_model, the search's own
---first test), off the battlefield or on a tall / short region (clauses 0 and 1
---of Movement.validate_charge_destination, the search's second test, on the
---same point), or its centre is off every traced ray and out of reach of every
---line clause 3b tries (Movement.charge_base_on_traced_line's geometry, no
---line of sight: clause 3b runs for every accepted landing, the straight lane's
---and a dodge route's alike). No line of sight, no swept path, no door. true
---when a candidate survives or anything is unreadable (then the full search
---decides). Sound by construction: every clause it refutes a candidate on is
---one the search requires of that same point
---(spec/s250_bot_side_charge_spec.lua G).
---@param unit_id string
---@param target_id string
---@return boolean open
function Movement.charge_ring_open(unit_id, target_id)
    local okc, cands, y, ru =
        pcall(Movement._charge_ring_candidates, unit_id, target_id, Movement._charge_ring_gaps(unit_id))
    if not okc or type(cands) ~= "table" then
        return true
    end
    -- S255: the fine pass's points too, so "closed" still means the whole
    -- search (both passes) cannot accept a point.
    local okf, fine = pcall(
        Movement._charge_ring_candidates,
        unit_id,
        target_id,
        Movement._charge_ring_fine_gaps(unit_id),
        Movement.CHARGE_RING_FINE_DIRS
    )
    if not okf or type(fine) ~= "table" then
        return true
    end
    for _, q in ipairs(fine) do
        cands[#cands + 1] = q
    end
    local unit, target = State.units[unit_id], State.units[target_id]
    local rc = Movement.base_radius_of(unit)
    for _, q in ipairs(cands) do
        local p = { q[1], y, q[2] }
        local okb, blocked = pcall(Movement.position_blocked_by_model, p, ru, { [unit_id] = true })
        if not okb then
            return true
        end
        if not blocked then
            local inside = Movement.finite_xz(p) and Movement.base_in_bounds(p, rc)
            if inside then
                local over = false
                if Terrain and Terrain.circle_overlaps_region then
                    local okt, hit = pcall(Terrain.circle_overlaps_region, p, rc, KIND_TALL_OR_SHORT)
                    over = okt and hit and true or false
                end
                if not over then
                    local okl, on_line =
                        pcall(Movement.charge_base_on_traced_line, unit_id, unit, target_id, target, p, rc, true)
                    if not okl or on_line then
                        return true
                    end
                end
            end
        end
    end
    return false
end

---The landing search round the target shared by Movement.charge_door_landing_any
---(S172; S237 round 5 factored it out, unchanged): points at each rim `gap`,
---16 directions, within 2xSPD, nearest the charger first (then by direction),
---not on a base, passing the landing predicate and the charge door. The
---caller has already run the per-target gate.
---@param unit_id string
---@param target_id string
---@param gaps number[] rim gaps (inches)
---@param dirs integer|nil directions per gap (nil = 16)
---@param cap integer|nil at most this many points reach the predicate and the door (nil = all)
---@return table|nil dest
function Movement._charge_ring_landing(unit_id, target_id, gaps, dirs, cap)
    if not (Phases and Phases._charge_landing) then
        return nil
    end
    -- (S250 fix round: the candidates factored out, unchanged, so the cheap
    -- pre-check Movement.charge_ring_open reads the same points)
    local cands, y, ru = Movement._charge_ring_candidates(unit_id, target_id, gaps, dirs)
    if not cands then
        return nil
    end
    table.sort(cands, function(a, b)
        if a[3] ~= b[3] then
            return a[3] < b[3]
        end
        return a[4] < b[4]
    end)
    local tried = 0
    for _, q in ipairs(cands) do
        local p = { q[1], y, q[2] }
        local okb, blocked = pcall(Movement.position_blocked_by_model, p, ru, { [unit_id] = true })
        if okb and not blocked then
            if cap and tried >= cap then
                return nil
            end
            tried = tried + 1
            local okl, land = pcall(Movement.validate_charge_destination, unit_id, target_id, p)
            if okl and type(land) == "table" and land.valid then
                local okc, c = pcall(Phases._charge_landing, unit_id, target_id, p)
                if okc and type(c) == "table" and c.valid then
                    return p
                end
            end
        end
    end
    return nil
end

---The gap left between the bases at a computed CONTACT landing (inches): the
---bases touch to within this, so the overlap nudge never reads the landing as
---a stack on the target.
Movement.CHARGE_CONTACT_GAP = 0.01

---S77 (ruling RC-b): the ENGINE-COMPUTED landing point of a charge that has
---no drag -- a reactive charge (Sentinel, Unleash). Along the straight line
---from the charger's centre to the target's centre, the CLOSEST legal point
---to the target: base contact first (`CHARGE_CONTACT_GAP`), then the melee
---reach stop `can_charge_any` tests (rim gap = MELEE_RANGE). Each candidate
---must be within 2xSPD of the charger and pass
---`Movement.validate_charge_destination` -- the same landing predicate the
---drag charge's executor runs. Pair it with `Movement.validate_charge` (the
---per-target gate); this function does not repeat it. No flank is searched
---here: the callers that offer or run a charge go through
---Movement.charge_door_landing_any, which adds the search round the target
---(S255: the reactive and granted charges too).
---@param unit_id string the charger
---@param target_id string the charge target
---@param gaps number[]|nil the rim gaps to try, in order (S237 round 5; nil =
---  contact, then the melee-reach stop)
---@return table|nil dest {x, y, z}
---@return string|nil reason why no point is legal
function Movement.charge_landing_point(unit_id, target_id, gaps)
    local unit = State.units[unit_id]
    local target = State.units[target_id]
    if not unit or not unit.position or not target or not target.position then
        return nil, "unit not found"
    end
    local ox, oy, oz = Movement.xyz(unit.position)
    local ex, _, ez = Movement.xyz(target.position)
    if type(ox) ~= "number" or type(oz) ~= "number" or type(ex) ~= "number" or type(ez) ~= "number" then
        return nil, "not a position"
    end
    oy = (type(oy) == "number") and oy or 1
    local dx, dz = ex - ox, ez - oz
    local center = Movement.to_inches(math.sqrt(dx * dx + dz * dz))
    if center <= 0 then
        return nil, "no charge line"
    end
    local rc = Movement.base_radius_of(unit)
    local rt = Movement.base_radius_of(target)
    local spd = (Combat and Combat.effective_stat and Combat.effective_stat(unit_id, "spd"))
        or (unit.stats and unit.stats.spd)
    if type(spd) ~= "number" then
        return nil, "null speed stat"
    end
    local max_run = spd * (Config.CHARGE_SPEED_MULTIPLIER or 2)
    local last_reason = nil
    -- S128: the reach stop is the charger's own melee reach (Combat.melee_reach:
    -- 1", or its Reach) -- RB p22 step 4 "to become in reach of performing a
    -- melee attack against the target of the charge".
    local reach = (Combat and Combat.melee_reach and Combat.melee_reach(unit_id)) or Config.MELEE_RANGE or 1
    for _, gap in ipairs(gaps or { Movement.CHARGE_CONTACT_GAP, reach }) do
        local travel = center - rc - rt - gap
        local stop
        if travel <= 0 then
            stop = { ox, oy, oz }
        else
            local f = travel / center
            stop = { ox + dx * f, oy, oz + dz * f }
        end
        if math.max(travel, 0) > max_run + 0.001 then
            last_reason = string.format('the landing exceeds 2xSPD (%.2f" > %.2f")', travel, max_run)
        else
            local landing = Movement.validate_charge_destination(unit_id, target_id, stop)
            if landing.valid then
                return stop, nil
            end
            last_reason = landing.reason
        end
    end
    return nil, last_reason or "no legal landing point"
end

-- =========================================================
-- S237: the charge aid's oracles (pure)
-- =========================================================

---S237: run `fn(...)` as a QUERY: inside an engagement quiet section (an
---Engagement.update in it fires no event, and the pairs are put back as they
---were) and the per-query memo (Movement.query_memo_open: repeated
---validate_charge answers are shared). Both are closed whatever `fn` does.
---Returns pcall's results: ok, then fn's first two returns (or the error).
---@param fn function
---@return boolean ok
---@return any a
---@return any b
function Movement.pure_query(fn, ...)
    local saved = nil
    if Engagement and Engagement.quiet_begin then
        saved = Engagement.quiet_begin()
    end
    local opened = Movement.query_memo_open and Movement.query_memo_open() or false
    local ok, a, b = pcall(fn, ...)
    if opened then
        Movement.query_memo_close()
    end
    if Engagement and Engagement.quiet_end then
        Engagement.quiet_end(saved)
    end
    return ok, a, b
end

---S237: a blocker id (a unit id, a husk id, or already a terrain name) as a
---player reads it: a unit's card name, "a husk", anything else as it is.
---@param id any
---@return string|nil
function Movement.display_name_of(id)
    if id == nil then
        return nil
    end
    local u = State.units and State.units[id]
    if type(u) == "table" then
        return tostring(u.card_name or id)
    end
    if State.husks and State.husks[id] then
        return "a husk"
    end
    return tostring(id)
end

---S237: a charge door refusal with the raw unit / husk id it ends on replaced
---by the name a player reads -- "(blocked by <id>)", "crosses <id>)" (the
---target clause) and "overlaps <id>" (a flyer's landing). Only those exact
---endings are rewritten, so a reason that merely CONTAINS the id's letters is
---never touched. Returns the text and the name it put in (nil when none).
---@param reason string|nil
---@return string|nil text
---@return string|nil name
function Movement.readable_charge_reason(reason)
    if type(reason) ~= "string" then
        return reason, nil
    end
    local shapes = {
        { "^(.*%(blocked by )(.-)(%))$" },
        { "^(.*crosses )(.-)(%))$" },
        { "^(.*overlaps )([^%s]+)()$" },
    }
    for _, s in ipairs(shapes) do
        local head, id, tail = reason:match(s[1])
        if head and id and id ~= "" then
            if type(tail) ~= "string" then
                tail = ""
            end
            local is_model = (State.units and State.units[id]) or (State.husks and State.husks[id])
            if is_model then
                local name = Movement.display_name_of(id)
                return head .. name .. tail, name
            end
            -- "(blocked by <terrain name>)" already reads well.
            if s[1]:find("blocked by", 1, true) then
                return reason, id
            end
        end
    end
    return reason, nil
end

---S237 round 4 (owner, 2026-12-13): a charge refusal as the player reads it
----- short and plain, e.g. "path blocked by Dead-at-Arms", "no line of sight
---(Astarian Pathways in the way)", "no room to land (Astarian Pathways)", "not
---enough AP". Display only: the charge aid's ring / button tooltip, the
---click's "Cannot charge <name>: <reason>" line and the drag hint use it. The
---engine's `reason` fields, the drop's own "Invalid charge: ..." chat line and
---everything the bot / agent seats read are untouched. A reason not listed
---here (a skill's own line: "Single Minded: ...", "Rushdown: ...") is shown
---as it is. Unit / husk ids become card names (Movement.display_name_of).
---@param reason string|nil
---@return string|nil text
---@return string|nil blocker_name the unit / husk / terrain named, if any
function Movement.plain_charge_reason(reason)
    if type(reason) ~= "string" then
        return reason, nil
    end
    local function name_of(id)
        if (State.units and State.units[id]) or (State.husks and State.husks[id]) then
            return Movement.display_name_of(id)
        end
        return id
    end
    local r = reason:gsub("^Charge failed: ", ""):gsub("^cannot charge: ", "")
    local who = r:match("^could not draw straight line to the point you chose %(blocked by (.-)%)$")
    if who then
        local n = name_of(who)
        return "path blocked by " .. n, n
    end
    if r == "could not draw straight line to the point you chose" then
        return "path blocked", nil
    end
    who = r:match("^no line of sight to target %(blocked by (.-)%)$")
    if who then
        local n = name_of(who)
        return "no line of sight (" .. n .. " in the way)", n
    end
    who = r:match("^destination overlaps obstacle ?(.*)$") or r:match("^destination overlaps (.+)$")
    if who == "" then
        return "no room to land", nil
    end
    if who then
        local n = name_of(who)
        return "no room to land (" .. n .. ")", n
    end
    local fixed = {
        ["no line of sight to target"] = "no line of sight",
        ["obscured by terrain"] = "no line of sight (Obscuring terrain)",
        ["would stack on another unit"] = "no room to land",
        ["no landing the charge accepts"] = "no room to land",
        ["no legal landing point"] = "no room to land",
        ["destination off the battlefield"] = "no room to land (table edge)",
        ["insufficient AP"] = "not enough AP",
        ["unit can only perform ranged attacks"] = "ranged attacks only",
        ["unit has no melee stats"] = "no melee attack",
        ["already engaged with target"] = "already engaged with it",
        ["target out of charge range"] = "out of charge range",
    }
    if fixed[r] then
        return fixed[r], nil
    end
    if r:find("^the landing exceeds 2xSPD") then
        return "out of charge range", nil
    end
    if r:find("^cannot end a charge through or behind the target") then
        return "would end through or behind it", nil
    end
    if r:find("^the landing leaves the traced line of sight") then
        -- S248 (owner, 2026-12-15): say WHY -- the base left the line of sight
        return "the base would leave the line of sight (a charge cannot flank)", nil
    end
    if r:find("^no line of effect to .* from the landing") then
        return "no line of effect from the landing", nil
    end
    if r:find("^the landing is out of melee reach") then
        return "no landing in reach", nil
    end
    return reason, nil
end

---S237: the charge range of `unit_id` in inches (rim to rim: 2x effective SPD
---plus its melee reach), the bound Movement._validate_charge_raw refuses past
---("target out of charge range"); nil for a unit with no speed.
---@param unit_id string
---@return number|nil
function Movement.charge_range_inches(unit_id)
    local unit = State.units and State.units[unit_id]
    local base_spd = unit and unit.stats and unit.stats.spd
    if type(base_spd) ~= "number" then
        return nil
    end
    local spd = Combat and Combat.effective_stat and Combat.effective_stat(unit_id, "spd") or base_spd
    if type(spd) ~= "number" then
        return nil
    end
    local reach = (Combat and Combat.melee_reach and Combat.melee_reach(unit_id)) or Config.MELEE_RANGE or 1
    return spd * Config.CHARGE_SPEED_MULTIPLIER + reach
end

---S248: added to a "path blocked ..." reason of the Charge button when no
---way round exists (Movement.charge_targets).
Movement.CHARGE_OFF_LINE_SUFFIX = ", and going round it would take the base off the line of sight"

---S250 (factored out of Movement.charge_targets, unchanged): the landing the
---charge aid offers for a charge by `unit_id` on `target_id` once the
---per-target gate (Movement.validate_charge) passed -- the bots ask the same
---question (Bot.charge_landing) when the straight-in landing is refused. S237
---round 5: the click's landing prefers base contact (same verdict as the
---default search, Movement.charge_door_landing_any; only WHICH landing). S237
---round 3 (R3): kept only when the click's own check
---(Phases.charge_landing_accepts: the drag door's verdict on that landing names
---this enemy) accepts it, so a green ring / Charge button and the click cannot
---disagree. Not pure on its own (the door reads the engagement): callers wrap
---it in Movement.pure_query.
---@param unit_id string
---@param target_id string
---@return boolean ok false when the search threw (then `dest` is the error)
---@return table|nil dest the landing {x, y, z}, nil when none is accepted
---@return string|nil why the refusal when there is no landing
function Movement.charge_aid_landing(unit_id, target_id)
    local ok, dest, _, why = pcall(Movement.charge_door_landing_any, unit_id, target_id, { prefer_contact = true })
    if
        ok
        and dest
        and Phases
        and Phases.charge_landing_accepts
        and not Phases.charge_landing_accepts(unit_id, target_id, dest)
    then
        ok, dest, why = true, nil, "no landing the charge accepts"
    end
    return ok, dest, why
end

---S237 (the charge aid's rings): every enemy `unit_id` could charge by range,
---and whether it can actually charge it now. One entry per enemy within
---charge range (Movement.charge_range_inches, measured as validate_charge
---measures), sorted by id; enemies beyond it are not listed:
---  { target_id, status = "ok", landing = {x,y,z} } -- a landing the charge
---    door accepts exists (Movement.charge_door_landing_any: the straight-in one,
---    else one round the target -- the set a drag can land in); round 5: the
---    landing kept is a base-contact one whenever any is accepted (prefer_contact);
---  { target_id, status = "blocked", reason, blocker_name? } -- the charge
---    door's pre-target refusal (Phases.charge_door_refusal, round 2), the
---    per-target gate (validate_charge: LoS, Obscuring, already engaged, cannot
---    melee) or the door refused every landing. `reason` names units by card name.
---Pure (Movement.pure_query): no engagement write survives, no event, no line.
---Cost per enemy in range: one validate_charge (memoised); when it passes, the
---straight-in landing = up to 2 + 1 landing checks (validate_charge_destination)
---and one Phases._charge_landing (an Engagement.update inside); only when that
---fails, the 32-point ring search (each point: a model-overlap test, a landing
---check and, if it passes, one more door check).
---@param unit_id string
---@return table[] entries
function Movement.charge_targets(unit_id)
    local out = {}
    local unit = State.units and State.units[unit_id]
    if not (unit and unit.position) then
        return out
    end
    local max_range = Movement.charge_range_inches(unit_id)
    if not max_range then
        return out
    end
    local ids = {}
    for eid, enemy in pairs(State.units) do
        if eid ~= unit_id and Movement.is_charge_enemy(unit, enemy) then
            ids[#ids + 1] = eid
        end
    end
    table.sort(ids)
    Movement.pure_query(function()
        if Engagement and Engagement.update then
            Engagement.update()
        end
        -- Round 2 (F2): the charge door's refusal before any target (Single
        -- Minded's lock, an armed Rushdown it cannot use, too little AP) makes
        -- every enemy in range red with that line -- the drop refuses them all.
        local door = Phases and Phases.charge_door_refusal and Phases.charge_door_refusal(unit_id, { ap = true })
        for _, eid in ipairs(ids) do
            local dist = (Bridge and Bridge.rim_distance_inches) and Bridge.rim_distance_inches(unit_id, eid)
                or Movement.to_inches(Movement.distance(unit.position, State.units[eid].position))
            if type(dist) == "number" and dist <= max_range + 0.001 then
                local entry = { target_id = eid }
                local check = door and { valid = false, reason = door } or Movement.validate_charge(unit_id, eid)
                if not check.valid then
                    entry.status = "blocked"
                    -- Round 4: the plain wording (Movement.plain_charge_reason).
                    entry.reason = Movement.plain_charge_reason(Movement.charge_refusal_text(check) or "refused")
                    entry.blocker_name = check.blocked_by
                else
                    local ok, dest, why = Movement.charge_aid_landing(unit_id, eid)
                    if ok and dest then
                        entry.status = "ok"
                        entry.landing = dest
                    else
                        entry.status = "blocked"
                        local text, name = Movement.plain_charge_reason(ok and why or tostring(dest))
                        -- S248 (owner, 2026-12-15: "the helper explains that the
                        -- refused charge went off LoS line"): the straight lane is
                        -- blocked AND no route or landing round the blocker keeps
                        -- the base on a traced line (every landing was tried).
                        if type(text) == "string" and text:find("^path blocked") then
                            text = text .. Movement.CHARGE_OFF_LINE_SUFFIX
                        end
                        entry.reason = text or "no legal landing"
                        entry.blocker_name = name
                    end
                end
                out[#out + 1] = entry
            end
        end
    end)
    return out
end

-- =========================================================
-- Shift validation
-- =========================================================

---Validate a shift action.
---@param unit_id string
---@param destination table Target position
---@return table {valid=bool, reason=string|nil}
function Movement.validate_shift(unit_id, destination)
    local unit = State.units[unit_id]
    if not unit then
        return { valid = false, reason = "unit not found" }
    end

    local base_spd = unit.stats and unit.stats.spd
    if base_spd == nil or base_spd == "-" then
        return { valid = false, reason = "null speed stat" }
    end
    local spd = Combat and Combat.effective_stat(unit_id, "spd") or base_spd

    local dist = Movement.to_inches(Movement.distance(unit.position, destination))
    if dist > spd + 0.001 then
        return { valid = false, reason = "exceeds speed" }
    end

    local mover_radius = Movement.base_radius_of(unit)

    if not Movement.finite_xz(destination) then
        return { valid = false, reason = "not a position" }
    end

    -- S61 (CA-1): the edge is a TALL obstacle (§9.1); the base must END fully
    -- on the battlefield. The door pulls a small overhang in first.
    if not Movement.base_in_bounds(destination, mover_radius) then
        return { valid = false, reason = "destination off the battlefield" }
    end

    -- Shift requires clear LoS line (blocked by ALL obstacles, tall and short)
    local shift_los = Movement.has_shift_los(unit.position, destination, unit_id)
    if not shift_los.clear then
        -- S142: a line only Obscuring screens says so, in the words the
        -- attack and charge refusals already print ("obscured by terrain").
        local first = shift_los.blockers[1]
        if first and first.kind == "obscuring" then
            return { valid = false, reason = "obscured by terrain" }
        end
        return { valid = false, reason = "obstacle on shift line" }
    end

    -- Destination-overlap check: shifter's base at the destination must
    -- not clip a tall/short region.
    if Terrain and Terrain.circle_overlaps_region then
        local overlaps, entry = Terrain.circle_overlaps_region(destination, mover_radius, KIND_TALL_OR_SHORT)
        if overlaps then
            return {
                valid = false,
                reason = "destination overlaps obstacle " .. tostring(entry and entry.card_name or ""),
            }
        end
    end

    -- S61 (CA-2): §6.5 -- a shift may squeeze past anything, "as long as it
    -- ENDS in a valid position"; a position on another model or a husk is
    -- not one (§9.1). The LINE stays unit-blind (register row S-8); only the
    -- endpoint is judged, the same read validate_move's flyer arm makes.
    local blocked, id = Movement.position_blocked_by_model(destination, mover_radius, { [unit_id] = true })
    if blocked then
        return { valid = false, reason = "destination overlaps " .. tostring(id) }
    end

    return { valid = true }
end

-- =========================================================
-- Deployment zone validation
-- =========================================================

---Check if a position is within a deployment zone (6" quarter-circle from corner).
---@param position table Position to check
---@param zone_id integer 1-4 corner index
---@return boolean
function Movement.is_in_deployment_zone(position, zone_id)
    local corner = Config.DEPLOYMENT_CORNERS[zone_id]
    if not corner then
        return false
    end

    local px, pz = _get_xz(position)
    local cx, cz = corner[1], corner[3]

    -- Must be within battlefield bounds
    local bounds = Config.BATTLEFIELD_BOUNDS
    if px < bounds.min_x or px > bounds.max_x or pz < bounds.min_z or pz > bounds.max_z then
        return false
    end

    -- Distance from corner must be within deployment radius
    local dx = px - cx
    local dz = pz - cz
    local dist = math.sqrt(dx * dx + dz * dz)
    return dist <= Movement.to_tts(Config.DEPLOYMENT_ZONE_RADIUS)
end

---Validate standard deployment placement.
---@param position table Deployment position
---@param zone_id integer Deployment zone (1-4)
---@return table {valid=bool, reason=string|nil}
function Movement.validate_deployment(position, zone_id)
    if not Config.DEPLOYMENT_CORNERS[zone_id] then
        return { valid = false, reason = "invalid zone id" }
    end

    if not Movement.is_in_deployment_zone(position, zone_id) then
        return { valid = false, reason = "outside deployment zone" }
    end

    return { valid = true }
end

-- =========================================================
-- Reinforcement validation
-- =========================================================

---Validate reinforcement deployment (round 2+): within
---Config.REINFORCEMENT_RANGE of an owned, previous-round, unengaged (or Rally)
---unit -- THE authoritative predicate, which the bridge's deploy door
---delegates to (S58, audit CA-21).
---
---RIM-TO-RIM, like every "within N inches" in this engine (G6), measured by
---Movement.rim_distance_position in its two-sided form -- the anchor's base
---off through Bridge.get_base_radius, the placed base off via `extra_radius`
----- so the number printed in the reason IS the number the verdict was made
---on (that function's own doctrine; it was hand-rolled here first and a
---reviewer caught it). Without Bridge the anchor's base reads 0, stricter
---than live play and never looser (the headless convention).
---
---Until S58 this measured CENTRES and had no production caller: the live door
---ran its own rim copy as a bridge file-local that no spec and no bot could
---call, register row S-16 recorded the ring as "a visual approximation" of
---the centre rule (backwards), and Answer the Call was built on that text.
---Answer the Call still does NOT call this -- its anchor is an ENGAGED ally,
---which this predicate refuses -- it measures the same metric with the same
---epsilon through the same primitive (effects/spells.lua).
---
---Reports the closest eligible anchor on a RIM refusal so a door can tell the
---seat which way to nudge (a bounds refusal -- S61, CA-1 -- carries none).
---@param position table Deployment position
---@param owner string "player1" or "player2"
---@param placed_radius number|nil Base radius (inches) of the unit being placed; 0.75 default
---@return table {valid=bool, reason=string|nil, closest_uid=string|nil, closest_rim=number|nil}
function Movement.validate_reinforcement(position, owner, placed_radius)
    placed_radius = placed_radius or 0.75
    -- S61 (CA-1): the placed base must be fully on the battlefield (§9.1 --
    -- the edge is a tall obstacle). The round-1 door has had this test since
    -- 2H (_full_base_in_zone); the round-2+ door answered on the rim rule
    -- alone, so a reinforcement 2" over the edge beside an edge anchor
    -- deployed off-board. Mirrors that door's wording ("standee base not
    -- fully inside deployment zone"). Judged BEFORE the anchor scan, so this
    -- refusal carries no closest_uid / closest_rim -- there is no direction
    -- to nudge in but "onto the board".
    if not Movement.base_in_bounds(position, placed_radius) then
        return { valid = false, reason = "standee base not fully on the battlefield" }
    end
    local closest_rim = math.huge
    local closest_uid = nil
    for uid, unit in pairs(State.units) do
        if unit.owner == owner and not unit.deployed_this_round then
            -- Anchor must be unengaged
            local anchor_engaged = false
            if Engagement and Engagement.is_engaged then
                anchor_engaged = Engagement.is_engaged(uid)
            end

            -- Rally: can reinforce even while engaged
            local rally = EffectRegistry and EffectRegistry.has_skill(uid, "Rally")
            if not anchor_engaged or rally then
                local rim_dist = Movement.rim_distance_position(uid, position, placed_radius)
                -- S121: July 2026 rulebook p9: "To deploy a reinforcement,
                -- place your unit on the battlefield nearby (within 1" and in
                -- LoE) any unengaged unit you own." The LoE half is
                -- Movement.unit_point_in_loe (anchor <-> placed base).
                if
                    rim_dist
                    and rim_dist <= Config.REINFORCEMENT_RANGE + 0.001
                    and Movement.unit_point_in_loe(uid, position, placed_radius)
                then
                    return { valid = true }
                end
                rim_dist = rim_dist or math.huge
                if rim_dist < closest_rim then
                    closest_rim = rim_dist
                    closest_uid = uid
                end
            end
        end
    end

    if closest_uid then
        return {
            valid = false,
            reason = string.format(
                'no valid reinforcement anchor nearby (closest %s rim-to-rim %.2f" — need %.2f" or less)',
                closest_uid,
                closest_rim,
                Config.REINFORCEMENT_RANGE
            ),
            closest_uid = closest_uid,
            closest_rim = closest_rim,
        }
    end
    return {
        valid = false,
        reason = "no eligible reinforcement anchor (need an unengaged owned unit from a previous round)",
    }
end

-- =========================================================
-- Forced movement (Phase 2E-2)
-- =========================================================

---Is a base of `radius` (inches) centred at `pos` FULLY inside
---Config.BATTLEFIELD_BOUNDS? S61 (audit CA-1): §9.1 makes everything outside
---the battlefield a TALL obstacle, so this is the destination clause of
---validate_move, validate_shift, validate_charge_destination and
---validate_reinforcement -- walkers and flyers alike (§15: a flyer passes
---over, it never ends on). The board is convex, so a STRAIGHT move between
---two fully-inside bases never leaves it: for a chord the destination is the
---whole rule. A curved move (S80, CA-15) is not straight, so the path search
---applies this to every waypoint too (find_move_path's _waypoint_ok); each of
---its segments is then a chord between two inside bases.
---A NaN or unreadable coordinate reads OUTSIDE. The second value is the
---deepest overhang in inches (0 when inside). Precedents with the same strict
---shape: the round-1 deploy door (_full_base_in_zone, bridge.lua) and the
---husk placement rule (placement.lua, "must be fully on battlefield"). S62
---(CA-17): a forced slide stops at edge -/+ r (Movement.forced_move_stop)
---and a Place is refused by it (Movement.place_point_ok); the old centre
---clamp is gone.
---@param pos table {x,y,z} or {x=,y=,z=}
---@param radius number base radius in game inches
---@return boolean inside
---@return number overhang_inches
function Movement.base_in_bounds(pos, radius)
    local b = Config.BATTLEFIELD_BOUNDS
    local px, pz = Movement.xz(pos)
    if type(px) ~= "number" or type(pz) ~= "number" or px ~= px or pz ~= pz then
        return false, math.huge
    end
    local r = Movement.to_tts(radius or 0)
    local over = math.max(0, b.min_x - (px - r), (px + r) - b.max_x, b.min_z - (pz - r), (pz + r) - b.max_z)
    if over > 0 then
        return false, Movement.to_inches(over)
    end
    return true, 0
end

---The deploy door's envelope, for the three action doors (S61, the owner's
---choice): a base overhanging the battlefield by at most `tolerance_inches`
---on an axis is pulled to edge -/+ radius on that axis; a deeper overhang on
---EITHER axis leaves the point UNCHANGED (`was_clamped` false) so the
---predicate refuses it with its own reason. Mirrors `clamp_axis` in
---Bridge.clamp_to_deployment_zone. Returns the {x, y, z} array shape on a
---pull (like clamp_to_speed) and `pos` itself otherwise. The predicates
---never call this -- a bot reads the strict base_in_bounds; the pull is a
---drop convenience of the doors only.
---@param pos table {x,y,z} or {x=,y=,z=}
---@param radius number base radius in game inches
---@param tolerance_inches number|nil default Config.PLACEMENT_AUTOCORRECT_TOLERANCE (0.5)
---@return table pos
---@return boolean was_clamped
function Movement.clamp_base_to_bounds(pos, radius, tolerance_inches)
    local x, y, z = _get_xyz(pos)
    local b = Config.BATTLEFIELD_BOUNDS
    local r = Movement.to_tts(radius or 0)
    local tol = Movement.to_tts(tolerance_inches or Config.PLACEMENT_AUTOCORRECT_TOLERANCE or 0.5)
    local function axis(v, lo, hi)
        -- A non-number or NaN coordinate is never "pulled" (S61 review: NaN
        -- fails every comparison below, so it used to come back as a pull).
        if type(v) ~= "number" or v ~= v then
            return nil
        end
        if v - r < lo then
            if lo - (v - r) > tol + 0.001 then
                return nil
            end
            return lo + r
        elseif v + r > hi then
            if (v + r) - hi > tol + 0.001 then
                return nil
            end
            return hi - r
        end
        return v
    end
    local nx = axis(x, b.min_x, b.max_x)
    local nz = axis(z, b.min_z, b.max_z)
    if nx == nil or nz == nil or (nx == x and nz == z) then
        return pos, false
    end
    return { nx, y, nz }, true
end

---The nearest point whose base of `radius` is fully on the battlefield: the
---centre clamped into [min + r, max - r] on each axis. §14.5's "the owner
---places it at the nearest valid point" for the EDGE alone -- models and
---regions are refused, not searched. Array shape, y kept. S62 (B-17): Back
---for More's deploy point, which has no seat pick to re-ask; the old CENTRE
---clamp (clamp_to_bounds, removed S62) left a base hanging r over the edge.
---@param pos table {x,y,z} or {x=,y=,z=}
---@param radius number inches
---@return table {x, y, z}
function Movement.nearest_in_bounds(pos, radius)
    local x, y, z = _get_xyz(pos)
    local b = Config.BATTLEFIELD_BOUNDS
    local r = Movement.to_tts(radius or 0)
    local function axis(v, lo, hi)
        lo, hi = lo + r, hi - r
        if lo > hi then
            return (lo + hi) / 2
        end
        return math.max(lo, math.min(hi, v))
    end
    return { axis(x, b.min_x, b.max_x), y, axis(z, b.min_z, b.max_z) }
end

---S113: does a base of `radius` inches at `dest` overlap an obstacle (a tall
---or short terrain region)? The one clause every PLACEMENT door shares --
---deploy / reinforcement / Ambush (Bridge.validate_placement, the drag and the
---scripted answer alike), Answer the Call and Duplicate
---(Spells._answer_the_call_point_ok), the summons (Necromancy, Call
---Spellbound), Dimension Breach and Mind Harvest. Before S113 only the move
---doors and place_point_ok read it, so a unit could be deployed into a rock and
---then had almost no legal move ("destination overlaps obstacle").
---@param dest table {x,y,z} or {x=,y=,z=}
---@param radius number inches
---@return string|nil why "overlaps obstacle <name>", nil when clear
function Movement.base_obstacle_reason(dest, radius)
    if not (Terrain and Terrain.circle_overlaps_region) or type(dest) ~= "table" then
        return nil
    end
    local overlaps, entry = Terrain.circle_overlaps_region(dest, radius, KIND_TALL_OR_SHORT)
    if overlaps then
        return "overlaps obstacle " .. tostring((entry and (entry.card_name or entry.guid)) or "terrain")
    end
    return nil
end

---Is there ROOM for `unit_id`'s base at `dest`? §14.5 Place / Swap: "use the
---model's centremost point; if no room for the base, the owner places it at
---the nearest valid point" -- a strict predicate with a reason, in the
---wording of the move predicates (a swap searches the nearest point that
---passes it: Movement.nearest_place_point, S289). Three clauses, in order: the base fully on the battlefield
---(Movement.base_in_bounds), no model or husk under it
---(Movement.position_blocked_by_model, the mover and `opts.exclude` skipped),
---no tall or short region under it (Terrain.circle_overlaps_region). A
---non-position is refused first. THE read for Movement.teleport_unit, the
---Teleport skill (through it), Telekinesis' position filter and Amblis
---Transposition's fit test (`opts.radius` / `opts.exclude` for the swapper).
---@param unit_id string
---@param dest any
---@param opts table|nil { radius = inches, exclude = { [id] = true } }
---@return boolean ok
---@return string|nil reason
function Movement.place_point_ok(unit_id, dest, opts)
    opts = opts or {}
    if type(dest) ~= "table" then
        return false, "not a position"
    end
    local x = Movement.finite_xyz(dest)
    if x == nil then
        return false, "not a position"
    end
    local unit = State.units[unit_id]
    local radius = opts.radius or Movement.base_radius_of(unit or unit_id)
    if not Movement.base_in_bounds(dest, radius) then
        return false, "destination off the battlefield"
    end
    local exclude = { [unit_id] = true }
    if opts.exclude then
        for k in pairs(opts.exclude) do
            exclude[k] = true
        end
    end
    local blocked, id = Movement.position_blocked_by_model(dest, radius, exclude)
    if blocked then
        return false, "destination overlaps " .. tostring(id)
    end
    if Terrain and Terrain.circle_overlaps_region then
        local overlaps, entry = Terrain.circle_overlaps_region(dest, radius, KIND_TALL_OR_SHORT)
        if overlaps then
            return false,
                "destination overlaps obstacle " .. tostring((entry and (entry.card_name or entry.guid)) or "terrain")
        end
    end
    return true, nil
end

---S289 (December 2026 FAQ p18, AMBLIS TRANSPOSITION): how the nearest fitting point is searched, in inches
---(Movement.nearest_place_point). Fix round (review item 5): a coarse pass of rings every COARSE inches out to MAX (and
---a last ring at MAX), the points on a ring COARSE apart; then a fine pass only around the first ring that has a
---fitting point. The worst case (nothing fits) is 1201 fit tests; it was 18,277 with fine rings every 0.05in to 3in.
Movement.NEAREST_FIT = { FINE = 0.05, COARSE = 0.65, MAX = 12 }

---S289 (December 2026 FAQ p18): the nearest point to `pos` where `unit_id`'s base fits (Movement.place_point_ok's three
---clauses: on the battlefield, no model or husk under it, no tall or short region), `pos` itself when it fits.
---`opts.exclude` skips ids (as place_point_ok), `opts.radius` overrides the base, `opts.blockers` =
---`{ { pos, radius } }` are bases not yet written to State (the other swapper's landing point). nil when no point
---within NEAREST_FIT.MAX fits. Pure read, deterministic (a fixed order of tests; the first best point wins a tie).
---Fix round (review item 5): coarse rings (NEAREST_FIT.COARSE apart, every COARSE along a ring) out to MAX until a ring
---has a fitting point; then, between the ring before it and it, each fitting point's ray is halved to below FINE where
---it could beat the best so far by FINE; last, the arc of fitting angles around the best ray at that distance is
---measured and the ray through its middle halved again (the nearest point of a smooth edge lies mid-arc). Every
---point returned passed the fit test; a free region narrower than COARSE can be missed, as a free region narrower
---than a ring's step could before.
---@param unit_id string
---@param pos table {x,y,z} or {x=,y=,z=}
---@param opts table|nil { exclude = { [id] = true }, radius = inches, blockers = { { pos = p, radius = r } } }
---@return table|nil point {x, y, z}
---@return number|nil inches how far it is from `pos`
function Movement.nearest_place_point(unit_id, pos, opts)
    opts = opts or {}
    if type(pos) ~= "table" then
        return nil, nil
    end
    local x, y, z = _get_xyz(pos)
    if type(x) ~= "number" or type(z) ~= "number" then
        return nil, nil
    end
    local r = opts.radius or Movement.base_radius_of(State.units[unit_id] or unit_id)
    local place_opts = { radius = r, exclude = opts.exclude }
    local function fits(p)
        if not Movement.place_point_ok(unit_id, p, place_opts) then
            return false
        end
        for _, bl in ipairs(opts.blockers or {}) do
            local bx, _, bz = _get_xyz(bl.pos)
            local dx, dz = p[1] - bx, p[3] - bz
            if math.sqrt(dx * dx + dz * dz) < Movement.to_tts(r + (bl.radius or 0)) then
                return false
            end
        end
        return true
    end
    local here = { x, y, z }
    if fits(here) then
        return here, 0
    end
    local nf = Movement.NEAREST_FIT
    local function at(a, d)
        local t = Movement.to_tts(d)
        return { x + t * math.cos(a), y, z + t * math.sin(a) }
    end
    -- the coarse pass: the first ring with a fitting point (all of that ring's fitting angles)
    local radii = {}
    for k = 1, math.floor(nf.MAX / nf.COARSE + 1e-9) do
        radii[#radii + 1] = k * nf.COARSE
    end
    if #radii == 0 or radii[#radii] < nf.MAX - 1e-9 then
        radii[#radii + 1] = nf.MAX
    end
    local ring_d, ring_n, inner, hits = nil, nil, 0, {}
    for k, d in ipairs(radii) do
        local n = math.max(8, math.ceil(2 * math.pi * d / nf.COARSE))
        for i = 0, n - 1 do
            local a = 2 * math.pi * i / n
            local p = at(a, d)
            if fits(p) then
                hits[#hits + 1] = { a = a, p = p }
            end
        end
        if #hits > 0 then
            ring_d, ring_n, inner = d, n, (k > 1) and radii[k - 1] or 0
            break
        end
    end
    if not ring_d then
        return nil, nil
    end
    local best_a, best_d, best_p = nil, nil, nil
    ---Along angle `a`: halve [lo, hi] (hi fits, lo taken as not fitting) down to below FINE; keep a better point.
    local function halve(a, lo, hi, hi_p)
        while hi - lo > nf.FINE * 0.5 do
            local mid = (lo + hi) * 0.5
            local p = at(a, mid)
            if fits(p) then
                hi, hi_p = mid, p
            else
                lo = mid
            end
        end
        if best_d == nil or hi < best_d - 1e-9 then
            best_a, best_d, best_p = a, hi, hi_p
        end
    end
    -- the fine pass, along the fitting rays: only where a point FINE closer than the best so far fits
    for _, h in ipairs(hits) do
        if best_d == nil then
            halve(h.a, inner, ring_d, h.p)
        else
            local probe = best_d - nf.FINE
            if probe > inner then
                local p = at(h.a, probe)
                if fits(p) then
                    halve(h.a, inner, probe, p)
                end
            end
        end
    end
    -- the arc of fitting angles at the best distance around the best ray: its ends (out in half-steps of the ring's
    -- spacing, at most four, then halved), and the ray through its middle halved again
    local d0, a0 = best_d, best_a
    local span = 2 * math.pi / ring_n
    local function arc_end(sign)
        local ok_a, bad_a = a0, nil
        for j = 1, 4 do
            local a = a0 + sign * j * span * 0.5
            if fits(at(a, d0)) then
                ok_a = a
            else
                bad_a = a
                break
            end
        end
        if not bad_a then
            return ok_a
        end
        for _ = 1, 6 do
            local mid = (ok_a + bad_a) * 0.5
            if fits(at(mid, d0)) then
                ok_a = mid
            else
                bad_a = mid
            end
        end
        return ok_a
    end
    local mid_a = (arc_end(-1) + arc_end(1)) * 0.5
    local mp = at(mid_a, d0)
    if fits(mp) then
        -- (the halving starts at d0, so the middle ray's point is never farther than the best so far)
        best_d = nil
        halve(mid_a, inner, d0, mp)
    end
    return best_p, best_d
end

---§14.5 Swap (S62, CA-17; S289): where each swapper lands. `unit_a` goes to `unit_b`'s position and `unit_b`
---to `unit_a`'s, each judged with BOTH swappers excluded (they vacate), through place_point_ok's three clauses.
---S289 (December 2026 FAQ p18, AMBLIS TRANSPOSITION: "If a unit cannot fit in the position it would occupy ... must
---its owner place it in the nearest possible position where its base can fit? A: Yes."; owner: the engine computes
---the point, and Swap Spellbound the same): a base that does not fit there lands at the nearest point where it does
---(Movement.nearest_place_point); `unit_a`'s point is settled first and `unit_b`'s keeps clear of it. Was (S62, owner's
---choice): refused, not searched. Refused only when a unit is gone or no point within NEAREST_FIT.MAX fits.
---@param unit_a string
---@param unit_b string
---@return table|nil dest_a
---@return table|nil dest_b
---@return string|nil why when refused
function Movement.swap_points(unit_a, unit_b)
    local a, b = State.units[unit_a], State.units[unit_b]
    if not a or not b or not a.position or not b.position then
        return nil, nil, "one of the two units is no longer on the battlefield"
    end
    local both = { [unit_a] = true, [unit_b] = true }
    local function label(u, id)
        return tostring(u.card_name or id)
    end
    local dest_a = Movement.nearest_place_point(unit_a, b.position, { exclude = both })
    if not dest_a then
        return nil, nil, label(a, unit_a) .. " has no room near " .. label(b, unit_b) .. "'s position"
    end
    local dest_b = Movement.nearest_place_point(unit_b, a.position, {
        exclude = both,
        blockers = { { pos = dest_a, radius = Movement.base_radius_of(a) } },
    })
    if not dest_b then
        return nil, nil, label(b, unit_b) .. " has no room near " .. label(a, unit_a) .. "'s position"
    end
    return dest_a, dest_b, nil
end

---Can `unit_a` and `unit_b` swap (Movement.swap_points finds both landing points)? The read of Amblis Transposition's
---slot 2 filter (via Spells._amblis_fit_ok) and Swap Spellbound's target filter.
---@param unit_a string
---@param unit_b string
---@return boolean ok
---@return string|nil why
function Movement.swap_fit_ok(unit_a, unit_b)
    local dest_a, _, why = Movement.swap_points(unit_a, unit_b)
    if not dest_a then
        return false, why
    end
    return true, nil
end

---S62 (CA-17) -- §14.5: "Push/Pull: traced along a straight line through both
---units' centres. If the pushed/pulled unit contacts any obstacle -> movement
---stops immediately." THE stop computation for every forced slide
---(force_push, force_pull) and the bot's oracle for where one ends. Pure read.
---
---The mover's base (Movement.base_radius_of) slides from its position along
---the unit direction (dir_x, dir_z) for at most `max_inches`; the FIRST
---contact wins:
---  * the battlefield edge (§9.1: outside is a tall obstacle) -- per axis,
---    where centre -/+ r meets the bound the unit moves TOWARD; an origin
---    already overhanging that bound in the direction of motion stops at 0,
---    moving away from an overhang is free (a pull can bring a base back in);
---  * every other unit and every husk (ray vs a circle of r + r_other, the
---    radius sources of position_blocked_by_model) -- a model the base
---    ALREADY overlaps at the origin is skipped when the motion is away from
---    it (a knockback starts in contact with its attacker) and stops the move
---    at 0 when the motion is toward it;
---  * every tall or short region (Terrain.first_region_contact: the first
---    travel at which the rim touches the polygon; a region the centre starts
---    INSIDE is ignored until the base clears it; a region the rim already
---    clips may not be clipped DEEPER -- pushed into its face the move stops
---    at once, along or away is free -- which is NOT the band's centre-line
---    rule, because 58 of the 69 shipped region polygons are concave).
---The stop is backed off 0.001" so the final point reads "touching", never
---"overlapping", in position_blocked_by_model. A zero / NaN direction or a
---non-positive distance answers 0. `opts.exclude` skips ids, `opts.radius`
---overrides the mover's radius.
---@param unit_id string
---@param dir_x number
---@param dir_z number
---@param max_inches number
---@param opts table|nil { exclude = { [id] = true }, radius = inches }
---@return table { distance_inches, stop_pos = {x,y,z}, blocker_id, blocker_kind, requested_inches }
--- blocker_kind is "unit" | "husk" | "terrain" | "edge" | nil
function Movement.forced_move_stop(unit_id, dir_x, dir_z, max_inches, opts)
    opts = opts or {}
    local unit = State.units[unit_id]
    local result = {
        distance_inches = 0,
        stop_pos = nil,
        blocker_id = nil,
        blocker_kind = nil,
        requested_inches = max_inches,
    }
    if not unit or type(unit.position) ~= "table" then
        return result
    end
    local ox, oy, oz = _get_xyz(unit.position)
    oy = oy or 1
    result.stop_pos = { ox, oy, oz }
    -- A unit without a finite position moves nowhere and names no blocker
    -- (S62 review: math.max(0, NaN) is 0, which used to read as "blocked by
    -- the battlefield edge").
    if type(ox) ~= "number" or type(oz) ~= "number" or ox ~= ox or oz ~= oz then
        return result
    end
    if type(dir_x) ~= "number" or type(dir_z) ~= "number" or dir_x ~= dir_x or dir_z ~= dir_z then
        return result
    end
    local len = math.sqrt(dir_x * dir_x + dir_z * dir_z)
    if len ~= len or len < 1e-9 then
        return result
    end
    if type(max_inches) ~= "number" or max_inches ~= max_inches or max_inches <= 0 then
        return result
    end
    local dx, dz = dir_x / len, dir_z / len
    local r_tts = Movement.to_tts(opts.radius or Movement.base_radius_of(unit))
    local max_tts = Movement.to_tts(max_inches)
    local best_t, best_id, best_kind = max_tts, nil, nil
    local function consider(t, id, kind)
        if t ~= nil and t < best_t then
            best_t, best_id, best_kind = t, id, kind
        end
    end

    -- 1. the edge, per axis
    local b = Config.BATTLEFIELD_BOUNDS
    local function edge_t(o, d, lo, hi)
        if d > 1e-9 then
            return math.max(0, (hi - r_tts - o) / d)
        elseif d < -1e-9 then
            return math.max(0, (o - r_tts - lo) / -d)
        end
        return nil
    end
    consider(edge_t(ox, dx, b.min_x, b.max_x), "edge", "edge")
    consider(edge_t(oz, dz, b.min_z, b.max_z), "edge", "edge")

    -- 2. models and husks: ray vs circle of r + r_other
    local exclude = opts.exclude or {}
    local function circle_t(cx, cz, other_r_tts)
        local big_r = r_tts + other_r_tts
        local fx, fz = ox - cx, oz - cz
        local half_b = fx * dx + fz * dz
        local c = fx * fx + fz * fz - big_r * big_r
        if c < 1e-6 then
            -- already overlapping or touching: contact at once when moving
            -- toward the centre, free when moving away
            if half_b < -1e-9 then
                return 0
            end
            return nil
        end
        local disc = half_b * half_b - c
        if disc < 0 then
            return nil
        end
        local t = -half_b - math.sqrt(disc)
        if t < 0 then
            return nil -- the circle is behind the mover
        end
        return t
    end
    for uid, u in pairs(State.units) do
        if uid ~= unit_id and not exclude[uid] and u.position then
            local cx, cz = Movement.xz(u.position)
            if cx and cz then
                consider(circle_t(cx, cz, Movement.to_tts(Movement.base_radius_of(u))), uid, "unit")
            end
        end
    end
    if State.husks then
        for hid, h in pairs(State.husks) do
            if not exclude[hid] and h.position then
                local hr
                if h.guid and h.guid ~= "" then
                    hr = Movement.base_radius_of(h)
                else
                    hr = (Placement and Placement.HUSK_BASE_RADIUS) or 0.4
                end
                local cx, cz = Movement.xz(h.position)
                if cx and cz then
                    consider(circle_t(cx, cz, Movement.to_tts(hr)), hid, "husk")
                end
            end
        end
    end

    -- 3. tall and short regions
    if best_t > 0 and Terrain and Terrain.first_region_contact then
        local t, entry = Terrain.first_region_contact({ ox, oz }, dx, dz, best_t, r_tts, KIND_TALL_OR_SHORT)
        if t ~= nil and entry then
            consider(t, entry.card_name or entry.guid, "terrain")
        end
    end

    if best_kind ~= nil then
        best_t = math.max(0, best_t - Movement.to_tts(0.001))
    end
    result.distance_inches = Movement.to_inches(best_t)
    result.stop_pos = { ox + dx * best_t, oy, oz + dz * best_t }
    result.blocker_id = best_id
    result.blocker_kind = best_kind
    return result
end

---The chat name of a forced-move stop's blocker: "the battlefield edge", a
---unit's card name, a husk's id or a terrain card name.
---@param stop table the forced_move_stop result
---@return string|nil
function Movement.forced_blocker_label(stop)
    if not stop or not stop.blocker_kind then
        return nil
    end
    if stop.blocker_kind == "edge" then
        return "the battlefield edge"
    end
    if stop.blocker_kind == "unit" then
        local u = State.units[stop.blocker_id]
        return (u and u.card_name) or tostring(stop.blocker_id)
    end
    return tostring(stop.blocker_id)
end

local FORCED_LINE_COLOR = { r = 0.7, g = 0.9, b = 1 }

-- =========================================================
-- S205 (Nar'Tak stage 8): Heavy
-- =========================================================
-- "Whenever a forced movement would affect this unit, it may ignore that
-- effect. (Pushing, pulling, placing, and swapping are forced movement
-- effects.)" Builder's ruling (plan ruling 11): no prompt -- a forced move
-- caused by an ENEMY's effect is always ignored, one caused by the unit's own
-- side always made. Only the movement is ignored; the rest of the effect (its
-- damage) still applies. The effect's controller is PASSED by every caller
-- (`opts.by`: a seat key, or the unit whose effect it is), never guessed from
-- the active player (a reaction, a retaliation, a spell cast in a window).
-- `by` nil = no gate (every production call passes it: spec/s205_heavy_spec.lua
-- F1 fences the call sites).

---The seat behind `by`: a seat key as is, a unit id read as its owner (its
---controller, through Entrap the Mind), else nil.
---@param by string|nil
---@return string|nil
local function _heavy_side(by)
    if by == "player1" or by == "player2" then
        return by
    end
    local u = type(by) == "string" and State.units[by] or nil
    return u and u.owner or nil
end

---Would a forced move of `unit_id` caused by `by`'s effect be ignored
---(Heavy, and `by` is the other side)? Read at the moment of the move (a
---lent or granted Heavy counts while the unit has it).
---@param unit_id string
---@param by string|nil a seat key or a unit id
---@return boolean
function Movement.heavy_ignores(unit_id, by)
    local unit = State.units[unit_id]
    local side = _heavy_side(by)
    if not unit or side == nil or side == unit.owner then
        return false
    end
    local lv = EffectRegistry and EffectRegistry.has_skill and EffectRegistry.has_skill(unit_id, "Heavy")
    return lv and true or false
end

---The line for an ignored forced move ("<card> is Heavy and ignores the
---push"), in chat and the game log. `noun`: push, pull, place or swap.
---@param unit_id string
---@param noun string
function Movement.heavy_note(unit_id, noun)
    local unit = State.units[unit_id]
    local line = tostring((unit and unit.card_name) or unit_id) .. " is Heavy and ignores the " .. tostring(noun)
    if printToAll then
        printToAll(line, FORCED_LINE_COLOR)
    end
    if GameLog and GameLog.note then
        pcall(GameLog.note, line)
    end
end

---The result a primitive returns for a move Heavy ignored: what a push
---blocked at 0 reports (moved = false, moved_inches = 0), plus `heavy`.
local function _heavy_result(unit_id, noun, requested)
    Movement.heavy_note(unit_id, noun)
    return { moved = false, heavy = true, requested_inches = requested, moved_inches = 0 }
end

---A §14.5 Swap of `unit_a` and `unit_b` by `by`'s effect: true (and the
---line) when one of the two is Heavy against `by` -- the whole swap then does
---not happen, both stay. Read by Amblis Transposition and Swap Spellbound
---before they write.
---@param unit_a string
---@param unit_b string
---@param by string|nil
---@return boolean
function Movement.heavy_blocks_swap(unit_a, unit_b, by)
    for _, id in ipairs({ unit_a, unit_b }) do
        if Movement.heavy_ignores(id, by) then
            Movement.heavy_note(id, "swap")
            return true
        end
    end
    return false
end

---Commit a forced slide at its stop: position, standee, the chat line when
---the stop clipped the request, engagement, on_move_resolved. Shared by
---force_push and force_pull. A stop of 0 writes nothing and fires nothing.
---@param unit table
---@param unit_id string
---@param stop table forced_move_stop result
---@param kind string "push" | "pull"
---@param requested_inches number
---@param puller_id string|nil S69 S2b: the unit doing a PULL, carried on the
---       payload with whether the two were engaged BEFORE the slide (see
---       Movement.force_pull). nil for a push and for an anonymous pull.
---@param continuations table|nil S268: `opts.continuations` of the caller --
---       carried on the payload; the caller drains it after the call returns.
---@return table
local function _commit_forced_move(unit, unit_id, stop, kind, requested_inches, puller_id, continuations)
    local label = Movement.forced_blocker_label(stop)
    local verb = (kind == "pull") and "pulled" or "pushed"
    local name = unit.card_name or unit_id
    local result = {
        requested_inches = requested_inches,
        moved_inches = stop.distance_inches,
        stopped_by = stop.blocker_id,
        stopped_kind = stop.blocker_kind,
    }
    if stop.distance_inches < 0.001 then
        result.moved = false
        if label and printToAll then
            printToAll(name .. " cannot be " .. verb .. " — blocked by " .. label, FORCED_LINE_COLOR)
        end
        return result
    end
    local dest = { stop.stop_pos[1], stop.stop_pos[2], stop.stop_pos[3] }

    -- S63 (CA-22): where the slide started, for the payload's `origin` -- a
    -- forced slide sweeps its base along the chord, so a Hazardous piece it
    -- crosses ticks (owner ruling, S63).
    local origin = _copy_xyz(unit.position)

    -- S69 S2b: "becomes engaged" needs the BEFORE reading, and this is the
    -- last line where `unit.position` is still the origin. Read off the
    -- geometry (Movement.is_nearby, the predicate Engagement.update applies),
    -- never the cached Engagement pairs, which are only as fresh as the last
    -- update somebody remembered to run.
    local was_engaged_with_puller = nil
    if puller_id ~= nil then
        was_engaged_with_puller = Movement.is_nearby(unit_id, puller_id)
    end

    -- De-alias: unit.position, the event payload's `destination`, and the
    -- returned `new_position` must each own their own table, or a later
    -- mutation of one silently mutates the others.
    unit.position = _copy_xyz(dest)

    local obj = getObjectFromGUID(unit.guid)
    if obj then
        obj.setPositionSmooth(dest)
        -- S188: the unlocked slide can topple the standee; stand it up again
        if Bridge and Bridge.upright_after_forced_move then
            Bridge.upright_after_forced_move()
        end
    end

    -- The clipped line only when the clip is visible (S62 review: a stop
    -- 0.0015" short of the request rounds to the same number).
    if label and printToAll and (requested_inches - stop.distance_inches) >= 0.05 then
        printToAll(
            name
                .. " "
                .. verb
                .. " "
                .. _fmt_inches(stop.distance_inches)
                .. '" of '
                .. _fmt_inches(requested_inches)
                .. '" — stopped by '
                .. label,
            FORCED_LINE_COLOR
        )
    end

    if Engagement and Engagement.update then
        Engagement.update()
    end

    Events.fire("on_move_resolved", {
        unit_id = unit_id,
        origin = origin,
        destination = _copy_xyz(dest),
        forced = true,
        force_type = kind,
        traversal = "base",
        stopped_by = stop.blocker_id,
        stopped_kind = stop.blocker_kind,
        puller_id = puller_id,
        was_engaged_with_puller = was_engaged_with_puller,
        -- S268: the caller's queue (nil = the synchronous forced shape).
        continuations = continuations,
    })

    result.moved = true
    result.new_position = _copy_xyz(dest)
    return result
end

---Distance in TTS units from a unit to an arbitrary position.
---@param unit_id string
---@param pos table {x,y,z}
---@return number distance in TTS units, or math.huge if unit not found
function Movement.distance_to_position(unit_id, pos)
    local unit = State.units[unit_id]
    if not unit then
        return math.huge
    end
    return Movement.distance(unit.position, pos)
end

---How far (inches) a push of `distance_inches` directly away from
---`away_from_pos` would really move `unit_id` now: the stop
---Movement.force_push would commit, read without moving anything. 0 when a
---base or an obstacle is right behind it. Heavy is not read here.
---@param unit_id string
---@param away_from_pos table
---@param distance_inches number
---@return number inches
function Movement.push_room(unit_id, away_from_pos, distance_inches)
    local unit = State.units[unit_id]
    if not unit or not unit.position or not away_from_pos then
        return 0
    end
    local ux, _, uz = _get_xyz(unit.position)
    local ax, _, az = _get_xyz(away_from_pos)
    local dx, dz = ux - ax, uz - az
    if dx * dx + dz * dz < 0.000001 then
        dx, dz = 1, 0
    end
    local stop = Movement.forced_move_stop(unit_id, dx, dz, distance_inches)
    return (type(stop) == "table" and tonumber(stop.distance_inches)) or 0
end

---Push a unit away from a point by UP TO a distance (game inches). S62
---(CA-17): the slide stops on contact -- Movement.forced_move_stop -- with
---the edge, a unit, a husk or a tall / short region, and says so in chat
---(*"<card> pushed 2.5" of 5" — stopped by <blocker>"* when the clip is at
---least 0.05", or *"<card> cannot be pushed — blocked by <blocker>"* when
---nothing moves, in which case nothing is written and no event fires).
---Updates engagement. Fires on_move_resolved with `stopped_by` /
---`stopped_kind`.
---@param unit_id string
---@param away_from_pos table Position to push away from
---@param distance_inches number Push distance in game inches
---@param opts table|nil S205: `{ by = <seat key or unit id> }` -- whose effect
--- pushes (Heavy ignores an enemy's: `{ moved = false, heavy = true,
--- moved_inches = 0 }`, nothing written, no event). S268:
--- `opts.continuations` -- a list the CALLER drains once this returns
--- (Events.drain_continuations); on_move_resolved carries it, so a Hazardous
--- tick / Trapjaw bite queues its async arm there and a lethal one's defeat
--- (Last Wail's offer included) completes before the caller goes on. Same for
--- force_pull and teleport_unit. Omitted: the synchronous shape (register D-5).
---@return table {moved=bool, new_position=table|nil, requested_inches, moved_inches, stopped_by, stopped_kind, heavy}
function Movement.force_push(unit_id, away_from_pos, distance_inches, opts)
    local unit = State.units[unit_id]
    if not unit then
        return { moved = false }
    end
    if Movement.heavy_ignores(unit_id, opts and opts.by) then
        return _heavy_result(unit_id, "push", distance_inches)
    end

    local ux, _, uz = _get_xyz(unit.position)
    local ax, _, az = _get_xyz(away_from_pos)
    local dx = ux - ax
    local dz = uz - az

    -- If unit is exactly at the source, pick an arbitrary direction
    if dx * dx + dz * dz < 0.000001 then
        dx, dz = 1, 0
    end

    local stop = Movement.forced_move_stop(unit_id, dx, dz, distance_inches)
    return _commit_forced_move(unit, unit_id, stop, "push", distance_inches, nil, opts and opts.continuations or nil)
end

---Pull a unit toward a point by UP TO a distance (game inches). Won't
---overshoot the target point minus the optional standoff; S62 (CA-17): the
---slide also stops on contact (Movement.forced_move_stop) -- a bystander
---between the two, a region, the edge, or the bearer's own base when no
---standoff is given -- and says so in chat. The three caps are a plain
---minimum: the standoff, when it is the nearer, is not an obstacle and prints
---no line. Updates engagement. Fires on_move_resolved.
---@param unit_id string
---@param toward_pos table Position to pull toward
---@param distance_inches number Pull distance in game inches
---@param min_distance_inches? number Standoff from toward_pos (default 0).
--- Skill-triggered pulls toward a unit pass r_a + r_b + 0.25 so the pulled
--- standee ends rim-to-rim with a visible gap instead of touching the bearer.
---@param opts? table S69 S2b: `{ puller_id = <unit_id> }` -- WHO pulls. Rides
--- the on_move_resolved payload as `puller_id`, with `was_engaged_with_puller`
--- (Movement.is_nearby read BEFORE the slide), for Trapjaw Chain's "becomes
--- engaged ... by being pulled BY IT". Omitted, the payload carries neither,
--- and Trapjaw reads that as "not pulled by the bearer". The one production
--- caller, the Pull skill (templates.lua `_do_pull_prompt`), passes it.
--- S205: `opts.by` -- whose effect pulls (Heavy, as Movement.force_push).
---@return table {moved=bool, new_position=table|nil, requested_inches, moved_inches, stopped_by, stopped_kind, heavy}
function Movement.force_pull(unit_id, toward_pos, distance_inches, min_distance_inches, opts)
    local unit = State.units[unit_id]
    if not unit then
        return { moved = false }
    end
    if Movement.heavy_ignores(unit_id, opts and opts.by) then
        return _heavy_result(unit_id, "pull", distance_inches)
    end

    local ux, _, uz = _get_xyz(unit.position)
    local tx, _, tz = _get_xyz(toward_pos)
    local dx = tx - ux
    local dz = tz - uz
    local len = math.sqrt(dx * dx + dz * dz)

    if len < 0.001 then
        return { moved = false }
    end

    -- Don't overshoot: cap pull distance at actual distance to target,
    -- minus the optional standoff (min_distance_inches).
    local min_tts = Movement.to_tts(min_distance_inches or 0)
    local max_pull_tts = math.max(0, len - min_tts)
    if max_pull_tts < 0.001 then
        return { moved = false, requested_inches = distance_inches, moved_inches = 0 }
    end
    local cap_inches = math.min(distance_inches, Movement.to_inches(max_pull_tts))

    local stop = Movement.forced_move_stop(unit_id, dx, dz, cap_inches)
    return _commit_forced_move(
        unit,
        unit_id,
        stop,
        "pull",
        distance_inches,
        opts and opts.puller_id or nil,
        opts and opts.continuations or nil
    )
end

---PLACE a unit at a destination (§14.5 Place: the Teleport skill, Telekinesis).
---S62 (CA-17): there must be ROOM for the base -- Movement.place_point_ok
---(fully on the battlefield, no model or husk, no tall / short region) -- or
---the place is REFUSED with that reason and nothing moves; the old centre
---clamp that let a base hang over the edge is gone. The path is not judged
---(a teleport has none). Updates engagement. Fires on_move_resolved.
---@param unit_id string
---@param destination table {x,y,z}
---@param opts table|nil S205: `{ by = <seat key or unit id> }` -- whose effect
--- places (Heavy ignores an enemy's place: `{ moved = false, heavy = true }`).
---@return table {moved=bool, new_position=table|nil, reason=string|nil, heavy=boolean|nil}
function Movement.teleport_unit(unit_id, destination, opts)
    local unit = State.units[unit_id]
    if not unit then
        return { moved = false }
    end
    if Movement.heavy_ignores(unit_id, opts and opts.by) then
        return _heavy_result(unit_id, "place", nil)
    end

    local ok, why = Movement.place_point_ok(unit_id, destination)
    if not ok then
        return { moved = false, reason = why }
    end
    local dest = _copy_xyz(destination)

    -- S63 (CA-22): a Place is a hop -- `traversal = "none"` -- so the
    -- Hazardous handler judges the landing point only; the origin still rides
    -- on the payload for any other reader.
    local origin = _copy_xyz(unit.position)

    -- De-alias: see the matching comment in _commit_forced_move.
    unit.position = _copy_xyz(dest)

    local obj = getObjectFromGUID(unit.guid)
    if obj then
        obj.setPositionSmooth(dest)
    end

    if Engagement and Engagement.update then
        Engagement.update()
    end

    Events.fire("on_move_resolved", {
        unit_id = unit_id,
        origin = origin,
        destination = _copy_xyz(dest),
        forced = true,
        force_type = "teleport",
        traversal = "none",
        -- S268: the caller's queue (opts.continuations; nil = synchronous).
        continuations = opts and opts.continuations or nil,
    })

    return { moved = true, new_position = _copy_xyz(dest) }
end
