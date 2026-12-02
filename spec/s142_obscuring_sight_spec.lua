-- S142 -- Obscuring blocks line of SIGHT for every trace that is one, and a
-- target partly inside a Deathshroud Mire is seen through its open part.
--
-- Authority (card text > July 2026 FAQ / rulebook > owner rulings):
--   SKILL_DB "Obscuring": "Only units on this terrain can trace line of sight
--     through it."
--   July 2026 FAQ p18, DEATHSHROUD MIRE: "Q: Does the Obscuring ability block
--     LoS for abilities and spells? A: Yes." / "Q: Does the Obscuring ability
--     block LoE for abilities and spells? A: No." / "Q: Can a unit outside of
--     this terrain trace LoS to another unit that is only halfway inside?
--     A: It cannot trace Los to any part of the unit through the mire."
--   Owner ruling 2026-11-16: a target is visible when a line to ANY point of
--     its base does not cross the mire (a line that crosses it does not count).
--   game_rules §8 (RB p11): LoS is traced "from the center of the originating
--     unit's base to any point on the target's base"; §6.5: a shift traces LoS
--     "to a chosen destination point".
--
-- Fixtures (S142 fix round, m1): REAL Deathshroud Mire pieces as the live
-- capture probed them (scripts/bot_match/terrain_fixture.lua, seeker box
-- "vorendal"), each mounted at the origin with its own texture so CARD_DB
-- resolves its own regions:
--   MIRE_3 (terrain_3, texture 445BC...): no tall / short region -- a line
--     over it is screened by Obscuring alone. Footprint x [-1.902, 1.598],
--     z [-1.755, 1.745].
--   MIRE_4 (terrain_4, texture F4088...): two tall regions (south z < -0.8,
--     north z > 0.1); the band between them is region-free.
-- Every base is the live standee size, 1.2" (unit.base_radius), and every unit
-- a REAL CARD_DB row. Each geometric claim a test leans on is asserted as a
-- "fixture:" line first.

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
require("flow")
require("test_harness")
require("main")
require("bot")

local PRISTINE_EVENTS = Events.snapshot()
local PP = Bot._PP
local H = Bot._H

local FIXTURE = dofile("scripts/bot_match/terrain_fixture.lua")
local function piece(key)
    for _, p in ipairs(FIXTURE.vorendal) do
        if p.key == key then
            assert(p.card_name == "Deathshroud Mire", "fixture drift: " .. key)
            return p
        end
    end
    error("fixture drift: no vorendal " .. key)
end

local RAIDER = "Boneclaw Raider" -- SPD 6, RNG 0
local LONDRIEL = "Londriel, Spellwarden" -- RNG 8
local CROSSBOW = "Citadel Crossbowman" -- RNG 8 (the s115 fire-post shooter)
local R = 1.2 -- a live standee base

local saved = {}
local function stub(tbl, key, fn)
    table.insert(saved, { tbl = tbl, key = key, val = tbl[key] })
    tbl[key] = fn
end

local said = {}

