-- S192 Stage B1: setup play for the player-facing "Normal" bot (code level key
-- `hard`), behind the switch Bot.setup_v2 (default on for `hard`, off for every
-- other key; Bot.seat_flags[seat].setup_v2 overrides it for a `hard` seat).
--
--   S. the switch: default per key, the seat_flags override.
--   O. v2 off: the hard key places and bids exactly as before.
--   T. the target corner: argmax SetupEval.corner_value, chosen once per game.
--   P. terrain: the purpose search raises the target's board value; a
--      Hazardous piece goes toward the opposite corner; State is untouched.
--   H. husks: S193 -- balance both diagonal pairings (spec/s193_setup_balance_spec.lua);
--      the mirror rule is off.
--   B. the bid: S193 -- sized by expected value past SETUP_BID_G0; the corner
--      by Bot.setup_pick_values (spec/s193_setup_balance_spec.lua has the rules).
--
-- Boards use REAL terrain (scripts/bot_match/terrain_fixture.lua, as
-- spec/s192_setup_eval_spec.lua does): the board pieces through
-- Terrain.register_terrain, the bot's tray pieces as mock objects whose probe
-- returns the captured footprint and whose texture names the CARD_DB variant.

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

local FIX = dofile("scripts/bot_match/terrain_fixture.lua")
local PRISTINE_EVENTS = Events.snapshot()

local objs, probes, real_probe, saved_flags
local n_pieces = 0

