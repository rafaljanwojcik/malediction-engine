-- S80 / CA-15, fix round F1: the curved-move search's delegated rulings and
-- the cover gaps the S80 review measured.
--
--   HZ  HZ-a: a SEARCHED witness prefers a route that enters no Hazardous
--       piece; only when none fits is the hazard route taken (and ticks).
--   GC  m2: the goal is connected straight from every expanded node, so an
--       off-lattice goal and a gap no lattice node fits through still work.
--   OP  m3: the witness is within 5% of the true shortest path (hand geometry).
--   CAP / ST  the node cap names itself; Movement._last_path_stats.
--   FM  the direct Movement.find_move_path guards.
--   WP  waypoints keep the whole base on the battlefield.
--   BD  the bound: a U-shaped detour inside the ellipse but over the bound;
--       a curve within 0.05" of its bound, both sides.
--   CH  CP-h / CP-j: a capped grant is min(cap, effective SPD), at the door
--       AND at both executors.
--   AN  CP-i: the standee is animated along the witness waypoints.
--   OV  OV-a: Overrun may curve; its pass-over set is judged along the path.
--   PP / HP  Terrain._payload_path's guards; the Hazardous handler's per-segment
--       read (a later segment; a rim graze).
--   FP  the fast path's payload path contents.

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
local PRISTINE_NODE_CAP = Movement.PATH_NODE_CAP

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
    if APSkills and APSkills.reset then
        APSkills.reset()
    end
    if Legacies and Legacies.reset then
        Legacies.reset()
    end
    if ResolutionStack and ResolutionStack.reset then
        ResolutionStack.reset()
    end
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    Combat._die_override = 20
    Combat._die_override_persist = true
    Phases._action_mode = nil
    Phases._move_continuation = nil
    Actions._saved_activation = nil
    Phases.reset_reprompt_bounds()
    Bridge._base_radius_cache = {}
    State.current_phase = "action"
    State.initiative = "player1"
    State.active_player = "player1"
    State.activation_order = { last_player = "player2", player1_done = false, player2_done = false }
end

before_each(function()
    _tts_mock.snapshot()
    reset_all()
    _G.printToAll = function() end
end)

after_each(function()
    Combat._die_override = nil
    Combat._die_override_persist = false
    Movement.PATH_NODE_CAP = PRISTINE_NODE_CAP
    _tts_mock.restore()
end)

local SPD5 = "Armored Revenant" -- SPD 5
local SPD4 = "Epher, the Setting Sun" -- SPD 4
local SPD8 = "Warden's Lancer" -- SPD 8
local BLOCKER = "Knight of Astaris" -- SPD 5
local RAIDER = "Boneclaw Raider" -- SPD 6, a walker

local TOL = 1e-6

local function card_unit(id, owner, card_name, pos, radius, extra_skills)
    local card = CARD_DB[card_name]
    assert(card, "fixture drift: no CARD_DB row for " .. card_name)
    local stats = Bridge._map_card_stats(card)
    local skills = {}
    for _, s in ipairs(card.skills or {}) do
        table.insert(skills, { name = s.name, level = s.level })
    end
    for _, s in ipairs(extra_skills or {}) do
        table.insert(skills, s)
    end
    State.add_test_unit({
        unit_id = id,
        owner = owner,
        card_name = card_name,
        position = pos,
        guid = "standee_" .. id,
        stats = stats,
        skills = skills,
        max_health = stats.hp,
        base_radius = radius or 0.5,
    })
    EffectRegistry.register_unit_skills(id)
    return id
end

