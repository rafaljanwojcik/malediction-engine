-- S100: mirrored husk placement (Bot.tuned(pk, "mirror")).
--
-- Measured (200 Hard vs Hard harness games): both bots put their husks
-- nearest Bot.planned_corner -- corners 3 and 1, both on the x = +15 side --
-- so the bid winner's corner had husks at 7/17/17/28" and the loser's at
-- 24/32/32/36", and the round-1 relic claim decided 72 % of games. The lever:
-- a husk with no partner at its point reflection through the board centre
-- (-x, -z) gets one, within HUSK_MIRROR_TOLERANCE; otherwise (and when every
-- husk is paired) the corner placement stands. Pinned here:
--   T. Bot.husk_mirror_targets / Bot.husk_mirror_target -- the pure pairing.
--   P. Bot.husk_mirror_points -- a reflection the engine refuses (terrain, the
--      10" husk rule) falls back.
--   A. The placement answers, key on / off, Easy unchanged.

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

local objs

---A minimal stand-in for a tray husk object (the s85 fixture's shape).
local function piece(guid, pos)
    local o = { type = "Generic", destroyed = false, locked = true }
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
    o.isDestroyed = function()
        return o.destroyed
    end
    objs[guid] = o
    return o
end

---The bot's (Blue's) husk turn, reached the way s85 reaches it.
local function husk_turn()
    State.bot_players = { player2 = true }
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
    piece("HA", { -20, 1, 0 })
    piece("HB", { -20, 1, 2 })
end

local function place(id, x, z)
    State.husks[id] = { guid = "g_" .. id, position = { x, 1.05, z }, active = true }
end

---"x,z" of each husk answer, in order.
local function answer_points()
    local item = Bot.next_item()
    assert.is_truthy(item, "fixture: the bot's husk turn")
    assert.are.equal("husks", item.stage)
    local out = {}
    for _, a in ipairs(Bot.answers(item)) do
        if a.point then
            table.insert(out, a.point.x .. "," .. a.point.z)
        end
    end
    return out
end

local function d2(a, b)
    local dx, dz = a[1] - b[1], a[2] - b[2]
    return math.sqrt(dx * dx + dz * dz)
end

---A tall rectangular piece (the s80 fixture's door: real regions).
local function rock(guid, x0, z0, x1, z1)
    local poly = { { x0, z0 }, { x1, z0 }, { x1, z1 }, { x0, z1 } }
    local fp = Geometry.make_footprint({ poly }, { (x0 + x1) / 2, (z0 + z1) / 2 }, 0)
    Terrain.register_terrain({
        guid = guid,
        card_name = "Mirror Rock " .. guid,
        position = { (x0 + x1) / 2, 0, (z0 + z1) / 2 },
        footprint = fp,
        regions = { { kind = "tall", polygon = poly } },
        skills = {},
    })
end

before_each(function()
    _tts_mock.snapshot()
    State.init()
    Events.restore(PRISTINE_EVENTS)
    Terrain.reset()
    State._decision_auto_resolver = nil
    State._on_pending_decision = nil
    State.husks = {}
    Bot._carrying = nil
    Bot._placement_plan = nil
    Bot._watch = nil
    Bot._levels = {}
    Bot.TUNE_OFF = {}
    Bot.TUNE.HUSK_MIRROR = true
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
    Bot._levels = {}
    Bot.TUNE_OFF = {}
    Bot.TUNE.HUSK_MIRROR = true
    State.bot_players = {}
    State.pending_decision = nil
    _tts_mock.restore()
end)

-- =========================================================================
describe("S100 T -- the pairing (pure)", function()
    it("no husk: nothing to mirror", function()
        assert.is_nil(Bot.husk_mirror_target())
        assert.are.same({}, Bot.husk_mirror_targets())
    end)

    it("one husk: its point reflection through the centre", function()
        place("h1", 9, 12)
        assert.are.same({ -9, -12 }, Bot.husk_mirror_target())
    end)

    it("a paired set (exact, and within the tolerance): nothing to mirror", function()
        place("h1", 9, 12)
        place("h2", -9, -12)
        assert.is_nil(Bot.husk_mirror_target())
        place("h3", 14, -2)
        place("h4", -12.5, 3.5) -- 2.1" from (-14, 2): paired
        assert.is_nil(Bot.husk_mirror_target())
        State.husks.h4.position = { -11, 1.05, 4 } -- 3.6": not (and h3 neither)
        assert.are.same({ { -14, 2 }, { 11, -4 } }, Bot.husk_mirror_targets())
    end)

    it("two unpaired husks: both reflections, in sorted-id order", function()
        place("b", 9, 12)
        place("a", 14, -2)
        assert.are.same({ { -14, 2 }, { -9, -12 } }, Bot.husk_mirror_targets())
        assert.are.same({ -14, 2 }, Bot.husk_mirror_target(), "deterministic: the first id")
    end)

    it("a husk at the centre is its own mirror (paired); one just outside is not", function()
        place("c", 1, 0.5) -- 2.2" from its reflection
        assert.is_nil(Bot.husk_mirror_target())
        State.husks.c.position = { 3, 1.05, 0 } -- 6" from its reflection
        assert.are.same({ -3, 0 }, Bot.husk_mirror_target())
    end)

    it("ignores a husk with no position (in the tray)", function()
        State.husks.t = { guid = "g_t" }
        assert.is_nil(Bot.husk_mirror_target())
    end)
end)

-- =========================================================================
describe("S100 P -- the mirror points", function()
    it("an open board: legal points within the tolerance of the reflection, nearest first", function()
        husk_turn()
        place("h1", 9, 12)
        local pts = Bot.husk_mirror_points(3)
        assert.are.equal(3, #pts)
        assert.are.same({ -9, 1.05, -12 }, pts[1])
        for _, p in ipairs(pts) do
            assert.is_true(d2({ p[1], p[3] }, { -9, -12 }) <= Bot.TUNE.HUSK_MIRROR_TOLERANCE)
            assert.is_true(Placement.validate_husk_placement(p))
        end
    end)

    it("the 10-inch rule refuses a near-centre reflection: no mirror points", function()
        husk_turn()
        place("c", 3, 0)
        assert.are.same({ -3, 0 }, Bot.husk_mirror_target(), "fixture: unpaired")
        assert.are.same({}, Bot.husk_mirror_points(3))
    end)

    it("a tall piece over the reflection: no mirror points", function()
        husk_turn()
        place("h1", 9, 12)
        rock("R", -14, -14.5, -4, -8)
        assert.is_false((Placement.validate_husk_placement({ -9, 1.05, -12 })), "fixture: refused there")
        assert.are.same({}, Bot.husk_mirror_points(3))
    end)

    it("the first unpaired husk's reflection refused (terrain): the next unpaired one is mirrored", function()
        -- (The 10" rule can never be the reason here: the reflection is an
        -- isometry, so dist(b, a') = dist(a, b') -- when b refuses a's
        -- mirror, a refuses b's.)
        husk_turn()
        place("a", 9, 12)
        place("b", 14, -2)
        rock("R", -14, -14.5, -4, -8)
        assert.are.same({ { -9, -12 }, { -14, 2 } }, Bot.husk_mirror_targets())
        local pts = Bot.husk_mirror_points(3)
        assert.is_true(#pts > 0)
        assert.are.same({ -14, 1.05, 2 }, pts[1])
    end)
end)

-- =========================================================================
describe("S100 A -- the placement answers", function()
    local function corner_answers()
        Bot.TUNE_OFF.player2 = { mirror = true }
        local old = answer_points()
        Bot.TUNE_OFF = {}
        return old
    end

    it("no husk down yet: today's corner answers", function()
        husk_turn()
        local old = corner_answers()
        assert.is_true(#old > 0)
        assert.are.same(old, answer_points())
    end)

    it("the opponent's husk at (9, 12): the bot mirrors it, the corner points follow", function()
        husk_turn()
        place("h1", 9, 12)
        local old = corner_answers()
        local new = answer_points()
        assert.are.equal("-9,-12", new[1])
        assert.are_not.same(old, new)
        -- the corner points are still offered after the mirror ones (a refused
        -- carry is the watchdog's next answer)
        local at = nil
        for i, p in ipairs(new) do
            if p == old[1] then
                at = i
            end
        end
        assert.is_truthy(at and at > 1, "the corner point follows the mirror points")
    end)

    it("every husk paired: today's corner answers", function()
        husk_turn()
        place("h1", 9, 12)
        place("h2", -9, -12)
        assert.are.same(corner_answers(), answer_points())
    end)

    it("a refused reflection (terrain): today's corner answers", function()
        husk_turn()
        place("h1", 9, 12)
        rock("R", -14, -14.5, -4, -8)
        assert.are.same(corner_answers(), answer_points())
    end)

    it("the global switch off: today's corner answers", function()
        husk_turn()
        place("h1", 9, 12)
        local old = corner_answers()
        Bot.TUNE.HUSK_MIRROR = false
        assert.is_false(Bot.tuned("player2", "mirror"))
        assert.are.same(old, answer_points())
    end)

    it("an Easy seat is unchanged", function()
        husk_turn()
        place("h1", 9, 12)
        local old = corner_answers()
        Bot.set_level("player2", "easy")
        assert.is_false(Bot.tuned("player2", "mirror"))
        assert.are.same(old, answer_points())
    end)

    it("two mirroring bots end symmetric: four husks in two reflected pairs", function()
        husk_turn()
        State.bot_players = { player1 = true, player2 = true }
        for i = 1, 4 do
            State.placement.turn = (i % 2 == 1) and 1 or 2
            local pk = (State.placement.turn == 2) and "player2" or "player1"
            local item = { kind = "placement", pk = pk, stage = "husks" }
            local a = Bot.answers(item)[1]
            assert.is_truthy(a, "an answer for husk " .. i)
            place("p" .. i, a.point.x, a.point.z)
        end
        assert.is_nil(Bot.husk_mirror_target(), "every husk paired")
    end)
end)
