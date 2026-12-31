-- S415 (owner, 2026-12-30: "The counters card wall should be scrollable if it doesnt fit, right? We have to show full
-- deck"): both Deck Workshop walls (lua/analyser_ui.lua) show EVERY distinct card of their deck. A wall declares
-- A.WALL_SLOTS slots (a deck's most distinct cards, DeckBuild.DECK_SIZE_MAX all singles, in whole rows) inside a
-- VerticalScrollView whose rectangle is the wall's rectangle of before (A.SLOTS / A.SLOTS_COUNTER slots shown). A deck
-- that fits looks and zooms as before; a deck with more distinct cards scrolls (its content grows by whole rows), its
-- enlarged card is placed independent of the slot's row (Lua cannot read the scroll position) and it has no lift.
-- Real modules and real card data throughout (WorkshopBuild's pools).
require("spec.tts_mock")
require("lua.config")
require("lua.cards")
require("lua.card_id_map_overrides")
require("lua.state")
require("lua.events")
require("lua.phases")
require("lua.ui")
require("lua.setup")
require("lua.data.card_spawn_db")
require("lua.data.deck_lists")
require("lua.data.workshop_data")
require("lua.deck_build")
require("lua.workshop_build")
require("lua.workshop_analysis")
require("lua.workshop_counter")
require("lua.loading")
require("lua.decks_ui")
require("lua.analyser_ui")

local A = AnalyserUI

-- AMENDED S416 (owner, 2026-12-30): the analysis and the counter start on "Analyse deck & build counter"
-- (A.analyse), no longer on every change of your deck. These tests press it after each change of the deck in use
-- (A._deck_changed), which is what the screen did by itself before; the button's own flow is s416's.
local s416_deck_changed = A._deck_changed
local function s416_press_after_change()
    A._deck_changed = function()
        s416_deck_changed()
        A.analyse(nil)
    end
end
local D = DecksUI
local W = WorkshopBuild

local writes
local saved = {}

local function stub(tbl, key, fn)
    table.insert(saved, { tbl = tbl, key = key, val = rawget(tbl, key) })
    rawset(tbl, key, fn)
end

local function record()
    writes = {}
    rawset(UI, "setAttribute", function(id, attr, value)
        writes[id .. "." .. attr] = value
    end)
end

---The last value a repaint wrote (DecksUI._paint skips a write of the value already held).
local function painted(id, attr)
    return D._written[id .. "." .. attr]
end

before_each(function()
    s416_press_after_change() -- AMENDED S416
    _tts_mock.snapshot()
    State.init()
    State.bot_players = {}
    State.remote_players = {}
    State.hot_seat = true
    UI_Engine.landing_open = true
    stub(_G, "printToAll", function() end)
    stub(_G, "AgentLink", nil)
    record()
    D.reset()
    A.close(true)
    A.reset()
end)

after_each(function()
    A._deck_changed = s416_deck_changed -- AMENDED S416
    A.close(true)
    A.reset()
    D.reset()
    for i = #saved, 1, -1 do
        rawset(saved[i].tbl, saved[i].key, saved[i].val)
    end
    saved = {}
    _tts_mock.restore()
end)

local function attr(tag, name)
    return tag:match(" " .. name .. '="([^"]*)"')
end

local function tag_of(xml, id)
    local t = xml:match('<%a+ id="' .. id .. '"[^>]*>')
    assert.is_truthy(t, id)
    return t
end

local function rect(tag)
    local x, y = tag:match('offsetXY="(%-?%d+) %-(%d+)"')
    return {
        x = tonumber(x),
        y = tonumber(y),
        w = tonumber(attr(tag, "width")),
        h = tonumber(attr(tag, "height")),
    }
end

---A real legal list for `seeker`: `n` different cards, one copy each, from its own pools (basic, then elite, then
---unique).
local function singles(seeker, n)
    local cards, k = {}, 0
    for _, rank in ipairs({ "basic", "elite", "unique" }) do
        for _, e in ipairs(W.pool(seeker, rank)) do
            if k < n then
                cards[e.name] = 1
                k = k + 1
            end
        end
    end
    assert.are.equal(n, k, seeker .. ": its pools hold fewer than " .. n .. " cards")
    local ok, lines = W.check(seeker, cards)
    assert.is_true(ok, table.concat(lines, "; "))
    return cards
end

---A real legal list of `n` different basic cards, two copies each (2n cards).
local function doubles(seeker, n)
    local cards = {}
    local pool = W.pool(seeker, "basic")
    assert.is_true(#pool >= n)
    for k = 1, n do
        cards[pool[k].name] = 2
    end
    local ok, lines = W.check(seeker, cards)
    assert.is_true(ok, table.concat(lines, "; "))
    return cards
end

local function use_mine(seeker, cards)
    A.open("Red")
    assert.is_true(A.apply_import({
        seeker_name = DECK_LISTS[seeker].seeker,
        seeker_key = seeker,
        cards = DeckBuild.copy_cards(cards),
        unknown = {},
        faces = {},
    }, nil, nil))
end

local function use_counter(seeker, cards)
    assert.is_true((A.set_built_counter({ seeker = seeker, cards = cards, why = { "w" } }, true)))
    assert.are.equal("built", A.choice_of("counter").kind)
end

local STEP = A.CARD_H + A.CARD_GAP

---Today's (S414) wall rectangles in column pixels: yours five rows from (19, 264), the counter's four from (19, 396).
local TODAY = {
    mine = { x = 19, y = 264, w = 422, h = 410 },
    counter = { x = 19, y = 396, w = 422, h = 327 },
}

---Today's enlarged-card place (A.big_xy before S415: beside the slot, level with its row).
local function today_big(side, i)
    local half = A.PANEL_W / 2
    local area = (side == "mine") and { l = 8, r = half, t = 8, b = A.PANEL_H - 8 }
        or { l = half, r = A.PANEL_W - 8, t = 8, b = A.PANEL_H - 8 }
    return D.big_offset(A.card_rect(side, i), area, D.BIG_W + 6, D.BIG_H + 6)
end

local function content_h(rows)
    return rows * A.CARD_H + (rows - 1) * A.CARD_GAP
end

-- =====================================================================================================================
describe("S415 X: the declared walls", function()
    it("X1. capacity: a deck's most distinct cards in whole rows, the same for both walls", function()
        local max = DeckBuild.DECK_SIZE_MAX
        assert.are.equal(50, max)
        assert.are.equal(math.ceil(max / A.COLS) * A.COLS, A.WALL_SLOTS)
        assert.are.equal(56, A.WALL_SLOTS)
        assert.are.equal(A.WALL_SLOTS, A.slots("mine"))
        assert.are.equal(A.WALL_SLOTS, A.slots("counter"))
        -- what each wall SHOWS without a scroll is unchanged
        assert.are.equal(35, A.shown_slots("mine"))
        assert.are.equal(28, A.shown_slots("counter"))
    end)

    it(
        "X2. each wall's scroll view: today's rectangle; its content as high as the wall shows; every slot in it",
        function()
            local xml = A.get_xml()
            assert.is_nil(xml:find("[\128-\255]"))
            for side, cap in pairs(A.CAPS) do
                local sv = tag_of(xml, "engineAnalyserWallScroll_" .. cap)
                assert.is_truthy(sv:find("^<VerticalScrollView "), cap)
                assert.are.equal("AutoHide", attr(sv, "verticalScrollbarVisibility"))
                assert.are.equal("Clamped", attr(sv, "movementType"))
                assert.are.same(TODAY[side], rect(sv), cap)
                assert.are.same(TODAY[side], A.wall_rect(side), cap)
                -- the scroll view sits in the wall's panel (its active / visibility writes still cover it)
                local wall_at = xml:find('<Panel id="engineAnalyserWall_' .. cap .. '"', 1, true)
                local sv_at = xml:find('id="engineAnalyserWallScroll_' .. cap .. '"', 1, true)
                local lay_at = xml:find('id="engineAnalyserWallLay_' .. cap .. '"', 1, true)
                assert.is_true(wall_at < sv_at and sv_at < lay_at, cap)
                local lay = tag_of(xml, "engineAnalyserWallLay_" .. cap)
                assert.are.equal(TODAY[side].h, tonumber(attr(lay, "height")), cap)
                assert.are.equal(TODAY[side].w, tonumber(attr(lay, "width")), cap)
                -- the slots: all A.WALL_SLOTS inside the content panel, at their place in it, with their handlers
                local close = xml:find("</VerticalScrollView>", lay_at, true)
                for i = 1, A.WALL_SLOTS do
                    local id = "engineAnalyserCard_" .. cap .. "_" .. i
                    local at = xml:find('id="' .. id .. '"', 1, true)
                    assert.is_true(at ~= nil and at > lay_at and at < close, id)
                    local t = tag_of(xml, id)
                    local r = rect(t)
                    assert.are.same({
                        x = ((i - 1) % A.COLS) * (A.CARD_W + A.CARD_GAP),
                        y = math.floor((i - 1) / A.COLS) * STEP,
                        w = A.CARD_W,
                        h = A.CARD_H,
                    }, r, id)
                    assert.are.equal("false", attr(t, "active"))
                    assert.are.equal("onAnalyserCardHover_" .. cap, attr(t, "onMouseEnter"))
                    assert.are.equal("onAnalyserCardHoverEnd_" .. cap, attr(t, "onMouseExit"))
                    assert.are.equal("onAnalyserCardClick_" .. cap, attr(t, "onClick"))
                end
                assert.is_nil(xml:find('id="engineAnalyserCard_' .. cap .. "_" .. (A.WALL_SLOTS + 1) .. '"', 1, true))
            end
            -- the counter's wall block (S412's rows) is the scroll view's rectangle
            local wall = A.counter_blocks()[6]
            assert.are.equal("wall", wall.name)
            assert.are.same(TODAY.counter, { x = wall.x, y = wall.y, w = wall.w, h = wall.h })
        end
    )
end)

-- =====================================================================================================================
describe("S415 F: a deck that fits its wall: as before", function()
    it("F1. your wall, 30 different cards: all painted, no scroll, today's zoom (lift, then the big card)", function()
        local cards = singles("sigrith", 30)
        use_mine("sigrith", cards)
        local entries = A.sides.mine.entries
        assert.are.equal(30, #entries)
        for i = 1, A.WALL_SLOTS do
            assert.are.equal(i <= 30 and "true" or "false", painted("engineAnalyserCard_Mine_" .. i, "active"), i)
        end
        assert.is_false(A.wall_scrolls("mine"))
        assert.are.equal(tostring(TODAY.mine.h), painted("engineAnalyserWallLay_Mine", "height"))
        assert.are.equal(tostring(TODAY.mine.w), painted("engineAnalyserWallScroll_Mine", "width"))
        assert.are.equal("false", painted("engineAnalyserWallMore_Mine", "active"))
        for i = 1, 30 do
            local x, y = A.big_xy("mine", i)
            local tx, ty = today_big("mine", i)
            assert.are.same({ tx, ty }, { x, y }, i)
        end
        record()
        assert.is_true(A.hover("mine", "engineAnalyserCard_Mine_30", true, "Red"))
        assert.are.equal("true", writes["engineAnalyserLift_All.active"])
        assert.is_true(A.click_card("mine", "engineAnalyserCard_Mine_30", "Red"))
        local tx, ty = today_big("mine", 30)
        assert.are.equal(string.format("%d -%d", tx, ty), writes["engineAnalyserBig_All.offsetXY"])
    end)

    it("F2. the counter's wall, 15 different cards: no scroll, today's zoom", function()
        use_mine("sigrith", singles("sigrith", 30))
        use_counter("thundersteps", doubles("thundersteps", 15))
        assert.are.equal(15, #A.sides.counter.entries)
        assert.is_false(A.wall_scrolls("counter"))
        assert.are.equal(tostring(TODAY.counter.h), painted("engineAnalyserWallLay_Counter", "height"))
        assert.are.equal(tostring(TODAY.counter.w), painted("engineAnalyserWallScroll_Counter", "width"))
        for i = 1, 15 do
            local x, y = A.big_xy("counter", i)
            local tx, ty = today_big("counter", i)
            assert.are.same({ tx, ty }, { x, y }, i)
        end
        record()
        assert.is_true(A.hover("counter", "engineAnalyserCard_Counter_15", true, "Red"))
        assert.are.equal("true", writes["engineAnalyserLift_All.active"])
    end)
end)

-- =====================================================================================================================
describe("S415 S: a deck with more distinct cards than its wall shows: it scrolls", function()
    local function check_scrolling(side, n)
        local cap = A.CAPS[side]
        local entries = A.sides[side].entries
        assert.are.equal(n, #entries)
        assert.is_true(n > A.shown_slots(side))
        assert.is_true(A.wall_scrolls(side))
        -- every card in a slot of its own
        for i = 1, A.WALL_SLOTS do
            local id = cap .. "_" .. i
            assert.are.equal(i <= n and "true" or "false", painted("engineAnalyserCard_" .. id, "active"), id)
            if i <= n then
                assert.are.equal(entries[i].face.url, painted("engineAnalyserCardImg_" .. id, "image"), id)
                assert.are.equal(tostring(entries[i].count), painted("engineAnalyserCardN_" .. id, "text"), id)
            end
        end
        -- the content grows by whole rows; the view keeps its rectangle (a gutter for the bar at its right)
        local rows = math.ceil(n / A.COLS)
        local shown_rows = A.shown_slots(side) / A.COLS
        assert.are.equal(content_h(rows), tonumber(painted("engineAnalyserWallLay_" .. cap, "height")))
        assert.are.equal(TODAY[side].h + (rows - shown_rows) * STEP, content_h(rows))
        -- (live 2026-12-30: no scrollbar, which cut the seventh column; a line under the wall says it scrolls)
        assert.are.equal(tostring(TODAY[side].w), painted("engineAnalyserWallScroll_" .. cap, "width"))
        assert.are.equal("true", painted("engineAnalyserWallMore_" .. cap, "active"))
        assert.is_truthy(A.get_xml():find('id="engineAnalyserWallScroll_' .. cap .. '"[^>]*noScrollbars="true"'))
        -- nothing "not shown" any more
        assert.is_nil(tostring(painted("engineAnalyserCount_" .. cap, "text")):find("not shown", 1, true))
        assert.are.equal(n, A.ZOOM_AT.count(side))
        -- the enlarged card: one height for every slot, centred on the wall's rectangle (inside the panel); beside
        -- the slot's column on its own half, as before
        local half = A.PANEL_W / 2
        local l, r = (side == "mine") and 0 or half, (side == "mine") and half or A.PANEL_W
        local bh = D.BIG_H + 6
        local want_y = math.floor(A.COL_Y + TODAY[side].y + (TODAY[side].h - bh) / 2 + 0.5)
        want_y = math.max(8, math.min(want_y, A.PANEL_H - 8 - bh))
        for i = 1, n do
            local x, y = A.big_xy(side, i)
            local tx = today_big(side, i)
            assert.are.equal(want_y, y, side .. " " .. i)
            assert.are.equal(tx, x, side .. " " .. i)
            assert.is_true(x >= l and x + D.BIG_W + 6 <= r, side .. " " .. i)
            local card = A.card_rect(side, i)
            assert.is_true(x >= card.x + card.w or x + D.BIG_W + 6 <= card.x, side .. " " .. i .. " covers its column")
        end
        -- a low slot no longer follows its (scrolled) row
        local _, y1 = A.big_xy(side, 1)
        local _, yn = A.big_xy(side, n)
        assert.are.equal(y1, yn)
        -- no lift (its place would be the unscrolled row); a click shows the big card there, a second one closes it
        local id = "engineAnalyserCard_" .. cap .. "_" .. n
        record()
        assert.is_false(A.hover(side, id, true, "Red"))
        assert.is_nil(writes["engineAnalyserLift_All.active"])
        assert.is_true(A.click_card(side, id, "Red"))
        assert.are.equal("true", writes["engineAnalyserBig_All.active"])
        local bx, by = A.big_xy(side, n)
        assert.are.equal(string.format("%d -%d", bx, by), writes["engineAnalyserBig_All.offsetXY"])
        record()
        A.click_card(side, id, "Red")
        assert.are.equal("false", writes["engineAnalyserBig_All.active"])
        assert.are_not.equal("true", writes["engineAnalyserLift_All.active"])
        A.hover(side, id, false, "Red")
    end

    it("S1. your wall, 50 different cards (a legal all-singles deck): every card, eight rows", function()
        use_mine("sigrith", singles("sigrith", 50))
        check_scrolling("mine", 50)
    end)

    it("S2. the counter's wall, 30 different cards: every card, five rows", function()
        use_mine("sigrith", singles("sigrith", 30))
        use_counter("thundersteps", singles("thundersteps", 30))
        check_scrolling("counter", 30)
    end)

    it("S3. the counter's wall, 50 different cards", function()
        use_mine("sigrith", singles("sigrith", 30))
        use_counter("thundersteps", singles("thundersteps", 50))
        check_scrolling("counter", 50)
    end)

    it("S4. back to a deck that fits: the content and the view are today's again", function()
        use_mine("sigrith", singles("sigrith", 50))
        assert.is_true(A.wall_scrolls("mine"))
        assert.is_true(A.apply_import({
            seeker_name = DECK_LISTS.sigrith.seeker,
            seeker_key = "sigrith",
            cards = doubles("sigrith", 15),
            unknown = {},
            faces = {},
        }, nil, nil))
        assert.is_false(A.wall_scrolls("mine"))
        assert.are.equal(tostring(TODAY.mine.h), painted("engineAnalyserWallLay_Mine", "height"))
        assert.are.equal(tostring(TODAY.mine.w), painted("engineAnalyserWallScroll_Mine", "width"))
        assert.are.equal("false", painted("engineAnalyserCard_Mine_16", "active"))
        local x, y = A.big_xy("mine", 15)
        assert.are.same({ today_big("mine", 15) }, { x, y })
    end)
end)
