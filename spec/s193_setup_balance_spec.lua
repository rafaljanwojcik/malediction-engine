-- S193: setup play v2 for the "Normal" bot (code key `hard`), redesigned after
-- the blind judges (40 judgments, 20 boards) failed the owner's ship bar (b).
-- The judges' recurring criticisms and the rule that answers each:
--
--   H. husks: both own husks went by the target corner before the seat knew its
--      corner, making it "a two-husk prize for whoever wins the bid". Now a
--      husk spot is valued by its effect on BOTH diagonal pairings (either seat
--      may get either corner of a pairing): the worst pairing's imbalance is
--      minimised, with a lean toward the target only up to
--      Bot.SETUP_HUSK_LEAN_TOL. The judged shapes are the fixtures
--      (P4c8c6-03 / 09 Red, 04 / 15 Red, 07 / 13 Blue), on an open board.
--   B. the bid: too low on a clear prize, too high on even corners. Now sized
--      by expected value against a public prior of the opposing bid.
--   C. the corner pick: by the full husk picture (Bot.setup_pick_values: the
--      capped race, a near-claim term, a lighter hold weight).
--
-- Easy, the `normal` key, remote seats and setup_v2 = false are untouched
-- (spec/s192_bot_setup_play_spec.lua "O").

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

local function set_target(pk, c)
    -- S194: a target holds for the board it was chosen on (Bot.setup_target)
    Bot._setup_target = { epoch = State._game_epoch, [pk] = c, at = { [pk] = Bot._setup_board_key() } }
end

local function first_point(list)
    for _, a in ipairs(list) do
        if a.point then
            return a.point
        end
    end
    return nil
end

---The capped path race of each pairing once the bot's husk is at `p`,
---measured by SetupEval (not by the ranking under test): { [1] = toward
---corner 1 over 4, [2] = toward corner 2 over 3 }, and the new husk's row.
local function pairings_with(p)
    if p then
        husk("probe", p.x, p.z)
    end
    SetupEval.clear_cache()
    local cap = SetupEval.W.race_cap
    local out = { 0, 0 }
    local mine = nil
    for _, r in ipairs(SetupEval.husk_race()) do
        out[1] = out[1] + math.max(-cap, math.min(cap, r.race[1]))
        out[2] = out[2] + math.max(-cap, math.min(cap, r.race[2]))
        if r.id == "probe" then
            mine = r
        end
    end
    State.husks.probe = nil
    SetupEval.clear_cache()
    return out, mine
end

local function bot_husk_point()
    local list = Bot.answers(Bot.next_item())
    local p = first_point(list)
    assert.is_truthy(p, "a husk point")
    for _, a in ipairs(list) do
        assert.is_true(Placement.validate_husk_placement({ a.point.x, 1.05, a.point.z }))
    end
    return p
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
    SetupEval.clear_cache()
    _tts_mock.restore()
end)