local function footprint(rec, x, z, yaw)
    local polys = {}
    for _, poly in ipairs(rec.polygons) do
        local pp = {}
        for _, v in ipairs(poly) do
            pp[#pp + 1] = { v[1], v[2] }
        end
        polys[#polys + 1] = pp
    end
    local base = Geometry.make_footprint(polys, { 0, 0 }, rec.probe_rotation_y or 0)
    return Geometry.transform_footprint(base, { x, z }, yaw)
end

---A board piece (already placed): shipped piece `idx` of `seeker`'s box.
local function board_piece(seeker, idx, x, z, yaw)
    local rec = assert(FIX[seeker][idx], "no fixture piece")
    n_pieces = n_pieces + 1
    Terrain.register_terrain({
        guid = "terr_" .. n_pieces,
        card_name = rec.card_name,
        texture_url = rec.image,
        position = { x, 1, z },
        rotation_y = yaw or 0,
        footprint = footprint(rec, x, z, yaw or 0),
        skills = {},
    })
end

---A mock TTS object (the s85 fixture's shape) carrying a fixture record.
local function mock(guid, pos, rec)
    local o = { type = "Generic", resting = true, destroyed = false, locked = true }
    o.pos = { x = pos[1], y = pos[2], z = pos[3] }
    o.getGUID = function()
        return guid
    end
    o.getName = function()
        return rec and rec.card_name or "Husk"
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
        local b = rec and rec.bounds or { 0.8, 0.8 }
        return { size = { x = b[1], y = 0.5, z = b[2] }, center = o.getPosition() }
    end
    o.getScale = function()
        return { x = 1, y = 1, z = 1 }
    end
    o.hasTag = function()
        return false
    end
    o.getCustomObject = function()
        return { image = rec and rec.image or nil }
    end
    objs[guid] = o
    return o
end

---The bot's (Blue's) terrain turn with `tray` ({ guid, seeker, idx }...) in
---its tray, reached the way s85 reaches it.
local function terrain_turn(tray, level)
    State.bot_players = { player2 = true }
    Bot.set_level("player2", level or "hard")
    State.current_phase = "setup"
    Placement.reset()
    Placement.set_terrain_count(4)
    local red = FIX.morrida[5]
    State.terrain_trays.player1 = {
        terrain_1 = {
            guid = "RED",
            tray_pos = { -8, 1.1, -19 },
            size = "piece_1",
            size_area = 1,
            index = 1,
            card_name = red.card_name,
        },
    }
    mock("RED", { -8, 1.1, -19 }, red)
    State.terrain_trays.player2 = {}
    for i, t in ipairs(tray) do
        local rec = assert(FIX[t.seeker][t.idx])
        local tp = { 4 * i, 1.1, 19 }
        State.terrain_trays.player2["terrain_" .. i] = {
            guid = t.guid,
            tray_pos = tp,
            size = "piece_" .. i,
            size_area = rec.bounds[1] * rec.bounds[2],
            index = i,
            card_name = rec.card_name,
        }
        mock(t.guid, tp, rec)
        probes[t.guid] = footprint(rec, tp[1], tp[3], 0)
    end
    Placement.start()
    State.placement._activated = true
    State.placement.turn = 2
end

local function husk_turn(level)
    State.bot_players = { player2 = true }
    Bot.set_level("player2", level or "hard")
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
    State.husks[id] = { position = { x, 1.05, z }, active = true }
end

---Run the driver's terrain search to its end, then the turn's answers.
local function terrain_answers()
    local item = Bot.next_item()
    assert.is_truthy(item, "fixture: the bot's terrain turn")
    assert.are_not.equal("husks", item.stage)
    local n = 0
    while Bot._terrain_search_pending(item) do
        n = n + 1
        assert.is_true(n < 2000, "the search ends")
    end
    return Bot.answers(item)
end

local function first_point(list)
    for _, a in ipairs(list) do
        if a.point then
            return a.point
        end
    end
    return nil
end

local function points(list)
    local out = {}
    for _, a in ipairs(list) do
        if a.point then
            out[#out + 1] = a.point.x .. "," .. a.point.z .. "," .. tostring(a.point.yaw)
        end
    end
    return out
end

local function labels(list)
    local out = {}
    for _, a in ipairs(list) do
        out[#out + 1] = a.label
    end
    return out
end

local function d2(x, z, c)
    local cc = Config.DEPLOYMENT_CORNERS[c]
    return math.sqrt((x - cc[1]) ^ 2 + (z - cc[3]) ^ 2)
end

local function set_target(pk, c)
    -- S194: a target holds for the board it was chosen on (Bot.setup_target)
    Bot._setup_target = { epoch = State._game_epoch, [pk] = c, at = { [pk] = Bot._setup_board_key() } }
end

before_each(function()
    _tts_mock.snapshot()
    State.init()
    Events.restore(PRISTINE_EVENTS)
    Terrain.reset()
    State.terrain_pieces = {}
    State.husks = {}
    State.units = {}
    n_pieces = 0
    SetupEval.clear_cache()
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    Bot._carrying = nil
    Bot._placement_plan = nil
    Bot._terrain_search = nil
    Bot._search_driver = nil
    Bot._setup_target = nil
    Bot._watch = nil
    Bot._cooldown = 0
    saved_flags = Bot.seat_flags
    Bot.seat_flags = nil
    objs, probes = {}, {}
    real_probe = Geometry.probe_footprint
    Geometry.probe_footprint = function(g)
        return probes[g]
    end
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
    Geometry.probe_footprint = real_probe
    Bot.seat_flags = saved_flags
    Bot.set_level("player2", nil)
    Bot._setup_target = nil
    State.bot_players = {}
    State.pending_decision = nil
    SetupEval.clear_cache()
    _tts_mock.restore()
end)

-- =========================================================================
describe("S192 B1 S -- the switch", function()
    it("defaults on for the hard key only", function()
        Bot.set_level("player2", "hard")
        assert.is_true(Bot.setup_v2("player2"))
        Bot.set_level("player2", "easy")
        assert.is_false(Bot.setup_v2("player2"))
        Bot.set_level("player2", nil) -- the `normal` key
        assert.are.equal("normal", Bot.level("player2"))
        assert.is_false(Bot.setup_v2("player2"))
    end)

    it("Bot.seat_flags overrides it for a hard seat, by seat key or by index", function()
        Bot.set_level("player2", "hard")
        Bot.seat_flags = { player2 = { setup_v2 = false } }
        assert.is_false(Bot.setup_v2("player2"))
        Bot.seat_flags = { [2] = { setup_v2 = 0 } }
        assert.is_false(Bot.setup_v2("player2"))
        Bot.seat_flags = { [2] = { setup_v2 = true } }
        assert.is_true(Bot.setup_v2("player2"))
        Bot.seat_flags = { player1 = { setup_v2 = false } } -- another seat's flag
        assert.is_true(Bot.setup_v2("player2"))
        -- a flag never turns it on for another key
        Bot.set_level("player2", "easy")
        Bot.seat_flags = { player2 = { setup_v2 = true } }
        assert.is_false(Bot.setup_v2("player2"))
    end)
end)

-- =========================================================================
describe("S192 B1 O -- v2 off is today's setup play", function()
    local TRAY = { { guid = "BIG", seeker = "polinore", idx = 1 }, { guid = "SMALL", seeker = "polinore", idx = 5 } }

    it("terrain: the hard seat with v2 off answers as the untouched normal key", function()
        board_piece("londriel", 2, -6, 6, 0)
        terrain_turn(TRAY, "normal")
        local want = points(terrain_answers())
        assert.is_true(#want > 0, "fixture: legal points")
        Bot._terrain_search = nil
        terrain_turn(TRAY, "hard")
        Bot.seat_flags = { player2 = { setup_v2 = false } }
        assert.are.same(want, points(terrain_answers()))
        assert.is_nil(Bot._setup_target, "no target chosen with v2 off")
    end)

    it("husks: the hard seat with v2 off answers as the normal key (mirror included)", function()
        husk_turn("normal")
        State.husks.u = { guid = "g_u", position = { 5, 1.05, 9 }, active = true } -- unpaired
        local want = points(Bot.answers(Bot.next_item()))
        assert.is_true(#want > 0)
        husk_turn("hard")
        State.husks.u = { guid = "g_u", position = { 5, 1.05, 9 }, active = true }
        Bot.seat_flags = { player2 = { setup_v2 = false } }
        assert.are.same(want, points(Bot.answers(Bot.next_item())))
    end)

    it("bid and corner: v2 off keeps the S89 net-husk rule and corner_order", function()
        Bot.set_level("player2", "hard")
        Bot.seat_flags = { player2 = { setup_v2 = false } }
        State.players.player2.hand = { "Unmake", "Twin Flames" }
        husk("h", -10, -10) -- net 1 < BID_MIN_NET
        local d = { type = "setup_bid", player_key = "player2", context = {} }
        assert.are.equal("bid Twin Flames", labels(Bot.decision_answers(d))[1])
        local z = Bot.decision_answers({ type = "deployment_zone_choice", player_key = "player2", context = {} })
        assert.are.equal(Bot.corner_order()[1], z[1].value)
        local c = Bot.decision_answers({ type = "setup_bid_choice", player_key = "player2", context = {} })
        assert.are.equal("deployment_zone", c[1].value)
    end)
end)

-- =========================================================================
describe("S192 B1 T -- the target corner", function()
    it("is the pick's argmax, chosen at each placement turn on the board as it stands", function()
        -- corner 1 boxed in for a large base: corner 4 is best (s192 board 3)
        board_piece("londriel", 4, 7, 11.0, 90)
        board_piece("morrida", 4, 7, 6.8, 90)
        board_piece("polinore", 4, 11.0, 7, 0)
        terrain_turn({ { guid = "BIG", seeker = "polinore", idx = 5 } })
        assert.is_nil(Bot._setup_target)
        assert.are.equal(1, Bot.planned_corner("player2"), "fixture: today's corner differs")
        terrain_answers()
        assert.is_table(Bot._setup_target)
        assert.are.equal(4, Bot._setup_target.player2)
        assert.are.equal(4, Bot.setup_target("player2"))
        -- the board unchanged: the same target, not chosen again
        assert.are.equal(1, Bot._setup_target.turns.player2)
        -- the board changes (S194; it stayed before): corner 4 boxed now, so
        -- its opposite 1 is the pick; the first turn's target is kept apart
        Terrain.reset()
        State.terrain_pieces = {}
        board_piece("londriel", 4, -7, -11.0, 90)
        board_piece("morrida", 4, -7, -6.8, 90)
        board_piece("polinore", 4, -11.0, -7, 0)
        SetupEval.clear_cache()
        assert.are.equal(1, Bot.setup_target("player2"))
        assert.are.equal(4, Bot._setup_target.first.player2)
        assert.are.equal(2, Bot._setup_target.turns.player2)
        -- a new game chooses again
        State.init()
        State.terrain_pieces = {}
        Terrain.reset()
        board_piece("londriel", 4, -7, -11.0, 90)
        board_piece("morrida", 4, -7, -6.8, 90)
        board_piece("polinore", 4, -11.0, -7, 0)
        assert.are.equal(1, Bot.setup_target("player2"))
    end)
end)

-- =========================================================================
describe("S192 B1 P -- terrain with purpose", function()
    it("the chosen point raises the target's board value over today's choice", function()
        board_piece("griza", 2, 8, -2, 0)
        terrain_turn({ { guid = "BIG", seeker = "polinore", idx = 1 } })
        set_target("player2", 1)
        local today = Bot.terrain_points("BIG", 1)[1]
        local t0 = os.clock()
        local mine = first_point(terrain_answers())
        local ms = (os.clock() - t0) * 1000
        print(string.format("[s192 B1] one v2 terrain decision: %.1f ms (plain Lua)", ms))
        assert.is_truthy(today)
        assert.is_truthy(mine)
        local fp = probes.BIG
        local info = Bot._setup_piece_info("BIG")
        local function value_at(p)
            local ok, v = Bot.setup_with_piece(fp, info, p.x, p.z, p.yaw, function()
                return Bot.setup_board_value(1)
            end)
            assert.is_true(ok, tostring(v))
            return v
        end
        local v_today, v_mine = value_at(today), value_at(mine)
        print(
            string.format(
                "[s192 B1] today %s,%s yaw %s -> %.2f; v2 %s,%s yaw %s -> %.2f",
                today.x,
                today.z,
                today.yaw,
                v_today,
                mine.x,
                mine.z,
                mine.yaw,
                v_mine
            )
        )
        assert.is_true(v_mine > v_today, "v2 raises value(T) - value(opp)")
    end)

    it("a Hazardous piece goes toward the opposite corner's side", function()
        terrain_turn({ { guid = "NOX", seeker = "liena", idx = 5 } })
        assert.is_true(Bot._setup_piece_info("NOX").hazardous, "fixture: Noxious Fleshgardens is Hazardous")
        set_target("player2", 1)
        local p = first_point(terrain_answers())
        assert.is_truthy(p)
        assert.is_true(d2(p.x, p.z, 4) < d2(p.x, p.z, 1), "nearer corner 4 than corner 1: " .. p.x .. "," .. p.z)
        -- and the mirror target sends it the other way
        Bot._terrain_search = nil
        set_target("player2", 4)
        local q = first_point(terrain_answers())
        assert.is_true(d2(q.x, q.z, 1) < d2(q.x, q.z, 4), "nearer corner 1 than corner 4: " .. q.x .. "," .. q.z)
    end)

    it("leaves State exactly as it was (no leak from the hypothetical piece)", function()
        board_piece("griza", 2, 8, -2, 0)
        husk("h0", -3, 9) -- a husk down too, so the full corner_value runs
        terrain_turn({ { guid = "BIG", seeker = "polinore", idx = 1 } })
        set_target("player2", 1)
        local list = State.terrain_pieces
        local entries = {}
        for i, e in ipairs(list) do
            entries[i] = e
        end
        local sig = SetupEval.board_signature()
        local husks = State.husks
        local n_regions = #list[1].regions
        local ev = Events.snapshot()
        terrain_answers()
        assert.are.equal(list, State.terrain_pieces, "the same list")
        assert.are.equal(#entries, #State.terrain_pieces)
        for i, e in ipairs(entries) do
            assert.are.equal(e, State.terrain_pieces[i])
        end
        assert.are.equal(n_regions, #list[1].regions)
        assert.are.equal(husks, State.husks)
        assert.are.equal(sig, SetupEval.board_signature())
        assert.are.same(ev, Events.snapshot())
        assert.is_true(Bot._last_terrain_search.purpose_evals > 0, "the purpose search ran")
        -- a fault inside the hypothetical scope restores it too
        local ok = Bot.setup_with_piece(probes.BIG, Bot._setup_piece_info("BIG"), 0, 0, 0, function()
            error("boom")
        end)
        assert.is_false(ok)
        assert.are.equal(list, State.terrain_pieces)
        assert.are.equal(#entries, #State.terrain_pieces)
    end)
end)

-- =========================================================================
describe("S192 B1 H -- husks for the target", function()
    -- S193: v2 answers an unpaired husk on the pairing it unbalanced (the
    -- judges' rule, spec/s193_setup_balance_spec.lua); the S100 mirror list
    -- itself is never consulted.
    it("answer the unpaired husk on its pairing; the mirror rule is off", function()
        husk_turn("hard")
        State.husks.u = { guid = "g_u", position = { 5, 1.05, 9 }, active = true } -- leans 1-4 to corner 1
        set_target("player2", 2)
        local real = Bot.husk_mirror_points
        local asked = 0
        finally(function()
            Bot.husk_mirror_points = real
        end)
        Bot.husk_mirror_points = function(...)
            asked = asked + 1
            return real(...)
        end
        local t0 = os.clock()
        local list = Bot.answers(Bot.next_item())
        print(string.format("[s192 B1] one v2 husk decision: %.1f ms (plain Lua)", (os.clock() - t0) * 1000))
        assert.are.equal(0, asked, "the mirror list is not consulted")
        local p = first_point(list)
        assert.is_truthy(p)
        for _, a in ipairs(list) do
            assert.is_true(Placement.validate_husk_placement({ a.point.x, 1.05, a.point.z }))
        end
        husk("probe", p.x, p.z)
        SetupEval.clear_cache()
        for _, r in ipairs(SetupEval.husk_race()) do
            if r.id == "probe" then
                assert.is_true(r.race[4] > 0, "corner 4 reaches it first: " .. p.x .. "," .. p.z)
            end
        end
    end)
end)

-- =========================================================================
describe("S192 B1 B -- the bid and the corner", function()
    it("bids the cheapest card on even corners; past SETUP_BID_G0 the bid is sized", function()
        Bot.set_level("player2", "hard")
        State.players.player2.hand = { "Unmake", "Twin Flames" }
        local d = { type = "setup_bid", player_key = "player2", context = {} }
        husk("h", 0, 0) -- a centre husk: every corner even
        assert.are.equal("bid Twin Flames", labels(Bot.decision_answers(d))[1], "edge 0")
        husk("h2", -10, -10)
        local best, edge = Bot.setup_edge()
        assert.are.equal(4, best)
        local saved = Bot.SETUP_BID_G0
        finally(function()
            Bot.SETUP_BID_G0 = saved
        end)
        Bot.SETUP_BID_G0 = edge / 2 + 0.01
        assert.are.equal("bid Twin Flames", labels(Bot.decision_answers(d))[1], "worth nothing past G0")
        Bot.SETUP_BID_G0 = saved
        assert.is_true(edge / 2 > saved, "fixture: one husk by corner 4 is worth a card")
        assert.are.equal("bid Unmake", labels(Bot.decision_answers(d))[1])
    end)

    it("without SetupEval the S89 net-husk bid rule stands", function()
        Bot.set_level("player2", "hard")
        State.players.player2.hand = { "Unmake", "Twin Flames" }
        husk("h", -10, -10) -- v2 sizes it up (Bot.setup_bid_pick); S89 net 1 < BID_MIN_NET
        local d = { type = "setup_bid", player_key = "player2", context = {} }
        assert.are.equal("bid Unmake", labels(Bot.decision_answers(d))[1], "fixture: v2 bids high")
        local se = SetupEval
        finally(function()
            _G.SetupEval = se -- luacheck: ignore 122
        end)
        _G.SetupEval = nil -- luacheck: ignore 122
        assert.are.equal("bid Twin Flames", labels(Bot.decision_answers(d))[1])
        husk("h2", -12, -6) -- net 2
        assert.are.equal("bid Unmake", labels(Bot.decision_answers(d))[1])
    end)

    it("walks the corners by corner_value, and takes the corner unless they are even", function()
        Bot.set_level("player2", "hard")
        -- the s192 wall board: corner 4 best; corner_rows sees no husk in reach
        board_piece("londriel", 4, 6, 6, 45)
        board_piece("morrida", 4, 3.2, 8.8, 45)
        board_piece("polinore", 4, 8.8, 3.2, 45)
        husk("h1", 0, 0)
        assert.are.equal(1, Bot.corner_order()[1], "fixture: today's order starts at 1")
        local z = Bot.decision_answers({ type = "deployment_zone_choice", player_key = "player2", context = {} })
        assert.are.equal(4, z[1].value)
        local c = Bot.decision_answers({ type = "setup_bid_choice", player_key = "player2", context = {} })
        assert.are.equal("deployment_zone", c[1].value)
        -- an even board: first turn instead
        Terrain.reset()
        State.terrain_pieces = {}
        SetupEval.clear_cache()
        c = Bot.decision_answers({ type = "setup_bid_choice", player_key = "player2", context = {} })
        assert.are.equal("initiative", c[1].value)
    end)
end)

-- =========================================================================
-- S192 fix round: the setup v2 work is spread over frames (R1, R2), the
-- hypothetical scope heals itself (R3), the husk fallback (R4), a fault
-- mid-purpose (R5), the husk memo.
-- =========================================================================

---Count, per slice, the work a slice did by the primitives it CALLED (an
---account independent of the bot's own unit charges), in units of about one
---lattice waypoint_ok in plain Lua (~2 us; measured with os.clock over many
---calls, S192 fix round): a validate_terrain_placement ~0.023 ms = 10 (the
---calibration of Bot.SETUP_OPS_PER_CALL), a waypoint_ok 1, a segment test
---15, a Dijkstra pop 0.8, a seed 0.1, a board signature 8, a scope entry
---(list copy and registration) 30, a husk race COMPUTED 10 + 40 a husk, a
---corner's lines computed 55, a snapshot computed 70 and a board value 70
----- each past the reads and the board signatures inside it, which are
---counted apart (a memo hit is its signature; a race of four husks measured
---185 units in all, five signatures of them) -- a husk rank point 13, a
---Bot._husk_point_ok 10, the husk lattice 330.
local function meter()
    local W = {
        v = 10,
        cell = 1,
        seg = 15,
        pop = 0.8,
        seed = 0.1,
        sig = 8,
        enter = 30,
        races = 10,
        race_husk = 40,
        lines = 55,
        value = 70,
        snaps = 70,
        rank = 13,
        check = 10,
        ctx = 330,
    }
    local M = { n = {} }
    local saved = {}
    local function wrap(tbl, name, key)
        local f = tbl[name]
        saved[#saved + 1] = { tbl, name, f }
        tbl[name] = function(...)
            M.n[key] = (M.n[key] or 0) + 1
            return f(...)
        end
    end
    wrap(Placement, "validate_terrain_placement", "v")
    wrap(SetupEval, "board_signature", "sig")
    wrap(Bot, "setup_with_piece", "enter")
    wrap(Bot, "setup_board_value", "value")
    wrap(Bot, "_husk_rank_point", "rank")
    wrap(Bot, "_husk_point_ok", "check")
    wrap(Bot, "_husk_rank_ctx", "ctx")
    local fpp = Movement._find_path_predicates
    saved[#saved + 1] = { Movement, "_find_path_predicates", fpp }
    Movement._find_path_predicates = function(...)
        local seg_ok, waypoint_ok = fpp(...)
        return function(a, b)
            M.n.seg = (M.n.seg or 0) + 1
            return seg_ok(a, b)
        end, function(p)
            M.n.cell = (M.n.cell or 0) + 1
            return waypoint_ok(p)
        end
    end
    local S = SetupEval.stats
    function M.start()
        M.n = {}
        M.p0, M.s0 = S.pops, S.seeds
        M.r0, M.l0, M.n0 = S.races, S.lines, S.snaps
    end
    function M.units()
        local n = M.n
        local nh = 0
        for _ in pairs(State.husks or {}) do
            nh = nh + 1
        end
        local u = (S.pops - M.p0) * W.pop + (S.seeds - M.s0) * W.seed
        u = u + (S.races - M.r0) * (W.races + nh * W.race_husk)
        u = u + (S.lines - M.l0) * W.lines + (S.snaps - M.n0) * W.snaps
        for k, c in pairs(n) do
            u = u + c * (W[k] or 0)
        end
        return u
    end
    function M.restore()
        for i = #saved, 1, -1 do
            local s = saved[i]
            s[1][s[2]] = s[3]
        end
    end
    return M
end

---Drive `step()` (one frame's slice; true when done) to its end under the
---meter: the most units any slice did, and the slice count.
local function frames(M, step)
    local worst, n = 0, 0
    while true do
        M.start()
        local done = step()
        n = n + 1
        local u = M.units()
        if u > worst then
            worst = u
        end
        if done then
            return worst, n
        end
        assert.is_true(n < 20000, "the search ends")
    end
end

describe("S192 fix round R1 / R2 -- no frame does more than the frame budget", function()
    local BUDGET -- units a frame may do: TERRAIN_FRAME_BUDGET validator calls
    before_each(function()
        BUDGET = Bot.TERRAIN_FRAME_BUDGET * Bot.SETUP_OPS_PER_CALL
    end)

    it("terrain: every frame of the search and its purpose stage, target unknown, a husk down", function()
        board_piece("griza", 2, 8, -2, 0)
        board_piece("londriel", 2, -6, 6, 0)
        husk("h0", -3, 9)
        terrain_turn({ { guid = "BIG", seeker = "polinore", idx = 1 } })
        local want = Bot.terrain_points("BIG", Bot.TERRAIN_KEEP, "player2")
        Bot._setup_target = nil
        SetupEval.clear_cache()
        local st = Bot.terrain_search_begin("BIG", Bot.TERRAIN_KEEP)
        Bot._setup_search_purpose(st, "player2")
        local M = meter()
        local ok, worst, n = pcall(frames, M, function()
            if Bot.terrain_search_prepare(st) then
                return false
            end
            return Bot.terrain_search_step(st, Bot.TERRAIN_FRAME_BUDGET, Bot.TERRAIN_SLICE_MS)
        end)
        M.restore()
        assert.is_true(ok, tostring(worst))
        print(string.format("[s192 fix] terrain: %d frames, worst %.0f units (bar %d)", n, worst, BUDGET))
        assert.is_true(worst <= BUDGET, "worst frame " .. worst .. " units")
        assert.is_true(st.purpose.finished)
        assert.is_true(st.purpose.evals > 3, "the purpose stage ran")
        -- the same points as the synchronous search
        assert.are.equal(#want, #st.out)
        for i, p in ipairs(want) do
            assert.are.same({ p.x, p.z, p.yaw }, { st.out[i].x, st.out[i].z, st.out[i].yaw })
        end
    end)

    it("husks: every frame of the ranking, target unknown; the memo answers the re-ask", function()
        husk_turn("hard")
        board_piece("griza", 2, 8, -2, 0)
        State.husks.u = { guid = "g_u", position = { 5, 1.05, 9 }, active = true }
        local want = Bot.setup_husk_points("player2", Bot.HUSK_KEEP)
        Bot._setup_target, Bot._husk_memo = nil, nil
        SetupEval.clear_cache()
        local hs = Bot.husk_search_new("player2", Bot.HUSK_KEEP)
        local M = meter()
        local ok, worst, n = pcall(frames, M, function()
            return Bot._setup_job_step(hs, Bot.TERRAIN_FRAME_BUDGET, Bot.TERRAIN_SLICE_MS)
        end)
        M.restore()
        assert.is_true(ok, tostring(worst))
        print(string.format("[s192 fix] husks: %d frames, worst %.0f units (bar %d)", n, worst, BUDGET))
        assert.is_true(worst <= BUDGET, "worst frame " .. worst .. " units")
        assert.are.same(want, hs.out)
        -- the re-ask (a refused carry): no ranking at all
        local M2 = meter()
        local again, ranked = Bot.setup_husk_points("player2", Bot.HUSK_KEEP)
        local n2 = M2.n
        M2.restore()
        assert.are.same(want, again)
        assert.is_true(ranked)
        assert.is_nil(n2.rank, "no point ranked again")
        assert.is_nil(n2.check, "no point checked again")
    end)

    it("the bid's warm-up: every frame, four husks down", function()
        Bot.set_level("player2", "hard")
        board_piece("londriel", 4, 6, 6, 45)
        husk("a", 0, 0)
        husk("b", -10, 3)
        husk("c", 9, -4)
        husk("d", 3, 11)
        local want = { Bot.setup_edge() }
        SetupEval.clear_cache()
        local ws = Bot.setup_warm_new("player2", false)
        local M = meter()
        local ok, worst, n = pcall(frames, M, function()
            return Bot._setup_job_step(ws, Bot.TERRAIN_FRAME_BUDGET, Bot.TERRAIN_SLICE_MS)
        end)
        M.restore()
        assert.is_true(ok, tostring(worst))
        print(string.format("[s192 fix] warm-up: %d frames, worst %.0f units (bar %d)", n, worst, BUDGET))
        assert.is_true(worst <= BUDGET, "worst frame " .. worst .. " units")
        -- the decision now reads the cache: no field, no reach built
        local M2 = meter()
        local got = { Bot.setup_edge() }
        local n2 = M2.n
        M2.restore()
        assert.are.same(want, got)
        assert.is_nil(n2.cell, "no legality cell")
        assert.is_nil(n2.race, "the snapshot memo")
    end)

    -- S192: a remote (agent) seat's setup prompt reads AgentView.setup_base (~24-32 ms of plain Lua cold, ~1 s in
    -- MoonSharp); in TTS it is warmed a frame at a time before the prompt is built (Bot._remote_setup_pending).
    describe("the remote seat's INFO base", function()
        local saved_remote, saved_here
        before_each(function()
            require("agent_view")
            saved_remote, saved_here = State.is_remote, Bot.remote_setup_warm_here
            State.is_remote = function(pk)
                return pk == "player2"
            end
            Bot.remote_setup_warm_here = function()
                return true
            end
            Bot._setup_job = nil
            Bot.set_level("player2", "hard")
            board_piece("londriel", 4, 6, 6, 45)
            husk("a", 0, 0)
            husk("b", -10, 3)
            husk("c", 9, -4)
            husk("d", 3, 11)
        end)
        after_each(function()
            State.is_remote, Bot.remote_setup_warm_here = saved_remote, saved_here
            Bot._setup_job = nil
        end)

        it("every frame within the budget, and the measure then reads the cache", function()
            SetupEval.clear_cache()
            local ws = Bot.setup_remote_warm_new("player2")
            local M = meter()
            local ok, worst, n = pcall(frames, M, function()
                return Bot._setup_job_step(ws, Bot.TERRAIN_FRAME_BUDGET, Bot.TERRAIN_SLICE_MS)
            end)
            M.restore()
            assert.is_true(ok, tostring(worst))
            print(string.format("[s192] remote warm-up: %d frames, worst %.0f units (bar %d)", n, worst, BUDGET))
            assert.is_true(n > 1, "more than one frame")
            assert.is_true(worst <= BUDGET, "worst frame " .. worst .. " units")
            -- the measure AgentView.setup_base makes builds nothing now: no legality cell, no race, no lines
            local S = SetupEval.stats
            local r0, l0 = S.races, S.lines
            local M2 = meter()
            local warm = AgentView.setup_measure(true)
            local n2 = M2.n
            M2.restore()
            assert.is_nil(n2.cell, "no legality cell")
            assert.are.equal(r0, S.races, "no husk race built")
            assert.are.equal(l0, S.lines, "no lines built")
            -- and it is the cold measure
            SetupEval.clear_cache()
            assert.are.same(AgentView.setup_measure(true), warm)
        end)

        it(
            "the remote seat's tick waits ('searching') on a setup bid until it is built; elsewhere it never waits",
            function()
                local item =
                    { kind = "decision", pk = "player2", decision = { type = "setup_bid", player_key = "player2" } }
                SetupEval.clear_cache()
                local n = 0
                while Bot._remote_setup_pending(item) do
                    n = n + 1
                    assert.is_true(n < 1000)
                end
                assert.is_true(n > 0, "it took more than one tick")
                assert.is_false(Bot._remote_setup_pending(item), "done: no second warm-up on the same board")
                local S = SetupEval.stats
                local r0 = S.races
                local M = meter()
                assert.is_table(AgentView.setup_base())
                local n2 = M.n
                M.restore()
                assert.is_nil(n2.cell, "the prompt's read is served from the cache")
                assert.are.equal(r0, S.races)
                -- the tick's remote step answers "searching" while it is pending
                Bot._remote_reset()
                local real = Bot._remote_setup_pending
                Bot._remote_setup_pending = function()
                    return true
                end
                local okr, res = pcall(Bot._remote_step, item, "k")
                Bot._remote_setup_pending = real
                assert.is_true(okr, tostring(res))
                assert.are.equal("searching", res)
                -- not a setup prompt, or not in TTS: never pending
                SetupEval.clear_cache()
                Bot._setup_job = nil
                local act = { kind = "decision", pk = "player2", decision = { type = "action_choose_action" } }
                assert.is_false(Bot._remote_setup_pending(act))
                Bot.remote_setup_warm_here = function()
                    return false
                end
                assert.is_false(Bot._remote_setup_pending(item))
            end
        )
    end)

    it("the tick waits ('searching') on a husk turn until the ranking is built", function()
        husk_turn("hard")
        set_target("player2", 2)
        local item = Bot.next_item()
        local n = 0
        while Bot._setup_job_pending(item) do
            n = n + 1
            assert.is_true(n < 1000)
        end
        assert.is_true(n > 0, "it took more than one tick")
        local M = meter()
        local list = Bot.answers(item)
        local n2 = M.n
        M.restore()
        assert.is_truthy(first_point(list))
        assert.is_nil(n2.rank, "the answers read the memo")
    end)
end)

describe("S192 fix round R3 -- the hypothetical scope heals itself", function()
    it("a scope abandoned mid-way (no restore ran) is undone at the next tick", function()
        board_piece("griza", 2, 8, -2, 0)
        terrain_turn({ { guid = "BIG", seeker = "polinore", idx = 1 } })
        local list = State.terrain_pieces
        local n = #list
        -- a coroutine that yields inside the scope and is never resumed: the
        -- restore after the pcall never runs (what a CLR exception does live)
        local co = coroutine.create(function()
            Bot.setup_with_piece(probes.BIG, Bot._setup_piece_info("BIG"), 0, 0, 0, function()
                coroutine.yield()
            end)
        end)
        assert.is_true(coroutine.resume(co))
        assert.are_not.equal(list, State.terrain_pieces, "fixture: the copy is live")
        assert.are.equal(SetupEval.HYP_GUID, State.terrain_pieces[#State.terrain_pieces].guid)
        Bot.tick()
        assert.are.equal(list, State.terrain_pieces)
        assert.are.equal(n, #State.terrain_pieces)
        for _, e in ipairs(State.terrain_pieces) do
            assert.are_not.equal(SetupEval.HYP_GUID, e.guid)
        end
        assert.is_nil(Bot._hyp_scope)
    end)

    it("and at the next scope's entry", function()
        board_piece("griza", 2, 8, -2, 0)
        terrain_turn({ { guid = "BIG", seeker = "polinore", idx = 1 } })
        local list = State.terrain_pieces
        local co = coroutine.create(function()
            Bot.setup_with_piece(probes.BIG, Bot._setup_piece_info("BIG"), 0, 0, 0, function()
                coroutine.yield()
            end)
        end)
        coroutine.resume(co)
        local seen
        Bot.setup_with_piece(probes.BIG, Bot._setup_piece_info("BIG"), 0, -10, 0, function()
            seen = #State.terrain_pieces
        end)
        assert.are.equal(#list + 1, seen, "one hypothetical piece, not two")
        assert.are.equal(list, State.terrain_pieces)
    end)
end)

describe("S192 fix round R4 -- the husk fallback", function()
    it("a ranking that cannot run falls back to points nearest the TARGET corner", function()
        husk_turn("hard")
        set_target("player2", 2) -- planned_corner is 1 for Blue
        assert.are.equal(1, Bot.planned_corner("player2"), "fixture")
        local real = Bot.husk_search_step
        finally(function()
            Bot.husk_search_step = real
        end)
        Bot.husk_search_step = function()
            error("boom")
        end
        local p = first_point(Bot.answers(Bot.next_item()))
        assert.is_truthy(p)
        assert.is_true(d2(p.x, p.z, 2) < d2(p.x, p.z, 1), "nearer corner 2: " .. p.x .. "," .. p.z)
    end)

    it("a ranking that ran and found no legal point does not walk the lattice again", function()
        husk_turn("hard")
        set_target("player2", 2)
        local real_ok, real_hp = Bot._husk_point_ok, Bot.husk_points
        local checks, walks = 0, 0
        finally(function()
            Bot._husk_point_ok, Bot.husk_points = real_ok, real_hp
        end)
        Bot._husk_point_ok = function()
            checks = checks + 1
            return false
        end
        Bot.husk_points = function(...)
            walks = walks + 1
            return real_hp(...)
        end
        local list = Bot.answers(Bot.next_item())
        assert.is_nil(first_point(list))
        assert.are.equal(0, walks, "no second walk")
        local bb = Config.BATTLEFIELD_BOUNDS
        local lattice = (math.floor(bb.max_x) - math.ceil(bb.min_x) + 1)
            * (math.floor(bb.max_z) - math.ceil(bb.min_z) + 1)
        assert.is_true(checks < lattice, "each ranked point checked once: " .. checks)
    end)
end)

describe("S192 fix round R5 -- a fault mid-purpose in the frame driver", function()
    it("ends with the ranked keep and the fault counted", function()
        board_piece("griza", 2, 8, -2, 0)
        terrain_turn({ { guid = "BIG", seeker = "polinore", idx = 1 } })
        set_target("player2", 1)
        local queue = {}
        local saved_frames = Wait.frames
        local real_reads = Bot._setup_value_reads
        finally(function()
            Wait.frames = saved_frames -- luacheck: ignore 122
            Bot._setup_value_reads = real_reads
        end)
        Wait.frames = function(f) -- luacheck: ignore 122
            table.insert(queue, f)
        end
        local calls = 0
        Bot._setup_value_reads = function(T)
            calls = calls + 1
            if calls == 4 then
                error("boom") -- outside every pcall of the purpose step
            end
            return real_reads(T)
        end
        local item = Bot.next_item()
        assert.is_true(Bot._terrain_search_pending(item), "the frame driver runs it")
        local n = 0
        while #queue > 0 do
            local f = table.remove(queue, 1)
            f()
            n = n + 1
            assert.is_true(n < 20000)
        end
        local st = Bot._terrain_search
        assert.is_true(st.done)
        assert.is_true(calls >= 4, "fixture: the fault was raised")
        assert.is_true(st.purpose.finished, "the purpose stage finished")
        assert.are.equal(1, st.purpose.faults)
        assert.are.equal(Bot.TERRAIN_KEEP, #st.out, "the keep, not SETUP_EVAL_K points")
        assert.are.equal(1, Bot._last_setup_purpose.faults)
        -- best first: the judged points lead
        assert.is_number(st.out[1].purpose)
    end)
end)