local function rect(guid, card_name, x0, z0, x1, z1, kind, skills)
    local poly = { { x0, z0 }, { x1, z0 }, { x1, z1 }, { x0, z1 } }
    local fp = Geometry.make_footprint({ poly }, { (x0 + x1) / 2, (z0 + z1) / 2 }, 0)
    Terrain.register_terrain({
        guid = guid,
        card_name = card_name,
        position = { (x0 + x1) / 2, 0, (z0 + z1) / 2 },
        footprint = fp,
        regions = kind and { { kind = kind, polygon = poly } } or {},
        skills = skills or {},
    })
    return State.terrain_pieces[#State.terrain_pieces]
end

local function hazard(guid, x0, z0, x1, z1)
    return rect(guid, "Hot Ground " .. guid, x0, z0, x1, z1, nil, { { name = "Hazardous", level = 3 } })
end

local KINDS = { tall = true, short = true }

---Every segment of `path` passes the two path predicates on its own, every
---interior waypoint's base is on the board and off every region, the ends are
---the unit and `dest`, the summed length is `path_inches` and within `max`.
local function assert_witness(uid, dest, res, max, exclude)
    assert.is_true(res.valid, tostring(res.reason))
    local p = res.path
    assert.is_table(p, "a valid move carries its path")
    assert.is_true(#p >= 2)
    local u = State.units[uid]
    local r = Movement.base_radius_of(u)
    local ox, _, oz = Movement.xyz(u.position)
    assert.is_near(ox, p[1][1], TOL)
    assert.is_near(oz, p[1][3], TOL)
    assert.is_near(dest[1], p[#p][1], TOL)
    assert.is_near(dest[3], p[#p][3], TOL)
    local ex = { [uid] = true }
    for k, v in pairs(exclude or {}) do
        ex[k] = v
    end
    local total = 0
    for i = 1, #p - 1 do
        assert.is_true(Movement.has_loe(p[i], p[i + 1], { u.guid }).clear, "segment " .. i .. " LoE")
        local clear, who = Movement.has_clear_charge_path(p[i], p[i + 1], r, ex)
        assert.is_true(clear, "segment " .. i .. " swept base blocked by " .. tostring(who))
        total = total + Movement.to_inches(Movement.distance(p[i], p[i + 1]))
    end
    for i = 2, #p - 1 do
        assert.is_true((Movement.base_in_bounds(p[i], r)), "waypoint " .. i .. " in bounds")
        assert.is_false((Terrain.circle_overlaps_region(p[i], r, KINDS)), "waypoint " .. i .. " off regions")
    end
    assert.is_near(total, res.path_inches, 1e-6)
    assert.is_true(total <= max + 0.001, "path " .. total .. " within " .. max)
    return total
end

local function has(s, needle)
    return string.find(s or "", needle, 1, true) ~= nil
end

local function path_enters(path, radius, entry)
    for i = 1, #path - 1 do
        if Terrain.base_path_enters_terrain(path[i], path[i + 1], radius, entry) then
            return true
        end
    end
    return false
end

local function buff_spd(uid, by)
    Events.on("on_compute_stat", function(p)
        if p.unit_id == uid and p.stat_name == "spd" then
            p.value = p.value + by
        end
    end, { source_id = "s80f1_buff_" .. uid })
end

local function activate(uid)
    State.active_player = State.units[uid].owner
    local res = Actions.begin_activation(uid)
    assert.is_true(res and res.valid or false, "fixture: activation of " .. uid)
end

local function moves_seen()
    local seen = {}
    Events.on("on_move_resolved", function(data)
        table.insert(seen, data)
    end, { source_id = "s80f1_spy", priority = 4 })
    return seen
end

-- The model fixture of s80_ca15_spec: blocker at (2, 0), chord (0,0)->(4,0).
-- Shortest legal curve hugs a 1" circle: two 1.732" tangents + a 60-degree arc.
local ORIGIN = { 0, 1, 0 }
local DEST = { 4, 1, 0 }
local MODEL_SHORTEST = 2 * math.sqrt(3) + math.pi / 3 -- 4.511

-- The rock fixture: a 1" tall square x 2.5..3.5, z -0.5..0.5; a 0.5" base from
-- (0,0) to (6,0). The base's centre must stay 0.5" off the square (its
-- Minkowski sum is the square with 0.5" rounded corners), so the shortest path
-- is a tangent to the corner circle at (2.5, 0.5), the arc to its top, the 1"
-- flat, the arc down and the mirror tangent. |P C| = sqrt(6.5); the tangent is
-- sqrt(6.5 - 0.25) = 2.5; its elevation is atan(0.5/2.5) + asin(0.5/sqrt 6.5),
-- which is also each arc's angle.
local ROCK_THETA = math.atan(0.5 / 2.5) + math.asin(0.5 / math.sqrt(6.5))
local ROCK_SHORTEST = 2 * 2.5 + 2 * 0.5 * ROCK_THETA + 1.0 -- 6.395

local function rock_fixture()
    card_unit("A", "player1", SPD8, { 0, 1, 0 })
    rect("rock", "Tall Rock", 2.5, -0.5, 3.5, 0.5, "tall")
    return { 6, 1, 0 }
end

-- =========================================================================
-- HZ. HZ-a: the searched witness prefers a clean route
-- =========================================================================

describe("S80 F1 HZ: the searched witness avoids Hazardous terrain when a clean route fits", function()
    -- The blocker sits 0.3" south of the chord, so the tight route goes NORTH
    -- of it (about 4.3") and the southern route is longer (about 5"). A hazard
    -- lies on the northern route -- 0.2" above the lattice row (z = 1.0) that
    -- route runs on, so only the base's RIM enters it (a centre-line test
    -- would call that route clean).
    local function fixture(card)
        card_unit("A", "player1", card, ORIGIN)
        -- An ALLY (an engaged enemy would take a free hit as the mover
        -- leaves) without Protection (Knight of Astaris would offer to absorb
        -- the tick, parking a prompt).
        card_unit("B", "player1", SPD5, { 2, 1, -0.3 })
        return hazard("north", 1.6, 1.2, 2.4, 1.8)
    end

    it("HZ1. both routes fit (SPD 8): the witness goes round the clean side and nothing ticks", function()
        local north = fixture(SPD8)
        local unrestricted = Movement.find_move_path("A", DEST, { avoid_hazards = false })
        assert.is_table(unrestricted)
        assert.is_true(
            path_enters(unrestricted.path, 0.5, north),
            "PRECONDITION: the unrestricted shortest witness enters the hazard"
        )
        local res = Movement.validate_move("A", DEST)
        assert_witness("A", DEST, res, 8)
        assert.is_false(path_enters(res.path, 0.5, north), "the witness avoids the hazard")
        local hp = State.units.A.health
        activate("A")
        Phases._action_move("A", { 4, 1, 0 })
        assert.is_near(4, State.units.A.position[1], TOL)
        assert.are.equal(hp, State.units.A.health, "no tick")
    end)

    it("HZ2. only the hazard route fits: accepted, and the crossing ticks", function()
        local north = fixture(SPD5)
        hazard("south", 1.6, -2.1, 2.4, -1.5)
        local res = Movement.validate_move("A", DEST)
        assert_witness("A", DEST, res, 5)
        assert.is_true(
            path_enters(res.path, 0.5, north) or path_enters(res.path, 0.5, State.terrain_pieces[2]),
            "the only route that fits enters a hazard"
        )
        local hp = State.units.A.health
        activate("A")
        Phases._action_move("A", { 4, 1, 0 })
        assert.is_near(4, State.units.A.position[1], TOL)
        assert.are.equal(hp - 3, State.units.A.health, "the hazard route ticks")
    end)

    -- S185 (amended on purpose; owner: "walk around it unless the player puts the unit directly onto it"):
    -- a clear chord across a hazard is walked round it when a dry route fits.
    it("HZ3. a clear chord that crosses a hazard is walked round it", function()
        card_unit("A", "player1", SPD8, ORIGIN)
        local mid = hazard("mid", 1.5, -0.5, 2.5, 0.5)
        local res = Movement.validate_move("A", DEST)
        assert.is_true(res.valid)
        assert.is_true(#res.path >= 3)
        assert.is_false(path_enters(res.path, 0.5, mid))
    end)
end)

-- =========================================================================
-- GC. m2: the goal connection
-- =========================================================================

describe("S80 F1 GC: the goal is connected from every expanded node", function()
    it("GC1. an off-lattice destination: the witness ends exactly there", function()
        card_unit("A", "player1", SPD5, ORIGIN)
        card_unit("B", "player2", BLOCKER, { 2, 1, 0 })
        local dest = { 4.13, 1, 0.21 }
        assert.is_false((Movement.has_clear_charge_path(ORIGIN, dest, 0.5, { A = true })), "PRECONDITION")
        assert_witness("A", dest, Movement.validate_move("A", dest), 5)
    end)

    it("GC2. a gap 0.3 inch wider than the base, centred off the lattice: threaded", function()
        -- Wall z 2.75..3.25 with a 1.3" gap centred on x = 2.25: no lattice
        -- node (x = 2.0 / 2.5) fits inside it, so only a straight run from a
        -- node below the wall to the goal can thread it.
        rect("wl", "Left Wall", -8, 2.75, 1.6, 3.25, "tall")
        rect("wr", "Right Wall", 2.9, 2.75, 8, 3.25, "tall")
        card_unit("A", "player1", SPD8, ORIGIN)
        local dest = { 2.25, 1, 4.0 }
        assert.is_false(Movement.has_loe(ORIGIN, dest, {}).clear, "PRECONDITION: the chord hits the wall")
        assert_witness("A", dest, Movement.validate_move("A", dest), 8)
    end)
end)

-- =========================================================================
-- OP. m3: near-optimality (lattice slack <= 5%)
-- =========================================================================

describe("S80 F1 OP: the witness is within 5% of the true shortest path", function()
    ---The LATTICE route the search settled on (before string-pull and
    ---refinement) is within PATH_SLACK of the true shortest too: a search that
    ---pops in the wrong order settles on a worse lattice route that the
    ---refinement then hides from the witness pins above.
    local function assert_lattice(shortest)
        local lat = Movement._last_path_stats.lattice_inches
        assert.is_number(lat)
        assert.is_true(lat <= 1.05 * shortest, "lattice route within 5%: " .. lat .. " vs " .. shortest)
    end

    it("OP1. round a model: <= 1.05 x 4.511", function()
        card_unit("A", "player1", SPD8, ORIGIN)
        card_unit("B", "player2", BLOCKER, { 2, 1, 0 })
        local len = assert_witness("A", DEST, Movement.validate_move("A", DEST), 8)
        assert.is_true(len >= MODEL_SHORTEST - 0.001, "never shorter than the true shortest")
        assert.is_true(len <= 1.05 * MODEL_SHORTEST, "within 5%: " .. len .. " vs " .. MODEL_SHORTEST)
        assert_lattice(MODEL_SHORTEST)
    end)

    it("OP2. round a tall rock: <= 1.05 x 6.395", function()
        local dest = rock_fixture()
        local len = assert_witness("A", dest, Movement.validate_move("A", dest), 8)
        assert.is_true(len >= ROCK_SHORTEST - 0.001, "never shorter than the true shortest")
        assert.is_true(len <= 1.05 * ROCK_SHORTEST, "within 5%: " .. len .. " vs " .. ROCK_SHORTEST)
        assert_lattice(ROCK_SHORTEST)
    end)

    it("OP3. an off-axis detour round a model (lattice routes are not taut): <= 1.05 x the hand length", function()
        -- Mover (0,0) to (5, 2.5); blocker on the chord at (2.5, 1.25). The
        -- chord is 5.590" and the hug is the model case scaled: tangents of
        -- sqrt(2.795^2 - 1) each side and a 2*asin(1/2.795) arc.
        card_unit("A", "player1", SPD8, ORIGIN)
        card_unit("B", "player2", BLOCKER, { 2.5, 1, 1.25 })
        local dest = { 5, 1, 2.5 }
        local half = math.sqrt(2.5 * 2.5 + 1.25 * 1.25)
        local shortest = 2 * math.sqrt(half * half - 1) + 2 * math.asin(1 / half)
        local len = assert_witness("A", dest, Movement.validate_move("A", dest), 8)
        assert.is_true(len >= shortest - 0.001)
        assert.is_true(len <= 1.05 * shortest, "within 5%: " .. len .. " vs " .. shortest)
        assert_lattice(shortest)
    end)

    it("OP4. round a tall rock with a 0.75 inch base: <= 1.05 x 6.618", function()
        -- The rock fixture with the corner circles at radius 0.75.
        card_unit("A", "player1", SPD8, { 0, 1, 0 }, 0.75)
        rect("rock", "Tall Rock", 2.5, -0.5, 3.5, 0.5, "tall")
        local pc = math.sqrt(6.5)
        local theta = math.atan(0.5 / 2.5) + math.asin(0.75 / pc)
        local shortest = 2 * math.sqrt(6.5 - 0.75 * 0.75) + 2 * 0.75 * theta + 1.0
        local dest = { 6, 1, 0 }
        local len = assert_witness("A", dest, Movement.validate_move("A", dest), 8)
        assert.is_true(len >= shortest - 0.001)
        assert.is_true(len <= 1.05 * shortest, "within 5%: " .. len .. " vs " .. shortest)
        assert_lattice(shortest)
    end)
end)

-- =========================================================================
-- CAP / ST. the node cap and the stats counter
-- =========================================================================

describe("S80 F1 CAP: the node cap and Movement._last_path_stats", function()
    it("CAP1. a cap-limited refusal says so, not 'no path within'", function()
        card_unit("A", "player1", SPD5, ORIGIN)
        card_unit("B", "player2", BLOCKER, { 2, 1, 0 })
        Movement.PATH_NODE_CAP = 3
        local res = Movement.validate_move("A", DEST)
        assert.is_false(res.valid)
        assert.is_true(has(res.reason, "path blocked by B -- search limit reached"), res.reason)
        assert.is_false(has(res.reason, "no path within"), res.reason)
        assert.is_true(Movement._last_path_stats.cap_hit)
    end)

    it("CAP2. the default cap admits a search of more than 60 expansions (pinned from below)", function()
        -- The U fixture of BD1 at a bound that fits.
        card_unit("A", "player1", SPD8, ORIGIN)
        rect("b1", "Bar One", -4, -1.4, 0.8, -0.9, "tall")
        rect("b2", "Bar Two", -0.8, -3.9, 4, -3.4, "tall")
        local dest = { 0, 1, -5.4 }
        local res = Movement.validate_move("A", dest, { max_inches = 9 })
        assert_witness("A", dest, res, 9)
        local st = Movement._last_path_stats
        assert.is_true(st.expansions > 60, "the fixture needs > 60 expansions, took " .. st.expansions)
        assert.is_false(st.cap_hit)
    end)

    it("ST1. the fast chord records zero expansions", function()
        card_unit("A", "player1", SPD5, ORIGIN)
        local found = Movement.find_move_path("A", { 0, 1, 3 })
        assert.are.equal(2, #found.path)
        assert.are.equal(0, Movement._last_path_stats.expansions)
        assert.is_false(Movement._last_path_stats.cap_hit)
    end)
end)

-- =========================================================================
-- FM. the direct find_move_path guards
-- =========================================================================

describe("S80 F1 FM: Movement.find_move_path's guards", function()
    it("FM1. a unit with no position", function()
        card_unit("A", "player1", SPD5, ORIGIN)
        State.units.A.position = nil
        local found, why = Movement.find_move_path("A", DEST)
        assert.is_nil(found)
        assert.are.equal("unit not found", why)
        assert.are.same({ nil, "unit not found" }, { Movement.find_move_path("ghost", DEST) })
    end)

    it("FM2. a non-finite destination", function()
        card_unit("A", "player1", SPD5, ORIGIN)
        for _, d in ipairs({ { 0 / 0, 1, 0 }, { 1, 1, math.huge }, { -math.huge, 1, 0 } }) do
            local found, why = Movement.find_move_path("A", d)
            assert.is_nil(found)
            assert.are.equal("not a position", why)
        end
    end)

    it("FM5. a NaN, negative or infinite bound", function()
        card_unit("A", "player1", SPD5, ORIGIN)
        for _, b in ipairs({ 0 / 0, -1, math.huge }) do
            local found, why = Movement.find_move_path("A", { 0, 1, 1 }, { max_inches = b })
            assert.is_nil(found)
            assert.are.equal("no bound", why)
        end
        State.units.A.stats.spd = "-"
        assert.are.equal("no bound", select(2, Movement.find_move_path("A", { 0, 1, 1 })))
    end)

    it("FM10. a destination whose base is not a legal waypoint", function()
        card_unit("A", "player1", SPD5, ORIGIN)
        rect("rock", "Rock", 3.5, -0.5, 4.5, 0.5, "tall")
        local found, why = Movement.find_move_path("A", DEST)
        assert.is_nil(found)
        assert.are.equal("destination blocked", why)
    end)

    it("FM3/FM4. the default bound is the EFFECTIVE SPD", function()
        card_unit("A", "player1", SPD4, ORIGIN)
        card_unit("B", "player2", BLOCKER, { 2, 1, 0 })
        local none, why = Movement.find_move_path("A", DEST)
        assert.is_nil(none, "SPD 4 cannot make the 4.5 inch curve")
        assert.are.equal("no path", why)
        buff_spd("A", 1)
        local found = Movement.find_move_path("A", DEST)
        assert.is_table(found, "a buffed SPD 5 can")
        assert_witness("A", DEST, { valid = true, path = found.path, path_inches = found.path_inches }, 5)
    end)

    it("FM7. a chord longer than the bound is refused before any search", function()
        card_unit("A", "player1", SPD5, ORIGIN)
        card_unit("B", "player2", BLOCKER, { 2, 1, 0 })
        local found, why = Movement.find_move_path("A", { 6, 1, 0 })
        assert.is_nil(found)
        assert.are.equal("no path", why)
        assert.are.equal(0, Movement._last_path_stats.expansions, "nothing was expanded")
    end)

    it("EX1. opts.exclude: an excluded model neither blocks the chord nor a waypoint", function()
        card_unit("A", "player1", SPD5, ORIGIN)
        card_unit("B", "player2", BLOCKER, { 2, 1, 0 })
        local found = Movement.find_move_path("A", DEST, { exclude = { B = true } })
        assert.are.equal(2, #found.path, "the chord, B excluded")
        local unexcluded = Movement.find_move_path("A", DEST)
        assert.is_true(#unexcluded.path >= 3, "control: B blocks the chord")
        local off = Movement.find_move_path("A", DEST, { exclude = { B = false } })
        assert.is_true(#off.path >= 3, "a false entry excludes nothing")
    end)
end)

-- =========================================================================
-- WP. waypoints on the battlefield
-- =========================================================================

describe("S80 F1 WP: a detour may not leave the battlefield", function()
    -- A 1.15" corridor between a tall wall and the north edge (z = 15).
    it("WP1. the only detour runs off the board (centre past the edge): refused", function()
        rect("wall", "South Wall", -10, 12.5, 14, 13.85, "tall")
        card_unit("A", "player1", SPD5, { 0, 1, 14.4 })
        card_unit("B", "player2", BLOCKER, { 2, 1, 14.4 })
        local res = Movement.validate_move("A", { 4, 1, 14.4 })
        assert.is_false(res.valid)
        assert.is_true(has(res.reason, 'path blocked by B -- no path within 5"'), res.reason)
    end)

    it("WP6. a detour whose centre stays on but whose rim would overhang: refused", function()
        rect("wall", "South Wall", -10, 11, 14, 13.0, "tall")
        card_unit("A", "player1", SPD5, { 0, 1, 14.4 })
        card_unit("B", "player2", BLOCKER, { 2, 1, 13.8 })
        local res = Movement.validate_move("A", { 4, 1, 14.4 })
        assert.is_false(res.valid)
        assert.is_true(has(res.reason, "path blocked by B"), res.reason)
        -- Control: a board 1" deeper admits the same detour.
        local saved = Config.BATTLEFIELD_BOUNDS
        Config.BATTLEFIELD_BOUNDS = { min_x = -15, max_x = 15, min_z = -15, max_z = 16 }
        local ok = Movement.validate_move("A", { 4, 1, 14.4 })
        Config.BATTLEFIELD_BOUNDS = saved
        assert.is_true(ok.valid, tostring(ok.reason))
    end)
end)

-- =========================================================================
-- BD. the bound
-- =========================================================================

describe("S80 F1 BD: the bound binds the whole path", function()
    -- Two offset bars: round the right end of the upper bar, back left under
    -- it, round the left end of the lower one. Every node on that route lies
    -- inside the |o-p| + |p-d| <= 7 ellipse, but the route is about 8.4".
    local function bars()
        card_unit("A", "player1", SPD8, ORIGIN)
        rect("b1", "Bar One", -4, -1.4, 0.8, -0.9, "tall")
        rect("b2", "Bar Two", -0.8, -3.9, 4, -3.4, "tall")
        return { 0, 1, -5.4 }
    end

    it("BD1. a U-shaped detour whose nodes are inside the ellipse but whose route is over the bound", function()
        local dest = bars()
        local res = Movement.validate_move("A", dest, { max_inches = 7 })
        assert.is_false(res.valid)
        assert.is_true(has(res.reason, 'no path within 7"'), res.reason)
        -- The f <= bound prune keeps the refused search small (measured 25
        -- expansions; the whole ellipse is several hundred). S193: a refusal now
        -- also runs the sub-cell fallback on the same budget -- measured 25 + 48.
        assert.is_true(
            Movement._last_path_stats.expansions <= 80,
            "expansions " .. Movement._last_path_stats.expansions
        )
        -- Control: the same route at a bound it fits.
        assert_witness("A", dest, Movement.validate_move("A", dest, { max_inches = 9 }), 9)
    end)

    it("BD2. both sides of the bound: accepted at 1.05 x the true shortest, refused just under it", function()
        card_unit("A", "player1", SPD8, ORIGIN)
        card_unit("B", "player2", BLOCKER, { 2, 1, 0 })
        local len = assert_witness("A", DEST, Movement.validate_move("A", DEST), 8)
        -- The witness itself as the bound (+0.05): the lattice may run over it
        -- by PATH_SLACK, the witness fits it.
        assert_witness("A", DEST, Movement.validate_move("A", DEST, { max_inches = len + 0.05 }), len + 0.05)
        assert_witness("A", DEST, Movement.validate_move("A", DEST, { max_inches = 1.05 * MODEL_SHORTEST }), 4.737)
        local under = Movement.validate_move("A", DEST, { max_inches = MODEL_SHORTEST - 0.05 })
        assert.is_false(under.valid, "no path shorter than the true shortest")
        -- The same for the rock.
        reset_all()
        local dest = rock_fixture()
        local rlen = assert_witness("A", dest, Movement.validate_move("A", dest), 8)
        assert_witness("A", dest, Movement.validate_move("A", dest, { max_inches = rlen + 0.05 }), rlen + 0.05)
        assert_witness("A", dest, Movement.validate_move("A", dest, { max_inches = 1.05 * ROCK_SHORTEST }), 6.715)
        assert.is_false(Movement.validate_move("A", dest, { max_inches = ROCK_SHORTEST - 0.05 }).valid)
    end)

    it("BD3. property: every witness segment satisfies the path predicates independently", function()
        local fixtures = {
            function()
                card_unit("A", "player1", SPD8, ORIGIN)
                card_unit("B", "player2", BLOCKER, { 2, 1, 0 })
                return DEST, 8
            end,
            function()
                return rock_fixture(), 8
            end,
            function()
                return bars(), 9
            end,
            function()
                card_unit("A", "player1", SPD8, ORIGIN)
                card_unit("B", "player2", BLOCKER, { 2, 1, 0.6 })
                card_unit("C", "player2", BLOCKER, { 2.2, 1, -1.0 })
                rect("r", "Rock", 3.4, -0.3, 4.2, 0.6, "short")
                return { 6, 1, 0 }, 8
            end,
            function()
                card_unit("A", "player1", SPD8, ORIGIN)
                rect("wl", "Left Wall", -8, 2.75, 1.6, 3.25, "tall")
                rect("wr", "Right Wall", 2.9, 2.75, 8, 3.25, "tall")
                return { 2.25, 1, 4.0 }, 8
            end,
        }
        for n, make in ipairs(fixtures) do
            reset_all()
            local dest, max = make()
            local res = Movement.validate_move("A", dest, { max_inches = max })
            assert.is_true(res.valid, "fixture " .. n .. ": " .. tostring(res.reason))
            assert.is_true(#res.path >= 3, "fixture " .. n .. " is a curve")
            assert_witness("A", dest, res, max)
        end
    end)
end)

-- =========================================================================
-- CH. CP-h / CP-j: a capped grant
-- =========================================================================

describe("S80 F1 CH: a capped grant bounds the path by min(cap, effective SPD)", function()
    local function door(uid, cap)
        return Phases._granted_destination(
            uid,
            { destination = { 4, 1, 0 } },
            "granted_move",
            {},
            cap,
            function() end,
            function() end
        )
    end

    it("CH1. the SPD half: a cap above SPD does not widen the curve's bound", function()
        card_unit("A", "player1", SPD4, ORIGIN)
        card_unit("B", "player2", BLOCKER, { 2, 1, 0 })
        assert.is_nil(door("A", 6), "min(6, SPD 4) = 4: the 4.5 inch curve is over it")
    end)

    it("CH4. the EFFECTIVE SPD: a buffed SPD 4 (5) with a 6 inch cap makes the curve", function()
        card_unit("A", "player1", SPD4, ORIGIN)
        card_unit("B", "player2", BLOCKER, { 2, 1, 0 })
        buff_spd("A", 1)
        assert.is_table(door("A", 6))
    end)

    local function executor_fixture(cap, kind)
        card_unit("G", "player1", SPD5, { 10, 1, 10 })
        card_unit("M", "player1", SPD5, ORIGIN)
        card_unit("B", "player2", BLOCKER, { 2, 1, 0 })
        activate("G")
        local result
        local cb = function(r)
            result = r
        end
        if kind == "move" then
            table.insert(
                State.current_activation.granted_actions,
                { unit_id = "M", action = "move", ap_budget = 2, max_inches = cap }
            )
            Actions.execute_granted_move("M", { 4, 1, 0 }, cb)
        else
            table.insert(
                State.current_activation.granted_actions,
                { unit_id = "M", action = "ap_action", ap_budget = 2, ap_spent = 0, max_inches = cap }
            )
            Actions.execute_granted_ap_action("M", "move", { destination = { 4, 1, 0 } }, cb)
        end
        return result
    end

    it("CJ1. execute_granted_move called directly is held to the grant's cap", function()
        local r = executor_fixture(4.2, "move")
        assert.is_false(r.valid, "a 4.5 inch curve on a 4.2 inch grant")
        assert.is_true(has(r.reason, 'no path within 4.2"'), r.reason)
        assert.are.same({ 0, 1, 0 }, State.units.M.position)
    end)

    it("CJ2. ...and a roomy cap still commits the curve (bounded by SPD)", function()
        local r = executor_fixture(6, "move")
        assert.is_true(r.valid, tostring(r.reason))
        assert.is_near(4, State.units.M.position[1], TOL)
    end)

    it("CJ3. the granted ap_action's move reads the same helper", function()
        local r = executor_fixture(4.2, "ap_action")
        assert.is_false(r.valid)
        assert.is_true(has(r.reason, 'no path within 4.2"'), tostring(r.reason))
    end)

    it("CJ4. Movement.grant_move_opts: nil without a numeric cap or SPD; else the min", function()
        card_unit("A", "player1", SPD5, ORIGIN)
        assert.is_nil(Movement.grant_move_opts("A", nil))
        assert.are.same({ max_inches = 3 }, Movement.grant_move_opts("A", 3))
        assert.are.same({ max_inches = 5 }, Movement.grant_move_opts("A", 9))
        buff_spd("A", 2)
        assert.are.same({ max_inches = 7 }, Movement.grant_move_opts("A", 9))
        State.units.A.stats.spd = "-"
        assert.is_nil(Movement.grant_move_opts("A", 9))
    end)
end)

-- =========================================================================
-- AN. CP-i: the standee follows the witness
-- =========================================================================

describe("S80 F1 AN: the standee is animated along the witness waypoints", function()
    -- S97: a 3+ point path is a constant-pace GLIDE of setPosition writes
    -- (Bridge.move_standee_along), not one setPositionSmooth per waypoint.
    -- `calls` records the smooth moves, `glide` the setPosition writes.
    local calls, glide
    local function recorder()
        calls, glide = {}, {}
        local objs = {}
        _G.getObjectFromGUID = function(guid)
            if not objs[guid] then
                local o = _tts_mock.make_object({ guid = guid })
                o.setPositionSmooth = function(p)
                    table.insert(calls, { guid = guid, x = p.x or p[1], z = p.z or p[3] })
                end
                o.setPosition = function(p)
                    table.insert(glide, { guid = guid, x = p.x or p[1], z = p.z or p[3] })
                end
                o.isDestroyed = function()
                    return false
                end
                objs[guid] = o
            end
            return objs[guid]
        end
    end

    local function of(guid, log)
        local out = {}
        for _, c in ipairs(log or calls) do
            if c.guid == guid then
                table.insert(out, c)
            end
        end
        return out
    end

    -- The arc length along `path` of a point on it, or nil when it is off it.
    local function arc_of(path, p)
        local acc = 0
        for i = 1, #path - 1 do
            local ax, az = path[i][1], path[i][3]
            local dx, dz = path[i + 1][1] - ax, path[i + 1][3] - az
            local len = math.sqrt(dx * dx + dz * dz)
            local t = len > 0 and ((p.x - ax) * dx + (p.z - az) * dz) / (len * len) or 0
            if t >= -TOL and t <= 1 + TOL then
                if math.abs(ax + t * dx - p.x) < TOL and math.abs(az + t * dz - p.z) < TOL then
                    return acc + t * len, i
                end
            end
            acc = acc + len
        end
        return nil
    end

    -- The glide starts on the origin, every write lies ON the route (so it
    -- goes round what the chord would cross), advancing, over every leg, and
    -- ends on the destination; no eased leg at all.
    local function assert_follows(guid, path)
        assert.are.equal(0, #of(guid), "no setPositionSmooth on a 3+ point route")
        local got = of(guid, glide)
        assert.is_true(#got >= #path, "a glide, not a jump per waypoint")
        assert.is_near(path[1][1], got[1].x, TOL)
        assert.is_near(path[1][3], got[1].z, TOL)
        assert.is_near(path[#path][1], got[#got].x, TOL)
        assert.is_near(path[#path][3], got[#got].z, TOL)
        local prev, legs = -1, {}
        for k, p in ipairs(got) do
            local s, leg = arc_of(path, p)
            assert.is_truthy(s, "write " .. k .. " is on the route")
            assert.is_true(s > prev, "write " .. k .. " advances")
            prev = s
            legs[leg] = true
        end
        for i = 1, #path - 1 do
            assert.is_true(legs[i] or false, "the glide runs along leg " .. i)
        end
    end

    it("AN1. the helper: a 2-point path and a nil path GLIDE too (S98: every move), no smooth move", function()
        recorder()
        State.add_test_unit({ unit_id = "a", guid = "g1", position = { 4, 1, 0 } })
        State.add_test_unit({ unit_id = "b", guid = "g2", position = { 3, 1, 3 } })
        Bridge.move_standee_along("g1", { 4, 1, 0 }, { { 0, 1, 0 }, { 4, 1, 0 } })
        Bridge.move_standee_along("g2", { 3, 1, 3 }, nil)
        assert.are.equal(0, #of("g1"))
        assert.are.equal(0, #of("g2"))
        local g1, g2 = of("g1", glide), of("g2", glide)
        assert.is_true(#g1 > 10 and #g2 > 10, "both glided")
        assert.are.equal(4, g1[#g1].x)
        assert.are.equal(3, g2[#g2].x)
        assert.are.equal(3, g2[#g2].z)
    end)

    it("AN2. the helper holds on the origin for the start pause, then glides the route", function()
        recorder()
        -- S80 verifier (V-1): a walk follows only while the engine has the
        -- standee's unit where the walk ends.
        State.add_test_unit({ unit_id = "g", guid = "g1", position = { 4, 1, 0 } })
        _tts_mock.wait_time_defer(true)
        local path = { { 0, 1, 0 }, { 1, 1, 1 }, { 3, 1, 1 }, { 4, 1, 0 } }
        Bridge.move_standee_along("g1", { 4, 1, 0 }, path)
        assert.are.equal(1, #of("g1", glide), "only the snap to the origin during the pause")
        for _ = 1, 500 do
            if _tts_mock.wait_time_pending() == 0 then
                break
            end
            _tts_mock.wait_time_step()
        end
        assert_follows("g1", path)
    end)

    it("AN3. the paid move door animates the curve", function()
        recorder()
        card_unit("A", "player1", SPD5, ORIGIN)
        card_unit("B", "player2", BLOCKER, { 2, 1, 0 })
        local seen = moves_seen()
        activate("A")
        Phases._action_move("A", { 4, 1, 0 })
        local path = seen[#seen].path
        assert.is_true(#path >= 3)
        assert_follows("standee_A", path)
    end)

    it("AN4. both granted executors animate the curve", function()
        for _, kind in ipairs({ "move", "ap_action" }) do
            reset_all()
            recorder()
            local seen = moves_seen()
            card_unit("G", "player1", SPD5, { 10, 1, 10 })
            card_unit("M", "player1", SPD5, ORIGIN)
            card_unit("B", "player2", BLOCKER, { 2, 1, 0 })
            activate("G")
            local result
            if kind == "move" then
                table.insert(
                    State.current_activation.granted_actions,
                    { unit_id = "M", action = "move", ap_budget = 2 }
                )
                Actions.execute_granted_move("M", { 4, 1, 0 }, function(r)
                    result = r
                end)
            else
                table.insert(
                    State.current_activation.granted_actions,
                    { unit_id = "M", action = "ap_action", ap_budget = 2, ap_spent = 0 }
                )
                Actions.execute_granted_ap_action("M", "move", { destination = { 4, 1, 0 } }, function(r)
                    result = r
                end)
            end
            assert.is_true(result and result.valid or false, kind)
            local path = seen[#seen].path
            assert.is_true(#path >= 3, kind)
            assert_follows("standee_M", path)
        end
    end)

    it("AN5. Rush of Salvation animates the run's curve", function()
        recorder()
        card_unit("e1", "player1", SPD5, { -3, 1, 0 })
        card_unit("d1", "player2", BLOCKER, { 0, 1, 0 })
        card_unit("a1", "player2", SPD4, { 5, 1, 0 })
        rect("block", "Block", 3, -0.5, 4, 0.5, "tall")
        local seen = moves_seen()
        local ctx = { target_id = "d1", attacker_id = "e1", attack_type = "melee" }
        local def = Spells.DEFINITIONS["Rush of Salvation"]
        SpellsSwift._swift_resolvers["rush_absorb"](def, { "a1", { 2, 1, 0 } }, "player2", ctx)
        local path = seen[#seen].path
        assert.is_true(#path >= 3)
        assert_follows("standee_a1", path)
    end)
end)

-- =========================================================================
-- OV. OV-a: Overrun may curve
-- =========================================================================

describe("S80 F1 OV: Overrun curves round terrain and its pass-over is judged on the path", function()
    local function use(uid, targets)
        local res
        APSkills.use_skill(uid, "Overrun", targets, function(r)
            res = r
        end)
        assert.is_truthy(res, "the skill terminal ran")
        return res
    end

    local function walker()
        card_unit("wk", "player1", RAIDER, { 0, 1, 0 }, 0.5, { { name = "Overrun", level = 2 } })
        assert.is_false(Movement.is_flying("wk"), "fixture: a walker")
        activate("wk")
    end

    it("OV1. a tall rock on the chord: the walker curves round it", function()
        walker()
        rect("rock", "Tall Rock", 2.5, -0.5, 3.5, 0.5, "tall")
        local seen = moves_seen()
        local res = use("wk", { { 5, 1, 0 } })
        assert.is_true(res.valid, tostring(res.reason))
        assert.is_near(5, State.units.wk.position[1], TOL)
        local last = seen[#seen]
        assert.is_table(last.path)
        assert.is_true(#last.path >= 3, "the payload carries the curve")
    end)

    it("OV2. the pass-over set is the units the CURVE's base overlaps, not the chord's", function()
        walker()
        rect("rock", "Tall Rock", 2.5, -0.5, 3.5, 0.5, "tall")
        -- One enemy each side of the rock, clear of the chord's band (1.2 > 1.0),
        -- on either side's tight curve; the chord passes over neither.
        card_unit("n", "player2", RAIDER, { 3, 1, 1.2 })
        card_unit("s", "player2", RAIDER, { 3, 1, -1.2 })
        local hn, hs = State.units.n.health, State.units.s.health
        local res = use("wk", { { 5, 1, 0 } })
        assert.is_true(res.valid, tostring(res.reason))
        assert.are.equal(1, #res.passed_over, "exactly the one on the side the curve took")
        local hit = res.passed_over[1]
        assert.are.equal((hit == "n") and hn - 2 or hn, State.units.n.health)
        assert.are.equal((hit == "s") and hs - 2 or hs, State.units.s.health)
    end)

    it("OV5. a unit overlapped only by the curve's SECOND segment is passed over", function()
        walker()
        rect("rock", "Tall Rock", 2.5, -0.5, 3.5, 0.5, "tall")
        -- Clear of the first leg's end (1.3") and of the chord (1.2"), within
        -- the second leg's band on either side.
        card_unit("n", "player2", RAIDER, { 4.3, 1, 1.2 })
        card_unit("s", "player2", RAIDER, { 4.3, 1, -1.2 })
        local seen = moves_seen()
        local res = use("wk", { { 5, 1, 0 } })
        assert.is_true(res.valid, tostring(res.reason))
        local path = seen[#seen].path
        assert.are.equal(3, #path, "fixture: a one-waypoint curve")
        assert.are.equal(1, #res.passed_over)
        local hit = State.units[res.passed_over[1]].position
        local r = 1.0 - 0.001
        assert.is_true(Movement.segment_point_distance_inches(path[1], path[2], hit) >= r, "not the first leg")
        assert.is_true(Movement.segment_point_distance_inches(path[2], path[3], hit) < r, "the second leg")
    end)

    it("OV3. a short region the curve cannot fit round within SPD still refuses", function()
        walker()
        rect("wall", "Low Wall", 2.5, -6, 3.5, 6, "short")
        local res = use("wk", { { 6, 1, 0 } })
        assert.is_false(res.valid)
        assert.is_true(has(res.reason, "path blocked"), res.reason)
        assert.is_true(has(res.reason, 'no path within 6"'), res.reason)
        assert.are.equal(0, State.units.wk.position[1])
    end)

    it("OV4. the clear chord is unchanged: a 2-point path and the chord's pass-over", function()
        walker()
        card_unit("e", "player2", RAIDER, { 3, 1, 0 })
        local seen = moves_seen()
        local res = use("wk", { { 6, 1, 0 } })
        assert.is_true(res.valid, tostring(res.reason))
        assert.are.same({ "e" }, res.passed_over)
        assert.are.equal(2, #seen[#seen].path)
    end)
end)

-- =========================================================================
-- PP / HP. the Hazardous handler's path read
-- =========================================================================

describe("S80 F1 PP/HP: Terrain._payload_path and the per-segment Hazardous read", function()
    local O, D = { 0, 1, 0 }, { 4, 1, 0 }

    it("PP1. accepted: a finite path from the origin to the destination", function()
        local p = { { 0, 1, 0 }, { 2, 1, 2 }, { 4, 1, 0 } }
        assert.are.equal(p, Terrain._payload_path({ origin = O, destination = D, path = p }))
    end)

    it("PP3. a NaN waypoint", function()
        local p = { { 0, 1, 0 }, { 0 / 0, 1, 2 }, { 4, 1, 0 } }
        assert.is_nil(Terrain._payload_path({ origin = O, destination = D, path = p }))
    end)

    it("PP5. a path starting at the wrong z", function()
        local p = { { 0, 1, 0.5 }, { 2, 1, 2 }, { 4, 1, 0 } }
        assert.is_nil(Terrain._payload_path({ origin = O, destination = D, path = p }))
    end)

    it("PP7. a path not ending at the destination", function()
        local p = { { 0, 1, 0 }, { 2, 1, 2 }, { 4, 1, 0.5 } }
        assert.is_nil(Terrain._payload_path({ origin = O, destination = D, path = p }))
        local q = { { 0, 1, 0 }, { 2, 1, 2 }, { 4.5, 1, 0 } }
        assert.is_nil(Terrain._payload_path({ origin = O, destination = D, path = q }))
    end)

    local function fire(uid, path)
        State.units[uid].position = { D[1], D[2], D[3] }
        Events.fire("on_move_resolved", {
            unit_id = uid,
            origin = O,
            destination = D,
            traversal = "base",
            path = path,
        })
    end

    it("HP1. a hazard entered on the THIRD segment ticks", function()
        hazard("h", 3.5, 0.6, 4.5, 1.2)
        card_unit("A", "player1", SPD8, ORIGIN)
        local hp = State.units.A.health
        fire("A", { { 0, 1, 0 }, { 0, 1, 2 }, { 4, 1, 2 }, { 4, 1, 0 } })
        assert.are.equal(hp - 3, State.units.A.health)
    end)

    it("HP5. a hazard grazed by the base rim only (the centre misses it by 0.3) ticks", function()
        hazard("h", 1.5, 1.4, 2.5, 2.0)
        card_unit("A", "player1", SPD8, ORIGIN)
        local hp = State.units.A.health
        fire("A", { { 0, 1, 0 }, { 2, 1, 1.1 }, { 4, 1, 0 } })
        assert.are.equal(hp - 3, State.units.A.health)
    end)
end)

-- =========================================================================
-- FP. the fast path's payload contents
-- =========================================================================

describe("S80 F1 FP: the fast path's witness is the chord, in order", function()
    it("FP9. a walker's clear chord: {from, to} and its length", function()
        card_unit("A", "player1", SPD5, { 1, 1, 2 })
        local res = Movement.validate_move("A", { 4, 1, 6 })
        assert.is_true(res.valid)
        assert.are.same({ { 1, 1, 2 }, { 4, 1, 6 } }, res.path)
        assert.is_near(5, res.path_inches, TOL)
    end)

    it("FL4. a flyer: the chord over the blocker, {from, to} and its length", function()
        card_unit("F", "player1", "Spellbound Gargoyle", { 0, 1, 0 })
        card_unit("B", "player2", BLOCKER, { 2, 1, 0 })
        local res = Movement.validate_move("F", { 4, 1, 0 })
        assert.is_true(res.valid)
        assert.are.same({ { 0, 1, 0 }, { 4, 1, 0 } }, res.path)
        assert.is_near(4, res.path_inches, TOL)
    end)
end)