-- =========================================================================
describe("S193 H -- husks balance both diagonal pairings", function()
    local tol
    before_each(function()
        -- the lean tolerance, plus one lattice step's slack (a 1" lattice
        -- moves a race by up to ~1.4")
        tol = Bot.SETUP_HUSK_LEAN_TOL + 1.5
        -- the tolerance itself stays under half a husk's capped race
        assert.is_true(Bot.SETUP_HUSK_LEAN_TOL <= SetupEval.W.race_cap / 2)
    end)

    it("answers the opponent's corner husk on the pairing it unbalanced (P4c8c6-03 / 09 Red)", function()
        -- Blue's A by corner 1; the bot (target 3) places its first husk. v2
        -- before S193 put it by corner 3 (B at 6,-11 / 6,-13).
        husk_turn()
        husk("A", 9, 12)
        set_target("player2", 3)
        local before = pairings_with(nil)
        assert.is_true(before[1] > 6, "fixture: A leans the 1-4 pairing to corner 1")
        local p = bot_husk_point()
        local after, row = pairings_with(p)
        -- A is claimable at once from corner 1: a husk merely a little nearer
        -- corner 4 (the old answer, 9,-12 by corner 3: 4.2" nearer 4) leaves
        -- the pairing a prize for corner 1; the answer is a husk by corner 4
        assert.is_true(
            row.race[4] >= SetupEval.W.race_cap - 2,
            "clearly nearer corner 4 than corner 1: " .. p.x .. "," .. p.z .. " " .. row.race[4]
        )
        assert.is_true(math.abs(after[1]) < math.abs(before[1]), "the 1-4 imbalance shrinks")
        assert.is_true(math.abs(after[2]) <= tol + 1e-6, "no new prize on 2-3: " .. after[2])
    end)

    it("never stacks both own husks by the target (P4c8c6-04 / 15 Red)", function()
        -- Blue's A and C by corners 1 and 4; the bot's own B by corner 3; its
        -- second husk. v2 before S193 put D at 14,-5 (5.5" from corner 3).
        husk_turn()
        husk("A", 9, 12)
        husk("B", 3, -8)
        husk("C", -9, -12)
        set_target("player2", 3)
        local before = pairings_with(nil)
        assert.is_true(before[2] < -4, "fixture: B leans the 2-3 pairing to corner 3 (race[2] < 0)")
        local p = bot_husk_point()
        local after, row = pairings_with(p)
        assert.is_true(row.race[2] > 0, "nearer corner 2 than corner 3: " .. p.x .. "," .. p.z)
        assert.is_true(-after[2] <= tol + 1e-6, "corner 3 leads 2-3 by at most the lean tolerance: " .. after[2])
        assert.is_true(math.abs(after[1]) <= tol + 1e-6, "1-4 stays even: " .. after[1])
    end)

    it("answers on the other side for the other seat's shape (P4c8c6-07 / 13 Blue)", function()
        -- Red's A by corner 3; the bot (target 1). v2 before S193 put B by corner 1.
        -- S194: the target is the pick's argmax at the turn (corner 3, A's
        -- side), no longer a corner fixed earlier: a pinned target 1 here is
        -- a state the bot cannot reach (the pick then pulled the husk to 1).
        husk_turn()
        husk("A", 12, -9)
        local p = bot_husk_point()
        assert.are.equal(3, Bot._setup_target.player2, "the target is the pick's corner")
        local after, row = pairings_with(p)
        assert.is_true(row.race[2] > 0, "nearer corner 2 than corner 3: " .. p.x .. "," .. p.z)
        assert.is_true(math.abs(after[2]) <= tol + 1e-6, "2-3 near even: " .. after[2])
        assert.is_true(math.abs(after[1]) <= tol + 1e-6, "1-4 near even: " .. after[1])
    end)

    it("the first husk on an empty board leans toward the target by at most the tolerance", function()
        husk_turn()
        set_target("player2", 3)
        local p = bot_husk_point()
        local after = pairings_with(p)
        assert.is_true(math.abs(after[1]) <= tol + 1e-6, "1-4: " .. after[1])
        -- toward corner 3 is race[2] < 0
        assert.is_true(-after[2] >= -1e-6, "the lean (if any) is toward the target: " .. after[2])
        assert.is_true(-after[2] <= tol + 1e-6, "within the tolerance: " .. after[2])
    end)
end)

-- =========================================================================
describe("S193 C -- the corner pick reads the full husk picture", function()
    it("prefers the corner with a husk claimable at once when the capped races tie", function()
        Bot.set_level("player2", "hard")
        -- X sits just off corner 3's zone (on the 2-3 diagonal: even for 1-4);
        -- Y on the 1-4 diagonal, ~9" from corner 1 and ~18" from corner 4.
        husk("X", 9, -9)
        husk("Y", 3, 3)
        local vals = Bot.setup_corner_values()
        assert.is_true(math.abs(vals[1] - vals[3]) < 0.5, "fixture: corner_value about ties 1 and 3")
        local pv = Bot.setup_pick_values()
        assert.is_true(pv[3] > pv[1] + 1, "the near claim counts")
        local z = Bot.decision_answers({ type = "deployment_zone_choice", player_key = "player2", context = {} })
        assert.are.equal(3, z[1].value)
        -- S193 second judging: the value of CHOOSING a corner carries the
        -- tempo the chooser hands over, so a corner and its opposite no longer
        -- sum to 0: both are worse by up to 2 x the tempo per husk (less where
        -- the cap bites). Without the tempo it is antisymmetric.
        local M = Bot.SETUP_PICK_TEMPO
        assert.is_true(M > 0)
        for _, pair in ipairs({ { 3, 2 }, { 1, 4 } }) do
            local sum = pv[pair[1]] + pv[pair[2]]
            assert.is_true(sum < -1e-6 and sum >= -2 * M * 2 - 1e-6, pair[1] .. "+" .. pair[2] .. ": " .. sum)
        end
        Bot.SETUP_PICK_TEMPO = 0
        local sym = Bot.setup_pick_values()
        Bot.SETUP_PICK_TEMPO = M
        assert.is_true(math.abs(sym[3] + sym[2]) < 1e-6)
        assert.is_true(math.abs(sym[1] + sym[4]) < 1e-6)
        -- the edge reads both values directly: the tempo cancels in it
        local best, edge = Bot.setup_edge()
        assert.are.equal(3, best)
        assert.is_true(math.abs(edge - (pv[3] - pv[2])) < 1e-6)
        assert.is_true(math.abs(edge - (sym[3] - sym[2])) < 1e-6, "edge is tempo-free")
    end)

    it("a hold weighs less than a husk's race", function()
        assert.is_true(Bot.SETUP_PICK_HOLD_W < SetupEval.W.hold)
        assert.is_true(Bot.SETUP_PICK_HOLD_W < SetupEval.W.race_cap / 4)
    end)

    it("the husk spot's measure stays antisymmetric (nobody knows the chooser yet)", function()
        for _, d in ipairs({ { 3, 9 }, { 0.5, 30 }, { 12, 14 }, { 5, nil } }) do
            local a = Bot._setup_husk_worth(d[1], d[2], true, false)
            local b = Bot._setup_husk_worth(d[2], d[1], false, true)
            assert.is_true(math.abs(a + b) < 1e-9)
        end
    end)
end)

-- =========================================================================
-- S193 second judging (run shipbar2_20261206, 20 boards): the winner of the
-- bid took a corner of slow races (P8b647-01/03, 04, 18, 19: nearest husks
-- 13-16") over one with two husks at its zone edge, and bid low for a corner
-- of two husks at its edge (02, 16). The pick now reads the race as the
-- chooser's -- the opponent moves first, Bot.SETUP_PICK_TEMPO -- and weighs a
-- husk claimable at once by Bot.SETUP_PICK_CLAIM_W. The boards are the real
-- ones (spec/fixtures/s193_judged_boards.lua, from the judging dossiers).
local JUDGED = dofile("spec/fixtures/s193_judged_boards.lua")

local function judged_board(id)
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
    for _, h in ipairs(b.husks) do
        husk(h.id, h.x, h.z)
    end
    SetupEval.clear_cache()
    return b
end

local function zone_pick(pk)
    local z = Bot.decision_answers({ type = "deployment_zone_choice", player_key = pk, context = {} })
    return z[1].value
end

describe("S193 C2 -- the judged corners (second judging)", function()
    before_each(function()
        Bot.set_level("player1", "hard")
        Bot.set_level("player2", "hard")
    end)
    after_each(function()
        Bot.set_level("player1", nil)
    end)

    for _, id in ipairs({ "P8b647-01", "P8b647-04", "P8b647-18", "P8b647-19" }) do
        it(id .. ": the corner with two husks at its zone edge, not the slow races of corner 3", function()
            local b = judged_board(id)
            assert.are.equal(1, b.want)
            assert.are.equal(3, b.taken.Red, "fixture: the bot took corner 3 in the run")
            assert.are.equal(1, zone_pick("player1"))
        end)
    end

    it("P8b647-02: corner 3 (A 0.2, C 5.9 against B 3.4)", function()
        judged_board("P8b647-02")
        assert.are.equal(3, zone_pick("player2"))
    end)

    it("judged-good picks stay (P8b647-11 corner 1, P8b647-13 corner 2)", function()
        judged_board("P8b647-11")
        assert.are.equal(1, zone_pick("player2"))
        State.husks = {}
        Terrain.reset()
        State.terrain_pieces = {}
        judged_board("P8b647-13")
        assert.are.equal(2, zone_pick("player2"))
    end)

    it("P8b647-16: a corner of two husks at its edge is worth a mid-cost card", function()
        judged_board("P8b647-16")
        State.players.player1.hand = { "a", "b", "c", "d", "e", "f", "g" }
        local _, edge = Bot.setup_edge()
        local d = { type = "setup_bid", player_key = "player2", context = {} }
        -- the run's hand: two 2-cost cards, a 2-cost unit and units of 6 / 6 / 9;
        -- the bot bid a duplicate 2 and lost the tie roll
        State.players.player2.hand = {
            "Tarok Beast",
            "Boneclaw Raider",
            "Consume Carcass",
            "Consume Carcass",
            "Muq'Tovor, Bodybreaker",
            "Farsight Ambusher",
        }
        local name = Bot.decision_answers(d)[1].value
        assert.is_true(
            Config.printed_echo_cost(CARD_DB[name]) > 2,
            "more than the cheapest: " .. name .. " edge " .. edge
        )
        -- with a mid-cost non-unit in hand, that goes (not the 6, not the 1-2)
        State.players.player2.hand = { "Liastrum Stride", "Twin Flames", "Thunderous Devastation", "Demanifest" }
        assert.are.equal("Thunderous Devastation", Bot.decision_answers(d)[1].value, "edge " .. edge)
    end)
end)

-- =========================================================================
describe("S193 B -- the bid is sized to the edge", function()
    local d
    before_each(function()
        Bot.set_level("player2", "hard")
        d = { type = "setup_bid", player_key = "player2", context = {} }
        State.players.player1.hand = { "a", "b", "c", "d", "e", "f" }
    end)

    local function bid()
        return Bot.decision_answers(d)[1].value
    end

    it("even corners: the cheapest card, never the big one (P4c8c6-05 / 19)", function()
        State.players.player2.hand = { "Demanifest", "Thunderous Devastation", "Liastrum Stride" }
        husk("h", 0, 0)
        local _, edge = Bot.setup_edge()
        assert.is_true(edge < 1, "fixture: even")
        assert.are.equal("Liastrum Stride", bid())
    end)

    it("a near-even edge (pv 6, about one husk a few inches nearer) keeps the cheap card", function()
        State.players.player2.hand = { "Thunderous Devastation", "Twin Flames" }
        local real = Bot.setup_edge
        finally(function()
            Bot.setup_edge = real
        end)
        Bot.setup_edge = function()
            return 3, 12, { 0, -6, 6, 0 }
        end
        assert.are.equal("Twin Flames", bid())
        -- and at or under SETUP_BID_G0 the S68 cheapest-card rule itself
        assert.is_nil(Bot.setup_bid_pick("player2", Bot.SETUP_BID_G0))
        assert.is_true(Bot.SETUP_BID_G0 >= 2, "a dead zone for near-even corners")
    end)

    it("a two-husk prize: a card that clears the likely opposing bid (P4c8c6-07 / 09)", function()
        State.players.player2.hand = { "Adrenaline Rush", "Twin Flames", "Demanifest" }
        local real = Bot.setup_edge
        finally(function()
            Bot.setup_edge = real
        end)
        Bot.setup_edge = function()
            return 3, 40, { 0, -20, 20, 0 }
        end
        assert.are.equal("Demanifest", bid())
        -- and the probabilities behind it: a 3 often ties or loses, a 6 rarely
        local od = Bot.setup_bid_opp_dist(6, 1)
        local pw3, pw6 = Bot.setup_bid_win_p(od, 3), Bot.setup_bid_win_p(od, 6)
        assert.is_true(pw3 < 0.6 and pw6 > 0.9, pw3 .. " " .. pw6)
    end)

    it("a tie wins half the time; the opponent contests more as the edge grows", function()
        local od = { [3] = 1 }
        assert.are.equal(0, Bot.setup_bid_win_p(od, 2))
        assert.are.equal(0.5, Bot.setup_bid_win_p(od, 3))
        assert.are.equal(1, Bot.setup_bid_win_p(od, 4))
        assert.are.equal(0, Bot.setup_bid_contest(Bot.SETUP_BID_C0))
        assert.are.equal(1, Bot.setup_bid_contest(Bot.SETUP_BID_C0 + Bot.SETUP_BID_C1))
        local mid = Bot.setup_bid_contest(Bot.SETUP_BID_C0 + Bot.SETUP_BID_C1 / 2)
        assert.is_true(mid > 0.4 and mid < 0.6)
        -- a contesting opponent bids higher than a cheap one
        local hi, lo = Bot.setup_bid_opp_dist(6, 1), Bot.setup_bid_opp_dist(6, 0)
        assert.is_true(Bot.setup_bid_win_p(hi, 3) < Bot.setup_bid_win_p(lo, 3))
    end)

    it("protects a unit: at equal cost the non-unit goes", function()
        State.players.player2.hand = { "Spirit Shaman", "Thunderous Devastation", "Liastrum Stride" }
        local real = Bot.setup_edge
        finally(function()
            Bot.setup_edge = real
        end)
        Bot.setup_edge = function()
            return 3, 30, { 0, -15, 15, 0 }
        end
        assert.are.equal("Thunderous Devastation", bid())
        -- with only the unit at that cost, it may go for a prize this large
        State.players.player2.hand = { "Spirit Shaman", "Twin Flames", "Liastrum Stride" }
        assert.are.equal("Spirit Shaman", bid())
    end)

    it("at a mid edge a unit is kept even against a dearer non-unit", function()
        State.players.player2.hand = { "Spirit Shaman", "Unmake", "Liastrum Stride" }
        local real = Bot.setup_edge
        finally(function()
            Bot.setup_edge = real
        end)
        Bot.setup_edge = function()
            return 3, 18, { 0, -9, 9, 0 }
        end
        assert.are.equal("Unmake", bid())
    end)

    it("a spare copy is the cheaper loss", function()
        local real = Bot.setup_edge
        finally(function()
            Bot.setup_edge = real
        end)
        Bot.setup_edge = function()
            return 3, 14, { 0, -7, 7, 0 }
        end
        State.players.player2.hand = { "Adrenaline Rush", "Thunderous Devastation" }
        assert.are.equal("Adrenaline Rush", bid())
        State.players.player2.hand = { "Adrenaline Rush", "Thunderous Devastation", "Thunderous Devastation" }
        assert.are.equal("Thunderous Devastation", bid())
    end)

    it("a mid edge does not banish the costliest card when a cheaper one likely wins", function()
        State.players.player2.hand = { "Demanifest", "Thunderous Devastation", "Liastrum Stride" }
        local real = Bot.setup_edge
        finally(function()
            Bot.setup_edge = real
        end)
        Bot.setup_edge = function()
            return 3, 18, { 0, -9, 9, 0 }
        end
        assert.are.equal("Thunderous Devastation", bid())
    end)

    it("BID_HIGH off: always the cheapest", function()
        State.players.player2.hand = { "Demanifest", "Liastrum Stride" }
        local real, saved = Bot.setup_edge, Bot.HARD.BID_HIGH
        finally(function()
            Bot.setup_edge, Bot.HARD.BID_HIGH = real, saved
        end)
        Bot.setup_edge = function()
            return 3, 40, { 0, -20, 20, 0 }
        end
        Bot.HARD.BID_HIGH = false
        assert.are.equal("Liastrum Stride", bid())
    end)
end)
