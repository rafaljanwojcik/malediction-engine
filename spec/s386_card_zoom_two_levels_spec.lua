-- S386 (owner's second review, item A): a wall card zooms in two steps, on the Decks screen and in the Deck
-- Workshop. Hover: the card grows a little in place (D.LIFT_SCALE, centred on itself, kept inside its half or
-- column, drawn over its neighbours) with a small drawn magnifier in its top-right corner. A click on the card (the
-- magnifier sits on it) shows the full-size card beside it (S381's place); a second click closes it, and leaving the
-- card closes both. Refused while a wait card is up; online each viewer's zoom is their own (lua/decks_ui.lua,
-- lua/analyser_ui.lua). The game gives a mod no Alt key event, which is why it is a click.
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

before_each(function()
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
    D.reset()
    A.close(true)
    A.sides = {}
    _tts_mock.restore()
end)

local function inside(r, l, rr, t, b)
    return r.x >= l and r.x + r.w <= rr and r.y >= t and r.y + r.h <= b
end

describe("S386 X: the XML", function()
    it(
        "X1. per viewer: a lift panel and a magnifier, declared hidden, after the walls and before the big card",
        function()
            local cases = {
                { D.get_xml(), "engineDecks", "engineDecksCard_Blue_" .. D.SLOTS },
                -- AMENDED S412: the counter's wall has its own size (A.slots); the builder, declared after the
                -- columns since S412, is before the lift too
                { A.get_xml(), "engineAnalyser", "engineAnalyserCard_Counter_" .. A.slots("counter") },
                { A.get_xml(), "engineAnalyser", "engineAnalyserTile_" .. A.BT_SLOTS },
            }
            for _, c in ipairs(cases) do
                local xml, p = c[1], c[2]
                for _, v in ipairs({ "Red", "Blue", "All" }) do
                    local lift = xml:match('<Panel id="' .. p .. "Lift_" .. v .. '"[^>]*>')
                    local mag = xml:match('<Panel id="' .. p .. "Mag_" .. v .. '"[^>]*>')
                    assert.is_truthy(lift, p .. v)
                    assert.is_truthy(mag, p .. v)
                    for _, tag in ipairs({ lift, mag }) do
                        assert.are.equal("false", attr(tag, "active"))
                        assert.are.equal("false", attr(tag, "raycastTarget"))
                        assert.are.equal(v ~= "All" and v or nil, attr(tag, "visibility"))
                    end
                    local lift_at = xml:find('id="' .. p .. "Lift_" .. v .. '"', 1, true)
                    local big_at = xml:find('id="' .. p .. "Big_" .. v .. '"', 1, true)
                    local last_slot = xml:find('id="' .. c[3] .. '"', 1, true)
                    assert.is_true(last_slot < lift_at and lift_at < big_at, p .. v .. " draw order")
                end
            end
        end
    )

    it("X2. every wall card answers a click", function()
        local xml = D.get_xml()
        local tag = xml:match('<Panel id="engineDecksCard_Red_1"[^>]*>')
        assert.are.equal("onDecksCardClick_Red", attr(tag, "onClick"))
        assert.are.equal("function", type(_G.onDecksCardClick_Red))
        assert.are.equal("function", type(_G.onDecksCardClick_Blue))
        tag = A.get_xml():match('<Panel id="engineAnalyserCard_Counter_1"[^>]*>')
        assert.are.equal("onAnalyserCardClick_Counter", attr(tag, "onClick"))
        assert.are.equal("function", type(_G.onAnalyserCardClick_Mine))
    end)
end)

describe("S386 G: the geometry", function()
    it(
        "G1. the lift: about 1.5x, centred on the card unless that leaves its half; the magnifier on the card",
        function()
            for _, side in ipairs({ "red", "blue" }) do
                for i = 1, D.SLOTS do
                    local card = D.card_rect(side, i)
                    local lift = D.lift_rect(side, i)
                    assert.are.equal(math.floor(D.CARD_W * D.LIFT_SCALE + 0.5) + 6, lift.w)
                    assert.is_true(inside(lift, D.HALF_X[side], D.HALF_X[side] + D.HALF_W, 0, D.PANEL_H), side .. i)
                    -- covers the card
                    assert.is_true(inside(card, lift.x, lift.x + lift.w, lift.y, lift.y + lift.h), side .. i)
                    local mx, my = D.mag_xy(side, i)
                    local mag = { x = mx, y = my, w = D.MAG, h = D.MAG }
                    -- AMENDED 2026-12-28 (owner): in the lifted card's top-right corner
                    assert.is_true(inside(mag, lift.x, lift.x + lift.w, lift.y, lift.y + lift.h), side .. i)
                    assert.are.equal(lift.x + lift.w - D.MAG - 7, mx)
                    assert.are.equal(lift.y + 7, my)
                end
            end
            -- a middle card is centred
            local card, lift = D.card_rect("red", 11), D.lift_rect("red", 11)
            assert.is_true(math.abs((lift.x + lift.w / 2) - (card.x + card.w / 2)) <= 1)
            assert.is_true(math.abs((lift.y + lift.h / 2) - (card.y + card.h / 2)) <= 1)
        end
    )

    it("G2. the Workshop's lift stays in its column", function()
        for _, side in ipairs({ "mine", "counter" }) do
            for i = 1, A.SLOTS do
                local lift = A.lift_rect(side, i)
                assert.is_true(inside(lift, A.COL_X[side], A.COL_X[side] + A.COL_W[side], 0, A.PANEL_H), side .. i)
            end
        end
    end)
end)

describe("S386 D: the Decks screen", function()
    local function lift_on(v)
        return writes["engineDecksLift_" .. v .. ".active"] == "true"
            and writes["engineDecksMag_" .. v .. ".active"] == "true"
    end

    it("D1. hover lifts the card a little; no full-size card yet", function()
        D.open({ red = "sigrith", blue = "thundersteps" })
        -- AMENDED S407: a half opens on the recommended option; the card below is the box deck's
        D.choose("red", "official")
        _G.onDecksCardHover_Red({ color = "Red" }, nil, "engineDecksCard_Red_3")
        assert.is_true(lift_on("All"))
        local lift = D.lift_rect("red", 3)
        assert.are.equal(string.format("%d -%d", lift.x, lift.y), writes["engineDecksLift_All.offsetXY"])
        local e = DeckBuild.lists_for("sigrith").official.entries[3]
        assert.are.equal(e.face.url, writes["engineDecksLiftImg_All.image"])
        local mx, my = D.mag_xy("red", 3)
        assert.are.equal(string.format("%d -%d", mx, my), writes["engineDecksMag_All.offsetXY"])
        assert.are_not.equal("true", writes["engineDecksBig_All.active"])
    end)

    it("D2. a click shows the full-size card beside it (the lift steps aside); a second click closes it", function()
        D.open({ red = "sigrith", blue = "thundersteps" })
        _G.onDecksCardHover_Red({ color = "Red" }, nil, "engineDecksCard_Red_3")
        _G.onDecksCardClick_Red({ color = "Red" }, "-1", "engineDecksCard_Red_3")
        assert.are.equal("true", writes["engineDecksBig_All.active"])
        local bx, by = D.big_xy("red", 3)
        assert.are.equal(string.format("%d -%d", bx, by), writes["engineDecksBig_All.offsetXY"])
        assert.are.equal("false", writes["engineDecksLift_All.active"])
        assert.are.equal("false", writes["engineDecksMag_All.active"])
        _G.onDecksCardClick_Red({ color = "Red" }, "-1", "engineDecksCard_Red_3")
        assert.are.equal("false", writes["engineDecksBig_All.active"])
        assert.is_true(lift_on("All"))
    end)

    -- AMENDED 2026-12-28 (owner): leaving the card drops its lift only; the full-size card stays (S390)
    it(
        "D3. leaving the card drops its lift (the full-size card stays); a late leave of another changes nothing",
        function()
            D.open({ red = "sigrith", blue = "thundersteps" })
            _G.onDecksCardHover_Red({ color = "Red" }, nil, "engineDecksCard_Red_3")
            _G.onDecksCardHover_Red({ color = "Red" }, nil, "engineDecksCard_Red_4")
            _G.onDecksCardHoverEnd_Red({ color = "Red" }, nil, "engineDecksCard_Red_3")
            assert.is_true(lift_on("All"))
            _G.onDecksCardClick_Red({ color = "Red" }, "-1", "engineDecksCard_Red_4")
            _G.onDecksCardHoverEnd_Red({ color = "Red" }, nil, "engineDecksCard_Red_4")
            assert.are.equal("false", writes["engineDecksLift_All.active"])
            assert.are.equal("false", writes["engineDecksMag_All.active"])
            -- AMENDED 2026-12-28 (owner): the full-size card stays open after the leave (S390)
            assert.are.equal("true", writes["engineDecksBig_All.active"])
        end
    )

    it("D4. online: each colour's own zoom; a spectator gets none", function()
        State.hot_seat = false
        D.open({ red = "sigrith", blue = "thundersteps" })
        _G.onDecksCardHover_Blue({ color = "Blue" }, nil, "engineDecksCard_Blue_1")
        assert.is_true(lift_on("Blue"))
        assert.is_nil(writes["engineDecksLift_Red.active"])
        _G.onDecksCardClick_Blue({ color = "Blue" }, "-1", "engineDecksCard_Blue_1")
        assert.are.equal("true", writes["engineDecksBig_Blue.active"])
        assert.is_false(D.hover("red", "engineDecksCard_Red_1", true, "White"))
        assert.is_false(D.click_card("red", "engineDecksCard_Red_1", "White"))
        assert.is_nil(writes["engineDecksBig_Red.active"])
    end)

    it("D5. while a wait card is up neither hover nor click zooms, and an open zoom goes", function()
        D.open({ red = "sigrith", blue = "thundersteps" })
        _G.onDecksCardHover_Red({ color = "Red" }, nil, "engineDecksCard_Red_3")
        D._show_wait({})
        assert.are.equal("false", writes["engineDecksLift_All.active"])
        record()
        assert.is_false(D.hover("red", "engineDecksCard_Red_1", true, "Red"))
        assert.is_false(D.click_card("red", "engineDecksCard_Red_1", "Red"))
        assert.is_nil(writes["engineDecksLift_All.active"])
        assert.is_nil(writes["engineDecksBig_All.active"])
    end)

    it("D6. an empty slot or a foreign id zooms nothing", function()
        D.open({ red = "sigrith", blue = "thundersteps" })
        assert.is_false(D.hover("red", "engineDecksCard_Red_32", true, "Red"))
        assert.is_false(D.click_card("red", "seekerRedCard", "Red"))
    end)
end)

describe("S386 W: the Deck Workshop", function()
    it("W1. hover lifts, a click shows the full card beside it, leaving closes; refused under the wait card", function()
        A.open("Red")
        -- AMENDED 2026-12-28 (owner): your column holds only your own deck, loaded by its link (S391)
        A.apply_import({
            seeker_name = DECK_LISTS.griza.seeker,
            seeker_key = "griza",
            cards = DeckBuild.copy_cards(DeckBuild.lists_for("griza").community[1].cards),
            unknown = {},
            faces = {},
        })
        _G.onAnalyserCardHover_Mine({ color = "Red" }, nil, "engineAnalyserCard_Mine_3")
        assert.are.equal("true", writes["engineAnalyserLift_All.active"])
        assert.are.equal("true", writes["engineAnalyserMag_All.active"])
        assert.are_not.equal("true", writes["engineAnalyserBig_All.active"])
        _G.onAnalyserCardClick_Mine({ color = "Red" }, "-1", "engineAnalyserCard_Mine_3")
        local bx, by = A.big_xy("mine", 3)
        assert.are.equal(string.format("%d -%d", bx, by), writes["engineAnalyserBig_All.offsetXY"])
        assert.are.equal("true", writes["engineAnalyserBig_All.active"])
        _G.onAnalyserCardHoverEnd_Mine({ color = "Red" }, nil, "engineAnalyserCard_Mine_3")
        -- AMENDED 2026-12-28 (owner): leaving drops the lift only; the full-size card closes on a click on it (S390)
        assert.are.equal("true", writes["engineAnalyserBig_All.active"])
        assert.are.equal("false", writes["engineAnalyserLift_All.active"])
        _G.onAnalyserBigClose({ color = "Red" })
        assert.are.equal("false", writes["engineAnalyserBig_All.active"])
        A._show_wait({})
        assert.is_false(A.hover("mine", "engineAnalyserCard_Mine_1", true, "Red"))
        assert.is_false(A.click_card("mine", "engineAnalyserCard_Mine_1", "Red"))
    end)

    it("W2. a private custom deck's cards zoom for its owner only", function()
        State.hot_seat = false
        A.open("Red")
        A.sides.mine.choice = "custom"
        A.sides.mine.custom = { cards = {}, faces = {}, owner = "Red" }
        A.sides.mine.entries = DeckBuild.lists_for("sigrith").official.entries
        assert.is_false(A.hover("mine", "engineAnalyserCard_Mine_1", true, "Blue"))
        assert.is_false(A.click_card("mine", "engineAnalyserCard_Mine_1", "Blue"))
        assert.is_true(A.hover("mine", "engineAnalyserCard_Mine_1", true, "Red"))
    end)
end)
