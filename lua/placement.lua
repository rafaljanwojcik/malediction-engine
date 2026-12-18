-- Placement: setup-phase state machine for terrain and husk placement.
-- Depends on: Geometry, Terrain, State, Events, Config.

Placement = {}

---Lock a husk `frames` frames from now, unless it has been destroyed by then.
---S46 fix round 1 (F8): the new-game teardown destroys husks, and a deferred
---`setLock` on a dead handle from a later frame throws a CLR
---NullReferenceException that bypasses pcall (measured 2026-09-26, m1), while
---`isDestroyed()` is safe on it and answers true at once (m1, m3). So the
---deferred body asks `isDestroyed()` first and touches nothing else when it
---says yes. Mirrors `Bridge._lock_after_frames` (whose doc block says why not a
---GUID re-resolve); duplicated because placement's specs do not all load Bridge.
---@param obj table
---@param frames integer
local function _lock_after_frames(obj, frames)
    Wait.frames(function()
        local ok_d, dead = pcall(function()
            return obj.isDestroyed()
        end)
        if ok_d and dead == true then
            return
        end
        if obj.setLock then
            obj.setLock(true)
        end
    end, frames)
end

---Alias of `Config.PLACEMENT_AUTOCORRECT_TOLERANCE` (D13). The value lives in
---config.lua so bridge.lua's deploy clamp and movement.lua's move clamp can
---share it — placement.lua loads at build position 26 and cannot be the home
---for a constant modules 11 and 12 have to read. Kept as a field for external
---readers; engine code inside this file calls `Placement._tolerance()`, which
---re-reads Config on every call so a runtime change actually takes effect.
Placement.AUTOCORRECT_TOLERANCE = Config.PLACEMENT_AUTOCORRECT_TOLERANCE
Placement.HUSK_BASE_RADIUS = 0.4

---Live read of the auto-correct tolerance.
---@return number
function Placement._tolerance()
    return (Config and Config.PLACEMENT_AUTOCORRECT_TOLERANCE) or Placement.AUTOCORRECT_TOLERANCE or 0.5
end

-- TTS Nicknames don't always match the card_database.json `name` field.
-- Map alternate-spelling Nicknames seen in saves to their canonical card
-- name so CARD_DB lookups (skills + texture_variants regions) succeed.
-- Mirrors the alias map in scripts/extract_terrain_textures.py.
Placement.NICKNAME_ALIASES = {
    ["Noxious Fleshgarden"] = "Noxious Fleshgardens",
}
-- Rules cap: each player places at most this many terrain pieces, even if the
-- terrain bag holds more. Astarian Pathways ships 5; the rule book caps at 4
-- (the 5th piece stays in the tray as visual choice). Tune per-mod if needed.
Placement.PIECES_PER_PLAYER = 4
-- 3" minimum spacing between placed terrain pieces (rule). Used by validation
-- and by the keep-out visualization.
Placement.MIN_TERRAIN_SPACING = 3

---Minimum husk-to-husk separation (rule). RIM-to-rim per G6, like every other
---"within N inches" measurement in the game — see `husk_min_center_distance`.
---
---This used to be a file-LOCAL read only by the keep-out visualization while
---`validate_husk_placement` carried its own hardcoded `10`, and
---`project_husk_to_legal` a third copy (`10.01`). That is exactly how the
---overlay and the validator drifted apart. One constant, three readers.
Placement.HUSK_HUSK_DISTANCE = 10

---Minimum CENTRE-to-centre distance between two husks: the rim-to-rim rule
---plus BOTH bases' radii (10 + 2 x 0.4 = 10.8"). D11: the terrain 3" check was
---already rim-to-rim (`Geometry.polygon_min_distance` is edge-to-edge) while
---the husk check was raw centre-to-centre — and inconsistently so within one
---function, whose deployment-zone check DOES add HUSK_BASE_RADIUS.
---
---A function rather than a derived constant so it cannot go stale if either
---input is retuned at runtime.
---@return number
function Placement.husk_min_center_distance()
    return Placement.HUSK_HUSK_DISTANCE + 2 * Placement.HUSK_BASE_RADIUS
end

---Radius of the keep-out ring drawn round a placed husk during the husk stage:
---the line the NEW husk's BASE must stay outside (10.8 - 0.4 = 10.4"). Every
---red line of the husk stage reads the same way -- keep the base out of it --
---so the terrain regions are drawn on their own edges (owner, 2026-12-05).
---@return number
function Placement.husk_keepout_ring_radius()
    return Placement.husk_min_center_distance() - Placement.HUSK_BASE_RADIUS
end

---Relative tie band for the D3 large -> medium -> small ordering gate.
---
---Compared on AREA (scale x * scale z), so 0.30 here is ~16% on the linear
---scale. Chosen from the real shipped scales in `data/terrain_textures.json`,
---which put every terrain card's five pieces in three clean tiers
---(large 2.1-2.4, medium 1.6-1.8, small 1.0-1.15):
---
---  * it must be >= 0.247 to merge the WIDEST small cluster — Noxious
---    Fleshgardens ships smalls at 1.1524 / 1.05 / 0.9998, an area ratio of
---    0.753 between the smallest and largest "small". Below that the player is
---    told to eyeball a 13% linear difference between interchangeable pieces.
---  * it must be < 0.353 to keep the TIGHTEST medium/large pair distinct —
---    Astarian Pathways at 2.1176 / 1.7032 is an area ratio of 0.647. Above
---    that, medium-before-large stops being refused.
---
---0.30 sits in the middle of [0.247, 0.353) and satisfies all four cards.
Placement.SIZE_ORDER_TIE_BAND = 0.30

---Does this terrain region block a husk? (D10)
---
---Rules say husks go "outside obstacles" (`game_rules.md:433`) and define
---short = <1", tall = >=1" (`:81`, `:367-368`) — both are obstacles. The
---engine admitted only `tall`, so a husk could be locked inside a low wall.
---
---ONE predicate on purpose: `validate_husk_placement` and
---`_build_husk_keepout_lines` both call it, and when they carried separate
---copies of `region.kind == "tall"` the overlay lied about where a husk could
---go. Anything else (nil kind, "concealing", "difficult", ...) is
---pass-through and does not block.
---@param region table|nil
---@return boolean
function Placement._is_obstacle_region(region)
    if not region then
        return false
    end
    return region.kind == "tall" or region.kind == "short"
end

-- Default 4-piece stage list (large/medium/small/small) preserved for unit tests
-- that don't go through `set_terrain_count`. Live setup re-derives this from
-- the actual bag contents via `Placement.set_terrain_count(n)`.
Placement.DEFAULT_STAGES = {
    "terrain_size_large",
    "terrain_size_medium",
    "terrain_size_small_1",
    "terrain_size_small_2",
    "husks",
    "done",
}

---Build a fresh copy of the default stage list.
---
---A COPY, not the shared `DEFAULT_STAGES` table: every writer of
---`Placement.STAGES` today is a rebind (never an in-place `table.insert`), so
---aliasing would be safe right now -- but the invariant is unenforced, and a
---single future in-place edit would corrupt the defaults themselves and
---silently defeat `reset()`. Copying costs 6 array slots per reset.
---@return string[]
function Placement.default_stages()
    local out = {}
    for i, stage in ipairs(Placement.DEFAULT_STAGES) do
        out[i] = stage
    end
    return out
end

---Live stage list. `set_terrain_count` REBINDS this (and `_terrain_count`) as
---module state, so `Placement.reset()` must put both back or a later game
---inherits the previous one's terrain count -- see the comment on reset().
Placement.STAGES = Placement.default_stages()

---Recompute STAGES for `n` terrain pieces per player. Stages become
---`terrain_1` … `terrain_K` + `husks` + `done`, where K = min(n,
---PIECES_PER_PLAYER). Resets `placement.stage` to the first terrain stage so
---the flow is consistent whether or not the count was discovered before
---`start()` ran.
---@param n number
function Placement.set_terrain_count(n)
    n = math.max(1, math.floor(n or 1))
    local k = math.min(n, Placement.PIECES_PER_PLAYER)
    local stages = {}
    for i = 1, k do
        table.insert(stages, "terrain_" .. i)
    end
    table.insert(stages, "husks")
    table.insert(stages, "done")
    Placement.STAGES = stages
    Placement._terrain_count = k
    if State.placement then
        State.placement.stage = stages[1]
        State.placement._stage_placements = 0
    end
end

