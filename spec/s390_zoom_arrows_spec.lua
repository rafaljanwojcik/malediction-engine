-- S390 (owner, 2026-12-28): step through the cards while the full-size card is open, on the Decks screen and in the
-- Deck Workshop. A mod cannot read the arrow keys, so the full-size card carries two on-screen arrows ("<" / ">", on
-- its left and right edges) that show the previous / next card of the same wall full size (wrapping at the ends),
-- placed as a click on that card would place it. The full-size card now STAYS open when the pointer leaves the small
-- card: it closes on a click on itself, on a second click on the same small card, when the screen closes or when the
-- side's deck changes; a click on another small card switches to it. Hover lifts keep working meanwhile. Per viewer,
-- and under the screens' existing zoom rules (lua/decks_ui.lua D.zoom_step, lua/analyser_ui.lua).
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

local function attr(tag, name)
    return tag and tag:match("%s" .. name .. '="([^"]*)"')
end

local function import_of(key)
    local cv = DeckBuild.lists_for(key).community[1]
    return {
        seeker_name = DECK_LISTS[key].seeker,
        seeker_key = key,
        cards = DeckBuild.copy_cards(cv.cards),
        unknown = {},
        faces = {},
    }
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

local function big_at(p, v, side, i, xy)
    local bx, by = xy(side, i)
    return writes[p .. "Big_" .. v .. ".active"] == "true"
        and writes[p .. "Big_" .. v .. ".offsetXY"] == string.format("%d -%d", bx, by)
end

describe("S390 X: the arrows' XML", function()
    it("X1. per viewer, inside the full-size card: a close cover, then < and > on its edges, gold on dark", function()
        for _, c in ipairs({
            { D.get_xml(), "engineDecks", "onDecks" },
            { A.get_xml(), "engineAnalyser", "onAnalyser" },
        }) do
            local xml, p, on = c[1], c[2], c[3]
            for _, v in ipairs({ "Red", "Blue", "All" }) do
                local s = assert(xml:find('<Panel id="' .. p .. "Big_" .. v .. '"', 1, true), p .. v)
                local img = assert(xml:find('id="' .. p .. "BigImg_" .. v .. '"', s, true))
                local close = xml:match('<Button id="' .. p .. "BigClose_" .. v .. '"[^>]*>')
                local prev = xml:match('<Button id="' .. p .. "BigPrev_" .. v .. '"[^>]*>')
                local nxt = xml:match('<Button id="' .. p .. "BigNext_" .. v .. '"[^>]*>')
                assert.is_truthy(close and prev and nxt, p .. v)
                assert.are.equal(on .. "BigClose", attr(close, "onClick"))
                assert.are.equal(on .. "BigPrev", attr(prev, "onClick"))
                assert.are.equal(on .. "BigNext", attr(nxt, "onClick"))
                assert.are.equal("&lt;", attr(prev, "text"))
                assert.are.equal("&gt;", attr(nxt, "text"))
                for _, tag in ipairs({ prev, nxt }) do
                    assert.are.equal(tostring(D.ARROW_W), attr(tag, "width"))
                    assert.are.equal(tostring(D.ARROW_H), attr(tag, "height"))
                    assert.are.equal(D.COLOR.gold, attr(tag, "textColor"))
                end
                assert.are.equal("MiddleLeft", attr(prev, "rectAlignment"))
                assert.are.equal("MiddleRight", attr(nxt, "rectAlignment"))
                -- the cover after the picture, the arrows after the cover (drawn over it), all inside the panel
                local at_close = xml:find('id="' .. p .. "BigClose_" .. v .. '"', 1, true)
                local at_prev = xml:find('id="' .. p .. "BigPrev_" .. v .. '"', 1, true)
                local at_next = xml:find('id="' .. p .. "BigNext_" .. v .. '"', 1, true)
                local panel_end = xml:find("</Panel>", at_next, true)
                assert.is_true(img < at_close and at_close < at_prev and at_prev < at_next, p .. v)
                assert.is_nil(xml:sub(s + 1, panel_end):find("<Panel", 1, true), p .. v .. " no panel inside")
                for _, fn in ipairs({ "BigClose", "BigPrev", "BigNext" }) do
                    assert.are.equal("function", type(_G[on .. fn]), on .. fn)
                end
            end
        end
    end)

    it("X2. D.arrow_rects: the panel-pixel places of < and >, inside the full-size card, mid-height", function()
        local r = D.arrow_rects(100, 50)
        local fw, fh = D.BIG_W + 6, D.BIG_H + 6
        assert.are.same({ x = 103, y = 50 + math.floor(fh / 2 - D.ARROW_H / 2), w = D.ARROW_W, h = D.ARROW_H }, r.prev)
        assert.are.same(
            { x = 100 + fw - 3 - D.ARROW_W, y = 50 + math.floor(fh / 2 - D.ARROW_H / 2), w = D.ARROW_W, h = D.ARROW_H },
            r.next
        )
        assert.is_true(D.ARROW_W >= 30 and D.ARROW_H >= 50)
    end)
end)

