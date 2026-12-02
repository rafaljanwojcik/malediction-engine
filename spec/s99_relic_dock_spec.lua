-- S99 backlog item 2: relic docking.
--
-- Measured live (2026-11-13, a relic drawn onto an Armored Revenant whose card
-- lay on the mat): the unit card at y = 0.9640, the relic locked at y = 0.9806
-- with a 0.6 degree tilt -- ON TOP of the unit card, covering its text. The
-- target was 0.05 under the unit card, i.e. under the mat, so physics pushed the
-- relic up and over. Items had the same defect until S98 round 9 lifted the unit
-- card over its dock, but only in Bridge.move_card_to_attachment_slot. The other
-- two dock paths never got the lift:
--   * Bridge.attach_relic_to_unit (every relic claim);
--   * Bridge._compute_attachment_target (a card taken from the deck box or the
--     discard pile straight onto the dock).
--
-- Second defect, written down in effects/registry.lua since S28 ("claim a relic
-- onto a unit already carrying an item and both cards are sent to the same
-- point"): attach_relic_to_unit had no index term. A relic now goes to the dock
-- of its own position in unit.attachments, like every other attachment.
require("config")
require("cards")
require("state")
require("events")
require("effects.registry")
require("bridge")

describe("S99 -- relic docking", function()
    local real_get
    local MAT_Y = 0.964

    ---A unit whose card lies at `card_y`, and a loose relic card. Returns the
    ---recorders: lifts (unit card setPosition), locks, smooth (relic moves).
    local function seat(owner, card_y, attachments, guids)
        State.units["u1"] = {
            unit_id = "u1",
            owner = owner,
            card_name = "X",
            position = { 0, 1, 0 },
            card_guid = "unitcard",
            attachments = attachments,
            attachment_guids = guids,
        }
        local rec = { lifts = {}, locks = {}, smooth = {} }
        local y = card_y
        local z = (owner == "player2") and 19.5 or -19.5
        local unit_card = _tts_mock.make_object({
            guid = "unitcard",
            getPosition = function()
                return { x = -9, y = y, z = z }
            end,
            getRotation = function()
                return { x = 0, y = (owner == "player2") and 0 or 180, z = 0 }
            end,
            setPosition = function(pos)
                rec.lifts[#rec.lifts + 1] = pos
                y = pos.y or pos[2]
            end,
            setLock = function(on)
                rec.locks[#rec.locks + 1] = on
            end,
        })
        local relic = _tts_mock.make_object({
            guid = "relic_card",
            setPositionSmooth = function(pos)
                rec.smooth[#rec.smooth + 1] = pos
            end,
        })
        -- an item already docked at the first dock, on the mat
        local shield = _tts_mock.make_object({
            guid = "shield_card",
            getPosition = function()
                return { x = -9, y = MAT_Y, z = z + ((owner == "player2") and 2.5 or -2.5) }
            end,
            setPosition = function(pos)
                rec.raised[#rec.raised + 1] = pos
            end,
            setLock = function(on)
                rec.raised_locks[#rec.raised_locks + 1] = on
            end,
        })
        rec.raised, rec.raised_locks = {}, {}
        _G.getObjectFromGUID = function(g)
            return (g == "unitcard" and unit_card)
                or (g == "relic_card" and relic)
                or (g == "shield_card" and shield)
                or nil
        end
        return rec
    end

    local function near(a, b)
        return math.abs(a - b) < 1e-6
    end

    before_each(function()
        _tts_mock.snapshot()
        State.init()
        real_get = _G.getObjectFromGUID
    end)

    after_each(function()
        _G.getObjectFromGUID = real_get
        _tts_mock.restore()
    end)

    describe("Bridge.attach_relic_to_unit", function()
        it("lifts a unit card that rests on the mat, and sends the relic to the mat under it", function()
            local rec = seat("player1", MAT_Y, { "Everlasting Heart" })

            assert.is_true(Bridge.attach_relic_to_unit("relic_card", "u1"))

            assert.are.equal(1, #rec.lifts, "the unit card is lifted once")
            assert.is_true(near(rec.lifts[1].y, MAT_Y + Bridge.RELIC_ATTACH_Y_OFFSET))
            assert.are.equal(-9, rec.lifts[1].x)
            assert.are.equal(-19.5, rec.lifts[1].z)
            assert.are.equal(true, rec.locks[#rec.locks], "and left locked")
            assert.are.equal(1, #rec.smooth)
            assert.is_true(near(rec.smooth[1].y, MAT_Y), "the relic's target is the mat, not under it")
            assert.is_true(near(rec.smooth[1].z, -19.5 - Bridge.RELIC_ATTACH_Z_OFFSET))
        end)

        it("does not lift a unit card that is already off the mat", function()
            local rec = seat("player1", 1.05, { "Everlasting Heart" })

            Bridge.attach_relic_to_unit("relic_card", "u1")

            assert.are.equal(0, #rec.lifts)
            assert.is_true(near(rec.smooth[1].y, 1.05 - Bridge.RELIC_ATTACH_Y_OFFSET))
        end)

        it("docks a relic claimed AFTER an item one dock further in, not on the item", function()
            local rec = seat("player1", 1.014, { "Great Shield", "Everlasting Heart" }, { "shield_card", "" })

            Bridge.attach_relic_to_unit("relic_card", "u1")

            assert.is_true(near(rec.smooth[1].z, -19.5 - (Bridge.RELIC_ATTACH_Z_OFFSET - Bridge.DOCK_PITCH)))
        end)

        -- Measured live with both cards sent to mat height: the relic came to rest propped on the item, tilted
        -- 18 degrees at y = 1.26; sent an inch further out it was pushed into the table's rim (y = 0.779, hidden).
        it("makes a staircase of two docks: the item on the mat, the relic a step up, the unit card two", function()
            local step = Bridge.RELIC_ATTACH_Y_OFFSET
            local rec = seat("player1", MAT_Y + step, { "Great Shield", "Everlasting Heart" }, { "shield_card", "" })

            Bridge.attach_relic_to_unit("relic_card", "u1")

            assert.are.equal(1, #rec.lifts)
            assert.is_true(near(rec.lifts[1].y, Bridge.DOCK_FLOOR_Y + 2 * step), "the unit card stands two steps up")
            assert.are.equal(0, #rec.raised, "the docked item stays where it lies, on the mat")
            assert.is_true(
                near(rec.smooth[1].y, Bridge.DOCK_FLOOR_Y + step),
                "the relic lies one step up, over the item"
            )
            assert.is_true(near(rec.smooth[1].z, -19.5 - 1.5), "an inch NEARER the unit card: the rim is at 4.25")
        end)

        it("raises nothing when the unit card already stands high enough for two docks", function()
            local rec = seat("player1", 1.2, { "Great Shield", "Everlasting Heart" }, { "shield_card", "" })

            Bridge.attach_relic_to_unit("relic_card", "u1")

            assert.are.equal(0, #rec.lifts)
            assert.are.equal(0, #rec.raised)
            assert.is_true(near(rec.smooth[1].y, 1.2 - Bridge.RELIC_ATTACH_Y_OFFSET))
        end)

        it("docks a relic that holds the first slot at the first dock", function()
            local rec = seat("player1", 1.014, { "Everlasting Heart", "Great Shield" }, { "", "shield_card" })

            Bridge.attach_relic_to_unit("relic_card", "u1")

            assert.is_true(near(rec.smooth[1].z, -19.5 - Bridge.RELIC_ATTACH_Z_OFFSET))
        end)

        it("slides toward +z for player2", function()
            local rec = seat("player2", 1.014, { "Great Shield", "Everlasting Heart" }, { "shield_card", "" })

            Bridge.attach_relic_to_unit("relic_card", "u1")

            assert.is_true(near(rec.smooth[1].z, 19.5 + Bridge.RELIC_ATTACH_Z_OFFSET - Bridge.DOCK_PITCH))
        end)

        it("uses the first dock when the relic's slot could not be bound", function()
            -- "relic slot full": the name never entered unit.attachments
            local rec = seat("player1", 1.014, { "Great Shield" }, { "shield_card" })

            Bridge.attach_relic_to_unit("relic_card", "u1")

            assert.is_true(near(rec.smooth[1].z, -19.5 - Bridge.RELIC_ATTACH_Z_OFFSET))
        end)
    end)

    describe("Bridge._compute_attachment_target", function()
        it("lifts a unit card that rests on the mat, and answers the mat as the dock", function()
            local rec = seat("player1", MAT_Y, { "Great Shield" })

            local slot = Bridge._compute_attachment_target("u1")

            assert.are.equal(1, #rec.lifts)
            assert.is_true(near(rec.lifts[1].y, MAT_Y + Bridge.RELIC_ATTACH_Y_OFFSET))
            assert.are.equal(true, rec.locks[#rec.locks])
            assert.is_true(near(slot.target.y, MAT_Y))

            local again = Bridge._compute_attachment_target("u1")
            assert.are.equal(1, #rec.lifts, "once: the lifted card reads above the rest height")
            assert.is_true(near(again.target.y, MAT_Y))
        end)

        it("leaves a unit card that is off the mat where it is", function()
            local rec = seat("player1", 1.05, { "Great Shield" })

            local slot = Bridge._compute_attachment_target("u1")

            assert.are.equal(0, #rec.lifts)
            assert.is_true(near(slot.target.y, 1.05 - Bridge.RELIC_ATTACH_Y_OFFSET))
        end)
    end)
end)

describe("S99 -- Bridge.dock_offset", function()
    local step, out = 0.05, 2.5
    local cases = {
        -- count, index, drop (steps under the unit card), slide
        { 1, 1, 1, out },
        { 2, 1, 2, out },
        { 2, 2, 1, out - 1.0 },
        { 3, 1, 3, out },
        { 3, 2, 2, out - 1.0 },
        { 3, 3, 1, out - 2.0 },
    }
    for _, c in ipairs(cases) do
        it(string.format("dock %d of %d", c[2], c[1]), function()
            local drop, slide = Bridge.dock_offset(c[1], c[2])
            assert.is_true(math.abs(drop - c[3] * step) < 1e-9)
            assert.is_true(math.abs(slide - c[4]) < 1e-9)
        end)
    end

    it(
        "never sends a card further out than the first dock (the rim is 3.75 behind the row, a card 3.5 long)",
        function()
            for count = 1, 3 do
                for index = 1, count do
                    local _, slide = Bridge.dock_offset(count, index)
                    assert.is_true(slide + 1.75 <= 4.25 + 1e-9)
                end
            end
        end
    )
end)
