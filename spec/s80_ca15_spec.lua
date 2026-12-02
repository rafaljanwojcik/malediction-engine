-- S80 / audit CA-15: a move may CURVE (game_rules §6.2, "Can move in any
-- direction, curves allowed").
--
-- WHAT WAS WRONG. Movement.validate_move judged a move with ONE straight
-- centre-to-centre chord, for both the SPD bound and the obstruction test
-- (has_loe for tall terrain, has_clear_charge_path for the swept base against
-- models, husks and regions). A legal move AROUND a rock or a base was refused
-- as "path blocked": the engine applied the charge rule (§6.4, "along the LoS
-- trajectory") to ordinary moves.
--
-- WHAT THIS PINS (delegated rulings CP-a..CP-h, recorded in movement.lua).
--   F. The fast path is unchanged: a clear chord is valid exactly as before
--      and never searches; the destination clauses keep their own reasons.
--   C. A blocked chord searches for a curved path (Movement.find_move_path):
--      around a model, around tall terrain, through a gap wider than the base;
--      never through a gap narrower than it; never longer than SPD /
--      max_inches; both seats; the returned path is a witness every segment of
--      which passes the SAME two predicates the chord uses.
--   R. Refusals keep the "path blocked" prefix and say 'no path within N"'.
--   U. Unchanged: Flying, charge, shift.
--   G. Inherited callers: Rush of Salvation's max_inches bounds the curve; a
--      capped grant ("moves up to N") bounds it too (Phases._granted_destination).
--   H. The witness path reaches the Hazardous handler (the chord of a curved
--      move is not where the base went).
--   N. The node cap terminates the search.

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
end)

after_each(function()
    Combat._die_override = nil
    Combat._die_override_persist = false
    Movement.PATH_NODE_CAP = PRISTINE_NODE_CAP
    _tts_mock.restore()
end)

-- Real CARD_DB rows. SPD read through the deploy mapper.
local SPD5 = "Armored Revenant" -- SPD 5, Cleave / Counterattack
local SPD4 = "Epher, the Setting Sun" -- SPD 4, Reach / Sweep
local SPD8 = "Warden's Lancer" -- SPD 8, Riposte / Spell Strike
local FLYER = "Spellbound Gargoyle" -- SPD 8, Flying / Nimble
local BLOCKER = "Knight of Astaris" -- SPD 5, Protection / Shield Wall

local TOL = 1e-6

---A unit built from its CARD_DB row (stats through the deploy mapper, the
---printed skills), registered the way deploy does. `radius` is the explicit
---base override Movement.base_radius_of reads first.
local function card_unit(id, owner, card_name, pos, radius)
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
        guid = "standee_" .. id,
        stats = stats,
        skills = skills,
        max_health = stats.hp,
        base_radius = radius or 0.5,
    })
    EffectRegistry.register_unit_skills(id)
    return id
end

---A rectangular terrain piece; `kind` makes it an obstacle region.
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

local KINDS = { tall = true, short = true }

---Assert `res` is a valid move whose `path` is a legal witness for `uid`:
---it starts at the unit, ends at `dest`, every segment passes the two path
---predicates the chord uses, every waypoint's base is on the battlefield and
---off every region, and the summed length is `path_inches` <= `max`.
local function assert_witness(uid, dest, res, max)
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
    local total = 0
    for i = 1, #p - 1 do
        assert.is_true(Movement.has_loe(p[i], p[i + 1], { u.guid }).clear, "segment " .. i .. " LoE")
        local clear, who = Movement.has_clear_charge_path(p[i], p[i + 1], r, { [uid] = true })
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

local function spy_search()
    local spy = { calls = 0 }
    local orig = Movement.find_move_path
    Movement.find_move_path = function(...)
        spy.calls = spy.calls + 1
        return orig(...)
    end
    spy.restore = function()
        Movement.find_move_path = orig
    end
    return spy
end

local function has(s, needle)
    return string.find(s or "", needle, 1, true) ~= nil
