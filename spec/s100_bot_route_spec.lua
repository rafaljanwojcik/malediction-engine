-- S100: the move sampler routes round an obstacle (Bot.tuned(owner, "route")).
--
-- Measured (60 Hard vs Hard games): 177 times a mobile, unengaged unit ended
-- its activation with AP left and nothing but End on the menu, because the
-- sampler's fan (0 / +-30 / +-60 / +-90 degrees at three run lengths, each
-- judged by Movement.validate_move) kept nothing when terrain, a husk or a
-- base sat in it. The lever: when -- and only when -- the fan keeps nothing,
-- Bot.route_moves asks the engine's own path search
-- (Movement.find_move_path) for a route to a stand point beside the goal and
-- walks its first leg; every leg still goes through Movement.validate_move.
--
-- The board (a pocket): me at (-10, -12) walks for foe at (6, -12). A tall
-- wall E (x -8..-6, z -15..-5) stands between them from the south edge up,
-- a tall block N (x -12..-9, z -7.5..-5) closes the pocket's north side
-- (the 1" gap between N and E is narrower than the 1.5" base), so the only
-- way out is west of N, round both, and down to the foe. Every fan point
-- fails: through E (no path within 6"), onto E or N, or off the board.
--
-- Every unit is a REAL CARD_DB row (stats through Bridge._map_card_stats):
--   Boneclaw Raider SPD 6.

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

local RAIDER = "Boneclaw Raider"

local saved = {}

local function stub(tbl, key, fn)
    table.insert(saved, { tbl = tbl, key = key, val = tbl[key] })
    tbl[key] = fn
end

local function keep(tbl, key)
    table.insert(saved, { tbl = tbl, key = key, val = tbl[key] })
end

local function card_unit(id, owner, pos)
    local card = CARD_DB[RAIDER]
    assert(card, "fixture drift: no CARD_DB row for " .. RAIDER)
    local stats = Bridge._map_card_stats(card)
    local skills = {}
    for _, s in ipairs(card.skills or {}) do
        table.insert(skills, { name = s.name, level = s.level })
    end
    State.add_test_unit({
        unit_id = id,
        owner = owner,
        card_name = RAIDER,
        position = pos,
        stats = stats,
        skills = skills,
        max_health = stats.hp,
        health = stats.hp,
        base_radius = 0.75,
    })
    EffectRegistry.register_unit_skills(id)
    return id
end

---A tall rectangle (the s80_f1 fixture's door: a real region polygon).
local function rock(guid, x0, z0, x1, z1)
    local poly = { { x0, z0 }, { x1, z0 }, { x1, z1 }, { x0, z1 } }
    local fp = Geometry.make_footprint({ poly }, { (x0 + x1) / 2, (z0 + z1) / 2 }, 0)
    Terrain.register_terrain({
        guid = guid,
        card_name = "Route Rock " .. guid,
        position = { (x0 + x1) / 2, 0, (z0 + z1) / 2 },
        footprint = fp,
        regions = { { kind = "tall", polygon = poly } },
        skills = {},
    })
end

local function activate(uid)
    local owner = State.units[uid].owner
    State.activation_order = {
        last_player = (owner == "player1") and "player2" or "player1",
        player1_done = false,
        player2_done = false,
    }
    State.active_player = owner
    Engagement.update()
    local r = Actions.begin_activation(uid)
    assert(r and r.valid, "activation refused: " .. tostring(r and r.reason))
end

local function pocket()
    rock("E", -8, -15, -6, -5)
    rock("N", -12, -7.5, -9, -5)
    card_unit("me", "player1", { -10, 1, -12 })
    card_unit("foe", "player2", { 6, 1, -12 })
    activate("me")
end

local function dist(a, b)
    local dx, dz = a[1] - b[1], a[3] - b[3]
    return math.sqrt(dx * dx + dz * dz)
end

local function menu_labels(uid)
    local d = {
        type = "action_choose_action",
        player_key = State.units[uid].owner,
        context = { unit_id = uid, ap = State.current_activation.ap },
    }
    local out = {}
    for _, a in ipairs(Bot.decision_answers(d)) do
        table.insert(out, tostring(a.label))
    end
    return out
end

local function has(list, word)
    for _, w in ipairs(list) do
        if w == word then
            return true
        end
    end
    return false
end

---Counts Bot.route_moves calls.
local function spy_route()
    local n = { calls = 0 }
    local real = Bot.route_moves
    stub(Bot, "route_moves", function(...)
        n.calls = n.calls + 1
        return real(...)
    end)
    return n
end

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
    State.round = 2
    State.initiative = "player1"
    State.active_player = "player1"
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.bot_players = {}
    State.husks = {}
    for _, pk in ipairs({ "player1", "player2" }) do
        State.players[pk].hand = {}
        State.players[pk].echo = 0
        State.players[pk].mastery = 0
    end
    Bot.stop()
    Bot.eval_reset()
    Bot._levels = {}
    Bot.TUNE_OFF = {}
    Bot.TUNE.ROUTE = true
    Bot._route_hint = {}
    Bot._route_read = {}
    keep(Bot.TUNE, "ROUTE_NODE_CAP")
    keep(Bot.TUNE, "ROUTE_BUDGET")
    keep(Bot.TUNE, "ROUTE_SEARCH_CALLS")
    keep(Bot.TUNE, "ROUTE_LEG_CALLS")
    stub(_G, "printToAll", function() end)
    stub(Bridge, "show_spell_target_buttons", function() end)
    stub(Bridge, "show_attack_target_buttons", function() end)
    stub(Bridge, "clear_unit_buttons", function() end)
end)

after_each(function()
    for i = #saved, 1, -1 do
        saved[i].tbl[saved[i].key] = saved[i].val
    end
    saved = {}
    Bot.stop()
    Bot._levels = {}
    Bot.TUNE_OFF = {}
    Bot.TUNE.ROUTE = true
    Bot._route_hint = {}
    Bot._route_read = {}
    State.bot_players = {}
    State.pending_decision = nil
    _tts_mock.restore()
end)

-- =========================================================================
describe("S100 R -- the pocket: the fan keeps nothing", function()
    it("key off: empty, exactly as before (and the route is never asked)", function()
        pocket()
        -- S105 amendment: the S105 fan (key "move_fan") bisects to a 2.5"
        -- legal step in this pocket that the S100 fan's fixed fractions miss;
        -- with the route off that step is kept. This pins the S100 fan.
        -- S111 amendment: "manoeuvre" repositions a unit left with no move
        -- (the pocket's way back); this pins the S100 fan, read without it.
        Bot.TUNE_OFF.player1 = { route = true, move_fan = true, manoeuvre = true }
        local n = spy_route()
        assert.are.same({}, Bot.sample_moves("me", Bot.move_goal("me")))
        assert.are.equal(0, n.calls)
        assert.is_false(has(menu_labels("me"), "move"), "fixture: the old menu has no move")
    end)

    it("key on: a routed candidate, valid by Movement.validate_move, offered on the menu", function()
        pocket()
        local goal = Bot.move_goal("me")
        local got = Bot.sample_moves("me", goal)
        assert.is_true(#got > 0)
        assert.is_true(#got <= Bot.MOVE_KEEP)
        for _, m in ipairs(got) do
            assert.is_true(m.routed)
            local res = Movement.validate_move("me", m.destination)
            assert.is_true(res.valid, tostring(res.reason))
            -- remaining is the ROUTE still to walk, never shorter than the chord
            assert.is_true(m.remaining >= dist(m.destination, goal.position) - 1e-6)
        end
        assert.is_true(got[1].remaining <= got[#got].remaining, "best first")
        -- the first leg goes AWAY from the foe in a straight line; its route
        -- remaining is still the longer, honest figure
        assert.is_true(
            got[1].remaining > dist(got[1].destination, goal.position) + 1,
            "route remaining " .. got[1].remaining .. " vs straight " .. dist(got[1].destination, goal.position)
        )
        -- the detour goes west, out of the pocket (never through E)
        assert.is_true(got[1].destination[1] < -10)
        assert.is_true(has(menu_labels("me"), "move"))
    end)

    it("the global switch off: empty, the route never asked", function()
        pocket()
        Bot.TUNE.ROUTE = false
        Bot.TUNE_OFF.player1 = { move_fan = true } -- S105 amendment: as "key off" above
        local n = spy_route()
        assert.is_false(Bot.tuned("player1", "route"))
        assert.are.same({}, Bot.sample_moves("me", Bot.move_goal("me")))
        assert.are.equal(0, n.calls)
    end)

    it("an Easy seat is unchanged", function()
        pocket()
        Bot.set_level("player1", "easy")
        local n = spy_route()
        assert.are.same({}, Bot.sample_moves("me", Bot.move_goal("me")))
        assert.are.equal(0, n.calls)
    end)

    it("Hard offers the routed move too", function()
        pocket()
        Bot.set_level("player1", "hard")
        assert.is_true(has(menu_labels("me"), "move"))
        -- S105 / S111 amendments: as "key off" above
        Bot.TUNE_OFF.player1 = { route = true, move_fan = true, manoeuvre = true }
        assert.is_false(has(menu_labels("me"), "move"))
    end)

    it("walking it reaches the foe in bounded moves, never revisiting a position", function()
        pocket()
        local visited = { { -10, 1, -12 } }
        local worst = 0
        local real = Movement.find_move_path
        stub(Movement, "find_move_path", function(uid, dest, opts)
            local r1, r2 = real(uid, dest, opts)
            local st = Movement._last_path_stats
            if st and st.expansions > worst then
                worst = st.expansions
            end
            return r1, r2
        end)
        local moves, worst_call = 0, 0
        for _ = 1, 12 do
            local got = Bot.sample_moves("me", Bot.move_goal("me"))
            local spent = (Bot._last_sample.route_expansions or 0) + Bot._last_sample.expansions
            if spent > worst_call then
                worst_call = spent
            end
            if #got == 0 then
                break
            end
            local p = got[1].destination
            for i, v in ipairs(visited) do
                assert.is_true(dist(p, v) > 0.5, "move " .. moves + 1 .. " revisits position " .. i)
            end
            assert.is_true(Movement.validate_move("me", p).valid)
            State.units.me.position = { p[1], p[2], p[3] }
            table.insert(visited, State.units.me.position)
            moves = moves + 1
        end
        local rim = dist(State.units.me.position, State.units.foe.position) - 0.75 - 0.75
        assert.is_true(rim <= 1.0, "ended " .. rim .. '" from the foe after ' .. moves .. " moves")
        assert.is_true(moves <= 8, moves .. " moves")
        -- never back toward the pocket: each stop is farther from the start
        -- (without the route hint the second move steps back in, to (-10, -9.6))
        for i = 3, #visited do
            assert.is_true(
                dist(visited[i], visited[1]) > dist(visited[i - 1], visited[1]),
                "move " .. (i - 1) .. " walks back toward the pocket"
            )
        end
        -- the worst single search (route or a leg's own) stays well inside
        -- the default PATH_NODE_CAP
        assert.is_true(worst <= Bot.TUNE.ROUTE_NODE_CAP + 1, "worst search " .. worst)
        assert.is_true(worst_call <= Bot.MOVE_EXPANSION_BUDGET, "worst call " .. worst_call)
        print(
            string.format(
                "[s100 route] %d moves, worst search %d, worst sample call %d expansions",
                moves,
                worst,
                worst_call
            )
        )
    end)
end)

-- =========================================================================
describe("S100 R -- the door decides; the route only proposes", function()
    it("every leg is judged by Movement.validate_move: refused legs are dropped", function()
        pocket()
        local real = Movement.validate_move
        stub(Movement, "validate_move", function(uid, dest, opts)
            if opts and opts.node_cap then -- a route leg (the fan passes no node cap)
                return { valid = false, reason = "spec: refused" }
            end
            return real(uid, dest, opts)
        end)
        assert.are.same({}, Bot.sample_moves("me", Bot.move_goal("me")))
    end)

    it("a full leg refused: the shorter fractions are offered", function()
        pocket()
        local real = Movement.validate_move
        stub(Movement, "validate_move", function(uid, dest, opts)
            local res = real(uid, dest, opts)
            if opts and opts.node_cap and res.valid and res.path_inches > 4 then
                return { valid = false, reason = "spec: over 4in" }
            end
            return res
        end)
        local got = Bot.sample_moves("me", Bot.move_goal("me"))
        assert.is_true(#got > 0)
        for _, m in ipairs(got) do
            assert.is_true(real("me", m.destination).path_inches <= 4)
        end
    end)

    it("the stand point facing the unit is blocked: another ring point is the route's end", function()
        pocket()
        rock("F", 3.5, -12.6, 4.5, -11.4) -- over (4, -12), the facing stand point
        local got = Bot.sample_moves("me", Bot.move_goal("me"))
        assert.is_true(#got > 0)
        assert.is_true(got[1].routed)
    end)
end)

-- =========================================================================
describe("S100 R -- the oscillation guard (Bot._route_hint)", function()
    -- A U opening west: me at (-6, -6) inside walls N (z -1..0), S (z -12..-11)
    -- and E (x -4..-3); foe at (8, -6). The way out is west, round S, and
    -- east under it. Once out of the mouth the fan's greedy straight-line
    -- point leads back INTO the U (measured without the hint: 14 moves, still
    -- inside, shuttling between (-5, -8) and (-6, -2)).
    local function u_board()
        rock("Ea", -4, -12, -3, 0)
        rock("Nn", -12, -1, -3, 0)
        rock("Ss", -12, -12, -3, -11)
        card_unit("me", "player1", { -6, 1, -6 })
        card_unit("foe", "player2", { 8, 1, -6 })
        activate("me")
    end

    local function walk(n)
        local visited = { { -6, 1, -6 } }
        local worst = 0
        for _ = 1, n do
            local got = Bot.sample_moves("me", Bot.move_goal("me"))
            local s = Bot._last_sample
            worst = math.max(worst, (s.route_expansions or 0) + s.expansions)
            if #got == 0 then
                break
            end
            local p = got[1].destination
            for i, v in ipairs(visited) do
                assert.is_true(dist(p, v) > 0.5, "move " .. #visited .. " revisits position " .. i)
            end
            State.units.me.position = { p[1], p[2], p[3] }
            table.insert(visited, State.units.me.position)
        end
        -- S193 (amended): a refused fan search now also runs the sub-cell fallback (U board: 277 -> 471);
        -- the bound is the sampler's whole-call budget, MOVE_EXPANSION_BUDGET (bot.lua), not the route's alone
        assert.is_true(worst <= Bot.MOVE_EXPANSION_BUDGET + Bot.MOVE_SAMPLE_CALLS, "worst sample call " .. worst)
        return visited, worst
    end

    it("a unit routed out of the U keeps to its route and reaches the foe", function()
        u_board()
        local visited, worst = walk(10)
        print(string.format("[s100 route] U: %d moves, worst sample call %d expansions", #visited - 1, worst))
        local rim = dist(State.units.me.position, State.units.foe.position) - 1.5
        assert.is_true(rim <= 1.0, "ended " .. rim .. '" from the foe after ' .. (#visited - 1) .. " moves")
        assert.is_true(#visited - 1 <= 8)
    end)

    it("the hint is dropped by a straight route, a new goal and a new game", function()
        u_board()
        walk(1)
        assert.is_true(Bot._route_hinted("me", Bot.move_goal("me")), "fixture: routed and bent")
        assert.is_false(Bot._route_hinted("me", { kind = "enemy", id = "other", position = { 0, 1, 0 } }))
        State.round = State.round + 2
        assert.is_false(Bot._route_hinted("me", Bot.move_goal("me")), "a stale round")
        State.round = State.round - 2
        walk(10)
        assert.is_nil(Bot._route_hint.me, "the last legs are straight")
        Bot._route_hint.me = { units = {}, goal = Bot._route_goal_key(Bot.move_goal("me")), round = State.round }
        assert.is_false(Bot._route_hinted("me", Bot.move_goal("me")), "another game's units table")
    end)
end)

-- =========================================================================
describe("S100 R -- fix round: a hint never changes the list a decision rebuilds", function()
    local function open_board()
        card_unit("me", "player1", { -10, 1, -12 })
        card_unit("foe", "player2", { 6, 1, -12 })
        activate("me")
    end

    local function hint()
        Bot._route_hint.me =
            { units = State.units, goal = Bot._route_goal_key(Bot.move_goal("me")), round = State.round }
    end

    local function points(list)
        local out = {}
        for _, m in ipairs(list) do
            table.insert(out, string.format("%.3f,%.3f,%s", m.destination[1], m.destination[3], tostring(m.routed)))
        end
        return out
    end

    local function move_answers()
        local d = {
            type = "action_choose_action",
            player_key = "player1",
            context = { unit_id = "me", ap = State.current_activation.ap },
        }
        local out = {}
        for _, a in ipairs(Bot.decision_answers(d)) do
            local v = a.value
            local dest = type(v) == "table" and v.destination
            table.insert(out, tostring(a.label) .. (dest and string.format("@%.3f,%.3f", dest[1], dest[3]) or ""))
        end
        return out
    end

    it("a hinted straight route: the re-ask rebuilds the SAME sample list", function()
        open_board()
        hint()
        local a = points(Bot.sample_moves("me", Bot.move_goal("me")))
        assert.is_nil(Bot._route_hint.me, "fixture: the straight route dropped the hint")
        local b = points(Bot.sample_moves("me", Bot.move_goal("me")))
        assert.are.same(a, b)
    end)

    it("a hinted straight route: the re-asked menu is the same menu", function()
        open_board()
        hint()
        local a = move_answers()
        local b = move_answers()
        assert.are.same(a, b)
    end)

    it("the pocket: the route gets the same budget on the first build and the re-ask", function()
        pocket()
        local budgets = {}
        local real = Bot.route_moves
        stub(Bot, "route_moves", function(uid, goal, opts)
            table.insert(budgets, opts and opts.budget)
            return real(uid, goal, opts)
        end)
        local a = points(Bot.sample_moves("me", Bot.move_goal("me")))
        assert.is_true(Bot._route_hinted("me", Bot.move_goal("me")), "fixture: the first build set the hint")
        local b = points(Bot.sample_moves("me", Bot.move_goal("me")))
        assert.are.same(a, b)
        assert.are.equal(2, #budgets)
        assert.are.equal(budgets[1], budgets[2])
    end)

    it("the hint still steers the build from the NEXT position (the oscillation guard)", function()
        pocket()
        local got = Bot.sample_moves("me", Bot.move_goal("me"))
        assert.is_true(Bot._route_hinted("me", Bot.move_goal("me")), "fixture: bent route")
        local p = got[1].destination
        State.units.me.position = { p[1], p[2], p[3] }
        local first = nil
        stub(Bot, "route_moves", function()
            first = first or Bot._last_sample.calls
            return {}
        end)
        Bot.sample_moves("me", Bot.move_goal("me"))
        assert.are.equal(0, first, "from the new position the route is asked before the fan")
    end)
end)

-- =========================================================================
describe("S100 R -- fix round: a lethal-only route never suppresses the fan", function()
    ---A Hazardous piece far from the line (so the hazard read is live).
    local function far_hazard()
        Terrain.register_terrain({
            guid = "haz",
            card_name = "Noxious Test",
            position = { 12, 0, 12 },
            radius = 1,
            regions = {},
            skills = { { name = "Hazardous", level = 3 } },
        })
    end

    it("a hinted route whose every leg kills: the fan's dry points are offered", function()
        card_unit("me", "player1", { -10, 1, -12 })
        card_unit("foe", "player2", { 6, 1, -12 })
        far_hazard()
        activate("me")
        Bot._route_hint.me =
            { units = State.units, goal = Bot._route_goal_key(Bot.move_goal("me")), round = State.round }
        stub(Bot, "route_moves", function()
            return {
                {
                    destination = { -8, 1, -12 },
                    remaining = 1,
                    routed = true,
                    hazard = 99,
                    hazard_stay = 0,
                    lethal = true,
                },
            }
        end)
        local got = Bot.sample_moves("me", Bot.move_goal("me"))
        assert.is_true(#got > 0)
        for _, m in ipairs(got) do
            assert.is_falsy(m.lethal)
            assert.is_nil(m.routed)
        end
        assert.is_true(has(menu_labels("me"), "move"))
        Bot.TUNE_OFF.player1 = { hazard = true }
        Bot._route_read = {}
        local old = Bot.sample_moves("me", Bot.move_goal("me"))
        assert.are.equal(1, #old, "the hazard key off: the route's leg, exactly as before")
        assert.is_true(old[1].routed)
    end)

    it("a fan whose every point kills: the route is asked for a dry leg", function()
        card_unit("me", "player1", { -10, 1, -12 })
        card_unit("foe", "player2", { 6, 1, -12 })
        far_hazard()
        activate("me")
        local in_route = false
        stub(Bot, "hazard_cost", function()
            if in_route then
                return 0, 0
            end
            return 99, 0 -- every fan point kills
        end)
        local real_route = Bot.route_moves
        stub(Bot, "route_moves", function(...)
            in_route = true
            local ok, res = pcall(real_route, ...)
            in_route = false
            assert(ok, res)
            return res
        end)
        local got = Bot.sample_moves("me", Bot.move_goal("me"))
        assert.is_true(#got > 0)
        assert.is_true(got[1].routed)
        assert.is_falsy(got[1].lethal)
        Bot.TUNE_OFF.player1 = { route = true }
        got = Bot.sample_moves("me", Bot.move_goal("me"))
        assert.is_true(#got > 0, "the route key off: the lethal fan points, flagged, as before")
        assert.is_true(got[1].lethal)
    end)
end)

-- =========================================================================
describe("S100 R -- the common case costs nothing", function()
    it("an open board: the fan answers and the route is never asked", function()
        card_unit("me", "player1", { -10, 1, -12 })
        card_unit("foe", "player2", { 6, 1, -12 })
        activate("me")
        local n = spy_route()
        local got = Bot.sample_moves("me", Bot.move_goal("me"))
        assert.is_true(#got > 0)
        assert.are.equal(0, n.calls)
        assert.is_nil(got[1].routed)
    end)

    it("a unit already at its goal: no fan, no route", function()
        card_unit("me", "player1", { 0, 1, 0 })
        card_unit("foe", "player2", { 1.6, 1, 0 })
        activate("me")
        local n = spy_route()
        assert.are.same({}, Bot.sample_moves("me", Bot.move_goal("me")))
        assert.are.equal(0, n.calls)
    end)
end)

-- =========================================================================
describe("S100 R -- caps", function()
    -- S105 amendment: these pin the S100 FAN's call and budget arithmetic
    -- (10 calls of any kind, no node cap on a fan call, PATH_NODE_CAP's
    -- worst case reserved). The S105 fan (key "move_fan") counts searches
    -- and caps each one at the budget left; its bounds are pinned in
    -- spec/s105_dont_go_alone_spec.lua (E: the fan's budget).
    before_each(function()
        keep(Bot.TUNE, "MOVE_FAN")
        Bot.TUNE.MOVE_FAN = false
    end)

    it("a grant cap: every routed point is within the cap, by the grant's own opts", function()
        -- (At a 3" cap the fan's +90 point, (-10, -9), clears N: 5" is the
        -- largest round cap whose fan still keeps nothing here.)
        pocket()
        Bot.TUNE_OFF.player1 = { route = true }
        assert.are.same({}, Bot.sample_moves("me", Bot.move_goal("me"), { max_inches = 5 }), "fixture")
        Bot.TUNE_OFF = {}
        local got = Bot.sample_moves("me", Bot.move_goal("me"), { max_inches = 5 })
        assert.is_true(#got > 0)
        for _, m in ipairs(got) do
            assert.is_true(m.routed)
            local res = Movement.validate_move("me", m.destination, Movement.grant_move_opts("me", 5))
            assert.is_true(res.valid, tostring(res.reason))
            assert.is_true(res.path_inches <= 5.001)
        end
        -- the full leg is the cap's (5"), not SPD's 6" cut back by the door
        assert.is_true(Movement.validate_move("me", got[1].destination).path_inches > 4.9, "the leg uses the cap")
    end)

    it("a sealed box (no route at all): the default budget bounds the doomed searches", function()
        rock("W", -14, -14, -13, -6)
        rock("Ea", -7, -14, -6, -6)
        rock("S", -14, -15, -6, -14)
        rock("Nn", -14, -6, -6, -5)
        card_unit("me", "player1", { -10, 1, -10 })
        card_unit("foe", "player2", { 6, 1, -10 })
        activate("me")
        -- (the fan's own short moves inside the box are legal, so the route
        -- is asked directly)
        local stats = { calls = 0, expansions = 0 }
        Bot._last_sample = stats
        assert.are.same({}, Bot.route_moves("me", Bot.move_goal("me")))
        local e = stats.route_expansions
        assert.is_true(e <= Bot.TUNE.ROUTE_BUDGET + stats.route_searches, "spent " .. e)
        print(string.format("[s100 route] sealed box: %d searches, %d expansions", stats.route_searches, e))
    end)

    it("the route draws only on what the fan left of MOVE_EXPANSION_BUDGET", function()
        pocket()
        keep(Bot, "MOVE_EXPANSION_BUDGET")
        Bot.MOVE_EXPANSION_BUDGET = 650
        local real = Movement.validate_move
        local fan_calls = 0
        stub(Movement, "validate_move", function(uid, dest, opts)
            if not (opts and opts.node_cap) then
                -- a fan call (the fan passes no node cap) "searched" 640 nodes:
                -- 640 + PATH_NODE_CAP > 650, so it is the only fan call
                fan_calls = fan_calls + 1
                local res = real(uid, dest, opts)
                Movement._last_path_stats = { expansions = 640, cap_hit = false, passes = 1 }
                return res
            end
            return real(uid, dest, opts)
        end)
        local got = Bot.sample_moves("me", Bot.move_goal("me"))
        assert.are.equal(1, fan_calls, "fixture: one fan call")
        local s = Bot._last_sample
        assert.are.equal(640, s.expansions)
        assert.is_true(s.route_expansions <= 10 + s.route_searches, "route spent " .. s.route_expansions)
        assert.are.same({}, got, "10 expansions find no route out of the pocket")
    end)

    it("a hinted route's spend counts against the fan's budget that follows it", function()
        card_unit("me", "player1", { -10, 1, -12 })
        card_unit("foe", "player2", { 6, 1, -12 })
        activate("me")
        Bot._route_hint.me =
            { units = State.units, goal = Bot._route_goal_key(Bot.move_goal("me")), round = State.round }
        stub(Bot, "route_moves", function()
            Bot._last_sample.route_expansions = 400 -- a doomed search
            return {}
        end)
        Bot.sample_moves("me", Bot.move_goal("me"))
        assert.are.equal(0, Bot._last_sample.calls, "400 + PATH_NODE_CAP > MOVE_EXPANSION_BUDGET: no fan call")
    end)

    ---Counts every engine call one sample_moves call makes: validate_move
    ---(fan points and route legs) and the route's own searches.
    local function count_calls()
        local n = { validate = 0, search = 0 }
        local real_v, real_f = Movement.validate_move, Movement.find_move_path
        stub(Movement, "validate_move", function(...)
            n.validate = n.validate + 1
            return real_v(...)
        end)
        stub(Movement, "find_move_path", function(uid, dest, opts)
            if opts and opts.grid_inches == Bot.TUNE.ROUTE_GRID then
                n.search = n.search + 1
            end
            return real_f(uid, dest, opts)
        end)
        return n
    end

    -- (the default 6, then 4: a cap that is not a multiple of a search's 3
    -- legs bites INSIDE a search, not only between two)
    for _, leg_cap in ipairs({ 6, 4 }) do
        it("explicit call caps (" .. leg_cap .. " legs): every engine call is counted, the totals bounded", function()
            -- an open board where every leg is refused (the fan too): the
            -- route would otherwise try all 8 ring points x 3 legs
            card_unit("me", "player1", { -10, 1, -12 })
            card_unit("foe", "player2", { 6, 1, -12 })
            activate("me")
            Bot.TUNE.ROUTE_LEG_CALLS = leg_cap
            local n = count_calls()
            local inner = Movement.validate_move
            stub(Movement, "validate_move", function(uid, dest, opts)
                inner(uid, dest, opts)
                return { valid = false, reason = "spec: refused" }
            end)
            assert.are.same({}, Bot.sample_moves("me", Bot.move_goal("me")))
            local s = Bot._last_sample
            assert.are.equal(Bot.MOVE_SAMPLE_CALLS, s.calls)
            assert.are.equal(leg_cap, s.route_legs, "the leg cap bites")
            assert.are.equal(2, s.route_searches, "two searches' legs spend the cap; no search after it")
            assert.are.equal(s.calls + s.route_legs, n.validate, "every validate_move is counted")
            assert.are.equal(s.route_searches, n.search, "every route search is counted")
            assert.is_true(
                n.validate + n.search <= Bot.MOVE_SAMPLE_CALLS + Bot.TUNE.ROUTE_SEARCH_CALLS + Bot.TUNE.ROUTE_LEG_CALLS
            )
        end)
    end

    it("the search cap bites when no ring point has a route", function()
        card_unit("me", "player1", { -10, 1, -12 })
        card_unit("foe", "player2", { 6, 1, -12 })
        activate("me")
        Bot.TUNE.ROUTE_SEARCH_CALLS = 3
        local stats = { calls = 0, expansions = 0 }
        Bot._last_sample = stats
        local n = count_calls()
        local inner = Movement.find_move_path
        stub(Movement, "find_move_path", function(uid, dest, opts)
            inner(uid, dest, opts)
            return nil, "spec: no route"
        end)
        assert.are.same({}, Bot.route_moves("me", Bot.move_goal("me")))
        assert.are.equal(3, stats.route_searches)
        assert.are.equal(3, n.search)
        assert.are.equal(0, stats.route_legs)
    end)

    it("the node cap bounds every route search; the budget bounds their sum", function()
        pocket()
        Bot.TUNE.ROUTE_NODE_CAP = 15
        Bot.TUNE.ROUTE_BUDGET = 40
        local per, total = {}, 0
        local real = Movement.find_move_path
        stub(Movement, "find_move_path", function(uid, dest, opts)
            local r1, r2 = real(uid, dest, opts)
            if opts and opts.grid_inches == Bot.TUNE.ROUTE_GRID then
                local e = Movement._last_path_stats.expansions
                table.insert(per, { cap = opts.node_cap, e = e })
                total = total + e
            end
            return r1, r2
        end)
        local got = Bot.sample_moves("me", Bot.move_goal("me"))
        assert.is_true(#per > 0, "fixture: the route searched")
        for _, s in ipairs(per) do
            assert.is_true(s.cap <= 15)
            assert.is_true(s.e <= s.cap + 1, "expansions " .. s.e .. " over the cap " .. s.cap)
        end
        assert.is_true(total <= 40 + #per, "total " .. total)
        assert.is_true(Bot._last_sample.route_expansions <= 40 + #per + 3)
        assert.are.same({}, got, "a capped search finds no route out of the pocket")
    end)
end)
