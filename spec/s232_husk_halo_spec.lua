-- S232: the ring round a husk says what would happen in the end phase.
--
-- Player report, 2026-12-11: a unit standing at a husk could not claim (it was
-- engaged) and nothing on the table said so; the ring was a 0.4-wide band, so
-- where the claim range ended was unclear. The ring is now a thin line at the
-- claim range, drawn thicker and green when a unit there can claim, red when
-- units are there and none can. The state is read from Endgame.can_claim_relic.

require("config")
require("cards")
require("state")
require("events")
require("effects.registry")
require("effects.stat_mods")
require("movement")
require("geometry")
require("engagement")
require("hud_compat")
require("combat")
require("terrain")
require("placement")
require("endgame")

before_each(function()
    _tts_mock.snapshot()
    State.init()
    Events.reset()
    EffectRegistry.reset()
    Placement.reset()
    Engagement.update() -- no units: clears the pairs a previous example left
end)

after_each(function()
    _tts_mock.restore()
end)

describe("S232 husk halo", function()
    local function husk()
        return State.add_test_husk({ husk_id = "h", position = { 0, 1, 0 } })
    end

    ---The husk's two lines: the soft band, then the opaque edge.
    local function halo_lines()
        local lines = Placement._build_contested_halo_lines()
        assert.are.equal(2, #lines)
        return lines[1], lines[2]
    end

    it("H1. no unit near: idle, a thin gold line", function()
        local hid = husk()
        State.add_test_unit({ unit_id = "far", owner = "player1", position = { 12, 1, 0 } })
        assert.are.equal("idle", Placement.husk_halo_state(hid))
        local band, edge = halo_lines()
        assert.is_true(edge.color[4] >= band.color[4] + 0.4, "the edge is clearly stronger than the band")
        assert.is_true(edge.thickness <= 0.1, "and thin")
        assert.is_true(band.color[4] <= 0.4, "the band is translucent")
        assert.are.equal(0.85, edge.color[2], "gold")
        -- the edge's outer rim is the claim range: husk radius + 1 in
        local function radius(line)
            local p = line.points[1]
            return math.sqrt((p.x or p[1]) ^ 2 + (p.z or p[3]) ^ 2)
        end
        local range = Endgame.husk_radius(State.husks[hid]) + Config.HUSK_CLAIM_RANGE
        assert.is_true(math.abs(radius(edge) + edge.thickness / 2 - range) < 0.001)
        assert.is_true(radius(band) + band.thickness / 2 <= range + 0.001, "the band lies inside the range")
        assert.is_true(math.abs(radius(band) - band.thickness / 2) < 0.001, "and fills the circle to its centre")
        assert.is_true(band.points[1][2] < 1.3, "the fill lies just above the board: under the husk's base")
        assert.is_true(math.abs(edge.points[1][2] - band.points[1][2]) < 0.05, "the edge at the same height")
        assert.are.equal(#edge.points - 1, #band.points, "the band has no repeated closing point (a seam in TTS)")
    end)

    it("H2. a unit that can claim: green and thicker", function()
        local hid = husk()
        local uid = State.add_test_unit({ unit_id = "c", owner = "player1", position = { 0.3, 1, 0.3 } })
        assert.is_true(Endgame.can_claim_relic(uid, hid).valid, "PRECONDITION")
        assert.are.equal("claim", Placement.husk_halo_state(hid))
        local band, edge = halo_lines()
        assert.is_true(edge.color[2] > edge.color[1], "green")
        assert.is_true(band.color[2] > band.color[1])
    end)

    it("H3. both sides near: blocked, red", function()
        local hid = husk()
        State.add_test_unit({ unit_id = "a", owner = "player1", position = { 0.3, 1, 0.3 } })
        State.add_test_unit({ unit_id = "b", owner = "player2", position = { -0.3, 1, -0.3 } })
        assert.are.equal("blocked", Placement.husk_halo_state(hid))
        local _, edge = halo_lines()
        assert.is_true(edge.color[1] > edge.color[2], "red")
    end)

    it("H4. the player's case: at the husk, engaged with an enemy that is not near it: blocked", function()
        local hid = husk()
        local uid = State.add_test_unit({ unit_id = "priest", owner = "player1", position = { 1.0, 1, 0 } })
        State.add_test_unit({ unit_id = "beast", owner = "player2", position = { 1.9, 1, 0 } })
        assert.are.equal("unit too far from husk", Endgame.can_claim_relic("beast", hid).reason, "PRECONDITION")
        Engagement.update()
        local res = Endgame.can_claim_relic(uid, hid)
        assert.are.equal("unit is engaged", res.reason, "PRECONDITION: near the husk, engaged, the enemy too far")
        assert.are.equal("blocked", Placement.husk_halo_state(hid))
    end)

    it("H5. a unit that already carries a relic beside one that can claim: claim wins", function()
        local hid = husk()
        State.add_test_unit({
            unit_id = "carrier",
            owner = "player1",
            position = { 0.3, 1, 0.3 },
            attachments = { "Ring of Time" },
        })
        State.add_test_unit({ unit_id = "free", owner = "player1", position = { -0.3, 1, 0.9 } })
        assert.are.equal("claim", Placement.husk_halo_state(hid))
    end)

    it("H6. a move repaints the rings", function()
        husk()
        local n = 0
        local real = Placement._refresh_contested_halos
        Placement._refresh_contested_halos = function()
            n = n + 1
        end
        Events.fire("on_move_resolved", { unit_id = "x" })
        Placement._refresh_contested_halos = real
        assert.are.equal(1, n)
    end)
end)
