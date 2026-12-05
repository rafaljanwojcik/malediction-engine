-- S193 (owner ruling 2026-12-05): a unit whose base already CLIPS an obstacle
-- region at the start of a move may not move so that its base goes DEEPER
-- into that region. Along the edge or out is free.
--
-- WHAT WAS WRONG. Terrain.band_blocked_by_region's exemption 2 (origin base
-- clipping, centre outside) tested that region with the centre-line rule
-- only, so a segment whose centre line stays outside could sweep the base
-- deeper: straight into the face by less than the clip, or along a line that
-- grazes a corner (s60 B4: the path search's first leg (0,0)->(-1.06,2.125)
-- round the block). The forced-move stop (Terrain.first_region_contact,
-- exemption 2) already read "the clip may not get DEEPER": the centre's
-- distance to the polygon may not fall below the origin's. The band now uses
-- the same measure (Terrain.CLIP_DEPTH_EPS_SQ is the shared slack).
--
-- Flying: Movement.has_clear_charge_path skips the band for a flyer (rules
-- 15: "Can move over obstacles"), so a flyer is untouched.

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
    Bridge._base_radius_cache = {}
    State.current_phase = "action"
    State.initiative = "player1"
    State.active_player = "player1"
    State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
end

before_each(function()
    _tts_mock.snapshot()
    reset_all()
end)

after_each(function()
    _tts_mock.restore()
end)

local KINDS = { tall = true, short = true }
local FAST = { acc = 0, pow = "2/1", rng = 0, spd = 10, def = 3, hp = 20 }
local FLYING = { { name = "Flying", level = 1 } }

local function unit(id, pos, opts)
    opts = opts or {}
    State.add_test_unit({
        unit_id = id,
        card_name = id,
        owner = "player1",
        position = pos,
        guid = "standee_" .. id,
        max_health = 20,
        health = 20,
        stats = opts.stats or FAST,
        skills = opts.skills or {},
    })
    EffectRegistry.register_unit_skills(id)
end

---s60 B4's block: x in [-2.5, -0.5], z in [-1, 1]. A 1.1" base at the
---origin clips it 0.6" (centre 0.5" from the face x = -0.5).
local function edge_block(kind)
    local poly = { { -2.5, -1 }, { -0.5, -1 }, { -0.5, 1 }, { -2.5, 1 } }
    Terrain.register_terrain({
        guid = "edge",
        card_name = "Edge Block",
        position = { -1.5, 0, 0 },
        footprint = Geometry.make_footprint({ poly }, { -1.5, 0 }, 0),
        regions = { { kind = kind or "tall", polygon = poly } },
        skills = {},
    })
end

local function band(a, b, r)
    return (Terrain.band_blocked_by_region({ a[1], 1, a[2] }, { b[1], 1, b[2] }, r or 1.1, KINDS))
end

---Run `body` once outside a query memo and once inside one (the region index
---path), so both copies of exemption 2 are judged.
local function both_paths(body)
    assert.is_nil(Terrain._region_index(), "PRECONDITION: no region index outside a memo")
    body("plain")
    Movement.query_memo_open()
    Terrain.query_memo_begin()
    local ok, err = pcall(function()
        assert.is_not_nil(Terrain._region_index(), "PRECONDITION: the region index is built inside the memo")
        body("indexed")
    end)
    Terrain.query_memo_end()
    Movement.query_memo_close()
    if not ok then
        error(err, 0)
    end
    -- a replaced geometry reader turns the split off: the third copy
    local stock = Geometry.point_in_footprint
    Geometry.point_in_footprint = function(p, fp)
        return stock(p, fp)
    end
    ok, err = pcall(function()
        assert.is_false(Geometry._splits_ok(), "PRECONDITION: the split is off")
        body("no split")
    end)
    Geometry.point_in_footprint = stock
    if not ok then
        error(err, 0)
    end
end