end

-- The model geometry. Every base 0.5". The mover at the origin, a blocker at
-- (2, 0), the destination (4, 0): the chord runs through the blocker. The
-- shortest legal curve hugs a 1" circle round (2, 0): two 1.732" tangents and
-- a 60-degree arc of 1.047" -- 4.511". Legal at SPD 5, not at SPD 4.
local ORIGIN = { 0, 1, 0 }
local DEST = { 4, 1, 0 }
local SHORTEST = 2 * math.sqrt(3) + math.pi / 3

-- =========================================================================
-- F. The fast path
-- =========================================================================

describe("S80 CA-15 F: a clear chord is judged exactly as before", function()
    it("F1. an open move is valid, its path the chord, and nothing is searched", function()
        card_unit("A", "player1", SPD5, ORIGIN)
        local spy = spy_search()
        local res = Movement.validate_move("A", { 3, 1, 4 })
        spy.restore()
        assert.is_true(res.valid)
        assert.are.equal(2, #res.path)
        assert.is_near(5, res.path_inches, TOL)
        assert.are.equal(0, spy.calls, "the fast path never searches")
    end)

    it("F2. the destination clauses refuse first, with their own reasons, even when the chord is blocked", function()
        card_unit("A", "player1", SPD5, ORIGIN)
        card_unit("B", "player2", BLOCKER, { 2, 1, 0 })
        local spy = spy_search()
        assert.are.equal("exceeds speed", Movement.validate_move("A", { 6, 1, 0 }).reason)
        card_unit("E", "player1", SPD5, { 13, 1, 13 })
        assert.are.equal("destination off the battlefield", Movement.validate_move("E", { 14.8, 1, 14.8 }).reason)
        rect("rock", "Dest Rock", 3.5, -0.5, 4.5, 0.5, "tall")
        -- The chord is blocked by B AND by the rock's LoE; the landing overlaps
        -- the rock. Before S80 has_loe refused first ("path blocked"); the
        -- destination clause now speaks first (CP-a), and nothing is searched.
        local res = Movement.validate_move("A", DEST)
        assert.is_false(res.valid)
        assert.are.equal("destination overlaps obstacle Dest Rock", res.reason)
        spy.restore()
        assert.are.equal(0, spy.calls, "a refused destination is never searched")
    end)

    it("F3. the null-speed and NaN refusals are unchanged", function()
        card_unit("S", "player1", "Arcane Sentinel", ORIGIN)
        assert.are.equal("null speed stat", Movement.validate_move("S", { 1, 1, 0 }).reason)
        card_unit("A", "player1", SPD5, { 5, 1, 5 })
        assert.are.equal("exceeds speed", Movement.validate_move("A", { 0 / 0, 1, 0 }).reason)
    end)

    it("F4. a walker ending ON a model keeps today's reason, unsuffixed, unsearched", function()
        card_unit("A", "player1", SPD5, ORIGIN)
        card_unit("B", "player2", BLOCKER, { 3, 1, 0 })
        local spy = spy_search()
        local res = Movement.validate_move("A", { 3.2, 1, 0 })
        spy.restore()
        assert.is_false(res.valid)
        assert.are.equal("path blocked by B", res.reason)
        assert.are.equal(0, spy.calls)
    end)
end)

-- =========================================================================
-- C. Curves
-- =========================================================================

describe("S80 CA-15 C: a blocked chord searches for a curved path", function()
    it("C1. around a single model, within SPD, for player 1", function()
        card_unit("A", "player1", SPD5, ORIGIN)
        card_unit("B", "player2", BLOCKER, { 2, 1, 0 })
        assert.is_false(
            (Movement.has_clear_charge_path(ORIGIN, DEST, 0.5, { A = true })),
            "PRECONDITION: chord blocked"
        )
        local res = Movement.validate_move("A", DEST)
        local len = assert_witness("A", DEST, res, 5)
        assert.is_true(len >= SHORTEST - 0.001, "never shorter than the true shortest curve")
        assert.is_true(#res.path >= 3, "a curve has a waypoint")
    end)

    it("C1b. the same for player 2, round its own ally", function()
        State.active_player = "player2"
        card_unit("A", "player2", SPD5, { 0, 1, 5 })
        card_unit("B", "player2", BLOCKER, { 2, 1, 5 })
        local dest = { 4, 1, 5 }
        local res = Movement.validate_move("A", dest)
        assert_witness("A", dest, res, 5)
    end)

    it("C2. the same detour at SPD 4 exceeds the bound: refused, prefix kept, the bound named", function()
        card_unit("A", "player1", SPD4, ORIGIN)
        card_unit("B", "player2", BLOCKER, { 2, 1, 0 })
        local res = Movement.validate_move("A", DEST)
        assert.is_false(res.valid)
        assert.is_true(has(res.reason, "path blocked by B"), res.reason)
        assert.is_true(has(res.reason, 'no path within 4"'), res.reason)
    end)

    it("C3. round a husk too", function()
        card_unit("A", "player1", SPD5, ORIGIN)
        State.husks.h1 = { guid = nil, position = { 2, 1, 0 }, active = true } -- 0.4" logical base
        local res = Movement.validate_move("A", DEST)
        assert_witness("A", DEST, res, 5)
    end)

    it("C4. tall terrain on the chord: refused before S80 by LoE, now a detour round it", function()
        card_unit("A", "player1", SPD8, ORIGIN, 0.75)
        rect("rock", "Tall Rock", 2.5, -0.5, 3.5, 0.5, "tall")
        local dest = { 6, 1, 0 }
        assert.is_false(Movement.has_loe(ORIGIN, dest, {}).clear, "PRECONDITION: LoE blocked")
        local res = Movement.validate_move("A", dest)
        assert_witness("A", dest, res, 8)
    end)

    it("C4b. a SHORT region on the chord: the same detour", function()
        card_unit("A", "player1", SPD8, ORIGIN, 0.75)
        rect("low", "Low Wall", 2.5, -0.5, 3.5, 0.5, "short")
        local dest = { 6, 1, 0 }
        local res = Movement.validate_move("A", dest)
        assert_witness("A", dest, res, 8)
    end)

    -- A wall across z = 2.5..3.5 from x = -8 to 8 with one gap centred on
    -- x = 2; the chord (0,0) -> (0,6) runs into the left section. Going round
    -- either end is over 15" -- only the gap can serve.
    local function wall(gap)
        rect("wl", "Left Wall", -8, 2.5, 2 - gap / 2, 3.5, "tall")
        rect("wr", "Right Wall", 2 + gap / 2, 2.5, 8, 3.5, "tall")
    end

    it("C5. a gap WIDER than the base (2.0 > 1.5) is threaded", function()
        wall(2.0)
        card_unit("A", "player1", SPD8, ORIGIN, 0.75)
        local dest = { 0, 1, 6 }
        local res = Movement.validate_move("A", dest)
        assert_witness("A", dest, res, 8)
        local through = false
        for _, p in ipairs(res.path) do
            if p[1] > 1.5 then
                through = true
            end
        end
        assert.is_true(through, "the path goes by way of the gap")
    end)

    it("C6. a gap NARROWER than the base (1.2 < 1.5) is not: refused, LoE prefix kept", function()
        wall(1.2)
        card_unit("A", "player1", SPD8, ORIGIN, 0.75)
        local res = Movement.validate_move("A", { 0, 1, 6 })
        assert.is_false(res.valid)
        assert.is_true(has(res.reason, "path blocked"), res.reason)
        assert.is_true(has(res.reason, 'no path within 8"'), res.reason)
        -- ...while a 0.5" base fits the same 1.2" gap.
        State.units.A.base_radius = 0.5
        assert_witness("A", { 0, 1, 6 }, Movement.validate_move("A", { 0, 1, 6 }), 8)
    end)

    it("C7. find_move_path is callable on its own (bot grounding) and agrees with validate_move", function()
        card_unit("A", "player1", SPD5, ORIGIN)
        card_unit("B", "player2", BLOCKER, { 2, 1, 0 })
        local found = Movement.find_move_path("A", DEST)
        assert.is_table(found)
        assert_witness("A", DEST, { valid = true, path = found.path, path_inches = found.path_inches }, 5)
        local none, why = Movement.find_move_path("A", DEST, { max_inches = 4 })
        assert.is_nil(none)
        assert.are.equal("no path", why)
        -- a clear chord answers with the chord
        local open = Movement.find_move_path("A", { 0, 1, 3 })
        assert.are.equal(2, #open.path)
        assert.is_near(3, open.path_inches, TOL)
    end)
end)

-- =========================================================================
-- U. Unchanged movers
-- =========================================================================

describe("S80 CA-15 U: Flying, charge and shift are unchanged", function()
    it("U1. a flyer passes over the blocker on the chord, unsearched; it still may not END on it", function()
        card_unit("F", "player1", FLYER, ORIGIN)
        card_unit("B", "player2", BLOCKER, { 2, 1, 0 })
        local spy = spy_search()
        local res = Movement.validate_move("F", DEST)
        assert.is_true(res.valid)
        assert.are.equal(2, #res.path)
        assert.are.equal("destination overlaps B", Movement.validate_move("F", { 2.3, 1, 0 }).reason)
        spy.restore()
        assert.are.equal(0, spy.calls)
    end)

    it("U2. charge and shift never search", function()
        card_unit("A", "player1", SPD8, ORIGIN)
        card_unit("B", "player1", BLOCKER, { 2.5, 1, 0 })
        card_unit("T", "player2", BLOCKER, { 5, 1, 0 })
        local spy = spy_search()
        local charge = Movement.validate_charge("A", "T")
        assert.is_false(charge.valid, "the charge stays on its trajectory")
        Movement.can_charge_any("A")
        Movement.validate_charge_destination("A", "T", { 4, 1, 0 })
        local shift = Movement.validate_shift("A", { 4, 1, 0 })
        assert.is_true(shift.valid, "a shift passes over models")
        spy.restore()
        assert.are.equal(0, spy.calls)
    end)
end)

-- =========================================================================
-- G. Inherited callers
-- =========================================================================

describe("S80 CA-15 G: the callers' bounds bound the curve", function()
    it("G1. max_inches (Rush of Salvation) replaces SPD as the curve's bound", function()
        card_unit("A", "player1", SPD4, ORIGIN)
        card_unit("B", "player2", BLOCKER, { 2, 1, 0 })
        assert.is_false(Movement.validate_move("A", DEST).valid, "SPD 4 cannot")
        assert_witness("A", DEST, Movement.validate_move("A", DEST, { max_inches = 8 }), 8)
        local short = Movement.validate_move("A", DEST, { max_inches = 4.4 })
        assert.is_false(short.valid)
        assert.is_true(has(short.reason, 'no path within 4.4"'), short.reason)
    end)

    it("G2. a capped grant ('moves up to N') bounds the curve, not the unit's SPD", function()
        card_unit("A", "player1", SPD5, ORIGIN)
        card_unit("B", "player2", BLOCKER, { 2, 1, 0 })
        local track, reraised, gave_up = {}, 0, 0
        local reraise = function()
            reraised = reraised + 1
        end
        local give_up = function()
            gave_up = gave_up + 1
        end
        local capped =
            Phases._granted_destination("A", { destination = DEST }, "granted_move", track, 4.2, reraise, give_up)
        assert.is_nil(capped, 'a 4.5" curve is over a 4.2" grant')
        local roomy = Phases._granted_destination("A", { destination = DEST }, "granted_move", {}, 6, reraise, give_up)
        assert.is_table(roomy, 'a 6" grant is bounded by SPD 5, which the curve fits')
    end)

    it("G1b. Rush of Salvation, both layers: a walker's run curves round a block; the payload carries it", function()
        card_unit("e1", "player1", SPD5, { -3, 1, 0 })
        card_unit("d1", "player2", BLOCKER, { 0, 1, 0 })
        card_unit("a1", "player2", SPD4, { 5, 1, 0 })
        rect("block", "Block", 3, -0.5, 4, 0.5, "tall")
        local ctx = { target_id = "d1", attacker_id = "e1", attack_type = "melee" }
        local dest = { 2, 1, 0 }
        assert.is_false(Movement.has_loe({ 5, 1, 0 }, dest, {}).clear, "PRECONDITION: the chord is blocked")
        local def = Spells.DEFINITIONS["Rush of Salvation"]
        local accepted, why = def.target_slots[2].position_filter(dest, { "a1" }, {}, "player2", ctx)
        assert.is_true(accepted and true or false, tostring(why))
        local seen = {}
        Events.on("on_move_resolved", function(data)
            table.insert(seen, data)
        end, { source_id = "s80_spy", priority = 4 })
        SpellsSwift._swift_resolvers["rush_absorb"](def, { "a1", dest }, "player2", ctx)
        assert.are.same(dest, State.units.a1.position, "filter-accept implies resolver-effect")
        assert.are.equal("a1", ctx.damage_absorber_id)
        local last = seen[#seen]
        assert.is_table(last and last.path)
        assert.is_true(#last.path >= 3, "the run's witness is a curve")
    end)

    it("G4. both granted-move executors commit a curve and carry its path", function()
        local function run(kind)
            reset_all()
            local seen = {}
            Events.on("on_move_resolved", function(data)
                table.insert(seen, data)
            end, { source_id = "s80_spy", priority = 4 })
            card_unit("G", "player1", SPD5, { 10, 1, 10 })
            card_unit("M", "player1", SPD5, ORIGIN)
            card_unit("B", "player2", BLOCKER, { 2, 1, 0 })
            local res = Actions.begin_activation("G")
            assert.is_true(res and res.valid or false, "fixture: activation")
            local result
            local cb = function(r)
                result = r
            end
            if kind == "move" then
                table.insert(
                    State.current_activation.granted_actions,
                    { unit_id = "M", action = "move", ap_budget = 2 }
                )
                Actions.execute_granted_move("M", { 4, 1, 0 }, cb)
            else
                table.insert(
                    State.current_activation.granted_actions,
                    { unit_id = "M", action = "ap_action", ap_budget = 2, ap_spent = 0 }
                )
                Actions.execute_granted_ap_action("M", "move", { destination = { 4, 1, 0 } }, cb)
            end
            assert.is_true(result and result.valid or false, kind .. ": " .. tostring(result and result.reason))
            local last = seen[#seen]
            assert.is_table(last and last.path, kind .. ": the payload carries the path")
            assert.is_true(#last.path >= 3, kind .. ": a curve")
        end
        run("move")
        run("ap_action")
    end)

    it("G3. the paid move door commits a curved move and its payload carries the witness path", function()
        card_unit("A", "player1", SPD5, ORIGIN)
        card_unit("B", "player2", BLOCKER, { 2, 1, 0 })
        local seen = {}
        Events.on("on_move_resolved", function(data)
            table.insert(seen, data)
        end, { source_id = "s80_spy", priority = 4 })
        local res = Actions.begin_activation("A")
        assert.is_true(res and res.valid or false, "fixture: activation")
        Phases._action_move("A", { 4, 1, 0 })
        local p = State.units.A.position
        assert.is_near(4, p[1] or p.x, TOL)
        local last = seen[#seen]
        assert.is_table(last and last.path, "the payload carries the path")
        assert.is_true(#last.path >= 3)
        assert.are.equal("base", last.traversal)
    end)
end)

-- =========================================================================
-- H. Hazardous reads the witness path
-- =========================================================================

describe("S80 CA-15 H: a curved move's Hazardous crossing is judged on its path", function()
    local function fire(uid, origin, dest, path)
        State.units[uid].position = { dest[1], dest[2], dest[3] }
        Events.fire("on_move_resolved", {
            unit_id = uid,
            origin = origin,
            destination = dest,
            traversal = "base",
            path = path,
        })
    end

    it("H1. the chord crosses the piece but the path goes round it: no tick", function()
        rect("haz", "Hot Ground", 1.5, -0.5, 2.5, 0.5, nil, { { name = "Hazardous", level = 3 } })
        card_unit("A", "player1", SPD5, ORIGIN)
        local hp = State.units.A.health
        fire("A", { 0, 1, 0 }, { 4, 1, 0 }, { { 0, 1, 0 }, { 2, 1, 2 }, { 4, 1, 0 } })
        assert.are.equal(hp, State.units.A.health)
    end)

    it("H2. the path crosses a piece the chord misses: the tick", function()
        rect("haz", "Hot Ground", 1.5, 1.5, 2.5, 2.5, nil, { { name = "Hazardous", level = 3 } })
        card_unit("A", "player1", SPD5, ORIGIN)
        local hp = State.units.A.health
        fire("A", { 0, 1, 0 }, { 4, 1, 0 }, { { 0, 1, 0 }, { 2, 1, 2 }, { 4, 1, 0 } })
        assert.are.equal(hp - 3, State.units.A.health)
    end)

    it("H3. a path that does not start at the origin is ignored (the chord rule stands)", function()
        rect("haz", "Hot Ground", 1.5, -0.5, 2.5, 0.5, nil, { { name = "Hazardous", level = 3 } })
        card_unit("A", "player1", SPD5, ORIGIN)
        local hp = State.units.A.health
        fire("A", { 0, 1, 0 }, { 4, 1, 0 }, { { 9, 1, 9 }, { 4, 1, 0 } })
        assert.are.equal(hp - 3, State.units.A.health)
    end)
end)

-- =========================================================================
-- N. The node cap
-- =========================================================================

describe("S80 CA-15 N: the search always terminates", function()
    it("N1. a tiny node cap gives up on a solvable detour, with the refusal", function()
        card_unit("A", "player1", SPD5, ORIGIN)
        card_unit("B", "player2", BLOCKER, { 2, 1, 0 })
        Movement.PATH_NODE_CAP = 3
        local found, why = Movement.find_move_path("A", DEST)
        assert.is_nil(found)
        assert.are.equal("node cap", why)
        local res = Movement.validate_move("A", DEST)
        assert.is_false(res.valid)
        -- S80 F1 (ruling 5): a refusal the CAP caused says so -- the move may
        -- be legal, the engine stopped looking. B1 read 'no path within 5"'.
        assert.is_true(has(res.reason, "path blocked by B -- search limit reached"), res.reason)
    end)

    it("N2. an enclosed destination at a long bound explores the ellipse and stops", function()
        -- Four tall walls box in (6, 0); the destination itself is clear.
        rect("n", "Box N", 4, 1.5, 8, 2, "tall")
        rect("s", "Box S", 4, -2, 8, -1.5, "tall")
        rect("w", "Box W", 4, -2, 4.5, 2, "tall")
        rect("e", "Box E", 7.5, -2, 8, 2, "tall")
        card_unit("A", "player1", SPD8, ORIGIN)
        local t0 = os.clock()
        local res = Movement.validate_move("A", { 6, 1, 0 }, { max_inches = 16 })
        local elapsed = os.clock() - t0
        assert.is_false(res.valid)
        -- PF-a (S80 live): the whole 16" ellipse is 688 expansions, past the
        -- 600 budget measured to keep a MoonSharp stall near one second, so
        -- the refusal now says the engine stopped looking.
        assert.is_true(has(res.reason, "search limit reached"), res.reason)
        assert.is_true(Movement._last_path_stats.expansions <= Movement.PATH_NODE_CAP + 1)
        assert.is_true(elapsed < 10, "terminated in " .. elapsed .. "s")
    end)
end)
