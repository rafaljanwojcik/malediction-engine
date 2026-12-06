-- S193 D: mutation cover for setup play v2 (spec/s193_setup_balance_spec.lua,
-- spec/s192_bot_setup_play_spec.lua). An independent mutation verifier
-- mutated lua/bot.lua's setup play and found mutations no spec caught; each
-- `it` below names the gap (the verifier's id) it turns red.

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
local objs, saved_flags, saved_remote
local n_pieces = 0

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

---A board piece (already placed): shipped piece `idx` of `seeker`'s box
---(spec/s192_bot_setup_play_spec.lua's helper).
local function board_piece(seeker, idx, x, z, yaw)
    local rec = assert(FIX[seeker][idx], "no fixture piece")
    n_pieces = n_pieces + 1
    local polys = {}
    for _, poly in ipairs(rec.polygons) do
        local pp = {}
        for _, v in ipairs(poly) do
            pp[#pp + 1] = { v[1], v[2] }
        end
        polys[#polys + 1] = pp
    end
    local base = Geometry.make_footprint(polys, { 0, 0 }, rec.probe_rotation_y or 0)
    Terrain.register_terrain({
        guid = "terr_" .. n_pieces,
        card_name = rec.card_name,
        texture_url = rec.image,
        position = { x, 1, z },
        rotation_y = yaw or 0,
        footprint = Geometry.transform_footprint(base, { x, z }, yaw or 0),
        skills = {},
    })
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

---Each pairing's capped path race once a husk is at `p` (nil: as it stands),
---measured by SetupEval: { [1] = toward corner 1 over 4, [2] = toward 2 over 3 }.
local function pairings_with(p)
    if p then
        husk("probe", p.x, p.z)
    end
    SetupEval.clear_cache()
    local cap = SetupEval.W.race_cap
    local out = { 0, 0 }
    for _, r in ipairs(SetupEval.husk_race()) do
        out[1] = out[1] + math.max(-cap, math.min(cap, r.race[1]))
        out[2] = out[2] + math.max(-cap, math.min(cap, r.race[2]))
    end
    State.husks.probe = nil
    SetupEval.clear_cache()
    return out
end

local function bot_husk_point()
    local list = Bot.answers(Bot.next_item())
    for _, a in ipairs(list) do
        if a.point then
            return a.point
        end
    end
    error("no husk point")
end

local function zone_order(pk)
    local out = {}
    for _, a in ipairs(Bot.decision_answers({ type = "deployment_zone_choice", player_key = pk, context = {} })) do
        out[#out + 1] = a.value
    end
    return out
end

local function bid_choice(pk)
    return Bot.decision_answers({ type = "setup_bid_choice", player_key = pk, context = {} })[1].value
end

---The s192 wall board: v2 says corner 4, Bot.corner_order says 1.
local function wall_board()
    board_piece("londriel", 4, 6, 6, 45)
    board_piece("morrida", 4, 3.2, 8.8, 45)
    board_piece("polinore", 4, 8.8, 3.2, 45)
    husk("h1", 0, 0)
    SetupEval.clear_cache()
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
    Bot._setup_target = nil
    Bot._husk_memo = nil
    Bot._setup_job = nil
    Bot._watch = nil
    Bot._cooldown = 0
    saved_flags = Bot.seat_flags
    saved_remote = State.is_remote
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
    State.is_remote = saved_remote
    Bot.seat_flags = saved_flags
    Bot.set_level("player1", nil)
    Bot.set_level("player2", nil)
    Bot._setup_target = nil
    Bot._husk_memo = nil
    Bot._setup_job = nil
    State.bot_players = {}
    State.pending_decision = nil
    SetupEval.clear_cache()
    _tts_mock.restore()
end)

-- =========================================================================
describe("S193 D mutation cover", function()
    it("W4: the husk spot's worth uses NEAR_W / NEAR_R, the corner pick's CLAIM_W / CLAIM_R and the tempo", function()
        -- the constants the expected values below are worked from
        assert.are.equal(8, SetupEval.W.race_cap)
        assert.are.equal(3, Bot.SETUP_PICK_TEMPO)
        assert.are.equal(16, Bot.SETUP_PICK_CLAIM_W)
        assert.are.equal(12, Bot.SETUP_PICK_CLAIM_R) -- S194: was 10
        assert.are.equal(4, Bot.SETUP_PICK_NEAR_W)
        assert.are.equal(8, Bot.SETUP_PICK_NEAR_R)
        assert.are.equal(1, Bot.SETUP_PICK_HOLD_W)
        local function near(v, w)
            assert.is_true(math.abs(v - w) < 1e-9, "got " .. v .. ", want " .. w)
        end
        -- husk spot, dc 2 / do 6, hold on c: race 6 - 2 = 4; near (8-2)/8 - (8-6)/8
        -- = 0.5, x 4 = 2; hold 1 -> 7
        near(Bot._setup_husk_worth(2, 6, true, false), 7)
        near(Bot._setup_husk_worth(2, 6, true, false, false), 7)
        -- corner pick: race 6 - 2 - 3 = 1; near (12-2)/12 - (12-6)/12 = 1/3, x 16
        -- = 16/3; hold 1 -> 2 + 16/3
        near(Bot._setup_husk_worth(2, 6, true, false, true), 2 + 16 / 3)
        -- only c reaches it (dc 3): race = cap 8 (no tempo); spot near 5/8 x 4 =
        -- 2.5 -> 10.5; pick near 9/12 x 16 = 12 -> 20
        near(Bot._setup_husk_worth(3, nil, false, false), 10.5)
        near(Bot._setup_husk_worth(3, nil, false, false, true), 20)
        -- dc 9 (outside the spot's 8" radius, inside the pick's 12"): the spot's
        -- near term is 0 -- race 20 - 9 capped 8 -> 8; the pick's 3/12 x 16 -> 12
        near(Bot._setup_husk_worth(9, 20, false, false), 8)
        near(Bot._setup_husk_worth(9, 20, false, false, true), 12)
    end)

    it("H6: the first husk on an empty board leans STRICTLY toward the target", function()
        husk_turn()
        set_target("player2", 3)
        local p = bot_husk_point()
        local after = pairings_with(p)
        -- measured 2.83 (the lean is rewarded up to SETUP_HUSK_LEAN_TOL); toward
        -- corner 3 is race[2] < 0
        assert.is_true(-after[2] > 1, "a lean toward corner 3: " .. after[2] .. " at " .. p.x .. "," .. p.z)
        assert.is_true(-after[2] <= Bot.SETUP_HUSK_LEAN_TOL + 1.5, "within the tolerance: " .. after[2])
        -- and toward corner 1 for target 1 (the T = 1 / 4 branch): race[1] > 0
        Bot._husk_memo = nil
        set_target("player2", 1)
        after = pairings_with(bot_husk_point())
        assert.is_true(after[1] > 1, "a lean toward corner 1: " .. after[1])
    end)

    -- A by corner 2 (2-3 leans to corner 2 by a full capped race) and B by
    -- corner 1 or corner 4 (1-4 leans too). One husk by the 2-3 / 4-1 side
    -- fixes both. (With one opponent husk only, a ranking blind to 2-3 still
    -- balances it by accident on the anti-diagonal: measured 1.4 there.)
    for _, B in ipairs({ { 6, 6 }, { -6, -6 } }) do
        for _, T in ipairs({ 1, 4 }) do
            it(
                "H3: target " .. T .. " answers 2-3 unbalanced by corner 2 (B at " .. B[1] .. "," .. B[2] .. ")",
                function()
                    husk_turn()
                    husk("A", -6, 6)
                    husk("B", B[1], B[2])
                    set_target("player2", T)
                    local before = pairings_with(nil)
                    assert.is_true(before[2] >= Bot.SETUP_HUSK_LEAN_TOL + 2, "fixture: 2-3 unbalanced: " .. before[2])
                    assert.is_true(
                        math.abs(before[1]) >= Bot.SETUP_HUSK_LEAN_TOL + 2,
                        "fixture: 1-4 too: " .. before[1]
                    )
                    local p = bot_husk_point()
                    local after = pairings_with(p)
                    -- measured 0.18 (a pairing blind to 2-3: 12.4 / 16.2)
                    assert.is_true(
                        math.abs(after[2]) <= Bot.SETUP_HUSK_LEAN_TOL,
                        "2-3 back within the tolerance: " .. after[2] .. " at " .. p.x .. "," .. p.z
                    )
                    assert.is_true(math.abs(after[1]) <= Bot.SETUP_HUSK_LEAN_TOL + 1.5, "1-4: " .. after[1])
                end
            )
        end
    end

    it("H8 (+H3, H6): _husk_rank_point's score, far penalty from the NEAREST corner", function()
        -- a one-cell reach field per corner puts d[c] exactly at the point
        local function field(dist)
            return { grid = 1, x0 = 0, z0 = 0, nx = 1, nz = 1, dist = { dist } }
        end
        local function ctx(T)
            return {
                T = T,
                O = SetupEval.opposite(T),
                hr = 0.4,
                reach = 1,
                I = { 0, 0 },
                regs = {},
                f = { field(30), field(20), field(40), field(35) },
            }
        end
        assert.are.equal(14, Bot.SETUP_HUSK_REACH)
        assert.are.equal(0.25, Bot.SETUP_HUSK_FAR_W)
        assert.are.equal(3, Bot.SETUP_HUSK_LEAN_TOL)
        assert.are.equal(0.5, Bot.SETUP_HUSK_LEAN_W)
        assert.are.equal(0.5, Bot.SETUP_HUSK_SUM_W)
        -- I1 = worth(30, 35) = race 5 (no near term past 8"); I2 = worth(20, 40) =
        -- race 20 capped 8. The nearest corner is 2 at 20": far = 20 - 14 = 6,
        -- x 0.25 = 1.5 (from the target, corner 1 at 30", it would be 4).
        -- T 1: s = 5, q = 8; g = 5 - 3 = 2; imbalance = max(8, 2) + 0.5 x 10 =
        -- 13; lean 0.5 x min(5, 3) = 1.5 -> -13 + 1.5 - 1.5 = -13
        local r1 = Bot._husk_rank_point(ctx(1), 0, 0)
        assert.is_true(math.abs(r1.score - -13) < 1e-9, "T1 score " .. r1.score)
        assert.are.equal(30, r1.dT)
        -- T 4: s = -5, q = 8; g = 5; imbalance = 8 + 0.5 x 13 = 14.5; no lean
        -- -> -14.5 - 1.5 = -16
        local r4 = Bot._husk_rank_point(ctx(4), 0, 0)
        assert.is_true(math.abs(r4.score - -16) < 1e-9, "T4 score " .. r4.score)
        assert.are.equal(35, r4.dT)
        -- T 2: s = 8, q = 5; g = 5; imbalance = 5 + 0.5 x 10 = 10; lean 1.5
        -- -> -10 + 1.5 - 1.5 = -10
        local r2 = Bot._husk_rank_point(ctx(2), 0, 0)
        assert.is_true(math.abs(r2.score - -10) < 1e-9, "T2 score " .. r2.score)
    end)

    it("P8: on a husk-free board a corner walled in ranks below its opposite", function()
        Bot.set_level("player2", "hard")
        -- corner 1 boxed in for a large base (spec/s192 "T": v2's corner 4)
        board_piece("londriel", 4, 7, 11.0, 90)
        board_piece("morrida", 4, 7, 6.8, 90)
        board_piece("polinore", 4, 11.0, 7, 0)
        SetupEval.clear_cache()
        local pv = Bot.setup_pick_values()
        assert.is_true(pv[1] < pv[4] - 1, "corner 1 " .. pv[1] .. " below corner 4 " .. pv[4])
        local order = zone_order("player2")
        assert.are_not.equal(1, order[1])
        local pos = {}
        for i, z in ipairs(order) do
            pos[z] = i
        end
        assert.is_true(pos[4] < pos[1], "corner 4 walked before corner 1")
    end)

    it("B7: the bid reads the OPPONENT's hand size (1 card against 10)", function()
        Bot.set_level("player2", "hard")
        -- costs 1 / 2 / 3 / 4 / 6, all channels; the bot's own hand stays 5 cards
        State.players.player2.hand =
            { "Liastrum Stride", "Twin Flames", "Adrenaline Rush", "Thunderous Devastation", "Demanifest" }
        local function at(n, pv)
            local h = {}
            for i = 1, n do
                h[i] = "c" .. i
            end
            State.players.player1.hand = h
            return Bot.setup_bid_pick("player2", pv)
        end
        -- one card: its single non-unit is rarely dear -- a 4 clears it; ten:
        -- the costliest of five draws, the 6
        assert.are.equal("Thunderous Devastation", at(1, 13))
        assert.are.equal("Demanifest", at(10, 13))
        -- a mid edge: a 3 against one card, a 2 against ten (likely beaten anyway)
        assert.are.equal("Adrenaline Rush", at(1, 7))
        assert.are.equal("Twin Flames", at(10, 7))
    end)

    it("G3 + X1: a remote (agent) seat on the hard key never gets v2 nor a setup job", function()
        husk_turn()
        set_target("player2", 2)
        local item = { kind = "placement", stage = "husks", pk = "player2" }
        -- control: the local hard seat does wait on its husk ranking
        assert.is_true(Bot.setup_v2("player2"))
        assert.is_true(Bot._setup_job_pending(item), "fixture: the local seat has a job")
        Bot._setup_job, Bot._husk_memo = nil, nil
        State.is_remote = function(pk)
            return pk == "player2"
        end
        assert.is_true(Bot.is_hard("player2"), "fixture: still the hard key")
        assert.is_false(Bot.setup_v2("player2"))
        assert.is_false(Bot.setup_v2(2))
        assert.is_false(Bot._setup_job_pending(item))
        assert.is_nil(Bot._setup_job, "no job started")
        -- the seat flag off: is_hard alone is not the gate
        State.is_remote = saved_remote
        Bot.seat_flags = { player2 = { setup_v2 = false } }
        assert.is_false(Bot._setup_job_pending(item))
        assert.is_nil(Bot._setup_job, "no job started")
    end)

    it("G5 + G6: v2 off (seat flag) and the normal key keep the old zone order and bid choice", function()
        wall_board()
        local old = Bot.corner_order()
        assert.are.equal(1, old[1], "fixture: the old order starts at 1")
        Bot.set_level("player2", "hard")
        assert.are.equal(4, zone_order("player2")[1], "fixture: v2 says corner 4")
        for _, case in ipairs({ { "hard", false }, { nil, nil } }) do
            Bot.set_level("player2", case[1])
            Bot.seat_flags = (case[2] == false) and { player2 = { setup_v2 = false } } or nil
            assert.is_false(Bot.setup_v2("player2"))
            assert.are.same(old, zone_order("player2"))
            assert.are.equal("deployment_zone", bid_choice("player2"))
        end
        -- the even board (husk at the centre, no terrain): v2 takes first turn,
        -- the old seats still take the corner
        Terrain.reset()
        State.terrain_pieces = {}
        SetupEval.clear_cache()
        Bot.seat_flags = nil
        Bot.set_level("player2", "hard")
        assert.are.equal("initiative", bid_choice("player2"), "fixture: v2 takes first turn")
        for _, case in ipairs({ { "hard", false }, { nil, nil } }) do
            Bot.set_level("player2", case[1])
            Bot.seat_flags = (case[2] == false) and { player2 = { setup_v2 = false } } or nil
            assert.are.equal("deployment_zone", bid_choice("player2"))
            assert.are.same(Bot.corner_order(), zone_order("player2"))
        end
    end)

    it("P4: on the empty symmetric board every pick value is 0 and the walk is corner_order's", function()
        Bot.set_level("player2", "hard")
        local pv = Bot.setup_pick_values()
        for c = 1, 4 do
            assert.is_true(math.abs(pv[c]) < 1e-9, "corner " .. c .. ": " .. pv[c])
        end
        assert.are.same({ 1, 2, 3, 4 }, Bot.corner_order())
        assert.are.same(Bot.corner_order(), Bot.setup_corner_order())
        assert.are.same(Bot.corner_order(), zone_order("player2"))
    end)

    it("O3: SETUP_OPS_PER_CALL stays at its calibration (<= 10)", function()
        -- lua/bot.lua's comment above Bot.SETUP_OPS_PER_CALL: one validator
        -- call ~0.023 ms against one unit ~0.002 ms, rounded DOWN. The frame
        -- budget specs (spec/s192_bot_setup_play_spec.lua "R1 / R2") measure
        -- against TERRAIN_FRAME_BUDGET x this constant, so raising it cannot
        -- turn them red; this pin does.
        assert.is_true(Bot.SETUP_OPS_PER_CALL <= 10, tostring(Bot.SETUP_OPS_PER_CALL))
        assert.is_true(Bot.SETUP_OPS_PER_CALL > 0)
    end)
end)