before_each(function()
    _tts_mock.snapshot()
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
    APSkills.reset()
    Legacies.reset()
    ResolutionStack.reset()
    Phases._action_mode = nil
    State.current_phase = "action"
    State.round = 3
    State.initiative = "player1"
    State.active_player = "player1"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    State.husks = {}
    Bot.stop()
    Bot.eval_reset()
    Bot._levels = {}
    Bot.TUNE_OFF = {}
    PP.reset_game_state()
    H.reset()
    said = {}
    stub(_G, "printToAll", function(m)
        said[#said + 1] = tostring(m)
    end)
    stub(Bridge, "show_spell_target_buttons", function() end)
    stub(Bridge, "show_attack_target_buttons", function() end)
    stub(Bridge, "clear_unit_buttons", function() end)
end)

after_each(function()
    for i = #saved, 1, -1 do
        local s = saved[i]
        s.tbl[s.key] = s.val
    end
    saved = {}
    H.reset()
    Bot.TUNE_OFF = {}
    Terrain.reset()
    Events.restore(PRISTINE_EVENTS)
    _tts_mock.restore()
end)

---Mount a real vorendal Mire piece at (cx, cz), unrotated.
local function mire(key, cx, cz, guid)
    cx, cz = cx or 0, cz or 0
    local p = piece(key)
    local poly = {}
    for _, v in ipairs(p.polygons[1]) do
        poly[#poly + 1] = { v[1] + cx, v[2] + cz }
    end
    Terrain.register_terrain({
        guid = guid or key,
        card_name = "Deathshroud Mire",
        owner = "player1",
        position = { cx, 0, cz },
        footprint = Geometry.make_footprint({ poly }, { cx, cz }, 0),
        rotation_y = 0,
        texture_url = p.image,
    })
    return State.terrain_pieces[#State.terrain_pieces]
end

local function card_unit(id, owner, pos, card_name)
    local card = CARD_DB[card_name]
    assert(card, "fixture drift: no CARD_DB row for " .. card_name)
    local stats = Bridge._map_card_stats(card)
    local skills = {}
    for _, s in ipairs(card.skills or {}) do
        table.insert(skills, { name = s.name, level = s.level })
    end
    State.add_test_unit({
        unit_id = id,
        owner = owner,
        card_name = card_name,
        position = pos,
        stats = stats,
        skills = skills,
        max_health = stats.hp,
        health = stats.hp,
        base_radius = R,
    })
    State.units[id].rank = card.rank
    EffectRegistry.register_unit_skills(id)
    return id
end

local function on(uid)
    return Terrain.is_on_terrain(uid, State.terrain_pieces[1])
end

local function plain_los(a, b)
    local ua, ub = State.units[a], State.units[b]
    return Movement.has_los_to_base(ua.position, ub.position, R, { ua.guid, ub.guid }).clear
end

describe("S142 F -- the fixture is the real piece", function()
    it("F1. both pieces carry Obscuring; MIRE_3 has no region, MIRE_4 has its two tall ones", function()
        local e3 = mire("terrain_3")
        assert.is_truthy(Terrain._has_skill(e3, "Obscuring"))
        assert.are.equal(0, #e3.regions)
        Terrain.reset()
        local e4 = mire("terrain_4")
        assert.are.equal(2, #e4.regions)
        assert.are.equal("tall", e4.regions[1].kind)
        -- the band between the two regions is open
        assert.is_true(Movement.has_loe({ -8, 1, -0.35 }, { 2.5, 1, -0.6 }).clear)
        assert.are.equal(R, Movement.base_radius_of({ base_radius = R }))
    end)
end)

describe("S142 PT -- a target partly inside the mire (owner ruling 2026-11-16)", function()
    -- Caps measured on MIRE_3 (centre inside the piece, a sliver of the 1.2"
    -- rim outside): for each, the rim samples k (angle 2*pi*k/32) that lie
    -- outside, and a shooter 10" out along the cap's direction.
    local CAPS = {
        { name = "east", c = { 0.43, 0.0 }, deg = 0 }, -- k 31, 0, 1
        { name = "north", c = { -0.15, 0.58 }, deg = 90 }, -- k 7, 8, 9
        { name = "west", c = { -0.74, 0.0 }, deg = 180 }, -- k 15-19
        { name = "south", c = { -0.15, -0.59 }, deg = 270 }, -- k 23, 24, 25
        { name = "south-west (oblique)", c = { -0.6, -0.26 }, deg = 210 }, -- k 17, 18, 19 only
        { name = "north-west (oblique)", c = { -0.659, 0.509 }, deg = 135 }, -- k 9-12
        { name = "south-east (oblique)", c = { 0.402, -0.552 }, deg = 315 }, -- k 27, 28, 29, 0
    }

    for _, cap in ipairs(CAPS) do
        it("PT1. " .. cap.name .. ": seen from the open side, hidden from the far side", function()
            mire("terrain_3")
            local th = math.rad(cap.deg)
            local near = { cap.c[1] + 10 * math.cos(th), 1, cap.c[2] + 10 * math.sin(th) }
            local far = { cap.c[1] - 10 * math.cos(th), 1, cap.c[2] - 10 * math.sin(th) }
            card_unit("T", "player2", { cap.c[1], 1, cap.c[2] }, RAIDER)
            card_unit("A", "player1", near, LONDRIEL)
            assert.is_true(on("T"), "fixture: T straddles the edge")
            assert.is_true(
                Geometry.point_in_footprint(cap.c, State.terrain_pieces[1].footprint),
                "fixture: T's centre is inside, so the centre line is screened"
            )
            assert.is_false(Terrain.check_obscuring("A", "T"), "the open sliver is seen")
            State.units.A.position = far
            assert.is_false(on("A"), "fixture: the far shooter is off the piece")
            assert.is_true(Terrain.check_obscuring("A", "T"), "every line to the sliver crosses the mire")
        end)
    end

    it("PT1b. the big Mire (terrain_1): only the TRUE rim's top pokes out; the base's diagonal stays in", function()
        -- terrain_1's north-west edge (-2.591, 3.19) -> (-1.091, 3.69) rises
        -- to the east, so the rim's top (-1.84, 3.5) is outside while the
        -- points (x + d, z + d) of the base's diagonal are all inside.
        local e = mire("terrain_1")
        card_unit("T", "player2", { -1.84, 1, 2.3 }, RAIDER)
        card_unit("A", "player1", { -1.84, 1, 12.3 }, LONDRIEL)
        local fp = e.footprint
        assert.is_false(Geometry.point_in_footprint({ -1.84, 3.5 }, fp), "fixture: the rim's top is out")
        for _, d in ipairs({ -1.2, -0.6, 0, 0.6, 1.2 }) do
            assert.is_true(Geometry.point_in_footprint({ -1.84 + d, 2.3 + d }, fp), "fixture: diagonal " .. d)
        end
        assert.is_false(Terrain.check_obscuring("A", "T"), "the top of the base is seen")
    end)

    it("PT2. a target wholly inside is hidden from outside; a ranged attack says so", function()
        mire("terrain_3")
        card_unit("A", "player1", { -9.5, 1, 0 }, LONDRIEL)
        card_unit("T", "player2", { -0.15, 1, 0 }, RAIDER)
        assert.is_true(
            Geometry.circle_inside_footprint({ -0.15, 0 }, R, State.terrain_pieces[1].footprint),
            "fixture: T's whole base is inside"
        )
        assert.is_true(Terrain.check_obscuring("A", "T"))
        local res = Combat.validate_ranged_attack("A", "T")
        assert.is_false(res.valid)
        assert.are.equal("obscured by terrain", res.reason)
    end)

    it("PT3. MIRE_4 with its regions: plain sight clear both ways, the mire alone decides", function()
        mire("terrain_4")
        card_unit("T", "player2", { 2.5, 1, -0.6 }, RAIDER) -- straddles the east edge
        card_unit("A", "player1", { -6, 1, -0.35 }, LONDRIEL) -- west, through the open band
        assert.is_true(on("T"), "fixture: T is on the piece")
        assert.is_false(
            Terrain.circle_overlaps_region({ 2.5, 1, -0.6 }, R, { tall = true, short = true }),
            "fixture: T stands clear of both rocks"
        )
        assert.is_true(plain_los("A", "T"), "fixture: no region screens the band")
        local res = Combat.validate_ranged_attack("A", "T")
        assert.is_false(res.valid)
        assert.are.equal("obscured by terrain", res.reason)
        State.units.A.position = { 9.5, 1, -0.6 } -- east, the open side
        res = Combat.validate_ranged_attack("A", "T")
        assert.is_true(res.valid, tostring(res.reason))
    end)

    it("PT4. the shooter on the piece is waived; both on it are waived", function()
        mire("terrain_3")
        card_unit("A", "player1", { 2.6, 1, 0 }, LONDRIEL) -- centre off, base over the east edge
        card_unit("T", "player2", { -9, 1, 0 }, RAIDER)
        assert.is_true(on("A"), "fixture: A's base is on the piece")
        assert.is_false(Terrain.check_obscuring("A", "T"), "only units on this terrain can trace through it")
        State.units.T.position = { -0.15, 1, 0 }
        assert.is_false(Terrain.check_obscuring("A", "T"), "both on the piece")
    end)

    it("PT5. a third unit's base has no say in the mire-only answer", function()
        mire("terrain_3")
        card_unit("A", "player1", { -9.5, 1, 0 }, LONDRIEL)
        card_unit("T", "player2", { -0.15, 1, 0 }, RAIDER)
        card_unit("X", "player1", { 0.2, 1, -6 }, RAIDER) -- off the line
        assert.is_true(Terrain.check_obscuring("A", "T"))
        State.units.T.position = { -0.74, 1, 0 } -- the west cap, open to A
        assert.is_false(Terrain.check_obscuring("A", "T"))
    end)

    it("PT6. on one mire, the target inside a second one is still hidden (FAQ p18 Q1)", function()
        mire("terrain_3", 0, 0, "mire_a")
        mire("terrain_3", -9, 0, "mire_b")
        card_unit("A", "player1", { -0.15, 1, 0 }, LONDRIEL) -- inside mire_a
        card_unit("T", "player2", { -9.15, 1, 0 }, RAIDER) -- inside mire_b
        assert.is_true(Terrain.check_obscuring("A", "T"))
    end)

    it("PT7. the position form answers as the unit form does", function()
        mire("terrain_3")
        assert.is_false(Terrain.obscuring_blocks_base({ -9.5, 1, 0 }, R, { -0.74, 1, 0 }, R), "west cap")
        assert.is_true(Terrain.obscuring_blocks_base({ -9.5, 1, 0 }, R, { -0.15, 1, 0 }, R), "inside")
        assert.is_false(Terrain.obscuring_blocks_base({ 2.6, 1, 0 }, R, { -9, 1, 0 }, R), "waived")
        -- a bare target point (no radius) is the centre line alone
        assert.is_true(Terrain.obscuring_blocks_base({ -9.5, 1, 0 }, R, { -0.74, 1, 0 }, nil))
    end)
end)

describe("S142 ONE -- one line must be clear of units, tall terrain AND the mire (fix round M1)", function()
    -- MIRE_3. T's base pokes out of the north edge (z = 1.745). A shoots from
    -- the west; X (a friendly unit) screens every line to the open cap, and
    -- the lines X does not screen end inside the mire.
    local function board(shooter_card)
        mire("terrain_3")
        card_unit("A", "player1", { -8, 1, 2.4 }, shooter_card)
        card_unit("T", "player2", { 0, 1, 1.2 }, shooter_card == RAIDER and LONDRIEL or RAIDER)
        card_unit("X", "player1", { -4, 1, 2.8 }, RAIDER)
    end

    it("ONE1. fixture: sight past units exists, and sight past the mire exists, but on different lines", function()
        board(LONDRIEL)
        assert.is_true(plain_los("A", "T"), "fixture: some line misses X and the rocks")
        assert.is_false(
            Movement.has_los({ -8, 1, 2.4 }, { 0, 1, 2.4 }, { State.units.A.guid, State.units.T.guid }).clear,
            "fixture: X screens the cap's top"
        )
        assert.is_false(Terrain.check_obscuring("A", "T"), "fixture: the mire alone leaves the cap open")
    end)

    it("ONE2. the ranged attack is refused: no single line is clear", function()
        board(LONDRIEL)
        local res = Combat.validate_ranged_attack("A", "T")
        assert.is_false(res.valid)
        assert.are.equal("obscured by terrain", res.reason)
    end)

    it("ONE3. the charge is refused the same way", function()
        board(RAIDER)
        local res = Movement.validate_charge("A", "T")
        assert.is_false(res.valid)
        assert.are.equal("obscured by terrain", res.reason)
    end)

    it("ONE4. Pinpoint (Tempest Scepter) traces through X: the cap is seen", function()
        board(LONDRIEL)
        local ok, why = EffectRegistry.equip_attachment("A", "Tempest Scepter")
        assert.is_true(ok and true or false, tostring(why))
        assert.is_truthy(EffectRegistry.has_skill("A", "Pinpoint"), "fixture: the relic grants Pinpoint")
        local res = Combat.validate_ranged_attack("A", "T")
        assert.is_true(res.valid, tostring(res.reason))
    end)

    it("ONE5. Veilpiercer ignores Obscuring, exactly as before: the mire-crossing line counts", function()
        board(LONDRIEL)
        State.units.A.attachments = { "Veilpiercer" }
        local res = Combat.validate_ranged_attack("A", "T")
        assert.is_true(res.valid, tostring(res.reason))
    end)

    it("ONE6. with X gone the cap is seen (the refusal was X + mire, not the mire alone)", function()
        board(LONDRIEL)
        State.units.X = nil
        assert.is_true(Combat.validate_ranged_attack("A", "T").valid)
    end)
end)

describe("S142 VX -- a chord through two vertices across the inside (fix round m3)", function()
    -- MIRE_4's vertices (1.608, -0.225) and (-0.642, 2.025) lie on x + z =
    -- 1.383; the chord between them runs through the inside.
    it("VX1. the obscuring trace sees the crossing; segment_intersects_footprint keeps its answer", function()
        local e = mire("terrain_4")
        local a, b = { 3.858, -2.475 }, { -2.892, 4.275 }
        assert.is_true(
            Geometry.point_in_footprint({ 0.483, 0.9 }, e.footprint),
            "fixture: the chord's middle is inside"
        )
        assert.is_false(Geometry.segment_intersects_footprint(a, b, e.footprint), "other callers: unchanged")
        assert.is_true(Geometry.segment_meets_footprint_interior(a, b, e.footprint))
        assert.is_true(Terrain.obscuring_blocks_point({ a[1], 1, a[2] }, { b[1], 1, b[2] }, nil))
    end)

    it("VX2. a line along an edge, or touching one vertex, stays outside", function()
        local e = mire("terrain_4")
        -- the east edge x = 1.608 from z = -0.225 to 1.025, extended
        assert.is_false(Geometry.segment_meets_footprint_interior({ 1.608, -3 }, { 1.608, 4 }, e.footprint))
        -- the west edge x = -1.642: its midpoint reads "inside" to the ray cast,
        -- so only the clear-of-the-boundary test keeps this run outside
        assert.is_true(
            Geometry.point_in_polygon({ -1.642, 0.025 }, e.footprint.polygons[1]),
            "fixture: ray cast says in"
        )
        assert.is_false(Geometry.segment_meets_footprint_interior({ -1.642, -3 }, { -1.642, 3 }, e.footprint))
        -- a line from the single vertex (1.608, -0.225) outward, the interior
        -- behind it (both adjacent edges on one side): one touch, no inside
        assert.is_false(Geometry.segment_meets_footprint_interior({ 1.608, -0.225 }, { 1.808, 0.775 }, e.footprint))
    end)
end)

describe("S142 SH -- Obscuring screens the shift's line of sight", function()
    -- MIRE_3. (3.0, -0.8) -> (-0.9, 3.1) cuts the north-east corner (x + z =
    -- 2.2 < 2.593, the corner edge); both bases sit clear of the piece.
    it("SH1. control: no mire, the corner shift is legal", function()
        card_unit("S", "player1", { 3.0, 1, -0.8 }, RAIDER)
        assert.is_true(Movement.validate_shift("S", { -0.9, 1, 3.1 }).valid)
    end)

    it("SH2. through the corner: refused, and the reason says it is sight", function()
        mire("terrain_3")
        card_unit("S", "player1", { 3.0, 1, -0.8 }, RAIDER)
        assert.is_false(on("S"), "fixture: S is off the piece")
        local res = Movement.validate_shift("S", { -0.9, 1, 3.1 })
        assert.is_false(res.valid)
        assert.are.equal("obscured by terrain", res.reason)
    end)

    it("SH3. a shifter whose base (not centre) is on the piece is waived", function()
        mire("terrain_3")
        card_unit("S", "player1", { 2.6, 1, -0.4 }, RAIDER)
        assert.is_true(on("S"), "fixture: S's base is on the piece")
        assert.is_false(
            Geometry.point_in_footprint({ 2.6, -0.4 }, State.terrain_pieces[1].footprint),
            "fixture: its centre is not"
        )
        local res = Movement.validate_shift("S", { -1.3, 1, 3.5 })
        assert.is_true(res.valid, tostring(res.reason))
        assert.is_true(Movement.has_shift_los(State.units.S.position, { -1.3, 1, 3.5 }, "S").clear)
        -- unnamed, the origin is a bare point (no base to be on the piece)
        assert.is_false(Movement.has_shift_los(State.units.S.position, { -1.3, 1, 3.5 }).clear)
    end)

    it("SH4. into the mire from outside: the destination point cannot be seen", function()
        mire("terrain_3")
        card_unit("S", "player1", { 3.0, 1, -0.8 }, RAIDER)
        local res = Movement.validate_shift("S", { -0.15, 1, 0 })
        assert.is_false(res.valid)
        assert.are.equal("obscured by terrain", res.reason)
    end)

    it("SH5. a tall region keeps its old reason when both refuse (MIRE_4)", function()
        mire("terrain_4")
        card_unit("S", "player1", { -4, 1, -1.3 }, RAIDER)
        assert.is_false(Movement.has_loe({ -4, 1, -1.3 }, { 1, 1, -1.3 }).clear, "fixture: the south rock")
        local res = Movement.validate_shift("S", { 1, 1, -1.3 })
        assert.is_false(res.valid)
        assert.are.equal("obstacle on shift line", res.reason)
    end)
end)

describe("S142 TT -- Trample Through's shift line names its ally (fix round M2)", function()
    -- "An ally performs a shift that can pass over and trace LoS through any
    -- unit." The ally S's base overlaps MIRE_3 with its centre outside.
    local def, pf
    before_each(function()
        def = Spells.DEFINITIONS["Trample Through"]
        pf = def.target_slots[2].position_filter
    end)

    it("TT1. the waiver: a base on the mire shifts across it, in the filter and the resolver", function()
        mire("terrain_3")
        card_unit("S", "player1", { 2.6, 1, -0.4 }, RAIDER)
        local dest = { -1.3, 1, 3.5 }
        local ok, why = pf(dest, { "S" }, { { "S" } }, "player1", nil)
        assert.is_true(ok and true or false, tostring(why))
        Spells._resolvers["trample_through"](def, { "S", dest }, "player1", function() end)
        assert.are.same(dest, State.units.S.position)
    end)

    it("TT2. off the piece, through it: both layers refuse, and say the mire is why", function()
        mire("terrain_3")
        card_unit("S", "player1", { 3.0, 1, -0.8 }, RAIDER)
        local dest = { -0.9, 1, 3.1 }
        local ok, why = pf(dest, { "S" }, { { "S" } }, "player1", nil)
        assert.is_false(ok and true or false)
        assert.are.equal("Trample Through: that point is obscured by terrain", why)
        Spells._resolvers["trample_through"](def, { "S", dest }, "player1", function() end)
        assert.are.same({ 3.0, 1, -0.8 }, State.units.S.position)
        assert.are.equal("Trample Through: that point is obscured by terrain", said[#said])
    end)

    it("TT3. a rock on the line keeps the obstacle wording (MIRE_4)", function()
        mire("terrain_4")
        card_unit("S", "player1", { -4, 1, -1.3 }, RAIDER)
        local ok, why = pf({ 1, 1, -1.3 }, { "S" }, { { "S" } }, "player1", nil)
        assert.is_false(ok and true or false)
        assert.are.equal("Trample Through: an obstacle blocks the trample line", why)
    end)
end)

describe("S142 LE -- Obscuring does not touch line of EFFECT", function()
    it("LE1. line of effect through and into the mire is unchanged; so is melee at its edge", function()
        -- FAQ p18: "Does the Obscuring ability block LoE for abilities and spells? A: No."
        mire("terrain_3")
        card_unit("A", "player1", { -3.15, 1, 0 }, RAIDER) -- base x [-4.35, -1.95]: off the piece
        card_unit("T", "player2", { -0.15, 1, 0 }, LONDRIEL) -- wholly inside
        assert.is_false(on("A"))
        assert.is_true(Terrain.check_obscuring("A", "T"), "fixture: sight is screened")
        assert.is_true(Movement.has_loe_to_base({ -3.15, 1, 0 }, { -0.15, 1, 0 }, R).clear)
        assert.is_true(Movement.has_loe_to_base({ -3.15, 1, 0 }, { 9, 1, 0 }, R).clear, "and across it")
        State.units.T.position = { -0.74, 1, 0 } -- the west cap, in reach
        local res = Combat.validate_melee_attack("A", "T")
        assert.is_true(res.valid, tostring(res.reason))
    end)
end)

describe("S142 BOT -- the fire post needs sight past the mire (legality)", function()
    -- The s115 fire-post board: a Crossbowman and a target 12" east, here
    -- standing wholly inside MIRE_3. Hard level (the "plan_gaps" sight read).
    local function board(with_mire)
        if with_mire then
            mire("terrain_3", 12, 0)
        end
        card_unit("sh", "player1", { 0, 1, 0 }, CROSSBOW)
        card_unit("tg", "player2", { 11.85, 1, 0 }, LONDRIEL)
        Bot.set_level("player1", "hard")
        local owner = "player1"
        State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
        State.active_player = owner
        Engagement.update()
        local r = Actions.begin_activation("sh")
        assert(r and r.valid, "activation refused: " .. tostring(r and r.reason))
    end

    local function post()
        local snap = PP.snapshot()
        return PP.fire_post("sh", snap.by_uid.sh, snap, State.units.sh)
    end

    it("BOT1. control: no mire, a fire post", function()
        board(false)
        local g = post()
        assert.is_truthy(g)
        assert.are.equal("fire", g.id)
    end)

    it("BOT2. the target hidden in the mire: no post the engine would refuse", function()
        board(true)
        assert.is_true(on("tg"), "fixture: the target is in the mire")
        assert.is_nil(post())
    end)

    it("BOT3. with Veilpiercer the mire does not hide it: a post again", function()
        board(true)
        State.units.sh.attachments = { "Veilpiercer" }
        local g = post()
        assert.is_truthy(g)
        assert.are.equal("fire", g.id)
    end)
end)
