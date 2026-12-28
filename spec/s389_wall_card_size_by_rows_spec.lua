-- S389 (owner, fourth look follow-up): a half's wall card size follows the rows its deck needs. Up to 24 distinct
-- cards (3 rows): the largest card that fits 8 to a row in the half's width and 3 rows in the wall's height; 25 to
-- 32 (4 rows): S388's size. Each half sizes on its own; both walls keep the same top. The slots, the hidden-deck
-- cover and the zoom (lift, magnifier, full-size card) follow the size in use (lua/decks_ui.lua).
require("spec.tts_mock")
require("lua.config")
require("lua.cards")
require("lua.card_id_map_overrides")
require("lua.state")
require("lua.events")
require("lua.phases")
require("lua.ui")
require("lua.setup")
require("lua.effects.registry")
require("lua.bridge")
require("lua.data.card_spawn_db")
require("lua.data.deck_lists")
require("lua.deck_build")
require("lua.loading")
require("lua.decks_ui")

local D = DecksUI
local writes

local function record()
    writes = {}
    rawset(UI, "setAttribute", function(id, attr, value)
        writes[id .. "." .. attr] = value
    end)
end

before_each(function()
    _tts_mock.snapshot()
    State.init()
    State.bot_players = {}
    State.remote_players = {}
    State.hot_seat = true
    record()
    Setup.confirm_decks = function()
        return true
    end
    D.reset()
end)

after_each(function()
    D.reset()
    _tts_mock.restore()
end)

---n fake wall entries (all with a face).
local function fake(n)
    local out = {}
    local face = DeckBuild.lists_for("sigrith").official.entries[1].face
    for i = 1, n do
        out[i] = { name = "c" .. i, count = 1, card_type = "unit", face = face }
    end
    return out
end

local function open_with(red_n, blue_n)
    local real = D.entries_of
    D.entries_of = function(side)
        return fake(side == "red" and red_n or blue_n)
    end
    D.open({ red = "sigrith", blue = "thundersteps" })
    return function()
        D.entries_of = real
    end
end

describe("S389 S: the two card sizes", function()
    -- AMENDED (owner, sixth look): three sizes now; S1 is the 8-a-row pair (19..24 and 25..32), S2 the new six
    it("S1. 19-24: the true largest card for 8 a row and 3 rows; 25-32: S388's 71 x 99", function()
        local big, small = D.card_size_for(24), D.card_size_for(25)
        assert.are.equal(8, big.cols)
        assert.are.equal(8, small.cols)
        assert.are.same(big, D.card_size_for(19))
        assert.are.same({ D.CARD_W, D.CARD_H }, { small.w, small.h })
        assert.are.equal(3, big.rows)
        assert.are.equal(4, small.rows)
        local avail_w = D.HALF_W - 28
        local avail_h = D.WALL_BOTTOM - D.WALL_Y
        -- fits
        assert.is_true(8 * big.w + 7 * D.CARD_GAP <= avail_w)
        assert.is_true(3 * big.h + 2 * D.CARD_GAP <= avail_h)
        -- the largest: one pixel wider (in card proportions) no longer fits
        local w1 = big.w + 1
        local h1 = math.floor(w1 * 109 / 78 + 0.5)
        assert.is_false(8 * w1 + 7 * D.CARD_GAP <= avail_w and 3 * h1 + 2 * D.CARD_GAP <= avail_h)
        assert.is_true(math.abs(big.w / big.h - 78 / 109) < 0.02)
        assert.is_true(big.w > small.w)
        -- centred
        assert.are.equal(math.floor((D.HALF_W - (8 * big.w + 7 * D.CARD_GAP)) / 2), big.x)
    end)

    it("S2. up to 18: six to a row, the true largest card for 6 across and 3 rows (height-capped here)", function()
        local six = D.card_size_for(18)
        assert.are.same(six, D.card_size_for(0))
        assert.are.equal(6, six.cols)
        assert.are.equal(3, six.rows)
        local avail_w = D.HALF_W - 28
        local avail_h = D.WALL_BOTTOM - D.WALL_Y
        assert.is_true(6 * six.w + 5 * D.CARD_GAP <= avail_w)
        assert.is_true(3 * six.h + 2 * D.CARD_GAP <= avail_h)
        local w1 = six.w + 1
        local h1 = math.floor(w1 * 109 / 78 + 0.5)
        assert.is_false(6 * w1 + 5 * D.CARD_GAP <= avail_w and 3 * h1 + 2 * D.CARD_GAP <= avail_h)
        assert.is_true(math.abs(six.w / six.h - 78 / 109) < 0.02)
        assert.is_true(six.w > D.card_size_for(19).w)
        assert.are.equal(math.floor((D.HALF_W - (6 * six.w + 5 * D.CARD_GAP)) / 2), six.x)
    end)
end)