describe("S390 D: the Decks screen", function()
    local sig = function()
        return DeckBuild.lists_for("sigrith").official.entries
    end

    it("D1. the full-size card stays when the pointer leaves its card; other cards still lift", function()
        D.open({ red = "sigrith", blue = "thundersteps" })
        _G.onDecksCardHover_Red({ color = "Red" }, nil, "engineDecksCard_Red_3")
        _G.onDecksCardClick_Red({ color = "Red" }, "-1", "engineDecksCard_Red_3")
        _G.onDecksCardHoverEnd_Red({ color = "Red" }, nil, "engineDecksCard_Red_3")
        assert.is_true(big_at("engineDecks", "All", "red", 3, D.big_xy))
        _G.onDecksCardHover_Red({ color = "Red" }, nil, "engineDecksCard_Red_6")
        assert.are.equal("true", writes["engineDecksLift_All.active"])
        local l = D.lift_rect("red", 6)
        assert.are.equal(string.format("%d -%d", l.x, l.y), writes["engineDecksLift_All.offsetXY"])
        assert.are.equal("true", writes["engineDecksBig_All.active"])
        _G.onDecksCardHoverEnd_Red({ color = "Red" }, nil, "engineDecksCard_Red_6")
        assert.are.equal("false", writes["engineDecksLift_All.active"])
        assert.are.equal("true", writes["engineDecksBig_All.active"])
    end)

    -- AMENDED 2026-12-28 (owner): a step keeps the clicked card's place, so the arrows stay under the pointer
    it("D2. > and < step through the same wall, wrapping, in the place of the card that was clicked", function()
        D.open({ red = "sigrith", blue = "thundersteps" })
        -- AMENDED S407: a half opens on the recommended option; the wall stepped through is the box deck's
        D.choose("red", "official")
        local n = math.min(#sig(), D.SLOTS)
        assert.is_true(n >= 3)
        D.click_card("red", "engineDecksCard_Red_2", "Red")
        _G.onDecksBigNext({ color = "Red" })
        assert.is_true(big_at("engineDecks", "All", "red", 2, D.big_xy))
        assert.are.equal(sig()[3].face.url, writes["engineDecksBigImg_All.image"])
        _G.onDecksBigPrev({ color = "Red" })
        _G.onDecksBigPrev({ color = "Red" })
        assert.is_true(big_at("engineDecks", "All", "red", 2, D.big_xy))
        -- wraps at both ends
        _G.onDecksBigPrev({ color = "Red" })
        assert.is_true(big_at("engineDecks", "All", "red", 2, D.big_xy))
        assert.are.equal(sig()[n].face.url, writes["engineDecksBigImg_All.image"])
        _G.onDecksBigNext({ color = "Red" })
        assert.is_true(big_at("engineDecks", "All", "red", 2, D.big_xy))
        -- a second click on the stepped-to card closes it
        D.click_card("red", "engineDecksCard_Red_1", "Red")
        assert.are.equal("false", writes["engineDecksBig_All.active"])
    end)

    it("D3. a click on the full-size card closes it; a click on another card switches", function()
        D.open({ red = "sigrith", blue = "thundersteps" })
        D.click_card("red", "engineDecksCard_Red_2", "Red")
        D.click_card("blue", "engineDecksCard_Blue_4", "Red")
        assert.is_true(big_at("engineDecks", "All", "blue", 4, D.big_xy))
        _G.onDecksBigNext({ color = "Red" })
        assert.is_true(big_at("engineDecks", "All", "blue", 4, D.big_xy))
        _G.onDecksBigClose({ color = "Red" })
        assert.are.equal("false", writes["engineDecksBig_All.active"])
        assert.is_nil(D.zoom.All)
        record()
        -- with nothing open the arrows and the cover do nothing
        assert.is_false(D.big_next("Red"))
        assert.is_false(D.big_close("Red"))
        assert.is_nil(writes["engineDecksBig_All.active"])
    end)

    it("D4. online: each colour steps its own card; a spectator nothing", function()
        State.hot_seat = false
        D.open({ red = "sigrith", blue = "thundersteps" })
        D.click_card("red", "engineDecksCard_Red_2", "Blue")
        D.click_card("red", "engineDecksCard_Red_5", "Red")
        _G.onDecksBigNext({ color = "Blue" })
        assert.is_true(big_at("engineDecks", "Blue", "red", 2, D.big_xy))
        assert.is_true(big_at("engineDecks", "Red", "red", 5, D.big_xy))
        assert.is_nil(writes["engineDecksBig_All.active"])
        assert.is_false(D.big_next("White"))
        _G.onDecksBigClose({ color = "Red" })
        assert.are.equal("false", writes["engineDecksBig_Red.active"])
        assert.are.equal("true", writes["engineDecksBig_Blue.active"])
    end)

    it(
        "D5. the side's deck changing closes its full-size card (only that side's); the wait card and close too",
        function()
            State.hot_seat = false
            D.open({ red = "sigrith", blue = "thundersteps" })
            -- AMENDED S407: a half opens on the recommended option (Thundersteps: the Malediction Stats list), so
            -- Blue starts from the box deck for the change to Malediction Stats below
            D.choose("blue", "official")
            D.click_card("blue", "engineDecksCard_Blue_2", "Blue")
            D.click_card("red", "engineDecksCard_Red_2", "Red")
            assert.is_true(D.choose("blue", "mstats"))
            assert.are.equal("false", writes["engineDecksBig_Blue.active"])
            assert.are.equal("true", writes["engineDecksBig_Red.active"])
            assert.is_nil(D.zoom.Blue)
            -- under the wait card the arrows do nothing and the card goes
            D._show_wait({})
            assert.are.equal("false", writes["engineDecksBig_Red.active"])
            assert.is_false(D.big_next("Red"))
            D._end_wait(nil)
            D.click_card("red", "engineDecksCard_Red_2", "Red")
            D.close()
            assert.are.equal("false", writes["engineDecksBig_Red.active"])
            assert.is_false(D.big_next("Red"))
        end
    )
end)

describe("S390 W: the Deck Workshop", function()
    it("W1. the counter wall: stays on leave, steps with wrap, closes on its own click", function()
        A.open("Red")
        A.apply_import(import_of("griza"), nil, nil)
        local entries = A.sides.counter.entries
        local n = math.min(#entries, A.SLOTS)
        _G.onAnalyserCardHover_Counter({ color = "Red" }, nil, "engineAnalyserCard_Counter_1")
        _G.onAnalyserCardClick_Counter({ color = "Red" }, "-1", "engineAnalyserCard_Counter_1")
        _G.onAnalyserCardHoverEnd_Counter({ color = "Red" }, nil, "engineAnalyserCard_Counter_1")
        assert.is_true(big_at("engineAnalyser", "All", "counter", 1, A.big_xy))
        _G.onAnalyserBigPrev({ color = "Red" })
        assert.is_true(big_at("engineAnalyser", "All", "counter", 1, A.big_xy))
        assert.are.equal(entries[n].face.url, writes["engineAnalyserBigImg_All.image"])
        _G.onAnalyserBigNext({ color = "Red" })
        _G.onAnalyserBigNext({ color = "Red" })
        assert.is_true(big_at("engineAnalyser", "All", "counter", 1, A.big_xy))
        _G.onAnalyserBigClose({ color = "Red" })
        assert.are.equal("false", writes["engineAnalyserBig_All.active"])
    end)

    it("W2. your wall steps too; a new deck closes it; a private deck's arrows are its owner's", function()
        State.hot_seat = false
        A.open("Red")
        A.apply_import(import_of("griza"), nil, "Red")
        A.click_card("mine", "engineAnalyserCard_Mine_4", "Red")
        assert.is_true(A.big_next("Red"))
        assert.is_true(big_at("engineAnalyser", "Red", "mine", 4, A.big_xy))
        assert.are.equal(A.sides.mine.entries[5].face.url, writes["engineAnalyserBigImg_Red.image"])
        -- Blue cannot open one on the private wall, so has nothing to step
        assert.is_false(A.click_card("mine", "engineAnalyserCard_Mine_4", "Blue"))
        assert.is_false(A.big_next("Blue"))
        A.apply_import(import_of("thundersteps"), nil, "Red")
        assert.are.equal("false", writes["engineAnalyserBig_Red.active"])
        assert.is_false(A.big_next("Red"))
        A.click_card("mine", "engineAnalyserCard_Mine_1", "Red")
        A.back()
        assert.are.equal("false", writes["engineAnalyserBig_Red.active"])
    end)
end)