---Reset placement state to defaults (used at session start and from tests).
---
---S24 Stage 4: this used to leave `Placement.STAGES` and `Placement._terrain_count`
---at whatever `set_terrain_count` last rebound them to, then seed
---`State.placement.stage` FROM the stale list -- so "reset to defaults" quietly
---kept the previous game's terrain count.
---
---Not just a test artifact. `Placement.activate()` calls reset() and only
---re-derives the count `if count > 0` (placement.lua ~:1149), so a second game
---whose terrain trays read empty at that moment inherits the first game's
---STAGES. `ui.lua`'s `(Placement and Placement._terrain_count) or 4` has the
---same exposure -- a stale count shadows the fallback -- and `setup.lua` is a
---third reset() caller with no set_terrain_count() after it.
---
---Found by the busted --shuffle isolation work: `set_terrain_count` in one spec
---leaked into every later test in the file.
function Placement.reset()
    Placement.STAGES = Placement.default_stages()
    Placement._terrain_count = nil
    State.placement = {
        stage = Placement.STAGES[1],
        turn = 1,
        pending_drop = nil,
        skip_request = { p1 = false, p2 = false },
        -- S239: terrain pieces a seat placed ahead of the sub-stage count
        -- (answering a skip proposal after it had already placed this
        -- sub-stage's piece); see Placement._advance_turn.
        banked = { p1 = 0, p2 = 0 },
        _stage_placements = 0,
        -- Explicit rather than merely absent: `completed` is the reload guard
        -- in Placement.activate, so if reset() ever stopped clearing it a
        -- second real game could never place terrain at all.
        completed = false,
        -- The drop channel is SHUT until Placement.start() opens it. See
        -- Placement.drops_open() for why this exists: `stage` alone is not a
        -- usable gate because reset() and set_terrain_count() both write a
        -- terrain stage BEFORE the asynchronous D2 roll has been answered.
        -- Explicit `false` rather than absent so the field is present in the
        -- serialized table and a reload is never ambiguous.
        _drops_open = false,
        -- first_turn deliberately left unset: `_first_turn()` degrades to the
        -- initiative holder until the D2 roll-off writes it.
    }
    Placement._keepout_visible = false
    Placement._halos_visible = false
    -- A reset means no placement is in progress, so the four-corner keep-out
    -- arcs must not be left hanging over a board nobody is placing on. Safe
    -- inside activate(), which calls reset() and then start() -- start() puts
    -- them straight back up.
    if Bridge and Bridge.show_placement_keepout_zones then
        Bridge.show_placement_keepout_zones(false)
    end
    if Placement._register_event_handlers then
        Placement._register_event_handlers()
    end
end

---Resolve which player number (1 or 2) holds the initiative token, from
---`State.initiative` -- the ONE initiative field (G13; the dead
---`initiative_player` alias was removed in S66, G8).
---@return number
local function _initiative_turn()
    local key = State.initiative
    if key == "player2" or key == 2 then
        return 2
    end
    return 1
end

---Who leads terrain placement (D2). Rules `game_rules.md:73`/`:713`: a die
---roll decides, not initiative — and under the S25 Stage B setup reorder
---placement runs BEFORE the setup bid, so initiative genuinely does not exist
---yet at this point.
---
---`State.placement.first_turn` is written by `Placement._roll_first_turn` and
---is part of `State.placement`, which `state.lua` deep-copies wholesale, so it
---survives save/load with no serializer change.
---
---Falls back to `_initiative_turn()` when absent. That fallback is load
---bearing in two ways: it keeps every pre-D2 placement spec (and any restored
---save written before this field existed) behaving exactly as before, and it
---is what a `Bidding`-less build degrades to.
---@return number 1 or 2
local function _first_turn()
    local ft = State.placement and State.placement.first_turn
    if ft == 2 or ft == "player2" then
        return 2
    end
    if ft == 1 or ft == "player1" then
        return 1
    end
    return _initiative_turn()
end

---Hot-seat support: keep all "active player" indicators in sync with the
---engine's `State.placement.turn`. Mirrors into the canonical
---`State.active_player` (which the engine HUD's "P1 Turn"/"P2 Turn" indicator
---reads). Single-machine hot-seat uses one TTS seat for both players, so the
---HUD label is the cue.
---No-op when placement isn't active or HUD isn't available (test environment).
function Placement._set_tts_turn_indicator()
    if not State.placement or not State.placement.turn then
        return
    end
    local turn = State.placement.turn
    local pk = (turn == 2) and "player2" or "player1"
    -- Mirror into the engine's canonical active-player field; HUD reads this.
    State.active_player = pk
    -- TTS's own Turns.turn_color is NOT written (2026-12-15): on Tabletop
    -- Simulator 2.0 a turn colour puts a large "End Turn" button over the
    -- table although Turns are off, and a click on it does nothing the engine
    -- knows of. The HUD names the seat.
    -- Repaint the engine HUD so the "P1 Turn"/"P2 Turn" indicator updates.
    if UI_Engine and UI_Engine.update then
        pcall(function()
            UI_Engine.update()
        end)
    end
    -- Hot-seat: physically swap the human's seat (Player.changeColor) so the
    -- TTS camera pivots to the new active player's perspective. Reuses the
    -- same handoff that other phases (deploy/action) trigger via
    -- _on_pending_decision in main.lua.
    if Bridge and Bridge.switch_seat_for_player then
        pcall(function()
            Bridge.switch_seat_for_player(pk)
        end)
    end
end

---Start the placement flow. The roll-off winner goes first (D2).
function Placement.start()
    -- FIRST statement, deliberately. This is the single instant at which the
    -- placement state machine becomes real: before it, `Placement.activate`
    -- has already written a terrain stage into `State.placement.stage` and
    -- unlocked the tray pieces, but the D2 roll deciding who places first is
    -- still in flight. `Placement._handle_drop` refuses everything until this
    -- runs -- see Placement.drops_open().
    State.placement._drops_open = true
    -- S92 (owner ruling 2): a new game forgets every cached terrain probe.
    if Geometry and Geometry.clear_footprint_cache then
        Geometry.clear_footprint_cache()
    end
    State.placement.stage = Placement.STAGES[1]
    State.placement.turn = _first_turn()
    State.placement.pending_drop = nil
    State.placement.skip_request = { p1 = false, p2 = false }
    State.placement.banked = { p1 = 0, p2 = 0 }
    State.placement._stage_placements = 0
    Placement._set_tts_turn_indicator()
    -- Raise Bridge's four-corner keep-out arcs for the whole placement window
    -- (contract G3: the engine half of a rule ships with the UI half). Since
    -- D1 placement runs BEFORE the setup bid, so no deployment zone is
    -- assigned while pieces are dropped -- yet validate_terrain_placement and
    -- validate_husk_placement both reject all four Config.DEPLOYMENT_CORNERS.
    -- Without this the player meets those 6" keep-outs only by being refused.
    --
    -- Here rather than in Placement.activate() because activate() is
    -- asynchronous (the D2 terrain-order roll runs first) and start() is the
    -- single point where placement actually begins -- including for the
    -- callers that drive start() directly. Taken down in Placement.complete()
    -- and Placement.reset(). Guarded: many specs run without Bridge loaded.
    if Bridge and Bridge.show_placement_keepout_zones then
        Bridge.show_placement_keepout_zones(true)
    end
    Events.fire("on_placement_started", { stage = State.placement.stage, turn = State.placement.turn })
end

---Mark placement complete and fire the unblocking event. Also clears the
---tray and the empty terrain bags so they don't sit in the deploy zone.
function Placement.complete()
    State.placement.stage = "done"
    State.placement._activated = false
    -- Shut the drop channel with the same statement that ends placement, so
    -- the "done" stage and the closed channel can never disagree. main.lua's
    -- drop router already stops calling _handle_drop at stage == "done"; this
    -- is the half that survives someone loosening that gate.
    State.placement._drops_open = false
    -- Serialized (State.placement is deep-copied wholesale). Read by
    -- Placement.activate as the reload guard: under the S25 Stage B order,
    -- placement is already finished when a mid-mulligan / mid-bid reload
    -- re-raises setup_ready → Setup.commit_start_game → Phases.start_game,
    -- and a second activate() would Terrain.reset() every placed piece out of
    -- engine state while the physical pieces stay locked on the mat.
    State.placement.completed = true
    Placement._hide_keepout_lines()
    -- Take the four-corner keep-out arcs down BEFORE the event fires: the
    -- `on_placement_complete` listener chain repaints the board. Under the S25
    -- Stage B order that chain is the mulligan → setup bid continuation
    -- (`phases.lua:199` registers it as `activate`'s on_complete), and the bid
    -- is where the deployment corner is claimed — so the real per-player zone
    -- arcs go up two decisions later, not in this callback. Two zone overlays
    -- at once still reads worse than none, and the ordering is cheap to keep.
    -- (Bridge also self-suppresses once a zone is assigned; this is the
    -- explicit half of that belt-and-braces.)
    if Bridge and Bridge.show_placement_keepout_zones then
        Bridge.show_placement_keepout_zones(false)
    end
    Placement._destruct_unplaced_and_bags()
    Placement._show_contested_halos()
    Events.fire("on_placement_complete", {})
end

---Destroy any tray terrain pieces that weren't placed, plus the now-empty
---terrain bags. Idempotent: safe to call again — already-destroyed objects
---resolve to nil via getObjectFromGUID.
function Placement._destruct_unplaced_and_bags()
    if not getObjectFromGUID then
        return
    end
    local placed = {}
    for _, entry in ipairs(State.terrain_pieces or {}) do
        if entry.guid then
            placed[entry.guid] = true
        end
    end
    local function destruct_guid(g)
        if not g then
            return
        end
        local obj = getObjectFromGUID(g)
        if obj and obj.destruct then
            pcall(function()
                obj.destruct()
            end)
        end
    end
    for _, player_key in ipairs({ "player1", "player2" }) do
        local tray = State.terrain_trays[player_key] or {}
        for _, e in pairs(tray) do
            if e.guid and not placed[e.guid] then
                destruct_guid(e.guid)
            end
        end
        State.terrain_trays[player_key] = {}
    end
    if Placement.discover_terrain_bags then
        local b1, b2 = Placement.discover_terrain_bags()
        if b1 and b1.destruct then
            pcall(function()
                b1.destruct()
            end)
        end
        if b2 and b2.destruct then
            pcall(function()
                b2.destruct()
            end)
        end
    end
end

-- =========================================================
-- Vector-line visualization
--
-- Two independent layers share Global.setVectorLines:
--   * keep-out (transient): 3" rings around placed terrain during the
--     terrain stages, or the husk-stage no-go set (10" husk rings,
--     tall-terrain expansion, deployment-zone corner circles).
--   * contested halos (persistent): 1" alpha-50 rings around each placed
--     husk during gameplay, painted at Placement.complete and refreshed
--     on husk spawn/remove.
--
-- Because TTS only stores one line set globally, every show/hide writes
-- the union of currently-visible layers via _apply_lines().
-- =========================================================

local KEEPOUT_Y = 1.6
local KEEPOUT_COLOR = { 1, 0.35, 0.35 }
local KEEPOUT_THICKNESS = 0.12
-- The fill lies just above what the husk stands on and inside the husk's own
-- base, so the base covers it and is not tinted (owner's call). Measured live
-- 2026-12-11: the battlefield's top is y = 1.15 and a terrain piece is 0.10
-- thick.
local HALO_FILL_Y = 1.17
local HALO_FILL_Y_ON_TERRAIN = 1.27
local HALO_COLOR = { 1, 0.85, 0.2, 0.5 } -- gold, alpha 0.5 (off-terrain default)
local HALO_EDGE_THICKNESS = 0.08
local HALO_EDGE_ALPHA = 0.8 -- clearly stronger than the band, not a hard bright ring
local HALO_BAND_ALPHA = 0.35
-- The colour says what would happen in the end phase: gold = no unit is
-- near; green = a unit here can claim; red = units are here and none can (an
-- enemy is near too, or the unit is engaged, carries a relic, has Clumsy or
-- has no line of effect).
local HALO_RGB_CLAIM = { 0.3, 1, 0.4 }
local HALO_RGB_BLOCKED = { 1, 0.25, 0.2 }
local HALO_SEGMENTS = 36
local HUSK_KEEPOUT_SEGMENTS = 48

-- --- Deployment keep-out hatch ---------------------------------------------
-- The four corner keep-outs shipped as ONE thin amber polyline each, and the
-- 2026-08-09 table verification came back with "it reads as someone's
-- territory, not as forbidden ground -- grey it out with stripes, like the
-- forbidden part of terrain". The mod's terrain art does that with a grey wash
-- plus red diagonal stripes. Stripes went in; the 2026-08-10 look was
-- "they are better, but the whole AREA should be tinted dark grey" and "the
-- opacity of the stripes and greyed area should be higher".
--
-- TTS vector lines have NO fill, so the wash cannot be a polygon -- it is a
-- SECOND hatch field, of dark grey lines laid tight enough that adjacent
-- ribbons touch, run perpendicular to the red so the two read as "stripes on
-- a tint" rather than one muddled direction. Three fields, drawn bottom-up:
--
--   wash (grey, y 1.50)  ->  stripes (red, y 1.55)  ->  boundary arc (y 1.55)
--
-- Order is load-bearing twice over: TTS draws one global line set in ARRAY
-- ORDER, and the y values back the order up. Everything clears the mat and
-- terrain tops (y = 1.15) by at least 0.35", so nothing z-fights, and the
-- whole stack stays inside the 0.25-0.45" band the other overlays already
-- occupy -- a layer floating higher would parallax off the board at an
-- oblique camera angle.
--
-- SPACING AND THICKNESS. A ribbon of width T covers T/2 either side of its
-- centreline, so two ribbons T apart share an edge exactly:
--     wash   0.5" thick / 0.5" spacing  -> 0.25 + 0.25 = 0.5 = the gap. Abuts.
-- Exactly abutting, NOT overlapping: the wash is translucent, so an overlap
-- band would composite twice (0.78 -> 0.95) and stripe the "fill" it is
-- supposed to flatten. Fewer, thicker lines beat many thin ones here -- 0.5"
-- is the coarsest spacing that still closes, and it is what keeps the count
-- at 52 instead of the ~136 a 0.25" wash would cost.
--     stripes 0.09" thick / 0.9" spacing -> 10% duty cycle.
-- 0.18" was the first shipped value and read as too heavy at the table
-- (live, 2026-08-10: "stripes should be 50% narrower"). The earlier worry that
-- 0.09" would vanish was measured against BARE BOARD; over the 0.78-alpha wash
-- at alpha 0.95 a hairline still reads, because the contrast it needs now comes
-- from the tint under it rather than from stone texture. 0.9" spacing stays
-- clear of the 0.8" standee base either way, so a stripe never hides exactly
-- under a model.
--
-- OPACITY. Wash 0.78: clearly darker than bare board, but 22% of the terrain
-- art still reads through, so the wedge does not become an opaque hole in a
-- board the player still has to reason about. Stripes 0.95: at 0.5 they
-- composite with the dark wash into a muddy maroon. Arc 1.0: the boundary is
-- where legality flips, it is one line per corner, and it costs nothing to
-- make it the crispest thing in the layer.
--
-- COUNT MATTERS: TTS holds ONE global line set and every overlay shares it
-- (see the block comment above), so each field is hard-capped at
-- 2 * max_lines + 1 candidates per corner no matter what radius or spacing it
-- is handed. Measured at the shipped tuning: wash 15/15/11/11 = 52, stripes
-- 9/9/6/6 = 30, 4 arcs -> 86 lines for the whole corner layer (was 34). The
-- caps are not binding today (12 and 7 candidates per side); they exist so a
-- future retune cannot quietly turn one overlay into three hundred lines.
local ZONE_HATCH_Y = 1.55
local ZONE_WASH_Y_DROP = 0.05 -- wash sits this far under the stripes
local ZONE_ARC_COLOR = { 0.62, 0.62, 0.66, 1 } -- grey: "not yours to use"
local ZONE_WASH_COLOR = { 0.16, 0.16, 0.19, 0.78 } -- dark grey area tint
local ZONE_HATCH_COLOR = { 0.9, 0.12, 0.12, 0.95 } -- red diagonal stripes
local ZONE_ARC_THICKNESS = 0.2
local ZONE_HATCH_THICKNESS = 0.09
local ZONE_WASH_THICKNESS = 0.5
-- No step count here: the boundary arc's resolution comes from
-- Bridge.corner_arc_points along with the rest of the corner geometry.
local ZONE_HATCH_SPACING = 0.9
local ZONE_WASH_SPACING = 0.5
-- Chords shorter than this are the near-tangent slivers at the ends of the
-- sweep; they read as specks and cost a line each. The wash keeps almost all
-- of them: its "specks" are 0.5"-wide blobs that fill the corner tip, and
-- dropping them left a visible untinted notch at the board corner.
local ZONE_HATCH_MIN_LENGTH = 0.35
local ZONE_WASH_MIN_LENGTH = 0.02
local ZONE_HATCH_MAX_STRIPES = 16
local ZONE_WASH_MAX_LINES = 20

-- The keep-out ring for "within `distance` of this polygon": the polygon's
-- true outward offset (Geometry.offset_polygon), which is where the terrain
-- validator's edge-to-edge test (polygon_min_distance) starts accepting. The
-- husk stage no longer grows its obstacle regions: it draws them on their own
-- edges, the line a husk's base must stay outside (`_build_husk_keepout_lines`).
--
-- S98: this used to push each vertex `distance` radially from the centroid.
-- That keeps a convex vertex the right distance from its own corner but cuts
-- in BETWEEN vertices -- on a 12" x 1" piece the ring crossed the long edge's
-- midline 0.25" out, not 3" -- so the overlay drew legal ground where the
-- validator refuses a drop.
--
-- When offset_polygon refuses (nil -- a hand-traced region's sharp jags, 17 of
-- the 69 authored regions at table scale), S98 round 4 traces the TRUE
-- dilation instead (Geometry.dilation_rings): the owner saw those rings drawn
-- as the bounding box, "plain rectangles" around a curved wall. The box stays
-- only as the last resort when nothing can be traced (it is a superset, so it
-- can only forbid more than the validator does, never less).
---@return table[] rings { {{x,z}, ...}, ... }
local function _dilated_rings(poly, distance)
    if type(poly) ~= "table" or #poly < 3 then
        return {}
    end
    local grown = Geometry and Geometry.offset_polygon and Geometry.offset_polygon(poly, distance)
    if grown and #grown >= 3 then
        return { grown }
    end
    local traced = Geometry and Geometry.dilation_rings and Geometry.dilation_rings(poly, distance)
    if traced and #traced > 0 then
        return traced
    end
    local min_x, min_z, max_x, max_z = math.huge, math.huge, -math.huge, -math.huge
    for _, v in ipairs(poly) do
        min_x, max_x = math.min(min_x, v[1]), math.max(max_x, v[1])
        min_z, max_z = math.min(min_z, v[2]), math.max(max_z, v[2])
    end
    return {
        {
            { min_x - distance, min_z - distance },
            { max_x + distance, min_z - distance },
            { max_x + distance, max_z + distance },
            { min_x - distance, max_z + distance },
        },
    }
end

local function _circle_polyline(cx, cz, radius, segments, y)
    local pts = {}
    for i = 0, segments do
        local a = (i / segments) * 2 * math.pi
        table.insert(pts, { cx + radius * math.cos(a), y, cz + radius * math.sin(a) })
    end
    return pts
end

---Append `ring` ({{x, z}, ...}) to `into` as one closed keep-out line.
local function _append_ring(into, ring, color, thickness, y)
    if type(ring) ~= "table" or #ring < 3 then
        return
    end
    local points = {}
    for _, p in ipairs(ring) do
        table.insert(points, { p[1], y, p[2] })
    end
    -- Close the polygon explicitly (some TTS versions ignore `loop`).
    table.insert(points, { ring[1][1], y, ring[1][2] })
    table.insert(into, {
        points = points,
        color = color,
        thickness = thickness,
        rotation = { 0, 0, 0 },
        loop = true,
        square = false,
    })
end

---The keep-out line(s) of `poly` grown by `distance`: one per ring (a traced
---concave region can have a hole ring as well). Appended to `into`.
local function _polygon_lines(into, poly, distance, color, thickness, y)
    for _, expanded in ipairs(_dilated_rings(poly, distance)) do
        _append_ring(into, expanded, color, thickness, y)
    end
    return into
end

local function _circle_line(cx, cz, radius, segments, color, thickness, y)
    return {
        points = _circle_polyline(cx, cz, radius, segments, y),
        color = color,
        thickness = thickness,
        rotation = { 0, 0, 0 },
        loop = true,
        square = false,
    }
end

---Clip the parameter interval [t0, t1] to the half-plane `a + b * t >= 0`.
---
---Returns nil (not an empty interval) when the constraint rejects the whole
---line, so the caller stops testing rather than carrying a negative-length
---segment through five more constraints and emitting an inverted chord.
---@param t0 number
---@param t1 number
---@param a number constant term
---@param b number coefficient of t
---@return number|nil t0, number|nil t1
local function _clip_half_plane(t0, t1, a, b)
    if math.abs(b) < 1e-9 then
        -- Parallel to the boundary: the whole line is in or out.
        if a < 0 then
            return nil
        end
        return t0, t1
    end
    local hit = -a / b
    if b > 0 then
        return math.max(t0, hit), t1
    end
    return t0, math.min(t1, hit)
end

---One field of parallel chords filling a corner's quarter-disc: every chord
---clipped against the circle, the two quadrant edges and the four tile edges.
---Both the red stripes and the grey wash are built from this -- they differ
---only in direction, spacing, colour and thickness -- so there is exactly one
---copy of the six-half-plane clip. See THE CLIPPING CONTRACT on
---`Placement.build_keepout_hatch`.
---
---`cfg.inset` shrinks all six half-planes AND the disc by that many inches
---before clipping. A TTS vector line is a ribbon of finite width: its painted
---footprint reaches half its thickness sideways from the centreline and, with
---rounded caps, half its thickness past each endpoint. A 0.09" hairline could
---ignore that; a 0.5"-wide wash cannot, because 0.25" of dark grey spilling
---past the arc paints "forbidden" onto ground a drop is perfectly legal on --
---the exact lie the clipping contract exists to prevent. Inset by half the
---thickness and the PAINTED edge lands on the boundary instead of the
---centreline.
---@param cx number corner x (TTS world)
---@param cz number corner z (TTS world)
---@param radius number quarter-disc radius in inches
---@param bounds table battlefield tile { min_x, max_x, min_z, max_z }
---@param dir table { dx, dz } unit chord direction in the XZ plane
---@param cfg table { spacing, color, thickness, y, min_length, max_lines, inset }
---@return table[] vector lines
local function _hatch_field(cx, cz, radius, bounds, dir, cfg)
    local dx, dz = dir[1], dir[2]
    local nx, nz = -dz, dx -- unit normal: the chord-to-chord offset direction
    local ix, iz = Bridge.corner_inward_signs(cx, cz)
    local inset = cfg.inset or 0
    local r = radius - inset
    local lines = {}
    if r <= 0 then
        return lines
    end
    local steps = math.min(math.ceil(r / cfg.spacing), cfg.max_lines)

    for k = -steps, steps do
        local s = k * cfg.spacing
        local half = r * r - s * s
        if half > 0 then
            half = math.sqrt(half)
            -- p(t) = corner + s * n + t * d, clipped from the circle's chord.
            local ox, oz = s * nx, s * nz
            local t0, t1 = -half, half
            local constraints = {
                { ox * ix - inset, dx * ix }, -- quadrant edge, x
                { oz * iz - inset, dz * iz }, -- quadrant edge, z
                { cx + ox - bounds.min_x - inset, dx },
                { bounds.max_x - (cx + ox) - inset, -dx },
                { cz + oz - bounds.min_z - inset, dz },
                { bounds.max_z - (cz + oz) - inset, -dz },
            }
            for _, c in ipairs(constraints) do
                if not t0 then
                    break
                end
                t0, t1 = _clip_half_plane(t0, t1, c[1], c[2])
            end
            if t0 and (t1 - t0) >= cfg.min_length then
                table.insert(lines, {
                    points = {
                        { cx + ox + t0 * dx, cfg.y, cz + oz + t0 * dz },
                        { cx + ox + t1 * dx, cfg.y, cz + oz + t1 * dz },
                    },
                    color = cfg.color,
                    thickness = cfg.thickness,
                    rotation = { 0, 0, 0 },
                })
            end
        end
    end
    return lines
end

---Hatched keep-out wedge for one deployment corner: a dark grey wash, red
---45 degrees stripes across it, and a grey boundary arc on top.
---
---THE CLIPPING CONTRACT (what `placement_spec` pins): every chord endpoint, in
---BOTH fields, lies inside the quarter-disc AND inside the battlefield tile. A
---chord is straight, so it has to be cut against six half-planes -- circle,
---two quadrant edges, four tile edges -- and dropping any one of them paints
---"forbidden" over ground where a drop is perfectly legal. That is the same
---class of lie as an overlay that omits a region the validator rejects, and it
---binds the wash harder than the stripes because the wash is the field that
---covers area. `_hatch_field` owns the clip; see the `inset` note there for
---why a 0.5"-wide ribbon has to be cut short of the boundary, not on it.
---
---Both fields share ONE world-space direction each (+x+z for the stripes,
----x+z for the wash) rather than mirroring per corner, so the four wedges read
---as one hatch field across the table instead of four unrelated chevrons. The
---cost is that the corners whose diagonal runs ALONG the stripes get 9 of them
---and the other two get 6 (and the wash, being perpendicular, splits the other
---way at 11 / 15) -- but those are the DIAGONAL-OPPOSITE pairs
---(`bidding.lua`), so each player's own two corners always match, and the
---layer as a whole is symmetric under the 180 degrees rotation that separates
---the two seats.
---
---The boundary arc and the quadrant the chords are clipped to both come from
---`Bridge.corner_arc_points` / `Bridge.corner_inward_signs`, the same geometry
---the per-player assigned-zone arcs are struck from -- see the note there.
---This file kept its own copy until the corner anchors were retuned and the
---two nearly drifted apart.
---@param cx number corner x (TTS world)
---@param cz number corner z (TTS world)
---@param radius number keep-out radius in inches
---@param opts table|nil { y, wash_y, spacing, wash_spacing, arc_color, hatch_color, wash_color, bounds }
---@return table[] vector lines -- wash first, then stripes, boundary arc last
function Placement.build_keepout_hatch(cx, cz, radius, opts)
    opts = opts or {}
    local y = opts.y or ZONE_HATCH_Y
    local bounds = opts.bounds or (Config and Config.BATTLEFIELD_BOUNDS)
    bounds = bounds or { min_x = -15, max_x = 15, min_z = -15, max_z = 15 }

    local diag = 1 / math.sqrt(2)
    local lines = {}

    -- 1. The wash, FIRST and lowest, so both the stripes and the arc land on
    --    top of it rather than being painted over by it.
    for _, ln in
        ipairs(_hatch_field(cx, cz, radius, bounds, { -diag, diag }, {
            spacing = opts.wash_spacing or ZONE_WASH_SPACING,
            color = opts.wash_color or ZONE_WASH_COLOR,
            thickness = ZONE_WASH_THICKNESS,
            y = opts.wash_y or (y - ZONE_WASH_Y_DROP),
            min_length = ZONE_WASH_MIN_LENGTH,
            max_lines = ZONE_WASH_MAX_LINES,
            inset = ZONE_WASH_THICKNESS / 2,
        }))
    do
        table.insert(lines, ln)
    end

    -- 2. The red stripes, running across the wash.
    for _, ln in
        ipairs(_hatch_field(cx, cz, radius, bounds, { diag, diag }, {
            spacing = opts.spacing or ZONE_HATCH_SPACING,
            color = opts.hatch_color or ZONE_HATCH_COLOR,
            thickness = ZONE_HATCH_THICKNESS,
            y = y,
            min_length = ZONE_HATCH_MIN_LENGTH,
            max_lines = ZONE_HATCH_MAX_STRIPES,
            inset = ZONE_HATCH_THICKNESS / 2,
        }))
    do
        table.insert(lines, ln)
    end

    -- 3. The boundary arc LAST, so the edge -- the only line here that says
    --    where legality actually flips -- stays crisp over both fields.
    table.insert(lines, {
        points = Bridge.corner_arc_points(cx, cz, radius, y, bounds),
        color = opts.arc_color or ZONE_ARC_COLOR,
        thickness = ZONE_ARC_THICKNESS,
        rotation = { 0, 0, 0 },
    })
    return lines
end

---Is the four-corner keep-out layer up?
---
---Mirrors Bridge's own gate (`_placement_keepout_zones_visible` AND no zone
---assigned) rather than `Placement._keepout_visible`, because the corners are
---shown for the WHOLE placement window, not just while a piece is held --
---and they must yield the instant the bid hands out real zones, or the hatch
---would paint over the per-player arcs.
---@return boolean
function Placement._zone_keepout_visible()
    if not (Bridge and Bridge._placement_keepout_zones_visible) then
        return false
    end
    if Bridge._zone_id_for then
        if Bridge._zone_id_for("player1") or Bridge._zone_id_for("player2") then
            return false
        end
    end
    return true
end

---Hatch every deployment corner. Reads `Config` live so it follows any
---retune of the corner anchors or the zone radius.
---@return table[]
function Placement._build_zone_keepout_lines()
    local lines = {}
    for _, corner in ipairs((Config and Config.DEPLOYMENT_CORNERS) or {}) do
        for _, ln in ipairs(Placement.build_keepout_hatch(corner[1], corner[3], Config.DEPLOYMENT_ZONE_RADIUS)) do
            table.insert(lines, ln)
        end
    end
    return lines
end

---Build keep-out lines for the terrain stages: 3" rings around placed terrain.
---@return table[]
function Placement._build_terrain_keepout_lines()
    local lines = {}
    for _, entry in ipairs(State.terrain_pieces or {}) do
        if entry.footprint and entry.footprint.polygons then
            for _, poly in ipairs(entry.footprint.polygons) do
                _polygon_lines(lines, poly, Placement.MIN_TERRAIN_SPACING, KEEPOUT_COLOR, KEEPOUT_THICKNESS, KEEPOUT_Y)
            end
        end
    end
    return lines
end

---Build keep-out lines for the husks stage: husk-husk rings + expanded
---rings around each authored obstacle region of every terrain piece. Mirrors
---two of the three rejection paths in `validate_husk_placement`; the region
---filter here and the one in that function are the SAME predicate
---(`_is_obstacle_region`) precisely so the overlay cannot tell the player they
---may drop where the validator will refuse them. Pass-through areas are
---omitted — husks may sit on plain ground. Deployment-zone exclusion is left
---to Bridge's four-corner keep-out layer
---(`Bridge.show_placement_keepout_zones`, raised in `Placement.start` and
---dropped in `Placement.complete`/`reset`) so we don't paint over it.
---
---It is NOT the per-player deployment-zone arcs any more: since D1 placement
---runs BEFORE the setup bid, so no zone is assigned while pieces are being
---dropped and `Bridge._deployment_zone_outline` returns nil for both players.
---The keep-out layer is what shows all four corners during that window.
---
---Every line here is where the new husk's BASE must stay outside (owner,
---2026-12-05: "it should be 1:1 where impassable parts are"). The rules and the
---validator are unchanged -- a base may not overlap an obstacle region, and
---husks keep 10" rim-to-rim -- only the drawing reads the base, not the centre:
---  * an obstacle region is drawn on its own edges. It used to be grown by
---    HUSK_BASE_RADIUS (the line a CENTRE must stay outside), so a husk whose
---    base sat inside the line was still legal, and the line promised the
---    player less ground than they had;
---  * a placed husk's ring is `husk_keepout_ring_radius()` (10.4"), the
---    centre threshold 10.8" less the new husk's own base radius.
---@return table[]
function Placement._build_husk_keepout_lines()
    local lines = {}
    for _, husk in pairs(State.husks or {}) do
        if husk.position then
            local cx, cz = husk.position[1], husk.position[3]
            table.insert(
                lines,
                _circle_line(
                    cx,
                    cz,
                    Placement.husk_keepout_ring_radius(),
                    HUSK_KEEPOUT_SEGMENTS,
                    KEEPOUT_COLOR,
                    KEEPOUT_THICKNESS,
                    KEEPOUT_Y
                )
            )
        end
    end
    for _, entry in ipairs(State.terrain_pieces or {}) do
        if entry.regions then
            for _, region in ipairs(entry.regions) do
                if Placement._is_obstacle_region(region) and region.polygon and #region.polygon >= 3 then
                    _append_ring(lines, region.polygon, KEEPOUT_COLOR, KEEPOUT_THICKNESS, KEEPOUT_Y)
                end
            end
        end
    end
    return lines
end

---What the ring round a husk should say now: "claim" when a unit could claim
---it if the end phase came, "blocked" when units are near it and none could,
---"idle" when no unit is near. Reads the claim rule itself
---(Endgame.can_claim_relic), so the ring and the end phase cannot disagree.
---@param husk_id string
---@return string state "idle" | "claim" | "blocked"
function Placement.husk_halo_state(husk_id)
    if not (Endgame and Endgame.can_claim_relic) then
        return "idle"
    end
    local near = false
    for uid, unit in pairs(State.units or {}) do
        if not (unit.health and unit.health <= 0) then
            local ok, res = pcall(Endgame.can_claim_relic, uid, husk_id)
            if ok and type(res) == "table" then
                if res.valid then
                    return "claim"
                end
                local far = res.reason == "unit too far from husk" and not res.no_loe
                if not far and res.reason ~= "husk not found" and res.reason ~= "husk is not active" then
                    near = true
                end
            end
        end
    end
    return near and "blocked" or "idle"
end

---Build the persistent 1"-radius contested halo around each placed husk.
---Drawn at alpha 0.5 normally; bumped to alpha 0.8 when the husk sits on
---top of a terrain piece's footprint, where the textured art darkens the
---ring and the lower opacity becomes hard to see.
---@return table[]
function Placement._build_contested_halo_lines()
    local lines = {}
    -- Halo radius = base radius + 1" claim range. Rules §12 measures
    -- "nearby a husk (within 1\")" rim-to-rim, not center-to-center, so a
    -- ring at HUSK_CLAIM_RANGE alone would underdraw by HUSK_BASE_RADIUS.
    for husk_id, husk in pairs(State.husks or {}) do
        -- S113: per husk, the claim check's own radius (Endgame.husk_radius).
        local hr = (Endgame and Endgame.husk_radius and Endgame.husk_radius(husk)) or Placement.HUSK_BASE_RADIUS or 0.4
        local r = hr + (Config.HUSK_CLAIM_RANGE or 1)
        if husk.position then
            local cx, cz = husk.position[1], husk.position[3]
            -- Prefer the live TTS object position so the halo stays
            -- centered on the visible base after physics settle / model
            -- origin offsets. Recorded `husk.position` is the drop
            -- position, which can drift slightly once setLock takes hold.
            if husk.guid and getObjectFromGUID then
                local ok, obj = pcall(getObjectFromGUID, husk.guid)
                if ok and obj and obj.getPosition then
                    local ok2, lp = pcall(function()
                        return obj.getPosition()
                    end)
                    if ok2 and lp then
                        cx = lp.x or lp[1] or cx
                        cz = lp.z or lp[3] or cz
                    end
                end
            end
            local on_terrain = false
            for _, entry in ipairs(State.terrain_pieces or {}) do
                if
                    entry.footprint
                    and Geometry.circle_overlaps_footprint({ cx, cz }, Placement.HUSK_BASE_RADIUS, entry.footprint)
                then
                    on_terrain = true
                    break
                end
            end
            local rgb = HALO_COLOR
            local state = Placement.husk_halo_state(husk_id)
            if state == "claim" then
                rgb = HALO_RGB_CLAIM
            elseif state == "blocked" then
                rgb = HALO_RGB_BLOCKED
            end
            -- On terrain art the band needs a little more to show at all.
            local band_alpha = on_terrain and (HALO_BAND_ALPHA + 0.13) or HALO_BAND_ALPHA
            local band = { rgb[1], rgb[2], rgb[3], band_alpha }
            local edge = { rgb[1], rgb[2], rgb[3], HALO_EDGE_ALPHA }
            -- A line is drawn centred on its radius: pull each one in by half
            -- its width so the edge's OUTER rim sits exactly on the range and
            -- the band fills the space inside it.
            -- The band fills the whole circle, under the husk too (owner's
            -- call): one wide line at half the radius. Its closing point is
            -- dropped: `loop` closes the ring, and the repeated point made a
            -- zero-length segment that TTS drew as a darker seam.
            local fill_y = on_terrain and HALO_FILL_Y_ON_TERRAIN or HALO_FILL_Y
            local band_line = _circle_line(cx, cz, r / 2, HALO_SEGMENTS, band, r, fill_y)
            table.remove(band_line.points)
            table.insert(lines, band_line)
            table.insert(
                lines,
                _circle_line(
                    cx,
                    cz,
                    r - HALO_EDGE_THICKNESS / 2,
                    HALO_SEGMENTS,
                    edge,
                    HALO_EDGE_THICKNESS,
                    fill_y + 0.01
                )
            )
        end
    end
    return lines
end

---Active line set Placement contributes to the global vector-line channel.
---Pulled by `Bridge._render_overlays` so Placement's lines compose with
---bid-zone outlines, deployment-zone arcs, movement rings, etc. instead of
---clobbering them.
---@return table[]
function Placement._render_active_lines()
    local out = {}
    if Placement._halos_visible then
        for _, ln in ipairs(Placement._build_contested_halo_lines()) do
            table.insert(out, ln)
        end
    end
    if Placement._keepout_visible then
        local stage = State.placement and State.placement.stage
        local keep = (stage == "husks") and Placement._build_husk_keepout_lines()
            or Placement._build_terrain_keepout_lines()
        for _, ln in ipairs(keep) do
            table.insert(out, ln)
        end
    end
    -- The four corner wedges. NOT gated on `_keepout_visible`: they are up for
    -- the whole placement window, the same window Bridge's arcs use.
    if Placement._zone_keepout_visible() then
        for _, ln in ipairs(Placement._build_zone_keepout_lines()) do
            table.insert(out, ln)
        end
    end
    return out
end

local function _apply_lines()
    -- Compose with Bridge's overlay channel so deployment-zone arcs, bid-zone
    -- outlines, etc. stay visible under our keep-out rings and halos. Bridge
    -- pulls Placement._render_active_lines() inside _render_overlays.
    if Bridge and Bridge._render_overlays then
        Bridge._render_overlays()
    elseif Global and Global.setVectorLines then
        Global.setVectorLines(Placement._render_active_lines())
    end
end

---Paint keep-out rings appropriate to the current placement stage. Called
---when a tray piece (terrain or husk) is picked up. No-op outside placement
---or when Global isn't available (test environment).
function Placement._show_keepout_lines()
    if not Global or not Global.setVectorLines then
        return
    end
    Placement._keepout_visible = true
    _apply_lines()
end

---Clear keep-out rings. Halos (if visible) remain. Called on
---confirm/cancel/snap-back/complete.
function Placement._hide_keepout_lines()
    if not Global or not Global.setVectorLines then
        return
    end
    Placement._keepout_visible = false
    _apply_lines()
end

---Paint persistent 1" contested-area halos around each placed husk.
---Called from `Placement.complete` and refreshed on husk spawn/remove.
function Placement._show_contested_halos()
    if not Global or not Global.setVectorLines then
        return
    end
    Placement._halos_visible = true
    _apply_lines()
end

---Clear contested-area halos. Keep-out (if visible) remains.
function Placement._hide_contested_halos()
    if not Global or not Global.setVectorLines then
        return
    end
    Placement._halos_visible = false
    _apply_lines()
end

---Re-emit the line set if halos are currently visible. Called from
---`on_husk_spawned` / `on_husk_removed` so per-husk rings update live.
function Placement._refresh_contested_halos()
    if Placement._halos_visible then
        _apply_lines()
    end
end

-- Keep halos in sync with State.husks lifecycle. Re-registered in
-- Placement.reset so spec setup (Events.reset → Placement.reset) recovers
-- the subscriptions.
function Placement._register_event_handlers()
    if not (Events and Events.on) then
        return
    end
    -- The ring's colour follows the units: repaint when one moves, arrives,
    -- dies or ends its activation, and when the phase changes.
    -- Written out one by one, with literal event names: s198's census of
    -- handlers refuses a registration through a variable name.
    local function repaint()
        pcall(Placement._refresh_contested_halos)
    end
    if Events.off then
        Events.off("placement_halo_spawn")
        Events.off("placement_halo_remove")
        Events.off("placement_halo_move")
        Events.off("placement_halo_deploy")
        Events.off("placement_halo_defeat")
        Events.off("placement_halo_activation_end")
        Events.off("placement_halo_phase")
    end
    Events.on("on_move_resolved", repaint, { source_id = "placement_halo_move", priority = 9 })
    Events.on("on_unit_deployed", repaint, { source_id = "placement_halo_deploy", priority = 9 })
    Events.on("on_unit_defeated", repaint, { source_id = "placement_halo_defeat", priority = 9 })
    Events.on("on_activation_end", repaint, { source_id = "placement_halo_activation_end", priority = 9 })
    Events.on("on_phase_change", repaint, { source_id = "placement_halo_phase", priority = 9 })
    Events.on("on_husk_spawned", function()
        Placement._refresh_contested_halos()
    end, { source_id = "placement_halo_spawn", priority = 1 })
    Events.on("on_husk_removed", function()
        Placement._refresh_contested_halos()
    end, { source_id = "placement_halo_remove", priority = 1 })
end

Placement._register_event_handlers()

---Internal: index of current stage in STAGES.
---@return number
function Placement._stage_index()
    for i, s in ipairs(Placement.STAGES) do
        if s == State.placement.stage then
            return i
        end
    end
    return 1
end

---Number of placements that complete the current stage: 4 husks, or one
---terrain piece per seat. S239: a skip no longer takes a seat out of terrain
---placement (it is only a proposal, see Placement.request_skip), so a terrain
---sub-stage always needs both seats' pieces.
---@return number
function Placement._placements_needed_in_stage()
    local stage = State.placement.stage
    if stage == "husks" then
        return 4
    end
    return 2
end

---"p1" / "p2" for a turn number or a player key.
local function _seat_key(x)
    return (x == 2 or x == "player2" or x == "p2") and "p2" or "p1"
end

local function _other_key(k)
    return (k == "p1") and "p2" or "p1"
end

---Is `stage` one of the terrain sub-stages (not husks, not done, not nil)?
local function _is_terrain_stage(stage)
    return type(stage) == "string" and stage ~= "husks" and stage ~= "done"
end

---How many terrain sub-stages this game has (each seat places one piece per
---sub-stage): the STAGES entries before "husks".
---@return number
function Placement._terrain_stage_count()
    local n = 0
    for _, s in ipairs(Placement.STAGES) do
        if s == "husks" or s == "done" then
            break
        end
        n = n + 1
    end
    return n
end

---S239: has seat `k` ("p1"/"p2") already placed its piece of the current
---terrain sub-stage? Derived, not stored. With one placement counted, the
---filled seat is the one NOT holding the turn -- except while the turn holder
---is answering the other seat's skip proposal: a proposal is made only by the
---turn holder before it places (its slot open), so then the filled seat is the
---one answering. (A sub-stage entered with a banked piece counts that piece as
---the banked seat's, and hands the turn to the other seat: the same shape.)
---@param k string "p1"|"p2"
---@return boolean
function Placement._filled_this_stage(k)
    local pl = State.placement
    if (pl._stage_placements or 0) < 1 then
        return false
    end
    local holder = _seat_key(pl.turn)
    local sk = pl.skip_request or {}
    local answering = sk[_other_key(holder)] == true
    if k == holder then
        return answering
    end
    return not answering
end

---S239: how many terrain pieces seat `pk` has placed so far: one per earlier
---sub-stage, this sub-stage's if placed, and any piece banked ahead (placed
---while answering a skip proposal, see Placement._advance_turn).
---@param pk string "player1"|"player2"
---@return number
function Placement.seat_placed(pk)
    local pl = State.placement
    local k = _seat_key(pk)
    local total = Placement._terrain_stage_count()
    if not (pl and _is_terrain_stage(pl.stage)) then
        return total
    end
    local idx = math.min(Placement._stage_index(), total)
    local banked = (pl.banked and pl.banked[k]) or 0
    return (idx - 1) + (Placement._filled_this_stage(k) and 1 or 0) + banked
end

---S239: may seat `pk` place another terrain piece? False once it has placed
---one per terrain sub-stage (rules §3.2: "until each player has placed 4
---pieces") -- reachable only by answering skip proposals with pieces, after
---which Skip rest is all that seat has left. Husks and everything outside
---terrain placement: true (no cap here).
---@param pk string "player1"|"player2"
---@return boolean
function Placement.seat_may_place(pk)
    local pl = State.placement
    if not (pl and _is_terrain_stage(pl.stage)) then
        return true
    end
    return Placement.seat_placed(pk) < Placement._terrain_stage_count()
end

---Advance to the next stage. The roll-off winner starts each terrain
---sub-stage; the player who placed *second* in terrain leads the husk stage.
---S239: a piece banked ahead (Placement._advance_turn) counts as its seat's
---piece of the new sub-stage, and the turn goes to the seat still owing one.
function Placement._enter_next_stage()
    local idx = Placement._stage_index()
    local next_stage = Placement.STAGES[idx + 1]
    State.placement._stage_placements = 0
    if next_stage == "husks" then
        State.placement.stage = "husks"
        State.placement.skip_request = { p1 = false, p2 = false }
        State.placement.banked = { p1 = 0, p2 = 0 }
        local first_terrain_turn = _first_turn()
        State.placement.turn = (first_terrain_turn == 1) and 2 or 1
        Placement._set_tts_turn_indicator()
        -- Terrain phase done; remove unplaced pieces + bags now (rather than
        -- waiting for husks to finish) so the deploy zone is clear sooner.
        Placement._destruct_unplaced_and_bags()
        Events.fire("on_placement_stage_change", { stage = "husks" })
    elseif next_stage == "done" then
        Placement.complete()
    else
        State.placement.stage = next_stage
        local turn = _first_turn()
        local banked = State.placement.banked
        if type(banked) == "table" then
            local filled = {}
            for _, k in ipairs({ "p1", "p2" }) do
                if (banked[k] or 0) > 0 then
                    banked[k] = banked[k] - 1
                    filled[k] = true
                    State.placement._stage_placements = State.placement._stage_placements + 1
                end
            end
            if filled.p1 and filled.p2 then
                -- Both seats' pieces of this sub-stage are already down.
                return Placement._enter_next_stage()
            end
            if filled[_seat_key(turn)] then
                turn = (turn == 1) and 2 or 1
            end
        end
        State.placement.turn = turn
        Placement._set_tts_turn_indicator()
        Events.fire("on_placement_stage_change", { stage = next_stage })
    end
end

---S239: a terrain piece placed while the OTHER seat's skip proposal is open
---cancels the proposal (rules §3.2: terrain ends early only if both players
---agree) and says so. Returns true when the piece is banked ahead -- the
---placer had already placed this sub-stage's piece, so this one is its next
---sub-stage's, and the proposer (who has not placed here yet) gets the turn.
---@return boolean banked
---@return boolean cancelled
local function _cancel_open_proposal()
    local pl = State.placement
    if not _is_terrain_stage(pl.stage) then
        return false, false
    end
    local placer = _seat_key(pl.turn)
    local proposer = _other_key(placer)
    local sk = pl.skip_request or {}
    if not sk[proposer] then
        return false, false
    end
    -- Read before the flag is cleared: _filled_this_stage reads the proposal.
    local placer_filled = Placement._filled_this_stage(placer)
    pl.skip_request = { p1 = false, p2 = false }
    if printToAll then
        local label = (placer == "p1") and "Player 1 (Red)" or "Player 2 (Blue)"
        printToAll(label .. " placed a piece: terrain placement continues.", { r = 1, g = 1, b = 0.6 })
    end
    if not placer_filled then
        return false, true
    end
    pl.banked = type(pl.banked) == "table" and pl.banked or { p1 = 0, p2 = 0 }
    pl.banked[placer] = (pl.banked[placer] or 0) + 1
    pl.turn = (pl.turn == 1) and 2 or 1
    Placement._set_tts_turn_indicator()
    return true, true
end

---Within a stage, has each player placed once? Tracked via a per-stage
---counter. S239 (owner ruling, rules §3.2): a skip is a proposal, never "I'm
---done" -- the S2x reading that kept a skipper out of every later sub-stage
---is overruled. A placement answering the other seat's proposal cancels it
---(_cancel_open_proposal) and alternation goes on as if no skip was asked.
function Placement._advance_turn()
    local banked, cancelled = _cancel_open_proposal()
    if not banked then
        State.placement._stage_placements = (State.placement._stage_placements or 0) + 1
        local needed = Placement._placements_needed_in_stage()
        if State.placement._stage_placements < needed then
            State.placement.turn = (State.placement.turn == 1) and 2 or 1
            Placement._set_tts_turn_indicator()
        else
            Placement._enter_next_stage()
        end
    end
    if cancelled then
        -- The banner read the proposal ("... asks to end terrain placement"): repaint it.
        Events.fire("on_placement_stage_change", { stage = State.placement.stage })
    end
    -- S263 (owner decision): the next seat starts clean. The one sweep covers
    -- a turn change and a sub-stage change (_enter_next_stage is reached only
    -- from here); none once the stage is husks.
    Placement._sweep_in_terrain_stage(nil)
end

-- =========================================================
-- Tray capture
-- =========================================================

---Compute the tray slot positions for a player's terrain set. Slots run along
---the player's outer edge (north for player2, south for player1). When `bag_x`
---is supplied the tray is laid out on the **opposite x-half** so it doesn't
---overlap the bag (or the echo tracker, which sits beside it). When omitted
---the tray spans the full battlefield width (legacy unit-test default).
---Keys are size-named when 4 pieces are present and `bag_x` is omitted
---(large/medium/small_1/small_2 — preserved for legacy tests) and otherwise
---indexed (`terrain_1` … `terrain_N`).
---@param player "player1"|"player2"
---@param count number|nil Number of pieces to lay out (defaults to legacy 4)
---@param bag_x number|nil X-position of the source bag; tray placed on the opposite half.
---@return table {[key] = {x,y,z}}
function Placement.compute_terrain_tray_slots(player, count, bag_x)
    local bb = Config.BATTLEFIELD_BOUNDS
    -- Bags ship in at z = ±19.5; trays sit just inside that, on the player's
    -- side of the battlefield (south = player1, north = player2).
    local strip_z = (player == "player2") and (bb.max_z + 4) or (bb.min_z - 4)
    local table_y = 1.0
    local n = count or 4
    if n == 4 and bag_x == nil then
        -- Preserve the legacy 4-slot layout used by unit tests (full-width strip).
        local xs = { -10, -3.33, 3.33, 10 }
        return {
            large = { xs[1], table_y, strip_z },
            medium = { xs[2], table_y, strip_z },
            small_1 = { xs[3], table_y, strip_z },
            small_2 = { xs[4], table_y, strip_z },
        }
    end
    -- Determine which x-half the tray belongs on. Bag at +x → tray on -x half;
    -- bag at -x → tray on +x half. Live setup extends the outer edge **past**
    -- the battlefield bounds (the table is wider than the mat) so 5 pieces
    -- fit with comfortable spacing. The inner edge stops just shy of the
    -- centerline. Without bag_x (legacy unit tests) fall back to a strip
    -- that spans the battlefield exactly.
    -- 16" past the battlefield outer edge gives a strip of ~30" for 5 pieces
    -- (step ≈ 7.5" between centers — wider than the largest Astarian Pathways
    -- piece). Increase if newer terrain sets ship larger ruins.
    local TRAY_OUTER_OVERHANG = 16
    local half_min, half_max
    if bag_x ~= nil then
        if bag_x >= 0 then
            half_min, half_max = bb.min_x - TRAY_OUTER_OVERHANG, -0.5
        else
            half_min, half_max = 0.5, bb.max_x + TRAY_OUTER_OVERHANG
        end
    else
        half_min, half_max = bb.min_x + 2, bb.max_x - 2
    end
    local span = half_max - half_min
    local step = (n > 1) and (span / (n - 1)) or 0
    local slots = {}
    for i = 1, n do
        slots["terrain_" .. i] = { half_min + (i - 1) * step, table_y, strip_z }
    end
    return slots
end

---Take every terrain piece out of the player's terrain bag and lay them on a
---side-of-table tray. Locks each piece. Records guid + tray position. Works
---for both legacy 4-piece bags (slots get `large`/`medium`/`small_1`/`small_2`
---keys for the unit tests) and dynamic N-piece bags (`terrain_1` … `terrain_N`).
---@param bag table TTS bag object
---@param player "player1"|"player2"
function Placement.capture_terrain_tray(bag, player)
    -- Determine how many pieces are in the bag without removing them.
    local count
    if bag.getObjects then
        local objs = bag.getObjects() or {}
        count = #objs
    end
    if (not count or count == 0) and bag.getData then
        local data = bag.getData()
        if data and data.ContainedObjects then
            count = #data.ContainedObjects
        end
    end
    count = count or 4
    -- Lay out every piece the bag contains so the player can choose which 4
    -- to place. The rules cap (PIECES_PER_PLAYER) is enforced by STAGES, not
    -- by the tray; the unused piece simply stays in the tray.

    -- Use the bag's x-position to put the tray on the opposite x-half (so it
    -- doesn't overlap with the bag itself or the echo tracker that sits next
    -- to it). Falls back to a full-width strip when getPosition is unavailable.
    local bag_x
    if bag.getPosition then
        local bp = bag.getPosition()
        if bp then
            bag_x = bp.x or bp[1]
        end
    end

    local slots = Placement.compute_terrain_tray_slots(player, count, bag_x)
    State.terrain_trays[player] = {}

    -- Slot keys depend on the layout chosen by compute_terrain_tray_slots:
    -- legacy size-named when count==4 and no bag_x; indexed terrain_K otherwise.
    local order = {}
    if count == 4 and bag_x == nil then
        order = { "large", "medium", "small_1", "small_2" }
    else
        for i = 1, count do
            table.insert(order, "terrain_" .. i)
        end
    end

    local sizes_4 = { large = "large", medium = "medium", small_1 = "small", small_2 = "small" }
    ---Measured size of a tray prefab, for the D3 ordering gate. The mod's
    ---terrain prefabs encode their size purely in `Transform.scale` (the
    ---per-piece values are recorded in `data/terrain_textures.json`, sourced
    ---from the mod JSON's `scaleX`), so `getScale()` is the only real size
    ---signal available at capture time. Area, not linear scale, so a piece
    ---that is scaled non-uniformly still compares sensibly.
    ---@param obj table|nil
    ---@return number|nil
    local function measure_size_area(obj)
        if not (obj and obj.getScale) then
            return nil
        end
        local ok, sc = pcall(function()
            return obj.getScale()
        end)
        if not ok or not sc then
            return nil
        end
        local sx = sc.x or sc[1]
        local sz = sc.z or sc[3]
        if type(sx) ~= "number" or type(sz) ~= "number" then
            return nil
        end
        return sx * sz
    end
    for i, key in ipairs(order) do
        local pos = slots[key]
        local taken = bag.takeObject({
            position = pos,
            smooth = true,
            callback_function = function(obj)
                -- Tray pieces stay UNlocked so the player can drag them to
                -- the battlefield without first right-clicking → Unlock.
                -- Final lock-down happens in confirm_pending() once the
                -- piece is registered in State.terrain_pieces.
                if obj and obj.setLock then
                    obj.setLock(false)
                end
            end,
        })
        if taken then
            if taken.setPositionSmooth then
                taken.setPositionSmooth(pos)
            end
            -- Capture the prefab's Nickname so confirm_pending can pass it
            -- to Terrain.register_terrain → CARD_DB.texture_variants lookup.
            -- Some sets ship with singular Nicknames that don't match the
            -- card DB entry; aliases below normalise those.
            local nick = (taken.getName and taken.getName()) or ""
            local card_name = Placement.NICKNAME_ALIASES[nick] or nick
            State.terrain_trays[player][key] = {
                guid = taken.getGUID(),
                card_name = card_name,
                tray_pos = pos,
                -- `size` stays the ORDINAL label. Do not "improve" it into
                -- large/medium/small: those strings match
                -- Terrain.LEGACY_SIZE_RADIUS and would silently swap the
                -- probed footprint for a 3.5"/6.5"/8.5" square.
                size = sizes_4[key] or ("piece_" .. i),
                -- D3's ordering signal — a NEW field, deliberately separate.
                size_area = measure_size_area(taken),
                index = i,
            }
        end
    end
end

---Record each husk's home position+rotation. Does not move the husks; only locks them.
---@param husks table[] TTS husk objects
function Placement.capture_husk_tray(husks)
    State.husk_tray = {}
    for _, h in ipairs(husks) do
        local pos = h.getPosition()
        local rot = h.getRotation()
        State.husk_tray[h.getGUID()] = {
            position = { x = pos.x, y = pos.y, z = pos.z },
            rotation_y = rot.y or 0,
        }
        -- Husks stay unlocked at the tray position so the player can drag
        -- them onto the battlefield. Confirmation locks them in place.
        if h.setLock then
            h.setLock(false)
        end
    end
end

-- =========================================================
-- Live discovery + activation
-- =========================================================

---Scan the table for the two terrain bags and map them to player1/player2.
---Vanilla bags (tag = "Bag", name = "Terrain") map by z-position (negative
---z = player1, positive z = player2). v14.2.2 Deck-Importer bags keep the
---terrain card's own name but carry a "Red Terrain"/"Blue Terrain" TTS tag;
---the tag is authoritative (Red = player1) and outranks z, since an import
---bag may have been dragged anywhere. Returns nil for any bag that can't be
---located.
---@return table|nil bag_p1
---@return table|nil bag_p2
function Placement.discover_terrain_bags()
    if not getAllObjects then
        return nil, nil
    end
    local p1, p2
    local untagged = {}
    for _, o in ipairs(getAllObjects()) do
        if o.tag == "Bag" or o.type == "Bag" then
            local name = (o.getName and o.getName()) or ""
            if o.hasTag and o.hasTag("Red Terrain") then
                p1 = p1 or o
            elseif o.hasTag and o.hasTag("Blue Terrain") then
                p2 = p2 or o
            elseif name == "Terrain" then
                table.insert(untagged, o)
            end
        end
    end
    for _, b in ipairs(untagged) do
        local pos = b.getPosition()
        if pos.z < 0 and not p1 then
            p1 = b
        elseif pos.z >= 0 and not p2 then
            p2 = b
        end
    end
    return p1, p2
end

---Scan the table for husk standees on or near the battlefield. Husks far
---off-table (templates / spawn sources) are filtered out by an x/z radius.
---@return table[] husks
function Placement.discover_husks()
    if not getAllObjects then
        return {}
    end
    local husks = {}
    for _, o in ipairs(getAllObjects()) do
        local name = (o.getName and o.getName()) or ""
        if name == "Husk" then
            local pos = o.getPosition()
            if math.abs(pos.x) < 50 and math.abs(pos.z) < 50 then
                table.insert(husks, o)
            end
        end
    end
    return husks
end

---D2: roll off for who places terrain first, then hand back.
---
---Delegates to `Bidding.roll_off`, which owns the physical-d20 prompt flow,
---the seat handoff between the two prompts, the re-roll-on-tie loop and the
---deterministic `_die_roll_fn` test hook. Reused rather than rebuilt — a
---second copy of that flow is a second copy of every bug in it.
---
---Guarded for a `Bidding`-less build (many specs, and the same guard
---`phases.lua:89` carries): fall straight through, leaving `first_turn`
---unset so `_first_turn()` degrades to the initiative holder.
---@param callback function Called once the winner has been recorded.
function Placement._roll_first_turn(callback)
    if not (Bidding and Bidding.roll_off and State.placement) then
        callback()
        return
    end
    Bidding.roll_off("player1", "player2", { label = "TERRAIN ORDER" }, function(winner)
        if State.placement then
            State.placement.first_turn = (winner == "player2") and 2 or 1
        end
        if printToAll then
            local color = (State.players[winner] and State.players[winner].color) or winner
            printToAll(color .. " won the roll and places terrain first.", { r = 0.7, g = 0.9, b = 1 })
        end
        callback()
    end)
end

---Run the full setup-time placement bootstrap: reset engine state, discover
---bags + husks, dump the bags onto the trays, lock the husks, roll for who
---goes first, fire `on_placement_started`. Subscribes a listener that calls
---`opts.on_complete()` when `on_placement_complete` fires.
---
---**Asynchronous since S25 Stage B** — the D2 roll-off prompts both players
---for a physical d20 before `Placement.start()` runs, so nothing after the
---call may assume placement has begun.
---@param opts table|nil {on_complete = fn}
function Placement.activate(opts)
    opts = opts or {}
    -- Reload guard. Under the Stage B order (placement → mulligan → bid), a
    -- reload during mulligan or the bid re-raises setup_ready →
    -- Setup.commit_start_game → Phases.start_game with placement ALREADY
    -- complete: the phases.lua:133 guard passes because the stage really is
    -- "done", and the reset()/Terrain.reset() pair below would then wipe
    -- State.terrain_pieces while the physical pieces stay locked on the mat.
    -- Belt-and-braces with the matching guard in phases.lua — this half is
    -- self-sufficient, so a caller that forgets the other one is still safe.
    if State.placement and State.placement.completed then
        if printToAll then
            printToAll("Terrain and husk placement is already complete — continuing.", { r = 0.7, g = 0.9, b = 1 })
        end
        if opts.on_complete then
            opts.on_complete()
        end
        return
    end
    Placement.reset()
    State.placement._activated = true
    -- Clear terrain pieces from any previous run so validation has a clean
    -- slate. Setup.start_standard doesn't touch this; activation does.
    if Terrain and Terrain.reset then
        Terrain.reset()
    end

    local bag_p1, bag_p2 = Placement.discover_terrain_bags()
    -- Trays are normally unpacked at Veteran Setup time (see setup.lua's
    -- is_terrain_bag handler), so skip the take step when a tray is already
    -- populated. Fall through to the legacy in-place unpack for tests or
    -- restored saves that didn't unpack early.
    local p1_has_tray = State.terrain_trays.player1 and next(State.terrain_trays.player1) ~= nil
    local p2_has_tray = State.terrain_trays.player2 and next(State.terrain_trays.player2) ~= nil
    if bag_p1 and not p1_has_tray then
        Placement.capture_terrain_tray(bag_p1, "player1")
    end
    if bag_p2 and not p2_has_tray then
        Placement.capture_terrain_tray(bag_p2, "player2")
    end

    -- Recompute STAGES from the per-player count (both bags are assumed equal).
    local count = 0
    if State.terrain_trays.player1 then
        for _ in pairs(State.terrain_trays.player1) do
            count = count + 1
        end
    end
    if count == 0 and State.terrain_trays.player2 then
        for _ in pairs(State.terrain_trays.player2) do
            count = count + 1
        end
    end
    if count > 0 then
        Placement.set_terrain_count(count)
    end

    local husks = Placement.discover_husks()
    if #husks > 0 then
        Placement.capture_husk_tray(husks)
    end

    -- Subscribe BEFORE the (asynchronous) roll so the completion path is
    -- armed no matter how long the players take over their dice.
    --
    -- Events.on appends unconditionally and does NOT dedupe on source_id
    -- (events.lua:17-40), so this used to leak one live handler per
    -- activate() call and a second activation fired _enter_deploy twice.
    -- Unsubscribing here rather than teaching Events.on to dedupe: dedupe
    -- would silently change the semantics of every other source_id in the
    -- engine, several of which legitimately register more than one handler
    -- under one id. Events.off(source_id) is already this module's idiom
    -- (see _register_event_handlers).
    if Events and Events.off then
        Events.off("placement:activate_callback")
    end
    if opts.on_complete then
        Events.on("on_placement_complete", function()
            opts.on_complete()
        end, { source_id = "placement:activate_callback" })
    end

    Placement._roll_first_turn(function()
        Placement.start()

        if printToAll then
            printToAll(
                "Terrain placement started. Drag pieces from your tray onto the battlefield.",
                { r = 0.7, g = 0.9, b = 1 }
            )
        end
    end)
end

---Lookup helper: is `guid` a known husk-tray entry?
---@param guid string
---@return boolean
function Placement._is_tray_husk(guid)
    return State.husk_tray and State.husk_tray[guid] ~= nil
end

---Reload recovery for a placement that was in flight when the save was
---written. Called from `main.lua`'s onLoad; returns true when it did
---something, so the caller can tell "placement was live" from "nothing to do".
---
---Two things never survive a save/load, and both bite exactly here:
---
---  * `Bridge._placement_keepout_zones_visible` is module state, not
---    serialized, and onLoad clears the whole vector layer with
---    `Global.setVectorLines({})`. The deployment-arc rehydration next to it
---    cannot cover for it either: that is gated on `State.deployment_zone`,
---    which under D1 is nil for the entire placement window by construction
---    (the corner is claimed in the setup bid, which now runs AFTER
---    placement). Without this call the player comes back dropping pieces
---    against four invisible 6" keep-outs — the exact defect the overlay
---    exists to remove, at what is now the likeliest reload point in the game.
---
---  * `State.pending_decision` (callbacks cannot be serialized). A save taken
---    during the asynchronous D2 roll therefore loses the prompt whose
---    callback runs `Placement.start()`.
---
---`_drops_open` itself DOES survive — `State.placement` is deep-copied
---wholesale — which is what makes a reload after `start()` come back
---correctly open, and a reload inside the roll window come back shut with
---nothing left to open it. Re-running the roll is what stops that shut state
---from being permanent; in a `Bidding`-less build `_roll_first_turn` calls
---straight through to `start()`, so the channel can never latch.
---@return boolean rehydrated
function Placement.rehydrate_after_reload()
    local p = State.placement
    if not (p and p._activated and p.stage and p.stage ~= "done") then
        return false
    end
    if Bridge and Bridge.show_placement_keepout_zones then
        Bridge.show_placement_keepout_zones(true)
    end
    if not p._drops_open then
        if printToAll then
            printToAll("Reloaded mid-setup: re-rolling for terrain order.", { r = 0.7, g = 0.9, b = 1 })
        end
        Placement._roll_first_turn(function()
            Placement.start()
        end)
    end
    return true
end

---Is the drop channel open? `Placement.start()` opens it; `Placement.reset()`
---and `Placement.complete()` shut it.
---
---`State.placement.stage` is NOT a usable substitute and never was. Both
---`reset()` and `set_terrain_count()` write a terrain stage, and `activate()`
---calls both BEFORE the asynchronous D2 roll — so between `activate()` and
---`start()` the stage says "terrain_1" while `turn` is still reset()'s seeded
---1, `first_turn` is unset and nobody has won the right to place anything.
---main.lua's drop router gates on `stage ~= "done"`, which is exactly why the
---channel used to be live for the width of two physical d20 rolls.
---@return boolean
function Placement.drops_open()
    return (State.placement and State.placement._drops_open) and true or false
end

---S193 (2.4): a placement line meant for the seat that dropped the piece.
---Online (State.hot_seat == false) with a known dropping colour it goes to
---that seat only, through Bridge.tell (S1D's helper; it handles an unseated
---colour itself). Hot seat, a scripted (nil-colour) drop, or a build without
---Bridge.tell keep the public line, exactly as before.
---@param player_color string|nil
---@param msg string
---@param tint table|nil
function Placement._say(player_color, msg, tint)
    if player_color and State.hot_seat == false and Bridge and Bridge.tell then
        local ok = pcall(Bridge.tell, player_color, msg, tint)
        if ok then
            return
        end
    end
    if printToAll then
        printToAll(msg, tint)
    end
end

---S193 (1.1): the ONLINE placement seat gate. With two seated humans, only
---the turn seat's colour may drop a terrain piece or a husk; anything else is
---refused and the piece goes home. Hot seat (one human plays both seats), a
---scripted drop (nil colour) and a BOT turn (the S85 gate, `_bot_turn_refuses`,
---owns those) are untouched. Falls open, like ui.lua's `_prompt_owner_ok` and main.lua's
---`_drop_owner_ok`, when the turn seat has no colour or nobody occupies it:
---refusing there would freeze placement for everyone after a disconnect.
---
---Review R-D2: the seat half is Bridge.seat_ok (the one shared predicate);
---the bot arm stays here, in front of it. Without Bridge (a partial load)
---nothing is refused.
---@param player_color string|nil
---@return boolean refuse
---@return string|nil turn_color the colour whose turn it is, when refusing
function Placement._online_seat_refuses(player_color)
    if player_color == nil or State.hot_seat ~= false then
        return false
    end
    local pl = State.placement
    local turn_pk = (pl and pl.turn == 2) and "player2" or "player1"
    if State.is_bot and State.is_bot(turn_pk) then
        return false
    end
    if not (Bridge and Bridge.seat_ok) then
        return false
    end
    local ok, color = Bridge.seat_ok(player_color, turn_pk)
    if ok then
        return false
    end
    return true, color
end

---Refuse a placement drop that arrived while the channel was shut, or out of
---its stage. Sends the piece home so it cannot be left standing on the
---battlefield unregistered (the orphan-tile failure: physically placed,
---absent from `State.terrain_pieces`, invisible to every later spacing /
---keep-out / line-of-sight check), tells the player why, and reports the drop
---as CONSUMED so no other router touches it.
---A module function rather than a file-scope `local`: the build concatenates
---every module into ONE chunk, and the shared top-level local budget is
---already near 200 (`grep -h "^local " lua/*.lua | wc -l`). Also matches the
---module's other `_`-prefixed helpers, and lets a spec drive it directly.
---@param guid string
---@param home_pos table|nil {x,y,z} to send the piece back to
---@param reason string Player-facing explanation
---@param keep_lines boolean|nil S85: leave the keep-out rings up (they belong
---  to a bot carry or a pending drop that this refusal does not touch)
---@param player_color string|nil S193 (2.4): the dropping seat; online, the
---  line goes to that seat only (Placement._say)
---@return boolean handled always true
function Placement._refuse_drop(guid, home_pos, reason, keep_lines, player_color)
    if home_pos and getObjectFromGUID then
        local obj = getObjectFromGUID(guid)
        if obj and obj.setPositionSmooth then
            obj.setPositionSmooth(home_pos)
        end
    end
    Placement._say(player_color, reason, { r = 1, g = 0.7, b = 0.3 })
    if not keep_lines then
        Placement._hide_keepout_lines()
    end
    return true
end

---S85 (M3 stage 2, ruling BOT3-s; a G47 amendment): the placement SEAT gate.
---While a BOT seat holds the placement turn, the only drop that counts is the
---bot's own carry -- `Bot._carrying` names the piece, and the carry drops it
---with the bot seat's colour. Anything else a coloured seat drops (the bot's
---terrain dragged by the human, a husk dropped on the bot's husk turn, the
---human's own piece out of turn) is refused before it can set `pending_drop`.
---
---Before this, `_handle_drop` gated terrain on the TRAY OWNER against `turn`
---and husks on nothing at all (a husk has no owner), so a human could place
---the bot's piece for it, or put a husk down that counted as the bot's.
---
---A drop with NO colour is a script (the S68 drivers, the test harness) and is
---let through, the same convention as G47's `_drop_owner_ok` / BOT-l. A human
---seat's drop on a HUMAN seat's turn never reaches the refusal: the gate only
---bites when `State.is_bot` says the turn's seat is a bot.
---@param guid string
---@param player_color string|nil
---@return boolean refuse
---@return string|nil seat_label "Blue (Bot)" when refusing
function Placement._bot_turn_refuses(guid, player_color)
    if player_color == nil then
        return false
    end
    local pl = State.placement
    local turn_pk = (pl and pl.turn == 2) and "player2" or "player1"
    if not (State.is_bot and State.is_bot(turn_pk)) then
        return false
    end
    local c = Bot and Bot._carrying
    if c and c.guid == guid and c.colour == player_color then
        return false
    end
    if Bot and Bot.seat_label then
        return true, Bot.seat_label(turn_pk)
    end
    local seat = State.players and State.players[turn_pk]
    return true, ((seat and seat.color) or turn_pk) .. " (Bot)"
end

---S85: refuse a drop the seat gate caught. One chat line, the piece goes home.
---The keep-out rings stay up when the bot is mid-carry or its drop awaits the
---confirm: they are the bot's, not the refused human's.
---@param guid string
---@param home_pos table|nil
---@param seat_label string
---@param player_color string|nil S193: the dropping seat, for Placement._say
---@return boolean handled always true
function Placement._refuse_bot_turn_drop(guid, home_pos, seat_label, player_color)
    return Placement._refuse_seat_drop(
        guid,
        home_pos,
        "[Bot] It is " .. seat_label .. "'s placement turn, and it places its own pieces. Your drop was sent back.",
        player_color
    )
end

---S193 (1.1): refuse a drop a SEAT gate caught (the bot-turn gate or the
---online gate). The S85 body of `_refuse_bot_turn_drop`, shared: the rings of
---a carry or a pending drop stay up, and the turn seat's own PENDING piece goes
---back to its pending spot rather than to the tray.
---@param guid string
---@param home_pos table|nil
---@param reason string
---@param player_color string|nil
---@return boolean handled always true
function Placement._refuse_seat_drop(guid, home_pos, reason, player_color)
    local pd = State.placement and State.placement.pending_drop
    local keep = (Bot and Bot._carrying ~= nil) or (pd ~= nil)
    -- S85 fix round 1 (F1): the piece the human grabbed may be the bot's own
    -- PENDING piece. Sending it home would leave `pending_drop` naming a spot
    -- the piece is no longer on, and the bot's confirm a second later would
    -- register a phantom. It goes back to where the pending drop says it is.
    local back = home_pos
    if pd and pd.guid == guid and type(pd.position) == "table" then
        back = pd.position
        if pd.rotation_y and getObjectFromGUID then
            local obj = getObjectFromGUID(guid)
            if obj and obj.setRotation then
                pcall(function()
                    obj.setRotation({ 0, pd.rotation_y, 0 })
                end)
            end
        end
    end
    return Placement._refuse_drop(guid, back, reason, keep, player_color)
end

---S193 (1.1): the online gate's refusal line, for the seat that dropped. A
---module function, not a file-scope local (the build's shared top-level local
---budget, see `_refuse_drop`).
---@param turn_color string
---@return string
function Placement._online_turn_line(turn_color)
    return "It is " .. turn_color .. "'s placement turn. Your drop was sent back."
end

---S85 fix round 3: do keep-out rings on screen belong to someone other than
---the drop being refused -- a bot carry, or a drop awaiting its confirm? A
---refusal then leaves them up (BOT3-w's ring rationale, now for every gate).
---@return boolean
function Placement._rings_owned_elsewhere()
    return (Bot and Bot._carrying ~= nil) or (State.placement and State.placement.pending_drop ~= nil) or false
end

---S85 fix round 3 (v2 finding 1, ruling BOT3-z): the PENDING piece was dropped
---off the battlefield -- dragged back to its tray, typically: a change of mind.
---The drop is withdrawn (the HUD prompt with it, through the UI's own cancel
---path when the UI is loaded, which also hands an arbitration seat back), so
---the next piece can be dropped without a Cancel click first. Before this, the
---envelope early-out left `pending_drop` naming a piece that was back in the
---tray, and F6 then refused every other piece until Cancel.
---
---Not the dropper's to withdraw when the seat gate would refuse them (a human
---dragging the BOT's pending piece on the bot's turn): the piece goes back to
---its pending spot instead, and the bot's confirm stands.
---@param guid string
---@param player_color string|nil
---@return boolean handled true when `guid` was the pending piece
function Placement._pending_left_the_mat(guid, player_color)
    local pd = State.placement and State.placement.pending_drop
    if not (pd and pd.guid == guid) then
        return false
    end
    -- S193 (1.1): online, the other seat cannot withdraw the turn seat's drop
    -- either; same answer as the bot case.
    if Placement._bot_turn_refuses(guid, player_color) or Placement._online_seat_refuses(player_color) then
        if getObjectFromGUID and type(pd.position) == "table" then
            local obj = getObjectFromGUID(guid)
            if obj then
                pcall(function()
                    if pd.rotation_y then
                        obj.setRotation({ 0, pd.rotation_y, 0 })
                    end
                    obj.setPositionSmooth(pd.position)
                end)
            end
        end
        return true
    end
    if printToAll then
        printToAll("Placement withdrawn: the piece left the battlefield.", { r = 0.7, g = 0.9, b = 1 })
    end
    if UI_Decision and UI_Decision.resolve_placement_confirm and UI_Decision._placement_pending then
        UI_Decision.resolve_placement_confirm("cancel")
    else
        Placement.cancel_pending()
    end
    return true
end

---S85 fix round 1 (F6, a pre-existing engine hole, ruling BOT3-u): while a
---drop of piece A awaits its confirm, a drop of a DIFFERENT piece B is refused
---on any turn -- B goes home with one line and A's pending drop (and its
---rings) stay. Before this, B's drop overwrote `pending_drop`, orphaning A on
---the mat: physically placed, unlocked, absent from every validator. Re-dropping
---A itself is still allowed (it re-runs `on_drop_*` and moves the pending drop).
---@param guid string
---@param home_pos table|nil
---@param player_color string|nil S193 (2.4): the dropping seat
---@return boolean refused
function Placement._refuse_second_drop(guid, home_pos, player_color)
    local pd = State.placement and State.placement.pending_drop
    if not pd or pd.guid == guid then
        return false
    end
    Placement._refuse_drop(
        guid,
        home_pos,
        "Another piece is already waiting to be confirmed -- confirm or cancel it before dropping a second one.",
        true,
        player_color
    )
    return true
end

---onObjectDrop dispatcher. Recognises pieces that belong to a placement tray
---(terrain or husk) and routes them through validation + auto-correct +
---confirm. Returns true when the drop was consumed by Placement so the caller
---can short-circuit other phase handlers.
---@param dropped_obj table TTS object
---@param player_color string|nil S85: the colour of the seat that let go of
---  the piece (main.lua's onObjectDrop); nil for a script. Read only by the
---  bot-turn seat gate (`Placement._bot_turn_refuses`).
---@return boolean handled
function Placement._handle_drop(dropped_obj, player_color)
    if not dropped_obj or not dropped_obj.getGUID then
        return false
    end
    local guid = dropped_obj.getGUID()
    local pos = dropped_obj.getPosition()
    -- Position can come back as either an array or a vector — normalise.
    local x = pos.x or pos[1]
    local y = pos.y or pos[2]
    local z = pos.z or pos[3]

    local tray_entry, owner = Placement._find_tray_entry(guid)
    if tray_entry then
        -- Only honour drops that land on the battlefield (otherwise the user
        -- is just nudging the piece around their tray; ignore).
        local bb = Config.BATTLEFIELD_BOUNDS
        if x < bb.min_x - 0.5 or x > bb.max_x + 0.5 or z < bb.min_z - 0.5 or z > bb.max_z + 0.5 then
            -- S85 fix round 3: the pending piece taken back off the mat.
            return Placement._pending_left_the_mat(guid, player_color)
        end
        -- Channel gate. Checked AFTER the envelope early-out so a player
        -- shuffling pieces around their own tray while waiting for the D2 roll
        -- is not lectured about it, and BEFORE anything that can mutate state.
        if not Placement.drops_open() then
            return Placement._refuse_drop(
                guid,
                tray_entry.tray_pos,
                "Terrain placement hasn't started — finish the TERRAIN ORDER die roll first.",
                nil,
                player_color
            )
        end
        -- S85 seat gate: on a bot seat's turn only the bot's own carry counts.
        local bot_refuses, bot_label = Placement._bot_turn_refuses(guid, player_color)
        if bot_refuses then
            return Placement._refuse_bot_turn_drop(guid, tray_entry.tray_pos, bot_label, player_color)
        end
        -- S193 (1.1) online seat gate: only the turn seat's colour places.
        local seat_refuses, turn_color = Placement._online_seat_refuses(player_color)
        if seat_refuses then
            return Placement._refuse_seat_drop(
                guid,
                tray_entry.tray_pos,
                Placement._online_turn_line(turn_color),
                player_color
            )
        end
        -- Ownership gate: each terrain piece belongs to its owning player; the
        -- non-active player can't drop the active player's piece on the
        -- battlefield. Hot-seat plays both sides from the same TTS seat, so
        -- gate by engine turn rather than TTS clicker color.
        local stage = State.placement and State.placement.stage
        if stage and stage ~= "husks" and stage ~= "done" then
            local current_player = (State.placement.turn == 2) and "player2" or "player1"
            if owner and owner ~= current_player then
                local snap_obj = getObjectFromGUID(guid)
                if snap_obj and snap_obj.setPositionSmooth then
                    snap_obj.setPositionSmooth(tray_entry.tray_pos)
                end
                local owner_label = (owner == "player1") and "Player 1 (Red)" or "Player 2 (Blue)"
                Placement._say(
                    player_color,
                    "Not your terrain piece — wait for " .. owner_label .. "'s turn.",
                    { r = 1, g = 0.5, b = 0.5 }
                )
                -- S85 fix round 3: the rings of a pending drop / bot carry stay.
                if not Placement._rings_owned_elsewhere() then
                    Placement._hide_keepout_lines()
                end
                return true
            end
            -- S239: a seat that answered skip proposals with pieces until it
            -- has placed one per sub-stage has no piece left to place (rules
            -- §3.2: "until each player has placed 4 pieces"), even when its
            -- tray holds a spare.
            if not Placement.seat_may_place(current_player) then
                return Placement._refuse_drop(
                    guid,
                    tray_entry.tray_pos,
                    "You have placed all your terrain pieces. Click Skip rest to end terrain placement.",
                    Placement._rings_owned_elsewhere(),
                    player_color
                )
            end
        end
        -- S85 F6: one pending drop at a time, on any turn. AFTER the ownership
        -- gate (fix round 3) so a non-owned piece gets that gate's message.
        if Placement._refuse_second_drop(guid, tray_entry.tray_pos, player_color) then
            return true
        end
        -- S263 (owner decision): every other unrecorded piece lying on the
        -- mat goes back to its tray first (never the piece dropped).
        Placement._sweep_in_terrain_stage(guid)
        -- Build a footprint at the drop position. Probe first; on miss, fall
        -- back to OBB derived from the piece's bounds.
        local fp = Geometry.probe_footprint(guid, { resolution = 0.25 })
        if not fp then
            local bounds = dropped_obj.getBoundsNormalized and dropped_obj.getBoundsNormalized()
            local rot = dropped_obj.getRotation and dropped_obj.getRotation() or { y = 0 }
            if bounds and bounds.size then
                fp = Geometry.obb_footprint({ x = x, y = y, z = z }, bounds.size, rot.y or 0)
            end
        end
        if not fp then
            return false
        end
        Placement.on_drop_terrain(guid, { x, y, z }, fp, player_color)
        return true
    end

    if Placement._is_tray_husk(guid) then
        -- Same battlefield-envelope early-out the terrain branch has above.
        -- Ships WITH the D9 bounds check, not after it: once husk validation
        -- enforces bounds, every nudge of a husk inside its own off-mat tray
        -- would otherwise print a red rejection and snap the husk home.
        local bb = Config.BATTLEFIELD_BOUNDS
        if x < bb.min_x - 0.5 or x > bb.max_x + 0.5 or z < bb.min_z - 0.5 or z > bb.max_z + 0.5 then
            -- S85 fix round 3: the pending piece taken back off the mat.
            return Placement._pending_left_the_mat(guid, player_color)
        end
        local husk_home = State.husk_tray[guid] and State.husk_tray[guid].position
        if husk_home then
            husk_home = { husk_home.x, husk_home.y, husk_home.z }
        end
        -- Same channel gate as the terrain branch. Without it all four husks
        -- could go down during the D2 roll window, when nothing has been
        -- decided yet.
        if not Placement.drops_open() then
            return Placement._refuse_drop(
                guid,
                husk_home,
                "Husk placement hasn't started — finish the TERRAIN ORDER die roll first.",
                nil,
                player_color
            )
        end
        -- S85 seat gate: the one signal a husk drop does carry is the colour
        -- of the seat that let go of it (see the stage-gate note below), and
        -- on a bot seat's turn only the bot's own carry may place a husk.
        local bot_refuses, bot_label = Placement._bot_turn_refuses(guid, player_color)
        if bot_refuses then
            return Placement._refuse_bot_turn_drop(guid, husk_home, bot_label, player_color)
        end
        -- S193 (1.1) online seat gate: with two seated humans the colour DOES
        -- tell the seats apart, so a husk dropped by the other seat is refused
        -- instead of counting as the turn seat's (B8).
        local seat_refuses, turn_color = Placement._online_seat_refuses(player_color)
        if seat_refuses then
            return Placement._refuse_seat_drop(guid, husk_home, Placement._online_turn_line(turn_color), player_color)
        end
        -- Stage gate. The terrain branch above carries one too; without it a
        -- husk could be placed during any terrain sub-stage, which inverts the
        -- rules order (§3.2 Place Terrain then §3.3 Place Husks,
        -- `game_rules.md:72`/`:78`, and `:79` makes the dependency explicit —
        -- the first husk goes to whoever placed terrain SECOND) and lets a
        -- husk claim ground before the terrain that would have blocked it
        -- exists.
        --
        -- What this branch deliberately does NOT carry, and why, since the
        -- comment above once claimed blanket parity with the terrain branch:
        -- there is no owner-vs-`turn` check, because a husk has no owner.
        -- Terrain pieces come out of a per-player tray, so `_find_tray_entry`
        -- returns who the piece belongs to and the engine can refuse a drop
        -- made out of turn. Husks are a common pool (`State.husk_tray`) and
        -- hot-seat plays both sides from one TTS seat, so nothing in a husk
        -- drop identifies which of the two HOT-SEAT players dragged it — the
        -- seat colour is the same for both. (S85: on a BOT seat's turn the
        -- colour does tell the bot's carry from a human drag, which is what
        -- the seat gate above uses; S193: so does it ONLINE, two seated
        -- humans, the online gate above.) `State.placement.turn` still decides whose placement it COUNTS
        -- as (`on_drop_husk` stamps `placing_player` from it) and still drives
        -- the alternation; in hot seat it just cannot be validated against the dragger.
        if State.placement and State.placement.stage ~= "husks" then
            return Placement._refuse_drop(
                guid,
                husk_home,
                "Husks go down after all terrain — finish terrain first.",
                Placement._rings_owned_elsewhere(),
                player_color
            )
        end
        -- S85 F6: one pending drop at a time, on any turn (after the stage
        -- gate, fix round 3, so an early husk gets the stage message).
        if Placement._refuse_second_drop(guid, husk_home, player_color) then
            return true
        end
        Placement.on_drop_husk(guid, { x, y, z }, player_color)
        return true
    end

    return false
end

-- =========================================================
-- Validation
-- =========================================================

---D3: enforce "alternate placing terrain: large → medium → small"
---(`game_rules.md:74`).
---
---Stated as an ORDERING, never as a stage-name match, because neither of the
---two obvious signals survives live play:
---  * `Placement.STAGES` is rebound to `terrain_1 … terrain_K` by
---    `set_terrain_count`, erasing the size-named stages that
---    `DEFAULT_STAGES` still carries as a test fixture;
---  * `entry.size` is derived from BAG ORDINAL POSITION, and the size-named
---    branch of `capture_terrain_tray` needs `count == 4 and bag_x == nil`,
---    which live capture never satisfies — so every live entry is `piece_N`.
---
---So the rule is simply: the piece you drop must be the largest still
---unplaced **in your own tray**, within a relative tie band. That degrades
---correctly for Astarian Pathways' 5-piece bag, for a 1M-1S demo bag, and for
---any number of skipped stages, with no extra bookkeeping.
---
---Fails OPEN when the entry carries no measured size (legacy trays, restored
---saves, and unit-test fixtures that seed tray entries by hand).
---@param guid string
---@return boolean ok
---@return string|nil reason
function Placement.check_size_order(guid)
    local entry, owner = Placement._find_tray_entry(guid)
    if not entry or not owner or not entry.size_area then
        return true
    end
    local placed = {}
    for _, e in ipairs(State.terrain_pieces or {}) do
        if e.guid then
            placed[e.guid] = true
        end
    end
    local largest
    for _, e in pairs(State.terrain_trays[owner] or {}) do
        if e.size_area and not (e.guid and placed[e.guid]) then
            if largest == nil or e.size_area > largest then
                largest = e.size_area
            end
        end
    end
    if not largest then
        return true
    end
    if entry.size_area >= largest * (1 - Placement.SIZE_ORDER_TIE_BAND) then
        return true
    end
    return false, "place your largest remaining terrain piece first (large, then medium, then small)"
end

---S263: is (x, z) inside the battlefield envelope `_handle_drop` honours
---(the bounds +/- 0.5")? A drop released outside it is ignored on purpose.
---@param x number
---@param z number
---@return boolean
function Placement._in_drop_envelope(x, z)
    local bb = Config.BATTLEFIELD_BOUNDS
    return not (x < bb.min_x - 0.5 or x > bb.max_x + 0.5 or z < bb.min_z - 0.5 or z > bb.max_z + 0.5)
end

---S263: does a tray piece lie at its own tray slot (`entry.tray_pos`, within
---the auto-correct tolerance in x/z)? Such a piece is never a stray, however
---far a turned large piece reaches: the slots sit 4" off the mat (z = +/-19),
---a piece resting in one is in its tray.
---@param entry table tray entry
---@param x number
---@param z number
---@return boolean
function Placement._at_tray_slot(entry, x, z)
    local tp = entry and entry.tray_pos
    if type(tp) ~= "table" then
        return false
    end
    local tx, tz = tp[1] or tp.x, tp[3] or tp.z
    if type(tx) ~= "number" or type(tz) ~= "number" then
        return false
    end
    local dx, dz = x - tx, z - tz
    return math.sqrt(dx * dx + dz * dz) <= Placement._tolerance() + 1e-9
end

---S263 (owner decision): a piece whose CENTRE lies outside the drop envelope
---still counts when its bounds reach onto the battlefield rectangle. Read from
---the OBB of its normalised bounds at its yaw (no probe: cheap enough for the
---bot's per-tick signature); the box's x/z extents against the rectangle, so a
---turned piece's corner region can count a little early -- conservative.
---@param obj table
---@param x number
---@param y number
---@param z number
---@param yaw number
---@return boolean
function Placement._bounds_reach_mat(obj, x, y, z, yaw)
    local ok, reach = pcall(function()
        local bounds = obj.getBoundsNormalized and obj.getBoundsNormalized()
        if not (bounds and bounds.size) then
            return false
        end
        local b = Geometry.obb_footprint({ x = x, y = y, z = z }, bounds.size, yaw or 0).bounds
        local bb = Config.BATTLEFIELD_BOUNDS
        return b.max_x > bb.min_x and b.min_x < bb.max_x and b.max_z > bb.min_z and b.min_z < bb.max_z
    end)
    return ok and reach == true
end

---S263: the terrain pieces that lie on the mat but are not in
---`State.terrain_pieces` -- "strays" -- as cheap candidates (no probe): every
---piece of either seat's tray that is not recorded and not `exclude_guid`, and
---  * is the PENDING terrain drop (an obstacle at its pending footprint), or
---  * is live, not held by a player (`held_by_color`), not the bot's piece in
---    its carry (`Bot._carrying.guid`), not resting at its own tray slot
---    (`_at_tray_slot`), and lies inside the drop envelope -- or, centre
---    outside it, its bounds reach onto the battlefield (`_bounds_reach_mat`).
---Sorted seat by seat, then by guid, so the walk is deterministic.
---How a piece comes to lie there unrecorded is not known (a drop released
---outside the envelope that then slid onto the mat, a lost drop event); the
---engine judges placement against what is on the mat all the same.
---@param exclude_guid string|nil the piece being judged
---@return table[] { guid, entry, pending = pending_drop } or { guid, entry, obj, x, y, z, yaw }
function Placement._stray_candidates(exclude_guid)
    local recorded = {}
    for _, e in ipairs(State.terrain_pieces or {}) do
        if e.guid then
            recorded[e.guid] = true
        end
    end
    local pd = State.placement and State.placement.pending_drop
    local carry = Bot and Bot._carrying
    local carried = type(carry) == "table" and carry.guid or nil
    local out, seen = {}, {}
    for _, player in ipairs({ "player1", "player2" }) do
        local list = {}
        for _, e in pairs((State.terrain_trays and State.terrain_trays[player]) or {}) do
            if type(e) == "table" and e.guid then
                table.insert(list, e)
            end
        end
        table.sort(list, function(a, b)
            return tostring(a.guid) < tostring(b.guid)
        end)
        for _, e in ipairs(list) do
            local g = e.guid
            if g ~= exclude_guid and not recorded[g] and not seen[g] then
                seen[g] = true
                if pd and pd.kind == "terrain" and pd.guid == g then
                    if pd.footprint then
                        table.insert(out, { guid = g, entry = e, pending = pd })
                    end
                elseif g ~= carried then
                    local obj = getObjectFromGUID and getObjectFromGUID(g)
                    local live = obj ~= nil
                    if live then
                        local okd, dead = pcall(function()
                            return obj.isDestroyed and obj.isDestroyed()
                        end)
                        live = not (okd and dead == true)
                    end
                    local held = nil
                    if live then
                        local okh, h = pcall(function()
                            return obj.held_by_color
                        end)
                        held = okh and h or nil
                    end
                    if live and (held == nil or held == "") then
                        local okp, pos = pcall(function()
                            return obj.getPosition()
                        end)
                        local x = okp and type(pos) == "table" and (pos.x or pos[1]) or nil
                        local y = okp and type(pos) == "table" and (pos.y or pos[2]) or nil
                        local z = okp and type(pos) == "table" and (pos.z or pos[3]) or nil
                        if type(x) == "number" and type(z) == "number" and not Placement._at_tray_slot(e, x, z) then
                            local yaw = 0
                            pcall(function()
                                local r = obj.getRotation and obj.getRotation()
                                yaw = (r and (r.y or r[2])) or 0
                            end)
                            if
                                Placement._in_drop_envelope(x, z)
                                or Placement._bounds_reach_mat(obj, x, y or 0, z, yaw)
                            then
                                table.insert(
                                    out,
                                    { guid = g, entry = e, obj = obj, x = x, y = y or 0, z = z, yaw = yaw }
                                )
                            end
                        end
                    end
                end
            end
        end
    end
    return out
end

---S263: the stray terrain obstacles for judging piece `exclude_guid`, as
---footprints (see `_stray_candidates`): the pending footprint for a pending
---drop; else the piece probed where it lies (`Geometry.probe_footprint`,
---falling back to the OBB of its bounds, exactly as `_handle_drop` builds a
---drop's footprint). A piece neither yields is left out. Costs one probe per
---stray: callers that validate many times (the bot's search) compute it ONCE
---and pass it as `opts.strays`.
---@param exclude_guid string|nil
---@return table[] { guid, footprint, card_name }
function Placement.stray_obstacles(exclude_guid)
    local out = {}
    for _, c in ipairs(Placement._stray_candidates(exclude_guid)) do
        local fp = c.pending and c.pending.footprint or nil
        if not c.pending then
            local okp, got = pcall(Geometry.probe_footprint, c.guid, { resolution = 0.25 })
            fp = okp and got or nil
            if not fp then
                pcall(function()
                    local bounds = c.obj.getBoundsNormalized and c.obj.getBoundsNormalized()
                    if bounds and bounds.size then
                        fp = Geometry.obb_footprint({ x = c.x, y = c.y, z = c.z }, bounds.size, c.yaw or 0)
                    end
                end)
            end
        end
        if fp then
            local name = c.entry and c.entry.card_name
            if name == "" then
                name = nil
            end
            table.insert(out, { guid = c.guid, footprint = fp, card_name = name })
        end
    end
    return out
end

---S263: a cheap signature of the strays for judging `exclude_guid` (no probe):
---each candidate's guid with its position rounded to 0.1" and its yaw to the
---degree (a pending drop by its pending position and yaw). "" when there are
---none. The bot's search reuse signature carries it, so a finished search is
---not reused once a piece appears on, moves on, turns on or leaves the mat.
---@param exclude_guid string|nil
---@return string
function Placement.stray_signature(exclude_guid)
    local parts = {}
    for _, c in ipairs(Placement._stray_candidates(exclude_guid)) do
        local x, z, yaw, tag = c.x, c.z, c.yaw, "@"
        if c.pending then
            local p = c.pending.position or {}
            x, z, yaw, tag = p[1] or p.x or 0, p[3] or p.z or 0, c.pending.rotation_y or 0, "@p"
        end
        local deg = math.floor((tonumber(yaw) or 0) + 0.5) % 360
        table.insert(parts, string.format("%s%s%.1f,%.1f,%d", tostring(c.guid), tag, x, z, deg))
    end
    return table.concat(parts, "|")
end

---S263 (owner decision): send every stray back to its tray. A stray here is
---a `_stray_candidates` piece that is NOT the pending drop (the pending piece
---is the placer's, awaiting its confirm), and not `opts.except`; held and
---carried pieces are never candidates. A piece already smooth-moving is left
---(it is on its way; TTS swallows a second smooth move). Each goes to its
---`tray_pos` by `setPositionSmooth`, unlocked first if locked; every object
---call is pcalled (a stale handle is skipped). ONE public chat line per sweep
---names how many went back; nothing at all when there are none. Until a swept
---piece has glided off the mat it still blocks (the validator reads its live
---position).
---@param opts table|nil { except = guid }
---@return string[] the guids sent home
function Placement.sweep_strays(opts)
    local except = type(opts) == "table" and opts.except or nil
    local sent = {}
    for _, c in ipairs(Placement._stray_candidates(except)) do
        local tp = c.entry and c.entry.tray_pos
        if not c.pending and c.obj and type(tp) == "table" then
            local okm, moving = pcall(function()
                return c.obj.isSmoothMoving and c.obj.isSmoothMoving()
            end)
            if not (okm and moving == true) then
                local ok = pcall(function()
                    local locked = true
                    if c.obj.getLock then
                        locked = c.obj.getLock() == true
                    end
                    if locked and c.obj.setLock then
                        c.obj.setLock(false)
                    end
                    c.obj.setPositionSmooth({ tp[1] or tp.x, tp[2] or tp.y, tp[3] or tp.z })
                end)
                if ok then
                    table.insert(sent, c.guid)
                end
            end
        end
    end
    if #sent > 0 and printToAll then
        local msg
        if #sent == 1 then
            msg = "A terrain piece was on the battlefield without being placed: returned to its tray."
        else
            msg = tostring(#sent)
                .. " terrain pieces were on the battlefield without being placed: returned to their trays."
        end
        printToAll(msg, { r = 1, g = 0.7, b = 0.3 })
    end
    return sent
end

---S263: sweep (`sweep_strays`) only while a TERRAIN sub-stage runs. Husk
---stage: the unplaced pieces were destroyed at the switch
---(`_destruct_unplaced_and_bags`), so there is nothing to sweep.
---@param except string|nil
---@return string[]
function Placement._sweep_in_terrain_stage(except)
    local pl = State.placement
    if not (pl and _is_terrain_stage(pl.stage)) then
        return {}
    end
    return Placement.sweep_strays({ except = except })
end

---The spacing refusal of footprint `fp` against obstacle footprint `ofp`
---(named `name`), or nil when it keeps the spacing.
---@param fp Footprint
---@param ofp Footprint
---@param name string|nil
---@return string|nil reason
function Placement._spacing_refusal(fp, ofp, name)
    -- S98: the box gap is a lower bound on the edge distance, so a piece
    -- whose box is already the spacing away cannot refuse; skip its edge walk
    -- (measured ~10 ms a validation live; the bot's search runs thousands).
    local gap = Geometry.bounds_gap(fp, ofp)
    if gap and gap >= Placement.MIN_TERRAIN_SPACING then
        return nil
    end
    -- Already rim-to-rim: polygon_min_distance is edge-to-edge (G6).
    local d = Geometry.polygon_min_distance(fp, ofp)
    if d < Placement.MIN_TERRAIN_SPACING then
        return "must be at least " .. tostring(Placement.MIN_TERRAIN_SPACING) .. '" from ' .. (name or "other terrain")
    end
    return nil
end

---S263: the strays `opts` asks for: `opts.strays` as given (a list computed
---once by the caller), else a fresh walk for `opts.guid`, else none (an
---fp-only call is the record-only check it always was).
---@param opts table|nil
---@return table[]|nil
function Placement._opts_strays(opts)
    if type(opts) ~= "table" then
        return nil
    end
    if opts.strays ~= nil then
        return opts.strays
    end
    if opts.guid ~= nil then
        return Placement.stray_obstacles(opts.guid)
    end
    return nil
end

---Validate a candidate terrain footprint. Returns (true) or (false, reason_string).
---S263: `opts` (optional) also judges it against the STRAYS -- pieces lying on
---the mat that the records do not hold (`Placement.stray_obstacles`), with the
---same spacing rule and message: `opts.guid` is the piece being judged (never
---its own obstacle); `opts.strays` a precomputed stray list (else one is walked
---fresh for `opts.guid`). Without `opts`, today's record-only check.
---@param fp Footprint
---@param opts table|nil { guid = string|nil, strays = table[]|nil }
---@return boolean ok
---@return string|nil reason
function Placement.validate_terrain_placement(fp, opts)
    local bb = Config.BATTLEFIELD_BOUNDS
    if not Geometry.footprint_inside_rect(fp, bb) then
        return false, "must be fully on battlefield"
    end
    local zone_radius = Config.DEPLOYMENT_ZONE_RADIUS
    for _, corner in ipairs(Config.DEPLOYMENT_CORNERS) do
        if Geometry.circle_overlaps_footprint({ corner[1], corner[3] }, zone_radius, fp) then
            return false, "overlaps deployment zone"
        end
    end
    for _, entry in ipairs(State.terrain_pieces) do
        if entry.footprint then
            local why = Placement._spacing_refusal(fp, entry.footprint, entry.card_name)
            if why then
                return false, why
            end
        end
    end
    local strays = Placement._opts_strays(opts)
    if strays then
        local judged = opts.guid
        for _, s in ipairs(strays) do
            if s.footprint and (judged == nil or s.guid ~= judged) then
                local why = Placement._spacing_refusal(fp, s.footprint, s.card_name)
                if why then
                    return false, why
                end
            end
        end
    end
    return true
end

---@param pos table {x, y, z}
---@return boolean ok
---@return string|nil reason
function Placement.validate_husk_placement(pos)
    local p = { pos[1], pos[3] }
    local zone_radius = Config.DEPLOYMENT_ZONE_RADIUS
    -- Deployment zones are tested BEFORE bounds on purpose: a husk dropped
    -- straight on a corner violates both -- the corner IS a battlefield corner
    -- (Config.DEPLOYMENT_CORNERS, +/-15) so the husk's base overhangs two edges
    -- while sitting dead centre of the zone -- and "overlaps deployment zone"
    -- is the more useful of the two messages. (Until 2026-08-08 the corners sat
    -- at +/-15.7, off the mat entirely, which is what this comment used to
    -- claim; the ordering rationale survives the move, the geometry does not.)
    for _, corner in ipairs(Config.DEPLOYMENT_CORNERS) do
        local dx, dz = p[1] - corner[1], p[2] - corner[3]
        if math.sqrt(dx * dx + dz * dz) < zone_radius + Placement.HUSK_BASE_RADIUS then
            return false, "overlaps deployment zone"
        end
    end
    -- D9: husks are markers "on the battlefield" (game_rules.md:433). This
    -- check did not exist — a husk could be locked 20" off the mat, and the
    -- only thing standing between a player and that was the drag itself.
    -- Rim-aware, mirroring Bridge.clamp_to_deployment_zone's edge clamp.
    local bb = Config.BATTLEFIELD_BOUNDS
    local r = Placement.HUSK_BASE_RADIUS
    if p[1] - r < bb.min_x or p[1] + r > bb.max_x or p[2] - r < bb.min_z or p[2] + r > bb.max_z then
        return false, "must be fully on battlefield"
    end
    for _, entry in ipairs(State.terrain_pieces) do
        if entry.regions then
            for _, region in ipairs(entry.regions) do
                -- D10: short obstacles block a husk too, not just tall ones.
                if Placement._is_obstacle_region(region) and region.polygon and #region.polygon >= 3 then
                    local rfp = Terrain._ensure_region_footprint(region)
                    if rfp and Geometry.circle_overlaps_footprint(p, Placement.HUSK_BASE_RADIUS, rfp) then
                        return false, "inside obstacle " .. (entry.card_name or "")
                    end
                end
            end
        end
    end
    -- D11: rim-to-rim (G6). Two husks, so BOTH base radii come off the 10".
    local min_center = Placement.husk_min_center_distance()
    for _, husk in pairs(State.husks) do
        if husk.position then
            local dx = pos[1] - husk.position[1]
            local dz = pos[3] - husk.position[3]
            if math.sqrt(dx * dx + dz * dz) < min_center then
                return false, "must be at least " .. tostring(Placement.HUSK_HUSK_DISTANCE) .. '" from another husk'
            end
        end
    end
    return true
end

-- =========================================================
-- Auto-correct (single-pass projection within tolerance)
-- =========================================================

---S263: with `opts` (as `validate_terrain_placement`'s), the push also moves
---away from the strays, and the final check judges against the same list
---(walked once here when only `opts.guid` is given).
---@param fp Footprint
---@param rotation_y number
---@param opts table|nil { guid = string|nil, strays = table[]|nil }
---@return Footprint|nil
function Placement.project_terrain_to_legal(fp, rotation_y, opts)
    local strays = Placement._opts_strays(opts)
    local vopts = nil
    if strays then
        vopts = { guid = opts.guid, strays = strays }
    end
    local dx, dz = 0, 0
    local bb = Config.BATTLEFIELD_BOUNDS
    for _, poly in ipairs(fp.polygons) do
        for _, v in ipairs(poly) do
            if v[1] > bb.max_x then
                dx = math.min(dx, bb.max_x - v[1])
            end
            if v[1] < bb.min_x then
                dx = math.max(dx, bb.min_x - v[1])
            end
            if v[2] > bb.max_z then
                dz = math.min(dz, bb.max_z - v[2])
            end
            if v[2] < bb.min_z then
                dz = math.max(dz, bb.min_z - v[2])
            end
        end
    end
    local zone_radius = Config.DEPLOYMENT_ZONE_RADIUS
    for _, corner in ipairs(Config.DEPLOYMENT_CORNERS) do
        local cp = { corner[1], corner[3] }
        if Geometry.circle_overlaps_footprint(cp, zone_radius, fp) then
            local cx, cz = fp.origin[1] - cp[1], fp.origin[2] - cp[2]
            local dist = math.sqrt(cx * cx + cz * cz)
            if dist > 1e-6 then
                local push = math.max(0, (zone_radius + 0.5) - dist)
                dx = dx + (cx / dist) * push
                dz = dz + (cz / dist) * push
            end
        end
    end
    local obstacles = {}
    for _, entry in ipairs(State.terrain_pieces) do
        if entry.footprint then
            table.insert(obstacles, entry.footprint)
        end
    end
    for _, s in ipairs(strays or {}) do
        if s.footprint and (vopts.guid == nil or s.guid ~= vopts.guid) then
            table.insert(obstacles, s.footprint)
        end
    end
    for _, ofp in ipairs(obstacles) do
        local d = Geometry.polygon_min_distance(fp, ofp)
        if d < Placement.MIN_TERRAIN_SPACING then
            local cx = fp.origin[1] - ofp.origin[1]
            local cz = fp.origin[2] - ofp.origin[2]
            local dist = math.sqrt(cx * cx + cz * cz)
            if dist > 1e-6 then
                local push = (Placement.MIN_TERRAIN_SPACING + 0.05) - d
                dx = dx + (cx / dist) * push
                dz = dz + (cz / dist) * push
            end
        end
    end
    local mag = math.sqrt(dx * dx + dz * dz)
    if mag > Placement._tolerance() then
        return nil
    end
    local new_pos = { fp.origin[1] + dx, fp.origin[2] + dz }
    local corrected = Geometry.transform_footprint(fp, new_pos, rotation_y)
    local ok = Placement.validate_terrain_placement(corrected, vopts)
    if not ok then
        return nil
    end
    return corrected
end

---@param pos table {x, y, z}
---@return table|nil corrected_pos
function Placement.project_husk_to_legal(pos)
    local dx, dz = 0, 0
    -- D9: battlefield edge first — bounds are authoritative, and the arc /
    -- husk pushes below are then applied on top. Mirrors the ordering (and the
    -- comment) in Bridge.clamp_to_deployment_zone. The 0.01 slack keeps the
    -- corrected rim strictly inside the edge under float rounding, matching
    -- the +0.01 already used by the deployment-corner push below.
    local bb = Config.BATTLEFIELD_BOUNDS
    local r = Placement.HUSK_BASE_RADIUS
    if pos[1] - r < bb.min_x then
        dx = dx + ((bb.min_x + r) - pos[1]) + 0.01
    elseif pos[1] + r > bb.max_x then
        dx = dx + ((bb.max_x - r) - pos[1]) - 0.01
    end
    if pos[3] - r < bb.min_z then
        dz = dz + ((bb.min_z + r) - pos[3]) + 0.01
    elseif pos[3] + r > bb.max_z then
        dz = dz + ((bb.max_z - r) - pos[3]) - 0.01
    end
    local zone_radius = Config.DEPLOYMENT_ZONE_RADIUS
    for _, corner in ipairs(Config.DEPLOYMENT_CORNERS) do
        local cdx = pos[1] - corner[1]
        local cdz = pos[3] - corner[3]
        local dist = math.sqrt(cdx * cdx + cdz * cdz)
        local needed = zone_radius + Placement.HUSK_BASE_RADIUS
        if dist < needed and dist > 1e-6 then
            local push = needed - dist + 0.01
            dx = dx + (cdx / dist) * push
            dz = dz + (cdz / dist) * push
        end
    end
    -- D11: the FOURTH copy of the husk-spacing number used to live here as a
    -- bare `10.01`. It now reads the same rim-aware threshold as validation,
    -- or an auto-correct could hand back a position validation still refuses.
    local min_center = Placement.husk_min_center_distance()
    for _, husk in pairs(State.husks) do
        if husk.position then
            local cdx = pos[1] - husk.position[1]
            local cdz = pos[3] - husk.position[3]
            local dist = math.sqrt(cdx * cdx + cdz * cdz)
            if dist < min_center and dist > 1e-6 then
                local push = (min_center + 0.01) - dist
                dx = dx + (cdx / dist) * push
                dz = dz + (cdz / dist) * push
            end
        end
    end
    local mag = math.sqrt(dx * dx + dz * dz)
    if mag > Placement._tolerance() then
        return nil
    end
    local new_pos = { pos[1] + dx, pos[2], pos[3] + dz }
    local ok = Placement.validate_husk_placement(new_pos)
    if not ok then
        return nil
    end
    return new_pos
end

-- =========================================================
-- Drag-drop dispatchers
-- =========================================================

---Find the tray entry for a guid in either player's tray.
---@param guid string
---@return table|nil entry
---@return string|nil player
function Placement._find_tray_entry(guid)
    for _, player in ipairs({ "player1", "player2" }) do
        local tray = State.terrain_trays[player] or {}
        for _, e in pairs(tray) do
            if e.guid == guid then
                return e, player
            end
        end
    end
    return nil, nil
end

---Handle a terrain drag-drop. Validates, auto-corrects if near, raises pending prompt or snaps.
---@param guid string
---@param drop_pos table {x, y, z}
---@param fp Footprint Candidate footprint at the drop position.
---@param player_color string|nil S193 (2.4): the dropping seat; online, a
---  rejection line goes to that seat only. The nudge line stays public.
function Placement.on_drop_terrain(guid, drop_pos, fp, player_color)
    -- D3: size ordering is checked before geometry. It is a rule about WHICH
    -- piece you may place, not about where — reporting "too close to other
    -- terrain" for a piece the player wasn't allowed to pick up yet would send
    -- them hunting for a different spot.
    local size_ok, size_reason = Placement.check_size_order(guid)
    if not size_ok then
        local entry = Placement._find_tray_entry(guid)
        if entry then
            local obj = getObjectFromGUID(guid)
            if obj and obj.setPositionSmooth then
                obj.setPositionSmooth(entry.tray_pos)
            end
        end
        Placement._say(player_color, "Placement rejected: " .. (size_reason or "wrong size order"), { 1, 0.5, 0.5 })
        Placement._hide_keepout_lines()
        return
    end
    -- S263: judged against the pieces lying on the mat unrecorded too (walked
    -- fresh on each drop; the dropped piece is never its own obstacle).
    local vopts = { guid = guid, strays = Placement.stray_obstacles(guid) }
    local ok, reason = Placement.validate_terrain_placement(fp, vopts)
    local final_fp, final_pos = fp, drop_pos
    if not ok then
        local corrected = Placement.project_terrain_to_legal(fp, fp.rotation_y, vopts)
        if corrected then
            final_fp = corrected
            final_pos = { corrected.origin[1], drop_pos[2], corrected.origin[2] }
            local obj = getObjectFromGUID(guid)
            if obj and obj.setPositionSmooth then
                obj.setPositionSmooth(final_pos)
            end
            -- D13: the nudge is a kept affordance, but it used to be silent
            -- here and in on_drop_husk while the deploy site announced its
            -- own (ui.lua resolve_place_confirm). Same wording shape and the
            -- same pale-blue colour so the three read as one feature.
            if printToAll then
                printToAll("Terrain placement nudged to a legal position", { r = 0.7, g = 0.9, b = 1 })
            end
        else
            local entry = Placement._find_tray_entry(guid)
            if entry then
                local obj = getObjectFromGUID(guid)
                if obj and obj.setPositionSmooth then
                    obj.setPositionSmooth(entry.tray_pos)
                end
            end
            Placement._say(player_color, "Placement rejected: " .. (reason or "invalid"), { 1, 0.5, 0.5 })
            Placement._hide_keepout_lines()
            return
        end
    end
    local placing_player = (State.placement.turn == 2) and "player2" or "player1"
    State.placement.pending_drop = {
        guid = guid,
        position = final_pos,
        rotation_y = final_fp.rotation_y,
        footprint = final_fp,
        kind = "terrain",
        placing_player = placing_player,
    }
    Events.fire("on_pending_drop", State.placement.pending_drop)
end

---@param guid string
---@param drop_pos table {x, y, z}
---@param player_color string|nil S193 (2.4): as on_drop_terrain
function Placement.on_drop_husk(guid, drop_pos, player_color)
    local ok, reason = Placement.validate_husk_placement(drop_pos)
    local final_pos = drop_pos
    if not ok then
        local corrected = Placement.project_husk_to_legal(drop_pos)
        if corrected then
            final_pos = corrected
            local obj = getObjectFromGUID(guid)
            if obj and obj.setPositionSmooth then
                obj.setPositionSmooth(final_pos)
            end
            -- D13: announce, matching the terrain and deploy sites.
            if printToAll then
                printToAll("Husk placement nudged to a legal position", { r = 0.7, g = 0.9, b = 1 })
            end
        else
            local home = State.husk_tray[guid]
            if home then
                local obj = getObjectFromGUID(guid)
                if obj and obj.setPositionSmooth then
                    obj.setPositionSmooth({ home.position.x, home.position.y, home.position.z })
                end
            end
            Placement._say(player_color, "Husk placement rejected: " .. (reason or "invalid"), { 1, 0.5, 0.5 })
            Placement._hide_keepout_lines()
            return
        end
    end
    -- Unauthored-terrain arbitration: if the drop overlaps a terrain piece
    -- with no card-DB regions and no TTS-tag synthetic region (the "we
    -- don't know" state), prompt the OPPONENT to allow or reject.
    -- Since D10, pieces with EITHER `tall` or `short` regions were already
    -- rejected by validate_husk_placement, so arbitration now covers exactly
    -- the unknown-piece case and nothing else.
    local needs_arbitration = false
    local arb_terrain_name
    local p = { final_pos[1], final_pos[3] }
    for _, entry in ipairs(State.terrain_pieces or {}) do
        if entry.footprint and (not entry.regions or #entry.regions == 0) then
            if Geometry.circle_overlaps_footprint(p, Placement.HUSK_BASE_RADIUS, entry.footprint) then
                needs_arbitration = true
                arb_terrain_name = entry.card_name
                break
            end
        end
    end
    local placing_player = (State.placement.turn == 2) and "player2" or "player1"
    State.placement.pending_drop = {
        guid = guid,
        position = final_pos,
        kind = "husk",
        requires_arbitration = needs_arbitration,
        placing_player = placing_player,
        arbitration_terrain = arb_terrain_name,
    }
    Events.fire("on_pending_drop", State.placement.pending_drop)
end

-- =========================================================
-- Confirm / cancel pending drop
-- =========================================================

---S85 F1 (fix round 4: a verdict, not a flag): where is the pending piece
---now, against the pending (release) position?
---  "here"  -- within the auto-correct tolerance in x/z, or unknowable (a
---             headless stub with no `getPosition`: nothing to compare);
---  "moved" -- farther than the tolerance (the live object and its x, y, z are
---             returned for the re-validation);
---  "gone"  -- no object at all, or a destroyed one: nothing to register.
---@param p table pending_drop
---@return string verdict
---@return table|nil obj
---@return number|nil x
---@return number|nil y
---@return number|nil z
function Placement._pending_piece_state(p)
    if not (getObjectFromGUID and type(p.position) == "table") then
        return "here"
    end
    local obj = getObjectFromGUID(p.guid)
    if obj == nil then
        return "gone"
    end
    local okd, dead = pcall(function()
        return obj.isDestroyed()
    end)
    if okd and dead == true then
        return "gone"
    end
    if not obj.getPosition then
        return "here"
    end
    local ok, pos = pcall(function()
        return obj.getPosition()
    end)
    if not ok or type(pos) ~= "table" then
        return "here"
    end
    local x, y, z = pos.x or pos[1], pos.y or pos[2], pos.z or pos[3]
    local px, pz = p.position[1] or p.position.x, p.position[3] or p.position.z
    if type(x) ~= "number" or type(z) ~= "number" or type(px) ~= "number" or type(pz) ~= "number" then
        return "here"
    end
    local dx, dz = x - px, z - pz
    if math.sqrt(dx * dx + dz * dz) > Placement._tolerance() + 1e-9 then
        return "moved", obj, x, y, z
    end
    -- S85 fix round 5 (v2 finding 4): a TERRAIN piece turned in place is
    -- "moved" too -- registering the pending footprint with the live yaw would
    -- desync the registry from the piece. No symmetry is assumed. Husks are
    -- round, so their yaw carries no geometry.
    if p.kind == "terrain" and type(p.rotation_y) == "number" and obj.getRotation then
        local okr, rot = pcall(function()
            return obj.getRotation()
        end)
        local ry = okr and type(rot) == "table" and (rot.y or rot[2]) or nil
        if type(ry) == "number" and Placement._yaw_delta(ry, p.rotation_y) > Placement.PENDING_YAW_TOLERANCE then
            return "moved", obj, x, y, z
        end
    end
    return "here"
end

---S85 fix round 5: how far a pending terrain piece may turn in place (degrees)
---before the confirm re-judges it. 3 degrees: a TTS rest wobble is well under
---it, and 3 degrees swings the corner of the largest shipped piece (about 7.6"
---square, a 5.4" half-diagonal) by 5.4 x sin(3) = 0.28" -- inside the 0.3" bot
---jitter and the 0.5" position tolerance, so a turn this small cannot change a
---verdict the position check would not also have caught.
Placement.PENDING_YAW_TOLERANCE = 3

---The smallest angle between two yaws, in degrees (0..180), across the 0/360
---wrap: 359 and 1 are 2 degrees apart.
---@param a number
---@param b number
---@return number
function Placement._yaw_delta(a, b)
    return math.abs(((a - b + 180) % 360) - 180)
end

---S85 fix round 4 (ruling BOT3-ctl-5): a pending piece that came to rest
---beyond the tolerance -- a hand drop released with momentum slides on, and
---`pending_drop.position` is the RELEASE point -- is judged again where it
---now lies, with the same validator the drop path uses, at its CURRENT yaw:
---terrain by its footprint (probe, else the OBB, exactly as `_handle_drop`
---builds it) and `validate_terrain_placement`; a husk by
---`validate_husk_placement`. STRICT: no auto-correct nudge here (the confirm
---is the player's "yes, there"; a silent move after it would be a surprise).
---Legal -> `pending_drop` is updated to where the piece lies, and the caller
---registers it there. Not legal, off the mat (the `_handle_drop` envelope),
---not at rest, a husk that was arbitrated (the opponent allowed the OLD spot)
---or one that now needs arbitration -> false, and the caller cancels.
---@param p table pending_drop
---@param obj table the live piece
---@param x number
---@param y number
---@param z number
---@return boolean repended
function Placement._repend_where_it_rests(p, obj, x, y, z)
    local bb = Config.BATTLEFIELD_BOUNDS
    if x < bb.min_x - 0.5 or x > bb.max_x + 0.5 or z < bb.min_z - 0.5 or z > bb.max_z + 0.5 then
        return false
    end
    local okr, resting = pcall(function()
        return obj.resting
    end)
    if not (okr and resting == true) then
        return false
    end
    if p.kind == "terrain" then
        local okp, fp = pcall(Geometry.probe_footprint, p.guid, { resolution = 0.25 })
        fp = okp and fp or nil
        if not fp then
            pcall(function()
                local bounds = obj.getBoundsNormalized and obj.getBoundsNormalized()
                local rot = obj.getRotation and obj.getRotation() or { y = 0 }
                if bounds and bounds.size then
                    fp = Geometry.obb_footprint({ x = x, y = y, z = z }, bounds.size, rot.y or 0)
                end
            end)
        end
        if not fp then
            return false
        end
        -- S263: against the strays too, walked fresh (the pending piece is
        -- the one judged, so never its own obstacle).
        local okv, legal = pcall(Placement.validate_terrain_placement, fp, { guid = p.guid })
        if not (okv and legal == true) then
            return false
        end
        p.position = { x, y, z }
        p.footprint = fp
        p.rotation_y = fp.rotation_y
        return true
    elseif p.kind == "husk" then
        if p.requires_arbitration then
            return false
        end
        local at = { x, y, z }
        local okv, legal = pcall(Placement.validate_husk_placement, at)
        if not (okv and legal == true) then
            return false
        end
        for _, entry in ipairs(State.terrain_pieces or {}) do
            if entry.footprint and (not entry.regions or #entry.regions == 0) then
                if Geometry.circle_overlaps_footprint({ x, z }, Placement.HUSK_BASE_RADIUS, entry.footprint) then
                    return false
                end
            end
        end
        p.position = at
        return true
    end
    return false
end

---Confirm the pending drop: register the piece, lock it, advance turn.
function Placement.confirm_pending()
    local p = State.placement.pending_drop
    if not p then
        return
    end
    -- S263 (owner decision): unrecorded pieces on the mat go home (never the
    -- pending piece).
    if p.kind == "terrain" then
        Placement._sweep_in_terrain_stage(p.guid)
    end
    -- S85 fix round 1 (F1, ruling BOT3-t): the physical piece must still be
    -- where the pending drop says. A piece knocked or dragged away between the
    -- drop and the confirm (off the mat, onto another spot, back to its tray)
    -- would otherwise be registered at a spot it is not on -- terrain every
    -- later spacing / LoS / husk check reads, or an active husk nobody can
    -- see. The threshold is the engine's own auto-correct tolerance: a nudge
    -- still landing is within it by construction. Engine-side, so a human's
    -- confirm gets the same protection as the bot's.
    -- Fix round 4 (BOT3-ctl-5): a piece that slid on but rests legally on the
    -- mat is registered where it lies; everything else that is not "here"
    -- cancels as before.
    local where, mobj, mx, my, mz = Placement._pending_piece_state(p)
    if where == "moved" and Placement._repend_where_it_rests(p, mobj, mx, my, mz) then
        where = "here"
        if printToAll then
            printToAll("Placement confirmed where the piece came to rest.", { r = 0.7, g = 0.9, b = 1 })
        end
    end
    if where ~= "here" then
        if printToAll then
            printToAll(
                "Placement cancelled: the piece is no longer where it was dropped. Drop it again.",
                { r = 1, g = 0.7, b = 0.3 }
            )
        end
        Placement.cancel_pending()
        -- S85 fix round 3 (v2 finding 2): an arbitration Allow that this turns
        -- into a cancel must hand the seat back to the placer, exactly as an
        -- explicit Cancel does (ui.lua resolve_placement_confirm); the turn
        -- itself never moved.
        if p.requires_arbitration and p.placing_player and Bridge and Bridge.switch_seat_for_player then
            pcall(Bridge.switch_seat_for_player, p.placing_player)
        end
        return
    end
    if p.kind == "terrain" then
        local entry = Placement._find_tray_entry(p.guid)
        local obj = getObjectFromGUID(p.guid)
        -- Resolve card_name. Tray entries set this at capture time, but
        -- legacy trays (saved before 2H-30) may not, so fall back to a
        -- live Nickname read off the TTS object. Apply the alias map in
        -- both paths so singular/plural mismatches resolve to the
        -- canonical CARD_DB name.
        local card_name = entry and entry.card_name or ""
        if (card_name == "" or card_name == nil) and obj and obj.getName then
            local live_nick = obj.getName() or ""
            card_name = Placement.NICKNAME_ALIASES[live_nick] or live_nick
        end
        -- Region resolution priority handled inside Terrain.register_terrain:
        --   1. Card-DB `regions` for this piece's texture variant (authored
        --      via scripts/terrain_region_editor.py).
        --   2. Synthetic full-footprint region from `tag_kind` if the TTS
        --      object carries a `tall_obstacle` / `short_obstacle` tag.
        --   3. None — pass-through; the husk arbitration prompt covers it.
        local tag_kind
        if obj and obj.hasTag then
            if obj.hasTag("tall_obstacle") then
                tag_kind = "tall"
            elseif obj.hasTag("short_obstacle") then
                tag_kind = "short"
            end
        end
        local texture_url
        if obj and obj.getCustomObject then
            local ok, custom = pcall(function()
                return obj.getCustomObject()
            end)
            if ok and custom then
                texture_url = custom.image or custom.image_url
            end
        end
        local rotation_y = 0
        if obj and obj.getRotation then
            local rot = obj.getRotation()
            if rot then
                rotation_y = rot.y or 0
            end
        end
        Terrain.register_terrain({
            guid = p.guid,
            card_name = card_name,
            owner = entry and entry.owner or "",
            position = p.position,
            footprint = p.footprint,
            size = entry and entry.size or nil,
            rotation_y = rotation_y,
            tag_kind = tag_kind,
            texture_url = texture_url,
        })
        if obj and obj.setLock then
            obj.setLock(true)
        end
    elseif p.kind == "husk" then
        -- S35 MG-1: the ONE generator. Minting inline here (as this did) is
        -- what let a reload -- which resets the counter but restores the
        -- husks -- re-mint a live id.
        local husk_id = State.next_husk_id()
        -- `active = true` is the gate `Endgame.get_active_husks` filters
        -- by; without it end-phase claim flow finds zero husks and skips.
        State.husks[husk_id] = { guid = p.guid, position = p.position, relic_name = nil, active = true }
        local obj = getObjectFromGUID(p.guid)
        if obj and obj.setLock then
            obj.setLock(true)
        end
        -- Surface the contested halo immediately so the placing player can
        -- see the 1" claim radius growing as each husk lands, not just at
        -- Placement.complete. _show_contested_halos is idempotent.
        Placement._show_contested_halos()
    end
    State.placement.pending_drop = nil
    Placement._hide_keepout_lines()
    Placement._advance_turn()
end

---Cancel the pending drop: return piece to tray; do not advance turn.
function Placement.cancel_pending()
    local p = State.placement.pending_drop
    if not p then
        return
    end
    if p.kind == "terrain" then
        local entry = Placement._find_tray_entry(p.guid)
        if entry then
            local obj = getObjectFromGUID(p.guid)
            if obj and obj.setPositionSmooth then
                obj.setPositionSmooth(entry.tray_pos)
            end
        end
    elseif p.kind == "husk" then
        local home = State.husk_tray[p.guid]
        if home then
            local obj = getObjectFromGUID(p.guid)
            if obj and obj.setPositionSmooth then
                obj.setPositionSmooth({ home.position.x, home.position.y, home.position.z })
            end
        end
    end
    State.placement.pending_drop = nil
    Placement._hide_keepout_lines()
end

-- =========================================================
-- Skip on agreement
-- =========================================================

---Request to skip remaining terrain placements (rules §3.2: "If both players
---agree a piece won't fit, terrain placement ends early"). The first skip is a
---PROPOSAL: it hands the turn to the other player, who confirms with their own
---skip (-> husks) or places a piece, which cancels the proposal and play goes
---on as if it had not been made (S239; Placement._advance_turn). Idempotent on
---repeat calls from the same player.
---@param player "player1"|"player2"
function Placement.request_skip(player)
    local key = (player == "player2") and "p2" or "p1"
    if State.placement.skip_request[key] then
        return -- already flagged; wait for the other player
    end
    -- S263 (owner decision): unrecorded pieces on the mat go home first.
    Placement._sweep_in_terrain_stage(nil)
    State.placement.skip_request[key] = true
    if State.placement.skip_request.p1 and State.placement.skip_request.p2 then
        -- Both players agreed → end terrain placement, jump to husks.
        State.placement.stage = "husks"
        State.placement._stage_placements = 0
        State.placement.skip_request = { p1 = false, p2 = false }
        State.placement.banked = { p1 = 0, p2 = 0 }
        -- Duplicate of the terrain → husks transition in _enter_next_stage.
        -- Both writers must read the SAME turn source or they drift.
        local first_terrain = _first_turn()
        State.placement.turn = (first_terrain == 1) and 2 or 1
        Placement._set_tts_turn_indicator()
        if printToAll then
            printToAll("Both players skipped remaining terrain. Moving to husk placement.", { r = 0.7, g = 0.9, b = 1 })
        end
        -- Same cleanup that runs on the normal (all-placed) terrain → husks
        -- transition: destruct unplaced tray pieces + the empty bags.
        Placement._destruct_unplaced_and_bags()
        Events.fire("on_placement_stage_change", { stage = "husks" })
    else
        -- Only one player has skipped — switch turn so the other can decide.
        State.placement.turn = (State.placement.turn == 1) and 2 or 1
        Placement._set_tts_turn_indicator()
        if printToAll then
            local p_label = (player == "player1") and "Player 1 (Red)" or "Player 2 (Blue)"
            local other = (player == "player1") and "Player 2 (Blue)" or "Player 1 (Red)"
            printToAll(
                p_label
                    .. " wishes to end terrain placement. "
                    .. other
                    .. ": click Skip rest to confirm, or place a piece to continue.",
                { r = 1, g = 1, b = 0.6 }
            )
        end
        Events.fire("on_placement_stage_change", { stage = State.placement.stage })
    end
end

---Pop an unused tray husk and smooth-move it to a battlefield position.
---"Unused" = a `State.husk_tray` GUID that doesn't appear as `guid` on any
---active `State.husks` entry. Returns the GUID of the spawned husk, or nil
---if every tray husk is already on the battlefield (which under §3.3 means
---an upstream bug — caller hard-errors). Headless / test environments
---without `getObjectFromGUID` skip the physical move and still return the
---chosen GUID so the engine path stays exercisable.
---@param position table {x, y, z} world position
---@return string|nil husk_guid
-- =========================================================
-- Debug: auto-place 4 husks during husks stage
-- =========================================================

---Preset positions used by `Placement.auto_place_husks`. 2x2 grid centred on
---the battlefield; the closest pair is 12" apart, clear of the rim-to-rim
---centre threshold (`husk_min_center_distance()` = 10.8"), and every position
---is inside bounds and outside all four deployment arcs.
Placement.AUTO_HUSK_POSITIONS = {
    { x = -6, y = 1, z = -6 },
    { x = 6, y = 1, z = -6 },
    { x = -6, y = 1, z = 6 },
    { x = 6, y = 1, z = 6 },
}

---Test helper: snap all 4 tray husks onto preset battlefield positions,
---register them in `State.husks`, and jump placement to "done". Only valid
---during the husks-placement stage. Bypasses validation + confirm dialog
---so the player can skip the manual drag-and-drop for faster live testing.
---@return boolean ok, string|nil reason
function Placement.auto_place_husks()
    if not State.placement or State.placement.stage ~= "husks" then
        return false, "auto-husks only available during husks-placement stage"
    end
    if not State.husk_tray then
        return false, "husk tray not captured — setup not advanced far enough"
    end

    local tray_guids = {}
    for guid, _ in pairs(State.husk_tray) do
        table.insert(tray_guids, guid)
    end
    table.sort(tray_guids) -- deterministic ordering for repeatable test layouts
    if #tray_guids < 4 then
        return false, "expected 4 husks in tray, found " .. #tray_guids
    end

    -- Skip any husks already registered (e.g. player placed one then clicked
    -- the button); only place the remaining ones into the remaining slots.
    local placed_guids = {}
    for _, husk in pairs(State.husks or {}) do
        if husk.guid then
            placed_guids[husk.guid] = true
        end
    end

    local slot_idx = 1
    for _, guid in ipairs(tray_guids) do
        if not placed_guids[guid] and slot_idx <= #Placement.AUTO_HUSK_POSITIONS then
            local pos = Placement.AUTO_HUSK_POSITIONS[slot_idx]
            slot_idx = slot_idx + 1

            -- Physical move + lock.
            if getObjectFromGUID then
                local obj = getObjectFromGUID(guid)
                if obj then
                    if obj.setLock then
                        obj.setLock(false)
                    end
                    if obj.setPositionSmooth then
                        obj.setPositionSmooth({ pos.x, pos.y, pos.z })
                    end
                    if obj.setRotationSmooth then
                        obj.setRotationSmooth({ 0, 0, 0 })
                    end
                    if Wait and Wait.frames then
                        _lock_after_frames(obj, 20)
                    elseif obj.setLock then
                        obj.setLock(true)
                    end
                end
            end

            -- Engine bookkeeping mirroring `Placement.confirm_pending` for husks.
            -- S35 MG-1: through the ONE generator (see State.next_husk_id).
            local husk_id = State.next_husk_id()
            State.husks[husk_id] = {
                guid = guid,
                position = { pos.x, pos.y, pos.z },
                relic_name = nil,
                active = true,
            }
        end
    end

    -- Refresh contested halos and jump straight to "done".
    Placement._show_contested_halos()
    Placement._hide_keepout_lines()
    State.placement.pending_drop = nil
    State.placement.stage = "done"
    Events.fire("on_placement_stage_change", { stage = "done" })
    Placement.complete()
    if printToAll then
        printToAll(
            "[Auto-Husks] Placed " .. (slot_idx - 1) .. " husks at preset positions; placement complete.",
            { 0.5, 1, 0.5 }
        )
    end
    return true
end

function Placement.spawn_husk_at(position)
    if not State.husk_tray then
        return nil
    end
    local in_use = {}
    for _, husk in pairs(State.husks or {}) do
        if husk.guid then
            in_use[husk.guid] = true
        end
    end
    local chosen
    for guid, _ in pairs(State.husk_tray) do
        if not in_use[guid] then
            chosen = guid
            break
        end
    end
    if not chosen then
        return nil
    end
    if getObjectFromGUID then
        local obj = getObjectFromGUID(chosen)
        if obj then
            if obj.setLock then
                obj.setLock(false)
            end
            if obj.setPositionSmooth then
                obj.setPositionSmooth({ position[1], position[2], position[3] })
            end
            if obj.setRotation then
                obj.setRotation({ 0, 0, 0 })
            end
            if Wait and Wait.frames then
                _lock_after_frames(obj, 30)
            elseif obj.setLock then
                obj.setLock(true)
            end
        end
    end
    return chosen
end

---Return a husk to its home tray position (used by the stage 2 claiming flow,
---and by relic-carrier defeat). Not called from this phase.
---@param husk_guid string
function Placement.return_husk_to_tray(husk_guid)
    local entry = State.husk_tray[husk_guid]
    if not entry then
        return
    end
    local obj = getObjectFromGUID(husk_guid)
    if not obj then
        return
    end
    if obj.setLock then
        obj.setLock(false)
    end
    if obj.setPositionSmooth then
        obj.setPositionSmooth({ entry.position.x, entry.position.y, entry.position.z })
    end
    if obj.setRotationSmooth then
        obj.setRotationSmooth({ 0, entry.rotation_y, 0 })
    end
    if Wait and Wait.frames then
        _lock_after_frames(obj, 20)
    elseif obj.setLock then
        obj.setLock(true)
    end
end
