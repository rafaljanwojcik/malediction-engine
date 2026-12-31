-- S381 (owner's review of the Decks screen recordings, item 2): a hovered wall card is enlarged on the SAME side as
-- the deck it belongs to, beside the hovered card (never over it) and inside the panel; the rest of that deck may be
-- covered. Before, the Decks screen put it over the OTHER half and the Deck Analyser over the middle column
-- (lua/decks_ui.lua D.big_offset / D.big_xy, lua/analyser_ui.lua A.big_xy).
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
require("lua.analyser_ui")

local D = DecksUI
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
local writes

local function record()
    writes = {}
    rawset(UI, "setAttribute", function(id, attr, value)
        writes[id .. "." .. attr] = value
    end)
end

before_each(function()
    s416_press_after_change() -- AMENDED S416
    _tts_mock.snapshot()
    State.init()
    State.bot_players = {}
    State.remote_players = {}
    State.hot_seat = true
    UI_Engine.landing_open = true
    record()
    Setup.confirm_decks = function()
        return true
    end
    D.reset()
    A.close(true)
    A.sides = {}
end)

after_each(function()
    A._deck_changed = s416_deck_changed -- AMENDED S416
    D.reset()
    A.close(true)
    A.sides = {}
    _tts_mock.restore()
end)

local BW, BH = D.BIG_W + 6, D.BIG_H + 6

---The big card's rectangle must: lie inside [l, r] x [0, panel_h]; not overlap the hovered card; sit beside it
---(share some of its rows: no far-away placement).
local function check(label, bx, by, card, l, r, panel_h)
    assert.is_true(bx >= l and bx + BW <= r, label .. ": leaves its side (x " .. bx .. ")")
    assert.is_true(by >= 0 and by + BH <= panel_h, label .. ": leaves the panel (y " .. by .. ")")
    local apart = bx >= card.x + card.w or bx + BW <= card.x or by >= card.y + card.h or by + BH <= card.y
    assert.is_true(apart, label .. ": covers the hovered card")
    assert.is_true(by < card.y + card.h and by + BH > card.y, label .. ": not beside the hovered card")
end

describe("S381 P: the placement rule", function()
    it("P1. to the right of the card when it fits its side, else to the left; level with the card's top", function()
        local card = { x = 100, y = 300, w = 80, h = 110 }
        local x, y = D.big_offset(card, { l = 0, r = 1000, t = 8, b = 822 }, BW, BH)
        assert.are.equal(100 + 80 + D.BIG_GAP, x)
        assert.are.equal(300, y)
        x = D.big_offset({ x = 600, y = 300, w = 80, h = 110 }, { l = 0, r = 800, t = 8, b = 822 }, BW, BH)
        assert.are.equal(600 - D.BIG_GAP - BW, x)
    end)

    it("P2. kept inside the panel's height: a low card's big card is lifted, still beside it", function()
        local card = { x = 100, y = 700, w = 80, h = 110 }
        local _, y = D.big_offset(card, { l = 0, r = 1000, t = 8, b = 822 }, BW, BH)
        assert.are.equal(822 - BH, y)
    end)
end)

describe("S381 D: the Decks screen", function()
    it("D1. every slot of either half: on its own half, inside the panel, beside the card, never over it", function()
        for _, side in ipairs({ "red", "blue" }) do
            for i = 1, D.SLOTS do
                local card = D.card_rect(side, i)
                local bx, by = D.big_xy(side, i)
                check(side .. " " .. i, bx, by, card, D.HALF_X[side], D.HALF_X[side] + D.HALF_W, D.PANEL_H)
            end
        end
    end)

    it("D2. a hover and a click write that place (hot seat, the shared panel), on the hovered card's half", function()
        D.open({ red = "sigrith", blue = "thundersteps" })
        local cases = { { "red", "Red", 3 }, { "red", "Red", 8 }, { "blue", "Blue", 1 }, { "blue", "Blue", 6 } }
        for _, c in ipairs(cases) do
            record()
            assert.is_true(D.hover(c[1], "engineDecksCard_" .. c[2] .. "_" .. c[3], true, "Red"))
            -- AMENDED S386 (owner, second review): the full-size card comes on a click, after the hover's lift
            assert.is_true(D.click_card(c[1], "engineDecksCard_" .. c[2] .. "_" .. c[3], "Red"))
            assert.are.equal("true", writes["engineDecksBig_All.active"])
            local bx, by = D.big_xy(c[1], c[3])
            assert.are.equal(string.format("%d -%d", bx, by), writes["engineDecksBig_All.offsetXY"])
        end
    end)

    it("D3. the wait card rule stands: no enlarged card while it is up", function()
        D.open({ red = "sigrith", blue = "thundersteps" })
        D._show_wait({})
        record()
        assert.is_false(D.hover("red", "engineDecksCard_Red_1", true, "Red"))
        assert.is_nil(writes["engineDecksBig_All.active"])
    end)
end)

describe("S381 A: the Deck Analyser", function()
    it("A1. every slot of either deck column: on its own half of the panel, beside the card, never over it", function()
        local halves = { mine = { 0, A.PANEL_W / 2 }, counter = { A.PANEL_W / 2, A.PANEL_W } }
        for side, lr in pairs(halves) do
            for i = 1, A.SLOTS do
                local card = A.card_rect(side, i)
                local bx, by = A.big_xy(side, i)
                check(side .. " " .. i, bx, by, card, lr[1], lr[2], A.PANEL_H)
            end
        end
    end)

    it("A2. a hover and a click write that place", function()
        A.open("Red")
        -- AMENDED 2026-12-28 (owner): your column holds only your own deck, loaded by its link (S391)
        A.apply_import({
            seeker_name = DECK_LISTS.sigrith.seeker,
            seeker_key = "sigrith",
            cards = DeckBuild.copy_cards(DeckBuild.lists_for("sigrith").official.cards),
            unknown = {},
            faces = {},
        })
        for _, c in ipairs({ { "mine", "Mine", 3 }, { "mine", "Mine", 7 }, { "counter", "Counter", 1 } }) do
            record()
            assert.is_true(A.hover(c[1], "engineAnalyserCard_" .. c[2] .. "_" .. c[3], true, "Red"))
            -- AMENDED S386: the full-size card comes on a click
            assert.is_true(A.click_card(c[1], "engineAnalyserCard_" .. c[2] .. "_" .. c[3], "Red"))
            local bx, by = A.big_xy(c[1], c[3])
            assert.are.equal(string.format("%d -%d", bx, by), writes["engineAnalyserBig_All.offsetXY"])
        end
    end)

    it("A3. the wait card rule stands: no enlarged card while it is up", function()
        A.open("Red")
        A._show_wait({})
        record()
        assert.is_false(A.hover("mine", "engineAnalyserCard_Mine_1", true, "Red"))
        assert.is_nil(writes["engineAnalyserBig_All.active"])
    end)
end)
