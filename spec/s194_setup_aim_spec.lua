-- S194: setup play follow-ups (docs/TODO.md "Setup play follow-ups").
--
--   A. The terrain / husk target and the corner the bot finally takes used
--      two measures: the target was argmax SetupEval.corner_value, fixed at
--      the first placement turn; the bid and the pick read
--      Bot.setup_pick_values (the chooser's tempo, husks claimable at once).
--      In the 200-game ship-bar run (shipbar3_20261206) the bot won the bid
--      in 167 games and then took its target in 6; in 158 a side corner.
--      Now the target IS the pick's argmax, re-chosen at each of the bot's
--      placement turns (each sees a new board), and a husk spot is scored
--      in the pick's own measure, so the corner the bot would pick after its
--      husk is still its target.
--   B. The 1" reach lattice read corridors a base fits through but no
--      lattice cell centre does as blocked (judged boards P8b647-02 / 11 /
--      16: walks of 6-10" read 17-19"). Now a cell whose centre is not a
--      legal waypoint probes sub-cell offsets, as the path search's own
--      fallback does (docs/decisions.md "Path search falls back to sub-cell
--      probing").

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
require("setup_eval")
require("bot")

local JUDGED = dofile("spec/fixtures/s193_judged_boards.lua")
local PRISTINE_EVENTS = Events.snapshot()
local objs, saved_flags

local function mock(guid, pos)
    local o = { type = "Generic", resting = true, destroyed = false, locked = true }
    o.pos = { x = pos[1], y = pos[2], z = pos[3] }
    o.getGUID = function()
        return guid
    end
    o.getName = function()
        return "Husk"
    end
    o.getPosition = function()
        return { x = o.pos.x, y = o.pos.y, z = o.pos.z }
    end
    o.getRotation = function()
        return { x = 0, y = 0, z = 0 }
    end
    o.setPosition = function(p)
        o.pos = { x = p.x or p[1], y = p.y or p[2], z = p.z or p[3] }
    end
    o.setPositionSmooth = o.setPosition
    o.setRotation = function() end
    o.setLock = function(b)
        o.locked = b
    end
    o.isDestroyed = function()
        return o.destroyed
    end
    o.isSmoothMoving = function()
        return false
    end
    o.getBoundsNormalized = function()
        return { size = { x = 0.8, y = 0.5, z = 0.8 }, center = o.getPosition() }
    end
    o.getScale = function()
        return { x = 1, y = 1, z = 1 }
    end
    o.hasTag = function()
        return false
    end
    objs[guid] = o
    return o
end

local function husk_turn()
    State.bot_players = { player2 = true }
    Bot.set_level("player2", "hard")
    State.current_phase = "setup"
    Placement.reset()
    Placement.set_terrain_count(1)
    Placement.start()
    State.placement._activated = true
    State.placement.stage = "husks"
    State.placement.turn = 2
    State.husks = {}
    State.husk_tray = {
        HA = { position = { x = -20, y = 1, z = 0 }, rotation_y = 0 },
        HB = { position = { x = -20, y = 1, z = 2 }, rotation_y = 0 },
    }
    mock("HA", { -20, 1, 0 })
    mock("HB", { -20, 1, 2 })
end

local function husk(id, x, z)
    State.husks[id] = { guid = "g_" .. id, position = { x, 1.05, z }, active = true }
end

local function first_point(list)
    for _, a in ipairs(list) do
        if a.point then
            return a.point
        end
    end
    return nil
end

local function argmax(vals)
    local best = 1
    for c = 2, #vals do
        if vals[c] > vals[best] + 1e-9 then
            best = c
        end
    end
    return best
end

local function register_tall(guid, poly)
    Terrain.register_terrain({
        guid = guid,
        card_name = "Starcast Halls",
        position = { 0, 1, 0 },
        footprint = Geometry.make_footprint({ poly }, { 0, 0 }, 0),
        regions = { { kind = "tall", polygon = poly } },
        skills = {},
    })
end

local function judged_board(id, opts)
    local b = assert(JUDGED[id], "no judged board " .. id)
    for i, t in ipairs(b.terrain) do
        Terrain.register_terrain({
            guid = "judged_" .. i,
            card_name = t.name,
            position = { t.x, 1, t.z },
            footprint = Geometry.make_footprint(t.polygons, { t.x, t.z }, 0),
            regions = t.regions,
            skills = {},
        })
    end
    if not (opts and opts.no_husks) then
        for _, h in ipairs(b.husks) do
            husk(h.id, h.x, h.z)
        end
    end
    SetupEval.clear_cache()
    return b
end

before_each(function()
    _tts_mock.snapshot()
    State.init()
    Events.restore(PRISTINE_EVENTS)
    Terrain.reset()
    State.terrain_pieces = {}
    State.husks = {}
    State.units = {}
    SetupEval.clear_cache()
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    Bot._carrying = nil
    Bot._placement_plan = nil
    Bot._setup_target = nil
    Bot._husk_memo = nil
    Bot._setup_job = nil
    Bot._watch = nil
    Bot._cooldown = 0
    saved_flags = Bot.seat_flags
    Bot.seat_flags = nil
    objs = {}
    _G.getObjectFromGUID = function(g) -- luacheck: ignore 122
        local o = objs[g]
        if o and o.destroyed then
            return nil
        end
        return o
    end
    _G.printToAll = function() end -- luacheck: ignore 122
end)

after_each(function()
    Bot.seat_flags = saved_flags
    Bot.set_level("player2", nil)
    Bot._setup_target = nil
    Bot._husk_memo = nil
    State.bot_players = {}
    State.pending_decision = nil
    SetupEval.SUBCELL = true
    SetupEval.clear_cache()
    _tts_mock.restore()
end)

-- =========================================================================
describe("S194 A -- the target is the corner the bot would pick", function()
    it("is the pick's argmax, re-chosen at each placement turn (the first kept for the probe)", function()
        husk_turn()
        Bot.answers(Bot.next_item())
        local rec = Bot._setup_target
        assert.is_table(rec)
        local t0 = rec.player2
        assert.are.equal(argmax(Bot.setup_pick_values()), t0, "on the empty board too")
        -- the opponent's husk by corner 1 (claimable at once): the pick moves
        husk("A", 9, 12)
        SetupEval.clear_cache()
        local want = argmax(Bot.setup_pick_values())
        assert.are.equal(1, want, "fixture: corner 1 is the pick now")
        assert.is_false(Bot._setup_target_known("player2"), "a new board: the target is chosen again")
        Bot.answers(Bot.next_item())
        assert.are.equal(want, Bot._setup_target.player2)
        assert.are.equal(t0, Bot._setup_target.first.player2, "the first turn's target is kept for the probe")
        assert.are.equal(2, Bot._setup_target.turns.player2)
        -- the same board: the same target, no new turn
        Bot.answers(Bot.next_item())
        assert.are.equal(2, Bot._setup_target.turns.player2)
    end)

    -- Whole husk sequences: the opponent's husks (fixed spots), the bot's
    -- answered in turn. After the bot's LAST husk the pick must be the
    -- target it chose at that turn.
    local SEQS = {
        { name = "open board, the opponent by corners 1 then 4", board = nil, opp = { { 9, 12 }, { -9, -12 } } },
        { name = "open board, the opponent by corner 3 then the centre", board = nil, opp = { { 12, -9 }, { 0, 0 } } },
        {
            name = "P8b647-04's terrain, the opponent by corners 4 then 2",
            board = "P8b647-04",
            opp = { { -9, -7 }, { -5, 11 } },
        },
        {
            name = "P8b647-16's terrain, the opponent by corners 2 then 3",
            board = "P8b647-16",
            opp = { { -7, 13 }, { 9, -12 } },
        },
        {
            name = "P8b647-13's terrain, the opponent by corners 1 then 4",
            board = "P8b647-13",
            opp = { { 9, 12 }, { -6, -10 } },
        },
    }
    for _, seq in ipairs(SEQS) do
        it("after its last husk the pick is still the target: " .. seq.name, function()
            husk_turn()
            if seq.board then
                judged_board(seq.board, { no_husks = true })
            end
            local p = nil
            for i, o in ipairs(seq.opp) do
                husk("opp" .. i, o[1], o[2])
                SetupEval.clear_cache()
                p = first_point(Bot.answers(Bot.next_item()))
                assert.is_truthy(p, "a husk point")
                husk("mine" .. i, p.x, p.z)
                SetupEval.clear_cache()
            end
            local T = Bot._setup_target.player2
            SetupEval.clear_cache()
            local best, edge, vals = Bot.setup_edge()
            -- the pick is T, or the corners are level: T within the margin
            -- of the best (S194 K: on P8b647-04's sequence all four lie in
            -- 0.2 of each other)
            if best ~= T and vals[best] - vals[T] < Bot.SETUP_HUSK_PICK_MARGIN then
                best = T
            end
            assert.are.equal(
                T,
                best,
                "the bot's husk at "
                    .. p.x
                    .. ","
                    .. p.z
                    .. " left the pick on "
                    .. best
                    .. " not "
                    .. T
                    .. " ("
                    .. table.concat(
                        (function()
                            local s = {}
                            for c = 1, 4 do
                                s[c] = string.format("%.2f", vals[c])
                            end
                            return s
                        end)(),
                        " "
                    )
                    .. ")"
            )
            -- the loss case: the opponent wins the bid and takes T; the lean
            -- the bot itself adds stays small (one husk's worth at most)
            assert.is_true(edge >= -1e-6, "T leads its opposite: " .. edge)
        end)
    end

    it("the first husk on an empty board leans toward the target by at most the tolerance", function()
        husk_turn()
        local p = first_point(Bot.answers(Bot.next_item()))
        husk("mine", p.x, p.z)
        SetupEval.clear_cache()
        local _, edge = Bot.setup_edge()
        -- edge = P[T] - P[opp T] = twice the lean (Bot._husk_rank_point)
        assert.is_true(edge / 2 <= Bot.SETUP_HUSK_LEAN_TOL + 1.5, "lean " .. edge / 2)
    end)

    it("the husk memo is keyed by the pick measure's weights", function()
        husk_turn()
        local k0 = Bot._husk_memo_key(1, 2)
        for _, name in ipairs({ "SETUP_PICK_TEMPO", "SETUP_PICK_CLAIM_W", "SETUP_HUSK_PICK_MARGIN" }) do
            local saved = Bot[name]
            Bot[name] = saved + 1
            local k1 = Bot._husk_memo_key(1, 2)
            Bot[name] = saved
            assert.are_not.equal(k0, k1, name)
        end
    end)
end)

-- =========================================================================
-- B: the dossiers measured each walk on a 0.5" grid for a 1.2" base. The 1"
-- lattice reads a little long everywhere (its cells sit up to half an inch
-- off the shortest line), but a corridor it misses reads 7-13" long.
local WALK_SLACK = 3

describe("S194 B -- corridors a base fits through but no lattice centre does", function()
    for _, id in ipairs({ "P8b647-02", "P8b647-11", "P8b647-16" }) do
        it(id .. ": every husk's walk from every corner is within the slack of the dossier's", function()
            local b = judged_board(id)
            local by_id = {}
            for _, h in ipairs(b.husks) do
                by_id[h.id] = h
            end
            for _, row in ipairs(SetupEval.husk_race()) do
                local walk = by_id[row.id].walk
                for c = 1, 4 do
                    local w, d = walk[c], row.dist[c]
                    if w then
                        assert.is_number(d, id .. " " .. row.id .. " from " .. c)
                        assert.is_true(
                            d <= w + WALK_SLACK,
                            id .. " " .. row.id .. " from " .. c .. ": " .. d .. " against the dossier's " .. w
                        )
                    end
                end
            end
        end)
    end

    -- A wall across the whole board (z in [-1, 1]) with one gap from x =
    -- -0.9 to 1.9: 2.8" wide, so a large base (2.4") fits with its centre in
    -- x [0.3, 0.7] -- no lattice column. Corner 4 (south-west) walks to a
    -- husk north of the wall only through it.
    local function wall(gap_lo, gap_hi)
        register_tall("wall_w", { { -16, -1 }, { gap_lo, -1 }, { gap_lo, 1 }, { -16, 1 } })
        register_tall("wall_e", { { gap_hi, -1 }, { 16, -1 }, { 16, 1 }, { gap_hi, 1 } })
        husk("N", 0, 8)
        SetupEval.clear_cache()
    end

    it("a corridor a large base fits through reads open", function()
        wall(-0.9, 1.9)
        SetupEval.SUBCELL = false
        local plain = SetupEval.husk_race()
        assert.is_nil(plain[1].dist[4], "fixture: the lattice alone reads the wall sealed")
        SetupEval.SUBCELL = true
        SetupEval.clear_cache()
        local rows = SetupEval.husk_race()
        local d = rows[1].dist[4]
        assert.is_number(d, "corner 4 reaches the husk through the gap")
        -- the straight walk from corner 4's zone edge through the gap
        local zone = Config.DEPLOYMENT_ZONE_RADIUS - SetupEval.LARGE_BASE
        local via = math.sqrt((0.5 + 15) ^ 2 + (0 + 15) ^ 2) - zone + 8 - SetupEval.LARGE_BASE - 0.4
        assert.is_true(d >= via - 1.5 and d <= via + 3, "about the walk through the gap: " .. d .. " ~ " .. via)
        -- and corner 1 (north) is unaffected
        assert.are.equal(plain[1].dist[1], rows[1].dist[1])
    end)

    it("a gap narrower than the base stays shut", function()
        wall(-0.6, 1.6) -- 2.2" < 2.4"
        local rows = SetupEval.husk_race()
        assert.is_nil(rows[1].dist[4])
        assert.is_number(rows[1].dist[1])
        -- a small base (1.2") fits
        local small = SetupEval.husk_race({ radius = SetupEval.SMALL_BASE })
        assert.is_number(small[1].dist[4])
    end)

    it("every sub-cell node is a legal waypoint and every sub-cell edge a legal sampled sweep", function()
        wall(-0.9, 1.9)
        local job = SetupEval.job({ { 4, SetupEval.LARGE_BASE } })
        SetupEval.job_step(job, math.huge)
        local grid = job.entry.legal[string.format("%.3f", SetupEval.LARGE_BASE)]
        local _, waypoint_ok = Movement._find_path_predicates(SetupEval.LARGE_BASE, nil, {})
        local nodes = 0
        for idx, q in pairs(grid.sub) do
            nodes = nodes + 1
            assert.is_false(grid.legal[idx], "only cells whose centre is not legal")
            assert.is_true(waypoint_ok({ q[1], 0, q[2] }))
        end
        assert.is_true(nodes > 0, "fixture: sub-cell nodes exist")
        local seg_ok = Movement._find_path_predicates(SetupEval.LARGE_BASE, nil, {})
        local function pos(i)
            local q = grid.sub[i]
            if q then
                return { q[1], 0, q[2] }
            end
            local i0 = i - 1
            return { -15 + (i0 % grid.nx), 0, -15 + math.floor(i0 / grid.nx) }
        end
        local n = 0
        for i, e in pairs(grid.subedges) do
            for k = 1, #e, 2 do
                local a, b = pos(i), pos(e[k])
                assert.is_true(seg_ok(a, b), "the engine's own segment predicate agrees")
                assert.is_true(math.abs(e[k + 1] - math.sqrt((a[1] - b[1]) ^ 2 + (a[3] - b[3]) ^ 2)) < 1e-9)
                n = n + 1
            end
        end
        assert.is_true(n > 0, "fixture: sub-cell edges exist")
    end)

    it("the exit room still counts lattice cells only", function()
        -- an open board: every corner's exit room as before the sub-cells
        SetupEval.SUBCELL = false
        local before = SetupEval.lines(1).exit_room
        SetupEval.SUBCELL = true
        SetupEval.clear_cache()
        assert.are.equal(before, SetupEval.lines(1).exit_room)
    end)

    it("a patched hypothetical grid equals the grid from scratch, sub-cells included", function()
        wall(-0.9, 1.9)
        local base = SetupEval.job({ { 4, SetupEval.LARGE_BASE } })
        SetupEval.job_step(base, math.huge)
        local k = string.format("%.3f", SetupEval.LARGE_BASE)
        for _, at in ipairs({ { 0.5, 4 }, { -6, -5 }, { 9, 9 } }) do
            local function enter(fn)
                local orig = State.terrain_pieces
                local tmp = {}
                for i, e in ipairs(orig) do
                    tmp[i] = e
                end
                State.terrain_pieces = tmp
                local ok, a = pcall(function()
                    local x, z = at[1], at[2]
                    local poly = { { x - 1, z - 0.5 }, { x + 1, z - 0.5 }, { x + 1, z + 0.5 }, { x - 1, z + 0.5 } }
                    register_tall(SetupEval.HYP_GUID, poly)
                    return fn()
                end)
                State.terrain_pieces = orig
                assert(ok, a)
                return a
            end
            local want = { { 4, SetupEval.LARGE_BASE } }
            local patched = SetupEval.job(want, { enter = enter, base_legal = base.entry.legal })
            SetupEval.job_step(patched, math.huge)
            SetupEval.clear_cache()
            local full = SetupEval.job(want, { enter = enter })
            SetupEval.job_step(full, math.huge)
            local a, b = patched.entry.legal[k], full.entry.legal[k]
            for i = 1, a.nx * a.nz do
                assert.are.equal(b.legal[i], a.legal[i], "cell " .. i)
                assert.are.same(b.sub[i], a.sub[i], "sub-cell of " .. i)
                assert.are.same(b.subedges[i], a.subedges[i], "sub-cell edges of " .. i)
            end
            assert.are.same(full.entry.fields["4|" .. k].dist, patched.entry.fields["4|" .. k].dist)
            SetupEval.clear_cache()
            base = SetupEval.job({ { 4, SetupEval.LARGE_BASE } })
            SetupEval.job_step(base, math.huge)
        end
    end)

    it("a job sliced small builds exactly the synchronous fields, sub-cells included", function()
        judged_board("P8b647-16")
        local want = { { 3, SetupEval.LARGE_BASE }, { 2, SetupEval.LARGE_BASE } }
        local sync = {}
        for i, w in ipairs(want) do
            sync[i] = SetupEval.reach_field(w[1], w[2])
        end
        SetupEval.clear_cache()
        local job = SetupEval.job(want)
        local n = 0
        while true do
            local done, spent = SetupEval.job_step(job, 30)
            assert.is_true(spent > 0 and spent <= 30, "a step in its budget: " .. spent)
            n = n + 1
            if done then
                break
            end
            assert.is_true(n < 100000)
        end
        for i, w in ipairs(want) do
            assert.are.same(sync[i].dist, SetupEval.reach_field(w[1], w[2]).dist)
        end
    end)

    it("costs at most 30% more than the lattice alone on a judged board", function()
        local function cost(sub)
            SetupEval.SUBCELL = sub
            SetupEval.clear_cache()
            local s = SetupEval.stats
            local c0, p0, g0 = s.cells, s.pops, s.segs
            local job = SetupEval.job(Bot._setup_want_all())
            SetupEval.job_step(job, math.huge)
            local C = SetupEval.COST
            return (s.cells - c0) * C.cell + (s.pops - p0) * C.pop + (s.segs - g0) * C.seg, job.spent
        end
        for _, id in ipairs({ "P8b647-02", "P8b647-16", "P8b647-01" }) do
            Terrain.reset()
            State.terrain_pieces = {}
            State.husks = {}
            judged_board(id)
            local plain, plain_spent = cost(false)
            local sub, sub_spent = cost(true)
            print(
                string.format(
                    "[s194 B] %s: work %.0f -> %.0f units (job %.0f -> %.0f)",
                    id,
                    plain,
                    sub,
                    plain_spent,
                    sub_spent
                )
            )
            assert.is_true(sub_spent <= 1.3 * plain_spent, id .. ": " .. plain_spent .. " -> " .. sub_spent)
        end
    end)
end)

-- =========================================================================
-- S194 J: the judge round on run shipbar_aim_200 failed the corner pick on
-- eight boards (spec/fixtures/s194_aim_boards.lua, from the dossiers): the
-- bot took a corner whose husk it read as near through a gap a 1.2" base
-- cannot use. Two causes: a sub-cell edge sampled a radius apart squeezed
-- past wall bulges the engine's own segment predicate refuses, and a husk
-- was "touched" by an unchecked straight 1.5-pitch move from a sub-cell node
-- on the far side of a wall (P5b9b7-13, husk C at (14, 2) from corner 1:
-- 7.2" against the dossier's 21.8").
local AIM = dofile("spec/fixtures/s194_aim_boards.lua")

local function aim_board(id)
    local b = assert(AIM[id], "no judged board " .. id)
    for i, t in ipairs(b.terrain) do
        Terrain.register_terrain({
            guid = "aim_" .. i,
            card_name = t.name,
            position = { 0, 1, 0 },
            footprint = Geometry.make_footprint(t.polygons, { 0, 0 }, 0),
            regions = t.regions,
            skills = {},
        })
    end
    for _, h in ipairs(b.husks) do
        husk(h.id, h.x, h.z)
    end
    SetupEval.clear_cache()
    return b
end

describe("S194 J -- no husk reads near through a gap the base cannot use", function()
    it("P5b9b7-13 (run game 6): the husk in the pocket at (14, 2) is far from corner 1", function()
        aim_board("P5b9b7-13")
        local row = nil
        for _, r in ipairs(SetupEval.husk_race()) do
            if r.id == "C" then
                row = r
            end
        end
        assert.is_number(row.dist[1])
        assert.is_true(row.dist[1] >= 21.8 - 2, "the dossier walks 21.8: " .. row.dist[1])
        assert.is_true(row.dist[3] <= 9.9 + WALK_SLACK, "and corner 3 still reaches it: " .. row.dist[3])
    end)

    local ids = {}
    for id in pairs(AIM) do
        ids[#ids + 1] = id
    end
    table.sort(ids)
    for _, id in ipairs(ids) do
        it(id .. ": every walk is never 2 in shorter than the dossier's, nor 3 in longer", function()
            local b = aim_board(id)
            local by_id = {}
            for _, h in ipairs(b.husks) do
                by_id[h.id] = h
            end
            for _, row in ipairs(SetupEval.husk_race()) do
                local walk = by_id[row.id].walk
                for c = 1, 4 do
                    local w, d = walk[c], row.dist[c]
                    local tag = id
                        .. " "
                        .. row.id
                        .. " from "
                        .. c
                        .. ": "
                        .. tostring(d)
                        .. " against "
                        .. tostring(w)
                    if w == nil then
                        assert.is_nil(d, tag)
                    else
                        assert.is_number(d, tag)
                        assert.is_true(d >= w - 2 and d <= w + WALK_SLACK, tag)
                    end
                end
            end
        end)
    end

    -- (a base 0.01" smaller: the engine's band test counts a tangent region edge as blocking and its waypoint test
    -- does not -- P5b9b7-07's short region edge at exactly 1.2" from x = 13.5 -- a difference of no width)
    it("every sub-cell edge on these boards is a move the engine's segment predicate accepts", function()
        for _, id in ipairs(ids) do
            Terrain.reset()
            State.terrain_pieces = {}
            State.husks = {}
            aim_board(id)
            local job = SetupEval.job({ { 1, SetupEval.LARGE_BASE } })
            SetupEval.job_step(job, math.huge)
            local grid = job.entry.legal[string.format("%.3f", SetupEval.LARGE_BASE)]
            local seg_ok = Movement._find_path_predicates(SetupEval.LARGE_BASE - 0.01, nil, {})
            local function pos(i)
                local q = grid.sub[i]
                if q then
                    return { q[1], 0, q[2] }
                end
                local i0 = i - 1
                return { -15 + (i0 % grid.nx), 0, -15 + math.floor(i0 / grid.nx) }
            end
            for i, e in pairs(grid.subedges) do
                for k = 1, #e, 2 do
                    local a, b = pos(i), pos(e[k])
                    assert.is_true(seg_ok(a, b), id .. ": " .. a[1] .. "," .. a[3] .. " -> " .. b[1] .. "," .. b[3])
                end
            end
        end
    end)
end)

-- =========================================================================
-- S194 K: the second judge round (run shipbar_aim2_200) failed five boards
-- on the new side (spec/fixtures/s194_aim2_boards.lua, from the dossiers).
--   17: picked corner 1 (A 0.2" + C 15.2") over corner 4 (B 0.2" + D 6.9"):
--       a husk 6.9" out counted no more than one 15" out -- the claim term's
--       radius was 10". SETUP_PICK_CLAIM_R 10 -> 12 (inside the S193 fit's
--       plateau, 10-12).
--   11: corner 1 clearly best (0.2" + 5.9"), bid the cheapest card holding
--       4s: the same radius moves its edge from 12 to 15.
--   08: both own husks 3.9" from corner 4, a prize for whoever won the bid.
--   20: a husk wedged where no corner walks to it (wasted): a spot no corner
--       reaches now scores SETUP_HUSK_DEAD_PEN below any other.
--   01 (terrain: Boosting pieces on the right half) is a judgment call.
local AIM2 = dofile("spec/fixtures/s194_aim2_boards.lua")

local function aim2_board(id, opts)
    local b = assert(AIM2[id], "no judged board " .. id)
    for i, t in ipairs(b.terrain) do
        Terrain.register_terrain({
            guid = "aim2_" .. i,
            card_name = t.name,
            position = { 0, 1, 0 },
            footprint = Geometry.make_footprint(t.polygons, { 0, 0 }, 0),
            regions = t.regions,
            skills = {},
        })
    end
    if not (opts and opts.no_husks) then
        for _, h in ipairs(b.husks) do
            husk(h.id, h.x, h.z)
        end
    end
    SetupEval.clear_cache()
    return b
end

---Play board `id`'s husks in their order, the bot (player2, `colour`'s
---husks) answering its own turns; returns the bot's points by husk id.
local function aim2_husks(id, colour)
    husk_turn()
    local b = aim2_board(id, { no_husks = true })
    local mine = {}
    for _, h in ipairs(b.husks) do
        if h.placed_by == colour then
            local p = first_point(Bot.answers(Bot.next_item()))
            assert.is_truthy(p, "a husk point")
            husk(h.id, p.x, p.z)
            mine[h.id] = p
        else
            husk(h.id, h.x, h.z)
        end
        SetupEval.clear_cache()
    end
    return mine, b
end

describe("S194 K -- the second judge round", function()
    it("Pd68d0-17: the corner of husks at 0.2 and 6.9 in, not of 0.2 and 15.2 in", function()
        Bot.set_level("player2", "hard")
        aim2_board("Pd68d0-17")
        local z = Bot.decision_answers({ type = "deployment_zone_choice", player_key = "player2", context = {} })
        assert.are.equal(4, z[1].value)
    end)

    it("Pd68d0-11: a corner of husks at 0.2 and 5.9 in is worth more than the cheapest card", function()
        Bot.set_level("player2", "hard")
        aim2_board("Pd68d0-11")
        State.players.player2.hand = {
            "Twin Flames",
            "Akhenzan Shieldmage",
            "Spellbound Bahig'udjin",
            "Demanifest",
            "Conclave Scholar",
            "Amblis Transposition",
        }
        State.players.player1.hand = { "a", "b", "c", "d", "e", "f", "g" }
        local name = Bot.decision_answers({ type = "setup_bid", player_key = "player2", context = {} })[1].value
        assert.is_true(Config.printed_echo_cost(CARD_DB[name]) > 2, "more than the cheapest: " .. name)
    end)

    it("Pd68d0-08: never both own husks within 6 in of one corner", function()
        local mine = aim2_husks("Pd68d0-08", "Red")
        local near = { 0, 0, 0, 0 }
        for _, row in ipairs(SetupEval.husk_race()) do
            if mine[row.id] then
                for c = 1, 4 do
                    if row.dist[c] and row.dist[c] <= 6 then
                        near[c] = near[c] + 1
                    end
                end
            end
        end
        for c = 1, 4 do
            assert.is_true(near[c] <= 1, "corner " .. c .. " has both: " .. table.concat(near, " "))
        end
    end)

    it("Pd68d0-20: every own husk is reached from some corner", function()
        local mine = aim2_husks("Pd68d0-20", "Red")
        local n = 0
        for _, row in ipairs(SetupEval.husk_race()) do
            if mine[row.id] then
                n = n + 1
                assert.is_true(next(row.dist) ~= nil, row.id .. " at " .. mine[row.id].x .. "," .. mine[row.id].z)
            end
        end
        assert.are.equal(2, n)
    end)
end)