describe("S193 clip-deeper: exemption 2 refuses a segment that deepens the clip", function()
    it("C0. PRECONDITION: the origin base clips the block and its centre is outside", function()
        edge_block()
        assert.is_true(Terrain.circle_overlaps_region({ 0, 1, 0 }, 1.1, KINDS))
        assert.is_false(Terrain.segment_blocked_by_region({ 0, 1, 0 }, { -0.3, 1, 0 }, KINDS))
    end)

    it("C1. straight into the face, centre line short of it, is refused", function()
        edge_block()
        both_paths(function(tag)
            assert.is_true(band({ 0, 0 }, { -0.3, 0 }), tag .. ": 0.3 deeper")
            assert.is_true(band({ 0, 0 }, { -0.01, 0 }), tag .. ": 0.01 deeper is still deeper")
        end)
    end)

    it("C2. s60 B4's corner-grazing first leg is refused", function()
        edge_block()
        both_paths(function(tag)
            assert.is_false(
                Terrain.segment_blocked_by_region({ 0, 1, 0 }, { -1.06, 1, 2.125 }, KINDS),
                tag .. ": PRECONDITION the centre line misses the corner"
            )
            assert.is_true(band({ 0, 0 }, { -1.06, 2.125 }), tag)
        end)
    end)

    it("C3. along the edge (same depth) and out are accepted", function()
        edge_block()
        both_paths(function(tag)
            assert.is_false(band({ 0, 0 }, { 0, 0.9 }), tag .. ": along the face")
            assert.is_false(band({ 0, 0 }, { 0, -0.9 }), tag .. ": along the face, the other way")
            assert.is_false(band({ 0, 0 }, { 6, 0 }), tag .. ": straight out")
            assert.is_false(band({ 0, 0 }, { 3, 2.5 }), tag .. ": out on a diagonal")
            assert.is_false(band({ 0, 0 }, { 0.01, 0 }), tag .. ": 0.01 out")
        end)
    end)

    it("C4. the centre line crossing is still refused (unchanged)", function()
        edge_block()
        both_paths(function(tag)
            assert.is_true(band({ 0, 0 }, { -5, 0 }), tag)
        end)
    end)

    it("C5. a base fully clear at the origin behaves as before (the capsule)", function()
        edge_block()
        both_paths(function(tag)
            assert.is_false(band({ 2, 0 }, { 1.5, 0 }), tag .. ": rim stops at x = 0.4")
            assert.is_true(band({ 2, 0 }, { 0.5, 0 }), tag .. ": rim reaches x = -0.6")
        end)
    end)

    it("C6. Movement.validate_move refuses a chord that dips deeper to a clear landing; out is accepted", function()
        -- A landing that still clips is refused by the destination check for
        -- everyone, so a move can only show the band on a chord that dips
        -- deeper and ends clear: B4's leg, whose landing is 1.26" from the
        -- corner (clear of a 1.1" base). At 2.5" no detour reaches it.
        edge_block("short")
        unit("A", { 0, 1, 0 })
        Bridge.get_base_radius = function()
            return 1.1
        end
        assert.is_false(
            Terrain.circle_overlaps_region({ -1.06, 1, 2.125 }, 1.1, KINDS),
            "PRECONDITION: the landing is clear"
        )
        local dip = Movement.validate_move("A", { -1.06, 1, 2.125 }, { max_inches = 2.5 })
        assert.is_false(dip.valid)
        assert.is_true(Movement.validate_move("A", { 6, 1, 0 }).valid, "out")
        assert.is_true(Movement.validate_move("A", { 0, 1, 2.5 }, { max_inches = 2.5 }).valid, "along, then clear")
    end)

    it("C7. the path search no longer returns s60 B4's deeper curve; the legal one goes up the face first", function()
        -- Before S193 the witness was 7.29": (0,0) -> (-1.06, 2.125), a first
        -- leg that dips 0.5" deeper past the corner (C2). Under the ruling a
        -- legal route still exists at SPD 10 -- along the face to (0, 2), now
        -- clear of the block, then round it -- 8.01". So s60 B4 / B4b's
        -- "through" at SPD 10 stays VALID; their 6" bound is kept.
        edge_block("short")
        unit("A", { 0, 1, 0 })
        Bridge.get_base_radius = function()
            return 1.1
        end
        local found = Movement.find_move_path("A", { -5, 1, 0 }, { max_inches = 10 })
        assert.is_not_nil(found)
        assert.is_true(found.path_inches > 7.5, "not the 7.29 curve: " .. tostring(found.path_inches))
        for i = 1, #found.path - 1 do
            local p, q = found.path[i], found.path[i + 1]
            assert.is_false(band({ p[1], p[3] }, { q[1], q[3] }), "leg " .. i .. " is legal")
        end
        local first = found.path[2]
        assert.is_true(first[3] > 1.5, "the first leg climbs the face")
        assert.is_true(Movement.validate_move("A", { -5, 1, 0 }).valid)
        assert.is_false(Movement.validate_move("A", { -5, 1, 0 }, { max_inches = 7.9 }).valid, "no route under 8")
    end)

    it("C8. a flyer is unchanged: its move into the face is legal while the landing is clear", function()
        -- Rules 15 Flying: "Can move over obstacles and other models." The
        -- band is skipped for flyers; only the landing check applies.
        edge_block("short")
        unit("A", { 0, 1, 0 }, { skills = FLYING })
        Bridge.get_base_radius = function()
            return 1.1
        end
        assert.is_true(Movement.is_flying("A"))
        -- a landing that still clips is refused by the destination check for
        -- everyone; a flyer's path over the block to a clear landing is legal
        local over = Movement.validate_move("A", { -4, 1, 0 })
        assert.is_true(over.valid, over.reason)
    end)

    it("C9. the depth slack is the shared constant and is tiny", function()
        assert.is_number(Terrain.CLIP_DEPTH_EPS_SQ)
        assert.is_true(Terrain.CLIP_DEPTH_EPS_SQ > 0 and Terrain.CLIP_DEPTH_EPS_SQ <= 1e-6)
    end)
end)
