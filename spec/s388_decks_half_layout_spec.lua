-- S388 (owner's third look, item 3): a Decks half's rows are bigger and breathe. The deck source icons (and the
-- Hard opponent's style pills, kept level with them) are larger, with clearly more room between the Seeker's name
-- row, the icon row and the count line; the card wall then takes what is left above READY: 8 cards a row, 4 rows,
-- cards in a card's proportions (lua/decks_ui.lua geometry constants).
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

local function attr(tag, name)
    return tag and tag:match("%s" .. name .. '="([^"]*)"')
end

local function tag_of(xml, kind, id)
    return xml:match("<" .. kind .. ' id="' .. id .. '"[^>]*>')
end

local function box(tag)
    local x, y = attr(tag, "offsetXY"):match("^(%-?%d+) %-(%d+)$")
    return { x = tonumber(x), y = tonumber(y), w = tonumber(attr(tag, "width")), h = tonumber(attr(tag, "height")) }
end

describe("S388 L: a Decks half's layout", function()
    local xml = D.get_xml()

    it("L1. bigger icons: the ring about 1.4x the old 60 px, its picture window and labels grown with it", function()
        local ring = box(tag_of(xml, "Panel", "engineDecksIconRing_Red_1"))
        assert.is_true(ring.w >= 80 and ring.w == ring.h, "ring " .. ring.w)
        assert.are.equal(ring.w - 14, D.ICON_WIN.engineDecks)
        local label = tag_of(xml, "Text", "engineDecksIconLabel_Red_1")
        assert.is_true(tonumber(attr(label, "fontSize")) >= 15)
        local glyph = tag_of(xml, "Text", "engineDecksIconGlyph_Red_1")
        assert.is_true(tonumber(attr(glyph, "fontSize")) >= 28)
    end)

    it("L2. clearly more room: name row, header, icon row, labels, link row, count line, wall, footer", function()
        local ring = box(tag_of(xml, "Panel", "engineDecksIconRing_Red_1"))
        local label = box(tag_of(xml, "Text", "engineDecksIconLabel_Red_1"))
        local head = box(tag_of(xml, "Text", "engineDecksRowHead_Red"))
        local hint = box(tag_of(xml, "Text", "engineDecksHint_Red"))
        local custom = box(tag_of(xml, "Panel", "engineDecksCustom_Red"))
        local count = box(tag_of(xml, "Text", "engineDecksCount_Red"))
        local ready = box(tag_of(xml, "Button", "engineDecksReady_Red"))
        -- the portrait ends at 74 (12 + 60 + its 2 px frame): the icon row starts well below it (was 4 px)
        assert.is_true(ring.y - 74 >= 14, "name row to icons: " .. (ring.y - 74))
        -- the row's header sits in that gap, under the hint, above the ring
        assert.is_true(head.y >= hint.y + hint.h and head.y + head.h <= ring.y)
        -- AMENDED (owner, sixth look: it touched the portrait live): a clear gap under the portrait (60 px at y 12,
        -- so its bottom is 72) and its own gap above the icon ring
        assert.is_true(head.y - 72 >= 10, "portrait to header: " .. (head.y - 72))
        assert.is_true(ring.y - (head.y + head.h) >= 6, "header to icons: " .. (ring.y - (head.y + head.h)))
        assert.is_true(label.y >= ring.y + ring.h)
        assert.is_true(custom.y - (label.y + label.h) >= 6)
        assert.is_true(count.y >= custom.y + custom.h)
        assert.is_true(D.WALL_Y >= count.y + count.h)
        -- the wall's 4 rows end above the footer
        local wall_end = D.WALL_Y + 4 * D.CARD_H + 3 * D.CARD_GAP
        assert.is_true(wall_end <= ready.y, "wall ends at " .. wall_end)
        assert.is_true(ready.y - wall_end <= 12, "room left unused above READY: " .. (ready.y - wall_end))
    end)

    it("L3. the wall: 8 to a row inside the half, centred, cards in the 78 x 109 proportions", function()
        local w = D.COLS * D.CARD_W + (D.COLS - 1) * D.CARD_GAP
        assert.is_true(D.WALL_X >= 14 and D.WALL_X + w <= D.HALF_W - 14)
        assert.is_true(math.abs(D.WALL_X - (D.HALF_W - D.WALL_X - w)) <= 1, "not centred")
        assert.is_true(math.abs(D.CARD_W / D.CARD_H - 78 / 109) < 0.02)
        assert.are.equal(8, D.COLS)
        assert.are.equal(32, D.SLOTS)
        local first = box(tag_of(xml, "Panel", "engineDecksCard_Red_1"))
        assert.are.same({ D.WALL_X, D.WALL_Y, D.CARD_W, D.CARD_H }, { first.x, first.y, first.w, first.h })
        local cover = box(tag_of(xml, "Panel", "engineDecksHidden_Red"))
        assert.are.same({ D.WALL_X, D.WALL_Y, w }, { cover.x, cover.y, cover.w })
    end)

    it(
        "L4. the style pills: taller, larger text, level with the icon ring; the description where the labels are",
        function()
            local ring = box(tag_of(xml, "Panel", "engineDecksIconRing_Red_1"))
            local label = box(tag_of(xml, "Text", "engineDecksIconLabel_Red_1"))
            local ptag = tag_of(xml, "Button", "engineDecksStyle_Red_1")
            local pill = box(ptag)
            assert.is_true(pill.h >= 50)
            assert.is_true(tonumber(attr(ptag, "fontSize")) >= 18)
            assert.is_true(math.abs((pill.y + pill.h / 2) - (ring.y + ring.h / 2)) <= 1)
            local dtag = tag_of(xml, "Text", "engineDecksStyleDesc_Red")
            assert.are.equal(label.y, box(dtag).y)
            assert.is_true(tonumber(attr(dtag, "fontSize")) >= 14)
            assert.is_true(box(dtag).y + box(dtag).h <= box(tag_of(xml, "Panel", "engineDecksCustom_Red")).y)
        end
    )

    it("L5. both halves are laid out alike", function()
        local ids = { "IconRing_%s_2", "IconLabel_%s_3", "RowHead_%s", "Style_%s_2", "Count_%s", "Card_%s_32" }
        for _, id in ipairs(ids) do
            local r = xml:match('<%a+ id="engineDecks' .. id:format("Red") .. '"[^>]*>')
            local b = xml:match('<%a+ id="engineDecks' .. id:format("Blue") .. '"[^>]*>')
            assert.are.equal(attr(r, "offsetXY"), attr(b, "offsetXY"), id)
        end
    end)
end)