describe("S389 P: the painting", function()
    -- AMENDED (sixth look): 20 cards for the 8-a-row large size (18 is six to a row now: P3)
    it("P1. a 3-row half paints the large cards; a 4-row half the small; both walls start at WALL_Y", function()
        local undo = open_with(20, 30)
        local big, small = D.card_size_for(20), D.card_size_for(30)
        assert.are.equal(string.format("%d -%d", big.x, D.WALL_Y), writes["engineDecksCard_Red_1.offsetXY"])
        assert.are.equal(tostring(big.w), writes["engineDecksCard_Red_1.width"])
        assert.are.equal(tostring(big.h), writes["engineDecksCard_Red_1.height"])
        assert.are.equal(tostring(big.w), writes["engineDecksCardMask_Red_1.width"])
        assert.are.equal(tostring(big.w), writes["engineDecksCardEdge_Red_1.width"])
        -- slot 9 opens the second row
        assert.are.equal(
            string.format("%d -%d", big.x, D.WALL_Y + big.h + D.CARD_GAP),
            writes["engineDecksCard_Red_9.offsetXY"]
        )
        assert.are.equal(string.format("%d -%d", small.x, D.WALL_Y), writes["engineDecksCard_Blue_1.offsetXY"])
        assert.are.equal(tostring(small.h), writes["engineDecksCard_Blue_1.height"])
        -- the picture is cut for the size in use
        local face = DeckBuild.lists_for("sigrith").official.entries[1].face
        assert.are.equal(tostring(face.cols * big.w), writes["engineDecksCardImg_Red_1.width"])
        assert.are.equal(tostring(face.cols * small.w), writes["engineDecksCardImg_Blue_1.width"])
        undo()
    end)

    it("P2. a half whose deck changes rows changes size; the hidden-deck cover follows", function()
        local undo = open_with(18, 18)
        undo()
        local real = D.entries_of
        D.entries_of = function()
            return fake(28)
        end
        D.paint_side("red")
        D.entries_of = real
        local small = D.card_size_for(28)
        assert.are.equal(tostring(small.w), writes["engineDecksCard_Red_1.width"])
        assert.are.equal(string.format("%d -%d", small.x, D.WALL_Y), writes["engineDecksHidden_Red.offsetXY"])
        assert.are.equal(tostring(8 * small.w + 7 * D.CARD_GAP), writes["engineDecksHidden_Red.width"])
        assert.are.equal(tostring(4 * small.h + 3 * D.CARD_GAP), writes["engineDecksHidden_Red.height"])
    end)
end)

describe("S389 P6: six to a row", function()
    it(
        "P3. an 18-card half: six to a row, slot 7 opens the second row; the cover is six wide and three high",
        function()
            local undo = open_with(18, 30)
            local six = D.card_size_for(18)
            assert.are.equal(string.format("%d -%d", six.x, D.WALL_Y), writes["engineDecksCard_Red_1.offsetXY"])
            assert.are.equal(
                string.format("%d -%d", six.x, D.WALL_Y + six.h + D.CARD_GAP),
                writes["engineDecksCard_Red_7.offsetXY"]
            )
            assert.are.equal(tostring(six.w), writes["engineDecksCard_Red_7.width"])
            assert.are.equal(tostring(6 * six.w + 5 * D.CARD_GAP), writes["engineDecksHidden_Red.width"])
            assert.are.equal(tostring(3 * six.h + 2 * D.CARD_GAP), writes["engineDecksHidden_Red.height"])
            undo()
        end
    )
end)

describe("S389 Z: the zoom follows the size in use", function()
    local function check_side(side, n)
        local sz = D.card_size_for(n)
        for i = 1, n do
            local card = D.card_rect(side, i)
            local col, row = (i - 1) % sz.cols, math.floor((i - 1) / sz.cols)
            assert.are.same({
                D.HALF_X[side] + sz.x + col * (sz.w + D.CARD_GAP),
                D.HALF_Y + D.WALL_Y + row * (sz.h + D.CARD_GAP),
                sz.w,
                sz.h,
            }, { card.x, card.y, card.w, card.h }, side .. i)
            local lift = D.lift_rect(side, i)
            assert.are.equal(math.floor(sz.w * D.LIFT_SCALE + 0.5) + 6, lift.w)
            assert.is_true(lift.x >= D.HALF_X[side] and lift.x + lift.w <= D.HALF_X[side] + D.HALF_W)
            local mx, my = D.mag_xy(side, i)
            -- AMENDED 2026-12-28 (owner): the magnifier sits in the LIFTED card's top-right corner (S386 G1), not the
            -- small card's
            assert.is_true(mx >= lift.x and mx + D.MAG <= lift.x + lift.w and my >= lift.y)
            local bx, by = D.big_xy(side, i)
            local apart = bx >= card.x + card.w or bx + D.BIG_W + 6 <= card.x or by >= card.y + card.h
            assert.is_true(apart, side .. i .. " full card over the card")
            assert.is_true(bx >= D.HALF_X[side] and bx + D.BIG_W + 6 <= D.HALF_X[side] + D.HALF_W, side .. i)
        end
    end

    it("Z1. 3 rows (large cards) and 4 rows (small cards), each half on its own", function()
        local undo = open_with(24, 32)
        check_side("red", 24)
        check_side("blue", 32)
        undo()
    end)

    it(
        "Z1b. six to a row (the largest cards), either half: every slot, the full card beside it inside the half",
        function()
            local undo = open_with(18, 18)
            check_side("red", 18)
            check_side("blue", 18)
            undo()
        end
    )

    it("Z2. the lift panel is sized for the card it lifts", function()
        local undo = open_with(18, 30)
        D.hover("red", "engineDecksCard_Red_2", true, "Red")
        local lift = D.lift_rect("red", 2)
        assert.are.equal(tostring(lift.w), writes["engineDecksLift_All.width"])
        assert.are.equal(tostring(lift.h), writes["engineDecksLift_All.height"])
        assert.are.equal(tostring(lift.w - 6), writes["engineDecksLiftMask_All.width"])
        D.hover("red", "engineDecksCard_Red_2", false, "Red")
        D.hover("blue", "engineDecksCard_Blue_2", true, "Red")
        assert.are.equal(tostring(D.lift_rect("blue", 2).w), writes["engineDecksLift_All.width"])
        undo()
    end)
end)
